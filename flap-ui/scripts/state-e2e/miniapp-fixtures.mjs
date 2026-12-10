// Mock chain and state fixtures for the MORE Mini App state e2e (flap-ui/scripts/state-e2e.mjs).
//
// The module is bundled into the test page (the mock host reads the world from it) and imported by the
// Node runner (for names and expectations). It must stay plain JavaScript without browser or Node APIs.
//
// World reads are addressed by target: the fixed roots by ABI ("factory", "portal", "registry", "lens",
// "config") and the per-launch contracts by resolver handle ("launcher", "pool", "vault", "stability-pool",
// "market-token") with the resolver argument. Every read the component makes must be answered here; an
// unknown read throws, which the component shows as "Could not load" and the check then fails.

const E18 = 10n ** 18n;
const E17 = 10n ** 17n;
const E16 = 10n ** 16n;
const addr = (byte) => `0x${byte.repeat(20)}`;

export const ME = addr("d4");
export const OTHER = addr("e5");
export const STOCK = addr("b2");
export const USD_QUOTE = "0x190C989D5665a0e404B444b53CAE9AbCfb600157";
export const NATIVE = "0x0000000000000000000000000000000000000000";
export const LAUNCHERS = [addr("a1"), addr("a2"), addr("a3"), addr("a4")];
export const TOKEN = `0x${"c3".repeat(18)}7777`;
export const POOL = addr("f1");
export const VAULT = addr("f2");
export const SPOOL = addr("f3");
export const SUSD = addr("f4");
export const IMPL = addr("f5");

function poolState(now, patch = {}) {
  return {
    price: 180n * E18, priceUpdatedAt: now - 30n, collateral: 1_000n * E18, reserveBalance: 0n, dollarSupply: 90_000n * E18,
    leverageSupply: 720_000n * E18, valueUsd: 180_000n * E18, equityUsd: 90_000n * E18, nav: 125n * E17, leverage: 2n * E18,
    backing: 2n * E18, fundingRate: 8n * E18 / 100n, zone: 0, effBand: { buy: 185n * E18 / 100n, target: 2n * E18, sell: 21n * E17 },
    mintPriceFresh: true, redeemPriceFresh: true, priceJumpPending: false, ...patch,
  };
}

function launch(now, index, patch = {}) {
  return {
    index: BigInt(index), launcher: LAUNCHERS[index], stock: STOCK, tierBps: 20_000n, deadline: now + 2n * 86_400n, status: 0n,
    leverageTotal: 120n * E18, dollarTotal: 80n * E18, matchedLeverage: 70n * E18, openBlocker: 1n,
    description: JSON.stringify({ name: `Nvidia 2x #${index}`, symbol: `NVDA2X${index || ""}` }),
    withdrawLock: 21_600n, creator: OTHER, quoteToken: NATIVE, capacityUsd: 100_000n * E18, initialNav: E18, matchedDollar: 70n * E18,
    creatorBudgets: [40n * E18, 2n * E18, 5n * E18], canOpen: false, priceFresh: true, expectedToken: TOKEN, token: NATIVE,
    preview: {
      blocker: 1n, priceFresh: true, price: 180n * E18, matchedLeverage: 70n * E18, matchedDollar: 70n * E18, backingUsed: 30n * E18,
      poolToken: 40_000n * E18, totalSupply: 400_000n * E18, poolQuote: 4n * E18, launchFee: 14n * E17, meetsFloor: true,
      quoteUsdWad: 2_400n * E18, floorUsdWad: 2_000n * E18, multiplierBps: 10_000,
    },
    me: { lev: 0n, usd: 0n, withdrawable: 0n, tokens: 0n, stake: 0n },
    ...patch,
  };
}

