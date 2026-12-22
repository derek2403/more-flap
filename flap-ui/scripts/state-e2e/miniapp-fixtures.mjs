// Mock chain and state fixtures for the MORE Mini App state e2e (flap-ui/scripts/state-e2e.mjs), MORE v2.
//
// The module is bundled into the test page (the mock host reads the world from it) and imported by the
// Node runner (for names and expectations). It must stay plain JavaScript without browser or Node APIs.
//
// World reads are addressed by target: the fixed roots by ABI ("registry", "lens", "gateway", "marketFactory",
// "settlementVault", "coinFactory", "vaultFactory") and the resolved contracts by resolver handle ("coin-launcher",
// "coin-vault", "stock", "leverage-token", "dollar-token", "listed-stock", "market-coin", "stability-pool",
// "revenue-treasury") with the resolver argument, the branding root ("branding") and the creator directory ("directory"). IPFS texts come from `w.texts`
// (readText); IPFS images are served by the runner (a CID containing "broken" fails). Every read the component makes must be answered here; an unknown
// read throws, which the component shows as "Could not load" and the check then fails. Binance K-lines for the strategy backtest come from
// `w.klines` (SYNTHETIC test prices, see klineRows), keyed "<chainId>:<lower-case token>", with `w.klineFail` / `w.klineHang` /
// `w.klineRefuse` per key. The mock answers like the live endpoint: endTime-only pages, and "illegal parameter" for startTime.

const E18 = 10n ** 18n;
const E17 = 10n ** 17n;
const E16 = 10n ** 16n;
const addr = (byte) => `0x${byte.repeat(20)}`;

export const ME = addr("d4");
export const NATIVE = "0x0000000000000000000000000000000000000000";
/** Placeholder gateway of the manifest (0x...0a0001). */
export const GATEWAY = "0x00000000000000000000000000000000000a0001";
/** Placeholder market factory and settlement vault of the manifest (0x...0a0006, 0x...0a0007). */
export const FACTORY = "0x00000000000000000000000000000000000a0006";
export const SETTLEMENT = "0x00000000000000000000000000000000000a0007";
/** Placeholder revenue distributor of the manifest (0x...0a0008); the Treasury names it while rebates are on. */
export const REVENUE = "0x00000000000000000000000000000000000a0008";
/** Component.tsx LIST_MAX: the newest markets the lists read. */
export const LIST_MAX = 400;
export const COIN = `0x${"c3".repeat(18)}7777`;
const USDT = addr("a9");
export const LAUNCHER = addr("a1");
export const VAULT = addr("a2");
export const MAX_AGE = (1n << 256n) - 1n;
/** The plain coin stake (MarketFactory.launchStake); the bond adds SLOT_STEP_BPS per other open market of the stock. */
export const STAKE = 1_000_000n * E18;
const SLOT_STEP_BPS = 2_500n;
/** MarketRegistry.MAX_ACTIVE. */
export const MAX_ACTIVE = 16;
const OTHER = addr("e7");
export { OTHER };

// ---- market branding: CIDs (valid for IMarketBranding and for the runtime's IpfsImage/IpfsText) and a sample record ----
const cidOf = (word) => `bafkrei${word}${"a".repeat(53 - word.length)}`;
export const LOGO_CID = cidOf("logo");
export const BANNER_CID = cidOf("banner");
export const BROKEN_CID = cidOf("broken");
export const DESC_CID = cidOf("desc");
export const STRAT_CID = cidOf("strat");
/** What the mock uploads return: one image CID, and a new text CID per uploadText call (n = 1, 2, ...). */
export const UPLOADED_IMAGE = cidOf("upimage");
export const uploadedTextCid = (n) => cidOf(`uptext${String.fromCharCode(97 + n)}`);
export const BRAND_NAME = "Steady NVDA Range";
const DESC_TEXT = "Steady NVDA exposure between 1.85x and 2.1x.";
const STRAT_TEXT = "The range is narrow, so the pool trades only on larger moves.";
export const SAMPLE_BRAND = { name: BRAND_NAME, logo: LOGO_CID, banner: BANNER_CID, description: DESC_CID, strategy: STRAT_CID,
  links: ["https://example.org/steady", "https://example.org/strategy"], risk: 3 };
// ---- creator directory: an empty profile and never-reported figures (what ICreatorDirectory returns for an unknown wallet) ----
const NO_RETURN = -2_147_483_648;
const NO_DRAWDOWN = 4_294_967_295;
/** The badge verifier the timelock appointed in the default world. */
export const VERIFIER = addr("e5");
/** Two wallets that run no market: they are in the directory only because of a profile or a report. */
export const ALPHA = addr("a5");
export const BETA = addr("a6");
export const AVATAR_CID = cidOf("avatar");
export const BIO_CID = cidOf("bio");
export const PROFILE_BIO = "I run steady NVDA ranges and explain every change.";
const EMPTY_PROFILE = { username: "", avatar: "", bio: "", updatedAt: 0n, verifiedAt: 0n, verified: false, hidden: false };
const EMPTY_CREATOR = { asOf: 0n, created: 0, operated: 0, live: 0, survivalEligible: 0, survived: 0, traders: 0, traders30d: 0, maxDrawdownBps: 0,
  return30d: 0, return90d: 0, return365d: 0, returnAll: 0, volumeUsd: 0n, volume30dUsd: 0n };
const EMPTY_POOL = { asOf: 0n, firstSampleAt: 0n, openedAt: 0n, settledAt: 0n, originalCreator: "0x0000000000000000000000000000000000000000", samples: 0,
  traders: 0, traders30d: 0, maxDrawdownBps: 0, return7d: 0, return30d: 0, return90d: 0, return365d: 0, returnAll: 0, volumeUsd: 0n, volume30dUsd: 0n };
const EMPTY_RECORD = { branding: { name: "", logo: "", banner: "", description: "", strategy: "", links: [], risk: 0 }, author: NATIVE, updatedAt: 0n,
  version: 0, current: false, hidden: false };

/** Two markets: NVDA at 2x (the one the market page tests use) and TSLA at 1.5x. */
const MARKETS = [
  { symbol: "mNVDAB", x: "xNVDA", tier: 1, stock: addr("b2"), pool: addr("f1"), xToken: addr("f2"), susd: addr("f3") },
  { symbol: "mTSLAB", x: "xTSLA", tier: 0, stock: addr("b3"), pool: addr("f4"), xToken: addr("f5"), susd: addr("f6") },
];
export const POOL = MARKETS[0].pool;
export const POOL2 = MARKETS[1].pool;
export const STOCK = MARKETS[0].stock;
export const XTOKEN = MARKETS[0].xToken;
/** Stocks of the listing: the two with markets, one free, one delisted. */
const STOCKS = [
  { stock: MARKETS[0].stock, symbol: "mNVDAB", listed: true },
  { stock: MARKETS[1].stock, symbol: "mTSLAB", listed: true },
  { stock: addr("b4"), symbol: "mAAPLB", listed: true },
  { stock: addr("b5"), symbol: "mOLDB", listed: false },
];
export const FREE_STOCK = STOCKS[2].stock;

// ---- Strategy backtest: Binance K-lines (SYNTHETIC prices, tests only) ----
export const klineKey = (chainId, token) => `${chainId}:${String(token).toLowerCase()}`;
export const INTERVAL_MS = { "15m": 900_000, "1h": 3_600_000, "4h": 14_400_000, "12h": 43_200_000 };
const DAY_MS = 86_400_000;
/** A smooth synthetic price path: base x (1 + amp x sin(2 pi t / period)), with optional gaps, a late start, a stale end and a crash. */
export const SWING = { base: 130, amp: 0.25, periodDays: 6 };
const priceOf = (spec, ms, nowMs) => {
  const crash = spec.crash && ms >= nowMs - spec.crash.daysAgo * DAY_MS ? spec.crash.factor : 1;
  return spec.base * (1 + spec.amp * Math.sin((2 * Math.PI * ms) / (spec.periodDays * DAY_MS))) * crash;
};
/** K-line rows [openMs, open, high, low, close, "0", closeMs] of `spec` for one read, as the live endpoint returns them: the
 * `limit` bars up to the one containing `endTime` (the bar still in progress included), ascending, each closing exactly when
 * the next opens. `spec.dupes` repeats that many bars once more, every other repeat with a different close. */
export function klineRows(spec, endTime, limit, intervalMs, nowMs) {
  const rows = [];
  const lastOpen = Math.floor(Math.min(endTime ?? nowMs, nowMs) / intervalMs) * intervalMs;
  for (let open = lastOpen - (limit - 1) * intervalMs; open <= lastOpen; open += intervalMs) {
    const daysAgo = (nowMs - open) / DAY_MS;
    if (spec.lateDays !== undefined && daysAgo > spec.lateDays) continue;
    if (spec.staleDays !== undefined && daysAgo < spec.staleDays) continue;
    if (spec.gap && daysAgo <= spec.gap[0] && daysAgo >= spec.gap[1]) continue;
    const o = priceOf(spec, open, nowMs), c = priceOf(spec, open + intervalMs, nowMs);
    const f = (v) => v.toFixed(6);
    rows.push([open, f(o), f(Math.max(o, c)), f(Math.min(o, c)), f(c), "0", open + intervalMs]);
  }
  for (let i = 0; i < (spec.dupes ?? 0) && i + 1 < rows.length; i++) {
    const r = rows[i + 1];
    rows.push(i % 2 ? [...r.slice(0, 4), (Number(r[4]) * 1.01).toFixed(6), ...r.slice(5)] : [...r]);
  }
  return rows;
}
/** The error the template SDK throws when Binance answers with a code other than 000000 (as the live endpoint does for a
 * query with startTime and endTime together: 000002, "illegal parameter"). */
export const klineRefusal = (code) => new Error(`Binance token K-lines returned API code ${code}.`);
/** RiskConfig.config fields the backtest reads (testnet deploy values, a V3 route at 0.25%). */
const RISK_CONFIG = { feed: addr("ec"), feedDecimals: 18, uiScaled: false, listed: true, mintMaxAge: 120, redeemMaxAge: 86_400, maxStepBps: 1_500,
  stepWindow: 3_600, confirmDelay: 900, staleSpreadPerHourBps: 50, maxStaleSpreadBps: 500, ceilingTarget: 21n * E17, ceilingFrom: 21n * E17,
  ceilingSetAt: 0n, spDiscountBps: 100, spWithdrawDelay: 0, maxSlippageBps: 100, dexCooldown: 300, reserveAsset: USDT, dexKind: 1,
  dexRouter: addr("eb"), dexMid: NATIVE, dexFee1: 2_500, dexFee2: 0, maxMarketValueUsd: 1_000_000n * E18, maxDexChunkUsd: 5_000n * E18 };
/** Treasury.fees (the default schedule). */
const FEE_SCHEDULE = { mintStakerBps: 30, mintTreasuryBps: 10, redeemStakerBps: 30, redeemTreasuryBps: 10, dollarMintFeeBps: 10,
  dollarRedeemFeeBps: 10, fundingTreasuryBps: 1_000, launchFeeBps: 100, taxMoreBps: 0, taxStakerBps: 8_000, taxCushionBps: 2_000,
  fundingAtBuy: 15n * E16, fundingAtTarget: 8n * E16, fundingAtSell: 2n * E16 };

function marketOf(spec) {
  return {
    ...spec,
    gates: { mint: true, redeemX: true },
    // MarketLens.depositStatus per deposit kind: 0 open, 1 paused, 2 closing, 3 settled, 4 price too old, 5 no room, 6 not seeded.
    depStatus: { dollar: 0, leverage: 0 },
    // MarketFactory.marketInfo (state 1 live) and closeStatus of a live market opened by someone else.
    info: { creator: OTHER, state: 1, reason: 0, stake: STAKE, stock: spec.stock, tier: spec.tier, closingAt: 0n, settleAfter: 0n,
      inactiveSince: 0n, underbackedSince: 0n },
    cs: { state: 1, canRequestClose: true, inactiveNow: false, inactiveReady: false, delisted: false, stale: false, underbackedNow: false,
      brokenReady: false, canTakeOver: false, canSettle: false, settleAfter: 0n, valueUsd: 180_000n * E18, dollarSupply: 90_000n * E18, priceAge: 30n },
    view: {
      stock: spec.stock, tier: spec.tier, leverageOpen: true, price: 180n * E18, priceAge: 30n, collateral: 1_000n * E18,
      dollarSupply: 90_000n * E18, leverageSupply: 7_200n * E18, nav: 125n * E17, leverage: 2n * E18, backing: 2n * E18,
      strength: 0, buyTarget: 2n * E18, sellTarget: 2n * E18, effBand: { buy: spec.tier === 1 ? 185n * E16 : 135n * E16, target: spec.tier === 1 ? 2n * E18 : 15n * E17, sell: spec.tier === 1 ? 21n * E17 : 16n * E17 }, fundingRate: 15n * E16,
      dollarMintRoom: 20n * E18, leverageMintRoom: 150n * E18, totalStaked: 80_000n * E18,
      // Stream rates are WAD-scaled tokens per second: wei per second x 1e18.
      dollarRewardRate: 10n ** 14n * E18, stockRewardRate: 10n ** 12n * E18, extraRewardRate: 6n * E18 * E18,
      extraRewardToken: COIN, mintsPaused: false, zone: 0, settled: false, rebalanceable: false,
    },
    acct: {
      leverageBalance: 40n * E18, leverageValueUsd: 500n * E18, dollarBalance: 200n * E18, stake: 1_000n * E18,
      pendingReward: 15n * E18, pendingStock: 2n * E17, pendingExtra: 3n * E18, operatorBlocked: false,
    },
  };
}

function saleOf(now) {
  return {
    state: 0, lotsSold: 400n, lotCount: 1_250n, lotPrice: 1n * E16, maxLotsPerWallet: 0n, deadline: now + 2n * 86_400n,
    launchDeadline: now + 5n * 86_400n, tokensPerLot: 80_000n * E18, raise: 125n * E17, coin: NATIVE, launchable: false,
  };
}

/** A fresh world: two markets, a coin sale in progress, a funded test wallet. */
export function makeWorld(nowSeconds) {
  const now = BigInt(nowSeconds);
  const reserve = 700_000_000n * E18;
  const rate = reserve / (4n * 365n * 86_400n);
  const markets = MARKETS.map((m) => marketOf(m));
  markets[1].info.creator = ME; // the test wallet opened the TSLA market
  return {
    now,
    markets,
    started: true,
    sale: saleOf(now),
    mine: { lots: 5n, claimed: false, claimable: 0n, refundable: 0n },
    launchedCoin: false,
    reward: { reserve, rate, start: now - 86_400n, end: now + 1_000n * 86_400n, lastDrip: now - 3_600n, markets: [POOL, POOL2],
      weightsBps: [6_000, 4_000], releasable: rate * 3_600n },
    balances: Object.fromEntries([[STOCK.toLowerCase(), 50n * E18], [STOCKS[1].stock.toLowerCase(), 50n * E18],
      [FREE_STOCK.toLowerCase(), 50n * E18], [COIN.toLowerCase(), 5n * STAKE]]),
    bnb: 5n * E18,
    symbols: Object.fromEntries([...MARKETS.flatMap((m) => [[m.stock.toLowerCase(), m.symbol], [m.xToken.toLowerCase(), m.x],
      [m.susd.toLowerCase(), "sUSD"]]), [COIN.toLowerCase(), "MORE"], [FREE_STOCK.toLowerCase(), "mAAPLB"], [USDT.toLowerCase(), "USDT"]]),
    decimals: { [USDT.toLowerCase()]: 6 },
    // Stocks of the RiskConfig list, a fresh market opened through createMarket, and the settled books by pool.
    stocks: STOCKS.map((x) => ({ ...x })),
    opened: {},
    settlements: {},
    settings: { launchStake: STAKE, closeNotice: 7n * 86_400n, brokenNotice: 86_400n, inactiveValueUsd: 1_000n * E18,
      inactivePeriod: 14n * 86_400n, staleFeedPeriod: 14n * 86_400n, underbackedPeriod: 86_400n },
    // StabilityPool withdrawal delay (0 = none) and the caller's pending request.
    delay: { delay: 0n, amount: 0n, readyAt: 0n },
    owed: 0n,
    allowance: 10n ** 30n,
    allowed: {},
    lens: { allowed: {}, hang: new Set(), fail: new Set() },
    hangAll: false,
    failAll: false,
    // MarketBranding records by pool, IPFS texts by CID, and the CIDs whose text read fails.
    brandings: {},
    texts: { [DESC_CID]: DESC_TEXT, [STRAT_CID]: STRAT_TEXT, [BIO_CID]: PROFILE_BIO },
    textFail: new Set(),
    // CreatorDirectory: profiles, reported figures (by wallet and by pool), the directory's list and reserved names.
    profiles: {},
    creatorStats: {},
    poolStats: {},
    directory: [],
    reserved: new Set(),
    // Strategy backtest: K-line specs by "<chainId>:<token>" (the first stock has history by default), and per-key failures:
    // a thrown network error, a read that never answers, and Binance refusing the token (an API code).
    klines: { [klineKey(97, STOCK)]: SWING },
    klineFail: new Set(),
    klineHang: new Set(),
    klineRefuse: new Set(),
  };
}

/** What setProfile (args [username, avatar, bio]) or clearProfile (null) leaves in the directory. A new name drops the badge. */
export function writeProfile(w, account, args) {
  const key = account.toLowerCase();
  if (!args) { delete w.profiles[key]; return; }
  const prev = w.profiles[key] ?? EMPTY_PROFILE;
  const keep = prev.username === args[0];
  w.profiles[key] = { username: args[0], avatar: args[1], bio: args[2], updatedAt: w.now, verifiedAt: keep ? prev.verifiedAt : 0n,
    verified: keep && prev.verified, hidden: prev.hidden };
  if (!w.directory.some((a) => a.toLowerCase() === key)) w.directory.push(account);
}

/** sdk.readIpfsText / the runtime reader: the stored text, or a failure. */
export function readText(w, cid) {
  if (w.textFail.has(cid) || w.texts[cid] === undefined) return Promise.reject(new Error("mock: ipfs text unavailable"));
  return new Promise((resolve) => { setTimeout(() => resolve(w.texts[cid]), 20); });
}

const marketAt = (w, pool) => w.markets.find((m) => m.pool.toLowerCase() === String(pool).toLowerCase());
/** MarketRegistry.activeCount: the unsettled markets of `stock`, plus `w.activeExtra[stock]` more (markets not in the list). */
export const activeOf = (w, stock) => w.markets.filter((m) => m.stock.toLowerCase() === String(stock).toLowerCase() && (m.info.state === 1 || m.info.state === 2)).length
  + (w.activeExtra?.[String(stock).toLowerCase()] ?? 0);
/** MarketFactory._bond: launchStake x (1 + 25% per open market of the stock other than `own` of them). */
export const bondOf = (w, stock, own = 0) => {
  const n = Math.max(activeOf(w, stock) - own, 0);
  return (w.settings.launchStake * (10_000n + SLOT_STEP_BPS * BigInt(n))) / 10_000n;
};
const NOTICE_WINDOW = 7n * 86_400n;
/** MarketLens.feeNoticeStatus from the world's notice: [status, fee, staker, effectiveAt, expiresAt]. */
function noticeStatusOf(w) {
  const [fee, at] = w.notice ?? [0, 0n];
  if (at === 0n) return [0, 0, 0, 0n, 0n];
  const expires = at + NOTICE_WINDOW;
  const status = w.now > expires ? 3 : w.noticeInvalid ? 4 : w.now < at ? 1 : 2;
  return [status, fee, w.pendingStaker ?? 0, at, expires];
}

const DOLLAR_MINT_FEE_BPS = 10n;
/** Lens quote results (without the gate and age fields) for a market and amount. */
export function lensOut(w, pool, fn, amount) {
  const v = marketAt(w, pool).view;
  if (fn === "quoteLeverageAfterMintLeverage") {
    // Leverage after the deposit: exposure over equity, fee taken, sUSD supply unchanged.
    const net = amount - (amount * 40n) / 10_000n;
    return [(((v.collateral + net) * v.price) / E18 * E18) / ((v.nav * v.leverageSupply) / E18 + (net * v.price) / E18)];
  }
  if (fn === "quoteLeverageAfterMintDollar") {
    const gross = (amount * v.price) / E18; const out = gross - (gross * DOLLAR_MINT_FEE_BPS + 9_999n) / 10_000n;
    return [(((v.collateral + amount) * v.price) / E18 * E18) / ((v.nav * v.leverageSupply) / E18 + (amount * v.price) / E18 - out)];
  }
  if (fn === "quoteMintLeverage") { const fee = (amount * 40n) / 10_000n; return [((amount - fee) * v.price) / v.nav, fee]; }
  if (fn === "quoteRedeemLeverage") { const gross = (amount * v.nav) / v.price; const fee = (gross * 40n) / 10_000n; return [gross - fee, fee]; }
  // sUSD mint fee: 10 bps of the gross sUSD, rounded up as LeveragePool does (sOut is net of it).
  if (fn === "quoteMintDollar") { const gross = (amount * v.price) / E18; const fee = (gross * DOLLAR_MINT_FEE_BPS + 9_999n) / 10_000n; return [gross - fee, fee]; }
  if (fn === "quoteRedeemDollar") return [(amount * E18) / v.price, 0n];
  if (fn === "quoteRedeemPair") return [(amount * v.dollarSupply) / v.leverageSupply, (amount * v.collateral) / v.leverageSupply, 0n, 0n];
  return [0n];
}

