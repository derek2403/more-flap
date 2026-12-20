// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {WAD, BPS} from "../core/MoreTypes.sol";
import {FLOOR_USD, OPEN_FLOOR_HEADROOM_BPS, CREATE_HEADROOM_BPS} from "./LaunchTypes.sol";

/// @title LaunchMath
/// @notice Pure maths of a launch: Flap's floor slice, the opening rule, the launch fee and the settlement
///         share rule (SPEC-FLAP §3.4 step 10, §4.6, §4.8). External linked library.
library LaunchMath {
    using FixedPointMathLib for uint256;

    /// @notice Inputs of the pool slice.
    struct SliceIn {
        uint256 supply; // totalSupply, 18 decimals
        uint256 nav; // initialNav, WAD
        uint256 price; // bStock price P, WAD
        uint256 qMkt; // market USD price of one whole quote, WAD
        uint256 qFlap; // Flap's static USD price of the quote, WAD
        uint8 qDec; // quote decimals
        uint16 multBps; // Flap floor multiplier
        uint16 minShareBps; // factory minimum pool share
        uint256 backing; // creator's backing budget b
    }

    /// @notice The pool slice at open.
    struct SliceOut {
        uint256 poolTokenMin;
        uint256 poolToken;
        uint256 backingUsed;
        uint256 poolQuote;
    }

    /// @notice Inputs of the opening rule.
    struct MatchIn {
        uint256 lTot;
        uint256 dTot;
        uint256 backingUsed;
        uint256 capEff;
        uint256 price;
        uint256 target; // T, WAD
        uint256 feeBudget;
        uint16 feeBps;
        uint256 nav;
    }

    /// @notice The matched amounts.
    struct MatchOut {
        uint256 matchedLeverage; // L*
        uint256 lev; // L* + backingUsed
        uint256 matchedDollar; // Dm
        uint256 launchFee;
        uint256 xOut;
    }

    /// @notice USD in the pool that meets Flap's creation floor exactly with the pool at NAV, no headroom:
    ///         sqrt(750 x m x supply x NAV0 x qMkt / qFlap) (WAD).
    /// @param supply Total supply (18 decimals).
    /// @param nav Initial NAV (WAD).
    /// @param qMkt Market price of the quote (WAD).
    /// @param qFlap Flap's static price of the quote (WAD, non-zero).
    /// @param multBps Floor multiplier in bps.
    /// @return usd Pool value in USD (WAD).
    function poolUsdMin(uint256 supply, uint256 nav, uint256 qMkt, uint256 qFlap, uint16 multBps)
        public
        pure
        returns (uint256 usd)
    {
        // FLOOR_USD * m / BPS * supply: 1e36 scale; * nav / WAD keeps 1e36; * qMkt / qFlap keeps 1e36.
        uint256 inner = FLOOR_USD.fullMulDiv(supply * multBps, BPS);
        inner = inner.fullMulDiv(nav, WAD);
        inner = inner.fullMulDiv(qMkt, qFlap);
        usd = inner.sqrt();
    }

    /// @notice The slice of supply that goes into Flap's pool at open (SPEC-FLAP §4.6).
    /// @param a Inputs.
    /// @return o The slice, its backing and its quote.
    function slice(SliceIn memory a) external pure returns (SliceOut memory o) {
        uint256 usd = poolUsdMin(a.supply, a.nav, a.qMkt, a.qFlap, a.multBps);
        o.poolTokenMin = usd.fullMulDivUp(WAD * (BPS + OPEN_FLOOR_HEADROOM_BPS), a.nav * BPS);
        uint256 fromBacking = a.backing.fullMulDiv(a.price, a.nav);
        uint256 pt = fromBacking < o.poolTokenMin ? fromBacking : o.poolTokenMin;
        uint256 minShare = a.supply.mulDivUp(a.minShareBps, BPS);
        o.poolToken = pt > minShare ? pt : minShare;
        o.backingUsed = o.poolToken.fullMulDivUp(a.nav, a.price);
        o.poolQuote = o.poolToken.fullMulDivUp(a.nav, WAD).fullMulDivUp(10 ** a.qDec, a.qMkt);
    }

    /// @notice The opening rule: dollar value = (T - 1) x leverage value, the creator's backing counted on
    ///         the leverage side; capped by demand, capacity and the fee budget (SPEC-FLAP §4.6).
    /// @param a Inputs.
    /// @return o The matched amounts.
    function matchSides(MatchIn memory a) external pure returns (MatchOut memory o) {
        uint256 g = a.target - WAD;
        uint256 bU = a.backingUsed;
        uint256 lDem = a.dTot.mulDiv(WAD, g);
        lDem = lDem > bU ? lDem - bU : 0;
        uint256 lCap = a.capEff.mulDiv(WAD, a.price).mulDiv(WAD, a.target);
        lCap = lCap > bU ? lCap - bU : 0;
        uint256 lFee = feeCap(a.feeBudget, a.feeBps, bU, a.target);
        uint256 l = a.lTot;
        if (lDem < l) l = lDem;
        if (lCap < l) l = lCap;
        if (lFee < l) l = lFee;
        o.matchedLeverage = l;
        o.lev = l + bU;
        o.matchedDollar = o.lev.mulDiv(g, WAD);
        o.launchFee = (l + o.matchedDollar).mulDivUp(a.feeBps, BPS);
        o.xOut = o.lev.fullMulDiv(a.price, a.nav);
    }

    /// @notice Largest L with ceil((L + floor((L + bU) x g / WAD)) x feeBps / BPS) <= feeBudget.
    /// @param feeBudget Creator's fee budget.
    /// @param feeBps Launch fee in bps.
    /// @param bU Backing used.
    /// @param target T (WAD).
    /// @return l The largest leverage-side amount the budget pays the fee for.
    function feeCap(uint256 feeBudget, uint16 feeBps, uint256 bU, uint256 target) public pure returns (uint256 l) {
        if (feeBps == 0) return type(uint256).max;
        uint256 g = target - WAD;
        // ceil(x * feeBps / BPS) <= feeBudget  <=>  x <= floor(feeBudget * BPS / feeBps) = k.
        uint256 k = feeBudget.mulDiv(BPS, feeBps);
        uint256 kw = k * WAD;
        uint256 bg = bU * g;
        if (kw < bg) return 0;
        // l satisfies the rule (floors only lower the base); l + 1 may too, l + 2 never does (T > WAD).
        l = (kw - bg) / target;
        if (l + 1 + (l + 1 + bU).mulDiv(g, WAD) <= k) l += 1;
    }

    /// @notice Creation minimums at today's prices (SPEC-FLAP §3.4 step 10).
    /// @param usdMin0 `poolUsdMin` at creation.
    /// @param p0 bStock price (WAD).
    /// @param qMkt Quote market price (WAD).
    /// @param qDec Quote decimals.
    /// @param capacityUsd Market capacity (WAD).
    /// @param feeBps Launch fee in bps.
    /// @return backing Smallest backing budget.
    /// @return quote Smallest quote budget.
    /// @return fee Smallest fee budget.
    function creationMinimums(uint256 usdMin0, uint256 p0, uint256 qMkt, uint8 qDec, uint256 capacityUsd, uint16 feeBps)
        external
        pure
        returns (uint256 backing, uint256 quote, uint256 fee)
    {
        uint256 need = usdMin0.mulDiv(BPS + CREATE_HEADROOM_BPS, BPS);
        backing = need.mulDivUp(WAD, p0);
        quote = need.fullMulDivUp(10 ** qDec, qMkt);
        fee = capacityUsd.fullMulDivUp(WAD * feeBps, p0 * BPS);
    }

    /// @notice "Share of what is left": the last account to settle takes the remainder.
    /// @param left Amount left in the pot.
    /// @param w The account's weight.
    /// @param weightLeft Weight still to settle (including `w`).
    /// @return pay The account's share.
    function share(uint256 left, uint256 w, uint256 weightLeft) internal pure returns (uint256 pay) {
        if (w == 0 || weightLeft == 0) return 0;
        pay = w >= weightLeft ? left : left.fullMulDiv(w, weightLeft);
    }
}
