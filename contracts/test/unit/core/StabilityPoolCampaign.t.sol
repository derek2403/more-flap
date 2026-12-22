// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "../periphery/MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";

/// @notice A contract that is a registry creator but not a MarketFactory: no `marketInfo`, no fallback.
contract NotAFactory {}

/// @notice A registry creator whose fallback answers every call with one byte of junk.
contract JunkFactory {
    fallback() external {
        assembly {
            mstore(0, 1)
            return(31, 1)
        }
    }
}

/// @notice Creator-funded MORE campaigns on a real factory market: the refund after an offset leaves dust (C1),
///         replacing a running campaign (C2), the clean revert for pools without a factory (C3) and conservation
///         across offsets, exits and settlement (C4).
contract StabilityPoolCampaignTest is MarketFactoryBase {
    uint256 internal constant DUST = 1e12;
    address internal p;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        _approveHolder(alice);
        vm.prank(alice);
        stakeCoin.approve(address(sp), type(uint256).max);
        vm.prank(bob);
        stakeCoin.approve(address(sp), type(uint256).max);
    }

    // ------------------------------------------------------------------ helpers

    /// @dev Gives `who` `amount` of Alice's opening sUSD and stakes it.
    function _stakeFor(address who, uint256 amount) internal {
        if (who != alice) {
            vm.prank(alice);
            sUSD.transfer(who, amount);
        }
        _stake(who, amount);
    }

    /// @dev What the pool does in a sell-zone offset, with no bStock: burn `debt` of the staked sUSD.
    function _offset(uint256 debt) internal {
        vm.startPrank(p);
        sp.offset(debt, 0);
        sUSD.burn(address(sp), debt);
        vm.stopPrank();
    }

    /// @dev Withdraws everything and claims; returns the MORE received.
    function _exit(address who) internal returns (uint256 got) {
        vm.startPrank(who);
        sp.withdraw(type(uint256).max, who);
        (,, got) = sp.claim(who);
        vm.stopPrank();
    }

    function _skip(uint256 dt) internal {
        vm.warp(block.timestamp + dt);
        _fresh();
    }

    function _fund(address who, uint256 amount, uint64 duration) internal {
        vm.prank(who);
        sp.startCampaign(amount, duration);
    }

    function _coinIn() internal view returns (uint256) {
        return stakeCoin.balanceOf(address(sp));
    }

    // ------------------------------------------------------------------ C1: dust after an offset

    /// Review fees #1: after an offset every staker leaves, a few wei stay in totalDeposits, and the rest of the
    /// campaign must still be refundable to the sponsor rather than credited to that dust.
    function test_dustAfterOffsetRefundsSponsor() public {
        _stakeFor(bob, 1333e18 + 7);
        _stakeFor(carol, 1444e18 + 13);
        _stakeFor(dave, 1222e18 + 1);
        _fund(alice, 90_000 ether, 90 days);
        _skip(10 days);
        _offset(1333e18);
        uint256 paid = _exit(bob) + _exit(carol) + _exit(dave);
        uint256 dust = sp.totalDeposits();
        assertGt(dust, 0, "the scenario leaves phantom dust");
        assertLt(dust, DUST);
        assertApproxEqAbs(paid, 10_000 ether, 10, "stakers earned the first 10 days");
        _skip(80 days);
        assertEq(sp.unusedCampaign(alice), 80_000 ether, "the empty 80 days are refundable");
        uint256 before = stakeCoin.balanceOf(alice);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertEq(stakeCoin.balanceOf(alice) - before, 80_000 ether);
        assertEq(sp.unusedCampaign(alice), 0);
        assertLe(_coinIn(), 10, "only rounding dust stays");
        assertEq(paid + 80_000 ether + _coinIn(), 90_000 ether);
    }

    /// The view and the release use the same threshold: one wei below it the sponsor is refunded, at it the
    /// staker is paid.
    function test_dustThresholdBoundary() public {
        assertEq(sp.DUST_DEPOSITS(), DUST);
        _stakeFor(bob, DUST - 1);
        _fund(alice, 1000 ether, 10 days);
        _skip(1 days);
        assertEq(sp.unusedCampaign(alice), 100 ether, "below the threshold counts as nobody staked");
        (,, uint256 ex) = sp.pendingOf(bob);
        assertEq(ex, 0);
        _stakeFor(bob, 1); // releases the first day to the sponsor, then reaches the threshold
        assertEq(sp.totalDeposits(), DUST);
        assertEq(sp.unusedCampaign(alice), 100 ether);
        _skip(1 days);
        assertEq(sp.unusedCampaign(alice), 100 ether, "at the threshold the staker earns");
        (,, ex) = sp.pendingOf(bob);
        assertEq(ex, 100 ether);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        vm.prank(bob);
        (,, uint256 got) = sp.claim(bob);
        assertEq(got, 100 ether);
    }

    /// C4: several stakers, several offsets at random times, everybody leaves at random times (one may stay to
    /// the end), then the sponsor claims. Budget = paid to stakers + refunded + residual, where the residual is
    /// the floor rounding of per-staker gains plus the phantom dust's pro-rata share. Bound: at most
    /// budget / 1e12 + 1,000 wei.
    function testFuzz_offsetsThenRefundConserves(
        uint96[3] memory amounts,
        uint96 budget,
        uint32 duration,
        uint64[3] memory offsets,
        uint32[3] memory waits,
        bool stay
    ) public {
        address[3] memory who = [bob, carol, dave];
        uint256 b = bound(budget, 1 ether, 10_000_000 ether);
        uint64 d = uint64(bound(duration, 1 days, 90 days));
        for (uint256 i; i < 3; ++i) {
            _stakeFor(who[i], bound(amounts[i], 1e18, 1300e18));
        }
        stakeCoin.mint(alice, b);
        _fund(alice, b, d);
        uint64 end = uint64(block.timestamp) + d;
        for (uint256 j; j < 3; ++j) {
            _skip(bound(waits[j], 0, d / 8));
            uint256 avail = sp.availableForOffset();
            if (avail > 0) _offset(bound(offsets[j], 1, avail));
        }
        uint256 paid;
        for (uint256 i = stay ? 1 : 0; i < 3; ++i) {
            _skip(bound(waits[i], 0, d / 4));
            paid += _exit(who[i]);
        }
        if (block.timestamp < end) _skip(end - block.timestamp);
        _skip(1);
        if (stay) paid += _exit(who[0]);
        assertLt(sp.totalDeposits(), DUST, "only phantom dust is left");
        uint256 owed = sp.unusedCampaign(alice);
        uint256 refunded;
        if (owed > 0) {
            uint256 before = stakeCoin.balanceOf(alice);
            vm.prank(alice);
            sp.claimUnusedCampaign();
            refunded = stakeCoin.balanceOf(alice) - before;
        }
        assertEq(refunded, owed, "the view matches the claim");
        assertEq(sp.unusedCampaign(alice), 0);
        uint256 residual = _coinIn();
        assertEq(paid + refunded + residual, b, "every MORE is accounted for");
        assertLe(residual, b / 1e12 + 1000, "residual is bounded rounding dust");
    }

    // ------------------------------------------------------------------ C2: replacing a running campaign

    function test_replaceRules() public {
        _stakeFor(bob, 1000e18);
        _fund(alice, 9000 ether, 90 days);
        _skip(30 days); // 6,000 left over 60 days: 100 MORE a day
        vm.startPrank(alice);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(6000 ether, 60 days - 1); // ends earlier
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(6000 ether - 1, 60 days); // a lower rate
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(12_000 ether, 120 days + 1); // over 90 days
        vm.stopPrank();
        uint256 coinBefore = _coinIn();
        _fund(alice, 6000 ether, 60 days); // as good as the rest of the old one
        assertEq(_coinIn() - coinBefore, 6000 ether);
        assertEq(sp.unusedCampaign(alice), 6000 ether, "the unvested remainder is refundable");
        (address sponsor, uint256 budget_, uint64 start, uint64 end_, uint256 released) = sp.campaign();
        assertEq(sponsor, alice);
        assertEq(budget_, 6000 ether);
        assertEq(start, block.timestamp);
        assertEq(end_, block.timestamp + 60 days);
        assertEq(released, 0);
        (,, uint256 ex) = sp.pendingOf(bob);
        assertApproxEqAbs(ex, 3000 ether, 2, "the vested part stayed with the staker");
        _skip(60 days);
        uint256 got = _exit(bob);
        assertApproxEqAbs(got, 9000 ether, 2, "the staker gets the same schedule as before");
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertLe(_coinIn(), 2);
    }

    /// A replacement is accepted exactly when it ends no earlier and pays at least the old remaining rate; the
    /// stakers never get less than the old schedule, and both budgets are accounted for at the end.
    function testFuzz_replaceAcceptsOnlyBetter(
        uint96 budget1,
        uint32 duration1,
        uint32 elapsed,
        uint96 budget2,
        uint32 duration2
    ) public {
        _stakeFor(carol, 1000e18);
        uint256 b1 = bound(budget1, 1 ether, 1_000_000 ether);
        uint64 d1 = uint64(bound(duration1, 1 days, 90 days));
        _fund(alice, b1, d1);
        uint256 end1 = block.timestamp + d1;
        _skip(bound(elapsed, 0, d1 - 1));
        uint256 b2 = bound(budget2, 1 ether, 1_000_000 ether);
        uint64 d2 = uint64(bound(duration2, 1 days, 90 days));
        uint256 left = b1 - (b1 * (d1 - (end1 - block.timestamp)) / d1);
        bool better = block.timestamp + d2 >= end1 && b2 * (end1 - block.timestamp) >= left * d2;
        stakeCoin.mint(alice, b2);
        vm.prank(alice);
        if (!better) vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(b2, d2);
        if (!better) return;
        assertEq(sp.unusedCampaign(alice), left);
        // At the old end the staker has at least the whole old budget, less rounding.
        _skip(end1 - block.timestamp);
        (,, uint256 ex) = sp.pendingOf(carol);
        assertGe(ex + 3, b1, "never less than the old schedule");
        _skip(d2);
        uint256 got = _exit(carol);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertEq(got + left + _coinIn(), b1 + b2, "both budgets accounted for");
        assertLe(_coinIn(), 3);
    }

    function test_replaceKeepsLimits() public {
        _fund(alice, 100 ether, 10 days);
        _skip(1 days);
        vm.startPrank(alice);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1 ether - 1, 90 days);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1000 ether, 90 days + 1);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1000 ether, 1 days - 1);
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1000 ether, 90 days); // not the creator
    }

    /// With no stakers, the vested part and the remainder both go back to the sponsor.
    function test_replaceWithoutStakersRefundsEverything() public {
        _fund(alice, 900 ether, 9 days);
        _skip(3 days);
        _fund(alice, 900 ether, 9 days);
        assertEq(sp.unusedCampaign(alice), 900 ether);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertEq(_coinIn(), 900 ether);
    }

    /// Review fees #2: a 1 MORE, 90-day campaign no longer blocks the next creator after a takeover.
    function test_successorReplacesBlockingCampaign() public {
        _stakeFor(carol, 1000e18);
        vm.prank(alice);
        factory.fundCampaign(p, 1 ether, 90 days);
        vm.prank(alice);
        factory.requestClose(p);
        _skip(7 days);
        vm.prank(alice);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1000 ether, 90 days); // a closing market takes no campaign
        vm.prank(bob);
        factory.takeOver(p);
        vm.startPrank(bob);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        factory.fundCampaign(p, 100_000 ether, 1 days); // ends before the old one
        uint256 left = 1 ether - uint256(1 ether) * 7 days / 90 days;
        vm.expectEmit(true, false, false, true, address(sp));
        emit IStabilityPool.CampaignReplaced(alice, left);
        vm.expectEmit(true, false, false, true, address(sp));
        emit IStabilityPool.CampaignStarted(
            bob, 100_000 ether, uint64(block.timestamp), uint64(block.timestamp + 83 days)
        );
        factory.fundCampaign(p, 100_000 ether, 83 days);
        vm.stopPrank();
        (address sponsor, uint256 budget_,,,) = sp.campaign();
        assertEq(sponsor, bob);
        assertEq(budget_, 100_000 ether);
        assertEq(sp.unusedCampaign(alice), left, "the old sponsor keeps its unvested remainder");
        assertEq(sp.unusedCampaign(bob), 0);
        uint256 before = stakeCoin.balanceOf(alice);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertEq(stakeCoin.balanceOf(alice) - before, left);
        _skip(83 days);
        uint256 got = _exit(carol);
        assertApproxEqAbs(got, 1 ether - left + 100_000 ether, 2);
        assertLe(_coinIn(), 2);
    }

    /// A creator tops up its own campaign: the new budget covers the rest at a higher rate.
    function test_creatorTopsUp() public {
        _stakeFor(bob, 1000e18);
        _fund(alice, 3000 ether, 30 days);
        _skip(10 days);
        vm.prank(alice);
        factory.fundCampaign(p, 5000 ether, 20 days);
        assertEq(sp.unusedCampaign(alice), 2000 ether);
        _skip(20 days);
        assertApproxEqAbs(_exit(bob), 6000 ether, 2);
    }

    // ------------------------------------------------------------------ C3: pools without a factory

    function _createBy(address who, bytes32 salt) internal returns (StabilityPool s) {
        MarketParams memory mp = MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA2X",
            salt: salt,
            extraRewardToken: address(stakeCoin)
        });
        vm.prank(address(timelock));
        registry.setCreator(who, true);
        vm.prank(who);
        MarketAddresses memory m = registry.createMarket(mp);
        s = StabilityPool(m.stabilityPool);
    }

    function test_noFactoryRevertsCleanly() public {
        address[3] memory creators = [creator, address(new NotAFactory()), address(new JunkFactory())];
        for (uint256 i; i < 3; ++i) {
            StabilityPool s = _createBy(creators[i], bytes32(i + 1));
            vm.startPrank(creators[i]);
            stakeCoin.approve(address(s), 1 ether);
            vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
            s.startCampaign(1 ether, 1 days);
            vm.stopPrank();
        }
    }

    // ------------------------------------------------------------------ C4: settled mid-campaign

    function test_settledMidCampaign() public {
        _stakeFor(bob, 1000e18);
        _fund(alice, 30_000 ether, 30 days);
        _skip(10 days);
        vm.prank(alice);
        factory.requestClose(p);
        _skip(7 days);
        factory.settle(p);
        assertTrue(pool.settled());
        vm.prank(alice);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(1000 ether, 90 days);
        vm.prank(alice);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.fundCampaign(p, 1000 ether, 90 days);
        _skip(3 days); // day 20
        uint256 got = _exit(bob);
        assertApproxEqAbs(got, 20_000 ether, 2, "the schedule keeps running after settlement");
        assertEq(sp.totalDeposits(), 0);
        _skip(10 days);
        assertEq(sp.unusedCampaign(alice), 10_000 ether);
        vm.prank(alice);
        sp.claimUnusedCampaign();
        assertEq(got + 10_000 ether + _coinIn(), 30_000 ether);
        assertLe(_coinIn(), 2);
    }
}
