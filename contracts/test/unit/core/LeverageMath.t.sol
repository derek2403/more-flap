// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import "../../../src/core/MoreTypes.sol";
import {LeverageMath} from "../../../src/libraries/LeverageMath.sol";

/// @notice LeverageMath: bands, zones, funding curve and sizing formulas (SPEC-CORE §1.3, §3.5, §10, §11).
contract LeverageMathTest is Test {
    FundingCurve internal curve = FundingCurve(0.15e18, 0.08e18, 0.02e18);

    function test_bandFor() public pure {
        Band memory b2 = LeverageMath.bandFor(Tier.X2);
        assertEq(b2.buy, 1.85e18);
        assertEq(b2.target, 2e18);
        assertEq(b2.sell, 2.1e18);
        Band memory b15 = LeverageMath.bandFor(Tier.X1_5);
        assertEq(b15.buy, 1.35e18);
        assertEq(b15.target, 1.5e18);
        assertEq(b15.sell, 1.6e18);
    }

    function test_effectiveBand_shiftsOnlyDown() public pure {
        Band memory b = LeverageMath.bandFor(Tier.X2);
        Band memory same = LeverageMath.effectiveBand(b, 2.1e18);
        assertEq(same.sell, 2.1e18);
        Band memory low = LeverageMath.effectiveBand(b, 1.3e18);
        assertEq(low.buy, 1.05e18);
        assertEq(low.target, 1.2e18);
        assertEq(low.sell, 1.3e18);
        // 1.5x tier: a ceiling above its sell line never loosens it.
        Band memory b15 = LeverageMath.effectiveBand(LeverageMath.bandFor(Tier.X1_5), 2.1e18);
        assertEq(b15.sell, 1.6e18);
        Band memory b15low = LeverageMath.effectiveBand(LeverageMath.bandFor(Tier.X1_5), 1.3e18);
        assertEq(b15low.buy, 1.05e18);
    }

    function test_leverage_rounding_and_negativeEquity() public pure {
        assertEq(LeverageMath.leverage(20_000e18, 10_000e18, false), 2e18);
        assertEq(LeverageMath.leverage(1, 3, false), 333_333_333_333_333_333);
        assertEq(LeverageMath.leverage(1, 3, true), 333_333_333_333_333_334);
        assertEq(LeverageMath.leverage(1e18, 0, false), type(uint256).max);
        assertEq(LeverageMath.leverage(1e18, -1, true), type(uint256).max);
    }

    /// U-C03: leverage exactly at a line is InBand; one wei past is the zone.
    function test_zoneOf_boundaries() public pure {
        Band memory b = LeverageMath.bandFor(Tier.X2);
        assertEq(uint8(LeverageMath.zoneOf(2.1e18, b)), uint8(Zone.InBand));
        assertEq(uint8(LeverageMath.zoneOf(2.1e18 + 1, b)), uint8(Zone.Sell));
        assertEq(uint8(LeverageMath.zoneOf(1.85e18, b)), uint8(Zone.InBand));
        assertEq(uint8(LeverageMath.zoneOf(1.85e18 - 1, b)), uint8(Zone.Buy));
    }

    /// U-C07: curve points 15 / 8 / 2 % and 0 past 2.1333x (SPEC-CORE §11.5).
    function test_fundingRate_curve2x() public view {
        Band memory b = LeverageMath.bandFor(Tier.X2);
        assertEq(LeverageMath.fundingRate(1.5e18, b, curve), 0.15e18);
        assertEq(LeverageMath.fundingRate(1.85e18, b, curve), 0.15e18);
        assertApproxEqAbs(LeverageMath.fundingRate(1.9e18, b, curve), 0.126666666666666667e18, 1);
        assertEq(LeverageMath.fundingRate(2e18, b, curve), 0.08e18);
        assertEq(LeverageMath.fundingRate(2.05e18, b, curve), 0.05e18);
        assertEq(LeverageMath.fundingRate(2.1e18, b, curve), 0.02e18);
        assertEq(LeverageMath.fundingRate(2.12e18, b, curve), 0.008e18);
        assertEq(LeverageMath.fundingRate(2.133333333333333334e18, b, curve), 0);
        assertEq(LeverageMath.fundingRate(5e18, b, curve), 0);
        assertEq(LeverageMath.fundingRate(type(uint256).max, b, curve), 0);
    }

    function test_fundingRate_curve15x() public view {
        Band memory b = LeverageMath.bandFor(Tier.X1_5);
        assertEq(LeverageMath.fundingRate(1.35e18, b, curve), 0.15e18);
        assertEq(LeverageMath.fundingRate(1.5e18, b, curve), 0.08e18);
        assertEq(LeverageMath.fundingRate(1.6e18, b, curve), 0.02e18);
        assertEq(LeverageMath.fundingRate(1.633333333333333334e18, b, curve), 0);
    }

    /// U-C07: one day at 8% on 10,000 sUSD equals 2_191_780_821_917_808_219 wei.
    function test_fundingAmount_oneDay() public pure {
        assertEq(LeverageMath.fundingAmount(10_000e18, 0.08e18, 86_400), 2_191_780_821_917_808_219);
    }

    /// SPEC-CORE §11.4: y = 2,000 / 0.98 at 2x −10%.
    function test_sellSizeSp() public pure {
        uint256 y = LeverageMath.sellSizeSp(18_000e18, 8000e18, 2e18, 100);
        assertApproxEqAbs(y, 2040.816326530612244897e18, 1e3);
        assertEq(LeverageMath.sellSizeSp(16_000e18, 8000e18, 2e18, 100), 0);
    }

    /// SPEC-CORE §11.8: D = 20,000 − 1,000 − 2.10 × 9,000 = 100.
    function test_redeemDeleverDebt() public pure {
        assertEq(LeverageMath.redeemDeleverDebt(20_000e18, 10_000e18, 1000e18, 2.1e18), 100e18);
        assertEq(LeverageMath.redeemDeleverDebt(20_000e18, 10_000e18, 500e18, 2.1e18), 0);
    }

    function testFuzz_effectiveBandNeverLoosens(uint64 ceiling, bool twoX) public pure {
        ceiling = uint64(bound(ceiling, 1.3e18, 2.1e18));
        Band memory b = LeverageMath.bandFor(twoX ? Tier.X2 : Tier.X1_5);
        Band memory e = LeverageMath.effectiveBand(b, ceiling);
        assertLe(e.sell, b.sell);
        assertLe(e.sell, ceiling > b.sell ? b.sell : ceiling);
        assertEq(e.sell - e.buy, b.sell - b.buy);
        assertGe(e.buy, 1.05e18);
    }
}
