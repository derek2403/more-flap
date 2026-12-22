"use client";
// MORE Mini App (Flap App v2, MORE v2): markets, opening and closing a market, deposit and withdraw, settlement claims,
// rewards, the MORE coin sale, my positions, creator pages with profiles and reported figures, creator rankings, optional
// creator branding of a market, guide.
// Contract signatures are in ./VaultABI, generated from the compiled contracts by flap-ui/scripts/gen-ui-abis.mjs.
// Every market write goes through MoreGateway; opening, closing and settling go through MarketFactory, claims after a
// settlement through SettlementVault; the sale goes through the coin launcher and drip/cycle through the coin vault.
// Every write is simulate, write, wait for a successful receipt, then refetch; approvals are for the exact amount of
// the action and always to the contract that pulls the tokens (the gateway, the market factory or the settlement vault).
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { decodeErrorResult, formatUnits, isAddress, parseUnits, toFunctionSelector, zeroAddress, type Abi, type Address, type Hex } from "viem";
import { erc20Abi, getTxErrorKind, useFlapSdk, useMiniAppRouter, type FlapChainSdk, type ResolvedContractHandle } from "@/src/sdk";
import {
  Alert, Button, Card, CardContent, CardHeader, CardTitle, CopyButton, Countdown, ExternalLink, Input, IpfsImage, IpfsText, StatusBadge,
} from "@/src/ui";
import { ChevronDown, ChevronUp, ImageOff, RefreshCw, Upload, UserRound, Wallet } from "lucide-react";
import {
  brandingAbi, coinFactoryAbi, coinLauncherAbi, coinVaultAbi, coinVaultFactoryAbi, directoryAbi, errorsAbi, gatewayAbi, lensAbi, marketFactoryAbi, registryAbi,
  revenueAbi, riskConfigAbi, settlementVaultAbi, stabilityPoolAbi, treasuryAbi,
} from "./VaultABI";

// ---------------------------------------------------------------------------------------------
// Fixed contracts (BSC testnet, chain 97). Each address is declared in manifest.json walletContracts;
// flap-ui/scripts/check-miniapp-abi.mjs checks that the two lists match. These are PLACEHOLDERS (0x…0a000N)
// until the v2 deployment: replace them in both files after deploying (see docs/BUILD-NOTES.md).
// ---------------------------------------------------------------------------------------------
const GATEWAY = "0x00000000000000000000000000000000000a0001" as const;
const REGISTRY = "0x00000000000000000000000000000000000a0002" as const;
const LENS = "0x00000000000000000000000000000000000a0003" as const;
const COIN_FACTORY = "0x00000000000000000000000000000000000a0004" as const;
const COIN_VAULT_FACTORY = "0x00000000000000000000000000000000000a0005" as const;
const MARKET_FACTORY = "0x00000000000000000000000000000000000a0006" as const;
const REVENUE = "0x00000000000000000000000000000000000a0008" as const;
const SETTLEMENT_VAULT = "0x00000000000000000000000000000000000a0007" as const;
const BRANDING = "0x00000000000000000000000000000000000a0009" as const;
const DIRECTORY = "0x00000000000000000000000000000000000a000a" as const;

const WAD = 10n ** 18n;
const BPS = 10_000n;
const DAY = 86_400n;
const SLIPPAGE_BPS = 50n; // 0.5%
const LIST_LIMIT = 50; // markets read per step and shown per page; also the most stocks read for /create
const LIST_MAX = 400; // the newest markets read for the lists; older ones are left out with a notice
const REFRESH_MS = 15_000;
/** A full pass over every market page. List rows skip the deposit probes (only the cards on screen are probed), and the
 * pass repeats every three minutes, to keep the RPC load of up to LIST_MAX markets per screen bounded. */
const LIST_REFRESH_MS = REFRESH_MS * 12;
/** Smallest amount used to ask the lens whether deposits are open (a gate check, not a price). */
const PROBE = 10n ** 15n;

/** CoinLauncher states (CoinTypes.LauncherState). */
enum Sale { Open = 0, Launched = 1, Failed = 2, Cancelled = 3 }
/** MarketFactory states and the reason a market is closing (IMarketFactory.State, CloseReason). */
enum MState { None = 0, Live = 1, Closing = 2, Settled = 3 }
/** MarketLens.DepositStatus: 0 means the deposit would pass. */
const DEPOSIT_OPEN = 0;

// ---------------------------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------------------------
type Sdk = FlapChainSdk;
type T = (key: string, fallback?: string, params?: Record<string, string | number>) => string;

interface MarketView {
  stock: Address; tier: number; leverageOpen: boolean; price: bigint; priceAge: bigint; collateral: bigint; dollarSupply: bigint;
  leverageSupply: bigint; nav: bigint; leverage: bigint; backing: bigint; effBand: { buy: bigint; target: bigint; sell: bigint };
  fundingRate: bigint; dollarMintRoom: bigint; leverageMintRoom: bigint; totalStaked: bigint; dollarRewardRate: bigint;
  stockRewardRate: bigint; extraRewardRate: bigint; extraRewardToken: Address; mintsPaused: boolean; zone: number; settled: boolean;
  strength: number; buyTarget: bigint; sellTarget: bigint; rebalanceable: boolean;
}
interface AccountView {
  leverageBalance: bigint; leverageValueUsd: bigint; dollarBalance: bigint; stake: bigint; pendingReward: bigint; pendingStock: bigint;
  pendingExtra: bigint; operatorBlocked: boolean;
}
/** What MarketFactory records about a market (zero for a market it did not open). */
interface FactoryMarket {
  creator: Address; state: number; reason: number; stake: bigint; stock: Address; tier: number; closingAt: bigint; settleAfter: bigint;
  inactiveSince: bigint; underbackedSince: bigint;
}
/** Which closing paths are open right now (MarketFactory.closeStatus). */
interface CloseStatus {
  state: number; canRequestClose: boolean; inactiveNow: boolean; inactiveReady: boolean; delisted: boolean; stale: boolean;
  underbackedNow: boolean; brokenReady: boolean; canTakeOver: boolean; canSettle: boolean; settleAfter: bigint; valueUsd: bigint;
  dollarSupply: bigint; priceAge: bigint;
}
interface FactorySettings {
  closeNotice: bigint; brokenNotice: bigint; inactiveValueUsd: bigint; inactivePeriod: bigint; staleFeedPeriod: bigint;
  underbackedPeriod: bigint;
}
/** SettlementVault books of one settled market. */
interface Settlement {
  settled: boolean; stock: Address; reserveAsset: Address; dollarToken: Address; leverageToken: Address; reserveScale: bigint; price: bigint;
  collateral: bigint; reserve: bigint; dollarSupply: bigint; leverageSupply: bigint; dollarStock: bigint; dollarReserve: bigint;
  leverageStock: bigint; leverageReserve: bigint; dollarClaimed: bigint; leverageClaimed: bigint;
}
/** The market's StabilityPool withdrawal delay and the caller's pending request. */
interface Delay { delay: bigint; amount: bigint; readyAt: bigint }
interface SaleInfo {
  state: number; lotsSold: bigint; lotCount: bigint; lotPrice: bigint; maxLotsPerWallet: bigint; deadline: bigint; launchDeadline: bigint;
  tokensPerLot: bigint; raise: bigint; coin: Address; launchable: boolean;
}
interface SaleAccount { lots: bigint; claimed: boolean; claimable: bigint; refundable: bigint }
interface RewardInfo {
  reserve: bigint; rate: bigint; start: bigint; end: bigint; lastDrip: bigint; markets: readonly Address[]; weightsBps: readonly number[];
  releasable: bigint;
}

type TxPhase = "idle" | "approving" | "simulating" | "writing" | "confirming" | "success" | "failed" | "rejected";
interface TxState { phase: TxPhase; message?: string; hash?: Hex }

// ---------------------------------------------------------------------------------------------
// Formatting (bigint only; no floating point in amounts)
// ---------------------------------------------------------------------------------------------
function group(int: string) { return int.replace(/\B(?=(\d{3})+(?!\d))/g, ","); }
function fmt(v: bigint | undefined, decimals = 18, dp = 4): string {
  if (v === undefined) return "-";
  const neg = v < 0n;
  const [i, f = ""] = formatUnits(neg ? -v : v, decimals).split(".");
  const frac = f.slice(0, dp).replace(/0+$/, "");
  return `${neg ? "-" : ""}${group(i)}${frac ? `.${frac}` : ""}`;
}
const fmtUsd = (wad?: bigint) => (wad === undefined ? "-" : `$${fmt(wad, 18, 2)}`);
const fmtPct = (wad?: bigint, dp = 2) => (wad === undefined ? "-" : `${fmt(wad * 100n, 18, dp)}%`);
const fmtBpsPct = (bps: bigint | number) => `${fmt(BigInt(bps) * 10n ** 16n, 18, 2)}%`; // 100 bps = 1%
const fmtLev = (wad?: bigint) => (wad === undefined ? "-" : `${fmt(wad, 18, 4)}x`);
const bandLabel = (v: MarketView) => fmtLev(v.effBand.buy) + " – " + fmtLev(v.effBand.sell);
const short = (a?: string) => (a ? `${a.slice(0, 6)}…${a.slice(-4)}` : "-");
const nowSec = () => BigInt(Math.floor(Date.now() / 1000));
const minus = (amount: bigint, bps: bigint) => (amount * (BPS - bps)) / BPS;
const sameAddr = (a?: string, b?: string) => Boolean(a && b && a.toLowerCase() === b.toLowerCase());
const isZero = (a?: string) => !a || sameAddr(a, zeroAddress);

function parseAmount(text: string, decimals = 18): bigint | null {
  const s = text.trim();
  if (!/^\d+(\.\d+)?$/.test(s)) return null;
  try { return parseUnits(s, decimals); } catch { return null; }
}
function parseWhole(text: string): bigint | null {
  const s = text.trim();
  return /^\d{1,9}$/.test(s) ? BigInt(s) : null;
}

function fmtDate(sec: bigint, locale: string) {
  return new Intl.DateTimeFormat(locale === "zh" ? "zh-CN" : "en-US", { dateStyle: "medium", timeStyle: "short" })
    .format(new Date(Number(sec) * 1000));
}

const TX_KEYS: Record<TxPhase, string> = {
  idle: "tx.pending", approving: "tx.approving", simulating: "tx.simulating", writing: "tx.writing", confirming: "tx.confirming",
  success: "tx.success", failed: "tx.pending", rejected: "tx.rejected",
};

/** A length of time as whole days, hours or minutes (the largest unit that fits). */
function fmtDuration(sec: bigint, t: T) {
  if (sec >= DAY) return t("dur.days", undefined, { n: ((sec + DAY / 2n) / DAY).toString() });
  if (sec >= 3_600n) return t("dur.hours", undefined, { n: ((sec + 1_800n) / 3_600n).toString() });
  return t("dur.minutes", undefined, { n: (sec / 60n > 1n ? sec / 60n : 1n).toString() });
}

/** i18n key of each MarketFactory.CloseReason (1 creator, 2 inactive, 3 broken, 4 emergency). */
const REASON_KEYS: Record<number, string> = { 1: "reason.creator", 2: "reason.inactive", 3: "reason.broken", 4: "reason.emergency" };
/** i18n key of each MarketLens.DepositStatus that blocks a deposit. */
const DEPOSIT_KEYS: Record<number, string> = {
  1: "dep.paused", 2: "dep.closing", 3: "dep.settled", 4: "dep.priceOld", 5: "dep.noRoom", 6: "dep.notSeeded",
};

/** "price 12 s / 5 min / 3 h ago", or "no price" when the feed was never read (age is then a huge number). */
function priceAgeText(age: bigint | undefined, t: T) {
  if (age === undefined || age > 10n ** 12n) return t("stat.priceNever");
  if (age < 120n) return t("stat.priceAge", undefined, { s: age.toString() });
  if (age < 7200n) return t("stat.priceAgeMin", undefined, { m: (age / 60n).toString() });
  return t("stat.priceAgeH", undefined, { h: (age / 3600n).toString() });
}

// ---------------------------------------------------------------------------------------------
// Revert reasons
// ---------------------------------------------------------------------------------------------
const ERROR_KEYS: Record<string, string> = {
  StalePrice: "err.stalePrice", PriceJump: "err.priceJump", MintsPaused: "err.mintsPaused", LeverageTooHigh: "err.leverageTooHigh",
  CapacityExceeded: "err.capacityExceeded", DeleverLiquidityShort: "err.deleverLiquidityShort", Slippage: "err.slippage",
  MarketClosed: "err.marketClosed", Undercollateralized: "err.undercollateralized", NoEquity: "err.noEquity",
  UnknownMarket: "err.unknownMarket", ZeroAmount: "err.zeroAmount", NotOperator: "err.operator", WithdrawNotReady: "err.withdrawNotReady",
  TransferAmountMismatch: "err.taxedTransfer", BadValue: "err.badValue", NoLotsLeft: "err.noLotsLeft", WalletLimit: "err.walletLimit",
  SaleEnded: "err.saleEnded", SaleNotEnded: "err.saleNotEnded", NotSoldOut: "err.notSoldOut", GracePending: "err.gracePending",
  NotFailable: "err.notFailable", NothingToClaim: "err.nothingToClaim", NothingToRefund: "err.nothingToRefund",
  FloorNotMet: "err.floorNotMet", WrongState: "err.wrongState", NoDeposits: "err.noDeposits", ZeroLots: "err.zeroAmount",
  InsufficientStock: "err.insufficientStock", BadPrice: "err.stalePrice",
  OpeningTooSmall: "create.minimum", InvalidTerms: "create.invalid",
  MarketSettled: "err.marketSettled", SeedTooSmall: "err.seedTooSmall", BadOpeningRatio: "err.badOpeningRatio", TooManyPools: "err.tooManyPools",
  InvalidCampaign: "err.invalidCampaign", InvalidConfig: "err.invalidConfig", BadParam: "err.badParam",
  BadStockSymbol: "err.badStockSymbol", StockNotListed: "err.stockNotListed", NoticeNotElapsed: "err.noticeNotElapsed",
  PeriodNotElapsed: "err.periodNotElapsed", NotInactive: "err.notInactive", NotBroken: "err.notBroken", NothingToFlag: "err.nothingToFlag",
  NothingToUnflag: "err.nothingToUnflag", NotMarketCreator: "err.notCreator", NotTakeable: "err.notTakeable", NothingOwed: "err.nothingOwed",
  ZeroClaim: "err.zeroClaim", ClaimExceedsSupply: "err.claimExceeds", NotSettled: "err.notSettled", NoticeNotShortened: "err.noticeNotShortened",
  // MarketBranding (UnknownMarket, NotMarketCreator and MarketSettled share the keys above).
  BadName: "err.badName", BadCid: "err.badCid", BadLink: "err.badLink", TooManyLinks: "err.tooManyLinks", BadRisk: "err.badRisk",
  NothingToClear: "err.nothingToClear",
  // CreatorDirectory (BadCid shares the key above).
  BadUsername: "err.badUsername", UsernameTaken: "err.usernameTaken", UsernameIsReserved: "err.usernameReserved", NoProfile: "err.noProfile",
  // MarketFactory and MarketRegistry: fee notices past their window or no longer valid, a platform fee no creator rate fits,
  // a factory that is no longer the registry's closer or no longer allowed to open markets.
  FeeNoticeExpired: "err.feeNoticeExpired", FeeNoticeInvalid: "err.feeNoticeInvalid", NoValidFees: "err.noValidFees", NotCloser: "err.notCloser",
  NotCreator: "err.factoryOff", UnknownPool: "err.unknownMarket", BadLabel: "err.badStockSymbol",
  // LeveragePool and StabilityPool, reached through the gateway.
  NotSeeded: "dep.notSeeded", OffsetTooLarge: "err.offsetTooLarge",
  // A token that arrived short (settlement, MORE membership, the coin vault), and a market settled by someone else first.
  ShortArrival: "err.taxedTransfer", BadTransfer: "err.taxedTransfer", ReceivedLessThanSent: "err.taxedTransfer", AlreadySettled: "err.marketSettled",
  // CoinLauncher: launch and fail.
  SoldOut: "err.soldOut", LaunchWindowOver: "err.launchWindowOver", NotLaunching: "err.launchCheck", TokenMismatch: "err.launchCheck",
  VaultMismatch: "err.launchCheck", PresaleBalanceMismatch: "err.launchCheck",
  // CoinVault.drip: the vault or its market list is not ready.
  NotInitialized: "err.vaultNotReady", BadWeights: "err.vaultMarkets", TooManyMarkets: "err.vaultMarkets", DuplicateMarket: "err.vaultMarkets",
  SettledMarket: "err.vaultMarkets", WrongRewardToken: "err.vaultMarkets",
  // Every other error of errorsAbi is reached only by governance, keeper or wiring calls the app never makes; the list and
  // the reason for each is in flap-ui/scripts/check-miniapp-abi.mjs (UNREACHABLE), which fails on an error in neither list.
};
const ERROR_SELECTORS = new Map<string, string>(
  errorsAbi.map((e) => [toFunctionSelector(`${e.name}(${e.inputs.map((i) => i.type).join(",")})`), e.name]),
);

/** Finds revert data anywhere in a viem error chain and returns the custom error name, if known. */
function revertName(error: unknown): string | undefined {
  const seen = new Set<unknown>();
  let cur: unknown = error;
  for (let depth = 0; depth < 8 && cur && typeof cur === "object" && !seen.has(cur); depth++) {
    seen.add(cur);
    const e = cur as Record<string, unknown>;
    for (const field of [e.raw, e.data, e.signature]) {
      if (typeof field === "string" && /^0x[0-9a-fA-F]{8}/.test(field)) {
        const name = ERROR_SELECTORS.get(field.slice(0, 10).toLowerCase());
        if (name) return name;
        try { return decodeErrorResult({ abi: errorsAbi, data: field as Hex }).errorName; } catch { /* unknown selector */ }
      }
    }
    const text = `${typeof e.shortMessage === "string" ? e.shortMessage : ""} ${typeof e.message === "string" ? e.message : ""}`;
    const hit = /0x[0-9a-fA-F]{8}\b/.exec(text);
    if (hit && ERROR_SELECTORS.has(hit[0].toLowerCase())) return ERROR_SELECTORS.get(hit[0].toLowerCase());
    for (const name of Object.keys(ERROR_KEYS)) if (new RegExp(`\\b${name}\\b`).test(text)) return name;
    cur = e.cause;
  }
  return undefined;
}

/** Errors the UI raises itself before or after a transaction. */
const LOCAL_ERRORS: Record<string, string> = {
  balance: "err.balance", allowance: "err.allowance", reverted: "err.reverted", blocked: "gate.blocked", quote: "err.quote",
  "not-found": "load.notFound", "name-taken": "err.usernameTaken", "name-reserved": "err.usernameReserved",
};

/** A failure the app explains itself with an already translated message (for example a bond that changed before approval). */
class UserMessage extends Error {}

function explain(error: unknown, t: T): { rejected: boolean; message: string } {
  if (error instanceof UserMessage) return { rejected: false, message: error.message };
  if (getTxErrorKind(error) === "userRejected") return { rejected: true, message: t("tx.rejected") };
  const local = error instanceof Error ? LOCAL_ERRORS[error.message] : undefined;
  if (local) return { rejected: false, message: t("tx.failed", undefined, { reason: t(local) }) };
  const name = revertName(error);
  const key = name ? ERROR_KEYS[name] : undefined;
  return { rejected: false, message: t("tx.failed", undefined, { reason: key ? t(key) : t("err.other") }) };
}

// ---------------------------------------------------------------------------------------------
// Reads. Fixed roots are read by their declared address; per-market tokens, the sale, the coin vault and a market's
// StabilityPool only through genuine resolver handles (stock, leverage-token, dollar-token, listed-stock, market-coin,
// stability-pool, coin-launcher, coin-vault).
// ---------------------------------------------------------------------------------------------
const symbolCache = new Map<string, Promise<string>>();

function makeApi(sdk: Sdk) {
  const registry = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: REGISTRY, abi: registryAbi, functionName, args });
  const lens = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: LENS, abi: lensAbi, functionName, args });
  const gateway = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: GATEWAY, abi: gatewayAbi, functionName, args });
  const factory = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName, args });
  const settlement = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: SETTLEMENT_VAULT, abi: settlementVaultAbi, functionName, args });
  const coinFactory = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: COIN_FACTORY, abi: coinFactoryAbi, functionName, args });
  const vaultFactory = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: COIN_VAULT_FACTORY, abi: coinVaultFactoryAbi, functionName, args });
  const branding = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: BRANDING, abi: brandingAbi, functionName, args });
  const directory = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: DIRECTORY, abi: directoryAbi, functionName, args });
  const at = <R,>(contract: ResolvedContractHandle, abi: Abi, functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ contract, abi, functionName, args });

  function symbolOf(token: Address): Promise<string> {
    const key = token.toLowerCase();
    let hit = symbolCache.get(key);
    if (!hit) {
      hit = sdk.readErc20Metadata(token).then((m) => m.symbol ?? short(token));
      symbolCache.set(key, hit);
      hit.catch(() => symbolCache.delete(key));
    }
    return hit.catch(() => short(token));
  }

  return { registry, lens, gateway, factory, settlement, coinFactory, vaultFactory, branding, directory, at, symbolOf };
}
type Api = ReturnType<typeof makeApi>;

/** One market for the lists: the lens view, what the factory records, its state and whether deposits pass now. */
interface MarketRow {
  /** Mint fee in bps: the total, and its [staker, platform and creator] parts (MarketRegistry.tradeFee). */
  mintBps: number; mintFee: Rates; pool: Address; view: MarketView; symbol: string; info: FactoryMarket; state: MState; open: boolean;
  /** MarketLens.DepositStatus of the first closed deposit kind (0 when a deposit would pass). */
  reason: number;
  /** False for a live list row whose deposit status was not probed yet (`open` and `reason` then mean nothing). */
  probed: boolean;
}

/** The lens's named reason for a probe deposit of each kind: [sUSD, leverage]. */
async function depositProbe(api: Api, pool: Address): Promise<[number, number]> {
  const status = (dollar: boolean) => api.lens<number>("depositStatus", [pool, dollar, PROBE]).then(Number, () => 4);
  return Promise.all([status(true), status(false)]);
}

/** A row with its deposit probe applied (a live market is open when either deposit kind would pass). */
function withProbe(row: MarketRow, probe?: readonly [number, number]): MarketRow {
  if (!probe || row.state !== MState.Live) return row;
  const open = probe[0] === DEPOSIT_OPEN || probe[1] === DEPOSIT_OPEN;
  return { ...row, open, reason: probe[0] !== DEPOSIT_OPEN ? probe[0] : probe[1], probed: true };
}

/** One market. `probe` false (the lists) skips the two depositStatus reads; useProbes reads them for the cards on screen. */
async function loadRow(api: Api, pool: Address, probe = true): Promise<MarketRow> {
  const [view, info] = await Promise.all([api.lens<MarketView>("marketView", [pool]), api.factory<FactoryMarket>("marketInfo", [pool])]);
  const state: MState = info.state !== MState.None ? info.state : view.settled ? MState.Settled : MState.Live;
  const live = state === MState.Live;
  const [symbol, mintFee, p] = await Promise.all([
    api.symbolOf(view.stock), api.registry<Rates>("tradeFee", [pool,true]), live && probe ? depositProbe(api, pool) : Promise.resolve(undefined),
  ]);
  const row: MarketRow = { mintBps: mintFee[0]+mintFee[1], mintFee, pool, view, symbol, info, state, open: false, reason: 0, probed: !live };
  return withProbe(row, p);
}

/** Deposit probes of the live markets on screen (the list rows are read without them). */
async function loadProbes(api: Api, rows: readonly MarketRow[]): Promise<Map<string, readonly [number, number]>> {
  const live = rows.filter((r) => r.state === MState.Live && !r.probed);
  return new Map(await Promise.all(live.map(async (r) => [r.pool.toLowerCase(), await depositProbe(api, r.pool)] as const)));
}
/** `rows` with their deposit probes applied once read; until then a live row shows no open or closed chip. */
function useProbes(api: Api, rows: readonly MarketRow[]): MarketRow[] {
  const probes = useLoad(() => loadProbes(api, rows), [rows.map((r) => r.pool).join(",")], LIST_REFRESH_MS);
  return rows.map((r) => withProbe(r, probes.data?.get(r.pool.toLowerCase())));
}

async function loadSettings(api: Api): Promise<FactorySettings> {
  const [closeNotice, brokenNotice, inactiveValueUsd, inactivePeriod, staleFeedPeriod, underbackedPeriod] = await Promise.all(
    ["closeNotice", "brokenNotice", "inactiveValueUsd", "inactivePeriod", "staleFeedPeriod", "underbackedPeriod"]
      .map((fn) => api.factory<bigint>(fn)));
  return { closeNotice, brokenNotice, inactiveValueUsd, inactivePeriod, staleFeedPeriod, underbackedPeriod };
}

/** The StabilityPool's withdrawal delay for this market and the account's pending request (through the `stability-pool` handle). */
async function loadDelay(api: Api, sdk: Sdk, pool: Address, me?: Address): Promise<Delay> {
  const h = await sdk.resolveContract("stability-pool", [pool]);
  const [delay, request] = await Promise.all([
    api.at<bigint>(h, stabilityPoolAbi, "withdrawDelay"),
    me ? api.at<readonly [bigint, bigint]>(h, stabilityPoolAbi, "withdrawRequests", [me]) : Promise.resolve<readonly [bigint, bigint]>([0n, 0n]),
  ]);
  return { delay, amount: request[0], readyAt: request[1] };
}

/** What a stake-funded action must have requested first: `none` (no delay or no stake needed), `ask`, `wait` or `ready`. */
function delayPhase(d: Delay | undefined, need: bigint): "none" | "ask" | "wait" | "ready" {
  if (!d || d.delay === 0n || need === 0n) return "none";
  if (d.amount < need) return "ask";
  return nowSec() >= d.readyAt ? "ready" : "wait";
}

interface CoinData {
  launcher?: Address; sale?: SaleInfo; mine?: SaleAccount; coin?: Address; symbol?: string; vault?: Address; reward?: RewardInfo;
  bnb?: bigint;
}

async function loadCoin(api: Api, sdk: Sdk, me?: Address): Promise<CoinData> {
  const [coinAddr, launcher] = await Promise.all([api.coinFactory<Address>("coin"), api.coinFactory<Address>("launcher")]);
  if (isZero(launcher)) return {};
  const handle = await sdk.resolveContract("coin-launcher", []);
  const [sale, mine, bnb] = await Promise.all([
    api.at<SaleInfo>(handle, coinLauncherAbi, "saleInfo"),
    me ? api.at<SaleAccount>(handle, coinLauncherAbi, "accountInfo", [me]) : Promise.resolve(undefined),
    me ? sdk.getBalance(me) : Promise.resolve(undefined),
  ]);
  const out: CoinData = { launcher, sale, mine, bnb };
  const coin = !isZero(coinAddr) ? coinAddr : !isZero(sale.coin) ? sale.coin : undefined;
  if (coin) {
    out.coin = coin;
    out.symbol = await api.symbolOf(coin);
    const vault = await api.vaultFactory<Address>("vaultOf", [coin]);
    if (!isZero(vault)) {
      const vh = await sdk.resolveContract("coin-vault", [coin]);
      out.vault = vh.address;
      out.reward = await api.at<RewardInfo>(vh, coinVaultAbi, "rewardInfo");
    }
  }
  return out;
}


// ---------------------------------------------------------------------------------------------
// Hooks: loading with retry, and the transaction flow (simulate, write, wait, check, refetch)
// ---------------------------------------------------------------------------------------------
function useLoad<R>(load: () => Promise<R>, deps: readonly unknown[], refreshMs = 0) {
  const [data, setData] = useState<R>();
  const [error, setError] = useState<unknown>();
  const [loading, setLoading] = useState(true);
  const [nonce, setNonce] = useState(0);
  const loadRef = useRef(load);
  loadRef.current = load;
  useEffect(() => {
    let live = true;
    setLoading(true);
    loadRef.current().then(
      (d) => { if (live) { setData(d); setError(undefined); } },
      (e: unknown) => { if (live) setError(e); },
    ).finally(() => { if (live) setLoading(false); });
    return () => { live = false; };
  }, [...deps, nonce]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => {
    if (!refreshMs) return undefined;
    const id = setInterval(() => setNonce((n) => n + 1), refreshMs);
    return () => clearInterval(id);
  }, [refreshMs]);
  const reload = useCallback(() => setNonce((n) => n + 1), []);
  return { data, error, loading, reload };
}

type HandleId = "stock" | "leverage-token" | "dollar-token";

/** The market token behind a resolver id; every resolver id is a literal at its call. */
function tokenHandle(sdk: Sdk, id: HandleId, pool: Address): Promise<ResolvedContractHandle> {
  if (id === "stock") return sdk.resolveContract("stock", [pool]);
  if (id === "leverage-token") return sdk.resolveContract("leverage-token", [pool]);
  return sdk.resolveContract("dollar-token", [pool]);
}

function useTx(sdk: Sdk, t: T) {
  const [tx, setTx] = useState<TxState>({ phase: "idle" });
  const busyRef = useRef(false);
  const busy = tx.phase === "approving" || tx.phase === "simulating" || tx.phase === "writing" || tx.phase === "confirming";

  async function wait(hash: Hex) {
    setTx({ phase: "confirming", hash });
    const receipt = await sdk.waitForTx(hash);
    if (receipt.status !== "success") throw new Error("reverted");
  }
  /** Simulate, write, then wait for a successful receipt. */
  async function send(request: Parameters<Sdk["simulateContract"]>[0]) {
    setTx({ phase: "simulating" });
    const prepared = await sdk.simulateContract(request);
    setTx({ phase: "writing" });
    const hash = await sdk.writeContract(prepared.request);
    await wait(hash);
    return hash;
  }
  /** Exact-amount approval of a token (resolved handle) to one fixed spender, only when the allowance is short. */
  async function approveTo(handle: ResolvedContractHandle, spender: Address, amount: bigint, account: Address) {
    const read = () => sdk.readContract<bigint>({ contract: handle, abi: erc20Abi, functionName: "allowance", args: [account, spender] });
    if ((await read()) >= amount) return;
    setTx({ phase: "approving" });
    await send({ contract: handle, abi: erc20Abi, functionName: "approve", args: [spender, amount] });
    if ((await read()) < amount) throw new Error("allowance");
  }
  const approveGateway = (handle: ResolvedContractHandle, amount: bigint, account: Address) => approveTo(handle, GATEWAY, amount, account);
  async function run(steps: () => Promise<unknown>, onDone?: () => void) {
    if (busyRef.current) return false;
    busyRef.current = true;
    try {
      await steps();
      setTx({ phase: "success", message: t("tx.success") });
      onDone?.();
      return true;
    } catch (e) {
      const x = explain(e, t);
      setTx({ phase: x.rejected ? "rejected" : "failed", message: x.message });
      return false;
    } finally {
      busyRef.current = false;
    }
  }
  return { tx, busy, send, approveTo, approveGateway, run, setTx, reset: () => setTx({ phase: "idle" }) };
}
type Tx = ReturnType<typeof useTx>;

/** Allowance of a market token to one spender (the gateway by default), read through its resolved handle. */
function useAllowance(sdk: Sdk, api: Api, id: HandleId | undefined, pool: Address, me: Address | undefined, nonce: unknown, spender: Address = GATEWAY) {
  return useLoad(async () => {
    if (!id || !me) return undefined;
    const h = await tokenHandle(sdk, id, pool);
    return api.at<bigint>(h, erc20Abi, "allowance", [me, spender]);
  }, [id, pool, me, spender, nonce]);
}

// ---------------------------------------------------------------------------------------------
// Market list: every registry page, newest market first, read LIST_LIMIT markets at a time so the first ones show
// while the rest load. At most LIST_MAX of the newest markets are read; older ones are left out with a notice.
// Home (sorting and pages), My Positions, the markets I opened and the commission list all use it, so they cover
// every registry page. A market that cannot be read is skipped (its last good data is kept) and flagged.
// ---------------------------------------------------------------------------------------------
interface ListEntry<R> { index: number; row: MarketRow; item: R }
interface MarketList<R> {
  /** Loaded markets, newest first (highest registry index first). */
  entries: ListEntry<R>[];
  /** Markets in the registry, how many of the newest are read (at most LIST_MAX), and how many of those so far. */
  count: number; target: number; read: number;
  /** At least one market of the last pass could not be read. */
  failed: boolean;
  /** A pass over every market has finished once for this key (later refresh passes do not show "loading more"). */
  complete: boolean;
}
interface MarketListState<R> { list?: MarketList<R>; error: unknown; done: boolean; reload: () => void }

/** Reads the registry progressively for `key` (undefined: read nothing). `loadItem` adds per-market data to each row. */
function useMarketList<R>(api: Api, key: string | undefined, loadItem: (row: MarketRow) => Promise<R>): MarketListState<R> {
  const [list, setList] = useState<MarketList<R>>();
  const [error, setError] = useState<unknown>();
  const [nonce, setNonce] = useState(0);
  const itemRef = useRef(loadItem);
  itemRef.current = loadItem;
  const keyRef = useRef(key);
  const running = useRef(false);
  useEffect(() => {
    if (keyRef.current !== key) { keyRef.current = key; setList(undefined); setError(undefined); }
    if (key === undefined) return undefined;
    let live = true;
    running.current = true;
    void (async () => {
      try {
        const count = Number(await api.registry<bigint>("marketCount"));
        const target = Math.min(count, LIST_MAX);
        const got: ListEntry<R>[] = [];
        let failed = false;
        let firstError: unknown;
        // Fresh entries replace the previous pass's; a market not (yet) re-read keeps its previous entry.
        const publish = (read: number) => setList((prev) => {
          const fresh = new Set(got.map((e) => e.index));
          const kept = (prev?.entries ?? []).filter((e) => !fresh.has(e.index) && e.index >= count - target);
          const complete = Boolean(prev?.complete) || read >= target;
          return { entries: [...got, ...kept].sort((a, b) => b.index - a.index), count, target, read, failed, complete };
        });
        if (!live) return;
        if (target === 0) publish(0);
        for (let read = 0; read < target; read += LIST_LIMIT) {
          const indices = Array.from({ length: Math.min(LIST_LIMIT, target - read) }, (_, k) => count - 1 - read - k);
          const results = await Promise.allSettled(indices.map(async (index) => {
            const row = await loadRow(api, await api.registry<Address>("poolAt", [BigInt(index)]), false);
            return { index, row, item: await itemRef.current(row) };
          }));
          if (!live) return;
          for (const r of results) {
            if (r.status === "fulfilled") got.push(r.value);
            else { failed = true; firstError ??= r.reason; }
          }
          publish(read + indices.length);
        }
        setError(!got.length && failed ? firstError : undefined);
      } catch (e) {
        if (live) setError(e);
      } finally {
        if (live) running.current = false;
      }
    })();
    return () => { live = false; running.current = false; };
  }, [api, key, nonce]);
  useEffect(() => {
    if (key === undefined) return undefined;
    // A new pass starts only when the previous one has finished.
    const id = setInterval(() => { if (!running.current) setNonce((n) => n + 1); }, LIST_REFRESH_MS);
    return () => clearInterval(id);
  }, [key]);
  const reload = useCallback(() => setNonce((n) => n + 1), []);
  return { list, error, done: Boolean(list?.complete), reload };
}
const noItem = async () => undefined;

