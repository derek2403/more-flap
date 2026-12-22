// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {stdStorage, StdStorage} from "forge-std/Test.sol";
import {RevenueBase} from "./RevenueBase.sol";
import {ProtocolReserve} from "../../../src/revenue/ProtocolReserve.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {Tier} from "../../../src/core/MoreTypes.sol";

/// @notice F1: a reserve draw runs only behind a mint pause that was marked before the call was scheduled, so nobody
///         can enter the pool after the timelock call becomes public. F2: a stock's reserve can leave for the fee
///         recipient only once no unsettled pool of the stock exists.
contract ReserveDrawTest is RevenueBase {
    using stdStorage for StdStorage;

    uint256 internal constant D = 10e18;
    address internal eve = makeAddr("eve");

    function setUp() public override {
        super.setUp();
        stock.mint(eve, 1000e18);
        vm.prank(eve);
        stock.approve(p, type(uint256).max);
    }

    /// @dev Books `amount` of reserve for `asset`, backed by stock the distributor holds.
    function _reserve(uint256 amount) internal {
        stock.mint(address(dist), amount);
        stdstore.target(address(dist)).sig("reserve(address)").with_key(asset).checked_write(amount);
    }

    function _drawCall(uint256 amount, bytes32 mark) internal view returns (bytes memory) {
        return abi.encodeCall(ProtocolReserve.drawReserve, (asset, p, amount, bytes32("incident"), mark));
    }

    function _schedule(bytes memory data, bytes32 salt) internal {
        uint256 delay = timelock.getMinDelay();
        vm.prank(multisig);
        timelock.schedule(address(dist), 0, data, bytes32(0), salt, delay);
    }

    function _execute(bytes memory data, bytes32 salt) internal {
        vm.prank(eve); // anyone may execute once the delay has passed
        timelock.execute(address(dist), 0, data, bytes32(0), salt);
    }

    function _pause(bool on) internal {
        vm.prank(multisig);
        registry.setMarketMintPaused(p, on);
    }

    // ------------------------------------------------------------------
    // F1: the reviewer's capture scenario
    // ------------------------------------------------------------------

    /// @notice The PoC: a newcomer mints while mints are open and holds across the draw. The draw now refuses to run.
    function test_capture_drawRefusedWhileMintsOpen() public {
        _reserve(D);
        vm.prank(eve);
        pool.mintLeverage(300e18, 0, eve);
        bytes memory data = _drawCall(D, bytes32(0));
        _schedule(data, "c1");
        vm.warp(block.timestamp + 1 days);
        _fresh();
        uint256 r = dist.reserve(asset);
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        _execute(data, "c1");
        assertEq(dist.reserve(asset), r, "nothing drawn");
    }

    /// @notice The honest flow: once the draw is public, the pool is already paused and the newcomer cannot enter.
    function test_capture_newcomerCannotEnterAfterScheduling() public {
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        bytes memory data = _drawCall(D, mark);
        _schedule(data, "c2");
        vm.prank(eve);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(300e18, 0, eve);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        uint256 collateral = pool.collateral();
        _execute(data, "c2");
        assertEq(pool.collateral(), collateral + D, "donated");
        assertEq(xT.balanceOf(eve), 0, "eve holds nothing");
        _balanced();
    }

    /// @notice A stranger cannot open mints by taking over a closing market: only governance flags count.
    function test_capture_takeOverDoesNotLiftTheMarkedPause() public {
        _reserve(D);
        vm.prank(alice);
        factory.requestClose(p);
        assertTrue(registry.mintsPaused(p), "closing pauses mints");
        vm.expectRevert(ProtocolReserve.NotPaused.selector);
        dist.markPaused(p); // the closing flag alone is not a pause a draw can rely on
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        bytes memory data = _drawCall(D, mark);
        _schedule(data, "c3");
        // bob takes the market over (closing lifted), tries to mint, and closes it again as its new creator
        vm.startPrank(bob);
        factory.takeOver(p);
        assertFalse(registry.marketClosing(p));
        stock.approve(p, type(uint256).max);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(300e18, 0, bob);
        factory.requestClose(p);
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _execute(data, "c3");
        assertEq(dist.reserve(asset), 0);
    }

    /// @notice If a closing flag counted as a pause, a stranger could enter and re-close in one transaction. This
    ///         shows that sequence works at the registry, which is why `markPaused` ignores the closing flag.
    function test_capture_closingFlagCanBeLiftedByAStranger() public {
        vm.prank(alice);
        factory.requestClose(p);
        assertTrue(registry.mintsPaused(p));
        vm.startPrank(bob);
        factory.takeOver(p);
        stock.approve(p, type(uint256).max);
        uint256 x = pool.mintLeverage(300e18, 0, bob);
        factory.requestClose(p);
        vm.stopPrank();
        assertGt(x, 0, "entered");
        assertTrue(registry.mintsPaused(p), "paused again");
        vm.expectRevert(ProtocolReserve.NotPaused.selector);
        dist.markPaused(p);
    }

    /// @notice Holders may still leave while mints are paused; they leave without the donation.
    function test_holdersMayRedeemWhilePaused() public {
        _reserve(D);
        vm.prank(eve);
        uint256 x = pool.mintLeverage(100e18, 0, eve);
        bytes32 mark = _markedPause(p);
        vm.prank(eve);
        pool.redeemLeverage(x, 0, eve);
        _asTimelock();
        dist.drawReserve(asset, p, D, "incident", mark);
        assertEq(xT.balanceOf(eve), 0);
    }

    // ------------------------------------------------------------------
    // F1: bad marks
    // ------------------------------------------------------------------

    function test_missingMarkReverts() public {
        _reserve(D);
        _pause(true);
        vm.warp(block.timestamp + 2 days);
        _fresh();
        _asTimelock();
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.drawReserve(asset, p, D, "incident", bytes32(0));
        _asTimelock();
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.drawReserve(asset, p, D, "incident", keccak256("guess"));
    }

    function test_wrongMarkReverts() public {
        _reserve(D);
        bytes32 mark = _markedPause(p);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.drawReserve(asset, p, D, "incident", bytes32(uint256(mark) ^ 1));
        // the mark of another pool does not work either
        vm.prank(bob);
        address q = factory.createMarket(asset, Tier.X2, LEV, DOL, 0);
        vm.prank(multisig);
        registry.setMarketMintPaused(q, true);
        bytes32 other = dist.markPaused(q);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _asTimelock();
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.drawReserve(asset, p, D, "incident", other);
        _asTimelock();
        dist.drawReserve(asset, p, D, "incident", mark);
    }

    function test_tooYoungMarkReverts() public {
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        uint256 readyAt = block.timestamp + 1 days;
        vm.warp(readyAt - 1);
        _fresh();
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarkTooYoung.selector, readyAt));
        dist.drawReserve(asset, p, D, "incident", mark);
        vm.warp(readyAt);
        _asTimelock();
        dist.drawReserve(asset, p, D, "incident", mark);
    }

    /// @notice A pause lifted while the draw waits voids it: anyone clears the mark, and a new pause gets a new mark.
    function test_clearedMarkReverts() public {
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        bytes memory data = _drawCall(D, mark);
        _schedule(data, "x");
        _pause(false);
        vm.prank(eve);
        uint256 x = pool.mintLeverage(300e18, 0, eve); // the window a lifted pause opens
        vm.prank(eve);
        dist.clearMark(p);
        _pause(true);
        bytes32 fresh = dist.markPaused(p);
        assertTrue(fresh != mark);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        uint256 r = dist.reserve(asset);
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        _execute(data, "x");
        assertEq(dist.reserve(asset), r);
        assertGt(x, 0);
    }

    /// @notice A pause lifted without anyone clearing the mark still blocks the draw while mints are open.
    function test_liftedPauseRevertsEvenIfNotCleared() public {
        _reserve(D);
        bytes32 mark = _markedPause(p);
        _pause(false);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.NotPaused.selector);
        dist.drawReserve(asset, p, D, "incident", mark);
    }

    /// @notice A draw consumes its mark, so a second draw needs a new pause mark and a new delay.
    function test_drawConsumesTheMark() public {
        _reserve(D);
        bytes32 mark = _markedPause(p);
        _asTimelock();
        vm.expectEmit(address(dist));
        emit ProtocolReserve.PauseMarkCleared(p, mark);
        dist.drawReserve(asset, p, D / 2, "incident", mark);
        (bytes32 left, uint64 since) = dist.pauseMark(p);
        assertEq(left, 0);
        assertEq(since, 0);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.drawReserve(asset, p, D / 2, "incident", mark);
        bytes32 next = dist.markPaused(p);
        assertTrue(next != mark);
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarkTooYoung.selector, block.timestamp + 1 days));
        dist.drawReserve(asset, p, D / 2, "incident", next);
    }

    /// @notice The stock and global pause flags count as well.
    function test_stockAndGlobalPausesCount() public {
        _reserve(D);
        vm.prank(guardian);
        registry.setStockMintPaused(asset, true);
        bytes32 mark = dist.markPaused(p);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _asTimelock();
        dist.drawReserve(asset, p, D / 2, "incident", mark);
        vm.startPrank(multisig);
        registry.setGlobalMintPaused(true);
        registry.setStockMintPaused(asset, false);
        vm.stopPrank();
        mark = dist.markPaused(p);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _asTimelock();
        dist.drawReserve(asset, p, D / 2, "incident", mark);
        assertEq(dist.reserve(asset), 0);
    }

    /// @notice The required age follows the timelock's current minimum delay.
    function test_ageFollowsTheTimelockDelay() public {
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        uint256 marked = block.timestamp;
        bytes memory up = abi.encodeCall(timelock.updateDelay, (2 days));
        vm.prank(multisig);
        timelock.schedule(address(timelock), 0, up, bytes32(0), "d", 1 days);
        vm.warp(block.timestamp + 1 days);
        timelock.execute(address(timelock), 0, up, bytes32(0), "d");
        _fresh();
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarkTooYoung.selector, marked + 2 days));
        dist.drawReserve(asset, p, D, "incident", mark);
        vm.warp(marked + 2 days);
        _fresh();
        _asTimelock();
        dist.drawReserve(asset, p, D, "incident", mark);
    }

    // ------------------------------------------------------------------
    // F1: markPaused and clearMark
    // ------------------------------------------------------------------

    function test_markPausedRules() public {
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.markPaused(carol);
        vm.expectRevert(ProtocolReserve.NotPaused.selector);
        dist.markPaused(p);
        _pause(true);
        vm.expectEmit(true, true, true, false, address(dist));
        emit ProtocolReserve.PauseMarked(p, bytes32(0), uint64(block.timestamp));
        bytes32 mark = dist.markPaused(p);
        (bytes32 id, uint64 since) = dist.pauseMark(p);
        assertEq(id, mark);
        assertEq(since, block.timestamp);
        // a second call moves nothing
        vm.warp(block.timestamp + 1 hours);
        vm.prank(eve);
        assertEq(dist.markPaused(p), mark);
        (, uint64 again) = dist.pauseMark(p);
        assertEq(again, since);
    }

    function test_clearMarkRules() public {
        vm.expectRevert(ProtocolReserve.BadMark.selector);
        dist.clearMark(p);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        vm.prank(eve);
        vm.expectRevert(ProtocolReserve.StillPaused.selector);
        dist.clearMark(p); // nobody can grief a held pause
        _pause(false);
        vm.expectEmit(address(dist));
        emit ProtocolReserve.PauseMarkCleared(p, mark);
        vm.prank(eve);
        dist.clearMark(p);
        (bytes32 id,) = dist.pauseMark(p);
        assertEq(id, 0);
    }

    /// @notice The id depends on the parent block hash, so a proposer cannot name a mark before it exists.
    function test_markIdIsUnpredictable() public {
        vm.roll(100);
        _pause(true);
        uint256 snap = vm.snapshotState();
        vm.setBlockhash(99, keccak256("one"));
        bytes32 a = dist.markPaused(p);
        vm.revertToState(snap);
        vm.setBlockhash(99, keccak256("two"));
        bytes32 b = dist.markPaused(p);
        assertTrue(a != b);
        // re-marking in the same block after a clear also yields a new id
        _pause(false);
        dist.clearMark(p);
        _pause(true);
        assertTrue(dist.markPaused(p) != b);
    }

    // ------------------------------------------------------------------
    // F1: fuzzed timing
    // ------------------------------------------------------------------

    /// @notice A draw runs exactly when the mark is at least one timelock delay old.
    function testFuzz_drawRunsOnlyAfterTheDelay(uint256 age) public {
        age = bound(age, 0, 3 days);
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        uint256 marked = block.timestamp;
        vm.warp(marked + age);
        _fresh();
        _asTimelock();
        if (age < 1 days) {
            vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarkTooYoung.selector, marked + 1 days));
            dist.drawReserve(asset, p, D, "incident", mark);
        } else {
            dist.drawReserve(asset, p, D, "incident", mark);
            assertEq(dist.reserve(asset), 0);
        }
    }

    /// @notice Through the real timelock: scheduled any time after the mark and executed any time after the delay,
    ///         the draw runs while the pause holds, and fails if the pause was lifted at any point in between.
    function testFuzz_scheduledDraw(uint256 scheduleAfter, uint256 executeLate, uint256 liftAt, bool lift) public {
        scheduleAfter = bound(scheduleAfter, 0, 2 days);
        executeLate = bound(executeLate, 0, 2 days);
        _reserve(D);
        _pause(true);
        bytes32 mark = dist.markPaused(p);
        uint256 marked = block.timestamp;
        vm.warp(marked + scheduleAfter);
        bytes memory data = _drawCall(D, mark);
        _schedule(data, "f");
        uint256 runAt = block.timestamp + 1 days + executeLate;
        if (lift) {
            liftAt = bound(liftAt, block.timestamp, runAt);
            vm.warp(liftAt);
            _pause(false);
            vm.prank(eve);
            dist.clearMark(p);
            _pause(true);
            dist.markPaused(p);
        }
        vm.warp(runAt);
        _fresh();
        if (lift) {
            vm.expectRevert(ProtocolReserve.BadMark.selector);
            _execute(data, "f");
            assertEq(dist.reserve(asset), D);
        } else {
            _execute(data, "f");
            assertEq(dist.reserve(asset), 0);
            _balanced();
        }
    }

    // ------------------------------------------------------------------
    // F2: a stranded reserve
    // ------------------------------------------------------------------

    function _settle(address pool_) internal {
        vm.prank(factory.marketInfo(pool_).creator);
        factory.requestClose(pool_);
        vm.warp(_info(pool_).settleAfter);
        _fresh();
        factory.settle(pool_);
    }

    function test_releaseRefusedWhileAPoolIsOpen() public {
        _reserve(D);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.releaseReserve(asset, "delisted");
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarketsOpen.selector, 1));
        dist.releaseReserve(asset, "delisted");
        // a closing (not settled) pool still counts
        vm.prank(alice);
        factory.requestClose(p);
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarketsOpen.selector, 1));
        dist.releaseReserve(asset, "delisted");
        assertEq(dist.reserve(asset), D);
    }

    function test_releaseAfterEveryPoolSettled() public {
        _reserve(D);
        vm.prank(bob);
        address q = factory.createMarket(asset, Tier.X2, LEV, DOL, 0);
        _settle(p);
        _asTimelock();
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarketsOpen.selector, 1));
        dist.releaseReserve(asset, "delisted");
        _settle(q);
        assertEq(registry.activeCount(asset), 0);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.releaseReserve(asset, bytes32(0));
        stock.mint(address(dist), 1e18); // stray stock above the books stays put
        uint256 before = stock.balanceOf(feeTo);
        _asTimelock();
        vm.expectEmit(address(dist));
        emit ProtocolReserve.ReserveReleased(asset, feeTo, D, "delisted");
        uint256 got = dist.releaseReserve(asset, "delisted");
        assertEq(got, D);
        assertEq(stock.balanceOf(feeTo), before + D);
        assertEq(dist.reserve(asset), 0);
        assertEq(stock.balanceOf(address(dist)), 1e18);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.releaseReserve(asset, "delisted"); // nothing left
    }

    /// @notice A release scheduled while no pool exists fails if a market of the stock opens before it runs.
    function test_releaseFailsIfAMarketOpensBeforeItRuns() public {
        _reserve(D);
        _settle(p);
        bytes memory data = abi.encodeCall(ProtocolReserve.releaseReserve, (asset, bytes32("delisted")));
        _schedule(data, "r");
        vm.prank(bob);
        factory.createMarket(asset, Tier.X2, LEV, DOL, 0);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(abi.encodeWithSelector(ProtocolReserve.MarketsOpen.selector, 1));
        _execute(data, "r");
        assertEq(dist.reserve(asset), D);
    }

    function test_releaseThroughTheTimelock() public {
        _reserve(D);
        _settle(p);
        bytes memory data = abi.encodeCall(ProtocolReserve.releaseReserve, (asset, bytes32("delisted")));
        _schedule(data, "r2");
        vm.warp(block.timestamp + 1 days);
        _execute(data, "r2");
        assertEq(stock.balanceOf(feeTo), D);
        assertEq(dist.reserve(asset), 0);
    }
}
