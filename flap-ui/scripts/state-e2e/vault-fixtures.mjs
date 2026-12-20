// Mock chain and state fixtures for the MORE Vault UI state e2e (flap-ui/scripts/state-e2e.mjs).
// The Vault UI is the CoinVault panel of the platform coin. Bundled into the test page and imported by the Node
// runner; plain JavaScript only.
//
// The panel reads only the vault (token, rewardInfo, taxInfo, unbookedBnb, unsplitBnb). Reads are answered by
// (contract kind, function name); an unknown read throws.

const E18 = 10n ** 18n;
const E15 = 10n ** 15n;
const addr = (byte) => `0x${byte.repeat(20)}`;

export const ME = addr("d4");
export const VAULT = addr("f2");
export const TOKEN = `0x${"c3".repeat(18)}7777`;
export const POOL_A = addr("a1");
export const POOL_B = addr("a2");

/** A fresh world. The second argument (the bStock of the v1 panel) is unused. */
export function makeWorld(nowSeconds) {
  const now = BigInt(nowSeconds);
  const day = 86_400n;
  return {
    now,
    token: TOKEN,
    reward: {
      reserve: 700_000_000n * E18, rate: (200_000n * E18) / day, start: now - 30n * day, end: now + 1_400n * day, lastDrip: now - 3_600n,
      markets: [POOL_A, POOL_B], weightsBps: [6_000, 4_000], releasable: 200_000n * E18,
    },
    tax: {
      bnbReceived: 12n * E18 + 345n * E15, sentToMore: 5n * E18, parked: 0n, buybackBudget: 1_500n * E15, bnbSpentOnBuybacks: 5n * E18,
      coinBought: 2_400_000n * E18, moreBps: 5_000, maxBuybackWei: E18, lastBuyback: now - 7_200n,
    },
    unbooked: 120n * E15,
    unsplit: 30n * E15,
    events: {
      Dripped: [{ eventName: "Dripped", args: { released: 200_000n * E18, distributed: 200_000n * E18, kept: 0n }, blockNumber: 999_000n,
        transactionHash: `0x${"ab".repeat(32)}`, logIndex: 0 }],
      Cycled: [{ eventName: "Cycled", args: { toMore: 15n * E15, toBudget: 15n * E15, parked: 0n }, blockNumber: 999_100n,
        transactionHash: `0x${"cd".repeat(32)}`, logIndex: 1 }],
      BoughtBack: [],
    },
    hangAll: false, failAll: false,
  };
}

/** Answers one read of the Vault UI. */
export function read(w, kind, address, fn) {
  if (kind === "vault") {
    if (fn === "token") return w.token;
    if (fn === "rewardInfo") return w.reward;
    if (fn === "taxInfo") return w.tax;
    if (fn === "unbookedBnb") return w.unbooked;
    if (fn === "marketBuybackBnb") return 1000000000000000000n;
    if (fn === "marketBudget") return 500000000000000000n;
    if (fn === "retired") return 100000000000000000000n;
    if (fn === "unsplitBnb") return w.unsplit;
  }
  throw new Error(`mock: no read ${kind}.${fn}`);
}

/** Result of simulating a vault write (what the contract would return). */
export function simulate(w, fn) {
  if (fn === "drip") return [w.reward.releasable, w.reward.releasable];
  return undefined;
}

const reward = (w, patch) => Object.assign(w.reward, patch);
const tax = (w, patch) => Object.assign(w.tax, patch);

