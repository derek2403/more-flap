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
import { brandingAbi, coinFactoryAbi, coinVaultFactoryAbi, directoryAbi, errorsAbi, gatewayAbi, lensAbi, marketFactoryAbi, registryAbi, revenueAbi,
  settlementVaultAbi } from "more:abi";
import { FIXTURES, FLOWS, INTERVAL_MS, klineKey, klineRefusal, klineRows, ME, POOL as FIXTURE_POOL, makeWorld, read, readText, resolve, uploadedTextCid, UPLOADED_IMAGE,
  writeProfile } from "more:fixtures";
import { later, makeI18n, makeWallet, never, notify, recorder, rejection } from "./host-common.mjs";

const spec = globalThis.__MORE_CASE__;
const fixture = [...FIXTURES, ...FLOWS].find((f) => f.name === spec.name);
const note = recorder();
const world = makeWorld(Math.floor(Date.now() / 1000));
fixture.setup?.(world);
// A step { act: name } runs fixture.acts[name](world) mid-flow (for example a takeover between preview and publish).
globalThis.__MORE_ACT__ = (name) => fixture.acts?.[name]?.(world);

const ROOTS = new Map([
  [revenueAbi, "revenue"], [registryAbi, "registry"], [lensAbi, "lens"], [gatewayAbi, "gateway"], [marketFactoryAbi, "marketFactory"], [settlementVaultAbi, "settlementVault"],
  [coinFactoryAbi, "coinFactory"], [coinVaultFactoryAbi, "vaultFactory"], [brandingAbi, "branding"], [directoryAbi, "directory"],
]);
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

/** The pool the mock chain reports for a market just opened through createMarket. */
const fixtureOpenedPool = FIXTURE_POOL;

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
    // One market's view can hang or fail on its own, to test the progressive market list.
    if (target === "lens" && request.functionName === "marketView") {
      if (world.hangPools?.has(lower(request.args?.[0]))) return never();
      if (world.failPools?.has(lower(request.args?.[0]))) throw new Error("mock: market read failed");
    }
    // IMarketBranding.validate refusing the draft: revert data, as the node returns it for an eth_call.
    if (target === "branding" && request.functionName === "validate" && world.validateRevert) {
      throw Object.assign(new Error("execution reverted"), { shortMessage: "execution reverted", cause: { data: revertData(world.validateRevert) } });
    }
    if (target === "lens") {
      // The amount is the second argument of a quote and the third of depositStatus(pool, dollar, amount).
      const amount = String(request.functionName === "depositStatus" ? request.args?.[2] : request.args?.[1]);
      if (world.lens.hang.has(amount)) return never();
      if (world.lens.fail.has(amount)) throw new Error("mock: lens failed");
    }
    return read(world, target, key, request.functionName, request.args ?? []);
  },
  async readErc20Balance(token) { await gate(); return world.balances[lower(token)] ?? 0n; },
  async readErc20Metadata(token) {
    await gate();
    return { symbol: world.symbols[lower(token)] ?? "TKN", name: world.symbols[lower(token)] ?? "Token", decimals: world.decimals[lower(token)] ?? 18 };
  },
  async getBalance() { await gate(); return world.bnb; },
  async simulateContract(request) {
    note("simulateContract", request.functionName, request.args ?? []);
    if (request.value !== undefined) note("simulateValue", request.functionName, [request.value]);
    if (world.revert) {
      const message = `The contract function "${request.functionName}" reverted.`;
      throw Object.assign(new Error(message), { shortMessage: message, cause: { data: revertData(world.revert) } });
    }
    return { request, result: undefined };
  },
  async writeContract(request) {
    note("writeContract", request.functionName, request.args ?? []);
    if (world.reject) throw rejection();
    // An approval counts for that token handle only; the call to the market factory records the market it opens.
    if (request.functionName === "approve") world.allowed[request.contract.id] = request.args[1];
    if (request.functionName === "createRange") world.created = fixtureOpenedPool;
    // A published or cleared branding is what the next read returns.
    if (request.functionName === "setBranding" || request.functionName === "clearBranding") {
      const pool = String(request.args[0]).toLowerCase();
      const version = (world.brandings[pool]?.version ?? 0) + 1;
      const branding = request.functionName === "setBranding" ? request.args[1]
        : { name: "", logo: "", banner: "", description: "", strategy: "", links: [], risk: 0 };
      world.brandings[pool] = { branding, author: ME, updatedAt: world.now, version, current: true, hidden: false };
    }
    // A saved or deleted profile is what the next directory read returns.
    if (request.functionName === "setProfile") writeProfile(world, ME, request.args);
    if (request.functionName === "clearProfile") writeProfile(world, ME, null);
    return `0x${"ab".repeat(32)}`;
  },
  async waitForTx(hash) { note("waitForTx", null, [hash]); return later({ status: "success", transactionHash: hash }); },
  // Uploads: recorded, optionally failing with a MediaUploadError code; no real upload is made.
  async uploadImage(file) {
    note("uploadImage", null, [file.type, file.size]);
    if (world.uploadFail) throw Object.assign(new Error("mock: upload failed"), { code: world.uploadFail });
    return later({ cid: UPLOADED_IMAGE, uri: `ipfs://${UPLOADED_IMAGE}`, gatewayUrl: "" }, 60);
  },
  async uploadText(text) {
    note("uploadText", null, [text]);
    if (world.textUploadFail) throw Object.assign(new Error("mock: upload failed"), { code: world.textUploadFail });
    const cid = uploadedTextCid(world.uploads = (world.uploads ?? 0) + 1);
    world.texts[cid] = text;
    return later({ cid, uri: `ipfs://${cid}`, gatewayUrl: "" }, 60);
  },
  readIpfsText: (cid) => readText(world, cid),
  // Binance K-lines for the strategy backtest: recorded, answered from the world's synthetic specs (never a real request).
  // Like the live endpoint: startTime with endTime and limit is refused ("illegal parameter"), pages end at endTime.
  async readBinanceTokenKlines(query, options) {
    note("readBinanceTokenKlines", null, [query.chainId, query.contractAddress, query.interval, query.limit, query.startTime, query.endTime,
      Boolean(options?.signal)]);
    if (query.startTime !== undefined) throw klineRefusal("000002");
    const key = klineKey(query.chainId, query.contractAddress);
    if (world.klineHang.has(key)) return never();
    if (world.klineFail.has(key)) throw new Error("mock: Binance K-line read failed");
    if (world.klineRefuse.has(key)) throw klineRefusal("000002");
    const spec = world.klines[key];
    const rows = spec ? klineRows(spec, query.endTime, query.limit ?? 300, INTERVAL_MS[query.interval], Date.now()) : [];
    return later({ decimals: 6, klineInfos: rows });
  },
};

const runtime = { forChain: () => sdk, i18n, notify, readIpfsText: (cid) => readText(world, cid) };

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