/** "Loading more", the LIST_MAX notice and the partial-failure notice of a market list. */
function ListStatus({ s, t }: { s: MarketListState<unknown>; t: T }) {
  const l = s.list;
  if (!l) return null;
  const partial = l.entries.length > 0 && (l.failed || Boolean(s.error));
  return <>
    {!s.done ? <p className="text-xs text-white/55" role="status" aria-busy="true">{t("list.loading", undefined, { n: l.read, total: l.target })}</p> : null}
    {l.count > l.target ? <p className="text-xs text-white/55">{t("list.capped", undefined, { n: l.target, total: l.count })}</p> : null}
    {partial ? <Alert tone="warning">
      <div className="flex flex-wrap items-center gap-3">
        <span>{t("list.failed")}</span>
        <Button size="sm" variant="secondary" onClick={s.reload}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button>
      </div>
    </Alert> : null}
  </>;
}

// ---------------------------------------------------------------------------------------------
// Small presentational pieces
// ---------------------------------------------------------------------------------------------
function Stat({ label, value, sub }: { label: string; value: ReactNode; sub?: ReactNode }) {
  return <div className="min-w-0 rounded-md border border-white/10 bg-black/40 p-3">
    <div className="truncate text-xs text-white/50">{label}</div>
    <div className="mt-1 break-words text-sm font-semibold text-white">{value}</div>
    {sub ? <div className="mt-0.5 break-words text-xs text-white/50">{sub}</div> : null}
  </div>;
}

function Line({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 py-1 text-sm">
    <span className="text-white/55">{label}</span>
    <span className="min-w-0 break-all text-right font-medium text-white">{children}</span>
  </div>;
}

function AddressLine({ label, value }: { label: string; value?: string }) {
  return <Line label={label}>
    <span className="inline-flex items-center gap-1">{short(value)}{value ? <CopyButton value={value} /> : null}</span>
  </Line>;
}

function Field({ label, hint, children }: { label: string; hint?: ReactNode; children: ReactNode }) {
  return <label className="block min-w-0 space-y-1">
    <span className="text-xs text-white/60">{label}</span>
    {children}
    {hint ? <span className="block break-words text-xs text-white/45">{hint}</span> : null}
  </label>;
}

function Bar({ value, total }: { value: bigint; total: bigint }) {
  const pct = total === 0n ? 0 : Number((value * 100n) / total);
  return <div className="h-2 w-full overflow-hidden rounded bg-[#303236]" role="progressbar" aria-valuenow={pct} aria-valuemin={0} aria-valuemax={100}>
    <div className="h-full bg-[#D0FF00]" style={{ width: `${pct}%` }} />
  </div>;
}

function LoadError({ error, onRetry, t }: { error: unknown; onRetry: () => void; t: T }) {
  const notFound = error instanceof Error && error.message === "not-found";
  return <Alert tone={notFound ? "warning" : "danger"}>
    <div className="flex flex-wrap items-center gap-3" data-load-error>
      <span>{notFound ? t("load.notFound") : t("load.error")}</span>
      {notFound ? null : <Button size="sm" variant="secondary" onClick={onRetry}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button>}
    </div>
  </Alert>;
}

function Skeleton() {
  return <div className="space-y-3" aria-busy="true">
    {[0, 1, 2].map((k) => <div key={k} className="h-20 w-full animate-pulse rounded-md bg-white/5" />)}
  </div>;
}

function TxNote({ tx, t }: { tx: TxState; t: T }) {
  if (tx.phase === "idle") return null;
  const pending = tx.phase === "approving" || tx.phase === "simulating" || tx.phase === "writing" || tx.phase === "confirming";
  const tone = tx.phase === "success" ? "success" : tx.phase === "failed" ? "danger" : pending ? "info" : "warning";
  const text = pending ? t(TX_KEYS[tx.phase]) : tx.message ?? "";
  return <Alert tone={tone}>
    <div className="flex flex-wrap items-center gap-2">
      <span>{text}</span>
      {tx.hash ? <span className="inline-flex items-center gap-1 text-xs text-white/60">{short(tx.hash)}<CopyButton value={tx.hash} /></span> : null}
    </div>
  </Alert>;
}

function RiskUpgrade({ t }: { t: T }) {
  return <p className="text-xs leading-5 text-white/45">{t("risk.upgrade")}</p>;
}

/** Connect or switch-network prompt; returns null when the wallet can sign on the required chain. */
function WalletGate({ sdk, t }: { sdk: Sdk; t: T }) {
  const w = sdk.wallet;
  if (!w.isConnected) {
    return <Alert tone="info">
      <div className="flex flex-wrap items-center gap-3">
        <span>{t("wallet.needed")}</span>
        <Button size="sm" onClick={() => w.connect()}><Wallet className="h-3 w-3" />{t("wallet.connect")}</Button>
      </div>
    </Alert>;
  }
  if (w.isWrongNetwork) {
    return <Alert tone="warning">
      <div className="flex flex-wrap items-center gap-3">
        <span>{t("wallet.wrongNetwork", undefined, { chain: w.requiredChainLabel })}</span>
        <Button size="sm" disabled={!w.canSwitchChain || w.isSwitchingChain} onClick={() => { void w.switchChain().catch(() => undefined); }}>
          {t("wallet.switch")}
        </Button>
      </div>
    </Alert>;
  }
  return null;
}
const canSign = (sdk: Sdk) => sdk.wallet.isConnected && !sdk.wallet.isWrongNetwork && Boolean(sdk.wallet.address);

function WalletButton({ sdk, t }: { sdk: Sdk; t: T }) {
  const w = sdk.wallet;
  if (!w.isConnected) return <Button size="sm" onClick={() => w.connect()}><Wallet className="h-3 w-3" />{t("wallet.connect")}</Button>;
  if (w.isWrongNetwork) {
    return <Button size="sm" variant="destructive" disabled={!w.canSwitchChain} onClick={() => { void w.switchChain().catch(() => undefined); }}>
      {t("wallet.switchShort")}
    </Button>;
  }
  return <span className="inline-flex items-center gap-1 rounded-md border border-white/10 px-2 py-1 text-xs text-white/70">
    <Wallet className="h-3 w-3" />{short(w.address)}
  </span>;
}

function BackLink({ t, push, to = "/", label = "back.markets" }: { t: T; push: (path: string) => void; to?: string; label?: string }) {
  return <Button size="sm" variant="ghost" onClick={() => push(to)}>← {t(label)}</Button>;
}

// ---------------------------------------------------------------------------------------------
// Market branding, display (IMarketBranding at BRANDING). A market's current factory creator may publish a name, a
// logo, a banner, a description, a strategy text, up to four links and a declared risk level. All of it is a creator
// claim: it is shown in its own dashed box labelled "provided by the creator" and never replaces the protocol facts
// (generated token symbols, underlying stock, full pool address, leverage settings, fees), which are always shown.
// A record is shown only when the branding contract belongs to MARKET_FACTORY and the record is current (its author is
// still the market's creator) and not hidden; otherwise the generated label is shown. Texts are IPFS CIDs rendered as
// escaped plain text (IpfsText), images go through IpfsImage, links through ExternalLink. A failed read shows no
// branding and never blocks the rest of the screen. The editor is in the "Market branding, editor" section.
// ---------------------------------------------------------------------------------------------
interface Branding { name: string; logo: string; banner: string; description: string; strategy: string; links: readonly string[]; risk: number }
interface BrandRecord { branding: Branding; author: Address; updatedAt: bigint; version: number; current: boolean; hidden: boolean }
type BrandMap = Map<string, BrandRecord>;

/** The CID form the Flap runtime accepts for IpfsImage and IpfsText (CIDv0 or base32 CIDv1). */
const IPFS_CID = /^(?:Qm[1-9A-HJ-NP-Za-km-z]{44}|b[a-z2-7]{20,})$/;
const brandHasContent = (b: Branding) => Boolean(b.name || b.logo || b.banner || b.description || b.strategy || b.links.length || b.risk);

/** The branding to show for a market, or undefined: only a current, not hidden record by the market's current creator. */
function shownBrand(rec: BrandRecord | undefined, row: MarketRow): Branding | undefined {
  if (!rec || rec.version === 0 || !rec.current || rec.hidden) return undefined;
  if (row.info.state === MState.None || !sameAddr(rec.author, row.info.creator)) return undefined;
  return brandHasContent(rec.branding) ? rec.branding : undefined;
}

/** Whether BRANDING authorizes against our MarketFactory (read once; a failed read is retried next time). */
let brandingFactory: Promise<boolean> | undefined;
function brandingUsable(api: Api): Promise<boolean> {
  if (!brandingFactory) {
    const check = api.branding<Address>("factory").then((f) => sameAddr(f, MARKET_FACTORY));
    brandingFactory = check;
    check.catch(() => { if (brandingFactory === check) brandingFactory = undefined; });
  }
  return brandingFactory;
}

/** Records of `pools` (brandingsOf, LIST_LIMIT pools per read), keyed by lower-case pool address. */
async function loadBrandings(api: Api, pools: readonly Address[]): Promise<BrandMap> {
  const out: BrandMap = new Map();
  if (!pools.length || !(await brandingUsable(api))) return out;
  for (let i = 0; i < pools.length; i += LIST_LIMIT) {
    const chunk = pools.slice(i, i + LIST_LIMIT);
    const recs = await api.branding<readonly BrandRecord[]>("brandingsOf", [chunk]);
    chunk.forEach((p, k) => { if (recs[k]) out.set(p.toLowerCase(), recs[k]); });
  }
  return out;
}

/** Branding of the markets on screen; data is undefined while loading or after a failure (cards then show no branding). */
function useBrandings(api: Api, pools: readonly Address[]) {
  return useLoad(() => loadBrandings(api, pools), [pools.join(",").toLowerCase()], LIST_REFRESH_MS);
}

/** One market's record, or undefined when the contract is not ours or the read fails. */
async function loadBrandRecord(api: Api, pool: Address): Promise<BrandRecord | undefined> {
  if (!(await brandingUsable(api))) return undefined;
  return api.branding<BrandRecord>("brandingOf", [pool]);
}

/** Protocol facts a market card shows next to any branding: the leveraged token's symbol and the creator's fee part. */
interface CardFacts { xSymbol?: string; creatorBps?: number }
const xSymbolCache = new Map<string, Promise<string>>();
function xSymbolOf(api: Api, sdk: Sdk, pool: Address): Promise<string> {
  const key = pool.toLowerCase();
  let hit = xSymbolCache.get(key);
  if (!hit) {
    hit = sdk.resolveContract("leverage-token", [pool]).then((h) => api.symbolOf(h.address));
    xSymbolCache.set(key, hit);
    hit.catch(() => xSymbolCache.delete(key));
  }
  return hit;
}
async function loadCardFacts(api: Api, sdk: Sdk, rows: readonly MarketRow[]): Promise<Map<string, CardFacts>> {
  const entries = await Promise.all(rows.map(async (row) => {
    const [xSymbol, creatorBps] = await Promise.all([
      xSymbolOf(api, sdk, row.pool).catch(() => undefined),
      // An unconfigured (standard) market has no own creator rate: its creator share is paid out of the platform part, so the
      // card shows "platform and creator" together instead of a creator part of 0%.
      api.registry<readonly [boolean, number]>("creatorFee", [row.pool]).then((c) => (c[0] ? c[1] : undefined), () => undefined),
    ]);
    return [row.pool.toLowerCase(), { xSymbol, creatorBps }] as const;
  }));
  return new Map(entries);
}
function useCardFacts(api: Api, sdk: Sdk, rows: readonly MarketRow[]) {
  return useLoad(() => loadCardFacts(api, sdk, rows), [rows.map((r) => r.pool).join(",")], LIST_REFRESH_MS);
}

/** A creator image by IPFS CID. A logo that is missing a valid CID or fails to load becomes a neutral tile; a banner disappears. */
function BrandImage({ cid, alt, className, tile }: { cid: string; alt: string; className: string; tile: boolean }) {
  const [failed, setFailed] = useState("");
  if (!IPFS_CID.test(cid) || failed === cid) {
    return tile ? <div data-brand-image="failed" role="img" aria-label={alt}
      className={`${className} flex items-center justify-center border border-white/10 bg-white/5 text-white/40`}><ImageOff className="h-4 w-4" /></div> : null;
  }
  return <div data-brand-image="shown" className={`${className} overflow-hidden bg-white/5`}>
    <IpfsImage cid={cid} alt={alt} className="h-full w-full object-cover" onError={() => setFailed(cid)} />
  </div>;
}

/** "Provided by the creator" label shown with every piece of branding. */
function ByCreator({ t }: { t: T }) {
  return <span className="inline-flex flex-wrap items-center gap-1 text-xs text-white/55">
    <StatusBadge tone="neutral">{t("brand.byCreator")}</StatusBadge>{t("brand.notChecked")}
  </span>;
}

/** The creator's declared risk level, labelled as the creator's own claim (0 = not declared). */
function brandRiskText(risk: number, t: T) {
  return risk > 0 ? t("brand.riskLevel", undefined, { n: risk, max: BRAND.risk }) : t("brand.riskNone");
}

/** A creator text: a local draft (editor preview) or an IPFS text CID, as escaped plain text in a scrolling box. The box is
 * direction-isolated (dir="auto"), so right-to-left or override characters in the text cannot reorder anything around it. */
function BrandText({ label, cid, draft, t }: { label: string; cid: string; draft?: string; t: T }) {
  if (draft === undefined ? !cid : !draft) return null;
  return <div className="space-y-1">
    <div className="text-xs text-white/55">{label}</div>
    <div dir="auto" className="max-h-60 overflow-y-auto rounded-md border border-white/10 bg-black/30 p-3 text-sm leading-6 text-white/80 [unicode-bidi:isolate]">
      {draft !== undefined ? <span className="whitespace-pre-wrap break-words">{draft}</span>
        : <IpfsText cid={cid} fallback={t("brand.textFallback")} />}
    </div>
  </div>;
}

/** The host a creator link leads to (shown in full, never truncated), or undefined for a link the app does not open: not a
 * plain https URL, or one with a user name or password (`https://trusted.example@other.example` leads to other.example). */
function linkHost(u: string): string | undefined {
  return linkOk(u) ? new URL(u).hostname : undefined;
}

/** The creator's content in its own dashed box. `drafts` replaces the two texts in the editor's preview. The name sits in a
 * <bdi> (direction-isolated); each link shows its full host above an "Open link" control. */
function BrandClaims({ b, t, locale, drafts, actions }: {
  b: Branding; t: T; locale: string; drafts?: { description?: string; strategy?: string }; actions?: ReactNode;
}) {
  return <section aria-label={t("brand.byCreator")} data-brand="claims" className="min-w-0 space-y-3 rounded-md border border-dashed border-white/25 bg-white/[0.02] p-4">
    <ByCreator t={t} />
    {b.banner ? <BrandImage cid={b.banner} alt={t("brand.bannerAlt")} className="aspect-[3/1] w-full rounded-md" tile={false} /> : null}
    <div className="flex min-w-0 items-center gap-3">
      {b.logo ? <BrandImage cid={b.logo} alt={t("brand.logoAlt")} className="h-14 w-14 shrink-0 rounded-md" tile /> : null}
      {b.name ? <h2 className="min-w-0 break-words text-lg font-semibold"><bdi data-brand-name>{b.name}</bdi></h2> : null}
    </div>
    <Line label={t("brand.risk")}>{brandRiskText(b.risk, t)}</Line>
    <BrandText label={t("brand.description")} cid={b.description} draft={drafts?.description} t={t} />
    <BrandText label={t("brand.strategy")} cid={b.strategy} draft={drafts?.strategy} t={t} />
    {b.links.length ? <div className="space-y-1">
      <div className="text-xs text-white/55">{t("brand.links")}</div>
      <ul className="space-y-1">
        {b.links.map((u, i) => {
          const host = linkHost(u);
          return <li key={i} className="min-w-0 space-y-0.5">
            {host ? <>
              <div className="break-all font-mono text-xs text-white/70" data-brand-link-host>{host}</div>
              <ExternalLink url={u} locale={locale} className="text-sm">{t("brand.openLink")}</ExternalLink>
            </> : <span className="text-xs text-white/45" data-brand-link="unsupported">{t("brand.linkUnsupported")}</span>}
          </li>;
        })}
      </ul>
    </div> : null}
    {actions}
  </section>;
}

/** Market or details actions shown with branding: open the trade form, or the stake form. */
function TradeStake({ onTrade, onStake, t }: { onTrade: () => void; onStake: () => void; t: T }) {
  return <div className="flex flex-wrap gap-2">
    <Button size="sm" onClick={onTrade}>{t("brand.trade")}</Button>
    <Button size="sm" variant="secondary" onClick={onStake}>{t("brand.stake")}</Button>
  </div>;
}

/** The full pool address with a copy control (always shown, branded or not). */
function PoolAddress({ pool, t }: { pool: Address; t: T }) {
  return <div className="flex min-w-0 items-center gap-1 text-xs text-white/60">
    <span className="shrink-0">{t("addr.pool")}</span>
    <span className="min-w-0 break-all font-mono">{pool}</span>
    <CopyButton value={pool} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/` Home: the coin banner and the markets
// ---------------------------------------------------------------------------------------------
function CoinBanner({ api, sdk, t, push }: { api: Api; sdk: Sdk; t: T; push: (path: string) => void }) {
  const d = useLoad(() => loadCoin(api, sdk), [], REFRESH_MS * 2);
  const open = () => push("/coin");
  if (d.error && !d.data) return <LoadError error={d.error} onRetry={d.reload} t={t} />;
  if (!d.data) return <Skeleton />;
  const s = d.data.sale;
  const sym = d.data.symbol ?? t("coin.name");
  return <Card><CardContent className="space-y-3 pt-5">
    <div className="flex flex-wrap items-center gap-2">
      <h2 className="text-lg font-semibold">{t("coin.title", undefined, { symbol: sym })}</h2>
      {s ? <SaleChip state={s.state} t={t} /> : null}
    </div>
    {!s ? <p className="text-sm text-white/65">{t("coin.notStarted")}</p> : null}
    {s && s.state === Sale.Open ? <div className="space-y-2">
      <Bar value={s.lotsSold} total={s.lotCount} />
      <div className="flex flex-wrap justify-between gap-2 text-sm text-white/70">
        <span>{t("coin.progress", undefined, { sold: s.lotsSold.toString(), total: s.lotCount.toString() })}</span>
        <span>{t("coin.lotPrice", undefined, { price: fmt(s.lotPrice) })}</span>
      </div>
    </div> : null}
    {s && s.state === Sale.Launched && d.data.reward ? <div className="space-y-1 text-sm text-white/70">
      <Line label={t("coin.rate")}>{t("coin.perDay", undefined, { amount: fmt(d.data.reward.rate * DAY, 18, 2), symbol: sym })}</Line>
      <Line label={t("coin.reserve")}>{fmt(d.data.reward.reserve, 18, 2)} {sym}</Line>
    </div> : null}
    {s && (s.state === Sale.Failed || s.state === Sale.Cancelled) ? <p className="text-sm text-white/65">{t("coin.endedHint")}</p> : null}
    <Button size="sm" variant="secondary" onClick={open}>{t("coin.open")}</Button>
  </CardContent></Card>;
}

function SaleChip({ state, t }: { state: number; t: T }) {
  const tone = state === Sale.Open ? "neutral" : state === Sale.Launched ? "success" : "danger";
  const key = state === Sale.Open ? "sale.open" : state === Sale.Launched ? "sale.launched" : state === Sale.Failed ? "sale.failed" : "sale.cancelled";
  return <StatusBadge tone={tone}>{t(key)}</StatusBadge>;
}

/** Live: whether deposits pass now (no chip until probed, except a pause the lens already reports); closing; settled. */
function StateChip({ row, t }: { row: MarketRow; t: T }) {
  if (row.state === MState.Settled) return <StatusBadge tone="neutral">{t("state.settled")}</StatusBadge>;
  if (row.state === MState.Closing) return <StatusBadge tone="warning">{t("state.closing")}</StatusBadge>;
  if (!row.probed) return row.view.mintsPaused ? <StatusBadge tone="warning">{t("chip.paused")}</StatusBadge> : null;
  if (row.reason === 1) return <StatusBadge tone="warning">{t("chip.paused")}</StatusBadge>;
  return row.open ? <StatusBadge tone="success">{t("chip.open")}</StatusBadge> : <StatusBadge tone="warning">{t("chip.closed")}</StatusBadge>;
}

/** Closing summary shared by the home card and the market page: the reason and when settlement can start. */
function ClosingSummary({ info, t, locale }: { info: FactoryMarket; t: T; locale: string }) {
  return <div className="space-y-1 text-sm text-white/70">
    <p>{t(REASON_KEYS[info.reason] ?? "reason.creator")}</p>
    <p>{t("state.closingNote")}</p>
    {info.settleAfter > 0n ? <p>{t("state.settleAt", undefined, { date: fmtDate(info.settleAfter, locale) })}</p> : null}
  </div>;
}

function Pages({ page, pages, select, t }: { page: number; pages: number; select: (page: number) => void; t:T }) {
  if (pages < 2) return null;
  return <div className="flex items-center justify-between">
    <Button size="sm" variant="outline" disabled={!page} onClick={() => select(page-1)}>{t("page.prev")}</Button>
    {page+1} / {pages}
    <Button size="sm" variant="outline" disabled={page+1 >= pages} onClick={() => select(page+1)}>{t("page.next")}</Button>
  </div>;
}

/** Mint fee parts: stakers, platform and the creator (the creator part is undefined until read). */
function feeParts(row: MarketRow, creatorBps: number | undefined, t: T) {
  if (creatorBps === undefined) return t("fee.partsShort", undefined, { staker: fmtBpsPct(row.mintFee[0]), other: fmtBpsPct(row.mintFee[1]) });
  return t("fee.parts", undefined, { staker: fmtBpsPct(row.mintFee[0]), platform: fmtBpsPct(Math.max(row.mintFee[1] - creatorBps, 0)), creator: fmtBpsPct(creatorBps) });
}

/** A market on the home and creator pages. The branding (if any) sits in its own labelled box; the generated symbols,
 * the stock, the leverage settings, the fee parts and the full pool address are always shown. Trade and Stake open the
 * market page on the matching form. */
function MarketCard({ row, t, locale, push, brand, facts }: {
  row: MarketRow; t: T; locale: string; push: (path: string) => void; brand?: Branding; facts?: CardFacts;
}) {
  const v = row.view;
  const settled = row.state === MState.Settled;
  const open = () => push(`/market/${row.pool}`);
  // Branding appears only once the generated xSTOCK symbol is known, so it never shows without it.
  const shown = facts?.xSymbol ? brand : undefined;
  return <div className="min-w-0 space-y-3 rounded-md border border-white/10 bg-black/50 p-4 hover:border-[#D0FF00]/60">
    {shown ? <div data-brand="card" className="flex min-w-0 items-center gap-3 rounded-md border border-dashed border-white/25 p-2">
      {shown.logo ? <BrandImage cid={shown.logo} alt={t("brand.logoAlt")} className="h-10 w-10 shrink-0 rounded" tile /> : null}
      <div className="min-w-0 space-y-1">
        {shown.name ? <div className="break-words font-semibold"><bdi data-brand-name>{shown.name}</bdi></div> : null}
        <ByCreator t={t} />
        {shown.risk ? <div className="text-xs text-white/60">{t("brand.riskCard", undefined, { level: brandRiskText(shown.risk, t) })}</div> : null}
      </div>
    </div> : null}
    <button type="button" onClick={open} className="block w-full min-w-0 text-left">
    <div className="flex flex-wrap items-center gap-2">
      <span className="break-all text-base font-semibold">{row.symbol}</span>
      {facts?.xSymbol ? <span className="text-xs text-white/60">{facts.xSymbol} · sUSD</span> : null}
      <StatusBadge>{bandLabel(v)}</StatusBadge>
      <StateChip row={row} t={t} />
    </div>
    {row.state === MState.Closing ? <div className="mt-3"><ClosingSummary info={row.info} t={t} locale={locale} /></div> : null}
    {settled ? <p className="mt-3 text-sm text-white/70">{t("state.settledNote")}</p> : <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-3">
      {v.strength > 0 ? <Stat label={t("range.strength")} value={v.strength+"%"} /> : <Stat label={t("range.mid")} value={fmtLev(v.effBand.target)} />}
      <Stat label={t("market.fee")} value={fmtBpsPct(row.mintBps)} sub={feeParts(row, facts?.creatorBps, t)} />
      <Stat label={t("stat.staked")} value={fmt(v.totalStaked) + " sUSD"} />
      <Stat label={t("stat.price")} value={fmtUsd(v.price)} sub={priceAgeText(v.priceAge, t)} />
      <Stat label={t("stat.leverageNow")} value={fmtLev(v.leverage)} sub={t("stat.cap", undefined, { cap: fmtLev(v.effBand.sell) })} />
      <Stat label={t("stat.pays")} value={fmtPct(v.fundingRate)} sub={t("stat.paysSub")} />
      <Stat label={t("stat.roomDollar")} value={`${fmt(v.dollarMintRoom, 18, 2)} ${row.symbol}`} />
      <Stat label={t("stat.roomLeverage")} value={`${fmt(v.leverageMintRoom, 18, 2)} ${row.symbol}`} />
    </div>}
    </button>
    <PoolAddress pool={row.pool} t={t} />
    {row.state === MState.Live ? <TradeStake t={t} onTrade={open} onStake={() => push(`/market/${row.pool}?do=stake`)} /> : null}
  </div>;
}

/** Sorts every loaded market (newest first on input). Settled markets always go last; the sort is stable. */
function sortRows(rows: MarketRow[], sort: string): MarketRow[] {
  return [...rows].sort((a, b) => {
    if (sort === "market.order") return Number(a.state === MState.Settled) - Number(b.state === MState.Settled);
    if (a.state !== b.state) return a.state - b.state;
    if (sort === "market.lowFee") return a.mintBps - b.mintBps;
    return a.view.totalStaked === b.view.totalStaked ? 0 : a.view.totalStaked > b.view.totalStaked ? -1 : 1;
  });
}

function Home({ api, sdk, t, locale, push }: { api: Api; sdk: Sdk; t: T; locale: string; push: (path: string) => void }) {
  const [page,setPage] = useState(0);
  const [sort,setSort] = useState("market.order");
  const markets = useMarketList(api, "home", noItem);
  const all = (markets.list?.entries ?? []).map((e) => e.row);
  // Sorting covers every loaded market; the pages only split the sorted list for display.
  const sorted = sortRows(all, sort);
  const pages = Math.ceil(sorted.length / LIST_LIMIT);
  const at = Math.min(page, Math.max(pages - 1, 0));
  // Deposit probes, branding and card facts are read for the markets on this page only.
  const rows = useProbes(api, sorted.slice(at * LIST_LIMIT, (at + 1) * LIST_LIMIT));
  const brands = useBrandings(api, rows.map((r) => r.pool));
  const facts = useCardFacts(api, sdk, rows);
  return <div className="space-y-4">
    <CoinBanner api={api} sdk={sdk} t={t} push={push} />
    <div className="flex flex-wrap items-center justify-between gap-2">
      <h1 className="text-xl font-semibold">{t("nav.markets")}</h1>
      <Button size="sm" onClick={() => push("/create")}>{t("home.create")}</Button>
    </div>
    {markets.error && !all.length ? <LoadError error={markets.error} onRetry={markets.reload} t={t} /> : null}
    {!markets.list && !markets.error ? <Skeleton /> : null}
    {markets.done && !all.length && !markets.error ? <p className="text-sm text-white/55">{t("home.empty")}</p> : null}
    <ListStatus s={markets} t={t} />
    <Pages page={at} pages={pages} select={setPage} t={t} />
    {all.length > 1 ? <div className="flex flex-wrap gap-2">{["market.order","market.lowFee","market.stakers"].map(k =>
      <Button key={k} size="sm" variant={sort === k ? "secondary" : "outline"} onClick={() => { setSort(k); setPage(0); }}>{t(k)}</Button>)}</div> : null}
    <div className="grid gap-3 md:grid-cols-2">
      {rows.map((row) => <MarketCard key={row.pool} row={row} t={t} locale={locale} push={push}
        brand={shownBrand(brands.data?.get(row.pool.toLowerCase()), row)} facts={facts.data?.get(row.pool.toLowerCase())} />)}
    </div>
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/market/<pool>`: deposit, withdraw, rewards, closing and settlement
// ---------------------------------------------------------------------------------------------
/** MarketLens.feeNoticeStatus: [status (NOTICE), fee, staker, effectiveAt, expiresAt]. */
type NoticeStatus = readonly [number, number, number, bigint, bigint];
/** IMarketFactory.NoticeStatus. */
enum Notice { None = 0, Pending = 1, Ready = 2, Expired = 3, Invalid = 4 }
interface MarketDetail {
  rebates: bigint[]; pendingStaker: number; campaign: readonly [Address, bigint, bigint, bigint, bigint]; unused: bigint;
  creatorRate: readonly [boolean, number]; notice: readonly [number, bigint]; mint: Rates; redeem: Rates;
  /** The lens's view of the announced fee change; undefined when it could not be read (the page then falls back to feeNotice). */
  noticeStatus?: NoticeStatus;
  /** What a takeover locks now (MarketFactory.takeOverStake), read for closing markets; undefined when unreadable. */
  takeOverStake?: bigint;
  row: MarketRow; stockBal?: bigint; acct?: AccountView; xToken: Address; xSymbol: string; extraSymbol?: string; cs: CloseStatus;
  set: FactorySettings; delay: Delay; coin: Address; coinSymbol: string; coinBal?: bigint;
}

async function loadMarket(api: Api, sdk: Sdk, pool: Address, me?: Address): Promise<MarketDetail> {
  const known = await api.registry<Address>("poolOf", [pool]);
  if (!sameAddr(known, pool)) throw new Error("not-found");
  const [row, xh, coin] = await Promise.all([loadRow(api, pool), sdk.resolveContract("leverage-token", [pool]), api.factory<Address>("coin")]);
  const [xSymbol, extraSymbol, coinSymbol, acct, stockBal, coinBal, cs, set, delay] = await Promise.all([
    api.symbolOf(xh.address),
    isZero(row.view.extraRewardToken) ? Promise.resolve(undefined) : api.symbolOf(row.view.extraRewardToken),
    api.symbolOf(coin),
    me ? api.lens<AccountView>("accountView", [pool, me]) : Promise.resolve(undefined),
    me ? sdk.readErc20Balance(row.view.stock) : Promise.resolve(undefined),
    me ? sdk.readErc20Balance(coin) : Promise.resolve(undefined),
    api.factory<CloseStatus>("closeStatus", [pool]),
    loadSettings(api),
    loadDelay(api, sdk, pool, me),
  ]);
  const sp = await sdk.resolveContract("stability-pool", [pool]);
  const [rebates, pendingStaker, campaign, unused, creatorRate, notice, mint, redeem, noticeStatus, takeOverStake] = await Promise.all([
    me ? Promise.all([true, false].map((mint) => sdk.readContract<bigint>({ address: REVENUE, abi: revenueAbi, functionName: "rebateRate", args: [me,pool,mint] }).catch(() => 0n))) : [0n,0n],
    api.factory<number>("pendingStaker", [pool]),
    api.at<MarketDetail["campaign"]>(sp, stabilityPoolAbi, "campaign"),
    me ? api.at<bigint>(sp, stabilityPoolAbi, "unusedCampaign", [me]) : 0n,
    api.registry<readonly [boolean, number]>("creatorFee", [pool]), api.factory<readonly [number, bigint]>("feeNotice", [pool]),
    api.registry<Rates>("tradeFee", [pool, true]), api.registry<Rates>("tradeFee", [pool, false]),
    api.lens<NoticeStatus>("feeNoticeStatus", [MARKET_FACTORY, pool]).catch(() => undefined),
    row.state === MState.Closing ? api.factory<bigint>("takeOverStake", [pool]).catch(() => undefined) : Promise.resolve(undefined),
  ]);
  return { rebates, pendingStaker, campaign, unused, creatorRate, notice, mint, redeem, noticeStatus, takeOverStake, row, stockBal, acct,
    xToken: xh.address, xSymbol, extraSymbol, cs, set, delay, coin, coinSymbol, coinBal };
}

type Tab = "deposit" | "withdraw" | "rewards";
const TAB_KEYS: Record<Tab, string> = { deposit: "tab.deposit", withdraw: "tab.withdraw", rewards: "tab.rewards" };
type Action = "dollar" | "leverage" | "stake" | "unstake" | "sell" | "sellWallet" | "redeemX" | "pair";
type Source = "stock" | "x" | "sWallet" | "staked";
/** Gateway function, what the input is spent from, and the token handle to approve (if any). */
const ACTIONS: Record<Action, { fn: string; from: Source; handle?: HandleId; key: string; about: string }> = {
  dollar: { fn: "depositDollar", from: "stock", handle: "stock", key: "action.earn", about: "about.dollar" },
  leverage: { fn: "depositLeverage", from: "stock", handle: "stock", key: "action.leverage", about: "about.leverage" },
  stake: { fn: "stake", from: "sWallet", handle: "dollar-token", key: "action.stake", about: "about.stake" },
  unstake: { fn: "unstake", from: "staked", key: "action.unstake", about: "about.unstake" },
  sell: { fn: "unstakeAndRedeem", from: "staked", key: "action.sell", about: "about.sell" },
  sellWallet: { fn: "redeemDollar", from: "sWallet", key: "action.sellWallet", about: "about.sellWallet" },
  redeemX: { fn: "redeemLeverage", from: "x", handle: "leverage-token", key: "action.redeemX", about: "about.redeemX" },
  pair: { fn: "pairExit", from: "x", handle: "leverage-token", key: "action.pair", about: "about.pair" },
};
/** Tabs of a market in each state. A closing market takes no new deposits (only staking wallet sUSD); a settled one pays out. */
function tabsFor(state: MState): Tab[] {
  if (state === MState.Settled) return ["rewards"];
  return state === MState.Closing ? ["withdraw", "deposit", "rewards"] : ["deposit", "withdraw", "rewards"];
}
function actionsFor(tab: Tab, state: MState): Action[] {
  if (tab === "deposit") return state === MState.Live ? ["dollar", "leverage", "stake"] : ["stake"];
  return ["unstake", "sell", "sellWallet", "redeemX", "pair"];
}

/** A lens quote, tagged with the input it was made for so a stale quote is never used. */
interface Quote {
  out: bigint; out2?: bigint; fee?: bigint; allowed: boolean; debt?: bigint; sNeeded?: bigint; key: string;
  /** Deposits: MarketLens.DepositStatus for this amount, and the leverage after the deposit (0 when not readable). */
  status?: number; levAfter?: bigint;
}

/** StabilityPool.startCampaign's rule for replacing the campaign `c` that runs at `now`, with the same arithmetic: the new one
 * must end no earlier (now + duration >= end) and pay at least the running one's remaining rate
 * (amount * (end - now) >= (budget - vested) * duration, vested pro rata over [start, end] as the pool releases it). The old
 * sponsor's unpaid rest `left` then becomes refundable to that sponsor (unusedCampaign / claimUnusedCampaign). */
function campaignRule(c: MarketDetail["campaign"], now: bigint) {
  const [, budget, start, end] = c;
  const vested = now >= end ? budget : now <= start ? 0n : (budget * (now - start)) / (end - start);
  const left = budget - vested;
  const rest = end > now ? end - now : 1n;
  return {
    left, rest,
    /** Whole days the new campaign needs at least to end no earlier. */
    minDays: (rest + DAY - 1n) / DAY,
    /** The smallest budget the pool accepts for `duration`. */
    minBudget: (duration: bigint) => (left * duration + rest - 1n) / rest,
    check: (amount: bigint, duration: bigint): "ok" | "end" | "rate" =>
      now + duration < end ? "end" : amount * rest < left * duration ? "rate" : "ok",
  };
}

/** `start` is the `do` query value: "stake" opens the stake form (the Stake action of a market card). */
function MarketPage({ sdk, api, t, locale, push, pool, start }: {
  sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void; pool: Address; start?: string;
}) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadMarket(api, sdk, pool, me), [pool, me], REFRESH_MS);
  // Branding is read on its own, so a failure there never affects the market data. The editor is offered only while the
  // branding contract is known to answer to this app's factory (no uploads for a contract that could never take them).
  const brandRec = useLoad(() => loadBrandRecord(api, pool), [pool], REFRESH_MS * 4);
  const brandOk = useLoad(() => brandingUsable(api), [], REFRESH_MS * 4);
  const [proposed, setProposed] = useState<number | null>(null);
  const [nextStake, setNextStake] = useState<number | null>(null);
  const [budgetText, setBudgetText] = useState("");
  const [days, setDays] = useState("30");
  useEffect(() => { setProposed(null); setNextStake(null); setBudgetText(""); setDays("30"); }, [pool, me]);
  const [tabPick, setTabPick] = useState<Tab | null>(null);
  const [actionPick, setActionPick] = useState<Action | null>(start === "stake" ? "stake" : null);
  const [amountText, setAmountText] = useState("");
  const [riskAck, setRiskAck] = useState(false);
  const [riskOpen, setRiskOpen] = useState(false);
  const [riskTick, setRiskTick] = useState(false);
  const state = d.data?.row.state ?? MState.Live;
  const tabs = tabsFor(state);
  const tab = tabPick && tabs.includes(tabPick) ? tabPick : tabs[0];
  const actions = tab === "rewards" ? [] : actionsFor(tab, state);
  const action = actionPick && actions.includes(actionPick) ? actionPick : actions[0] ?? "unstake";
  const amount = parseAmount(amountText);
  const cfg = ACTIONS[action];
  const allowance = useAllowance(sdk, api, cfg.handle, pool, me, tx.tx.phase);
  const quoteKey = (a: Action, amt: bigint | null) => `${pool}:${a}:${amt?.toString() ?? ""}`;
  const acct = d.data?.acct;

  /** Quotes `a` for `amt` at the latest price (MarketLens), tagged with its input. */
  async function getQuote(a: Action, amt: bigint): Promise<Quote> {
    const key = quoteKey(a, amt);
    if (a === "leverage") {
      const [mint, status, levAfter] = await Promise.all([
        api.lens<readonly [bigint, bigint, boolean, bigint]>("quoteMintLeverage", [pool, amt]),
        api.lens<number>("depositStatus", [pool, false, amt]),
        api.lens<bigint>("quoteLeverageAfterMintLeverage", [pool, amt]),
      ]);
      return { out: mint[0], fee: mint[1], allowed: mint[2] && Number(status) === DEPOSIT_OPEN, status: Number(status), levAfter, key };
    }
    if (a === "dollar") {
      // out is net of the sUSD mint fee; the fee (in sUSD) stays in the market.
      const [mint, status, levAfter] = await Promise.all([
        api.lens<readonly [bigint, boolean, bigint, bigint]>("quoteMintDollar", [pool, amt]),
        api.lens<number>("depositStatus", [pool, true, amt]),
        api.lens<bigint>("quoteLeverageAfterMintDollar", [pool, amt]),
      ]);
      return { out: mint[0], fee: mint[3], allowed: mint[1] && Number(status) === DEPOSIT_OPEN, status: Number(status), levAfter, key };
    }
    if (a === "sell" || a === "sellWallet") {
      const [out, out2] = await api.lens<readonly [bigint, bigint, bigint]>("quoteRedeemDollar", [pool, amt]);
      return { out, out2, allowed: out + out2 > 0n, key };
    }
    if (a === "redeemX") {
      const [out, fee, debt, allowed] = await api.lens<readonly [bigint, bigint, bigint, boolean, bigint]>("quoteRedeemLeverage", [pool, amt]);
      return { out, fee, debt, allowed, key };
    }
    if (a === "pair") {
      const [sNeeded, out, out2, fee] = await api.lens<readonly [bigint, bigint, bigint, bigint]>("quoteRedeemPair", [pool, amt]);
      const have = acct ? acct.dollarBalance + acct.stake : undefined;
      return { out, out2, fee, sNeeded, allowed: (have === undefined || have >= sNeeded) && out + out2 > 0n, key };
    }
    return { out: amt, allowed: true, key };
  }
  const needsQuote = action !== "stake" && action !== "unstake";
  const quote = useLoad<Quote | undefined>(async () => {
    if (tab === "rewards" || !needsQuote || amount === null || amount === 0n) return undefined;
    return getQuote(action, amount);
  }, [pool, tab, action, amount?.toString(), tx.tx.phase]); // eslint-disable-line react-hooks/exhaustive-deps

  if (d.error && !d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><Skeleton /></div>;
  const x = d.data, row = x.row, v = row.view;
  const sym = row.symbol;
  const settled = row.state === MState.Settled;
  const blocked = Boolean(acct?.operatorBlocked);
  const platform = x.mint[1] - x.creatorRate[1];
  const commission = proposed ?? x.creatorRate[1];
  const incentive = nextStake ?? x.mint[0];
  const combined = platform + commission + incentive;
  const invalid = combined < 20 || combined > 40;
  const budget = parseAmount(budgetText) ?? 0n;
  const duration = /^[1-9][0-9]?$/.test(days) && Number(days) <= 90 ? BigInt(days) * 86400n : 0n;
  const active = x.campaign[3] > nowSec();
  const owner = row.state === MState.Live && me && sameAddr(me, row.info.creator);
  // A running campaign can be replaced by one that ends no earlier and pays at least its remaining rate.
  const rule = active ? campaignRule(x.campaign, nowSec()) : undefined;
  const verdict = rule && duration > 0n && budget >= WAD ? rule.check(budget, duration) : "ok";
  const brand = shownBrand(brandRec.data, row);
  // A settled market's creator may still remove its branding (clearBranding works in any state).
  const canBrand = Boolean(me && brandOk.data === true && row.info.state !== MState.None && sameAddr(me, row.info.creator));
  // The announced fee change as the lens judges it; without that read, the factory's notice (Apply then relies on the simulation).
  const ns = x.noticeStatus;
  const nStatus: Notice = ns ? ns[0] : x.notice[1] === 0n ? Notice.None : nowSec() >= x.notice[1] ? Notice.Ready : Notice.Pending;
  const [nFee, nStaker, nAt, nEnds]: readonly [number, number, bigint, bigint | undefined] = ns ? [ns[1], ns[2], ns[3], ns[4]]
    : [x.notice[0], x.pendingStaker, x.notice[1], undefined];
  const pick = (a: Action | null) => { setTabPick("deposit"); setActionPick(a); setAmountText(""); tx.reset(); };
  async function fundCampaign() {
    if (!me || !owner || !duration || budget < WAD || verdict !== "ok") return;
    await tx.run(async () => {
      const token = await sdk.resolveContract("market-coin", []);
      if (!sameAddr(token.address, x.coin)) throw new Error("not-found");
      await tx.approveTo(token, MARKET_FACTORY, budget, me);
      await tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "fundCampaign", args: [pool, budget, duration] });
    }, () => { setBudgetText(""); d.reload(); });
  }
  // Only a finished quote made for exactly this action and amount is used.
  const q = !needsQuote ? (amount ? { out: amount, allowed: true, key: quoteKey(action, amount) } : undefined)
    : quote.data && !quote.loading && !quote.error && quote.data.key === quoteKey(action, amount) ? quote.data : undefined;
  const balance = !me ? undefined : cfg.from === "stock" ? x.stockBal : cfg.from === "x" ? acct?.leverageBalance
    : cfg.from === "sWallet" ? acct?.dollarBalance : acct?.stake;
  const inSymbol = cfg.from === "stock" ? sym : cfg.from === "x" ? x.xSymbol : "sUSD";
  const outSymbol = action === "dollar" ? t("unit.stakedSusd") : action === "leverage" ? x.xSymbol : action === "stake" ? t("unit.stakedSusd")
    : action === "unstake" ? "sUSD" : sym;
  const feeSymbol = action === "dollar" ? "sUSD" : sym;
  const feeGross = q?.fee === undefined ? 0n : action === "leverage" ? (amount ?? 0n) : action === "dollar" ? q.out + q.fee
    : action === "redeemX" ? q.out + q.fee : action === "pair" ? q.out + q.fee : 0n;
  const feeRate = feeGross > 0n ? fmtBpsPct(((q?.fee ?? 0n) * BPS + feeGross / 2n) / feeGross) : "-";
  const isDeposit = action === "dollar" || action === "leverage";
  const levAfter = q && q.allowed && isDeposit && q.levAfter ? q.levAfter : undefined;
  const needsApproval = cfg.handle !== undefined && allowance.data !== undefined && amount !== null && allowance.data < amount;
  // A withdrawal delay on the market's StabilityPool: unstaking must be requested first and waits for the delay.
  const stakeNeed = action === "unstake" || action === "sell" ? amount ?? 0n
    : action === "pair" && q?.sNeeded !== undefined ? (q.sNeeded < (acct?.stake ?? 0n) ? q.sNeeded : acct?.stake ?? 0n) : 0n;
  const dp = delayPhase(x.delay, stakeNeed);
  const gate = !q ? null : q.allowed ? null
    : isDeposit ? (q.status ? t(DEPOSIT_KEYS[q.status] ?? "gate.depositClosed") : t("gate.depositClosed"))
    : action === "redeemX" ? (q.debt && q.debt > 0n ? t("hint.delever") : t("gate.redeemXClosed"))
    : action === "pair" ? t("hint.pairSusd", undefined, { amount: fmt(q.sNeeded) }) : t("gate.blocked");

  async function act() {
    const account = sdk.wallet.address;
    if (!account || amount === null || amount === 0n) return;
    if (dp === "ask") {
      await tx.run(() => tx.send({ address: GATEWAY, abi: gatewayAbi, functionName: "requestUnstake", args: [pool, stakeNeed] }), d.reload);
      return;
    }
    if (action === "leverage" && !riskAck) { setRiskOpen(true); return; }
    await tx.run(async () => {
      if (balance !== undefined && amount > balance) throw new Error("balance");
      // Re-quote this exact action and amount right before any approval or write; the minimum comes from it.
      const fresh = await getQuote(action, amount);
      if (!fresh.allowed) throw new Error("blocked");
      const outMin = minus(fresh.out, SLIPPAGE_BPS);
      const out2Min = fresh.out2 !== undefined ? minus(fresh.out2, SLIPPAGE_BPS) : 0n;
      if (cfg.handle) {
        const handle = await tokenHandle(sdk, cfg.handle, pool);
        const expected = cfg.handle === "stock" ? v.stock : cfg.handle === "leverage-token" ? x.xToken : undefined;
        if (expected && !sameAddr(handle.address, expected)) throw new Error("not-found");
        await tx.approveGateway(handle, amount, account);
      }
      const args = action === "dollar" || action === "leverage" || action === "redeemX" ? [pool, amount, outMin]
        : action === "stake" || action === "unstake" ? [pool, amount] : [pool, amount, outMin, out2Min];
      await tx.send({ address: GATEWAY, abi: gatewayAbi, functionName: cfg.fn, args });
    }, () => { setAmountText(""); d.reload(); });
  }
  async function claim() {
    await tx.run(() => tx.send({ address: GATEWAY, abi: gatewayAbi, functionName: "claim", args: [pool] }), d.reload);
  }
  const perDay = (rate: bigint) => fmt((rate * DAY) / WAD, 18, 2);
  const pending = acct ? [acct.pendingReward, acct.pendingStock, acct.pendingExtra] : [];
  const actionLabel = dp === "ask" ? t("action.requestUnstake")
    : needsApproval && amount !== null ? t("action.approve", undefined, { amount: fmt(amount), symbol: inSymbol }) : t(cfg.key, undefined, { symbol: x.xSymbol });

  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <Card><CardContent className="space-y-3 pt-5">
      <div className="flex flex-wrap items-center gap-2">
        <h1 className="break-all text-xl font-semibold">{sym}</h1>
        <span className="text-xs text-white/60">{x.xSymbol} · sUSD</span>
        <StatusBadge>{bandLabel(v)}</StatusBadge>
        <StateChip row={row} t={t} />
      </div>
      <PoolAddress pool={row.pool} t={t} />
      {row.info.state !== MState.None ? <Line label={t("close.creator")}>
        <span className="inline-flex flex-wrap items-center justify-end gap-1">{short(row.info.creator)}<CopyButton value={row.info.creator} />
          <Button size="sm" variant="ghost" onClick={() => push(`/creator/${row.info.creator}`)}>{t("creator.view")}</Button></span>
      </Line> : null}
      {canBrand ? <Button size="sm" variant="outline" onClick={() => push(`/market/${pool}/branding`)}>{t(brand ? "brand.edit" : "brand.add")}</Button> : null}
      {settled ? <p className="text-sm text-white/70">{t("state.settledNote")}</p> : <>
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          <Stat label={t("stat.leverageNow")} value={fmtLev(v.leverage)} sub={t("stat.cap", undefined, { cap: fmtLev(v.effBand.sell) })} />
          <Stat label={t("stat.price")} value={fmtUsd(v.price)} sub={priceAgeText(v.priceAge, t)} />
          <Stat label={t("stat.pays")} value={fmtPct(v.fundingRate)} sub={t("stat.paysSub")} />
          <Stat label={t("stat.nav", undefined, { symbol: x.xSymbol })} value={fmtUsd(v.nav)} />
          <Stat label={t("stat.roomDollar")} value={`${fmt(v.dollarMintRoom, 18, 2)} ${sym}`} />
          <Stat label={t("stat.roomLeverage")} value={`${fmt(v.leverageMintRoom, 18, 2)} ${sym}`} />
          <Stat label={t("stat.staked")} value={`${fmt(v.totalStaked, 18, 2)} sUSD`} />
        </div>
        {row.state === MState.Closing ? <Alert tone="warning"><ClosingSummary info={row.info} t={t} locale={locale} /></Alert> : null}
        {row.state === MState.Live && v.mintsPaused ? <Alert tone="warning">{t("note.paused")}</Alert> : null}
        {row.state === MState.Live && !row.open && !v.mintsPaused
          ? <Alert tone="warning">{t("note.closed", undefined, { reason: t(DEPOSIT_KEYS[row.reason] ?? "gate.depositClosed"), age: priceAgeText(v.priceAge, t) })}</Alert> : null}
        <Line label={t("create.effective")}>{fmtLev(v.effBand.buy)} / {fmtLev(v.effBand.target)} / {fmtLev(v.effBand.sell)}</Line>
        {v.strength > 0 ? <>
          <Line label={t("range.strength")}>{v.strength}%</Line>
          <Line label={t("range.buyAim")}>{fmtLev(v.buyTarget)}</Line>
          <Line label={t("range.sellAim")}>{fmtLev(v.sellTarget)}</Line>
        </> : null}
        <Line label={t("create.fees")}>{fmtBpsPct(x.mint[0] + x.mint[1])} / {fmtBpsPct(x.redeem[0] + x.redeem[1])}</Line>
        {x.rebates.some((n) => n > 0n) ? <Line label={t("member.rebate")}>{x.rebates.map((n) => fmt(n,4,4) + "%").join(" / ")}</Line> : null}
        <Line label={t("fee.staker")}>{fmtBpsPct(x.mint[0])} / {fmtBpsPct(x.redeem[0])}</Line>
        <Line label={t("fee.platform")}>{fmtBpsPct(platform)} / {fmtBpsPct(x.redeem[1] - x.creatorRate[1])}</Line>
        {x.creatorRate[0] ? <>
          <Line label={t("create.commission")}>{fmtBpsPct(x.creatorRate[1])}</Line>
          {nStatus !== Notice.None ? <div className="space-y-2" data-fee-notice={nStatus}>
            <Line label={t("create.pending")}>{fmtBpsPct(nFee)} / {fmtBpsPct(nStaker)} · {fmtDate(nAt, locale)}</Line>
            {nEnds !== undefined && (nStatus === Notice.Pending || nStatus === Notice.Ready)
              ? <Line label={t("fee.noticeEnds")}>{fmtDate(nEnds, locale)}</Line> : null}
            {!ns ? <p className="text-xs text-white/55">{t("fee.noticeUnknown")}</p> : null}
            {nStatus === Notice.Ready ? <Button size="sm" disabled={tx.busy || !canSign(sdk)}
              onClick={() => { void tx.run(() => tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "applyFee", args: [pool] }), d.reload); }}>{t("create.apply")}</Button> : null}
            {nStatus === Notice.Expired ? <Alert tone="warning">{t("fee.noticeExpired", undefined, { date: fmtDate(nEnds ?? nAt, locale) })}</Alert> : null}
            {nStatus === Notice.Invalid ? <Alert tone="warning">{t("fee.noticeInvalid")}</Alert> : null}
            {owner && (nStatus === Notice.Expired || nStatus === Notice.Invalid) ? <p className="text-xs text-white/60">{t("fee.refileHint")}</p> : null}
            {owner && nStatus === Notice.Expired ? <Button size="sm" variant="secondary" disabled={tx.busy || !canSign(sdk)}
              onClick={() => { void tx.run(() => tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "changeFees", args: [pool, nFee, nStaker] }), d.reload); }}>
              {t("fee.refile")}</Button> : null}
          </div> : null}
          {row.state === MState.Live && me && sameAddr(me, row.info.creator) ? <>
            <RatePicker label={t("create.edit")} options={FEE_OPTIONS} value={proposed ?? x.creatorRate[1]} onPick={setProposed} format={fmtBpsPct} />
            <RatePicker label={t("fee.staker")} options={STAKE_OPTIONS} value={incentive} onPick={setNextStake} format={fmtBpsPct} />
            <TotalFee t={t} total={combined} incentive={incentive} onPick={setNextStake} />
            {invalid ? <Alert tone="warning">{t("fee.bounds")}</Alert> : null}
            <p className="text-xs text-white/60">{t("create.notice")}</p>
            <Button size="sm" disabled={!canSign(sdk) || tx.busy || invalid || (commission === x.creatorRate[1] && incentive === x.mint[0] && x.notice[1] === 0n)}
              onClick={() => { void tx.run(() => tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "changeFees", args: [pool, commission, incentive] }), () => { setProposed(null); setNextStake(null); d.reload(); }); }}>
              {t("create.save")}
            </Button>
          </> : null}
        </> : null}
        <p className="text-xs leading-5 text-white/55">{t("note.floats")}</p>
        <p className="text-xs leading-5 text-white/55">{t("note.discount")}</p>
      </>}
      {blocked ? <Alert tone="warning">{t("note.blocked")}</Alert> : null}
      {acct ? <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
        <Stat label={t("me.tokens", undefined, { symbol: x.xSymbol })} value={fmt(acct.leverageBalance)} sub={settled ? undefined : fmtUsd(acct.leverageValueUsd)} />
        <Stat label={t("me.staked")} value={fmt(acct.stake)} />
        <Stat label={t("me.walletSusd")} value={fmt(acct.dollarBalance)} />
        {settled ? null : <Stat label={t("me.stock", undefined, { symbol: sym })} value={fmt(x.stockBal)} />}
      </div> : null}
    </CardContent></Card>

    {brand ? <BrandClaims b={brand} t={t} locale={locale}
      actions={row.state === MState.Live ? <TradeStake t={t} onTrade={() => pick(null)} onStake={() => pick("stake")} /> : undefined} /> : null}

    <WalletGate sdk={sdk} t={t} />

    {active || owner || x.unused > 0n ? <Card><CardHeader><CardTitle>{t("campaign.title")}</CardTitle></CardHeader>
      <CardContent className="space-y-3">
        {active && rule ? <>
          <Line label={t("campaign.budget")}>{fmt(x.campaign[1])} {x.coinSymbol}</Line>
          <Line label={t("campaign.daily")}>{fmt(x.campaign[1] * 86400n / (x.campaign[3] - x.campaign[2]))} {x.coinSymbol}</Line>
          <Line label={t("campaign.left")}>{fmt(rule.left)} {x.coinSymbol}</Line>
          <Line label={t("campaign.end")}>{fmtDate(x.campaign[3], locale)}</Line>
        </> : null}
        {owner ? <div className="space-y-3" data-campaign-form={active ? "replace" : "start"}>
          {active && rule ? <p className="text-xs text-white/60">{t("campaign.replaceRule", undefined, {
            date: fmtDate(x.campaign[3], locale), days: rule.minDays.toString(), rate: fmt((rule.left * DAY) / rule.rest), symbol: x.coinSymbol })}</p> : null}
          <Field label={t("campaign.budget")} hint={t("field.balance", undefined, { amount: fmt(x.coinBal), symbol: x.coinSymbol })}>
            <Input inputMode="decimal" placeholder="300000" value={budgetText} onChange={(e) => setBudgetText(e.target.value)} />
          </Field>
          <Field label={t("campaign.days")}><Input inputMode="numeric" placeholder="30" value={days} onChange={(e) => setDays(e.target.value)} /></Field>
          {duration > 0n && budget >= WAD ? <Line label={t("campaign.daily")}>{fmt(budget * 86400n / duration)} {x.coinSymbol}</Line> : null}
          {rule && verdict === "end" ? <Alert tone="warning">{t("campaign.tooShort", undefined, {
            date: fmtDate(x.campaign[3], locale), days: rule.minDays.toString() })}</Alert> : null}
          {rule && verdict === "rate" ? <Alert tone="warning">{t("campaign.tooLow", undefined, {
            amount: fmt(rule.minBudget(duration)), symbol: x.coinSymbol, days: (duration / DAY).toString() })}</Alert> : null}
          <p className="text-xs text-white/60">{t("campaign.about")}</p>
          <Button disabled={!canSign(sdk) || tx.busy || !duration || budget < WAD || budget > (x.coinBal ?? 0n) || verdict !== "ok"}
            onClick={() => { void fundCampaign(); }}>{t(active ? "campaign.replace" : "campaign.start")}</Button>
        </div> : null}
        {x.unused > 0n ? <div className="space-y-2" data-campaign-refund>
          <p className="text-xs text-white/60">{t("campaign.refundAbout")}</p>
          <Button disabled={tx.busy || !canSign(sdk)} onClick={() => { void tx.run(async () => {
            const contract = await sdk.resolveContract("stability-pool", [pool]);
            await tx.send({ contract, abi: stabilityPoolAbi, functionName: "claimUnusedCampaign", args: [] });
          }, d.reload); }}>{t("campaign.refund", undefined, { amount: fmt(x.unused) + " " + x.coinSymbol })}</Button>
        </div> : null}
      </CardContent>
    </Card> : null}

    {settled ? <SettlementPanel sdk={sdk} api={api} t={t} locale={locale} pool={pool} row={row} onDone={d.reload} /> : null}
    {row.state === MState.Closing ? <ClosePanel sdk={sdk} api={api} t={t} locale={locale} pool={pool} x={x} me={me} reload={d.reload} /> : null}

    <div className="flex flex-wrap gap-2" role="tablist">
      {tabs.map((k) => <Button key={k} size="sm" role="tab" aria-selected={tab === k} variant={tab === k ? "default" : "outline"}
        onClick={() => { setTabPick(k); setActionPick(null); setAmountText(""); tx.reset(); }}>{t(TAB_KEYS[k])}</Button>)}
    </div>

    {tab !== "rewards" ? <Card><CardContent className="space-y-3 pt-5">
      <div className="flex flex-wrap gap-2">
        {actions.map((a) => <Button key={a} size="sm" variant={a === action ? "secondary" : "ghost"} aria-pressed={a === action}
          onClick={() => { setActionPick(a); setAmountText(""); }}>{t(ACTIONS[a].key, undefined, { symbol: x.xSymbol })}</Button>)}
      </div>
      <p className="text-xs text-white/55">{t(cfg.about, undefined, { symbol: x.xSymbol })}</p>
      <Field label={t("field.amount", undefined, { symbol: inSymbol })} hint={t("field.balance", undefined, { amount: fmt(balance), symbol: inSymbol })}>
        <div className="flex gap-2">
          <Input inputMode="decimal" value={amountText} onChange={(e) => setAmountText(e.target.value)} placeholder="0.0" />
          <Button size="sm" variant="outline" className="h-11" disabled={balance === undefined}
            onClick={() => { if (balance !== undefined) setAmountText(formatUnits(balance, 18)); }}>{t("action.max")}</Button>
        </div>
      </Field>
      <div className="rounded-md border border-white/10 p-3">
        <Line label={t("confirm.token")}>{inSymbol}</Line>
        <Line label={t("confirm.amount")}>{fmt(amount ?? undefined)}</Line>
        <Line label={t("confirm.receive")}>{q ? `${fmt(q.out)} ${outSymbol}${q.out2 ? ` + ${fmt(q.out2)} ${t("unit.reserve")}` : ""}` : "-"}</Line>
        {needsQuote ? <Line label={t("confirm.minOut")}>{q ? `${fmt(minus(q.out, SLIPPAGE_BPS))} ${outSymbol}` : "-"}</Line> : null}
        {needsQuote ? <Line label={t("confirm.fee")}>{q?.fee !== undefined ? `${fmt(q.fee)} ${feeSymbol} · ${feeRate}` : q ? t("fee.none") : "-"}</Line> : null}
        {isDeposit ? <Line label={t("confirm.levAfter")}>{levAfter !== undefined ? `≈ ${fmtLev(levAfter)}` : "-"}</Line> : null}
        {action === "pair" && q?.sNeeded !== undefined ? <Line label={t("confirm.susdUsed")}>{fmt(q.sNeeded)} sUSD</Line> : null}
        {cfg.handle ? <>
          <Line label={t("confirm.spender")}><span className="inline-flex items-center gap-1">{short(GATEWAY)}<CopyButton value={GATEWAY} /></span></Line>
          <Line label={t("confirm.allowance")}>{fmt(allowance.data)}</Line>
        </> : null}
      </div>
      {action === "sell" || action === "sellWallet" ? <p className="text-xs text-white/55">{t("fee.sell")}</p>
        : action !== "stake" && action !== "unstake" ? <p className="text-xs text-white/55">{t("fee.taken")}</p> : null}
      {dp !== "none" ? <Alert tone="info">{dp === "wait" || dp === "ready"
        ? t("delay.waiting", undefined, { date: fmtDate(x.delay.readyAt, locale) }) : t("delay.about", undefined, { delay: fmtDuration(x.delay.delay, t) })}</Alert> : null}
      {gate ? <Alert tone="warning">{gate}</Alert> : null}
      <Button className="w-full" loading={tx.busy}
        disabled={tx.busy || !canSign(sdk) || blocked || amount === null || amount === 0n || !q || Boolean(gate) || dp === "wait"} onClick={() => { void act(); }}>
        {actionLabel}
      </Button>
    </CardContent></Card> : <Card><CardContent className="space-y-2 pt-5">
      <p className="text-xs text-white/55">{t("rewards.pending")}</p>
      <Line label={t("rewards.susd")}>{acct ? `${fmt(pending[0])} sUSD` : "-"}</Line>
      <Line label={t("rewards.stock")}>{acct ? `${fmt(pending[1])} ${sym}` : "-"}</Line>
      <Line label={t("rewards.coin")}>{acct ? `${fmt(pending[2])} ${x.extraSymbol ?? t("coin.name")}` : "-"}</Line>
      {settled ? null : <>
        <p className="pt-2 text-xs text-white/55">{t("rewards.perDay")}</p>
        <Line label={t("rewards.susd")}>{perDay(v.dollarRewardRate)} sUSD</Line>
        <Line label={t("rewards.stock")}>{perDay(v.stockRewardRate)} {sym}</Line>
        <Line label={t("rewards.coin")}>{perDay(v.extraRewardRate)} {x.extraSymbol ?? t("coin.name")}</Line>
      </>}
      <Button className="w-full" loading={tx.busy} disabled={tx.busy || !canSign(sdk) || blocked || !acct || pending.every((p) => p === 0n)}
        onClick={() => { void claim(); }}>{t("action.claim")}</Button>
    </CardContent></Card>}

    {row.state === MState.Live ? <ClosePanel sdk={sdk} api={api} t={t} locale={locale} pool={pool} x={x} me={me} reload={d.reload} /> : null}

    <Card><CardHeader><CardTitle>{t("addr.title")}</CardTitle></CardHeader><CardContent>
      <AddressLine label={t("addr.pool")} value={pool} />
      <AddressLine label={t("addr.stock")} value={v.stock} />
      <AddressLine label={t("addr.leverageToken")} value={x.xToken} />
      <AddressLine label={t("addr.gateway")} value={GATEWAY} />
      <AddressLine label={t("addr.factory")} value={MARKET_FACTORY} />
    </CardContent></Card>

    <TxNote tx={tx.tx} t={t} />
    <RiskUpgrade t={t} />

    {riskOpen ? <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/70 p-4" role="dialog" aria-modal="true">
      <div className="w-full max-w-sm space-y-3 rounded-md border border-white/15 bg-[#0d0f10] p-5">
        <h2 className="text-lg font-semibold">{t("risk.title")}</h2>
        <p className="text-sm text-white/70">{t("risk.body")}</p>
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={riskTick} onChange={(e) => setRiskTick(e.target.checked)} />{t("risk.ack")}</label>
        <div className="flex gap-2">
          <Button variant="outline" className="flex-1" onClick={() => setRiskOpen(false)}>{t("risk.cancel")}</Button>
          <Button className="flex-1" disabled={!riskTick} onClick={() => { setRiskAck(true); setRiskOpen(false); }}>{t("risk.continue")}</Button>
        </div>
      </div>
    </div> : null}
  </div>;
}

