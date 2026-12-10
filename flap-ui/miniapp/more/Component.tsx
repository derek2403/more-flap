"use client";
// MORE Mini App (Flap App v2): markets, open a market, launch escrow, trading, my positions, guide.
// Screens, calls and copy follow docs/UI-PLAN.md §0-§2 and §5-§6. Contract signatures are in
// ./VaultABI, generated from the compiled contracts by flap-ui/scripts/gen-ui-abis.mjs. Every write is
// simulate, write, wait for a successful receipt, then refetch; approvals are always for the exact amount of the action.
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import {
  concat, decodeErrorResult, encodeAbiParameters, formatUnits, isAddress, keccak256, parseUnits, toFunctionSelector, toHex,
  zeroAddress, type Abi, type Address, type Hex,
} from "viem";
import { erc20Abi, getTxErrorKind, useFlapSdk, useMiniAppRouter, type FlapChainSdk, type ResolvedContractHandle } from "@/src/sdk";
import { Alert, Button, Card, CardContent, CardHeader, CardTitle, CopyButton, Countdown, Input, StatusBadge } from "@/src/ui";
import { ChevronDown, ChevronUp, RefreshCw, Search, Wallet } from "lucide-react";
import {
  errorsAbi, factoryAbi, flapConfigAbi, launchConfigParams, launcherAbi, lensAbi, poolAbi, portalAbi,
  registryAbi, routerAbi, stabilityPoolAbi, vaultAbi,
} from "./VaultABI";

// ---------------------------------------------------------------------------------------------
// Fixed contracts (BSC testnet, chain 97). Each address is declared in manifest.json walletContracts;
// flap-ui/scripts/check-miniapp-abi.mjs checks that the two lists match. MORE addresses are
// the BSC testnet deployment of 2026-12-10 (deployments/97.json).
// ---------------------------------------------------------------------------------------------
const PORTAL = "0x000042108465206185A077Edc3F3fd2b49060000" as const;
const FACTORY = "0x0780EEc2795eBd5969B27205E89141877A6100C0" as const;
const ROUTER = "0x0e0669a9120a13194C0DAA8c3E0539376EedF9a9" as const;
const REGISTRY = "0x52C65d7318611d459E995127090C31bDa9DE6726" as const;
const LENS = "0x83aB192aDf64376296fba00BF58Ee4B72126fe3d" as const;
const FLAP_CONFIG = "0x43C347561FFFA9F8b0107AAcAA150F3df43465f4" as const;
/** Testnet "USD" pool quote (Portal-enabled, $1). */
const USD_QUOTE = "0x190C989D5665a0e404B444b53CAE9AbCfb600157" as const;
const NATIVE: Address = zeroAddress;

const WAD = 10n ** 18n;
const BPS = 10_000n;
const SLIPPAGE_BPS = 50n; // 0.5% default
const LIST_LIMIT = 50n; // newest launches read for the lists (no indexer)
const SCAN_LIMIT = 500n; // newest launches searched to find a launcher's index
const REFRESH_MS = 15_000;
/** manifest.json caps: Portal `maxValueWei` and the factory's `erc20Approval` maximum. */
const MAX_VALUE_WEI = 100n * 10n ** 18n;
const MAX_APPROVAL = 10n ** 23n;
const MIN_ESCROW = 10n ** 15n;
const WINDOWS = [14_400, 43_200, 86_400, 172_800, 259_200, 604_800, 1_209_600];
const TAXES = [100, 200, 300];
/** EIP-1167 clone init code around the implementation; Flap's Portal deploys tokens as such clones. */
const CLONE_HEAD: Hex = "0x3d602d80600a3d3981f3363d3d373d3d3d363d";
const CLONE_PUSH: Hex = "0x73";
const CLONE_TAIL: Hex = "0x5af43d82803e903d91602b57fd5bf3";

enum St { Escrow = 0, Locked = 1, Ready = 2, Opened = 3, Failed = 4 }

// ---------------------------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------------------------
type Sdk = FlapChainSdk;
type T = (key: string, fallback?: string, params?: Record<string, string | number>) => string;

interface PoolState {
  price: bigint; priceUpdatedAt: bigint; collateral: bigint; reserveBalance: bigint; dollarSupply: bigint;
  leverageSupply: bigint; valueUsd: bigint; equityUsd: bigint; nav: bigint; leverage: bigint; backing: bigint;
  fundingRate: bigint; zone: number; effBand: { buy: bigint; target: bigint; sell: bigint };
  mintPriceFresh: boolean; redeemPriceFresh: boolean; priceJumpPending: boolean;
}

interface OpenPreview {
  blocker: bigint; priceFresh: boolean; price: bigint; matchedLeverage: bigint; matchedDollar: bigint; backingUsed: bigint;
  poolToken: bigint; totalSupply: bigint; poolQuote: bigint; launchFee: bigint; meetsFloor: boolean; quoteUsdWad: bigint;
  floorUsdWad: bigint; multiplierBps: number;
}

interface LaunchRow {
  index: bigint; launcher: Address; stock: Address; stockSymbol: string; name: string; symbol: string;
  tierBps: bigint; deadline: bigint; status: number; levTotal: bigint; usdTotal: bigint; matched: bigint; blocker: bigint;
  token?: Address; pool?: Address; state?: PoolState; mintsPaused?: boolean;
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
const fmtLev = (wad?: bigint) => (wad === undefined ? "-" : `${fmt(wad, 18, 2)}x`);
const tierLabel = (tierBps: bigint) => (tierBps === 15_000n ? "1.5x" : tierBps === 20_000n ? "2x" : `${fmt(tierBps, 4, 2)}x`);
const short = (a?: string) => (a ? `${a.slice(0, 6)}…${a.slice(-4)}` : "-");
const nowSec = () => BigInt(Math.floor(Date.now() / 1000));
const ceilDiv = (a: bigint, b: bigint) => (b === 0n ? 0n : (a + b - 1n) / b);
const minus = (amount: bigint, bps: bigint) => (amount * (BPS - bps)) / BPS;
const maxB = (a: bigint, b: bigint) => (a > b ? a : b);
const sameAddr = (a?: string, b?: string) => Boolean(a && b && a.toLowerCase() === b.toLowerCase());

function sqrtB(n: bigint): bigint {
  if (n < 2n) return n;
  let x = n, y = (x + 1n) / 2n;
  while (y < x) { x = y; y = (x + n / x) / 2n; }
  return x;
}

function parseAmount(text: string, decimals = 18): bigint | null {
  const s = text.trim();
  if (!/^\d+(\.\d+)?$/.test(s)) return null;
  try { return parseUnits(s, decimals); } catch { return null; }
}

function fmtDate(sec: bigint, locale: string) {
  return new Intl.DateTimeFormat(locale === "zh" ? "zh-CN" : "en-US", { dateStyle: "medium", timeStyle: "short" })
    .format(new Date(Number(sec) * 1000));
}

function fmtDuration(sec: number, t: T) {
  if (sec % 86_400 === 0) return t("unit.days", undefined, { n: sec / 86_400 });
  return t("unit.hours", undefined, { n: Math.round(sec / 3600) });
}

/** withdrawLock() = min(1 day, max(1 h, escrow period / 4)) (SPEC-FLAP §2.2). */
const withdrawLockOf = (period: number) => Math.min(86_400, Math.max(3_600, Math.floor(period / 4)));

type ListTab = "raising" | "ready" | "live" | "ended";
const STATUS_KEYS: Record<ListTab, string> = {
  raising: "status.raising", ready: "status.ready", live: "status.live", ended: "status.ended",
};
const TX_KEYS: Record<TxPhase, string> = {
  idle: "tx.pending", approving: "tx.approving", simulating: "tx.simulating", writing: "tx.writing", confirming: "tx.confirming",
  success: "tx.success", failed: "tx.pending", rejected: "tx.rejected",
};

/** Status codes 0-4 to the four list tabs of UI-PLAN §2.3. */
function tabOf(status: number): ListTab {
  if (status === St.Escrow || status === St.Locked) return "raising";
  if (status === St.Ready) return "ready";
  if (status === St.Opened) return "live";
  return "ended";
}

// ---------------------------------------------------------------------------------------------
// Revert reasons (UI-PLAN §6) and open blockers (§5)
// ---------------------------------------------------------------------------------------------
const ERROR_KEYS: Record<string, string> = {
  StalePrice: "err.stalePrice", PriceJump: "err.priceJump", MintsPaused: "err.mintsPaused",
  LeverageTooHigh: "err.leverageTooHigh", LeverageTooLow: "err.leverageTooLow", CapacityExceeded: "err.capacityExceeded",
  DeleverLiquidityShort: "err.deleverLiquidityShort", InventoryExhausted: "err.inventoryExhausted", Slippage: "err.slippage",
  NotMatched: "err.notMatched", NotReady: "err.notReady", NotAbortable: "err.notAbortable", StockNotAllowed: "err.stockNotAllowed",
  QuoteNotAllowed: "err.quoteNotAllowed", NoRoute: "err.quoteNotAllowed", BackingTooSmall: "err.budgetTooSmall",
  QuoteBudgetShort: "err.budgetTooSmall", FeeBudgetShort: "err.budgetTooSmall", CapacityTooSmall: "err.budgetTooSmall",
  FloorNotMet: "err.floorNotMet", NotCreator: "err.notCreator", NothingToWithdraw: "err.nothingToWithdraw",
  MarketClosed: "err.marketClosed", WrongStatus: "err.wrongStatus", BelowMinimum: "err.belowMinimum",
  Undercollateralized: "err.undercollateralized", NoEquity: "err.noEquity", TaxedTransfer: "err.taxedTransfer",
  UnknownVault: "err.unknownVault", WithdrawNotReady: "err.withdrawNotReady", BadSalt: "err.salt",
  PriceUnconfirmed: "err.priceUnconfirmed", FactoryNotEnabled: "err.factoryNotEnabled",
};
const BLOCKER_KEYS: Record<string, string> = {
  "1": "blocker.1", "2": "blocker.2", "3": "blocker.3", "4": "blocker.4", "5": "blocker.5", "10": "blocker.10", "11": "blocker.11",
  "12": "blocker.12", "13": "blocker.13", "14": "blocker.14", "15": "blocker.15", "16": "blocker.16", "17": "blocker.17",
  "18": "blocker.18",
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
  balance: "err.balance", salt: "err.salt", allowance: "err.allowance", reverted: "err.reverted", "salt-not-found": "err.salt",
  blocked: "gate.blocked", quote: "err.quote",
};
/** openBlocker() codes that allow abort(): no price move can fix them (review fix). */
const ABORTABLE = [15n, 16n, 17n, 18n];
const PRICE_UNCONFIRMED = 5n;

function explain(error: unknown, t: T): { rejected: boolean; message: string } {
  if (getTxErrorKind(error) === "userRejected") return { rejected: true, message: t("tx.rejected") };
  const local = error instanceof Error ? LOCAL_ERRORS[error.message] : undefined;
  if (local) return { rejected: false, message: t("tx.failed", undefined, { reason: t(local) }) };
  const name = revertName(error);
  const key = name ? ERROR_KEYS[name] : undefined;
  return { rejected: false, message: t("tx.failed", undefined, { reason: key ? t(key) : t("err.other") }) };
}

function blockerText(code: bigint | undefined, t: T) {
  if (code === undefined || code === 0n) return "";
  const key = BLOCKER_KEYS[code.toString()];
  const text = key ? t(key) : t("blocker.other", undefined, { code: code.toString() });
  return code >= 10n && !ABORTABLE.includes(code) ? `${text} · ${t("blocker.waitPrice")}` : text;
}

/** "price 12 s / 5 min / 3 h ago", or "no price" when the feed was never read (priceUpdatedAt 0). */
function priceAgeText(updatedAt: bigint | undefined, t: T) {
  if (updatedAt === undefined || updatedAt === 0n) return t("stat.priceNever");
  const age = nowSec() - updatedAt;
  if (age < 120n) return t("stat.priceAge", undefined, { s: (age < 0n ? 0n : age).toString() });
  if (age < 7200n) return t("stat.priceAgeMin", undefined, { m: (age / 60n).toString() });
  return t("stat.priceAgeH", undefined, { h: (age / 3600n).toString() });
}

// ---------------------------------------------------------------------------------------------
// Vanity salt: the market token (an EIP-1167 clone deployed by the Portal with CREATE2) must end 7777
// ---------------------------------------------------------------------------------------------
async function mineSalt(seed: Hex, impl: Address, onProgress: (tries: number) => void): Promise<Hex> {
  const initHash = keccak256(concat([CLONE_HEAD, CLONE_PUSH, impl, CLONE_TAIL]));
  const prefix = concat(["0xff", PORTAL]);
  for (let i = 0; i < 4_000_000; i++) {
    const salt = keccak256(concat([seed, toHex(i, { size: 32 })]));
    const hash = keccak256(concat([prefix, salt, initHash]));
    if (hash.slice(-4).toLowerCase() === "7777") return salt;
    if (i % 4096 === 4095) {
      onProgress(i + 1);
      await new Promise<void>((resolve) => { setTimeout(resolve, 0); });
    }
  }
  throw new Error("salt-not-found");
}

// ---------------------------------------------------------------------------------------------
// Reads. Fixed roots are read by their declared address; per-launch contracts only through
// genuine resolver handles (launcher, market-token, vault, pool, stability-pool).
// ---------------------------------------------------------------------------------------------
const symbolCache = new Map<string, Promise<string>>();
const indexCache = new Map<string, bigint>();

function parseDescription(json: string): { name: string; symbol: string } {
  try {
    const d = JSON.parse(json) as Record<string, unknown>;
    return { name: typeof d.name === "string" ? d.name : "", symbol: typeof d.symbol === "string" ? d.symbol : "" };
  } catch {
    return { name: "", symbol: "" };
  }
}

function makeApi(sdk: Sdk) {
  const factory = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: FACTORY, abi: factoryAbi, functionName, args });
  const portal = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: PORTAL, abi: portalAbi, functionName, args });
  const registry = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: REGISTRY, abi: registryAbi, functionName, args });
  const lens = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: LENS, abi: lensAbi, functionName, args });
  const config = <R,>(functionName: string, args: unknown[] = []) =>
    sdk.readContract<R>({ address: FLAP_CONFIG, abi: flapConfigAbi, functionName, args });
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

  async function loadLaunch(index: bigint): Promise<LaunchRow> {
    const h = await sdk.resolveContract("launcher", [index]);
    const r = <R,>(fn: string) => at<R>(h, launcherAbi, fn);
    const [stock, tierBps, deadline, status, levTotal, usdTotal, matched, blocker, desc] = await Promise.all([
      r<Address>("stock"), r<bigint>("tierBps"), r<bigint>("deadline"), r<bigint>("status"), r<bigint>("leverageTotal"),
      r<bigint>("dollarTotal"), r<bigint>("matchedLeverage"), r<bigint>("openBlocker"), r<string>("description").catch(() => ""),
    ]);
    const meta = parseDescription(desc);
    const row: LaunchRow = {
      index, launcher: h.address, stock, stockSymbol: await symbolOf(stock), name: meta.name, symbol: meta.symbol,
      tierBps, deadline, status: Number(status), levTotal, usdTotal, matched, blocker,
    };
    if (row.status === St.Opened) {
      const [token, ph] = await Promise.all([factory<Address>("tokenAt", [index]), sdk.resolveContract("pool", [index])]);
      const [state, paused] = await Promise.all([
        at<PoolState>(ph, poolAbi, "state"),
        registry<boolean>("mintsPaused", [ph.address]).catch(() => false),
      ]);
      Object.assign(row, { token, pool: ph.address, state, mintsPaused: paused });
    }
    return row;
  }

  async function listLaunches(): Promise<LaunchRow[]> {
    const count = await factory<bigint>("launcherCount");
    const indices: bigint[] = [];
    for (let i = count; i > 0n && indices.length < Number(LIST_LIMIT); i--) indices.push(i - 1n);
    const settled = await Promise.allSettled(indices.map((i) => loadLaunch(i)));
    const rows = settled.flatMap((s) => (s.status === "fulfilled" ? [s.value] : []));
    const failed = settled.find((s): s is PromiseRejectedResult => s.status === "rejected");
    if (!rows.length && failed) throw failed.reason;
    return rows;
  }

  async function findIndex(launcher: Address): Promise<bigint> {
    const key = launcher.toLowerCase();
    const cached = indexCache.get(key);
    if (cached !== undefined) return cached;
    const count = await factory<bigint>("launcherCount");
    const stop = count > SCAN_LIMIT ? count - SCAN_LIMIT : 0n;
    for (let hi = count; hi > stop; hi -= 20n) {
      const batch: bigint[] = [];
      for (let i = hi; i > stop && i > hi - 20n; i--) batch.push(i - 1n);
      const found = await Promise.all(batch.map((i) => factory<Address>("launcherAt", [i])));
      const pos = found.findIndex((a) => sameAddr(a, launcher));
      if (pos >= 0) { indexCache.set(key, batch[pos]); return batch[pos]; }
    }
    throw new Error("not-found");
  }

  return { factory, portal, registry, lens, config, at, symbolOf, loadLaunch, listLaunches, findIndex };
}
type Api = ReturnType<typeof makeApi>;

