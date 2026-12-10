// Reads compiled contract ABIs from the Foundry build output (contracts/out) and formats ABI items as
// human-readable signatures in abitype's style ("function f(uint256 a) view returns (uint256 b)",
// tuples written inline as "(uint64 buy, uint64 target) band"). No dependencies: the UI generators and
// checks use it before any Flap template checkout exists.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
export const REPO = path.resolve(here, "..", "..");
export const OUT_DIR = path.join(REPO, "contracts", "out");

/** Returns the compiled ABI of `contract` from contracts/out/<file>/<contract>.json. */
export function loadAbi(contract, file = `${contract}.sol`) {
  const artifact = path.join(OUT_DIR, file, `${contract}.json`);
  if (!fs.existsSync(artifact)) {
    throw new Error(`no build artifact ${path.relative(REPO, artifact)}: run \`forge build\` in contracts/ first`);
  }
  const json = JSON.parse(fs.readFileSync(artifact, "utf8"));
  if (!Array.isArray(json.abi)) throw new Error(`${artifact} has no abi`);
  return json.abi;
}

/** Type of one parameter, with tuple components written inline. */
export function formatType(p) {
  if (p.type.startsWith("tuple")) {
    const suffix = p.type.slice("tuple".length);
    return `(${(p.components ?? []).map(formatParam).join(", ")})${suffix}`;
  }
  return p.type;
}

/** One parameter: type, `indexed` for event inputs, then the name if it has one. */
export function formatParam(p) {
  return [formatType(p), p.indexed ? "indexed" : "", p.name ?? ""].filter(Boolean).join(" ");
}

/** One ABI item as a human-readable signature. */
export function formatItem(item) {
  const inputs = (item.inputs ?? []).map(formatParam).join(", ");
  if (item.type === "function") {
    const mut = item.stateMutability && item.stateMutability !== "nonpayable" ? ` ${item.stateMutability}` : "";
    const outs = item.outputs?.length ? ` returns (${item.outputs.map(formatParam).join(", ")})` : "";
    return `function ${item.name}(${inputs})${mut}${outs}`;
  }
  if (item.type === "event") return `event ${item.name}(${inputs})${item.anonymous ? " anonymous" : ""}`;
  if (item.type === "error") return `error ${item.name}(${inputs})`;
  return null;
}

/** Canonical selector text ("name(type,type)") used to identify an item regardless of names. */
export function canonical(item) {
  const t = (p) => (p.type.startsWith("tuple")
    ? `(${(p.components ?? []).map(t).join(",")})${p.type.slice(5)}`
    : p.type);
  return `${item.name}(${(item.inputs ?? []).map(t).join(",")})`;
}

/**
 * Picks items from an ABI by name. `name` alone must be unique among functions; "name(type,…)" picks one
 * overload by its canonical inputs. Throws when an item is missing, so a renamed or removed function
 * fails generation instead of silently dropping out of a UI.
 */
export function pick(abi, names, type = "function", label = "contract") {
  return names.map((want) => {
    const items = abi.filter((x) => x.type === type);
    const found = want.includes("(")
      ? items.filter((x) => canonical(x) === want)
      : items.filter((x) => x.name === want);
    if (found.length !== 1) {
      throw new Error(`${label}: ${type} ${want} ${found.length ? "is overloaded; give its inputs" : "is not in the compiled ABI"}`);
    }
    return found[0];
  });
}