// ---------------------------------------------------------------------------------------------
// Closing a market: only the actions the contract would accept now (MarketFactory.closeStatus and marketInfo)
// ---------------------------------------------------------------------------------------------
function ClosePanel({ sdk, api, t, locale, pool, x, me, reload }: {
  sdk: Sdk; api: Api; t: T; locale: string; pool: Address; x: MarketDetail; me?: Address; reload: () => void;
}) {
  const tx = useTx(sdk, t);
  const { row, cs, set } = x;
  const info = row.info;
  if (info.state === MState.None) return null;
  const sign = canSign(sdk);
  const live = row.state === MState.Live;
  const closing = row.state === MState.Closing;
  const isCreator = Boolean(me && sameAddr(info.creator, me));
  const canFlag = live && ((cs.inactiveNow && info.inactiveSince === 0n) || (cs.underbackedNow && info.underbackedSince === 0n));
  const canUnflag = live && ((info.inactiveSince > 0n && !cs.inactiveNow) || (info.underbackedSince > 0n && !cs.underbackedNow));
  const canRequest = live && cs.canRequestClose && isCreator;
  // A takeover locks MarketFactory.takeOverStake(pool): the stake grows with the other open markets of the stock.
  const bond = x.takeOverStake;
  const shortCoin = x.coinBal !== undefined && bond !== undefined && x.coinBal < bond;
  const anything = canRequest || canFlag || canUnflag || cs.inactiveReady || cs.brokenReady || cs.canTakeOver || cs.canSettle;
  const sym = x.coinSymbol;

  const call = (fn: string) => tx.run(() => tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: fn, args: [pool] }), reload);
  async function takeOver() {
    const account = sdk.wallet.address;
    if (!account) return;
    await tx.run(async () => {
      // Read again right before the approval: another market of the stock may have opened or settled since the page loaded.
      const stake = await api.factory<bigint>("takeOverStake", [pool]);
      if (stake !== bond) {
        reload();
        throw new UserMessage(t("close.stakeChanged", undefined, { amount: fmt(stake, 18, 2), symbol: sym }));
      }
      const bal = await sdk.readErc20Balance(x.coin);
      if (bal < stake) throw new Error("balance");
      const h = await sdk.resolveContract("market-coin", []);
      if (!sameAddr(h.address, x.coin)) throw new Error("not-found");
      await tx.approveTo(h, MARKET_FACTORY, stake, account);
      await tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "takeOver", args: [pool] });
    }, reload);
  }

  return <Card><CardHeader><CardTitle>{t("close.title")}</CardTitle></CardHeader><CardContent className="space-y-3">
    <AddressLine label={t("close.creator")} value={info.creator} />
    <Line label={t("close.locked")}>{fmt(info.stake, 18, 2)} {sym}</Line>

    {closing ? <>
      <div className="space-y-1">
        <ClosingSummary info={info} t={t} locale={locale} />
        {info.settleAfter * 1000n > BigInt(Date.now()) ? <div className="text-sm text-white/70">
          <Countdown targetTimeMs={Number(info.settleAfter) * 1000} /></div> : null}
      </div>
    </> : null}

    {cs.inactiveNow ? <div className="space-y-1 text-sm text-white/70">
      <p>{t("close.inactiveNow", undefined, { value: fmtUsd(cs.valueUsd), limit: fmtUsd(set.inactiveValueUsd) })}</p>
      {live ? <p>{info.inactiveSince > 0n
        ? t("close.flaggedAt", undefined, { date: fmtDate(info.inactiveSince, locale), ready: fmtDate(info.inactiveSince + set.inactivePeriod, locale) })
        : t("close.notFlagged", undefined, { period: fmtDuration(set.inactivePeriod, t) })}</p> : null}
    </div> : null}
    {cs.underbackedNow ? <div className="space-y-1 text-sm text-white/70">
      <p>{t("close.underbackedNow", undefined, { value: fmtUsd(cs.valueUsd), supply: fmtUsd(cs.dollarSupply) })}</p>
      {live ? <p>{info.underbackedSince > 0n
        ? t("close.flaggedAt", undefined, { date: fmtDate(info.underbackedSince, locale), ready: fmtDate(info.underbackedSince + set.underbackedPeriod, locale) })
        : t("close.notFlagged", undefined, { period: fmtDuration(set.underbackedPeriod, t) })}</p> : null}
    </div> : null}
    {cs.delisted ? <p className="text-sm text-white/70">{t("close.delisted")}</p> : null}
    {cs.stale ? <p className="text-sm text-white/70">{t("close.stale", undefined, { age: fmtDuration(cs.priceAge, t) })}</p> : null}

    {canRequest ? <div className="space-y-2">
      <p className="text-xs text-white/55">{t("close.requestAbout", undefined, { notice: fmtDuration(set.closeNotice, t), symbol: sym })}</p>
      <Button className="w-full" variant="secondary" loading={tx.busy} disabled={tx.busy || !sign} onClick={() => { void call("requestClose"); }}>{t("close.request")}</Button>
    </div> : null}

    {canFlag || canUnflag || cs.inactiveReady || cs.brokenReady ? <div className="space-y-2">
      <p className="text-xs text-white/55">{t("close.anyone")}</p>
      <div className="flex flex-wrap gap-2">
        {canFlag ? <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void call("flag"); }}>{t("close.flag")}</Button> : null}
        {canUnflag ? <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void call("unflag"); }}>{t("close.unflag")}</Button> : null}
        {cs.inactiveReady ? <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void call("closeInactive"); }}>{t("close.inactive")}</Button> : null}
        {cs.brokenReady ? <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void call("closeBroken"); }}>{t("close.broken")}</Button> : null}
      </div>
    </div> : null}

    {cs.canTakeOver ? <div className="space-y-2">
      <p className="text-xs text-white/55">{bond !== undefined ? t("close.takeOverAbout", undefined, { stake: fmt(bond, 18, 2), symbol: sym })
        : t("close.takeOverAboutUnknown", undefined, { symbol: sym })}</p>
      <Line label={t("close.takeOverLock")}>{bond !== undefined ? `${fmt(bond, 18, 2)} ${sym}` : t("stats.na")}</Line>
      <Line label={t("close.coinBalance", undefined, { symbol: sym })}>{fmt(x.coinBal, 18, 2)}</Line>
      {shortCoin ? <Alert tone="warning">{t("err.balance")}</Alert> : null}
      <Button className="w-full" variant="secondary" loading={tx.busy} disabled={tx.busy || !sign || shortCoin || bond === undefined}
        onClick={() => { void takeOver(); }}>{t("close.takeOver")}</Button>
    </div> : null}

    {closing ? <div className="space-y-2">
      <p className="text-xs text-white/55">{t("close.settleAbout")}</p>
      {cs.canSettle ? <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign} onClick={() => { void call("settle"); }}>{t("close.settle")}</Button>
        : <p className="text-sm text-white/70">{t("state.settleAt", undefined, { date: fmtDate(cs.settleAfter, locale) })}</p>}
    </div> : null}

    {!anything && live ? <p className="text-sm text-white/55">{t("close.none")}</p> : null}
    <TxNote tx={tx.tx} t={t} />
  </CardContent></Card>;
}

