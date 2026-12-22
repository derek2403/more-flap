#!/usr/bin/env node
// Tests of the strategy-backtest simulator (the BACKTEST-CORE region of flap-ui/miniapp/more/Component.tsx), run in Node
// outside the browser: `node --test flap-ui/scripts/backtest/sim.test.mjs` (build-miniapp.sh runs it).
// Every price here is synthetic test data. docs/BACKTEST.md describes the model.
import { test } from "node:test";
import assert from "node:assert/strict";
import { baseParams, loadCore } from "./core.mjs";

// BACKTEST_COMPONENT=<file> runs the suite against another copy of Component.tsx (see core.mjs).
const core = await loadCore();
const { btSimulate, btHold, btHistory, btCandles, btPoints, btReadBack, btDecimal, btChoices, btLevDown, btWeekend, btDestination, btExit } = core;
const W = 10n ** 18n;
const usd = (n) => BigInt(Math.round(n * 1e6)) * 10n ** 12n;
// Monday 2023-11-13 00:00 UTC: every series below starts on a weekday.
const T0 = 1_699_833_600;
const series = (prices, step = 600, t0 = T0) => prices.map((p, i) => ({ t: t0 + i * step, p: typeof p === "bigint" ? p : usd(p) }));
const OPEN = { lev: 100n * W, dol: 50n * W, cash: 0n }; // $10,000 + $5,000 at $100: 1.5x
const NO_FUNDING = { atBuy: 0n, atTarget: 0n, atSell: 0n };
const run = (prices, patch = {}, opening = OPEN, step) => btSimulate(series(prices, step), opening, baseParams(patch), true);
const acted = (r) => r.steps.filter((s) => s.rebalance);
const H = 3_600_000;
/** A K-line row as Binance returns it: the bar closes exactly when the next one opens. */
const bar = (open, intervalMs, o = "100", c = o) => [open, o, o, c, c, "0", open + intervalMs];

test("flat prices: nothing trades, funding is the only cost and matches the closed form", () => {
  const r = run(Array(145).fill(100), {}, OPEN, 600); // one day
  assert.equal(r.rebalances + r.blockedBuys + r.blockedSells + r.pauses, 0);
  assert.equal(r.outsideSec, 0);
  assert.equal(r.startLev, 15n * W / 10n);
  // At the target the rate is 8% a year on S = $5,000; one day ≈ $1.0959 (the rate creeps as S grows).
  const day = (5_000n * W * 8n / 100n) / 365n;
  assert.ok(r.fundingUsd > day - day / 100n && r.fundingUsd < day + day / 100n, `funding ${r.fundingUsd}`);
  assert.equal(r.e0 - r.eEnd, r.fundingUsd);
  // Net return: the funding plus the 0.40% exit fee.
  assert.equal(r.netBps, (r.eEnd * 9_960n) / r.e0 - 10_000n);
  // Without stakers no funding is charged (LeveragePool._accrue needs StabilityPool deposits).
  const none = btSimulate(series(Array(145).fill(100)), { ...OPEN, dol: 0n }, baseParams());
  assert.equal(none.fundingUsd, 0n);
});

test("exact band edges: the sell line itself is inside the band, one wei of leverage above it trades", () => {
  // Leverage at price P: 150P / (150P - 5000). Find the lowest price whose leverage is still <= 1.6x.
  let lo = usd(80), hi = usd(100);
  while (hi - lo > 1n) { const mid = (lo + hi) / 2n; if (btLevDown(150n * W, 0n, 5_000n * W, mid) <= 16n * W / 10n) hi = mid; else lo = mid; }
  const flat = { curve: NO_FUNDING, maxStepBps: 10_000n }; // a loose price guard: these are single large steps
  const inside = run([usd(100), hi, hi, hi], flat);
  assert.equal(btLevDown(150n * W, 0n, 5_000n * W, hi) <= 16n * W / 10n, true);
  assert.equal(inside.outsideSec, 0);
  assert.equal(acted(inside).length, 0);
  const outside = run([usd(100), lo, lo, lo], flat);
  assert.ok(btLevDown(150n * W, 0n, 5_000n * W, lo) > 16n * W / 10n);
  assert.equal(acted(outside)[0].outcome, "done");
  // Buy line: leverage exactly at 1.40x is inside, just below trades (and is blocked: no cash yet).
  lo = usd(100); hi = usd(150);
  while (hi - lo > 1n) { const mid = (lo + hi) / 2n; if (btLevDown(150n * W, 0n, 5_000n * W, mid) >= 14n * W / 10n) lo = mid; else hi = mid; }
  assert.equal(acted(run([usd(100), lo, lo, lo], flat)).length, 0);
  const below = run([usd(100), hi, hi, hi], flat);
  assert.equal(acted(below)[0].outcome, "blocked");
  assert.ok(below.blockedBuys > 0);
});

