// Mock chain and state fixtures for the MORE Vault UI state e2e (flap-ui/scripts/state-e2e.mjs).
// Bundled into the test page and imported by the Node runner; plain JavaScript only.
//
// The Vault UI reads only the vault (marketInfo, accountInfo, addresses) and ERC-20s (bStock, market token,
// quote token). Reads are answered by (contract kind, function name); an unknown read throws.

const E18 = 10n ** 18n;
const E17 = 10n ** 17n;
const E16 = 10n ** 16n;
const addr = (byte) => `0x${byte.repeat(20)}`;

export const ME = addr("d4");
export const VAULT = addr("f2");
export const TOKEN = `0x${"c3".repeat(18)}7777`;
export const POOL = addr("f1");
export const SPOOL = addr("f3");
export const SUSD = addr("f4");
export const WBNB = addr("f6");
export const MAX_UINT = 2n ** 256n - 1n;

/** A fresh world. `bstock` is the bStock constant of the component under test (the build may replace it). */
export function makeWorld(nowSeconds, bstock) {
  const now = BigInt(nowSeconds);
  const state = {
    price: 180n * E18, priceUpdatedAt: now - 30n, collateral: 1_000n * E18, reserveBalance: 0n, dollarSupply: 90_000n * E18,
    leverageSupply: 7_200n * E18, valueUsd: 180_000n * E18, equityUsd: 90_000n * E18, nav: 125n * E17, leverage: 2n * E18,
    backing: 2n * E18, fundingRate: 8n * E18 / 100n, zone: 0, effBand: { buy: 185n * E18 / 100n, target: 2n * E18, sell: 21n * E17 },
    mintPriceFresh: true, redeemPriceFresh: true, priceJumpPending: false,
  };
  return {
    now, bstock,
    info: {
      state, band: { ...state.effBand },
      fees: { mintStakerBps: 30, mintTreasuryBps: 10, redeemStakerBps: 30, redeemTreasuryBps: 10, dollarMintFeeBps: 10, dollarRedeemFeeBps: 10, fundingTreasuryBps: 1_000,
        launchFeeBps: 100, taxMoreBps: 3_000, taxStakerBps: 5_000, taxCushionBps: 2_000, fundingAtBuy: 2n * E18 / 100n,
        fundingAtTarget: 8n * E18 / 100n, fundingAtSell: 15n * E18 / 100n },
      taxMoreBps: 3_000, taxStakerBps: 5_000, taxCushionBps: 2_000, circulating: 2_200n * E18, inventory: 5_000n * E18,
      navAtExhaustion: 30n * E18, cushionStaked: 1_500n * E18, cushionPendingStock: 2n * E18, priceAge: 30n,
      mintOpen: true, redeemOpen: true, mintsPaused: false,
    },
    account: { tokenBalance: 40n * E18, staked: 1_000n * E18, liquidDollar: 200n * E18, pendingStock: 2n * E17, pendingReward: 15n * E18,
      pendingExtra: 3n * E16, operatorBlocked: false, valueUsd: 500n * E18 },
    taxToken: TOKEN,
    stockBalance: 50n * E18, stockAllowance: 10n ** 30n, tokenAllowance: 10n ** 30n,
    events: { LeverageDeposited: [{ eventName: "LeverageDeposited", args: { stockIn: E18, tokenOut: 14n * E18 }, blockNumber: 999_000n,
      transactionHash: `0x${"ab".repeat(32)}`, logIndex: 0 }] },
    hangAll: false, failAll: false,
  };
}

/** Answers one read of the Vault UI. */
export function read(w, kind, address, fn, args = []) {
  const a = String(address).toLowerCase();
  if (kind === "vault") {
    if (fn === "marketInfo") return w.info;
    if (fn === "taxToken") return w.taxToken;
    if (fn === "stock") return w.bstock;
    if (fn === "pool") return POOL;
    if (fn === "stabilityPool") return SPOOL;
    if (fn === "dollarToken") return SUSD;
    if (fn === "quoteToken") return WBNB;
    if (fn === "accountInfo") return w.account;
  }
  if (kind === "token") {
    if (fn === "symbol") return a === w.bstock.toLowerCase() ? "mNVDAB" : a === WBNB.toLowerCase() ? "WBNB" : "NVDA2X";
    if (fn === "balanceOf") return w.stockBalance;
    if (fn === "allowance") return a === w.bstock.toLowerCase() ? w.stockAllowance : w.tokenAllowance;
  }
  throw new Error(`mock: no read ${kind}.${fn}`);
}

