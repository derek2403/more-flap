#!/usr/bin/env node
// Builds the MORE Vault UI package with Flap's own template commands.
//
// The Vault UI source lives in flap-ui/vault/more-market (the four files Flap accepts). Flap only accepts
// packages made by an unmodified official checkout of flap-sh/flap-vault-component-template (main), so this
// script keeps a separate checkout outside the source tree, resets it to origin/main, copies the four files
// in, and runs the template's commands there:
//
//   gen-ui-abis.mjs --check              (VaultABI.ts equals the compiled MarketVault ABI)
//   yarn vault:register more-market      (local preview route, the template's own tool)
//   yarn vault:check more-market
//   yarn typecheck
//   yarn vault:e2e more-market --chain .. --factory .. --token .. [--vault ..]
//   state-e2e.mjs --target vault          (data states and flows against a mock host; see that script)
//   yarn vault:package more-market
//   yarn vault:verify-package dist/more-market.zip
//
// The package and its QA report are copied to flap-ui/dist/. Nothing is sent to any chain.
//
// Usage:
//   node flap-ui/scripts/build-vault.mjs [--work DIR] [--cache DIR] [--factory 0x..] [--token 0x..] [--bstock 0x..] [--vault 0x..]
//
//   --work     template checkout used for the build (default: flap-ui/.template/vault, git-ignored);
//              env FLAP_VAULT_WORK_DIR
//   --cache    an existing template checkout whose node_modules may be cloned when the lockfiles match
//              (saves a full install); env FLAP_TEMPLATE_CACHE_DIR
//   --factory  MarketVaultFactory on chain 97 (default: the placeholder in manifest.json)
//   --token    a deployed market token ending in 7777 on chain 97, used as the package's test token
//   --bstock   the whitelisted bStock (mNVDAB) on chain 97
//   --vault    a deployed MarketVault for the e2e run (optional)
//
// Until the MORE contracts are deployed, the defaults are placeholders: Flap's public testnet demo vault
// factory and test token, and a stand-in bStock address. A package built with any default is a preview
// build and must not be submitted; the script says so in its summary and in dist/more-market.build.json.

import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const TARGET = "more-market";
const OFFICIAL_REMOTE = "https://github.com/flap-sh/flap-vault-component-template.git";
const CHAIN_ID = "97";
const PLACEHOLDERS = {
  factory: "0xb89113e16c78989b7bccf5d0e13e99bf2c58dc32",
  token: "0xf8ac72e7adefbce6ff22d9a9238512933e247777",
  bstock: "0x000000000000000000000000000000000000b570",
};

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const uiRoot = path.resolve(scriptDir, "..");
const sourceDir = path.join(uiRoot, "vault", TARGET);
const distDir = path.join(uiRoot, "dist");
const SOURCE_FILES = ["Component.tsx", "VaultABI.ts", "i18n.json", "manifest.json"];

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i += 1) {
    const item = argv[i];
    if (!item.startsWith("--")) continue;
    const next = argv[i + 1];
    out[item.slice(2)] = next && !next.startsWith("--") ? argv[++i] : "1";
  }
  return out;
}

function fail(message) {
  console.error(`build-vault: ${message}`);
  process.exit(1);
}

function isAddress(value) {
  return typeof value === "string" && /^0x[0-9a-fA-F]{40}$/.test(value) && !/^0x0{40}$/i.test(value);
}

const args = parseArgs(process.argv.slice(2));
const workDir = path.resolve(args.work || process.env.FLAP_VAULT_WORK_DIR || path.join(uiRoot, ".template", "vault"));
const cacheDir = args.cache || process.env.FLAP_TEMPLATE_CACHE_DIR ? path.resolve(args.cache || process.env.FLAP_TEMPLATE_CACHE_DIR) : null;
const addresses = {
  factory: (args.factory || PLACEHOLDERS.factory).toLowerCase(),
  token: (args.token || PLACEHOLDERS.token).toLowerCase(),
  bstock: (args.bstock || PLACEHOLDERS.bstock).toLowerCase(),
  vault: args.vault ? args.vault.toLowerCase() : null,
};
for (const [key, value] of Object.entries(addresses)) {
  if (value !== null && !isAddress(value)) fail(`--${key} must be a non-zero 20-byte address, got ${value}`);
}
if (!/7777$|8888$/.test(addresses.token)) fail("--token must end in 7777 or 8888 (Flap's package proof rule)");
const placeholdersUsed = Object.keys(PLACEHOLDERS).filter((key) => addresses[key] === PLACEHOLDERS[key]);