/** A fresh world: four launches (raising, ready, live, failed) and a funded test wallet. */
export function makeWorld(nowSeconds) {
  const now = BigInt(nowSeconds);
  const launches = [
    launch(now, 0, { me: { lev: 5n * E18, usd: 0n, withdrawable: 5n * E18, tokens: 0n, stake: 0n } }),
    launch(now, 1, { status: 2n, deadline: now - 3_600n, openBlocker: 0n, canOpen: true }),
    launch(now, 2, {
      status: 3n, deadline: now - 6n * 86_400n, openBlocker: 0n, token: TOKEN,
      description: JSON.stringify({ name: "Tesla 2x", symbol: "TSLA2X" }),
      me: { lev: 0n, usd: 0n, withdrawable: 0n, tokens: 0n, stake: 0n },
    }),
    launch(now, 3, { status: 4n, deadline: now - 10n * 86_400n, me: { lev: 0n, usd: 3n * E18, withdrawable: 3n * E18, tokens: 0n, stake: 0n } }),
  ];
  return {
    now,
    launches,
    market: { index: 2n, pool: POOL, vault: VAULT, state: poolState(now), mintsPaused: false, inventory: 500_000n * E18,
      circulating: 220_000n * E18, taxSplit: [3_000, 5_000, 2_000], dollarToken: SUSD },
    stability: { depositOf: 1_000n * E18, pendingOf: [2n * E17, 15n * E18, 3n * E16] },
    balances: { [STOCK.toLowerCase()]: 50n * E18, [TOKEN.toLowerCase()]: 400n * E18, [SUSD.toLowerCase()]: 200n * E18,
      [USD_QUOTE.toLowerCase()]: 10_000n * E18 },
    bnb: 5n * E18,
    symbols: { [STOCK.toLowerCase()]: "mNVDAB", [TOKEN.toLowerCase()]: "TSLA2X", [SUSD.toLowerCase()]: "sUSD", [USD_QUOTE.toLowerCase()]: "USD" },
    allowance: 10n ** 30n,
    tokenAllowance: 10n ** 30n,
    lens: { allowed: {}, hang: new Set(), fail: new Set() },
    hangAll: false,
    failAll: false,
  };
}

const DOLLAR_MINT_FEE_BPS = 10n;
const lensOut = (w, fn, amount) => {
  const s = w.market.state;
  if (fn === "quoteMintLeverage") { const fee = (amount * 40n) / 10_000n; return [((amount - fee) * s.price) / s.nav, fee]; }
  if (fn === "quoteRedeemLeverage") { const gross = (amount * s.nav) / s.price; const fee = (gross * 40n) / 10_000n; return [gross - fee, fee]; }
  // sUSD mint fee: the default 10 bps of the gross sUSD, rounded up as LeveragePool does (sOut is net of it).
  if (fn === "quoteMintDollar") { const gross = (amount * s.price) / E18; const fee = (gross * DOLLAR_MINT_FEE_BPS + 9_999n) / 10_000n; return [gross - fee, fee]; }
  if (fn === "quoteRedeemDollar") return [(amount * E18) / s.price, 0n];
  if (fn === "quoteRedeemPair") return [(amount * s.dollarSupply) / s.leverageSupply, (amount * s.collateral) / s.leverageSupply, 0n, 0n];
  return [0n];
};