/** Result of simulating a vault write with the given arguments (what the contract would return). */
export function simulate(w, fn, args = []) {
  const s = w.info.state;
  const amount = BigInt(args[0] ?? 0n);
  if (fn === "approve") return true;
  if (fn === "depositLeverage") return ((amount - (amount * 40n) / 10_000n) * s.price) / s.nav;
  if (fn === "redeemLeverage") { const gross = (amount * s.nav) / s.price; return gross - (gross * 40n) / 10_000n; }
  if (fn === "depositDollar") {
    // Net of the sUSD mint fee (dollarMintFeeBps of the gross sUSD, rounded up), as LeveragePool returns it.
    const gross = (amount * s.price) / E18;
    return gross - (gross * BigInt(w.info.fees.dollarMintFeeBps) + 9_999n) / 10_000n;
  }
  if (fn === "unstake") return amount;
  if (fn === "redeemDollar" || fn === "unstakeAndRedeem") return [(amount * E18) / s.price, 0n];
  if (fn === "claimYield") return [w.account.pendingStock, w.account.pendingReward, w.account.pendingExtra];
  if (fn === "pairExit") return [(amount * s.dollarSupply) / s.leverageSupply, (amount * s.collateral) / s.leverageSupply, 0n];
  return undefined;
}

const info = (w, patch) => Object.assign(w.info, patch);
const state = (w, patch) => Object.assign(w.info.state, patch);

// States: `wallet` is "guest", "connected" or "wrong-network"; `host` patches the host context.
export const FIXTURES = [
  { name: "connected", wallet: "connected",
    expect: { texts: ["section.market", "section.position", "stat.band", "stat.priceAge", "cost.line", "fee.line", "mech.add"],
      absentTexts: ["stat.mintClosed", "stat.redeemWaiting", "read.failed"], disabled: [["action.add", -1]], enabled: ["tab.usd", "activity.load"] } },
  { name: "guest", wallet: "guest",
    expect: { texts: ["wallet.connectToSee", "wallet.connectFirst", "fee.line"], enabled: ["wallet.connect"], disabled: [["action.add", -1]] } },
  { name: "loading", wallet: "guest", setup: (w) => { w.hangAll = true; },
    expect: { texts: ["state.loading"], absentTexts: ["read.failed"] } },
  { name: "read-failed", wallet: "connected", setup: (w) => { w.failAll = true; },
    expect: { texts: ["read.failed"], enabled: ["action.retry"] } },
  { name: "binding-mismatch", wallet: "connected", setup: (w) => { w.taxToken = `0x${"99".repeat(18)}7777`; },
    expect: { texts: ["read.binding"] } },
  // Finding 6: priceAge is type(uint256).max when the price was never set; the UI shows "no price".
  { name: "never-priced", wallet: "connected",
    setup: (w) => { state(w, { priceUpdatedAt: 0n, mintPriceFresh: false, redeemPriceFresh: false }); info(w, { priceAge: MAX_UINT, mintOpen: false, redeemOpen: false }); },
    expect: { texts: ["stat.priceNever", "stat.mintClosed", "stat.redeemWaiting"], absentTexts: ["stat.priceAgeHour"] } },
  { name: "price-hours", wallet: "connected",
    setup: (w) => { state(w, { priceUpdatedAt: w.now - 10_800n, mintPriceFresh: false }); info(w, { priceAge: 10_800n, mintOpen: false }); },
    expect: { texts: ["stat.priceAgeHour", "stat.mintClosed"] } },
  { name: "mints-paused", wallet: "connected", setup: (w) => info(w, { mintsPaused: true, mintOpen: false }),
    expect: { texts: ["stat.mintClosed"], absentTexts: ["stat.redeemWaiting"] } },
  { name: "price-jump", wallet: "connected",
    setup: (w) => { state(w, { priceJumpPending: true }); info(w, { mintOpen: false, redeemOpen: false }); },
    expect: { texts: ["stat.priceJump", "stat.mintClosed", "stat.redeemWaiting"] } },
  { name: "under-backed", wallet: "connected", setup: (w) => state(w, { backing: 9n * E17, zone: 1, leverage: 22n * E17 }),
    expect: { texts: ["stat.underBacked", "zone.sell"] } },
  { name: "operator-blocked", wallet: "connected", setup: (w) => { w.account.operatorBlocked = true; },
    expect: { texts: ["gate.operatorBlocked"] } },
  { name: "internal-market", wallet: "connected", host: { marketPhase: "internal-market" },
    expect: { texts: ["phase.internal", "phase.entryClosed"] } },
  { name: "risk-missing", wallet: "connected", host: { vaultInfo: null },
    expect: { texts: ["risk.missing", "risk.missingNotice"] } },
  { name: "wrong-network", wallet: "wrong-network",
    expect: { texts: ["wallet.wrongNetwork"], enabled: ["wallet.switch"] } },
];

