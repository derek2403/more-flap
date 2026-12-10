// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Initializable} from "solady/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {DirectLaunchVaultBase} from "../flap/DirectLaunchVaultBase.sol";
import {IStrategy} from "../flap/IStrategy.sol";
import {ITokenDock} from "../flap/ILaunchVaultSpec.sol";
import {VaultUISchema} from "../flap/IVaultSchemas.sol";

import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";

import {VaultBook} from "./VaultBook.sol";
import {VaultCycleLib} from "./VaultCycleLib.sol";
import {MarketVaultInfo} from "./MarketVaultInfo.sol";
import {MarketVaultSchema} from "./MarketVaultSchema.sol";
import {IFlapTaxToken} from "./interfaces/IFlapTaxToken.sol";
import {ITaxProcessor} from "./interfaces/ITaxProcessor.sol";
import {
    IMarketVault,
    VaultInit,
    VaultState,
    CycleReport,
    VaultMarketInfo,
    VaultAccountInfo
} from "./interfaces/IMarketVault.sol";

/// @title MarketVault
/// @notice One per market token (SPEC-FLAP §7). The LeveragePool's only xSTOCK minter and its operator: holds the
///         market token inventory (Flap Token Dock), releases market tokens 1:1 for xSTOCK it mints and takes them
///         back 1:1 for xSTOCK it redeems, proxies every Vault UI action for `msg.sender` only, and turns tax
///         revenue into sUSD rewards and the market's cushion. Behind a beacon only the Flap Guardian can upgrade.
contract MarketVault is DirectLaunchVaultBase, IStrategy, Initializable, ReentrancyGuardTransient, IMarketVault {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    VaultInit internal _v;
    VaultState internal _s;
    /// @notice The MarketVaultFactory that created this vault.
    address public factory;

    event LeverageDeposited(address indexed account, uint256 stockIn, uint256 tokenOut);
    event LeverageRedeemed(address indexed account, uint256 tokenIn, uint256 stockOut);
    event DollarDeposited(address indexed payer, address indexed account, uint256 stockIn, uint256 sOut);
    event PairExited(address indexed account, uint256 tokenIn, uint256 sBurned, uint256 stockOut, uint256 reserveOut);
    event StepSkipped(uint8 step, bytes reason);
    event Rescued(address indexed token, address indexed to, uint256 amount);

    error WrongToken(address token);
    error WrongReserveAmount(uint256 got, uint256 expected);
    error ReceivedLessThanSent(uint256 received, uint256 sent);
    error AlreadyInitialized();
    error NotFactory();
    error InventoryExhausted(uint256 needed, uint256 available);
    error TaxedTransfer();
    error NotRouter();
    error NotSelf();
    error ZeroAmount();
    error ExceedsExcess();
    error TransferAmountMismatch();
    error ZeroAddress();
    error BadInit();

    constructor() {
        _disableInitializers();
    }

    /// @inheritdoc IMarketVault
    /// @dev By the vault factory inside `newVault`, once. Re-checks the factory's invariants (review fix): every
    ///      contract address set, the tax split sums to 100%, and the launcher's share fits the reserve.
    function initialize(VaultInit calldata v) external initializer {
        if (
            v.taxToken == address(0) || v.launcher == address(0) || v.stock == address(0) || v.wbnb == address(0)
                || v.pool == address(0) || v.stabilityPool == address(0) || v.dollarToken == address(0)
                || v.leverageToken == address(0) || v.registry == address(0) || v.riskConfig == address(0)
                || v.treasury == address(0) || v.flapConfig == address(0) || v.router == address(0)
        ) revert ZeroAddress();
        if (uint256(v.taxMoreBps) + v.taxStakerBps + v.taxCushionBps != 10_000 || v.userX > v.reserve) {
            revert BadInit();
        }
        factory = msg.sender;
        _v = v;
        _s.lastConvertSuccess = uint64(block.timestamp);
    }

    // =====================================================================
    // Flap entry points (SPEC-FLAP §7.3)
    // =====================================================================

    /// @inheritdoc IStrategy
    /// @dev Hub only, once, inside the launch: pulls exactly the reserve, sends `userX` market tokens to the
    ///      launcher, docks the rest as inventory.
    function initializeDistribution(address token, uint256 amount, bytes calldata, bytes32)
        external
        onlyHub
        nonReentrant
    {
        if (token != _v.taxToken) revert WrongToken(token);
        if (amount != _v.reserve) revert WrongReserveAmount(amount, _v.reserve);
        if (_s.distributionInitialized) revert AlreadyInitialized();
        _s.distributionInitialized = true;
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = token.balanceOf(address(this)) - before;
        if (received != amount) revert ReceivedLessThanSent(received, amount);
        token.safeTransfer(_v.launcher, _v.userX);
        uint256 inv = amount - _v.userX;
        _s.inventory = inv;
        if (_v.dockInventory && inv > 0) {
            address dock = _getTokenDockRouter();
            token.safeApprove(dock, inv);
            ITokenDock(dock).deposit(token, inv);
        }
        emit FlapDistributionInitialized(token, amount);
    }

    /// @notice Books native revenue (or the zero-value ping that follows ERC-20 revenue). Never reverts; makes no
    ///         call but a balance read. WBNB unwraps by the vault itself are not revenue.
    receive() external payable {
        if (msg.sender != _v.wbnb) VaultBook.sync(_v, _s);
    }

    /// @notice Books quote revenue (permissionless, idempotent).
    function sync() external nonReentrant {
        VaultBook.sync(_v, _s);
    }

    /// @inheritdoc DirectLaunchVaultBase
    function description() public view override returns (string memory) {
        return MarketVaultInfo.description(_v, _s);
    }

    /// @inheritdoc DirectLaunchVaultBase
    function vaultUISchema() public pure override returns (VaultUISchema memory) {
        return MarketVaultSchema.schema();
    }

    /// @notice Vault spec revision.
    function vaultSpecVersion() public pure returns (string memory) {
        return "pl-v1";
    }

    /// @notice Implementation version.
    function version() public pure returns (string memory) {
        return "1.0.0";
    }

    // =====================================================================
    // User actions (SPEC-FLAP §7.5): act for msg.sender, pay msg.sender
    // =====================================================================

    /// @inheritdoc IMarketVault
    function depositLeverage(uint256 stockIn, uint256 minOut) external nonReentrant returns (uint256 tokenOut) {
        _pullStock(stockIn);
        _v.stock.safeApprove(_v.pool, stockIn);
        tokenOut = ILeveragePool(_v.pool).mintLeverage(stockIn, minOut, address(this));
        _release(msg.sender, tokenOut);
        emit LeverageDeposited(msg.sender, stockIn, tokenOut);
    }

    /// @inheritdoc IMarketVault
    function redeemLeverage(uint256 tokenIn, uint256 minStockOut) external nonReentrant returns (uint256 stockOut) {
        _takeBack(msg.sender, tokenIn);
        (stockOut,) = ILeveragePool(_v.pool).redeemLeverage(tokenIn, minStockOut, msg.sender);
        emit LeverageRedeemed(msg.sender, tokenIn, stockOut);
    }

    /// @notice Mints sUSD with the caller's bStock and stakes it for the caller (the pool's sUSD mint fee, kept
    ///         in the market; staking itself is free).
    /// @param stockIn bStock in.
    /// @param minSOut Smallest sUSD out.
    /// @return sOut sUSD staked.
    function depositDollar(uint256 stockIn, uint256 minSOut) external nonReentrant returns (uint256 sOut) {
        sOut = _depositDollar(msg.sender, stockIn, minSOut);
    }

    /// @inheritdoc IMarketVault
    /// @dev A gift: anyone may stake for `account` with their own bStock.
    function depositDollarFor(address account, uint256 stockIn, uint256 minSOut)
        external
        nonReentrant
        returns (uint256 sOut)
    {
        sOut = _depositDollar(account, stockIn, minSOut);
    }

    /// @notice Withdraws the caller's staked sUSD to the caller.
    /// @param amount sUSD.
    /// @return withdrawn sUSD paid.
    function unstake(uint256 amount) external nonReentrant returns (uint256 withdrawn) {
        withdrawn = IStabilityPool(_v.stabilityPool).withdrawFor(msg.sender, amount);
    }

    /// @notice Queues a delayed withdrawal of the caller's staked sUSD, needed by `unstake` and `pairExit` only
    ///         while MORE's timelock sets a StabilityPool withdrawal delay (default 0) (review fix).
    /// @param amount sUSD.
    function requestUnstake(uint256 amount) external nonReentrant {
        IStabilityPool(_v.stabilityPool).requestWithdrawFor(msg.sender, amount);
    }

    /// @notice Redeems the caller's liquid sUSD (the pool burns it as operator) and pays the caller.
    /// @param sIn sUSD in.
    /// @param minStockOut Smallest bStock out.
    /// @param minReserveOut Smallest reserve out.
    function redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        (stockOut, reserveOut) = ILeveragePool(_v.pool).redeemDollarFor(msg.sender, sIn, minStockOut, minReserveOut);
    }

    /// @notice Unstakes `amount` and redeems what was withdrawn, for the caller.
    /// @param amount sUSD.
    /// @param minStockOut Smallest bStock out.
    /// @param minReserveOut Smallest reserve out.
    function unstakeAndRedeem(uint256 amount, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        uint256 w = IStabilityPool(_v.stabilityPool).withdrawFor(msg.sender, amount);
        (stockOut, reserveOut) = ILeveragePool(_v.pool).redeemDollarFor(msg.sender, w, minStockOut, minReserveOut);
    }

    /// @notice Pays the caller's StabilityPool gains (bStock, sUSD rewards, quote rewards) to the caller.
    function claimYield() external nonReentrant returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut) {
        return IStabilityPool(_v.stabilityPool).claimFor(msg.sender);
    }

    /// @notice Exits market tokens with the matching sUSD (unstaked as needed). Needs no price.
    /// @param tokenIn Market tokens.
    /// @param minStockOut Smallest bStock out.
    /// @param minReserveOut Smallest reserve out.
    function pairExit(uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        return _pairExit(msg.sender, tokenIn, minStockOut, minReserveOut);
    }

    /// @inheritdoc IMarketVault
    /// @dev By Design (SPEC-FLAP §7.13): MarketRouter only; the router passes its own `msg.sender` as `account`.
    function pairExitFor(address account, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        if (msg.sender != _v.router) revert NotRouter();
        return _pairExit(account, tokenIn, minStockOut, minReserveOut);
    }

    // =====================================================================
    // Revenue cycle and cover (SPEC-FLAP §7.6, §7.7)
    // =====================================================================

    /// @notice Dispatches the token's tax, books and splits revenue, pays MORE's share, converts one chunk,
    ///         compounds the cushion, adds staker rewards, stakes the cushion and covers. Permissionless; a failing
    ///         step is skipped and reported (`StepSkipped`), never blocking the others.
    /// @return r What happened.
    function cycle() external nonReentrant returns (CycleReport memory r) {
        // 1. Dispatch (the processor pays this vault through `receive`).
        try IFlapTaxToken(_v.taxToken).taxProcessor() returns (address tp) {
            if (tp != address(0)) {
                try ITaxProcessor(tp).dispatch() {}
                catch (bytes memory e) {
                    _skip(r, 1, e);
                }
            }
        } catch (bytes memory e) {
            _skip(r, 1, e);
        }
        // 2-3. Book and split.
        r.booked = VaultBook.sync(_v, _s);
        r.split = VaultBook.split(_v, _s);
        // 4-9 (10 = staker fallback), each in its own self-call.
        uint8[7] memory order = [4, 5, 10, 6, 7, 8, 9];
        for (uint256 k; k < 7; ++k) {
            uint8 i = order[k];
            try this.cycleStep(i) returns (uint256 a, uint256 b) {
                if (i == 4) r.paidMore = a;
                else if (i == 5) (r.quoteIn, r.stockOut) = (a, b);
                else if (i == 10) r.stakerQuotePaid = a;
                else if (i == 7) r.stakerSusd = a;
                else if (i == 8) r.cushionSusd = a;
                else if (i == 9) r.covered = a + b;
            } catch (bytes memory e) {
                _skip(r, i, e);
            }
        }
    }

    /// @notice One step of `cycle()`. Callable only by this vault (a self-call, so a failing step reverts alone).
    /// @dev By Design (SPEC-FLAP §7.13): self-call only, so each cycle step reverts alone; it gives no admin power,
    ///      and the Guardian gains nothing by calling it (anyone, the Guardian included, runs it through `cycle()`).
    /// @param i Step id (4 pay MORE, 5 convert, 10 fallback, 6 compound, 7 staker rewards, 8 cushion, 9 cover).
    /// @return a First amount of the step.
    /// @return b Second amount of the step.
    function cycleStep(uint8 i) external returns (uint256 a, uint256 b) {
        if (msg.sender != address(this)) revert NotSelf();
        if (i == 4) a = VaultCycleLib.payMore(_v, _s);
        else if (i == 5) (a, b) = VaultCycleLib.convert(_v, _s);
        else if (i == 10) a = VaultCycleLib.fallbackPay(_v, _s);
        else if (i == 6) (a, b,) = VaultCycleLib.compound(_v, _s);
        else if (i == 7) a = VaultCycleLib.stakerRewards(_v, _s);
        else if (i == 8) a = VaultCycleLib.cushionStake(_v, _s);
        else if (i == 9) (a, b) = VaultCycleLib.cover(_v, _s);
    }

    /// @notice While backing is under 100%: donates pending cushion bStock, then retires staked cushion sUSD.
    ///         Permissionless. Reverts `StalePrice` without a fresh price.
    /// @return donated bStock donated.
    /// @return retired sUSD retired.
    function cover() external nonReentrant returns (uint256 donated, uint256 retired) {
        return VaultCycleLib.cover(_v, _s);
    }

    /// @notice Moves stray tokens out. Flap Guardian only; never the inventory, the booked quote, pending bStock,
    ///         xSTOCK or sUSD.
    /// @param asset Token (address(0) = native).
    /// @param to Recipient.
    /// @param amount Amount.
    function rescue(address asset, address to, uint256 amount) external onlyGuardian nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (asset == _v.leverageToken || asset == _v.dollarToken) revert ExceedsExcess();
        uint256 bal = asset == address(0) ? address(this).balance : asset.balanceOf(address(this));
        uint256 owed;
        if (asset == _v.taxToken) {
            uint256 docked = _v.dockInventory ? ITokenDock(_getTokenDockRouter()).balanceOf(asset, address(this)) : 0;
            owed = _s.inventory > docked ? _s.inventory - docked : 0;
        } else if (asset == _v.quoteToken) {
            owed = _s.accountedQuote;
        } else if (asset == _v.stock) {
            owed = _s.pendingStakerStock + _s.pendingCushionStock;
        }
        if (bal < owed + amount) revert ExceedsExcess();
        if (asset == address(0)) SafeTransferLib.forceSafeTransferETH(to, amount);
        else asset.safeTransfer(to, amount);
        emit Rescued(asset, to, amount);
    }

    // =====================================================================
    // Internals
    // =====================================================================

    function _skip(CycleReport memory r, uint8 i, bytes memory e) internal {
        r.skippedMask |= uint16(1) << i;
        emit StepSkipped(i, e);
    }

    function _depositDollar(address account, uint256 stockIn, uint256 minSOut) internal returns (uint256 sOut) {
        if (account == address(0)) revert ZeroAddress();
        _pullStock(stockIn);
        _v.stock.safeApprove(_v.pool, stockIn);
        sOut = ILeveragePool(_v.pool).mintDollarAndStake(stockIn, minSOut, account);
        emit DollarDeposited(msg.sender, account, stockIn, sOut);
    }

    function _pairExit(address account, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
        internal
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        if (tokenIn == 0) revert ZeroAmount();
        _unstakeForPair(account, tokenIn);
        _takeBack(msg.sender, tokenIn);
        (sBurned, stockOut, reserveOut) =
            ILeveragePool(_v.pool).redeemPair(tokenIn, account, minStockOut, minReserveOut, account);
        emit PairExited(account, tokenIn, sBurned, stockOut, reserveOut);
    }

    /// @dev Accrues, then unstakes what `account` lacks of the sUSD a pair exit of `tokenIn` burns.
    function _unstakeForPair(address account, uint256 tokenIn) internal {
        ILeveragePool(_v.pool).accrue();
        uint256 sIn = tokenIn.mulDivUp(_v.dollarToken.totalSupply(), _v.leverageToken.totalSupply());
        uint256 liquid = _v.dollarToken.balanceOf(account);
        if (liquid < sIn) IStabilityPool(_v.stabilityPool).withdrawFor(account, sIn - liquid);
    }

    /// @dev Pulls exactly `amount` bStock from the caller (balance delta).
    function _pullStock(uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        address stk = _v.stock;
        uint256 before = stk.balanceOf(address(this));
        stk.safeTransferFrom(msg.sender, address(this), amount);
        if (stk.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
    }

    /// @dev Releases `amount` market tokens from the inventory to `to` (dock withdrawals are never gated).
    function _release(address to, uint256 amount) internal {
        uint256 inv = _s.inventory;
        if (amount > inv) revert InventoryExhausted(amount, inv);
        _s.inventory = inv - amount;
        address t = _v.taxToken;
        if (_v.dockInventory) ITokenDock(_getTokenDockRouter()).withdraw(t, amount, to);
        else t.safeTransfer(to, amount);
    }

    /// @dev Takes `amount` market tokens back from `from` into the inventory; any taxed transfer reverts.
    function _takeBack(address from, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        address t = _v.taxToken;
        uint256 before = t.balanceOf(address(this));
        t.safeTransferFrom(from, address(this), amount);
        if (t.balanceOf(address(this)) - before != amount) revert TaxedTransfer();
        _s.inventory += amount;
        if (_v.dockInventory) {
            address dock = _getTokenDockRouter();
            t.safeApprove(dock, amount);
            ITokenDock(dock).deposit(t, amount);
        }
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }

    // =====================================================================
    // Views (SPEC-FLAP §7.8)
    // =====================================================================

    /// @notice Market tokens held for future mints (accounting; donations are ignored).
    function inventory() external view returns (uint256) {
        return _s.inventory;
    }

    /// @notice totalSupply - inventory (= xSTOCK supply).
    function circulating() external view returns (uint256) {
        return _v.totalSupply - _s.inventory;
    }

    /// @notice The cushion: the vault's staked sUSD and its pending bStock.
    function cushion() external view returns (uint256 staked, uint256 pendingStock) {
        return (IStabilityPool(_v.stabilityPool).depositOf(address(this)), _s.pendingCushionStock);
    }

    /// @notice Effective tax split now: MORE's share can only fall; any cut goes to stakers.
    function taxSplit() external view returns (uint16 more, uint16 staker, uint16 cushion_) {
        uint256 m = VaultBook.moreBps(_v);
        return (uint16(m), uint16(uint256(_v.taxStakerBps) + _v.taxMoreBps - m), _v.taxCushionBps);
    }

    /// @notice Revenue waiting in each bucket.
    function pendingRevenue()
        external
        view
        returns (
            uint256 unsplit,
            uint256 more,
            uint256 stakerQuote,
            uint256 cushionQuote,
            uint256 stakerStock,
            uint256 cushionStock
        )
    {
        VaultState storage s = _s;
        return (
            s.unsplitQuote,
            s.pendingMoreQuote,
            s.pendingStakerQuote,
            s.pendingCushionQuote,
            s.pendingStakerStock,
            s.pendingCushionStock
        );
    }

    /// @notice Market overview for the Vault UI.
    function marketInfo() external view returns (VaultMarketInfo memory) {
        return MarketVaultInfo.marketInfo(_v, _s);
    }

    /// @notice One account's position.
    /// @param account The account.
    function accountInfo(address account) external view returns (VaultAccountInfo memory) {
        return MarketVaultInfo.accountInfo(_v, account);
    }

    /// @notice The settings set at creation.
    function config() external view returns (VaultInit memory) {
        return _v;
    }

    /// @notice The full accounting.
    function accounting() external view returns (VaultState memory) {
        return _s;
    }

    /// @notice Quote balance already booked (balance-delta baseline).
    function accountedQuote() external view returns (uint256) {
        return _s.accountedQuote;
    }

    /// @inheritdoc IMarketVault
    function taxToken() external view returns (address) {
        return _v.taxToken;
    }

    /// @inheritdoc IMarketVault
    function stock() external view returns (address) {
        return _v.stock;
    }

    /// @notice The market's LeveragePool.
    function pool() external view returns (address) {
        return _v.pool;
    }

    /// @notice The market's StabilityPool.
    function stabilityPool() external view returns (address) {
        return _v.stabilityPool;
    }

    /// @notice The market's sUSD.
    function dollarToken() external view returns (address) {
        return _v.dollarToken;
    }

    /// @notice The market's xSTOCK.
    function leverageToken() external view returns (address) {
        return _v.leverageToken;
    }

    /// @notice The launcher that opened the market.
    function launcher() external view returns (address) {
        return _v.launcher;
    }

    /// @notice The pool quote (address(0) = native).
    function quoteToken() external view returns (address) {
        return _v.quoteToken;
    }
}
