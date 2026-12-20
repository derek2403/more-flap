#!/usr/bin/env node
// Browser end-to-end check for the MORE Launcher UI.
//
// Flap's template has no e2e command for Launcher packages (only `launcher:check-source` and
// `launcher:package`), so this harness does for the Launcher what `vault:e2e` / `app:e2e` do for the
// other targets: it bundles Component.tsx with the template's own esbuild and React, renders it in the
// template's Playwright Chromium against a mock host, and checks every launch state on PC, iPad and H5.
//
// Usage: node flap-ui/scripts/launcher-e2e.mjs --work <template checkout> --source <launcher dir> --out <dir>
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const LAUNCHER = "0x" + "a1".repeat(20);
const TOKEN = "0x" + "c3".repeat(16) + "00007777";
const ACCOUNT = "0x" + "d4".repeat(20);
const E18 = "000000000000000000";
const FUTURE = "4102444800"; // 2100: the sale is still running
const PAST = "1767225600"; // 2026-01-01: the sale and its launch window are over

// 1,250 lots of 80,000 coins each (the SPEC-V2 4.1 defaults).
const base = {
  state: "0", lotsSold: "600", tokensPerLot: "80000" + E18, presaleTokens: "100000000" + E18, deadline: FUTURE,
  coin: null, expectedCoin: TOKEN, floorOk: true, myLots: null,
};
const soldOut = { ...base, lotsSold: "1250" };
const guest = { account: null, chainId: null };
const connected = { account: ACCOUNT, chainId: 97 };
const allActions = ["launch", "claim", "refund", "fail"];
const without = (...keep) => allActions.filter((a) => !keep.includes(a));

// expect.buttons / expect.absent / expect.texts / expect.absentTexts hold i18n keys; the harness looks them up per locale.
export const FIXTURES = [
  { name: "open-guest", snapshot: base, wallet: guest,
    expect: { buttons: ["buy", "wallet.connect"], absent: allActions, texts: ["st.open", "riskUpgrade", "hint.buy", "rule.pool", "rule.refund", "rule.fee"] } },
  { name: "open-connected", snapshot: { ...base, myLots: "3" }, wallet: connected,
    expect: { buttons: ["buy"], absent: allActions, texts: ["st.open", "myLots", "myCoins"] } },
  { name: "sold-out-launch", snapshot: { ...soldOut, myLots: "3" }, wallet: connected,
    expect: { buttons: ["launch"], absent: without("launch").concat(["buy"]), texts: ["st.soldOut", "hint.soldOut"] } },
  { name: "sold-out-guest", snapshot: soldOut, wallet: guest,
    expect: { buttons: ["wallet.connect"], absent: allActions.concat(["buy"]), texts: ["st.soldOut"] } },
  { name: "sold-out-floor", snapshot: { ...soldOut, floorOk: false }, wallet: connected,
    expect: { buttons: [], absent: allActions.concat(["buy"]), texts: ["st.soldOut", "floor.fail"], absentTexts: ["hint.soldOut"] } },
  { name: "expired", snapshot: { ...base, deadline: PAST, myLots: "3" }, wallet: connected,
    expect: { buttons: ["fail"], absent: without("fail").concat(["buy"]), texts: ["st.expired", "hint.expired"] } },
  { name: "launch-late", snapshot: { ...soldOut, deadline: PAST }, wallet: connected,
    expect: { buttons: ["fail"], absent: without("fail").concat(["buy"]), texts: ["st.launchLate", "hint.launchLate"] } },
  { name: "launched-claim", snapshot: { ...soldOut, state: "1", coin: TOKEN, myLots: "3" }, wallet: connected,
    expect: { buttons: ["claim", "openApp"], absent: without("claim").concat(["buy"]), texts: ["st.launched", "hint.launched", "myCoins"] } },
  { name: "launched-no-lots", snapshot: { ...soldOut, state: "1", coin: TOKEN, myLots: "0" }, wallet: connected,
    expect: { buttons: ["openApp"], absent: allActions, texts: ["st.launched"] } },
  { name: "failed-refund", snapshot: { ...base, state: "2", myLots: "3" }, wallet: connected,
    expect: { buttons: ["refund"], absent: without("refund").concat(["buy"]), texts: ["st.failed", "hint.failed"] } },
  { name: "cancelled-refund", snapshot: { ...base, state: "3", myLots: "3" }, wallet: connected,
    expect: { buttons: ["refund"], absent: without("refund").concat(["buy"]), texts: ["st.cancelled", "hint.cancelled"] } },
  { name: "failed-no-lots", snapshot: { ...base, state: "2", myLots: "0" }, wallet: connected,
    expect: { buttons: [], absent: allActions.concat(["buy"]), texts: ["st.failed"] } },
  { name: "wrong-network", snapshot: soldOut, wallet: { account: ACCOUNT, chainId: 56 },
    expect: { buttons: ["wallet.switch"], absent: ["launch"], texts: ["st.soldOut"] } },
  { name: "no-instance", launcherAddress: null, snapshot: null, wallet: guest,
    expect: { buttons: [], absent: ["buy", "launch"], texts: ["noInstance"] } },
  { name: "rpc-error", snapshot: null, wallet: connected,
    expect: { buttons: ["refresh"], absent: ["buy", "launch"], texts: ["noData"] } },
  { name: "no-host-bridge", snapshot: base, wallet: null, noRedirect: true,
    expect: { buttons: [], absent: ["buy", "wallet.connect", "launch"], texts: ["redirectFailed"] } },
  { name: "config-guest", surface: "config", wallet: guest,
    expect: { buttons: ["create.review", "config.go"], absent: ["create.prepare", "create.confirm"],
      texts: ["config.title", "config.body", "config.creator", "floor.note", "draft.ready"] } },
  { name: "config-connected", surface: "config", wallet: connected,
    expect: { buttons: ["create.review", "config.go"], absent: ["create.prepare", "create.confirm"], texts: ["config.title"] } },
  { name: "config-no-wallet", surface: "config", wallet: null,
    expect: { buttons: ["create.review", "config.go"], absent: ["create.prepare", "create.confirm"], texts: ["config.creator"] } },
  { name: "config-no-redirect", surface: "config", wallet: guest, noRedirect: true,
    expect: { buttons: ["create.review"], absent: ["config.go"], texts: ["redirectFailed"] } },
];

