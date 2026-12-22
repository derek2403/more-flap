// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {PriceGuardLib} from "../../../src/libraries/PriceGuardLib.sol";

/// @notice Configuration checks (decision M4), a ceiling shift on a Range pool, and the shared cap's pricing and
///         gas with a full stock (decision M3).
contract RegistryChecksTest is MarketFactoryBase {
    function _params(Tier tier, bytes32 salt) internal view returns (MarketParams memory) {
        return MarketParams({
            stock: address(stock),
            tier: tier,
            initialNav: 1e18,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "NVDA2X",
            salt: salt,
            extraRewardToken: address(stakeCoin)
        });
    }

    // ---------------------------------------------------------------- M4

    function test_createConfigured_rejects_strength_or_target_on_fixed_tiers() public {
        vm.startPrank(address(factory)); // the closer
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createConfigured(_params(Tier.X2, "a"), 10, 5, 3, 15, 50, 0);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createConfigured(_params(Tier.X1_5, "b"), 10, 5, 3, 15, 0, 150);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createConfigured(_params(Tier.X2, "c"), 10, 5, 3, 15, 1, 1);
        MarketAddresses memory m = registry.createConfigured(_params(Tier.X2, "d"), 10, 5, 3, 15, 0, 0);
        vm.stopPrank();
        assertEq(registry.rebalanceStrength(m.pool), 0);
    }

    // ---------------------------------------------------------------- Range pool under a ceiling cut

    function test_range_pool_follows_a_ceiling_cut() public {
        vm.prank(alice);
        address a = factory.createRange(address(stock), 100e18, 95e18, 0, 180, 210, 0, 15, 50, 0);
        _use(a);
        Band memory b = pool.effectiveBand();
        assertEq(b.buy, 1.8e18);
        assertEq(b.target, 1.95e18);
        assertEq(b.sell, 2.1e18);

        // The pauser cuts the ceiling to 2.0; it ramps down at 0.05 a day.
        vm.prank(multisig);
        risk.setCeiling(address(stock), 2e18);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        assertEq(risk.effectiveCeiling(address(stock)), 2.05e18);
        b = pool.effectiveBand();
        assertEq(b.sell, 2.05e18);
        assertEq(b.buy, 1.75e18);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        b = pool.effectiveBand();
        assertEq(b.buy, 1.7e18, "the whole band shifts down by the cut");
        assertEq(b.target, 1.85e18);
        assertEq(b.sell, 2e18);

        // Strength destinations stay inside the shifted band.
        uint256 sellTarget = lens.marketView(a).sellTarget;
        uint256 buyTarget = lens.marketView(a).buyTarget;
        assertEq(sellTarget, 1.85e18);
        assertEq(buyTarget, 1.85e18);
        assertGt(sellTarget, b.buy);
        assertLt(sellTarget, b.sell);

        // New Range pools must fit under the effective ceiling.
        vm.prank(bob);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        factory.createRange(address(stock), 100e18, 0, 0, 185, 205, 0, 15, 50, 0);
        vm.prank(bob);
        factory.createRange(address(stock), 100e18, 0, 0, 180, 200, 0, 15, 50, 0);

        // Leverage between the new and the old sell line now triggers a sell back to the shifted target.
        _use(a);
        _stake(alice, sUSD.balanceOf(alice));
        _price(95e18);
        uint256 lev = pool.state().leverage;
        assertGt(lev, 2e18);
        assertLt(lev, 2.1e18);
        (, uint256 afterLev) = pool.rebalance();
        assertApproxEqAbs(afterLev, sellTarget, 1e10);
    }

    // ---------------------------------------------------------------- M3: one price for the shared cap

    function test_shared_cap_uses_the_price_the_mint_accepts() public {
        address a = _openTier(alice, Tier.X2);
        address b = _openTier(bob, Tier.X2);
        uint256 bColl = ILeveragePool(b).collateral();

        // A move inside the step limit: the cap prices the other pool at the new price, which the mint accepts.
        _price(110e18);
        vm.prank(alice);
        gateway.depositLeverage(a, 1e18, 0);
        assertEq(ILeveragePool(a).lastGoodPrice(), 110e18);
        assertEq(registry.stockRoom(address(stock), a), CAP - bColl * ILeveragePool(a).lastGoodPrice() / 1e18);

        // A jump the guard refuses: the view still prices at the feed, but no mint or seed can use that room.
        _price(200e18);
        assertEq(registry.stockRoom(address(stock), a), CAP - bColl * 200);
        vm.prank(alice);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        gateway.depositLeverage(a, 1e18, 0);
    }

    function test_gas_of_the_shared_cap_with_sixteen_pools() public {
        vm.startPrank(address(timelock));
        factory.setLaunchStake(100_000e18);
        factory.setSlotStepBps(0);
        vm.stopPrank();
        address last;
        for (uint256 i; i < 16; ++i) {
            address who = acct(400 + i);
            _fundCreator(who);
            vm.prank(who);
            last = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        }
        assertEq(registry.activeCount(address(stock)), 16);
        _fresh();
        // Measure with cold storage, as a real transaction would see it.
        address[] memory open = registry.activePools(address(stock));
        for (uint256 i; i < open.length; ++i) {
            vm.cool(open[i]);
        }
        vm.cool(address(registry));
        vm.cool(address(risk));
        vm.cool(address(feed));
        uint256 g = gasleft();
        ILeveragePool(last).mintCap();
        uint256 capGas = g - gasleft();
        address minter = acct(400);
        for (uint256 i; i < open.length; ++i) {
            vm.cool(open[i]);
        }
        vm.cool(address(registry));
        vm.cool(address(risk));
        vm.cool(address(feed));
        g = gasleft();
        vm.prank(minter);
        gateway.depositLeverage(last, 1e18, 0);
        uint256 mintGas = g - gasleft();
        emit log_named_uint("mintCap gas, 16 pools", capGas);
        emit log_named_uint("depositLeverage gas, 16 pools", mintGas);
        assertLt(capGas, 400_000);
        assertLt(mintGas, 900_000);
    }
}