/** Answers one read. `target` is a root name or a resolver id; `key` is the resolver argument. */
export function read(w, target, key, fn, args = []) {
  const launchAt = (i) => {
    const l = w.launches.find((x) => x.index === BigInt(i));
    if (!l) throw new Error(`mock: no launcher ${i}`);
    return l;
  };
  if (target === "factory") {
    if (fn === "launcherCount") return BigInt(w.launches.length);
    if (fn === "launcherAt") return launchAt(args[0]).launcher;
    if (fn === "tokenAt") return launchAt(args[0]).token;
    if (fn === "launcherOfToken") return w.launches.find((l) => l.token.toLowerCase() === String(args[0]).toLowerCase())?.launcher ?? NATIVE;
    if (fn === "stockCount") return 1n;
    if (fn === "stockAt") return STOCK;
    if (fn === "tokenImpl") return IMPL;
    if (fn === "minimums") return [30n * E18, 3n * E18, 2n * E18, 400_000n * E18];
  }
  if (target === "portal") {
    if (fn === "SALT_LOCK_FEE") return 5n * 10n ** 15n;
    if (fn === "launchQuoteConfig") return [true, 2_400n * E18];
  }
  if (target === "registry" && fn === "mintsPaused") return w.market.mintsPaused;
  if (target === "config") {
    if (fn === "isQuoteSupported" || fn === "hasRoute") return true;
    if (fn === "quoteUsd") return [String(args[0]).toLowerCase() === STOCK.toLowerCase() ? 180n * E18 : 600n * E18, 0n];
  }
  if (target === "lens") {
    const amount = BigInt(args[1]);
    const [a, b, c, d] = lensOut(w, fn, amount);
    const allowed = w.lens.allowed[fn] ?? true;
    if (fn === "quoteMintLeverage") return [a, b, allowed, 0n];
    if (fn === "quoteRedeemLeverage") return [a, b, 0n, allowed, 0n];
    if (fn === "quoteMintDollar") return [a, allowed, 0n, b];
    if (fn === "quoteRedeemDollar") return [a, b, 0n];
    if (fn === "quoteRedeemPair") return [a, b, c, d];
  }
  if (target === "launcher") {
    const l = launchAt(key);
    const mine = String(args[0] ?? "").toLowerCase() === ME.toLowerCase();
    const acct = { leverageOf: "lev", dollarOf: "usd", withdrawableOf: "withdrawable", tokenClaimableOf: "tokens", stakeClaimableOf: "stake" };
    if (fn in acct) return mine ? l.me[acct[fn]] : 0n;
    if (fn === "status") return l.status;
    if (fn in l) return l[fn];
  }
  if (target === "pool" && fn === "state") return w.market.state;
  if (target === "vault") {
    if (fn === "inventory" || fn === "circulating" || fn === "taxSplit" || fn === "dollarToken") return w.market[fn];
  }
  if (target === "stability-pool") {
    if (fn === "depositOf") return w.stability.depositOf;
    if (fn === "pendingOf") return w.stability.pendingOf;
  }
  if (target === "market-token" && fn === "allowance") return w.tokenAllowance;
  throw new Error(`mock: no read ${target}.${fn}`);
}

/** Address a resolver handle stands for. */
export function resolve(w, id, args) {
  const i = BigInt(args[0] ?? 0n);
  if (id === "launcher") return w.launches.find((l) => l.index === i)?.launcher ?? NATIVE;
  if (id === "pool") return w.market.pool;
  if (id === "vault") return w.market.vault;
  if (id === "stability-pool") return SPOOL;
  if (id === "market-token") return TOKEN;
  throw new Error(`mock: no resolver ${id}`);
}

// ---------------------------------------------------------------------------------------------
// States. `setup(world)` changes the fresh world; `wallet` is "guest", "connected" or "wrong-network".
// Expectations use i18n keys: `texts` must be visible, `absentTexts` must not; `enabled` / `disabled`
// buttons must exist in that state (a [key, n] pair picks the n-th match, -1 the last); `absent` buttons
// must not exist; `selectors` are CSS selectors that must match.
// ---------------------------------------------------------------------------------------------
const L = LAUNCHERS;
const market = (w, patch) => Object.assign(w.market.state, patch);
const at = (w, i, patch) => Object.assign(w.launches[i], patch);

