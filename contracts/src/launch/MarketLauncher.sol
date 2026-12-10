// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Initializable} from "solady/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {LauncherBase} from "../flap/LauncherBase.sol";
import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {LauncherDescription} from "../flap/LauncherHelper.sol";

import {Tier} from "../core/MoreTypes.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";

import "./LaunchTypes.sol";
import {LaunchMath} from "./LaunchMath.sol";
import {LauncherInfo} from "./LauncherInfo.sol";
import {LauncherOpen} from "./LauncherOpen.sol";
import {CloneAddress} from "./CloneAddress.sol";
import {IFlapConfig} from "./interfaces/IFlapConfig.sol";
import {IMarketLauncher} from "./interfaces/IMarketLauncher.sol";
import {IMarketLauncherFactory} from "./interfaces/IMarketLauncherFactory.sol";

/// @title MarketLauncher
/// @notice Runs one MORE launch on Flap (SPEC-FLAP §4): two-sided bStock escrow, the opening rule, `open()`
///         (creates and seeds the market, then launches the market token on the Portal last), refunds,
///         `abort()`, and loop-free settlement after open. Deployed by the MarketLauncherFactory as an ERC-1967
///         beacon proxy; only the Flap Guardian can upgrade the beacon.
contract MarketLauncher is LauncherBase, Initializable, ReentrancyGuardTransient, IMarketLauncher {
    using SafeTransferLib for address;

    LaunchCfg internal _c;
    Book internal _b;
    Opening internal _o;
    Pots internal _p;

    /// @notice Escrow of each account on the leverage side.
    mapping(address => uint256) public leverageOf;
    /// @notice Escrow of each account on the dollar side.
    mapping(address => uint256) public dollarOf;
    /// @notice True once the account's StabilityPool share moved out of the launcher's position.
    mapping(address => bool) public stakeDone;
    /// @notice True once the account's market tokens were paid.
    mapping(address => bool) public tokenDone;
    /// @notice True once the account's bStock refunds were paid.
    mapping(address => bool) public refundDone;

    event Escrowed(address indexed account, uint8 side, uint256 amount);
    event EscrowWithdrawn(address indexed account, uint8 side, uint256 amount);
    event BudgetAdded(address indexed creator, uint8 kind, uint256 amount);
    event Cancelled(address indexed by);
    event Aborted(address indexed by, uint256 code);
    event Settled(address indexed account, uint256 tokenOut, uint256 stakeMoved);
    event Refunded(address indexed account, address indexed to, uint256 stock, uint256 quote);
    event Rescued(address indexed token, address indexed to, uint256 amount);
    event LaunchFeePaid(address indexed to, uint256 amount);

    error NotFactory();
    error NotCreator();
    error BadSide();
    error ZeroAmount();
    error BelowMinimum();
    error WrongStatus(uint8 status);
    error NotAbortable(uint256 code);
    error NotLaunching();
    error NothingToWithdraw();
    error TransferAmountMismatch();
    error ExceedsExcess();
    error BadValue();
    error ZeroAddress();
    error TooMany();

    constructor() {
        _disableInitializers();
    }

    /// @inheritdoc IMarketLauncher
    /// @dev Factory only (the factory deploys and initializes in one call). Checks the creator deposits the
    ///      factory moved in, then locks the Flap salt from this launcher with `SALT_LOCK_FEE` (never hard-coded).
    function initialize(
        address hub_,
        address creator_,
        LaunchConfig calldata lc,
        uint16 launchFeeBps,
        uint256 priceAtCreation,
        uint256 poolTokenRatio
    ) external payable initializer {
        LauncherSettings memory s = IMarketLauncherFactory(msg.sender).launcherSettings();
        LaunchCfg storage c = _c;
        Book storage b = _b;
        c.hub = hub_;
        c.factory = msg.sender;
        c.creator = creator_;
        c.stock = lc.stock;
        c.quoteToken = lc.quoteToken;
        c.quoteDecimals = lc.quoteToken == address(0) || lc.quoteToken == lc.stock
            ? 18
            : IFlapConfig(s.flapConfig).quotePrice(lc.quoteToken).quoteDecimals;
        c.tier = lc.tier;
        c.taxBps = lc.taxBps;
        c.launchFeeBps = launchFeeBps;
        c.createdAt = uint64(block.timestamp);
        c.deadline = uint64(block.timestamp + lc.window);
        uint256 lock = lc.window / 4;
        c.withdrawLock = uint32(lock < 1 hours ? 1 hours : (lock > 1 days ? 1 days : lock));
        c.salt = lc.salt;
        c.capacityUsd = lc.capacityUsd;
        c.initialNav = lc.initialNav;
        c.priceAtCreation = priceAtCreation;
        c.poolTokenRatio = poolTokenRatio;
        c.name = lc.name;
        c.symbol = lc.symbol;
        c.meta = lc.meta;
        c.s = s;

        b.backingStock = lc.backingStock;
        b.feeBudget = lc.feeStock;
        b.quoteBudget = lc.quoteBudget;
        uint256 acc = lc.backingStock + lc.feeStock;
        if (lc.quoteToken == lc.stock) acc += lc.quoteBudget;
        b.stockAccounted = acc;
        if (lc.stock.balanceOf(address(this)) < acc) revert TransferAmountMismatch();
        if (_erc20Quote() && lc.quoteToken.balanceOf(address(this)) < lc.quoteBudget) {
            revert TransferAmountMismatch();
        }
        uint256 fee = IPortal(hub_).SALT_LOCK_FEE();
        if (msg.value != fee + (lc.quoteToken == address(0) ? lc.quoteBudget : 0)) revert BadValue();
        IPortal(hub_).lockSalt{value: fee}(lc.salt, uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX));
        LauncherInfo.observe(c, b);
    }

    // =====================================================================
    // Escrow (SPEC-FLAP §4.4)
    // =====================================================================

    /// @notice Escrows `amount` bStock of the caller on `side` (0 leverage, 1 dollar). Escrow or Locked status.
    /// @param side 0 = leverage, 1 = dollar.
    /// @param amount bStock amount (at least MIN_ESCROW).
    function deposit(uint8 side, uint256 amount) external nonReentrant {
        _checkDeposit(side, amount);
        address stk = _c.stock;
        uint256 before = stk.balanceOf(address(this));
        stk.safeTransferFrom(msg.sender, address(this), amount);
        if (stk.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
        _credit(msg.sender, side, amount);
        LauncherInfo.observe(_c, _b);
    }

    /// @inheritdoc IMarketLauncher
    /// @dev By Design (SPEC-FLAP §7.13): factory only; credits bStock the factory has just moved in.
    function depositFrom(address account, uint8 side, uint256 amount) external nonReentrant {
        if (msg.sender != _c.factory) revert NotFactory();
        _checkDeposit(side, amount);
        if (_c.stock.balanceOf(address(this)) < _b.stockAccounted + amount) revert TransferAmountMismatch();
        _credit(account, side, amount);
        LauncherInfo.observe(_c, _b);
    }

    /// @notice Withdraws part of the caller's escrow on `side`. Escrow status only (not in the last withdrawLock).
    /// @param side 0 = leverage, 1 = dollar.
    /// @param amount bStock amount.
    function withdrawEscrow(uint8 side, uint256 amount) external nonReentrant {
        uint8 st = launchStatus(_c, _b);
        if (st != uint8(LaunchStatus.Escrow)) revert WrongStatus(st);
        if (side > SIDE_DOLLAR) revert BadSide();
        if (amount == 0) revert ZeroAmount();
        mapping(address => uint256) storage m = side == SIDE_LEVERAGE ? leverageOf : dollarOf;
        m[msg.sender] -= amount; // reverts on more than the escrow
        if (side == SIDE_LEVERAGE) _b.leverageTotal -= amount;
        else _b.dollarTotal -= amount;
        _b.stockAccounted -= amount;
        _c.stock.safeTransfer(msg.sender, amount);
        emit EscrowWithdrawn(msg.sender, side, amount);
    }

    function _checkDeposit(uint8 side, uint256 amount) internal view {
        uint8 st = launchStatus(_c, _b);
        if (st != uint8(LaunchStatus.Escrow) && st != uint8(LaunchStatus.Locked)) revert WrongStatus(st);
        if (side > SIDE_DOLLAR) revert BadSide();
        if (amount == 0) revert ZeroAmount();
        if (amount < MIN_ESCROW) revert BelowMinimum();
    }

    function _credit(address account, uint8 side, uint256 amount) internal {
        if (side == SIDE_LEVERAGE) {
            leverageOf[account] += amount;
            _b.leverageTotal += amount;
        } else {
            dollarOf[account] += amount;
            _b.dollarTotal += amount;
        }
        _b.stockAccounted += amount;
        emit Escrowed(account, side, amount);
    }

    // =====================================================================
    // Creator (SPEC-FLAP §4.5) and Guardian
    // =====================================================================

    /// @notice Adds bStock backing for the pool's market tokens. Creator only; Escrow or Locked status.
    /// @param amount bStock amount.
    function addBacking(uint256 amount) external nonReentrant {
        _addBudget(msg.sender, BUDGET_BACKING, amount, true);
    }

    /// @notice Adds bStock to the launch-fee budget. Creator only; Escrow or Locked status.
    /// @param amount bStock amount.
    function addFeeBudget(uint256 amount) external nonReentrant {
        _addBudget(msg.sender, BUDGET_FEE, amount, true);
    }

    /// @notice Adds pool quote (native: `msg.value == amount`; ERC-20: pulled). Creator only; before the deadline.
    /// @param amount Quote amount.
    function addQuoteBudget(uint256 amount) external payable nonReentrant {
        _addBudget(msg.sender, BUDGET_QUOTE, amount, true);
    }

    /// @inheritdoc IMarketLauncher
    /// @dev By Design (SPEC-FLAP §7.13): factory only (`topUp`), and `account` must be the creator.
    function addBudgetFrom(address account, uint8 kind, uint256 amount) external payable nonReentrant {
        if (msg.sender != _c.factory) revert NotFactory();
        _addBudget(account, kind, amount, false);
    }

    /// @notice Cancels the launch before open; every escrow and creator deposit becomes withdrawable.
    ///         Creator or Flap Guardian. The salt lock fee is not refundable.
    function cancel() external nonReentrant {
        if (msg.sender != _c.creator && msg.sender != _getGuardian()) revert NotCreator();
        uint8 st = launchStatus(_c, _b);
        if (st > uint8(LaunchStatus.Ready)) revert WrongStatus(st);
        _b.cancelled = true;
        emit Cancelled(msg.sender);
    }

    /// @notice Ends a Ready launch that `open()` cannot open for a reason no price move can fix: the bStock is no
    ///         longer whitelisted or listed (15), the quote or its route is gone (16), Flap disabled the factory
    ///         (17), or the capacity no longer gives a valid supply (18). Permissionless; everyone can then withdraw
    ///         in full. Price-dependent blockers (10-14) do not allow `abort()`: a dip of one oracle round must not
    ///         end a launch for good (review fix, BUILD-NOTES); such a launch fails at `deadline + OPEN_WINDOW`
    ///         or when the creator or the Guardian cancels it.
    function abort() external nonReentrant {
        uint256 code = LauncherInfo.plan(_c, _b).blocker;
        if (code < 15 || code > 18) revert NotAbortable(code);
        _b.aborted = true;
        emit Aborted(msg.sender, code);
    }

    /// @notice Moves stray tokens out. Flap Guardian only; never below what the launcher owes (escrow, budgets,
    ///         refunds, market tokens owed, the quote budget or quote refund).
    /// @param asset Token (address(0) = native).
    /// @param to Recipient.
    /// @param amount Amount.
    function rescue(address asset, address to, uint256 amount) external onlyGuardian nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        uint256 bal = asset == address(0) ? address(this).balance : asset.balanceOf(address(this));
        uint256 owed;
        if (asset == _c.stock) owed = _b.stockAccounted;
        else if (asset == _c.quoteToken) owed = _b.opened ? _p.creatorQuoteRefund : _b.quoteBudget;
        else if (asset != address(0) && asset == _o.token) owed = _p.levTokenLeft;
        if (bal < owed + amount) revert ExceedsExcess();
        _send(asset, to, amount);
        emit Rescued(asset, to, amount);
    }

    function _addBudget(address account, uint8 kind, uint256 amount, bool pull) internal {
        if (account != _c.creator) revert NotCreator();
        uint8 st = launchStatus(_c, _b);
        if (st != uint8(LaunchStatus.Escrow) && st != uint8(LaunchStatus.Locked)) revert WrongStatus(st);
        if (kind > BUDGET_QUOTE) revert BadSide();
        if (amount == 0) revert ZeroAmount();
        address stk = _c.stock;
        address asset = kind == BUDGET_QUOTE ? _c.quoteToken : stk;
        if (asset == address(0)) {
            if (msg.value != amount) revert BadValue();
        } else {
            if (msg.value != 0) revert BadValue();
            uint256 base = asset == stk ? _b.stockAccounted : _b.quoteBudget;
            if (pull) {
                uint256 before = asset.balanceOf(address(this));
                asset.safeTransferFrom(msg.sender, address(this), amount);
                if (asset.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
            } else if (asset.balanceOf(address(this)) < base + amount) {
                revert TransferAmountMismatch();
            }
        }
        if (kind == BUDGET_BACKING) _b.backingStock += amount;
        else if (kind == BUDGET_FEE) _b.feeBudget += amount;
        else _b.quoteBudget += amount;
        if (asset == stk) _b.stockAccounted += amount;
        emit BudgetAdded(account, kind, amount);
        LauncherInfo.observe(_c, _b);
    }

    // =====================================================================
    // Open (SPEC-FLAP §4.7)
    // =====================================================================

    /// @notice Opens the market and launches its token. Permissionless; after the deadline, while `canOpen()`.
    ///         One atomic transaction that ends with `Portal.launchTaxTokenV2`. When the bStock price has not yet
    ///         held near one level for the stock's `confirmDelay` (`openBlocker() == 5`), the call only records the
    ///         price and returns; call again once `confirmDelay` has passed (review fix, BUILD-NOTES).
    function open() external nonReentrant {
        LauncherOpen.open(_c, _b, _o, _p);
    }

    /// @notice Sends a launch fee that `open()` could not pay (the bStock blocked the fee recipient) to the
    ///         Treasury's current fee recipient. Permissionless; reverts while the transfer still fails.
    function payLaunchFee() external nonReentrant {
        uint256 f = _b.launchFeeOwed;
        if (f == 0) revert NothingToWithdraw();
        _b.launchFeeOwed = 0;
        _b.stockAccounted -= f;
        address to = ITreasury(_c.s.treasury).feeRecipient();
        _c.stock.safeTransfer(to, f);
        emit LaunchFeePaid(to, f);
    }

    /// @inheritdoc IMarketLauncher
    function openingTerms() external view returns (OpeningTerms memory t) {
        if (!_b.launching) revert NotLaunching();
        Opening storage o = _o;
        t = OpeningTerms({
            pool: o.pool,
            stabilityPool: o.stabilityPool,
            dollarToken: o.dollarToken,
            leverageToken: o.leverageToken,
            stock: _c.stock,
            quoteToken: _c.quoteToken,
            totalSupply: o.totalSupply,
            poolToken: o.poolToken,
            xOut: o.xOut,
            userX: o.userX,
            taxBps: _c.taxBps,
            taxDuration: _c.s.taxDuration,
            commissionReceiver: o.commissionReceiver,
            taxMoreBps: o.taxMoreBps,
            taxStakerBps: o.taxStakerBps,
            taxCushionBps: o.taxCushionBps
        });
    }

    // =====================================================================
    // Settlement and withdrawals (SPEC-FLAP §4.8)
    // =====================================================================

    /// @notice Moves `account`'s dollar-side stake into its own StabilityPool position and sends its market
    ///         tokens. Permissionless; only moves what no transfer restriction can block.
    /// @param account The contributor.
    function settle(address account) external nonReentrant {
        _requireOpened();
        _settle(account);
    }

    /// @notice `settle` for up to MAX_SETTLE_BATCH accounts (keeper).
    /// @param accounts The contributors.
    function settleMany(address[] calldata accounts) external nonReentrant {
        _requireOpened();
        if (accounts.length > MAX_SETTLE_BATCH) revert TooMany();
        for (uint256 i; i < accounts.length; ++i) {
            _settle(accounts[i]);
        }
    }

    /// @notice Zero-argument withdrawal of everything the caller can take now, to the caller (Launcher page).
    function withdraw() external nonReentrant {
        _withdraw(msg.sender);
    }

    /// @notice As `withdraw`, paying bStock and quote refunds to `to` (stake and market tokens still go to the
    ///         caller). For a wallet the bStock issuer blocks.
    /// @param to Recipient of the refunds.
    function withdrawTo(address to) external nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        _withdraw(to);
    }

    function _requireOpened() internal view {
        if (!_b.opened) revert WrongStatus(launchStatus(_c, _b));
    }

    /// @dev Stake and market-token pots of `a`; each flag is set before its transfer.
    function _settle(address a) internal returns (bool moved) {
        uint256 tokenOut;
        uint256 stake;
        if (!tokenDone[a]) {
            tokenDone[a] = true;
            uint256 w = leverageOf[a];
            if (w > 0) {
                tokenOut = LaunchMath.share(_p.levTokenLeft, w, _p.levWeight);
                _p.levWeight -= w;
                _p.levTokenLeft -= tokenOut;
            }
        }
        if (!stakeDone[a]) {
            stakeDone[a] = true;
            uint256 w = dollarOf[a];
            if (w > 0) {
                stake = LaunchMath.share(IStabilityPool(_o.stabilityPool).depositOf(address(this)), w, _p.dolWeight);
                _p.dolWeight -= w;
            }
        }
        if (tokenOut > 0) _o.token.safeTransfer(a, tokenOut);
        if (stake > 0) IStabilityPool(_o.stabilityPool).moveDeposit(a, stake);
        moved = tokenOut > 0 || stake > 0;
        if (moved) emit Settled(a, tokenOut, stake);
    }

    function _withdraw(address to) internal {
        address a = msg.sender;
        uint8 st = launchStatus(_c, _b);
        uint256 stockOut;
        uint256 quoteOut;
        bool moved;
        if (st == uint8(LaunchStatus.Escrow) || st == uint8(LaunchStatus.Failed)) {
            stockOut = _takeEscrow(a);
            if (st == uint8(LaunchStatus.Failed) && a == _c.creator) {
                stockOut += _b.backingStock + _b.feeBudget;
                if (_c.quoteToken == _c.stock) stockOut += _b.quoteBudget;
                else quoteOut = _b.quoteBudget;
                _b.backingStock = 0;
                _b.feeBudget = 0;
                _b.quoteBudget = 0;
            }
        } else if (st == uint8(LaunchStatus.Opened)) {
            moved = _settle(a);
            if (!refundDone[a]) {
                refundDone[a] = true;
                stockOut = _refunds(a);
            }
            if (a == _c.creator && !_p.creatorDone) {
                _p.creatorDone = true;
                stockOut += _p.creatorStockRefund;
                if (_c.quoteToken == _c.stock) stockOut += _p.creatorQuoteRefund;
                else quoteOut = _p.creatorQuoteRefund;
                _p.creatorStockRefund = 0;
                _p.creatorQuoteRefund = 0;
            }
        }
        if (!moved && stockOut == 0 && quoteOut == 0) revert NothingToWithdraw();
        _b.stockAccounted -= stockOut;
        if (stockOut > 0) _c.stock.safeTransfer(to, stockOut);
        if (quoteOut > 0) _send(_c.quoteToken, to, quoteOut);
        if (stockOut > 0 || quoteOut > 0) emit Refunded(a, to, stockOut, quoteOut);
    }

    /// @dev Whole escrow of `a` on both sides (Escrow or Failed status).
    function _takeEscrow(address a) internal returns (uint256 amount) {
        uint256 l = leverageOf[a];
        uint256 d = dollarOf[a];
        if (l > 0) {
            leverageOf[a] = 0;
            _b.leverageTotal -= l;
            emit EscrowWithdrawn(a, SIDE_LEVERAGE, l);
        }
        if (d > 0) {
            dollarOf[a] = 0;
            _b.dollarTotal -= d;
            emit EscrowWithdrawn(a, SIDE_DOLLAR, d);
        }
        amount = l + d;
    }

    /// @dev Pro-rata excess refunds of `a` after open (share of what is left).
    function _refunds(address a) internal returns (uint256 out) {
        uint256 w = leverageOf[a];
        if (w > 0) {
            uint256 r = LaunchMath.share(_p.levRefundLeft, w, _p.levRefundWeight);
            _p.levRefundWeight -= w;
            _p.levRefundLeft -= r;
            out = r;
        }
        w = dollarOf[a];
        if (w > 0) {
            uint256 r = LaunchMath.share(_p.dolRefundLeft, w, _p.dolRefundWeight);
            _p.dolRefundWeight -= w;
            _p.dolRefundLeft -= r;
            out += r;
        }
    }

    /// @dev Native (forced, never blocked by the recipient) or ERC-20 transfer.
    function _send(address asset, address to, uint256 amount) internal {
        if (asset == address(0)) SafeTransferLib.forceSafeTransferETH(to, amount);
        else asset.safeTransfer(to, amount);
    }

    function _erc20Quote() internal view returns (bool) {
        address q = _c.quoteToken;
        return q != address(0) && q != _c.stock;
    }

    function _getHub() internal view override returns (address) {
        return _c.hub;
    }

    function _getGuardian() internal view override returns (address) {
        return _c.s.guardian;
    }

    function _description() internal pure override returns (LauncherDescription memory d) {}

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }

    // =====================================================================
    // Views (SPEC-FLAP §4.9): Launcher page reads, then Mini App reads
    // =====================================================================

    /// @notice The v1 JSON the Portal reads at creation (SPEC-FLAP §4.11).
    function description() external view override returns (string memory) {
        return LauncherInfo.descriptionJson(_c);
    }

    /// @inheritdoc IMarketLauncher
    function stock() external view returns (address) {
        return _c.stock;
    }

    /// @notice 15000 (1.5x) or 20000 (2x).
    function tierBps() external view returns (uint256) {
        return tierTarget(_c.tier) / 1e14;
    }

    /// @notice End of the escrow window.
    function deadline() external view returns (uint256) {
        return _c.deadline;
    }

    /// @notice LaunchStatus as uint256 (SPEC-FLAP §4.9; Flap Launcher reads return address, bool or uint256):
    ///         0 Escrow, 1 Locked, 2 Ready, 3 Opened, 4 Failed.
    function status() external view returns (uint256) {
        return launchStatus(_c, _b);
    }

    /// @notice Leverage-side escrow total (Ltot).
    function leverageTotal() external view returns (uint256) {
        return _b.leverageTotal;
    }

    /// @notice Dollar-side escrow total (Dtot).
    function dollarTotal() external view returns (uint256) {
        return _b.dollarTotal;
    }

    /// @notice L* at the latest price before open; the stored value after.
    function matchedLeverage() external view returns (uint256) {
        if (_b.opened) return _o.matchedLeverage;
        return LauncherInfo.plan(_c, _b).matchedLeverage;
    }

    /// @notice Dm at the latest price before open; the stored value after.
    function matchedDollar() external view returns (uint256) {
        if (_b.opened) return _o.matchedDollar;
        return LauncherInfo.plan(_c, _b).matchedDollar;
    }

    /// @notice Creator backing that enters the pool (latest price before open; stored after).
    function backingUsed() external view returns (uint256) {
        if (_b.opened) return _o.backingUsed;
        return LauncherInfo.plan(_c, _b).backingUsed;
    }

    /// @notice True when the bStock price is under `mintMaxAge`.
    function priceFresh() external view returns (bool) {
        return LauncherInfo.plan(_c, _b).priceFresh;
    }

    /// @notice True when `open()` would succeed now.
    function canOpen() external view returns (bool) {
        return LauncherInfo.plan(_c, _b).blocker == 0;
    }

    /// @notice First check `open()` would fail (SPEC-FLAP §4.6 codes, plus 5 = price not yet confirmed); 0 = none.
    ///         Codes 15-18 allow `abort()`.
    function openBlocker() external view returns (uint256) {
        return LauncherInfo.plan(_c, _b).blocker;
    }

    /// @notice The reference bStock price `open()` checks against, and when a price within `maxStepBps` of it
    ///         counts as confirmed (review fix). (0, 0) before any fresh price was seen.
    function priceReference() external view returns (uint256 price, uint256 readyAt) {
        price = _b.refPrice;
        if (price != 0) readyAt = uint256(_b.refAt) + IRiskConfig(_c.s.riskConfig).config(_c.stock).confirmDelay;
    }

    /// @notice The Mini App's view of `open()` at the latest prices.
    function preview() external view returns (OpenPreview memory) {
        return LauncherInfo.preview(_c, _b);
    }

    /// @inheritdoc IMarketLauncher
    function token() external view returns (address) {
        return _b.opened ? _o.token : address(0);
    }

    /// @notice Predicted market token address (ends in 0x7777).
    function expectedToken() external view returns (address) {
        return _predictToken();
    }

    /// @notice bStock `account` would receive from `withdraw()` now.
    /// @param account The account.
    function withdrawableOf(address account) external view returns (uint256 out) {
        uint8 st = launchStatus(_c, _b);
        if (st == uint8(LaunchStatus.Escrow) || st == uint8(LaunchStatus.Failed)) {
            out = leverageOf[account] + dollarOf[account];
            if (st == uint8(LaunchStatus.Failed) && account == _c.creator) {
                out += _b.backingStock + _b.feeBudget + (_c.quoteToken == _c.stock ? _b.quoteBudget : 0);
            }
        } else if (st == uint8(LaunchStatus.Opened)) {
            if (!refundDone[account]) {
                out = LaunchMath.share(_p.levRefundLeft, leverageOf[account], _p.levRefundWeight)
                    + LaunchMath.share(_p.dolRefundLeft, dollarOf[account], _p.dolRefundWeight);
            }
            if (account == _c.creator && !_p.creatorDone) {
                out += _p.creatorStockRefund + (_c.quoteToken == _c.stock ? _p.creatorQuoteRefund : 0);
            }
        }
    }

    /// @notice Market tokens `account` would receive from `withdraw()` or `settle` now.
    /// @param account The account.
    function tokenClaimableOf(address account) external view returns (uint256) {
        if (!_b.opened || tokenDone[account]) return 0;
        return LaunchMath.share(_p.levTokenLeft, leverageOf[account], _p.levWeight);
    }

    /// @notice Staked sUSD that would move into `account`'s own StabilityPool position now.
    /// @param account The account.
    function stakeClaimableOf(address account) external view returns (uint256) {
        if (!_b.opened || stakeDone[account]) return 0;
        uint256 dep = IStabilityPool(_o.stabilityPool).depositOf(address(this));
        return LaunchMath.share(dep, dollarOf[account], _p.dolWeight);
    }

    /// @notice Creator budgets: backing, fee and quote.
    function creatorBudgets() external view returns (uint256 backing, uint256 fee, uint256 quote) {
        return (_b.backingStock, _b.feeBudget, _b.quoteBudget);
    }

    /// @notice Creator refunds after open: bStock and quote (0 once paid).
    function creatorRefunds() external view returns (uint256 stockRefund, uint256 quoteRefund) {
        return (_p.creatorStockRefund, _p.creatorQuoteRefund);
    }

    /// @notice No escrow withdrawals during this last part of the window (seconds).
    function withdrawLock() external view returns (uint256) {
        return _c.withdrawLock;
    }

    /// @notice True after `open()`.
    function opened() external view returns (bool) {
        return _b.opened;
    }

    /// @notice True only inside `open()`.
    function launching() external view returns (bool) {
        return _b.launching;
    }

    /// @notice Creator's backing budget.
    function backingStock() external view returns (uint256) {
        return _b.backingStock;
    }

    /// @notice bStock this launcher owes to anyone (escrow, budgets, refunds).
    function stockAccounted() external view returns (uint256) {
        return _b.stockAccounted;
    }

    /// @notice Launch fee held because the bStock blocked the fee recipient at open (0 normally).
    function launchFeeOwed() external view returns (uint256) {
        return _b.launchFeeOwed;
    }

    /// @notice The market's contracts and vault (0 before open).
    function market()
        external
        view
        returns (address pool_, address stabilityPool_, address dollarToken_, address leverageToken_, address vault_)
    {
        Opening storage o = _o;
        if (!_b.opened) return (address(0), address(0), address(0), address(0), address(0));
        return (o.pool, o.stabilityPool, o.dollarToken, o.leverageToken, o.vault);
    }

    /// @notice The stored opening record (zero before open).
    function opening() external view returns (Opening memory) {
        return _o;
    }

    /// @notice The settlement pots.
    function pots() external view returns (Pots memory) {
        return _p;
    }

    /// @notice The launch configuration.
    function config() external view returns (LaunchCfg memory) {
        return _c;
    }

    /// @inheritdoc IMarketLauncher
    function vault() external view returns (address) {
        return _b.opened ? _o.vault : address(0);
    }

    /// @inheritdoc IMarketLauncher
    function pool() external view returns (address) {
        return _b.opened ? _o.pool : address(0);
    }

    /// @inheritdoc IMarketLauncher
    function creator() external view returns (address) {
        return _c.creator;
    }

    /// @inheritdoc IMarketLauncher
    function quoteToken() external view returns (address) {
        return _c.quoteToken;
    }

    /// @notice Market value cap requested by the creator (WAD).
    function capacityUsd() external view returns (uint256) {
        return _c.capacityUsd;
    }

    /// @notice NAV of one market token at open (WAD).
    function initialNav() external view returns (uint256) {
        return _c.initialNav;
    }

    /// @notice The launcher factory.
    function factory() external view returns (address) {
        return _c.factory;
    }

    function _predictToken() internal view returns (address) {
        return CloneAddress.predict(_c.s.tokenImpl, _c.salt, _c.hub);
    }
}
