#!/usr/bin/env node
// Consistency check for the MORE Mini App source, run before the Flap template's own checks.
//
// 1. Every signature in manifest.json walletContracts (allow, read, resolvers) is also in VaultABI.ts,
//    and every function signature in VaultABI.ts is declared in the manifest. Standard ERC-20 calls go
//    through the SDK's erc20Abi and are exempt.
// 1b. Every allow/read function declared in the manifest is named by Component.tsx (no unused permission).
// 2. Every fixed address constant in Component.tsx is declared in the manifest, and every fixed
//    walletContracts root is used by Component.tsx.
// 3. i18n.json has the same keys in every locale, and every key the component names exists.
// 4. Warns when MORE contract addresses are still the build placeholders (0x…0a000N).
// 5. Every custom error in VaultABI.ts errorsAbi has a message in Component.tsx ERROR_KEYS (whose keys exist in i18n.json),
//    or is listed in UNREACHABLE below with the reason no Mini App write can raise it. A new contract error fails this
//    check until someone decides which of the two it is.
//
// Usage: node flap-ui/scripts/check-miniapp-abi.mjs [app-folder]   (default flap-ui/miniapp/more)
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const dir = path.resolve(process.argv[2] ?? path.join(here, "..", "miniapp", "more"));
const read = (name) => fs.readFileSync(path.join(dir, name), "utf8");
const manifest = JSON.parse(read("manifest.json"));
const abiSource = read("VaultABI.ts");
const component = read("Component.tsx");
const i18n = JSON.parse(read("i18n.json"));

const errors = [];
const warnings = [];
const norm = (s) => s.replace(/\s+/g, " ").trim();
const lower = (a) => a.toLowerCase();

