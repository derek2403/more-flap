#!/usr/bin/env node
// Writes contracts/test/fixtures/backtest-trace.json: deterministic traces of the Mini App's backtest simulator on a
// SYNTHETIC price paths (test data only, never shown in the app). contracts/test/unit/backtest/BacktestTrace.t.sol replays
// each trace against a real Range LeveragePool (MockFeed, MockV2Router, a staked StabilityPool) and checks that the
// contract reaches the same state after every step, then that xSTOCK redeems at the last price pay what the simulator's
// exit model (btExit) says, or revert where it says they cannot pass.
//
// Usage: node flap-ui/scripts/backtest/make-trace.mjs [--check]   (--check: exit 1 when the file is out of date)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { baseParams, loadCore } from "./core.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
export const TRACE_FILE = path.resolve(here, "..", "..", "..", "contracts", "test", "fixtures", "backtest-trace.json");
const W = 10n ** 18n;
const T0 = 1_700_000_000; // CoreFixture.T0
const usd = (n) => BigInt(Math.round(n * 1e6)) * 10n ** 12n;
/** Outcome codes shared with BacktestTrace.t.sol. */
const CODES = { none: 0, done: 1, inBand: 2, blocked: 3, priceCheck: 4, noEquity: 5, dexLow: 6 };
/** CoreFixture.NAV0: the fixture opens markets at an xSTOCK price of 10 (the app's markets open at 1). */
const NAV = 10n * W;
const DEAD = 1_000n; // LeveragePool.DEAD_SHARES

/** [seconds after the previous point, price]: flat, a blocked buy, stakers' offsets until they run out, DEX sales in
 * chunks with the cooldown in between, a price jump held by the guard, buys from the reserve until it is spent, and a
 * three-day gap with funding charged afterwards. */
const PATH = [
  [0, 100], [600, 100], [600, 100.4], [600, 101],
  [600, 112], [600, 118], [600, 117], [600, 104], [600, 100],
  [600, 92], [600, 88], [600, 86], [600, 84], [600, 80], [600, 76], [600, 74],
  [600, 70], [600, 66], [600, 63], [200, 62], [200, 62], [200, 62], [200, 61.5], [200, 61.5], [200, 61.5], [600, 61],
  [600, 63], [600, 75], [600, 76], [600, 76], [600, 77], [600, 80], [600, 84], [600, 90], [600, 96], [600, 101],
  [600, 106], [600, 108], [600, 104], [259_200, 104], [600, 103], [600, 102],
];
function points(path = PATH) {
  let t = T0;
  return path.map(([dt, p]) => { t += dt; return { t, p: usd(p) }; });
}
const every = (dt, prices) => prices.map((p, i) => [i ? dt : 0, p]);

/** The traces: [name, lower, upper, target (0 = middle), strength, deposits, settings, path]. The first three share PATH; the
 * others each isolate one mechanism (the reviewer's scenarios): a partial stakers' offset followed by a DEX chunk in the same
 * call, buys blocked without cash, a jump across the whole band held by the price guard, a fall to no equity, a DEX fill
 * below the slippage limit undoing the offset of the same call, and directional strength with the buy cooldown and the
 * 2.00x clamp. `exitAtOpen` is two flat prices: its exits check the redeem at the opening state. `fundingCap` checks that
 * funding never takes more than the equity. */
const SCENARIOS = [
  ["balanced", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 2_000n * W }, { maxChunkUsd: 150n * W }],
  ["advanced", 130, 160, 0, 60, { lev: 100n * W, dol: 45n * W, staked: 1_500n * W }, { maxChunkUsd: 700n * W }],
  ["conservative", 140, 160, 145, 0, { lev: 100n * W, dol: 45n * W, staked: 3_000n * W }, { maxChunkUsd: 1_000n * W }],
  ["spPartialThenDex", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 300n * W }, {}, every(600, [100, 100, 87, 87, 87, 87])],
  ["buyNoCash", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 5_000n * W }, {}, every(600, [100, 106, 112, 118, 123, 123, 123])],
  ["jumpAcrossBand", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 5_000n * W }, {},
    [[0, 100], [600, 100], [600, 75], [600, 75], [600, 75], [600, 75], [600, 75]]],
  ["zeroEquity", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 5_000n * W }, {},
    [[0, 100], [600, 106], [600, 112], [600, 118], [600, 121], [600, 121], [3_601, 30]]],
  ["dexLowRevertsOffset", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 300n * W }, { dexCostBps: 150n },
    every(600, [100, 100, 87, 87, 87])],
  ["strengthCooldown", 180, 210, 0, 80, { lev: 100n * W, dol: 95n * W, staked: 100n * W }, {},
    [[0, 100], [200, 92], [200, 92], [100, 96], [100, 96], [100, 96], [100, 96]]],
  ["exitAtOpen", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 5_000n * W }, {}, every(600, [100, 100])],
  // 30 quiet years at 8%: the funding owed (2.4x the sUSD) is capped at the equity, which ends at exactly zero.
  ["fundingCap", 140, 160, 0, 0, { lev: 100n * W, dol: 50n * W, staked: 5_000n * W }, {}, [[0, 100], [600, 100], [30 * 365 * 86_400, 100]]],
];

