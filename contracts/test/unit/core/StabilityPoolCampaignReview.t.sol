// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "../periphery/MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";
import {Vm} from "forge-std/Vm.sol";

/// @notice A registry creator that answers every call with 320 bytes of 0xff: long enough to pass the length check,
///         but not a valid `Market` (enum and address words out of range).
contract WideJunkFactory {
    fallback() external {
        assembly {
            mstore(0, not(0))
            mstore(32, not(0))
            mstore(64, not(0))
            mstore(96, not(0))
            mstore(128, not(0))
            mstore(160, not(0))
            mstore(192, not(0))
            mstore(224, not(0))
            mstore(256, not(0))
            mstore(288, not(0))
            return(0, 320)
        }
    }
}

/// @notice Independent review of the campaign and dust fixes: stateful conservation, the phantom-dust bound, the
///         queue against flash deposits, replacement edge cases and the non-factory lookups.
contract StabilityPoolCampaignReviewTest is MarketFactoryBase {
    address internal p;
    address[4] internal who;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        _approveHolder(alice);
        vm.prank(alice);
        stakeCoin.approve(address(sp), type(uint256).max);
        who = [bob, carol, dave, keeper];
    }

    // ------------------------------------------------------------------ helpers

    function _give(address to, uint256 amount) internal {
        vm.prank(alice);
        sUSD.transfer(to, amount);
    }

    function _stakeFrom(address to, uint256 amount) internal {
        _give(to, amount);
        _stake(to, amount);
    }

    function _offset(uint256 debt) internal {
        vm.startPrank(p);
        sp.offset(debt, 0);
        sUSD.burn(address(sp), debt);
        vm.stopPrank();
    }

    function _skip(uint256 dt) internal {
        vm.warp(block.timestamp + dt);
        _fresh();
    }

    function _claimExtra(address a) internal returns (uint256 got) {
        vm.prank(a);
        (,, got) = sp.claim(a);
    }

    function _exit(address a) internal returns (uint256 got) {
        vm.startPrank(a);
        sp.withdraw(type(uint256).max, a);
        (,, got) = sp.claim(a);
        vm.stopPrank();
    }

    function _fund(uint256 amount, uint64 duration) internal {
        stakeCoin.mint(alice, amount);
        vm.prank(alice);
        sp.startCampaign(amount, duration);
    }

    /// @dev The smallest budget over `duration` that the replacement rule accepts now.
    function _minReplacement(uint64 duration) internal view returns (uint256 amount, bool possible) {
        (, uint256 budget, uint64 start, uint64 end, uint256 released) = sp.campaign();
        if (block.timestamp >= end) return (WAD, true);
        if (block.timestamp + duration < end) return (0, false);
        uint256 vested = budget * (block.timestamp - start) / (end - start);
        if (vested < released) vested = released;
        uint256 left = budget - vested;
        uint256 span = end - block.timestamp;
        amount = (left * duration + span - 1) / span;
        if (amount < WAD) amount = WAD;
        possible = amount <= type(uint128).max;
    }

    // ------------------------------------------------------------------ conservation under random actions

    /// Random deposits (some below the dust threshold), withdrawals, full exits, moves, offsets, claims, sponsor
    /// claims, extra-token streams and campaign replacements. At every step the sponsor's view equals what a claim pays. At the end every MORE that entered
    /// is paid to a staker, refunded to the sponsor, still queued in the extra stream, or rounding residual.
    function testFuzz_statefulConservation(uint256 seed) public {
        uint256 budgets;
        uint256 streamed;
        uint256 paid;
        uint256 refunded;
        deal(address(sUSD), alice, 1e24, true);
        _stakeFrom(bob, 400e18);
        _fund(1000 ether, 30 days);
        budgets += 1000 ether;
        for (uint256 i; i < 40; ++i) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint256 op = r % 10;
            address a = who[(r >> 8) % 4];
            uint256 x = r >> 16;
            if (op == 0) {
                // Deposit, sometimes a dust-sized one.
                uint256 amt = (x % 3 == 0) ? 1 + (x >> 4) % 2e12 : 1e18 + (x >> 4) % 300e18;
                if (sUSD.balanceOf(alice) < amt) continue;
                _stakeFrom(a, amt);
            } else if (op == 1) {
                uint256 have = sp.depositOf(a);
                if (have == 0) continue;
                vm.startPrank(a);
                sp.withdraw(1 + x % have, a);
                vm.stopPrank();
            } else if (op == 2) {
                uint256 avail = sp.availableForOffset();
                if (avail == 0) continue;
                _offset(1 + x % avail);
            } else if (op == 3) {
                _skip(x % 10 days);
            } else if (op == 4) {
                // Replace (or start) a campaign with the smallest accepted budget plus a random extra.
                uint64 d = uint64(1 days + x % 89 days);
                (uint256 amt, bool ok) = _minReplacement(d);
                if (!ok) {
                    stakeCoin.mint(alice, 1000 ether);
                    vm.prank(alice);
                    vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
                    sp.startCampaign(1000 ether, d);
                    continue;
                }
                amt += (x >> 32) % 1000 ether;
                _fund(amt, d);
                budgets += amt;
            } else if (op == 5) {
                paid += _claimExtra(a);
            } else if (op == 6) {
                uint256 owed = sp.unusedCampaign(alice);
                if (owed == 0) continue;
                uint256 before = stakeCoin.balanceOf(alice);
                vm.prank(alice);
                sp.claimUnusedCampaign();
                assertEq(stakeCoin.balanceOf(alice) - before, owed, "view matches claim");
                refunded += owed;
            } else if (op == 7) {
                uint256 have = sp.depositOf(a);
                if (have == 0) continue;
                address to = who[(x >> 4) % 4];
                vm.prank(a);
                sp.moveDeposit(to, 1 + x % have);
            } else if (op == 9) {
                // Everybody leaves: the pool is down to phantom dust until the next deposit.
                for (uint256 k; k < 4; ++k) {
                    paid += _exit(who[k]);
                }
                assertLe(sp.totalDeposits(), 100, "phantom dust after a full exit is a few wei");
            } else {
                uint256 amt = 1 + x % 500 ether;
                stakeCoin.mint(keeper, amt);
                vm.startPrank(keeper);
                stakeCoin.approve(address(sp), amt);
                sp.addExtraReward(amt);
                vm.stopPrank();
                streamed += amt;
            }
        }
        (,,, uint64 end,) = sp.campaign();
        if (block.timestamp < end) _skip(end - block.timestamp);
        _skip(3 days + 1);
        for (uint256 k; k < 4; ++k) {
            paid += _exit(who[k]);
        }
        assertLe(sp.totalDeposits(), 100, "only a few phantom wei are left");
        uint256 owedEnd = sp.unusedCampaign(alice);
        if (owedEnd > 0) {
            uint256 before = stakeCoin.balanceOf(alice);
            vm.prank(alice);
            sp.claimUnusedCampaign();
            assertEq(stakeCoin.balanceOf(alice) - before, owedEnd, "view matches claim at the end");
            refunded += owedEnd;
        }
        StabilityPool.Stream memory st = sp.streamOf(2);
        uint256 parked = st.queued + st.remaining;
        uint256 residual = stakeCoin.balanceOf(address(sp)) - parked;
        assertEq(paid + refunded + parked + residual, budgets + streamed, "every MORE is accounted for");
        // Rounding plus the phantom wei's pro-rata share, which is largest when the real stake is just above the
        // threshold: at most phantom / DUST_DEPOSITS of what is distributed (see test_phantomShareNearThreshold),
        // with phantom at most 100 wei here.
        assertLe(residual, (budgets + streamed) * 100 / 1e12 + 1e6, "residual is bounded rounding dust");
        emit log_named_uint("residual wei", residual);
    }

    // ------------------------------------------------------------------ the dust bound

    /// Many stakers settle after each of many offsets (the worst case for phantom growth), then all leave. The
    /// phantom stays within (stakers + 2) wei per offset, far below the threshold.
    function test_phantomBoundManyStakersManyOffsets() public {
        uint256 n = 30;
        uint256 rounds = 30;
        address[] memory s = new address[](n);
        for (uint256 i; i < n; ++i) {
            s[i] = makeAddr(string(abi.encode(i)));
        }
        // Large odd stakes, so every offset changes P with a remainder.
        deal(address(sUSD), alice, 1e33, true);
        for (uint256 i; i < n; ++i) {
            _stakeFrom(s[i], 1e30 / n + 7919 * i + 13);
        }
        for (uint256 k; k < rounds; ++k) {
            uint256 avail = sp.availableForOffset();
            _offset(avail / 7 + k * 104_729 + 1);
            _skip(1);
            for (uint256 i; i < n; ++i) {
                _claimExtra(s[i]); // settles at the new P
            }
            // Top the pool back up so later offsets stay large.
            _stakeFrom(s[k % n], sp.totalDeposits() / 6 + 3);
        }
        for (uint256 i; i < n; ++i) {
            _exit(s[i]);
        }
        uint256 phantom = sp.totalDeposits();
        emit log_named_uint("phantom wei after 30 stakers x 30 offsets at ~1e12 sUSD", phantom);
        assertLe(phantom, rounds * (n + 2), "within the stated per-offset bound");
        assertLt(phantom * 1e6, sp.DUST_DEPOSITS(), "a million times below the threshold");
    }

    /// The phantom wei's share is largest when the real stake sits just above the threshold: here 1e12 staked over
    /// a few phantom wei loses about phantom / 1e12 of the campaign (a few nano-MORE per 1,000 MORE).
    function test_phantomShareNearThreshold() public {
        _stakeFrom(bob, 1333e18 + 7);
        _stakeFrom(carol, 1444e18 + 13);
        _offset(1333e18);
        _exit(bob);
        _exit(carol);
        uint256 phantom = sp.totalDeposits();
        assertGt(phantom, 0);
        _stakeFrom(dave, sp.DUST_DEPOSITS());
        _fund(1000 ether, 1 days);
        _skip(1 days);
        uint256 got = _exit(dave);
        uint256 lost = 1000 ether - got;
        emit log_named_uint("phantom wei", phantom);
        emit log_named_uint("campaign wei lost to phantom", lost);
        assertLe(lost, 1000 ether * phantom / 1e12 + 2);
        assertGt(lost, 0);
    }

    // ------------------------------------------------------------------ the queue against flash deposits

    /// After a dust period the queued rewards restart over REWARD_PERIOD: a deposit, claim and withdrawal in one
    /// transaction gets nothing, and the queue still reaches stakers who stay.
    function test_flashDepositGetsNoQueuedRewards() public {
        _stakeFrom(bob, 100e18);
        vm.prank(bob);
        sp.withdraw(type(uint256).max, bob);
        assertLt(sp.totalDeposits(), sp.DUST_DEPOSITS());
        stakeCoin.mint(keeper, 900 ether);
        vm.startPrank(keeper);
        stakeCoin.approve(address(sp), 900 ether);
        sp.addExtraReward(900 ether);
        vm.stopPrank();
        _skip(3 days);
        // Flash: deposit, claim, withdraw, claim, all at one timestamp.
        deal(address(sUSD), carol, 1e27, true);
        _stake(carol, 1e27);
        uint256 got = _claimExtra(carol);
        got += _exit(carol);
        assertEq(got, 0, "no queued reward in the same block");
        assertEq(sp.streamOf(2).remaining, 900 ether, "the queue restarted as a 3-day stream");
        // A staker who stays earns the stream over the period.
        _stakeFrom(dave, 10e18);
        _skip(3 days);
        assertApproxEqAbs(_exit(dave), 900 ether, 10);
    }

    // ------------------------------------------------------------------ replacement edges

    /// At exactly the old end the old campaign is finished: a new one of any length starts, the old budget went to
    /// the staker in full and nothing is refunded.
    function test_replaceAtExactEnd() public {
        _stakeFrom(bob, 100e18);
        _fund(900 ether, 9 days);
        _skip(9 days);
        vm.recordLogs();
        _fund(1 ether, 1 days);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IStabilityPool.CampaignReplaced.selector, "not a replacement");
        }
        assertEq(sp.unusedCampaign(alice), 0, "nothing refundable");
        (,,,, uint256 released) = sp.campaign();
        assertEq(released, 0);
        _skip(1 days);
        assertApproxEqAbs(_exit(bob), 901 ether, 2);
    }

    /// The largest budgets and longest spans do not overflow the rate check; equality is accepted.
    function test_replaceAtMaxValues() public {
        _stakeFrom(bob, 100e18);
        uint256 max = type(uint128).max;
        _fund(max / 2, 90 days);
        _skip(1 days);
        (uint256 amt, bool ok) = _minReplacement(90 days);
        assertTrue(ok);
        stakeCoin.mint(alice, amt);
        vm.prank(alice);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        sp.startCampaign(amt - 1, 90 days); // one wei under the remaining rate
        _fund(amt, 90 days); // exactly the remaining rate
        _fund(max, 90 days); // the largest budget
        (, uint256 budget,,,) = sp.campaign();
        assertEq(budget, max);
    }

    /// The creator cannot use replacement to take back MORE already vested to stakers.
    function test_replaceNeverClawsBackVested() public {
        _stakeFrom(bob, 100e18);
        _fund(9000 ether, 90 days);
        _skip(45 days);
        (,, uint256 pending) = sp.pendingOf(bob);
        _fund(4500 ether, 45 days);
        (,, uint256 after_) = sp.pendingOf(bob);
        assertEq(after_, pending, "vested MORE stays with the staker");
        assertEq(sp.unusedCampaign(alice), 4500 ether, "only the unvested half is refundable");
    }

    // ------------------------------------------------------------------ C3: non-factory creators

    /// A governance-approved registry creator that is not a MarketFactory but returns 320 or more bytes of junk
    /// must still revert `InvalidCampaign`, not an empty decoding revert.
    function test_wideJunkCreatorRevertsCleanly() public {
        address junk = address(new WideJunkFactory());
        MarketParams memory mp = MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA2X",
            salt: bytes32(uint256(7)),
            extraRewardToken: address(stakeCoin)
        });
        vm.prank(address(timelock));
        registry.setCreator(junk, true);
        vm.prank(junk);
        StabilityPool s = StabilityPool(registry.createMarket(mp).stabilityPool);
        stakeCoin.mint(junk, 1 ether);
        vm.startPrank(junk);
        stakeCoin.approve(address(s), 1 ether);
        vm.expectRevert(IStabilityPool.InvalidCampaign.selector);
        s.startCampaign(1 ether, 1 days);
        vm.stopPrank();
    }
}
