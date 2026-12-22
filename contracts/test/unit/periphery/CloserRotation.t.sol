// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import {SettleReceiver} from "../core/PoolSettle.t.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";

/// @notice Closer rotation (decision M2): a replaced factory keeps closing and settling its own pools, cannot open
///         new ones, and no pool skips the shared cap or the pool limit; pools with no recorded closer stay
///         removable by the current closer or the timelock.
contract CloserRotationTest is MarketFactoryBase {
    address internal p;
    MarketFactory internal f2;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        f2 = _deployFactory(address(stakeCoin)); // becomes creator and closer; the old factory stays a creator
        _fundCreatorWith(bob, address(stakeCoin), address(f2));
    }

    function test_closer_is_recorded_at_creation() public view {
        assertEq(registry.closerOf(p), address(factory));
        assertEq(registry.closer(), address(f2));
    }

    function test_old_factory_still_closes_and_settles_its_pool() public {
        uint256 before = stakeCoin.balanceOf(alice);
        vm.prank(alice);
        factory.requestClose(p);
        assertTrue(registry.marketClosing(p));
        vm.warp(block.timestamp + 7 days);
        _fresh();
        factory.settle(p);
        assertTrue(ILeveragePool(p).settled());
        assertEq(registry.activeCount(address(stock)), 0, "slot freed");
        assertEq(stakeCoin.balanceOf(alice) - before, STAKE, "bond returned");
        _assertStakeBooks();
    }

    function test_old_factory_takeover_and_emergency_paths_still_work() public {
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        factory.takeOver(p);
        assertFalse(registry.marketClosing(p), "deposits reopened through the old factory");
        assertEq(_info(p).creator, bob);

        vm.prank(guardian);
        factory.emergencyClose(p);
        _fresh();
        factory.settle(p);
        assertTrue(ILeveragePool(p).settled());
        assertEq(registry.activeCount(address(stock)), 0);
    }

    function test_new_closer_cannot_touch_the_old_factory_pools() public {
        vm.startPrank(address(f2));
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.setClosing(p, true);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.settleMarket(p, address(sv), 0);
        vm.stopPrank();
        vm.prank(address(timelock));
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.settleMarket(p, address(sv), 0);
    }

    function test_old_factory_cannot_open_after_rotation() public {
        vm.startPrank(alice);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        factory.createRange(address(stock), LEV, 0, 0, 160, 180, 0, 0, 0, 0);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        factory.createWithFees(address(stock), Tier.X2, LEV, 0, 0, 5, 5, 0, 15);
        vm.stopPrank();
        assertEq(registry.activeCount(address(stock)), 1);
    }

    function test_old_pools_count_for_the_new_factory() public {
        uint256 oldValue = ILeveragePool(p).state().valueUsd;
        assertEq(f2.stakeFor(address(stock)), STAKE * 5 / 4, "the old pool holds a slot");
        assertEq(registry.stockRoom(address(stock), address(0)), CAP - oldValue);
        vm.prank(bob);
        address q = f2.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        assertEq(registry.closerOf(q), address(f2));
        assertEq(ILeveragePool(q).mintCap(), CAP - oldValue, "the new pool's cap excludes the old pool's value");
        assertEq(registry.activeCount(address(stock)), 2);
    }

    // ---------------------------------------------------------------- pools with no recorded closer

    function test_pool_of_another_creator_holds_a_slot_and_can_be_removed() public {
        _openV2(Tier.X2, address(0), 100e18, 0, carol, carol);
        address outside = address(pool);
        assertEq(registry.closerOf(outside), address(0));
        assertEq(registry.activeCount(address(stock)), 2);
        uint256 room = registry.stockRoom(address(stock), address(0));
        assertEq(room, CAP - ILeveragePool(p).state().valueUsd - ILeveragePool(outside).state().valueUsd);

        // Neither factory knows it, so the timelock settles it directly.
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        f2.settle(outside);
        vm.prank(alice);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.settleMarket(outside, address(sv), 0);
        SettleReceiver rcv = new SettleReceiver();
        vm.prank(address(timelock));
        registry.settleMarket(outside, address(rcv), 0);
        assertTrue(ILeveragePool(outside).settled());
        assertEq(registry.activeCount(address(stock)), 1);
        assertEq(registry.activePools(address(stock))[0], p);
    }

    function test_pool_of_another_creator_follows_the_current_closer() public {
        _openV2(Tier.X2, address(0), 100e18, 0, carol, carol);
        address outside = address(pool);
        vm.prank(address(timelock));
        registry.setCloser(dave);
        vm.prank(address(f2));
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.setClosing(outside, true);
        vm.prank(dave);
        registry.setClosing(outside, true);
        assertTrue(registry.marketClosing(outside));
    }
}
