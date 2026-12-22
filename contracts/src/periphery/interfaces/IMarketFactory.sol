// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier} from "../../core/MoreTypes.sol";

/// @title IMarketFactory
/// @notice Opens and closes MORE's markets for stakers of the platform coin (SPEC-V2 §8 and §9).
interface IMarketFactory {
    /// @dev `None` is an unknown pool. A market goes `Live -> Closing -> Settled`; `takeOver` returns it to `Live`.
    enum State {
        None,
        Live,
        Closing,
        Settled
    }

    /// @dev Why a market is closing. `None` while it is live.
    enum CloseReason {
        None,
        Creator,
        Inactive,
        Broken,
        Emergency
    }

    /// @dev State of a creator's fee notice, as `MarketLens.feeNoticeStatus` reports it: `Pending` before its effective
    ///      time, `Ready` to apply, `Expired` once `FEE_NOTICE_WINDOW` has passed after the effective time, `Invalid`
    ///      (before or after the effective time) when the market is not live or the platform fee has changed so the
    ///      noticed rates are no longer allowed (the creator files a new notice).
    enum NoticeStatus {
        None,
        Pending,
        Ready,
        Expired,
        Invalid
    }

    /// @notice What the factory records about one market.
    struct Market {
        address creator;
        State state;
        CloseReason reason;
        uint256 stake;
        address stock;
        Tier tier;
        uint64 closingAt;
        uint64 settleAfter;
        uint64 inactiveSince;
        uint64 underbackedSince;
    }

    /// @notice Which closing paths are open right now, and why.
    struct CloseStatus {
        State state;
        bool canRequestClose; // the creator may start a close (market is live)
        bool inactiveNow; // value is under `inactiveValueUsd` now
        bool inactiveReady; // `closeInactive` would pass now
        bool delisted; // the stock is no longer listed in RiskConfig
        bool stale; // the price is older than `staleFeedPeriod`
        bool underbackedNow; // value is below the sUSD supply now
        bool brokenReady; // `closeBroken` would pass now
        bool canTakeOver; // `takeOver` would pass now
        bool canSettle; // the notice has passed (settlement still needs a fresh price)
        uint256 settleAfter;
        uint256 valueUsd;
        uint256 dollarSupply;
        uint256 priceAge;
    }

