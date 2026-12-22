// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";
import {MoreAuth} from "../core/MoreAuth.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";

/// @notice Only the reserve balance may be drawn for a governance-approved incident, and only into a live market of
///         the same stock, as collateral donated to that pool (`LeveragePool.donateCollateral`). The donation raises
///         the value behind the pool's xSTOCK and sUSD holders; nobody can receive the reserve directly.
///
///         A donation goes pro rata to whoever holds the pool's xSTOCK when it runs. The timelock call is public for
///         its whole delay, so a draw needs proof that nobody could mint into the pool after it was scheduled:
///         1. the pauser, timelock or Guardian pauses the pool's mints at the registry (global, stock or market flag);
///         2. anyone calls `markPaused(pool)`, which stores an unpredictable mark id and the time;
///         3. the timelock schedules `drawReserve(..., mark)` with that id;
///         4. it runs only if the same mark is still stored, is at least the timelock's minimum delay old and the
///            pause still holds. The draw consumes the mark.
///         Anyone may `clearMark(pool)` as soon as none of the three flags is set, so a lifted pause voids every draw
///         scheduled against the old mark. The market's closing flag does not count as a pause: a stranger can lift
///         it through `MarketFactory.takeOver` and, as the new creator, set it again in the same transaction.
///         Holders may still redeem while mints are paused; they leave without the donation.
///
///         A stock whose pools are all settled can no longer receive a draw. `releaseReserve` then moves that stock's
///         reserve to the treasury fee recipient; it is refused while any unsettled pool of the stock exists.
abstract contract ProtocolReserve is MoreAuth, ReentrancyGuard {
    struct PauseMark {
        bytes32 id;
        uint64 since;
    }

    mapping(address stock => uint256) public reserve;
    /// @notice The stored mint-pause mark of a pool: its id (zero when none) and the time it was stored.
    mapping(address pool => PauseMark) public pauseMark;
    uint256 private _markNonce;

    event ReserveDrawn(address indexed stock, address indexed recipient, uint256 amount, bytes32 indexed incident);
    event ReserveReleased(address indexed stock, address indexed recipient, uint256 amount, bytes32 indexed reason);
    event PauseMarked(address indexed pool, bytes32 mark, uint64 since);
    event PauseMarkCleared(address indexed pool, bytes32 mark);
    error InvalidDraw();
    /// @notice The pool's mints are not paused by the global, stock or market flag.
    error NotPaused();
    /// @notice `clearMark` while a mint pause still holds.
    error StillPaused();
    /// @notice No mark is stored for the pool, or it differs from the one given.
    error BadMark();
    /// @notice The mark is younger than the timelock's minimum delay; a draw may run from `readyAt`.
    error MarkTooYoung(uint256 readyAt);
    /// @notice The stock still has an unsettled pool in the registry.
    error MarketsOpen(uint256 count);

    /// @dev The registry whose pools may receive a draw.
    function _reserveRegistry() internal view virtual returns (IMarketRegistry);

    /// @dev Where a released reserve goes (the treasury fee recipient).
    function _reserveSink() internal view virtual returns (address);

    /// @notice Records that `pool`'s mints are paused, if no mark is stored yet. Anyone may call.
    /// @dev The id mixes the parent block hash, so nobody can name a future mark when scheduling a draw.
    /// @param pool A registry pool whose mints are paused by the global, stock or market flag.
    /// @return id The stored mark (the existing one if the pool was already marked).
    function markPaused(address pool) external returns (bytes32 id) {
        if (_reserveRegistry().poolOf(pool) != pool || pool == address(0)) revert InvalidDraw();
        if (!_governancePaused(pool)) revert NotPaused();
        PauseMark storage k = pauseMark[pool];
        if (k.id != 0) return k.id;
        id = keccak256(abi.encode(pool, ++_markNonce, block.number, blockhash(block.number - 1)));
        (k.id, k.since) = (id, uint64(block.timestamp));
        emit PauseMarked(pool, id, uint64(block.timestamp));
    }

    /// @notice Deletes `pool`'s mark once its mints are no longer paused by the global, stock or market flag. Anyone
    ///         may call; every draw scheduled against the old mark then reverts.
    /// @param pool The marked pool.
    function clearMark(address pool) external {
        bytes32 id = pauseMark[pool].id;
        if (id == 0) revert BadMark();
        if (_governancePaused(pool)) revert StillPaused();
        delete pauseMark[pool];
        emit PauseMarkCleared(pool, id);
    }

    /// @notice Timelock: donates `amount` of `stock`'s reserve to `pool` as collateral, for the incident `incident`.
    /// @param stock The reserve to draw from.
    /// @param pool A registry pool of `stock` that is seeded and not settled; it receives the stock as collateral.
    /// @param amount Stock to donate, at most the booked reserve.
    /// @param incident A non-zero reference to the published loss assessment.
    /// @param mark `pauseMark(pool).id` as stored before the call was scheduled. It must still be stored, be at least
    ///        the timelock's minimum delay old (never less than 1 day), and the pool's mints must still be paused by
    ///        the global, stock or market flag. The draw consumes it.
    function drawReserve(address stock, address pool, uint256 amount, bytes32 incident, bytes32 mark)
        external
        onlyTimelock
        nonReentrant
    {
        if (
            incident == 0 || amount == 0 || amount > reserve[stock] || pool == address(0)
                || _reserveRegistry().poolOf(pool) != pool || ILeveragePool(pool).stock() != stock
                || ILeveragePool(pool).settled()
        ) {
            revert InvalidDraw();
        }
        PauseMark memory k = pauseMark[pool];
        if (k.id == 0 || k.id != mark) revert BadMark();
        uint256 wait = TimelockController(payable(timelock)).getMinDelay();
        if (wait < MIN_TIMELOCK_DELAY) wait = MIN_TIMELOCK_DELAY;
        uint256 readyAt = uint256(k.since) + wait;
        if (block.timestamp < readyAt) revert MarkTooYoung(readyAt);
        if (!_governancePaused(pool)) revert NotPaused();
        delete pauseMark[pool];
        emit PauseMarkCleared(pool, mark);
        reserve[stock] -= amount;
        uint256 held = SafeTransferLib.balanceOf(stock, address(this));
        SafeTransferLib.safeApprove(stock, pool, amount);
        ILeveragePool(pool).donateCollateral(amount);
        SafeTransferLib.safeApprove(stock, pool, 0);
        if (held - SafeTransferLib.balanceOf(stock, address(this)) != amount) revert InvalidDraw();
        emit ReserveDrawn(stock, pool, amount, incident);
    }

    /// @notice Timelock: moves all of `stock`'s reserve to the treasury fee recipient, only while the registry has
    ///         no unsettled pool of `stock` (so no market of it could receive a draw).
    /// @param stock The reserve to release.
    /// @param reason A non-zero reference to the published decision or incident.
    /// @return amount Stock sent.
    function releaseReserve(address stock, bytes32 reason) external onlyTimelock nonReentrant returns (uint256 amount) {
        amount = reserve[stock];
        if (reason == 0 || amount == 0) revert InvalidDraw();
        uint256 open = _reserveRegistry().activeCount(stock);
        if (open != 0) revert MarketsOpen(open);
        address to = _reserveSink();
        if (to == address(0)) revert ZeroAddress();
        reserve[stock] = 0;
        uint256 held = SafeTransferLib.balanceOf(stock, address(this));
        SafeTransferLib.safeTransfer(stock, to, amount);
        if (held - SafeTransferLib.balanceOf(stock, address(this)) != amount) revert InvalidDraw();
        emit ReserveReleased(stock, to, amount, reason);
    }

    /// @dev True when the global, stock or market mint-pause flag covers `pool`. Only the pauser, timelock and
    ///      Guardian can set or lift these; the closing flag is left out on purpose (see the contract notice).
    function _governancePaused(address pool) internal view returns (bool) {
        IMarketRegistry r = _reserveRegistry();
        return r.globalMintPaused() || r.marketMintPaused(pool) || r.stockMintPaused(ILeveragePool(pool).stock());
    }
}