interface LaunchDetail {
  row: LaunchRow; withdrawLock: bigint; creator: Address; quoteToken: Address; quoteSymbol: string; quoteDecimals: number;
  capacityUsd: bigint; initialNav: bigint; matchedDollar: bigint; budgets: readonly [bigint, bigint, bigint];
  preview?: OpenPreview; canOpen: boolean; priceFresh: boolean; expectedToken: Address; token: Address;
  me?: { lev: bigint; usd: bigint; withdrawable: bigint; tokens: bigint; stake: bigint; stockBal: bigint; quoteBal: bigint };
}

async function loadLaunchDetail(api: Api, sdk: Sdk, launcher: Address, me?: Address): Promise<LaunchDetail> {
  const index = await api.findIndex(launcher);
  const row = await api.loadLaunch(index);
  const h = await sdk.resolveContract("launcher", [index]);
  const r = <R,>(fn: string, args: unknown[] = []) => api.at<R>(h, launcherAbi, fn, args);
  const [withdrawLock, creator, quoteToken, capacityUsd, initialNav, matchedDollar, budgets, preview, canOpen, priceFresh, expectedToken, token] =
    await Promise.all([
      r<bigint>("withdrawLock"), r<Address>("creator"), r<Address>("quoteToken"), r<bigint>("capacityUsd"), r<bigint>("initialNav"),
      r<bigint>("matchedDollar"), r<readonly [bigint, bigint, bigint]>("creatorBudgets"), r<OpenPreview>("preview").catch(() => undefined),
      r<boolean>("canOpen"), r<boolean>("priceFresh"), r<Address>("expectedToken"), r<Address>("token"),
    ]);
  const native = sameAddr(quoteToken, NATIVE);
  const [quoteSymbol, quoteDecimals] = native
    ? ["BNB", 18]
    : await Promise.all([api.symbolOf(quoteToken), sdk.readErc20Metadata(quoteToken, { decimalsOnly: true }).then((m) => m.decimals)]);
  const detail: LaunchDetail = {
    row, withdrawLock, creator, quoteToken, quoteSymbol, quoteDecimals, capacityUsd, initialNav, matchedDollar, budgets, preview,
    canOpen, priceFresh, expectedToken, token,
  };
  if (me) {
    const [lev, usd, withdrawable, tokens, stake, stockBal, quoteBal] = await Promise.all([
      r<bigint>("leverageOf", [me]), r<bigint>("dollarOf", [me]), r<bigint>("withdrawableOf", [me]), r<bigint>("tokenClaimableOf", [me]),
      r<bigint>("stakeClaimableOf", [me]), sdk.readErc20Balance(row.stock),
      native ? sdk.getBalance(me) : sdk.readErc20Balance(quoteToken),
    ]);
    detail.me = { lev, usd, withdrawable, tokens, stake, stockBal, quoteBal };
  }
  return detail;
}

interface MarketDetail {
  row: LaunchRow; token: Address; pool: Address; vault: Address; dollarToken: Address; inventory: bigint; circulating: bigint;
  split: readonly [number, number, number];
  me?: { tokenBal: bigint; stockBal: bigint; susdBal: bigint; staked: bigint; pending: readonly [bigint, bigint, bigint] };
}

async function loadMarket(api: Api, sdk: Sdk, token: Address, me?: Address): Promise<MarketDetail> {
  const launcher = await api.factory<Address>("launcherOfToken", [token]);
  if (sameAddr(launcher, NATIVE)) throw new Error("not-found");
  const index = await api.findIndex(launcher);
  const row = await api.loadLaunch(index);
  if (row.status !== St.Opened || !row.pool) throw new Error("not-found");
  const vh = await sdk.resolveContract("vault", [index]);
  const v = <R,>(fn: string) => api.at<R>(vh, vaultAbi, fn);
  const [inventory, circulating, split, dollarToken] = await Promise.all([
    v<bigint>("inventory"), v<bigint>("circulating"), v<readonly [number, number, number]>("taxSplit"), v<Address>("dollarToken"),
  ]);
  const detail: MarketDetail = { row, token, pool: row.pool, vault: vh.address, dollarToken, inventory, circulating, split };
  if (me) {
    const sp = await sdk.resolveContract("stability-pool", [row.pool]);
    const [tokenBal, stockBal, susdBal, staked, pending] = await Promise.all([
      sdk.readErc20Balance(token), sdk.readErc20Balance(row.stock), sdk.readErc20Balance(dollarToken),
      api.at<bigint>(sp, stabilityPoolAbi, "depositOf", [me]), api.at<readonly [bigint, bigint, bigint]>(sp, stabilityPoolAbi, "pendingOf", [me]),
    ]);
    detail.me = { tokenBal, stockBal, susdBal, staked, pending };
  }
  return detail;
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

type FixedSpender = "more-launch-factory" | "more-router";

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
  /** Exact-amount approval of a whitelisted token to a fixed spender, only when the allowance is short. */
  async function approveFixed(contractId: FixedSpender, token: Address, amount: bigint, account: Address) {
    const before = await sdk.readErc20Approval({ contractId, token });
    if (before.allowance >= amount) return;
    setTx({ phase: "approving" });
    const hash = await sdk.approveErc20({ contractId, token, amount, account });
    await wait(hash);
    const after = await sdk.readErc20Approval({ contractId, token });
    if (after.allowance < amount) throw new Error("allowance");
  }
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
  return { tx, busy, send, approveFixed, run, setTx, reset: () => setTx({ phase: "idle" }) };
}
type Tx = ReturnType<typeof useTx>;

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

/** Two-sided bar: leverage side and dollar side totals, with the matched point marked. */
function SidesBar({ lev, usd, matched, t }: { lev: bigint; usd: bigint; matched: bigint; t: T }) {
  const total = lev + usd;
  const levPct = total === 0n ? 50 : Number((lev * 100n) / total);
  const matchPct = lev === 0n ? 0 : Number((matched * 100n) / lev);
  return <div>
    <div className="flex justify-between text-xs text-white/60">
      <span>{t("side.lev")} {fmt(lev, 18, 2)}</span><span>{t("side.usd")} {fmt(usd, 18, 2)}</span>
    </div>
    <div className="relative mt-1 h-2 w-full overflow-hidden rounded bg-[#303236]">
      <div className="absolute inset-y-0 left-0 bg-[#D0FF00]" style={{ width: `${levPct}%` }} />
      <div className="absolute inset-y-0 left-0 bg-white/30" style={{ width: `${(levPct * matchPct) / 100}%` }} />
    </div>
    <div className="mt-1 text-xs text-white/50">{t("launch.matched", undefined, { amount: fmt(matched, 18, 2) })}</div>
  </div>;
}