/** Answers one read. `target` is a root name or a resolver id; `key` is the resolver argument. */
export function read(w, target, key, fn, args = []) {
  if (target === "revenue" && fn === "membership") return [w.member ?? 0n,0n];
  if (target === "revenue" && fn === "discountPercent") return w.member ? 5 : 0;
  if (target === "revenue" && fn === "rebateRate") return w.member ? 50n : 0n;
  if (target === "revenue" && fn === "claimable") {
    return String(args[1]).toLowerCase() === String(w.commissionStock ?? w.markets[0]?.stock).toLowerCase() ? (w.commission ?? 0n) : 0n;
  }
  if (target === "risk-config" && fn === "config") {
    if (w.riskFail) throw new Error("mock: risk config read failed");
    return RISK_CONFIG;
  }
  if (target === "revenue-treasury" && fn === "fees") {
    if (w.feesFail) throw new Error("mock: treasury read failed");
    return FEE_SCHEDULE;
  }
  if (target === "revenue-treasury" && fn === "revenueDistributor") {
    if (w.treasuryFail) throw new Error("mock: treasury read failed");
    return w.revenueOff ? OTHER : REVENUE;
  }
  if (target === "branding") {
    if (w.brandFail) throw new Error("mock: branding read failed");
    const recordOf = (pool) => w.brandings[String(pool).toLowerCase()] ?? EMPTY_RECORD;
    if (fn === "factory") return w.brandFactory ?? FACTORY;
    // validate(): the entry turns w.validateRevert into revert data before this read.
    if (fn === "validate") return undefined;
    if (w.brandRecFail) throw new Error("mock: branding record read failed");
    if (fn === "brandingOf") return recordOf(args[0]);
    if (fn === "brandingsOf") return args[0].map(recordOf);
  }
  if (target === "directory") {
    if (w.dirFail) throw new Error("mock: directory read failed");
    const profileOf = (a) => w.profiles[String(a).toLowerCase()] ?? EMPTY_PROFILE;
    const creatorOf = (a) => w.creatorStats[String(a).toLowerCase()] ?? EMPTY_CREATOR;
    if (fn === "STATS_VERSION") return w.statsVersion ?? 1;
    if (fn === "verifier") return w.verifier ?? VERIFIER;
    if (fn === "profileOf") return profileOf(args[0]);
    if (fn === "profilesOf") return args[0].map(profileOf);
    if (fn === "ownerOfUsername") return Object.entries(w.profiles).find(([, p]) => p.username === args[0])?.[0] ?? NATIVE;
    if (fn === "isReserved") return w.reserved.has(args[0]);
    if (fn === "creatorCount") return BigInt(w.directory.length);
    if (fn === "creatorsPage") return w.directory.slice(Number(args[0]), Number(args[0]) + Number(args[1]));
    if (w.statsFail) throw new Error("mock: statistics read failed");
    if (fn === "creatorStats") return creatorOf(args[0]);
    if (fn === "creatorStatsOf") return args[0].map(creatorOf);
    if (fn === "poolStatsOf") return args[0].map((p) => w.poolStats[String(p).toLowerCase()] ?? EMPTY_POOL);
  }
  if (target === "registry") {
    if (fn === "tradeFee") return w.fees?.[String(args[0]).toLowerCase()] ?? (w.custom ? [15, 13] : [30, 10]);
    if (fn === "creatorFee") return w.custom ? [true, 3] : [false, 0];
    if (fn === "marketCount") { if (w.countFail) throw new Error("mock: registry read failed"); return BigInt(w.markets.length); }
    if (fn === "activeCount") { if (w.activeFail) throw new Error("mock: registry read failed"); return BigInt(activeOf(w, args[0])); }
    if (fn === "MAX_ACTIVE") { if (w.maxActiveFail) throw new Error("mock: registry read failed"); return BigInt(MAX_ACTIVE); }
    if (fn === "poolAt") return w.markets[Number(args[0])].pool;
    if (fn === "poolOf") return marketAt(w, args[0])?.pool ?? NATIVE;
  }
  if (target === "lens" && fn === "feeNoticeStatus") {
    if (w.noticeStatusFail) throw new Error("mock: lens read failed");
    return noticeStatusOf(w);
  }
  if (target === "lens") {
    const m = marketAt(w, args[0]);
    if (!m) throw new Error(`mock: lens read of an unknown pool ${args[0]}`);
    if (fn === "marketView") return m.view;
    if (fn === "accountView") {
      return String(args[1]).toLowerCase() === ME.toLowerCase() ? m.acct : { ...m.acct, leverageBalance: 0n, dollarBalance: 0n, stake: 0n };
    }
    if (fn === "depositStatus") return m.depStatus[args[1] ? "dollar" : "leverage"];
    const [a, b, c, d] = lensOut(w, m.pool, fn, BigInt(args[1]));
    if (fn === "quoteLeverageAfterMintLeverage" || fn === "quoteLeverageAfterMintDollar") return a;
    const age = m.view.priceAge;
    const mint = m.gates.mint && w.lens.allowed[fn] !== false;
    if (fn === "quoteMintLeverage") return [a, b, mint, age];
    if (fn === "quoteMintDollar") return [a, mint, age, b];
    if (fn === "quoteRedeemLeverage") return [a, b, 0n, m.gates.redeemX && w.lens.allowed[fn] !== false, age];
    if (fn === "quoteRedeemDollar") return [a, b, age];
    if (fn === "quoteRedeemPair") return [a, b, c, d];
  }
  if (target === "gateway") {
    if (fn === "stockCount") return BigInt(w.stocks.length);
    if (fn === "stockAt") return w.stocks[Number(args[0])].stock;
    if (fn === "stockListed") return w.stocks.find((x) => x.stock.toLowerCase() === String(args[0]).toLowerCase())?.listed ?? false;
  }
  if (target === "marketFactory") {
    if (fn === "coin") return COIN;
    if (fn === "stakeFor") { if (w.stakeFail) throw new Error("mock: factory read failed"); return bondOf(w, args[0]); }
    if (fn === "takeOverStake") { if (w.takeOverFail) throw new Error("mock: factory read failed"); return bondOf(w, marketAt(w, args[0]).stock, 1); }
    if (fn in w.settings) return w.settings[fn];
    if (fn === "owed") return w.owed;
    if (fn === "openingInfo") return [180n * E18, w.capacity ?? 1000000n * E18, w.ceiling ?? 21n * E17];
    if (fn === "pendingStaker") return w.pendingStaker ?? 0;
    if (fn === "feeNotice") return w.notice ?? [0, 0n];
    if (fn === "marketInfo") return (marketAt(w, args[0]) ?? { info: { creator: NATIVE, state: 0, reason: 0, stake: 0n, stock: NATIVE, tier: 0, closingAt: 0n,
      settleAfter: 0n, inactiveSince: 0n, underbackedSince: 0n } }).info;
    if (fn === "closeStatus") return marketAt(w, args[0]).cs;
    if (fn === "lastCreated") return w.created ?? NATIVE;
    if (fn === "marketOf") {
      const [stock, tier] = [String(args[0]).toLowerCase(), Number(args[1])];
      const hit = w.markets.find((m) => m.stock.toLowerCase() === stock && m.tier === tier && m.info.state !== 3);
      return w.opened[`${stock}:${tier}`] ?? hit?.pool ?? NATIVE;
    }
  }
  if (target === "settlementVault") {
    const book = w.settlements[String(args[0]).toLowerCase()];
    if (fn === "settlementOf") return book ?? { settled: false };
    if (fn === "quoteClaim") {
      if (!book) throw new Error("mock: NotSettled");
      const [sIn, xIn] = [BigInt(args[1]), BigInt(args[2])];
      return [(sIn * book.dollarStock) / book.dollarSupply + (xIn * book.leverageStock) / book.leverageSupply,
        (sIn * book.dollarReserve) / book.dollarSupply + (xIn * book.leverageReserve) / book.leverageSupply];
    }
  }
  if (target === "stability-pool") {
    if (fn === "campaign") return w.campaign ?? [ME, 0n, 0n, 0n, 0n];
    if (fn === "unusedCampaign") return w.refund ?? 0n;
    if (fn === "withdrawDelay") return w.delay.delay;
    if (fn === "withdrawRequests") return [w.delay.amount, w.delay.readyAt];
  }
  if (target === "coinFactory") {
    if (fn === "launcher") return w.started ? LAUNCHER : NATIVE;
    if (fn === "coin") return w.launchedCoin ? COIN : NATIVE;
  }
  if (target === "vaultFactory" && fn === "vaultOf") return w.launchedCoin ? VAULT : NATIVE;
  if (target === "coin-launcher") {
    if (fn === "saleInfo") return w.sale;
    if (fn === "accountInfo") return w.mine;
  }
  if (target === "coin-vault" && fn === "rewardInfo") return w.reward;
  if (["stock", "leverage-token", "dollar-token", "listed-stock", "market-coin"].includes(target) && fn === "allowance") return w.allowed[target] ?? w.allowance;
  throw new Error(`mock: no read ${target}.${fn}`);
}

/** Address a resolver handle stands for. */
export function resolve(w, id, args) {
  if (w.resolveFail?.has(id)) throw new Error(`mock: resolver ${id} failed`);
  if (id === "coin-launcher") return LAUNCHER;
  if (id === "coin-vault") return VAULT;
  if (id === "market-coin") return COIN;
  if (id === "stability-pool") return addr("e1");
  if (id === "revenue-treasury") return addr("e9");
  if (id === "risk-config") return addr("ea");
  if (id === "listed-stock") return w.stocks[Number(args[0])].stock;
  const m = marketAt(w, args[0]);
  if (!m) throw new Error(`mock: no market ${args[0]}`);
  if (id === "stock") return m.stock;
  if (id === "leverage-token") return m.xToken;
  if (id === "dollar-token") return m.susd;
  throw new Error(`mock: no resolver ${id}`);
}

// ---------------------------------------------------------------------------------------------
// States. `setup(world)` changes the fresh world; `wallet` is "guest", "connected" or "wrong-network".
// Expectations use i18n keys: `texts` must be visible, `absentTexts` must not; `enabled` / `disabled`
// buttons must exist in that state (a [key, n] pair picks the n-th match, -1 the last); `absent` buttons
// must not exist; `selectors` are CSS selectors that must match.
// ---------------------------------------------------------------------------------------------
const view = (w, patch, i = 0) => Object.assign(w.markets[i].view, patch);
const launched = (w) => {
  w.launchedCoin = true;
  w.sale = { ...w.sale, state: 1, lotsSold: w.sale.lotCount, coin: COIN };
  w.mine = { lots: 5n, claimed: false, claimable: 5n * w.sale.tokensPerLot, refundable: 0n };
};
const soldOut = (w) => { w.sale = { ...w.sale, lotsSold: w.sale.lotCount, launchable: true }; };
const failed = (w, state = 2) => {
  w.sale = { ...w.sale, state, deadline: w.now - 3_600n };
  w.mine = { lots: 5n, claimed: false, claimable: 0n, refundable: 5n * w.sale.lotPrice };
};
/** Deposits closed on market 0; `status` is the lens's named reason (4 price too old, 1 paused). */
const closed = (w, patch = {}, status = 4) => {
  w.markets[0].gates.mint = false;
  w.markets[0].depStatus = { dollar: status, leverage: status };
  view(w, patch);
};
const MARKET = `/market/${POOL}`;
const DAYS = 86_400n;
const me = (w) => { w.markets[0].info.creator = ME; };
/** Market 0 closing: reason 1 creator, 2 inactive, 3 broken, 4 emergency. Deposits are off at the registry. */
const closing = (w, reason = 1, ready = false) => {
  const m = w.markets[0];
  const settleAfter = ready ? w.now - 60n : w.now + 7n * DAYS;
  m.info = { ...m.info, state: 2, reason, closingAt: w.now - 3_600n, settleAfter };
  m.cs = { ...m.cs, state: 2, canRequestClose: false, canTakeOver: reason === 1 || reason === 2, canSettle: ready, settleAfter };
  m.gates.mint = false;
  m.depStatus = { dollar: 2, leverage: 2 };
  view(w, { mintsPaused: true });
};
/** Market 0 settled at 180: 1,000 stock split 500 to the sUSD side and 500 to the leverage side (90,000 sUSD, 7,200 xSTOCK). */
const settled = (w, book = {}) => {
  const m = w.markets[0];
  m.info = { ...m.info, state: 3, reason: 1, stake: 0n };
  m.cs = { ...m.cs, state: 3, canRequestClose: false };
  m.depStatus = { dollar: 3, leverage: 3 };
  view(w, { settled: true, collateral: 0n, leverage: 0n, nav: 0n, backing: 0n, dollarMintRoom: 0n, leverageMintRoom: 0n, mintsPaused: true,
    dollarRewardRate: 0n, stockRewardRate: 0n, extraRewardRate: 0n });
  w.settlements[m.pool.toLowerCase()] = { settled: true, stock: m.stock, reserveAsset: NATIVE, dollarToken: m.susd, leverageToken: m.xToken,
    reserveScale: 1n, price: 180n * E18, collateral: 1_000n * E18, reserve: 0n, dollarSupply: 90_000n * E18, leverageSupply: 7_200n * E18,
    dollarStock: 500n * E18, dollarReserve: 0n, leverageStock: 500n * E18, leverageReserve: 0n, dollarClaimed: 0n, leverageClaimed: 0n, ...book };
};
const delay = (w, patch) => { w.delay = { delay: 3_600n, amount: 0n, readyAt: 0n, ...patch }; };
/** The registry address of the n-th extra market (1-based). */
const extraAddr = (prefix, n) => `0x${prefix.repeat(18)}${n.toString(16).padStart(4, "0")}`;
/** Registry index of a market of `many` whose page is not the first: the lists read newest first, 50 at a time. */
const DEEP = 5;
/**
 * Appends `n` live TSLA markets (no position of the test wallet) after the two base markets, so the registry has
 * 2 + n entries. The newest one has its own stock symbol (mNEWB) and the market at index DEEP (mHELDB) is one the
 * test wallet holds, with a commission to claim, when `held` is set.
 */
const many = (w, n, held = false) => {
  for (let i = 1; i <= n; i++) {
    const spec = { ...MARKETS[1], pool: extraAddr("7a", i), xToken: extraAddr("7b", i), susd: extraAddr("7c", i) };
    const m = marketOf(spec);
    m.acct = { ...m.acct, leverageBalance: 0n, leverageValueUsd: 0n, dollarBalance: 0n, stake: 0n, pendingReward: 0n, pendingStock: 0n, pendingExtra: 0n };
    w.markets.push(m);
  }
  const newest = w.markets[w.markets.length - 1];
  newest.stock = addr("b6"); newest.view.stock = newest.stock;
  w.symbols[newest.stock.toLowerCase()] = "mNEWB";
  if (held) {
    const deep = w.markets[DEEP];
    deep.stock = addr("b7"); deep.view.stock = deep.stock;
    w.symbols[deep.stock.toLowerCase()] = "mHELDB";
    deep.acct = { ...deep.acct, leverageBalance: 3n * E18, leverageValueUsd: 40n * E18 };
    w.commissionStock = deep.stock;
    w.commission = 2n * E18;
    // The two base markets hold nothing, so the only position is on a later page.
    for (const m of w.markets.slice(0, 2)) Object.assign(m.acct, { leverageBalance: 0n, dollarBalance: 0n, stake: 0n, pendingReward: 0n, pendingStock: 0n, pendingExtra: 0n });
  }
};
/** All pages of a long list have loaded (the mock answers each read after about 15 ms). */
const ALL_PAGES = { wait: 1_500 };
/** One more open market of `stock` that the lists do not show (it raises the bond and the open-market count). */
const moreActive = (w, stock = STOCK, n = 1) => { w.activeExtra = { ...(w.activeExtra ?? {}), [stock.toLowerCase()]: (w.activeExtra?.[stock.toLowerCase()] ?? 0) + n }; };
/** The bond shown as text (fmt with 2 decimals, whole MORE here). */
const moreText = (wei) => `${(wei / E18).toLocaleString("en-US")} MORE`;
/** NVDA's bond in the default world: its own live market is open, so opening another locks 1.25 x the plain stake. */
const NVDA_BOND = (STAKE * 12_500n) / 10_000n;
/** A creator with custom fees and an announced change to 0.05% creator / 0.16% staker fees. */
const notice = (w, at) => { w.custom = true; me(w); w.notice = [5, at]; w.pendingStaker = 16; };
/** A running creator-funded campaign: 300,000 MORE over 30 days, one day in. */
const campaign = (w, sponsor = ME) => { w.campaign = [sponsor, 300_000n * E18, w.now - DAYS, w.now + 29n * DAYS, 0n]; };
/** Market i branded by its current creator (current, not hidden); `rec` overrides record fields (hidden, current, author). */
const branded = (w, i = 0, patch = {}, rec = {}) => {
  const m = w.markets[i];
  w.brandings[m.pool.toLowerCase()] = { branding: { ...SAMPLE_BRAND, ...patch }, author: m.info.creator, updatedAt: w.now - 3_600n, version: 1,
    current: true, hidden: false, ...rec };
};
/** The longest branding the contract accepts (48-byte name, four 128-byte links) and a 22,000-character description. */
const LONG_CID = cidOf("long");
const longBrand = (w) => {
  w.texts[LONG_CID] = "A long creator text without much structure. ".repeat(500);
  branded(w, 0, { name: "W".repeat(48), description: LONG_CID, links: [1, 2, 3, 4].map((n) => `https://example.org/${String(n).repeat(108)}`) });
};
const EDITOR = `${MARKET}/branding`;
const NAME = 'input[data-brand-field="name"]';
const DESC = 'textarea[data-brand-field="description"]';
const LINK = 'input[data-brand-field="link"]';
const FILE = 'input[type="file"]';
const PNG_FILE = { name: "logo.png", mimeType: "image/png", size: 2_000 };
/** Time for IPFS images (and their gateway fallbacks) to load or fail. */
const IMAGE_WAIT = { wait: 900 };

// ---- creator directory helpers ----
const lowerOf = (a) => a.toLowerCase();
/** Adds a wallet to the directory's list once (a profile or a report puts it there). */
const listed = (w, account) => { if (!w.directory.some((a) => lowerOf(a) === lowerOf(account))) w.directory.push(account); };
/** A profile of `account`; `patch` sets its fields (username, avatar, bio, verified, hidden). */
const profile = (w, account, patch = {}) => {
  listed(w, account);
  w.profiles[lowerOf(account)] = { username: "", avatar: "", bio: "", updatedAt: w.now - 3_600n, verifiedAt: 0n, verified: false, hidden: false, ...patch };
};
/** A verified profile with a picture and a text. */
const verified = (w, account, username) => profile(w, account, { username, avatar: AVATAR_CID, bio: BIO_CID, verified: true, verifiedAt: w.now - 1_800n });
/** Reported creator figures, an hour old: 2 opened, 1 of 2 eligible survived (50%), +3.45% over 30 days, -1.2% over 90 days, no
 * 1-year history, +22.1% in all, a 12.5% largest fall, 41 traders and $250,000 volume. */
const reported = (w, account, patch = {}) => {
  listed(w, account);
  w.creatorStats[lowerOf(account)] = { asOf: w.now - 3_600n, created: 2, operated: 3, live: 1, survivalEligible: 2, survived: 1, traders: 41, traders30d: 12,
    maxDrawdownBps: 1_250, return30d: 345, return90d: -120, return365d: NO_RETURN, returnAll: 2_210, volumeUsd: 250_000n * E18, volume30dUsd: 40_000n * E18,
    ...patch };
};
/** Reported figures of market i, an hour old, opened by its current creator unless `patch` says otherwise: +4.1% over 30 days, a 9% fall,
 * 17 traders, $90,000 volume. */
const poolReport = (w, i, patch = {}) => {
  const m = w.markets[i];
  w.poolStats[lowerOf(m.pool)] = { asOf: w.now - 3_600n, firstSampleAt: w.now - 40n * DAYS, openedAt: w.now - 40n * DAYS, settledAt: 0n,
    originalCreator: m.info.creator, samples: 960, traders: 17, traders30d: 6, maxDrawdownBps: 900, return7d: 120, return30d: 410, return90d: NO_RETURN,
    return365d: NO_RETURN, returnAll: 520, volumeUsd: 90_000n * E18, volume30dUsd: 20_000n * E18, ...patch };
};
/** A report with no usable history: every return and the drawdown are the contract's sentinels, nothing is eligible for survival. */
const EMPTY_HISTORY = { survivalEligible: 0, survived: 0, traders: 0, traders30d: 0, maxDrawdownBps: NO_DRAWDOWN, return30d: NO_RETURN, return90d: NO_RETURN,
  return365d: NO_RETURN, returnAll: NO_RETURN, volumeUsd: 0n, volume30dUsd: 0n };
/** ALPHA (verified, steady) and BETA (higher return, deeper fall) with reports; neither runs a market. */
const twoCreators = (w) => {
  verified(w, ALPHA, "alpha_ranges");
  reported(w, ALPHA);
  profile(w, BETA, { username: "beta_runs" });
  reported(w, BETA, { return30d: 900, maxDrawdownBps: 3_000, returnAll: 1_000, volumeUsd: 500_000n * E18 });
};
/** The full rendered address and the short form of a wallet. */
const shortOf = (a) => `${a.slice(0, 6)}…${a.slice(-4)}`;
const rank = (n, account) => `[data-rank="${n}"][data-creator="${lowerOf(account)}"]`;
/** Every list page, then the directory reads that follow it. */
const LIST_AND_INFO = [ALL_PAGES, { wait: 600 }];
/** Directory reads that follow the market list on a small world. */
const INFO_WAIT = { wait: 400 };
const CREATORS = "/creators";
const PROFILE = "/profile";
const USERNAME_INPUT = 'input[data-profile-field="username"]';
const BIO_INPUT = 'textarea[data-profile-field="bio"]';