export const VIEWPORTS = [
  { name: "pc", width: 1440, height: 900 },
  { name: "ipad", width: 834, height: 1194 },
  { name: "h5", width: 390, height: 844 },
];

// Entry bundled with the template's esbuild; `__MORE_CASE__` is set by the page before the bundle runs.
export const ENTRY = `
import { createElement as h, useState } from "react";
import { createRoot } from "react-dom/client";
import { Launcher, LauncherConfig } from "./Component";
import i18n from "./i18n.json";

const spec = globalThis.__MORE_CASE__;
const calls = (globalThis.__MORE_CALLS__ = []);
const note = (name, args) => calls.push({ name, args });

function Root() {
  const [wallet, setWallet] = useState(spec.wallet);
  const messages = i18n[spec.locale];
  const identity = { chainId: 97, factoryAddress: "0x1111111111111111111111111111111111111111" };
  const host = {};
  if (!spec.noRedirect) host.redirect = (path) => { note("redirect", [path]); return spec.redirectResult !== false; };
  if (spec.wallet) {
    host.available = true;
    host.wallet = { ...wallet,
      connect: () => { note("connect", []); setWallet({ account: "${ACCOUNT}", chainId: 97 }); },
      switchChain: async () => { note("switchChain", []); setWallet({ ...wallet, chainId: 97 }); } };
    host.submit = async (input) => {
      note("submit", [input]);
      if (spec.submitError) throw new Error(spec.submitError);
      return { status: "pending", hash: "0x" + "ab".repeat(32) };
    };
    host.checkReceipt = async (hash) => { note("checkReceipt", [hash]); return { status: "success", hash, launcherAddress: "${LAUNCHER}" }; };
    host.refresh = () => note("refresh", []);
    host.quote = async () => { note("quote", []); return "100000000000000000"; };
    host.findSalt = async () => { note("findSalt", []); return "0x" + "7a".repeat(32); };
    host.encode = (params, values) => {
      note("encode", [JSON.parse(JSON.stringify(values[0], (k, x) => (typeof x === "bigint" ? x.toString() : x)))]);
      return "0x" + "12".repeat(64);
    };
    host.openLauncher = (address) => note("openLauncher", [address]);
  }
  if (spec.name === "rpc-error") host.refresh = () => note("refresh", []);
  if (spec.surface === "config") {
    return h(LauncherConfig, { context: { identity, locale: spec.locale, previewOnly: false }, messages, host });
  }
  const context = { identity, locale: spec.locale, snapshot: spec.snapshot,
    launcherAddress: spec.launcherAddress === undefined ? "${LAUNCHER}" : spec.launcherAddress };
  return h(Launcher, { context, messages, host });
}

createRoot(document.getElementById("root")).render(h(Root));
`;