test("matches LeveragePool's stakers' offset numbers (PoolRebalance.t.sol test_rebalanceSp_2x_minus10)", () => {
  const x2 = { band: { buy: 185n * W / 100n, target: 2n * W, sell: 21n * W / 10n }, curve: NO_FUNDING };
  const r = run([100, 90, 90], x2, { lev: 100n * W, dol: 100n * W, cash: 0n });
  const step = acted(r)[0];
  assert.equal(step.outcome, "done");
  const d = 10_000n * W - step.S;
  const q = 200n * W - step.C;
  assert.ok(d > 2_020_408_163_265_306_122_448n - 10n ** 6n && d < 2_020_408_163_265_306_122_448n + 10n ** 6n, `d ${d}`);
  assert.ok(q > 22_675_736_961_451_247_165n - 10n ** 6n && q < 22_675_736_961_451_247_165n + 10n ** 6n, `q ${q}`);
  // The stock the stakers receive is rounded down (LeveragePool._spOffset), not up (that is the redeem's rounding).
  assert.equal(q, (d * W * 10_000n) / (90n * W * 9_900n));
  assert.notEqual((d * W * 10_000n) % (90n * W * 9_900n), 0n, "the case must not divide exactly");
  assert.equal(step.D, 10_000n * W - d);
});

test("price jump: a move above 15% within an hour waits for the 15-minute confirmation", () => {
  const r = run([100, 80, 80, 80, 80], { curve: NO_FUNDING }, OPEN, 600);
  const steps = acted(r);
  assert.equal(steps[0].outcome, "priceCheck");
  assert.equal(steps[1].outcome, "done");
  assert.equal(r.pauses, 1);
  // A jump that does not hold (back within 15% of the old price) is never confirmed and never needed.
  const back = run([100, 80, 100, 100], { curve: NO_FUNDING });
  assert.equal(back.rebalances, 0);
});

test("zero equity: a fall that wipes the leverage side stops the run at -100%", () => {
  // No stakers and no DEX route: nothing can deleverage, and equity = 150P - 5,000 reaches zero near $33.
  const r = run([100, 95, 90, 70, 55, 40, 30, 20], { route: false, maxStepBps: 10_000n }, { ...OPEN, staked: 0n });
  assert.equal(r.wipedAt !== undefined, true);
  assert.equal(r.eEnd, 0n);
  assert.equal(r.netBps, -10_000n);
  assert.equal(r.ddBps, 10_000n);
});

test("depleted reserves: buys need cash; with cash they stop when it runs out", () => {
  const up = [100, 110, 120, 130, 140, 150, 160, 170, 180];
  const noCash = run(up, { curve: NO_FUNDING });
  assert.equal(noCash.rebalances, 0);
  assert.ok(noCash.blockedBuys > 0);
  const cash = run(up, { curve: NO_FUNDING }, { lev: 90n * W, dol: 50n * W, cash: 1_000n * W });
  assert.ok(cash.dexTrades > 0);
  const last = cash.steps[cash.steps.length - 1];
  assert.equal(last.U, 0n);
  assert.ok(cash.blockedBuys > 0, "buys are blocked once the cash is spent");
  // Stakers run out: sells go to the DEX; without a route they are blocked.
  const down = [100, 92, 85, 79, 73, 68, 63];
  const thin = { lev: 100n * W, dol: 50n * W, cash: 0n, staked: 600n * W };
  const noRoute = run(down, { route: false, curve: NO_FUNDING }, thin);
  assert.ok(noRoute.offsets > 0);
  assert.equal(noRoute.steps[noRoute.steps.length - 1].D, W, "stakers keep only StabilityPool.MIN_TOTAL");
  assert.ok(noRoute.blockedSells > 0);
});

