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

for (const w of warnings) console.log(`WARN  ${w}`);
for (const e of errors) console.log(`ERROR ${e}`);
console.log(`check-miniapp-abi: ${manifestSigs.size} manifest signatures, ${abiSigs.size} VaultABI signatures, ` +
  `${constants.length} address constants, ${used.size} i18n keys used; ${errors.length} errors, ${warnings.length} warnings`);
process.exit(errors.length ? 1 : 0);