export const IDS = { LAUNCHER, ACCOUNT, TOKEN };

function arg(args, name) {
  const at = args.indexOf(name);
  return at >= 0 ? args[at + 1] : undefined;
}

async function bundle(work, source) {
  const require = createRequire(path.join(work, "package.json"));
  const esbuild = require("esbuild");
  const dir = path.join(work, ".more-e2e");
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });
  for (const file of ["Component.tsx", "i18n.json"]) fs.copyFileSync(path.join(source, file), path.join(dir, file));
  fs.writeFileSync(path.join(dir, "entry.jsx"), ENTRY);
  const result = await esbuild.build({
    entryPoints: [path.join(dir, "entry.jsx")], bundle: true, write: false, format: "iife", platform: "browser",
    jsx: "automatic", target: "es2020", define: { "process.env.NODE_ENV": '"production"' }, logLevel: "silent",
  });
  fs.rmSync(dir, { recursive: true, force: true });
  return result.outputFiles[0].text;
}

function page(script, spec) {
  const data = JSON.stringify(spec).replace(/</g, "\\u003c");
  return `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">`
    + `</head><body style="margin:0;background:#0b0e11"><div id="root" style="max-width:960px;margin:0 auto;padding:16px;box-sizing:border-box"></div>`
    + `<script>globalThis.__MORE_CASE__=${data};</script><script>${script.replace(/<\/script/gi, "<\\/script")}</script></body></html>`;
}

async function layoutProblems(p) {
  return p.evaluate(() => {
    const problems = [];
    const width = document.documentElement.clientWidth;
    if (document.documentElement.scrollWidth > width + 1) problems.push(`horizontal overflow ${document.documentElement.scrollWidth} > ${width}`);
    for (const el of document.querySelectorAll("#root *")) {
      const box = el.getBoundingClientRect();
      if (box.width === 0 && box.height === 0) continue;
      if (box.right > width + 1 || box.left < -1) problems.push(`out of viewport: <${el.tagName.toLowerCase()}> ${(el.textContent || "").slice(0, 40)}`);
      if ((el.tagName === "BUTTON" || el.tagName === "SPAN") && el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).overflow !== "visible") {
        problems.push(`text overflow: ${(el.textContent || "").slice(0, 40)}`);
      }
    }
    return problems.slice(0, 10);
  });
}

async function runCase(browser, script, spec, viewport, messages, out) {
  const p = await browser.newPage({ viewport: { width: viewport.width, height: viewport.height } });
  const errors = [];
  p.on("pageerror", (e) => errors.push(String(e)));
  p.on("console", (msg) => { if (msg.type() === "error") errors.push(msg.text()); });
  const failures = [];
  try {
    await p.setContent(page(script, spec), { waitUntil: "load" });
    await p.waitForSelector("#root section", { timeout: 5000 });
    for (const key of spec.expect.buttons) {
      const n = await p.getByRole("button", { name: messages[key], exact: true }).count();
      if (n !== 1) failures.push(`button "${key}" expected once, found ${n}`);
    }
    for (const key of spec.expect.absent) {
      const n = await p.getByRole("button", { name: messages[key], exact: true }).count();
      if (n !== 0) failures.push(`button "${key}" should be absent, found ${n}`);
    }
    for (const key of spec.expect.texts) {
      const n = await p.getByText(messages[key], { exact: false }).count();
      if (n < 1) failures.push(`text "${key}" missing`);
    }
    for (const key of spec.expect.absentTexts ?? []) {
      const n = await p.getByText(messages[key], { exact: false }).count();
      if (n !== 0) failures.push(`text "${key}" should be absent, found ${n}`);
    }
    failures.push(...await layoutProblems(p));
    await p.screenshot({ path: path.join(out, `${spec.name}-${spec.locale}-${viewport.name}.png`), fullPage: true });
  } catch (e) {
    failures.push(String(e).split("\n")[0]);
  }
  failures.push(...errors.map((e) => `console: ${e}`));
  return { p, failures };
}

