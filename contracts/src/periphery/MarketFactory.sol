// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {TradingFees} from "../libraries/TradingFees.sol";

import {LibString} from "solady/utils/LibString.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";

import {MoreAuth} from "../core/MoreAuth.sol";
import {OracleLib} from "../libraries/OracleLib.sol";
import {Tier, StockConfig, MarketParams, PoolState} from "../core/MoreTypes.sol";
import {IMarketFactory} from "./interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";

/// @title MarketFactory
/// @notice Opens MORE's markets for anyone who locks the platform coin, and closes them (SPEC-V2 §8 and §9). The
///         timelock registers it at the registry as the only creator and as the `closer`. A market is created with
///         `leverageOpen = true`, bound with no minter and the gateway as operator, and seeded with the caller's stock.
///         The stake is locked while the market is live, earns nothing and is never slashed; it returns to the creator
///         at settlement or when someone takes the market over. Nothing but stakes stays in this contract.
contract MarketFactory is IMarketFactory, MoreAuth, ReentrancyGuardTransient {
    using SafeTransferLib for address;

    // Bounds of the settings (SPEC-V2 §8).
    uint256 public constant MIN_LAUNCH_STAKE = 100_000e18;
    uint256 public constant MAX_LAUNCH_STAKE = 1e27;
    uint256 public constant MIN_CLOSE_NOTICE = 1 days;
    uint256 public constant MAX_CLOSE_NOTICE = 30 days;
    uint256 public constant MIN_BROKEN_NOTICE = 1 hours;
    uint256 public constant MAX_BROKEN_NOTICE = 7 days;
    uint256 public constant MAX_INACTIVE_VALUE = 1_000_000e18;
    uint256 public constant MIN_INACTIVE_PERIOD = 1 days;
    uint256 public constant MAX_INACTIVE_PERIOD = 90 days;
    uint256 public constant MIN_STALE_PERIOD = 3 days;
    uint256 public constant MAX_STALE_PERIOD = 90 days;
    uint256 public constant MIN_UNDERBACKED_PERIOD = 1 hours;
    uint256 public constant MAX_UNDERBACKED_PERIOD = 30 days;
    /// @inheritdoc IMarketFactory
    uint256 public constant FEE_NOTICE_WINDOW = 7 days;

    /// @dev NAV of one xSTOCK at opening, WAD.
    uint256 internal constant OPENING_NAV = 1e18;

    /// @inheritdoc IMarketFactory
    address public immutable registry;
    /// @inheritdoc IMarketFactory
    address public immutable gateway;
    /// @inheritdoc IMarketFactory
    address public immutable coin;
    /// @inheritdoc IMarketFactory
    address public immutable settlementVault;
    /// @inheritdoc IMarketFactory
    address public immutable riskConfig;
    /// @inheritdoc IMarketFactory
    address public immutable lens;

    /// @inheritdoc IMarketFactory
    uint256 public launchStake = 1_000_000e18;
    /// @inheritdoc IMarketFactory
    uint256 public closeNotice = 7 days;
    /// @inheritdoc IMarketFactory
    uint256 public brokenNotice = 1 days;
    /// @inheritdoc IMarketFactory
    uint256 public inactiveValueUsd = 1000e18;
    /// @inheritdoc IMarketFactory
    uint256 public inactivePeriod = 14 days;
    /// @inheritdoc IMarketFactory
    uint256 public staleFeedPeriod = 14 days;
    /// @inheritdoc IMarketFactory
    uint256 public underbackedPeriod = 1 days;
    /// @inheritdoc IMarketFactory
    uint256 public slotStepBps = 2500;

    /// @inheritdoc IMarketFactory
    uint256 public nonce;
    /// @inheritdoc IMarketFactory
    uint256 public totalStaked;
    /// @inheritdoc IMarketFactory
    uint256 public totalOwed;
    /// @inheritdoc IMarketFactory
    mapping(address account => uint256 amount) public owed;
    /// @inheritdoc IMarketFactory
    mapping(address => address) public lastCreated;

    function marketOf(address stock, Tier tier) external view returns (address) {
        return IMarketRegistry(registry).latestPool(stock, tier, address(this));
    }

    mapping(address pool => Market) internal _markets;

    /// @dev What the closing conditions read from the pool (the same `state()` the lens reads).
    struct Conds {
        bool inactive;
        bool underbacked;
        bool delisted;
        bool stale;
        uint256 value;
        uint256 supply;
        uint256 age;
    }

    modifier onlyTimelockOrGuardian() {
        if (msg.sender != guardian) _onlyTimelock();
        _;
    }

    /// @param registry_ The MarketRegistry (this factory must be a creator and the closer there).
    /// @param gateway_ The MoreGateway bound as every market's operator.
    /// @param coin_ The platform coin: the stake token and the extra reward token of every market.
    /// @param settlementVault_ The SettlementVault that receives settled markets.
    /// @param riskConfig_ The RiskConfig.
    /// @param lens_ The MarketLens (for front ends that ask which lens this factory is paired with).
    /// @param timelock_ MORE timelock (see MoreAuth).
    /// @param guardian_ Flap Guardian.
    /// @param pauser_ MORE multisig.
    constructor(
        address registry_,
        address gateway_,
        address coin_,
        address settlementVault_,
        address riskConfig_,
        address lens_,
        address timelock_,
        address guardian_,
        address pauser_
    ) MoreAuth(timelock_, guardian_, pauser_) {
        if (
            registry_ == address(0) || gateway_ == address(0) || coin_ == address(0) || settlementVault_ == address(0)
                || riskConfig_ == address(0) || lens_ == address(0)
        ) revert ZeroAddress();
        registry = registry_;
        gateway = gateway_;
        coin = coin_;
        settlementVault = settlementVault_;
        riskConfig = riskConfig_;
        lens = lens_;
    }

    // =====================================================================
    // Opening
    // =====================================================================

    struct Options {
        uint8 buyGap;
        uint8 sellGap;
        uint8 fee;
        uint8 staker;
        uint8 strength;
        uint8 target;
    }

    struct Notice {
        uint8 next;
        uint64 at;
    }
    mapping(address => Notice) public feeNotice;
    mapping(address => uint8) public pendingStaker;
    error InvalidTerms();
    error OpeningTooSmall();
    event TermsChosen(address indexed pool, uint8 buyGap, uint8 sellGap, uint8 fee);
    event FeeNotice(address indexed pool, uint8 fee, uint8 staker, uint64 effectiveAt);

    function openingInfo(address stock) external view returns (uint256 price, uint256 capacity, uint64 ceiling) {
        IRiskConfig rc = IRiskConfig(riskConfig);
        StockConfig memory cfg = rc.config(stock);
        (price,) = OracleLib.readFresh(cfg, stock, cfg.mintMaxAge);
        return (price, IMarketRegistry(registry).stockRoom(stock, address(0)), rc.effectiveCeiling(stock));
    }

    /// @notice Set the two leverage triggers in hundredths. Zero for both fee fields selects standard fees.
    function createRange(
        address stock,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        uint8 lower,
        uint8 upper,
        uint8 commission,
        uint8 staker,
        uint8 strength,
        uint8 target
    ) external nonReentrant returns (address pool) {
        if (lower == 0 || (staker == 0 && commission != 0)) revert InvalidTerms();
        pool = _open(
            stock,
            Tier.Range,
            leverageStock,
            dollarStock,
            minXOut,
            Options(lower, upper, commission, staker, strength, target)
        );
    }

    function createConfiguredMarket(
        address stock,
        Tier tier,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee
    ) external nonReentrant returns (address pool) {
        return _configured(stock, tier, leverageStock, dollarStock, minXOut, buyGap, sellGap, fee, 15);
    }

    function createWithFees(
        address stock,
        Tier tier,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee,
        uint8 staker
    ) external nonReentrant returns (address pool) {
        return _configured(stock, tier, leverageStock, dollarStock, minXOut, buyGap, sellGap, fee, staker);
    }

    function _configured(
        address stock,
        Tier tier,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee,
        uint8 staker
    ) private returns (address pool) {
        if (buyGap < 5 || buyGap > 15 || sellGap < 5 || sellGap > 10 || !TradingFees.valid(staker, fee, 10)) revert InvalidTerms();
        pool = _open(stock, tier, leverageStock, dollarStock, minXOut, Options(buyGap, sellGap, fee, staker, 0, 0));
        emit TermsChosen(pool, buyGap, sellGap, fee);
    }

    /// @dev Forward only fresh funds from the creator. Never spend a bond or an owed refund.
    function fundCampaign(address pool, uint256 amount, uint64 duration) external nonReentrant {
        Market storage m = _market(pool);
        if (m.creator != msg.sender || m.state != State.Live) revert InvalidTerms();
        address sp = ILeveragePool(pool).stabilityPool();
        uint256 before = coin.balanceOf(address(this));
        _pullStake(msg.sender, amount);
        coin.safeApprove(sp, amount);
        IStabilityPool(sp).startCampaign(amount, duration);
        coin.safeApprove(sp, 0);
        if (coin.balanceOf(address(this)) != before) revert TransferAmountMismatch();
    }

    function changeFee(address pool, uint8 fee) external nonReentrant {
        (uint16 staker,) = IMarketRegistry(registry).tradeFee(pool, true);
        _change(pool, fee, uint8(staker));
    }

    function changeFees(address pool, uint8 fee, uint8 staker) external nonReentrant {
        _change(pool, fee, staker);
    }

    function _change(address pool, uint8 fee, uint8 staker) private {
        Market storage m = _market(pool);
        if (m.creator != msg.sender) revert NotMarketCreator();
        IMarketRegistry reg = IMarketRegistry(registry);
        (bool configured, uint8 current) = reg.creatorFee(pool);
        if (!configured || m.state != State.Live || !TradingFees.valid(staker, fee, reg.platformFee(pool))) {
            revert InvalidTerms();
        }
        (uint16 previous,) = reg.tradeFee(pool, true);
        if (fee <= current && staker >= previous && fee + staker <= current + previous) {
            delete feeNotice[pool];
            delete pendingStaker[pool];
            reg.updateMarketFees(pool, fee, staker);
            emit FeeNotice(pool, fee, staker, 0);
        } else {
            uint64 at = uint64(block.timestamp + 7 days);
            feeNotice[pool] = Notice(fee, at);
            pendingStaker[pool] = staker;
            emit FeeNotice(pool, fee, staker, at);
        }
    }

    /// @inheritdoc IMarketFactory
    function applyFee(address pool) external nonReentrant {
        Notice memory pending = feeNotice[pool];
        if (_market(pool).state != State.Live || pending.at == 0 || block.timestamp < pending.at) {
            revert InvalidTerms();
        }
        if (block.timestamp > pending.at + FEE_NOTICE_WINDOW) revert FeeNoticeExpired();
        uint8 staker = pendingStaker[pool];
        IMarketRegistry reg = IMarketRegistry(registry);
        if (!TradingFees.valid(staker, pending.next, reg.platformFee(pool))) revert FeeNoticeInvalid();
        delete feeNotice[pool];
        delete pendingStaker[pool];
        reg.updateMarketFees(pool, pending.next, staker);
        emit FeeNotice(pool, pending.next, staker, 0);
    }

    /// @inheritdoc IMarketFactory
    function createMarket(address stock, Tier tier, uint256 leverageStock, uint256 dollarStock, uint256 minXOut)
        external
        nonReentrant
        returns (address pool)
    {
        return _open(stock, tier, leverageStock, dollarStock, minXOut, Options(0, 0, 0, 0, 0, 0));
    }

    function _open(
        address stock,
        Tier tier,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        Options memory opt
    ) internal returns (address pool) {
        if (tier == Tier.Range && opt.buyGap < 105) revert InvalidTerms();
        // A replaced closer must not open pools it could never close.
        if (IMarketRegistry(registry).closer() != address(this)) revert IMarketRegistry.NotCloser();

        uint256 stake = stakeFor(stock);
        _pullStake(msg.sender, stake);
        pool = _create(stock, tier, opt);
        _markets[pool] = Market({
            creator: msg.sender,
            state: State.Live,
            reason: CloseReason.None,
            stake: stake,
            stock: stock,
            tier: tier,
            closingAt: 0,
            settleAfter: 0,
            inactiveSince: 0,
            underbackedSince: 0
        });
        lastCreated[msg.sender] = pool;
        totalStaked += stake;

        (uint256 xOut, uint256 sOut) = _seed(pool, stock, leverageStock, dollarStock, minXOut);
        if (ILeveragePool(pool).state().valueUsd < 1000e18) revert OpeningTooSmall();
        emit MarketCreated(pool, stock, tier, msg.sender, stake, leverageStock, dollarStock, xOut, sOut);
    }

    // =====================================================================
    // Closing
    // =====================================================================

    /// @inheritdoc IMarketFactory
    function requestClose(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (msg.sender != m.creator) revert NotMarketCreator();
        if (m.state != State.Live) revert WrongState(m.state);
        _beginClose(pool, m, CloseReason.Creator, closeNotice);
    }

    /// @inheritdoc IMarketFactory
    function flag(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (m.state != State.Live) revert WrongState(m.state);
        Conds memory c = _conds(pool, m.stock);
        bool changed;
        if (c.inactive && m.inactiveSince == 0) {
            m.inactiveSince = uint64(block.timestamp);
            changed = true;
        }
        if (c.underbacked && m.underbackedSince == 0) {
            m.underbackedSince = uint64(block.timestamp);
            changed = true;
        }
        if (!changed) revert NothingToFlag();
        emit Flagged(pool, m.inactiveSince, m.underbackedSince);
    }

    /// @inheritdoc IMarketFactory
    function unflag(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (m.state != State.Live) revert WrongState(m.state);
        Conds memory c = _conds(pool, m.stock);
        bool changed;
        if (m.inactiveSince != 0 && !c.inactive) {
            m.inactiveSince = 0;
            changed = true;
        }
        if (m.underbackedSince != 0 && !c.underbacked) {
            m.underbackedSince = 0;
            changed = true;
        }
        if (!changed) revert NothingToUnflag();
        emit Unflagged(pool, m.inactiveSince, m.underbackedSince);
    }

    /// @inheritdoc IMarketFactory
    function closeInactive(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (m.state != State.Live) revert WrongState(m.state);
        if (m.inactiveSince == 0 || !_conds(pool, m.stock).inactive) revert NotInactive();
        uint256 readyAt = uint256(m.inactiveSince) + inactivePeriod;
        if (block.timestamp < readyAt) revert PeriodNotElapsed(readyAt);
        _beginClose(pool, m, CloseReason.Inactive, closeNotice);
    }

    /// @inheritdoc IMarketFactory
    function closeBroken(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (!_canCloseBroken(m)) revert WrongState(m.state);
        Conds memory c = _conds(pool, m.stock);
        if (!c.delisted && !c.stale) {
            if (m.underbackedSince == 0 || !c.underbacked) revert NotBroken();
            uint256 readyAt = uint256(m.underbackedSince) + underbackedPeriod;
            if (block.timestamp < readyAt) revert PeriodNotElapsed(readyAt);
        }
        _beginClose(pool, m, CloseReason.Broken, brokenNotice);
    }

    /// @inheritdoc IMarketFactory
    function emergencyClose(address pool) external nonReentrant onlyTimelockOrGuardian {
        Market storage m = _market(pool);
        if (m.state == State.Settled || m.state == State.Closing && m.reason == CloseReason.Emergency) {
            revert WrongState(m.state);
        }
        _beginClose(pool, m, CloseReason.Emergency, 0);
    }

    /// @inheritdoc IMarketFactory
    function takeOver(address pool) external nonReentrant {
        Market storage m = _market(pool);
        if (m.state != State.Closing) revert WrongState(m.state);
        if (m.reason != CloseReason.Creator && m.reason != CloseReason.Inactive) revert NotTakeable(m.reason);

        address oldCreator = m.creator;
        uint256 oldStake = m.stake;
        // The slot's current price, not the plain stake: otherwise opening and taking over at once from a second
        // wallet would hold every slot of a stock for one plain stake each.
        uint256 stake = _bond(m.stock, 1);
        _pullStake(msg.sender, stake);

        m.creator = msg.sender;
        m.stake = stake;
        m.state = State.Live;
        m.reason = CloseReason.None;
        m.closingAt = 0;
        m.settleAfter = 0;
        m.inactiveSince = 0;
        m.underbackedSince = 0;
        totalStaked += stake;
        IMarketRegistry(registry).setClosing(pool, false);
        _refund(oldCreator, oldStake);
        emit TakenOver(pool, oldCreator, msg.sender, stake);
    }

    // =====================================================================
    // Settlement
    // =====================================================================

    /// @inheritdoc IMarketFactory
    function settle(address pool) external nonReentrant {
        _settle(pool, 0);
    }

    /// @inheritdoc IMarketFactory
    function settleWithPrice(address pool, uint256 price) external nonReentrant onlyTimelockOrGuardian {
        if (price == 0) revert ZeroPrice();
        _settle(pool, price);
    }

    /// @inheritdoc IMarketFactory
    function withdrawOwed() external nonReentrant {
        uint256 amount = owed[msg.sender];
        if (amount == 0) revert NothingOwed();
        owed[msg.sender] = 0;
        totalOwed -= amount;
        _push(msg.sender, amount);
        emit OwedWithdrawn(msg.sender, amount);
    }

    /// @inheritdoc IMarketFactory
    function pushStake(address to, uint256 amount) external {
        if (msg.sender != address(this)) revert NotAuthorized();
        _push(to, amount);
    }

    // =====================================================================
    // Settings (timelock)
    // =====================================================================

    /// @inheritdoc IMarketFactory
    function setLaunchStake(uint256 value) external onlyTimelock {
        _bound("launchStake", value, MIN_LAUNCH_STAKE, MAX_LAUNCH_STAKE);
        emit SettingChanged("launchStake", launchStake, value);
        launchStake = value;
    }

    /// @inheritdoc IMarketFactory
    function setSlotStepBps(uint256 value) external onlyTimelock {
        _bound("slotStepBps", value, 0, 10_000);
        emit SettingChanged("slotStepBps", slotStepBps, value);
        slotStepBps = value;
    }

    /// @inheritdoc IMarketFactory
    function setCloseNotice(uint256 value) external onlyTimelock {
        _bound("closeNotice", value, MIN_CLOSE_NOTICE, MAX_CLOSE_NOTICE);
        emit SettingChanged("closeNotice", closeNotice, value);
        closeNotice = value;
    }

    /// @inheritdoc IMarketFactory
    function setBrokenNotice(uint256 value) external onlyTimelock {
        _bound("brokenNotice", value, MIN_BROKEN_NOTICE, MAX_BROKEN_NOTICE);
        emit SettingChanged("brokenNotice", brokenNotice, value);
        brokenNotice = value;
    }

    /// @inheritdoc IMarketFactory
    function setInactiveValueUsd(uint256 value) external onlyTimelock {
        _bound("inactiveValueUsd", value, 0, MAX_INACTIVE_VALUE);
        emit SettingChanged("inactiveValueUsd", inactiveValueUsd, value);
        inactiveValueUsd = value;
    }

    /// @inheritdoc IMarketFactory
    function setInactivePeriod(uint256 value) external onlyTimelock {
        _bound("inactivePeriod", value, MIN_INACTIVE_PERIOD, MAX_INACTIVE_PERIOD);
        emit SettingChanged("inactivePeriod", inactivePeriod, value);
        inactivePeriod = value;
    }

    /// @inheritdoc IMarketFactory
    function setStaleFeedPeriod(uint256 value) external onlyTimelock {
        _bound("staleFeedPeriod", value, MIN_STALE_PERIOD, MAX_STALE_PERIOD);
        emit SettingChanged("staleFeedPeriod", staleFeedPeriod, value);
        staleFeedPeriod = value;
    }

    /// @inheritdoc IMarketFactory
    function setUnderbackedPeriod(uint256 value) external onlyTimelock {
        _bound("underbackedPeriod", value, MIN_UNDERBACKED_PERIOD, MAX_UNDERBACKED_PERIOD);
        emit SettingChanged("underbackedPeriod", underbackedPeriod, value);
        underbackedPeriod = value;
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc IMarketFactory
    function stakeFor(address stock) public view returns (uint256) {
        return _bond(stock, 0);
    }

    /// @inheritdoc IMarketFactory
    function takeOverStake(address pool) external view returns (uint256) {
        return _bond(_market(pool).stock, 1);
    }

    /// @dev The growing bond with the unsettled pools of `stock` except `own` of them (1 for a takeover: its pool
    ///      already holds a slot). Saturates at zero, so a settled pool reads as the plain stake.
    function _bond(address stock, uint256 own) internal view returns (uint256) {
        uint256 n = IMarketRegistry(registry).activeCount(stock);
        n = n > own ? n - own : 0;
        return launchStake * (10_000 + slotStepBps * n) / 10_000;
    }

    /// @inheritdoc IMarketFactory
    function marketInfo(address pool) external view returns (Market memory) {
        return _markets[pool];
    }

    /// @inheritdoc IMarketFactory
    function predictNext() external view returns (bytes32 salt, address pool) {
        salt = _saltAt(nonce);
        pool = IMarketRegistry(registry).predictMarket(address(this), salt).pool;
    }

    /// @inheritdoc IMarketFactory
    function closeStatus(address pool) external view returns (CloseStatus memory s) {
        Market storage m = _markets[pool];
        s.state = m.state;
        s.settleAfter = m.settleAfter;
        if (m.state == State.Live || m.state == State.Closing) {
            Conds memory c = _conds(pool, m.stock);
            s.inactiveNow = c.inactive;
            s.delisted = c.delisted;
            s.stale = c.stale;
            s.underbackedNow = c.underbacked;
            s.valueUsd = c.value;
            s.dollarSupply = c.supply;
            s.priceAge = c.age;
            bool live = m.state == State.Live;
            s.canRequestClose = live;
            s.inactiveReady = live && m.inactiveSince != 0 && c.inactive
                && block.timestamp >= uint256(m.inactiveSince) + inactivePeriod;
            s.brokenReady = _canCloseBroken(m)
                && (c.delisted
                    || c.stale
                    || (m.underbackedSince != 0
                        && c.underbacked
                        && block.timestamp >= uint256(m.underbackedSince) + underbackedPeriod));
            s.canTakeOver =
                m.state == State.Closing && (m.reason == CloseReason.Creator || m.reason == CloseReason.Inactive);
            s.canSettle = m.state == State.Closing && block.timestamp >= m.settleAfter;
        }
    }

    // =====================================================================
    // Internals
    // =====================================================================

    function _market(address pool) internal view returns (Market storage m) {
        m = _markets[pool];
        if (m.state == State.None) revert UnknownMarket();
    }

    /// @dev A broken close may start from `Live`, or shorten a pending creator or inactivity close.
    function _canCloseBroken(Market storage m) internal view returns (bool) {
        return m.state == State.Live
            || (m.state == State.Closing && (m.reason == CloseReason.Creator || m.reason == CloseReason.Inactive));
    }

    /// @dev Moves `Live -> Closing` (stopping new deposits at the registry), or tightens a pending close: the
    ///      settlement time only ever moves earlier.
    function _beginClose(address pool, Market storage m, CloseReason reason, uint256 notice) internal {
        uint64 at = uint64(block.timestamp + notice);
        if (m.state == State.Live) {
            delete feeNotice[pool];
            delete pendingStaker[pool];
            m.state = State.Closing;
            m.closingAt = uint64(block.timestamp);
            m.settleAfter = at;
            IMarketRegistry(registry).setClosing(pool, true);
            m.reason = reason;
        } else if (at < m.settleAfter) {
            m.settleAfter = at;
            m.reason = reason;
        } else if (reason == CloseReason.Emergency) {
            m.reason = reason;
        } else {
            revert NoticeNotShortened(m.settleAfter);
        }
        emit CloseStarted(pool, reason, msg.sender, m.settleAfter);
    }

    function _settle(address pool, uint256 price) internal {
        Market storage m = _market(pool);
        if (m.state != State.Closing) revert WrongState(m.state);
        if (block.timestamp < m.settleAfter) revert NoticeNotElapsed(m.settleAfter);
        address creator = m.creator;
        uint256 stake = m.stake;
        m.state = State.Settled;
        m.stake = 0;

        IMarketRegistry(registry).settleMarket(pool, settlementVault, price);
        _refund(creator, stake);
        emit Settled(pool, creator, stake, price);
    }

    /// @dev Reads the closing conditions the way the lens does: from `pool.state()`, whatever the price's age.
    ///      With no readable price the value conditions are false and the stale condition holds.
    function _conds(address pool, address stock) internal view returns (Conds memory c) {
        PoolState memory st = ILeveragePool(pool).state();
        c.delisted = !IRiskConfig(riskConfig).isListed(stock);
        c.age = st.priceUpdatedAt == 0 || st.priceUpdatedAt > block.timestamp
            ? (st.priceUpdatedAt == 0 ? block.timestamp : 0)
            : block.timestamp - st.priceUpdatedAt;
        c.stale = c.age > staleFeedPeriod;
        c.supply = st.dollarSupply;
        if (st.price > 0) {
            c.value = st.valueUsd;
            c.inactive = st.valueUsd < inactiveValueUsd;
            c.underbacked = st.valueUsd < st.dollarSupply;
        }
    }

    function _create(address stock, Tier tier, Options memory opt) internal returns (address) {
        bytes32 salt = _saltAt(nonce++);
        MarketParams memory params = MarketParams({
            stock: stock,
            tier: tier,
            initialNav: OPENING_NAV,
            capacityUsd: IRiskConfig(riskConfig).maxMarketValueUsd(stock),
            leverageOpen: true,
            label: _label(stock, tier),
            salt: salt,
            extraRewardToken: coin
        });
        if (opt.buyGap == 0) return IMarketRegistry(registry).createMarket(params).pool;
        return IMarketRegistry(registry)
        .createConfigured(params, opt.buyGap, opt.sellGap, opt.fee, opt.staker, opt.strength, opt.target)
        .pool;
    }

    function _saltAt(uint256 n) internal view returns (bytes32) {
        return keccak256(abi.encode(address(this), n));
    }

    /// @dev Binds the new pool (no minter, the gateway as operator), pulls the caller's stock and seeds it.
    function _seed(address pool, address stock, uint256 leverageStock, uint256 dollarStock, uint256 minXOut)
        internal
        returns (uint256 xOut, uint256 sOut)
    {
        ILeveragePool(pool).bind(address(0), gateway);
        uint256 total = leverageStock + dollarStock;
        uint256 before = stock.balanceOf(address(this));
        stock.safeTransferFrom(msg.sender, address(this), total);
        if (stock.balanceOf(address(this)) - before != total) revert TransferAmountMismatch();
        stock.safeApprove(pool, total);
        (xOut, sOut) = ILeveragePool(pool).seed(leverageStock, dollarStock, msg.sender, msg.sender);
        if (xOut < minXOut) revert Slippage(xOut, minXOut);
    }

    /// @dev The stock's symbol in capitals (letters and digits only) followed by the legacy tier or a range pool serial.
    function _label(address stock, Tier tier) internal view returns (string memory) {
        bytes memory suffix = tier == Tier.Range
            ? bytes(string.concat("R", LibString.toString(nonce)))
            : tier == Tier.X2 ? bytes("2X") : bytes("15X");
        (bool ok, bytes memory ret) = stock.staticcall(abi.encodeWithSignature("symbol()"));
        if (!ok || ret.length < 64) revert BadStockSymbol();
        bytes memory sym = abi.decode(ret, (bytes));
        uint256 max = 16 - suffix.length;
        bytes memory out = new bytes(sym.length + suffix.length);
        uint256 n;
        for (uint256 i; i < sym.length && n < max; ++i) {
            bytes1 ch = sym[i];
            if (ch >= "a" && ch <= "z") ch = bytes1(uint8(ch) - 32);
            if ((ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9")) out[n++] = ch;
        }
        if (n == 0) revert BadStockSymbol();
        for (uint256 i; i < suffix.length; ++i) {
            out[n++] = suffix[i];
        }
        assembly {
            mstore(out, n)
        }
        return string(out);
    }

    function _bound(bytes32 field, uint256 v, uint256 lo, uint256 hi) internal pure {
        if (v < lo || v > hi) revert OutOfBounds(field);
    }

    /// @dev Pulls an exact stake amount from `from`.
    function _pullStake(address from, uint256 amount) internal {
        uint256 before = coin.balanceOf(address(this));
        coin.safeTransferFrom(from, address(this), amount);
        if (coin.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
    }

    /// @dev Sends `amount` out and checks that exactly that much left.
    function _push(address to, uint256 amount) internal {
        uint256 before = coin.balanceOf(address(this));
        coin.safeTransfer(to, amount);
        if (before - coin.balanceOf(address(this)) != amount) revert TransferAmountMismatch();
    }

    /// @dev Returns a stake. If the transfer fails it is parked for `withdrawOwed`, so a stake can never block a
    ///      settlement or a takeover.
    function _refund(address to, uint256 amount) internal {
        totalStaked -= amount;
        if (amount == 0) return;
        try this.pushStake(to, amount) {}
        catch {
            owed[to] += amount;
            totalOwed += amount;
            emit StakeRefundDeferred(to, amount);
        }
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }
}