test("partial fills: the DEX chunk limit splits a large sale, and the cooldown spaces the chunks", () => {
  // No stakers (staked 0): every sale goes to the DEX, $300 at a time, at most one every 300 s; prices every 200 s.
  // At $78 leverage is 1.746x; about $980 must be sold before it is back under the 1.60x line.
  const r = btSimulate(series([100, 78, 78, 78, 78, 78, 78, 78, 78, 78, 78, 78], 200), { ...OPEN, staked: 0n },
    baseParams({ maxChunkUsd: 300n * W, maxStepBps: 10_000n }), true);
  const done = r.steps.filter((x) => x.outcome === "done");
  assert.equal(done.length, 4);
  assert.equal(r.offsets, 0);
  assert.equal(r.dexTrades, done.length);
  assert.equal(r.partial, done.length, "every chunk is smaller than the excess");
  for (let i = 1; i < done.length; i++) assert.ok(done[i].lastDex - done[i - 1].lastDex >= 300n);
  assert.ok(r.blockedSells > 0, "attempts inside the cooldown are blocked");
  assert.ok(done.every((x, i) => i === 0 || x.U > done[i - 1].U), "each chunk adds cash");
  assert.equal(r.fundingUsd, 0n, "no stakers, no funding");
});

test("delayed execution and no look-ahead", () => {
  const prices = [100, 100, 85, 85, 85, 85, 85, 85];
  const one = run(prices, { curve: NO_FUNDING, maxStepBps: 10_000n });
  const three = run(prices, { curve: NO_FUNDING, maxStepBps: 10_000n, delay: 3 });
  const firstAct = (r) => r.steps.findIndex((s) => s.rebalance);
  assert.equal(firstAct(one), 3); // decided at index 2, acts at the next price
  assert.equal(firstAct(three), 5);
  // The state at each step depends only on prices up to that step: a cut series gives the same steps.
  const full = run([100, 97, 91, 86, 92, 99, 104, 96, 88, 83, 90], {}, OPEN, 900);
  for (let k = 3; k <= 11; k++) {
    const part = run([100, 97, 91, 86, 92, 99, 104, 96, 88, 83, 90].slice(0, k), {}, OPEN, 900);
    assert.deepEqual(part.steps, full.steps.slice(0, k));
  }
});

test("weekends: with the feed paused nothing happens on Saturday or Sunday, and the pending action waits for Monday", () => {
  // Friday 2023-11-17 12:00 UTC, steps of 6 hours through Monday.
  const fri = 1_700_222_400;
  const prices = [100, 100, 99, 98, 85, 84, 84, 84, 84, 84, 84, 84, 84, 84, 84];
  const pts = series(prices, 21_600, fri);
  const paused = btSimulate(pts, OPEN, baseParams({ closedWeekends: true, curve: NO_FUNDING }), true);
  assert.ok(paused.steps.every((s) => !btWeekend(s.t)));
  const firstAct = paused.steps.find((s) => s.rebalance);
  assert.equal(new Date(firstAct.t * 1000).getUTCDay(), 1, "acts on Monday");
  const open = btSimulate(pts, OPEN, baseParams({ curve: NO_FUNDING }), true);
  assert.ok(open.steps.some((s) => btWeekend(s.t) && s.rebalance));
});