for (const file of SOURCE_FILES) {
  if (!fs.existsSync(path.join(sourceDir, file))) fail(`missing source file ${path.join(sourceDir, file)}`);
}
// VaultABI.ts must equal what gen-ui-abis.mjs generates from the compiled contracts (contracts/out).
if (spawnSync(process.execPath, [path.join(scriptDir, "gen-ui-abis.mjs"), "--check"], { stdio: "inherit" }).status !== 0) {
  fail("generated ABIs are out of date: run forge build in contracts/, then node flap-ui/scripts/gen-ui-abis.mjs");
}
// The work checkout is reset and cleaned; refuse anything that could be this repository's own tree.
const repoRoot = path.resolve(uiRoot, "..");
if (workDir === repoRoot || workDir === uiRoot || (workDir.startsWith(repoRoot + path.sep) && !workDir.startsWith(path.join(uiRoot, ".template") + path.sep))) {
  fail(`--work must be outside the repository or under flap-ui/.template/, got ${workDir}`);
}

function run(cmd, cmdArgs, options = {}) {
  console.log(`\n$ ${[cmd, ...cmdArgs].join(" ")}${options.cwd ? `   (in ${options.cwd})` : ""}`);
  const result = spawnSync(cmd, cmdArgs, { stdio: options.capture ? ["ignore", "pipe", "pipe"] : "inherit", encoding: "utf8", ...options });
  if (options.capture) {
    if (result.stdout) process.stdout.write(result.stdout);
    if (result.stderr) process.stderr.write(result.stderr);
  }
  return result;
}