/** Leverage on the band: buy line, target, sell line. */
function BandBar({ state, t }: { state: PoolState; t: T }) {
  const { buy, target, sell } = state.effBand;
  const lo = buy - (target - buy), hi = sell + (sell - target);
  const pos = (v: bigint) => {
    const clamped = v < lo ? lo : v > hi ? hi : v;
    return hi === lo ? 50 : Number(((clamped - lo) * 100n) / (hi - lo));
  };
  return <div>
    <div className="relative h-2 w-full rounded bg-[#303236]">
      <div className="absolute inset-y-0 bg-white/20" style={{ left: `${pos(buy)}%`, width: `${pos(sell) - pos(buy)}%` }} />
      <div className="absolute -top-1 h-4 w-1 rounded bg-[#D0FF00]" style={{ left: `calc(${pos(state.leverage)}% - 2px)` }} />
    </div>
    <div className="mt-1 flex justify-between text-xs text-white/50">
      <span>{t("band.buy")} {fmtLev(buy)}</span><span>{t("band.target")} {fmtLev(target)}</span><span>{t("band.sell")} {fmtLev(sell)}</span>
    </div>
  </div>;
}

function ZoneChip({ zone, t }: { zone: number; t: T }) {
  if (zone === 1) return <StatusBadge tone="warning">{t("zone.sell")}</StatusBadge>;
  if (zone === 2) return <StatusBadge tone="warning">{t("zone.buy")}</StatusBadge>;
  return <StatusBadge tone="success">{t("zone.in")}</StatusBadge>;
}

function StatusChip({ status, t }: { status: number; t: T }) {
  const tab = tabOf(status);
  const tone = tab === "live" ? "success" : tab === "ready" ? "warning" : tab === "ended" ? "danger" : "neutral";
  return <StatusBadge tone={tone}>{t(STATUS_KEYS[tab])}</StatusBadge>;
}

