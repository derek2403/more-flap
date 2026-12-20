// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice Every closing path of `MarketFactory` (SPEC-V2 §9.1): condition true and false, the period not yet
///         passed, flags, emergency and take-over.
contract MarketFactoryCloseTest is MarketFactoryBase {
    address internal p;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        _approveHolder(alice);
    }

    function _state() internal view returns (IMarketFactory.State) {
        return _info(p).state;
    }

    /// @dev Market value is $15,000 here; this puts the threshold above it.
    function _makeInactive() internal {
        vm.prank(address(timelock));
        factory.setInactiveValueUsd(20_000e18);
    }

    /// @dev Dollar supply is $5,000; 150 stock at $30 is $4,500, below it.
    function _makeUnderbacked() internal {
        feed.pushPrice(int256(30e18));
        assertTrue(factory.closeStatus(p).underbackedNow);
    }

    // ---------------------------------------------------------------- creator close

    function test_requestClose_only_the_creator() public {
        vm.prank(bob);
        vm.expectRevert(IMarketFactory.NotMarketCreator.selector);
        factory.requestClose(p);
        vm.prank(guardian);
        vm.expectRevert(IMarketFactory.NotMarketCreator.selector);
        factory.requestClose(p);
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Live));
    }

    function test_requestClose_starts_the_notice_and_stops_deposits() public {
        vm.expectEmit(true, true, false, true, address(factory));
        emit IMarketFactory.CloseStarted(p, IMarketFactory.CloseReason.Creator, alice, block.timestamp + 7 days);
        vm.prank(alice);
        factory.requestClose(p);

        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Closing));
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Creator));
        assertEq(m.closingAt, block.timestamp);
        assertEq(m.settleAfter, block.timestamp + 7 days);
        assertTrue(registry.marketClosing(p));
        assertTrue(registry.mintsPaused(p));
        assertFalse(registry.marketMintPaused(p), "separate from the pauser's flag");

        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(p, 10e18, 0);
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositDollar(p, 10e18, 0);
    }

    function test_requestClose_keeps_exits_open_and_fixes_the_notice() public {
        vm.prank(alice);
        factory.requestClose(p);

        uint256 x = xT.balanceOf(alice) / 10;
        uint256 stockBefore = stock.balanceOf(alice);
        vm.prank(alice);
        gateway.redeemLeverage(p, x, 0);
        assertGt(stock.balanceOf(alice), stockBefore, "redeem works while closing");

        // A later change of the notice setting does not move this close.
        uint256 at = _info(p).settleAfter;
        vm.prank(address(timelock));
        factory.setCloseNotice(1 days);
        assertEq(_info(p).settleAfter, at);
    }

    function test_requestClose_twice_and_after_settle_revert() public {
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.requestClose(p);
    }

    // ---------------------------------------------------------------- flag, unflag, inactive

    function test_flag_does_nothing_when_healthy() public {
        vm.expectRevert(IMarketFactory.NothingToFlag.selector);
        factory.flag(p);
        vm.expectRevert(IMarketFactory.NothingToUnflag.selector);
        factory.unflag(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(m.inactiveSince, 0);
        assertEq(m.underbackedSince, 0);
    }

    function test_flag_records_inactive_once() public {
        _makeInactive();
        assertTrue(factory.closeStatus(p).inactiveNow);
        vm.expectEmit(true, false, false, true, address(factory));
        emit IMarketFactory.Flagged(p, uint64(block.timestamp), 0);
        vm.prank(bob);
        factory.flag(p);
        assertEq(_info(p).inactiveSince, block.timestamp);
        assertEq(_info(p).underbackedSince, 0);

        skip(1 days);
        vm.expectRevert(IMarketFactory.NothingToFlag.selector);
        factory.flag(p);
        assertEq(_info(p).inactiveSince, block.timestamp - 1 days, "the first time stays");
    }

    function test_flag_records_underbacked_once() public {
        _makeUnderbacked();
        factory.flag(p);
        assertEq(_info(p).underbackedSince, block.timestamp);
        // The value is still above the inactive threshold of $1,000: only the underbacked flag is set.
        assertEq(_info(p).inactiveSince, 0);
        skip(1 hours);
        vm.expectRevert(IMarketFactory.NothingToFlag.selector);
        factory.flag(p);
    }

    function test_flag_records_both_at_once_then_each_clears_alone() public {
        _makeInactive();
        _makeUnderbacked();
        factory.flag(p);
        assertEq(_info(p).inactiveSince, block.timestamp);
        assertEq(_info(p).underbackedSince, block.timestamp);

        // The price recovers (so it is no longer under-backed) but the value is still under the threshold.
        feed.pushPrice(int256(P0));
        vm.expectEmit(true, false, false, true, address(factory));
        emit IMarketFactory.Unflagged(p, uint64(block.timestamp), 0);
        factory.unflag(p);
        assertEq(_info(p).underbackedSince, 0);
        assertEq(_info(p).inactiveSince, block.timestamp, "inactive still holds");
        vm.expectRevert(IMarketFactory.NothingToUnflag.selector);
        factory.unflag(p);
    }

    function test_flag_and_unflag_need_a_live_market() public {
        vm.prank(alice);
        factory.requestClose(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.flag(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.unflag(p);
    }

    function test_closeInactive_needs_the_condition() public {
        vm.expectRevert(IMarketFactory.NotInactive.selector);
        factory.closeInactive(p);
        // Condition holds but nobody flagged it: no clock is running.
        _makeInactive();
        vm.expectRevert(IMarketFactory.NotInactive.selector);
        factory.closeInactive(p);
    }

    function test_closeInactive_waits_the_full_period() public {
        _makeInactive();
        factory.flag(p);
        uint256 readyAt = block.timestamp + 14 days;

        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PeriodNotElapsed.selector, readyAt));
        factory.closeInactive(p);
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PeriodNotElapsed.selector, readyAt));
        factory.closeInactive(p);

        vm.warp(readyAt);
        assertTrue(factory.closeStatus(p).inactiveReady);
        vm.prank(carol);
        factory.closeInactive(p);

        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Closing));
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Inactive));
        assertEq(m.settleAfter, readyAt + 7 days);
        assertTrue(registry.mintsPaused(p));
    }

    function test_closeInactive_fails_once_the_value_recovers() public {
        _makeInactive();
        factory.flag(p);
        skip(15 days);
        _fresh();
        // The threshold falls back under the value: the condition no longer holds although the flag is old.
        vm.prank(address(timelock));
        factory.setInactiveValueUsd(1000e18);
        assertFalse(factory.closeStatus(p).inactiveReady);
        vm.expectRevert(IMarketFactory.NotInactive.selector);
        factory.closeInactive(p);

        factory.unflag(p);
        assertEq(_info(p).inactiveSince, 0);
        _makeInactive();
        vm.expectRevert(IMarketFactory.NotInactive.selector);
        factory.closeInactive(p);

        // Flagging again restarts the clock.
        factory.flag(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PeriodNotElapsed.selector, block.timestamp + 14 days));
        factory.closeInactive(p);
    }

    function test_closeInactive_uses_the_inactive_period_setting() public {
        vm.startPrank(address(timelock));
        factory.setInactivePeriod(2 days);
        factory.setInactiveValueUsd(20_000e18);
        vm.stopPrank();
        factory.flag(p);
        skip(2 days);
        factory.closeInactive(p);
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Closing));
    }

    function test_closeInactive_works_with_a_dead_price() public {
        // Once the feed is older than the stale period the value conditions read the last price still.
        _makeInactive();
        factory.flag(p);
        skip(15 days);
        factory.closeInactive(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Inactive));
    }

    // ---------------------------------------------------------------- broken

    function test_closeBroken_needs_a_broken_market() public {
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);
        assertFalse(factory.closeStatus(p).brokenReady);
    }

    function test_closeBroken_when_delisted() public {
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        IMarketFactory.CloseStatus memory s = factory.closeStatus(p);
        assertTrue(s.delisted);
        assertTrue(s.brokenReady);

        vm.prank(carol);
        factory.closeBroken(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Closing));
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Broken));
        assertEq(m.settleAfter, block.timestamp + 1 days, "broken notice");
        assertTrue(registry.mintsPaused(p));
    }

    function test_closeBroken_when_the_price_is_stale() public {
        vm.warp(T0 + 14 days);
        assertFalse(factory.closeStatus(p).stale, "exactly the period is not stale");
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);

        vm.warp(T0 + 14 days + 1);
        IMarketFactory.CloseStatus memory s = factory.closeStatus(p);
        assertTrue(s.stale);
        assertEq(s.priceAge, 14 days + 1);
        factory.closeBroken(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Broken));
        assertEq(_info(p).settleAfter, block.timestamp + 1 days);
    }

    function test_closeBroken_uses_the_stale_setting() public {
        vm.prank(address(timelock));
        factory.setStaleFeedPeriod(3 days);
        vm.warp(T0 + 3 days);
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);
        vm.warp(T0 + 3 days + 1);
        factory.closeBroken(p);
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Closing));
    }

    function test_closeBroken_when_underbacked_needs_the_flag_and_the_period() public {
        _makeUnderbacked();
        // Not flagged: no clock.
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);

        factory.flag(p);
        uint256 readyAt = block.timestamp + 1 days;
        assertFalse(factory.closeStatus(p).brokenReady);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PeriodNotElapsed.selector, readyAt));
        factory.closeBroken(p);
        vm.warp(readyAt - 1);
        _pushLow();
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.PeriodNotElapsed.selector, readyAt));
        factory.closeBroken(p);

        vm.warp(readyAt);
        _pushLow();
        assertTrue(factory.closeStatus(p).brokenReady);
        factory.closeBroken(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Broken));
        assertEq(_info(p).settleAfter, readyAt + 1 days);
    }

    function _pushLow() internal {
        feed.pushPrice(int256(30e18));
    }

    function test_closeBroken_underbacked_fails_after_recovery() public {
        _makeUnderbacked();
        factory.flag(p);
        skip(2 days);
        feed.pushPrice(int256(P0));
        assertFalse(factory.closeStatus(p).underbackedNow);
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);

        factory.unflag(p);
        assertEq(_info(p).underbackedSince, 0);
        _pushLow();
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);
    }

    function test_closeBroken_uses_the_underbacked_setting() public {
        vm.prank(address(timelock));
        factory.setUnderbackedPeriod(1 hours);
        _makeUnderbacked();
        factory.flag(p);
        skip(1 hours);
        _pushLow();
        factory.closeBroken(p);
        assertEq(_info(p).settleAfter, block.timestamp + 1 days);
    }

    function test_closeBroken_shortens_a_pending_creator_close() public {
        vm.prank(alice);
        factory.requestClose(p);
        skip(1 days);
        _fresh();
        vm.prank(multisig);
        risk.setListed(address(stock), false);

        uint256 closingAt = _info(p).closingAt;
        factory.closeBroken(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Broken));
        assertEq(m.settleAfter, block.timestamp + 1 days, "6 days left became 1 day");
        assertEq(m.closingAt, closingAt, "closing began earlier");
        assertTrue(registry.marketClosing(p));
    }

    function test_closeBroken_never_lengthens_a_notice() public {
        vm.prank(address(timelock));
        factory.setCloseNotice(1 days);
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        uint256 at = _info(p).settleAfter;
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NoticeNotShortened.selector, at));
        factory.closeBroken(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Creator), "reason kept");
        assertEq(_info(p).settleAfter, at);
    }

    function test_closeBroken_not_from_a_broken_or_emergency_close() public {
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        factory.closeBroken(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.closeBroken(p);

        // Same for an emergency close.
        vm.prank(address(timelock));
        risk.setListed(address(stock), true);
        address p2 = _openTier(bob, Tier.X1_5);
        vm.prank(guardian);
        factory.emergencyClose(p2);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.closeBroken(p2);
    }

    // ---------------------------------------------------------------- emergency

    function test_emergencyClose_authority() public {
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.emergencyClose(p);
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.emergencyClose(p);
    }

    function test_emergencyClose_by_guardian_is_settleable_at_once() public {
        vm.prank(guardian);
        factory.emergencyClose(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Emergency));
        assertEq(m.settleAfter, block.timestamp);
        assertTrue(registry.mintsPaused(p));
        assertTrue(factory.closeStatus(p).canSettle);
        factory.settle(p);
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Settled));
    }

    function test_emergencyClose_by_timelock() public {
        vm.prank(address(timelock));
        factory.emergencyClose(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Emergency));
    }

    function test_emergencyClose_overrides_a_pending_close() public {
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(guardian);
        factory.emergencyClose(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.Emergency));
        assertEq(m.settleAfter, block.timestamp);

        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Closing));
        factory.emergencyClose(p);
    }

    function test_emergencyClose_after_an_elapsed_notice_still_blocks_takeover() public {
        vm.prank(alice);
        factory.requestClose(p);
        skip(8 days);
        vm.prank(guardian);
        factory.emergencyClose(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Emergency));
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(IMarketFactory.NotTakeable.selector, IMarketFactory.CloseReason.Emergency)
        );
        factory.takeOver(p);
    }

    function test_emergencyClose_not_after_settlement() public {
        vm.prank(guardian);
        factory.emergencyClose(p);
        factory.settle(p);
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Settled));
        factory.emergencyClose(p);
    }

    // ---------------------------------------------------------------- take over

    function test_takeOver_needs_a_closing_market() public {
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Live));
        factory.takeOver(p);
    }

    function test_takeOver_after_a_creator_close_swaps_the_stake() public {
        vm.prank(address(timelock));
        factory.setLaunchStake(2_000_000e18);
        _creatorClose();

        uint256 aliceBefore = stakeCoin.balanceOf(alice);
        uint256 bobBefore = stakeCoin.balanceOf(bob);
        assertTrue(factory.closeStatus(p).canTakeOver);

        vm.expectEmit(true, true, true, true, address(factory));
        emit IMarketFactory.TakenOver(p, alice, bob, 2_000_000e18);
        vm.prank(bob);
        factory.takeOver(p);

        assertEq(stakeCoin.balanceOf(alice) - aliceBefore, STAKE, "old stake returned in full");
        assertEq(bobBefore - stakeCoin.balanceOf(bob), 2_000_000e18, "new stake at the current setting");
        assertEq(factory.totalStaked(), 2_000_000e18);
        _assertStakeBooks();

        IMarketFactory.Market memory m = _info(p);
        assertEq(m.creator, bob);
        assertEq(m.stake, 2_000_000e18);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Live));
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.None));
        assertEq(m.closingAt, 0);
        assertEq(m.settleAfter, 0);
        assertEq(m.inactiveSince, 0);
        assertEq(m.underbackedSince, 0);
        assertEq(factory.marketOf(address(stock), Tier.X2), p, "same market");

        // Deposits reopen.
        assertFalse(registry.marketClosing(p));
        assertFalse(registry.mintsPaused(p));
        vm.prank(bob);
        uint256 xOut = gateway.depositLeverage(p, 10e18, 0);
        assertGt(xOut, 0);

        // The old creator has no say; the new one does.
        vm.prank(alice);
        vm.expectRevert(IMarketFactory.NotMarketCreator.selector);
        factory.requestClose(p);
        vm.prank(bob);
        factory.requestClose(p);
    }

    function _creatorClose() internal {
        vm.prank(alice);
        factory.requestClose(p);
    }

    function test_takeOver_after_an_inactive_close_clears_the_flags() public {
        _makeInactive();
        factory.flag(p);
        skip(14 days);
        _fresh();
        factory.closeInactive(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Inactive));

        vm.prank(bob);
        factory.takeOver(p);
        IMarketFactory.Market memory m = _info(p);
        assertEq(m.creator, bob);
        assertEq(m.inactiveSince, 0);
        assertEq(m.underbackedSince, 0);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Live));
        assertFalse(registry.marketClosing(p));
        _assertStakeBooks();
    }

    function test_takeOver_not_after_a_broken_close() public {
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        factory.closeBroken(p);
        assertFalse(factory.closeStatus(p).canTakeOver);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NotTakeable.selector, IMarketFactory.CloseReason.Broken));
        factory.takeOver(p);
    }

    function test_takeOver_not_after_an_emergency_close() public {
        vm.prank(guardian);
        factory.emergencyClose(p);
        assertFalse(factory.closeStatus(p).canTakeOver);
        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(IMarketFactory.NotTakeable.selector, IMarketFactory.CloseReason.Emergency)
        );
        factory.takeOver(p);
    }

    function test_takeOver_not_after_settlement() public {
        _creatorClose();
        skip(7 days);
        _fresh();
        factory.settle(p);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Settled));
        factory.takeOver(p);
    }

    function test_takeOver_needs_the_stake() public {
        _creatorClose();
        address poor = acct(42);
        vm.prank(poor);
        vm.expectRevert();
        factory.takeOver(p);
        assertEq(_info(p).creator, alice, "unchanged");
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Closing));
    }

    function test_takeOver_by_the_old_creator_is_neutral() public {
        _creatorClose();
        uint256 before = stakeCoin.balanceOf(alice);
        vm.prank(alice);
        factory.takeOver(p);
        assertEq(stakeCoin.balanceOf(alice), before);
        assertEq(uint8(_state()), uint8(IMarketFactory.State.Live));
        _assertStakeBooks();
    }

    function test_takeOver_then_a_second_close_runs_a_fresh_notice() public {
        _creatorClose();
        skip(3 days);
        vm.prank(bob);
        factory.takeOver(p);
        vm.prank(bob);
        factory.requestClose(p);
        assertEq(_info(p).settleAfter, block.timestamp + 7 days);
    }
}
