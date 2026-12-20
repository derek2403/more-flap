#!/usr/bin/env node
// Checks, tests and packages the MORE Launcher UI (the platform coin's presale) with Flap's official template tooling.
//
//   FLAP_TEMPLATE_DIR=<official flap-vault-component-template checkout on main, with node_modules>
//   node flap-ui/scripts/build-launcher.mjs [--keep-work]
//
// Optional: MORE_LAUNCHER_FACTORY=<0x…> and MORE_LAUNCHER_CHAIN_ID=<97|56> replace the manifest's
// placeholder factory and chain in the packaged copy (the source file keeps the placeholder).
//
// The template checkout is never modified: the script adds a detached git worktree next to it
// (`<template>-more-launcher`), links its node_modules, stages the three Launcher files under
// examples/launcher-runtime/more-launcher and runs, in that worktree:
//   1. yarn launcher:check-source   (template)
//   2. yarn lint --dir <staged>, yarn typecheck (template; together they are the template's `check` script)
//   3. launcher-e2e.mjs             (MORE; the template has no Launcher e2e command)
//   4. yarn launcher:package        (template)
// The ZIP and a JSON report go to flap-ui/dist/.
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { buildLauncherAbi, OUTPUTS } from "./gen-ui-abis.mjs";

const ABI_FILE = OUTPUTS.launcherAbi;

const here = path.dirname(fileURLToPath(import.meta.url));
const uiRoot = path.resolve(here, "..");
const source = path.join(uiRoot, "launcher", "more-launcher");
const distDir = path.join(uiRoot, "dist");
const FILES = ["Component.tsx", "i18n.json", "manifest.json"];
const STAGE = path.join("examples", "launcher-runtime", "more-launcher");
const PLACEHOLDER_FACTORY = "0x1111111111111111111111111111111111111111";

const steps = [];
const started = Date.now();

function run(name, command, args, cwd, { json = false } = {}) {
  const t0 = Date.now();
  const res = spawnSync(command, args, { cwd, encoding: "utf8", maxBuffer: 64 * 1024 * 1024, env: process.env });
  const ok = res.status === 0;
  const output = `${res.stdout ?? ""}${res.stderr ?? ""}`.trim();
  const step = { name, command: [command, ...args].join(" "), cwd, ok, exitCode: res.status, seconds: (Date.now() - t0) / 1000 };
  if (json) {
    try { step.result = JSON.parse(res.stdout); } catch { /* keep raw output below */ }
  }
  if (!ok || !step.result) step.output = output.split("\n").slice(-40).join("\n");
  steps.push(step);
  console.log(`${ok ? "PASS" : "FAIL"} ${name} (${step.seconds.toFixed(1)} s): ${step.command}`);
  if (!ok) console.log(step.output);
  return step;
}

function record(name, ok, detail) {
  steps.push({ name, ok, ...detail });
  console.log(`${ok ? "PASS" : "FAIL"} ${name}${detail?.message ? `: ${detail.message}` : ""}`);
  return ok;
}

function git(template, args) {
  const res = spawnSync("git", ["-C", template, ...args], { encoding: "utf8" });
  return { ok: res.status === 0, out: (res.stdout ?? "").trim(), err: (res.stderr ?? "").trim() };
}

function finish(extra = {}) {
  const ok = steps.every((s) => s.ok);
  const report = { ok, target: "launcher", artifactId: "more-launcher", seconds: (Date.now() - started) / 1000, ...extra, steps };
  fs.mkdirSync(distDir, { recursive: true });
  const reportPath = path.join(distDir, "more-launcher-launcher.report.json");
  fs.writeFileSync(reportPath, JSON.stringify(report, null, 2) + "\n");
  console.log(`${ok ? "OK" : "FAILED"}: ${steps.filter((s) => s.ok).length}/${steps.length} steps passed; report ${reportPath}`);
  process.exit(ok ? 0 : 1);
}