// ---------------------------------------------------------------------------------------------
// Settlement: what each token is worth in stock, unstake sUSD, then claim (SettlementVault)
// ---------------------------------------------------------------------------------------------
interface SettledData {
  s: Settlement; acct?: AccountView; stockSymbol: string; xSymbol: string; reserveSymbol?: string; reserveDecimals: number; delay: Delay;
  /** quoteClaim for the sUSD and xSTOCK in the wallet (what a claim pays now) and with the staked sUSD included. */
  now?: readonly [bigint, bigint]; all?: readonly [bigint, bigint];
}

async function loadSettled(api: Api, sdk: Sdk, pool: Address, me?: Address): Promise<SettledData> {
  const s = await api.settlement<Settlement>("settlementOf", [pool]);
  const xh = await sdk.resolveContract("leverage-token", [pool]);
  const reserve = isZero(s.reserveAsset) ? undefined : await sdk.readErc20Metadata(s.reserveAsset).catch(() => undefined);
  const [stockSymbol, xSymbol, acct, delay] = await Promise.all([
    api.symbolOf(s.stock), api.symbolOf(xh.address),
    me ? api.lens<AccountView>("accountView", [pool, me]) : Promise.resolve(undefined),
    loadDelay(api, sdk, pool, me),
  ]);
  const quote = (sAmount: bigint, xAmount: bigint) => sAmount + xAmount === 0n ? Promise.resolve(undefined)
    : api.settlement<readonly [bigint, bigint]>("quoteClaim", [pool, sAmount, xAmount]).catch(() => undefined);
  const [now, all] = acct
    ? await Promise.all([quote(acct.dollarBalance, acct.leverageBalance), quote(acct.dollarBalance + acct.stake, acct.leverageBalance)])
    : [undefined, undefined];
  return { s, acct, stockSymbol, xSymbol, reserveSymbol: reserve?.symbol ?? undefined, reserveDecimals: reserve?.decimals ?? 18, delay, now, all };
}

function SettlementPanel({ sdk, api, t, locale, pool, row, onDone }: {
  sdk: Sdk; api: Api; t: T; locale: string; pool: Address; row: MarketRow; onDone?: () => void;
}) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadSettled(api, sdk, pool, me), [pool, me], REFRESH_MS);
  if (d.error && !d.data) return <LoadError error={d.error} onRetry={d.reload} t={t} />;
  if (!d.data) return <Skeleton />;
  const { s, acct, delay } = d.data;
  if (!s.settled) return null;
  const sign = canSign(sdk);
  const reserveSym = d.data.reserveSymbol ?? t("unit.reserve");
  const stockSym = d.data.stockSymbol;
  const reserveText = (amount: bigint) => `${fmt(amount, d.data?.reserveDecimals ?? 18, 6)} ${reserveSym}`;
  const payout = (stock: bigint, reserve: bigint) => `${fmt(stock, 18, 6)} ${stockSym}${s.reserve > 0n || reserve > 0n ? ` + ${reserveText(reserve)}` : ""}`;
  // Value of one token: the fixed split of its side, divided by that side's supply.
  const each = (stock: bigint, reserve: bigint, supply: bigint) => supply === 0n ? "-" : payout((stock * WAD) / supply, (reserve * WAD) / supply);
  const sWallet = acct?.dollarBalance ?? 0n;
  const xWallet = acct?.leverageBalance ?? 0n;
  const staked = acct?.stake ?? 0n;
  const dpUnstake = delayPhase(delay, staked);
  const done = () => { d.reload(); onDone?.(); };

  async function unstake() {
    if (dpUnstake === "ask") {
      await tx.run(() => tx.send({ address: GATEWAY, abi: gatewayAbi, functionName: "requestUnstake", args: [pool, staked] }), done);
      return;
    }
    await tx.run(() => tx.send({ address: GATEWAY, abi: gatewayAbi, functionName: "unstake", args: [pool, staked] }), done);
  }
  async function claim() {
    const account = sdk.wallet.address;
    if (!account || !me) return;
    await tx.run(async () => {
      // Claim exactly what the wallet holds now; the vault pulls those tokens and pays the fixed share.
      const fresh = await api.lens<AccountView>("accountView", [pool, me]);
      const sIn = fresh.dollarBalance, xIn = fresh.leverageBalance;
      if (sIn + xIn === 0n) throw new Error("balance");
      if (sIn > 0n) {
        const h = await tokenHandle(sdk, "dollar-token", pool);
        if (!sameAddr(h.address, s.dollarToken)) throw new Error("not-found");
        await tx.approveTo(h, SETTLEMENT_VAULT, sIn, account);
      }
      if (xIn > 0n) {
        const h = await tokenHandle(sdk, "leverage-token", pool);
        if (!sameAddr(h.address, s.leverageToken)) throw new Error("not-found");
        await tx.approveTo(h, SETTLEMENT_VAULT, xIn, account);
      }
      await tx.send({ address: SETTLEMENT_VAULT, abi: settlementVaultAbi, functionName: "claim", args: [pool, sIn, xIn] });
    }, done);
  }

  return <Card><CardHeader><CardTitle>{t("settle.title", undefined, { symbol: row.symbol })}</CardTitle></CardHeader><CardContent className="space-y-3">
    <p className="text-sm text-white/70">{t("settle.about", undefined, { price: fmtUsd(s.price) })}</p>
    <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
      <Stat label={t("settle.eachSusd")} value={each(s.dollarStock, s.dollarReserve, s.dollarSupply)} />
      <Stat label={t("settle.eachX", undefined, { symbol: d.data.xSymbol })} value={each(s.leverageStock, s.leverageReserve, s.leverageSupply)} />
    </div>
    {s.leverageStock === 0n && s.leverageReserve === 0n && s.leverageSupply > 0n ? <p className="text-xs text-white/55">{t("settle.underbacked")}</p> : null}
    {acct ? <div className="rounded-md border border-white/10 p-3">
      <Line label={t("me.walletSusd")}>{fmt(sWallet)}</Line>
      <Line label={t("me.staked")}>{fmt(staked)}</Line>
      <Line label={t("me.tokens", undefined, { symbol: d.data.xSymbol })}>{fmt(xWallet)}</Line>
      <Line label={t("settle.claimNow")}>{d.data.now ? payout(d.data.now[0], d.data.now[1]) : "-"}</Line>
      {staked > 0n ? <Line label={t("settle.claimAll")}>{d.data.all ? payout(d.data.all[0], d.data.all[1]) : "-"}</Line> : null}
      <Line label={t("confirm.spender")}><span className="inline-flex items-center gap-1">{short(SETTLEMENT_VAULT)}<CopyButton value={SETTLEMENT_VAULT} /></span></Line>
    </div> : null}
    {staked > 0n ? <div className="space-y-2">
      <Alert tone="info">{t("settle.unstakeFirst", undefined, { amount: fmt(staked) })}</Alert>
      {dpUnstake === "wait" || dpUnstake === "ready" ? <p className="text-xs text-white/55">{t("delay.waiting", undefined, { date: fmtDate(delay.readyAt, locale) })}</p> : null}
      <Button className="w-full" variant="secondary" loading={tx.busy} disabled={tx.busy || !sign || dpUnstake === "wait" || Boolean(acct?.operatorBlocked)}
        onClick={() => { void unstake(); }}>{dpUnstake === "ask" ? t("action.requestUnstake") : t("settle.unstake")}</Button>
    </div> : null}
    <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || sWallet + xWallet === 0n} onClick={() => { void claim(); }}>{t("settle.claim")}</Button>
    {sign && acct && sWallet + xWallet === 0n && staked === 0n ? <p className="text-sm text-white/55">{t("settle.nothing")}</p> : null}
    <p className="text-xs text-white/55">{t("settle.noDeadline")}</p>
    <TxNote tx={tx.tx} t={t} />
  </CardContent></Card>;
}

// ---------------------------------------------------------------------------------------------
// `/coin`: the MORE coin sale, claim, refund, launch, and the reward reserve
// ---------------------------------------------------------------------------------------------
function CoinPage({ sdk, api, t, locale, push }: { sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadCoin(api, sdk, me), [me], REFRESH_MS);
  const [lotsText, setLotsText] = useState("1");
  const markets = useLoad(async () => {
    const r = d.data?.reward;
    if (!r) return [];
    return Promise.all(r.markets.map(async (p) => ({ pool: p, symbol: await api.lens<MarketView>("marketView", [p]).then((v) => api.symbolOf(v.stock), () => short(p)) })));
  }, [d.data?.reward?.markets.join(",")]); // eslint-disable-line react-hooks/exhaustive-deps
  const lots = parseWhole(lotsText);

  if (d.error && !d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><Skeleton /></div>;
  const x = d.data, s = x.sale, mine = x.mine;
  const sym = x.symbol ?? t("coin.name");
  if (!s) return <div className="space-y-4"><BackLink t={t} push={push} /><p className="text-sm text-white/65">{t("coin.notStarted")}</p></div>;

  const left = s.lotCount - s.lotsSold;
  const room = s.maxLotsPerWallet > 0n ? (s.maxLotsPerWallet > (mine?.lots ?? 0n) ? s.maxLotsPerWallet - (mine?.lots ?? 0n) : 0n) : left;
  const maxLots = room < left ? room : left;
  const cost = lots === null ? undefined : lots * s.lotPrice;
  const now = nowSec();
  const ended = now >= s.deadline;
  const failable = s.state === Sale.Open && (ended && s.lotsSold < s.lotCount || s.lotsSold >= s.lotCount && now > s.launchDeadline);
  const lotsErr = lots === null || lots === 0n ? "" : lots > maxLots ? t("coin.tooMany", undefined, { max: maxLots.toString() })
    : x.bnb !== undefined && cost !== undefined && cost > x.bnb ? t("err.balance") : "";

  async function launcherCall(fn: string, args: unknown[] = [], value?: bigint) {
    await tx.run(async () => {
      const h = await sdk.resolveContract("coin-launcher", []);
      await tx.send({ contract: h, abi: coinLauncherAbi, functionName: fn, args, value });
    }, d.reload);
  }
  async function vaultCall(fn: string) {
    if (!x.coin) return;
    const coin = x.coin;
    await tx.run(async () => {
      const h = await sdk.resolveContract("coin-vault", [coin]);
      await tx.send({ contract: h, abi: coinVaultAbi, functionName: fn, args: [] });
    }, d.reload);
  }
  const sign = canSign(sdk);

  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <Card><CardContent className="space-y-3 pt-5">
      <div className="flex flex-wrap items-center gap-2">
        <h1 className="text-xl font-semibold">{t("coin.title", undefined, { symbol: sym })}</h1>
        <SaleChip state={s.state} t={t} />
      </div>
      <p className="text-sm text-white/65">{t("coin.about")}</p>
      <div className="space-y-2">
        <Bar value={s.lotsSold} total={s.lotCount} />
        <div className="text-sm text-white/70">{t("coin.progress", undefined, { sold: s.lotsSold.toString(), total: s.lotCount.toString() })}</div>
      </div>
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
        <Stat label={t("coin.lotPriceLabel")} value={`${fmt(s.lotPrice)} BNB`} />
        <Stat label={t("coin.perLot")} value={`${fmt(s.tokensPerLot, 18, 2)} ${sym}`} />
        <Stat label={t("coin.raise")} value={`${fmt(s.raise)} BNB`} />
        <Stat label={t("coin.timeLeft")} value={s.state === Sale.Open ? (ended ? t("coin.ended") : <Countdown targetTimeMs={Number(s.deadline) * 1000} />) : "-"}
          sub={fmtDate(s.deadline, locale)} />
      </div>
      {mine ? <Line label={t("coin.myLots")}>{mine.lots.toString()}</Line> : null}
    </CardContent></Card>

    <WalletGate sdk={sdk} t={t} />

    {s.state === Sale.Open ? <Card><CardContent className="space-y-3 pt-5">
      {!ended && left > 0n ? <>
        <Field label={t("coin.buyLots")} hint={t("coin.buyHint", undefined, { max: maxLots.toString(), bnb: fmt(x.bnb) })}>
          <Input inputMode="numeric" value={lotsText} onChange={(e) => setLotsText(e.target.value)} placeholder="1" />
        </Field>
        <Line label={t("coin.cost")}>{cost !== undefined ? `${fmt(cost)} BNB` : "-"}</Line>
        <Line label={t("coin.youGet")}>{lots !== null ? `${fmt(lots * s.tokensPerLot, 18, 2)} ${sym}` : "-"}</Line>
        <p className="text-xs text-white/55">{t("coin.buyNote")}</p>
        {lotsErr ? <Alert tone="warning">{lotsErr}</Alert> : null}
        <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || lots === null || lots === 0n || lots > maxLots || Boolean(lotsErr)}
          onClick={() => { if (lots !== null && cost !== undefined) void launcherCall("buyLots", [Number(lots)], cost); }}>
          {t("coin.buy", undefined, { n: lots?.toString() ?? "0" })}
        </Button>
      </> : null}
      {s.lotsSold >= s.lotCount ? <>
        <p className="text-sm text-white/70">{t("coin.soldOut")}</p>
        <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || !s.launchable} onClick={() => { void launcherCall("launch"); }}>{t("coin.launch")}</Button>
        {!s.launchable ? <p className="text-xs text-white/55">{t("coin.notLaunchable")}</p> : null}
      </> : null}
      {failable ? <>
        <p className="text-sm text-white/70">{t("coin.failable")}</p>
        <Button className="w-full" variant="secondary" loading={tx.busy} disabled={tx.busy || !sign} onClick={() => { void launcherCall("fail"); }}>{t("coin.fail")}</Button>
      </> : null}
    </CardContent></Card> : null}

    {(s.state === Sale.Failed || s.state === Sale.Cancelled) ? <Card><CardContent className="space-y-3 pt-5">
      <p className="text-sm text-white/70">{t("coin.refundNote")}</p>
      <Line label={t("coin.refundable")}>{mine ? `${fmt(mine.refundable)} BNB` : "-"}</Line>
      <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || !mine || mine.refundable === 0n} onClick={() => { void launcherCall("refund"); }}>{t("coin.refund")}</Button>
    </CardContent></Card> : null}

    {s.state === Sale.Launched ? <>
      <Card><CardContent className="space-y-3 pt-5">
        <Line label={t("coin.claimable")}>{mine ? `${fmt(mine.claimable)} ${sym}` : "-"}</Line>
        <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || !mine || mine.claimable === 0n} onClick={() => { void launcherCall("claim"); }}>{t("coin.claim")}</Button>
      </CardContent></Card>
      <Card><CardHeader><CardTitle>{t("coin.rewards")}</CardTitle></CardHeader><CardContent className="space-y-2">
        <AddressLine label={t("coin.address")} value={x.coin} />
        {x.vault ? <AddressLine label={t("coin.vault")} value={x.vault} /> : null}
        {x.reward ? <>
          <Line label={t("coin.reserve")}>{fmt(x.reward.reserve, 18, 2)} {sym}</Line>
          <Line label={t("coin.rate")}>{t("coin.perDay", undefined, { amount: fmt(x.reward.rate * DAY, 18, 2), symbol: sym })}</Line>
          <Line label={t("coin.releasable")}>{fmt(x.reward.releasable, 18, 2)} {sym}</Line>
          <div className="pt-2 text-xs text-white/55">{t("coin.markets")}</div>
          {x.reward.markets.length === 0 ? <p className="text-sm text-white/55">{t("coin.noMarkets")}</p> : null}
          {x.reward.markets.map((p, i) => <Line key={p} label={markets.data?.[i]?.symbol ?? short(p)}>{fmtBpsPct(x.reward?.weightsBps[i] ?? 0)}</Line>)}
          <p className="pt-2 text-xs text-white/55">{t("coin.keeper")}</p>
          <div className="flex flex-wrap gap-2">
            <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void vaultCall("drip"); }}>{t("coin.drip")}</Button>
            <Button size="sm" variant="secondary" disabled={tx.busy || !sign} onClick={() => { void vaultCall("cycle"); }}>{t("coin.cycle")}</Button>
          </div>
        </> : <p className="text-sm text-white/55">{t("coin.noVault")}</p>}
      </CardContent></Card>
    </> : null}

    <TxNote tx={tx.tx} t={t} />
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// Strategy backtest on `/create` (docs/BACKTEST.md): replays the chosen range, presets, strength and fees on past token prices
// before a market is opened, and compares the strategies on identical prices, dates and opening capital. Prices come from
// sdk.readBinanceTokenKlines (endpoint declared in manifest.json) for the stock's own token on the app's chain, and the
// source is always labelled. Everything shown is a simulation. History is read only on "Run backtest"; a failed, empty or
// slow read shows a notice in the card and never blocks the rest of /create. The simulator is the BACKTEST-CORE region (pure; flap-ui/scripts/backtest/ tests it in Node).
// ---------------------------------------------------------------------------------------------
// ---- BACKTEST-CORE START (pure: no imports, no React; flap-ui/scripts/backtest/ extracts and tests this region) ----
// Mirrors LeveragePool.sol, LeverageMath.sol, PoolSwapLib.sol, PriceGuardLib.sol and StabilityPool.availableForOffset
// with the same integer rounding. Amounts are 18-decimal bigints: stock units, USD, leverage and rates (WAD).
// docs/BACKTEST.md describes the model and every assumption.
const BT_WAD = 10n ** 18n;
const BT_BPS = 10_000n;
const BT_YEAR = 365n * 86_400n;
/** Leverage when equity is zero or negative (LeverageMath.leverage returns type(uint256).max). */
const BT_INF = (1n << 256n) - 1n;
const BT_LEV_TOL = 10n ** 12n; // LeveragePool.LEV_TOLERANCE
const BT_MIN_TOTAL = 10n ** 18n; // StabilityPool.MIN_TOTAL: never offset below one sUSD
const BT_TARGET_MAX = 2n * BT_WAD;
const BT_TARGET_MIN = 11n * BT_WAD / 10n;
/** A candle-to-candle move above this share (bps) is flagged as a possible split, multiplier change or bad print. */
const BT_MOVE_FLAG_BPS = 2_500n;

const btDown = (a: bigint, b: bigint, c: bigint) => (a * b) / c;
const btUp = (a: bigint, b: bigint, c: bigint) => { const n = a * b; return n === 0n ? 0n : (n - 1n) / c + 1n; };
const btMin = (a: bigint, b: bigint) => (a < b ? a : b);

interface BtBand { buy: bigint; target: bigint; sell: bigint }
interface BtCurve { atBuy: bigint; atTarget: bigint; atSell: bigint }
/** Market and chain settings of one strategy run. */
interface BtParams {
  band: BtBand; strength: bigint; ceiling: bigint; curve: BtCurve; fundingTreasuryBps: bigint;
  spDiscountBps: bigint; maxSlippageBps: bigint; dexCooldown: bigint; maxChunkUsd: bigint;
  /** DEX router set (buys and sells) and reserve asset set (sells). */
  route: boolean; reserveAsset: boolean;
  /** What the DEX fill gives up against the pool price (fee plus price impact), bps. */
  dexCostBps: bigint;
  maxStepBps: bigint; stepWindow: bigint; confirmDelay: bigint;
  /** xSTOCK redeem fee (staker + platform + creator), bps: the exit fee of the opener's xSTOCK. */
  exitFeeBps: bigint;
  /** False: the pool is never rebalanced (funding still applies). */
  rebalance: boolean;
  /** Price points between a decision and its execution (1 = the next price). */
  delay: number;
  /** The feed does not update on Saturdays and Sundays (UTC). */
  closedWeekends: boolean;
}
/** Opening deposit: stock on each side (units) and, in the hypothetical comparison only, cash on the leverage side (USD).
 * `staked` is the sUSD staked from the start; the app always stakes all of it (undefined), tests and the trace may not.
 * `nav` is the market's opening xSTOCK price (MarketFactory.OPENING_NAV = 1 when undefined): it sets the xSTOCK supply. */
interface BtOpening { lev: bigint; dol: bigint; cash: bigint; staked?: bigint; nav?: bigint }
interface BtPoint { t: number; p: bigint }
type BtOutcome = "none" | "done" | "inBand" | "blocked" | "priceCheck" | "dexLow" | "noEquity" | "noStock";
interface BtStep { t: number; p: bigint; rebalance: boolean; outcome: BtOutcome; C: bigint; U: bigint; S: bigint; D: bigint; rate: bigint; lastDex: bigint }
interface BtResult {
  /** "opening": the seed rule rejects the split; "empty": fewer than two price points. */
  invalid?: "opening" | "empty";
  e0: bigint; eEnd: bigint; netBps: bigint; ddBps: bigint; rebalances: number; offsets: number; dexTrades: number; partial: number;
  costUsd: bigint; fundingUsd: bigint; outsideSec: number; totalSec: number; blockedBuys: number; blockedSells: number;
  pauses: number; cancelled: number; startLev: bigint;
  /** Time the xSTOCK side ran out of equity (the run stops there). */
  wipedAt?: number;
  /** Redeeming the opener's xSTOCK at the last price (LeveragePool.redeemLeverage); undefined when the run has no equity left. */
  exit?: BtExitResult;
  steps?: BtStep[];
}
/** The largest share of the opener's xSTOCK that one redeem can take at the end, and the return on that share after every
 * exit cost (the redeem fee and the stakers' discount on the debt the redeem retires). `xIn` 0: no redeem passes. */
interface BtExitResult {
  holding: bigint; xIn: bigint; shareBps: bigint; valueUsd: bigint; retBps: bigint; full: boolean;
  /** Why the whole holding cannot be redeemed at once ("short": the stakers cannot take the debt; "priceCheck": the price
   * guard holds the last price). */
  reason?: BtExitReason;
}
type BtExitReason = "noEquity" | "amount" | "stock" | "short" | "priceCheck";
/** One xSTOCK redeem sized as LeveragePool._sizeRedeem: `out` is the stock paid to the redeemer after the fee. */
interface BtExit {
  ok: boolean; reason?: BtExitReason; g: bigint; lLim: bigint; debt: bigint; avail: bigint; dSp: bigint; spStock: bigint; q: bigint; fee: bigint; out: bigint;
}
interface BtGuard { last: bigint; lastAt: bigint; jump: bigint; seen: bigint }
interface BtState {
  C: bigint; U: bigint; S: bigint; D: bigint; rate: bigint; lastAccrual: bigint; lastDex: bigint; g: BtGuard;
  cost: bigint; funding: bigint; offsets: number; dexTrades: number; partial: number;
}

/** LeverageMath.effectiveBand: shifts the band down when the ceiling is below its sell line. */
function btEffBand(b: BtBand, ceiling: bigint): BtBand {
  if (ceiling >= b.sell) return b;
  const s = b.sell - ceiling;
  return { buy: b.buy - s, target: b.target - s, sell: ceiling };
}
function btLeverage(expo: bigint, equity: bigint, up: boolean) {
  if (equity <= 0n) return BT_INF;
  return up ? btUp(expo, BT_WAD, equity) : btDown(expo, BT_WAD, equity);
}
type BtZone = "in" | "buy" | "sell";
function btZoneOf(lev: bigint, b: BtBand): BtZone { return lev > b.sell ? "sell" : lev < b.buy ? "buy" : "in"; }
/** LeverageMath.destination: the target, or the directional strength target clamped to 1.10x-2.00x. */
function btDestination(b: BtBand, zone: BtZone, strength: bigint) {
  if (strength === 0n || zone === "in") return b.target;
  const distance = ((b.sell - b.buy) * strength) / 100n;
  const aim = zone === "buy" ? b.buy + distance : b.sell - distance;
  return aim > BT_TARGET_MAX ? BT_TARGET_MAX : aim < BT_TARGET_MIN ? BT_TARGET_MIN : aim;
}
/** LeverageMath.fundingRate: piecewise linear through the curve points. */
function btFundingRate(lev: bigint, b: BtBand, c: BtCurve) {
  if (lev === BT_INF) return 0n;
  if (lev <= b.buy) return c.atBuy;
  if (lev <= b.target) return c.atBuy - ((c.atBuy - c.atTarget) * (lev - b.buy)) / (b.target - b.buy);
  const dec = ((c.atTarget - c.atSell) * (lev - b.target)) / (b.sell - b.target);
  return dec >= c.atTarget ? 0n : c.atTarget - dec;
}
/** LeverageMath.sellSizeSp. */
function btSellSizeSp(expo: bigint, equity: bigint, target: bigint, discBps: bigint) {
  const te = btDown(target, equity, BT_WAD);
  if (expo <= te) return 0n;
  return btDown(expo - te, BT_WAD, BT_WAD - (target * discBps) / BT_BPS);
}
const btVDown = (C: bigint, U: bigint, P: bigint) => btDown(C, P, BT_WAD) + U;
const btVUp = (C: bigint, U: bigint, P: bigint) => btUp(C, P, BT_WAD) + U;
/** LeveragePool._levDown: exposure rounded down over equity rounded up. */
const btLevDown = (C: bigint, U: bigint, S: bigint, P: bigint) => btLeverage(btDown(C, P, BT_WAD), btVUp(C, U, P) - S, false);
const btWithin = (a: bigint, ref: bigint, bps: bigint) => (a > ref ? a - ref : ref - a) * BT_BPS <= bps * ref;

/** PriceGuardLib._passes for a feed stamped `now` (the multiplier never changes in the candles). */
function btPasses(g: BtGuard, x: BtParams, p: bigint, now: bigint) {
  if (g.last === 0n) return true;
  const jump = now <= g.lastAt + x.stepWindow && !btWithin(p, g.last, x.maxStepBps);
  if (!jump) return true;
  return g.seen !== 0n && now >= g.seen + x.confirmDelay && btWithin(p, g.jump, x.maxStepBps);
}
function btAccept(g: BtGuard, p: bigint, now: bigint) {
  g.last = p;
  if (now > g.lastAt) g.lastAt = now;
  g.jump = 0n; g.seen = 0n;
}
/** PriceGuardLib.observe. */
function btObserve(g: BtGuard, x: BtParams, p: bigint, now: bigint) {
  if (g.last === 0n) return;
  if (btPasses(g, x, p, now)) { btAccept(g, p, now); return; }
  if (g.seen === 0n || !btWithin(p, g.jump, x.maxStepBps)) { g.jump = p; g.seen = now; }
}
/** LeveragePool._updateRate at price P. */
function btUpdateRate(s: BtState, x: BtParams, b: BtBand, P: bigint) {
  s.rate = btFundingRate(btLevDown(s.C, s.U, s.S, P), b, x.curve);
}
/** LeveragePool._accrue: funding since the last accrual at the stored rate, capped at the equity. */
function btAccrue(s: BtState, x: BtParams, now: bigint, P: bigint) {
  const dt = now - s.lastAccrual;
  if (dt === 0n) return;
  s.lastAccrual = now;
  if (s.rate === 0n || s.S === 0n || s.D === 0n) return;
  let amount = btDown(s.S, s.rate * dt, BT_WAD * BT_YEAR);
  const v = btVDown(s.C, s.U, P);
  if (v <= s.S) { s.rate = 0n; return; }
  if (amount > v - s.S) amount = v - s.S;
  s.S += amount; // the staker and treasury parts are both new sUSD (fundingTreasuryBps only splits them)
  s.funding += amount;
}
/** The DEX fill: the pool price less the execution cost (the Foundry replay sets the mock router to these rates). */
const btSellRate = (P: bigint, costBps: bigint) => (P * (BT_BPS - costBps)) / BT_BPS;
const btBuyRate = (P: bigint, costBps: bigint) => ((BT_WAD * BT_WAD / P) * (BT_BPS - costBps)) / BT_BPS;

const btCopy = (s: BtState): BtState => ({ ...s, g: { ...s.g } });

/** LeveragePool.rebalance on a copy; the copy replaces the state only when the call would succeed. */
function btRebalance(s0: BtState, x: BtParams, b: BtBand, now: bigint, P: bigint): { s: BtState; outcome: BtOutcome; zone: BtZone } {
  const s = btCopy(s0);
  const fail = (outcome: BtOutcome, zone: BtZone) => ({ s: s0, outcome, zone });
  if (!btPasses(s.g, x, P, now)) return fail("priceCheck", "in");
  btAccept(s.g, P, now);
  btAccrue(s, x, now, P);
  if (btVDown(s.C, s.U, P) <= s.S) return fail("noEquity", "in");
  const zone = btZoneOf(btLevDown(s.C, s.U, s.S, P), b);
  if (zone === "in") return fail("inBand", zone);
  const T = btDestination(b, zone, x.strength);
  const cooled = now >= s.lastDex + x.dexCooldown;
  let moved = false;
  if (zone === "sell") {
    // StabilityPool offset first (_spOffset).
    const disc = x.spDiscountBps;
    const y = btSellSizeSp(btDown(s.C, P, BT_WAD), btVDown(s.C, s.U, P) - s.S, T, disc);
    let d = (y * (BT_BPS - disc)) / BT_BPS;
    const avail = s.D > BT_MIN_TOTAL ? s.D - BT_MIN_TOTAL : 0n;
    if (d > avail) d = avail;
    if (d > 0n) {
      const spStock = btDown(d, BT_WAD * BT_BPS, P * (BT_BPS - disc));
      if (spStock > s.C) return fail("noStock", zone);
      s.C -= spStock; s.S -= d; s.D -= d;
      s.cost += btDown(spStock, P, BT_WAD) - d;
      s.offsets += 1;
      moved = true;
    }
    // Then at most one DEX chunk (_sellDex, PoolSwapLib.sellChunk).
    if (btLevDown(s.C, s.U, s.S, P) > T + BT_LEV_TOL && x.route && x.reserveAsset && cooled) {
      const expo = btDown(s.C, P, BT_WAD);
      const te = btDown(T, btVDown(s.C, s.U, P) - s.S, BT_WAD);
      if (expo > te) {
        s.lastDex = now;
        const yUsd = btMin(expo - te, x.maxChunkUsd);
        const stockIn = btDown(yUsd, BT_WAD, P);
        if (stockIn > 0n) {
          const minOut = btUp(btDown(stockIn, P, BT_WAD), BT_BPS - x.maxSlippageBps, BT_BPS);
          const out = btDown(stockIn, btSellRate(P, x.dexCostBps), BT_WAD);
          if (out < minOut) return fail("dexLow", zone);
          s.cost += btDown(stockIn, P, BT_WAD) - out;
          s.C -= stockIn; s.U += out;
          s.dexTrades += 1;
          if (expo - te > x.maxChunkUsd) s.partial += 1;
          moved = true;
        }
      }
    }
  } else {
    // Buy zone (_buyZone, PoolSwapLib.buyChunk): needs cash, a route and the cooldown.
    if (s.U === 0n || !x.route || !cooled) return fail("blocked", zone);
    const expo = btDown(s.C, P, BT_WAD);
    const te = btDown(T, btVDown(s.C, s.U, P) - s.S, BT_WAD);
    s.lastDex = now;
    const short = te > expo ? te - expo : 0n;
    const yUsd = btMin(btMin(short, s.U), x.maxChunkUsd);
    if (yUsd > 0n) {
      const minOut = btUp(btDown(yUsd, BT_WAD, P), BT_BPS - x.maxSlippageBps, BT_BPS);
      const out = btDown(yUsd, btBuyRate(P, x.dexCostBps), BT_WAD);
      if (out < minOut) return fail("dexLow", zone);
      s.cost += yUsd - btDown(out, P, BT_WAD);
      s.U -= yUsd; s.C += out;
      s.dexTrades += 1;
      if (yUsd < short) s.partial += 1;
      moved = true;
    }
  }
  if (!moved) return fail("blocked", zone);
  btUpdateRate(s, x, b, P);
  return { s, outcome: "done", zone };
}

/** LeveragePool.DEAD_SHARES: xSTOCK minted to a dead address at the opening and never redeemable. */
const BT_DEAD = 1_000n;
/** LeveragePool._levUp: exposure rounded up over equity rounded down. */
const btLevUp = (C: bigint, U: bigint, S: bigint, P: bigint) => btLeverage(btUp(C, P, BT_WAD), btVDown(C, U, P) - S, true);
/** LeveragePool._sizeRedeem for `xIn` of the xSTOCK supply `X` at price P (the keeper's accrue() has run at this time). A redeem
 * also retires sUSD debt so leverage stays at or under max(leverage now, sell line) (LeverageMath.redeemDeleverDebt); the
 * stakers take that debt at their discount and the redeemer pays it, and the after-state must pass the post-check. */
function btExit(m: { C: bigint; U: bigint; S: bigint; D: bigint }, x: BtParams, P: bigint, X: bigint, xIn: bigint): BtExit {
  const r: BtExit = { ok: false, g: 0n, lLim: 0n, debt: 0n, avail: 0n, dSp: 0n, spStock: 0n, q: 0n, fee: 0n, out: 0n };
  if (X === 0n || xIn === 0n || xIn > X || X - xIn < BT_DEAD) return { ...r, reason: "amount" };
  const v = btVDown(m.C, m.U, P);
  if (v <= m.S) return { ...r, reason: "noEquity" };
  const e = v - m.S;
  const lBefore = btLevUp(m.C, m.U, m.S, P);
  const sell = btEffBand(x.band, x.ceiling).sell;
  r.lLim = lBefore > sell ? lBefore : sell;
  r.g = btDown(xIn, e, X);
  // LeverageMath.redeemDeleverDebt(ceil(C·P), E, g, lLim).
  const expo = btUp(m.C, P, BT_WAD);
  const k = btDown(r.lLim, e > r.g ? e - r.g : 0n, BT_WAD);
  r.debt = expo > r.g + k ? expo - r.g - k : 0n;
  r.avail = m.D > BT_MIN_TOTAL ? m.D - BT_MIN_TOTAL : 0n;
  r.dSp = btMin(r.debt, r.avail);
  if (r.dSp > 0n) r.spStock = btUp(r.dSp, BT_WAD * BT_BPS, P * (BT_BPS - x.spDiscountBps));
  const gross = btDown(r.g + r.dSp, BT_WAD, P);
  if (gross < r.spStock || gross > m.C) return { ...r, reason: "stock" };
  r.q = gross - r.spStock;
  r.fee = btUp(r.q, x.exitFeeBps, BT_BPS);
  const s2 = m.S - r.dSp;
  if ((X > xIn || s2 > 0n) && btLevDown(m.C - gross, m.U, s2, P) > r.lLim + BT_LEV_TOL) return { ...r, reason: "short" };
  return { ...r, ok: true, out: r.q - r.fee };
}
/** The largest xSTOCK amount of `holding` that one redeem can take (bisection on btExit), or undefined when none can. */
function btExitMax(m: { C: bigint; U: bigint; S: bigint; D: bigint }, x: BtParams, P: bigint, X: bigint, holding: bigint):
  { xIn: bigint; exit?: BtExit; reason?: BtExitReason } {
  const all = btExit(m, x, P, X, holding);
  if (all.ok) return { xIn: holding, exit: all };
  let lo = 0n, hi = holding; // btExit passes at lo (or lo is 0) and fails at hi
  while (hi - lo > 1n) {
    const mid = (lo + hi) / 2n;
    if (btExit(m, x, P, X, mid).ok) lo = mid; else hi = mid;
  }
  return lo > 0n ? { xIn: lo, exit: btExit(m, x, P, X, lo), reason: all.reason } : { xIn: 0n, exit: undefined, reason: all.reason };
}