test("missing prices: gaps are counted, never filled, and funding for the gap is charged at the next price", () => {
  const start = T0 * 1000;
  const rows = [];
  for (let i = 0; i < 48; i++) {
    if (i >= 10 && i < 20) continue; // ten hours missing
    rows.push(bar(start + i * H, H));
  }
  rows.push(["bad", "1", "1", "1", "1", "0", 1]);
  const h = btHistory(rows, H, start, start + 48 * H);
  assert.equal(h.missing, 10);
  assert.equal(h.dropped, 1);
  assert.equal(h.candles.length, 38);
  assert.equal(h.lateStart, false);
  assert.equal(h.stale, false);
  const pts = btPoints(h.candles);
  assert.ok(pts.every((p, i) => i === 0 || p.t > pts[i - 1].t));
  assert.ok(!pts.some((p) => p.t > T0 + 10 * 3600 && p.t < T0 + 20 * 3600), "no price inside the gap");
  const r = btSimulate(pts, OPEN, baseParams(), true);
  const before = r.steps.find((s) => s.t === T0 + 10 * 3600);
  const after = r.steps.find((s) => s.t === T0 + 20 * 3600);
  const expected = (before.S * (before.rate * BigInt(after.t - before.t))) / (W * 365n * 86_400n);
  assert.equal(after.S - before.S, expected);
  // Late start and stale history.
  const late = btHistory(rows.slice(5, 30), H, start, start + 48 * H);
  assert.equal(late.lateStart, true);
  assert.equal(late.stale, true);
});

test("K-line rows: prices parse exactly, bad rows are dropped, duplicates kept once, big moves flagged", () => {
  assert.equal(btDecimal("123.45"), 12_345n * 10n ** 16n);
  assert.equal(btDecimal("0.000000000000000000123"), null); // below one wei
  for (const bad of ["1e5", "-1", "", "0", "0.0", "abc", 5, null]) assert.equal(btDecimal(bad), null);
  const { candles, dropped, dupes, conflicts } = btCandles([[2000, "2", "2", "2", "2", "0", 3000], [1000, "1", "1", "1", "1.5", "0", 2000],
    [1000, "1", "1", "1", "1.6", "0", 2000], [2000, "2", "2", "2", "2", "0", 3000], [3000, "x", "1", "1", "1", "0", 4000],
    [4000, "1", "1", "1", "1", "0", 3000], [5000, "1", "1", "1", "1", "0", 5000]]);
  assert.equal(dropped, 3);
  assert.deepEqual(candles.map((c) => c.open), [1000, 2000]);
  assert.equal(candles[0].c, 16n * 10n ** 17n, "the later of two rows with one open time is kept");
  assert.equal(dupes, 2, "every repeated open time is counted");
  assert.equal(conflicts, 1, "one repeat disagrees with the row it replaces");
  const hd = btHistory([bar(0, 1000), bar(0, 1000, "100", "101"), bar(1000, 1000)], 1000, 0, 2000);
  assert.deepEqual([hd.dupes, hd.conflicts, hd.candles.length], [1, 1, 2]);
  const h = btHistory([[0, "100", "1", "1", "100", "0", 1000], [1000, "100", "1", "1", "130", "0", 2000]], 1000, 0, 2000);
  assert.equal(h.moves, 1);
});

/** A fake Binance K-line endpoint with endTime-only paging: each read returns the `limit` bars up to the one containing
 * `endTime` (the bar in progress included, as the live endpoint does). History starts at `firstOpen`. */
function fakeKlines(intervalMs, nowMs, firstOpen = 0, ignoreEnd = false) {
  const reads = [];
  const read = async (endTime) => {
    reads.push(endTime);
    const lastOpen = Math.floor(Math.min(ignoreEnd ? nowMs : endTime, nowMs) / intervalMs) * intervalMs;
    const rows = [];
    for (let open = lastOpen; rows.length < 300 && open >= firstOpen; open -= intervalMs) rows.unshift(bar(open, intervalMs));
    return rows;
  };
  return { reads, read };
}