const AMOUNT = 'input[inputmode="decimal"]';
/** Minimum the Vault UI must send for a 1-bStock add at 0.5% slippage: the simulated output less 0.5%. */
function addMin() {
  const out = simulate(makeWorld(0, addr("00")), "depositLeverage", [E18]);
  return ((out * 9_950n) / 10_000n).toString();
}

// Flows (zh, H5). Steps: { click: key | [key, n] }, { fill: [selector, n, text] }, { check: n }, { wait: ms }.
export const FLOWS = [
  { name: "add-review-confirm", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "1"] }, { click: ["action.add", -1] }, { check: 0 }, { click: "action.continue" },
      { click: ["action.add", -1] }, { wait: 300 }, { click: "action.confirm" }, { wait: 300 }],
    calls: [["simulateContract", "depositLeverage", [E18.toString(), "0"]], ["simulateContract", "depositLeverage", [E18.toString(), addMin()]],
      ["writeContract", "depositLeverage"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "deposit-approval", wallet: "connected", setup: (w) => { w.stockAllowance = 0n; },
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { click: ["action.approve", -1] }, { wait: 200 }],
    expect: { texts: ["review.exactApproval", "review.spender"] }, noCalls: ["writeContract"] },
  { name: "deposit-approval-confirm", wallet: "connected", setup: (w) => { w.stockAllowance = 0n; },
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { click: ["action.approve", -1] }, { wait: 200 }, { click: "action.confirm" },
      { wait: 300 }],
    calls: [["simulateContract", "approve", [VAULT, E18.toString()]], ["writeContract", "approve"], ["waitForTx"]],
    expect: { texts: ["tx.approved"] } },
  // Finding 20: the dollar deposit review shows the sUSD mint fee from marketInfo().fees (0.18 sUSD of 180 at 0.1%).
  { name: "deposit-review-fee", wallet: "connected",
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { wait: 200 }, { click: ["action.deposit", -1] }, { wait: 300 }],
    calls: [["simulateContract", "depositDollar", [E18.toString(), "0"]]],
    expect: { texts: ["fee.dollarMint", "mech.deposit"], raw: { present: ["0.18 sUSD · ", "179.82"] } }, noCalls: ["writeContract"] },
  // Finding 5: paused mints or leverage at the sell line block the dollar deposit before any approval or simulation.
  { name: "deposit-mints-paused", wallet: "connected", setup: (w) => { info(w, { mintsPaused: true, mintOpen: false }); w.stockAllowance = 0n; },
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { wait: 200 }],
    expect: { texts: ["err.MintsPaused"], disabled: [["action.approve", -1]] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "deposit-at-sell-line", wallet: "connected", setup: (w) => { state(w, { leverage: 21n * E17, zone: 1 }); },
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { wait: 200 }],
    expect: { texts: ["err.LeverageTooHigh"], disabled: [["action.deposit", -1]] }, noCalls: ["simulateContract"] },
  { name: "add-inventory-short", wallet: "connected", setup: (w) => info(w, { inventory: E18 }),
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 200 }],
    expect: { texts: ["err.InventoryExhausted"], disabled: [["action.add", -1]] }, noCalls: ["simulateContract"] },
  { name: "reduce-redeem-waiting", wallet: "connected", setup: (w) => info(w, { redeemOpen: false }),
    steps: [{ click: ["action.reduce", 0] }, { fill: [AMOUNT, 0, "1"] }, { wait: 200 }],
    expect: { texts: ["stat.redeemWaiting"], disabled: [["action.reduce", -1]] }, noCalls: ["simulateContract"] },
  { name: "activity", wallet: "connected", steps: [{ click: "activity.load" }, { wait: 300 }],
    calls: [["getBlockNumber"], ["getContractEvents", "LeverageDeposited"]], expect: { enabled: ["action.refresh"] } },
  { name: "wallet-rejected", wallet: "connected", setup: (w) => { w.reject = true; },
    steps: [{ click: "tab.yield" }, { click: ["action.claim", -1] }, { wait: 300 }, { click: "action.confirm" }, { wait: 300 }],
    expect: { texts: ["tx.rejected"] } },
];