function git(cwd, gitArgs) {
  return execFileSync("git", gitArgs, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
}

// 1. Official checkout at origin/main, clean.
if (!fs.existsSync(path.join(workDir, ".git"))) {
  fs.mkdirSync(path.dirname(workDir), { recursive: true });
  const clone = run("git", ["clone", "--quiet", OFFICIAL_REMOTE, workDir]);
  if (clone.status !== 0) fail("git clone of the official template failed");
} else {
  const remote = git(workDir, ["remote", "get-url", "origin"]).replace(/\.git$/, "");
  if (remote !== OFFICIAL_REMOTE.replace(/\.git$/, "")) fail(`${workDir} is not a checkout of ${OFFICIAL_REMOTE} (origin is ${remote})`);
  if (run("git", ["fetch", "--quiet", "origin", "main"], { cwd: workDir }).status !== 0) fail("git fetch failed");
  if (run("git", ["checkout", "--quiet", "main"], { cwd: workDir }).status !== 0) fail("git checkout main failed");
  if (run("git", ["reset", "--quiet", "--hard", "origin/main"], { cwd: workDir }).status !== 0) fail("git reset failed");
  if (run("git", ["clean", "-fdxq", "-e", "node_modules"], { cwd: workDir }).status !== 0) fail("git clean failed");
}
const templateCommit = git(workDir, ["rev-parse", "HEAD"]);
const templateVersion = JSON.parse(fs.readFileSync(path.join(workDir, "package.json"), "utf8")).version;
console.log(`\ntemplate: ${OFFICIAL_REMOTE} main @ ${templateCommit} (version ${templateVersion})`);

// 2. Dependencies: clone node_modules from a cache checkout with the same lockfile, then a frozen install.
const workModules = path.join(workDir, "node_modules");
if (!fs.existsSync(workModules) && cacheDir && fs.existsSync(path.join(cacheDir, "node_modules"))) {
  const sameLock = fs.readFileSync(path.join(cacheDir, "yarn.lock"), "utf8") === fs.readFileSync(path.join(workDir, "yarn.lock"), "utf8");
  if (sameLock) {
    const copy = run("cp", ["-Rc", path.join(cacheDir, "node_modules"), workModules]);
    if (copy.status !== 0) run("cp", ["-R", path.join(cacheDir, "node_modules"), workModules]);
  }
}
if (run("yarn", ["install", "--frozen-lockfile", "--prefer-offline"], { cwd: workDir }).status !== 0) fail("yarn install failed");

// 3. Copy the four source files in and apply the deployment addresses.
const targetDir = path.join(workDir, "src", "vaults", TARGET);
fs.rmSync(targetDir, { recursive: true, force: true });
fs.mkdirSync(targetDir, { recursive: true });
for (const file of SOURCE_FILES) {
  let text = fs.readFileSync(path.join(sourceDir, file), "utf8");
  if (file === "manifest.json" || file === "Component.tsx") {
    for (const key of ["factory", "token", "bstock"]) {
      text = text.split(PLACEHOLDERS[key]).join(addresses[key]);
    }
  }
  fs.writeFileSync(path.join(targetDir, file), text);
}

// 4. The template's own commands.
const steps = [
  ["register", ["--silent", "vault:register", TARGET]],
  ["check", ["vault:check", TARGET]],
  ["typecheck", ["typecheck"]],
  ["e2e", ["vault:e2e", TARGET, "--chain", CHAIN_ID, "--factory", addresses.factory, "--token", addresses.token, ...(addresses.vault ? ["--vault", addresses.vault] : [])]],
  // The template e2e reads the live chain (MORE is not deployed yet); this renders the data states and flows.
  ["states", [path.join(scriptDir, "state-e2e.mjs"), "--target", "vault", "--work", workDir, "--source", targetDir,
    "--out", path.join(distDir, "e2e", `${TARGET}-states`)], process.execPath],
  ["package", ["vault:package", TARGET]],
  ["verify", ["vault:verify-package", path.join("dist", `${TARGET}.zip`)]],
];
const results = [];
for (const [name, stepArgs, cmd = "yarn"] of steps) {
  const started = Date.now();
  const result = run(cmd, stepArgs, { cwd: workDir });
  const label = cmd === "yarn" ? `yarn ${stepArgs.join(" ")}` : `node ${path.relative(uiRoot, stepArgs[0])} --target vault`;
  results.push({ step: name, command: label, exitCode: result.status, seconds: Math.round((Date.now() - started) / 1000) });
  if (result.status !== 0) break;
}

// 5. Copy the outputs back.
fs.mkdirSync(distDir, { recursive: true });
const zip = path.join(workDir, "dist", `${TARGET}.zip`);
const qa = path.join(workDir, "dist", "e2e", TARGET, "qa-report.json");
const outputs = [];
const allPassed = results.length === steps.length && results.every((r) => r.exitCode === 0);
if (allPassed && fs.existsSync(zip)) {
  fs.copyFileSync(zip, path.join(distDir, `${TARGET}.zip`));
  outputs.push(path.join(distDir, `${TARGET}.zip`));
}
if (fs.existsSync(qa)) {
  fs.copyFileSync(qa, path.join(distDir, `${TARGET}.qa-report.json`));
  outputs.push(path.join(distDir, `${TARGET}.qa-report.json`));
}
const summary = {
  target: TARGET,
  builtAt: new Date().toISOString(),
  template: { remote: OFFICIAL_REMOTE, commit: templateCommit, version: templateVersion },
  chainId: Number(CHAIN_ID),
  addresses,
  previewBuild: placeholdersUsed.length > 0,
  placeholdersUsed,
  steps: results,
  passed: allPassed,
  outputs,
};
fs.writeFileSync(path.join(distDir, `${TARGET}.build.json`), `${JSON.stringify(summary, null, 2)}\n`);

console.log("\nbuild-vault summary");
for (const r of results) console.log(`  ${r.exitCode === 0 ? "PASS" : "FAIL"}  ${r.step.padEnd(9)} ${r.seconds}s  ${r.command}`);
for (const [name] of steps.slice(results.length)) console.log(`  SKIP  ${name}`);
for (const file of outputs) console.log(`  wrote ${file}`);
if (placeholdersUsed.length) {
  console.log(`  PREVIEW BUILD: placeholder ${placeholdersUsed.join(", ")} address(es) in use; do not submit this package.`);
}
process.exit(allPassed ? 0 : 1);