export const FIXTURES = [
  { name: "home-live", path: "/", wallet: "guest",
    expect: { texts: ["markets.title", "stat.nav", "zone.in", "card.target"], absentTexts: ["chip.mintClosed", "load.error"],
      enabled: ["wallet.connect", ["nav.create", 0]] } },
  { name: "home-raising", path: "/", wallet: "connected", setup: (w) => { w.launches = w.launches.filter((l) => l.status !== 3n); },
    expect: { texts: ["card.deadline", "launch.matched", "status.raising"], absentTexts: ["empty.markets"] } },
  { name: "home-empty", path: "/", wallet: "connected", setup: (w) => { w.launches = []; },
    expect: { texts: ["empty.markets"], absentTexts: ["load.error"] } },
  { name: "home-loading", path: "/", wallet: "guest", setup: (w) => { w.hangAll = true; },
    expect: { selectors: ["[aria-busy='true']"], absentTexts: ["load.error", "empty.markets"] } },
  { name: "home-read-failed", path: "/", wallet: "guest", setup: (w) => { w.failAll = true; },
    expect: { texts: ["load.error"], enabled: ["load.retry"] } },
  // Finding 6: a price that was never set shows "no price", not an age of ~1.7e9 s.
  { name: "home-never-priced", path: "/", wallet: "guest",
    setup: (w) => market(w, { priceUpdatedAt: 0n, mintPriceFresh: false, redeemPriceFresh: false }),
    expect: { texts: ["chip.stale", "chip.mintClosed", "stat.priceNever"] } },
  { name: "launch-escrow", path: `/launch/${L[0]}`, wallet: "connected",
    expect: { texts: ["rule.open", "launch.withdrawable", "status.raising"], enabled: ["action.withdraw"], disabled: ["action.escrow"],
      absent: ["action.open", "action.abort"] } },
  { name: "launch-ready-open", path: `/launch/${L[1]}`, wallet: "connected",
    expect: { texts: ["launch.canOpen", "status.ready"], enabled: ["action.open"], absent: ["action.abort", "action.escrow"] } },
  { name: "launch-ready-wait", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => at(w, 1, { canOpen: false, openBlocker: 12n }),
    expect: { texts: ["blocker.12", "blocker.waitPrice"], disabled: ["action.open"], absent: ["action.abort"] } },
  { name: "launch-ready-confirm-price", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => at(w, 1, { canOpen: false, openBlocker: 5n }),
    expect: { texts: ["blocker.5"], enabled: ["action.open"], absent: ["action.abort"] } },
  { name: "launch-ready-abort", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => at(w, 1, { canOpen: false, openBlocker: 15n }),
    expect: { texts: ["blocker.15"], enabled: ["action.abort"], disabled: ["action.open"] } },
  { name: "launch-opened-dollar", path: `/launch/${L[2]}`, wallet: "connected",
    setup: (w) => at(w, 2, { me: { lev: 0n, usd: 100n * E18, withdrawable: 0n, tokens: 0n, stake: 100n * E18 } }),
    expect: { texts: ["launch.myStake", "status.live"], enabled: ["action.claimLaunch", "action.trade"], absent: ["action.withdraw"] } },
  { name: "launch-failed", path: `/launch/${L[3]}`, wallet: "connected",
    expect: { texts: ["status.ended", "launch.withdrawable"], enabled: ["action.withdraw"], absent: ["action.open", "action.escrow"] } },
  { name: "trade-live", path: `/market/${TOKEN}`, wallet: "connected",
    expect: { texts: ["stat.circulating", "me.staked", "fee.mint", "risk.upgrade"], absentTexts: ["stat.mintClosed", "stat.redeemWaiting"],
      disabled: [["action.add", -1]], enabled: ["tab.usd", "tab.pair"] } },
  { name: "trade-guest", path: `/market/${TOKEN}`, wallet: "guest",
    expect: { texts: ["wallet.needed"], enabled: [["wallet.connect", 0]], disabled: [["action.add", -1]] } },
  { name: "trade-mints-paused", path: `/market/${TOKEN}`, wallet: "connected", setup: (w) => { w.market.mintsPaused = true; },
    expect: { texts: ["stat.mintClosed"], absentTexts: ["stat.redeemWaiting"] } },
  // Finding 2: inventory used up or leverage under the buy line closes 1:1 mints before any click.
  { name: "trade-inventory-out", path: `/market/${TOKEN}`, wallet: "connected", setup: (w) => { w.market.inventory = 0n; },
    expect: { texts: ["stat.mintClosed"] } },
  { name: "trade-below-buy-line", path: `/market/${TOKEN}`, wallet: "connected", setup: (w) => market(w, { leverage: 18n * E17, zone: 2 }),
    expect: { texts: ["stat.mintClosed", "zone.buy"] } },
  { name: "trade-never-priced", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => market(w, { priceUpdatedAt: 0n, mintPriceFresh: false, redeemPriceFresh: false }),
    expect: { texts: ["stat.priceNever", "stat.mintClosed", "stat.redeemWaiting"] } },
  { name: "trade-price-hours", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => market(w, { priceUpdatedAt: w.now - 3n * 3_600n, mintPriceFresh: false }),
    expect: { texts: ["stat.priceAgeH", "stat.mintClosed"] } },
  { name: "trade-price-jump", path: `/market/${TOKEN}`, wallet: "connected", setup: (w) => market(w, { priceJumpPending: true }),
    expect: { texts: ["stat.priceJump", "stat.mintClosed", "stat.redeemWaiting"] } },
  { name: "trade-wrong-network", path: `/market/${TOKEN}`, wallet: "wrong-network",
    expect: { texts: ["stat.circulating"], enabled: [["wallet.switch", -1]], disabled: [["action.add", -1]] } },
  { name: "trade-not-found", path: `/market/${`0x${"99".repeat(18)}7777`}`, wallet: "guest",
    expect: { texts: ["load.notFound"], absent: ["load.retry"] } },
  { name: "me", path: "/me", wallet: "connected",
    expect: { texts: ["me.joined", "me.held", "me.created", "me.limit", "launch.withdrawable"] } },
  { name: "me-guest", path: "/me", wallet: "guest", expect: { texts: ["wallet.needed"], absentTexts: ["me.joined"] } },
  { name: "create", path: "/create", wallet: "connected",
    expect: { texts: ["create.title", "create.step5", "cost.totalBnb", "create.err.image", "floor.ok"], disabled: ["create.submit"] } },
  { name: "guide", path: "/guide", wallet: "guest", expect: { texts: ["guide.1.title", "guide.1.a", "guide.6.title"] } },
  { name: "not-found", path: "/nope/x", wallet: "guest", expect: { texts: ["notFound"], enabled: [["back.markets", -1]] } },
];

