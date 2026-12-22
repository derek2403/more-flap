// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {MarketRegistry} from "../../../src/core/MarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice Market slots (decision M1): the launch bond grows with the open pools of a stock, over all creators,
///         and is refunded exactly; the 16-pool limit; the open-pools views.
contract MarketSlotsTest is MarketFactoryBase {
    uint256 internal constant BPS_ = 10_000;

    /// @dev Funds `who` with exactly the current bond and the opening stock, then opens a 2x market.
    function _openFunded(address who) internal returns (address p, uint256 bond) {
        bond = factory.stakeFor(address(stock));
        stakeCoin.mint(who, bond);
        stock.mint(who, LEV + DOL);
        vm.startPrank(who);
        stakeCoin.approve(address(factory), bond);
        stock.approve(address(factory), LEV + DOL);
        p = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.stopPrank();
    }

    function _settleNow(address p) internal {
        vm.prank(guardian);
        factory.emergencyClose(p);
        _fresh();
        factory.settle(p);
    }

    // ---------------------------------------------------------------- bond

    function test_defaults_and_minimum_stake() public view {
        assertEq(factory.slotStepBps(), 2500);
        assertEq(factory.MIN_LAUNCH_STAKE(), 100_000e18);
        assertEq(factory.stakeFor(address(stock)), STAKE, "no open pool: the plain stake");
    }

    function test_bond_grows_with_open_pools_of_any_creator() public {
        uint256[4] memory expected = [STAKE, STAKE * 5 / 4, STAKE * 3 / 2, STAKE * 7 / 4];
        address[4] memory who = [acct(100), acct(101), acct(100), acct(102)];
        for (uint256 i; i < 4; ++i) {
            assertEq(registry.activeCount(address(stock)), i);
            (address p, uint256 bond) = _openFunded(who[i]);
            assertEq(bond, expected[i], "bond");
            assertEq(_info(p).stake, bond, "stored stake");
            assertEq(stakeCoin.balanceOf(who[i]), 0, "exactly the bond was taken");
        }
        assertEq(factory.totalStaked(), STAKE * 11 / 2);
        _assertStakeBooks();
    }

    function test_bond_counts_pools_made_outside_the_factory() public {
        // A pool made directly at the registry by another creator also holds a slot of the stock.
        _create(Tier.X2, true, bytes32("outside"));
        assertEq(registry.activeCount(address(stock)), 1);
        assertEq(factory.stakeFor(address(stock)), STAKE * 5 / 4);
    }

    function test_bond_ignores_other_stocks_and_settled_pools() public {
        (address p,) = _openFunded(acct(100));
        (address q,) = _openFunded(acct(101));
        assertEq(factory.stakeFor(address(stock)), STAKE * 3 / 2);
        _settleNow(p);
        assertEq(factory.stakeFor(address(stock)), STAKE * 5 / 4, "a settled pool frees its step");
        _settleNow(q);
        assertEq(factory.stakeFor(address(stock)), STAKE);
        assertEq(factory.stakeFor(address(0xBEEF)), STAKE, "another stock has its own count");
    }

    function test_refund_is_the_exact_bond_taken() public {
        (address p1, uint256 b1) = _openFunded(acct(100));
        (address p2, uint256 b2) = _openFunded(acct(101));
        (address p3, uint256 b3) = _openFunded(acct(102));
        // Settling out of order returns each creator exactly what it locked, whatever the step is now.
        vm.prank(address(timelock));
        factory.setSlotStepBps(10_000);
        _settleNow(p2);
        assertEq(stakeCoin.balanceOf(acct(101)), b2);
        _settleNow(p1);
        assertEq(stakeCoin.balanceOf(acct(100)), b1);
        _settleNow(p3);
        assertEq(stakeCoin.balanceOf(acct(102)), b3);
        assertEq(factory.totalStaked(), 0);
        assertEq(stakeCoin.balanceOf(address(factory)), 0);
    }

    function testFuzz_bond_and_refund_are_exact(uint16 stepSeed, uint8 countSeed, uint256 orderSeed) public {
        uint256 step = bound(stepSeed, 0, 10_000);
        uint256 n = bound(countSeed, 1, 8);
        vm.prank(address(timelock));
        factory.setSlotStepBps(step);
        address[] memory pools = new address[](n);
        uint256[] memory bonds = new uint256[](n);
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            (pools[i], bonds[i]) = _openFunded(acct(200 + i));
            assertEq(bonds[i], STAKE * (BPS_ + step * i) / BPS_);
            sum += bonds[i];
        }
        assertEq(factory.totalStaked(), sum);
        for (uint256 k; k < n; ++k) {
            uint256 i = (orderSeed % n + k * 7) % n;
            while (_info(pools[i]).state == IMarketFactory.State.Settled) i = (i + 1) % n;
            _settleNow(pools[i]);
            assertEq(stakeCoin.balanceOf(acct(200 + i)), bonds[i], "exact refund");
        }
        assertEq(factory.totalStaked(), 0);
        _assertStakeBooks();
    }

    function test_takeover_locks_the_current_slot_bond() public {
        (address p1,) = _openFunded(acct(100));
        _openFunded(acct(101));
        vm.prank(acct(100));
        factory.requestClose(p1);
        // Two pools are open: the slot costs what the second one cost (review fix, see MarketsReview.t.sol).
        uint256 bond = factory.takeOverStake(p1);
        assertEq(bond, STAKE * 5 / 4);
        stakeCoin.mint(carol, bond);
        vm.startPrank(carol);
        stakeCoin.approve(address(factory), bond);
        factory.takeOver(p1);
        vm.stopPrank();
        assertEq(_info(p1).stake, bond);
        assertEq(stakeCoin.balanceOf(acct(100)), STAKE, "old creator refunded its own bond");
        _assertStakeBooks();
    }

    // ---------------------------------------------------------------- slot step setting

    function test_slotStep_setting() public {
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.setSlotStepBps(0);

        vm.startPrank(address(timelock));
        vm.expectEmit(true, false, false, true, address(factory));
        emit IMarketFactory.SettingChanged("slotStepBps", 2500, 0);
        factory.setSlotStepBps(0);
        factory.setSlotStepBps(10_000);
        (bool ok, bytes memory ret) = address(factory).call(abi.encodeCall(factory.setSlotStepBps, (10_001)));
        vm.stopPrank();
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(IMarketFactory.OutOfBounds.selector, bytes32("slotStepBps")));
        assertEq(factory.slotStepBps(), 10_000);

        _openFunded(acct(100));
        assertEq(factory.stakeFor(address(stock)), 2 * STAKE, "+100% per open pool");
    }

    function test_launchStake_cannot_go_below_the_new_minimum() public {
        vm.startPrank(address(timelock));
        factory.setLaunchStake(100_000e18);
        (bool ok, bytes memory ret) = address(factory).call(abi.encodeCall(factory.setLaunchStake, (100_000e18 - 1)));
        vm.stopPrank();
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(IMarketFactory.OutOfBounds.selector, bytes32("launchStake")));
    }

    // ---------------------------------------------------------------- 16-pool limit

    function test_sixteen_pool_limit_counts_every_creator_and_frees_on_settle() public {
        // One pool by another registry creator, fifteen by the factory.
        _create(Tier.X2, true, bytes32("outside"));
        address outside = address(pool);
        address[] memory made = new address[](15);
        uint256 total;
        for (uint256 i; i < 15; ++i) {
            uint256 bond;
            (made[i], bond) = _openFunded(acct(300 + i));
            total += bond;
        }
        assertEq(registry.activeCount(address(stock)), 16);
        // 16 pools: the plain stake 15 times plus 25% x (1 + ... + 15).
        assertEq(total, STAKE * 15 + STAKE / 4 * 120);
        assertEq(registry.stockRoom(address(stock), address(0)), 0, "no room for a new pool");
        (, uint256 capacity,) = factory.openingInfo(address(stock));
        assertEq(capacity, 0);

        uint256 next = factory.stakeFor(address(stock));
        stakeCoin.mint(dave, next);
        stock.mint(dave, LEV);
        vm.startPrank(dave);
        stakeCoin.approve(address(factory), next);
        stock.approve(address(factory), LEV);
        vm.expectRevert(MarketRegistry.TooManyPools.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, 0, 0);
        vm.expectRevert(MarketRegistry.TooManyPools.selector);
        factory.createRange(address(stock), LEV, 0, 0, 160, 180, 0, 0, 0, 0);
        vm.stopPrank();
        vm.prank(creator);
        vm.expectRevert(MarketRegistry.TooManyPools.selector);
        registry.createMarket(
            MarketParams({
                stock: address(stock),
                tier: Tier.X2,
                initialNav: NAV0,
                capacityUsd: CAP,
                leverageOpen: true,
                label: "NVDA2X",
                salt: bytes32("seventeenth"),
                extraRewardToken: address(usd)
            })
        );

        // Settling one frees one slot; the next opening succeeds at the lower bond.
        _settleNow(made[3]);
        assertEq(registry.activeCount(address(stock)), 15);
        assertEq(factory.stakeFor(address(stock)), STAKE * (BPS_ + 2500 * 15) / BPS_);
        stakeCoin.mint(dave, STAKE);
        vm.startPrank(dave);
        stakeCoin.approve(address(factory), factory.stakeFor(address(stock)));
        address again = factory.createMarket(address(stock), Tier.X2, LEV, 0, 0);
        vm.stopPrank();
        assertEq(registry.activeCount(address(stock)), 16);

        // The open-pools view lists exactly the unsettled pools.
        address[] memory open = registry.activePools(address(stock));
        assertEq(open.length, 16);
        bool sawOutside;
        bool sawAgain;
        for (uint256 i; i < open.length; ++i) {
            assertTrue(open[i] != made[3], "settled pool removed");
            if (open[i] == outside) sawOutside = true;
            if (open[i] == again) sawAgain = true;
        }
        assertTrue(sawOutside && sawAgain);
    }
}