const byName = (name) => FIXTURES.find((f) => f.name === name);
const PENDING_HASH = "0x" + "ab".repeat(32);

// Each flow: fixture, extra spec fields, steps (click a button by i18n key), expected host calls and texts.
const CONFIG = { name: "MORE", symbol: "MORE", meta: "", totalSupply: "1000000000" + E18, poolBps: 1000, presaleBps: 1000,
  lotCount: "1250", lotPrice: "10000000000000000", maxLotsPerWallet: "0", saleDuration: "259200", taxBps: 300,
  rewardDuration: "126144000", salt: "0x" + "7a".repeat(32) };
const submitted = (action) => [["submit", { kind: "action", action }], ["checkReceipt", PENDING_HASH], ["refresh"]];

export const FLOWS = [
  { name: "buy-redirect", fixture: "open-connected", clicks: ["buy"], calls: [["redirect", "/apps/more/coin"]] },
  { name: "redirect-refused", fixture: "open-guest", extra: { redirectResult: false }, clicks: ["buy"], texts: ["redirectFailed"] },
  { name: "connect", fixture: "open-guest", clicks: ["wallet.connect"], calls: [["connect"]] },
  { name: "switch-network", fixture: "wrong-network", clicks: ["wallet.switch", "launch"], calls: [["switchChain"]], texts: ["hint.launch"] },
  { name: "launch", fixture: "sold-out-launch", clicks: ["launch", "confirm"], calls: submitted("launch"),
    texts: ["tx.success"], absentAfter: ["launch"] },
  { name: "fail", fixture: "expired", clicks: ["fail", "confirm"], calls: submitted("fail"), texts: ["tx.success"] },
  { name: "claim-review", fixture: "launched-claim", clicks: ["claim"], texts: ["review.receive", "review.noApproval", "hint.claim"] },
  { name: "claim", fixture: "launched-claim", clicks: ["claim", "confirm"], calls: submitted("claim"),
    texts: ["tx.success"], absentAfter: ["claim"] },
  { name: "refund-review", fixture: "failed-refund", clicks: ["refund"], texts: ["review.receive"] },
  { name: "refund", fixture: "failed-refund", clicks: ["refund", "confirm"], calls: submitted("refund"),
    texts: ["tx.success"], absentAfter: ["refund"] },
  { name: "review-back", fixture: "sold-out-launch", clicks: ["launch", "back"], calls: [], presentAfter: ["launch"], noSubmit: true },
  { name: "open-app", fixture: "launched-claim", clicks: ["openApp"], calls: [["redirect", "/apps/more/coin"]] },
  { name: "wallet-rejected", fixture: "sold-out-launch", extra: { submitError: "walletRejected" }, clicks: ["launch", "confirm"],
    texts: ["tx.rejected"] },
  { name: "config-redirect", fixture: "config-guest", clicks: ["config.go"], calls: [["redirect", "/apps/more/coin"]] },
  { name: "config-create", fixture: "config-connected", clicks: ["create.review", "create.prepare", "create.confirm"],
    calls: [["quote"], ["findSalt"], ["encode", CONFIG],
      ["submit", { kind: "create", configuration: "0x" + "12".repeat(64), valueWei: "100000000000000000" }], ["checkReceipt", PENDING_HASH]],
    texts: ["tx.success", "r.fee"] },
  { name: "config-edit-after-review", fixture: "config-connected", clicks: ["create.review", "create.edit"], presentAfter: ["create.review"] },
  { name: "config-bad-symbol", fixture: "config-connected", fill: { symbol: "more!" }, texts: ["bad.symbol", "draft.incomplete"], noSubmit: true },
  { name: "config-bad-lots", fixture: "config-connected", fill: { lots: "1249" }, texts: ["bad.lots"], noSubmit: true },
  { name: "config-rejected", fixture: "config-connected", extra: { submitError: "walletRejected" },
    clicks: ["create.review", "create.prepare", "create.confirm"], texts: ["tx.rejected"] },
];