// ---- 1. signatures ---------------------------------------------------------------------------
const ERC20_EXEMPT = new Set([
  "function approve(address spender, uint256 amount) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
]);
const manifestSigs = new Set();
for (const root of manifest.walletContracts ?? []) {
  for (const s of [...(root.allow ?? []), ...(root.read ?? [])]) manifestSigs.add(norm(s));
  for (const r of root.resolvedContracts ?? []) {
    manifestSigs.add(norm(r.resolver));
    for (const s of [...(r.allow ?? []), ...(r.read ?? [])]) manifestSigs.add(norm(s));
  }
}
const abiSigs = new Set([...abiSource.matchAll(/"(function [^"]+)"/g)].map((m) => norm(m[1])));
for (const s of manifestSigs) {
  if (!abiSigs.has(s) && !ERC20_EXEMPT.has(s)) errors.push(`manifest signature not in VaultABI.ts: ${s}`);
}
for (const s of abiSigs) if (!manifestSigs.has(s)) errors.push(`VaultABI.ts signature not declared in manifest.json: ${s}`);

// ---- 1b. no unused permission: every declared allow/read function is named by Component.tsx ----------
const literals = new Set([...component.matchAll(/"([A-Za-z_][A-Za-z0-9_]*)"/g)].map((m) => m[1]));
for (const root of manifest.walletContracts ?? []) {
  const lists = [[root.id, root.allow, root.read], ...(root.resolvedContracts ?? []).map((r) => [`${root.id}/${r.id}`, r.allow, r.read])];
  for (const [where, allow = [], read = []] of lists) {
    for (const s of [...allow, ...read]) {
      const name = /^function\s+(\w+)\s*\(/.exec(s)?.[1];
      if (name && !literals.has(name)) errors.push(`${where} declares ${name}() but Component.tsx never calls it`);
    }
  }
}

// ---- 2. addresses ----------------------------------------------------------------------------
const declared = new Set();
const roots = new Set();
for (const root of manifest.walletContracts ?? []) {
  declared.add(lower(root.address));
  roots.add(lower(root.address));
  for (const a of root.erc20Approval?.allowlist ?? []) declared.add(lower(a));
  for (const a of root.approvalSpenders ?? []) declared.add(lower(a));
  for (const r of root.resolvedContracts ?? []) for (const a of r.approvalSpenders ?? []) declared.add(lower(a));
}
const constants = [...component.matchAll(/const\s+([A-Z_]+)\s*=\s*"(0x[0-9a-fA-F]{40})"/g)].map((m) => ({ name: m[1], address: lower(m[2]) }));
for (const c of constants) if (!declared.has(c.address)) errors.push(`Component.tsx ${c.name} ${c.address} is not declared in manifest.json`);
for (const r of roots) if (!constants.some((c) => c.address === r)) errors.push(`manifest root ${r} has no constant in Component.tsx`);
const placeholder = /^0x0{34}0a000[0-9a-f]$/;
const placeholders = [...declared].filter((a) => placeholder.test(a));
if (placeholders.length) warnings.push(`placeholder addresses still in use (replace after deployment): ${placeholders.join(", ")}`);

// ---- 3. i18n ---------------------------------------------------------------------------------
const locales = manifest.i18n ?? [];
const keySets = Object.fromEntries(locales.map((l) => [l, new Set(Object.keys(i18n[l] ?? {}))]));
for (const l of locales) {
  if (!i18n[l]) { errors.push(`i18n.json has no locale ${l}`); continue; }
  for (const other of locales) for (const k of keySets[other]) if (!keySets[l].has(k)) errors.push(`i18n ${l} is missing ${k}`);
  for (const [k, v] of Object.entries(i18n[l])) if (typeof v !== "string" || !v.trim()) errors.push(`i18n ${l}.${k} is empty`);
}
const used = new Set();
for (const m of component.matchAll(/\bt\(\s*"([^"]+)"/g)) used.add(m[1]);
for (const m of component.matchAll(/"([a-z]+(?:\.[A-Za-z0-9]+)+)"/g)) used.add(m[1]);
const first = locales[0];
for (const k of used) if (first && !keySets[first]?.has(k)) errors.push(`i18n key used by Component.tsx is missing: ${k}`);
const unused = first ? [...keySets[first]].filter((k) => !used.has(k)) : [];
if (unused.length) warnings.push(`i18n keys not referenced by a literal in Component.tsx: ${unused.join(", ")}`);

// ---- 5. error messages ----------------------------------------------------------------------
// Errors only governance, keeper, factory-internal or wiring calls can raise: the Mini App's writes (gateway trades, the
// market factory's createRange/fundCampaign/changeFees/applyFee/close/takeOver/settle/withdrawOwed, the settlement claim,
// revenue claim/stakeMore/unstakeMore, branding and profile writes, the coin sale and drip/cycle) never reach them.
const UNREACHABLE = {
  // CoinLauncherFactory: the app makes no write to it (deploy-time configuration).
  AlreadyLaunched: "factory deploy", BadLotPrice: "factory deploy", BadLots: "factory deploy", BadPoolBps: "factory deploy",
  BadPresaleBps: "factory deploy", BadRewardDuration: "factory deploy", BadSalt: "factory deploy", BadSetting: "factory deploy",
  BadString: "factory deploy", BadSupply: "factory deploy", BadSymbol: "factory deploy", BadTax: "factory deploy",
  BadWalletLimit: "factory deploy", BadWindow: "factory deploy", FactoryNotEnabled: "factory deploy", IndivisibleLots: "factory deploy",
  InvalidData: "factory deploy", LaunchActive: "factory deploy", NotLauncher: "factory deploy",
  // Initialisation, wiring and role checks of contracts the app only calls as a user.
  AlreadyBound: "pool wiring", AlreadyInitialized: "initialisation", AlreadySeeded: "factory seeds the pool", BadInit: "initialisation",
  InvalidInitialization: "initialisation", NotBinder: "pool wiring", NotBound: "pool wiring", NotFactory: "factory-only call",
  NotGuardian: "guardian-only call", NotHub: "Flap hub call", NotInitializing: "initialisation", NotLeverageMinter: "pool-internal",
  NotPool: "pool-only call", NotRegistry: "registry-only call", NotAuthorized: "role-only call", BadRecipient: "gateway sets the recipient",
  Reentrancy: "never in a normal call", ZeroAddress: "the app never passes a zero address", TooManyAuthorities: "governance",
  UnsupportedChain: "deploy", TokenDockNotConfigured: "Flap token dock (keeper)", UnauthorizedDistributor: "kept in the ABI, never raised",
  NotRegistryPool: "the app claims only registry pools", BadAsset: "settlement bookkeeping by the factory",
  // Governance and keeper functions the app does not expose.
  BadTimelock: "governance", GuardianVetoRemoved: "governance", OutOfBounds: "governance setter", ZeroPrice: "settleWithPrice (governance)",
  BadBudget: "founder pay", BadMark: "reserve draw", BadSwap: "rebate swap (pool-only)", InvalidDraw: "reserve draw",
  MarkTooYoung: "reserve draw", MarketsOpen: "reserve release", NotPaused: "reserve mark", StillPaused: "reserve mark",
  NothingToSweep: "sweepCoin (timelock)", BadBps: "vault setting", RescueBooked: "rescue", RescueCoin: "rescue", RescueOwed: "rescue",
  WrongToken: "vault initialisation", WrongReserveAmount: "vault initialisation", InvalidAllocation: "vault initialisation and buyback",
  BuybackCooldown: "buyback (pauser)", BuybackOutputLow: "buyback (pauser)", BuybackTooLarge: "buyback (pauser)",
  NoExtraToken: "addExtraReward (not exposed)", DexOutputLow: "rebalance (keeper)", InBand: "rebalance (keeper)",
  LeverageTooLow: "rebalance (keeper)", NoRebalanceRoute: "rebalance (keeper)",
  // CreatorDirectory: the verifier's and the reporter's calls.
  SelfVerification: "setVerified (verifier)", BadReport: "report* (reporter)", LengthMismatch: "report* (reporter)",
};
const keyBlock = /const ERROR_KEYS[^=]*=\s*\{([\s\S]*?)\n\};/.exec(component)?.[1] ?? "";
const mapped = new Map([...keyBlock.matchAll(/(\w+):\s*"([^"]+)"/g)].map((m) => [m[1], m[2]]));
if (!mapped.size) errors.push("Component.tsx ERROR_KEYS not found");
const errorsAt = abiSource.indexOf("export const errorsAbi");
const abiErrors = new Set([...abiSource.slice(errorsAt).matchAll(/"error (\w+)\(/g)].map((m) => m[1]));
for (const name of abiErrors) {
  if (!mapped.has(name) && !UNREACHABLE[name]) errors.push(`error ${name} has no message in ERROR_KEYS and is not listed as unreachable`);
  if (mapped.has(name) && UNREACHABLE[name]) errors.push(`error ${name} is both mapped and listed as unreachable`);
}
for (const [name, key] of mapped) if (first && !keySets[first]?.has(key)) errors.push(`ERROR_KEYS ${name} names a missing i18n key ${key}`);
for (const name of Object.keys(UNREACHABLE)) if (UNREACHABLE[name] && !abiErrors.has(name)) warnings.push(`UNREACHABLE lists ${name}, which errorsAbi no longer has`);

for (const w of warnings) console.log(`WARN  ${w}`);
for (const e of errors) console.log(`ERROR ${e}`);
console.log(`check-miniapp-abi: ${manifestSigs.size} manifest signatures, ${abiSigs.size} VaultABI signatures, ` +
  `${constants.length} address constants, ${used.size} i18n keys used, ${abiErrors.size} contract errors (${[...abiErrors].filter((n) => mapped.has(n)).length} ` +
  `with a message); ${errors.length} errors, ${warnings.length} warnings`);
process.exit(errors.length ? 1 : 0);