test("paging: reads go backwards with endTime only and cover each window in 3, 3, 2 and 3 reads", async () => {
  // The read is not on a bar boundary, so the bars wholly inside the window are one fewer than its intervals.
  const now = 1_797_932_407_560; // a read at 09:40 UTC
  for (const [days, intervalMs, bars, reads] of [[7, 900_000, 672, 3], [30, H, 720, 3], [90, 4 * H, 540, 2], [365, 12 * H, 730, 3]]) {
    const startMs = now - days * 86_400_000;
    const k = fakeKlines(intervalMs, now);
    const rows = await btReadBack(k.read, startMs, now);
    assert.equal(k.reads.length, reads, `${days}D reads`);
    assert.equal(k.reads[0], now);
    for (let i = 1; i < k.reads.length; i++) assert.ok(k.reads[i] < k.reads[i - 1], "each page ends before the previous one");
    const h = btHistory(rows, intervalMs, startMs, now);
    assert.equal(h.candles.length, bars - 1, `${days}D bars inside the window`);
    assert.equal(h.unfinished, 1, "the bar in progress is left out");
    assert.ok(h.last <= now, "no price after the read");
    assert.deepEqual([h.missing, h.dupes, h.dropped, h.lateStart, h.stale], [0, 0, 0, false, false]);
    assert.ok(h.first >= startMs && h.first < startMs + intervalMs);
  }
  // History that starts inside the window: the pager stops at the first empty page and the late start is reported.
  const late = fakeKlines(H, now, Math.floor(now / H) * H - 400 * H);
  const lateRows = await btReadBack(late.read, now - 30 * 86_400_000, now);
  assert.equal(late.reads.length, 3);
  assert.equal(btHistory(lateRows, H, now - 30 * 86_400_000, now).lateStart, true);
  // An endpoint that ignores endTime cannot loop: the second page does not move back, so reading stops.
  const stuck = fakeKlines(H, now, 0, true);
  const stuckRows = await btReadBack(stuck.read, now - 30 * 86_400_000, now);
  assert.equal(stuck.reads.length, 2);
  assert.equal(btHistory(stuckRows, H, now - 30 * 86_400_000, now).dupes, 299);
});

test("the bar still in progress is never used as a price at a future time", () => {
  const start = T0 * 1000;
  const readMs = start + 10 * H + 40 * 60_000; // 40 minutes into bar 10
  const rows = Array.from({ length: 11 }, (_, i) => bar(start + i * H, H, "100", i === 10 ? "150" : "100"));
  const h = btHistory(rows, H, start, readMs);
  assert.equal(h.unfinished, 1);
  assert.equal(h.candles.length, 10);
  assert.equal(h.last, start + 10 * H);
  assert.equal(h.moves, 0, "the unfinished bar's price is not read");
  assert.ok(btPoints(h.candles).every((p) => p.t * 1000 <= readMs));
});

test("real candles close when the next opens: one price point per bar boundary", () => {
  const start = T0 * 1000;
  const rows = Array.from({ length: 300 }, (_, i) => bar(start + i * H, H, String(100 + (i % 7)), String(100 + ((i + 1) % 7))));
  const h = btHistory(rows, H, start, start + 300 * H);
  const pts = btPoints(h.candles);
  assert.equal(pts.length, h.candles.length + 1);
  assert.ok(pts.every((p, i) => i === 0 || p.t - pts[i - 1].t === 3_600));
  assert.equal(pts[1].p, h.candles[0].c, "each point after the first is a close");
});

test("strategies: preset targets as /create sends them, the chosen one marked, and the opening rule", () => {
  const c = btChoices(140, 160, "range.aggressive", 70);
  assert.deepEqual(c.map((x) => x.key), ["range.conservative", "range.balanced", "range.aggressive", "range.advanced", "bt.noRebalance"]);
  assert.deepEqual(c.map((x) => x.band.target), [145n * W / 100n, 150n * W / 100n, 155n * W / 100n, 150n * W / 100n, 155n * W / 100n]);
  assert.equal(c.find((x) => x.yours).key, "range.aggressive");
  assert.equal(c[3].strength, 50n);
  assert.equal(btChoices(140, 160, "range.advanced", 70)[3].strength, 70n);
  assert.equal(btChoices(190, 210, "range.balanced", 50)[2].band.target, 200n * W / 100n);
  // A dollar side above lev * (target - 1) is rejected as LeveragePool.seed does.
  const r = btSimulate(series([100, 100]), { lev: 100n * W, dol: 46n * W, cash: 0n }, baseParams({ band: c[0].band }));
  assert.equal(r.invalid, "opening");
  assert.equal(btSimulate(series([100]), OPEN, baseParams()).invalid, "empty");
});

