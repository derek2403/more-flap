// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {Band, PoolState, StockConfig, FeeSchedule, Tier, Zone, WAD, BPS} from "./MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {LeverageMath} from "../libraries/LeverageMath.sol";
import {TradingFees} from "../libraries/TradingFees.sol";
import {IMarketFactory} from "../periphery/interfaces/IMarketFactory.sol";

/// @dev The StabilityPool views the lens reads beyond `IStabilityPool` (same ABI as `StabilityPool`).
interface IStabilityPoolStreams {
    struct Stream {
        uint256 rate;
        uint64 periodFinish;
        uint64 lastUpdate;
        uint256 remaining;
        uint256 queued;
    }

    function extraToken() external view returns (address);

    function streamOf(uint8 asset) external view returns (Stream memory);
}

/// @dev Balance reads of the market tokens.
interface IERC20Like {
    function balanceOf(address account) external view returns (uint256);
}

/// @title MarketLens
/// @notice Read-only UI quotes and market and account views computed from a pool's public state, RiskConfig and Treasury (SPEC-CORE §10).
///         Uses the latest price without the age check, simulates the funding the next call would accrue,
///         and returns the price age so the UI can warn. `allowed` reports the pool's gates.
contract MarketLens {
    using FixedPointMathLib for uint256;

    uint256 internal constant LEV_TOLERANCE = 1e12;
    uint256 internal constant DEAD_SHARES = 1000;

    /// @dev StabilityPool stream ids: sUSD funding, bStock fees, extra (platform) token.
    uint8 internal constant STREAM_REWARD = 0;
    uint8 internal constant STREAM_STOCK = 1;
    uint8 internal constant STREAM_EXTRA = 2;

    /// @notice Everything a market screen needs, in one call. Amounts in token wei, USD values in WAD.
    ///         Price, leverage, NAV and backing include the funding the next pool call would accrue;
    ///         they are zero while no price is readable. Stream rates are WAD-scaled tokens per second
    ///         (divide by 1e18 for wei per second) and zero once a stream has finished.
    struct MarketView {
        address stock;
        Tier tier;
        bool leverageOpen;
        uint256 price;
        uint256 priceAge;
        uint256 collateral;
        uint256 dollarSupply;
        uint256 leverageSupply;
        uint256 nav;
        uint256 leverage;
        uint256 backing;
        Band effBand;
        uint256 fundingRate;
        uint256 dollarMintRoom; // bStock `mintDollar` can take before the sell line or the value cap
        uint256 leverageMintRoom; // bStock `mintLeverage` can take before the value cap
        uint256 totalStaked;
        uint256 dollarRewardRate; // sUSD funding stream
        uint256 stockRewardRate; // bStock fee stream
        uint256 extraRewardRate; // extra (platform coin) stream
        address extraRewardToken;
        bool mintsPaused;
        Zone zone;
        bool settled; // the market was settled; the pool's own reads are zero, read the SettlementVault
        uint8 strength;
        uint256 buyTarget;
        uint256 sellTarget;
        bool rebalanceable; // a `rebalance` call now would find a route (StabilityPool offset or DEX)
    }

    /// @notice Why a deposit would or would not go through right now (see `depositStatus`).
    enum DepositStatus {
        Open,
        Paused,
        Closing,
        Settled,
        PriceTooOld,
        NoRoom,
        NotSeeded
    }

    /// @notice One account's position in a market.
    struct AccountView {
        uint256 leverageBalance;
        uint256 leverageValueUsd;
        uint256 dollarBalance;
        uint256 stake;
        uint256 pendingReward;
        uint256 pendingStock;
        uint256 pendingExtra;
        bool operatorBlocked;
    }

    /// @dev Everything one quote needs.
    struct Ctx {
        ILeveragePool pool;
        StockConfig cfg;
        FeeSchedule fees;
        uint256 pairBps;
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
        uint256 funding; // sUSD the next pool call would mint as funding (both shares)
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
        bool ok;
        (sOut, fee, ok) = _mintDollar(c, stockIn);
        allowed = ok && _mintable(c);
    }

    /// @dev sUSD out, its fee and whether the size gates of `mintDollar` pass (price must be readable).
    function _mintDollar(Ctx memory c, uint256 stockIn) internal pure returns (uint256 sOut, uint256 fee, bool ok) {
        sOut = stockIn.mulDiv(c.P, WAD);
        fee = sOut.mulDivUp(c.fees.dollarMintFeeBps, BPS);
        sOut -= fee;
        uint256 c2 = c.C + stockIn;
        ok = _vDown(c, c.C) >= c.S && sOut > 0 && _vDown(c, c2) <= c.cap && _levUp(c, c2, c.S + sOut) <= c.eb.sell;
    }

    /// @dev xSTOCK out, fee, collateral added and whether the size gates of `mintLeverage` pass.
    function _mintLeverage(Ctx memory c, uint256 stockIn)
        internal
        pure
        returns (uint256 xOut, uint256 fee, uint256 net, bool ok)
    {
        fee = stockIn.mulDivUp(uint256(c.fees.mintStakerBps) + c.fees.mintTreasuryBps, BPS);
        if (!c.priceOk || _vDown(c, c.C) <= c.S || c.X == 0) return (0, fee, 0, false);
        net = stockIn - fee;
        xOut = net.mulDiv(c.P, WAD).mulDiv(c.X, _vUp(c, c.C) - c.S);
        ok = xOut > 0 && _vDown(c, c.C + net) <= c.cap;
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
        (xOut, fee,, allowed) = _mintLeverage(c, stockIn);
        allowed = allowed && _mintable(c);
    }

    /// @notice Leverage of the market after `mintLeverage(stockIn)` (fee taken, sUSD supply unchanged), at the
    ///         latest price with the next funding counted. Zero while no price is readable.
    function quoteLeverageAfterMintLeverage(address pool, uint256 stockIn) external view returns (uint256) {
        Ctx memory c = _ctx(pool);
        if (!c.priceOk) return 0;
        (,, uint256 net,) = _mintLeverage(c, stockIn);
        return _levAfter(c, c.C + net, c.S);
    }

    /// @notice Leverage of the market after `mintDollar(stockIn)` (sUSD mint fee withheld from the sUSD minted),
    ///         at the latest price with the next funding counted. Zero while no price is readable.
    function quoteLeverageAfterMintDollar(address pool, uint256 stockIn) external view returns (uint256) {
        Ctx memory c = _ctx(pool);
        if (!c.priceOk) return 0;
        (uint256 sOut,,) = _mintDollar(c, stockIn);
        return _levAfter(c, c.C + stockIn, c.S + sOut);
    }

    /// @notice Whether a deposit of `stockIn` bStock would pass now, and if not the first reason. `dollar` picks
    ///         `mintDollar` (true) or `mintLeverage` (false). Never reverts for a listed market. A zero or too large
    ///         `stockIn` reports `NoRoom`. Checked in order: settled, closing, paused, not seeded, price, room.
    function depositStatus(address pool, bool dollar, uint256 stockIn) external view returns (DepositStatus) {
        Ctx memory c = _ctx(pool);
        if (c.pool.settled()) return DepositStatus.Settled;
        if (IMarketRegistry(c.pool.registry()).marketClosing(pool)) return DepositStatus.Closing;
        if (c.paused) return DepositStatus.Paused;
        if (!c.pool.seeded() || c.X == 0) return DepositStatus.NotSeeded;
        if (!c.priceOk || !c.guardOk || c.age > c.cfg.mintMaxAge) return DepositStatus.PriceTooOld;
        bool ok;
        if (dollar) (,, ok) = _mintDollar(c, stockIn);
        else (,,, ok) = _mintLeverage(c, stockIn);
        return ok ? DepositStatus.Open : DepositStatus.NoRoom;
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
        uint256 pairFeeBps = (c.pairBps * WAD) / c.eb.target;
        fee = gross.mulDivUp(pairFeeBps, BPS);
        stockOut = gross - fee;
    }

    /// @notice bStock that `mintDollar` can take now before reaching the sell line or the value cap.
    function maxMintDollar(address pool) external view returns (uint256) {
        return _maxMintDollar(_ctx(pool));
    }

    /// @notice bStock that `mintLeverage` can take now before reaching the market value cap. There is no
    ///         lower leverage bound on leverage mints.
    function maxMintLeverage(address pool) external view returns (uint256) {
        return _maxMintLeverage(_ctx(pool));
    }

    /// @notice Where a creator's fee notice on `pool` stands at `factory`, with the noticed rates and its window.
    /// @return status `None`, `Expired` (after `expiresAt`), `Invalid` (market not live, or a platform fee change
    ///         made the rates invalid; shown before `effectiveAt` too, so the creator can file again at once),
    ///         `Pending` (valid, before `effectiveAt`) or `Ready` (`applyFee` would pass).
    /// @return fee The noticed creator fee, bp.
    /// @return staker The noticed staker share, bp.
    /// @return effectiveAt First second the notice may be applied.
    /// @return expiresAt Last second the notice may be applied.
    function feeNoticeStatus(address factory, address pool)
        external
        view
        returns (IMarketFactory.NoticeStatus status, uint8 fee, uint8 staker, uint64 effectiveAt, uint64 expiresAt)
    {
        IMarketFactory f = IMarketFactory(factory);
        (fee, effectiveAt) = f.feeNotice(pool);
        if (effectiveAt == 0) return (status, 0, 0, 0, 0);
        staker = f.pendingStaker(pool);
        expiresAt = effectiveAt + uint64(f.FEE_NOTICE_WINDOW());
        if (block.timestamp > expiresAt) {
            status = IMarketFactory.NoticeStatus.Expired;
        } else if (
            f.marketInfo(pool).state != IMarketFactory.State.Live
                || !TradingFees.valid(staker, fee, IMarketRegistry(f.registry()).platformFee(pool))
        ) {
            status = IMarketFactory.NoticeStatus.Invalid;
        } else if (block.timestamp < effectiveAt) {
            status = IMarketFactory.NoticeStatus.Pending;
        } else {
            status = IMarketFactory.NoticeStatus.Ready;
        }
    }

    /// @notice The whole state of a market for the UI (SPEC-V2 §3.3).
    function marketView(address pool) external view returns (MarketView memory m) {
        Ctx memory c = _ctx(pool);
        m.stock = c.pool.stock();
        m.tier = c.pool.tier();
        m.leverageOpen = c.pool.leverageOpen();
        m.priceAge = c.age;
        m.collateral = c.C;
        m.dollarSupply = c.S;
        m.leverageSupply = c.X;
        m.effBand = c.eb;
        m.strength = IMarketRegistry(c.pool.registry()).rebalanceStrength(pool);
        m.buyTarget = LeverageMath.destination(c.eb, Zone.Buy, m.strength);
        m.sellTarget = LeverageMath.destination(c.eb, Zone.Sell, m.strength);
        m.fundingRate = c.pool.fundingRate();
        m.mintsPaused = c.paused;
        m.settled = c.pool.settled();
        if (c.priceOk) {
            m.price = c.P;
            uint256 v = _vDown(c, c.C);
            m.leverage = _levDown(c, c.C, c.S);
            m.backing = c.S == 0 ? type(uint256).max : v.mulDiv(WAD, c.S);
            m.nav = _nav(c);
            m.zone = LeverageMath.zoneOf(m.leverage, c.eb);
            m.dollarMintRoom = _maxMintDollar(c);
            m.leverageMintRoom = _maxMintLeverage(c);
            m.rebalanceable = !m.settled && _rebalanceable(c, m.zone, m.sellTarget);
        }
        IStabilityPoolStreams sp = IStabilityPoolStreams(c.pool.stabilityPool());
        m.totalStaked = IStabilityPool(address(sp)).totalDeposits();
        m.extraRewardToken = sp.extraToken();
        m.dollarRewardRate = _streamRate(sp, STREAM_REWARD);
        m.stockRewardRate = _streamRate(sp, STREAM_STOCK);
        m.extraRewardRate = _streamRate(sp, STREAM_EXTRA);
        (, uint256 budget, uint64 start, uint64 end,) = IStabilityPool(address(sp)).campaign();
        // Below `DUST_DEPOSITS` the StabilityPool refunds campaign time to the sponsor instead of paying stakers.
        if (block.timestamp < end && m.totalStaked >= IStabilityPool(address(sp)).DUST_DEPOSITS()) {
            m.extraRewardRate += budget * WAD / (end - start);
        }
    }

    /// @notice `account`'s xSTOCK, sUSD, stake and pending StabilityPool gains in a market.
    function accountView(address pool, address account) external view returns (AccountView memory a) {
        Ctx memory c = _ctx(pool);
        ILeveragePool p = c.pool;
        a.leverageBalance = IERC20Like(p.leverageToken()).balanceOf(account);
        a.leverageValueUsd = a.leverageBalance.mulDiv(_nav(c), WAD);
        a.dollarBalance = IERC20Like(p.dollarToken()).balanceOf(account);
        IStabilityPool sp = IStabilityPool(p.stabilityPool());
        a.stake = sp.depositOf(account);
        (a.pendingStock, a.pendingReward, a.pendingExtra) = sp.pendingOf(account);
        a.operatorBlocked = p.operatorBlocked(account);
        uint256 total = sp.totalDeposits();
        if (c.funding != 0 && total != 0) {
            // The staker share of the funding the next call mints, split by compounded stake.
            uint256 toStake = c.funding - (c.funding * c.fees.fundingTreasuryBps) / BPS;
            a.pendingReward += a.stake.mulDiv(toStake, total);
        }
    }

    // =====================================================================
    // Internals
    // =====================================================================

    /// @dev xSTOCK NAV at the simulated state; zero while no price is readable.
    function _nav(Ctx memory c) internal view returns (uint256) {
        if (!c.priceOk) return 0;
        if (c.X == 0) return c.pool.initialNav();
        uint256 v = _vDown(c, c.C);
        return v > c.S ? (v - c.S).mulDiv(WAD, c.X) : 0;
    }

    /// @dev Leverage with collateral `C` and sUSD supply `S`; zero when there is no equity.
    function _levAfter(Ctx memory c, uint256 C, uint256 S) internal pure returns (uint256) {
        if (_vUp(c, C) <= S) return 0;
        return _levDown(c, C, S);
    }

    /// @dev True when `rebalance` would find a route: the pool's gates pass, the zone is outside the band and either
    ///      the StabilityPool can take a non-zero offset (sell zone) or the DEX route is set and off cooldown.
    function _rebalanceable(Ctx memory c, Zone zone, uint256 sellTarget) internal view returns (bool) {
        if (!c.guardOk || c.age > c.cfg.mintMaxAge || _vDown(c, c.C) <= c.S || zone == Zone.InBand) return false;
        bool dexOk =
            c.cfg.dexRouter != address(0) && block.timestamp >= uint256(c.pool.lastDexTime()) + c.cfg.dexCooldown;
        if (zone == Zone.Buy) return dexOk && c.U != 0;
        uint256 avail = IStabilityPool(c.pool.stabilityPool()).availableForOffset();
        if (avail != 0) {
            uint256 disc = c.cfg.spDiscountBps;
            uint256 y = LeverageMath.sellSizeSp(c.C.mulDiv(c.P, WAD), _vDown(c, c.C) - c.S, sellTarget, disc);
            if ((y * (BPS - disc)) / BPS != 0) return true;
        }
        return dexOk && c.pool.reserveAsset() != address(0);
    }

    function _maxMintDollar(Ctx memory c) internal pure returns (uint256 stockIn) {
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

    function _maxMintLeverage(Ctx memory c) internal pure returns (uint256 stockIn) {
        if (!c.priceOk || c.X == 0 || _vDown(c, c.C) <= c.S) return 0;
        uint256 v = _vDown(c, c.C);
        if (v >= c.cap) return 0;
        uint256 feeBps = uint256(c.fees.mintStakerBps) + c.fees.mintTreasuryBps;
        stockIn = (c.cap - v).mulDiv(WAD, c.P).mulDiv(BPS, BPS - feeBps);
    }

    /// @dev WAD-scaled tokens per second of a stream, zero once its period has finished.
    function _streamRate(IStabilityPoolStreams sp, uint8 asset) internal view returns (uint256) {
        IStabilityPoolStreams.Stream memory st = sp.streamOf(asset);
        return block.timestamp < st.periodFinish ? st.rate : 0;
    }

    function _ctx(address pool) internal view returns (Ctx memory c) {
        ILeveragePool p = ILeveragePool(pool);
        c.pool = p;
        c.cfg = IRiskConfig(p.riskConfig()).config(p.stock());
        c.fees = ITreasury(p.treasury()).fees();
        c.pairBps = uint256(c.fees.redeemStakerBps) + c.fees.redeemTreasuryBps;
        IMarketRegistry reg = IMarketRegistry(p.registry());
        (c.fees.mintStakerBps, c.fees.mintTreasuryBps) = reg.tradeFee(pool, true);
        (c.fees.redeemStakerBps, c.fees.redeemTreasuryBps) = reg.tradeFee(pool, false);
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
        c.funding = _pendingFunding(c);
        c.S += c.funding;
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