/** Press Run backtest and wait for the history (three reads) and the simulation. */
const RUN_BT = [{ click: "bt.run" }, { wait: 900 }];
const BT_AMOUNT = 'input[placeholder="0.0"]';

export const FIXTURES = [
  { name: "home-live", path: "/", wallet: "guest",
    expect: { texts: ["coin.title", "coin.progress", "stat.leverageNow", "stat.pays", "stat.roomDollar", "stat.roomLeverage", "chip.open", "risk.upgrade"],
      absentTexts: ["chip.closed", "load.error", "home.empty", "state.closing", "state.settled"],
      enabled: ["wallet.connect", ["nav.coin", 0], "coin.open", "home.create"] } },
  { name: "home-coin-launched", path: "/", wallet: "connected", setup: launched,
    expect: { texts: ["coin.rate", "coin.reserve", "sale.launched"], absentTexts: ["coin.progress"], enabled: ["coin.open"] } },
  { name: "home-coin-failed", path: "/", wallet: "connected", setup: (w) => failed(w),
    expect: { texts: ["coin.endedHint", "sale.failed"] } },
  { name: "home-coin-not-started", path: "/", wallet: "guest", setup: (w) => { w.started = false; },
    expect: { texts: ["coin.notStarted", "stat.leverageNow"] } },
  { name: "home-empty", path: "/", wallet: "connected", setup: (w) => { w.markets = []; },
    expect: { texts: ["home.empty"], absentTexts: ["load.error"] } },
  { name: "home-loading", path: "/", wallet: "guest", setup: (w) => { w.hangAll = true; },
    expect: { selectors: ["[aria-busy='true']"], absentTexts: ["load.error", "home.empty"] } },
  { name: "home-read-failed", path: "/", wallet: "guest", setup: (w) => { w.failAll = true; },
    expect: { texts: ["load.error"], enabled: ["load.retry"] } },
  // The price feed has hours: an old price shows its age and the deposit chip says closed.
  { name: "home-old-price", path: "/", wallet: "guest", setup: (w) => closed(w, { priceAge: 3n * 3_600n }),
    expect: { texts: ["chip.closed", "stat.priceAgeH", "chip.open"] } },
  { name: "home-paused", path: "/", wallet: "guest", setup: (w) => closed(w, { mintsPaused: true }, 1), expect: { texts: ["chip.paused"] } },
  // A price that was never set shows "no price", not an age of 1e77 seconds.
  { name: "home-never-priced", path: "/", wallet: "guest", setup: (w) => closed(w, { price: 0n, priceAge: MAX_AGE, leverage: 0n, nav: 0n }),
    expect: { texts: ["stat.priceNever", "chip.closed"] } },
  { name: "market-live", path: MARKET, wallet: "connected",
    expect: { texts: ["stat.leverageNow", "stat.cap", "stat.pays", "stat.priceAge", "note.floats", "note.discount", "about.dollar", "me.staked",
      "confirm.levAfter", "risk.upgrade", "addr.title", "close.title", "close.none"],
    absentTexts: ["note.paused", "note.closed", "note.blocked", "load.error", "state.closingNote"], absent: ["close.request", "close.settle", "close.takeOver"],
      disabled: [["action.earn", -1]], enabled: ["tab.withdraw", "tab.rewards", ["action.leverage", 0]] } },
  { name: "market-guest", path: MARKET, wallet: "guest",
    expect: { texts: ["wallet.needed", "note.floats"], enabled: [["wallet.connect", 0]], disabled: [["action.earn", -1]] } },
  { name: "market-paused", path: MARKET, wallet: "connected", setup: (w) => closed(w, { mintsPaused: true }, 1),
    expect: { texts: ["note.paused", "chip.paused"], absentTexts: ["note.closed"] } },
  { name: "market-closed", path: MARKET, wallet: "connected", setup: (w) => closed(w),
    expect: { texts: ["note.closed", "chip.closed"], absentTexts: ["note.paused"] } },
  { name: "market-price-hours", path: MARKET, wallet: "connected", setup: (w) => closed(w, { priceAge: 3n * 3_600n }),
    expect: { texts: ["stat.priceAgeH", "note.closed"] } },
  { name: "market-never-priced", path: MARKET, wallet: "connected",
    setup: (w) => closed(w, { price: 0n, priceAge: MAX_AGE, leverage: 0n, nav: 0n }), expect: { texts: ["stat.priceNever", "note.closed"] } },
  { name: "market-operator-blocked", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].acct.operatorBlocked = true; },
    expect: { texts: ["note.blocked"], disabled: [["action.earn", -1]] } },
  { name: "market-wrong-network", path: MARKET, wallet: "wrong-network",
    expect: { texts: ["stat.leverageNow"], enabled: [["wallet.switch", -1]], disabled: [["action.earn", -1]] } },
  { name: "market-not-found", path: `/market/${addr("99")}`, wallet: "guest",
    expect: { texts: ["load.notFound"], absent: ["load.retry"] } },
  { name: "coin-sale", path: "/coin", wallet: "connected",
    expect: { texts: ["coin.about", "coin.lotPriceLabel", "coin.perLot", "coin.raise", "coin.timeLeft", "coin.myLots", "coin.buyLots", "coin.buyNote"],
      enabled: ["coin.buy"], absent: ["coin.launch", "coin.fail", "coin.refund", "coin.claim"] } },
  { name: "coin-sale-guest", path: "/coin", wallet: "guest",
    expect: { texts: ["wallet.needed", "coin.buyLots"], disabled: ["coin.buy"], enabled: [["wallet.connect", 0]] } },
  { name: "coin-sold-out", path: "/coin", wallet: "connected", setup: soldOut,
    expect: { texts: ["coin.soldOut"], enabled: ["coin.launch"], absent: ["coin.buy", "coin.fail"] } },
  { name: "coin-sold-out-not-launchable", path: "/coin", wallet: "connected", setup: (w) => { soldOut(w); w.sale.launchable = false; },
    expect: { texts: ["coin.notLaunchable"], disabled: ["coin.launch"] } },
  { name: "coin-sale-over-unsold", path: "/coin", wallet: "connected", setup: (w) => { w.sale.deadline = w.now - 60n; },
    expect: { texts: ["coin.failable", "coin.ended"], enabled: ["coin.fail"], absent: ["coin.buy"] } },
  { name: "coin-wallet-limit", path: "/coin", wallet: "connected", setup: (w) => { w.sale.maxLotsPerWallet = 5n; },
    expect: { texts: ["coin.buyHint"], disabled: ["coin.buy"] } },
  { name: "coin-failed", path: "/coin", wallet: "connected", setup: (w) => failed(w),
    expect: { texts: ["coin.refundNote", "coin.refundable", "sale.failed"], enabled: ["coin.refund"], absent: ["coin.buy", "coin.launch"] } },
  { name: "coin-cancelled", path: "/coin", wallet: "connected", setup: (w) => failed(w, 3),
    expect: { texts: ["coin.refundNote", "sale.cancelled"], enabled: ["coin.refund"] } },
  { name: "coin-launched", path: "/coin", wallet: "connected", setup: launched,
    expect: { texts: ["coin.claimable", "coin.address", "coin.reserve", "coin.rate", "coin.releasable", "coin.markets", "coin.keeper", "sale.launched"],
      enabled: ["coin.claim", "coin.drip", "coin.cycle"], absent: ["coin.buy", "coin.launch", "coin.refund"] } },
  { name: "coin-launched-claimed", path: "/coin", wallet: "connected",
    setup: (w) => { launched(w); w.mine = { lots: 5n, claimed: true, claimable: 0n, refundable: 0n }; },
    expect: { texts: ["coin.claimable"], disabled: ["coin.claim"] } },
  { name: "coin-not-started", path: "/coin", wallet: "connected", setup: (w) => { w.started = false; },
    expect: { texts: ["coin.notStarted"], absent: ["coin.buy"] } },
  { name: "coin-read-failed", path: "/coin", wallet: "connected", setup: (w) => { w.failAll = true; },
    expect: { texts: ["load.error"], enabled: ["load.retry"] } },
  { name: "me", path: "/me", wallet: "connected",
    expect: { texts: ["me.markets", "me.lots", "me.staked", "me.walletSusd", "me.pending", "coin.myLots"] } },
  { name: "me-launched-lots", path: "/me", wallet: "connected", setup: launched,
    expect: { texts: ["coin.claimable", "coin.refundable"], enabled: ["coin.open"] } },
  { name: "me-empty", path: "/me", wallet: "connected", setup: (w) => { w.markets = []; w.mine.lots = 0n; },
    expect: { texts: ["me.none"], absentTexts: ["me.staked"] } },
  { name: "me-guest", path: "/me", wallet: "guest", expect: { texts: ["wallet.needed"], absentTexts: ["me.markets"] } },
  { name: "guide", path: "/guide", wallet: "guest",
    expect: { texts: ["guide.1.title", "guide.1.a", "guide.6.title"], absentTexts: ["load.error"] } },
  { name: "not-found", path: "/nope/x", wallet: "guest", expect: { texts: ["notFound"], enabled: [["back.markets", -1]] } },

  // ---- market states on home: closing and settled ----
  { name: "home-closing", path: "/", wallet: "guest", setup: (w) => closing(w),
    expect: { texts: ["state.closing", "reason.creator", "state.closingNote", "state.settleAt", "chip.open", "stat.leverageNow"], absentTexts: ["state.settled"] } },
  { name: "home-closing-emergency", path: "/", wallet: "guest", setup: (w) => closing(w, 4),
    expect: { texts: ["state.closing", "reason.emergency", "state.closingNote"] } },
  { name: "home-settled", path: "/", wallet: "guest", setup: (w) => settled(w),
    expect: { texts: ["state.settled", "state.settledNote", "chip.open"], absentTexts: ["state.closing", "load.error"] } },

  // ---- the named reason a deposit is closed (MarketLens.depositStatus) ----
  { name: "market-deposit-reason-closing", path: MARKET, wallet: "connected", setup: (w) => closing(w),
    expect: { texts: ["state.closing", "reason.creator", "state.closingNote", "state.settleAt", "close.takeOverAbout", "close.settleAbout",
      "close.title", "close.coinBalance", "close.locked"], absentTexts: ["note.closed", "note.paused", "close.none"],
      enabled: ["close.takeOver", "tab.withdraw", "tab.deposit"], absent: ["close.request", "close.settle", "close.flag", "action.earn", "action.leverage"] } },

  // ---- closing actions, each only when the contract would accept it ----
  { name: "market-close-creator", path: MARKET, wallet: "connected", setup: me,
    expect: { texts: ["close.requestAbout", "close.title"], enabled: ["close.request"], absent: ["close.flag", "close.inactive", "close.broken", "close.takeOver", "close.settle"],
      absentTexts: ["close.none"] } },
  { name: "market-close-not-creator", path: MARKET, wallet: "connected",
    expect: { absent: ["close.request"], texts: ["close.none"] } },
  { name: "market-close-guest", path: MARKET, wallet: "guest", setup: me,
    expect: { absent: ["close.request"], texts: ["close.none"] } },
  { name: "market-close-inactive-unflagged", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { inactiveNow: true, valueUsd: 500n * E18 }); },
    expect: { texts: ["close.inactiveNow", "close.notFlagged", "close.anyone"], enabled: ["close.flag"], absent: ["close.inactive", "close.unflag", "close.broken"],
      absentTexts: ["close.none"] } },
  { name: "market-close-inactive-ready", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { inactiveNow: true, inactiveReady: true, valueUsd: 500n * E18 }); w.markets[0].info.inactiveSince = w.now - 15n * DAYS; },
    expect: { texts: ["close.inactiveNow", "close.flaggedAt"], enabled: ["close.inactive"], absent: ["close.flag", "close.request"] } },
  { name: "market-close-flag-waiting", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { inactiveNow: true, valueUsd: 500n * E18 }); w.markets[0].info.inactiveSince = w.now - 2n * DAYS; },
    expect: { texts: ["close.flaggedAt"], absent: ["close.inactive", "close.flag", "close.unflag"] } },
  { name: "market-close-unflag", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].info.inactiveSince = w.now - 2n * DAYS; },
    expect: { enabled: ["close.unflag"], absent: ["close.flag", "close.inactive"], absentTexts: ["close.none"] } },
  { name: "market-close-underbacked", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { underbackedNow: true, valueUsd: 80_000n * E18 }); },
    expect: { texts: ["close.underbackedNow", "close.notFlagged"], enabled: ["close.flag"], absent: ["close.broken"] } },
  { name: "market-close-underbacked-ready", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { underbackedNow: true, brokenReady: true, valueUsd: 80_000n * E18 }); w.markets[0].info.underbackedSince = w.now - 2n * DAYS; },
    expect: { texts: ["close.underbackedNow", "close.flaggedAt"], enabled: ["close.broken"], absent: ["close.flag"] } },
  { name: "market-close-delisted", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { delisted: true, brokenReady: true }); },
    expect: { texts: ["close.delisted"], enabled: ["close.broken"] } },
  { name: "market-close-stale-feed", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { stale: true, brokenReady: true, priceAge: 15n * DAYS }); },
    expect: { texts: ["close.stale"], enabled: ["close.broken"] } },
  { name: "market-closing-creator-view", path: MARKET, wallet: "connected", setup: (w) => { me(w); closing(w); },
    expect: { texts: ["state.closing", "close.takeOverAbout"], enabled: ["close.takeOver"], absent: ["close.request", "close.settle"] } },
  { name: "market-closing-ready", path: MARKET, wallet: "connected", setup: (w) => closing(w, 1, true),
    expect: { texts: ["close.settleAbout", "state.closing"], enabled: ["close.settle", "close.takeOver"], absentTexts: ["close.none"] } },
  { name: "market-closing-broken", path: MARKET, wallet: "connected", setup: (w) => { closing(w, 3); Object.assign(w.markets[0].cs, { delisted: true }); },
    expect: { texts: ["reason.broken", "close.delisted", "state.closingNote"], absent: ["close.takeOver", "close.settle", "close.request"] } },
  { name: "market-closing-shorten", path: MARKET, wallet: "connected",
    setup: (w) => { closing(w); Object.assign(w.markets[0].cs, { delisted: true, brokenReady: true }); },
    expect: { texts: ["close.delisted"], enabled: ["close.broken", "close.takeOver"] } },
  { name: "market-closing-emergency", path: MARKET, wallet: "connected", setup: (w) => closing(w, 4),
    expect: { texts: ["reason.emergency", "state.closingNote", "close.settleAbout"], absent: ["close.takeOver", "close.request", "close.settle"] } },
  { name: "market-closing-no-coin", path: MARKET, wallet: "connected", setup: (w) => { closing(w); w.balances[COIN.toLowerCase()] = 0n; },
    expect: { texts: ["close.takeOverAbout", "err.balance"], disabled: ["close.takeOver"] } },
  // Two other open NVDA markets: a takeover locks MarketFactory.takeOverStake = 1.5 x the plain stake.
  { name: "market-closing-bond", path: MARKET, wallet: "connected", setup: (w) => { closing(w); moreActive(w, STOCK, 2); },
    expect: { texts: ["close.takeOverAbout", "close.takeOverLock"], enabled: ["close.takeOver"], raw: { present: [moreText((STAKE * 15_000n) / 10_000n)] } } },
  // The takeover bond cannot be read: no made-up amount, and Take over waits for it.
  { name: "market-closing-bond-unknown", path: MARKET, wallet: "connected", setup: (w) => { closing(w); w.takeOverFail = true; },
    expect: { texts: ["close.takeOverAboutUnknown", "stats.na"], disabled: ["close.takeOver"], absentTexts: ["close.takeOverAbout", "load.error"] } },
  { name: "market-closing-withdraw", path: MARKET, wallet: "connected", setup: (w) => closing(w),
    expect: { texts: ["about.unstake"], enabled: [["action.redeemX", 0], ["action.pair", 0], ["action.sell", 0]] } },

  // ---- a settled market: what each token is worth, unstake, claim ----
  { name: "market-settled", path: MARKET, wallet: "connected", setup: (w) => settled(w),
    expect: { texts: ["state.settled", "state.settledNote", "settle.title", "settle.about", "settle.eachSusd", "settle.eachX", "settle.claimNow", "settle.claimAll",
      "settle.unstakeFirst", "settle.noDeadline", "confirm.spender", "tab.rewards", "me.staked"],
    absentTexts: ["stat.leverageNow", "close.title", "load.error", "note.floats"], enabled: ["settle.unstake", "settle.claim", "tab.rewards"],
    absent: ["tab.deposit", "tab.withdraw", "action.earn", "action.leverage", "close.request", "close.settle"],
    raw: { present: ["0.005555 mNVDAB", "0.069444 mNVDAB"] } } },
  { name: "market-settled-guest", path: MARKET, wallet: "guest", setup: (w) => settled(w),
    expect: { texts: ["settle.title", "settle.eachSusd", "wallet.needed"], disabled: ["settle.claim"], absent: ["settle.unstake"], absentTexts: ["settle.unstakeFirst"] } },
  { name: "market-settled-unstaked", path: MARKET, wallet: "connected", setup: (w) => { settled(w); w.markets[0].acct.stake = 0n; },
    expect: { texts: ["settle.claimNow"], enabled: ["settle.claim"], absent: ["settle.unstake"], absentTexts: ["settle.unstakeFirst", "settle.claimAll", "settle.nothing"] } },
  { name: "market-settled-nothing", path: MARKET, wallet: "connected",
    setup: (w) => { settled(w); Object.assign(w.markets[0].acct, { stake: 0n, dollarBalance: 0n, leverageBalance: 0n }); },
    expect: { texts: ["settle.nothing"], disabled: ["settle.claim"], absent: ["settle.unstake"] } },
  { name: "market-settled-underbacked", path: MARKET, wallet: "connected",
    setup: (w) => settled(w, { dollarStock: 1_000n * E18, leverageStock: 0n }),
    expect: { texts: ["settle.underbacked", "settle.eachSusd"], enabled: ["settle.claim"] } },
  { name: "market-settled-reserve", path: MARKET, wallet: "connected",
    setup: (w) => settled(w, { reserveAsset: USDT, reserveScale: 10n ** 12n, reserve: 90_000n * 10n ** 6n, dollarStock: 0n, dollarReserve: 90_000n * 10n ** 6n,
      leverageStock: 1_000n * E18, leverageReserve: 0n }),
    expect: { texts: ["settle.eachSusd"], raw: { present: ["1 USDT", "0.138888 mNVDAB"] }, enabled: ["settle.claim"] } },
  { name: "market-settled-delay", path: MARKET, wallet: "connected", setup: (w) => { settled(w); delay(w); },
    expect: { texts: ["settle.unstakeFirst"], enabled: ["action.requestUnstake"], absent: ["settle.unstake"] } },
  { name: "market-settled-delay-waiting", path: MARKET, wallet: "connected", setup: (w) => { settled(w); delay(w, { amount: 1_000n * E18, readyAt: w.now + 1_800n }); },
    expect: { texts: ["settle.unstakeFirst", "delay.waiting"], disabled: ["settle.unstake"] } },
  { name: "market-settled-blocked", path: MARKET, wallet: "connected", setup: (w) => { settled(w); w.markets[0].acct.operatorBlocked = true; },
    expect: { texts: ["note.blocked"], disabled: ["settle.unstake"], enabled: ["settle.claim"] } },
  { name: "market-settled-wrong-network", path: MARKET, wallet: "wrong-network", setup: (w) => settled(w),
    expect: { texts: ["settle.title"], enabled: [["wallet.switch", -1]], disabled: ["settle.claim"] } },

  // ---- `/create`: open a market by locking the coin ----
  { name: "create", path: "/create", wallet: "connected",
    // The bond is MarketFactory.stakeFor(stock): NVDA already has one open market, so 1.25 x the plain stake, never the plain one.
    expect: { texts: ["create.title", "create.intro", "create.stock", "create.tier", "range.mid", "create.buy", "create.sell", "create.stakeTitle",
      "create.stakeNeeded", "create.stakeAbout", "create.stakeGrows", "create.openCount", "close.coinBalance", "create.depositTitle", "create.levStock",
      "create.dolStock", "create.receive", "create.reviewLock", "create.reviewDeposit", "confirm.spender", "risk.upgrade"],
    absentTexts: ["create.noStocks", "create.coinShort", "create.stockFull", "create.stakeUnknown", "load.error"],
    enabled: ["range.conservative", "range.balanced", "range.aggressive", "range.advanced"],
    disabled: ["create.open"], absent: ["wallet.connect"],
    raw: { present: ["mNVDAB", "mTSLAB", "mAAPLB", "1.4x", "1.5x", "1.6x", moreText(NVDA_BOND), "1 / 16"], absent: ["mOLDB", moreText(STAKE)] } } },
  // A stock without an open market locks the plain stake.
  { name: "create-free-stock-bond", path: "/create", wallet: "connected", steps: [{ click: "mAAPLB" }],
    expect: { texts: ["create.stakeNeeded"], raw: { present: [moreText(STAKE), "0 / 16"], absent: [moreText(NVDA_BOND)] } } },
  // 16 open markets: the stock is full, whatever the deposit.
  { name: "create-stock-full", path: "/create", wallet: "connected", setup: (w) => moreActive(w, STOCK, 15), steps: [{ fill: ['input[placeholder="0.0"]', 0, "10"] }],
    expect: { texts: ["create.stockFull"], absentTexts: ["create.full", "create.valueFull", "load.error"], disabled: ["create.open"], raw: { present: ["16 / 16"] } } },
  // The bond cannot be read: no amount is made up and opening waits.
  { name: "create-stake-unknown", path: "/create", wallet: "connected", setup: (w) => { w.stakeFail = true; },
    steps: [{ fill: ['input[placeholder="0.0"]', 0, "10"] }],
    expect: { texts: ["create.stakeUnknown", "stats.na"], absentTexts: ["create.stakeGrows", "load.error"], disabled: ["create.open"], raw: { absent: [moreText(STAKE)] } } },
  { name: "create-guest", path: "/create", wallet: "guest",
    expect: { texts: ["wallet.needed", "create.title", "create.stakeNeeded"], disabled: ["create.open"], enabled: [["wallet.connect", 0]] } },
  { name: "create-wrong-network", path: "/create", wallet: "wrong-network",
    expect: { texts: ["create.title"], enabled: [["wallet.switch", -1]], disabled: ["create.open"] } },
  { name: "create-no-stocks", path: "/create", wallet: "connected", setup: (w) => { w.stocks = []; },
    expect: { texts: ["create.noStocks"], absentTexts: ["create.stakeTitle", "load.error"], absent: ["create.open"] } },
  { name: "create-competing", path: "/create", wallet: "connected", setup: (w) => { w.stocks = [w.stocks[0]]; w.opened[`${w.stocks[0].stock.toLowerCase()}:0`] = POOL2; },
    expect: { texts: ["range.mid","create.buy","create.sell"], disabled: ["create.open"] } },
  { name: "create-coin-short", path: "/create", wallet: "connected", setup: (w) => { w.balances[COIN.toLowerCase()] = STAKE - 1n; },
    expect: { texts: ["create.coinShort"], disabled: ["create.open"] } },
  { name: "create-loading", path: "/create", wallet: "guest", setup: (w) => { w.hangAll = true; },
    expect: { selectors: ["[aria-busy='true']"], absentTexts: ["load.error", "create.noStocks"] } },
  { name: "create-read-failed", path: "/create", wallet: "guest", setup: (w) => { w.failAll = true; },
    expect: { texts: ["load.error"], enabled: ["load.retry"] } },

  // ---- `/me`: states, settlement claims, markets I opened, owed stake ----
  { name: "me-opened", path: "/me", wallet: "connected",
    expect: { texts: ["me.opened", "close.locked"], absentTexts: ["me.owed"], absent: ["me.withdrawOwed"] } },
  { name: "me-owed", path: "/me", wallet: "connected", setup: (w) => { w.owed = 5n * E18; },
    expect: { texts: ["me.owed", "me.owedAbout"], enabled: ["me.withdrawOwed"] } },
  { name: "me-closing", path: "/me", wallet: "connected", setup: (w) => closing(w),
    expect: { texts: ["state.closing", "reason.creator", "state.closingNote", "state.settleAt"], absentTexts: ["state.settled"] } },
  { name: "me-settled", path: "/me", wallet: "connected", setup: (w) => settled(w),
    expect: { texts: ["state.settled", "settle.title", "settle.eachSusd", "settle.claimNow", "settle.unstakeFirst"], enabled: ["settle.unstake", "settle.claim"] } },
  // The registry cannot be read: "Markets I opened" says so with a retry instead of loading forever.
  { name: "me-registry-failed", path: "/me", wallet: "connected", setup: (w) => { w.countFail = true; },
    expect: { texts: ["me.opened"], selectors: ['[data-me="opened"] [data-load-error]'] } },
  { name: "me-settled-nothing-held", path: "/me", wallet: "connected",
    setup: (w) => { settled(w); Object.assign(w.markets[0].acct, { stake: 0n, dollarBalance: 0n, leverageBalance: 0n, pendingReward: 0n, pendingStock: 0n, pendingExtra: 0n }); },
    expect: { absentTexts: ["settle.title"], absent: ["settle.claim"] } },

  // ---- guide ----
  { name: "guide-open-market", path: "/guide", wallet: "guest",
    expect: { texts: ["guide.7.title", "guide.8.title"] } },

  // ---- every registry page: newest first, read 50 at a time, sorted and paged over all of them ----
  // 120 markets: the newest (mNEWB) is on page 1; the oldest (mNVDAB) only on the last page.
  { name: "home-many", path: "/", wallet: "guest", setup: (w) => many(w, 118), steps: [ALL_PAGES],
    expect: { texts: ["chip.open"], absentTexts: ["list.loading", "list.failed", "list.capped", "home.empty", "load.error"],
      enabled: ["page.next", "market.lowFee"], disabled: ["page.prev"], raw: { present: ["mNEWB", "1 / 3"], absent: ["mNVDAB"] } } },
  // A later page still loading: the first markets show with a visible "loading more" line.
  { name: "home-loading-more", path: "/", wallet: "guest", setup: (w) => { many(w, 118); w.hangPools = new Set([w.markets[60].pool.toLowerCase()]); },
    expect: { texts: ["list.loading"], absentTexts: ["load.error", "home.empty"], selectors: ["[role='status'][aria-busy='true']"], raw: { present: ["mNEWB"] } } },
  // One market cannot be read: the others show, with a notice and a retry.
  { name: "home-partial-failure", path: "/", wallet: "guest", setup: (w) => { many(w, 118); w.failPools = new Set([w.markets[30].pool.toLowerCase()]); },
    steps: [ALL_PAGES],
    expect: { texts: ["list.failed"], enabled: ["load.retry"], absentTexts: ["load.error", "list.loading"], raw: { present: ["mNEWB"] } } },
  // More markets than the lists read: the newest LIST_MAX are listed, with a notice.
  { name: "home-over-bound", path: "/", wallet: "guest", setup: (w) => many(w, LIST_MAX + 3),
    expect: { texts: ["list.capped"], absentTexts: ["load.error"], raw: { present: ["mNEWB"] } } },
  // My Positions, the commission list and the markets I opened read every page, not only the first.
  { name: "me-many", path: "/me", wallet: "connected", setup: (w) => many(w, 118, true), steps: [ALL_PAGES],
    expect: { texts: ["me.markets", "me.fees", "me.opened"], absentTexts: ["list.loading", "me.noFees", "load.error"], enabled: ["me.claimFees"],
      absent: ["page.next"], raw: { present: ["mHELDB", "2 mHELDB"] } } },
  { name: "me-loading-more", path: "/me", wallet: "connected", setup: (w) => { many(w, 118, true); w.hangPools = new Set([w.markets[60].pool.toLowerCase()]); },
    expect: { texts: ["list.loading", "me.markets"], absentTexts: ["me.none", "me.noFees", "load.error"] } },

  // ---- `/create`: presets, slider limits, no room ----
  { name: "create-conservative", path: "/create", wallet: "connected", steps: [{ click: "range.conservative" }],
    expect: { texts: ["range.mid", "range.explain"], absentTexts: ["range.strength"], raw: { present: ["1.4x – 1.6x", "1.45x"] } } },
  { name: "create-advanced", path: "/create", wallet: "connected", steps: [{ click: "range.advanced" }],
    expect: { texts: ["range.strength", "range.buyAim", "range.sellAim", "create.algorithm"], absentTexts: ["range.explain"], raw: { present: ["50%", "1.5x"] } } },
  // The sell line pulls the buy line along: the range is at most 0.30 wide.
  { name: "create-slider-width", path: "/create", wallet: "connected", steps: [{ fill: ['input[type="range"]', 1, "210"] }],
    expect: { raw: { present: ["1.8x – 2.1x", "1.95x"] } } },
  // The two lines add up to at most 4.00 (buy 1.95 caps sell at 2.05).
  { name: "create-slider-sum", path: "/create", wallet: "connected", steps: [{ fill: ['input[type="range"]', 0, "195"] }],
    expect: { raw: { present: ["1.95x – 2.05x"] } } },
  // A stock whose leverage ceiling is 1.80: both sliders stop at it, and the buy line at its top pushes the sell line to it.
  { name: "create-low-ceiling", path: "/create", wallet: "connected", setup: (w) => { w.ceiling = 18n * E17; },
    steps: [{ fill: ['input[type="range"]', 0, "170"] }],
    expect: { selectors: ['input[type="range"][max="170"]', 'input[type="range"][max="180"]'], raw: { present: ["1.7x – 1.8x"] } } },
  // No room with fewer than 16 open markets: the stock's value limit is used up (the count says which cause it is).
  { name: "create-full", path: "/create", wallet: "connected", setup: (w) => { w.capacity = 0n; },
    expect: { texts: ["create.valueFull"], absentTexts: ["create.capacity", "create.full", "create.stockFull", "load.error"], disabled: ["create.open"] } },
  // Without the count, both causes are named.
  { name: "create-full-count-unknown", path: "/create", wallet: "connected", setup: (w) => { w.capacity = 0n; w.maxActiveFail = true; },
    expect: { texts: ["create.full"], absentTexts: ["create.valueFull", "load.error"], disabled: ["create.open"] } },

  // ---- market page: an active campaign and an announced fee change ----
  // The creator may replace a running campaign: the form states the rule (end no earlier, at least the remaining daily amount).
  { name: "market-campaign-active", path: MARKET, wallet: "connected", setup: (w) => { me(w); campaign(w); },
    expect: { texts: ["campaign.title", "campaign.budget", "campaign.daily", "campaign.end", "campaign.left", "campaign.replaceRule", "campaign.about"],
      absent: ["campaign.start"], disabled: ["campaign.replace"], selectors: ['[data-campaign-form="replace"]'],
      raw: { present: ["300,000 MORE", "10,000 MORE"] } } },
  // The old sponsor (not the creator) sees what came back from a replaced campaign, and can claim it.
  { name: "market-campaign-replaced-sponsor", path: MARKET, wallet: "connected", setup: (w) => { campaign(w, OTHER); w.refund = 290_000n * E18; },
    expect: { texts: ["campaign.refundAbout", "campaign.refund"], enabled: ["campaign.refund"], absent: ["campaign.start", "campaign.replace"],
      selectors: ["[data-campaign-refund]"], raw: { present: ["290,000 MORE"] } } },
  { name: "market-campaign-active-guest", path: MARKET, wallet: "guest", setup: (w) => campaign(w, OTHER),
    expect: { texts: ["campaign.title", "campaign.daily", "campaign.end"], absent: ["campaign.start", "campaign.refund"] } },
  { name: "market-fee-notice-pending", path: MARKET, wallet: "connected", setup: (w) => notice(w, w.now + 3n * DAYS),
    expect: { texts: ["create.pending", "fee.noticeEnds", "create.commission", "create.notice"], absent: ["create.apply", "fee.refile"],
      absentTexts: ["fee.noticeExpired", "fee.noticeInvalid", "fee.noticeUnknown"], selectors: ['[data-fee-notice="1"]'], raw: { present: ["0.05% / 0.16%"] } } },
  { name: "market-fee-notice-ready", path: MARKET, wallet: "connected", setup: (w) => notice(w, w.now - 60n),
    expect: { texts: ["create.pending", "fee.noticeEnds"], enabled: ["create.apply"], selectors: ['[data-fee-notice="2"]'] } },
  // Past the 7-day window (MarketLens.feeNoticeStatus Expired): no Apply; the creator can file it again.
  { name: "market-fee-notice-expired", path: MARKET, wallet: "connected", setup: (w) => notice(w, w.now - 8n * DAYS),
    expect: { texts: ["create.pending", "fee.noticeExpired", "fee.refileHint"], absentTexts: ["fee.noticeEnds"], absent: ["create.apply"],
      enabled: ["fee.refile"], selectors: ['[data-fee-notice="3"]'] } },
  { name: "market-fee-notice-expired-guest", path: MARKET, wallet: "guest", setup: (w) => { notice(w, w.now - 8n * DAYS); w.markets[0].info.creator = OTHER; },
    expect: { texts: ["fee.noticeExpired"], absentTexts: ["fee.refileHint"], absent: ["create.apply", "fee.refile"] } },
  // The platform fee changed so the noticed rates no longer fit (Invalid): no Apply; the creator picks new rates.
  { name: "market-fee-notice-invalid", path: MARKET, wallet: "connected", setup: (w) => { notice(w, w.now - 60n); w.noticeInvalid = true; },
    expect: { texts: ["fee.noticeInvalid", "fee.refileHint", "create.save"], absent: ["create.apply", "fee.refile"], selectors: ['[data-fee-notice="4"]'] } },
  // The lens cannot be read: the factory's notice is shown, said to be unchecked, and Apply relies on the simulation.
  { name: "market-fee-notice-unknown", path: MARKET, wallet: "connected", setup: (w) => { notice(w, w.now - 60n); w.noticeStatusFail = true; },
    expect: { texts: ["create.pending", "fee.noticeUnknown"], enabled: ["create.apply"], absentTexts: ["fee.noticeEnds", "load.error"] } },
  { name: "market-fee-notice-guest", path: MARKET, wallet: "guest", setup: (w) => { notice(w, w.now - 60n); w.markets[0].info.creator = OTHER; },
    expect: { texts: ["create.pending"], disabled: ["create.apply"], absent: ["create.save"] } },

  // ---- MORE membership: rebates only while the Treasury names this revenue contract ----
  { name: "me-member", path: "/me", wallet: "connected", setup: (w) => { w.member = 20_000n * E18; },
    expect: { texts: ["member.title", "member.status", "member.active", "member.activeOnly", "member.tiers", "member.rules", "member.percent"],
      absentTexts: ["member.inactiveNote", "member.unknown"], raw: { present: ["10K · 5%", "5M · 40%", "20,000 MORE"] } } },
  { name: "me-member-inactive", path: "/me", wallet: "connected", setup: (w) => { w.revenueOff = true; },
    expect: { texts: ["member.inactive", "member.inactiveNote", "member.activeOnly"], absentTexts: ["load.error"] } },
  { name: "me-member-unknown", path: "/me", wallet: "connected", setup: (w) => { w.treasuryFail = true; },
    expect: { texts: ["member.unknown", "member.title"], absentTexts: ["load.error", "member.inactiveNote"] } },

  // ---- market branding on cards: shown only when current, not hidden, by the current creator; facts always shown ----
  { name: "home-branded", path: "/", wallet: "guest", setup: (w) => branded(w), steps: [IMAGE_WAIT],
    expect: { texts: ["brand.byCreator", "brand.notChecked", "brand.riskCard", "fee.partsShort", "addr.pool"], enabled: [["brand.trade", 0], ["brand.stake", 0]],
      selectors: ['[data-brand="card"]', '[data-brand-image="shown"]', '[data-brand="card"] bdi[data-brand-name]'],
      raw: { present: [BRAND_NAME, POOL, "xNVDA · sUSD", "mNVDAB"] } } },
  // A standard market has no own creator rate (creatorFee unconfigured): the card never shows "creator 0%".
  { name: "home-unbranded", path: "/", wallet: "guest",
    expect: { texts: ["fee.partsShort", "addr.pool"], absentTexts: ["brand.byCreator", "fee.parts"], enabled: [["brand.trade", 0], ["brand.stake", 0]],
      raw: { present: [POOL, POOL2, "xTSLA · sUSD", "xNVDA · sUSD"], absent: [BRAND_NAME] } } },
  { name: "home-fee-parts-custom", path: "/", wallet: "guest", setup: (w) => { w.custom = true; },
    expect: { texts: ["fee.parts"], absentTexts: ["fee.partsShort"] } },
  // The generated xSTOCK symbol cannot be read: the creator's branding is not shown without it.
  { name: "home-brand-no-symbol", path: "/", wallet: "guest", setup: (w) => { branded(w); w.resolveFail = new Set(["leverage-token"]); },
    expect: { texts: ["stat.leverageNow"], absentTexts: ["brand.byCreator", "load.error"], raw: { present: ["mNVDAB", POOL], absent: [BRAND_NAME] } } },
  // A right-to-left name stays inside its own direction-isolated element.
  { name: "home-brand-rtl", path: "/", wallet: "guest", setup: (w) => branded(w, 0, { name: "\u05E9\u05DC\u05D5\u05DD Range" }),
    expect: { texts: ["brand.byCreator"], selectors: ['[data-brand="card"] bdi[data-brand-name]'] } },
  { name: "home-brand-hidden", path: "/", wallet: "guest", setup: (w) => branded(w, 0, {}, { hidden: true }),
    expect: { absentTexts: ["brand.byCreator"], raw: { present: ["mNVDAB", POOL], absent: [BRAND_NAME] } } },
  // After a takeover the old record is not current and the card falls back to the generated label.
  { name: "home-brand-not-current", path: "/", wallet: "guest", setup: (w) => branded(w, 0, {}, { current: false }),
    expect: { absentTexts: ["brand.byCreator"], raw: { present: ["mNVDAB"], absent: [BRAND_NAME] } } },
  { name: "home-brand-other-author", path: "/", wallet: "guest", setup: (w) => branded(w, 0, {}, { author: ME }),
    expect: { absentTexts: ["brand.byCreator"], raw: { absent: [BRAND_NAME] } } },
  { name: "home-brand-other-factory", path: "/", wallet: "guest", setup: (w) => { branded(w); w.brandFactory = OTHER; },
    expect: { absentTexts: ["brand.byCreator"], raw: { absent: [BRAND_NAME] } } },
  { name: "home-brand-read-failed", path: "/", wallet: "guest", setup: (w) => { branded(w); w.brandFail = true; },
    expect: { texts: ["stat.leverageNow", "chip.open", "fee.partsShort"], absentTexts: ["brand.byCreator", "load.error"], raw: { absent: [BRAND_NAME] } } },
  { name: "home-brand-broken-logo", path: "/", wallet: "guest", setup: (w) => branded(w, 0, { logo: BROKEN_CID }), steps: [IMAGE_WAIT],
    expect: { texts: ["brand.byCreator"], selectors: ['[data-brand-image="failed"]'], raw: { present: [BRAND_NAME] } } },

  // ---- market branding on the market page ----
  { name: "market-branded", path: MARKET, wallet: "connected", setup: (w) => branded(w), steps: [IMAGE_WAIT],
    expect: { texts: ["brand.byCreator", "brand.notChecked", "brand.risk", "brand.description", "brand.strategy", "brand.links", "brand.openLink", "addr.pool",
      "create.effective", "fee.staker", "fee.platform", "stat.leverageNow", "close.creator"],
    enabled: ["brand.trade", "brand.stake", "creator.view"], absent: ["brand.add", "brand.edit"],
    selectors: ['[data-brand="claims"]', '[data-flap-ipfs-text-state="ready"]', '[data-brand-image="shown"]', '[data-brand="claims"] bdi[data-brand-name]',
      '[data-brand-link-host]', '[data-brand="claims"] [dir="auto"]'],
    raw: { present: [BRAND_NAME, "Steady NVDA exposure between 1.85x and 2.1x.", "example.org", "xNVDA · sUSD", POOL], absent: ["https://example.org/steady"] } } },
  // Links written straight to the contract: a user-info link is not opened, and a long look-alike host is shown in full.
  { name: "market-brand-hostile-links", path: MARKET, wallet: "connected",
    setup: (w) => branded(w, 0, { links: ["https://real.example@evil.example", `https://x.com.${"a".repeat(80)}.evil.example/`] }),
    expect: { texts: ["brand.linkUnsupported", "brand.openLink"], selectors: ['[data-brand-link="unsupported"]', '[data-brand-link-host]'],
      raw: { present: [`x.com.${"a".repeat(80)}.evil.example`], absent: ["real.example@evil.example"] } } },
  { name: "market-brand-text-failed", path: MARKET, wallet: "connected", setup: (w) => { branded(w); w.textFail.add(DESC_CID); }, steps: [{ wait: 300 }],
    expect: { texts: ["brand.textFallback", "brand.strategy"], selectors: ['[data-flap-ipfs-text-state="error"]'], absentTexts: ["load.error"] } },
  { name: "market-brand-broken-images", path: MARKET, wallet: "connected", setup: (w) => branded(w, 0, { logo: BROKEN_CID, banner: BROKEN_CID }),
    steps: [IMAGE_WAIT], expect: { texts: ["brand.byCreator"], selectors: ['[data-brand-image="failed"]'], raw: { present: [BRAND_NAME] } } },
  // The longest name and links the contract accepts and a very long text keep the layout inside the screen.
  { name: "market-brand-long", path: MARKET, wallet: "connected", setup: longBrand, steps: [IMAGE_WAIT],
    expect: { texts: ["brand.description", "brand.links"], raw: { present: ["WWWWWWWWWWWWWWWWWWWW", "A long creator text"] } } },
  { name: "market-brand-hidden", path: MARKET, wallet: "connected", setup: (w) => branded(w, 0, {}, { hidden: true }),
    expect: { texts: ["stat.leverageNow"], absentTexts: ["brand.byCreator"], raw: { absent: [BRAND_NAME] } } },
  // The new creator after a takeover sees no old branding and may add its own.
  { name: "market-brand-takeover", path: MARKET, wallet: "connected", setup: (w) => { me(w); branded(w, 0, {}, { author: OTHER, current: false }); },
    expect: { absentTexts: ["brand.byCreator"], enabled: ["brand.add"], absent: ["brand.edit"], raw: { absent: [BRAND_NAME] } } },
  // A branding contract that is not this app's (or cannot be read) offers no editor, so nothing gets uploaded for it.
  { name: "market-brand-unusable", path: MARKET, wallet: "connected", setup: (w) => { me(w); w.brandFactory = OTHER; },
    expect: { texts: ["stat.leverageNow"], absent: ["brand.add", "brand.edit"] } },
  { name: "market-brand-unreadable", path: MARKET, wallet: "connected", setup: (w) => { me(w); w.brandFail = true; },
    expect: { texts: ["stat.leverageNow"], absent: ["brand.add", "brand.edit"], absentTexts: ["load.error"] } },
  // After settlement the creator can still reach the editor, to remove the branding.
  { name: "market-brand-settled-owner", path: MARKET, wallet: "connected", setup: (w) => { me(w); branded(w); settled(w); },
    expect: { texts: ["state.settled"], enabled: ["brand.edit"] } },
  { name: "market-brand-owner", path: MARKET, wallet: "connected", setup: (w) => { me(w); branded(w); },
    expect: { texts: ["brand.byCreator"], enabled: ["brand.edit"], absent: ["brand.add"] } },
  { name: "market-brand-read-failed", path: MARKET, wallet: "connected", setup: (w) => { branded(w); w.brandFail = true; },
    expect: { texts: ["stat.leverageNow", "about.dollar"], absentTexts: ["brand.byCreator", "load.error"] } },
  { name: "market-brand-closing", path: MARKET, wallet: "connected", setup: (w) => { branded(w); closing(w); },
    expect: { texts: ["brand.byCreator", "state.closing"], absent: ["brand.trade", "brand.stake"] } },

  // ---- the branding editor: who may edit, prefill, notices, invalid input, failed upload, preview ----
  { name: "brand-editor", path: EDITOR, wallet: "connected", setup: me,
    expect: { texts: ["brand.title", "brand.intro", "brand.name", "brand.logo", "brand.banner", "brand.description", "brand.strategy", "brand.links",
      "brand.risk", "brand.riskHint", "brand.imageHint", "media.publicNote", "brand.linksHint", "brand.emptyNote", "addr.pool"],
    disabled: ["brand.preview", "brand.uploadLogo", "brand.uploadBanner"], absent: ["brand.clear"], raw: { present: [POOL, "mNVDAB"] } } },
  { name: "brand-editor-prefilled", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); }, steps: [IMAGE_WAIT],
    expect: { enabled: ["brand.preview", "brand.clear", "brand.removeLogo", "brand.removeBanner"], absentTexts: ["brand.emptyNote", "brand.oldNote", "brand.hiddenNote"],
      selectors: ['[data-brand-image="shown"]', `input[data-brand-field="name"][value="${BRAND_NAME}"]`] } },
  { name: "brand-editor-not-creator", path: EDITOR, wallet: "connected", expect: { texts: ["brand.onlyCreator"], absent: ["brand.preview"] } },
  { name: "brand-editor-guest", path: EDITOR, wallet: "guest", setup: me, expect: { texts: ["wallet.needed", "brand.onlyCreator"], absent: ["brand.preview"] } },
  { name: "brand-editor-settled", path: EDITOR, wallet: "connected", setup: (w) => { me(w); settled(w); },
    expect: { texts: ["brand.settled"], absent: ["brand.preview", "brand.clear"] } },
  // A settled market's branding stays shown; its creator can still remove it.
  { name: "brand-editor-settled-branded", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); settled(w); },
    expect: { texts: ["brand.settled"], enabled: ["brand.clear"], absent: ["brand.preview"] } },
  { name: "brand-editor-hidden", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w, 0, {}, { hidden: true }); },
    expect: { texts: ["brand.hiddenNote"], enabled: ["brand.preview"] } },
  { name: "brand-editor-after-takeover", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w, 0, {}, { author: OTHER, current: false }); },
    expect: { texts: ["brand.oldNote", "brand.emptyNote"], disabled: ["brand.preview"], absent: ["brand.clear"] } },
  { name: "brand-editor-text-read-failed", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); w.textFail.add(DESC_CID); },
    steps: [{ wait: 300 }], expect: { texts: ["brand.textReadFailed"], enabled: ["brand.preview"] } },
  // The branding contract cannot be read at all (placeholder, no code, RPC down): no editor and no uploads, with a retry.
  { name: "brand-editor-read-failed", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.brandFail = true; },
    expect: { texts: ["brand.unreadable"], enabled: ["load.retry"], absent: ["brand.preview", "brand.uploadLogo"], absentTexts: ["brand.readFailed", "load.error"] } },
  // Only the record cannot be read: the contract is ours, so new branding can still be published.
  { name: "brand-editor-record-failed", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.brandRecFail = true; },
    expect: { texts: ["brand.readFailed", "brand.name"], absentTexts: ["brand.unreadable", "load.error"] } },
  { name: "brand-editor-other-factory", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.brandFactory = OTHER; },
    expect: { texts: ["brand.unavailable"], absent: ["brand.preview"] } },
  { name: "brand-editor-not-found", path: `/market/${addr("99")}/branding`, wallet: "connected", expect: { texts: ["load.notFound"], absent: ["brand.preview"] } },
  { name: "brand-editor-invalid", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ fill: [NAME, 0, "Bad\u202Ename"] }, { fill: [LINK, 0, "http://example.org"] }, { fill: [DESC, 0, "x".repeat(2_001)] }],
    expect: { texts: ["brand.nameChars", "brand.linkBad", "brand.textLong"], disabled: ["brand.preview"] } },
  // The contract also rejects a soft hyphen (U+00AD) and the other invisible characters of MarketBranding._forbidden.
  { name: "brand-editor-soft-hyphen", path: EDITOR, wallet: "connected", setup: me, steps: [{ fill: [NAME, 0, "Steady\u00ADRange"] }],
    expect: { texts: ["brand.nameChars"], disabled: ["brand.preview"] } },
  { name: "brand-editor-tag-char", path: EDITOR, wallet: "connected", setup: me, steps: [{ fill: [NAME, 0, "Steady\u{E0041}Range"] }],
    expect: { texts: ["brand.nameChars"], disabled: ["brand.preview"] } },
  { name: "brand-editor-upload-failed", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.uploadFail = "UPLOAD_RATE_LIMITED"; },
    steps: [{ file: [FILE, 0, PNG_FILE] }, { click: "brand.uploadLogo" }, { wait: 300 }],
    expect: { texts: ["brand.upRate"], enabled: ["brand.uploadLogo"], absent: ["brand.removeLogo"] } },
  { name: "brand-editor-preview", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); },
    steps: [{ wait: 300 }, { click: "brand.preview" }, IMAGE_WAIT],
    expect: { texts: ["brand.previewTitle", "brand.previewNote", "brand.factsTitle", "brand.byCreator", "brand.description", "brand.strategy",
      "addr.leverageToken", "fee.partsShort"],
      enabled: ["brand.publish", "brand.backToEdit"], raw: { present: [BRAND_NAME, "Steady NVDA exposure between 1.85x and 2.1x.", POOL, "xNVDA · sUSD"] } } },

  // ---- `/creator/<address>`: the markets a wallet runs now, with their branding ----
  { name: "creator-page", path: `/creator/${ME}`, wallet: "connected", setup: (w) => branded(w, 1, { name: "My TSLA Range" }), steps: [IMAGE_WAIT],
    expect: { texts: ["creator.title", "creator.wallet", "creator.about", "creator.you", "brand.byCreator"], absentTexts: ["creator.none"],
      enabled: [["brand.trade", 0], ["brand.stake", 0]], raw: { present: [ME, "My TSLA Range", "mTSLAB", POOL2], absent: ["mNVDAB"] } } },
  { name: "creator-page-none", path: `/creator/${addr("99")}`, wallet: "guest",
    expect: { texts: ["creator.none", "creator.wallet"], absentTexts: ["creator.you", "load.error"] } },
  // A creator whose only market is on a later registry page.
  { name: "creator-page-many", path: `/creator/${ME}`, wallet: "guest",
    setup: (w) => { many(w, 118); w.markets[1].info.creator = OTHER; w.markets[DEEP].info.creator = ME; }, steps: [ALL_PAGES],
    expect: { absentTexts: ["creator.none", "list.loading"], raw: { present: [extraAddr("7a", DEEP - 1)], absent: [POOL2] } } },

  // ---- `/creator/<address>`: profile, badge, live and reported figures, who opened and who runs each market ----
  { name: "creator-profile", path: `/creator/${ME}`, wallet: "connected", setup: (w) => { verified(w, ME, "steady_alpha"); reported(w, ME); poolReport(w, 1); },
    steps: [INFO_WAIT, IMAGE_WAIT],
    expect: { texts: ["profile.verified", "profile.badgeAbout", "profile.byWallet", "profile.bio", "stats.title", "stats.liveTitle", "stats.reportedTitle",
      "stats.reportedBy", "stats.valueNote", "stats.trust", "lead.sort.survival", "stats.survivalOf", "roles.opened", "roles.runs", "creator.runsTitle"],
    absentTexts: ["profile.hiddenNote", "stats.none", "profile.noVerifier", "creator.openedTitle"], enabled: ["profile.edit"],
    selectors: ['[data-reported="ok"]', '[data-profile="bio"] [data-flap-ipfs-text-state="ready"]', '[data-profile="header"] [data-brand-image="shown"]',
      '[data-username="steady_alpha"]'],
    raw: { present: ["steady_alpha", ME, PROFILE_BIO, "+3.45%", "-1.2%", "+22.1%", "12.5%", "$250,000", "50%", "$180,000", "+4.1%", "9%", "$90,000"] } } },
  { name: "creator-profile-unverified", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => profile(w, OTHER, { username: "plain_name" }),
    steps: [INFO_WAIT],
    expect: { texts: ["creator.wallet", "stats.none"], absentTexts: ["profile.verified", "profile.badgeAbout", "profile.bio", "creator.you"], absent: ["profile.edit"],
      raw: { present: ["plain_name", OTHER] } } },
  // A moderator hid the profile: no name, picture, text or badge; only the address.
  { name: "creator-profile-hidden", path: `/creator/${OTHER}`, wallet: "guest",
    setup: (w) => profile(w, OTHER, { username: "hidden_name", avatar: AVATAR_CID, bio: BIO_CID, verified: true, hidden: true }), steps: [INFO_WAIT],
    expect: { texts: ["profile.hiddenNote", "profile.hidden"], absentTexts: ["profile.verified", "profile.bio", "profile.byWallet"],
      selectors: ['[data-profile="header"] [data-avatar="none"]'], raw: { present: [OTHER], absent: ["hidden_name", PROFILE_BIO] } } },
  { name: "creator-no-profile", path: `/creator/${OTHER}`, wallet: "guest", steps: [INFO_WAIT],
    expect: { texts: ["profile.noName", "stats.none", "stats.na", "stats.valueNote"], absentTexts: ["profile.verified", "stats.reportedBy", "load.error"],
      selectors: ['[data-avatar="none"]', '[data-reported="none"]'], raw: { present: [OTHER, "$180,000"] } } },
  // Reported, but without enough history: every sentinel shows as unavailable and is never printed as a number.
  { name: "creator-stats-empty-history", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => reported(w, OTHER, EMPTY_HISTORY), steps: [INFO_WAIT],
    expect: { texts: ["stats.reportedBy", "stats.na"],
      raw: { absent: ["21,474,836", "42,949,672", "2147483648", "4294967295"] } } },
  { name: "creator-stats-stale", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => reported(w, OTHER, { asOf: w.now - 3n * DAYS }), steps: [INFO_WAIT],
    expect: { texts: ["stats.stale", "stats.na"], absentTexts: ["stats.reportedBy"], selectors: ['[data-reported="stale"]'],
      raw: { absent: ["+3.45%", "$250,000", "12.5%"] } } },
  { name: "creator-stats-version", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { reported(w, OTHER); w.statsVersion = 2; }, steps: [INFO_WAIT],
    expect: { texts: ["stats.version"], absentTexts: ["stats.reportedBy"], raw: { absent: ["+3.45%"] } } },
  // The directory cannot be read: the markets and their live figures still show.
  { name: "creator-dir-failed", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { w.dirFail = true; }, steps: [INFO_WAIT],
    expect: { texts: ["profile.readFailed", "stats.failed", "stat.leverageNow", "creator.runsTitle"], absentTexts: ["load.error", "creator.none"],
      raw: { present: [POOL, "$180,000"] } } },
  { name: "creator-no-verifier", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { w.verifier = NATIVE; }, steps: [INFO_WAIT],
    expect: { texts: ["profile.noVerifier"] } },
  // The verifier was set to zero (a leaked key) before its grants were revoked: a verified profile shows no badge.
  { name: "creator-badge-no-verifier", path: `/creator/${ME}`, wallet: "connected", setup: (w) => { verified(w, ME, "steady_alpha"); w.verifier = NATIVE; },
    steps: [INFO_WAIT], expect: { texts: ["profile.noVerifier"], absentTexts: ["profile.verified", "profile.badgeAbout"], raw: { present: ["steady_alpha"] } } },
  // A return capped at type(int32).max is shown as "more than" that figure.
  { name: "creator-stats-capped", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => reported(w, OTHER, { return30d: 2_147_483_647 }), steps: [INFO_WAIT],
    expect: { texts: ["stats.moreThan", "stats.reportedBy"] } },
  // The registry cannot be read: live figures are unavailable, never $0.
  { name: "creator-registry-failed", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { w.countFail = true; }, steps: [INFO_WAIT],
    expect: { texts: ["stats.na", "stats.liveTitle"], selectors: ['[data-live="na"]'], raw: { absent: ["$0"] } } },
  // After a takeover: the wallet that opened NVDA sees it under "opened", with the new operator; the operator's page names the opener.
  { name: "creator-takeover-opener", path: `/creator/${ME}`, wallet: "connected", setup: (w) => { poolReport(w, 0, { originalCreator: ME }); }, steps: [INFO_WAIT],
    expect: { texts: ["creator.openedTitle", "creator.openedAbout", "roles.opened", "roles.runs"],
      selectors: [`[data-creator="opened"] [data-market-roles="${lowerOf(POOL)}"]`], raw: { present: [POOL, POOL2, shortOf(OTHER)] } } },
  { name: "creator-takeover-operator", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { poolReport(w, 0, { originalCreator: ME }); }, steps: [INFO_WAIT],
    expect: { texts: ["roles.opened", "roles.runs"], absentTexts: ["creator.openedTitle"],
      selectors: [`[data-market-roles="${lowerOf(POOL)}"]`], raw: { present: [POOL, shortOf(ME), "+4.1%"] } } },
  // A settled market stays on the page of its last operator, with no live value and its reported figures.
  { name: "creator-settled", path: `/creator/${OTHER}`, wallet: "guest", setup: (w) => { settled(w); poolReport(w, 0, { settledAt: w.now - DAYS }); },
    steps: [INFO_WAIT],
    expect: { texts: ["state.settled", "roles.lastRun", "roles.opened"], absentTexts: ["roles.runs", "creator.none"], raw: { present: [POOL, "$0", "+4.1%"] } } },
  // Live figures cover every registry page: the wallet's only market is on a later page.
  { name: "creator-many-live", path: `/creator/${ME}`, wallet: "guest",
    setup: (w) => { many(w, 118); w.markets[1].info.creator = OTHER; w.markets[DEEP].info.creator = ME; reported(w, ME); }, steps: LIST_AND_INFO,
    expect: { texts: ["stats.reportedBy"], absentTexts: ["list.loading", "creator.none"], raw: { present: ["$180,000", "+3.45%"] } } },

  // ---- `/creators`: rankings over the directory list and every registry page ----
  { name: "creators", path: CREATORS, wallet: "guest", steps: [INFO_WAIT],
    expect: { texts: ["lead.title", "lead.about", "lead.sortBy", "lead.window", "stats.none", "lead.sort.value", "stats.live", "lead.sort.survival"],
      absentTexts: ["lead.empty", "load.error", "lead.dirFailed", "lead.infoFailed", "profile.noVerifier"],
      enabled: [["lead.view", 0], "lead.sort.drawdown", "lead.reverse", "lead.win.all"],
      selectors: [rank(1, ME), rank(2, OTHER)], raw: { present: [ME, OTHER, "$180,000"] } } },
  { name: "creators-reported", path: CREATORS, wallet: "guest", setup: twoCreators, steps: [INFO_WAIT, IMAGE_WAIT],
    expect: { texts: ["profile.verified", "stats.reportedBy", "stats.none"], selectors: [rank(1, ME), rank(2, OTHER), '[data-username="alpha_ranges"]'],
      raw: { present: ["alpha_ranges", "beta_runs", ALPHA, BETA, "+3.45%", "+9%", "12.5%", "$500,000"] } } },
  // Usernames are unique on chain; even if two wallets showed the same name, each row keeps its own full address.
  { name: "creators-duplicate-names", path: CREATORS, wallet: "guest",
    setup: (w) => { profile(w, ALPHA, { username: "same_name" }); profile(w, BETA, { username: "same_name", verified: true }); }, steps: [INFO_WAIT],
    expect: { selectors: [`[data-creator="${lowerOf(ALPHA)}"] [data-username="same_name"]`, `[data-creator="${lowerOf(BETA)}"] [data-username="same_name"]`],
      raw: { present: [ALPHA, BETA] } } },
  { name: "creators-hidden", path: CREATORS, wallet: "guest", setup: (w) => { profile(w, ALPHA, { username: "hidden_alpha", verified: true, hidden: true }); },
    steps: [INFO_WAIT],
    expect: { texts: ["profile.hidden"], absentTexts: ["profile.verified"], selectors: [`[data-creator="${lowerOf(ALPHA)}"]`],
      raw: { present: [ALPHA], absent: ["hidden_alpha"] } } },
  // A wallet whose only market is on a later registry page is ranked once every page is read.
  { name: "creators-many", path: CREATORS, wallet: "guest", setup: (w) => { many(w, 118); w.markets[DEEP].info.creator = ALPHA; }, steps: LIST_AND_INFO,
    expect: { absentTexts: ["list.loading", "lead.empty", "load.error"], selectors: [`[data-creator="${lowerOf(ALPHA)}"]`, rank(1, OTHER)],
      raw: { present: [ALPHA, "$21,240,000"] } } },
  { name: "creators-loading", path: CREATORS, wallet: "guest", setup: (w) => { many(w, 118); w.hangPools = new Set([w.markets[60].pool.toLowerCase()]); },
    expect: { texts: ["list.loading"], selectors: ["[aria-busy='true']"], absentTexts: ["lead.empty", "load.error"] } },
  { name: "creators-empty", path: CREATORS, wallet: "guest", setup: (w) => { w.markets = []; }, steps: [INFO_WAIT],
    expect: { texts: ["lead.empty"], absentTexts: ["load.error"] } },
  { name: "creators-dir-failed", path: CREATORS, wallet: "guest", setup: (w) => { w.dirFail = true; }, steps: [INFO_WAIT],
    expect: { texts: ["lead.dirFailed", "stats.failed"], enabled: ["load.retry"], absentTexts: ["load.error", "lead.empty"],
      raw: { present: [ME, OTHER, "$180,000"] } } },
  { name: "creators-stats-failed", path: CREATORS, wallet: "guest", setup: (w) => { twoCreators(w); w.statsFail = true; }, steps: [INFO_WAIT],
    expect: { texts: ["lead.infoFailed", "stats.failed"], enabled: ["load.retry"], raw: { present: ["alpha_ranges"], absent: ["+3.45%"] } } },
  // The last operator of a settled market is ranked too, with nothing running now.
  { name: "creators-settled", path: CREATORS, wallet: "guest", setup: (w) => { settled(w); }, steps: [INFO_WAIT],
    expect: { selectors: [rank(1, ME), rank(2, OTHER)], raw: { present: [OTHER, "$0"] } } },
  { name: "creators-stale", path: CREATORS, wallet: "guest", setup: (w) => { reported(w, ALPHA, { asOf: w.now - 3n * DAYS }); }, steps: [INFO_WAIT],
    expect: { texts: ["stats.stale"], raw: { absent: ["+3.45%"] } } },
  { name: "creators-over-bound", path: CREATORS, wallet: "guest",
    setup: (w) => { for (let i = 1; i <= LIST_MAX + 5; i++) w.directory.push(extraAddr("5a", i)); }, steps: [{ wait: 1_200 }],
    expect: { texts: ["lead.capped", "lead.unranked"], enabled: ["page.next"], absentTexts: ["load.error"] } },
  // Cheap profile entries before a reported creator do not push it out: it is kept and ranked.
  { name: "creators-directory-spam", path: CREATORS, wallet: "guest",
    setup: (w) => { for (let i = 1; i <= LIST_MAX + 5; i++) w.directory.push(extraAddr("5a", i)); reported(w, ALPHA); }, steps: [{ wait: 1_500 }],
    expect: { texts: ["lead.capped"], selectors: [rank(3, ALPHA)], absentTexts: ["load.error"] } },
  // A wallet with only a profile is listed unranked, never above real creators, also in reverse order.
  { name: "creators-profile-only-unranked", path: CREATORS, wallet: "guest", setup: (w) => profile(w, addr("01"), { username: "aaa_spam" }),
    steps: [INFO_WAIT, { click: "lead.reverse" }, { wait: 200 }],
    expect: { texts: ["lead.unranked"], selectors: [rank(1, ME), rank(2, OTHER), `[data-rank="none"][data-creator="${addr("01")}"]`],
      absentTexts: ["load.error"] } },
  // The registry cannot be read: live columns are unavailable (never $0), and only reported wallets are ranked.
  { name: "creators-registry-failed", path: CREATORS, wallet: "guest", setup: (w) => { w.countFail = true; reported(w, ALPHA); profile(w, BETA, { username: "beta_runs" }); },
    steps: [INFO_WAIT],
    expect: { texts: ["stats.na", "lead.unranked"], selectors: [rank(1, ALPHA), `[data-rank="none"][data-creator="${lowerOf(BETA)}"]`], raw: { absent: ["$0"] } } },
  // One market cannot be read: the live columns of every wallet are unavailable instead of understated.
  { name: "creators-list-partial", path: CREATORS, wallet: "guest", setup: (w) => { w.failPools = new Set([POOL.toLowerCase()]); }, steps: [INFO_WAIT],
    expect: { texts: ["lead.liveIncomplete", "stats.na"], raw: { absent: ["$180,000"] } } },
  // A wallet that opened a market (per the indexer) and runs nothing now is in the rankings even without a profile.
  { name: "creators-reported-opener", path: CREATORS, wallet: "guest", setup: (w) => { poolReport(w, 0, { originalCreator: BETA }); reported(w, BETA); w.directory = []; },
    steps: [LIST_AND_INFO[0], { wait: 800 }], expect: { selectors: [`[data-creator="${lowerOf(BETA)}"]`], raw: { present: [BETA] } } },
  { name: "creators-badge-no-verifier", path: CREATORS, wallet: "guest", setup: (w) => { verified(w, ALPHA, "alpha_ranges"); w.verifier = NATIVE; }, steps: [INFO_WAIT],
    expect: { texts: ["profile.noVerifier"], absentTexts: ["profile.verified"], raw: { present: ["alpha_ranges"] } } },

  // ---- `/profile`: edit your own profile ----
  { name: "profile-editor", path: PROFILE, wallet: "connected", steps: [INFO_WAIT],
    expect: { texts: ["profile.title", "profile.intro", "profile.username", "profile.usernameHint", "profile.avatar", "profile.bio", "profile.noSelfBadge",
      "brand.imageHint", "media.publicNote", "creator.wallet"], disabled: ["profile.save", "profile.uploadAvatar"], absent: ["profile.clear"],
    absentTexts: ["profile.readFailed", "profile.badgeLoss"], raw: { present: [ME] } } },
  { name: "profile-editor-prefilled", path: PROFILE, wallet: "connected", setup: (w) => verified(w, ME, "steady_alpha"), steps: [INFO_WAIT, IMAGE_WAIT],
    expect: { texts: ["profile.clearNote"], enabled: ["profile.save", "profile.clear", "profile.removeAvatar"], absentTexts: ["profile.badgeLoss"],
      selectors: [`${USERNAME_INPUT}[value="steady_alpha"]`, '[data-brand-image="shown"]'] } },
  { name: "profile-editor-guest", path: PROFILE, wallet: "guest", expect: { texts: ["wallet.needed", "profile.title"], absent: ["profile.save"] } },
  { name: "profile-editor-hidden", path: PROFILE, wallet: "connected", setup: (w) => profile(w, ME, { username: "x_hidden", hidden: true }), steps: [INFO_WAIT],
    expect: { texts: ["profile.hiddenOwn"], enabled: ["profile.save"] } },
  // The current profile cannot be read: nothing can be uploaded or saved (it could overwrite it), with a retry.
  { name: "profile-editor-read-failed", path: PROFILE, wallet: "connected", setup: (w) => { w.dirFail = true; },
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "my_name"] }, { file: [FILE, 0, PNG_FILE] }],
    expect: { texts: ["profile.readFailed", "profile.readFirst", "profile.username"], enabled: ["load.retry"], disabled: ["profile.save", "profile.uploadAvatar"],
      absentTexts: ["load.error"] } },
  { name: "profile-editor-invalid", path: PROFILE, wallet: "connected", steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "Bad Name"] }],
    expect: { texts: ["profile.nameBad"], disabled: ["profile.save"] } },
  { name: "profile-editor-badge-loss", path: PROFILE, wallet: "connected", setup: (w) => verified(w, ME, "steady_alpha"),
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "new_name"] }], expect: { texts: ["profile.badgeLoss"], enabled: ["profile.save"] } },
  { name: "profile-editor-bio-long", path: PROFILE, wallet: "connected",
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "my_name"] }, { fill: [BIO_INPUT, 0, "x".repeat(1_001)] }],
    expect: { texts: ["brand.textLong"], disabled: ["profile.save"] } },

  // ---- `/create`: strategy backtest (docs/BACKTEST.md). Every price is SYNTHETIC test data (klineRows); history is read only on Run. ----
  { name: "create-backtest-prompt", path: "/create", wallet: "connected",
    expect: { texts: ["bt.title", "bt.intro", "bt.window", "bt.prompt", "create.depositTitle"],
      enabled: ["bt.run", "bt.win.7d", "bt.win.30d", "bt.win.90d", "bt.win.1y", "bt.weekends"], disabled: ["create.open"],
      absentTexts: ["bt.sim", "bt.failed", "bt.none", "bt.loading", "load.error"] }, noCalls: ["readBinanceTokenKlines"] },
  { name: "create-backtest-own", path: "/create", wallet: "connected", steps: RUN_BT,
    expect: { texts: ["bt.sim", "bt.sourceOwn", "bt.address", "bt.span", "bt.tokenPrices", "bt.testnet", "bt.settingsChain", "bt.assume", "bt.net",
      "bt.exit", "bt.exitPart", "bt.exitNote",
      "bt.dd", "bt.rebalances", "bt.cost", "bt.funding", "bt.outside", "bt.blockedBuys", "bt.blockedSells", "bt.pauses", "bt.your", "bt.noRebalance",
      "bt.hold", "bt.return", "bt.hypo", "bt.hypoBadge", "bt.hypoNote", "bt.hypoBase", "bt.hypoCash", "bt.simBadge", "create.depositTitle"],
      absentTexts: ["bt.prompt", "bt.failed", "bt.none", "bt.noneTestnet", "bt.missing", "bt.stale", "bt.late", "bt.moves", "bt.settingsAssumed",
        "bt.wiped", "bt.dupes", "bt.dupesConflict", "load.error"],
      disabled: ["create.open"], enabled: ["bt.run"], raw: { present: [STOCK, "mNVDAB"] },
      selectors: ['[data-bt-row="range.conservative"]', '[data-bt-row="range.balanced"][data-bt-yours]', '[data-bt-row="range.aggressive"]',
        '[data-bt-row="range.advanced"]', '[data-bt-row="bt.noRebalance"]', '[data-bt-row="hold"]', '[data-bt="hypothetical"]', '[data-bt="simulation"]',
        '[data-bt="exit"]', '[data-bt="testnet"]'] },
    // Three endTime-only pages of the stock's own token, each with an abort signal (the mock refuses startTime like Binance).
    calls: [["readBinanceTokenKlines", null, [97, STOCK, "1h", 300, null, null, true]]] },
  // Binance refuses a test token (an API code): on BSC testnet that means no history, not a failure.
  { name: "create-backtest-refused", path: "/create", wallet: "connected", setup: (w) => { w.klineRefuse.add(klineKey(97, STOCK)); }, steps: RUN_BT,
    expect: { texts: ["bt.noneTestnet", "bt.testnet", "create.depositTitle"], absentTexts: ["bt.sim", "bt.failed", "bt.none", "load.error"],
      enabled: ["bt.run"] } },
  { name: "create-backtest-dupes", path: "/create", wallet: "connected", setup: (w) => { w.klines[klineKey(97, STOCK)] = { ...SWING, dupes: 4 }; },
    steps: RUN_BT, expect: { texts: ["bt.sim", "bt.dupesConflict", "bt.net"], absentTexts: ["bt.dupes", "load.error"], selectors: ['[data-bt="dupes"]'] } },
  { name: "create-backtest-dupes-same", path: "/create", wallet: "connected", setup: (w) => { w.klines[klineKey(97, STOCK)] = { ...SWING, dupes: 1 }; },
    steps: RUN_BT, expect: { texts: ["bt.sim", "bt.dupes", "bt.net"], absentTexts: ["bt.dupesConflict", "load.error"] } },
  { name: "create-backtest-none", path: "/create", wallet: "connected", steps: [{ click: "mTSLAB" }, ...RUN_BT],
    expect: { texts: ["bt.noneTestnet", "create.depositTitle"], absentTexts: ["bt.sim", "bt.failed", "load.error"], enabled: ["bt.run"] } },
  { name: "create-backtest-failed", path: "/create", wallet: "connected",
    setup: (w) => { w.klineFail.add(klineKey(97, STOCK)); }, steps: RUN_BT,
    expect: { texts: ["bt.failed", "create.depositTitle", "create.levStock", "create.stakeTitle"], enabled: ["load.retry", "bt.run"],
      absentTexts: ["bt.sim", "bt.none", "load.error"] } },
  { name: "create-backtest-loading", path: "/create", wallet: "connected", setup: (w) => { w.klineHang.add(klineKey(97, STOCK)); },
    steps: [{ click: "bt.run" }, { wait: 300 }],
    expect: { texts: ["bt.loading", "create.depositTitle", "create.stakeTitle"], absentTexts: ["bt.sim", "bt.prompt", "load.error"],
      selectors: ['[role="status"][aria-busy="true"]'] } },
  { name: "create-backtest-incomplete", path: "/create", wallet: "connected",
    setup: (w) => { w.klines[klineKey(97, STOCK)] = { ...SWING, lateDays: 25, staleDays: 2, gap: [12, 10], crash: { daysAgo: 6, factor: 0.6 } }; },
    steps: RUN_BT,
    expect: { texts: ["bt.sim", "bt.missing", "bt.late", "bt.stale", "bt.moves", "bt.net"] } },
  { name: "create-backtest-wiped", path: "/create", wallet: "connected",
    setup: (w) => { w.klines[klineKey(97, STOCK)] = { ...SWING, amp: 0.05, crash: { daysAgo: 10, factor: 0.2 } }; }, steps: RUN_BT,
    expect: { texts: ["bt.sim", "bt.wiped", "bt.moves"] } },
  { name: "create-backtest-assumed", path: "/create", wallet: "connected", setup: (w) => { w.riskFail = true; w.feesFail = true; }, steps: RUN_BT,
    expect: { texts: ["bt.sim", "bt.settingsAssumed", "bt.assumedStock", "bt.assumedFees", "bt.net"], absentTexts: ["bt.settingsChain", "load.error"] } },
  { name: "create-backtest-weekends", path: "/create", wallet: "connected", steps: [{ click: "bt.weekends" }, ...RUN_BT],
    expect: { texts: ["bt.sim", "bt.net", "bt.hold"], absentTexts: ["bt.empty"] } },
  // With an empty form the dollar side is the most the chosen setting (balanced, 1.5x) allows: the conservative target (1.45x) rejects it.
  { name: "create-backtest-default-split", path: "/create", wallet: "connected", steps: RUN_BT,
    expect: { texts: ["bt.invalid", "bt.net"], selectors: ['[data-bt-row="range.conservative"]'] } },
  { name: "create-backtest-split", path: "/create", wallet: "connected",
    steps: [{ fill: [BT_AMOUNT, 0, "10"] }, { fill: [BT_AMOUNT, 1, "4"] }, ...RUN_BT], expect: { texts: ["bt.net", "create.start"], absentTexts: ["bt.invalid"] } },
  { name: "create-backtest-split-too-big", path: "/create", wallet: "connected",
    steps: [{ fill: [BT_AMOUNT, 0, "10"] }, { fill: [BT_AMOUNT, 1, "5"] }, ...RUN_BT], expect: { texts: ["bt.invalid", "bt.net"] } },
  { name: "create-backtest-preset", path: "/create", wallet: "connected", steps: [...RUN_BT, { click: "range.aggressive" }],
    expect: { texts: ["bt.sim", "bt.your"], selectors: ['[data-bt-row="range.aggressive"][data-bt-yours]'] } },
  { name: "create-backtest-7d", path: "/create", wallet: "connected", steps: [{ click: "bt.win.7d" }, ...RUN_BT],
    expect: { texts: ["bt.sim", "bt.every.15m"] }, calls: [["readBinanceTokenKlines", null, [97, STOCK, "15m", 300]]] },
  { name: "create-backtest-1y", path: "/create", wallet: "connected", steps: [{ click: "bt.win.1y" }, ...RUN_BT],
    expect: { texts: ["bt.sim", "bt.every.12h"] }, calls: [["readBinanceTokenKlines", null, [97, STOCK, "12h", 300]]] },
  { name: "create-backtest-guest", path: "/create", wallet: "guest", steps: RUN_BT,
    expect: { texts: ["bt.sim", "bt.net", "wallet.needed"], disabled: ["create.open"] } },
];