// ---------------------------------------------------------------------------------------------
// Flows (zh, H5): steps run in order, then the expectations and the recorded host calls are checked.
// Steps: { click: key | [key, n] }, { fill: [selector, n, text] }, { check: n } (n-th checkbox), { wait: ms }.
// `calls` lists [method, functionName?, args?] that must have been made; `noCalls` lists methods that must not.
// ---------------------------------------------------------------------------------------------
const AMOUNT = 'input[placeholder="0.0"]';
const DECIMAL = 'input[inputmode="decimal"]';
/** Minimum out the Mini App must send for a 1-token leverage add: the fresh quote less 0.5%. */
function addMinOut() {
  const w = makeWorld(0);
  const s = w.market.state;
  const amount = E18;
  const fee = (amount * 40n) / 10_000n;
  const out = ((amount - fee) * s.price) / s.nav;
  return ((out * 9_950n) / 10_000n).toString();
}

/** Fee line the Mini App must show for a 1-bStock dollar deposit: the lens fee in sUSD and its 0.1% rate. */
function depositFeeText() {
  const w = makeWorld(0);
  const [, fee] = lensOut(w, "quoteMintDollar", E18);
  const whole = fee / E18, frac = (fee % E18).toString().padStart(18, "0").slice(0, 4).replace(/0+$/, "");
  return `${whole}${frac ? `.${frac}` : ""} sUSD · `;
}

