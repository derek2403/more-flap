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
const STOCK = "0x" + "b2".repeat(20);
const TOKEN = "0x" + "c3".repeat(16) + "00007777";
const ACCOUNT = "0x" + "d4".repeat(20);
const E18 = "000000000000000000";
const DEADLINE = "1767225600"; // fixed so screenshots are stable

const base = {
  stock: STOCK, tier: "20000", deadline: DEADLINE, status: "0", levTotal: "120" + E18, usdTotal: "80" + E18,
  levMatched: "70" + E18, priceFresh: true, canOpen: false, blocker: "1", token: null,
  myLev: null, myUsd: null, myWithdrawable: null, myTokens: null, myStake: null,
};
const mine = { myLev: "5" + E18, myUsd: "0", myWithdrawable: "5" + E18, myTokens: "0", myStake: "0" };
const guest = { account: null, chainId: null };
const connected = { account: ACCOUNT, chainId: 97 };

// expect.buttons / expect.absent / expect.texts / expect.absentTexts hold i18n keys; the harness looks them up per locale.
export const FIXTURES = [
  { name: "escrow-guest", snapshot: base, wallet: guest,
    expect: { buttons: ["goLev", "goUsd", "wallet.connect"], absent: ["open", "abort", "withdraw", "trade"], texts: ["status.escrow", "riskUpgrade", "hint.escrow"] } },
  { name: "escrow-connected", snapshot: { ...base, ...mine }, wallet: connected,
    expect: { buttons: ["goLev", "goUsd", "withdraw"], absent: ["open", "abort", "trade"], texts: ["status.escrow"] } },
  { name: "locked", snapshot: { ...base, ...mine, status: "1", myWithdrawable: "0" }, wallet: connected,
    expect: { buttons: ["goLev", "goUsd"], absent: ["withdraw", "open", "abort"], texts: ["status.locked", "hint.locked", "openBy"] } },
  { name: "ready-open", snapshot: { ...base, status: "2", tier: "15000", canOpen: true, blocker: "0" }, wallet: connected,
    expect: { buttons: ["open"], absent: ["abort", "goLev", "withdraw"], texts: ["status.ready", "openBy"] } },
  { name: "ready-stale-price", snapshot: { ...base, status: "2", priceFresh: false, blocker: "3" }, wallet: connected,
    expect: { buttons: [], absent: ["open", "abort"], texts: ["blocker.3", "blocker.wait", "price.stale"] } },
  { name: "ready-abort", snapshot: { ...base, status: "2", blocker: "15" }, wallet: connected,
    expect: { buttons: ["abort"], absent: ["open"], texts: ["blocker.15"] } },
  // review fix: price-dependent blockers (10-14) wait; no abort
  { name: "ready-price-wait", snapshot: { ...base, status: "2", blocker: "12" }, wallet: connected,
    expect: { buttons: [], absent: ["open", "abort"], texts: ["blocker.12", "blocker.waitPrice"] } },
  // review fix: blocker 5 (price not yet confirmed) keeps Open, which records the price
  { name: "ready-confirm-price", snapshot: { ...base, status: "2", blocker: "5" }, wallet: connected,
    expect: { buttons: ["open"], absent: ["abort"], texts: ["blocker.5", "blocker.wait"] } },
  // review fix: a dollar-side contributor after open gets a way to claim the stake
  { name: "opened-dollar", snapshot: { ...base, status: "3", token: TOKEN, myLev: "0", myUsd: "100" + E18, myWithdrawable: "0", myTokens: "0",
    myStake: "99" + E18 }, wallet: connected,
    expect: { buttons: ["trade", "claimStake"], absent: ["withdraw", "open", "abort"], texts: ["hint.claimStake"] } },
  // review fix: once the stake is claimed (stakeClaimableOf = 0) the claim redirect and its hint are gone
  { name: "opened-dollar-claimed", snapshot: { ...base, status: "3", token: TOKEN, myLev: "0", myUsd: "100" + E18, myWithdrawable: "0",
    myTokens: "0", myStake: "0" }, wallet: connected,
    expect: { buttons: ["trade"], absent: ["claimStake", "withdraw", "open", "abort"], texts: ["status.opened"],
      absentTexts: ["hint.claimStake"] } },
  { name: "opened", snapshot: { ...base, ...mine, status: "3", token: TOKEN, myWithdrawable: "2" + E18, myTokens: "1234" + E18 },
    wallet: connected,
    expect: { buttons: ["trade", "withdraw"], absent: ["goLev", "open", "abort"], texts: ["status.opened", "hint.opened"] } },
  { name: "failed", snapshot: { ...base, ...mine, status: "4" }, wallet: connected,
    expect: { buttons: ["withdraw"], absent: ["goLev", "open", "abort", "trade"], texts: ["status.failed"] } },
  { name: "wrong-network", snapshot: { ...base, status: "2", canOpen: true, blocker: "0" }, wallet: { account: ACCOUNT, chainId: 56 },
    expect: { buttons: ["wallet.switch"], absent: ["open"], texts: ["status.ready"] } },
  { name: "no-instance", launcherAddress: null, snapshot: null, wallet: guest,
    expect: { buttons: [], absent: ["goLev", "open"], texts: ["noInstance"] } },
  { name: "rpc-error", snapshot: null, wallet: connected,
    expect: { buttons: ["refresh"], absent: ["goLev", "open"], texts: ["noData"] } },
  { name: "no-host-bridge", snapshot: base, wallet: null, noRedirect: true,
    expect: { buttons: [], absent: ["goLev", "wallet.connect", "open"], texts: ["redirectFailed"] } },
  { name: "config", surface: "config", wallet: null,
    expect: { buttons: ["config.go"], absent: [], texts: ["config.title", "config.body"] } },
  { name: "config-no-redirect", surface: "config", wallet: null, noRedirect: true,
    expect: { buttons: [], absent: ["config.go"], texts: ["redirectFailed"] } },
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
    host.checkReceipt = async (hash) => { note("checkReceipt", [hash]); return { status: "success", hash }; };
    host.refresh = () => note("refresh", []);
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
export const FLOWS = [
  { name: "escrow-redirect-lev", fixture: "escrow-connected", clicks: ["goLev"],
    calls: [["redirect", `/apps/more/launch/${LAUNCHER}?side=lev`]] },
  { name: "escrow-redirect-usd", fixture: "escrow-connected", clicks: ["goUsd"],
    calls: [["redirect", `/apps/more/launch/${LAUNCHER}?side=usd`]] },
  { name: "redirect-refused", fixture: "escrow-guest", extra: { redirectResult: false }, clicks: ["goLev"],
    texts: ["redirectFailed"] },
  { name: "connect", fixture: "escrow-guest", clicks: ["wallet.connect"], calls: [["connect"]] },
  { name: "switch-network", fixture: "wrong-network", clicks: ["wallet.switch", "open"], calls: [["switchChain"]],
    texts: ["hint.open"] },
  { name: "open", fixture: "ready-open", clicks: ["open", "confirm"],
    calls: [["submit", { kind: "action", action: "open" }], ["checkReceipt", PENDING_HASH], ["refresh"]],
    texts: ["tx.success"], absentAfter: ["open"] },
  { name: "abort", fixture: "ready-abort", clicks: ["abort", "confirm"],
    calls: [["submit", { kind: "action", action: "abort" }], ["checkReceipt", PENDING_HASH], ["refresh"]],
    texts: ["tx.success"] },
  { name: "withdraw-review", fixture: "opened", clicks: ["withdraw"], texts: ["review.receive", "review.noApproval"] },
  { name: "withdraw", fixture: "opened", clicks: ["withdraw", "confirm"],
    calls: [["submit", { kind: "action", action: "withdraw" }], ["checkReceipt", PENDING_HASH], ["refresh"]],
    texts: ["tx.success"] },
  { name: "review-back", fixture: "ready-open", clicks: ["open", "back"], calls: [], presentAfter: ["open"], noSubmit: true },
  { name: "trade", fixture: "opened", clicks: ["trade"], calls: [["redirect", `/apps/more/market/${TOKEN}`]] },
  { name: "wallet-rejected", fixture: "ready-open", extra: { submitError: "walletRejected" }, clicks: ["open", "confirm"],
    texts: ["tx.rejected"] },
  { name: "config-redirect", fixture: "config", clicks: ["config.go"], calls: [["redirect", "/apps/more/create"]] },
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
    for (const key of flow.clicks) {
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