/** Redeems of the opener's xSTOCK at the last traced state: the largest that passes, half, and all of it. */
function exitsOf(core, x, r, dep, p0) {
  if (r.wipedAt !== undefined) return [];
  const last = r.steps[r.steps.length - 1];
  const X = (dep.lev * p0) / NAV;
  const holding = X - DEAD;
  const at = { C: last.C, U: last.U, S: last.S, D: last.D };
  const best = core.btExitMax(at, x, last.p, X, holding);
  const amounts = [...new Set([best.xIn, holding / 2n, holding].filter((a) => a > 0n))];
  return amounts.map((xIn) => {
    const e = core.btExit(at, x, last.p, X, xIn);
    if (!e.ok && e.reason !== "short") throw new Error(`exit ${xIn}: ${e.reason} has no Foundry check`);
    return { xIn: String(xIn), ok: e.ok, out: String(e.out), dSp: String(e.dSp), debt: String(e.debt), avail: String(e.avail) };
  });
}

export async function buildTraces() {
  const core = await loadCore();
  const traces = SCENARIOS.map(([name, lower, upper, target, strength, dep, extra, path]) => {
    const pts = points(path);
    const band = { buy: BigInt(lower) * 10n ** 16n, sell: BigInt(upper) * 10n ** 16n,
      target: target ? BigInt(target) * 10n ** 16n : (BigInt(lower) * 10n ** 16n + BigInt(upper) * 10n ** 16n) / 2n };
    const x = baseParams({ band, strength: BigInt(strength), ...extra });
    const r = core.btSimulate(pts, { lev: dep.lev, dol: dep.dol, cash: 0n, staked: dep.staked, nav: NAV }, x, true);
    if (r.invalid) throw new Error(`trace ${name}: ${r.invalid}`);
    for (const s of r.steps) if (!(s.outcome in CODES)) throw new Error(`trace ${name}: outcome ${s.outcome} has no Foundry code`);
    return {
      name, lower, upper, target, strength, levStock: String(dep.lev), dolStock: String(dep.dol), staked: String(dep.staked),
      chunkUsd: String(x.maxChunkUsd), cooldown: Number(x.dexCooldown), slippageBps: Number(x.maxSlippageBps), costBps: Number(x.dexCostBps),
      exitFeeBps: Number(x.exitFeeBps), t0: pts[0].t, p0: String(pts[0].p),
      summary: { rebalances: r.rebalances, offsets: r.offsets, dexTrades: r.dexTrades, partial: r.partial, blockedBuys: r.blockedBuys,
        blockedSells: r.blockedSells, pauses: r.pauses, cancelled: r.cancelled, wiped: r.wipedAt !== undefined },
      // One array per field (the Foundry test reads each column once).
      steps: {
        t: r.steps.map((s) => s.t), price: r.steps.map((s) => String(s.p)), rebalance: r.steps.map((s) => s.rebalance),
        outcome: r.steps.map((s) => CODES[s.outcome]), collateral: r.steps.map((s) => String(s.C)), reserve: r.steps.map((s) => String(s.U)),
        dollarSupply: r.steps.map((s) => String(s.S)), deposits: r.steps.map((s) => String(s.D)), rate: r.steps.map((s) => String(s.rate)),
        lastDex: r.steps.map((s) => String(s.lastDex)),
      },
      exits: exitsOf(core, x, r, dep, pts[0].p),
    };
  });
  return {
    note: "SYNTHETIC prices for tests only (docs/BACKTEST.md section 5). Generated by flap-ui/scripts/backtest/make-trace.mjs from the "
      + "BACKTEST-CORE region of flap-ui/miniapp/more/Component.tsx; do not edit by hand. Outcomes: 0 none, 1 done, 2 in band, "
      + "3 blocked (NoRebalanceRoute), 4 price check (PriceJump), 5 no equity, 6 DEX output below the slippage limit (the swap "
      + "reverts). Exits: xSTOCK redeems of the opener at the last step; ok false means DeleverLiquidityShort(debt, avail).",
    nav: String(NAV), traces,
  };
}

async function main(args) {
  const text = `${JSON.stringify(await buildTraces(), null, 2)}\n`;
  if (args.includes("--check")) {
    const now = fs.existsSync(TRACE_FILE) ? fs.readFileSync(TRACE_FILE, "utf8") : "";
    if (now !== text) { console.error(`make-trace: ${path.relative(process.cwd(), TRACE_FILE)} is out of date; run make-trace.mjs`); process.exit(1); }
    console.log("make-trace: backtest-trace.json is up to date");
    return;
  }
  fs.mkdirSync(path.dirname(TRACE_FILE), { recursive: true });
  fs.writeFileSync(TRACE_FILE, text);
  console.log(`make-trace: wrote ${path.relative(process.cwd(), TRACE_FILE)}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main(process.argv.slice(2));