/** Saturday or Sunday in UTC. */
const btWeekend = (t: number) => { const d = new Date(t * 1000).getUTCDay(); return d === 0 || d === 6; };

/** Runs one strategy over the price points. `trace` keeps every processed step (tests and the Foundry fixture). */
function btSimulate(points: readonly BtPoint[], o: BtOpening, x: BtParams, trace = false): BtResult {
  const empty: BtResult = { e0: 0n, eEnd: 0n, netBps: 0n, ddBps: 0n, rebalances: 0, offsets: 0, dexTrades: 0, partial: 0, costUsd: 0n,
    fundingUsd: 0n, outsideSec: 0, totalSec: 0, blockedBuys: 0, blockedSells: 0, pauses: 0, cancelled: 0, startLev: 0n };
  const live = points.filter((pt) => !(x.closedWeekends && btWeekend(pt.t)));
  if (live.length < 2) return { ...empty, invalid: "empty" };
  const b = btEffBand(x.band, x.ceiling);
  const P0 = live[0].p;
  // LeveragePool.seed: dollarStock <= leverageStock * (target - 1), on the opening band's target. The hypothetical cash
  // opening applies the same rule to value, counting the cash with the leverage side.
  const tooBig = o.cash === 0n ? o.dol > (o.lev * (x.band.target - BT_WAD)) / BT_WAD
    : btDown(o.dol, P0, BT_WAD) > btDown(btDown(o.lev, P0, BT_WAD) + o.cash, x.band.target - BT_WAD, BT_WAD);
  if (o.lev === 0n || tooBig) return { ...empty, invalid: "opening" };
  const t0 = BigInt(live[0].t);
  const S0 = btDown(o.dol, P0, BT_WAD);
  const s: BtState = { C: o.lev + o.dol, U: o.cash, S: S0, D: o.staked !== undefined && o.staked < S0 ? o.staked : S0, rate: 0n, lastAccrual: t0, lastDex: 0n,
    g: { last: P0, lastAt: t0, jump: 0n, seen: 0n }, cost: 0n, funding: 0n, offsets: 0, dexTrades: 0, partial: 0 };
  btUpdateRate(s, x, b, P0);
  const res: BtResult = { ...empty, e0: btVDown(s.C, s.U, P0) - s.S, startLev: btLevDown(s.C, s.U, s.S, P0) };
  const steps: BtStep[] = [];
  let st = s;
  let due = -1; // index in `live` of the pending rebalance, or -1
  let peak = res.e0;
  let lastE = res.e0;
  for (let i = 0; i < live.length; i++) {
    const { t, p } = live[i];
    const now = BigInt(t);
    // The keeper's accrue(): funding, the new rate at this price, then the guard observes the price.
    btAccrue(st, x, now, p);
    btUpdateRate(st, x, b, p);
    btObserve(st.g, x, p, now);
    let outcome: BtOutcome = "none";
    const acting = due >= 0 && i >= due;
    if (acting) {
      due = -1;
      const r = btRebalance(st, x, b, now, p);
      outcome = r.outcome;
      st = r.s;
      if (outcome === "done") res.rebalances += 1;
      else if (outcome === "priceCheck") res.pauses += 1;
      else if (outcome === "inBand") res.cancelled += 1;
      else if (outcome === "blocked" || outcome === "dexLow" || outcome === "noStock") {
        if (r.zone === "buy") res.blockedBuys += 1; else res.blockedSells += 1;
      }
    }
    if (trace) steps.push({ t, p, rebalance: acting, outcome, C: st.C, U: st.U, S: st.S, D: st.D, rate: st.rate, lastDex: st.lastDex });
    const e = btVDown(st.C, st.U, p) - st.S;
    lastE = e;
    if (e <= 0n) { res.wipedAt = t; lastE = 0n; break; }
    if (e > peak) peak = e;
    const dd = ((peak - e) * BT_BPS) / peak;
    if (dd > res.ddBps) res.ddBps = dd;
    const zone = btZoneOf(btLevDown(st.C, st.U, st.S, p), b);
    if (zone !== "in" && i + 1 < live.length) res.outsideSec += live[i + 1].t - t;
    if (x.rebalance && zone !== "in" && due < 0) due = i + Math.max(1, x.delay);
  }
  if (res.wipedAt !== undefined) res.ddBps = BT_BPS;
  res.totalSec = live[live.length - 1].t - live[0].t;
  res.eEnd = lastE;
  // Mark to market less the redeem fee; what a redeem really pays is `exit` below.
  res.netBps = res.e0 > 0n ? (lastE * (BT_BPS - x.exitFeeBps)) / res.e0 - BT_BPS : 0n;
  if (res.wipedAt === undefined) {
    // The opener holds the whole xSTOCK supply but the dead shares (LeveragePool.seed mints value / nav).
    const nav = o.nav ?? BT_WAD;
    const X = o.cash === 0n ? btDown(o.lev, P0, nav) : btDown(btDown(o.lev, P0, BT_WAD) + o.cash, BT_WAD, nav);
    const holding = X > BT_DEAD ? X - BT_DEAD : 0n;
    const { t, p } = live[live.length - 1];
    const best: { xIn: bigint; exit?: BtExit; reason?: BtExitReason } = btPasses(st.g, x, p, BigInt(t)) ? btExitMax(st, x, p, X, holding)
      : { xIn: 0n, reason: "priceCheck" };
    const valueUsd = best.exit ? btDown(best.exit.out, p, BT_WAD) : 0n;
    const basis = best.xIn > 0n ? btDown(res.e0, best.xIn, X) : 0n;
    res.exit = { holding, xIn: best.xIn, shareBps: holding > 0n ? (best.xIn * BT_BPS) / holding : 0n, valueUsd,
      retBps: basis > 0n ? (valueUsd * BT_BPS) / basis - BT_BPS : 0n, full: best.xIn === holding && holding > 0n,
      reason: best.xIn === holding ? undefined : best.reason };
  }
  Object.assign(res, { offsets: st.offsets, dexTrades: st.dexTrades, partial: st.partial, costUsd: st.cost, fundingUsd: st.funding });
  if (trace) res.steps = steps;
  return res;
}

/** Holding the same stock without the pool (1x): return and largest fall of the price, no fee. */
function btHold(points: readonly BtPoint[]): { netBps: bigint; ddBps: bigint } | undefined {
  if (points.length < 2) return undefined;
  let peak = points[0].p;
  let dd = 0n;
  for (const { p } of points) {
    if (p > peak) peak = p;
    const f = ((peak - p) * BT_BPS) / peak;
    if (f > dd) dd = f;
  }
  return { netBps: (points[points.length - 1].p * BT_BPS) / points[0].p - BT_BPS, ddBps: dd };
}

/** One compared strategy: a preset on the band of the sliders, advanced strength, or the pool without rebalancing. */
interface BtChoice { key: string; band: BtBand; strength: bigint; rebalance: boolean; yours: boolean }
/** The strategies on the buy and sell lines of the sliders (hundredths). `mode` is the chosen preset key; advanced strength
 * uses the chosen strength, or 50% when another mode is chosen. Targets as /create sends them to createRange. */
function btChoices(buy: number, sell: number, mode: string, strength: number): BtChoice[] {
  const c = 10n ** 16n;
  const band = (target: bigint): BtBand => ({ buy: BigInt(buy) * c, target, sell: BigInt(sell) * c });
  const mid = (BigInt(buy) * c + BigInt(sell) * c) / 2n;
  const rows: BtChoice[] = [
    { key: "range.conservative", band: band(BigInt(buy + 5) * c), strength: 0n, rebalance: true, yours: false },
    { key: "range.balanced", band: band(mid), strength: 0n, rebalance: true, yours: false },
    { key: "range.aggressive", band: band(BigInt(Math.min(200, sell - 5)) * c), strength: 0n, rebalance: true, yours: false },
    { key: "range.advanced", band: band(mid), strength: BigInt(mode === "range.advanced" ? strength : 50), rebalance: true, yours: false },
  ];
  for (const r of rows) r.yours = r.key === mode;
  const mine = rows.find((r) => r.yours) ?? rows[1];
  return [...rows, { key: "bt.noRebalance", band: mine.band, strength: 0n, rebalance: false, yours: false }];
}

// ---- Price history: Binance K-line rows -> candles -> price points ----
interface BtCandle { open: number; close: number; o: bigint; c: bigint }
interface BtHistory {
  candles: BtCandle[]; dropped: number; missing: number; lateStart: boolean; stale: boolean; moves: number;
  /** Rows that repeat an open time (the later one is kept), and how many of them disagree with the row they replace. */
  dupes: number; conflicts: number;
  /** The bar still in progress at the read (its close time is after the read): left out. */
  unfinished: number;
  first?: number; last?: number;
}
/** A positive plain decimal string as an 18-decimal bigint (digits past 18 decimals are cut), else null. */
function btDecimal(text: unknown): bigint | null {
  if (typeof text !== "string" || !/^\d+(\.\d+)?$/.test(text)) return null;
  const [i, f = ""] = text.split(".");
  const v = BigInt(i) * BT_WAD + BigInt((f + "0".repeat(18)).slice(0, 18));
  return v > 0n ? v : null;
}
/** Valid rows ([openMs, open, high, low, close, _, closeMs]) of the window, sorted by open time, one per open time. Rows that
 * open before `fromMs` belong to an earlier period (the backward pages overlap it) and are skipped; a row that closes after
 * `toMs` is the bar still in progress and is counted as `unfinished`. A repeated open time keeps the later row and is counted. */
function btCandles(rows: readonly unknown[], fromMs = -Infinity, toMs = Infinity) {
  const byOpen = new Map<number, BtCandle>();
  let dropped = 0, dupes = 0, conflicts = 0, unfinished = 0;
  for (const row of rows) {
    const r = Array.isArray(row) ? row : [];
    const open = r[0], close = r[6];
    const o = btDecimal(r[1]), c = btDecimal(r[4]);
    if (typeof open !== "number" || typeof close !== "number" || !Number.isSafeInteger(open) || !Number.isSafeInteger(close)
      || close <= open || o === null || c === null) { dropped += 1; continue; }
    if (open < fromMs) continue;
    if (close > toMs) { unfinished += 1; continue; }
    const prev = byOpen.get(open);
    if (prev) { dupes += 1; if (prev.o !== o || prev.c !== c || prev.close !== close) conflicts += 1; }
    byOpen.set(open, { open, close, o, c });
  }
  return { candles: [...byOpen.values()].sort((a, b) => a.open - b.open), dropped, dupes, conflicts, unfinished };
}
/** Data quality of candles read for [startMs, readMs] at `intervalMs`. Nothing is filled in. */
function btHistory(rows: readonly unknown[], intervalMs: number, startMs: number, readMs: number): BtHistory {
  const { candles, dropped, dupes, conflicts, unfinished } = btCandles(rows, startMs, readMs);
  const h: BtHistory = { candles, dropped, missing: 0, lateStart: false, stale: false, moves: 0, dupes, conflicts, unfinished };
  if (!candles.length) return h;
  const first = candles[0], last = candles[candles.length - 1];
  h.first = first.open; h.last = last.close;
  const expected = Math.floor((last.open - first.open) / intervalMs) + 1;
  h.missing = Math.max(expected - candles.length, 0);
  h.lateStart = first.open > startMs + intervalMs;
  // The last bar that closed before the read is at most one interval old; older than two intervals is stale.
  h.stale = readMs - last.close > 2 * intervalMs;
  for (let i = 1; i < candles.length; i++) {
    const a = candles[i - 1].c, b = candles[i].c;
    if ((a > b ? a - b : b - a) * BT_BPS > BT_MOVE_FLAG_BPS * a) h.moves += 1;
  }
  return h;
}
/** Price points (seconds): each candle's close at its close time, and its open only when no earlier point covers that time.
 * Binance bars close exactly when the next one opens, so contiguous bars give one point per bar boundary (candles + 1 points);
 * after a gap the first bar's open is a point of its own. */
function btPoints(candles: readonly BtCandle[]): BtPoint[] {
  const out: BtPoint[] = [];
  for (const k of candles) {
    const a = Math.floor(k.open / 1000), z = Math.floor(k.close / 1000);
    if (!out.length || a > out[out.length - 1].t) out.push({ t: a, p: k.o });
    if (z > out[out.length - 1].t) out.push({ t: z, p: k.c });
  }
  return out;
}
/** Reads K-line pages backwards with `endTime` only (Binance answers "illegal parameter" when `startTime` is sent with
 * `endTime` and `limit`). Each page is the bars up to the one containing `endTime`; the next page ends just before the
 * earliest bar of this one. Stops once a page reaches `startMs`, is empty, does not move back, or after `maxPages` reads. */
async function btReadBack(read: (endTime: number) => Promise<readonly unknown[]>, startMs: number, endMs: number, maxPages = 4): Promise<unknown[]> {
  const rows: unknown[] = [];
  let end = endMs;
  for (let i = 0; i < maxPages; i++) {
    const page = await read(end);
    rows.push(...page);
    const opens = page.map((r) => (Array.isArray(r) ? r[0] : undefined)).filter((v): v is number => typeof v === "number" && Number.isSafeInteger(v));
    if (!opens.length) break;
    const first = Math.min(...opens);
    if (first <= startMs || first >= end) break;
    end = first - 1;
  }
  return rows;
}
// ---- BACKTEST-CORE END ----

/** The app's chain (manifest walletChains): the stock token's price history is read for this chain. */
const CHAIN_ID = 97;
/** Chains whose tokens Binance Web3 serves K-lines for, as far as known (docs/BACKTEST.md 1.1). On any other chain (BSC
 * testnet today) the stock is a test token without a market: a refused read means "no history", not a failure. */
const BT_BINANCE_CHAINS: readonly number[] = [56];
/** The most time one backtest's history reads may take before the card offers Retry, and the most the settings reads may
 * take before the defaults are used (a hung host call must not freeze the card). */
const BT_READ_TIMEOUT_MS = 15_000;
const BT_SETTINGS_TIMEOUT_MS = 8_000;
/** `p`, or a rejection after `ms` (running `onTimeout` first). */
function btTimed<V>(p: Promise<V>, ms: number, onTimeout?: () => void): Promise<V> {
  return new Promise<V>((resolve, reject) => {
    const id = setTimeout(() => { onTimeout?.(); reject(new Error("timeout")); }, ms);
    p.then((v) => { clearTimeout(id); resolve(v); }, (e: unknown) => { clearTimeout(id); reject(e); });
  });
}
/** Binance answered but refused the query (the SDK's "returned API code ..." error), as opposed to a network failure or a
 * time-out. */
const btRefused = (e: unknown) => e instanceof Error && /API code/i.test(e.message);
/** Periods and their K-line intervals: at most three reads of 300 bars each (four at most if a page comes back short). */
const BT_WINDOWS = [
  { key: "bt.win.7d", days: 7, interval: "15m", every: "bt.every.15m", ms: 900_000 },
  { key: "bt.win.30d", days: 30, interval: "1h", every: "bt.every.1h", ms: 3_600_000 },
  { key: "bt.win.90d", days: 90, interval: "4h", every: "bt.every.4h", ms: 14_400_000 },
  { key: "bt.win.1y", days: 365, interval: "12h", every: "bt.every.12h", ms: 43_200_000 },
] as const;
type BtWindow = (typeof BT_WINDOWS)[number];
/** Assumed price impact of one DEX chunk on top of the route's pool fee (docs/BACKTEST.md 2.8). */
const BT_IMPACT_BPS = 25n;
/** The leverage side's opening value; the hypothetical moves $1,000 of it into cash. */
const BT_CAPITAL = 10_000n * WAD;
const BT_CASH = 1_000n * WAD;
/** Settings the backtest takes from the chain, with the testnet deploy values as labelled defaults. */
type BtChainPart = Pick<BtParams, "curve" | "fundingTreasuryBps" | "spDiscountBps" | "maxSlippageBps" | "dexCooldown" | "maxChunkUsd" | "route"
  | "reserveAsset" | "dexCostBps" | "maxStepBps" | "stepWindow" | "confirmDelay">;
const BT_DEFAULTS: BtChainPart = {
  curve: { atBuy: 15n * WAD / 100n, atTarget: 8n * WAD / 100n, atSell: 2n * WAD / 100n }, fundingTreasuryBps: 1_000n,
  spDiscountBps: 100n, maxSlippageBps: 100n, dexCooldown: 300n, maxChunkUsd: 5_000n * WAD, route: true, reserveAsset: true,
  dexCostBps: 25n + BT_IMPACT_BPS, maxStepBps: 1_500n, stepWindow: 3_600n, confirmDelay: 900n,
};
/** The RiskConfig.config fields the backtest uses. */
interface BtStockConfig {
  maxStepBps: number; stepWindow: number; confirmDelay: number; spDiscountBps: number; maxSlippageBps: number; dexCooldown: number;
  reserveAsset: Address; dexKind: number; dexRouter: Address; dexFee1: number; maxDexChunkUsd: bigint;
}
interface BtFees { fundingTreasuryBps: number; fundingAtBuy: bigint; fundingAtTarget: bigint; fundingAtSell: bigint }

/** Stock settings (RiskConfig through `risk-config`) and funding (Treasury.fees through `revenue-treasury`); each part
 * falls back to the defaults on its own and says so. */
async function loadBtChain(api: Api, sdk: Sdk, stock: Address): Promise<{ part: BtChainPart; stockRead: boolean; feesRead: boolean }> {
  const [cfg, fees] = await Promise.all([
    sdk.resolveContract("risk-config", []).then((h) => api.at<BtStockConfig>(h, riskConfigAbi, "config", [stock])).catch(() => undefined),
    sdk.resolveContract("revenue-treasury", []).then((h) => api.at<BtFees>(h, treasuryAbi, "fees")).catch(() => undefined),
  ]);
  const part: BtChainPart = { ...BT_DEFAULTS };
  if (cfg) {
    // A V3 route pays its pool fee (dexFee1, in millionths); a V2 route pays PancakeSwap V2's 0.25%.
    const poolFee = cfg.dexKind === 1 ? BigInt(cfg.dexFee1) / 100n : 25n;
    Object.assign(part, {
      spDiscountBps: BigInt(cfg.spDiscountBps), maxSlippageBps: BigInt(cfg.maxSlippageBps), dexCooldown: BigInt(cfg.dexCooldown),
      maxChunkUsd: cfg.maxDexChunkUsd, route: !isZero(cfg.dexRouter), reserveAsset: !isZero(cfg.reserveAsset), dexCostBps: poolFee + BT_IMPACT_BPS,
      maxStepBps: BigInt(cfg.maxStepBps), stepWindow: BigInt(cfg.stepWindow), confirmDelay: BigInt(cfg.confirmDelay),
    });
  }
  if (fees) {
    Object.assign(part, { fundingTreasuryBps: BigInt(fees.fundingTreasuryBps),
      curve: { atBuy: fees.fundingAtBuy, atTarget: fees.fundingAtTarget, atSell: fees.fundingAtSell } });
  }
  return { part, stockRead: Boolean(cfg), feesRead: Boolean(fees) };
}

interface BtSource { chainId: number; address: string; symbol: string }
interface BtLoaded {
  /** "ok": candles found; "none": no candles (or Binance refused a token of a chain it does not cover); "failed": the read
   * failed or timed out (Retry). */
  status: "ok" | "none" | "failed";
  source?: BtSource; hist?: BtHistory; points: BtPoint[]; win: BtWindow; startMs: number; readMs: number;
  part: BtChainPart; stockRead: boolean; feesRead: boolean;
}

/** Reads the window's K-lines for the stock's own token (never interpolated): pages backwards with endTime only. */
async function loadBacktest(api: Api, sdk: Sdk, stock: StockOption, win: BtWindow): Promise<BtLoaded> {
  const readMs = Date.now();
  const startMs = readMs - win.days * 86_400_000;
  const fallback = { part: BT_DEFAULTS, stockRead: false, feesRead: false };
  const chain = btTimed(loadBtChain(api, sdk, stock.stock), BT_SETTINGS_TIMEOUT_MS).catch(() => fallback);
  const ac = new AbortController();
  let rows: unknown[] = [];
  let status: BtLoaded["status"] = "none";
  try {
    rows = await btTimed(btReadBack(async (endTime) => (await sdk.readBinanceTokenKlines({
      chainId: CHAIN_ID, contractAddress: stock.stock, interval: win.interval, limit: 300, endTime,
    }, { signal: ac.signal })).klineInfos, startMs, readMs), BT_READ_TIMEOUT_MS, () => ac.abort());
  } catch (e) {
    status = btRefused(e) && !BT_BINANCE_CHAINS.includes(CHAIN_ID) ? "none" : "failed";
  }
  const hist = btHistory(rows, win.ms, startMs, readMs);
  const found = hist.candles.length > 0;
  return { status: found ? "ok" : status, source: found ? { chainId: CHAIN_ID, address: stock.stock, symbol: stock.symbol } : undefined,
    hist: found ? hist : undefined, points: found ? btPoints(hist.candles) : [], win, startMs, readMs, ...(await chain) };
}

/** Inputs from /create that the backtest reuses. */
interface BtInputs {
  buy: number; sell: number; mode: string; strength: number; ceiling: bigint; lev: bigint | null; dol: bigint | null; exitFeeBps: bigint;
  weekends: boolean;
}
interface BtRow { choice: BtChoice; res: BtResult }
interface BtRun { rows: BtRow[]; hold?: { netBps: bigint; ddBps: bigint }; hypo?: { base: BtResult; cash: BtResult }; startLev?: bigint }

/** Every strategy on the same prices, dates and opening capital. */
function btRunAll(d: BtLoaded, s: BtInputs): BtRun | undefined {
  const points = s.weekends ? d.points.filter((pt) => !btWeekend(pt.t)) : d.points;
  if (points.length < 2) return undefined;
  const choices = btChoices(s.buy, s.sell, s.mode, s.strength);
  const mine = choices.find((c) => c.yours) ?? choices[1];
  const P0 = points[0].p;
  const lev = (BT_CAPITAL * WAD) / P0;
  // The dollar side in the form's split, or the most the chosen setting allows (it then opens at the reference leverage).
  const dol = s.lev && s.lev > 0n ? (lev * (s.dol ?? 0n)) / s.lev : (lev * (mine.band.target - WAD)) / WAD;
  const params = (c: BtChoice): BtParams => ({ ...d.part, band: c.band, strength: c.strength, ceiling: s.ceiling > 0n ? s.ceiling : 21n * WAD / 10n,
    exitFeeBps: s.exitFeeBps, rebalance: c.rebalance, delay: 1, closedWeekends: s.weekends });
  const opening = { lev, dol, cash: 0n };
  const rows = choices.map((choice) => ({ choice, res: btSimulate(points, opening, params(choice)) }));
  const base = rows.find((r) => r.choice === mine)?.res;
  const cash = btSimulate(points, { lev: (lev * 9n) / 10n, dol, cash: BT_CASH }, params(mine));
  return { rows, hold: btHold(points), hypo: base ? { base, cash } : undefined, startLev: base?.startLev };
}

const fmtSignedBps = (b: bigint) => `${b > 0n ? "+" : ""}${fmt(b * 10n ** 16n, 18, 2)}%`;
const fmtFallBps = (b: bigint) => (b === 0n ? "0%" : `−${fmt(b * 10n ** 16n, 18, 2)}%`);
const fmtShare = (part: number, total: number) => (total > 0 ? `${fmt((BigInt(part) * 10n ** 20n) / BigInt(total), 18, 1)}%` : "-");
const fmtMs = (ms: number, locale: string) => fmtDate(BigInt(Math.floor(ms / 1000)), locale);

/** One strategy's simulated figures. */
function BtFigures({ r, t, locale }: { r: BtResult; t: T; locale: string }) {
  if (r.invalid === "opening") return <p className="text-xs text-white/60">{t("bt.invalid")}</p>;
  if (r.invalid) return <p className="text-xs text-white/60">{t("bt.empty")}</p>;
  return <div className="space-y-0.5">
    <Line label={t("bt.net")}>{fmtSignedBps(r.netBps)}</Line>
    {r.exit ? <div data-bt="exit">
      <Line label={t("bt.exit")}>{r.exit.xIn > 0n
        ? t(r.exit.full ? "bt.exitAll" : "bt.exitPart", undefined, { ret: fmtSignedBps(r.exit.retBps), share: fmtBpsPct(r.exit.shareBps) })
        : t("bt.exitNone")}</Line>
    </div> : null}
    <Line label={t("bt.dd")}>{fmtFallBps(r.ddBps)}</Line>
    <Line label={t("bt.rebalances")}>{t("bt.rebalancesValue", undefined, { n: r.rebalances, sp: r.offsets, dex: r.dexTrades, partial: r.partial })}</Line>
    <Line label={t("bt.cost")}>{t("bt.costValue", undefined, { usd: fmtUsd(r.costUsd), pct: r.e0 > 0n ? fmtBpsPct((r.costUsd * BPS) / r.e0) : "-" })}</Line>
    <Line label={t("bt.funding")}>{fmtUsd(r.fundingUsd)}</Line>
    <Line label={t("bt.outside")}>{fmtShare(r.outsideSec, r.totalSec)}</Line>
    <Line label={t("bt.blockedBuys")}>{r.blockedBuys}</Line>
    <Line label={t("bt.blockedSells")}>{r.blockedSells}</Line>
    <Line label={t("bt.pauses")}>{r.pauses}</Line>
    {r.wipedAt !== undefined ? <Alert tone="danger">{t("bt.wiped", undefined, { date: fmtDate(BigInt(r.wipedAt), locale) })}</Alert> : null}
  </div>;
}

/** Where the prices come from and what is missing from them. */
function BtSourceInfo({ d, t, locale }: { d: BtLoaded; t: T; locale: string }) {
  const s = d.source;
  const h = d.hist;
  if (!s || !h) return null;
  return <div className="space-y-2" data-bt="source">
    <Line label={t("bt.source")}>{t("bt.sourceOwn", undefined, { symbol: s.symbol, chain: s.chainId })}</Line>
    <div className="flex min-w-0 items-center gap-1 text-xs text-white/60">
      <span className="shrink-0">{t("bt.address")}</span><span className="min-w-0 break-all font-mono">{s.address}</span><CopyButton value={s.address} />
    </div>
    <p className="text-xs text-white/60">{t("bt.span", undefined, { n: h.candles.length, every: t(d.win.every),
      from: h.first !== undefined ? fmtMs(h.first, locale) : "-", to: h.last !== undefined ? fmtMs(h.last, locale) : "-" })}</p>
    <p className="text-xs text-white/55">{t("bt.tokenPrices")}</p>
    {h.missing > 0 ? <Alert tone="warning">{t("bt.missing", undefined, { n: h.missing })}</Alert> : null}
    {h.lateStart && h.first !== undefined ? <Alert tone="warning">{t("bt.late", undefined, { date: fmtMs(h.first, locale) })}</Alert> : null}
    {h.stale && h.last !== undefined ? <Alert tone="warning">{t("bt.stale", undefined, { date: fmtMs(h.last, locale) })}</Alert> : null}
    {h.moves > 0 ? <Alert tone="warning">{t("bt.moves", undefined, { n: h.moves })}</Alert> : null}
    {h.dropped > 0 ? <p className="text-xs text-white/60">{t("bt.dropped", undefined, { n: h.dropped })}</p> : null}
    {h.dupes > 0 ? <div data-bt="dupes">{h.conflicts > 0
      ? <Alert tone="warning">{t("bt.dupesConflict", undefined, { n: h.dupes, m: h.conflicts })}</Alert>
      : <p className="text-xs text-white/60">{t("bt.dupes", undefined, { n: h.dupes })}</p>}</div> : null}
    {d.stockRead && d.feesRead ? <p className="text-xs text-white/55">{t("bt.settingsChain")}</p>
      : <p className="text-xs text-white/60">{t("bt.settingsAssumed", undefined, {
        list: [d.stockRead ? "" : t("bt.assumedStock"), d.feesRead ? "" : t("bt.assumedFees")].filter(Boolean).join(", ") })}</p>}
  </div>;
}

/** "Run backtest" on /create. Reads history only on request; never blocks opening the market. */
function Backtest({ api, sdk, t, locale, stock, inputs }: {
  api: Api; sdk: Sdk; t: T; locale: string; stock?: StockOption; inputs: Omit<BtInputs, "weekends">;
}) {
  const [win, setWin] = useState<BtWindow>(BT_WINDOWS[1]);
  const [weekends, setWeekends] = useState(false);
  const [run, setRun] = useState<{ key: string; loading: boolean; data?: BtLoaded }>();
  const key = stock ? `${stock.stock.toLowerCase()}:${win.key}` : "";
  const current = run && run.key === key ? run : undefined;
  const data = current && !current.loading ? current.data : undefined;
  async function start() {
    if (!stock) return;
    const k = key;
    setRun({ key: k, loading: true });
    const data = await loadBacktest(api, sdk, stock, win).catch((): BtLoaded => ({ status: "failed", points: [], win, startMs: 0, readMs: 0,
      part: BT_DEFAULTS, stockRead: false, feesRead: false }));
    setRun((r) => (r?.key === k ? { key: k, loading: false, data } : r));
  }
  const { buy, sell, mode, strength, ceiling, lev, dol, exitFeeBps } = inputs;
  const result = useMemo(() => (data?.status === "ok" ? btRunAll(data, { buy, sell, mode, strength, ceiling, lev, dol, exitFeeBps, weekends }) : undefined),
    [data, buy, sell, mode, strength, ceiling, lev, dol, exitFeeBps, weekends]);
  const cost = fmtBpsPct((data?.part ?? BT_DEFAULTS).dexCostBps);
  const label = (c: BtChoice) => (c.key === "range.advanced" ? `${t(c.key)} · ${c.strength}%` : t(c.key));
  return <Card data-bt="card"><CardHeader><CardTitle>{t("bt.title")}</CardTitle></CardHeader><CardContent className="space-y-3">
    <p className="text-xs text-white/60">{t("bt.intro")}</p>
    {!BT_BINANCE_CHAINS.includes(CHAIN_ID) ? <p className="text-xs text-white/60" data-bt="testnet">{t("bt.testnet")}</p> : null}
    <div className="space-y-1">
      <div className="text-xs text-white/60">{t("bt.window")}</div>
      <div role="group" aria-label={t("bt.window")} className="flex flex-wrap gap-1">
        {BT_WINDOWS.map((w) => <Button key={w.key} size="sm" variant={w.key === win.key ? "secondary" : "ghost"} aria-pressed={w.key === win.key}
          onClick={() => setWin(w)}>{t(w.key)}</Button>)}
      </div>
    </div>
    <div className="flex flex-wrap gap-2">
      <Button size="sm" variant={weekends ? "secondary" : "outline"} aria-pressed={weekends} onClick={() => setWeekends((v) => !v)}>{t("bt.weekends")}</Button>
      <Button size="sm" loading={current?.loading} disabled={!stock || current?.loading} onClick={() => { void start(); }}>{t("bt.run")}</Button>
    </div>
    {current?.loading ? <p className="text-xs text-white/60" role="status" aria-busy="true">{t("bt.loading")}</p> : null}
    {!current ? <p className="text-xs text-white/55">{t("bt.prompt")}</p> : null}
    {data?.status === "failed" ? <Alert tone="warning">
      <div className="flex flex-wrap items-center gap-3"><span>{t("bt.failed")}</span>
        <Button size="sm" variant="secondary" onClick={() => { void start(); }}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button></div>
    </Alert> : null}
    {data?.status === "none" ? <Alert tone="info">{t(BT_BINANCE_CHAINS.includes(CHAIN_ID) ? "bt.none" : "bt.noneTestnet")}</Alert> : null}
    {data?.status === "ok" ? <>
      <Alert tone="info"><span data-bt="simulation">{t("bt.sim")}</span></Alert>
      <BtSourceInfo d={data} t={t} locale={locale} />
      {!result ? <p className="text-xs text-white/60">{t("bt.empty")}</p> : <>
        <p className="text-xs text-white/60">{t("bt.assume", undefined, { start: fmtLev(result.startLev), cost, fee: fmtBpsPct(exitFeeBps),
          every: t(data.win.every) })}</p>
        <p className="text-xs text-white/60">{t("bt.exitNote")}</p>
        <div className="grid gap-3 md:grid-cols-2">
          {result.rows.map(({ choice, res }) => <div key={choice.key} data-bt-row={choice.key} data-bt-yours={choice.yours ? "" : undefined} className="min-w-0 space-y-1 rounded-md border border-white/10 p-3">
            <div className="flex flex-wrap items-center gap-2">
              <span className="font-semibold">{label(choice)}</span>
              {choice.yours ? <StatusBadge tone="success">{t("bt.your")}</StatusBadge> : null}
              <StatusBadge tone="neutral">{t("bt.simBadge")}</StatusBadge>
            </div>
            <BtFigures r={res} t={t} locale={locale} />
          </div>)}
          {result.hold ? <div data-bt-row="hold" className="min-w-0 space-y-1 rounded-md border border-white/10 p-3">
            <div className="flex flex-wrap items-center gap-2"><span className="font-semibold">{t("bt.hold")}</span><StatusBadge tone="neutral">{t("bt.simBadge")}</StatusBadge></div>
            <Line label={t("bt.return")}>{fmtSignedBps(result.hold.netBps)}</Line>
            <Line label={t("bt.dd")}>{fmtFallBps(result.hold.ddBps)}</Line>
          </div> : null}
        </div>
        {result.hypo ? <section data-bt="hypothetical" className="min-w-0 space-y-2 rounded-md border border-dashed border-white/25 p-3">
          <div className="flex flex-wrap items-center gap-2"><span className="font-semibold">{t("bt.hypo")}</span><StatusBadge tone="warning">{t("bt.hypoBadge")}</StatusBadge></div>
          <p className="text-xs text-white/60">{t("bt.hypoNote")}</p>
          <div className="grid gap-3 md:grid-cols-2">
            <div className="min-w-0 space-y-1"><div className="text-xs text-white/55">{t("bt.hypoBase")}</div><BtFigures r={result.hypo.base} t={t} locale={locale} /></div>
            <div className="min-w-0 space-y-1"><div className="text-xs text-white/55">{t("bt.hypoCash")}</div><BtFigures r={result.hypo.cash} t={t} locale={locale} /></div>
          </div>
        </section> : null}
      </>}
    </> : null}
  </CardContent></Card>;
}

// ---------------------------------------------------------------------------------------------
// `/create`: open a range market by locking the platform coin (MarketFactory.createRange)
// ---------------------------------------------------------------------------------------------
/** A listed stock: `stake` is what opening a market of it locks now (MarketFactory.stakeFor: the launch stake plus a step per
 * open market of the stock), `active` its unsettled markets (MarketRegistry.activeCount); each undefined when unreadable. */