test("DEX output below the slippage limit fails the whole rebalance", () => {
  const r = btSimulate(series([100, 85, 85, 85, 85], 600), { ...OPEN, staked: 0n },
    baseParams({ dexCostBps: 150n, maxStepBps: 10_000n }), true);
  assert.equal(r.rebalances, 0);
  assert.ok(r.steps.some((s) => s.outcome === "dexLow"));
  assert.equal(r.blockedSells, r.steps.filter((s) => s.rebalance).length);
  assert.ok(r.steps.every((s) => s.U === 0n && s.lastDex === 0n), "a reverted call changes nothing");
});

test("holding the stock and the pool without rebalancing", () => {
  const prices = [100, 120, 90, 110];
  assert.deepEqual(btHold(series(prices)), { netBps: 1_000n, ddBps: 2_500n });
  const still = run(prices, { rebalance: false, maxStepBps: 10_000n });
  assert.equal(still.rebalances, 0);
  assert.ok(still.outsideSec > 0);
});

test("buy cooldown: a buy within dexCooldown of a DEX sale is blocked, then runs once the cooldown has passed", () => {
  // No stakers: the fall is answered by a DEX sale at t=200; the rise at t=300 puts leverage under the buy line.
  const r = btSimulate(series([100, 85, 85, 110, 110, 110], 100), { ...OPEN, staked: 0n },
    baseParams({ maxStepBps: 10_000n, curve: NO_FUNDING }), true);
  const [, , sold, , early, late] = r.steps;
  assert.deepEqual([sold.outcome, early.outcome, late.outcome], ["done", "blocked", "done"]);
  assert.equal(sold.lastDex, BigInt(T0 + 200));
  assert.ok(sold.U > 0n, "the sale built a reserve");
  assert.equal(early.t - T0, 400, "inside the 300 s cooldown");
  assert.equal(early.U, sold.U, "the blocked buy changed nothing");
  assert.equal(late.lastDex, BigInt(T0 + 500));
  assert.ok(late.U < sold.U && late.C > sold.C, "the buy spent cash on stock");
  assert.equal(r.blockedBuys, 1);
});

test("directional strength: the buy target is clamped to 2.00x (band 1.80-2.10 at 80% would aim at 2.04x)", () => {
  const band = { buy: 180n * W / 100n, target: 195n * W / 100n, sell: 210n * W / 100n };
  assert.equal(btDestination(band, "buy", 80n), 2n * W);
  assert.equal(btDestination(band, "sell", 80n), 186n * W / 100n);
  // In a run: a sale builds cash, a rise puts leverage under 1.80x, and the buy stops at 2.00x (not 2.04x).
  const r = btSimulate(series([100, 92, 92, 96, 96, 96], 200), { lev: 100n * W, dol: 95n * W, cash: 0n, staked: 0n },
    baseParams({ band, strength: 80n, maxStepBps: 10_000n, curve: NO_FUNDING }), true);
  const buy = r.steps.find((s, i) => i > 2 && s.outcome === "done");
  assert.ok(buy, "a buy ran");
  assert.ok(buy.U > 0n, "cash was left: the target, not the cash, ended the buy");
  // The buy is sized on 2.00x of the equity before the trade; the DEX cost leaves leverage a little above it (2.04x unclamped).
  const lev = btLevDown(buy.C, buy.U, buy.S, buy.p);
  assert.ok(lev > 2n * W && lev < 2_002n * W / 1_000n, `leverage after the buy ${lev}`);
});

