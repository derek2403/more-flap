// Test page for the MORE Mini App: the real component inside the template's own runtime contexts
// (MiniAppContext, MiniAppRoutingContext from src/sdk/runtimeStore.tsx) with a mock chain SDK.
// "more:*" imports are mapped by flap-ui/scripts/state-e2e.mjs.
import { createElement as h } from "react";
import { createRoot } from "react-dom/client";
import Component from "more:component";
import messages from "more:i18n";
import manifest from "more:manifest";
import { MiniAppContext, MiniAppRoutingContext } from "more:runtime-store";
import { encodeErrorResult } from "viem";
import { errorsAbi, factoryAbi, flapConfigAbi, lensAbi, portalAbi, registryAbi } from "more:abi";
import { FIXTURES, FLOWS, ME, makeWorld, read, resolve } from "more:fixtures";
import { later, makeI18n, makeWallet, never, notify, recorder, rejection } from "./host-common.mjs";

const spec = globalThis.__MORE_CASE__;
const fixture = [...FIXTURES, ...FLOWS].find((f) => f.name === spec.name);
const note = recorder();
const world = makeWorld(Math.floor(Date.now() / 1000));
fixture.setup?.(world);

const ROOTS = new Map([[factoryAbi, "factory"], [portalAbi, "portal"], [registryAbi, "registry"], [lensAbi, "lens"], [flapConfigAbi, "config"]]);
const i18n = makeI18n(messages, spec.locale, manifest.i18n?.[0] ?? "zh");
const wallet = makeWallet(fixture.wallet, ME, note);
const lower = (a) => String(a ?? "").toLowerCase();

/** Revert data as a node returns it: the custom error of the component's ABI, or an unknown selector. */
function revertData(name) {
  const error = errorsAbi.find((e) => e.name === name);
  if (!error) return "0xdeadbeef";
  const zero = (type) => (/^u?int/.test(type) ? 0n : type === "bool" ? false : type === "address" ? `0x${"0".repeat(40)}` : "0x");
  return encodeErrorResult({ abi: [error], errorName: name, args: error.inputs.map((i) => zero(i.type)) });
}

async function gate() {
  if (world.hangAll) return never();
  if (world.failAll) throw new Error("mock: rpc unavailable");
  return later(undefined);
}

const sdk = {
  context: { chainId: 97, manifest },
  i18n,
  notify,
  wallet,
  async resolveContract(id, args) {
    await gate();
    return { id, args, address: resolve(world, id, args), chainId: 97 };
  },
  async readContract(request) {
    await gate();
    const target = request.contract ? request.contract.id : ROOTS.get(request.abi);
    const key = request.contract ? request.contract.args?.[0] : undefined;
    if (!target) throw new Error(`mock: read of an undeclared contract ${request.address}`);
    if (target === "lens") {
      const amount = String(request.args?.[1]);
      if (world.lens.hang.has(amount)) return never();
      if (world.lens.fail.has(amount)) throw new Error("mock: lens failed");
    }
    return read(world, target, key, request.functionName, request.args ?? []);
  },
  async readErc20Balance(token) { await gate(); return world.balances[lower(token)] ?? 0n; },
  async readErc20Metadata(token) {
    await gate();
    return { symbol: world.symbols[lower(token)] ?? "TKN", name: world.symbols[lower(token)] ?? "Token", decimals: 18 };
  },
  async readErc20Approval() { await gate(); return { allowance: world.allowance, decimals: 18 }; },
  async getBalance() { await gate(); return world.bnb; },
  async approveErc20(request) {
    note("approveErc20", request.contractId, [request.token, request.amount]);
    if (world.reject) throw rejection();
    world.allowance = request.amount;
    return `0x${"aa".repeat(32)}`;
  },
  async simulateContract(request) {
    note("simulateContract", request.functionName, request.args ?? []);
    if (world.revert) {
      const message = `The contract function "${request.functionName}" reverted.`;
      throw Object.assign(new Error(message), { shortMessage: message, cause: { data: revertData(world.revert) } });
    }
    return { request, result: undefined };
  },
  async writeContract(request) {
    note("writeContract", request.functionName, request.args ?? []);
    if (world.reject) throw rejection();
    return `0x${"ab".repeat(32)}`;
  },
  async waitForTx(hash) { note("waitForTx", null, [hash]); return later({ status: "success", transactionHash: hash }); },
  async uploadImage() { return { cid: "bafytestimage", uri: "ipfs://bafytestimage", gatewayUrl: "" }; },
};

const runtime = { forChain: () => sdk, i18n, notify };

let snapshot = snap(fixture.path);
const listeners = new Set();
function snap(path) {
  const [pathname, search = ""] = path.split("?");
  return { pathname, segments: pathname.split("/").filter(Boolean).map(decodeURIComponent), search: search ? `?${search}` : "" };
}
const router = {
  getSnapshot: () => snapshot,
  subscribe(listener) { listeners.add(listener); return () => listeners.delete(listener); },
  push(path) { note("push", path); snapshot = snap(path); listeners.forEach((l) => l()); },
  replace(path) { note("replace", path); snapshot = snap(path); listeners.forEach((l) => l()); },
  back() { note("back"); },
};

createRoot(document.getElementById("root")).render(
  h(MiniAppContext.Provider, { value: runtime }, h(MiniAppRoutingContext.Provider, { value: router }, h(Component))),
);
