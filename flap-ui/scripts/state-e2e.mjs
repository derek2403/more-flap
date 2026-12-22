#!/usr/bin/env node
// Data-state browser e2e for the MORE Mini App and Vault UI.
//
// Flap's `app:e2e` / `vault:e2e` render the preview against the live chain only, and the MORE contracts are
// not deployed yet, so those runs show the read-failed screen only. This harness renders the real
// Component.tsx inside the template's own runtime contexts (src/sdk/runtimeStore.tsx) and UI components
// (src/ui), with the template's Tailwind config and Playwright Chromium, and a mock SDK whose reads come
// from fixtures (state-e2e/<target>-fixtures.mjs): loading, empty, populated, stale or missing price,
// paused mints, the trade forms, review dialogs and the write flows. It checks every state on PC, iPad and
// H5 (zh) and H5 (en), runs the flows, applies the template's own layout rules
// (scripts/vault-e2e-layout.mjs) and fails on any console error. Nothing is written inside the template.
//
// Usage: node flap-ui/scripts/state-e2e.mjs --target miniapp|vault --work <template checkout with node_modules>
//          [--source <dir with Component.tsx, VaultABI.ts, i18n.json, manifest.json>] [--out <dir>] [--only <name>[,<name>...]]
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const uiRoot = path.resolve(here, "..");
const VIEWPORTS = [
  { name: "pc", width: 1440, height: 900 },
  { name: "ipad", width: 834, height: 1194 },
  { name: "h5", width: 390, height: 844 },
];
const TARGETS = {
  miniapp: { source: path.join(uiRoot, "miniapp", "more"), fixtures: "miniapp-fixtures.mjs", entry: "entry-miniapp.jsx", skipRiskStatus: true },
  vault: { source: path.join(uiRoot, "vault", "more-market"), fixtures: "vault-fixtures.mjs", entry: "entry-vault.jsx", skipRiskStatus: false },
};

function arg(args, name) {
  const at = args.indexOf(name);
  return at >= 0 ? args[at + 1] : undefined;
}

function fail(message) {
  console.error(`state-e2e: ${message}`);
  process.exit(2);
}

/** Tailwind CSS for the component and the template UI, built with the template's config and CLI. */
function buildCss(work, source, tmp) {
  const out = path.join(tmp, "styles.css");
  const content = [path.join(source, "Component.tsx"), path.join(work, "src", "ui", "**", "*.tsx")].join(",");
  const cli = path.join(work, "node_modules", ".bin", "tailwindcss");
  const result = spawnSync(cli, ["-c", "tailwind.config.ts", "-i", "app/globals.css", "--content", content, "-o", out, "--minify"],
    { cwd: work, encoding: "utf8" });
  if (result.status !== 0 || !fs.existsSync(out)) fail(`tailwindcss failed: ${result.stderr || result.stdout}`);
  return fs.readFileSync(out, "utf8");
}