    event MarketCreated(
        address indexed pool,
        address indexed stock,
        Tier indexed tier,
        address creator,
        uint256 stake,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 xOut,
        uint256 sOut
    );
    event CloseStarted(address indexed pool, CloseReason reason, address indexed by, uint256 settleAfter);
    event Flagged(address indexed pool, uint64 inactiveSince, uint64 underbackedSince);
    event Unflagged(address indexed pool, uint64 inactiveSince, uint64 underbackedSince);
    event TakenOver(address indexed pool, address indexed oldCreator, address indexed newCreator, uint256 stake);
    event Settled(address indexed pool, address indexed creator, uint256 stakeReturned, uint256 priceOverride);
    event StakeRefundDeferred(address indexed to, uint256 amount);
    event OwedWithdrawn(address indexed to, uint256 amount);
    event SettingChanged(bytes32 indexed field, uint256 oldValue, uint256 newValue);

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
    ) external returns (address pool);
    function lastCreated(address account) external view returns (address);
    error UnknownMarket();
    error WrongState(State state);
    error NotMarketCreator();
    error NotInactive();
    error NotBroken();
    error PeriodNotElapsed(uint256 readyAt);
    error NoticeNotElapsed(uint256 settleAfter);
    error NoticeNotShortened(uint256 settleAfter);
    error NotTakeable(CloseReason reason);
    error NothingToFlag();
    error NothingToUnflag();
    error NothingOwed();
    error ZeroPrice();
    error BadStockSymbol();
    error OutOfBounds(bytes32 field);
    error TransferAmountMismatch();
    error Slippage(uint256 out, uint256 min);
    /// @notice The fee notice was not applied within `FEE_NOTICE_WINDOW` after its effective time.
    error FeeNoticeExpired();
    /// @notice A platform fee change made the noticed rates invalid; the creator must file a new notice.
    error FeeNoticeInvalid();

    // ---- opening ----

    /// @dev Gaps are hundredths of leverage. The creator fee is in basis points.
    function createConfiguredMarket(
        address stock,
        Tier tier,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 minXOut,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee
    ) external returns (address pool);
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
    ) external returns (address pool);
    function fundCampaign(address pool, uint256 amount, uint64 duration) external;
    function changeFees(address pool, uint8 fee, uint8 staker) external;
    function pendingStaker(address pool) external view returns (uint8);
    function openingInfo(address stock) external view returns (uint256 price, uint256 capacity, uint64 ceiling);
    function feeNotice(address pool) external view returns (uint8 next, uint64 at);
    function changeFee(address pool, uint8 fee) external;
    /// @notice Anyone: applies a fee notice from its effective time until `FEE_NOTICE_WINDOW` after it.
    function applyFee(address pool) external;
    /// @notice How long after its effective time a fee notice may still be applied (7 days).
    function FEE_NOTICE_WINDOW() external view returns (uint256);

    /// @notice Opens the market of `(stock, tier)`: locks `stakeFor(stock)` coin, creates, binds and seeds the pool
    ///         with the caller's stock. Reverts `IMarketRegistry.NotCloser` once this factory is no longer the closer. The caller receives the xSTOCK and sUSD. Multiple independent pools can use the same settings.
    /// @param stock The listed bStock.
    /// @param tier The leverage setting.
    /// @param leverageStock Stock for the leverage side.
    /// @param dollarStock Stock for the dollar side (may be zero).
    /// @param minXOut Least xSTOCK to receive.
    /// @return pool The new LeveragePool.
    function createMarket(address stock, Tier tier, uint256 leverageStock, uint256 dollarStock, uint256 minXOut)
        external
        returns (address pool);

    // ---- closing ----

    /// @notice The creator starts a close; settlement after `closeNotice`.
    function requestClose(address pool) external;

    /// @notice Records the time at which the market became inactive and/or under-backed. Reverts if nothing new.
    function flag(address pool) external;

    /// @notice Clears each flag whose condition no longer holds. Reverts if nothing was cleared.
    function unflag(address pool) external;

    /// @notice Anyone: closes a market that stayed under `inactiveValueUsd` for `inactivePeriod`.
    function closeInactive(address pool) external;

    /// @notice Anyone: closes a market whose stock is unlisted or whose price is stale, or that stayed under-backed
    ///         for `underbackedPeriod`. Settlement after `brokenNotice` (a longer pending notice is shortened).
    function closeBroken(address pool) external;

    /// @notice Timelock or Guardian: closes at once, settleable in the same block.
    function emergencyClose(address pool) external;

    /// @notice Anyone: replaces the creator of a market closing by the creator or for inactivity, locking
    ///         `takeOverStake(pool)` (what opening this slot would cost now, so a takeover cannot shrink the growing
    ///         bond); the old creator's stake is returned and deposits reopen.
    function takeOver(address pool) external;

    /// @notice Anyone, after the notice: settles the market into the SettlementVault with a fresh guarded price and
    ///         returns the creator's stake.
    function settle(address pool) external;

    /// @notice Timelock or Guardian, after the notice: settles at `price` (for a dead feed).
    function settleWithPrice(address pool, uint256 price) external;

    /// @notice Pulls stake whose return failed earlier.
    function withdrawOwed() external;

    /// @notice Internal: the factory's own return of a stake (reverts unless called by the factory).
    function pushStake(address to, uint256 amount) external;

    // ---- settings (timelock) ----
    function setLaunchStake(uint256 value) external;
    /// @notice Bond increase per unsettled pool of the same stock, in basis points of `launchStake` (0 to 10,000).
    function setSlotStepBps(uint256 value) external;
    function setCloseNotice(uint256 value) external;
    function setBrokenNotice(uint256 value) external;
    function setInactiveValueUsd(uint256 value) external;
    function setInactivePeriod(uint256 value) external;
    function setStaleFeedPeriod(uint256 value) external;
    function setUnderbackedPeriod(uint256 value) external;

    // ---- views ----
    function marketInfo(address pool) external view returns (Market memory);
    function marketOf(address stock, Tier tier) external view returns (address);
    function closeStatus(address pool) external view returns (CloseStatus memory);
    /// @notice The salt and pool address the next `createMarket` will use.
    function predictNext() external view returns (bytes32 salt, address pool);

    function registry() external view returns (address);
    function gateway() external view returns (address);
    function coin() external view returns (address);
    function settlementVault() external view returns (address);
    function riskConfig() external view returns (address);
    function lens() external view returns (address);
    function launchStake() external view returns (uint256);
    function slotStepBps() external view returns (uint256);
    /// @notice The bond a new market of `stock` locks now: `launchStake * (10_000 + slotStepBps * n) / 10_000`, where
    ///         `n` is the number of unsettled pools of `stock` at the registry, whoever created them.
    function stakeFor(address stock) external view returns (uint256);
    /// @notice The bond `takeOver(pool)` locks now: the same formula with `n` = the other unsettled pools of the
    ///         market's stock (the market's own slot is not counted twice). Reverts `UnknownMarket` for an unknown pool.
    function takeOverStake(address pool) external view returns (uint256);
    function closeNotice() external view returns (uint256);
    function brokenNotice() external view returns (uint256);
    function inactiveValueUsd() external view returns (uint256);
    function inactivePeriod() external view returns (uint256);
    function staleFeedPeriod() external view returns (uint256);
    function underbackedPeriod() external view returns (uint256);
    function nonce() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function totalOwed() external view returns (uint256);
    function owed(address account) external view returns (uint256);
}