// States: `wallet` is "guest", "connected" or "wrong-network"; `host` patches the host context.
export const FIXTURES = [
  { name: "connected", wallet: "connected",
    expect: { texts: ["section.about", "about.body", "section.rewards", "reward.reserve", "reward.perDay", "reward.releasable", "reward.markets",
      "reward.share", "section.tax", "tax.received", "tax.budget", "tax.bought", "tax.split", "section.who", "who.anyone", "who.buyback",
      "who.markets", "who.upgrade", "section.app", "app.open", "risk.upgrade"],
      absentTexts: ["read.failed", "read.binding", "gate.noRelease", "reward.noMarkets"],
      raw: { present: ["700,000,000", "200,000", "60%", "40%"] },
      enabled: ["action.drip", "action.cycle", "activity.load"] } },
  { name: "guest", wallet: "guest",
    expect: { texts: ["wallet.connectFirst", "section.rewards"], enabled: ["wallet.connect"], disabled: ["action.drip", "action.cycle"] } },
  { name: "loading", wallet: "guest", setup: (w) => { w.hangAll = true; },
    expect: { texts: ["state.loading"], absentTexts: ["read.failed"] } },
  { name: "read-failed", wallet: "connected", setup: (w) => { w.failAll = true; },
    expect: { texts: ["read.failed"], enabled: ["action.retry"], disabled: ["action.drip"] } },
  { name: "binding-mismatch", wallet: "connected", setup: (w) => { w.token = `0x${"99".repeat(18)}7777`; },
    expect: { texts: ["read.binding"], disabled: ["action.drip", "action.cycle"] } },
  // The clock has not started: no markets are set, so nothing can be released.
  { name: "not-started", wallet: "connected",
    setup: (w) => reward(w, { start: 0n, end: 0n, lastDrip: 0n, markets: [], weightsBps: [], releasable: 0n }),
    expect: { texts: ["reward.notStarted", "reward.noMarkets", "reward.never", "gate.noRelease"],
      disabled: ["action.drip"], enabled: ["action.cycle"] } },
  { name: "nothing-releasable", wallet: "connected", setup: (w) => reward(w, { releasable: 0n }),
    expect: { texts: ["gate.noRelease"], disabled: ["action.drip"], enabled: ["action.cycle"] } },
  { name: "schedule-ended", wallet: "connected", setup: (w) => reward(w, { start: w.now - 1_500n * 86_400n, end: w.now - 3_600n, releasable: 0n }),
    expect: { texts: ["reward.ended"] } },
  { name: "tax-parked", wallet: "connected", setup: (w) => tax(w, { parked: 2n * E18 }),
    expect: { texts: ["tax.parked"] } },
  { name: "internal-market", wallet: "connected", host: { marketPhase: "internal-market" },
    expect: { texts: ["phase.internal"], enabled: ["action.drip", "action.cycle"] } },
  { name: "risk-missing", wallet: "connected", host: { vaultInfo: null },
    expect: { texts: ["risk.missing", "risk.missingNotice"] } },
  { name: "wrong-network", wallet: "wrong-network",
    expect: { texts: ["wallet.wrongNetwork"], enabled: ["wallet.switch"], disabled: ["action.drip", "action.cycle"] } },
];

// Flows (zh, H5). Steps: { click: key | [key, n] }, { fill: [selector, n, text] }, { check: n }, { wait: ms }.
export const FLOWS = [
  { name: "drip-review-confirm", wallet: "connected",
    steps: [{ click: "action.drip" }, { wait: 300 }, { click: "action.confirm" }, { wait: 300 }],
    calls: [["simulateContract", "drip"], ["writeContract", "drip"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "drip-review-cancel", wallet: "connected",
    steps: [{ click: "action.drip" }, { wait: 300 }, { click: "action.cancel" }],
    expect: { texts: ["mech.drip"], absentTexts: ["review.cost"] }, noCalls: ["writeContract"] },
  { name: "drip-review-shown", wallet: "connected",
    steps: [{ click: "action.drip" }, { wait: 300 }],
    expect: { texts: ["review.cost", "review.releasable"], raw: { present: ["drip()"] } }, noCalls: ["writeContract"] },
  { name: "cycle-review-confirm", wallet: "connected",
    steps: [{ click: "action.cycle" }, { wait: 300 }, { click: "action.confirm" }, { wait: 300 }],
    calls: [["simulateContract", "cycle"], ["writeContract", "cycle"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "activity", wallet: "connected", steps: [{ click: "activity.load" }, { wait: 300 }],
    calls: [["getBlockNumber"], ["getContractEvents", "Dripped"], ["getContractEvents", "Cycled"], ["getContractEvents", "BoughtBack"]],
    expect: { enabled: ["action.refresh"], texts: ["activity.dripped", "activity.cycled"] } },
  { name: "wallet-rejected", wallet: "connected", setup: (w) => { w.reject = true; },
    steps: [{ click: "action.cycle" }, { wait: 300 }, { click: "action.confirm" }, { wait: 300 }],
    expect: { texts: ["tx.rejected"] } },
];