// ---------------------------------------------------------------------------------------------
// Flows (zh, H5): steps run in order, then the expectations and the recorded host calls are checked.
// Steps: { click: key | [key, n] }, { fill: [selector, n, text] }, { check: n } (n-th checkbox), { wait: ms }.
// `calls` lists [method, functionName?, args?] that must have been made; `noCalls` lists methods that must not.
// ---------------------------------------------------------------------------------------------
const MIN_X = ((1800n * E18 - 1000n) * 995n / 1000n).toString();
const AMOUNT = 'input[placeholder="0.0"]';
const LOTS = 'input[placeholder="1"]';
/** The minimum the Mini App must send: the fresh quote less 0.5%. */
const min = (v) => ((v * 9_950n) / 10_000n).toString();
const q = (fn, amount) => lensOut(makeWorld(0), POOL, fn, amount);
const TEN = (10n * E18).toString();
const ONE = E18.toString();
const withdraw = (action, amount = "10") => [{ click: "tab.withdraw" }, { click: [action, 0] }, { fill: [AMOUNT, 0, amount] }, { wait: 300 }];
const submit = (action) => ({ click: [action, -1] });

export const FLOWS = [
  // Deposit to sUSD: exact-amount approval to the gateway through the stock handle, then the gateway call with the quoted minimum.
  { name: "deposit-dollar", path: MARKET, wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.approve"), { wait: 500 }],
    calls: [["simulateContract", "approve", [GATEWAY, ONE]], ["simulateContract", "depositDollar", [POOL, ONE, min(q("quoteMintDollar", E18)[0])]],
      ["writeContract", "depositDollar"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "deposit-dollar-quote", path: MARKET, wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["confirm.minOut", "fee.taken", "confirm.levAfter"], raw: { present: ["≈ 2.0019x", "0.1%"] }, enabled: [["action.earn", -1]] },
    noCalls: ["simulateContract"] },
  { name: "deposit-dollar-enough-allowance", path: MARKET, wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.earn"), { wait: 400 }],
    calls: [["simulateContract", "depositDollar", [POOL, ONE, min(q("quoteMintDollar", E18)[0])]], ["writeContract", "depositDollar"]],
    noCalls: ["approveErc20"], expect: { texts: ["tx.success"] } },
  // Deposit to leverage: risk dialog first, the quote shows the leverage after the deposit.
  { name: "deposit-leverage", path: MARKET, wallet: "connected",
    steps: [{ click: ["action.leverage", 0] }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.leverage"), { check: 0 },
      { click: "risk.continue" }, submit("action.leverage"), { wait: 400 }],
    calls: [["simulateContract", "depositLeverage", [POOL, ONE, min(q("quoteMintLeverage", E18)[0])]], ["writeContract", "depositLeverage"], ["waitForTx"]],
    expect: { texts: ["tx.success", "about.leverage"] } },
  { name: "deposit-leverage-quote", path: MARKET, wallet: "connected",
    steps: [{ click: ["action.leverage", 0] }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["confirm.levAfter", "about.leverage"], raw: { present: ["≈ 1.998x", "0.4%"] } }, noCalls: ["simulateContract"] },
  { name: "deposit-leverage-risk-cancel", path: MARKET, wallet: "connected",
    steps: [{ click: ["action.leverage", 0] }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.leverage"), { click: "risk.cancel" }],
    noCalls: ["simulateContract"], expect: { absentTexts: ["tx.success"] } },
  // While the quote for a new amount is loading (or failed), the old quote is not used.
  { name: "deposit-stale-quote", path: MARKET, wallet: "connected", setup: (w) => { w.lens.hang.add((1000n * E18).toString()); },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, { fill: [AMOUNT, 0, "1000"] }, { wait: 300 }],
    expect: { disabled: [["action.earn", -1]] }, noCalls: ["simulateContract"] },
  { name: "deposit-failed-quote", path: MARKET, wallet: "connected", setup: (w) => { w.lens.fail.add((1000n * E18).toString()); },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, { fill: [AMOUNT, 0, "1000"] }, { wait: 300 }],
    expect: { disabled: [["action.earn", -1]] }, noCalls: ["simulateContract"] },
  { name: "deposit-blocked", path: MARKET, wallet: "connected", setup: (w) => { w.lens.allowed.quoteMintDollar = false; w.allowance = 0n; },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["gate.depositClosed"], disabled: [["action.approve", -1]] }, noCalls: ["simulateContract"] },
  { name: "deposit-over-balance", path: MARKET, wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "500"] }, { wait: 300 }, submit("action.earn"), { wait: 300 }],
    expect: { texts: ["err.balance"] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "stake-wallet-susd", path: MARKET, wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [{ click: ["action.stake", 0] }, { fill: [AMOUNT, 0, "10"] }, { wait: 300 }, submit("action.approve"), { wait: 500 }],
    calls: [["simulateContract", "approve", [GATEWAY, TEN]], ["simulateContract", "stake", [POOL, TEN]], ["writeContract", "stake"]],
    expect: { texts: ["tx.success"] } },
  { name: "withdraw-unstake", path: MARKET, wallet: "connected",
    steps: [...withdraw("action.unstake"), submit("action.unstake"), { wait: 400 }],
    calls: [["simulateContract", "unstake", [POOL, TEN]], ["writeContract", "unstake"]], noCalls: ["approveErc20"],
    expect: { texts: ["tx.success", "about.unstake"] } },
  { name: "withdraw-unstake-and-redeem", path: MARKET, wallet: "connected",
    steps: [...withdraw("action.sell"), submit("action.sell"), { wait: 400 }],
    calls: [["simulateContract", "unstakeAndRedeem", [POOL, TEN, min(q("quoteRedeemDollar", 10n * E18)[0]), "0"]]],
    expect: { texts: ["tx.success", "fee.sell"] } },
  { name: "withdraw-redeem-wallet-susd", path: MARKET, wallet: "connected",
    steps: [...withdraw("action.sellWallet"), submit("action.sellWallet"), { wait: 400 }],
    calls: [["simulateContract", "redeemDollar", [POOL, TEN, min(q("quoteRedeemDollar", 10n * E18)[0]), "0"]]],
    expect: { texts: ["tx.success"] } },
  // Redeem the leveraged token: approve it to the gateway first, then redeemLeverage.
  { name: "withdraw-redeem-leverage", path: MARKET, wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [...withdraw("action.redeemX", "1"), submit("action.approve"), { wait: 500 }],
    calls: [["simulateContract", "approve", [GATEWAY, ONE]], ["simulateContract", "redeemLeverage", [POOL, ONE, min(q("quoteRedeemLeverage", E18)[0])]],
      ["writeContract", "redeemLeverage"]],
    expect: { texts: ["tx.success"] } },
  // A price too old for a normal redeem: the redeem is closed, the pair exit stays open.
  { name: "withdraw-redeem-leverage-closed", path: MARKET, wallet: "connected",
    setup: (w) => { w.markets[0].gates.redeemX = false; view(w, { priceAge: 5n * 3_600n }); },
    steps: [...withdraw("action.redeemX", "1")],
    expect: { texts: ["gate.redeemXClosed", "stat.priceAgeH"], disabled: [["action.redeemX", -1]], enabled: [["action.pair", 0]] }, noCalls: ["simulateContract"] },
  { name: "withdraw-pair-exit", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].gates.redeemX = false; w.allowance = 0n; },
    steps: [...withdraw("action.pair", "1"), submit("action.approve"), { wait: 500 }],
    calls: [["simulateContract", "approve", [GATEWAY, ONE]],
      ["simulateContract", "pairExit", [POOL, ONE, min(q("quoteRedeemPair", E18)[1]), "0"]], ["writeContract", "pairExit"]],
    expect: { texts: ["tx.success"] } },
  { name: "withdraw-pair-quote", path: MARKET, wallet: "connected",
    steps: [...withdraw("action.pair", "1")], expect: { texts: ["confirm.susdUsed", "fee.taken"], enabled: [["action.pair", -1]] }, noCalls: ["simulateContract"] },
  { name: "withdraw-pair-short", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].acct.stake = 0n; w.markets[0].acct.dollarBalance = 0n; },
    steps: [...withdraw("action.pair", "1")],
    expect: { texts: ["hint.pairSusd"], disabled: [["action.pair", -1]] }, noCalls: ["simulateContract"] },
  { name: "withdraw-operator-blocked", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].acct.operatorBlocked = true; },
    steps: [...withdraw("action.unstake")],
    expect: { texts: ["note.blocked"], disabled: [["action.unstake", -1]] }, noCalls: ["simulateContract"] },
  { name: "rewards-claim", path: MARKET, wallet: "connected",
    steps: [{ click: "tab.rewards" }, { wait: 200 }, { click: "action.claim" }, { wait: 400 }],
    calls: [["simulateContract", "claim", [POOL]], ["writeContract", "claim"], ["waitForTx"]],
    expect: { texts: ["rewards.pending", "rewards.perDay", "tx.success"] } },
  { name: "rewards-nothing", path: MARKET, wallet: "connected",
    setup: (w) => Object.assign(w.markets[0].acct, { pendingReward: 0n, pendingStock: 0n, pendingExtra: 0n }),
    steps: [{ click: "tab.rewards" }, { wait: 200 }], expect: { disabled: ["action.claim"] }, noCalls: ["simulateContract"] },
  // Coin sale: buy N lots is payable with exactly N x the lot price.
  { name: "coin-buy-lots", path: "/coin", wallet: "connected",
    steps: [{ fill: [LOTS, 0, "3"] }, { wait: 200 }, { click: "coin.buy" }, { wait: 400 }],
    calls: [["simulateContract", "buyLots", [3]], ["simulateValue", "buyLots", [(3n * E16).toString()]], ["writeContract", "buyLots"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "coin-buy-too-many", path: "/coin", wallet: "connected",
    steps: [{ fill: [LOTS, 0, "900"] }, { wait: 200 }], expect: { texts: ["coin.tooMany"], disabled: ["coin.buy"] }, noCalls: ["simulateContract"] },
  { name: "coin-buy-not-enough-bnb", path: "/coin", wallet: "connected", setup: (w) => { w.bnb = E16; },
    steps: [{ fill: [LOTS, 0, "3"] }, { wait: 200 }], expect: { texts: ["err.balance"], disabled: ["coin.buy"] }, noCalls: ["simulateContract"] },
  { name: "coin-launch", path: "/coin", wallet: "connected", setup: soldOut,
    steps: [{ click: "coin.launch" }, { wait: 400 }],
    calls: [["simulateContract", "launch"], ["writeContract", "launch"], ["waitForTx"]], expect: { texts: ["tx.success"] } },
  { name: "coin-fail", path: "/coin", wallet: "connected", setup: (w) => { w.sale.deadline = w.now - 60n; },
    steps: [{ click: "coin.fail" }, { wait: 400 }], calls: [["simulateContract", "fail"], ["writeContract", "fail"]], expect: { texts: ["tx.success"] } },
  { name: "coin-refund", path: "/coin", wallet: "connected", setup: (w) => failed(w),
    steps: [{ click: "coin.refund" }, { wait: 400 }], calls: [["simulateContract", "refund"], ["writeContract", "refund"]], expect: { texts: ["tx.success"] } },
  { name: "coin-claim", path: "/coin", wallet: "connected", setup: launched,
    steps: [{ click: "coin.claim" }, { wait: 400 }], calls: [["simulateContract", "claim"], ["writeContract", "claim"]], expect: { texts: ["tx.success"] } },
  { name: "coin-drip", path: "/coin", wallet: "connected", setup: launched,
    steps: [{ click: "coin.drip" }, { wait: 400 }], calls: [["simulateContract", "drip"], ["writeContract", "drip"]], expect: { texts: ["tx.success"] } },
  { name: "coin-cycle", path: "/coin", wallet: "connected", setup: launched,
    steps: [{ click: "coin.cycle" }, { wait: 400 }], calls: [["simulateContract", "cycle"], ["writeContract", "cycle"]], expect: { texts: ["tx.success"] } },
  { name: "wallet-rejected", path: "/coin", wallet: "connected", setup: (w) => { w.reject = true; },
    steps: [{ click: "coin.buy" }, { wait: 300 }], expect: { texts: ["tx.rejected"] } },
  // Common reverts are explained in the user's language; unknown ones show the generic text, never the raw name.
  { name: "revert-mapped", path: MARKET, wallet: "connected", setup: (w) => { w.revert = "StalePrice"; },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.earn"), { wait: 300 }],
    expect: { texts: ["err.stalePrice"], raw: { absent: ["StalePrice"] } } },
  { name: "revert-unknown", path: MARKET, wallet: "connected", setup: (w) => { w.revert = "SomeNewError"; },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }, submit("action.earn"), { wait: 300 }],
    expect: { texts: ["err.other"], raw: { absent: ["SomeNewError"] } } },
  { name: "route-coin", path: "/", wallet: "connected", steps: [{ click: "coin.open" }, { wait: 300 }],
    calls: [["push", "/coin"]], expect: { texts: ["coin.about"] } },

  // ---- named reasons, delays, opening a market ----
  { name: "route-create", path: "/", wallet: "connected", steps: [{ click: "home.create" }, { wait: 300 }],
    calls: [["push", "/create"]], expect: { texts: ["create.title", "create.stakeTitle"] } },
  { name: "deposit-reason-price-old", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].depStatus.dollar = 4; },
    steps: [{ fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["dep.priceOld"], disabled: [["action.earn", -1]] }, noCalls: ["simulateContract"] },
  { name: "deposit-reason-no-room", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].depStatus.leverage = 5; },
    steps: [{ click: ["action.leverage", 0] }, { fill: [AMOUNT, 0, "1"] }, { wait: 300 }],
    expect: { texts: ["dep.noRoom"], disabled: [["action.leverage", -1]] }, noCalls: ["simulateContract"] },
  { name: "withdraw-delay-request", path: MARKET, wallet: "connected", setup: (w) => delay(w),
    steps: [...withdraw("action.unstake"), { click: ["action.requestUnstake", -1] }, { wait: 400 }],
    calls: [["simulateContract", "requestUnstake", [POOL, TEN]], ["writeContract", "requestUnstake"]], noCalls: ["approveErc20"],
    expect: { texts: ["delay.about", "tx.success"] } },
  { name: "withdraw-delay-waiting", path: MARKET, wallet: "connected", setup: (w) => delay(w, { amount: 1_000n * E18, readyAt: w.now + 1_800n }),
    steps: [...withdraw("action.unstake")],
    expect: { texts: ["delay.waiting"], disabled: [["action.unstake", -1]] }, noCalls: ["simulateContract"] },
  { name: "withdraw-delay-ready", path: MARKET, wallet: "connected", setup: (w) => delay(w, { amount: 1_000n * E18, readyAt: w.now - 60n }),
    steps: [...withdraw("action.unstake"), submit("action.unstake"), { wait: 400 }],
    calls: [["simulateContract", "unstake", [POOL, TEN]], ["writeContract", "unstake"]], expect: { texts: ["tx.success"] } },
  // A stake-funded pair exit asks for the delay too, for the part taken from the stake.
  { name: "withdraw-delay-pair", path: MARKET, wallet: "connected", setup: (w) => { delay(w); w.markets[0].gates.redeemX = false; },
    steps: [...withdraw("action.pair", "1"), { click: ["action.requestUnstake", -1] }, { wait: 400 }],
    calls: [["simulateContract", "requestUnstake", [POOL, q("quoteRedeemPair", E18)[0].toString()]]], expect: { texts: ["tx.success"] } },
  { name: "campaign-start", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].info.creator = ME; w.allowance = 0n; },
    steps: [{ fill: ['input[placeholder="300000"]', 0, "10"] }, { click: "campaign.start" }, { wait: 650 }],
    calls: [["simulateContract", "approve", [FACTORY, TEN]], ["simulateContract", "fundCampaign", [POOL, TEN, "2592000"]], ["writeContract", "fundCampaign"]] },
  { name: "campaign-refund", path: MARKET, wallet: "connected", setup: (w) => { w.refund = E18; },
    steps: [{ click: "campaign.refund" }, { wait: 500 }], calls: [["writeContract", "claimUnusedCampaign"]] },
  { name: "create-fee-limit", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { click: "create.custom" }, { click: "0.3%" }],
    expect: { texts: ["fee.bounds"], disabled: ["create.open"] }, noCalls: ["simulateContract"] },
  { name: "create-aggressive", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT,0,"10"] }, { fill: ['input[type="range"]',0,"160"] }, { fill: ['input[type="range"]',1,"190"] }, { click:"range.aggressive" }, { click:"create.open" }, { wait:650 }],
    calls: [["simulateContract","createRange",[STOCK,TEN,"0",MIN_X,"160","190","0","0","0","185"]],["writeContract","createRange"]] },
  { name: "create-custom", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { click: "create.custom" }, { fill: ['input[type="range"]', 0, "160"] }, { fill: ['input[type="range"]', 1, "190"] }, { click: "range.advanced" }, { fill: ['input[type="range"]',2,"80"] }, { click: "0.05%" }, { click: "0.2%" }, { click: "create.open" }, { wait: 650 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "160", "190", "5", "20", "80", "0"]], ["writeContract", "createRange"]] },
  { name: "create-below-minimum", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "1"] }], expect: { texts: ["create.minimum"], disabled: ["create.open"] }, noCalls: ["simulateContract"] },
  { name: "custom-fee-change", path: MARKET, wallet: "connected", setup: (w) => { w.custom = true; w.markets[0].info.creator = ME; },
    steps: [{ click: "0.05%" }, { click: "+0.01%" }, { click: "create.save" }, { wait: 500 }],
    calls: [["simulateContract", "changeFees", [POOL, "5", "16"]], ["writeContract", "changeFees"]] },
  { name: "create-market", path: "/create", wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { fill: [AMOUNT, 1, "4"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    // The coin approval is exactly MarketFactory.stakeFor(NVDA): 1.25 x the plain stake, as NVDA already has an open market.
    calls: [["simulateContract", "approve", [FACTORY, NVDA_BOND.toString()]], ["simulateContract", "approve", [FACTORY, (14n * E18).toString()]],
      ["simulateContract", "createRange", [STOCK, TEN, (4n * E18).toString(), MIN_X, "140", "160", "0", "0", "0", "0"]], ["writeContract", "createRange"],
      ["waitForTx"], ["push", `/market/${POOL}`]] },
  { name: "create-market-leverage-only", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X,"140","160","0","0","0","0"]]], noCalls: ["approveErc20"] },
  { name: "create-market-free-stock", path: "/create", wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [{ click: "mAAPLB" }, { fill: ['input[type="range"]',0,"190"] }, { fill: ['input[type="range"]',1,"210"] }, { fill: [AMOUNT, 0, "10"] }, { fill: [AMOUNT, 1, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    calls: [["simulateContract", "approve", [FACTORY, STAKE.toString()]], ["simulateContract", "approve", [FACTORY, (20n * E18).toString()]],
      ["simulateContract", "createRange", [FREE_STOCK, TEN, TEN, MIN_X,"190","210","0","0","0","0"]]] },
  { name: "create-dollar-too-big", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { fill: [AMOUNT, 1, "6"] }, { wait: 300 }],
    expect: { texts: ["create.dollarTooBig", "create.dolHint"], disabled: ["create.open"] }, noCalls: ["simulateContract"] },
  { name: "create-over-stock-balance", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "500"] }, { wait: 300 }], expect: { texts: ["err.balance"], disabled: ["create.open"] }, noCalls: ["simulateContract"] },
  { name: "create-revert-mapped", path: "/create", wallet: "connected", setup: (w) => { w.revert = "SeedTooSmall"; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 500 }],
    expect: { texts: ["err.seedTooSmall"], raw: { absent: ["SeedTooSmall"] } } },

  // ---- closing and settlement writes ----
  { name: "close-request", path: MARKET, wallet: "connected", setup: me,
    steps: [{ click: "close.request" }, { wait: 400 }],
    calls: [["simulateContract", "requestClose", [POOL]], ["writeContract", "requestClose"], ["waitForTx"]], expect: { texts: ["tx.success"] } },
  { name: "close-flag", path: MARKET, wallet: "connected", setup: (w) => { Object.assign(w.markets[0].cs, { inactiveNow: true, valueUsd: 500n * E18 }); },
    steps: [{ click: "close.flag" }, { wait: 400 }], calls: [["simulateContract", "flag", [POOL]], ["writeContract", "flag"]], expect: { texts: ["tx.success"] } },
  { name: "close-unflag", path: MARKET, wallet: "connected", setup: (w) => { w.markets[0].info.inactiveSince = w.now - 2n * DAYS; },
    steps: [{ click: "close.unflag" }, { wait: 400 }], calls: [["simulateContract", "unflag", [POOL]], ["writeContract", "unflag"]], expect: { texts: ["tx.success"] } },
  { name: "close-inactive", path: MARKET, wallet: "connected",
    setup: (w) => { Object.assign(w.markets[0].cs, { inactiveNow: true, inactiveReady: true }); w.markets[0].info.inactiveSince = w.now - 15n * DAYS; },
    steps: [{ click: "close.inactive" }, { wait: 400 }], calls: [["simulateContract", "closeInactive", [POOL]], ["writeContract", "closeInactive"]],
    expect: { texts: ["tx.success"] } },
  { name: "close-broken", path: MARKET, wallet: "connected", setup: (w) => { Object.assign(w.markets[0].cs, { delisted: true, brokenReady: true }); },
    steps: [{ click: "close.broken" }, { wait: 400 }], calls: [["simulateContract", "closeBroken", [POOL]], ["writeContract", "closeBroken"]],
    expect: { texts: ["tx.success"] } },
  { name: "close-take-over", path: MARKET, wallet: "connected", setup: (w) => { closing(w); w.allowance = 0n; },
    steps: [{ click: "close.takeOver" }, { wait: 600 }],
    calls: [["simulateContract", "approve", [FACTORY, STAKE.toString()]], ["simulateContract", "takeOver", [POOL]], ["writeContract", "takeOver"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  // Other open markets of the stock: the approval is exactly MarketFactory.takeOverStake(pool), not the plain stake.
  { name: "close-take-over-bond", path: MARKET, wallet: "connected", setup: (w) => { closing(w); moreActive(w, STOCK, 2); w.allowance = 0n; },
    steps: [{ click: "close.takeOver" }, { wait: 600 }],
    calls: [["simulateContract", "approve", [FACTORY, ((STAKE * 15_000n) / 10_000n).toString()]], ["simulateContract", "takeOver", [POOL]], ["writeContract", "takeOver"]],
    expect: { texts: ["tx.success"] } },
  // Another market of the stock opens after the page loaded: nothing is approved, and the new amount is named.
  { name: "close-take-over-stake-changed", path: MARKET, wallet: "connected", setup: (w) => { closing(w); w.allowance = 0n; },
    acts: { bump: (w) => moreActive(w) }, steps: [{ act: "bump" }, { click: "close.takeOver" }, { wait: 500 }],
    expect: { texts: ["close.stakeChanged"], raw: { present: [moreText((STAKE * 12_500n) / 10_000n)] } }, noCalls: ["simulateContract", "writeContract"] },
  { name: "close-take-over-allowed", path: MARKET, wallet: "connected", setup: (w) => closing(w),
    steps: [{ click: "close.takeOver" }, { wait: 500 }], calls: [["simulateContract", "takeOver", [POOL]]], noCalls: ["approveErc20"], expect: { texts: ["tx.success"] } },
  { name: "close-settle", path: MARKET, wallet: "connected", setup: (w) => closing(w, 1, true),
    steps: [{ click: "close.settle" }, { wait: 400 }], calls: [["simulateContract", "settle", [POOL]], ["writeContract", "settle"]], expect: { texts: ["tx.success"] } },
  { name: "close-settle-stale-price", path: MARKET, wallet: "connected", setup: (w) => { closing(w, 1, true); w.revert = "StalePrice"; },
    steps: [{ click: "close.settle" }, { wait: 400 }], expect: { texts: ["err.stalePrice"], raw: { absent: ["StalePrice"] } } },
  { name: "close-revert-notice", path: MARKET, wallet: "connected", setup: (w) => { closing(w, 1, true); w.revert = "NoticeNotElapsed"; },
    steps: [{ click: "close.settle" }, { wait: 400 }], expect: { texts: ["err.noticeNotElapsed"] } },
  { name: "settle-unstake", path: MARKET, wallet: "connected", setup: (w) => settled(w),
    steps: [{ click: "settle.unstake" }, { wait: 400 }], calls: [["simulateContract", "unstake", [POOL, (1_000n * E18).toString()]], ["writeContract", "unstake"]],
    expect: { texts: ["tx.success"] } },
  { name: "settle-unstake-delay", path: MARKET, wallet: "connected", setup: (w) => { settled(w); delay(w); },
    steps: [{ click: "action.requestUnstake" }, { wait: 400 }], calls: [["simulateContract", "requestUnstake", [POOL, (1_000n * E18).toString()]]],
    expect: { texts: ["tx.success"] } },
  // Claim: exact-amount approvals of sUSD and the leveraged token to the settlement vault, then claim of exactly what the wallet holds.
  { name: "settle-claim", path: MARKET, wallet: "connected", setup: (w) => { settled(w); w.allowance = 0n; },
    steps: [{ click: "settle.claim" }, { wait: 700 }],
    calls: [["simulateContract", "approve", [SETTLEMENT, (200n * E18).toString()]], ["simulateContract", "approve", [SETTLEMENT, (40n * E18).toString()]],
      ["simulateContract", "claim", [POOL, (200n * E18).toString(), (40n * E18).toString()]], ["writeContract", "claim"], ["waitForTx"]],
    expect: { texts: ["tx.success"] } },
  { name: "settle-claim-approved", path: MARKET, wallet: "connected", setup: (w) => settled(w),
    steps: [{ click: "settle.claim" }, { wait: 500 }],
    calls: [["simulateContract", "claim", [POOL, (200n * E18).toString(), (40n * E18).toString()]]], noCalls: ["approveErc20"], expect: { texts: ["tx.success"] } },
  { name: "settle-claim-only-x", path: MARKET, wallet: "connected", setup: (w) => { settled(w); w.allowance = 0n; w.markets[0].acct.dollarBalance = 0n; },
    steps: [{ click: "settle.claim" }, { wait: 600 }],
    calls: [["simulateContract", "approve", [SETTLEMENT, (40n * E18).toString()]], ["simulateContract", "claim", [POOL, "0", (40n * E18).toString()]]],
    expect: { texts: ["tx.success"] } },
  { name: "me-settled-claim", path: "/me", wallet: "connected", setup: (w) => settled(w),
    steps: [{ click: "settle.claim" }, { wait: 600 }],
    calls: [["simulateContract", "claim", [POOL, (200n * E18).toString(), (40n * E18).toString()]], ["writeContract", "claim"]], expect: { texts: ["tx.success"] } },
  { name: "member-stake", path: "/me", wallet: "connected", setup: (w) => { w.allowance = 0n; },
    steps: [{ fill: ['input[placeholder="10000"]',0,"10000"] }, { click:"member.add" }, { wait:500 }],
    calls: [["simulateContract","approve"],["simulateContract","stakeMore",[(10000n*E18).toString()]],["writeContract","stakeMore"]] },
  { name: "member-withdraw", path: "/me", wallet: "connected", setup: (w) => { w.member = 10000n*E18; },
    steps: [{ fill: ['input[placeholder="10000"]',0,"10"] }, { click:"member.remove" }, { wait:500 }],
    calls: [["simulateContract","unstakeMore",[TEN]],["writeContract","unstakeMore"]] },
  { name: "me-claim-commission", path: "/me", wallet: "connected", setup: (w) => { w.commission = E18; },
    steps: [{ click: "me.claimFees" }, { wait: 400 }], calls: [["simulateContract", "claim"], ["writeContract", "claim"]], expect: { texts: ["tx.success"] } },
  { name: "me-withdraw-owed", path: "/me", wallet: "connected", setup: (w) => { w.owed = 5n * E18; },
    steps: [{ click: "me.withdrawOwed" }, { wait: 400 }], calls: [["simulateContract", "withdrawOwed"], ["writeContract", "withdrawOwed"]], expect: { texts: ["tx.success"] } },

  // ---- every registry page ----
  // "Lowest mint fee" sorts all 120 markets: the oldest market, on the last page in registry order, comes first.
  { name: "home-sort-global", path: "/", wallet: "guest", setup: (w) => { many(w, 118); w.fees = { [POOL.toLowerCase()]: [10, 10] }; },
    steps: [ALL_PAGES, { click: "market.lowFee" }, { wait: 300 }], expect: { raw: { present: ["mNVDAB", "1 / 3"] } } },
  { name: "home-page-next", path: "/", wallet: "guest", setup: (w) => many(w, 118),
    steps: [ALL_PAGES, { click: "page.next" }, { wait: 200 }], expect: { enabled: ["page.prev", "page.next"], raw: { present: ["2 / 3"], absent: ["mNEWB"] } } },
  { name: "home-page-last", path: "/", wallet: "guest", setup: (w) => many(w, 118),
    steps: [ALL_PAGES, { click: "page.next" }, { wait: 200 }, { click: "page.next" }, { wait: 200 }],
    expect: { disabled: ["page.next"], raw: { present: ["3 / 3", "mNVDAB"] } } },
  { name: "me-many-claim", path: "/me", wallet: "connected", setup: (w) => many(w, 118, true),
    steps: [ALL_PAGES, { click: "me.claimFees" }, { wait: 400 }], calls: [["simulateContract", "claim", [addr("b7")]], ["writeContract", "claim"]],
    expect: { texts: ["tx.success"] } },

  // ---- presets and slider limits reach createRange ----
  { name: "create-conservative-open", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { click: "range.conservative" }, { click: "create.open" }, { wait: 650 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "140", "160", "0", "0", "0", "145"]], ["writeContract", "createRange"]] },
  { name: "create-slider-width-open", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { fill: ['input[type="range"]', 1, "210"] }, { click: "create.open" }, { wait: 650 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "180", "210", "0", "0", "0", "0"]]] },
  { name: "create-slider-sum-open", path: "/create", wallet: "connected",
    steps: [{ fill: [AMOUNT, 0, "10"] }, { fill: ['input[type="range"]', 0, "195"] }, { click: "create.open" }, { wait: 650 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "195", "205", "0", "0", "0", "0"]]] },
  { name: "create-low-ceiling-open", path: "/create", wallet: "connected", setup: (w) => { w.ceiling = 18n * E17; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { fill: ['input[type="range"]', 0, "170"] }, { click: "create.open" }, { wait: 650 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "170", "180", "0", "0", "0", "0"]]] },
  { name: "create-full-input", path: "/create", wallet: "connected", setup: (w) => { w.capacity = 0n; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }], expect: { texts: ["create.valueFull"], disabled: ["create.open"] }, noCalls: ["simulateContract"] },

  // ---- revert reasons named in the user's language ----
  { name: "create-revert-too-many-pools", path: "/create", wallet: "connected", setup: (w) => { w.revert = "TooManyPools"; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 500 }],
    expect: { texts: ["err.tooManyPools"], absentTexts: ["create.capacity"], raw: { absent: ["TooManyPools"] } } },
  // The bond changes between the page and Open: nothing is approved and the new amount is named.
  { name: "create-stake-changed", path: "/create", wallet: "connected", setup: (w) => { w.allowance = 0n; }, acts: { bump: (w) => moreActive(w) },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { act: "bump" }, { click: "create.open" }, { wait: 500 }],
    expect: { texts: ["create.stakeChanged"], raw: { present: [moreText((STAKE * 15_000n) / 10_000n)] } }, noCalls: ["simulateContract", "writeContract"] },
  { name: "create-revert-not-closer", path: "/create", wallet: "connected", setup: (w) => { w.revert = "NotCloser"; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 500 }],
    expect: { texts: ["err.notCloser"], raw: { absent: ["NotCloser"] } } },
  { name: "coin-launch-window-over", path: "/coin", wallet: "connected", setup: (w) => { soldOut(w); w.revert = "LaunchWindowOver"; },
    steps: [{ click: "coin.launch" }, { wait: 400 }], expect: { texts: ["err.launchWindowOver"], raw: { absent: ["LaunchWindowOver"] } } },
  { name: "create-revert-bad-param", path: "/create", wallet: "connected", setup: (w) => { w.revert = "BadParam"; },
    steps: [{ fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 500 }],
    expect: { texts: ["err.badParam"], raw: { absent: ["BadParam"] } } },
  { name: "campaign-revert", path: MARKET, wallet: "connected", setup: (w) => { me(w); w.revert = "InvalidCampaign"; },
    steps: [{ fill: ['input[placeholder="300000"]', 0, "10"] }, { click: "campaign.start" }, { wait: 650 }],
    expect: { texts: ["err.invalidCampaign"], raw: { absent: ["InvalidCampaign"] } } },
  { name: "member-revert-config", path: "/me", wallet: "connected", setup: (w) => { w.revert = "InvalidConfig"; },
    steps: [{ fill: ['input[placeholder="10000"]', 0, "10000"] }, { click: "member.add" }, { wait: 500 }],
    expect: { texts: ["err.invalidConfig"], raw: { absent: ["InvalidConfig"] } } },

  // ---- campaign limits: 1 to 90 days, at least 1 MORE ----
  { name: "campaign-too-long", path: MARKET, wallet: "connected", setup: me,
    steps: [{ fill: ['input[placeholder="300000"]', 0, "10"] }, { fill: ['input[placeholder="30"]', 0, "91"] }, { wait: 100 }],
    expect: { disabled: ["campaign.start"] }, noCalls: ["simulateContract"] },
  { name: "campaign-zero-days", path: MARKET, wallet: "connected", setup: me,
    steps: [{ fill: ['input[placeholder="300000"]', 0, "10"] }, { fill: ['input[placeholder="30"]', 0, "0"] }, { wait: 100 }],
    expect: { disabled: ["campaign.start"] }, noCalls: ["simulateContract"] },
  { name: "campaign-under-one-more", path: MARKET, wallet: "connected", setup: me,
    steps: [{ fill: ['input[placeholder="300000"]', 0, "0.5"] }, { wait: 100 }], expect: { disabled: ["campaign.start"] }, noCalls: ["simulateContract"] },

  // ---- an announced fee change becomes active, expires or is filed again ----
  { name: "fee-notice-apply", path: MARKET, wallet: "connected", setup: (w) => notice(w, w.now - 60n),
    steps: [{ click: "create.apply" }, { wait: 400 }], calls: [["simulateContract", "applyFee", [POOL]], ["writeContract", "applyFee"]], expect: { texts: ["tx.success"] } },
  { name: "fee-notice-refile", path: MARKET, wallet: "connected", setup: (w) => notice(w, w.now - 8n * DAYS),
    steps: [{ click: "fee.refile" }, { wait: 400 }], calls: [["simulateContract", "changeFees", [POOL, "5", "16"]], ["writeContract", "changeFees"]],
    expect: { texts: ["tx.success"] } },
  // Without the lens's status, Apply is offered and an expired notice is refused by the simulation with its own message.
  { name: "fee-notice-apply-expired-revert", path: MARKET, wallet: "connected",
    setup: (w) => { notice(w, w.now - 60n); w.noticeStatusFail = true; w.revert = "FeeNoticeExpired"; },
    steps: [{ click: "create.apply" }, { wait: 400 }], expect: { texts: ["err.feeNoticeExpired"], raw: { absent: ["FeeNoticeExpired"] } } },
  { name: "fee-notice-apply-invalid-revert", path: MARKET, wallet: "connected",
    setup: (w) => { notice(w, w.now - 60n); w.noticeStatusFail = true; w.revert = "FeeNoticeInvalid"; },
    steps: [{ click: "create.apply" }, { wait: 400 }], expect: { texts: ["err.feeNoticeInvalid"], raw: { absent: ["FeeNoticeInvalid"] } } },

  // ---- replacing a running campaign: ends no earlier, pays at least the remaining daily amount (StabilityPool.startCampaign) ----
  // 300,000 MORE over 30 days, one day in: 290,000 left over 29 days. 30 days need at least 300,000 (rounded up), so 301,000 passes.
  { name: "campaign-replace", path: MARKET, wallet: "connected", setup: (w) => { me(w); campaign(w); w.allowance = 0n; },
    steps: [{ fill: ['input[placeholder="300000"]', 0, "301000"] }, { wait: 100 }, { click: "campaign.replace" }, { wait: 650 }],
    calls: [["simulateContract", "approve", [FACTORY, (301_000n * E18).toString()]], ["simulateContract", "fundCampaign", [POOL, (301_000n * E18).toString(), "2592000"]],
      ["writeContract", "fundCampaign"]], expect: { texts: ["tx.success"], absentTexts: ["campaign.tooLow", "campaign.tooShort"] } },
  { name: "campaign-replace-too-low", path: MARKET, wallet: "connected", setup: (w) => { me(w); campaign(w); },
    steps: [{ fill: ['input[placeholder="300000"]', 0, "100000"] }, { wait: 100 }],
    expect: { texts: ["campaign.tooLow"], disabled: ["campaign.replace"] }, noCalls: ["simulateContract"] },
  { name: "campaign-replace-too-short", path: MARKET, wallet: "connected", setup: (w) => { me(w); campaign(w); },
    steps: [{ fill: ['input[placeholder="300000"]', 0, "301000"] }, { fill: ['input[placeholder="30"]', 0, "10"] }, { wait: 100 }],
    expect: { texts: ["campaign.tooShort"], absentTexts: ["campaign.tooLow"], disabled: ["campaign.replace"] }, noCalls: ["simulateContract"] },

  // ---- membership while rebates are off: unstaking still works, staking is blocked before any approval ----
  { name: "member-stake-inactive", path: "/me", wallet: "connected", setup: (w) => { w.revenueOff = true; w.member = 10_000n * E18; },
    steps: [{ fill: ['input[placeholder="10000"]', 0, "10"] }, { wait: 100 }], expect: { disabled: ["member.add"], enabled: ["member.remove"] },
    noCalls: ["simulateContract"] },

  // ---- market branding: publish (texts uploaded on Publish, images on Upload), keep unchanged CIDs, clear ----
  { name: "brand-publish", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ fill: [NAME, 0, "My Range"] }, { fill: [DESC, 0, "Hello"] }, { fill: [LINK, 0, "https://example.org/a"] }, { click: "3" },
      { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 800 }],
    calls: [["uploadText", null, ["Hello"]], ["simulateContract", "setBranding", [POOL, { name: "My Range", logo: "", banner: "", description: uploadedTextCid(1),
      strategy: "", links: ["https://example.org/a"], risk: 3 }]], ["writeContract", "setBranding"], ["waitForTx"]],
    noCalls: ["uploadImage"], expect: { texts: ["tx.success"] } },
  { name: "brand-upload-logo", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ file: [FILE, 0, PNG_FILE] }, { click: "brand.uploadLogo" }, { wait: 400 }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" },
      { wait: 800 }],
    calls: [["uploadImage", null, ["image/png", "2000"]], ["simulateContract", "setBranding", [POOL, { name: "", logo: UPLOADED_IMAGE, banner: "",
      description: "", strategy: "", links: [], risk: 0 }]]],
    noCalls: ["uploadText"], expect: { texts: ["tx.success"], selectors: ['[data-brand-image="shown"]'] } },
  { name: "brand-file-type", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ file: [FILE, 0, { name: "logo.svg", mimeType: "image/svg+xml", size: 500 }] }, { wait: 100 }],
    expect: { texts: ["brand.upType"], disabled: ["brand.uploadLogo"] }, noCalls: ["uploadImage"] },
  { name: "brand-file-too-large", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ file: [FILE, 1, { name: "banner.png", mimeType: "image/png", size: 3 * 1024 * 1024 + 1 }] }, { wait: 100 }],
    expect: { texts: ["brand.upTooLarge"], disabled: ["brand.uploadBanner"] }, noCalls: ["uploadImage"] },
  // 17 Chinese characters are 51 UTF-8 bytes: over the 48-byte limit although only 17 characters long.
  { name: "brand-name-too-long", path: EDITOR, wallet: "connected", setup: me, steps: [{ fill: [NAME, 0, "杠".repeat(17)] }, { wait: 100 }],
    expect: { texts: ["brand.nameLong"], disabled: ["brand.preview"] } },
  { name: "brand-link-credentials", path: EDITOR, wallet: "connected", setup: me, steps: [{ fill: [LINK, 0, "https://user:pw@example.org"] }, { wait: 100 }],
    expect: { texts: ["brand.linkBad"], disabled: ["brand.preview"] } },
  { name: "brand-text-upload-failed", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.textUploadFail = "UPLOAD_PIN_FAILED"; },
    steps: [{ fill: [DESC, 0, "Hello"] }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 500 }],
    expect: { texts: ["brand.textUploadFailed"], enabled: ["brand.publish"] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "brand-publish-revert", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.revert = "BadLink"; },
    steps: [{ fill: [NAME, 0, "X"] }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 500 }],
    expect: { texts: ["err.badLink"], raw: { absent: ["BadLink"] } } },
  // Publishing again without edits sends the same CIDs and uploads nothing.
  { name: "brand-unchanged", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); },
    steps: [{ wait: 300 }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 800 }],
    calls: [["simulateContract", "setBranding", [POOL, SAMPLE_BRAND]]], noCalls: ["uploadText", "uploadImage"] },
  { name: "brand-edit-text", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); },
    steps: [{ wait: 300 }, { fill: [DESC, 0, "New text"] }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 800 }],
    calls: [["uploadText", null, ["New text"]], ["simulateContract", "setBranding", [POOL, { ...SAMPLE_BRAND, description: uploadedTextCid(1) }]]] },
  { name: "brand-clear", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); },
    steps: [{ wait: 300 }, { click: "brand.clear" }, { wait: 500 }],
    calls: [["simulateContract", "clearBranding", [POOL]], ["writeContract", "clearBranding"]], expect: { texts: ["tx.success", "brand.emptyNote"] } },
  // The contract's validate() refuses the draft: nothing is uploaded and the reason is named.
  { name: "brand-validate-refused", path: EDITOR, wallet: "connected", setup: (w) => { me(w); w.validateRevert = "BadName"; },
    steps: [{ fill: [NAME, 0, "X"] }, { fill: [DESC, 0, "Hello"] }, { click: "brand.preview" }, { wait: 200 }, { click: "brand.publish" }, { wait: 500 }],
    expect: { texts: ["err.badName"], raw: { absent: ["BadName"] } }, noCalls: ["uploadText", "simulateContract"] },
  // The market is taken over between the preview and Publish: nothing is uploaded and the editor closes.
  { name: "brand-takeover-before-publish", path: EDITOR, wallet: "connected", setup: me, acts: { takeover: (w) => { w.markets[0].info.creator = OTHER; } },
    steps: [{ fill: [NAME, 0, "X"] }, { fill: [DESC, 0, "Hello"] }, { click: "brand.preview" }, { wait: 200 }, { act: "takeover" }, { click: "brand.publish" },
      { wait: 500 }],
    expect: { texts: ["brand.onlyCreator"] }, noCalls: ["uploadText", "simulateContract"] },
  { name: "brand-clear-settled", path: EDITOR, wallet: "connected", setup: (w) => { me(w); branded(w); settled(w); },
    steps: [{ wait: 300 }, { click: "brand.clear" }, { wait: 500 }], calls: [["simulateContract", "clearBranding", [POOL]], ["writeContract", "clearBranding"]],
    expect: { texts: ["tx.success"] } },
  { name: "brand-back-to-edit", path: EDITOR, wallet: "connected", setup: me,
    steps: [{ fill: [NAME, 0, "X"] }, { click: "brand.preview" }, { wait: 100 }, { click: "brand.backToEdit" }, { wait: 100 }],
    expect: { enabled: ["brand.preview"], absentTexts: ["brand.previewNote"] }, noCalls: ["uploadText", "simulateContract"] },

  // ---- Trade and Stake from cards and the branding box; creator pages ----
  { name: "card-stake", path: "/", wallet: "connected", steps: [{ wait: 300 }, { click: ["brand.stake", 0] }, { wait: 500 }],
    calls: [["push", `/market/${POOL2}?do=stake`]], expect: { texts: ["about.stake"] } },
  { name: "card-trade", path: "/", wallet: "connected", steps: [{ wait: 300 }, { click: ["brand.trade", 0] }, { wait: 500 }],
    calls: [["push", `/market/${POOL2}`]], expect: { texts: ["about.dollar"] } },
  { name: "market-brand-stake", path: MARKET, wallet: "connected", setup: (w) => branded(w), steps: [{ click: "brand.stake" }, { wait: 300 }],
    expect: { texts: ["about.stake"] } },
  { name: "route-creator", path: MARKET, wallet: "guest", steps: [{ click: "creator.view" }, { wait: 500 }],
    calls: [["push", `/creator/${OTHER}`]], expect: { texts: ["creator.title", "creator.wallet"] } },
  { name: "route-brand-editor", path: MARKET, wallet: "connected", setup: me, steps: [{ click: "brand.add" }, { wait: 400 }],
    calls: [["push", EDITOR]], expect: { texts: ["brand.title"] } },
  { name: "me-creator-link", path: "/me", wallet: "connected", steps: [{ click: "creator.mine" }, { wait: 500 }],
    calls: [["push", `/creator/${ME}`]], expect: { texts: ["creator.you"] } },

  // ---- rankings: sort by a reported column (unavailable last), reverse, change the return period, open a profile ----
  { name: "creators-sort-return", path: CREATORS, wallet: "guest", setup: twoCreators, steps: [INFO_WAIT, { click: "lead.sort.return" }, { wait: 200 }],
    expect: { selectors: [rank(1, BETA), rank(2, ALPHA), rank(3, ME), rank(4, OTHER)] } },
  { name: "creators-sort-drawdown", path: CREATORS, wallet: "guest", setup: twoCreators, steps: [INFO_WAIT, { click: "lead.sort.drawdown" }, { wait: 200 }],
    expect: { selectors: [rank(1, ALPHA), rank(2, BETA), rank(3, ME)] } },
  { name: "creators-sort-reverse", path: CREATORS, wallet: "guest", setup: twoCreators,
    steps: [INFO_WAIT, { click: "lead.sort.drawdown" }, { click: "lead.reverse" }, { wait: 200 }],
    expect: { selectors: [rank(1, BETA), rank(2, ALPHA), rank(3, ME), rank(4, OTHER)] } },
  { name: "creators-window-all", path: CREATORS, wallet: "guest", setup: twoCreators,
    steps: [INFO_WAIT, { click: "lead.win.all" }, { click: "lead.sort.return" }, { wait: 200 }],
    expect: { selectors: [rank(1, ALPHA), rank(2, BETA)], raw: { present: ["+22.1%", "+10%"] } } },
  { name: "creators-view", path: CREATORS, wallet: "guest", steps: [INFO_WAIT, { click: ["lead.view", 0] }, { wait: 500 }],
    calls: [["push", `/creator/${ME}`]], expect: { texts: ["creator.title", "stats.title"] } },
  { name: "route-creators", path: "/", wallet: "guest", steps: [{ click: "nav.creators" }, { wait: 500 }],
    calls: [["push", CREATORS]], expect: { texts: ["lead.title"] } },
  { name: "route-profile", path: `/creator/${ME}`, wallet: "connected", steps: [{ click: "profile.edit" }, { wait: 400 }],
    calls: [["push", PROFILE]], expect: { texts: ["profile.title"] } },
  { name: "me-profile-link", path: "/me", wallet: "connected", steps: [{ click: "profile.edit" }, { wait: 400 }],
    calls: [["push", PROFILE]], expect: { texts: ["profile.title"] } },

  // ---- the profile editor: save (text uploaded on Save, picture on Upload), keep unchanged CIDs, name checks, delete ----
  { name: "profile-save", path: PROFILE, wallet: "connected",
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "my_name"] }, { fill: [BIO_INPUT, 0, "Hello"] }, { click: "profile.save" }, { wait: 800 }],
    calls: [["uploadText", null, ["Hello"]], ["simulateContract", "setProfile", ["my_name", "", uploadedTextCid(1)]], ["writeContract", "setProfile"],
      ["waitForTx"]], noCalls: ["uploadImage"], expect: { texts: ["tx.success"], enabled: ["profile.clear"] } },
  { name: "profile-avatar", path: PROFILE, wallet: "connected",
    steps: [INFO_WAIT, { file: [FILE, 0, PNG_FILE] }, { click: "profile.uploadAvatar" }, { wait: 400 }, { fill: [USERNAME_INPUT, 0, "my_name"] },
      { click: "profile.save" }, { wait: 800 }],
    calls: [["uploadImage", null, ["image/png", "2000"]], ["simulateContract", "setProfile", ["my_name", UPLOADED_IMAGE, ""]]], noCalls: ["uploadText"],
    expect: { texts: ["tx.success"], selectors: ['[data-brand-image="shown"]'] } },
  { name: "profile-unchanged", path: PROFILE, wallet: "connected", setup: (w) => verified(w, ME, "steady_alpha"),
    steps: [INFO_WAIT, { wait: 300 }, { click: "profile.save" }, { wait: 800 }],
    calls: [["simulateContract", "setProfile", ["steady_alpha", AVATAR_CID, BIO_CID]]], noCalls: ["uploadText", "uploadImage"] },
  { name: "profile-name-taken", path: PROFILE, wallet: "connected", setup: (w) => profile(w, OTHER, { username: "taken_name" }),
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "taken_name"] }, { click: "profile.save" }, { wait: 500 }],
    expect: { texts: ["err.usernameTaken"] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "profile-name-reserved", path: PROFILE, wallet: "connected", setup: (w) => { w.reserved.add("admin_team"); },
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "admin_team"] }, { click: "profile.save" }, { wait: 500 }],
    expect: { texts: ["err.usernameReserved"] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "profile-revert", path: PROFILE, wallet: "connected", setup: (w) => { w.revert = "UsernameTaken"; },
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "my_name"] }, { click: "profile.save" }, { wait: 500 }],
    expect: { texts: ["err.usernameTaken"], raw: { absent: ["UsernameTaken"] } } },
  { name: "profile-bio-upload-failed", path: PROFILE, wallet: "connected", setup: (w) => { w.textUploadFail = "UPLOAD_PIN_FAILED"; },
    steps: [INFO_WAIT, { fill: [USERNAME_INPUT, 0, "my_name"] }, { fill: [BIO_INPUT, 0, "Hello"] }, { click: "profile.save" }, { wait: 500 }],
    expect: { texts: ["profile.bioUploadFailed"], enabled: ["profile.save"] }, noCalls: ["simulateContract", "writeContract"] },
  { name: "profile-clear", path: PROFILE, wallet: "connected", setup: (w) => verified(w, ME, "steady_alpha"),
    steps: [INFO_WAIT, { click: "profile.clear" }, { wait: 500 }],
    calls: [["simulateContract", "clearProfile"], ["writeContract", "clearProfile"]], expect: { texts: ["tx.success"], absent: ["profile.clear"] } },

  // ---- Strategy backtest: opening a market works the same with history loaded, loading or failed ----
  { name: "create-market-after-backtest", path: "/create", wallet: "connected",
    steps: [...RUN_BT, { fill: [AMOUNT, 0, "10"] }, { fill: [AMOUNT, 1, "4"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    calls: [["readBinanceTokenKlines"], ["simulateContract", "createRange", [STOCK, TEN, (4n * E18).toString(), MIN_X, "140", "160", "0", "0", "0", "0"]],
      ["writeContract", "createRange"], ["push", `/market/${POOL}`]] },
  { name: "create-market-backtest-loading", path: "/create", wallet: "connected", setup: (w) => { w.klineHang.add(klineKey(97, STOCK)); },
    steps: [{ click: "bt.run" }, { wait: 200 }, { fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "140", "160", "0", "0", "0", "0"]], ["writeContract", "createRange"]] },
  { name: "create-market-backtest-failed", path: "/create", wallet: "connected",
    setup: (w) => { w.klineFail.add(klineKey(97, STOCK)); },
    steps: [...RUN_BT, { fill: [AMOUNT, 0, "10"] }, { wait: 300 }, { click: "create.open" }, { wait: 700 }],
    calls: [["simulateContract", "createRange", [STOCK, TEN, "0", MIN_X, "140", "160", "0", "0", "0", "0"]], ["writeContract", "createRange"]] },
  { name: "create-backtest-retry", path: "/create", wallet: "connected", setup: (w) => { w.klineFail.add(klineKey(97, STOCK)); },
    steps: [...RUN_BT, { click: "load.retry" }, { wait: 900 }],
    calls: [["readBinanceTokenKlines", null, [97, STOCK]]], expect: { texts: ["bt.failed"], enabled: ["load.retry"] } },
  // A read that never answers: after the read time-out the card offers Retry, and a retry with history loads it.
  { name: "create-backtest-timeout", path: "/create", wallet: "connected", setup: (w) => { w.klineHang.add(klineKey(97, STOCK)); },
    acts: { klinesAnswer: (w) => { w.klineHang.clear(); } },
    steps: [{ click: "bt.run" }, { wait: 16_000 }, { act: "klinesAnswer" }, { click: "load.retry" }, { wait: 900 }],
    expect: { texts: ["bt.sim", "bt.net"], absentTexts: ["bt.failed", "bt.loading"], enabled: ["bt.run"] } },
];