function LoadError({ error, onRetry, t }: { error: unknown; onRetry: () => void; t: T }) {
  const notFound = error instanceof Error && error.message === "not-found";
  return <Alert tone={notFound ? "warning" : "danger"}>
    <div className="flex flex-wrap items-center gap-3">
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

// ---------------------------------------------------------------------------------------------
// `/` Markets (UI-PLAN §2.3)
// ---------------------------------------------------------------------------------------------
const TABS: ListTab[] = ["raising", "ready", "live", "ended"];

function LaunchCard({ row, t, locale, onOpen }: { row: LaunchRow; t: T; locale: string; onOpen: () => void }) {
  const now = nowSec();
  const readyUntil = row.deadline + 4n * 86_400n;
  return <button type="button" onClick={onOpen} className="w-full min-w-0 rounded-md border border-white/10 bg-black/50 p-4 text-left hover:border-[#D0FF00]/60">
    <div className="flex flex-wrap items-center gap-2">
      <span className="break-all text-base font-semibold">{row.symbol || row.stockSymbol}</span>
      <StatusBadge>{tierLabel(row.tierBps)}</StatusBadge>
      <StatusChip status={row.status} t={t} />
    </div>
    <div className="mt-1 text-xs text-white/50">{t("card.stock", undefined, { stock: row.stockSymbol })}</div>
    <div className="mt-3"><SidesBar lev={row.levTotal} usd={row.usdTotal} matched={row.matched} t={t} /></div>
    <div className="mt-2 text-xs text-white/60">
      {row.status === St.Ready
        ? t("card.openBy", undefined, { date: fmtDate(readyUntil, locale) })
        : t("card.deadline", undefined, { date: fmtDate(row.deadline, locale) })}
      {row.deadline > now && row.status <= St.Locked ? <span> · <Countdown targetTimeMs={Number(row.deadline) * 1000} /></span> : null}
    </div>
    {row.status === St.Ready && row.blocker !== 0n ? <div className="mt-2 text-xs text-[#FFD166]">{blockerText(row.blocker, t)}</div> : null}
  </button>;
}

function MarketCard({ row, t, onOpen }: { row: LaunchRow; t: T; onOpen: () => void }) {
  const s = row.state;
  const mintOpen = Boolean(s && s.mintPriceFresh && !s.priceJumpPending && !row.mintsPaused && s.leverage >= s.effBand.buy);
  return <button type="button" onClick={onOpen} className="w-full min-w-0 rounded-md border border-white/10 bg-black/50 p-4 text-left hover:border-[#D0FF00]/60">
    <div className="flex flex-wrap items-center gap-2">
      <span className="break-all text-base font-semibold">{row.symbol || row.stockSymbol}</span>
      <StatusBadge>{tierLabel(row.tierBps)}</StatusBadge>
      {s ? <ZoneChip zone={s.zone} t={t} /> : null}
      {s && !mintOpen ? <StatusBadge tone="warning">{t("chip.mintClosed")}</StatusBadge> : null}
      {s && !s.mintPriceFresh ? <StatusBadge tone="warning">{t("chip.stale")}</StatusBadge> : null}
      {s?.priceJumpPending ? <StatusBadge tone="warning">{t("chip.jump")}</StatusBadge> : null}
    </div>
    <div className="mt-1 text-xs text-white/50">{t("card.stock", undefined, { stock: row.stockSymbol })}</div>
    {s ? <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-3">
      <Stat label={t("stat.nav")} value={fmtUsd(s.nav)} />
      <Stat label={t("stat.leverage")} value={fmtLev(s.leverage)} sub={t("card.target", undefined, { lev: fmtLev(s.effBand.target) })} />
      <Stat label={t("stat.backing")} value={fmtPct(s.backing, 1)} />
      <Stat label={t("stat.funding")} value={fmtPct(s.fundingRate)} />
      <Stat label={t("stat.price")} value={fmtUsd(s.price)} sub={priceAgeText(s.priceUpdatedAt, t)} />
    </div> : null}
  </button>;
}

function Home({ api, t, locale, push }: { api: Api; t: T; locale: string; push: (path: string) => void }) {
  const list = useLoad(() => api.listLaunches(), [], REFRESH_MS * 2);
  const [picked, setPicked] = useState<ListTab>();
  const [query, setQuery] = useState("");
  const rows = useMemo(() => list.data ?? [], [list.data]);
  const counts = useMemo(() => {
    const c: Record<ListTab, number> = { raising: 0, ready: 0, live: 0, ended: 0 };
    for (const r of rows) c[tabOf(r.status)] += 1;
    return c;
  }, [rows]);
  const tab: ListTab = picked ?? (counts.live > 0 ? "live" : "raising");
  const q = query.trim().toLowerCase();
  const shown = rows.filter((r) => tabOf(r.status) === tab
    && (!q || r.symbol.toLowerCase().includes(q) || r.stockSymbol.toLowerCase().includes(q) || r.name.toLowerCase().includes(q)));
  return <div className="space-y-4">
    <div className="flex flex-wrap items-center gap-3">
      <h1 className="text-xl font-semibold">{t("markets.title")}</h1>
      <div className="relative min-w-[10rem] flex-1">
        <Search className="pointer-events-none absolute left-3 top-3.5 h-4 w-4 text-white/40" />
        <Input className="pl-9" value={query} onChange={(e) => setQuery(e.target.value)} placeholder={t("markets.search")} aria-label={t("markets.search")} />
      </div>
      <Button onClick={() => push("/create")}>{t("nav.create")}</Button>
    </div>
    <p className="text-sm text-white/60">{t("markets.intro")}</p>
    <div className="flex flex-wrap gap-2" role="tablist">
      {TABS.map((k) => <Button key={k} size="sm" variant={k === tab ? "default" : "outline"} role="tab" aria-selected={k === tab} onClick={() => setPicked(k)}>
        {t(STATUS_KEYS[k])} ({counts[k]})
      </Button>)}
    </div>
    {list.error && !list.data ? <LoadError error={list.error} onRetry={list.reload} t={t} /> : null}
    {list.loading && !list.data && !list.error ? <Skeleton /> : null}
    {list.data && shown.length === 0 ? <Alert tone="info">{rows.length ? t("markets.emptyTab") : t("empty.markets")}</Alert> : null}
    <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
      {shown.map((r) => r.status === St.Opened && r.token
        ? <MarketCard key={r.launcher} row={r} t={t} onOpen={() => push(`/market/${r.token}`)} />
        : <LaunchCard key={r.launcher} row={r} t={t} locale={locale} onOpen={() => push(`/launch/${r.launcher}`)} />)}
    </div>
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/create` Open a market (UI-PLAN §2.4)
// ---------------------------------------------------------------------------------------------
interface StockOption { address: Address; symbol: string }
interface QuoteEnv {
  options: { address: Address; symbol: string; decimals: number }[];
  lockFee: bigint; price?: bigint; quoteUsd?: bigint; quoteFlap?: bigint;
}

function suggestSymbol(stockSymbol: string, tier: number) {
  let s = stockSymbol.toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (s.length > 2 && s.endsWith("B")) s = s.slice(0, -1);
  return `${s.slice(0, 13)}${tier === 1 ? "2X" : "15X"}`;
}
const byteLength = (s: string) => (toHex(s).length - 2) / 2;
const withSym = (label: string, sym?: string) => (sym ? `${label} (${sym})` : label);

function Field({ label, hint, children }: { label: string; hint?: ReactNode; children: ReactNode }) {
  return <label className="block min-w-0 space-y-1">
    <span className="text-xs text-white/60">{label}</span>
    {children}
    {hint ? <span className="block break-words text-xs text-white/45">{hint}</span> : null}
  </label>;
}
const selectClass = "h-11 w-full rounded-[6px] border border-[#303236] bg-black px-3 text-sm font-semibold text-white";

function Create({ sdk, api, t, push }: { sdk: Sdk; api: Api; t: T; push: (path: string) => void }) {
  const tx = useTx(sdk, t);
  const stocks = useLoad<StockOption[]>(async () => {
    const count = await api.factory<bigint>("stockCount");
    const n = count > 32n ? 32 : Number(count);
    const list = await Promise.all(Array.from({ length: n }, (_, i) => api.factory<Address>("stockAt", [BigInt(i)])));
    return Promise.all(list.map(async (address) => ({ address, symbol: await api.symbolOf(address) })));
  }, []);
  const [stockPick, setStockPick] = useState<Address>();
  const stock = stockPick ?? stocks.data?.[0]?.address;
  const stockSymbol = stocks.data?.find((s) => sameAddr(s.address, stock))?.symbol ?? "";
  const [tier, setTier] = useState(1);
  const [name, setName] = useState("");
  const [symbolEdit, setSymbolEdit] = useState<string>();
  const symbol = symbolEdit ?? (stockSymbol ? suggestSymbol(stockSymbol, tier) : "");
  const [meta, setMeta] = useState("");
  const createAllowance = useAllowance(sdk, "more-launch-factory", stock, tx.tx.phase);
  const [uploading, setUploading] = useState(false);
  const [uploadError, setUploadError] = useState(false);
  const [taxBps, setTaxBps] = useState(100);
  const [capText, setCapText] = useState("100000");
  const [navText, setNavText] = useState("1");
  const [period, setPeriod] = useState(259_200);
  const [quotePick, setQuotePick] = useState<Address>();
  const [backText, setBackText] = useState("");
  const [quoteText, setQuoteText] = useState("");
  const [feeText, setFeeText] = useState("");
  const [mining, setMining] = useState<number | null>(null);

  const capacityUsd = parseAmount(capText) ?? 0n;
  const initialNav = parseAmount(navText) ?? 0n;
  const env = useLoad<QuoteEnv | undefined>(async () => {
    if (!stock) return undefined;
    const lockFee = await api.portal<bigint>("SALT_LOCK_FEE");
    const candidates: Address[] = [NATIVE, USD_QUOTE];
    const checked = await Promise.all(candidates.map(async (q) => {
      const [supported, route, flap] = await Promise.all([
        api.config<boolean>("isQuoteSupported", [q]), api.config<boolean>("hasRoute", [q, stock]),
        api.portal<readonly [boolean, bigint]>("launchQuoteConfig", [0, q]),
      ]).catch(() => [false, false, [false, 0n] as const] as const);
      if (!supported || !route || !flap[0]) return null;
      const native = sameAddr(q, NATIVE);
      const decimals = native ? 18 : (await sdk.readErc20Metadata(q, { decimalsOnly: true })).decimals;
      return { address: q, symbol: native ? "BNB" : await api.symbolOf(q), decimals };
    }));
    const options = checked.flatMap((o) => (o ? [o] : []));
    return { options, lockFee };
  }, [stock]);
  const options = env.data?.options ?? [];
  const quoteOpt = options.find((o) => sameAddr(o.address, quotePick)) ?? options[0];
  const quote = quoteOpt?.address;
  const native = sameAddr(quote, NATIVE);
  const qDec = quoteOpt?.decimals ?? 18;

  const ready = Boolean(stock && quote && capacityUsd > 0n && initialNav > 0n);
  const mins = useLoad(async () => {
    if (!stock || !quote || !ready) return undefined;
    const [m, price, qMkt, qFlap] = await Promise.all([
      api.factory<readonly [bigint, bigint, bigint, bigint]>("minimums", [stock, tier, capacityUsd, initialNav, quote]),
      api.config<readonly [bigint, bigint]>("quoteUsd", [stock, stock]).then((r) => r[0]).catch(() => undefined),
      api.config<readonly [bigint, bigint]>("quoteUsd", [quote, stock]).then((r) => r[0]).catch(() => undefined),
      api.portal<readonly [boolean, bigint]>("launchQuoteConfig", [0, quote]).then((r) => r[1]).catch(() => undefined),
    ]);
    return { backing: m[0], quote: m[1], fee: m[2], supply: m[3], price, qMkt, qFlap };
  }, [stock, quote, tier, capacityUsd.toString(), initialNav.toString()]);

  // Suggested deposits: the larger of the minimums and an r = 1 sizing plus 15% (UI-PLAN §2.4 step 5).
  const plan = useMemo(() => {
    const m = mins.data;
    if (!m) return undefined;
    let sugBacking = (m.backing * 115n) / 110n, sugQuote = (m.quote * 115n) / 110n;
    let useBacking: bigint | undefined, useQuote: bigint | undefined;
    if (m.price && m.qMkt && m.qFlap) {
      const poolUsd = (m.backing * m.price * 10_000n) / WAD / 11_000n; // the minimum carries +10% headroom
      const poolUsdR1 = sqrtB((poolUsd * poolUsd * m.qFlap) / m.qMkt);
      const sugUsd = (poolUsdR1 * 115n) / 100n;
      sugBacking = maxB(m.backing, ceilDiv(sugUsd * WAD, m.price));
      sugQuote = maxB(m.quote, ceilDiv(sugUsd * 10n ** BigInt(qDec), m.qMkt));
      const openUsd = (poolUsd * 102n) / 100n; // slice at the floor + 2%
      useBacking = ceilDiv(openUsd * WAD, m.price);
      useQuote = ceilDiv(openUsd * 10n ** BigInt(qDec), m.qMkt);
    }
    return { sugBacking, sugQuote, sugFee: m.fee, useBacking, useQuote, useFee: m.fee };
  }, [mins.data, qDec]);

  const backing = backText ? parseAmount(backText) : plan?.sugBacking ?? null;
  const quoteBudget = quoteText ? parseAmount(quoteText, qDec) : plan?.sugQuote ?? null;
  const feeStock = feeText ? parseAmount(feeText) : plan?.sugFee ?? null;
  const lockFee = env.data?.lockFee;
  const value = lockFee !== undefined && quoteBudget !== null ? lockFee + (native ? quoteBudget : 0n) : undefined;
  const lock = withdrawLockOf(period);

  const problems: string[] = [];
  if (!stock) problems.push(t("create.err.stock"));
  if (stock && env.data && !options.length) problems.push(t("create.err.noQuote"));
  if (byteLength(name.trim()) < 1 || byteLength(name.trim()) > 32) problems.push(t("create.err.name"));
  if (!/^[A-Z0-9]{1,16}$/.test(symbol)) problems.push(t("create.err.symbol"));
  if (!meta) problems.push(t("create.err.image"));
  if (capacityUsd < 1_000n * WAD) problems.push(t("create.err.capacity"));
  if (initialNav < 10n ** 16n || initialNav > 10n ** 22n) problems.push(t("create.err.nav"));
  if (mins.data && backing !== null && backing < mins.data.backing) problems.push(t("create.err.below", undefined, { item: t("cost.backing") }));
  if (mins.data && quoteBudget !== null && quoteBudget < mins.data.quote) problems.push(t("create.err.below", undefined, { item: t("cost.poolQuote") }));
  if (mins.data && feeStock !== null && feeStock < mins.data.fee) problems.push(t("create.err.below", undefined, { item: t("cost.launchFee") }));
  if (backing === null || quoteBudget === null || feeStock === null) problems.push(t("create.err.amount"));
  if (value !== undefined && value > MAX_VALUE_WEI) problems.push(t("create.err.value"));
  if ((backing ?? 0n) + (feeStock ?? 0n) > MAX_APPROVAL || (!native && (quoteBudget ?? 0n) > MAX_APPROVAL)) problems.push(t("create.err.approval"));

  async function upload(file: File | undefined) {
    if (!file) return;
    setUploading(true);
    setUploadError(false);
    try { setMeta((await sdk.uploadImage(file)).cid); } catch { setUploadError(true); } finally { setUploading(false); }
  }

  async function create() {
    const account = sdk.wallet.address;
    if (!account || !stock || !quote || backing === null || quoteBudget === null || feeStock === null || value === undefined) return;
    let launcher: Address | undefined;
    await tx.run(async () => {
      const [stockBal, nativeBal] = await Promise.all([sdk.readErc20Balance(stock), sdk.getBalance(account)]);
      if (stockBal < backing + feeStock || nativeBal < value) throw new Error("balance");
      if (!native && (await sdk.readErc20Balance(quote)) < quoteBudget) throw new Error("balance");
      const impl = await api.factory<Address>("tokenImpl");
      // Any wallet can lock a Flap salt for SALT_LOCK_FEE before us (SPEC-FLAP §3.4 step 12): mine again while
      // the mined salt is already locked. Each Create press mines a fresh salt, so a front-run only costs a retry.
      let salt: Hex | undefined;
      for (let attempt = 0; attempt < 3 && !salt; attempt++) {
        setMining(0);
        const seed = keccak256(toHex(`${account}:${Date.now()}:${Math.random()}:${attempt}`));
        const mined = await mineSalt(seed, impl, (n) => setMining(n));
        const [locker] = await api.portal<readonly [Address, number, boolean]>("getSaltLock", [mined]);
        if (/^0x0{40}$/i.test(locker)) salt = mined;
      }
      setMining(null);
      if (!salt) throw new Error("salt");
      const predicted = await api.factory<Address>("predictToken", [salt]);
      if (!predicted.toLowerCase().endsWith("7777")) throw new Error("salt");
      launcher = await api.factory<Address>("predictLauncher", [account, salt]);
      await tx.approveFixed("more-launch-factory", stock, backing + feeStock, account);
      if (!native) await tx.approveFixed("more-launch-factory", quote, quoteBudget, account);
      // abi.encode(LaunchConfig) (SPEC-FLAP §2.1); the escrow period is the struct's `window` field.
      const data = encodeAbiParameters(launchConfigParams, [{
        stock, tier, name: name.trim(), symbol, meta, salt, quoteToken: quote, quoteBudget, backingStock: backing, feeStock,
        capacityUsd, initialNav, taxBps, window: period,
      }]);
      await tx.send({ address: PORTAL, abi: portalAbi, functionName: "newLauncher", args: [FACTORY, data], value });
    }, () => { if (launcher) push(`/launch/${launcher}`); });
    setMining(null);
  }

  const busy = tx.busy || mining !== null || uploading;
  return <div className="space-y-4">
    <h1 className="text-xl font-semibold">{t("create.title")}</h1>
    <p className="text-sm text-white/60">{t("create.intro")}</p>
    {stocks.error ? <LoadError error={stocks.error} onRetry={stocks.reload} t={t} /> : null}
    <Card><CardHeader><CardTitle>{t("create.step1")}</CardTitle></CardHeader><CardContent className="grid gap-3 sm:grid-cols-2">
      <Field label={t("create.stock")}>
        <select className={selectClass} value={stock ?? ""} onChange={(e) => setStockPick(e.target.value as Address)} disabled={!stocks.data?.length}>
          {(stocks.data ?? []).map((s) => <option key={s.address} value={s.address}>{s.symbol}</option>)}
        </select>
      </Field>
      <Field label={t("create.tier")} hint={tier === 1 ? t("create.band2x") : t("create.band15x")}>
        <select className={selectClass} value={tier} onChange={(e) => setTier(e.target.value === "0" ? 0 : 1)}>
          <option value={1}>2x</option><option value={0}>1.5x</option>
        </select>
      </Field>
    </CardContent></Card>
    <Card><CardHeader><CardTitle>{t("create.step2")}</CardTitle></CardHeader><CardContent className="grid gap-3 sm:grid-cols-2">
      <Field label={t("create.name")} hint={t("create.nameHint")}><Input value={name} maxLength={32} onChange={(e) => setName(e.target.value)} /></Field>
      <Field label={t("create.symbol")} hint={t("create.symbolHint")}>
        <Input value={symbol} maxLength={16} onChange={(e) => setSymbolEdit(e.target.value.toUpperCase())} />
      </Field>
      <Field label={t("create.image")} hint={uploadError ? t("create.imageFailed") : t("create.imageHint")}>
        <input type="file" accept="image/png,image/jpeg,image/gif,image/webp" disabled={uploading} className="sr-only"
          onChange={(e) => { void upload(e.target.files?.[0]); }} />
        <span className="flex h-11 w-full cursor-pointer items-center rounded-[6px] border border-[#303236] bg-black px-3 text-sm font-semibold text-white">
          {uploading ? t("create.imageUploading") : meta ? t("create.imageDone") : t("create.imagePick")}
        </span>
      </Field>
      <Field label={t("create.tax")}>
        <select className={selectClass} value={taxBps} onChange={(e) => setTaxBps(TAXES.find((x) => String(x) === e.target.value) ?? 100)}>
          {TAXES.map((x) => <option key={x} value={x}>{fmtBpsPct(x)}</option>)}
        </select>
      </Field>
    </CardContent></Card>
    <Card><CardHeader><CardTitle>{t("create.step3")}</CardTitle></CardHeader><CardContent className="grid gap-3 sm:grid-cols-2">
      <Field label={t("create.capacity")} hint={t("create.capacityHint")}><Input inputMode="decimal" value={capText} onChange={(e) => setCapText(e.target.value)} /></Field>
      <Field label={t("create.nav")} hint={t("create.navHint")}><Input inputMode="decimal" value={navText} onChange={(e) => setNavText(e.target.value)} /></Field>
      <Field label={t("create.period")} hint={t("rule.lock", undefined, { lock: fmtDuration(lock, t), days: Math.ceil((lock + 4 * 86_400) / 86_400) })}>
        <select className={selectClass} value={period} onChange={(e) => setPeriod(WINDOWS.find((x) => String(x) === e.target.value) ?? 259_200)}>
          {WINDOWS.map((x) => <option key={x} value={x}>{fmtDuration(x, t)}</option>)}
        </select>
      </Field>
      <Field label={t("create.quote")} hint={t("create.quoteHint")}>
        <select className={selectClass} value={quote ?? ""} onChange={(e) => setQuotePick(e.target.value as Address)} disabled={!options.length}>
          {options.map((o) => <option key={o.address} value={o.address}>{o.symbol}</option>)}
        </select>
      </Field>
      <div className="sm:col-span-2 text-xs text-white/55">
        {t("create.supply", undefined, { supply: mins.data ? fmt(mins.data.supply, 18, 0) : "-" })}
      </div>
    </CardContent></Card>
    <Card><CardHeader><CardTitle>{t("create.step4")}</CardTitle></CardHeader><CardContent className="space-y-3">
      {mins.error ? <LoadError error={mins.error} onRetry={mins.reload} t={t} /> : null}
      <div className="grid gap-3 sm:grid-cols-3">
        <Field label={withSym(t("cost.backing"), stockSymbol)} hint={t("create.min", undefined, { amount: fmt(mins.data?.backing) })}>
          <Input inputMode="decimal" value={backText || (plan ? formatUnits(plan.sugBacking, 18) : "")} onChange={(e) => setBackText(e.target.value)} />
        </Field>
        <Field label={withSym(t("cost.poolQuote"), quoteOpt?.symbol)} hint={t("create.min", undefined, { amount: fmt(mins.data?.quote, qDec) })}>
          <Input inputMode="decimal" value={quoteText || (plan ? formatUnits(plan.sugQuote, qDec) : "")} onChange={(e) => setQuoteText(e.target.value)} />
        </Field>
        <Field label={withSym(t("cost.launchFee"), stockSymbol)} hint={t("create.min", undefined, { amount: fmt(mins.data?.fee) })}>
          <Input inputMode="decimal" value={feeText || (plan ? formatUnits(plan.sugFee, 18) : "")} onChange={(e) => setFeeText(e.target.value)} />
        </Field>
      </div>
      <Button size="sm" variant="secondary" onClick={() => { setBackText(""); setQuoteText(""); setFeeText(""); }}>{t("create.useSuggested")}</Button>
    </CardContent></Card>
    <Card><CardHeader><CardTitle>{t("create.step5")}</CardTitle></CardHeader><CardContent>
      <Line label={t("cost.lockFee")}>{fmt(lockFee)} BNB</Line>
      <Line label={t("cost.poolQuote")}>{fmt(quoteBudget ?? undefined, qDec)} {quoteOpt?.symbol}</Line>
      <Line label={t("cost.backing")}>{fmt(backing ?? undefined)} {stockSymbol}</Line>
      <Line label={t("cost.launchFee")}>{fmt(feeStock ?? undefined)} {stockSymbol}</Line>
      <Line label={t("cost.totalBnb")}>{fmt(value)} BNB</Line>
      <Line label={t("confirm.allowance")}>{fmt(createAllowance.data)} {stockSymbol}</Line>
      <Line label={t("cost.approve", undefined, { symbol: stockSymbol })}>
        {backing !== null && feeStock !== null ? fmt(backing + feeStock) : "-"} {stockSymbol} → <span className="inline-flex items-center gap-1">{short(FACTORY)}<CopyButton value={FACTORY} /></span>
      </Line>
      <Line label={t("cost.expectedUse")}>
        {plan?.useBacking !== undefined ? `${fmt(plan.useBacking)} ${stockSymbol} · ${fmt(plan.useQuote, qDec)} ${quoteOpt?.symbol ?? ""} · ${fmt(plan.useFee)} ${stockSymbol}` : "-"}
      </Line>
      <Line label={t("cost.expectedRefund")}>
        {plan?.useBacking !== undefined && plan.useQuote !== undefined && backing !== null && quoteBudget !== null && feeStock !== null
          ? `${fmt(maxB(backing - plan.useBacking, 0n) + maxB(feeStock - plan.useFee, 0n))} ${stockSymbol} · ${fmt(maxB(quoteBudget - plan.useQuote, 0n), qDec)} ${quoteOpt?.symbol ?? ""}`
          : "-"}
      </Line>
      <p className="mt-2 text-xs text-white/55">{t("cost.returned")}</p>
      {mins.data ? <p className="mt-1 text-xs">
        {backing !== null && quoteBudget !== null && backing >= mins.data.backing && quoteBudget >= mins.data.quote ? t("floor.ok") : t("floor.low")}
      </p> : null}
    </CardContent></Card>
    <WalletGate sdk={sdk} t={t} />
    {problems.length && ready ? <Alert tone="warning"><ul className="list-disc pl-4">{problems.map((p) => <li key={p}>{p}</li>)}</ul></Alert> : null}
    {mining !== null ? <Alert tone="info">{t("create.mining", undefined, { n: mining })}</Alert> : null}
    <TxNote tx={tx.tx} t={t} />
    <Button className="w-full" disabled={busy || problems.length > 0 || !canSign(sdk)} loading={busy} onClick={() => { void create(); }}>
      {t("create.submit")}
    </Button>
    <RiskUpgrade t={t} />
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/launch/<launcher>` Launch page (UI-PLAN §2.5)
// ---------------------------------------------------------------------------------------------
function useAllowance(sdk: Sdk, contractId: FixedSpender, token: Address | undefined, nonce: unknown) {
  const connected = sdk.wallet.isConnected;
  return useLoad(async () => (token && connected && !sameAddr(token, NATIVE) ? (await sdk.readErc20Approval({ contractId, token })).allowance : undefined),
    [contractId, token, connected, nonce]);
}

function SidePicker({ side, setSide, t }: { side: 0 | 1; setSide: (s: 0 | 1) => void; t: T }) {
  return <div className="flex flex-wrap gap-2">
    <Button size="sm" variant={side === 0 ? "default" : "outline"} onClick={() => setSide(0)}>{t("side.lev")}</Button>
    <Button size="sm" variant={side === 1 ? "default" : "outline"} onClick={() => setSide(1)}>{t("side.usd")}</Button>
  </div>;
}

function LaunchPage({ sdk, api, t, locale, push, launcher, initialSide }: {
  sdk: Sdk; api: Api; t: T; locale: string; push: (path: string) => void; launcher: Address; initialSide: 0 | 1;
}) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadLaunchDetail(api, sdk, launcher, me), [launcher, me], REFRESH_MS);
  const [side, setSide] = useState<0 | 1>(initialSide);
  const [amountText, setAmountText] = useState("");
  const [kind, setKind] = useState<0 | 1 | 2>(0);
  const [topText, setTopText] = useState("");
  const [toText, setToText] = useState("");
  const stockAllowance = useAllowance(sdk, "more-launch-factory", d.data?.row.stock, tx.tx.phase);
  const quoteAllowance = useAllowance(sdk, "more-launch-factory", d.data?.quoteToken, tx.tx.phase);

  if (d.error && !d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><Skeleton /></div>;
  const x = d.data, row = x.row, m = x.me;
  const stockSym = row.stockSymbol;
  const amount = parseAmount(amountText);
  const topAmount = parseAmount(topText, kind === 2 ? x.quoteDecimals : 18);
  const isCreator = Boolean(me && sameAddr(me, x.creator));
  const native = sameAddr(x.quoteToken, NATIVE);
  const raising = row.status === St.Escrow || row.status === St.Locked;
  const p = x.preview;
  const lStar = p?.matchedLeverage ?? row.matched;
  const dm = p?.matchedDollar ?? x.matchedDollar;
  const myLevRefund = m && row.levTotal > 0n ? ((row.levTotal - (lStar > row.levTotal ? row.levTotal : lStar)) * m.lev) / row.levTotal : 0n;
  const myUsdRefund = m && row.usdTotal > 0n ? ((row.usdTotal - (dm > row.usdTotal ? row.usdTotal : dm)) * m.usd) / row.usdTotal : 0n;
  const share = (mine: bigint, total: bigint) => (total === 0n ? "-" : fmtPct((mine * WAD) / total, 2));
  const tokenLabel = row.symbol || t("launch.marketToken");

  async function launcherCall(functionName: string, args: unknown[] = []) {
    await tx.run(async () => {
      const launcherHandle = await sdk.resolveContract("launcher", [row.index]);
      if (!sameAddr(launcherHandle.address, launcher)) throw new Error("not-found");
      await tx.send({ contract: launcherHandle, abi: launcherAbi, functionName, args });
    }, d.reload);
  }
  async function escrow() {
    const account = sdk.wallet.address;
    if (!account || amount === null || amount < MIN_ESCROW) return;
    await tx.run(async () => {
      if ((await sdk.readErc20Balance(row.stock)) < amount) throw new Error("balance");
      await tx.approveFixed("more-launch-factory", row.stock, amount, account);
      await tx.send({ address: FACTORY, abi: factoryAbi, functionName: "escrow", args: [launcher, side, amount] });
    }, () => { setAmountText(""); d.reload(); });
  }
  async function topUp() {
    const account = sdk.wallet.address;
    if (!account || topAmount === null || topAmount === 0n) return;
    await tx.run(async () => {
      if (kind !== 2) await tx.approveFixed("more-launch-factory", row.stock, topAmount, account);
      else if (!native) await tx.approveFixed("more-launch-factory", x.quoteToken, topAmount, account);
      await tx.send({
        address: FACTORY, abi: factoryAbi, functionName: "topUp", args: [launcher, kind, topAmount],
        value: kind === 2 && native ? topAmount : undefined,
      });
    }, () => { setTopText(""); d.reload(); });
  }

  const myEscrow = side === 0 ? m?.lev ?? 0n : m?.usd ?? 0n;
  // manifest.json caps: the host rejects an approval above 1e23 or a value above 100 BNB (review fix, as in the create form).
  const escrowCap = amount !== null && amount > MAX_APPROVAL ? t("cap.approval") : null;
  const topCap = topAmount === null ? null : kind === 2 && native ? (topAmount > MAX_VALUE_WEI ? t("cap.value") : null)
    : topAmount > MAX_APPROVAL ? t("cap.approval") : null;
  const canWithdraw = Boolean(m && (m.withdrawable > 0n || m.tokens > 0n));
  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <Card><CardContent className="space-y-2 pt-5">
      <div className="flex flex-wrap items-center gap-2">
        <h1 className="break-all text-xl font-semibold">{tokenLabel}</h1>
        <StatusBadge>{tierLabel(row.tierBps)}</StatusBadge>
        <StatusChip status={row.status} t={t} />
        {row.status === St.Locked ? <StatusBadge tone="warning">{t("launch.locked")}</StatusBadge> : null}
      </div>
      <div className="text-sm text-white/60">{t("card.stock", undefined, { stock: stockSym })}</div>
      <div className="text-sm">
        {t("card.deadline", undefined, { date: fmtDate(row.deadline, locale) })}
        {raising ? <span> · <Countdown targetTimeMs={Number(row.deadline) * 1000} /></span> : null}
      </div>
      {row.status === St.Ready ? <div className="text-sm">{t("card.openBy", undefined, { date: fmtDate(row.deadline + 4n * 86_400n, locale) })}</div> : null}
      <AddressLine label={t("addr.launcher")} value={launcher} />
      <AddressLine label={t("addr.token")} value={sameAddr(x.token, NATIVE) ? x.expectedToken : x.token} />
      <RiskUpgrade t={t} />
    </CardContent></Card>

    <div className="grid gap-3 md:grid-cols-2">
      {([0, 1] as const).map((s) => <Card key={s}><CardContent className="space-y-1 pt-5">
        <div className="font-semibold">{s === 0 ? t("side.lev") : t("side.usd")}</div>
        <div className="text-xs text-white/55">{s === 0 ? t("side.lev.gets", undefined, { symbol: tokenLabel }) : t("side.usd.gets")}</div>
        <Line label={t("launch.total")}>{fmt(s === 0 ? row.levTotal : row.usdTotal)} {stockSym}</Line>
        <Line label={t("launch.mine")}>{m ? `${fmt(s === 0 ? m.lev : m.usd)} ${stockSym}` : "-"}</Line>
        <Line label={t("launch.share")}>{m ? share(s === 0 ? m.lev : m.usd, s === 0 ? row.levTotal : row.usdTotal) : "-"}</Line>
      </CardContent></Card>)}
    </div>

    <Card><CardContent className="space-y-1 pt-5">
      <SidesBar lev={row.levTotal} usd={row.usdTotal} matched={lStar} t={t} />
      <p className="pt-2 text-sm">{t("rule.open")}</p>
      <p className="text-sm text-white/60">{t("rule.refund")}</p>
      <p className="text-sm text-white/60">{t("rule.fail")}</p>
      <p className="text-sm text-white/60">{t("rule.lock", undefined, { lock: fmtDuration(Number(x.withdrawLock), t), days: Math.ceil((Number(x.withdrawLock) + 4 * 86_400) / 86_400) })}</p>
      {p ? <div className="pt-2">
        <Line label={t("launch.matchedLev")}>{fmt(p.matchedLeverage)} {stockSym}</Line>
        <Line label={t("launch.matchedUsd")}>{fmt(p.matchedDollar)} {stockSym}</Line>
        <Line label={t("cost.backing")}>{fmt(p.backingUsed)} {stockSym}</Line>
        <Line label={t("cost.poolQuote")}>{fmt(p.poolQuote, x.quoteDecimals)} {x.quoteSymbol}</Line>
        <Line label={t("cost.launchFee")}>{fmt(p.launchFee)} {stockSym}</Line>
        <Line label={t("launch.myRefund")}>{m ? `${fmt(myLevRefund + myUsdRefund)} ${stockSym}` : "-"}</Line>
        <p className="text-xs">{p.meetsFloor ? t("floor.ok") : t("floor.low")}{p.priceFresh ? "" : ` · ${t("blocker.3")}`}</p>
      </div> : null}
    </CardContent></Card>

    {row.status === St.Ready ? <Card><CardContent className="space-y-3 pt-5">
      {x.canOpen ? <p className="text-sm">{t("launch.canOpen")}</p> : <Alert tone="warning">{blockerText(row.blocker, t)}</Alert>}
      <div className="flex flex-wrap gap-2">
        <Button disabled={!(x.canOpen || row.blocker === PRICE_UNCONFIRMED) || tx.busy || !canSign(sdk)} loading={tx.busy} onClick={() => { void launcherCall("open"); }}>{t("action.open")}</Button>
        {ABORTABLE.includes(row.blocker) ? <Button variant="destructive" disabled={tx.busy || !canSign(sdk)} onClick={() => { void launcherCall("abort"); }}>{t("action.abort")}</Button> : null}
      </div>
    </CardContent></Card> : null}

    {raising ? <Card><CardHeader><CardTitle>{t("action.escrow")}</CardTitle></CardHeader><CardContent className="space-y-3">
      <SidePicker side={side} setSide={setSide} t={t} />
      <Field label={t("launch.amount", undefined, { symbol: stockSym })} hint={t("launch.balance", undefined, { amount: m ? fmt(m.stockBal) : "-", symbol: stockSym })}>
        <Input inputMode="decimal" value={amountText} onChange={(e) => setAmountText(e.target.value)} placeholder="0.0" />
      </Field>
      <div className="rounded-md border border-white/10 p-3">
        <Line label={t("confirm.token")}>{stockSym}</Line>
        <Line label={t("confirm.amount")}>{fmt(amount ?? undefined)}</Line>
        <Line label={t("confirm.spender")}><span className="inline-flex items-center gap-1">{short(FACTORY)}<CopyButton value={FACTORY} /></span></Line>
        <Line label={t("confirm.allowance")}>{fmt(stockAllowance.data)}</Line>
      </div>
      {escrowCap ? <Alert tone="warning">{escrowCap}</Alert> : null}
      <Button className="w-full" disabled={tx.busy || !canSign(sdk) || amount === null || amount < MIN_ESCROW || Boolean(escrowCap)} loading={tx.busy} onClick={() => { void escrow(); }}>
        {stockAllowance.data !== undefined && amount !== null && stockAllowance.data < amount
          ? t("action.approve", undefined, { amount: fmt(amount), symbol: stockSym }) : t("action.escrow")}
      </Button>
      {row.status === St.Escrow && myEscrow > 0n ? <Button className="w-full" variant="outline" disabled={tx.busy || !canSign(sdk) || amount === null || amount === 0n || amount > myEscrow}
        onClick={() => { if (amount !== null) void launcherCall("withdrawEscrow", [side, amount]); }}>{t("action.withdrawEscrow")}</Button> : null}
    </CardContent></Card> : null}

    {isCreator && raising ? <Card><CardHeader><CardTitle>{t("launch.creatorBox")}</CardTitle></CardHeader><CardContent className="space-y-3">
      <Line label={t("cost.backing")}>{fmt(x.budgets[0])} {stockSym}</Line>
      <Line label={t("cost.launchFee")}>{fmt(x.budgets[1])} {stockSym}</Line>
      <Line label={t("cost.poolQuote")}>{fmt(x.budgets[2], x.quoteDecimals)} {x.quoteSymbol}</Line>
      <select className={selectClass} value={kind} onChange={(e) => setKind(e.target.value === "1" ? 1 : e.target.value === "2" ? 2 : 0)}>
        <option value={0}>{t("cost.backing")}</option><option value={1}>{t("cost.launchFee")}</option><option value={2}>{t("cost.poolQuote")}</option>
      </select>
      <Input inputMode="decimal" value={topText} onChange={(e) => setTopText(e.target.value)} placeholder="0.0" aria-label={t("launch.topUp")} />
      {kind === 2 && !native ? <Line label={t("confirm.allowance")}>{fmt(quoteAllowance.data, x.quoteDecimals)} {x.quoteSymbol}</Line> : null}
      {topCap ? <Alert tone="warning">{topCap}</Alert> : null}
      <Button className="w-full" variant="secondary" disabled={tx.busy || !canSign(sdk) || topAmount === null || topAmount === 0n || Boolean(topCap)} onClick={() => { void topUp(); }}>{t("launch.topUp")}</Button>
    </CardContent></Card> : null}

    {row.status === St.Opened ? <Card><CardContent className="space-y-2 pt-5">
      <Line label={t("launch.myTokens", undefined, { symbol: tokenLabel })}>{m ? fmt(m.tokens) : "-"}</Line>
      <Line label={t("launch.myStake")}>{m ? fmt(m.stake) : "-"}</Line>
      <div className="flex flex-wrap gap-2">
        {m && (m.stake > 0n || m.tokens > 0n) && me ? <Button disabled={tx.busy || !canSign(sdk)} onClick={() => { void launcherCall("settle", [me]); }}>{t("action.claimLaunch")}</Button> : null}
        <Button variant="secondary" onClick={() => push(`/market/${x.token}`)}>{t("action.trade")}</Button>
      </div>
    </CardContent></Card> : null}

    {canWithdraw && m ? <Card><CardContent className="space-y-3 pt-5">
      <Line label={t("launch.withdrawable")}>{fmt(m.withdrawable)} {stockSym}{m.tokens > 0n ? ` · ${fmt(m.tokens)} ${tokenLabel}` : ""}</Line>
      <Button className="w-full" disabled={tx.busy || !canSign(sdk)} onClick={() => { void launcherCall("withdraw"); }}>{t("action.withdraw")}</Button>
      <Field label={t("action.withdrawTo")}><Input value={toText} onChange={(e) => setToText(e.target.value.trim())} placeholder="0x…" /></Field>
      <Button className="w-full" variant="outline" disabled={tx.busy || !canSign(sdk) || !isAddress(toText) || sameAddr(toText, NATIVE)}
        onClick={() => { void launcherCall("withdrawTo", [toText]); }}>{t("action.withdrawTo")}</Button>
    </CardContent></Card> : null}

    <WalletGate sdk={sdk} t={t} />
    <TxNote tx={tx.tx} t={t} />
  </div>;
}

function BackLink({ t, push }: { t: T; push: (path: string) => void }) {
  return <Button size="sm" variant="ghost" onClick={() => push("/")}>← {t("back.markets")}</Button>;
}

// ---------------------------------------------------------------------------------------------
// `/market/<token>` Trade (UI-PLAN §2.6)
// ---------------------------------------------------------------------------------------------
type TradeTab = "lev" | "usd" | "yield" | "pair" | "more";
type Action = "levAdd" | "levReduce" | "usdDeposit" | "usdUnstake" | "usdRedeemStaked" | "usdRedeemWallet" | "pair";
const TRADE_TABS: { id: TradeTab; key: string }[] = [
  { id: "lev", key: "tab.lev" }, { id: "usd", key: "tab.usd" }, { id: "yield", key: "tab.yield" }, { id: "pair", key: "tab.pair" },
  { id: "more", key: "tab.more" },
];
const ACTIONS: Record<TradeTab, { id: Action; key: string }[]> = {
  lev: [{ id: "levAdd", key: "action.add" }, { id: "levReduce", key: "action.reduce" }],
  usd: [{ id: "usdDeposit", key: "action.deposit" }, { id: "usdUnstake", key: "action.unstake" },
    { id: "usdRedeemStaked", key: "action.redeemStaked" }, { id: "usdRedeemWallet", key: "action.redeemWallet" }],
  yield: [], pair: [{ id: "pair", key: "action.pairExit" }], more: [],
};
const ADVANCE: { target: "pool" | "vault"; fn: string; key: string }[] = [
  { target: "pool", fn: "rebalance", key: "adv.rebalance" }, { target: "pool", fn: "accrue", key: "adv.accrue" },
  { target: "pool", fn: "pokePrice", key: "adv.pokePrice" }, { target: "vault", fn: "cycle", key: "adv.cycle" },
  { target: "vault", fn: "cover", key: "adv.cover" }, { target: "vault", fn: "sync", key: "adv.sync" },
];
/** A lens quote, tagged with the input it was made for so a stale quote is never used (review fix). */
interface Quote { out: bigint; out2?: bigint; fee?: bigint; allowed: boolean; debt?: bigint; sNeeded?: bigint; key: string }

function TradePage({ sdk, api, t, push, token }: { sdk: Sdk; api: Api; t: T; push: (path: string) => void; token: Address }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const tx = useTx(sdk, t);
  const d = useLoad(() => loadMarket(api, sdk, token, me), [token, me], REFRESH_MS);
  const [tab, setTab] = useState<TradeTab>("lev");
  const [action, setAction] = useState<Action>("levAdd");
  const [amountText, setAmountText] = useState("");
  const [riskAck, setRiskAck] = useState(false);
  const [riskOpen, setRiskOpen] = useState(false);
  const [riskTick, setRiskTick] = useState(false);
  const amount = parseAmount(amountText);
  const pool = d.data?.pool;
  const stockAllowance = useAllowance(sdk, "more-router", d.data?.row.stock, tx.tx.phase);
  const index = d.data?.row.index;
  const tokenAllowance = useLoad(async () => {
    if (!me || index === undefined) return undefined;
    const h = await sdk.resolveContract("market-token", [index]);
    return api.at<bigint>(h, erc20Abi, "allowance", [me, ROUTER]);
  }, [me, index, tx.tx.phase]);
  const quoteKey = (a: Action, amt: bigint | null) => `${pool ?? ""}:${a}:${amt?.toString() ?? ""}`;
  /** Quotes `a` for `amt` at the latest price (MarketLens), tagged with its input. */
  async function getQuote(a: Action, amt: bigint): Promise<Quote> {
    const p = pool as Address;
    const key = quoteKey(a, amt);
    if (a === "levAdd") {
      const [out, fee, allowed] = await api.lens<readonly [bigint, bigint, boolean, bigint]>("quoteMintLeverage", [p, amt]);
      return { out, fee, allowed, key };
    }
    if (a === "levReduce") {
      const [out, fee, debt, allowed] = await api.lens<readonly [bigint, bigint, bigint, boolean, bigint]>("quoteRedeemLeverage", [p, amt]);
      return { out, fee, debt, allowed, key };
    }
    if (a === "usdDeposit") {
      // out is net of the sUSD mint fee; fee (in sUSD) stays in the market as equity of the market token.
      const [out, allowed, , fee] = await api.lens<readonly [bigint, boolean, bigint, bigint]>("quoteMintDollar", [p, amt]);
      return { out, fee, allowed, key };
    }
    if (a === "usdRedeemStaked" || a === "usdRedeemWallet") {
      const [out, out2] = await api.lens<readonly [bigint, bigint, bigint]>("quoteRedeemDollar", [p, amt]);
      return { out, out2, allowed: Boolean(d.data?.row.state?.redeemPriceFresh) && out + out2 > 0n, key };
    }
    if (a === "pair") {
      const [sNeeded, out, out2, fee] = await api.lens<readonly [bigint, bigint, bigint, bigint]>("quoteRedeemPair", [p, amt]);
      const m = d.data?.me;
      return { out, out2, fee, sNeeded, allowed: !m || m.susdBal + m.staked >= sNeeded, key };
    }
    return { out: amt, allowed: true, key };
  }
  const quote = useLoad<Quote | undefined>(async () => {
    if (!pool || amount === null || amount === 0n) return undefined;
    return getQuote(action, amount);
  }, [pool, action, amount?.toString(), tx.tx.phase]);

  if (d.error && !d.data) return <div className="space-y-4"><BackLink t={t} push={push} /><LoadError error={d.error} onRetry={d.reload} t={t} /></div>;
  if (!d.data || !d.data.row.state) return <div className="space-y-4"><BackLink t={t} push={push} /><Skeleton /></div>;
  const x = d.data, row = x.row, s = row.state!, m = x.me;
  const sym = row.symbol || t("launch.marketToken");
  const stockSym = row.stockSymbol;
  // Vault mints also need inventory left and leverage at or above the buy line (MarketVault marketInfo().mintOpen).
  const mintOpen = s.mintPriceFresh && !s.priceJumpPending && !row.mintsPaused && x.inventory > 0n && s.leverage >= s.effBand.buy;
  const redeemOpen = s.mintPriceFresh && !s.priceJumpPending;
  // Only a finished quote made for exactly this action and amount is used (review fix).
  const q = quote.data && !quote.loading && !quote.error && quote.data.key === quoteKey(action, amount) ? quote.data : undefined;
  const usesStock = action === "levAdd" || action === "usdDeposit";
  const usesToken = action === "levReduce" || action === "pair";
  const allowance = usesStock ? stockAllowance.data : usesToken ? tokenAllowance.data : undefined;
  const needsApproval = allowance !== undefined && amount !== null && allowance < amount;
  const inSymbol = usesStock ? stockSym : usesToken ? sym : "sUSD";
  const balance = !m ? undefined : usesStock ? m.stockBal : usesToken ? m.tokenBal
    : action === "usdRedeemWallet" ? m.susdBal : m.staked;
  const outSymbol = action === "levAdd" ? sym : action === "usdDeposit" ? t("unit.stakedSusd") : action === "usdUnstake" ? "sUSD" : stockSym;
  const feeKey = action === "levAdd" || action === "levReduce" ? "fee.mint" : action === "usdDeposit" ? "fee.dollarMint"
    : action === "usdRedeemStaked" || action === "usdRedeemWallet" ? "fee.redeemDollar" : action === "pair" ? "fee.pair" : "fee.none";
  // The sUSD mint fee is in sUSD; its rate comes from the lens quote (fee / (out + fee)), not a fixed number.
  const feeSymbol = action === "usdDeposit" ? "sUSD" : stockSym;
  const feeGross = q?.fee !== undefined ? q.out + q.fee : 0n;
  const feeRate = feeGross > 0n ? fmtBpsPct(((q?.fee ?? 0n) * BPS + feeGross / 2n) / feeGross) : "-";
  const feeText = t(feeKey, undefined, { rate: feeRate, symbol: sym });
  const actionKey = ACTIONS[tab].find((a) => a.id === action)?.key ?? "action.add";

  async function approveToken(value: bigint, account: Address) {
    const tokenHandle = await sdk.resolveContract("market-token", [row.index]);
    if ((await api.at<bigint>(tokenHandle, erc20Abi, "allowance", [account, ROUTER])) >= value) return;
    await tx.send({ contract: tokenHandle, abi: erc20Abi, functionName: "approve", args: [ROUTER, value] });
    if ((await api.at<bigint>(tokenHandle, erc20Abi, "allowance", [account, ROUTER])) < value) throw new Error("allowance");
  }
  async function vaultCall(functionName: string, args: unknown[] = []) {
    const vaultHandle = await sdk.resolveContract("vault", [row.index]);
    if (!sameAddr(vaultHandle.address, x.vault)) throw new Error("not-found");
    await tx.send({ contract: vaultHandle, abi: vaultAbi, functionName, args });
  }
  async function poolCall(functionName: string) {
    const poolHandle = await sdk.resolveContract("pool", [row.index]);
    await tx.send({ contract: poolHandle, abi: poolAbi, functionName, args: [] });
  }
  async function act() {
    const account = sdk.wallet.address;
    if (!account || amount === null || amount === 0n) return;
    if (action === "levAdd" && !riskAck) { setRiskOpen(true); return; }
    if (action === "levAdd" && !mintOpen) return;
    await tx.run(async () => {
      if (balance !== undefined && amount > balance) throw new Error("balance");
      // Re-quote this exact action and amount right before any approval or write; the minimum comes from it.
      const fresh = pool ? await getQuote(action, amount) : undefined;
      if (!fresh) throw new Error("quote");
      if (!fresh.allowed) throw new Error("blocked");
      const outMin = minus(fresh.out, SLIPPAGE_BPS);
      const out2Min = fresh.out2 !== undefined ? minus(fresh.out2, SLIPPAGE_BPS) : 0n;
      if (action === "levAdd" || action === "usdDeposit") {
        await tx.approveFixed("more-router", row.stock, amount, account);
        await tx.send({ address: ROUTER, abi: routerAbi, functionName: action === "levAdd" ? "depositLeverage" : "depositDollar", args: [x.vault, amount, outMin] });
      } else if (action === "levReduce") {
        await approveToken(amount, account);
        await tx.send({ address: ROUTER, abi: routerAbi, functionName: "redeemLeverage", args: [x.vault, amount, outMin] });
      } else if (action === "pair") {
        await approveToken(amount, account);
        await tx.send({ address: ROUTER, abi: routerAbi, functionName: "pairExit", args: [x.vault, amount, outMin, out2Min] });
      } else if (action === "usdUnstake") {
        await vaultCall("unstake", [amount]);
      } else {
        await vaultCall(action === "usdRedeemStaked" ? "unstakeAndRedeem" : "redeemDollar", [amount, outMin, out2Min]);
      }
    }, () => { setAmountText(""); d.reload(); });
  }

  const gate = action === "levAdd" && !mintOpen ? t("stat.mintClosed") : !q ? null : q.allowed ? null
    : action === "levAdd" || action === "usdDeposit" ? (mintOpen ? t("gate.blocked") : t("stat.mintClosed"))
    : action === "levReduce" ? (q.debt && q.debt > 0n ? t("hint.delever") : redeemOpen ? t("gate.blocked") : t("stat.redeemWaiting"))
    : action === "pair" ? t("hint.pairSusd", undefined, { amount: fmt(q.sNeeded) }) : t("stat.redeemWaiting");
  return <div className="space-y-4">
    <BackLink t={t} push={push} />
    <Card><CardContent className="space-y-3 pt-5">
      <div className="flex flex-wrap items-center gap-2">
        <h1 className="break-all text-xl font-semibold">{sym}</h1>
        <StatusBadge>{tierLabel(row.tierBps)}</StatusBadge>
        <ZoneChip zone={s.zone} t={t} />
      </div>
      <div className="text-sm text-white/60">{t("card.stock", undefined, { stock: stockSym })}</div>
      {!mintOpen ? <Alert tone="warning">{t("stat.mintClosed")}</Alert> : null}
      {!redeemOpen ? <Alert tone="warning">{t("stat.redeemWaiting")}</Alert> : null}
      {s.priceJumpPending ? <Alert tone="warning">{t("stat.priceJump")}</Alert> : null}
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
        <Stat label={t("stat.price")} value={fmtUsd(s.price)} sub={priceAgeText(s.priceUpdatedAt, t)} />
        <Stat label={t("stat.nav")} value={fmtUsd(s.nav)} />
        <Stat label={t("stat.backing")} value={fmtPct(s.backing, 1)} />
        <Stat label={t("stat.funding")} value={fmtPct(s.fundingRate)} />
      </div>
      <div><div className="mb-1 text-xs text-white/55">{t("stat.leverage")} {fmtLev(s.leverage)}</div><BandBar state={s} t={t} /></div>
      <p className="text-xs text-white/55">{t("stat.circulating", undefined, { n: fmt(x.circulating, 18, 2), m: fmt(x.inventory, 18, 2) })}</p>
      {m ? <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
        <Stat label={t("me.tokens", undefined, { symbol: sym })} value={fmt(m.tokenBal)} sub={fmtUsd((m.tokenBal * s.nav) / WAD)} />
        <Stat label={t("me.staked")} value={fmt(m.staked)} />
        <Stat label={t("me.walletSusd")} value={fmt(m.susdBal)} />
        <Stat label={t("me.claimable")} value={`${fmt(m.pending[0])} ${stockSym}`} sub={`${fmt(m.pending[1])} sUSD · ${fmt(m.pending[2])}`} />
      </div> : null}
      <RiskUpgrade t={t} />
    </CardContent></Card>

    <div className="flex flex-wrap gap-2" role="tablist">
      {TRADE_TABS.map((k) => <Button key={k.id} size="sm" role="tab" aria-selected={tab === k.id} variant={tab === k.id ? "default" : "outline"}
        onClick={() => { setTab(k.id); setAction(ACTIONS[k.id][0]?.id ?? action); setAmountText(""); tx.reset(); }}>{t(k.key)}</Button>)}
    </div>
    <WalletGate sdk={sdk} t={t} />

    {ACTIONS[tab].length ? <Card><CardContent className="space-y-3 pt-5">
      {ACTIONS[tab].length > 1 ? <div className="flex flex-wrap gap-2">
        {ACTIONS[tab].map((a) => <Button key={a.id} size="sm" variant={a.id === action ? "secondary" : "ghost"}
          onClick={() => { setAction(a.id); setAmountText(""); }}>{t(a.key)}</Button>)}
      </div> : null}
      {tab === "pair" ? <p className="text-xs text-white/55">{t("pair.hint")}</p> : null}
      <Field label={t("launch.amount", undefined, { symbol: inSymbol })} hint={t("launch.balance", undefined, { amount: fmt(balance), symbol: inSymbol })}>
        <div className="flex gap-2">
          <Input inputMode="decimal" value={amountText} onChange={(e) => setAmountText(e.target.value)} placeholder="0.0" />
          <Button size="sm" variant="outline" className="h-11" disabled={balance === undefined} onClick={() => { if (balance !== undefined) setAmountText(formatUnits(balance, 18)); }}>
            {action === "levReduce" ? t("action.close") : t("action.max")}
          </Button>
        </div>
      </Field>
      <div className="rounded-md border border-white/10 p-3">
        <Line label={t("confirm.token")}>{inSymbol}</Line>
        <Line label={t("confirm.amount")}>{fmt(amount ?? undefined)}</Line>
        <Line label={t("confirm.receive")}>{q ? `${fmt(q.out)} ${outSymbol}${q.out2 ? ` + ${fmt(q.out2)}` : ""}` : "-"}</Line>
        <Line label={t("confirm.minOut")}>{q && action !== "usdUnstake" ? `${fmt(minus(q.out, SLIPPAGE_BPS))} ${outSymbol}` : "-"}</Line>
        <Line label={t("confirm.fee")}>{q?.fee !== undefined ? `${fmt(q.fee)} ${feeSymbol} · ${feeText}` : feeText}</Line>
        {usesStock || usesToken ? <>
          <Line label={t("confirm.spender")}><span className="inline-flex items-center gap-1">{short(ROUTER)}<CopyButton value={ROUTER} /></span></Line>
          <Line label={t("confirm.allowance")}>{fmt(allowance)}</Line>
        </> : null}
      </div>
      {gate ? <Alert tone="warning">{gate}</Alert> : null}
      <Button className="w-full" disabled={tx.busy || !canSign(sdk) || amount === null || amount === 0n || !q || Boolean(gate)} loading={tx.busy} onClick={() => { void act(); }}>
        {needsApproval && amount !== null ? t("action.approve", undefined, { amount: fmt(amount), symbol: inSymbol }) : t(actionKey)}
      </Button>
    </CardContent></Card> : null}

    {tab === "yield" ? <Card><CardContent className="space-y-2 pt-5">
      <Line label={t("yield.stock")}>{m ? `${fmt(m.pending[0])} ${stockSym}` : "-"}</Line>
      <Line label={t("yield.susd")}>{m ? `${fmt(m.pending[1])} sUSD` : "-"}</Line>
      <Line label={t("yield.quote")}>{m ? fmt(m.pending[2]) : "-"}</Line>
      <Button className="w-full" disabled={tx.busy || !canSign(sdk) || !m || m.pending.every((v) => v === 0n)}
        onClick={() => { void tx.run(() => vaultCall("claimYield"), d.reload); }}>{t("action.claim")}</Button>
    </CardContent></Card> : null}

    {tab === "more" ? <Card><CardHeader><CardTitle>{t("adv.title")}</CardTitle></CardHeader><CardContent className="space-y-3">
      <p className="text-xs text-white/55">{t("adv.hint")}</p>
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
        {ADVANCE.map((a) => <Button key={a.fn} size="sm" variant="secondary" disabled={tx.busy || !canSign(sdk)}
          onClick={() => { void tx.run(() => (a.target === "pool" ? poolCall(a.fn) : vaultCall(a.fn)), d.reload); }}>{t(a.key)}</Button>)}
      </div>
      <AddressLine label={t("addr.vault")} value={x.vault} />
      <AddressLine label={t("addr.token")} value={x.token} />
      <AddressLine label={t("addr.stock")} value={row.stock} />
      <AddressLine label={t("addr.pool")} value={x.pool} />
      <AddressLine label={t("addr.susd")} value={x.dollarToken} />
    </CardContent></Card> : null}

    <TxNote tx={tx.tx} t={t} />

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
// `/me` My positions (UI-PLAN §2.7): newest launches with account getters; no indexer
// ---------------------------------------------------------------------------------------------
interface MyRow {
  row: LaunchRow; lev: bigint; usd: bigint; withdrawable: bigint; tokens: bigint; stake: bigint; isCreator: boolean;
  budgets: readonly [bigint, bigint, bigint]; tokenBal: bigint; staked: bigint; pending: readonly [bigint, bigint, bigint];
}

async function loadMine(api: Api, sdk: Sdk, me: Address): Promise<MyRow[]> {
  const rows = await api.listLaunches();
  const zero3 = [0n, 0n, 0n] as const;
  const out = await Promise.all(rows.map(async (row): Promise<MyRow> => {
    const h = await sdk.resolveContract("launcher", [row.index]);
    const r = <R,>(fn: string, args: unknown[] = []) => api.at<R>(h, launcherAbi, fn, args);
    const [lev, usd, withdrawable, tokens, stake, creator, budgets] = await Promise.all([
      r<bigint>("leverageOf", [me]), r<bigint>("dollarOf", [me]), r<bigint>("withdrawableOf", [me]), r<bigint>("tokenClaimableOf", [me]),
      r<bigint>("stakeClaimableOf", [me]), r<Address>("creator"), r<readonly [bigint, bigint, bigint]>("creatorBudgets"),
    ]);
    let tokenBal = 0n, staked = 0n;
    let pending: readonly [bigint, bigint, bigint] = zero3;
    if (row.status === St.Opened && row.token && row.pool) {
      const sp = await sdk.resolveContract("stability-pool", [row.pool]);
      [tokenBal, staked, pending] = await Promise.all([
        sdk.readErc20Balance(row.token), api.at<bigint>(sp, stabilityPoolAbi, "depositOf", [me]),
        api.at<readonly [bigint, bigint, bigint]>(sp, stabilityPoolAbi, "pendingOf", [me]),
      ]);
    }
    return { row, lev, usd, withdrawable, tokens, stake, isCreator: sameAddr(creator, me), budgets, tokenBal, staked, pending };
  }));
  return out;
}

function MyPositions({ sdk, api, t, push }: { sdk: Sdk; api: Api; t: T; push: (path: string) => void }) {
  const me = sdk.wallet.isConnected ? sdk.wallet.address : undefined;
  const mine = useLoad(async () => (me ? loadMine(api, sdk, me) : undefined), [me], REFRESH_MS * 2);
  const all = mine.data ?? [];
  const joined = all.filter((x) => x.row.status !== St.Opened && (x.lev > 0n || x.usd > 0n || x.withdrawable > 0n)
    || x.row.status === St.Opened && (x.tokens > 0n || x.stake > 0n || x.withdrawable > 0n));
  const held = all.filter((x) => x.row.status === St.Opened && (x.tokenBal > 0n || x.staked > 0n || x.pending.some((v) => v > 0n)));
  const created = all.filter((x) => x.isCreator);
  const label = (x: MyRow) => x.row.symbol || x.row.stockSymbol;
  return <div className="space-y-4">
    <h1 className="text-xl font-semibold">{t("nav.me")}</h1>
    <WalletGate sdk={sdk} t={t} />
    {me && mine.error && !mine.data ? <LoadError error={mine.error} onRetry={mine.reload} t={t} /> : null}
    {me && mine.loading && !mine.data && !mine.error ? <Skeleton /> : null}
    {mine.data ? <>
      <Card><CardHeader><CardTitle>{t("me.joined")}</CardTitle></CardHeader><CardContent className="space-y-2">
        {joined.length ? joined.map((x) => <button type="button" key={x.row.launcher} onClick={() => push(`/launch/${x.row.launcher}`)}
          className="w-full rounded-md border border-white/10 p-3 text-left hover:border-[#D0FF00]/60">
          <div className="flex flex-wrap items-center gap-2"><span className="font-semibold">{label(x)}</span><StatusChip status={x.row.status} t={t} /></div>
          <Line label={t("side.lev")}>{fmt(x.lev)} {x.row.stockSymbol}</Line>
          <Line label={t("side.usd")}>{fmt(x.usd)} {x.row.stockSymbol}</Line>
          <Line label={t("launch.withdrawable")}>{fmt(x.withdrawable)} {x.row.stockSymbol}</Line>
          {x.tokens > 0n || x.stake > 0n ? <Line label={t("me.toClaim")}>{fmt(x.tokens)} {label(x)} · {fmt(x.stake)} sUSD</Line> : null}
        </button>) : <p className="text-sm text-white/55">{t("me.none")}</p>}
      </CardContent></Card>
      <Card><CardHeader><CardTitle>{t("me.held")}</CardTitle></CardHeader><CardContent className="space-y-2">
        {held.length ? held.map((x) => <button type="button" key={x.row.launcher} onClick={() => push(`/market/${x.row.token}`)}
          className="w-full rounded-md border border-white/10 p-3 text-left hover:border-[#D0FF00]/60">
          <div className="font-semibold">{label(x)}</div>
          <Line label={t("me.tokens", undefined, { symbol: label(x) })}>{fmt(x.tokenBal)} · {fmtUsd(x.row.state ? (x.tokenBal * x.row.state.nav) / WAD : undefined)}</Line>
          <Line label={t("me.staked")}>{fmt(x.staked)}</Line>
          <Line label={t("me.claimable")}>{fmt(x.pending[0])} {x.row.stockSymbol} · {fmt(x.pending[1])} sUSD · {fmt(x.pending[2])}</Line>
        </button>) : <p className="text-sm text-white/55">{t("me.none")}</p>}
      </CardContent></Card>
      <Card><CardHeader><CardTitle>{t("me.created")}</CardTitle></CardHeader><CardContent className="space-y-2">
        {created.length ? created.map((x) => <button type="button" key={x.row.launcher} onClick={() => push(`/launch/${x.row.launcher}`)}
          className="w-full rounded-md border border-white/10 p-3 text-left hover:border-[#D0FF00]/60">
          <div className="flex flex-wrap items-center gap-2"><span className="font-semibold">{label(x)}</span><StatusChip status={x.row.status} t={t} /></div>
          <Line label={t("cost.backing")}>{fmt(x.budgets[0])} {x.row.stockSymbol}</Line>
          <Line label={t("cost.launchFee")}>{fmt(x.budgets[1])} {x.row.stockSymbol}</Line>
          <Line label={t("cost.poolQuote")}>{fmt(x.budgets[2])}</Line>
          <Line label={t("launch.withdrawable")}>{fmt(x.withdrawable)} {x.row.stockSymbol}</Line>
        </button>) : <p className="text-sm text-white/55">{t("me.none")}</p>}
      </CardContent></Card>
      <p className="text-xs text-white/45">{t("me.limit", undefined, { n: LIST_LIMIT.toString() })}</p>
    </> : null}
  </div>;
}

// ---------------------------------------------------------------------------------------------
// `/guide` (six expandable steps, two lines each) and the not-found page
// ---------------------------------------------------------------------------------------------
const GUIDE: [string, string, string][] = [
  ["guide.1.title", "guide.1.a", "guide.1.b"], ["guide.2.title", "guide.2.a", "guide.2.b"],
  ["guide.3.title", "guide.3.a", "guide.3.b"], ["guide.4.title", "guide.4.a", "guide.4.b"],
  ["guide.5.title", "guide.5.a", "guide.5.b"], ["guide.6.title", "guide.6.a", "guide.6.b"],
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
// App shell and routes (UI-PLAN §2.2)
// ---------------------------------------------------------------------------------------------
const NAV: { path: string; seg: string; key: string }[] = [
  { path: "/", seg: "", key: "nav.markets" }, { path: "/create", seg: "create", key: "nav.create" },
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
  const side: 0 | 1 = /(?:^|[?&])side=usd(?:&|$)/.test(route.search) ? 1 : 0;

  let page: ReactNode;
  if (seg.length === 0) page = <Home api={api} t={t} locale={locale} push={push} />;
  else if (first === "create" && seg.length === 1) page = <Create sdk={sdk} api={api} t={t} push={push} />;
  else if (first === "launch" && seg.length === 2 && isAddress(seg[1])) {
    page = <LaunchPage key={seg[1]} sdk={sdk} api={api} t={t} locale={locale} push={push} launcher={seg[1] as Address} initialSide={side} />;
  } else if (first === "market" && seg.length === 2 && isAddress(seg[1])) {
    page = <TradePage key={seg[1]} sdk={sdk} api={api} t={t} push={push} token={seg[1] as Address} />;
  } else if (first === "me" && seg.length === 1) page = <MyPositions sdk={sdk} api={api} t={t} push={push} />;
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
