// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {PoolSwapLib} from "../../../src/libraries/PoolSwapLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @notice Price moves, zones and rebalances (U-C02..U-C06).
contract PoolRebalanceTest is CoreFixture {
    uint256 internal constant TOL = 1e12;

    // ------------------------------------------------------------------
    // U-C02: price-move table (SPEC-CORE §11.2)
    // ------------------------------------------------------------------

    function _row(uint256 p, uint256 v, int256 e, uint256 nav, uint256 lev, uint256 cr, Zone z) internal {
        _price(p);
        PoolState memory s = pool.state();
        assertEq(s.valueUsd, v, "V");
        assertEq(s.equityUsd, e, "E");
        assertEq(s.nav, nav, "NAV");
        assertApproxEqAbs(s.leverage, lev, 1e15, "L");
        assertEq(s.backing, cr, "CR");
        assertEq(uint8(s.zone), uint8(z), "zone");
    }

    function test_moves_2x() public {
        _openCore(Tier.X2);
        _row(110e18, 22_000e18, 12_000e18, 12e18, 1.833e18, 2.2e18, Zone.Buy);
        _row(90e18, 18_000e18, 8000e18, 8e18, 2.25e18, 1.8e18, Zone.Sell);
        _row(70e18, 14_000e18, 4000e18, 4e18, 3.5e18, 1.4e18, Zone.Sell);
    }

    function test_moves_15x() public {
        _openCore(Tier.X1_5);
        _row(110e18, 16_500e18, 11_500e18, 11.5e18, 1.435e18, 3.3e18, Zone.InBand);
        _row(90e18, 13_500e18, 8500e18, 8.5e18, 1.588e18, 2.7e18, Zone.InBand);
        _row(70e18, 10_500e18, 5500e18, 5.5e18, 1.909e18, 2.1e18, Zone.Sell);
    }

    /// U-C03: zone triggers (SPEC-CORE §11.3).
    function test_zoneTriggers() public {
        _openCore(Tier.X2);
        _price(95.4546e18);
        assertEq(uint8(pool.state().zone), uint8(Zone.InBand));
        _price(95.4545e18);
        assertEq(uint8(pool.state().zone), uint8(Zone.Sell));
        _price(108.8235e18);
        assertEq(uint8(pool.state().zone), uint8(Zone.InBand));
        _price(108.8236e18);
        assertEq(uint8(pool.state().zone), uint8(Zone.Buy));
    }

    // ------------------------------------------------------------------
    // U-C04: sell-zone rebalance through the StabilityPool (SPEC-CORE §11.4)
    // ------------------------------------------------------------------

    function _expectSp(uint256 p, uint256 c0, uint256 s0, uint256 t) internal returns (uint256 d, uint256 q) {
        uint256 e = c0 * p / 1e18 - s0;
        uint256 te = FixedPointMathLib.fullMulDiv(t, e, 1e18);
        uint256 y = FixedPointMathLib.fullMulDiv(c0 * p / 1e18 - te, 1e18, 1e18 - t * 100 / 10_000);
        d = y * 9900 / 10_000;
        q = FixedPointMathLib.fullMulDiv(d, 1e22, p * 9900);
        vm.prank(keeper);
        (uint256 before, uint256 afterL) = pool.rebalance();
        assertGt(before, afterL);
        assertGe(afterL + TOL, t);
        assertApproxEqAbs(afterL, t, TOL);
    }

    function test_rebalanceSp_2x_minus10() public {
        _openCore(Tier.X2);
        _stake(carol, 10_000e18);
        _price(90e18);
        (uint256 d, uint256 q) = _expectSp(90e18, 200e18, 10_000e18, 2e18);
        assertApproxEqAbs(d, 2020.408163265306122448e18, 1e6);
        assertApproxEqAbs(q, 22.675736961451247165e18, 1e6);
        assertEq(pool.collateral(), 200e18 - q);
        assertEq(sUSD.totalSupply(), 10_000e18 - d);
        assertEq(stock.balanceOf(address(sp)), q);
        assertEq(sp.totalDeposits(), 10_000e18 - d);
        PoolState memory s = pool.state();
        assertApproxEqAbs(s.nav, 7.9796e18, 1e14);
    }

    function test_rebalanceSp_2x_minus30() public {
        _openCore(Tier.X2);
        _stake(carol, 10_000e18);
        _looseGuard();
        _price(70e18);
        (uint256 d, uint256 q) = _expectSp(70e18, 200e18, 10_000e18, 2e18);
        assertApproxEqAbs(d, 6061.224489795918367346e18, 1e6);
        assertApproxEqAbs(q, 87.463556851311953352e18, 1e6);
        assertApproxEqAbs(pool.state().nav, 3.9388e18, 1e14);
    }

    function test_rebalanceSp_15x_minus30() public {
        _openCore(Tier.X1_5);
        _stake(carol, 5000e18);
        _looseGuard();
        _price(70e18);
        (uint256 d, uint256 q) = _expectSp(70e18, 150e18, 5000e18, 1.5e18);
        assertApproxEqAbs(d, 2261.42131979695431472e18, 1e6);
        assertApproxEqRel(q, 32.6323e18, 1e13); // 0.001%
        assertApproxEqAbs(pool.collateral(), 117.3677e18, 1e14);
    }

    function test_rebalance_inBand_reverts() public {
        _openCore(Tier.X2);
        vm.expectRevert(ILeveragePool.InBand.selector);
        pool.rebalance();
    }

    // ------------------------------------------------------------------
    // U-C05: DEX route when the StabilityPool is empty (V2 and V3)
    // ------------------------------------------------------------------

    function _openWithReserve() internal {
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        _openCore(Tier.X2);
        usd.mint(address(v2), 1_000_000e18);
        usd.mint(address(v3), 1_000_000e18);
        stock.mint(address(v2), 1_000_000e18);
        stock.mint(address(v3), 1_000_000e18);
    }

    function _route(uint8 kind, address router, address mid, uint24 f1, uint24 f2, uint128 chunk) internal {
        vm.prank(address(timelock));
        risk.setDexRoute(address(stock), kind, router, mid, f1, f2, 100, chunk, 300);
    }

    function test_dexV2_sellChunk() public {
        _openWithReserve();
        _route(0, address(v2), address(0), 0, 0, 5000e18);
        v2.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        vm.prank(keeper);
        (, uint256 afterL) = pool.rebalance();
        assertApproxEqAbs(v2.lastAmountIn(), 22.222222222222222222e18, 1);
        assertApproxEqAbs(pool.reserveBalance(), 2000e18, 1e3);
        assertApproxEqAbs(pool.collateral(), 177.777777777777777778e18, 1);
        assertApproxEqAbs(afterL, 2e18, TOL);
        assertEq(v2.lastPathLength(), 2);
        assertEq(pool.lastDexTime(), block.timestamp);
        assertEq(usd.balanceOf(address(pool)), pool.reserveBalance());
    }

    function test_dex_chunkCap_and_cooldown() public {
        _openWithReserve();
        _route(0, address(v2), address(0), 0, 0, 500e18);
        v2.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        pool.rebalance();
        assertApproxEqAbs(pool.reserveBalance(), 500e18, 1e3);
        assertEq(uint8(pool.state().zone), uint8(Zone.Sell));
        // second chunk inside the cooldown: nothing can move
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
        _warp(300);
        pool.rebalance();
        assertApproxEqAbs(pool.reserveBalance(), 1000e18, 1e3);
    }

    function test_dex_outputBelowMin() public {
        _openWithReserve();
        _route(0, address(v2), address(0), 0, 0, 5000e18);
        v2.setRate(address(stock), address(usd), 88e18); // 2.2% under the oracle: below the 1% bound
        _price(90e18);
        vm.expectRevert(bytes("MockRouter: INSUFFICIENT_OUTPUT"));
        pool.rebalance();
        v2.setIgnoreMin(true);
        vm.expectRevert(PoolSwapLib.DexOutputLow.selector);
        pool.rebalance();
        // exactly at the bound passes: minOut = ceil(stockIn * 90 * 0.99)
        v2.setRate(address(stock), address(usd), 89.1e18 + 1);
        pool.rebalance();
    }

    function test_dexV3_paths() public {
        _openWithReserve();
        address mid = address(0xBEEF);
        _route(1, address(v3), mid, 2500, 500, 5000e18);
        v3.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        pool.rebalance();
        assertEq(v3.lastPath(), abi.encodePacked(address(stock), uint24(2500), mid, uint24(500), address(usd)));
        // buy side reverses the fees: move into the buy zone and buy back with the reserve
        _warp(300);
        _price(100e18);
        v3.setRate(address(usd), address(stock), 0.01e18);
        pool.rebalance();
        assertEq(v3.lastPath(), abi.encodePacked(address(usd), uint24(500), mid, uint24(2500), address(stock)));
    }

    function test_dexV3_directPath() public {
        _openWithReserve();
        _route(1, address(v3), address(0), 2500, 0, 5000e18);
        v3.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        pool.rebalance();
        assertEq(v3.lastPath(), abi.encodePacked(address(stock), uint24(2500), address(usd)));
    }

    // ------------------------------------------------------------------
    // U-C06: buy zone
    // ------------------------------------------------------------------

    function test_buyZone_withReserve() public {
        _openWithReserve();
        _route(0, address(v2), address(0), 0, 0, 5000e18);
        v2.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        pool.rebalance(); // creates U ~ 2,000
        _warp(300);
        _price(103e18); // +14.4%: buy zone
        assertEq(uint8(pool.state().zone), uint8(Zone.Buy));
        v2.setRate(address(usd), address(stock), uint256(1e36) / 103e18);
        uint256 u0 = pool.reserveBalance();
        (, uint256 afterL) = pool.rebalance();
        assertLt(pool.reserveBalance(), u0);
        assertLe(afterL, 2e18 + TOL);
    }

    function test_buyZone_withoutReserve_reverts() public {
        _openCore(Tier.X2);
        _price(110e18);
        assertEq(uint8(pool.state().zone), uint8(Zone.Buy));
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
    }

    function test_sellZone_noRoute_reverts() public {
        _openCore(Tier.X2);
        _price(90e18); // empty SP, no DEX
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
    }

    function test_rebalance_noEquity_reverts() public {
        _openCore(Tier.X2);
        _jumpTo(45e18);
        vm.expectRevert(ILeveragePool.NoEquity.selector);
        pool.rebalance();
    }
}
