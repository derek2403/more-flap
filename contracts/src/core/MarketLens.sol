// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {Band, PoolState, StockConfig, FeeSchedule, WAD, BPS} from "./MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {LeverageMath} from "../libraries/LeverageMath.sol";

/// @title MarketLens
/// @notice Read-only UI quotes computed from a pool's public state, RiskConfig and Treasury (SPEC-CORE §10).
///         Uses the latest price without the age check, simulates the funding the next call would accrue,
///         and returns the price age so the UI can warn. `allowed` reports the pool's gates.
contract MarketLens {
    using FixedPointMathLib for uint256;

    uint256 internal constant LEV_TOLERANCE = 1e12;
    uint256 internal constant DEAD_SHARES = 1000;

    /// @dev Everything one quote needs.
    struct Ctx {
        ILeveragePool pool;
        StockConfig cfg;
        FeeSchedule fees;
        Band eb;
        uint256 P;
        uint256 age;
        bool priceOk;
        bool guardOk;
        bool paused;
        uint256 C;
        uint256 U;
        uint256 S;
        uint256 X;
        uint256 rs;
        uint256 cap;
    }

    /// @notice sUSD out (after the sUSD mint fee) for `stockIn` bStock, whether `mintDollar` would pass its gates
    ///         now, and the fee in sUSD (kept in the pool for xSTOCK holders). `fee` is last so callers that read
    ///         the first three values keep working.
    function quoteMintDollar(address pool, uint256 stockIn)
        external
        view
        returns (uint256 sOut, bool allowed, uint256 priceAge, uint256 fee)
    {
        Ctx memory c = _ctx(pool);
        priceAge = c.age;
        if (!c.priceOk) return (0, false, priceAge, 0);
        sOut = stockIn.mulDiv(c.P, WAD);
        fee = sOut.mulDivUp(c.fees.dollarMintFeeBps, BPS);
        sOut -= fee;
        uint256 c2 = c.C + stockIn;
        allowed = _mintable(c) && _vDown(c, c.C) >= c.S && sOut > 0 && _vDown(c, c2) <= c.cap
            && _levUp(c, c2, c.S + sOut) <= c.eb.sell;
    }

    /// @notice Reserve and bStock out for `sIn` sUSD (fee, haircut and stale spread included).
    function quoteRedeemDollar(address pool, uint256 sIn)
        external
        view
        returns (uint256 stockOut, uint256 reserveOut, uint256 priceAge)
    {
        Ctx memory c = _ctx(pool);
        priceAge = c.age;
        if (!c.priceOk || c.S == 0) return (0, 0, priceAge);
        uint256 v = _vDown(c, c.C);
        uint256 payUsd = v >= c.S ? sIn : sIn.mulDiv(v, c.S);
        payUsd -= payUsd.mulDivUp(c.fees.dollarRedeemFeeBps, BPS);
        uint256 u = c.U * c.rs;
        reserveOut = (payUsd < u ? payUsd : u) / c.rs;
        uint256 rest = payUsd - reserveOut * c.rs;
        uint256 pEff = c.P;
        if (c.age > c.cfg.mintMaxAge) {
            uint256 spread = ((c.age - c.cfg.mintMaxAge) * c.cfg.staleSpreadPerHourBps) / 3600;
            if (spread > c.cfg.maxStaleSpreadBps) spread = c.cfg.maxStaleSpreadBps;
            pEff = c.P.mulDivUp(BPS + spread, BPS);
        }
        stockOut = rest.mulDiv(WAD, pEff);
    }

    /// @notice xSTOCK out and fee for `stockIn` bStock, and whether `mintLeverage` would pass its gates now.
    function quoteMintLeverage(address pool, uint256 stockIn)
        external
        view
        returns (uint256 xOut, uint256 fee, bool allowed, uint256 priceAge)
    {
        Ctx memory c = _ctx(pool);
        priceAge = c.age;
        fee = stockIn.mulDivUp(uint256(c.fees.mintStakerBps) + c.fees.mintTreasuryBps, BPS);
        if (!c.priceOk || _vDown(c, c.C) <= c.S || c.X == 0) return (0, fee, false, priceAge);
        uint256 net = stockIn - fee;
        xOut = net.mulDiv(c.P, WAD).mulDiv(c.X, _vUp(c, c.C) - c.S);
        uint256 c2 = c.C + net;
        allowed = _mintable(c) && xOut > 0 && _vDown(c, c2) <= c.cap && _levDown(c, c2, c.S) >= c.eb.buy;
    }

    /// @notice bStock out, fee and StabilityPool delever debt for `xIn` xSTOCK, and whether it would pass.
    function quoteRedeemLeverage(address pool, uint256 xIn)
        external
        view
        returns (uint256 stockOut, uint256 fee, uint256 deleverDebt, bool allowed, uint256 priceAge)
    {
        Ctx memory c = _ctx(pool);
        priceAge = c.age;
        if (!c.priceOk || c.X == 0 || xIn == 0 || xIn > c.X || _vDown(c, c.C) <= c.S) {
            return (0, 0, 0, false, priceAge);
        }
        uint256[4] memory r = _redeemSize(c, xIn); // [lLim, debt, spStock, gross]
        deleverDebt = r[1];
        if (r[3] < r[2] || r[3] > c.C) return (0, 0, deleverDebt, false, priceAge);
        uint256 q = r[3] - r[2];
        fee = q.mulDivUp(uint256(c.fees.redeemStakerBps) + c.fees.redeemTreasuryBps, BPS);
        stockOut = q - fee;
        uint256 s2 = c.S - deleverDebt;
        bool levOk = !(c.X > xIn || s2 > 0) || _levDown(c, c.C - r[3], s2) <= r[0] + LEV_TOLERANCE;
        bool deadOk = !c.pool.leverageOpen() || c.X - xIn >= DEAD_SHARES;
        allowed = levOk && deadOk && c.guardOk && c.age <= c.cfg.mintMaxAge;
    }

    /// @dev [lLim, StabilityPool debt, bStock to the StabilityPool, gross bStock] of an xSTOCK redeem.
    function _redeemSize(Ctx memory c, uint256 xIn) internal view returns (uint256[4] memory r) {
        uint256 e = _vDown(c, c.C) - c.S;
        uint256 lBefore = _levUp(c, c.C, c.S);
        r[0] = lBefore > c.eb.sell ? lBefore : c.eb.sell;
        uint256 g = xIn.mulDiv(e, c.X);
        uint256 d = LeverageMath.redeemDeleverDebt(c.C.mulDivUp(c.P, WAD), e, g, r[0]);
        uint256 avail = IStabilityPool(c.pool.stabilityPool()).availableForOffset();
        r[1] = d < avail ? d : avail;
        if (r[1] > 0) r[2] = FixedPointMathLib.fullMulDivUp(r[1], WAD * BPS, c.P * (BPS - c.cfg.spDiscountBps));
        r[3] = (g + r[1]).mulDiv(WAD, c.P);
    }

    /// @notice sUSD burned, bStock out (after fee), reserve out and fee for a pair redeem of `xIn`. No price.
    function quoteRedeemPair(address pool, uint256 xIn)
        external
        view
        returns (uint256 sIn, uint256 stockOut, uint256 reserveOut, uint256 fee)
    {
        Ctx memory c = _ctx(pool);
        if (c.X == 0 || xIn > c.X) return (0, 0, 0, 0);
        sIn = xIn.mulDivUp(c.S, c.X);
        uint256 gross = xIn.mulDiv(c.C, c.X);
        reserveOut = xIn.mulDiv(c.U, c.X);
        uint256 pairFeeBps = ((uint256(c.fees.redeemStakerBps) + c.fees.redeemTreasuryBps) * WAD) / c.eb.target;
        fee = gross.mulDivUp(pairFeeBps, BPS);
        stockOut = gross - fee;
    }

    /// @notice bStock that `mintDollar` can take now before reaching the sell line or the value cap.
    function maxMintDollar(address pool) external view returns (uint256 stockIn) {
        Ctx memory c = _ctx(pool);
        if (!c.priceOk || _vDown(c, c.C) <= c.S) return 0;
        uint256 e = _vDown(c, c.C) - c.S;
        uint256 lim = uint256(c.eb.sell).mulDiv(e, WAD);
        uint256 expUp = c.C.mulDivUp(c.P, WAD);
        if (lim <= expUp + 2) return 0;
        uint256 usd = lim - expUp - 2; // 2 wei margin for rounding
        // The sUSD mint fee f stays in equity: (expo + n) / (E + n f) <= sell  <=>  n <= (sell E - expo) / (1 - sell f).
        uint256 sf = uint256(c.eb.sell) * c.fees.dollarMintFeeBps;
        if (sf < WAD * BPS) usd = usd.mulDiv(WAD * BPS, WAD * BPS - sf);
        uint256 v = _vDown(c, c.C);
        if (v >= c.cap) return 0;
        if (c.cap - v < usd) usd = c.cap - v;
        stockIn = usd.mulDiv(WAD, c.P);
    }

    /// @notice bStock that `mintLeverage` can take now before reaching the buy line or the value cap.
    function maxMintLeverage(address pool) external view returns (uint256 stockIn) {
        Ctx memory c = _ctx(pool);
        if (!c.priceOk || _vDown(c, c.C) <= c.S) return 0;
        uint256 e = _vDown(c, c.C) - c.S;
        uint256 expo = c.C.mulDiv(c.P, WAD);
        uint256 be = uint256(c.eb.buy).mulDivUp(e, WAD);
        if (expo <= be + 2) return 0;
        // (expo + n) / (E + n) >= buy  <=>  n <= (expo - buy*E) / (buy - 1)
        uint256 usd = (expo - be - 2).mulDiv(WAD, uint256(c.eb.buy) - WAD);
        uint256 v = _vDown(c, c.C);
        if (v >= c.cap) return 0;
        if (c.cap - v < usd) usd = c.cap - v;
        uint256 feeBps = uint256(c.fees.mintStakerBps) + c.fees.mintTreasuryBps;
        stockIn = usd.mulDiv(WAD, c.P).mulDiv(BPS, BPS - feeBps);
    }

    // =====================================================================
    // Internals
    // =====================================================================

    function _ctx(address pool) internal view returns (Ctx memory c) {
        ILeveragePool p = ILeveragePool(pool);
        c.pool = p;
        c.cfg = IRiskConfig(p.riskConfig()).config(p.stock());
        c.fees = ITreasury(p.treasury()).fees();
        PoolState memory st = p.state();
        c.eb = st.effBand;
        c.P = st.price;
        c.priceOk = st.price > 0;
        c.age = st.priceUpdatedAt == 0 ? type(uint256).max : block.timestamp - st.priceUpdatedAt;
        c.guardOk = !st.priceJumpPending;
        c.C = st.collateral;
        c.U = st.reserveBalance;
        c.S = st.dollarSupply;
        c.X = st.leverageSupply;
        c.rs = p.reserveScale();
        c.cap = p.mintCap();
        c.paused = IMarketRegistry(p.registry()).mintsPaused(pool);
        c.S += _pendingFunding(c);
    }

    /// @dev sUSD the pool's next `_accrue()` would mint (SPEC-CORE §3.5).
    function _pendingFunding(Ctx memory c) internal view returns (uint256 amount) {
        uint256 dt = block.timestamp - c.pool.lastAccrual();
        uint256 rate = c.pool.fundingRate();
        if (dt == 0 || rate == 0 || c.S == 0) return 0;
        if (IStabilityPool(c.pool.stabilityPool()).totalDeposits() == 0) return 0;
        amount = LeverageMath.fundingAmount(c.S, rate, dt);
        if (c.priceOk) {
            uint256 v = _vDown(c, c.C);
            if (v <= c.S) return 0;
            if (amount > v - c.S) amount = v - c.S;
        }
    }

    /// @dev Gates shared by every mint: not paused, seeded, open, fresh and guard-accepted price.
    function _mintable(Ctx memory c) internal view returns (bool) {
        return !c.paused && c.pool.seeded() && c.X > 0 && c.guardOk && c.age <= c.cfg.mintMaxAge;
    }

    function _vDown(Ctx memory c, uint256 C) internal pure returns (uint256) {
        return C.mulDiv(c.P, WAD) + c.U * c.rs;
    }

    function _vUp(Ctx memory c, uint256 C) internal pure returns (uint256) {
        return C.mulDivUp(c.P, WAD) + c.U * c.rs;
    }

    function _levDown(Ctx memory c, uint256 C, uint256 S) internal pure returns (uint256) {
        return LeverageMath.leverage(C.mulDiv(c.P, WAD), int256(_vUp(c, C)) - int256(S), false);
    }

    function _levUp(Ctx memory c, uint256 C, uint256 S) internal pure returns (uint256) {
        return LeverageMath.leverage(C.mulDivUp(c.P, WAD), int256(_vDown(c, C)) - int256(S), true);
    }
}