/** Every manifest read and action must exist in the compiled ABI with the shape the Launcher host requires. */
function checkManifestAgainstAbi(manifest, abi) {
  const problems = [];
  const fns = abi.filter((x) => x.type === "function");
  for (const [key, read] of Object.entries(manifest.reads ?? {})) {
    const inputs = read.account ? ["address"] : [];
    const fn = fns.find((f) => f.name === read.functionName && f.inputs.length === inputs.length
      && f.inputs.every((i, n) => i.type === inputs[n]));
    if (!fn) problems.push(`read ${key}: ${read.functionName}(${inputs.join(",")}) not in the ABI`);
    else if (!["view", "pure"].includes(fn.stateMutability)) problems.push(`read ${key}: ${fn.name} is not a view`);
    else if (fn.outputs.length !== 1 || !(fn.outputs[0].type === read.returns
      || (read.returns === "uint256" && String(fn.outputs[0].internalType).startsWith("enum ")))) problems.push(`read ${key}: ${fn.name} returns ${fn.outputs.map((o) => o.type)} not ${read.returns}`);
  }
  for (const [action, mutability] of Object.entries(manifest.transactions?.actions ?? {})) {
    const fn = fns.find((f) => f.name === action && f.inputs.length === 0);
    if (!fn) problems.push(`action ${action}() not in the ABI`);
    else if (fn.stateMutability !== mutability) problems.push(`action ${action}: ABI says ${fn.stateMutability}, manifest ${mutability}`);
  }
  return problems;
}

