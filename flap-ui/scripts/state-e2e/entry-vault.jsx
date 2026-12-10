// Test page for the MORE Vault UI: the real component inside the template's own RuntimeContext
// (src/sdk/runtimeStore.tsx) with a mock vault SDK. "more:*" imports are mapped by state-e2e.mjs.
import { createElement as h } from "react";
import { createRoot } from "react-dom/client";
import Component from "more:component";
import messages from "more:i18n";
import manifest from "more:manifest";
import { RuntimeContext } from "more:runtime-store";
import { FIXTURES, FLOWS, ME, TOKEN, VAULT, makeWorld, read, simulate } from "more:fixtures";
import { later, makeI18n, makeWallet, never, notify, recorder, rejection } from "./host-common.mjs";

const spec = globalThis.__MORE_CASE__;
const fixture = [...FIXTURES, ...FLOWS].find((f) => f.name === spec.name);
const note = recorder();
const world = makeWorld(Math.floor(Date.now() / 1000), spec.bstock);
fixture.setup?.(world);

const i18n = makeI18n(messages, spec.locale, manifest.i18n?.[0] ?? "zh");
const wallet = makeWallet(fixture.wallet, ME, note);
const host = {
  marketPhase: "dex-listed", isListed: true, renderSurface: "vault-taxinfo", vaultInfo: { riskLevel: 2 },
  taxInfo: { buyTaxRate: 100 }, tokenInfo: { status: 2, isTaxToken: true, taxRate: 100 }, ...(fixture.host ?? {}),
};

async function gate() {
  if (world.hangAll) return never();
  if (world.failAll) throw new Error("mock: rpc unavailable");
  return later(undefined);
}

const sdk = {
  context: {
    chainId: 97, vaultAddress: VAULT, tokenAddress: TOKEN, tokenSymbol: "NVDA2X", userAddress: wallet.isConnected ? ME : undefined, host,
  },
  i18n,
  notify,
  wallet,
  refetchNonce: 0,
  async refetch() { note("refetch"); },
  async readContract(request) {
    await gate();
    return read(world, request.contract, request.address, request.functionName, request.args ?? []);
  },
  async simulateContract(request) {
    note("simulateContract", request.functionName, request.args ?? []);
    await later(undefined);
    return { request, result: simulate(world, request.functionName, request.args ?? []) };
  },
  async writeContract(request) {
    note("writeContract", request.functionName, request.args ?? []);
    if (world.reject) throw rejection();
    return `0x${"ab".repeat(32)}`;
  },
  async waitForTx(hash) { note("waitForTx", null, [hash]); return later({ status: "success", transactionHash: hash }); },
  async getBlockNumber() { note("getBlockNumber"); return 1_000_000n; },
  async getContractEvents(request) {
    note("getContractEvents", request.eventName, [request.fromBlock, request.toBlock]);
    return world.events[request.eventName] ?? [];
  },
};

createRoot(document.getElementById("root")).render(h(RuntimeContext.Provider, { value: sdk }, h(Component, {})));