export const FLOWS = [
  { name: "trade-add", path: `/market/${TOKEN}`, wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, { click: ["action.add", -1] }, { check: 0 }, { click: "risk.continue" },
      { click: ["action.add", -1] }, { wait: 400 }],
    calls: [["simulateContract", "depositLeverage", [null, E18.toString(), addMinOut()]], ["writeContract", "depositLeverage"], ["waitForTx"]],
    noCalls: ["approveErc20"], expect: { texts: ["tx.success"] } },
  // Finding 0: while the quote for a new amount is loading (or failed), the old quote is not used.
  { name: "trade-stale-quote", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => { w.lens.hang.add((1000n * E18).toString()); },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, { fill: [AMOUNT, 0, "1000"] }, { wait: 300 }],
    expect: { disabled: [["action.add", -1]] }, noCalls: ["simulateContract", "approveErc20"] },
  { name: "trade-failed-quote", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => { w.lens.fail.add((1000n * E18).toString()); },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, { fill: [AMOUNT, 0, "1000"] }, { wait: 300 }],
    expect: { disabled: [["action.add", -1]] }, noCalls: ["simulateContract", "approveErc20"] },
  // Finding 20: a dollar deposit quotes the sUSD mint fee from the lens (amount in sUSD, rate fee / (out + fee)).
  { name: "trade-deposit-fee", path: `/market/${TOKEN}`, wallet: "connected",
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["fee.dollarMint"], raw: { present: [depositFeeText(), "0.1%"] }, enabled: [["action.deposit", -1]] },
    noCalls: ["simulateContract"] },
  // Finding 1: a blocked action shows its reason and sends no approval.
  { name: "trade-deposit-blocked", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => { w.lens.allowed.quoteMintDollar = false; w.allowance = 0n; },
    steps: [{ click: "tab.usd" }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["gate.blocked"], disabled: [["action.approve", -1]] }, noCalls: ["approveErc20", "simulateContract"] },
  { name: "trade-pair-short", path: `/market/${TOKEN}`, wallet: "connected",
    setup: (w) => { w.stability.depositOf = 0n; w.balances[SUSD.toLowerCase()] = 0n; },
    steps: [{ click: "tab.pair" }, { fill: [AMOUNT, 0, "10"] }, { wait: 300 }],
    expect: { texts: ["hint.pairSusd"], disabled: [["action.pairExit", -1]] }, noCalls: ["simulateContract"] },
  // Finding 8 (and the same cap on escrow and top-up): amounts over the manifest caps are refused before signing.
  { name: "create-value-cap", path: "/create", wallet: "connected",
    steps: [{ fill: [DECIMAL, 3, "200"] }, { wait: 200 }],
    expect: { texts: ["create.err.value"], disabled: ["create.submit"] } },
  { name: "escrow-approval-cap", path: `/launch/${L[0]}`, wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "200000"] }, { wait: 200 }],
    expect: { texts: ["cap.approval"] }, noCalls: ["approveErc20"] },
  { name: "launch-open", path: `/launch/${L[1]}`, wallet: "connected",
    steps: [{ click: "action.open" }, { wait: 300 }],
    calls: [["simulateContract", "open"], ["writeContract", "open"], ["waitForTx"]], expect: { texts: ["tx.success"] } },
  { name: "launch-claim-stake", path: `/launch/${L[2]}`, wallet: "connected",
    setup: (w) => at(w, 2, { me: { lev: 0n, usd: 100n * E18, withdrawable: 0n, tokens: 0n, stake: 100n * E18 } }),
    steps: [{ click: "action.claimLaunch" }, { wait: 300 }],
    calls: [["simulateContract", "settle", [ME]], ["writeContract", "settle"]], expect: { texts: ["tx.success"] } },
  { name: "wallet-rejected", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => { w.reject = true; },
    steps: [{ click: "action.open" }, { wait: 300 }], expect: { texts: ["tx.rejected"] } },
  // Finding 3: common reverts are explained in the user's language; unknown ones show the generic text, never the raw name.
  { name: "revert-mapped", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => { w.revert = "WrongStatus"; },
    steps: [{ click: "action.open" }, { wait: 300 }], expect: { texts: ["err.wrongStatus"], raw: { absent: ["WrongStatus"] } } },
  { name: "revert-unknown", path: `/launch/${L[1]}`, wallet: "connected", setup: (w) => { w.revert = "SomeNewError"; },
    steps: [{ click: "action.open" }, { wait: 300 }], expect: { texts: ["err.other"], raw: { absent: ["SomeNewError"] } } },
  { name: "route-trade", path: `/launch/${L[2]}`, wallet: "connected", steps: [{ click: "action.trade" }, { wait: 300 }],
    calls: [["push", `/market/${TOKEN}`]], expect: { texts: ["stat.circulating"] } },
];