interface StockOption {
  opening?: readonly [bigint, bigint, bigint]; index: number; stock: Address; symbol: string; balance?: bigint; stake?: bigint; active?: number;
}
type Rates = readonly [number, number];
/** `maxActive`: MarketRegistry.MAX_ACTIVE, the most unsettled markets a stock may have (undefined when unreadable). */
interface CreateData { mint: Rates; redeem: Rates; stocks: StockOption[]; coin: Address; coinSymbol: string; coinBal?: bigint; maxActive?: number }

async function loadCreate(api: Api, sdk: Sdk, me?: Address): Promise<CreateData> {
  const count = Number(await api.gateway<bigint>("stockCount"));
  const indices = Array.from({ length: Math.min(count, LIST_LIMIT) }, (_, i) => i);
  const addrs = await Promise.all(indices.map((i) => api.gateway<Address>("stockAt", [BigInt(i)])));
  const listed = await Promise.all(addrs.map((a) => api.gateway<boolean>("stockListed", [a])));
  const stocks = await Promise.all(indices.filter((i) => listed[i]).map(async (i): Promise<StockOption> => {
    const stock = addrs[i];
    const [symbol, balance, opening, stake, active] = await Promise.all([
      api.symbolOf(stock),
      me ? sdk.readErc20Balance(stock) : Promise.resolve(undefined),
      api.factory<readonly [bigint, bigint, bigint]>("openingInfo", [stock]).catch(() => undefined),
      api.factory<bigint>("stakeFor", [stock]).catch(() => undefined),
      api.registry<bigint>("activeCount", [stock]).then(Number, () => undefined),
    ]);
    return { index: i, stock, symbol, opening, balance, stake, active };
  }));
  const coin = await api.factory<Address>("coin");
  const [coinSymbol, coinBal, maxActive] = await Promise.all([
    api.symbolOf(coin), me ? sdk.readErc20Balance(coin) : Promise.resolve(undefined), api.registry<bigint>("MAX_ACTIVE").then(Number, () => undefined),
  ]);
  const [mint, redeem] = await Promise.all([api.registry<Rates>("tradeFee", [zeroAddress, true]), api.registry<Rates>("tradeFee", [zeroAddress, false])]);
  return { stocks, coin, coinSymbol, coinBal, maxActive, mint, redeem };
}

const STAKE_OPTIONS = Array.from({ length: 21 }, (_, i) => i + 10);
const FEE_OPTIONS = Array.from({ length: 16 }, (_, i) => i);

function TotalFee({ t, total, incentive, onPick }: { t: T; total: number; incentive: number; onPick: (n: number) => void }) {
  return <div className="space-y-1">
    <Line label={t("fee.total")}>{fmtBpsPct(total)}</Line>
    <div className="flex gap-2">
      <Button size="sm" variant="outline" disabled={total <= 20 || incentive <= 10} onClick={() => onPick(incentive - 1)}>−0.01%</Button>
      <Button size="sm" variant="outline" disabled={total >= 40 || incentive >= 30} onClick={() => onPick(incentive + 1)}>+0.01%</Button>
    </div>
    <p className="text-xs text-white/60">{t("fee.adjust")}</p>
  </div>;
}

function RatePicker({ label, options, value, onPick, format }: { label: string; options: number[]; value: number; onPick: (n: number) => void; format: (n: number) => string }) {
  return <div className="space-y-1">
    <div className="text-xs text-white/60">{label}</div>
    <div role="group" aria-label={label} className="flex flex-wrap gap-1">
      {options.map((n) => <Button key={n} size="sm" variant={n === value ? "secondary" : "ghost"}
        aria-pressed={n === value} onClick={() => onPick(n)}>{format(n)}</Button>)}
    </div>
  </div>;
}

function CreatePage({ sdk, api, t, locale, push }: { sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadCreate(api, sdk, me), [me], REFRESH_MS);
  const [stockPick, setStockPick] = useState<number | null>(null);
  const [custom, setCustom] = useState(false);
  const [mode, setMode] = useState("range.balanced");
  const [strength, setStrength] = useState(50);
  const [low, setLow] = useState(140);
  const [high, setHigh] = useState(160);
  const [commission, setCommission] = useState(3);
  const [incentive, setIncentive] = useState(15);
  const combined = 10 + incentive + commission;
  const [levText, setLevText] = useState("");
  const [dolText, setDolText] = useState("");
  const opened = useRef<Address | undefined>(undefined);

  if (d.error && !d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><Skeleton /></div>;
  const x = d.data;
  const sel = x.stocks.find((s) => s.index === stockPick) ?? x.stocks[0];
  const [price, capacity, ceiling] = sel?.opening ?? [0n, 0n, 0n];
  const cap = ceiling ? Math.min(210, Number(ceiling / 10n ** 16n)) : 210;
  const buy = Math.min(low, cap - 10);
  const sell = Math.min(high, cap, 400 - buy);
  const lower = BigInt(buy) * 10n ** 16n;
  const upper = BigInt(sell) * 10n ** 16n;
  const advanced = mode === "range.advanced";
  const fixed = mode === "range.conservative" ? buy + 5 : mode === "range.aggressive" ? Math.min(200, sell - 5) : 0;
  const target = fixed ? BigInt(fixed) * 10n ** 16n : (lower + upper) / 2n;
  const distance = (upper - lower) * BigInt(strength) / 100n;
  const clampTarget = (v: bigint) => v < 11n * WAD / 10n ? 11n * WAD / 10n : v > 2n * WAD ? 2n * WAD : v;
  const buyTarget = advanced ? clampTarget(lower + distance) : target;
  const sellTarget = advanced ? clampTarget(upper - distance) : target;
  function moveLower(n: number) {
    setLow(n);
    setHigh(Math.min(cap, 400-n, n+30, Math.max(sell, n+10)));
  }
  function moveUpper(n: number) {
    setHigh(n);
    setLow(Math.min(400-n, n-10, Math.max(buy, n-30)));
  }
  const lev = parseAmount(levText);
  const dol = dolText.trim() === "" ? 0n : parseAmount(dolText);
  const maxDol = lev ? (lev * (target - WAD)) / WAD : 0n;
  const total = lev !== null && dol !== null ? lev + dol : undefined;
  const dolErr = dol !== null && dol > maxDol && lev !== null ? t("create.dollarTooBig", undefined, { max: fmt(maxDol, 18, 6) }) : "";
  const stockErr = sel && total !== undefined && sel.balance !== undefined && total > sel.balance ? t("err.balance") : "";
  // The bond of the chosen stock (read again right before the approval in open()).
  const stake = sel?.stake;
  const coinErr = x.coinBal !== undefined && stake !== undefined && x.coinBal < stake ? t("create.coinShort", undefined, { symbol: x.coinSymbol }) : "";
  const openingValue = (total ?? 0n) * price / WAD;
  const xValue = (lev ?? 0n) * price / WAD;
  const sValue = (dol ?? 0n) * price / WAD;
  const xOut = xValue > 1000n ? xValue - 1000n : 0n;
  const minX = minus(xOut, SLIPPAGE_BPS);
  // The stock already has the most unsettled markets (MarketRegistry.MAX_ACTIVE); a new one can open once one settles.
  const stockFull = sel?.active !== undefined && x.maxActive !== undefined && sel.active >= x.maxActive;
  // No room at all (openingInfo capacity 0): with the count known, its value limit is used up; otherwise either cause.
  const full = price > 0n && capacity === 0n;
  const fullKey = sel?.active !== undefined && x.maxActive !== undefined ? "create.valueFull" : "create.full";
  const limitErr = stockFull ? t("create.stockFull", undefined, { n: x.maxActive ?? 0 }) : !price ? t("create.feed") : full ? t(fullKey)
    : lev && total !== undefined && !dolErr && !stockErr
    ? openingValue < 1000n * WAD ? t("create.minimum") : openingValue > capacity ? t("create.capacity") : "" : "";
  // Never approve a bond that was not shown: opening waits until the stake of the chosen stock is read.
  const ready = (!custom || combined <= 40) && !limitErr && minX > 0n && Boolean(sel) && lev !== null && lev > 0n && dol !== null && !dolErr && !stockErr && !coinErr
    && stake !== undefined;
  const sign = canSign(sdk);

  async function open() {
    const account = sdk.wallet.address;
    if (!ready || !account || !sel || lev === null || dol === null) return;
    const chosen = sel;
    // The bond grows with every open market of the stock: read it right before the approval, approve exactly that, and stop
    // with a clear message when it differs from the amount shown (another market of the stock opened or settled meanwhile).
    const freshStake = async () => {
      const now = await api.factory<bigint>("stakeFor", [chosen.stock]);
      if (now !== chosen.stake) {
        d.reload();
        throw new UserMessage(t("create.stakeChanged", undefined, { amount: fmt(now, 18, 2), symbol: x.coinSymbol }));
      }
      return now;
    };
    await tx.run(async () => {
      const stake = await freshStake();
      if ((await sdk.readErc20Balance(x.coin)) < stake) throw new Error("balance");
      if ((await sdk.readErc20Balance(chosen.stock)) < lev + dol) throw new Error("balance");
      const coinHandle = await sdk.resolveContract("market-coin", []);
      if (!sameAddr(coinHandle.address, x.coin)) throw new Error("not-found");
      const stockHandle = await sdk.resolveContract("listed-stock", [BigInt(chosen.index)]);
      if (!sameAddr(stockHandle.address, chosen.stock)) throw new Error("not-found");
      await tx.approveTo(coinHandle, MARKET_FACTORY, stake, account);
      await tx.approveTo(stockHandle, MARKET_FACTORY, lev + dol, account);
      // Unchanged since the approval, or createRange would pull more than was approved.
      if ((await api.factory<bigint>("stakeFor", [chosen.stock])) !== stake) {
        d.reload();
        throw new UserMessage(t("create.stakeChangedAfter", undefined, { symbol: x.coinSymbol }));
      }
      await tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "createRange",
        args: [chosen.stock, lev, dol, minX, buy, sell, custom ? commission : 0, custom ? incentive : 0, advanced ? strength : 0, fixed] });
      opened.current = await api.factory<Address>("lastCreated", [account]);
    }, () => { if (opened.current && !isZero(opened.current)) push(`/market/${opened.current}`); else d.reload(); });
  }

  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <h1 className="text-xl font-semibold">{t("create.title")}</h1>
    <p className="text-sm text-white/65">{t("create.intro")}</p>
    <WalletGate sdk={sdk} t={t} />
    {x.stocks.length === 0 ? <p className="text-sm text-white/55">{t("create.noStocks")}</p> : <>
      <Card><CardContent className="space-y-3 pt-5">
        <Field label={t("create.stock")}>
          <div className="flex flex-wrap gap-2">
            {x.stocks.map((s) => <Button key={s.stock} size="sm" variant={s.index === sel?.index ? "secondary" : "ghost"} aria-pressed={s.index === sel?.index}
              onClick={() => { setStockPick(s.index); }}>{s.symbol}</Button>)}
          </div>
        </Field>
        <div className="mt-4 space-y-3">
          <Line label={t("create.tier")}>{fmtLev(lower)} – {fmtLev(upper)}</Line>
          <label className="block text-sm">{t("create.buy")} · {fmtLev(lower)}
            <input aria-label={t("create.buy")} className="block w-full accent-[#D0FF00]" type="range" min={105} max={Math.min(195,cap-10)} step={1} value={buy} onChange={(e) => moveLower(Number(e.target.value))} />
          </label>
          <label className="block text-sm">{t("create.sell")} · {fmtLev(upper)}
            <input aria-label={t("create.sell")} className="block w-full accent-[#D0FF00]" type="range" min={115} max={cap} step={1} value={sell} onChange={(e) => moveUpper(Number(e.target.value))} />
          </label>
          <div className="flex flex-wrap gap-2">
            {["range.conservative","range.balanced","range.aggressive","range.advanced"].map(k =>
              <Button key={k} size="sm" aria-pressed={mode === k} variant={mode === k ? "secondary" : "outline"} onClick={() => setMode(k)}>{t(k)}</Button>)}
          </div>
          <Line label={t("range.mid")}>{fmtLev(target)}</Line>
          {advanced ? <>
          <label className="block text-sm">{t("range.strength")} · {strength}%
            <input aria-label={t("range.strength")} className="block w-full accent-[#D0FF00]" type="range" min={20} max={80} step={1} value={strength} onChange={(e) => setStrength(Number(e.target.value))} />
          </label>
          <Line label={t("range.buyAim")}>{fmtLev(buyTarget)}</Line>
          <Line label={t("range.sellAim")}>{fmtLev(sellTarget)}</Line>
          </> : null}
          <p className="text-xs text-white/60">{t(advanced ? "create.algorithm" : "range.explain")}</p>
        </div>
      </CardContent></Card>

      <Card><CardHeader><CardTitle>{t("create.stakeTitle")}</CardTitle></CardHeader><CardContent className="space-y-2">
        <Line label={t("create.stakeNeeded")}>{stake !== undefined ? `${fmt(stake, 18, 2)} ${x.coinSymbol}` : t("stats.na")}</Line>
        {sel?.active !== undefined ? <Line label={t("create.openCount", undefined, { symbol: sel.symbol })}>
          {x.maxActive !== undefined ? `${sel.active} / ${x.maxActive}` : sel.active}</Line> : null}
        <Line label={t("close.coinBalance", undefined, { symbol: x.coinSymbol })}>{fmt(x.coinBal, 18, 2)}</Line>
        <p className="text-xs text-white/55">{t("create.stakeAbout")}</p>
        <p className="text-xs text-white/55">{t(stake !== undefined ? "create.stakeGrows" : "create.stakeUnknown")}</p>
        {coinErr ? <Alert tone="warning">{coinErr}</Alert> : null}
      </CardContent></Card>

      <Card><CardHeader><CardTitle>{t("create.depositTitle")}</CardTitle></CardHeader><CardContent className="space-y-3">
        <Field label={t("create.levStock", undefined, { symbol: sel?.symbol ?? "" })} hint={t("field.balance", undefined, { amount: fmt(sel?.balance), symbol: sel?.symbol ?? "" })}>
          <Input inputMode="decimal" value={levText} onChange={(e) => setLevText(e.target.value)} placeholder="0.0" />
        </Field>
        <Field label={t("create.dolStock", undefined, { symbol: sel?.symbol ?? "" })} hint={maxDol > 0n ? t("create.dolHint", undefined, { max: fmt(maxDol, 18, 6), symbol: sel?.symbol ?? "" }) : undefined}>
          <Input inputMode="decimal" value={dolText} onChange={(e) => setDolText(e.target.value)} placeholder="0.0" />
        </Field>
        {maxDol > 0n ? <Button size="sm" variant="outline" onClick={() => setDolText(formatUnits(maxDol,18))}>{t("range.fill")} · {fmtLev(target)}</Button> : null}
        <p className="text-xs text-white/55">{t("create.receive")}</p>
        {dolErr ? <Alert tone="warning">{dolErr}</Alert> : null}
        {stockErr ? <Alert tone="warning">{stockErr}</Alert> : null}
        {limitErr ? <Alert tone="warning">{limitErr}</Alert> : null}
        {price > 0n ? <>
          <Line label={t("stat.price")}>{fmtUsd(price)}</Line>
          <Line label={t("create.range")}>$1,000 – {fmtUsd(capacity)}</Line>
          {lev && total !== undefined ? <>
            <Line label={t("create.seed")}>{fmtUsd(openingValue)}</Line>
            <Line label={t("create.preview")}>{fmt(xOut)} xSTOCK + {fmt(sValue)} sUSD</Line>
            <Line label={t("create.start")}>{fmtLev(total * WAD / lev)}</Line>
          </> : null}
        </> : null}
        <p className="text-xs text-white/60">{t("create.rewards")}</p>
      </CardContent></Card>

      <Card><CardHeader><CardTitle>{t("create.strategy")}</CardTitle></CardHeader>
        <CardContent className="space-y-3">
          <div className="flex gap-2">
            <Button size="sm" aria-pressed={!custom} variant={!custom ? "secondary" : "ghost"} onClick={() => setCustom(false)}>{t("create.standard")}</Button>
            <Button size="sm" aria-pressed={custom} variant={custom ? "secondary" : "ghost"} onClick={() => setCustom(true)}>{t("create.custom")}</Button>
          </div>
          {custom ? <>
            <RatePicker label={t("create.commission")} options={FEE_OPTIONS} value={commission} onPick={setCommission} format={fmtBpsPct} />
            <RatePicker label={t("fee.staker")} options={STAKE_OPTIONS} value={incentive} onPick={setIncentive} format={fmtBpsPct} />
            <Line label={t("fee.platform")}>{fmtBpsPct(10)}</Line>
            <TotalFee t={t} total={combined} incentive={incentive} onPick={setIncentive} />
            {combined > 40 ? <Alert tone="warning">{t("fee.bounds")}</Alert> : null}
            <Line label={t("create.earn")}>{fmtUsd(BigInt(commission) * 100n * WAD)}</Line>
            <p className="text-xs text-white/60">{t("create.split")}</p>
          </> : <p className="text-xs text-white/60">{t("create.standardInfo")}</p>}
          {price > 0n ? <Line label={t("create.effective")}>{fmtLev(lower)} / {fmtLev(target)} / {fmtLev(upper)}</Line> : null}
          <Line label={t("create.fees")}>{fmtBpsPct(custom ? combined : x.mint[0] + x.mint[1])} / {fmtBpsPct(custom ? combined : x.redeem[0] + x.redeem[1])}</Line>
        </CardContent>
      </Card>

      <Backtest api={api} sdk={sdk} t={t} locale={locale} stock={sel} inputs={{ buy, sell, mode, strength, ceiling, lev, dol,
        exitFeeBps: BigInt(custom ? combined : x.redeem[0] + x.redeem[1]) }} />

      <Card><CardContent className="space-y-3 pt-5">
        <div className="rounded-md border border-white/10 p-3">
          <Line label={t("create.reviewLock")}>{stake !== undefined ? `${fmt(stake, 18, 2)} ${x.coinSymbol}` : t("stats.na")}</Line>
          <Line label={t("create.reviewDeposit")}>{total !== undefined ? `${fmt(total)} ${sel?.symbol ?? ""}` : "-"}</Line>
          <Line label={t("confirm.spender")}><span className="inline-flex items-center gap-1">{short(MARKET_FACTORY)}<CopyButton value={MARKET_FACTORY} /></span></Line>
        </div>
        <Button className="w-full" loading={tx.busy} disabled={tx.busy || !sign || !ready} onClick={() => { void open(); }}>{t("create.open")}</Button>
        <TxNote tx={tx.tx} t={t} />
      </CardContent></Card>
    </>}
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/me`: positions in every market (all registry pages, see useMarketList), markets I opened, settlement claims,
// commissions and rebates, MORE membership and presale lots
// ---------------------------------------------------------------------------------------------
interface MyItem { acct: AccountView; xSymbol: string }
interface MyRow extends MyItem { row: MarketRow }
interface MineExtra { coin: CoinData; owed: bigint; stakeSymbol: string }

/** Anything of the account in this market: tokens, stake or pending rewards. */
const holds = (a: AccountView) => a.leverageBalance > 0n || a.stake > 0n || a.dollarBalance > 0n
  || a.pendingReward > 0n || a.pendingStock > 0n || a.pendingExtra > 0n;

/** The account's position in one market; the leveraged token's symbol is read only when the account holds something. */
async function loadMyItem(api: Api, sdk: Sdk, me: Address, row: MarketRow): Promise<MyItem> {
  const acct = await api.lens<AccountView>("accountView", [row.pool, me]);
  if (!holds(acct)) return { acct, xSymbol: "" };
  const xh = await sdk.resolveContract("leverage-token", [row.pool]);
  return { acct, xSymbol: await api.symbolOf(xh.address) };
}

async function loadMineExtra(api: Api, sdk: Sdk, me: Address): Promise<MineExtra> {
  const stakeCoin = await api.factory<Address>("coin");
  const [owed, stakeSymbol, coin] = await Promise.all([
    api.factory<bigint>("owed", [me]), api.symbolOf(stakeCoin), loadCoin(api, sdk, me).catch((): CoinData => ({})),
  ]);
  return { coin, owed, stakeSymbol };
}

// Reads every stock of the loaded markets, including settled markets and markets now held by a successor.
function CreatorFees({ sdk, me, rows, done, t }: { sdk: Sdk; me: Address; rows: MarketRow[]; done: boolean; t: T }) {
  const tx = useTx(sdk, t);
  const assets = new Map(rows.map((row) => [row.view.stock, row.symbol] as const));
  const fees = useLoad(async () => Promise.all([...assets].map(async ([stock, symbol]) => ({
    stock, symbol, amount: await sdk.readContract<bigint>({
      address: REVENUE, abi: revenueAbi, functionName: "claimable", args: [me, stock],
    }),
  }))), [me, [...assets.keys()].join(",")], REFRESH_MS);
  const payable = (fees.data ?? []).filter((item) => item.amount > 0n);
  return <Card><CardHeader><CardTitle>{t("me.fees")}</CardTitle></CardHeader>
    <CardContent className="space-y-2">
      {fees.error ? <LoadError error={fees.error} onRetry={fees.reload} t={t} /> : null}
      {fees.loading && !fees.data ? <Skeleton /> : null}
      {done && fees.data && !payable.length ? <p className="text-sm text-white/55">{t("me.noFees")}</p> : null}
      {payable.map(({ stock, symbol, amount }) => <div key={stock} className="flex items-center justify-between gap-2">
        <span>{formatUnits(amount, 18)} {symbol}</span>
        <Button size="sm" variant="secondary" loading={tx.busy} disabled={tx.busy || !canSign(sdk)}
          onClick={() => { void tx.run(() => tx.send({ address: REVENUE, abi: revenueAbi, functionName: "claim", args: [stock] }), fees.reload); }}>
          {t("me.claimFees")}
        </Button>
      </div>)}
      <TxNote tx={tx.tx} t={t} />
    </CardContent>
  </Card>;
}

// ---------------------------------------------------------------------------------------------
// MORE membership (RevenueDistributor): stake MORE for a platform-fee discount paid as stock rebates
// ---------------------------------------------------------------------------------------------
/** Discount tiers: [whole MORE staked, percent]. They mirror RevenueDistributor.discountPercent, which has no view of its
 * table, so they cannot be read from the chain; the card's own percent is always read from the contract. */
const MEMBER_TIERS: readonly (readonly [number, number])[] = [[10_000, 5], [50_000, 10], [100_000, 15], [500_000, 20], [1_000_000, 30], [5_000_000, 40]];
const tierAmount = (n: number) => (n >= 1_000_000 ? `${n / 1_000_000}M` : `${n / 1_000}K`);

/** Whether the Treasury names this revenue contract (stakeMore and every rebate need it); undefined when unreadable. */
async function revenueActive(api: Api, sdk: Sdk): Promise<boolean | undefined> {
  try {
    const h = await sdk.resolveContract("revenue-treasury", []);
    return sameAddr(await api.at<Address>(h, treasuryAbi, "revenueDistributor"), REVENUE);
  } catch {
    return undefined;
  }
}

function Membership({ sdk, api, me, t, locale }: { sdk: Sdk; api: Api; me: Address; t: T; locale: string }) {
  const tx = useTx(sdk,t);
  const [text, setText] = useState("");
  const data = useLoad(async () => {
    const coin = await sdk.resolveContract("market-coin", []);
    const [[amount, eligible], percent, wallet, active] = await Promise.all([
      sdk.readContract<readonly [bigint,bigint]>({ address: REVENUE, abi: revenueAbi, functionName: "membership", args: [me] }),
      sdk.readContract<number>({ address: REVENUE, abi: revenueAbi, functionName: "discountPercent", args: [me] }),
      sdk.readErc20Balance(coin.address),
      revenueActive(api, sdk),
    ]);
    return { amount, eligible, percent, wallet, coin, active };
  }, [me], REFRESH_MS);
  const x = data.data;
  const n = parseAmount(text) ?? 0n;
  async function change(add: boolean) {
    if (!x || !n) return;
    await tx.run(async () => {
      if (add) await tx.approveTo(x.coin, REVENUE, n, me);
      await tx.send({ address: REVENUE, abi: revenueAbi, functionName: add ? "stakeMore" : "unstakeMore", args: [n] });
    }, () => { setText(""); data.reload(); });
  }
  if (data.error) return <LoadError error={data.error} onRetry={data.reload} t={t} />;
  if (!x) return <Skeleton />;
  const disabled = !canSign(sdk) || tx.busy || !n;
  return <Card><CardHeader><CardTitle>{t("member.title")}</CardTitle></CardHeader>
    <CardContent className="space-y-3">
      <Line label={t("member.status")}>{x.active === undefined ? t("member.unknown") : x.active ? t("member.active") : t("member.inactive")}</Line>
      {x.active === false ? <Alert tone="warning">{t("member.inactiveNote")}</Alert> : null}
      <Line label={t("member.staked")}>{fmt(x.amount)} MORE</Line>
      <Line label={t("member.percent")}>{x.percent}%</Line>
      {x.eligible > nowSec() ? <Line label={t("member.at")}>{fmtDate(x.eligible,locale)}</Line> : null}
      <p className="text-xs text-white/60">{t("member.rules")}</p>
      <p className="text-xs text-white/60">{t("member.activeOnly")}</p>
      <Line label={t("member.tiers")}>{MEMBER_TIERS.map(([amount, pct]) => `${tierAmount(amount)} · ${pct}%`).join(" / ")}</Line>
      <Field label="MORE" hint={t("field.balance",undefined,{ amount: fmt(x.wallet), symbol: "MORE" })}>
        <Input inputMode="decimal" value={text} placeholder="10000" onChange={(e) => setText(e.target.value)} />
      </Field>
      <div className="flex flex-wrap gap-2">
        <Button disabled={disabled || n > x.wallet || x.active === false} onClick={() => { void change(true); }}>{t("member.add")}</Button>
        <Button variant="outline" disabled={disabled || n > x.amount} onClick={() => { void change(false); }}>{t("member.remove")}</Button>
      </div>
      <TxNote tx={tx.tx} t={t} />
    </CardContent>
  </Card>;
}

function MyPositions({ sdk, api, t, locale, push }: { sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const markets = useMarketList(api, me ? `me:${me}` : undefined, (row) => loadMyItem(api, sdk, me ?? zeroAddress, row));
  const extra = useLoad(async () => (me ? loadMineExtra(api, sdk, me) : undefined), [me], REFRESH_MS * 2);
  const rows: MyRow[] = (markets.list?.entries ?? []).map((e) => ({ row: e.row, ...e.item }));
  const heldAll = rows.filter((x) => holds(x.acct));
  const openedAll = rows.filter((x) => me && x.row.state !== MState.Settled && x.row.info.state !== MState.None && sameAddr(x.row.info.creator, me));
  // Deposit probes only for the markets listed here (their state chips).
  const probed = useProbes(api, [...heldAll, ...openedAll].map((x) => x.row));
  const probedRow = (r: MarketRow) => probed.find((p) => p.pool === r.pool) ?? r;
  const held = heldAll.map((x) => ({ ...x, row: probedRow(x.row) }));
  const opened = openedAll.map((x) => ({ ...x, row: probedRow(x.row) }));
  const coin = extra.data?.coin;
  const sym = coin?.symbol ?? t("coin.name");
  const stakeSym = extra.data?.stakeSymbol ?? sym;
  const owed = extra.data?.owed ?? 0n;
  const reload = () => { markets.reload(); extra.reload(); };
  const loaded = Boolean(markets.list);
  // "None" is shown only once every market page has been read.
  const none = markets.done ? <p className="text-sm text-white/55">{t("me.none")}</p> : null;
  return <div className="space-y-4">
    <h1 className="text-xl font-semibold">{t("nav.me")}</h1>
    <WalletGate sdk={sdk} t={t} />
    {me && markets.error && !rows.length ? <LoadError error={markets.error} onRetry={markets.reload} t={t} /> : null}
    {me && !loaded && !markets.error ? <Skeleton /> : null}
    {me && loaded ? <>
      <ListStatus s={markets} t={t} />
      <Card><CardHeader><CardTitle>{t("me.markets")}</CardTitle></CardHeader><CardContent className="space-y-2">
        {held.length ? held.map((x) => <div key={x.row.pool} className="space-y-2">
          <button type="button" onClick={() => push(`/market/${x.row.pool}`)}
            className="w-full rounded-md border border-white/10 p-3 text-left hover:border-[#D0FF00]/60">
            <div className="flex flex-wrap items-center gap-2">
              <span className="font-semibold">{x.row.symbol}</span><StatusBadge>{bandLabel(x.row.view)}</StatusBadge> {short(x.row.pool)} <StateChip row={x.row} t={t} />
            </div>
            {x.row.state === MState.Closing ? <div className="py-1"><ClosingSummary info={x.row.info} t={t} locale={locale} /></div> : null}
            <Line label={t("me.tokens", undefined, { symbol: x.xSymbol })}>{fmt(x.acct.leverageBalance)}{x.row.state === MState.Settled ? "" : ` · ${fmtUsd(x.acct.leverageValueUsd)}`}</Line>
            <Line label={t("me.staked")}>{fmt(x.acct.stake)}</Line>
            <Line label={t("me.walletSusd")}>{fmt(x.acct.dollarBalance)}</Line>
            <Line label={t("me.pending")}>
              {fmt(x.acct.pendingReward)} sUSD · {fmt(x.acct.pendingStock)} {x.row.symbol} · {fmt(x.acct.pendingExtra)} {sym}
            </Line>
          </button>
          {x.row.state === MState.Settled ? <SettlementPanel sdk={sdk} api={api} t={t} locale={locale} pool={x.row.pool} row={x.row} onDone={reload} /> : null}
        </div>) : none}
      </CardContent></Card>
    </> : null}
    {me ? <Membership key={"stake"+me} sdk={sdk} api={api} me={me} t={t} locale={locale} /> : null}
    {me && loaded ? <CreatorFees key={me} sdk={sdk} me={me} rows={rows.map((x) => x.row)} done={markets.done} t={t} /> : null}
    {me ? <Card data-me="opened"><CardHeader><CardTitle>{t("me.opened")}</CardTitle></CardHeader><CardContent className="space-y-2">
      <div className="flex flex-wrap gap-2">
        <Button size="sm" variant="outline" onClick={() => push(`/creator/${me}`)}>{t("creator.mine")}</Button>
        <Button size="sm" variant="outline" onClick={() => push("/profile")}>{t("profile.edit")}</Button>
      </div>
      {loaded ? opened.length ? opened.map((x) => <button type="button" key={x.row.pool} onClick={() => push(`/market/${x.row.pool}`)}
        className="w-full rounded-md border border-white/10 p-3 text-left hover:border-[#D0FF00]/60">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-semibold">{x.row.symbol}</span><StatusBadge>{bandLabel(x.row.view)}</StatusBadge> {short(x.row.pool)} <StateChip row={x.row} t={t} />
        </div>
        <Line label={t("close.locked")}>{fmt(x.row.info.stake, 18, 2)} {stakeSym}</Line>
      </button>) : none : markets.error ? <LoadError error={markets.error} onRetry={markets.reload} t={t} /> : <Skeleton />}
      {owed > 0n ? <div className="space-y-2 rounded-md border border-white/10 p-3">
        <Line label={t("me.owed")}>{fmt(owed, 18, 2)} {stakeSym}</Line>
        <p className="text-xs text-white/55">{t("me.owedAbout")}</p>
        <Button size="sm" variant="secondary" loading={tx.busy} disabled={tx.busy || !canSign(sdk)}
          onClick={() => { void tx.run(() => tx.send({ address: MARKET_FACTORY, abi: marketFactoryAbi, functionName: "withdrawOwed", args: [] }), reload); }}>
          {t("me.withdrawOwed")}
        </Button>
        <TxNote tx={tx.tx} t={t} />
      </div> : null}
    </CardContent></Card> : null}
    {me ? <Card><CardHeader><CardTitle>{t("me.lots")}</CardTitle></CardHeader><CardContent className="space-y-1">
      {extra.error && !extra.data ? <LoadError error={extra.error} onRetry={extra.reload} t={t} /> : null}
      {!extra.data && !extra.error ? <Skeleton /> : null}
      {extra.data ? coin?.mine && coin.mine.lots > 0n ? <>
        <Line label={t("coin.myLots")}>{coin.mine.lots.toString()}</Line>
        <Line label={t("coin.claimable")}>{fmt(coin.mine.claimable)} {sym}</Line>
        <Line label={t("coin.refundable")}>{fmt(coin.mine.refundable)} BNB</Line>
        <Button size="sm" variant="secondary" onClick={() => push("/coin")}>{t("coin.open")}</Button>
      </> : <p className="text-sm text-white/55">{t("me.none")}</p> : null}
    </CardContent></Card> : null}
  </div>;
}

// ---------------------------------------------------------------------------------------------
// Market branding, editor: `/market/<pool>/branding`. Only the market's current factory creator may publish, and not
// after settlement (the contract checks both). Images are uploaded with sdk.uploadImage when the creator presses
// Upload; the two texts are uploaded with sdk.uploadText when the creator presses Publish on the preview. Every field
// is checked here with the rules of IMarketBranding.validate, plus file type and size limits; setBranding is simulated
// before the wallet opens, so the contract's own check runs too. Nothing is uploaded on page load.
// ---------------------------------------------------------------------------------------------
/** IMarketBranding limits: MAX_NAME_BYTES, the CID length range, MAX_LINKS, the link length range, MAX_RISK. */
const BRAND = { name: 48, cidMin: 32, cidMax: 100, links: 4, linkMin: 9, linkMax: 128, risk: 5 } as const;
/** What sdk.uploadImage accepts: PNG, JPEG, GIF or WebP up to 3 MiB. */
const BRAND_IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"];
const BRAND_IMAGE_BYTES = 3 * 1024 * 1024;
/** UI limits of the two texts in UTF-8 bytes (uploads allow far more; these keep the texts readable on a phone). */
const BRAND_TEXT_BYTES = { description: 2_000, strategy: 4_000 } as const;
type BrandTextKey = keyof typeof BRAND_TEXT_BYTES;

function utf8Bytes(text: string): number {
  let n = 0;
  for (const ch of text) { const c = ch.codePointAt(0) ?? 0; n += c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4; }
  return n;
}
/** A name character MarketBranding._forbidden rejects (exactly its list: C0, DEL and C1 controls, soft hyphen, combining
 * grapheme joiner, Arabic letter mark, Hangul and Mongolian fillers, zero-width, direction and format marks, line and paragraph
 * separators, interlinear annotation, tag characters), or a lone surrogate (not valid UTF-8). */
function badNameChar(c: number) {
  return c < 0x20 || (c >= 0x7f && c <= 0x9f) || c === 0xad || c === 0x34f || c === 0x61c || c === 0x115f || c === 0x1160 || c === 0x180e
    || (c >= 0x200b && c <= 0x200f) || (c >= 0x2028 && c <= 0x202e) || (c >= 0x2060 && c <= 0x206f) || c === 0x3164 || c === 0xfeff
    || c === 0xffa0 || (c >= 0xfff9 && c <= 0xfffb) || (c >= 0xe0000 && c <= 0xe007f) || (c >= 0xd800 && c <= 0xdfff);
}
/** Errors of IMarketBranding.validate: a draft the contract refuses (checked before any text is uploaded). */
const BRAND_REFUSALS = new Set(["BadName", "BadCid", "BadLink", "TooManyLinks", "BadRisk"]);
const cidOk = (cid: string) => cid === "" || (/^[A-Za-z0-9]+$/.test(cid) && cid.length >= BRAND.cidMin && cid.length <= BRAND.cidMax);
const LINK_BANNED = "\"'<>\\`";
/** A link IMarketBranding accepts; stricter in one way: it must parse as an https URL without a user name or password,
 * because ExternalLink opens nothing else. */