function main(args) {
  const keepWork = args.includes("--keep-work");
  const template = path.resolve(process.env.FLAP_TEMPLATE_DIR ?? path.join(uiRoot, ".template"));
  const work = `${template.replace(/\/+$/, "")}-more-launcher`;

  // 0. Template: an official checkout with its tooling unmodified.
  const pkgPath = path.join(template, "package.json");
  const pkg = fs.existsSync(pkgPath) ? JSON.parse(fs.readFileSync(pkgPath, "utf8")) : null;
  if (!record("template", pkg?.name === "flap-vault-ui-template" && fs.existsSync(path.join(template, "node_modules")),
    { message: pkg ? `${template} (${pkg.name} ${pkg.version})` : `no template at ${template}; set FLAP_TEMPLATE_DIR` })) finish();
  const head = git(template, ["rev-parse", "HEAD"]).out;
  const branch = git(template, ["rev-parse", "--abbrev-ref", "HEAD"]).out;
  const dirty = git(template, ["status", "--porcelain", "--", "scripts", "src/sdk", "src/ui", "package.json", "yarn.lock", "tsconfig.json"]).out;
  const templateInfo = { dir: template, version: pkg.version, commit: head, branch };
  if (!record("template-unmodified", !!head && dirty === "", { message: dirty ? `modified tooling:\n${dirty}` : `${branch} @ ${head.slice(0, 7)}` })) finish({ template: templateInfo });

  // 1. ABI file is current and the manifest matches it.
  const abiText = buildLauncherAbi();
  const abiCurrent = fs.existsSync(ABI_FILE) && fs.readFileSync(ABI_FILE, "utf8") === abiText;
  record("abi-current", abiCurrent, { message: abiCurrent ? path.relative(uiRoot, ABI_FILE) : "LauncherABI.json is out of date: run forge build, then node flap-ui/scripts/gen-ui-abis.mjs" });
  const manifest = JSON.parse(fs.readFileSync(path.join(source, "manifest.json"), "utf8"));
  const problems = checkManifestAgainstAbi(manifest, JSON.parse(abiText).abi);
  record("manifest-matches-abi", problems.length === 0, { message: problems.join("; ") || `${Object.keys(manifest.reads).length} reads, ${Object.keys(manifest.transactions.actions).length} actions` });

  // 2. Clean worktree of the same commit, sharing node_modules.
  if (fs.existsSync(work)) {
    git(template, ["worktree", "remove", "--force", work]);
    fs.rmSync(work, { recursive: true, force: true });
    git(template, ["worktree", "prune"]);
  }
  const added = git(template, ["worktree", "add", "--detach", work, "HEAD"]);
  if (!record("worktree", added.ok, { message: added.ok ? work : added.err })) finish({ template: templateInfo });
  fs.symlinkSync(path.join(template, "node_modules"), path.join(work, "node_modules"), "dir");
  if (fs.existsSync(path.join(template, "next-env.d.ts"))) fs.copyFileSync(path.join(template, "next-env.d.ts"), path.join(work, "next-env.d.ts"));

  // 3. Stage the three files (with an optional factory and chain for this build).
  const staged = path.join(work, STAGE);
  fs.mkdirSync(staged, { recursive: true });
  for (const file of FILES) fs.copyFileSync(path.join(source, file), path.join(staged, file));
  const factory = process.env.MORE_LAUNCHER_FACTORY;
  const chain = process.env.MORE_LAUNCHER_CHAIN_ID;
  if (factory || chain) {
    if (factory && !/^0x(?!0{40}$)[0-9a-fA-F]{40}$/.test(factory)) { record("factory", false, { message: `bad MORE_LAUNCHER_FACTORY ${factory}` }); finish(); }
    if (chain && !["56", "97"].includes(chain)) { record("chain", false, { message: `bad MORE_LAUNCHER_CHAIN_ID ${chain}` }); finish(); }
    const staging = { ...manifest, ...(factory ? { factoryAddress: factory.toLowerCase() } : {}), ...(chain ? { chainId: Number(chain) } : {}) };
    fs.writeFileSync(path.join(staged, "manifest.json"), JSON.stringify(staging, null, 2) + "\n");
  }
  const stagedManifest = JSON.parse(fs.readFileSync(path.join(staged, "manifest.json"), "utf8"));
  const placeholder = stagedManifest.factoryAddress.toLowerCase() === PLACEHOLDER_FACTORY;
  const sizes = Object.fromEntries(FILES.map((f) => [f, fs.statSync(path.join(staged, f)).size]));
  const sourceInfo = { sizes, totalBytes: Object.values(sizes).reduce((a, b) => a + b, 0),
    i18nKeys: Object.keys(JSON.parse(fs.readFileSync(path.join(staged, "i18n.json"), "utf8")).en).length,
    chainId: stagedManifest.chainId, factoryAddress: stagedManifest.factoryAddress, placeholderFactory: placeholder };

  // 4. Template checks, MORE e2e, template package.
  run("launcher:check-source", "yarn", ["--silent", "launcher:check-source", STAGE], work, { json: true });
  // `next lint` skips examples/ by default, so point it at the staged folder.
  run("lint", "yarn", ["--silent", "lint", "--dir", STAGE], work);
  run("typecheck", "yarn", ["--silent", "typecheck"], work);
  const e2eOut = path.join(distDir, "e2e", "more-launcher");
  const e2e = run("e2e", process.execPath, [path.join(here, "launcher-e2e.mjs"), "--work", work, "--source", staged, "--out", e2eOut], work);
  const e2eReport = path.join(e2eOut, "qa-report.json");
  if (fs.existsSync(e2eReport)) {
    const r = JSON.parse(fs.readFileSync(e2eReport, "utf8"));
    e2e.result = { total: r.total, passed: r.passed, failed: r.failed, seconds: r.seconds, report: e2eReport };
  }
  const zipName = `${stagedManifest.artifactId}-launcher.zip`;
  const workZip = path.join(work, "dist", zipName);
  fs.rmSync(workZip, { force: true });
  const pack = run("launcher:package", "yarn", ["--silent", "launcher:package", STAGE, path.join("dist", zipName)], work, { json: true });

  // 5. The ZIP holds exactly the three staged files, byte for byte.
  let packageInfo;
  if (pack.ok && fs.existsSync(workZip)) {
    const names = spawnSync("unzip", ["-Z1", workZip], { encoding: "utf8" }).stdout.trim().split("\n").sort();
    const same = FILES.every((f) => spawnSync("unzip", ["-p", workZip, f], { maxBuffer: 1 << 24 }).stdout
      .equals(fs.readFileSync(path.join(staged, f))));
    const ok = JSON.stringify(names) === JSON.stringify([...FILES].sort()) && same;
    fs.mkdirSync(distDir, { recursive: true });
    const finalZip = path.join(distDir, zipName);
    fs.rmSync(finalZip, { force: true });
    fs.copyFileSync(workZip, finalZip);
    packageInfo = { zip: finalZip, bytes: fs.statSync(finalZip).size, entries: names };
    record("package-contents", ok, { message: `${names.join(", ")}${same ? "" : " (content differs)"}` });
  }
  if (placeholder) console.log(`NOTE: manifest factory is the placeholder ${PLACEHOLDER_FACTORY}; set MORE_LAUNCHER_FACTORY for a real handoff.`);

  if (!keepWork) {
    git(template, ["worktree", "remove", "--force", work]);
    git(template, ["worktree", "prune"]);
  }
  finish({ template: templateInfo, source: sourceInfo, package: packageInfo, workTree: keepWork ? work : null });
}

main(process.argv.slice(2));
