// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {Tier, Zone, Band, FundingCurve, WAD, BPS, YEAR} from "../core/MoreTypes.sol";

/// @title LeverageMath
/// @notice Band, zone, leverage, funding and rebalance sizing maths (SPEC-CORE §10). Deployed once and
///         linked: every function is `public` so the pool's bytecode stays small.
library LeverageMath {
    uint64 public constant TARGET_1_5X = 1.5e18;
    uint64 public constant TARGET_2X = 2e18;
    uint64 public constant BUY_GAP = 0.15e18;
    uint64 public constant SELL_GAP = 0.1e18;
    uint64 public constant HARD_CAP = 2.1e18;
    uint64 public constant MIN_CEILING = 1.3e18;

    /// @notice Creation band of a tier: (target - 0.15, target, min(target + 0.10, 2.10)).
    function bandFor(Tier tier) public pure returns (Band memory b) {
        require(tier != Tier.Range);
        uint64 t = tier == Tier.X2 ? TARGET_2X : TARGET_1_5X;
        uint64 s = t + SELL_GAP;
        if (s > HARD_CAP) s = HARD_CAP;
        b = Band({buy: t - BUY_GAP, target: t, sell: s});
    }

    /// @notice Shifts the whole band down when the ceiling is below its sell line; never loosens it.
    function effectiveBand(Band memory b, uint64 ceiling) public pure returns (Band memory) {
        if (ceiling >= b.sell) return b;
        uint64 shift = b.sell - ceiling;
        return Band({buy: b.buy - shift, target: b.target - shift, sell: ceiling});
    }

    /// @notice `expo * WAD / equity`, rounded as asked; `type(uint256).max` when `equity <= 0`.
    function leverage(uint256 expo, int256 equity, bool roundUp) public pure returns (uint256) {
        if (equity <= 0) return type(uint256).max;
        uint256 e = uint256(equity);
        return roundUp ? FixedPointMathLib.fullMulDivUp(expo, WAD, e) : FixedPointMathLib.fullMulDiv(expo, WAD, e);
    }

    /// @notice Zone of a leverage value in a band.
    function zoneOf(uint256 lev, Band memory b) public pure returns (Zone) {
        if (lev > b.sell) return Zone.Sell;
        if (lev < b.buy) return Zone.Buy;
        return Zone.InBand;
    }

    /// @dev A linked library runs in the pool's context. Legacy tiers keep their asymmetric target.
    function plan(uint256 leverageNow, Band memory band, address registry)
        public
        view
        returns (Zone zone, uint256 target)
    {
        zone = zoneOf(leverageNow, band);
        target = destination(band, zone, IMarketRegistry(registry).rebalanceStrength(address(this)));
    }

    function destination(Band memory band, Zone zone, uint8 strength) internal pure returns (uint256) {
        if (strength == 0 || zone == Zone.InBand) return band.target;
        uint256 distance = uint256(band.sell - band.buy) * strength / 100;
        uint256 aim = zone == Zone.Buy ? band.buy + distance : band.sell - distance;
        if (aim > TARGET_2X) return TARGET_2X;
        return aim < 1.1e18 ? 1.1e18 : aim;
    }

    /// @notice Funding rate for a leverage value: piecewise linear through the curve points (SPEC-CORE §3.5).
    function fundingRate(uint256 lev, Band memory b, FundingCurve memory c) public pure returns (uint256) {
        if (lev == type(uint256).max) return 0;
        if (lev <= b.buy) return c.atBuy;
        if (lev <= b.target) {
            return c.atBuy - (uint256(c.atBuy - c.atTarget) * (lev - b.buy)) / (b.target - b.buy);
        }
        uint256 dec = (uint256(c.atTarget - c.atSell) * (lev - b.target)) / (b.sell - b.target);
        return dec >= c.atTarget ? 0 : c.atTarget - dec;
    }

    /// @notice `supply * rate * dt / (WAD * YEAR)`, rounded down.
    function fundingAmount(uint256 supply, uint256 rate, uint256 dt) public pure returns (uint256) {
        return FixedPointMathLib.fullMulDiv(supply, rate * dt, WAD * YEAR);
    }

    /// @notice USD of bStock to sell to the StabilityPool at a discount so leverage lands on `target`.
    /// @dev Solves `(expo - y) / (E - y*d) = T`: `y = (expo - T*E) / (1 - T*d)`; 0 when already at or below.
    function sellSizeSp(uint256 expo, uint256 equity, uint256 target, uint256 discBps) public pure returns (uint256 y) {
        uint256 te = FixedPointMathLib.fullMulDiv(target, equity, WAD);
        if (expo <= te) return 0;
        uint256 denom = WAD - (target * discBps) / BPS;
        y = FixedPointMathLib.fullMulDiv(expo - te, WAD, denom);
    }

    /// @notice sUSD to retire through the StabilityPool so an xSTOCK redeem of gross value `g` keeps
    ///         leverage at or under `lLim`: `D = expo - g - lLim*(E - g)`, 0 if negative.
    function redeemDeleverDebt(uint256 expo, uint256 equity, uint256 g, uint256 lLim) public pure returns (uint256 d) {
        uint256 rest = equity > g ? equity - g : 0;
        uint256 k = FixedPointMathLib.fullMulDiv(lLim, rest, WAD);
        d = expo > g + k ? expo - g - k : 0;
    }
}