function linkOk(u: string) {
  if (u.length < BRAND.linkMin || u.length > BRAND.linkMax || !u.startsWith("https://")) return false;
  for (const ch of u) { const c = ch.charCodeAt(0); if (c < 0x21 || c > 0x7e || LINK_BANNED.includes(ch)) return false; }
  try { const url = new URL(u); return url.protocol === "https:" && !url.username && !url.password && url.hostname !== ""; } catch { return false; }
}
type BrandIssues = Partial<Record<"name" | "logo" | "banner" | BrandTextKey | "links" | "risk", string>>;
/** i18n keys of what validate() (or the UI limits) would reject, by field. `texts` are the drafts of the two texts. */
function brandIssues(b: Branding, texts: Record<BrandTextKey, string>): BrandIssues {
  const out: BrandIssues = {};
  if (utf8Bytes(b.name) > BRAND.name) out.name = "brand.nameLong";
  else if ([...b.name].some((ch) => badNameChar(ch.codePointAt(0) ?? 0))) out.name = "brand.nameChars";
  if (!cidOk(b.logo)) out.logo = "err.badCid";
  if (!cidOk(b.banner)) out.banner = "err.badCid";
  for (const k of ["description", "strategy"] as const) {
    if (utf8Bytes(texts[k]) > BRAND_TEXT_BYTES[k]) out[k] = "brand.textLong";
    else if (!cidOk(b[k])) out[k] = "err.badCid";
  }
  if (b.links.length > BRAND.links) out.links = "err.tooManyLinks";
  else if (b.links.some((u) => !linkOk(u))) out.links = "brand.linkBad";
  if (!Number.isInteger(b.risk) || b.risk < 0 || b.risk > BRAND.risk) out.risk = "err.badRisk";
  return out;
}
/** i18n key of an image file the upload would refuse (type or size), or "". */
function imageFileIssue(file: File) {
  if (!BRAND_IMAGE_TYPES.includes(file.type)) return "brand.upType";
  if (file.size === 0) return "brand.upEmpty";
  return file.size > BRAND_IMAGE_BYTES ? "brand.upTooLarge" : "";
}
/** i18n key for a failed sdk.uploadImage / uploadText (MediaUploadError.code). */
function uploadErrorKey(e: unknown) {
  const code = typeof e === "object" && e !== null && "code" in e ? String((e as { code: unknown }).code) : "";
  if (code === "UPLOAD_TOO_LARGE") return "brand.upTooLarge";
  if (code === "UPLOAD_UNSUPPORTED_TYPE" || code === "UPLOAD_INVALID_IMAGE") return "brand.upType";
  if (code === "UPLOAD_RATE_LIMITED") return "brand.upRate";
  if (code === "UPLOAD_NOT_CONFIGURED") return "brand.upUnavailable";
  return "brand.upFailed";
}

/** An image field: the CID in the draft, a chosen file waiting for Upload, its upload state and the error key. */
interface ImageDraft { cid: string; file?: File; uploading: boolean; error: string }
/** A text field: the draft, the CID of the published (or last uploaded) text, that text when known, and whether the
 * creator typed. An untouched text keeps its CID even when it could not be read. */
interface TextDraft { text: string; cid: string; base?: string; touched: boolean; reading: boolean; readFailed: boolean }
const NO_IMAGE: ImageDraft = { cid: "", uploading: false, error: "" };
const NO_TEXT: TextDraft = { text: "", cid: "", touched: false, reading: false, readFailed: false };
/** The two text fields: key, label and placeholder. */
const TEXT_FIELDS: readonly (readonly [BrandTextKey, string, string])[] = [
  ["description", "brand.description", "brand.descriptionPlaceholder"], ["strategy", "brand.strategy", "brand.strategyPlaceholder"],
];

function ImagePicker({ label, alt, img, wide, busy, upKey, removeKey, onFile, onUpload, onRemove, t }: {
  label: string; alt: string; img: ImageDraft; wide: boolean; busy: boolean; upKey: string; removeKey: string;
  onFile: (file?: File) => void; onUpload: () => void; onRemove: () => void; t: T;
}) {
  return <div className="min-w-0 space-y-2">
    <div className="text-xs text-white/60">{label}</div>
    {img.cid ? <BrandImage cid={img.cid} alt={alt} className={wide ? "aspect-[3/1] w-full rounded-md" : "h-16 w-16 rounded-md"} tile /> : null}
    <input type="file" aria-label={label} accept={BRAND_IMAGE_TYPES.join(",")} onChange={(e) => onFile(e.target.files?.[0])}
      className="block w-full min-w-0 text-xs text-white/70 file:mr-3 file:rounded-md file:border-0 file:bg-white/10 file:px-3 file:py-2 file:text-white" />
    <p className="text-xs text-white/45">{t("brand.imageHint")}</p>
    <p className="text-xs text-white/45" data-media-note>{t("media.publicNote")}</p>
    {img.error ? <p role="alert" className="text-xs text-[#ffb4a8]">{t(img.error)}</p> : null}
    <div className="flex flex-wrap gap-2">
      <Button size="sm" variant="secondary" loading={img.uploading} disabled={!img.file || img.uploading || busy} onClick={onUpload}>
        <Upload className="h-3 w-3" />{t(upKey)}</Button>
      {img.cid ? <Button size="sm" variant="ghost" disabled={busy} onClick={onRemove}>{t(removeKey)}</Button> : null}
    </div>
    {img.uploading ? <p className="text-xs text-white/55" role="status">{t("brand.uploading")}</p> : null}
  </div>;
}

function BrandEditor({ sdk, api, t, locale, push, pool }: { sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void; pool: Address }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  // The market, and the protocol facts the preview shows next to the draft (xSTOCK symbol, creator fee part).
  const d = useLoad(async () => {
    const known = await api.registry<Address>("poolOf", [pool]);
    if (!sameAddr(known, pool)) throw new Error("not-found");
    const row = await loadRow(api, pool);
    return { row, facts: (await loadCardFacts(api, sdk, [row])).get(pool.toLowerCase()) };
  }, [pool], REFRESH_MS * 2);
  const rec = useLoad(() => loadBrandRecord(api, pool), [pool], REFRESH_MS * 2);
  // Nothing is uploaded or written unless the branding contract is known to answer to this app's MarketFactory: a contract
  // that answers to another factory, or that cannot be read (placeholder, no code, RPC failure), gets no editor.
  const usable = useLoad(() => brandingUsable(api), []);
  const [step, setStep] = useState<"edit" | "preview">("edit");
  const [name, setName] = useState("");
  const [logo, setLogo] = useState<ImageDraft>(NO_IMAGE);
  const [banner, setBanner] = useState<ImageDraft>(NO_IMAGE);
  const [texts, setTexts] = useState<Record<BrandTextKey, TextDraft>>({ description: NO_TEXT, strategy: NO_TEXT });
  const [links, setLinks] = useState(["", "", "", ""]);
  const [risk, setRisk] = useState(0);
  const [uploading, setUploading] = useState(false);
  const [uploadErr, setUploadErr] = useState("");
  const filled = useRef(false);
  const r = rec.data;
  const mine = Boolean(r && me && r.version > 0 && r.current && sameAddr(r.author, me));

  // Start from the creator's own current record, once; a record of a previous creator is never copied in.
  useEffect(() => {
    if (filled.current || rec.loading || !me) return;
    filled.current = true;
    if (!r || !mine) return;
    const b = r.branding;
    setName(b.name); setRisk(b.risk);
    setLogo({ ...NO_IMAGE, cid: b.logo }); setBanner({ ...NO_IMAGE, cid: b.banner });
    setLinks([0, 1, 2, 3].map((i) => b.links[i] ?? ""));
    for (const k of ["description", "strategy"] as const) {
      const cid = b[k];
      if (!cid) continue;
      setTexts((prev) => ({ ...prev, [k]: { ...NO_TEXT, cid, reading: true } }));
      sdk.readIpfsText(cid).then(
        (text) => setTexts((prev) => prev[k].cid !== cid || prev[k].touched ? prev : { ...prev, [k]: { ...prev[k], text, base: text, reading: false } }),
        () => setTexts((prev) => prev[k].cid !== cid ? prev : { ...prev, [k]: { ...prev[k], reading: false, readFailed: true } }),
      );
    }
  }, [rec.loading, r, mine, me, sdk]);

  const draftText = (k: BrandTextKey) => texts[k].touched || texts[k].base !== undefined ? texts[k].text : "";
  const usedLinks = links.map((u) => u.trim()).filter(Boolean);
  const draft: Branding = { name: name.trim(), logo: logo.cid, banner: banner.cid, description: texts.description.touched && !texts.description.text ? "" : texts.description.cid,
    strategy: texts.strategy.touched && !texts.strategy.text ? "" : texts.strategy.cid, links: usedLinks, risk };
  const issues = brandIssues(draft, { description: draftText("description"), strategy: draftText("strategy") });
  const textPresent = (k: BrandTextKey) => (texts[k].touched ? texts[k].text !== "" : texts[k].cid !== "");
  const hasContent = Boolean(draft.name || draft.logo || draft.banner || textPresent("description") || textPresent("strategy") || draft.links.length || draft.risk);
  const imagesBusy = logo.uploading || banner.uploading;
  const busy = tx.busy || uploading || imagesBusy;

  function chooseFile(set: (f: (p: ImageDraft) => ImageDraft) => void, file?: File) {
    if (!file) { set((p) => ({ ...p, file: undefined, error: "" })); return; }
    const problem = imageFileIssue(file);
    set((p) => ({ ...p, file: problem ? undefined : file, error: problem }));
  }
  async function uploadImg(img: ImageDraft, set: (f: (p: ImageDraft) => ImageDraft) => void) {
    const file = img.file;
    if (!file || img.uploading) return;
    set((p) => ({ ...p, uploading: true, error: "" }));
    try {
      const res = await sdk.uploadImage(file);
      set((p) => ({ ...p, cid: res.cid, file: undefined, uploading: false }));
    } catch (e) {
      set((p) => ({ ...p, uploading: false, error: uploadErrorKey(e) }));
    }
  }
  /** The CID to publish for a text: kept when untouched or unchanged, "" when emptied, otherwise a new upload. */
  async function ensureText(k: BrandTextKey): Promise<string> {
    const x = texts[k];
    if (!x.touched) return x.cid;
    if (!x.text) return "";
    if (x.base !== undefined && x.text === x.base) return x.cid;
    const res = await sdk.uploadText(x.text);
    setTexts((prev) => (prev[k].text === x.text ? { ...prev, [k]: { ...prev[k], cid: res.cid, base: x.text } } : prev));
    return res.cid;
  }
  /** Checks that must pass before anything is uploaded (uploads are permanent): the wallet still runs the market, which is not
   * settled, and the contract's validate() accepts the draft (new texts are sent as empty here; their CIDs are checked by the
   * setBranding simulation). Returns the message to show, or "" to go on. A validate() read that fails without a refusal
   * does not block: the simulation still runs the same check. */
  async function precheck(account: Address): Promise<string> {
    const info = await api.factory<FactoryMarket>("marketInfo", [pool]).catch(() => undefined);
    if (!info) return t("brand.checkFailed");
    if (info.state === MState.None || info.state === MState.Settled || !sameAddr(info.creator, account)) {
      d.reload(); rec.reload();
      return t("brand.onlyCreator");
    }
    const sent = (k: BrandTextKey) => (texts[k].touched ? "" : draft[k]);
    const refused = await api.branding<undefined>("validate", [{ ...draft, links: [...draft.links], description: sent("description"),
      strategy: sent("strategy") }]).then(() => undefined, (e: unknown) => revertName(e));
    return refused && BRAND_REFUSALS.has(refused) ? t("tx.failed", undefined, { reason: t(ERROR_KEYS[refused]) }) : "";
  }
  async function publish() {
    if (!me || busy || Object.keys(issues).length) return;
    setUploadErr("");
    tx.reset();
    setUploading(true);
    let description: string, strategy: string;
    try {
      const stop = await precheck(me);
      if (stop) { tx.setTx({ phase: "failed", message: stop }); return; }
      description = await ensureText("description");
      strategy = await ensureText("strategy");
    } catch (e) {
      setUploadErr(uploadErrorKey(e));
      return;
    } finally {
      setUploading(false);
    }
    const branding = { ...draft, description, strategy, links: [...draft.links] };
    await tx.run(() => tx.send({ address: BRANDING, abi: brandingAbi, functionName: "setBranding", args: [pool, branding] }),
      () => { setStep("edit"); rec.reload(); });
  }
  async function clear() {
    await tx.run(() => tx.send({ address: BRANDING, abi: brandingAbi, functionName: "clearBranding", args: [pool] }), () => {
      setName(""); setRisk(0); setLogo(NO_IMAGE); setBanner(NO_IMAGE); setLinks(["", "", "", ""]);
      setTexts({ description: NO_TEXT, strategy: NO_TEXT }); setStep("edit"); rec.reload();
    });
  }
  const setText = (k: BrandTextKey, text: string) => setTexts((prev) => ({ ...prev, [k]: { ...prev[k], text, touched: true } }));
  const back = <BackLink t={t} push={push} to={`/market/${pool}`} label="back.market" />;

  if (d.error && !d.data) return <div className="space-y-4">{back}<LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data) return <div className="space-y-4">{back}<Skeleton /></div>;
  const { row, facts } = d.data;
  const isCreator = Boolean(me && row.info.state !== MState.None && sameAddr(me, row.info.creator));
  const settled = row.state === MState.Settled;
  const sign = canSign(sdk);
  const textHint = (k: BrandTextKey) => t("brand.bytes", undefined, { n: utf8Bytes(texts[k].text), max: BRAND_TEXT_BYTES[k] });

  return <div className="space-y-4">
    {back}
    <h1 className="text-xl font-semibold">{t("brand.title")}</h1>
    <div className="flex flex-wrap items-center gap-2 text-sm text-white/70">
      <span className="font-semibold text-white">{row.symbol}</span><StatusBadge>{bandLabel(row.view)}</StatusBadge><StateChip row={row} t={t} />
    </div>
    <PoolAddress pool={pool} t={t} />
    <p className="text-sm text-white/65">{t("brand.intro")}</p>
    <WalletGate sdk={sdk} t={t} />
    {!isCreator ? <Alert tone="warning">{t("brand.onlyCreator")}</Alert>
      : usable.data === false ? <Alert tone="warning">{t("brand.unavailable")}</Alert>
      : usable.data === undefined && usable.error ? <Alert tone="warning">
        <div className="flex flex-wrap items-center gap-3"><span>{t("brand.unreadable")}</span>
          <Button size="sm" variant="secondary" onClick={usable.reload}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button></div>
      </Alert>
      : usable.data === undefined ? <Skeleton />
      // After settlement the record stays shown; its creator can no longer edit it but can still remove it.
      : settled ? <div className="space-y-3">
        <Alert tone="warning">{t("brand.settled")}</Alert>
        {mine && r && brandHasContent(r.branding) ? <Button variant="outline" loading={tx.busy} disabled={busy || !sign}
          onClick={() => { void clear(); }}>{t("brand.clear")}</Button> : null}
      </div> : <>
      {rec.error ? <Alert tone="warning">{t("brand.readFailed")}</Alert> : null}
      {r?.hidden ? <Alert tone="warning">{t("brand.hiddenNote")}</Alert> : null}
      {r && r.version > 0 && !sameAddr(r.author, me) ? <Alert tone="info">{t("brand.oldNote")}</Alert> : null}

      {step === "edit" ? <Card><CardContent className="space-y-4 pt-5">
        <Field label={t("brand.name")} hint={t("brand.bytes", undefined, { n: utf8Bytes(name.trim()), max: BRAND.name })}>
          <Input data-brand-field="name" value={name} placeholder={t("brand.namePlaceholder")} onChange={(e) => setName(e.target.value)} />
        </Field>
        {issues.name ? <p role="alert" className="text-xs text-[#ffb4a8]">{t(issues.name)}</p> : null}
        <div className="grid gap-4 md:grid-cols-2">
          <ImagePicker label={t("brand.logo")} alt={t("brand.logoAlt")} img={logo} wide={false} busy={busy} upKey="brand.uploadLogo" removeKey="brand.removeLogo" t={t}
            onFile={(f) => chooseFile(setLogo, f)} onUpload={() => { void uploadImg(logo, setLogo); }} onRemove={() => setLogo(NO_IMAGE)} />
          <ImagePicker label={t("brand.banner")} alt={t("brand.bannerAlt")} img={banner} wide busy={busy} upKey="brand.uploadBanner" removeKey="brand.removeBanner" t={t}
            onFile={(f) => chooseFile(setBanner, f)} onUpload={() => { void uploadImg(banner, setBanner); }} onRemove={() => setBanner(NO_IMAGE)} />
        </div>
        {TEXT_FIELDS.map(([k, label, placeholder]) => <div key={k} className="space-y-1">
          <Field label={t(label)} hint={textHint(k)}>
            <textarea data-brand-field={k} rows={k === "description" ? 4 : 6} value={texts[k].text} onChange={(e) => setText(k, e.target.value)}
              placeholder={t(placeholder)}
              className="block w-full min-w-0 rounded-md border border-white/15 bg-black/40 p-3 text-sm text-white placeholder:text-white/35 focus:border-[#D0FF00]/60 focus:outline-none" />
          </Field>
          {texts[k].reading ? <p className="text-xs text-white/55" role="status">{t("brand.textReading")}</p> : null}
          {texts[k].readFailed && !texts[k].touched ? <p className="text-xs text-white/55">{t("brand.textReadFailed")}</p> : null}
          {issues[k] ? <p role="alert" className="text-xs text-[#ffb4a8]">{t(issues[k] ?? "")}</p> : null}
        </div>)}
        <div className="space-y-2">
          <div className="text-xs text-white/60">{t("brand.links")}</div>
          {links.map((u, i) => <div key={i} className="space-y-1">
            <Input data-brand-field="link" aria-label={t("brand.linkN", undefined, { n: i + 1 })} inputMode="url" placeholder="https://" value={u}
              onChange={(e) => setLinks((prev) => prev.map((x, k) => (k === i ? e.target.value : x)))} />
            {u.trim() && !linkOk(u.trim()) ? <p role="alert" className="text-xs text-[#ffb4a8]">{t("brand.linkBad")}</p> : null}
          </div>)}
          <p className="text-xs text-white/45">{t("brand.linksHint")}</p>
        </div>
        <RatePicker label={t("brand.risk")} options={[0, 1, 2, 3, 4, 5]} value={risk} onPick={setRisk} format={(n) => (n ? String(n) : t("brand.riskNone"))} />
        <p className="text-xs text-white/45">{t("brand.riskHint")}</p>
        <div className="flex flex-wrap gap-2">
          <Button disabled={busy || !hasContent || Object.keys(issues).length > 0} onClick={() => { tx.reset(); setStep("preview"); }}>{t("brand.preview")}</Button>
          {mine && r && brandHasContent(r.branding) ? <Button variant="outline" loading={tx.busy} disabled={busy || !sign} onClick={() => { void clear(); }}>{t("brand.clear")}</Button> : null}
        </div>
        {!hasContent ? <p className="text-xs text-white/55">{t("brand.emptyNote")}</p> : null}
      </CardContent></Card> : <Card><CardHeader><CardTitle>{t("brand.previewTitle")}</CardTitle></CardHeader><CardContent className="space-y-4">
        <p className="text-sm text-white/65">{t("brand.previewNote")}</p>
        <BrandClaims b={draft} t={t} locale={locale} drafts={{
          description: texts.description.touched || texts.description.base !== undefined ? texts.description.text : undefined,
          strategy: texts.strategy.touched || texts.strategy.base !== undefined ? texts.strategy.text : undefined,
        }} />
        <div className="space-y-1 rounded-md border border-white/10 p-3">
          <div className="text-xs text-white/55">{t("brand.factsTitle")}</div>
          <Line label={t("addr.stock")}>{row.symbol}</Line>
          <Line label={t("addr.leverageToken")}>{facts?.xSymbol ? `${facts.xSymbol} · sUSD` : t("stats.na")}</Line>
          <Line label={t("create.effective")}>{fmtLev(row.view.effBand.buy)} / {fmtLev(row.view.effBand.target)} / {fmtLev(row.view.effBand.sell)}</Line>
          {row.view.strength > 0 ? <Line label={t("range.strength")}>{row.view.strength}%</Line> : null}
          <Line label={t("market.fee")}>{fmtBpsPct(row.mintBps)} · {feeParts(row, facts?.creatorBps, t)}</Line>
          <PoolAddress pool={pool} t={t} />
        </div>
        {uploading ? <Alert tone="info">{t("brand.uploadingTexts")}</Alert> : null}
        {uploadErr ? <Alert tone="danger">{t("brand.textUploadFailed", undefined, { reason: t(uploadErr) })}</Alert> : null}
        <div className="flex flex-wrap gap-2">
          <Button variant="outline" disabled={busy} onClick={() => setStep("edit")}>{t("brand.backToEdit")}</Button>
          <Button loading={busy} disabled={busy || !sign} onClick={() => { void publish(); }}>{t("brand.publish")}</Button>
        </div>
      </CardContent></Card>}
    </>}
    <TxNote tx={tx.tx} t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// Creator directory (ICreatorDirectory at DIRECTORY): wallet profiles (username, picture, short text), the verified
// badge, and the figures the MORE indexer reports. A profile is written by the wallet itself and is shown as its own
// claim, always next to the full wallet address. The badge shows only when `verified` and not `hidden`; the Mini App
// never offers setVerified, so nobody can badge itself. Reported figures are NOT computed on chain: they carry the
// label "reported by the MORE indexer" and their `asOf` time, and show as unavailable when never reported (asOf 0),
// older than STATS_STALE, of another definitions version, a sentinel (NO_RETURN, NO_DRAWDOWN) or a survival rate
// without an eligible market. Live figures (markets run now, current value locked) come from the registry, the factory
// and the lens over every registry page (useMarketList). A failed directory read leaves profiles empty and reported
// figures unavailable; nothing else depends on it. Definitions: "Statistics definitions, version 1" (docs/PROFILES.md).
// ---------------------------------------------------------------------------------------------
interface Profile { username: string; avatar: string; bio: string; updatedAt: bigint; verifiedAt: bigint; verified: boolean; hidden: boolean }
/** ICreatorDirectory.PoolStats: one market's reported figures (returns and drawdown in bps, USD with 18 decimals). */
interface PoolStats {
  asOf: bigint; firstSampleAt: bigint; openedAt: bigint; settledAt: bigint; originalCreator: Address; samples: number; traders: number;
  traders30d: number; maxDrawdownBps: number; return7d: number; return30d: number; return90d: number; return365d: number; returnAll: number;
  volumeUsd: bigint; volume30dUsd: bigint;
}
/** ICreatorDirectory.CreatorStats: one wallet's reported figures, counted only while it ran each market. */
interface CreatorStats {
  asOf: bigint; created: number; operated: number; live: number; survivalEligible: number; survived: number; traders: number; traders30d: number;
  maxDrawdownBps: number; return30d: number; return90d: number; return365d: number; returnAll: number; volumeUsd: bigint; volume30dUsd: bigint;
}
type ReturnKey = "return30d" | "return90d" | "return365d" | "returnAll";

/** ICreatorDirectory.NO_RETURN (type(int32).min), NO_DRAWDOWN (type(uint32).max) and the STATS_VERSION this app implements. */
const NO_RETURN = -2_147_483_648;
const NO_DRAWDOWN = 4_294_967_295;
const STATS_VERSION = 1;
/** A report whose `asOf` is older than this is shown as unavailable (the indexer samples hourly). */
const STATS_STALE = 2n * DAY;
/** ICreatorDirectory username rule: 3 to 20 of a-z, 0-9 and _. Any other value from the chain is never shown as a name. */
const USERNAME = /^[a-z0-9_]{3,20}$/;
/** UI limit of the profile text in UTF-8 bytes (uploads allow far more; this keeps it readable on a phone). */
const BIO_BYTES = 1_000;
/** Return periods of the creator figures: i18n key and CreatorStats field. */
const RETURN_WINDOWS: readonly (readonly [string, ReturnKey])[] = [
  ["lead.win.30", "return30d"], ["lead.win.90", "return90d"], ["lead.win.365", "return365d"], ["lead.win.all", "returnAll"],
];

/** Whether reported figures can be shown: "ok", never reported, too old, another definitions version, or unreadable. */
type Report = "ok" | "none" | "stale" | "version" | "failed";
function reportOf(asOf: bigint | undefined, version: number | undefined): Report {
  if (asOf === undefined || version === undefined) return "failed";
  if (version !== STATS_VERSION) return "version";
  if (asOf === 0n) return "none";
  return nowSec() > asOf + STATS_STALE ? "stale" : "ok";
}
/** The line that labels reported figures with their source and time, or says why they are not shown. */
function reportLine(report: Report, asOf: bigint | undefined, t: T, locale: string) {
  if (report === "ok" && asOf) return t("stats.reportedBy", undefined, { date: fmtDate(asOf, locale) });
  if (report === "stale" && asOf) return t("stats.stale", undefined, { date: fmtDate(asOf, locale) });
  return t(report === "none" ? "stats.none" : report === "version" ? "stats.version" : "stats.failed");
}
/** type(int32).max: the reporter caps a larger return at this value, and it is shown as "more than" it (docs/PROFILES.md). */
const RETURN_CAP = 2_147_483_647;
const retOk = (bps?: number): bps is number => bps !== undefined && bps !== NO_RETURN;
const ddOk = (bps?: number): bps is number => bps !== undefined && bps !== NO_DRAWDOWN;
const fmtRet = (bps: number | undefined, t: T) => (!retOk(bps) ? t("stats.na")
  : bps >= RETURN_CAP ? t("stats.moreThan", undefined, { value: `+${fmtBpsPct(RETURN_CAP)}` }) : `${bps > 0 ? "+" : ""}${fmtBpsPct(bps)}`);
const fmtDd = (bps: number | undefined, t: T) => (ddOk(bps) ? fmtBpsPct(bps) : t("stats.na"));
/** Survival rate in bps (survived / eligible); undefined while no market is eligible (or the report is inconsistent). */
function survivalBps(s: CreatorStats) {
  return s.survivalEligible > 0 && s.survived <= s.survivalEligible ? Math.round((s.survived * 10_000) / s.survivalEligible) : undefined;
}

/** The username to show: only a valid name of a profile that is not hidden. */
const shownName = (p?: Profile) => (p && !p.hidden && USERNAME.test(p.username) ? p.username : undefined);
/** The badge shows only for a verified, visible profile with a name, and only while a verifier is appointed: when the verifier
 * is set to zero (for example after a leaked key, before its grants are revoked one by one) no badge is advertised. */
const hasBadge = (p?: Profile, verifier?: Address) => Boolean(p?.verified && shownName(p) && verifier && !isZero(verifier));

/** A wallet's picture (visible profiles only), or a neutral tile. */
function Avatar({ p, t, className }: { p?: Profile; t: T; className: string }) {
  if (p && !p.hidden && p.avatar) return <BrandImage cid={p.avatar} alt={t("profile.avatarAlt")} className={`${className} shrink-0 rounded-full`} tile />;
  return <div data-avatar="none" aria-hidden="true"
    className={`${className} flex shrink-0 items-center justify-center rounded-full border border-white/10 bg-white/5 text-white/40`}><UserRound className="h-4 w-4" /></div>;
}

/** The username and badge, or "no profile" / "hidden profile". `verifier` is the directory's verifier (no badge without one). */
function ProfileName({ p, t, verifier }: { p?: Profile; t: T; verifier?: Address }) {
  const name = shownName(p);
  return <span className="inline-flex min-w-0 flex-wrap items-center gap-2">
    {name ? <bdi className="break-all font-semibold" data-username={name}>{name}</bdi>
      : <span className="text-sm text-white/55">{t(p?.hidden ? "profile.hidden" : "profile.noName")}</span>}
    {hasBadge(p, verifier) ? <StatusBadge tone="success">{t("profile.verified")}</StatusBadge> : null}
  </span>;
}

/** A full wallet address with a copy control (always shown with any profile). */
function WalletAddress({ address, label }: { address: Address; label?: string }) {
  return <div className="flex min-w-0 items-center gap-1 text-xs text-white/60">
    {label ? <span className="shrink-0">{label}</span> : null}
    <span className="min-w-0 break-all font-mono">{address}</span>
    <CopyButton value={address} />
  </div>;
}

/** Another wallet in a market's roles: its short address opens its creator page; the copy control copies it in full. */
function AccountChip({ a, push }: { a: Address; push: (path: string) => void }) {
  return <span className="inline-flex items-center justify-end gap-1">
    <Button size="sm" variant="ghost" className="font-mono normal-case" onClick={() => push(`/creator/${a}`)}>{short(a)}</Button><CopyButton value={a} />
  </span>;
}

/** `read` over `items` in chunks of LIST_LIMIT, keyed by lower-case address. */
async function readChunks<R>(items: readonly Address[], read: (chunk: Address[]) => Promise<readonly R[]>): Promise<Map<string, R>> {
  const out = new Map<string, R>();
  for (let i = 0; i < items.length; i += LIST_LIMIT) {
    const chunk = items.slice(i, i + LIST_LIMIT);
    const got = await read(chunk);
    chunk.forEach((a, k) => { if (got[k]) out.set(a.toLowerCase(), got[k]); });
  }
  return out;
}

/** How many directory entries are scanned for reported figures. Anyone can add an entry cheaply (a profile), so the list is
 * not taken in first-seen order: every scanned wallet with reported figures is kept, and profile-only wallets fill the rest. */
const DIR_SCAN_MAX = 2_000;
/** The directory accounts the rankings use: every scanned wallet with reported figures (asOf non-zero), then wallets with only
 * a profile up to LIST_MAX in all (docs/PROFILES.md: cheap entries must not push real creators out). `count` is the directory's
 * size and `kept` how many are used; a failed figures read keeps the first LIST_MAX in first-seen order. */
async function loadDirectoryAccounts(api: Api): Promise<{ accounts: Address[]; count: number }> {
  const count = Number(await api.directory<bigint>("creatorCount"));
  const target = Math.min(count, DIR_SCAN_MAX);
  const offsets = Array.from({ length: Math.ceil(target / LIST_LIMIT) }, (_, i) => i * LIST_LIMIT);
  const pages = await Promise.all(offsets.map((o) =>
    api.directory<readonly Address[]>("creatorsPage", [BigInt(o), BigInt(Math.min(LIST_LIMIT, target - o))])));
  const scanned = pages.flat();
  const stats = await readChunks(scanned, (c) => api.directory<readonly CreatorStats[]>("creatorStatsOf", [c])).catch(() => undefined);
  if (!stats) return { accounts: scanned.slice(0, LIST_MAX), count };
  const reported = scanned.filter((a) => (stats.get(a.toLowerCase())?.asOf ?? 0n) > 0n);
  const rest = scanned.filter((a) => (stats.get(a.toLowerCase())?.asOf ?? 0n) === 0n);
  return { accounts: [...reported, ...rest.slice(0, Math.max(LIST_MAX - reported.length, 0))], count };
}

/** Profiles and reported figures of `accounts`, the definitions version and the verifier; each part fails on its own. */
interface CreatorInfo { profiles?: Map<string, Profile>; stats?: Map<string, CreatorStats>; version?: number; verifier?: Address }
async function loadCreatorInfo(api: Api, accounts: readonly Address[]): Promise<CreatorInfo> {
  const [profiles, stats, version, verifier] = await Promise.all([
    readChunks(accounts, (c) => api.directory<readonly Profile[]>("profilesOf", [c])).catch(() => undefined),
    readChunks(accounts, (c) => api.directory<readonly CreatorStats[]>("creatorStatsOf", [c])).catch(() => undefined),
    api.directory<number>("STATS_VERSION").then(Number, () => undefined),
    api.directory<Address>("verifier").catch(() => undefined),
  ]);
  return { profiles, stats, version, verifier };
}

/** One wallet's profile and reported figures, read the same way (never throws). */
interface ProfileInfo { profile?: Profile; stats?: CreatorStats; version?: number; verifier?: Address }
async function loadProfileInfo(api: Api, account: Address): Promise<ProfileInfo> {
  const [profile, stats, version, verifier] = await Promise.all([
    api.directory<Profile>("profileOf", [account]).catch(() => undefined),
    api.directory<CreatorStats>("creatorStats", [account]).catch(() => undefined),
    api.directory<number>("STATS_VERSION").then(Number, () => undefined),
    api.directory<Address>("verifier").catch(() => undefined),
  ]);
  return { profile, stats, version, verifier };
}

/** Reported figures of markets (poolStatsOf), keyed by lower-case pool address. */
const loadPoolStats = (api: Api, pools: readonly Address[]) =>
  readChunks(pools, (c) => api.directory<readonly PoolStats[]>("poolStatsOf", [c]));

/** A market's current value locked: its stock at the current price plus its cash (MarketFactory.closeStatus valueUsd);
 * staked sUSD is a claim on the same stock and is never added. 0 once settled; undefined without a price or when unreadable. */
interface LiveItem { value?: bigint }
/** True while the market's factory creator runs it (live or closing). */
const runsNow = (row: MarketRow) => row.info.state === MState.Live || row.info.state === MState.Closing;
async function loadLiveValue(api: Api, row: MarketRow): Promise<LiveItem> {
  if (row.state === MState.Settled) return { value: 0n };
  if (!runsNow(row)) return {};
  const cs = await api.factory<CloseStatus>("closeStatus", [row.pool]).catch(() => undefined);
  return { value: cs && (cs.valueUsd > 0n || row.view.price > 0n) ? cs.valueUsd : undefined };
}
/** Live figures of one wallet over the loaded markets: markets it runs now, their value, and how many have no value. */
interface LiveFigures { now: number; value: bigint; unpriced: number }
function liveByCreator(entries: readonly ListEntry<LiveItem>[]): Map<string, LiveFigures> {
  const out = new Map<string, LiveFigures>();
  for (const e of entries) {
    if (e.row.info.state === MState.None) continue;
    const key = e.row.info.creator.toLowerCase();
    const f = out.get(key) ?? { now: 0, value: 0n, unpriced: 0 };
    if (runsNow(e.row)) {
      f.now += 1;
      if (e.item.value === undefined) f.unpriced += 1; else f.value += e.item.value;
    }
    out.set(key, f);
  }
  return out;
}

/** A wallet's reported figures, each "unavailable" unless the report can be shown. */
function ReportedFigures({ s, report, t }: { s?: CreatorStats; report: Report; t: T }) {
  const ok = report === "ok" ? s : undefined;
  const na = t("stats.na");
  const surv = ok ? survivalBps(ok) : undefined;
  const in30 = (what: string) => t("stats.in", undefined, { what: t(what), period: t("lead.win.30") });
  return <div className="grid grid-cols-2 gap-2 sm:grid-cols-4" data-reported={report}>
    <Stat label={t("lead.sort.created")} value={ok ? ok.created : na} />
    <Stat label={t("stats.operated")} value={ok ? ok.operated : na} />
    <Stat label={t("lead.sort.survival")} value={surv !== undefined ? fmtBpsPct(surv) : na}
      sub={ok && surv !== undefined ? t("stats.survivalOf", undefined, { a: ok.survived, b: ok.survivalEligible }) : undefined} />
    <Stat label={t("lead.sort.drawdown")} value={fmtDd(ok?.maxDrawdownBps, t)} />
    {RETURN_WINDOWS.map(([k, f]) => <Stat key={f} label={t("stats.in", undefined, { what: t("lead.sort.return"), period: t(k) })} value={fmtRet(ok?.[f], t)} />)}
    <Stat label={t("lead.sort.volume")} value={ok ? fmtUsd(ok.volumeUsd) : na} />
    <Stat label={in30("lead.sort.volume")} value={ok ? fmtUsd(ok.volume30dUsd) : na} />
    <Stat label={t("lead.sort.traders")} value={ok ? ok.traders : na} />
    <Stat label={in30("lead.sort.traders")} value={ok ? ok.traders30d : na} />
  </div>;
}

