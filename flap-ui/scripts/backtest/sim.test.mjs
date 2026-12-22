#!/usr/bin/env node
// Tests of the strategy-backtest simulator (the BACKTEST-CORE region of flap-ui/miniapp/more/Component.tsx), run in Node
// outside the browser: `node --test flap-ui/scripts/backtest/sim.test.mjs` (build-miniapp.sh runs it).
// Every price here is synthetic test data. docs/BACKTEST.md describes the model.
import { test } from "node:test";
import assert from "node:assert/strict";
import { baseParams, loadCore } from "./core.mjs";

const core = await loadCore();
const { btSimulate, btHold, btHistory, btCandles, btPoints, btPages, btDecimal, btChoices, btLevDown, btWeekend } = core;
const W = 10n ** 18n;
const usd = (n) => BigInt(Math.round(n * 1e6)) * 10n ** 12n;
// Monday 2023-11-13 00:00 UTC: every series below starts on a weekday.
const T0 = 1_699_833_600;
const series = (prices, step = 600, t0 = T0) => prices.map((p, i) => ({ t: t0 + i * step, p: typeof p === "bigint" ? p : usd(p) }));
const OPEN = { lev: 100n * W, dol: 50n * W, cash: 0n }; // $10,000 + $5,000 at $100: 1.5x
const NO_FUNDING = { atBuy: 0n, atTarget: 0n, atSell: 0n };
const run = (prices, patch = {}, opening = OPEN, step) => btSimulate(series(prices, step), opening, baseParams(patch), true);
const acted = (r) => r.steps.filter((s) => s.rebalance);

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
  const H = 3_600_000;
  const start = T0 * 1000;
  const rows = [];
  for (let i = 0; i < 48; i++) {
    if (i >= 10 && i < 20) continue; // ten hours missing
    rows.push([start + i * H, "100", "100", "100", "100", "0", start + (i + 1) * H - 1]);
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
  const before = r.steps.find((s) => s.t === T0 + 10 * 3600 - 1);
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
  const { candles, dropped } = btCandles([[2000, "2", "2", "2", "2", "0", 2999], [1000, "1", "1", "1", "1.5", "0", 1999],
    [1000, "1", "1", "1", "1.6", "0", 1999], [3000, "x", "1", "1", "1", "0", 3999], [4000, "1", "1", "1", "1", "0", 3000]]);
  assert.equal(dropped, 2);
  assert.deepEqual(candles.map((c) => c.open), [1000, 2000]);
  assert.equal(candles[0].c, 16n * 10n ** 17n);
  const h = btHistory([[0, "100", "1", "1", "100", "0", 999], [1000, "100", "1", "1", "130", "0", 1999]], 1000, 0, 2000);
  assert.equal(h.moves, 1);
});

test("paging: windows split into reads of at most 300 bars that cover the window exactly", () => {
  const H = 3_600_000;
  const pages = btPages(0, 720 * H, H);
  assert.equal(pages.length, 3);
  assert.equal(pages[0].startTime, 0);
  assert.equal(pages[0].endTime, 300 * H - 1);
  assert.equal(pages[2].endTime, 720 * H);
  for (let i = 1; i < pages.length; i++) assert.equal(pages[i].startTime, pages[i - 1].endTime + 1);
  assert.equal(btPages(0, 365 * 86_400_000, 43_200_000).length, 3);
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