test("funding is capped at the equity: a long gap at a high rate ends the leverage side at zero, never below", () => {
  const year = 365 * 86_400;
  const steep = { atBuy: 3n * W, atTarget: 3n * W, atSell: 3n * W }; // 300% a year: one year owes 1.5x the equity
  const r = btSimulate(series([100, 100], year), OPEN, baseParams({ curve: steep }), true);
  assert.equal(r.fundingUsd, r.e0, "funding takes exactly the equity");
  assert.equal(r.eEnd, 0n);
  assert.ok(r.wipedAt !== undefined);
  assert.equal(r.steps[1].S, 15_000n * W, "sUSD supply equals the pool value");
});

// The opener's xSTOCK at $100 with lev 100 / dol 50, all 5,000 sUSD staked, band 1.40/1.50/1.60, NAV 10: 1,000 xSTOCK.
const OPENED = { C: 150n * W, U: 0n, S: 5_000n * W, D: 5_000n * W };
const X0 = 1_000n * W;

test("exit: a redeem pays the stakers' discount on the debt it retires (half the xSTOCK at the opening)", () => {
  const x = baseParams();
  const half = btExit(OPENED, x, 100n * W, X0, (X0 - 1_000n) / 2n);
  assert.equal(half.ok, true);
  assert.equal(half.lLim, 16n * W / 10n, "the sell line bounds leverage after the redeem");
  assert.ok(half.debt > 1_999n * W && half.debt <= 2_000n * W, `debt ${half.debt}`);
  assert.equal(half.dSp, half.debt);
  const valueUsd = (half.out * 100n * W) / W;
  // $4,959.88 against $4,980.00 from value x (1 - fee): the discount on $2,000 of debt costs another 40 bp.
  assert.ok(valueUsd > 4_959_87n * W / 100n && valueUsd < 4_959_89n * W / 100n, `value ${valueUsd}`);
  // The whole holding cannot leave at once: the StabilityPool keeps 1 sUSD, so the last sUSD has no taker.
  const all = btExit(OPENED, x, 100n * W, X0, X0 - 1_000n);
  assert.equal(all.ok, false);
  assert.equal(all.reason, "short");
  assert.equal(all.avail, 4_999n * W);
  // Without sUSD (no dollar side) nothing is retired and the whole holding leaves for its value less the fee.
  const alone = btExit({ C: 100n * W, U: 0n, S: 0n, D: 0n }, x, 100n * W, X0, X0 - 1_000n);
  assert.equal(alone.ok, true);
  assert.equal(alone.dSp, 0n);
});

test("exit result: the largest redeem at the end and its return after every exit cost", () => {
  const r = run(Array(13).fill(100), {}, { ...OPEN, nav: 10n * W }, 600);
  const ex = r.exit;
  assert.ok(ex, "an exit is reported");
  assert.equal(ex.holding, X0 - 1_000n);
  assert.equal(ex.full, false);
  assert.equal(ex.reason, "short");
  assert.ok(ex.xIn > 0n && ex.shareBps < 10_000n && ex.shareBps > 9_000n, `share ${ex.shareBps}`);
  const last = r.steps[r.steps.length - 1];
  const at = { C: last.C, U: last.U, S: last.S, D: last.D };
  assert.equal(btExit(at, baseParams(), last.p, X0, ex.xIn).ok, true, "the reported amount passes");
  assert.equal(btExit(at, baseParams(), last.p, X0, ex.xIn + 1n).ok, false, "one more wei of xSTOCK does not");
  assert.ok(ex.retBps < r.netBps, "a real exit pays more than the redeem fee");
  // Without a dollar side the whole holding leaves and the exit return equals the marked return less the fee.
  const solo = run([100, 100, 100], { curve: NO_FUNDING }, { lev: 100n * W, dol: 0n, cash: 0n });
  assert.equal(solo.exit.full, true);
  assert.ok(solo.exit.retBps >= solo.netBps - 1n && solo.exit.retBps <= solo.netBps + 1n, `${solo.exit.retBps} vs ${solo.netBps}`);
  // No exit is reported once the leverage side has no equity.
  const steep = { atBuy: 3n * W, atTarget: 3n * W, atSell: 3n * W };
  assert.equal(btSimulate(series([100, 100], 365 * 86_400), OPEN, baseParams({ curve: steep })).exit, undefined);
});
