// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice Mint pause (U-C15) and the tighten-only, ramped ceiling (U-C16).
contract PauseCeilingTest is CoreFixture {
    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        _stake(carol, 5000e18);
        _fund(alice, 100e18, address(pool));
        _fund(vault, 100e18, address(pool));
        _fund(keeper, 100e18, address(pool));
    }

    function _assertMintsPaused() internal {
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollarAndStake(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(1e18, 0, vault);
    }

    function _assertExitsWork() internal {
        vm.prank(carol);
        pool.redeemDollar(10e18, 0, 0, carol);
        vm.prank(vault);
        pool.redeemLeverage(1e18, 0, vault);
        vm.prank(carol);
        sUSD.transfer(vault, 20e18);
        vm.prank(vault);
        pool.redeemPair(1e18, vault, 0, 0, vault);
        vm.prank(carol);
        pool.retireDollar(1e18);
        vm.prank(keeper);
        pool.donateCollateral(1e18);
        vm.prank(carol);
        sp.withdraw(1e18, carol);
        vm.prank(carol);
        sp.claim(carol);
        vm.prank(vault);
        pool.redeemDollarFor(carol, 1e18, 0, 0);
    }

    /// U-C15: global, stock and market pause.
    function test_pause_global() public {
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        assertTrue(registry.mintsPaused(address(pool)));
        _assertMintsPaused();
        _assertExitsWork();
    }

    function test_pause_stock_byGuardian() public {
        vm.prank(guardian);
        registry.setStockMintPaused(address(stock), true);
        _assertMintsPaused();
        _assertExitsWork();
    }

    function test_pause_market_byTimelock() public {
        vm.prank(address(timelock));
        registry.setMarketMintPaused(address(pool), true);
        _assertMintsPaused();
        _assertExitsWork();
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), false);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
    }

    function test_pause_onlyPauser() public {
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        registry.setGlobalMintPaused(true);
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        registry.setStockMintPaused(address(stock), true);
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        registry.setMarketMintPaused(address(pool), true);
    }

    /// U-C16: a cut from 2.10 to 1.30 ramps at 0.05 per day; gates and rate follow.
    function test_ceiling_ramp() public {
        vm.prank(multisig);
        risk.setCeiling(address(stock), 1.3e18);
        assertEq(risk.effectiveCeiling(address(stock)), 2.1e18);
        Band memory b = pool.effectiveBand();
        assertEq(b.sell, 2.1e18);
        _warp(1 days);
        assertEq(risk.effectiveCeiling(address(stock)), 2.05e18);
        b = pool.effectiveBand();
        assertEq(b.buy, 1.8e18);
        assertEq(b.target, 1.95e18);
        assertEq(b.sell, 2.05e18);
        // the sUSD mint headroom shrank: a $1,000 mint (L -> 2.10) is now above the sell line
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(10e18, 0, alice);
        // the rate follows: L ~ 2.0 sits above the new target 1.95
        pool.accrue();
        assertLt(pool.fundingRate(), 0.08e18);
        _warp(15 days);
        assertEq(risk.effectiveCeiling(address(stock)), 1.3e18);
        _warp(10 days);
        assertEq(risk.effectiveCeiling(address(stock)), 1.3e18);
        b = pool.effectiveBand();
        assertEq(b.buy, 1.05e18);
        assertEq(b.sell, 1.3e18);
    }

    /// U-C16: raising applies at once (timelock) and never exceeds the creation band.
    function test_ceiling_raise_and_bounds() public {
        vm.prank(guardian);
        risk.setCeiling(address(stock), 1.6e18);
        _warp(10 days);
        assertEq(risk.effectiveCeiling(address(stock)), 1.6e18);
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        risk.setCeiling(address(stock), 2.1e18);
        vm.prank(address(timelock));
        risk.setCeiling(address(stock), 2.1e18);
        assertEq(risk.effectiveCeiling(address(stock)), 2.1e18);
        assertEq(pool.effectiveBand().sell, 2.1e18);
        // a 1.5x market never goes above its creation band
        _create(Tier.X1_5, false, "x15");
        assertEq(pool.effectiveBand().sell, 1.6e18);
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSignature("OutOfBounds(bytes32)", bytes32("ceiling")));
        risk.setCeiling(address(stock), 1.29e18);
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        risk.setCeiling(address(stock), 1.5e18);
    }

    function test_ceiling_cutDuringRampStartsFromCurrent() public {
        vm.prank(multisig);
        risk.setCeiling(address(stock), 1.8e18);
        _warp(2 days); // effective 2.00
        vm.prank(multisig);
        risk.setCeiling(address(stock), 1.3e18);
        assertEq(risk.effectiveCeiling(address(stock)), 2e18);
        _warp(1 days);
        assertEq(risk.effectiveCeiling(address(stock)), 1.95e18);
    }
}
