// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultBase} from "./VaultBase.t.sol";
import {RewardInfo, MAX_DRIP_PERIOD} from "../../../src/coin/CoinTypes.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {MockERC20} from "../../utils/MockERC20.sol";

/// @notice Reserve intake, the clock, the emission arithmetic, the split over two real StabilityPools, skipped
///         markets, `fund`, and the conservation rule (SPEC-V2 §6, vault bullet).
contract VaultEmissionTest is VaultBase {
    // ------------------------------------------------------------------
    // Intake
    // ------------------------------------------------------------------

    function test_Intake_KeepsReserveAndSendsPresaleToLauncher() public {
        mcoin.mint(HUB, PRESALE + RESERVE);
        vm.startPrank(HUB);
        mcoin.approve(address(cv), PRESALE + RESERVE);
        vm.expectEmit(address(cv));
        emit ICoinVault.ReserveReceived(RESERVE, PRESALE);
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE, "", bytes32(0));
        vm.stopPrank();

        assertEq(mcoin.balanceOf(launcherAddr), PRESALE, "launcher got the lots");
        assertEq(mcoin.balanceOf(address(cv)), RESERVE, "vault keeps the reserve");
        assertEq(cv.reserve(), RESERVE);
        assertEq(cv.totalIn(), RESERVE);
        assertTrue(cv.distributionInitialized());
        assertEq(cv.presaleTokens(), PRESALE);
        assertEq(cv.launcher(), launcherAddr);
        assertEq(cv.token(), address(mcoin));
        assertEq(cv.factory(), vaultFactory);
        assertEq(cv.rewardStart(), 0, "the clock has not started");
        assertEq(cv.moreBps(), 5000);
        assertEq(cv.maxBuybackWei(), 1 ether);
    }

    function test_Intake_OnlyHub() public {
        mcoin.mint(stranger, PRESALE + RESERVE);
        vm.startPrank(stranger);
        mcoin.approve(address(cv), PRESALE + RESERVE);
        vm.expectRevert(abi.encodeWithSignature("NotHub(address)", stranger));
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE, "", bytes32(0));
        vm.stopPrank();
    }

    function test_Intake_WrongTokenAndAmount() public {
        mcoin.mint(HUB, 2 * (PRESALE + RESERVE));
        vm.startPrank(HUB);
        mcoin.approve(address(cv), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(ICoinVault.WrongToken.selector, address(usd), address(mcoin)));
        cv.initializeDistribution(address(usd), PRESALE + RESERVE, "", bytes32(0));
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVault.WrongReserveAmount.selector, PRESALE + RESERVE - 1, PRESALE + RESERVE)
        );
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE - 1, "", bytes32(0));
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVault.WrongReserveAmount.selector, PRESALE + RESERVE + 1, PRESALE + RESERVE)
        );
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE + 1, "", bytes32(0));
        vm.stopPrank();
    }

    function test_Intake_OnlyOnce() public {
        _intake();
        mcoin.mint(HUB, PRESALE + RESERVE);
        vm.startPrank(HUB);
        mcoin.approve(address(cv), PRESALE + RESERVE);
        vm.expectRevert(ICoinVault.AlreadyInitialized.selector);
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE, "", bytes32(0));
        vm.stopPrank();
    }

    function test_Intake_RevertsIfTheHubSendsLess() public {
        mcoin.mint(HUB, PRESALE + RESERVE);
        vm.startPrank(HUB);
        mcoin.approve(address(cv), PRESALE + RESERVE - 1);
        vm.expectRevert();
        cv.initializeDistribution(address(mcoin), PRESALE + RESERVE, "", bytes32(0));
        vm.stopPrank();
    }

    function test_Intake_BeforeFactoryInitializeReverts() public {
        CoinVaultLike fresh = CoinVaultLike(address(new FreshProxy(address(beacon))));
        vm.prank(HUB);
        vm.expectRevert(ICoinVault.NotInitialized.selector);
        fresh.initializeDistribution(address(mcoin), 1, "", bytes32(0));
    }

    function test_Fund_BeforeIntakeReverts() public {
        mcoin.mint(alice, 1e18);
        vm.startPrank(alice);
        mcoin.approve(address(cv), 1e18);
        vm.expectRevert(ICoinVault.NotInitialized.selector);
        cv.fund(1e18);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // The clock
    // ------------------------------------------------------------------

    function test_Clock_StartsAtFirstNonEmptySetMarkets() public {
        _intake();
        _stakeAll(carol, susdA, spA);

        vm.warp(block.timestamp + 5 days);
        (uint256 released,) = cv.drip();
        assertEq(released, 0, "nothing streams before the clock starts");
        assertEq(cv.lastDrip(), 0);

        // An empty list does not start the clock.
        address[] memory none = new address[](0);
        uint16[] memory noneW = new uint16[](0);
        vm.prank(address(timelock));
        cv.setMarkets(none, noneW);
        assertEq(cv.rewardStart(), 0);

        uint256 t0 = block.timestamp + 3 days;
        vm.warp(t0);
        _setOne(address(poolA));
        assertEq(cv.rewardStart(), t0, "the clock starts now");
        assertEq(cv.rewardEnd(), t0 + DURATION);
        assertEq(cv.lastDrip(), t0);
        assertEq(cv.reserve(), RESERVE, "nothing released at the start");
        assertEq(cv.totalDistributed(), 0);

        // A later set does not restart it.
        vm.warp(t0 + 10 days);
        _setBoth(5000, 5000);
        assertEq(cv.rewardStart(), t0);
        assertEq(cv.rewardEnd(), t0 + DURATION);
    }

    function test_Clock_EmptyingTheListKeepsTheClock() public {
        _live();
        uint256 start = cv.rewardStart();
        vm.warp(block.timestamp + 1 days);
        address[] memory none = new address[](0);
        uint16[] memory noneW = new uint16[](0);
        vm.prank(address(timelock));
        cv.setMarkets(none, noneW);
        assertEq(cv.rewardStart(), start);
        assertEq(cv.totalDistributed(), RATE * 1 days, "the old list was paid up to now first");
        vm.warp(block.timestamp + 1 days);
        (uint256 released,) = cv.drip();
        assertEq(released, 0, "no markets, nothing released");
        assertEq(cv.releasable(), 0);
        _assertConserved();
    }

    // ------------------------------------------------------------------
    // Emission arithmetic
    // ------------------------------------------------------------------

    function test_Emission_ReleasableAtSeveralTimes() public {
        _live();
        uint256 t0 = cv.rewardStart();
        assertEq(cv.releasable(), 0);

        vm.warp(t0 + 12 hours);
        assertEq(cv.releasable(), RATE * 12 hours);
        vm.warp(t0 + 1 days);
        assertEq(cv.releasable(), RATE * 1 days);
        vm.warp(t0 + 100 days);
        assertEq(cv.releasable(), RATE * 1 days, "a drip releases at most one day of emission");
        vm.warp(t0 + DURATION + 400 days);
        assertEq(cv.releasable(), RATE * 1 days, "still one day, never more than the reserve");

        RewardInfo memory ri = cv.rewardInfo();
        assertEq(ri.releasable, RATE * 1 days);
        assertEq(ri.reserve, RESERVE);
        assertEq(ri.start, t0);
        assertEq(ri.end, t0 + DURATION);
        assertEq(ri.markets.length, 2);
        assertEq(ri.markets[0], address(poolA));
        assertEq(ri.weightsBps[0], 6000);
        assertEq(ri.weightsBps[1], 4000);
    }

    function test_Emission_RateIsReserveOverTimeLeft() public {
        _live();
        assertEq(cv.rewardInfo().rate, RATE);
        _streamFor(250 days);
        assertEq(cv.rewardInfo().rate, RATE, "a drip does not change the rate");
        (, uint256 rate,,,,,) = cv.rewardSummary();
        assertEq(rate, RATE);
        assertEq(cv.reserve(), RATE * 750 days);
    }

    function test_Emission_RepeatedDripsMatchTheLinearAmount() public {
        _live();
        uint256 t0 = cv.rewardStart();
        uint256 sent;
        for (uint256 i = 1; i <= 8; ++i) {
            vm.warp(t0 + i * 18 hours);
            (uint256 released, uint256 distributed) = cv.drip();
            assertEq(released, RATE * 18 hours, "each drip releases rate x elapsed");
            assertEq(distributed, released);
            sent += distributed;
            assertEq(cv.totalDistributed(), sent);
            assertEq(cv.reserve(), RESERVE - sent);
        }
        _assertConserved();
    }

    function test_Emission_SecondDripInTheSameBlockReleasesNothing() public {
        _live();
        vm.warp(block.timestamp + 1 days);
        cv.drip();
        (uint256 released,) = cv.drip();
        assertEq(released, 0);
        assertEq(cv.totalDistributed(), RATE * 1 days);
    }

    function test_Emission_EndsWithAllPaid() public {
        _live();
        _streamFor(DURATION);
        assertEq(cv.totalDistributed(), RESERVE, "the last drip releases what is left");
        assertEq(cv.reserve(), 0);
        vm.warp(block.timestamp + 1 days);
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(released, 0);
        assertEq(distributed, 0);
        assertEq(mcoin.balanceOf(address(cv)), 0);
        assertEq(_inPools(), RESERVE);
        _assertConserved();
    }

    // ------------------------------------------------------------------
    // Split over two real StabilityPools
    // ------------------------------------------------------------------

    function test_Split_ByWeightIntoTwoPools() public {
        _live();
        vm.warp(block.timestamp + 1 days);
        uint256 due = RATE * 1 days;

        vm.expectEmit(address(cv));
        emit ICoinVault.MarketFunded(address(poolA), due * 6000 / 10_000);
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketFunded(address(poolB), due * 4000 / 10_000);
        vm.expectEmit(address(cv));
        emit ICoinVault.Dripped(due, due, 0);
        (uint256 released, uint256 distributed) = cv.drip();

        assertEq(released, due);
        assertEq(distributed, due);
        assertEq(mcoin.balanceOf(address(spA)), due * 6000 / 10_000, "60% to market A");
        assertEq(mcoin.balanceOf(address(spB)), due * 4000 / 10_000, "40% to market B");
        _assertConserved();
    }

    function test_Split_StakersClaimTheCoinThroughTheStream() public {
        _live();
        vm.warp(block.timestamp + 1 days);
        uint256 due = RATE * 1 days;
        cv.drip();

        // The StabilityPool streams the share over its 3-day period; after it, the single staker holds all of it.
        vm.warp(block.timestamp + 3 days + 1);
        (,, uint256 pendA) = spA.pendingOf(carol);
        (,, uint256 pendB) = spB.pendingOf(dave);
        assertApproxEqAbs(pendA, due * 6000 / 10_000, 1e6, "carol's coin in A");
        assertApproxEqAbs(pendB, due * 4000 / 10_000, 1e6, "dave's coin in B");

        vm.prank(carol);
        (,, uint256 gotA) = spA.claim(carol);
        vm.prank(dave);
        (,, uint256 gotB) = spB.claim(dave);
        assertEq(mcoin.balanceOf(carol), gotA);
        assertEq(mcoin.balanceOf(dave), gotB);
        assertEq(gotA, pendA);
        assertEq(gotB, pendB);
        assertGt(gotA, 0);
    }

    function test_Split_RoundingDustStaysInTheReserve() public {
        _intake();
        _stakeAll(carol, susdA, spA);
        _stakeAll(dave, susdB, spB);
        _setBoth(3333, 6667);
        vm.warp(block.timestamp + 1 days + 1);
        uint256 due = cv.releasable();
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(released, due);
        uint256 a = due * 3333 / 10_000;
        uint256 b = due * 6667 / 10_000;
        assertEq(distributed, a + b);
        assertLe(distributed, released);
        assertEq(cv.reserve(), RESERVE - a - b, "the dust is not paid out");
        _assertConserved();
    }

    // ------------------------------------------------------------------
    // Skipped markets
    // ------------------------------------------------------------------

    function test_Skip_MarketWithNoStakeIsSkippedAndPaidLater() public {
        _intake();
        _stakeAll(carol, susdA, spA); // market B has no stake
        _setBoth(6000, 4000);
        uint256 t0 = cv.rewardStart();

        vm.warp(t0 + 1 days);
        uint256 due = RATE * 1 days;
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketSkipped(address(poolB), due * 4000 / 10_000);
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(released, due);
        assertEq(distributed, due * 6000 / 10_000, "only A is paid");
        assertEq(mcoin.balanceOf(address(spB)), 0, "nothing was sent to the empty market");
        assertEq(cv.reserve(), RESERVE - distributed, "B's share stays in the reserve");
        _assertConserved();

        // B gets a staker; the skipped share is spread over the time left and reaches B in later drips.
        _stakeAll(dave, susdB, spB);
        _streamFor(DURATION - 1 days);
        assertEq(block.timestamp, t0 + DURATION);
        assertLe(cv.reserve(), 2, "everything but rounding dust is paid by the end");
        assertEq(cv.totalDistributed() + cv.reserve(), RESERVE);
        uint256 toB = mcoin.balanceOf(address(spB));
        uint256 toA = mcoin.balanceOf(address(spA));
        assertEq(toA + toB + cv.reserve(), RESERVE);
        // B was paid its 40% of every release after it got a stake, including the skipped share spread forward.
        assertGt(toB, RESERVE * 4000 / 10_000 - due * 4000 / 10_000, "B gets at least 40% of what streamed after");
        _assertConserved();
    }

    function test_Skip_AllMarketsEmptyKeepsEverything() public {
        _intake();
        _setBoth(6000, 4000);
        vm.warp(block.timestamp + 1 days);
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(released, RATE * 1 days);
        assertEq(distributed, 0);
        assertEq(cv.reserve(), RESERVE);
        assertEq(mcoin.balanceOf(address(cv)), RESERVE);
        _assertConserved();
    }

    function test_Skip_FailingAddExtraRewardIsSkipped() public {
        _live();
        vm.warp(block.timestamp + 1 days);
        vm.mockCallRevert(address(spB), abi.encodeWithSelector(IStabilityPool.addExtraReward.selector), "boom");
        uint256 due = RATE * 1 days;
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketSkipped(address(poolB), due * 4000 / 10_000);
        (, uint256 distributed) = cv.drip();
        assertEq(distributed, due * 6000 / 10_000);
        assertEq(mcoin.allowance(address(cv), address(spB)), 0, "no approval is left behind");
        assertEq(mcoin.balanceOf(address(spB)), 0);
        _assertConserved();
    }

    function test_Skip_EndedWithLeftoverFlushesLater() public {
        _intake();
        _stakeAll(carol, susdA, spA);
        _setBoth(6000, 4000);
        _streamFor(DURATION);
        uint256 leftover = cv.reserve();
        assertGt(leftover, 0, "B's skipped shares are still there after the end");
        assertEq(mcoin.balanceOf(address(spB)), 0);
        assertEq(cv.rewardEnd(), block.timestamp + REFILL, "the leftover starts a new period instead of one payout");
        _stakeAll(dave, susdB, spB);
        // The leftover is spread over the new period by weight and reaches B before the period ends.
        _streamFor(REFILL);
        assertLe(cv.reserve(), 2, "only rounding dust is left");
        assertGt(mcoin.balanceOf(address(spB)), 0);
        _assertConserved();
    }

    // ------------------------------------------------------------------
    // fund()
    // ------------------------------------------------------------------

    function test_Fund_WhileRunningRaisesTheRateFromNow() public {
        _live();
        uint256 t0 = cv.rewardStart();
        _streamFor(400 days);
        uint256 extra = 600 days * 5e12; // five times the old rate over the time left
        mcoin.mint(alice, extra);
        vm.startPrank(alice);
        mcoin.approve(address(cv), extra);
        cv.fund(extra);
        vm.stopPrank();

        assertEq(cv.totalDistributed(), RATE * 400 days, "fund settles the stream first");
        assertEq(cv.reserve(), RATE * 600 days + extra);
        assertEq(cv.rewardEnd(), t0 + DURATION, "the end does not move");
        assertEq(cv.rewardInfo().rate, RATE + 5e12, "rate = reserve left / time left");
        assertEq(cv.releasable(), 0, "new coin does not pay for time that passed");
        assertEq(mcoin.balanceOf(alice), 0);
        vm.warp(block.timestamp + 1 days);
        assertEq(cv.releasable(), (RATE + 5e12) * 1 days);
        _assertConserved();
    }

    function test_Fund_AfterTheEndStartsARefillPeriod() public {
        _live();
        uint256 t0 = cv.rewardStart();
        _streamFor(DURATION);
        vm.warp(block.timestamp + 30 days);
        uint256 amount = REFILL * 7e12;
        mcoin.mint(alice, amount);
        vm.startPrank(alice);
        mcoin.approve(address(cv), amount);
        vm.expectEmit(address(cv));
        emit ICoinVault.Funded(alice, amount, 7e12, block.timestamp + REFILL);
        cv.fund(amount);
        vm.stopPrank();

        assertEq(cv.totalDistributed(), RESERVE, "the old reserve was flushed first");
        assertEq(cv.reserve(), amount);
        assertEq(cv.rewardStart(), t0, "the start stays");
        assertEq(cv.rewardEnd(), block.timestamp + REFILL);
        assertEq(cv.lastDrip(), block.timestamp);
        assertEq(cv.rewardInfo().rate, 7e12);

        vm.warp(block.timestamp + 1 days);
        assertEq(cv.releasable(), 7e12 * 1 days);
        cv.drip();
        assertEq(cv.totalDistributed(), RESERVE + 7e12 * 1 days);
        _assertConserved();
    }

    function test_Fund_BeforeTheClockStartsJoinsTheFirstRate() public {
        _intake();
        mcoin.mint(alice, 5e18);
        vm.startPrank(alice);
        mcoin.approve(address(cv), 5e18);
        cv.fund(5e18);
        vm.stopPrank();
        assertEq(cv.reserve(), RESERVE + 5e18);
        assertEq(cv.rewardStart(), 0);
        _stakeAll(carol, susdA, spA);
        _setOne(address(poolA));
        assertEq(cv.rewardInfo().rate, (RESERVE + 5e18) / DURATION);
        _assertConserved();
    }

    function test_Fund_ZeroAmountAndMissingAllowance() public {
        _intake();
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.fund(0);
        mcoin.mint(alice, 1e18);
        vm.prank(alice);
        vm.expectRevert();
        cv.fund(1e18);
    }

    function test_Fund_AfterEndWithNothingStakedKeepsTheOldReserveForTheNewPeriod() public {
        _intake();
        _setBoth(6000, 4000); // nobody staked anywhere
        vm.warp(cv.rewardEnd() + 5 days);
        mcoin.mint(alice, 90 days * 1e12);
        vm.startPrank(alice);
        mcoin.approve(address(cv), type(uint256).max);
        cv.fund(90 days * 1e12);
        vm.stopPrank();
        assertEq(cv.totalDistributed(), 0);
        assertEq(cv.reserve(), RESERVE + 90 days * 1e12);
        assertEq(cv.rewardEnd(), block.timestamp + REFILL, "a new period carries the whole reserve");
        _assertConserved();
    }

    // ------------------------------------------------------------------
    // The one-day cap on a drip (SPEC-V2 §10.5)
    // ------------------------------------------------------------------

    function test_Cap_LongGapReleasesOneDayAndKeepsTheRest() public {
        _live();
        uint256 t0 = cv.rewardStart();
        vm.warp(t0 + 400 days);
        assertEq(cv.releasable(), RATE * 1 days);
        vm.expectEmit(address(cv));
        emit ICoinVault.Dripped(RATE * 1 days, RATE * 1 days, 0);
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(released, RATE * 1 days, "one day, not 400");
        assertEq(distributed, RATE * 1 days);
        assertEq(cv.reserve(), RESERVE - RATE * 1 days, "the backlog stays in the reserve");
        assertEq(cv.lastDrip(), block.timestamp, "the gap is not owed again");
        assertEq(cv.rewardEnd(), t0 + DURATION, "the end does not move");
        assertEq(cv.rewardInfo().rate, (RESERVE - RATE * 1 days) / (DURATION - 400 days), "spread over the time left");
        assertGt(cv.rewardInfo().rate, RATE);
        _assertConserved();

        (uint256 again,) = cv.drip();
        assertEq(again, 0, "calling again in the same block adds nothing");
    }

    function test_Cap_LongGapThenSeveralDripsSpreadsTheBacklog() public {
        _live();
        uint256 t0 = cv.rewardStart();
        vm.warp(t0 + 600 days);
        cv.drip();
        uint256 sent = RATE * 1 days;
        assertEq(cv.totalDistributed(), sent);
        for (uint256 i; i < 5; ++i) {
            uint256 r = cv.reserve();
            uint256 span = cv.rewardEnd() - block.timestamp;
            vm.warp(block.timestamp + 3 days);
            uint256 expected = r * 1 days / span;
            (uint256 released, uint256 paid) = cv.drip();
            assertApproxEqAbs(released, expected, 1, "a capped drip is a day of the new, higher rate");
            assertGt(released, RATE * 1 days);
            sent += paid;
            assertEq(cv.totalDistributed(), sent);
            _assertConserved();
        }
        // Drips a day apart pay exactly the new rate; nothing was lost or paid twice.
        assertEq(cv.totalDistributed() + cv.reserve(), RESERVE);
    }

    function test_Cap_LateStakerCannotCaptureTheBacklog() public {
        _intake();
        _stakeAll(carol, susdA, spA);
        _setOne(address(poolA));
        vm.warp(block.timestamp + 700 days);
        // the 700 days nobody dripped do not become one payout
        cv.drip();
        assertEq(mcoin.balanceOf(address(spA)), RATE * 1 days);
        assertEq(cv.reserve(), RESERVE - RATE * 1 days);
    }

    function test_Cap_GapPastTheEndReleasesADayThenRestartsThePeriod() public {
        _live();
        uint256 t0 = cv.rewardStart();
        vm.warp(t0 + DURATION + 400 days);
        vm.expectEmit(address(cv));
        emit ICoinVault.PeriodRestarted(block.timestamp + REFILL);
        (uint256 released,) = cv.drip();
        assertEq(released, RATE * 1 days, "a day, not the whole reserve");
        assertEq(cv.reserve(), RESERVE - RATE * 1 days);
        assertEq(cv.rewardEnd(), block.timestamp + REFILL);
        _assertConserved();

        // the rest streams out over the new period, a day at a time, and is all gone at its end
        uint256 r = cv.reserve();
        vm.warp(block.timestamp + 1 days);
        (uint256 next,) = cv.drip();
        assertApproxEqAbs(next, r * 1 days / REFILL, 1);
        _streamFor(REFILL - 1 days);
        assertLe(cv.reserve(), 2, "only rounding dust is left");
        _assertConserved();
    }

    function test_Cap_ExactlyOneDayAndLessAreUnchanged() public {
        _live();
        vm.warp(block.timestamp + 1 days - 1);
        assertEq(cv.releasable(), RATE * (1 days - 1));
        vm.warp(block.timestamp + 1);
        assertEq(cv.releasable(), RATE * 1 days);
        vm.warp(block.timestamp + 1);
        assertEq(cv.releasable(), RATE * 1 days);
    }

    // ------------------------------------------------------------------
    // Conservation (fuzz)
    // ------------------------------------------------------------------

    /// @dev Over a random walk of drips, funds, stakes, list changes and time jumps, what the StabilityPools were
    ///      handed plus the reserve left always equals everything that ever came in, and the vault's coin balance
    ///      is exactly the reserve.
    function testFuzz_Conservation(uint256 seed) public {
        _intake();
        _setBoth(6000, 4000);
        uint256 funded;
        for (uint256 i; i < 14; ++i) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint256 op = seed % 8;
            uint256 arg = (seed >> 8) % 1e30;
            if (op == 0) {
                vm.warp(block.timestamp + (arg % 400 days) + 1);
            } else if (op == 1) {
                uint256 r0 = cv.reserve();
                uint256 span = cv.rewardEnd() > cv.lastDrip() ? cv.rewardEnd() - cv.lastDrip() : 0;
                (uint256 released,) = cv.drip();
                // at most one day of the current rate, or everything once the time left is under a day
                uint256 bound = span <= MAX_DRIP_PERIOD ? r0 : r0 * MAX_DRIP_PERIOD / span + 1;
                assertLe(released, bound, "a drip never releases more than a day of emission");
            } else if (op == 2) {
                uint256 a = arg % 1e24 + 1;
                mcoin.mint(alice, a);
                vm.startPrank(alice);
                mcoin.approve(address(cv), a);
                cv.fund(a);
                vm.stopPrank();
                funded += a;
            } else if (op == 3) {
                if (susdA.balanceOf(carol) != 0) _stakeAll(carol, susdA, spA);
            } else if (op == 4) {
                if (susdB.balanceOf(dave) != 0) _stakeAll(dave, susdB, spB);
            } else if (op == 5) {
                uint16 wa = uint16(1 + (arg % 9999));
                _setBoth(wa, 10_000 - wa);
            } else if (op == 6) {
                _setOne(address(poolA));
            } else {
                vm.warp(block.timestamp + DURATION);
            }
            assertEq(cv.totalDistributed() + cv.reserve(), cv.totalIn(), "conserved");
            assertEq(cv.totalIn(), RESERVE + funded, "in = initial + funded");
            assertEq(mcoin.balanceOf(address(cv)), cv.reserve(), "balance is the reserve");
            assertEq(_inPools(), cv.totalDistributed(), "pools hold exactly what was distributed");
        }
    }
}

/// @dev Minimal view of a not-yet-initialised vault proxy.
interface CoinVaultLike {
    function initializeDistribution(address token, uint256 amount, bytes calldata, bytes32) external;
}

/// @dev A beacon proxy that has not been initialised.
contract FreshProxy {
    address internal immutable _beacon;

    constructor(address beacon_) {
        _beacon = beacon_;
    }

    fallback() external payable {
        (bool ok, bytes memory r) = _beacon.staticcall(abi.encodeWithSignature("implementation()"));
        require(ok);
        address impl_ = abi.decode(r, (address));
        (bool s, bytes memory out) = impl_.delegatecall(msg.data);
        assembly {
            if iszero(s) { revert(add(out, 0x20), mload(out)) }
            return(add(out, 0x20), mload(out))
        }
    }
}