/** Who opened a market (reported) and who runs it now (live), its live value when known, and its reported figures. */
function MarketRoles({ row, ps, version, pending, value, t, locale, push }: {
  row: MarketRow; ps?: PoolStats; version?: number; pending: boolean; value?: bigint; t: T; locale: string; push: (path: string) => void;
}) {
  const report = reportOf(ps?.asOf, version);
  const ok = report === "ok" ? ps : undefined;
  const opener = ps && ps.asOf > 0n && !isZero(ps.originalCreator) ? ps.originalCreator : undefined;
  const settled = row.state === MState.Settled;
  const na = t("stats.na");
  return <div data-market-roles={row.pool.toLowerCase()} className="min-w-0 space-y-1 rounded-md border border-white/10 p-3">
    <Line label={t("roles.opened")}>{opener ? <AccountChip a={opener} push={push} /> : pending ? "…" : na}</Line>
    <Line label={t(settled ? "roles.lastRun" : "roles.runs")}>{row.info.state !== MState.None ? <AccountChip a={row.info.creator} push={push} /> : na}</Line>
    {!settled && value !== undefined ? <Line label={t("lead.sort.value")}>{fmtUsd(value)}</Line> : null}
    <p className="pt-1 text-xs text-white/55">{pending ? t("stats.loading") : reportLine(report, ps?.asOf, t, locale)}</p>
    <Line label={t("stats.in", undefined, { what: t("lead.sort.return"), period: t("lead.win.30") })}>{fmtRet(ok?.return30d, t)}</Line>
    <Line label={t("lead.sort.drawdown")}>{fmtDd(ok?.maxDrawdownBps, t)}</Line>
    <Line label={t("lead.sort.volume")}>{ok ? fmtUsd(ok.volumeUsd) : na}</Line>
    <Line label={t("lead.sort.traders")}>{ok ? ok.traders : na}</Line>
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/creator/<address>`: a wallet's profile (picture, username, badge, text) next to its full address, its live and
// reported figures, the markets it runs now (factory creator, every registry page) with branding, Trade and Stake, and
// the markets it opened that others run now (original creator, from the indexer's report). Every market shows who
// opened it and who runs it now separately.
// ---------------------------------------------------------------------------------------------
function CreatorPage({ sdk, api, t, locale, push, creator }: { sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void; creator: Address }) {
  const [page, setPage] = useState(0);
  const runBy = (row: MarketRow) => row.info.state !== MState.None && sameAddr(row.info.creator, creator);
  // The live value is read only for the markets this wallet runs.
  const markets = useMarketList(api, `creator:${creator.toLowerCase()}`,
    (row) => (runBy(row) ? loadLiveValue(api, row) : Promise.resolve<LiveItem>({})));
  const prof = useLoad(() => loadProfileInfo(api, creator), [creator], LIST_REFRESH_MS);
  const entries = markets.list?.entries ?? [];
  const all = entries.map((e) => e.row).filter(runBy);
  const sorted = sortRows(all, "market.order");
  const pages = Math.ceil(sorted.length / LIST_LIMIT);
  const at = Math.min(page, Math.max(pages - 1, 0));
  const rows = useProbes(api, sorted.slice(at * LIST_LIMIT, (at + 1) * LIST_LIMIT));
  const brands = useBrandings(api, rows.map((r) => r.pool));
  const facts = useCardFacts(api, sdk, rows);
  // Reported figures of every loaded market, read once the list is complete: who opened each one, and its figures.
  const pools = markets.done ? entries.map((e) => e.row.pool) : [];
  const pstats = useLoad(async () => (pools.length ? loadPoolStats(api, pools) : new Map<string, PoolStats>()), [pools.join(",")], LIST_REFRESH_MS);
  const psOf = (row: MarketRow) => pstats.data?.get(row.pool.toLowerCase());
  const pending = !pstats.data && !pstats.error;
  const values = new Map(entries.map((e) => [e.row.pool.toLowerCase(), e.item.value]));
  const opened = useProbes(api, entries.map((e) => e.row).filter((row) => !runBy(row) && (psOf(row)?.asOf ?? 0n) > 0n
    && sameAddr(psOf(row)?.originalCreator, creator)));
  const live = liveByCreator(entries).get(creator.toLowerCase());
  // Live figures only from a complete list: a pass with an unreadable market (or no list at all) would understate them.
  const na = t("stats.na");
  const liveText = (value: () => ReactNode) => (!markets.done ? (markets.error ? na : "…") : markets.list?.failed ? na : value());
  const you = sameAddr(sdk.wallet.address, creator) && sdk.wallet.isConnected;
  const info = prof.data;
  const p = info?.profile;
  const report = reportOf(info?.stats?.asOf, info?.version);
  const roles = (row: MarketRow) => <MarketRoles row={row} ps={psOf(row)} version={info?.version} pending={pending} t={t} locale={locale} push={push}
    value={runBy(row) ? values.get(row.pool.toLowerCase()) : undefined} />;
  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <div className="flex flex-wrap items-center gap-2">
      <h1 className="text-xl font-semibold">{t("creator.title")}</h1>
      {you ? <StatusBadge tone="success">{t("creator.you")}</StatusBadge> : null}
    </div>
    <div className="flex min-w-0 items-center gap-3" data-profile="header">
      <Avatar p={p} t={t} className="h-14 w-14" />
      <div className="min-w-0 space-y-1">
        {info ? <ProfileName p={p} t={t} verifier={info.verifier} /> : <span className="text-sm text-white/55">…</span>}
        <div className="flex min-w-0 items-center gap-1 text-sm">
          <span className="shrink-0 text-white/55">{t("creator.wallet")}</span>
          <span className="min-w-0 break-all font-mono">{creator}</span>
          <CopyButton value={creator} />
        </div>
      </div>
    </div>
    {p?.hidden ? <Alert tone="warning">{t("profile.hiddenNote")}</Alert> : null}
    {info && !p ? <p className="text-xs text-white/55">{t("profile.readFailed")}</p> : null}
    {p && !p.hidden && p.bio ? <section data-profile="bio" className="min-w-0 space-y-2 rounded-md border border-dashed border-white/25 bg-white/[0.02] p-4">
      <StatusBadge tone="neutral">{t("profile.byWallet")}</StatusBadge>
      <BrandText label={t("profile.bio")} cid={p.bio} t={t} />
    </section> : null}
    {hasBadge(p, info?.verifier) ? <p className="text-xs text-white/55">{t("profile.badgeAbout")}</p> : null}
    {info?.verifier !== undefined && isZero(info.verifier) ? <p className="text-xs text-white/55">{t("profile.noVerifier")}</p> : null}
    {you ? <Button size="sm" variant="outline" onClick={() => push("/profile")}>{t("profile.edit")}</Button> : null}

    <Card><CardHeader><CardTitle>{t("stats.title")}</CardTitle></CardHeader><CardContent className="space-y-3">
      <div className="text-xs text-white/55">{t("stats.liveTitle")}</div>
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-4" data-live={!markets.done ? (markets.error ? "na" : "loading") : markets.list?.failed ? "na" : "ok"}>
        <Stat label={t("lead.sort.now")} value={liveText(() => live?.now ?? 0)} />
        <Stat label={t("lead.sort.value")} value={liveText(() => fmtUsd(live?.value ?? 0n))}
          sub={live?.unpriced ? t("stats.unpriced", undefined, { n: live.unpriced }) : undefined} />
      </div>
      <p className="text-xs leading-5 text-white/55">{t("stats.valueNote")}</p>
      <div className="pt-2 text-xs text-white/55">{t("stats.reportedTitle")}</div>
      {info ? <>
        <p className="text-sm text-white/70">{reportLine(report, info.stats?.asOf, t, locale)}</p>
        <ReportedFigures s={info.stats} report={report} t={t} />
      </> : <Skeleton />}
      <p className="text-xs leading-5 text-white/55">{t("stats.trust")}</p>
    </CardContent></Card>

    <h2 className="text-lg font-semibold">{t("creator.runsTitle")}</h2>
    <p className="text-sm text-white/65">{t("creator.about")}</p>
    {markets.error && !all.length ? <LoadError error={markets.error} onRetry={markets.reload} t={t} /> : null}
    {!markets.list && !markets.error ? <Skeleton /> : null}
    <ListStatus s={markets} t={t} />
    {markets.done && !all.length && !markets.error ? <p className="text-sm text-white/55">{t("creator.none")}</p> : null}
    <Pages page={at} pages={pages} select={setPage} t={t} />
    <div className="grid gap-3 md:grid-cols-2">
      {rows.map((row) => <div key={row.pool} className="min-w-0 space-y-2">
        <MarketCard row={row} t={t} locale={locale} push={push}
          brand={shownBrand(brands.data?.get(row.pool.toLowerCase()), row)} facts={facts.data?.get(row.pool.toLowerCase())} />
        {roles(row)}
      </div>)}
    </div>

    {opened.length ? <section className="space-y-3" data-creator="opened">
      <h2 className="text-lg font-semibold">{t("creator.openedTitle")}</h2>
      <p className="text-sm text-white/65">{t("creator.openedAbout")}</p>
      <div className="grid gap-3 md:grid-cols-2">
        {opened.map((row) => <div key={row.pool} className="min-w-0 space-y-2 rounded-md border border-white/10 bg-black/50 p-4">
          <button type="button" onClick={() => push(`/market/${row.pool}`)} className="block w-full min-w-0 text-left">
            <span className="flex flex-wrap items-center gap-2">
              <span className="break-all font-semibold">{row.symbol}</span><StatusBadge>{bandLabel(row.view)}</StatusBadge><StateChip row={row} t={t} />
            </span>
          </button>
          <PoolAddress pool={row.pool} t={t} />
          {roles(row)}
        </div>)}
      </div>
    </section> : null}
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/creators`: rankings of every wallet that runs or last ran a market opened through the factory (every registry page),
// opened a market per the indexer's report, or is in the directory (reported wallets first, see loadDirectoryAccounts).
// Only wallets with a market or reported figures get a rank; wallets with only a profile are listed after them, unranked.
// Sortable by each column, best first (reversible); unavailable values always sort last. Live columns come from the chain
// and are unavailable while the market list is incomplete; the others come from the report.
// ---------------------------------------------------------------------------------------------
const LEAD_SORTS = ["lead.sort.value", "lead.sort.now", "lead.sort.created", "lead.sort.return", "lead.sort.drawdown", "lead.sort.volume",
  "lead.sort.traders", "lead.sort.survival"] as const;
type LeadSort = (typeof LEAD_SORTS)[number];
/** `live` is undefined while the market list is incomplete; `operator` is true for a wallet that runs or ran a loaded market. */
interface LeadRow { account: Address; profile?: Profile; stats?: CreatorStats; report: Report; live?: LiveFigures; operator: boolean }
/** A wallet with a market or reported figures; the others (a profile only) are listed unranked. */
const rankable = (r: LeadRow) => r.operator || r.report === "ok";

/** The value a row ranks by (higher first; a smaller drawdown ranks higher), or undefined when unavailable. */
function leadMetric(r: LeadRow, sort: LeadSort, win: ReturnKey): bigint | undefined {
  if (sort === "lead.sort.value") return r.live?.value;
  if (sort === "lead.sort.now") return r.live === undefined ? undefined : BigInt(r.live.now);
  const s = r.report === "ok" ? r.stats : undefined;
  if (!s) return undefined;
  if (sort === "lead.sort.created") return BigInt(s.created);
  if (sort === "lead.sort.return") return retOk(s[win]) ? BigInt(s[win]) : undefined;
  if (sort === "lead.sort.drawdown") return ddOk(s.maxDrawdownBps) ? -BigInt(s.maxDrawdownBps) : undefined;
  if (sort === "lead.sort.volume") return s.volumeUsd;
  if (sort === "lead.sort.traders") return BigInt(s.traders);
  const surv = survivalBps(s);
  return surv === undefined ? undefined : BigInt(surv);
}
function rankRows(rows: readonly LeadRow[], sort: LeadSort, win: ReturnKey, reverse: boolean): LeadRow[] {
  const byAddr = (a: LeadRow, b: LeadRow) => (a.account.toLowerCase() < b.account.toLowerCase() ? -1 : 1);
  return rows.map((r) => ({ r, m: leadMetric(r, sort, win) })).sort((a, b) => {
    if (a.m === undefined || b.m === undefined) return a.m === b.m ? byAddr(a.r, b.r) : a.m === undefined ? 1 : -1;
    if (a.m !== b.m) return (a.m > b.m ? -1 : 1) * (reverse ? -1 : 1);
    return byAddr(a.r, b.r);
  }).map((x) => x.r);
}

/** `rank` 0: an unranked wallet (only a profile), shown with "–". */
function LeaderCard({ r, rank, win, verifier, t, locale, push }: {
  r: LeadRow; rank: number; win: ReturnKey; verifier?: Address; t: T; locale: string; push: (path: string) => void;
}) {
  const s = r.report === "ok" ? r.stats : undefined;
  const na = t("stats.na");
  const surv = s ? survivalBps(s) : undefined;
  const period = RETURN_WINDOWS.find(([, f]) => f === win)?.[0] ?? "lead.win.30";
  return <div data-rank={rank > 0 ? rank : "none"} data-creator={r.account.toLowerCase()} className="min-w-0 space-y-3 rounded-md border border-white/10 bg-black/50 p-4">
    <div className="flex min-w-0 items-center gap-3">
      <span className="shrink-0 text-sm font-semibold text-white/60">{rank > 0 ? `#${rank}` : "–"}</span>
      <Avatar p={r.profile} t={t} className="h-10 w-10" />
      <div className="min-w-0 space-y-1"><ProfileName p={r.profile} t={t} verifier={verifier} /><WalletAddress address={r.account} /></div>
    </div>
    <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
      <Stat label={t("lead.sort.now")} value={r.live ? r.live.now : na} sub={r.live ? t("stats.live") : undefined} />
      <Stat label={t("lead.sort.value")} value={r.live ? fmtUsd(r.live.value) : na}
        sub={!r.live ? undefined : r.live.unpriced ? t("stats.unpriced", undefined, { n: r.live.unpriced }) : t("stats.live")} />
      <Stat label={t("lead.sort.created")} value={s ? s.created : na} />
      <Stat label={t("stats.in", undefined, { what: t("lead.sort.return"), period: t(period) })} value={fmtRet(s?.[win], t)} />
      <Stat label={t("lead.sort.drawdown")} value={fmtDd(s?.maxDrawdownBps, t)} />
      <Stat label={t("lead.sort.volume")} value={s ? fmtUsd(s.volumeUsd) : na} />
      <Stat label={t("lead.sort.traders")} value={s ? s.traders : na} />
      <Stat label={t("lead.sort.survival")} value={surv !== undefined ? fmtBpsPct(surv) : na} />
    </div>
    <p className="text-xs text-white/55">{reportLine(r.report, r.stats?.asOf, t, locale)}</p>
    <Button size="sm" variant="secondary" onClick={() => push(`/creator/${r.account}`)}>{t("lead.view")}</Button>
  </div>;
}

function Leaderboard({ api, t, locale, push }: { api: Api; t: T; locale: string; push: (path: string) => void }) {
  const [page, setPage] = useState(0);
  const [sort, setSort] = useState<LeadSort>("lead.sort.value");
  const [win, setWin] = useState<ReturnKey>("return30d");
  const [reverse, setReverse] = useState(false);
  const markets = useMarketList(api, "creators", (row) => loadLiveValue(api, row));
  const dir = useLoad(() => loadDirectoryAccounts(api), [], LIST_REFRESH_MS);
  const entries = markets.list?.entries ?? [];
  const live = liveByCreator(entries);
  // Live figures only from a complete pass; a market that could not be read would understate a wallet.
  const liveOk = markets.done && !markets.list?.failed;
  // Who opened each loaded market, per the indexer (a creator after a takeover runs nothing now but keeps its record).
  const pools = markets.done ? entries.map((e) => e.row.pool) : [];
  const pstats = useLoad(async () => (pools.length ? loadPoolStats(api, pools) : new Map<string, PoolStats>()), [pools.join(",")], LIST_REFRESH_MS);
  const openers = [...(pstats.data?.values() ?? [])].filter((ps) => ps.asOf > 0n && !isZero(ps.originalCreator)).map((ps) => ps.originalCreator);
  // Every wallet once: the factory creator of every loaded market (settled ones included), the reported openers, then the
  // directory's accounts (reported ones first).
  const seen = new Set<string>();
  const accounts: Address[] = [];
  for (const a of [...entries.filter((e) => e.row.info.state !== MState.None).map((e) => e.row.info.creator), ...openers, ...(dir.data?.accounts ?? [])]) {
    const k = a.toLowerCase();
    if (isZero(a) || seen.has(k)) continue;
    seen.add(k);
    accounts.push(a);
  }
  // Profiles and reported figures are read once every market page and the directory list have been read.
  const ready = (markets.done || Boolean(markets.error)) && (dir.data !== undefined || dir.error !== undefined);
  const key = ready ? `ready:${[...seen].sort().join(",")}` : "pending";
  const info = useLoad(async () => (ready ? loadCreatorInfo(api, accounts) : undefined), [key], LIST_REFRESH_MS);
  const x = ready ? info.data : undefined;
  const rows: LeadRow[] = x ? accounts.map((account) => {
    const k = account.toLowerCase();
    const stats = x.stats?.get(k);
    const operator = live.has(k);
    return { account, profile: x.profiles?.get(k), stats, report: x.stats ? reportOf(stats?.asOf, x.version) : "failed", operator,
      live: liveOk ? live.get(k) ?? { now: 0, value: 0n, unpriced: 0 } : undefined };
  }) : [];
  // Ranked wallets first, then the unranked ones (a profile only), which never get a number, whatever the order.
  const ranked = rankRows(rows.filter(rankable), sort, win, reverse);
  const unranked = rankRows(rows.filter((r) => !rankable(r)), "lead.sort.created", win, false);
  const listed = [...ranked, ...unranked];
  const pages = Math.ceil(listed.length / LIST_LIMIT);
  const at = Math.min(page, Math.max(pages - 1, 0));
  const shown = listed.slice(at * LIST_LIMIT, (at + 1) * LIST_LIMIT);
  const retry = () => { dir.reload(); info.reload(); };
  return <div className="space-y-4">
    <h1 className="text-xl font-semibold">{t("lead.title")}</h1>
    <p className="text-sm leading-6 text-white/65">{t("lead.about")}</p>
    {x?.verifier !== undefined && isZero(x.verifier) ? <p className="text-xs text-white/55">{t("profile.noVerifier")}</p> : null}
    {markets.error && !entries.length ? <LoadError error={markets.error} onRetry={markets.reload} t={t} /> : null}
    <ListStatus s={markets} t={t} />
    {dir.data && dir.data.count > dir.data.accounts.length
      ? <p className="text-xs text-white/55">{t("lead.capped", undefined, { n: dir.data.accounts.length, total: dir.data.count })}</p> : null}
    {markets.done && markets.list?.failed ? <p className="text-xs text-white/55">{t("lead.liveIncomplete")}</p> : null}
    {dir.error || (x && accounts.length && (!x.profiles || !x.stats || x.version === undefined)) ? <Alert tone="warning">
      <div className="flex flex-wrap items-center gap-3">
        <span>{t(dir.error ? "lead.dirFailed" : "lead.infoFailed")}</span>
        <Button size="sm" variant="secondary" onClick={retry}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button>
      </div>
    </Alert> : null}
    {!x && !(markets.error && !entries.length) ? <Skeleton /> : null}
    {x && !rows.length ? <p className="text-sm text-white/55">{t("lead.empty")}</p> : null}
    {x && rows.length ? <>
      <div className="space-y-2">
        <div className="text-xs text-white/60">{t("lead.sortBy")}</div>
        <div role="group" aria-label={t("lead.sortBy")} className="flex flex-wrap gap-2">
          {LEAD_SORTS.map((k) => <Button key={k} size="sm" aria-pressed={sort === k} variant={sort === k ? "secondary" : "outline"}
            onClick={() => { setSort(k); setPage(0); }}>{t(k)}</Button>)}
          <Button size="sm" aria-pressed={reverse} variant={reverse ? "secondary" : "ghost"} onClick={() => { setReverse(!reverse); setPage(0); }}>{t("lead.reverse")}</Button>
        </div>
        <div className="text-xs text-white/60">{t("lead.window")}</div>
        <div role="group" aria-label={t("lead.window")} className="flex flex-wrap gap-2">
          {RETURN_WINDOWS.map(([k, f]) => <Button key={f} size="sm" aria-pressed={win === f} variant={win === f ? "secondary" : "outline"}
            onClick={() => setWin(f)}>{t(k)}</Button>)}
        </div>
      </div>
      <Pages page={at} pages={pages} select={setPage} t={t} />
      <div className="grid gap-3 lg:grid-cols-2">
        {shown.map((r, i) => {
          const n = at * LIST_LIMIT + i;
          return <div key={r.account} className="contents">
            {n === ranked.length ? <h2 className="text-sm font-semibold text-white/70 lg:col-span-2" data-lead="unranked">{t("lead.unranked")}</h2> : null}
            <LeaderCard r={r} rank={n < ranked.length ? n + 1 : 0} win={win} verifier={x.verifier} t={t} locale={locale} push={push} />
          </div>;
        })}
      </div>
    </> : null}
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/profile`: the connected wallet edits its own profile (ICreatorDirectory.setProfile, clearProfile). The username is
// checked with the contract's rule here, and against ownerOfUsername and isReserved before the wallet opens. The
// picture is uploaded with sdk.uploadImage when the user presses Upload, the text with sdk.uploadText on Save (an
// unchanged text keeps its CID). There is no badge control: only the verifier grants a badge, never to itself, and a
// new username removes it.
// ---------------------------------------------------------------------------------------------
function ProfileEditor({ sdk, api, t, push }: { sdk: Sdk; api: Api; t: T; push: (path: string) => void }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const cur = useLoad(async () => (me ? api.directory<Profile>("profileOf", [me]) : undefined), [me]);
  const [name, setName] = useState("");
  const [avatar, setAvatar] = useState<ImageDraft>(NO_IMAGE);
  const [bio, setBio] = useState<TextDraft>(NO_TEXT);
  const [saving, setSaving] = useState(false);
  const [uploadErr, setUploadErr] = useState("");
  const filled = useRef<string | undefined>(undefined);
  const current = cur.data;

  // Start from the wallet's current profile, once per wallet.
  useEffect(() => {
    if (!me || cur.loading || filled.current === me) return;
    filled.current = me;
    setName(""); setAvatar(NO_IMAGE); setBio(NO_TEXT);
    if (!current || !current.username) return;
    setName(current.username);
    setAvatar({ ...NO_IMAGE, cid: current.avatar });
    const cid = current.bio;
    if (!cid) return;
    setBio({ ...NO_TEXT, cid, reading: true });
    sdk.readIpfsText(cid).then(
      (text) => setBio((prev) => (prev.cid !== cid || prev.touched ? prev : { ...prev, text, base: text, reading: false })),
      () => setBio((prev) => (prev.cid !== cid ? prev : { ...prev, reading: false, readFailed: true })),
    );
  }, [me, cur.loading, current, sdk]);

  const trimmed = name.trim();
  const nameOk = USERNAME.test(trimmed);
  const bioText = bio.touched || bio.base !== undefined ? bio.text : "";
  const bioLong = utf8Bytes(bioText) > BIO_BYTES;
  // Nothing is uploaded or saved while the current profile cannot be read (uploads are permanent, and Save could overwrite it).
  const unread = Boolean(cur.error) && !current;
  const busy = tx.busy || saving || avatar.uploading || unread;
  const loseBadge = Boolean(current?.verified && current.username && trimmed !== current.username);
  const sign = canSign(sdk);

  function chooseFile(file?: File) {
    if (!file) { setAvatar((a) => ({ ...a, file: undefined, error: "" })); return; }
    const problem = imageFileIssue(file);
    setAvatar((a) => ({ ...a, file: problem ? undefined : file, error: problem }));
  }
  async function upload() {
    const file = avatar.file;
    if (!file || avatar.uploading) return;
    setAvatar((a) => ({ ...a, uploading: true, error: "" }));
    try {
      const res = await sdk.uploadImage(file);
      setAvatar((a) => ({ ...a, cid: res.cid, file: undefined, uploading: false }));
    } catch (e) {
      setAvatar((a) => ({ ...a, uploading: false, error: uploadErrorKey(e) }));
    }
  }
  /** The text CID to save: kept when untouched or unchanged, "" when emptied, otherwise a new upload. */
  async function bioCid(): Promise<string> {
    if (!bio.touched) return bio.cid;
    if (!bio.text) return "";
    if (bio.base !== undefined && bio.text === bio.base) return bio.cid;
    const res = await sdk.uploadText(bio.text);
    const text = bio.text;
    setBio((prev) => (prev.text === text ? { ...prev, cid: res.cid, base: text } : prev));
    return res.cid;
  }
  async function save() {
    if (!me || busy || !nameOk || bioLong || !cidOk(avatar.cid)) return;
    const account = me;
    tx.reset();
    setUploadErr("");
    setSaving(true);
    let text: string;
    try {
      text = await bioCid();
    } catch (e) {
      setUploadErr(uploadErrorKey(e));
      return;
    } finally {
      setSaving(false);
    }
    await tx.run(async () => {
      if (!current || trimmed !== current.username) {
        const owner = await api.directory<Address>("ownerOfUsername", [trimmed]);
        if (!isZero(owner) && !sameAddr(owner, account)) throw new Error("name-taken");
        if (await api.directory<boolean>("isReserved", [trimmed])) throw new Error("name-reserved");
      }
      await tx.send({ address: DIRECTORY, abi: directoryAbi, functionName: "setProfile", args: [trimmed, avatar.cid, text] });
    }, cur.reload);
  }
  async function clear() {
    await tx.run(() => tx.send({ address: DIRECTORY, abi: directoryAbi, functionName: "clearProfile", args: [] }), () => {
      setName(""); setAvatar(NO_IMAGE); setBio(NO_TEXT); cur.reload();
    });
  }

  return <div className="space-y-4">
    {me ? <BackLink t={t} push={push} to={`/creator/${me}`} label="creator.mine" /> : <BackLink t={t} push={push} />}
    <h1 className="text-xl font-semibold">{t("profile.title")}</h1>
    <p className="text-sm leading-6 text-white/65">{t("profile.intro")}</p>
    <WalletGate sdk={sdk} t={t} />
    {me ? <>
      <WalletAddress address={me} label={t("creator.wallet")} />
      {cur.error ? <Alert tone="warning">
        <div className="flex flex-wrap items-center gap-3"><span>{t("profile.readFailed")}</span>{unread ? <span>{t("profile.readFirst")}</span> : null}
          <Button size="sm" variant="secondary" onClick={cur.reload}><RefreshCw className="h-3 w-3" />{t("load.retry")}</Button></div>
      </Alert> : null}
      {current?.hidden ? <Alert tone="warning">{t("profile.hiddenOwn")}</Alert> : null}
      {cur.loading && !current && !cur.error ? <Skeleton /> : <Card><CardContent className="space-y-4 pt-5">
        <Field label={t("profile.username")} hint={t("profile.usernameHint")}>
          <Input data-profile-field="username" value={name} placeholder={t("profile.usernamePlaceholder")} onChange={(e) => setName(e.target.value)} />
        </Field>
        {trimmed && !nameOk ? <p role="alert" className="text-xs text-[#ffb4a8]">{t("profile.nameBad")}</p> : null}
        {loseBadge ? <Alert tone="warning">{t("profile.badgeLoss")}</Alert> : null}
        <ImagePicker label={t("profile.avatar")} alt={t("profile.avatarAlt")} img={avatar} wide={false} busy={busy} upKey="profile.uploadAvatar"
          removeKey="profile.removeAvatar" t={t} onFile={chooseFile} onUpload={() => { void upload(); }} onRemove={() => setAvatar(NO_IMAGE)} />
        <div className="space-y-1">
          <Field label={t("profile.bio")} hint={t("brand.bytes", undefined, { n: utf8Bytes(bio.text), max: BIO_BYTES })}>
            <textarea data-profile-field="bio" rows={4} value={bio.text} placeholder={t("profile.bioPlaceholder")}
              onChange={(e) => { const text = e.target.value; setBio((prev) => ({ ...prev, text, touched: true })); }}
              className="block w-full min-w-0 rounded-md border border-white/15 bg-black/40 p-3 text-sm text-white placeholder:text-white/35 focus:border-[#D0FF00]/60 focus:outline-none" />
          </Field>
          {bio.reading ? <p className="text-xs text-white/55" role="status">{t("brand.textReading")}</p> : null}
          {bio.readFailed && !bio.touched ? <p className="text-xs text-white/55">{t("brand.textReadFailed")}</p> : null}
          {bioLong ? <p role="alert" className="text-xs text-[#ffb4a8]">{t("brand.textLong")}</p> : null}
        </div>
        <p className="text-xs leading-5 text-white/55">{t("profile.noSelfBadge")}</p>
        {saving ? <Alert tone="info">{t("brand.uploading")}</Alert> : null}
        {uploadErr ? <Alert tone="danger">{t("profile.bioUploadFailed", undefined, { reason: t(uploadErr) })}</Alert> : null}
        <div className="flex flex-wrap gap-2">
          <Button loading={tx.busy || saving} disabled={busy || !sign || !nameOk || bioLong || !cidOk(avatar.cid)} onClick={() => { void save(); }}>
            {t("profile.save")}</Button>
          {current?.username ? <Button variant="outline" disabled={busy || !sign} onClick={() => { void clear(); }}>{t("profile.clear")}</Button> : null}
        </div>
        {current?.username ? <p className="text-xs text-white/55">{t("profile.clearNote")}</p> : null}
      </CardContent></Card>}
    </> : null}
    <TxNote tx={tx.tx} t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/guide` (expandable sections) and the not-found page
// ---------------------------------------------------------------------------------------------
const GUIDE: [string, string, string][] = [
  ["guide.1.title", "guide.1.a", "guide.1.b"], ["guide.2.title", "guide.2.a", "guide.2.b"],
  ["guide.3.title", "guide.3.a", "guide.3.b"], ["guide.4.title", "guide.4.a", "guide.4.b"],
  ["guide.5.title", "guide.5.a", "guide.5.b"], ["guide.6.title", "guide.6.a", "guide.6.b"],
  ["guide.7.title", "guide.7.a", "guide.7.b"], ["guide.8.title", "guide.8.a", "guide.8.b"],
];

function Guide({ t }: { t: T }) {
  const [open, setOpen] = useState(0);
  return <div className="space-y-3">
    <h1 className="text-xl font-semibold">{t("nav.guide")}</h1>
    {GUIDE.map(([title, a, b], i) => <div key={title} className="rounded-md border border-white/10">
      <button type="button" className="flex w-full items-center justify-between gap-2 p-4 text-left font-semibold" aria-expanded={open === i}
        onClick={() => setOpen(open === i ? -1 : i)}>
        <span>{i + 1}. {t(title)}</span>{open === i ? <ChevronUp className="h-4 w-4" /> : <ChevronDown className="h-4 w-4" />}
      </button>
      {open === i ? <div className="space-y-1 px-4 pb-4 text-sm text-white/70"><p>{t(a)}</p><p>{t(b)}</p></div> : null}
    </div>)}
    <RiskUpgrade t={t} />
  </div>;
}

function NotFound({ t, push }: { t: T; push: (path: string) => void }) {
  return <div className="space-y-3 py-10 text-center">
    <p className="text-lg font-semibold">{t("notFound")}</p>
    <Button onClick={() => push("/")}>{t("back.markets")}</Button>
  </div>;
}

// ---------------------------------------------------------------------------------------------
// App shell and routes
// ---------------------------------------------------------------------------------------------
const NAV: { path: string; seg: string; key: string }[] = [
  { path: "/", seg: "", key: "nav.markets" }, { path: "/creators", seg: "creators", key: "nav.creators" }, { path: "/coin", seg: "coin", key: "nav.coin" },
  { path: "/me", seg: "me", key: "nav.me" }, { path: "/guide", seg: "guide", key: "nav.guide" },
];

export default function Component() {
  // BSC testnet (97). walletChains in manifest.json must list every chain used here.
  const sdk = useFlapSdk({ chainId: 97 });
  const route = useMiniAppRouter();
  const i18n = sdk.i18n;
  const t = useCallback<T>((key, fallback, params) => i18n.t(key, fallback, params), [i18n]);
  const api = useMemo(() => makeApi(sdk), [sdk]);
  const locale = i18n.locale;
  const push = route.push;
  const seg = route.segments;
  const first = seg[0] ?? "";
  const start = new URLSearchParams(route.search).get("do") ?? undefined;

  let page: ReactNode;
  if (seg.length === 0) page = <Home api={api} sdk={sdk} t={t} locale={locale} push={push} />;
  else if (first === "market" && seg.length === 2 && isAddress(seg[1])) {
    page = <MarketPage key={seg[1]} sdk={sdk} api={api} t={t} locale={locale} push={push} pool={seg[1] as Address} start={start} />;
  } else if (first === "market" && seg.length === 3 && isAddress(seg[1]) && seg[2] === "branding") {
    page = <BrandEditor key={seg[1]} sdk={sdk} api={api} t={t} locale={locale} push={push} pool={seg[1] as Address} />;
  } else if (first === "creator" && seg.length === 2 && isAddress(seg[1])) {
    page = <CreatorPage key={seg[1]} sdk={sdk} api={api} t={t} locale={locale} push={push} creator={seg[1] as Address} />;
  } else if (first === "creators" && seg.length === 1) page = <Leaderboard api={api} t={t} locale={locale} push={push} />;
  else if (first === "profile" && seg.length === 1) page = <ProfileEditor sdk={sdk} api={api} t={t} push={push} />;
  else if (first === "create" && seg.length === 1) page = <CreatePage sdk={sdk} api={api} t={t} locale={locale} push={push} />;
  else if (first === "coin" && seg.length === 1) page = <CoinPage sdk={sdk} api={api} t={t} locale={locale} push={push} />;
  else if (first === "me" && seg.length === 1) page = <MyPositions sdk={sdk} api={api} t={t} locale={locale} push={push} />;
  else if (first === "guide" && seg.length === 1) page = <Guide t={t} />;
  else page = <NotFound t={t} push={push} />;

  return <div className="min-h-screen w-full bg-[#070808] text-white">
    <header className="border-b border-white/10">
      <div className="mx-auto flex max-w-5xl flex-wrap items-center gap-2 px-4 py-3">
        <button type="button" className="mr-2 text-lg font-bold tracking-wide text-[#D0FF00]" onClick={() => push("/")}>{t("app.brand")}</button>
        <nav className="order-last flex w-full min-w-0 flex-wrap gap-1 md:order-none md:w-auto md:flex-1">
          {NAV.map((n) => <Button key={n.path} size="sm" variant={first === n.seg ? "secondary" : "ghost"} onClick={() => push(n.path)}>{t(n.key)}</Button>)}
        </nav>
        <div className="ml-auto"><WalletButton sdk={sdk} t={t} /></div>
      </div>
    </header>
    <main className="mx-auto w-full max-w-5xl px-4 py-5">{page}</main>
  </div>;
}

