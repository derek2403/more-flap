// Loads the strategy-backtest simulator from the Mini App source, so it is tested exactly as it ships.
//
// The region between "BACKTEST-CORE START" and "BACKTEST-CORE END" in flap-ui/miniapp/more/Component.tsx is pure
// TypeScript (no imports, no React, no enums). It is copied to a temporary .ts module with an export list and imported
// with Node's built-in type stripping (Node 22.18+ / 23.6+). The temporary folder is removed after the import.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
/** The shipped Component.tsx; BACKTEST_COMPONENT=<file> points the tests and the trace at another copy (mutation checks). */
export const COMPONENT = process.env.BACKTEST_COMPONENT ? path.resolve(process.env.BACKTEST_COMPONENT)
  : path.resolve(here, "..", "..", "miniapp", "more", "Component.tsx");
const NAMES = ["btSimulate", "btHold", "btHistory", "btCandles", "btPoints", "btReadBack", "btDecimal", "btChoices", "btWeekend", "btEffBand",
  "btFundingRate", "btDestination", "btSellRate", "btBuyRate", "btLevDown", "btLevUp", "btZoneOf", "btExit", "btExitMax"];

/** The core region's source text. */
export function coreSource(file = COMPONENT) {
  const text = fs.readFileSync(file, "utf8");
  const start = text.indexOf("// ---- BACKTEST-CORE START");
  const end = text.indexOf("// ---- BACKTEST-CORE END ----");
  if (start < 0 || end < start) throw new Error(`backtest core markers not found in ${file}`);
  const core = text.slice(start, end);
  if (/^\s*import\s/m.test(core)) throw new Error("the backtest core must not import anything");
  return core;
}

/** Imports the core region as a module. */
export async function loadCore(file = COMPONENT) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "more-backtest-"));
  try {
    const mod = path.join(dir, "core.ts");
    fs.writeFileSync(path.join(dir, "package.json"), '{ "type": "module" }\n');
    fs.writeFileSync(mod, `${coreSource(file)}\nexport { ${NAMES.join(", ")} };\n`);
    return await import(pathToFileURL(mod).href);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

const W = 10n ** 18n;
/** Market settings of the tests and the trace: the testnet deploy values and the default fee schedule. */
export function baseParams(patch = {}) {
  return {
    band: { buy: 140n * W / 100n, target: 150n * W / 100n, sell: 160n * W / 100n }, strength: 0n, ceiling: 21n * W / 10n,
    curve: { atBuy: 15n * W / 100n, atTarget: 8n * W / 100n, atSell: 2n * W / 100n }, fundingTreasuryBps: 1_000n,
    spDiscountBps: 100n, maxSlippageBps: 100n, dexCooldown: 300n, maxChunkUsd: 5_000n * W, route: true, reserveAsset: true,
    dexCostBps: 50n, maxStepBps: 1_500n, stepWindow: 3_600n, confirmDelay: 900n, exitFeeBps: 40n, rebalance: true, delay: 1,
    closedWeekends: false, ...patch,
  };
}