/** Bundles the entry with the template's esbuild; "@/src/sdk" and "@/src/ui" map to the template's own modules. */
async function bundle(work, source, target) {
  const require = createRequire(path.join(work, "package.json"));
  const esbuild = require("esbuild");
  const sdk = (file) => JSON.stringify(path.join(work, "src", "sdk", file));
  const ui = (file) => JSON.stringify(path.join(work, "src", "ui", `${file}.tsx`));
  const shims = {
    sdk: [
      `export { useFlapSdk, useVaultContext, useFlapI18n, useFlapNotify } from ${sdk("runtimeStore.tsx")};`,
      `export { useMiniAppRouter } from ${sdk("miniAppRoutingRuntime.tsx")};`,
      `export * from ${sdk("txError.ts")};`,
      `export * from ${sdk("erc20.ts")};`,
      `export * from ${sdk("format.ts")};`,
      `export { isActionAvailableForPhase, readTaxVaultHostContext } from ${sdk("taxInfo.ts")};`,
    ].join("\n"),
    ui: ["Alert", "Button", "Card", "CopyButton", "Countdown", "ExternalLink", "Input", "IpfsImage", "IpfsText", "StatusBadge", "TxButton"]
      .map((name) => `export * from ${ui(name)};`).join("\n"),
  };
  const mapped = {
    component: path.join(source, "Component.tsx"),
    i18n: path.join(source, "i18n.json"),
    manifest: path.join(source, "manifest.json"),
    abi: path.join(source, "VaultABI.ts"),
    fixtures: path.join(here, "state-e2e", TARGETS[target].fixtures),
    "runtime-store": path.join(work, "src", "sdk", "runtimeStore.tsx"),
  };
  const plugin = {
    name: "more-state-e2e",
    setup(build) {
      build.onResolve({ filter: /^more:/ }, (a) => {
        const file = mapped[a.path.slice(5)];
        return file ? { path: file } : { errors: [{ text: `unknown ${a.path}` }] };
      });
      build.onResolve({ filter: /^@\/src\/(sdk|ui)$/ }, (a) => ({ path: a.path.slice(6), namespace: "more-shim" }));
      build.onLoad({ filter: /.*/, namespace: "more-shim" }, (a) => ({ contents: shims[a.path], loader: "ts", resolveDir: work }));
      build.onResolve({ filter: /^@\// }, (a) => build.resolve(`./${a.path.slice(2)}`, { kind: a.kind, resolveDir: work }));
      // Every bare package comes from the template's node_modules, so there is one React.
      build.onResolve({ filter: /^[^./@][^:]*$|^@[^/]+\/[^:]+$/ }, (a) => {
        if (a.pluginData === "work" || a.importer.startsWith(work + path.sep)) return undefined;
        return build.resolve(a.path, { kind: a.kind, resolveDir: work, pluginData: "work" });
      });
    },
  };
  const result = await esbuild.build({
    entryPoints: [path.join(here, "state-e2e", TARGETS[target].entry)], bundle: true, write: false, format: "iife", platform: "browser",
    jsx: "automatic", target: "es2022", define: { "process.env.NODE_ENV": '"production"' }, logLevel: "silent",
    plugins: [plugin], nodePaths: [path.join(work, "node_modules")], loader: { ".json": "json" },
  });
  return result.outputFiles[0].text;
}

function page(css, script, spec) {
  const data = JSON.stringify(spec).replace(/</g, "\\u003c");
  return `<!doctype html><html class="dark"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">`
    + `<style>${css.replace(/<\/style/gi, "<\\/style")}</style></head><body style="margin:0">`
    + `<div id="root" data-vault-e2e-scope="vault-preview" style="width:100%;min-height:100vh;box-sizing:border-box"></div>`
    + `<script>globalThis.__MORE_CASE__=${data};</script><script>${script.replace(/<\/script/gi, "<\\/script")}</script></body></html>`;
}

/** A message as a pattern: literal text with each {param} matching anything. */
function pattern(text, anchored) {
  const body = text.split(/\{[a-zA-Z0-9_]+\}/).map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("[\\s\\S]*?");
  return new RegExp(anchored ? `^\\s*${body}\\s*$` : body);
}

const keyOf = (item) => (Array.isArray(item) ? item : [item, undefined]);

function buttons(p, messages, item) {
  const [key, n] = keyOf(item);
  const name = pattern(messages[key] ?? key, true);
  const all = p.getByRole("button", { name }).or(p.getByRole("tab", { name }));
  return { key, n, all, one: n === undefined ? all.first() : n < 0 ? all.last() : all.nth(n) };
}

async function visibleCount(locator) {
  return locator.evaluateAll((els) => els.filter((e) => e.checkVisibility()).length);
}

/** Checks one expectation block; returns failure strings. */
async function checkExpect(p, expect = {}, messages) {
  const failures = [];
  for (const key of expect.texts ?? []) {
    if (await visibleCount(p.getByText(pattern(messages[key] ?? key, false))) < 1) failures.push(`text "${key}" missing`);
  }
  for (const key of expect.absentTexts ?? []) {
    if (await visibleCount(p.getByText(pattern(messages[key] ?? key, false))) > 0) failures.push(`text "${key}" should be absent`);
  }
  for (const item of expect.enabled ?? []) {
    const b = buttons(p, messages, item);
    if (await b.all.count() === 0) failures.push(`button "${b.key}" missing`);
    else if (!(await b.one.isEnabled())) failures.push(`button "${b.key}" should be enabled`);
  }
  for (const item of expect.disabled ?? []) {
    const b = buttons(p, messages, item);
    if (await b.all.count() === 0) failures.push(`button "${b.key}" missing`);
    else if (await b.one.isEnabled()) failures.push(`button "${b.key}" should be disabled`);
  }
  for (const item of expect.absent ?? []) {
    const b = buttons(p, messages, item);
    if (await b.all.count() > 0) failures.push(`button "${b.key}" should be absent`);
  }
  for (const text of expect.raw?.present ?? []) {
    if (await visibleCount(p.getByText(text, { exact: false })) < 1) failures.push(`raw text "${text}" missing`);
  }
  for (const text of expect.raw?.absent ?? []) {
    if (await visibleCount(p.getByText(text, { exact: false })) > 0) failures.push(`raw text "${text}" should not be shown`);
  }
  for (const selector of expect.selectors ?? []) {
    if (await p.locator(selector).count() < 1) failures.push(`selector ${selector} missing`);
  }
  return failures;
}

/** A 1x1 PNG served for every IPFS image request; a CID containing "broken" answers 404 instead (no real network). */
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=", "base64");
async function mockIpfsImages(p) {
  await p.route(/\/ipfs\//, (route) => (route.request().url().includes("broken")
    ? route.fulfill({ status: 404, contentType: "text/plain", body: "" })
    : route.fulfill({ status: 200, contentType: "image/png", body: PNG })));
}
/** The browser logs a failed image load as a console error; a broken IPFS image is an expected, tested state. */
const expectedConsoleError = (msg) => /\/ipfs\//.test(msg.location()?.url ?? "") && /Failed to load resource/.test(msg.text());

async function settle(p) {
  await p.waitForFunction(() => (document.getElementById("root")?.innerText ?? "").trim().length > 20, undefined, { timeout: 8_000 });
  await p.waitForTimeout(500);
}

async function runOne(browser, ctx, item) {
  const { css, script, layoutCheckScript, skipRiskStatus, i18n, out, bstock } = ctx;
  const { fixture, viewport, locale, kind } = item;
  const messages = i18n[locale];
  const p = await browser.newPage({ viewport: { width: viewport.width, height: viewport.height } });
  const errors = [];
  p.on("pageerror", (e) => errors.push(`pageerror: ${String(e).split("\n")[0]}`));
  p.on("console", (msg) => { if (msg.type() === "error" && !expectedConsoleError(msg)) errors.push(`console: ${msg.text().slice(0, 300)}`); });
  const failures = [];
  try {
    await mockIpfsImages(p);
    await p.setContent(page(css, script, { name: fixture.name, locale, bstock }), { waitUntil: "load" });
    await settle(p);
    // Flows always have steps; a state may have some too (open a preset, move a slider, wait for later pages).
    for (const step of fixture.steps ?? []) {
      if (step.click) await buttons(p, messages, step.click).one.click({ timeout: 3_000 });
      else if (step.fill) await p.locator(step.fill[0]).nth(step.fill[1]).fill(step.fill[2], { timeout: 3_000 });
      else if (step.check !== undefined) await p.locator('input[type="checkbox"]').nth(step.check).check({ timeout: 3_000 });
      else if (step.file) {
        const [selector, n, { name, mimeType, size }] = step.file;
        await p.locator(selector).nth(n).setInputFiles({ name, mimeType, buffer: Buffer.alloc(size, 1) }, { timeout: 3_000 });
      }
      else if (step.wait) await p.waitForTimeout(step.wait);
      else if (step.act) await p.evaluate((name) => globalThis.__MORE_ACT__?.(name), step.act);
    }
    if (fixture.steps?.length) await p.waitForTimeout(150);
    failures.push(...await checkExpect(p, fixture.expect, messages));
    const calls = await p.evaluate(() => globalThis.__MORE_CALLS__ ?? []);
    for (const [name, fn, args] of fixture.calls ?? []) {
      // An object argument (a struct) must equal the recorded one exactly (bigints as strings, same key order).
      const same = (a, b) => (a !== null && typeof a === "object" ? JSON.stringify(a) === JSON.stringify(b) : String(b).toLowerCase() === String(a).toLowerCase());
      const hit = calls.find((c) => c.name === name && (fn === undefined || c.fn === fn)
        && (args === undefined || args.every((a, i) => a === null || same(a, c.args[i]))));
      if (!hit) failures.push(`missing call ${name}(${fn ?? ""}${args ? ` ${JSON.stringify(args)}` : ""}); got ${JSON.stringify(calls).slice(0, 400)}`);
    }
    for (const name of fixture.noCalls ?? []) if (calls.some((c) => c.name === name)) failures.push(`unexpected call ${name}`);
    const layout = await p.evaluate(layoutCheckScript, skipRiskStatus);
    failures.push(...layout.issues.map((i) => `${i.ruleId}: ${i.message}${i.text ? ` (${String(i.text).slice(0, 60)})` : ""}`));
    await p.screenshot({ path: path.join(out, `${kind === "flow" ? "flow-" : ""}${fixture.name}-${locale}-${viewport.name}.png`), fullPage: true });
  } catch (e) {
    failures.push(String(e).split("\n")[0]);
  }
  failures.push(...errors);
  await p.close();
  return { kind, name: fixture.name, locale, viewport: viewport.name, ok: failures.length === 0, failures };
}

async function main(args) {
  const target = arg(args, "--target");
  if (!TARGETS[target] || !arg(args, "--work")) {
    fail("usage: state-e2e.mjs --target miniapp|vault --work <template checkout> [--source <dir>] [--out <dir>] [--only <name>]");
  }
  const work = path.resolve(arg(args, "--work"));
  const source = path.resolve(arg(args, "--source") ?? TARGETS[target].source);
  const out = path.resolve(arg(args, "--out") ?? path.join(uiRoot, "dist", "e2e", `${target}-states`));
  // --only takes one name or a comma-separated list.
  const only = arg(args, "--only") ? new Set(arg(args, "--only").split(",")) : undefined;
  for (const f of ["Component.tsx", "VaultABI.ts", "i18n.json", "manifest.json"]) {
    if (!fs.existsSync(path.join(source, f))) fail(`missing ${path.join(source, f)}`);
  }
  if (!fs.existsSync(path.join(work, "node_modules", "esbuild"))) fail(`${work} has no installed node_modules`);
  fs.rmSync(out, { recursive: true, force: true });
  fs.mkdirSync(out, { recursive: true });
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "more-state-e2e-"));
  const started = Date.now();
  const component = fs.readFileSync(path.join(source, "Component.tsx"), "utf8");
  const bstock = /const BSTOCK_TESTNET = "(0x[0-9a-fA-F]{40})"/.exec(component)?.[1];
  const ctx = {
    css: buildCss(work, source, tmp), script: await bundle(work, source, target), out, bstock,
    i18n: JSON.parse(fs.readFileSync(path.join(source, "i18n.json"), "utf8")), skipRiskStatus: TARGETS[target].skipRiskStatus,
    layoutCheckScript: (await import(pathToFileURL(path.join(work, "scripts", "vault-e2e-layout.mjs")).href)).layoutCheckScript,
  };
  fs.rmSync(tmp, { recursive: true, force: true });
  const { FIXTURES, FLOWS } = await import(pathToFileURL(path.join(here, "state-e2e", TARGETS[target].fixtures)).href);
  const runs = [];
  for (const fixture of FIXTURES) {
    if (only && !only.has(fixture.name)) continue;
    for (const viewport of VIEWPORTS) runs.push({ kind: "state", fixture, viewport, locale: "zh" });
    runs.push({ kind: "state", fixture, viewport: VIEWPORTS[2], locale: "en" });
  }
  for (const fixture of FLOWS) if (!only || only.has(fixture.name)) runs.push({ kind: "flow", fixture, viewport: VIEWPORTS[2], locale: "zh" });
  const { chromium } = createRequire(path.join(work, "package.json"))("playwright");
  const browser = await chromium.launch({ channel: process.env.MORE_CHROMIUM_CHANNEL || undefined });
  const checks = [];
  try {
    for (let i = 0; i < runs.length; i += 4) checks.push(...await Promise.all(runs.slice(i, i + 4).map((r) => runOne(browser, ctx, r))));
  } finally {
    await browser.close();
  }
  const failed = checks.filter((c) => !c.ok);
  const report = { ok: failed.length === 0, target, total: checks.length, passed: checks.length - failed.length, failed: failed.length,
    seconds: Math.round((Date.now() - started) / 100) / 10, states: FIXTURES.length, flows: FLOWS.length, checks };
  fs.writeFileSync(path.join(out, "qa-report.json"), `${JSON.stringify(report, null, 2)}\n`);
  for (const c of failed) console.error(`FAIL ${c.kind} ${c.name} ${c.locale} ${c.viewport}: ${c.failures.join("; ")}`);
  console.log(JSON.stringify({ ok: report.ok, target, total: report.total, passed: report.passed, failed: report.failed,
    seconds: report.seconds, report: path.join(out, "qa-report.json") }));
  process.exit(report.ok ? 0 : 1);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main(process.argv.slice(2));
}
