// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Initializable} from "solady/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {LauncherBase} from "../flap/LauncherBase.sol";
import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../flap/Distribution.sol";
import {LauncherDescription} from "../flap/LauncherHelper.sol";
import {LaunchExtensionHelper} from "../flap/LaunchExtensionHelper.sol";

import {ITreasury} from "../interfaces/ITreasury.sol";
import {IPortalReads, GraduationFloorParams, GraduationFloorResultV2} from "./interfaces/IPortalReads.sol";
import {ICoinLauncher} from "./interfaces/ICoinLauncher.sol";
import {ICoinLauncherFactory} from "./interfaces/ICoinLauncherFactory.sol";
import {ICoinVaultFactory} from "./interfaces/ICoinVaultFactory.sol";
import "./CoinTypes.sol";

/// @title CoinLauncher
/// @notice One launch of the MORE platform coin (SPEC-V2 §4.3): a fixed-price lot sale in BNB, then
///         `Portal.launchTaxTokenV2` with the whole raise as the pool's quote. Deployed by the CoinLauncherFactory as
///         an ERC-1967 beacon proxy; only the Flap Guardian can upgrade the beacon. `claim()` and `refund()` are
///         never paused, and only Flap's salt-lock fee is lost when a sale fails.
contract CoinLauncher is LauncherBase, Initializable, ReentrancyGuardTransient, ICoinLauncher {
    using SafeTransferLib for address;

    /// @dev Flap's launch kind of a plain tax token in a V2 pool: the only one.
    uint8 internal constant LAUNCH_KIND = uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX);
    uint256 internal constant WAD = 1e18;
    uint256 internal constant BPS = 10_000;

    CoinConfig internal _c;
    address internal _factory;
    address internal _creator;
    address internal _hub;
    address internal _guardian;
    address internal _vaultFactory;
    address internal _treasury;
    address internal _token;

    LauncherState internal _state;
    bool internal _launching;
    address internal _coin;
    address internal _vault;

    uint256 internal _deadline;
    uint256 internal _lotsSold;
    uint256 internal _poolToken;
    uint256 internal _presaleTokens;
    uint256 internal _tokensPerLot;
    uint256 internal _raise;
    /// @dev BNB the launcher owes: sold lots before launch, unrefunded lots after a failure or cancel.
    uint256 internal _owedBnb;
    /// @dev Coin the launcher owes: unclaimed lots after launch.
    uint256 internal _owedCoin;

    mapping(address => uint256) internal _lots;
    /// @dev True once the account's coin was paid (Launched) or its BNB was refunded (Failed, Cancelled).
    mapping(address => bool) internal _settled;

    constructor() {
        _disableInitializers();
    }

    // =====================================================================
    // Setup
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    /// @dev The factory deploys and initializes in one call. Locks the Flap salt from this launcher with exactly
    ///      `SALT_LOCK_FEE()` (never hard-coded): a lock taken by the factory would make the launch revert.
    function initialize(address creator_, CoinConfig calldata c) external payable initializer {
        ICoinLauncherFactory f = ICoinLauncherFactory(msg.sender);
        _factory = msg.sender;
        _creator = creator_;
        address hub_ = f.hub();
        _hub = hub_;
        _guardian = f.guardian();
        _vaultFactory = f.vaultFactory();
        _treasury = f.treasury();
        _token = f.predictTokenAddress(c.salt);
        _c = c;

        uint256 poolToken_ = c.totalSupply * c.poolBps / BPS;
        uint256 presale = c.totalSupply * c.presaleBps / BPS;
        _poolToken = poolToken_;
        _presaleTokens = presale;
        _tokensPerLot = presale / c.lotCount;
        _raise = c.lotCount * c.lotPrice;
        _deadline = block.timestamp + c.saleDuration;

        uint256 fee = IPortal(hub_).SALT_LOCK_FEE();
        if (msg.value != fee) revert BadValue(msg.value, fee);
        IPortal(hub_).lockSalt{value: fee}(c.salt, LAUNCH_KIND);
    }

    // =====================================================================
    // Sale
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    function buyLots(uint32 n) external payable nonReentrant {
        _buy(n);
    }

    /// @inheritdoc ICoinLauncher
    function buyLot() external payable nonReentrant {
        _buy(1);
    }

    function _buy(uint256 n) internal {
        if (_state != LauncherState.Sale) revert WrongState(_state);
        if (block.timestamp >= _deadline) revert SaleEnded();
        if (n == 0) revert ZeroLots();
        uint256 left = _c.lotCount - _lotsSold;
        if (n > left) revert NoLotsLeft(n, left);
        uint256 total = _lots[msg.sender] + n;
        uint256 limit = _c.maxLotsPerWallet;
        if (limit != 0 && total > limit) revert WalletLimit(total, limit);
        uint256 cost = n * _c.lotPrice;
        if (msg.value != cost) revert BadValue(msg.value, cost);
        _lots[msg.sender] = total;
        _lotsSold += n;
        _owedBnb += cost;
        emit LotsBought(msg.sender, n, cost, _lotsSold);
    }

    // =====================================================================
    // Launch
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    /// @dev Last step of the sale: the floor is checked again with the Portal's own view, the coin is created with
    ///      the raise as exact native value, then the token, the vault and this launcher's coin balance are checked.
    function launch() external nonReentrant {
        if (_state != LauncherState.Sale) revert WrongState(_state);
        if (_lotsSold != _c.lotCount) revert NotSoldOut();
        if (block.timestamp >= _deadline + LAUNCH_GRACE) revert LaunchWindowOver();
        (bool ok, uint256 quoteUsd, uint256 requiredUsd) = _floor();
        if (!ok) revert FloorNotMet(quoteUsd, requiredUsd);

        uint256 raise_ = _raise;
        _owedBnb = 0;
        _launching = true;
        (address t, address flapPool) =
            IPortal(_hub).launchTaxTokenV2{value: raise_}(_params(), _distribution(), _noBuy());
        _launching = false;

        address expected = _token;
        if (t != expected) revert TokenMismatch(t, expected);
        address expectedVault = ICoinVaultFactory(_vaultFactory).predictVault(t);
        (address v, address vf) = IPortal(_hub).getLaunchVault(t);
        if (v != expectedVault) revert VaultMismatch(v, expectedVault);
        if (vf != _vaultFactory) revert VaultMismatch(vf, _vaultFactory);
        uint256 bal = t.balanceOf(address(this));
        if (bal != _presaleTokens) revert PresaleBalanceMismatch(bal, _presaleTokens);

        _state = LauncherState.Launched;
        _coin = t;
        _vault = v;
        _owedCoin = bal;
        emit Launched(t, flapPool, v, raise_);
    }

    function _params() internal view returns (IPortalTypes.CreateTaxTokenParams memory p) {
        CoinConfig storage c = _c;
        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: VAULT_SLOT_BPS,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({vaultFactory: _vaultFactory, vaultData: abi.encode(address(this))})
            )
        });
        p.name = c.name;
        p.symbol = c.symbol;
        p.meta = c.meta;
        p.totalSupply = c.totalSupply;
        p.salt = c.salt;
        p.quoteToken = address(0);
        p.poolQuote = _raise;
        p.poolToken = _poolToken;
        p.buyTaxRate = c.taxBps;
        p.sellTaxRate = c.taxBps;
        p.taxDuration = type(uint32).max;
        p.feeConfigs = fees;
        p.exemptAddrs = new address[](0);
        (p.extensionID, p.extensionData) = LaunchExtensionHelper.encodeCreator(_creator);
        p.commissionReceiver = ITreasury(_treasury).feeRecipient();
    }

    function _distribution() internal view returns (Distribution memory) {
        return Distribution({
            target: DistributionTarget.VAULT,
            strategy: address(0),
            amount: uint128(_c.totalSupply - _poolToken),
            configData: ""
        });
    }

    function _noBuy() internal pure returns (IPortalTypes.CreatorBuyParams memory) {
        return IPortalTypes.CreatorBuyParams({minOutputAmount: 0, permitData: ""});
    }

    /// @dev Flap's creation floor for the raise as the Portal reads it for this launcher (the multiplier applied is
    ///      the vault factory's if enabled, else the launcher factory's, else 1x).
    function _floor() internal view returns (bool ok, uint256 quoteUsd, uint256 requiredUsd) {
        (bool enabled, uint256 price) = IPortalReads(_hub).launchQuoteConfig(LAUNCH_KIND, address(0));
        GraduationFloorResultV2 memory r = IPortalReads(_hub)
            .graduationFloorV2ForLauncher(
                GraduationFloorParams({
                    quoteToken: address(0),
                    quotePriceUsd: enabled ? price : 0,
                    poolQuote: _raise,
                    poolToken: _poolToken,
                    totalSupply: _c.totalSupply,
                    vaultFactory: _vaultFactory
                }),
                address(this)
            );
        return (enabled && price != 0 && r.meetsCreateFloor, r.quoteUsdWad, r.createFloorUsdWad);
    }

    // =====================================================================
    // Claim and refund (never paused)
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    function claim() external nonReentrant {
        _claim(msg.sender);
    }

    /// @inheritdoc ICoinLauncher
    function claimFor(address buyer) external nonReentrant {
        _claim(buyer);
    }

    function _claim(address buyer) internal {
        if (_state != LauncherState.Launched) revert WrongState(_state);
        uint256 lots = _lots[buyer];
        if (lots == 0 || _settled[buyer]) revert NothingToClaim();
        _settled[buyer] = true;
        uint256 amount = lots * _tokensPerLot;
        _owedCoin -= amount;
        _coin.safeTransfer(buyer, amount);
        emit Claimed(buyer, buyer, lots, amount);
    }

    /// @inheritdoc ICoinLauncher
    function refund() external nonReentrant {
        LauncherState s = _state;
        if (s != LauncherState.Failed && s != LauncherState.Cancelled) revert WrongState(s);
        uint256 lots = _lots[msg.sender];
        if (lots == 0 || _settled[msg.sender]) revert NothingToRefund();
        _settled[msg.sender] = true;
        uint256 amount = lots * _c.lotPrice;
        _owedBnb -= amount;
        SafeTransferLib.forceSafeTransferETH(msg.sender, amount);
        emit Refunded(msg.sender, amount);
    }

    // =====================================================================
    // End of the sale
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    function fail() external nonReentrant {
        if (_state != LauncherState.Sale) revert WrongState(_state);
        if (_lotsSold < _c.lotCount) {
            if (block.timestamp < _deadline) revert SaleNotEnded();
        } else if (block.timestamp < _deadline + LAUNCH_GRACE) {
            revert GracePending();
        }
        _state = LauncherState.Failed;
        emit SaleFailed(_lotsSold);
    }

    /// @inheritdoc ICoinLauncher
    /// @dev The salt lock fee is not refundable. The creator cannot cancel once every lot is sold; the Guardian can.
    function cancel() external nonReentrant {
        if (msg.sender != _creator && msg.sender != _guardian) revert NotAuthorized();
        if (_state != LauncherState.Sale) revert WrongState(_state);
        if (msg.sender != _guardian && _lotsSold == _c.lotCount) revert SoldOut();
        _state = LauncherState.Cancelled;
        emit SaleCancelled(msg.sender);
    }

    /// @inheritdoc ICoinLauncher
    /// @dev Guardian only. Never takes BNB or coin below what buyers are owed.
    function rescue(address asset, address to, uint256 amount) external onlyGuardian nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        uint256 bal;
        uint256 owed;
        if (asset == address(0)) {
            bal = address(this).balance;
            owed = _owedBnb;
        } else {
            bal = asset.balanceOf(address(this));
            if (asset == _coin) owed = _owedCoin;
        }
        if (bal < owed + amount) revert RescueOwed();
        if (asset == address(0)) SafeTransferLib.forceSafeTransferETH(to, amount);
        else asset.safeTransfer(to, amount);
        emit Rescued(asset, to, amount);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc ICoinLauncher
    function launchTerms() external view returns (LaunchTerms memory t) {
        if (!_launching) revert NotLaunching();
        t = LaunchTerms({
            token: _token,
            vault: ICoinVaultFactory(_vaultFactory).predictVault(_token),
            totalSupply: _c.totalSupply,
            poolToken: _poolToken,
            presaleTokens: _presaleTokens,
            reserveTokens: _c.totalSupply - _poolToken - _presaleTokens,
            rewardDuration: _c.rewardDuration,
            taxBps: _c.taxBps
        });
    }

    /// @inheritdoc ICoinLauncher
    function state() external view returns (LauncherState) {
        return _state;
    }

    /// @inheritdoc ICoinLauncher
    function saleInfo() external view returns (SaleInfo memory i) {
        i.state = _state;
        i.lotsSold = _lotsSold;
        i.lotCount = _c.lotCount;
        i.lotPrice = _c.lotPrice;
        i.maxLotsPerWallet = _c.maxLotsPerWallet;
        i.deadline = _deadline;
        i.launchDeadline = _deadline + LAUNCH_GRACE;
        i.tokensPerLot = _tokensPerLot;
        i.raise = _raise;
        i.coin = _coin;
        i.launchable = _launchable();
    }

    function _launchable() internal view returns (bool) {
        if (_state != LauncherState.Sale || _lotsSold != _c.lotCount) return false;
        if (block.timestamp >= _deadline + LAUNCH_GRACE) return false;
        try this.floorPasses() returns (bool ok) {
            return ok;
        } catch {
            return false;
        }
    }

    /// @notice Whether Flap's creation floor passes for the raise now. Helper of `saleInfo()`; view only.
    function floorPasses() external view returns (bool ok) {
        (ok,,) = _floor();
    }

    /// @inheritdoc ICoinLauncher
    function accountInfo(address account) external view returns (AccountInfo memory i) {
        uint256 lots = _lots[account];
        bool settled = _settled[account];
        i.lots = lots;
        LauncherState s = _state;
        i.claimed = settled && s == LauncherState.Launched;
        if (s == LauncherState.Launched && !settled) i.claimable = lots * _tokensPerLot;
        if ((s == LauncherState.Failed || s == LauncherState.Cancelled) && !settled) {
            i.refundable = lots * _c.lotPrice;
        }
    }

    /// @inheritdoc ICoinLauncher
    function config() external view returns (CoinConfig memory) {
        return _c;
    }

    /// @inheritdoc ICoinLauncher
    function factory() external view returns (address) {
        return _factory;
    }

    /// @inheritdoc ICoinLauncher
    function creator() external view returns (address) {
        return _creator;
    }

    /// @inheritdoc ICoinLauncher
    function expectedToken() external view returns (address) {
        return _token;
    }

    /// @inheritdoc ICoinLauncher
    function coin() external view returns (address) {
        return _coin;
    }

    /// @inheritdoc ICoinLauncher
    function vault() external view returns (address) {
        return _vault;
    }

    /// @inheritdoc ICoinLauncher
    function lotsSold() external view returns (uint256) {
        return _lotsSold;
    }

    /// @inheritdoc ICoinLauncher
    function tokensPerLot() external view returns (uint256) {
        return _tokensPerLot;
    }

    /// @inheritdoc ICoinLauncher
    function presaleTokens() external view returns (uint256) {
        return _presaleTokens;
    }

    /// @inheritdoc ICoinLauncher
    function poolToken() external view returns (uint256) {
        return _poolToken;
    }

    /// @inheritdoc ICoinLauncher
    function deadline() external view returns (uint256) {
        return _deadline;
    }

    /// @notice Lots `account` holds (zero-argument-free read for the Mini App).
    /// @param account The buyer.
    function lotsOf(address account) external view returns (uint256) {
        return _lots[account];
    }

    // =====================================================================
    // Flap
    // =====================================================================

    function _description() internal view override returns (LauncherDescription memory d) {
        d = LauncherDescription({
            name: _c.name,
            symbol: _c.symbol,
            quoteToken: address(0),
            targetRaise: _raise,
            poolTokenRatio: _c.poolBps * WAD / BPS,
            titleZh: unicode"MORE 平台币首发",
            titleEn: "MORE platform coin sale",
            summaryZh: unicode"按固定价格以 BNB 认购份额。全部售出后创建代币，募集的 BNB 全部进入流动性池。未售罄则全额退款。",
            summaryEn: "Buy fixed-price lots with BNB. When every lot is sold the coin is created and all the BNB raised becomes the pool's quote. If the sale does not sell out, everyone is refunded in full."
        });
    }

    function _getHub() internal view override returns (address) {
        return _hub;
    }

    function _getGuardian() internal view override returns (address) {
        return _guardian;
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }

    /// @dev Only the launch's Portal call and refunds move BNB; plain transfers are refused so nothing is stranded.
    receive() external payable {
        revert BadValue(msg.value, 0);
    }
}