async function runFlow(browser, script, flow, messages) {
  const spec = { ...byName(flow.fixture), ...(flow.extra ?? {}), locale: "zh" };
  const p = await browser.newPage({ viewport: { width: 390, height: 844 } });
  const errors = [];
  p.on("pageerror", (e) => errors.push(String(e)));
  const failures = [];
  try {
    await p.setContent(page(script, spec), { waitUntil: "load" });
    await p.waitForSelector("#root section", { timeout: 5000 });
    for (const [name, text] of Object.entries(flow.fill ?? {})) await p.fill(`input[name="${name}"]`, text);
    for (const key of flow.clicks ?? []) {
      await p.getByRole("button", { name: messages[key], exact: true }).click({ timeout: 3000 });
    }
    await p.waitForTimeout(150);
    const calls = await p.evaluate(() => globalThis.__MORE_CALLS__);
    for (const [name, arg0] of flow.calls ?? []) {
      const hit = calls.find((c) => c.name === name && (arg0 === undefined || JSON.stringify(c.args[0]) === JSON.stringify(arg0)));
      if (!hit) failures.push(`missing host call ${name}(${JSON.stringify(arg0 ?? "")}); got ${JSON.stringify(calls)}`);
    }
    if (flow.noSubmit && calls.some((c) => c.name === "submit")) failures.push("submit called after Back");
    for (const key of flow.texts ?? []) {
      if (await p.getByText(messages[key], { exact: false }).count() < 1) failures.push(`text "${key}" missing`);
    }
    for (const key of flow.presentAfter ?? []) {
      if (await p.getByRole("button", { name: messages[key], exact: true }).count() !== 1) failures.push(`button "${key}" not shown again`);
    }
    for (const key of flow.absentAfter ?? []) {
      if (await p.getByRole("button", { name: messages[key], exact: true }).count() !== 0) failures.push(`button "${key}" still shown`);
    }
  } catch (e) {
    failures.push(String(e).split("\n")[0]);
  }
  failures.push(...errors.map((e) => `pageerror: ${e}`));
  await p.close();
  return failures;
}

async function main(args) {
  const work = path.resolve(arg(args, "--work") ?? "");
  const source = path.resolve(arg(args, "--source") ?? "");
  const out = path.resolve(arg(args, "--out") ?? "");
  if (!arg(args, "--work") || !arg(args, "--source") || !arg(args, "--out")) {
    console.error("usage: launcher-e2e.mjs --work <template checkout> --source <launcher dir> --out <dir>");
    process.exit(2);
  }
  fs.rmSync(out, { recursive: true, force: true });
  fs.mkdirSync(out, { recursive: true });
  const i18n = JSON.parse(fs.readFileSync(path.join(source, "i18n.json"), "utf8"));
  const script = await bundle(work, source);
  const { chromium } = createRequire(path.join(work, "package.json"))("playwright");
  const browser = await chromium.launch();
  const checks = [];
  const started = Date.now();
  try {
    const runs = [];
    for (const fixture of FIXTURES) {
      for (const viewport of VIEWPORTS) runs.push({ fixture, viewport, locale: "zh" });
      for (const locale of ["en", "ko"]) runs.push({ fixture, viewport: VIEWPORTS[2], locale });
    }
    for (const { fixture, viewport, locale } of runs) {
      const spec = { ...fixture, locale };
      const { p, failures } = await runCase(browser, script, spec, viewport, i18n[locale], out);
      await p.close();
      checks.push({ kind: "state", name: fixture.name, locale, viewport: viewport.name, ok: failures.length === 0, failures });
    }
    for (const flow of FLOWS) {
      const failures = await runFlow(browser, script, flow, i18n.zh);
      checks.push({ kind: "flow", name: flow.name, locale: "zh", viewport: "h5", ok: failures.length === 0, failures });
    }
  } finally {
    await browser.close();
  }
  const failed = checks.filter((c) => !c.ok);
  const report = { ok: failed.length === 0, total: checks.length, passed: checks.length - failed.length,
    failed: failed.length, seconds: Math.round((Date.now() - started) / 100) / 10, checks };
  fs.writeFileSync(path.join(out, "qa-report.json"), JSON.stringify(report, null, 2) + "\n");
  for (const c of failed) console.error(`FAIL ${c.kind} ${c.name} ${c.locale} ${c.viewport}: ${c.failures.join("; ")}`);
  console.log(JSON.stringify({ ok: report.ok, total: report.total, passed: report.passed, failed: report.failed,
    seconds: report.seconds, report: path.join(out, "qa-report.json") }));
  process.exit(report.ok ? 0 : 1);
}

if (process.argv[1] && path.resolve(process.argv[1]) === new URL(import.meta.url).pathname) {
  await main(process.argv.slice(2));
}
