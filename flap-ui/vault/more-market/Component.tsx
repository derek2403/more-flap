"use client";

import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import type { VaultComponentProps } from "@/src/sdk";
import { erc20Abi, formatPercentBps, formatTokenAmount, handleTxError, isActionAvailableForPhase, parseTokenAmount, readTaxVaultHostContext, useFlapSdk } from "@/src/sdk";
import { Alert, Button, CopyButton, Input, StatusBadge, TxButton, type TxButtonState } from "@/src/ui";
import { formatUnits } from "viem";
import { vaultAbi } from "./VaultABI";

// The one bStock this release accepts on BSC testnet. It is declared in manifest.json
// match.bindings[].externalContracts; the build script replaces it with the deployed mNVDAB.
const BSTOCK_TESTNET = "0x000000000000000000000000000000000000b570";
const TESTNET_CHAIN_ID = 97;

const WAD = 10n ** 18n;
const BPS = 10_000n;
const divUp = (a: bigint, b: bigint) => (a === 0n ? 0n : (a - 1n) / b + 1n);
const REFRESH_MS = 10_000;
const ACTIVITY_BLOCKS = 20_000n;
const ACTIVITY_LIMIT = 20;
const SLIPPAGE_CHOICES = [50, 100, 300];

type Hex = `0x${string}`;
type Tab = "lev" | "usd" | "yield" | "pair" | "more";
type ActionId = "add" | "reduce" | "close" | "deposit" | "unstake" | "redeem" | "claim" | "pair" | "cycle" | "cover" | "sync";
type VaultWrite = "depositLeverage" | "redeemLeverage" | "depositDollar" | "unstake" | "redeemDollar" | "unstakeAndRedeem" | "claimYield" | "pairExit" | "cycle" | "cover" | "sync";
type RedeemSource = "staked" | "wallet";

interface Band { buy: bigint; target: bigint; sell: bigint }
interface PoolState {
  price: bigint; priceUpdatedAt: bigint; collateral: bigint; reserveBalance: bigint; dollarSupply: bigint; leverageSupply: bigint;
  valueUsd: bigint; equityUsd: bigint; nav: bigint; leverage: bigint; backing: bigint; fundingRate: bigint; zone: number; effBand: Band;
  mintPriceFresh: boolean; redeemPriceFresh: boolean; priceJumpPending: boolean;
}
interface FeeSchedule {
  mintStakerBps: number; mintTreasuryBps: number; redeemStakerBps: number; redeemTreasuryBps: number; dollarMintFeeBps: number; dollarRedeemFeeBps: number;
  fundingTreasuryBps: number; launchFeeBps: number; taxMoreBps: number; taxStakerBps: number; taxCushionBps: number;
  fundingAtBuy: bigint; fundingAtTarget: bigint; fundingAtSell: bigint;
}
interface MarketInfo {
  state: PoolState; band: Band; fees: FeeSchedule; taxMoreBps: number; taxStakerBps: number; taxCushionBps: number;
  circulating: bigint; inventory: bigint; navAtExhaustion: bigint; cushionStaked: bigint; cushionPendingStock: bigint;
  priceAge: bigint; mintOpen: boolean; redeemOpen: boolean; mintsPaused: boolean;
}
interface AccountInfo {
  tokenBalance: bigint; staked: bigint; liquidDollar: bigint; pendingStock: bigint; pendingReward: bigint; pendingExtra: bigint;
  operatorBlocked: boolean; valueUsd: bigint;
}
interface MarketAddresses { stock: Hex; pool: Hex; stabilityPool: Hex; dollarToken: Hex; quoteToken: Hex }
interface WalletState { stockBalance: bigint; stockAllowance: bigint; tokenAllowance: bigint }
interface ApprovalPlan { token: "stock" | "market"; amount: bigint; allowance: bigint }
interface Review {
  action: ActionId;
  title: string;
  rows: Array<[string, string]>;
  approve?: ApprovalPlan;
  fn?: VaultWrite;
  args?: bigint[];
  note?: string;
}
interface ActivityItem { key: string; block: bigint; hash: string; kind: string; detail: string }
interface EventLog { eventName?: string; args?: Record<string, unknown>; blockNumber?: bigint | null; transactionHash?: string | null; logIndex?: number | null }

// Revert names the UI explains (UI-PLAN §6), with their i18n keys. Anything else shows the generic text.
const ERROR_KEYS: Record<string, string> = {
  DeleverLiquidityShort: "err.DeleverLiquidityShort", InventoryExhausted: "err.InventoryExhausted", CapacityExceeded: "err.CapacityExceeded",
  LeverageTooHigh: "err.LeverageTooHigh", LeverageTooLow: "err.LeverageTooLow", MintsPaused: "err.MintsPaused", PriceJump: "err.PriceJump",
  StalePrice: "err.StalePrice", Slippage: "err.Slippage", MarketClosed: "err.MarketClosed", Undercollateralized: "err.Undercollateralized",
  NoEquity: "err.NoEquity", InsufficientStock: "err.InsufficientStock", WithdrawNotReady: "err.WithdrawNotReady", NoDeposits: "err.NoDeposits",
  NotOperator: "err.NotOperator", NotSeeded: "err.NotSeeded", ZeroAmount: "err.ZeroAmount", TaxedTransfer: "err.TaxedTransfer",
  TransferAmountMismatch: "err.TransferAmountMismatch", BadPrice: "err.BadPrice",
};
const KNOWN_ERRORS = Object.keys(ERROR_KEYS);
const KEEPER_KEYS: Record<"cycle" | "cover" | "sync", string> = { cycle: "keeper.cycle", cover: "keeper.cover", sync: "keeper.sync" };
const DOLLAR_MODE_KEYS: Record<"deposit" | "unstake" | "redeem", string> = { deposit: "action.deposit", unstake: "action.unstake", redeem: "action.redeem" };
const TX_STATE_KEYS: Record<TxButtonState, string> = {
  idle: "txstate.idle", validating: "txstate.validating", approving: "txstate.approving", approval_confirming: "txstate.approval_confirming",
  simulating: "txstate.simulating", writing: "txstate.writing", confirming: "txstate.confirming", success: "txstate.success", failed: "txstate.failed",
};

function revertName(error: unknown): string | null {
  const seen = new Set<unknown>();
  const texts: string[] = [];
  let node: unknown = error;
  for (let depth = 0; node && typeof node === "object" && depth < 10 && !seen.has(node); depth += 1) {
    seen.add(node);
    const record = node as Record<string, unknown>;
    const data = record.data as Record<string, unknown> | undefined;
    if (data && typeof data === "object" && typeof data.errorName === "string") return data.errorName;
    if (typeof record.errorName === "string") return record.errorName;
    for (const key of ["shortMessage", "message", "details", "reason"]) {
      if (typeof record[key] === "string") texts.push(record[key] as string);
    }
    node = record.cause;
  }
  const text = texts.join(" ");
  return KNOWN_ERRORS.find((name) => new RegExp(`\\b${name}\\b`).test(text)) ?? null;
}

function groupDigits(text: string) {
  const negative = text.startsWith("-");
  const body = negative ? text.slice(1) : text;
  const [whole, fraction] = body.split(".");
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return `${negative ? "-" : ""}${grouped}${fraction ? `.${fraction}` : ""}`;
}

/** 18-decimal amount for display (rounded down). */
function fmt(value: bigint | null | undefined, precision = 4) {
  if (value === null || value === undefined) return "—";
  return groupDigits(formatTokenAmount(value, 18, precision));
}

/** WAD fraction as a percent, e.g. 0.08e18 -> "8%". */
function pctWad(value: bigint | null | undefined, precision = 2) {
  if (value === null || value === undefined) return "—";
  return `${groupDigits(formatTokenAmount(value * 100n, 18, precision))}%`;
}

function pctBps(value: number | null | undefined) {
  if (value === null || value === undefined) return "—";
  return formatPercentBps(value);
}

function usd(value: bigint | null | undefined, precision = 2) {
  if (value === null || value === undefined) return "—";
  return `$${fmt(value, precision)}`;
}

function times(value: bigint | null | undefined) {
  if (value === null || value === undefined) return "—";
  return `${formatTokenAmount(value, 18, 2)}x`;
}

function shortHex(value: string) {
  return value.length > 12 ? `${value.slice(0, 6)}…${value.slice(-4)}` : value;
}

function minusSlippage(value: bigint, slippageBps: number) {
  return (value * (BPS - BigInt(slippageBps))) / BPS;
}

function ceilDiv(a: bigint, b: bigint) {
  return b === 0n ? 0n : (a + b - 1n) / b;
}

function isAddress(value: string | undefined): value is Hex {
  return typeof value === "string" && /^0x[0-9a-fA-F]{40}$/.test(value) && !/^0x0{40}$/i.test(value);
}

function sameAddress(a: string | undefined, b: string | undefined) {
  return Boolean(a && b && a.toLowerCase() === b.toLowerCase());
}

/** Position of a leverage value on the band bar, 0..100 (display only). */
function barPosition(value: bigint, low: bigint, high: bigint) {
  if (high <= low) return 50;
  if (value <= low) return 0;
  if (value >= high) return 100;
  return Number(((value - low) * 1000n) / (high - low)) / 10;
}

function bigintResult(result: unknown, index = 0): bigint {
  if (typeof result === "bigint") return index === 0 ? result : 0n;
  if (Array.isArray(result) && typeof result[index] === "bigint") return result[index] as bigint;
  return 0n;
}

function Stat({ label, value, hint, tone }: { label: string; value: ReactNode; hint?: ReactNode; tone?: "good" | "warn" | "bad" }) {
  const valueTone = tone === "good" ? "text-[#2EDEDB]" : tone === "warn" ? "text-[#FFD166]" : tone === "bad" ? "text-[#FF4A55]" : "text-white";
  return (
    <div className="min-w-0 rounded-[10px] border border-white/10 bg-black/30 px-3 py-2">
      <div className="truncate text-[11px] font-medium leading-4 text-[#84888C]">{label}</div>
      <div className={`mt-1 break-words text-base font-semibold leading-6 ${valueTone}`}>{value}</div>
      {hint ? <div className="mt-0.5 break-words text-[11px] leading-4 text-[#9AA0A6]">{hint}</div> : null}
    </div>
  );
}

function Line({ label, value }: { label: string; value: ReactNode }) {
  return (
    <div className="flex min-w-0 items-start justify-between gap-3 py-1 text-sm">
      <span className="min-w-0 text-[#9AA0A6]">{label}</span>
      <span className="min-w-0 break-words text-right font-semibold text-white">{value}</span>
    </div>
  );
}

export default function MoreMarketVault(_props: VaultComponentProps) {
  const sdk = useFlapSdk();
  const { context, i18n, wallet } = sdk;
  const t = i18n.t;
  const host = readTaxVaultHostContext(context.host);
  const marketPhase = host.marketPhase;
  const riskLevel = host.vaultInfo?.riskLevel ?? host.taxInfo?.vaultInfo?.riskLevel ?? null;
  const riskLabel =
    riskLevel === 1 ? t("risk.low") : riskLevel === 2 ? t("risk.lowMedium") : riskLevel === 3 ? t("risk.medium") : riskLevel === 4 ? t("risk.high") : riskLevel === 0 ? t("risk.unverified") : t("risk.missing");
  const riskTone = riskLevel === null || riskLevel === 0 || riskLevel >= 4 ? "danger" : riskLevel >= 3 ? "warning" : "success";
  const phaseLabel = marketPhase === "dex-listed" ? t("phase.dexListed") : marketPhase === "internal-market" ? t("phase.internal") : t("phase.unknown");
  // Entries need the DEX-listed phase (a Pool Launch token trades from launch); exits, claims and keeper
  // calls are never blocked by the phase so a holder can always leave (BUILD-NOTES, Vault UI).
  const entryOpen = isActionAvailableForPhase("dex-listed", marketPhase);
  const exitOpen = isActionAvailableForPhase("both", marketPhase);
  const validVault = isAddress(context.vaultAddress) && isAddress(context.tokenAddress);
  const stockAddress: Hex | null = context.chainId === TESTNET_CHAIN_ID ? BSTOCK_TESTNET : null;

  const [info, setInfo] = useState<MarketInfo | null>(null);
  const [addresses, setAddresses] = useState<MarketAddresses | null>(null);
  const [account, setAccount] = useState<AccountInfo | null>(null);
  const [walletState, setWalletState] = useState<WalletState | null>(null);
  const [stockSymbol, setStockSymbol] = useState("bStock");
  const [quoteSymbol, setQuoteSymbol] = useState("WBNB");
  const [loading, setLoading] = useState(true);
  const [readError, setReadError] = useState<string | null>(null);
  const [tab, setTab] = useState<Tab>("lev");
  const [levMode, setLevMode] = useState<"add" | "reduce">("add");
  const [usdMode, setUsdMode] = useState<"deposit" | "unstake" | "redeem">("deposit");
  const [redeemSource, setRedeemSource] = useState<RedeemSource>("staked");
  const [amountText, setAmountText] = useState("");
  const [slippageBps, setSlippageBps] = useState(50);
  const [riskAccepted, setRiskAccepted] = useState(false);
  const [riskPrompt, setRiskPrompt] = useState(false);
  const [riskChecked, setRiskChecked] = useState(false);
  const [review, setReview] = useState<Review | null>(null);
  const [busy, setBusy] = useState<ActionId | null>(null);
  const [txState, setTxState] = useState<TxButtonState>("idle");
  const [txError, setTxError] = useState<string | null>(null);
  const [txDone, setTxDone] = useState<string | null>(null);
  const [activity, setActivity] = useState<ActivityItem[] | null>(null);
  const [activityBusy, setActivityBusy] = useState(false);
  const [activityError, setActivityError] = useState<string | null>(null);
  const readRevision = useRef(0);
  const writeLock = useRef(false);

  const txMessages = useMemo(
    () => ({
      userRejected: t("tx.rejected"),
      walletDisconnected: t("tx.walletDisconnected"),
      wrongNetwork: t("wallet.wrongNetwork"),
      insufficientFunds: t("tx.insufficientGas"),
      simulationFailed: t("tx.simulationFailed"),
      reverted: t("tx.reverted"),
      unknown: t("tx.unknown"),
    }),
    [t],
  );

  const explainError = useCallback(
    (error: unknown) => {
      const name = revertName(error);
      if (name && KNOWN_ERRORS.includes(name)) return t("tx.failed", undefined, { reason: t(ERROR_KEYS[name]) });
      return handleTxError(error, txMessages);
    },
    [t, txMessages],
  );

  const loadData = useCallback(async () => {
    const revision = ++readRevision.current;
    if (!validVault) {
      setInfo(null);
      setAccount(null);
      setReadError(t("read.binding"));
      setLoading(false);
      return;
    }
    try {
      const [nextInfo, taxTokenAddress, marketStock, pool, stabilityPool, dollarToken, quoteToken] = await Promise.all([
        sdk.readContract<MarketInfo>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "marketInfo" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "taxToken" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "stock" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "pool" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "stabilityPool" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "dollarToken" }),
        sdk.readContract<Hex>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "quoteToken" }),
      ]);
      if (revision !== readRevision.current) return;
      if (!sameAddress(taxTokenAddress, context.tokenAddress)) {
        setInfo(null);
        setAccount(null);
        setReadError(t("read.binding"));
        return;
      }
      const nextAddresses: MarketAddresses = { stock: marketStock, pool, stabilityPool, dollarToken, quoteToken };
      setInfo(nextInfo);
      setAddresses(nextAddresses);
      setReadError(null);

      const stockSupported = Boolean(stockAddress && sameAddress(marketStock, stockAddress));
      if (stockSupported) {
        const symbol = await sdk
          .readContract<string>({ contract: "token", address: BSTOCK_TESTNET, abi: erc20Abi, functionName: "symbol" })
          .catch(() => "bStock");
        if (revision === readRevision.current) setStockSymbol(symbol);
      }
      if (isAddress(nextAddresses.quoteToken)) {
        const symbol = await sdk
          .readContract<string>({ contract: "token", address: nextAddresses.quoteToken, abi: erc20Abi, functionName: "symbol" })
          .catch(() => "WBNB");
        if (revision === readRevision.current) setQuoteSymbol(symbol);
      }

      if (context.userAddress && !wallet.isWrongNetwork) {
        const user = context.userAddress;
        const [nextAccount, tokenAllowance, stockBalance, stockAllowance] = await Promise.all([
          sdk.readContract<AccountInfo>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: "accountInfo", args: [user] }),
          sdk.readContract<bigint>({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "allowance", args: [user, context.vaultAddress] }),
          stockSupported
            ? sdk.readContract<bigint>({ contract: "token", address: BSTOCK_TESTNET, abi: erc20Abi, functionName: "balanceOf", args: [user] })
            : Promise.resolve(0n),
          stockSupported
            ? sdk.readContract<bigint>({ contract: "token", address: BSTOCK_TESTNET, abi: erc20Abi, functionName: "allowance", args: [user, context.vaultAddress] })
            : Promise.resolve(0n),
        ]);
        if (revision !== readRevision.current) return;
        setAccount(nextAccount);
        setWalletState({ stockBalance, stockAllowance, tokenAllowance });
      } else {
        setAccount(null);
        setWalletState(null);
      }
    } catch {
      if (revision === readRevision.current) setReadError(t("read.failed"));
    } finally {
      if (revision === readRevision.current) setLoading(false);
    }
  }, [context.tokenAddress, context.userAddress, context.vaultAddress, sdk, stockAddress, t, validVault, wallet.isWrongNetwork]);

  useEffect(() => {
    setLoading(true);
    void loadData();
    const timer = setInterval(() => void loadData(), REFRESH_MS);
    return () => {
      clearInterval(timer);
      readRevision.current += 1;
    };
  }, [loadData, sdk.refetchNonce]);

  // ---- Derived values ----
  const st = info?.state ?? null;
  const tokenSymbol = context.tokenSymbol || "NVDA2X";
  const connected = Boolean(context.userAddress) && wallet.isConnected;
  const stockSupported = Boolean(stockAddress && addresses && sameAddress(addresses.stock, stockAddress));
  const mintFeeBps = info ? info.fees.mintStakerBps + info.fees.mintTreasuryBps : 0;
  const redeemFeeBps = info ? info.fees.redeemStakerBps + info.fees.redeemTreasuryBps : 0;
  const parsedAmount = useMemo(() => {
    const text = amountText.trim();
    if (!text) return 0n;
    try {
      return parseTokenAmount(text, 18);
    } catch {
      return -1n;
    }
  }, [amountText]);
  const pendingTotal = account ? account.pendingStock + account.pendingReward + account.pendingExtra : 0n;
  const borrowWad = st && st.leverage > WAD ? st.leverage - WAD : 0n;
  const costWad = st ? (st.fundingRate * borrowWad) / WAD : null;
  const costPer1000 = costWad === null ? null : costWad * 1000n;
  const taxBps = host.taxInfo?.buyTaxRate ?? host.tokenInfo?.taxRate ?? null;
  // priceAge is type(uint256).max when the feed was never read (priceUpdatedAt == 0): shown as "—".
  const priceAgeSeconds = info && info.state.priceUpdatedAt !== 0n && info.priceAge < 10n ** 12n ? info.priceAge : null;

  const currentAction: ActionId =
    tab === "lev" ? (levMode === "add" ? "add" : "reduce") : tab === "usd" ? usdMode : tab === "yield" ? "claim" : tab === "pair" ? "pair" : "cycle";

  function dollarNeeded(tokenIn: bigint) {
    if (!st || st.leverageSupply === 0n) return 0n;
    return ceilDiv(tokenIn * st.dollarSupply, st.leverageSupply);
  }

  function maxFor(action: ActionId): bigint {
    if (!account && action !== "add" && action !== "deposit") return 0n;
    if (action === "add" || action === "deposit") return walletState?.stockBalance ?? 0n;
    if (!account) return 0n;
    if (action === "reduce" || action === "close") return account.tokenBalance;
    if (action === "unstake") return account.staked;
    if (action === "redeem") return redeemSource === "staked" ? account.staked : account.liquidDollar;
    if (action === "pair") {
      const dollars = account.liquidDollar + account.staked;
      const byDollar = st && st.dollarSupply > 0n ? (dollars * st.leverageSupply) / st.dollarSupply : account.tokenBalance;
      return byDollar < account.tokenBalance ? byDollar : account.tokenBalance;
    }
    return 0n;
  }

  /** Local estimate shown before approval; the exact quote comes from a simulation. */
  function estimate(action: ActionId, value: bigint): { main: bigint; reserve: bigint } {
    if (!st || !info || value <= 0n || st.price === 0n) return { main: 0n, reserve: 0n };
    if (action === "add") {
      const net = value - (value * BigInt(mintFeeBps)) / BPS;
      return { main: st.nav === 0n ? 0n : (net * st.price) / st.nav, reserve: 0n };
    }
    if (action === "reduce" || action === "close") {
      const gross = (value * st.nav) / st.price;
      return { main: gross - (gross * BigInt(redeemFeeBps)) / BPS, reserve: 0n };
    }
    if (action === "deposit") {
      // The sUSD mint fee (marketInfo().fees.dollarMintFeeBps) is taken from the sUSD, rounded up, as LeveragePool does.
      const gross = (value * st.price) / WAD;
      return { main: gross - divUp(gross * BigInt(info.fees.dollarMintFeeBps), BPS), reserve: 0n };
    }
    if (action === "unstake") return { main: value, reserve: 0n };
    if (action === "redeem") {
      const pay = value - (value * BigInt(info.fees.dollarRedeemFeeBps)) / BPS;
      return { main: (pay * WAD) / st.price, reserve: 0n };
    }
    if (action === "pair" && st.leverageSupply > 0n) {
      const gross = (st.collateral * value) / st.leverageSupply;
      const target = st.effBand.target > 0n ? st.effBand.target : WAD;
      const fee = (gross * BigInt(redeemFeeBps) * WAD) / (BPS * target);
      return { main: gross - fee, reserve: (st.reserveBalance * value) / st.leverageSupply };
    }
    return { main: 0n, reserve: 0n };
  }

  function commonBlock(): string | null {
    if (!validVault) return t("read.binding");
    if (readError) return readError;
    if (loading || !info) return t("state.loading");
    if (!connected) return t("wallet.connectFirst");
    if (wallet.isWrongNetwork) return t("wallet.wrongNetwork");
    return null;
  }

  function blockReason(action: ActionId, value: bigint): string | null {
    const common = commonBlock();
    if (common) return common;
    if (!info || !st) return t("state.loading");
    const entry = action === "add" || action === "deposit";
    if (entry && !entryOpen) return t("phase.entryClosed");
    if (!entry && !exitOpen) return t("phase.entryClosed");
    const blocked = account?.operatorBlocked === true;
    const needsAmount = !["claim", "cycle", "cover", "sync"].includes(action);
    if (needsAmount) {
      if (value < 0n) return t("gate.amountInvalid");
      if (value === 0n) return t("gate.amount");
      if (value > maxFor(action === "close" ? "reduce" : action)) return t("gate.balance");
    }
    if (action === "add") {
      if (!stockSupported) return t("gate.stockUnsupported");
      if (!info.mintOpen) return st.priceJumpPending ? t("stat.priceJump") : !st.mintPriceFresh ? t("gate.priceStale") : t("stat.mintClosed");
      if (estimate("add", value).main > info.inventory) return t("err.InventoryExhausted");
    }
    if ((action === "reduce" || action === "close") && !info.redeemOpen) return t("stat.redeemWaiting");
    if (action === "deposit") {
      if (!stockSupported) return t("gate.stockUnsupported");
      if (blocked) return t("gate.operatorBlocked");
      if (st.priceJumpPending) return t("stat.priceJump");
      if (!st.mintPriceFresh) return t("gate.priceStale");
      if (info.mintsPaused) return t("err.MintsPaused");
      if (st.leverage >= st.effBand.sell) return t("err.LeverageTooHigh");
    }
    if ((action === "unstake" || action === "redeem" || action === "claim" || action === "pair") && blocked) return t("gate.operatorBlocked");
    if (action === "redeem" && !st.redeemPriceFresh) return t("gate.redeemStale");
    if (action === "claim" && pendingTotal === 0n) return t("gate.nothingToClaim");
    if (action === "pair" && account && dollarNeeded(value) > account.liquidDollar + account.staked) return t("gate.pairDollarShort");
    return null;
  }

  function approvalFor(action: ActionId, value: bigint): ApprovalPlan | null {
    if (!walletState) return null;
    if ((action === "add" || action === "deposit") && walletState.stockAllowance < value) {
      return { token: "stock", amount: value, allowance: walletState.stockAllowance };
    }
    if ((action === "reduce" || action === "close" || action === "pair") && walletState.tokenAllowance < value) {
      return { token: "market", amount: value, allowance: walletState.tokenAllowance };
    }
    return null;
  }

  // ---- Contract calls (every target is the vault, the market token or the declared bStock) ----
  const simulateVault = useCallback(
    (functionName: VaultWrite, args: bigint[]) =>
      sdk.simulateContract({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName, args }),
    [context.vaultAddress, sdk],
  );

  async function approveExact(plan: ApprovalPlan) {
    setTxState("approving");
    const simulation =
      plan.token === "stock"
        ? await sdk.simulateContract({ contract: "token", address: BSTOCK_TESTNET, abi: erc20Abi, functionName: "approve", args: [context.vaultAddress, plan.amount] })
        : await sdk.simulateContract({ contract: "token", address: context.tokenAddress, abi: erc20Abi, functionName: "approve", args: [context.vaultAddress, plan.amount] });
    const hash = await sdk.writeContract(simulation.request);
    setTxState("approval_confirming");
    const receipt = await sdk.waitForTx(hash);
    if (receipt.status !== "success") throw new Error("reverted");
    setTxDone(t("tx.approved"));
  }

  function approvalReview(action: ActionId, plan: ApprovalPlan): Review {
    const symbol = plan.token === "stock" ? stockSymbol : tokenSymbol;
    return {
      action,
      title: t("action.approve", undefined, { amount: fmt(plan.amount), symbol }),
      approve: plan,
      rows: [
        [t("review.token"), symbol],
        [t("review.amount"), fmt(plan.amount)],
        [t("review.spender"), `${t("addr.vault")} ${shortHex(context.vaultAddress)}`],
        [t("review.allowance"), fmt(plan.allowance)],
      ],
      note: t("review.exactApproval"),
    };
  }

  /** Simulates the action with a zero minimum to get the exact output, then sets the minimum from it. */
  async function quoteReview(action: ActionId, value: bigint): Promise<Review> {
    const vault = `${t("addr.vault")} ${shortHex(context.vaultAddress)}`;
    const slip = pctBps(slippageBps);
    if (action === "add") {
      const out = bigintResult((await simulateVault("depositLeverage", [value, 0n])).result);
      const min = minusSlippage(out, slippageBps);
      return {
        action, title: t("action.add"), fn: "depositLeverage", args: [value, min],
        rows: [
          [t("review.pay"), `${fmt(value)} ${stockSymbol}`], [t("review.spender"), vault],
          [t("review.allowance"), fmt(walletState?.stockAllowance)], [t("review.receive"), `${fmt(out)} ${tokenSymbol}`],
          [t("review.minOut", undefined, { slip }), `${fmt(min)} ${tokenSymbol}`], [t("review.fee"), pctBps(mintFeeBps)],
        ],
      };
    }
    if (action === "reduce" || action === "close") {
      const out = bigintResult((await simulateVault("redeemLeverage", [value, 0n])).result);
      const min = minusSlippage(out, slippageBps);
      return {
        action, title: action === "close" ? t("action.close") : t("action.reduce"), fn: "redeemLeverage", args: [value, min],
        rows: [
          [t("review.pay"), `${fmt(value)} ${tokenSymbol}`], [t("review.spender"), vault],
          [t("review.allowance"), fmt(walletState?.tokenAllowance)], [t("review.receive"), `${fmt(out)} ${stockSymbol}`],
          [t("review.minOut", undefined, { slip }), `${fmt(min)} ${stockSymbol}`], [t("review.fee"), pctBps(redeemFeeBps)],
        ],
      };
    }
    if (action === "deposit") {
      const out = bigintResult((await simulateVault("depositDollar", [value, 0n])).result);
      const min = minusSlippage(out, slippageBps);
      // The simulated output is net of the sUSD mint fee; the fee kept in the market is out x f / (1 - f).
      const mintFeeBpsUsd = BigInt(info?.fees.dollarMintFeeBps ?? 0);
      const mintFeeUsd = mintFeeBpsUsd > 0n && mintFeeBpsUsd < BPS ? divUp(out * mintFeeBpsUsd, BPS - mintFeeBpsUsd) : 0n;
      return {
        action, title: t("action.deposit"), fn: "depositDollar", args: [value, min],
        rows: [
          [t("review.pay"), `${fmt(value)} ${stockSymbol}`], [t("review.spender"), vault],
          [t("review.allowance"), fmt(walletState?.stockAllowance)], [t("review.receive"), `${fmt(out)} ${t("unit.stakedUsd")}`],
          [t("review.minOut", undefined, { slip }), `${fmt(min)} ${t("unit.stakedUsd")}`],
          [t("review.fee"), `${fmt(mintFeeUsd)} ${t("unit.usd")} · ${t("fee.dollarMint", undefined, { fee: pctBps(info?.fees.dollarMintFeeBps), symbol: tokenSymbol })}`],
        ],
      };
    }
    if (action === "unstake") {
      const out = bigintResult((await simulateVault("unstake", [value])).result);
      return {
        action, title: t("action.unstake"), fn: "unstake", args: [value],
        rows: [[t("review.amount"), `${fmt(value)} ${t("unit.stakedUsd")}`], [t("review.receive"), `${fmt(out)} ${t("unit.usd")}`], [t("review.fee"), t("fee.none")]],
      };
    }
    if (action === "redeem") {
      const fn: VaultWrite = redeemSource === "staked" ? "unstakeAndRedeem" : "redeemDollar";
      const result = (await simulateVault(fn, [value, 0n, 0n])).result;
      const stockOut = bigintResult(result, 0);
      const reserveOut = bigintResult(result, 1);
      const minStock = minusSlippage(stockOut, slippageBps);
      const minReserve = minusSlippage(reserveOut, slippageBps);
      return {
        action, title: t("action.redeem"), fn, args: [value, minStock, minReserve],
        rows: [
          [t("review.pay"), `${fmt(value)} ${redeemSource === "staked" ? t("unit.stakedUsd") : t("unit.usd")}`],
          [t("review.receive"), `${fmt(stockOut)} ${stockSymbol}`],
          ...(reserveOut > 0n ? ([[t("review.reserve"), fmt(reserveOut)]] as Array<[string, string]>) : []),
          [t("review.minOut", undefined, { slip }), `${fmt(minStock)} ${stockSymbol}`],
          [t("review.fee"), t("fee.redeemDollar", undefined, { fee: pctBps(info?.fees.dollarRedeemFeeBps) })],
        ],
      };
    }
    if (action === "claim") {
      const result = (await simulateVault("claimYield", [])).result;
      return {
        action, title: t("action.claim"), fn: "claimYield", args: [],
        rows: [
          [t("pos.pendingStock"), `${fmt(bigintResult(result, 0))} ${stockSymbol}`],
          [t("pos.pendingReward"), `${fmt(bigintResult(result, 1))} ${t("unit.usd")}`],
          [t("pos.pendingExtra"), `${fmt(bigintResult(result, 2))} ${quoteSymbol}`],
        ],
      };
    }
    if (action === "pair") {
      const result = (await simulateVault("pairExit", [value, 0n, 0n])).result;
      const burned = bigintResult(result, 0);
      const stockOut = bigintResult(result, 1);
      const reserveOut = bigintResult(result, 2);
      const minStock = minusSlippage(stockOut, slippageBps);
      const minReserve = minusSlippage(reserveOut, slippageBps);
      return {
        action, title: t("action.pairExit"), fn: "pairExit", args: [value, minStock, minReserve],
        rows: [
          [t("review.pay"), `${fmt(value)} ${tokenSymbol} + ${fmt(burned)} ${t("unit.usd")}`], [t("review.spender"), vault],
          [t("review.allowance"), fmt(walletState?.tokenAllowance)], [t("review.receive"), `${fmt(stockOut)} ${stockSymbol}`],
          ...(reserveOut > 0n ? ([[t("review.reserve"), fmt(reserveOut)]] as Array<[string, string]>) : []),
          [t("review.minOut", undefined, { slip }), `${fmt(minStock)} ${stockSymbol}`],
        ],
        note: t("pair.hint"),
      };
    }
    const fn: "cycle" | "cover" | "sync" = action === "cover" ? "cover" : action === "sync" ? "sync" : "cycle";
    await simulateVault(fn, []);
    return { action, title: t(KEEPER_KEYS[fn]), fn, args: [], rows: [[t("review.fee"), t("fee.none")]], note: t("keeper.note") };
  }

  async function prepare(action: ActionId, override?: bigint) {
    if (writeLock.current) return;
    setTxError(null);
    setTxDone(null);
    setReview(null);
    const value = override ?? parsedAmount;
    const reason = blockReason(action, value);
    if (reason) {
      setTxError(reason);
      return;
    }
    if (action === "add" && !riskAccepted) {
      setRiskChecked(false);
      setRiskPrompt(true);
      return;
    }
    const plan = approvalFor(action, value);
    if (plan) {
      setReview(approvalReview(action, plan));
      return;
    }
    writeLock.current = true;
    setBusy(action);
    setTxState("simulating");
    try {
      setReview(await quoteReview(action, value));
      setTxState("idle");
    } catch (error) {
      setTxError(explainError(error));
      setTxState("failed");
    } finally {
      writeLock.current = false;
      setBusy(null);
    }
  }

  async function confirm() {
    if (!review || writeLock.current) return;
    const current = review;
    if (wallet.isWrongNetwork || !connected) {
      setTxError(wallet.isWrongNetwork ? t("wallet.wrongNetwork") : t("wallet.connectFirst"));
      return;
    }
    writeLock.current = true;
    setBusy(current.action);
    setTxError(null);
    setTxDone(null);
    try {
      if (current.approve) {
        await approveExact(current.approve);
      } else if (current.fn) {
        setTxState("simulating");
        const simulation = await simulateVault(current.fn, current.args ?? []);
        setTxState("writing");
        const hash = await sdk.writeContract(simulation.request);
        setTxState("confirming");
        const receipt = await sdk.waitForTx(hash);
        if (receipt.status !== "success") throw new Error("reverted");
        setTxDone(t("tx.success"));
        setAmountText("");
      }
      setReview(null);
      setTxState("success");
      await loadData();
      void sdk.refetch();
    } catch (error) {
      const rejected = handleTxError(error, txMessages) === txMessages.userRejected;
      setTxError(rejected ? t("tx.rejected") : error instanceof Error && error.message === "reverted" ? t("tx.reverted") : explainError(error));
      setTxState("failed");
    } finally {
      writeLock.current = false;
      setBusy(null);
    }
  }

  function acceptRisk() {
    if (!riskChecked) return;
    setRiskAccepted(true);
    setRiskPrompt(false);
  }

  async function loadActivity() {
    if (activityBusy || !validVault) return;
    setActivityBusy(true);
    setActivityError(null);
    try {
      const latest = await sdk.getBlockNumber();
      const fromBlock = latest > ACTIVITY_BLOCKS ? latest - ACTIVITY_BLOCKS : 0n;
      const names = ["LeverageDeposited", "LeverageRedeemed", "DollarDeposited", "PairExited", "Covered"];
      const items: ActivityItem[] = [];
      for (const eventName of names) {
        const logs = await sdk.getContractEvents<EventLog>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, eventName, fromBlock, toBlock: latest });
        for (const log of logs) items.push(describeEvent(log));
      }
      items.sort((a, b) => (a.block === b.block ? 0 : a.block > b.block ? -1 : 1));
      setActivity(items.slice(0, ACTIVITY_LIMIT));
    } catch {
      setActivityError(t("activity.failed"));
    } finally {
      setActivityBusy(false);
    }
  }

  function describeEvent(log: EventLog): ActivityItem {
    const args = log.args ?? {};
    const n = (key: string) => (typeof args[key] === "bigint" ? (args[key] as bigint) : 0n);
    const hash = log.transactionHash ?? "";
    const block = log.blockNumber ?? 0n;
    const key = `${hash}-${log.logIndex ?? 0}-${log.eventName ?? ""}`;
    switch (log.eventName) {
      case "LeverageDeposited":
        return { key, block, hash, kind: t("action.add"), detail: `${fmt(n("stockIn"))} ${stockSymbol} → ${fmt(n("tokenOut"))} ${tokenSymbol}` };
      case "LeverageRedeemed":
        return { key, block, hash, kind: t("action.reduce"), detail: `${fmt(n("tokenIn"))} ${tokenSymbol} → ${fmt(n("stockOut"))} ${stockSymbol}` };
      case "DollarDeposited":
        return { key, block, hash, kind: t("action.deposit"), detail: `${fmt(n("stockIn"))} ${stockSymbol} → ${fmt(n("sOut"))} ${t("unit.stakedUsd")}` };
      case "PairExited":
        return { key, block, hash, kind: t("action.pairExit"), detail: `${fmt(n("tokenIn"))} ${tokenSymbol} + ${fmt(n("sBurned"))} ${t("unit.usd")} → ${fmt(n("stockOut"))} ${stockSymbol}` };
      default:
        return { key, block, hash, kind: t("activity.covered"), detail: `${fmt(n("stockDonated"))} ${stockSymbol} · ${fmt(n("sUsdRetired"))} ${t("unit.usd")}` };
    }
  }

  // ---- View helpers ----
  const zoneLabel = !st ? "—" : st.zone === 1 ? t("zone.sell") : st.zone === 2 ? t("zone.buy") : t("zone.in");
  const zoneTone = !st ? undefined : st.zone === 0 ? "good" : "warn";
  const ageText =
    priceAgeSeconds === null
      ? info ? t("stat.priceNever") : "—"
      : priceAgeSeconds < 120n
        ? t("stat.priceAge", undefined, { s: priceAgeSeconds.toString() })
        : priceAgeSeconds < 7_200n
          ? t("stat.priceAgeMin", undefined, { m: (priceAgeSeconds / 60n).toString() })
          : t("stat.priceAgeHour", undefined, { h: (priceAgeSeconds / 3_600n).toString() });
  const band = st?.effBand ?? info?.band ?? null;
  const barLow = band ? band.buy - WAD / 10n : 0n;
  const barHigh = band ? band.sell + WAD / 10n : 0n;
  const selectedMax = maxFor(currentAction);
  const selectedEstimate = estimate(currentAction, parsedAmount > 0n ? parsedAmount : 0n);
  const selectedReason = tab === "more" ? commonBlock() : blockReason(currentAction, parsedAmount);
  const selectedPlan = parsedAmount > 0n ? approvalFor(currentAction, parsedAmount) : null;
  const working = busy !== null;
  const inputUnit =
    currentAction === "add" || currentAction === "deposit"
      ? stockSymbol
      : currentAction === "reduce" || currentAction === "pair"
        ? tokenSymbol
        : currentAction === "redeem" && redeemSource === "wallet"
          ? t("unit.usd")
          : t("unit.stakedUsd");
  const estimateUnit =
    currentAction === "add" ? tokenSymbol : currentAction === "deposit" ? t("unit.stakedUsd") : currentAction === "unstake" ? t("unit.usd") : stockSymbol;
  const primaryLabel = selectedPlan
    ? t("action.approve", undefined, { amount: fmt(selectedPlan.amount), symbol: selectedPlan.token === "stock" ? stockSymbol : tokenSymbol })
    : currentAction === "add"
      ? t("action.add")
      : currentAction === "reduce"
        ? t("action.reduce")
        : currentAction === "deposit"
          ? t("action.deposit")
          : currentAction === "unstake"
            ? t("action.unstake")
            : currentAction === "redeem"
              ? t("action.redeem")
              : currentAction === "pair"
                ? t("action.pairExit")
                : t("action.claim");
  const tabs: Array<[Tab, string]> = [["lev", t("tab.lev")], ["usd", t("tab.usd")], ["yield", t("tab.yield")], ["pair", t("tab.pair")], ["more", t("tab.more")]];

  function switchTab(next: Tab) {
    setTab(next);
    setAmountText("");
    setReview(null);
    setTxError(null);
    setTxDone(null);
    setTxState("idle");
  }

  return (
    <div className="w-full min-w-0 space-y-3 text-white">
      <section className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div className="min-w-0">
            <h2 className="break-words text-base font-semibold leading-6">{t("title", undefined, { symbol: tokenSymbol })}</h2>
            <p className="text-xs leading-5 text-[#9AA0A6]">{t("subtitle")}</p>
          </div>
          <div className="flex flex-wrap gap-2">
            <StatusBadge tone={riskTone}>{riskLabel}</StatusBadge>
            <StatusBadge tone={marketPhase === "dex-listed" ? "success" : "warning"}>{phaseLabel}</StatusBadge>
          </div>
        </div>
        {riskLevel === null ? <Alert tone="danger" className="mt-3">{t("risk.missingNotice")}</Alert> : riskLevel === 0 || riskLevel >= 4 ? <Alert tone="warning" className="mt-3">{t("risk.reviewNotice")}</Alert> : null}
        <p className="mt-2 text-xs leading-5 text-[#FFD166]">{t("risk.upgrade")}</p>
      </section>

      {readError ? (
        <Alert tone="danger">
          <span className="mr-2">{readError}</span>
          <Button size="sm" variant="outline" type="button" onClick={() => { setLoading(true); void loadData(); }}>{t("action.retry")}</Button>
        </Alert>
      ) : null}

      <div className="grid min-w-0 gap-3 lg:grid-cols-[minmax(0,1.1fr)_minmax(0,0.9fr)]">
        <div className="min-w-0 space-y-3">
          <section aria-label={t("section.market")} className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
            <h3 className="mb-2 text-sm font-semibold">{t("section.market")}</h3>
            {loading && !info ? <p className="text-sm text-[#9AA0A6]">{t("state.loading")}</p> : null}
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
              <Stat label={t("stat.price")} value={usd(st?.price)} hint={ageText} tone={st && !st.mintPriceFresh ? "warn" : undefined} />
              <Stat label={t("stat.nav")} value={usd(st?.nav, 4)} hint={tokenSymbol} />
              <Stat label={t("stat.leverage")} value={times(st?.leverage)} hint={band ? t("stat.band", undefined, { buy: times(band.buy), target: times(band.target), sell: times(band.sell) }) : undefined} tone={zoneTone} />
              <Stat label={t("stat.backing")} value={pctWad(st?.backing, 1)} tone={st && st.backing < WAD ? "bad" : undefined} />
              <Stat label={t("stat.funding")} value={st ? t("stat.perYear", undefined, { v: pctWad(st.fundingRate) }) : "—"} hint={t("stat.fundingHint")} />
              <Stat label={t("stat.zone")} value={zoneLabel} tone={zoneTone} />
            </div>
            {st && band ? (
              <div className="mt-3" aria-label={t("stat.leverage")}>
                <div className="relative h-2 rounded-full bg-white/10">
                  <div className="absolute top-0 h-2 rounded-full bg-[#2EDEDB]/30" style={{ left: `${barPosition(band.buy, barLow, barHigh)}%`, width: `${barPosition(band.sell, barLow, barHigh) - barPosition(band.buy, barLow, barHigh)}%` }} />
                  <div className="absolute -top-1 h-4 w-0.5 bg-white/60" style={{ left: `${barPosition(band.target, barLow, barHigh)}%` }} />
                  <div className="absolute -top-1 h-4 w-4 -translate-x-1/2 rounded-full border-2 border-black bg-[#D0FF00]" style={{ left: `${barPosition(st.leverage, barLow, barHigh)}%` }} />
                </div>
                <div className="mt-1 flex justify-between text-[11px] text-[#9AA0A6]">
                  <span>{t("band.buy")} {times(band.buy)}</span>
                  <span>{t("band.target")} {times(band.target)}</span>
                  <span>{t("band.sell")} {times(band.sell)}</span>
                </div>
              </div>
            ) : null}
            <div className="mt-3 space-y-2">
              {st?.priceJumpPending ? <Alert tone="warning">{t("stat.priceJump")}</Alert> : null}
              {info && !info.mintOpen ? <Alert tone="warning">{t("stat.mintClosed")}</Alert> : null}
              {info && !info.redeemOpen ? (
                <Alert tone="warning">
                  <span className="mr-2">{t("stat.redeemWaiting")}</span>
                  <Button size="sm" variant="outline" type="button" onClick={() => switchTab("pair")}>{t("tab.pair")}</Button>
                </Alert>
              ) : null}
              {st && st.backing < WAD ? <Alert tone="danger">{t("stat.underBacked")}</Alert> : null}
            </div>
            <div className="mt-2 divide-y divide-white/5">
              <Line label={t("stat.supply")} value={t("stat.circulating", undefined, { n: fmt(info?.circulating, 0), m: fmt(info?.inventory, 0) })} />
              <Line label={t("stat.exhaustion")} value={usd(info?.navAtExhaustion, 4)} />
              <Line label={t("stat.cushion")} value={info ? t("stat.cushionValue", undefined, { s: fmt(info.cushionStaked, 2), b: fmt(info.cushionPendingStock), symbol: stockSymbol }) : "—"} />
              <Line label={t("stat.marketValue")} value={st ? t("stat.marketValueValue", undefined, { v: usd(st.valueUsd, 0), s: usd(st.dollarSupply, 0) }) : "—"} />
            </div>
          </section>

          <section aria-label={t("section.position")} className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
            <h3 className="mb-2 text-sm font-semibold">{t("section.position")}</h3>
            {!connected ? <p className="text-sm text-[#9AA0A6]">{t("wallet.connectToSee")}</p> : null}
            <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
              <Stat label={tokenSymbol} value={fmt(account?.tokenBalance)} hint={account ? t("pos.value", undefined, { v: usd(account.valueUsd) }) : undefined} />
              <Stat label={t("pos.staked")} value={fmt(account?.staked, 2)} hint={t("unit.stakedUsd")} />
              <Stat label={t("pos.wallet")} value={fmt(account?.liquidDollar, 2)} hint={t("unit.usd")} />
              <Stat label={t("pos.pendingStock")} value={fmt(account?.pendingStock)} hint={stockSymbol} tone={account && account.pendingStock > 0n ? "good" : undefined} />
              <Stat label={t("pos.pendingReward")} value={fmt(account?.pendingReward, 2)} hint={t("unit.usd")} tone={account && account.pendingReward > 0n ? "good" : undefined} />
              <Stat label={t("pos.pendingExtra")} value={fmt(account?.pendingExtra)} hint={quoteSymbol} tone={account && account.pendingExtra > 0n ? "good" : undefined} />
            </div>
            <p className="mt-3 rounded-[10px] border border-[#FFD166]/30 bg-[#FFD166]/5 px-3 py-2 text-xs leading-5 text-[#FFE3A3]">
              {st ? t("cost.line", undefined, { cost: pctWad(costWad), per: usd(costPer1000), rate: pctWad(st.fundingRate), borrow: formatTokenAmount(borrowWad, 18, 2), fee: pctBps(mintFeeBps) }) : t("cost.lineEmpty")}
            </p>
            {account?.operatorBlocked ? <Alert tone="warning" className="mt-2">{t("gate.operatorBlocked")}</Alert> : null}
          </section>
        </div>
        <section aria-label={t("section.actions")} className="min-w-0 space-y-3 rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
          <div className="flex flex-wrap gap-2" role="tablist">
            {tabs.map(([id, label]) => (
              <Button key={id} size="sm" type="button" role="tab" aria-selected={tab === id} variant={tab === id ? "default" : "outline"} disabled={working} onClick={() => switchTab(id)}>
                {label}
              </Button>
            ))}
          </div>

          {!connected ? (
            <Alert tone="info">
              <span className="mr-2">{t("wallet.connectFirst")}</span>
              <Button size="sm" type="button" onClick={() => wallet.connect()}>{t("wallet.connect")}</Button>
            </Alert>
          ) : null}
          {connected && wallet.isWrongNetwork ? (
            <Alert tone="warning">
              <span className="mr-2">{t("wallet.wrongNetwork")}</span>
              <Button size="sm" type="button" disabled={!wallet.canSwitchChain || wallet.isSwitchingChain} onClick={() => void wallet.switchChain()}>{t("wallet.switch")}</Button>
            </Alert>
          ) : null}

          {tab === "lev" ? (
            <div className="space-y-2">
              <div className="flex flex-wrap gap-2">
                <Button size="sm" type="button" variant={levMode === "add" ? "secondary" : "ghost"} disabled={working} onClick={() => { setLevMode("add"); setReview(null); }}>{t("action.add")}</Button>
                <Button size="sm" type="button" variant={levMode === "reduce" ? "secondary" : "ghost"} disabled={working} onClick={() => { setLevMode("reduce"); setReview(null); }}>{t("action.reduce")}</Button>
              </div>
              <p className="text-xs leading-5 text-[#9AA0A6]">{levMode === "add" ? t("mech.add") : t("mech.reduce")}</p>
            </div>
          ) : null}
          {tab === "usd" ? (
            <div className="space-y-2">
              <div className="flex flex-wrap gap-2">
                {(["deposit", "unstake", "redeem"] as const).map((mode) => (
                  <Button key={mode} size="sm" type="button" variant={usdMode === mode ? "secondary" : "ghost"} disabled={working} onClick={() => { setUsdMode(mode); setReview(null); setAmountText(""); }}>
                    {t(DOLLAR_MODE_KEYS[mode])}
                  </Button>
                ))}
              </div>
              {usdMode === "redeem" ? (
                <div className="flex flex-wrap gap-2">
                  <Button size="sm" type="button" variant={redeemSource === "staked" ? "secondary" : "ghost"} disabled={working} onClick={() => { setRedeemSource("staked"); setReview(null); }}>{t("redeem.fromStaked")}</Button>
                  <Button size="sm" type="button" variant={redeemSource === "wallet" ? "secondary" : "ghost"} disabled={working} onClick={() => { setRedeemSource("wallet"); setReview(null); }}>{t("redeem.fromWallet")}</Button>
                </div>
              ) : null}
              <p className="text-xs leading-5 text-[#9AA0A6]">{usdMode === "deposit" ? t("mech.deposit", undefined, { fee: pctBps(info?.fees.dollarMintFeeBps) }) : usdMode === "unstake" ? t("mech.unstake") : t("mech.redeem")}</p>
            </div>
          ) : null}
          {tab === "pair" ? <p className="text-xs leading-5 text-[#9AA0A6]">{t("mech.pair")}</p> : null}
          {tab === "yield" ? <p className="text-xs leading-5 text-[#9AA0A6]">{t("mech.claim")}</p> : null}

          {tab !== "yield" && tab !== "more" ? (
            <div className="space-y-2">
              <div className="flex items-center justify-between gap-2 text-xs text-[#9AA0A6]">
                <span>{t("input.amount", undefined, { unit: inputUnit })}</span>
                <span className="text-right">{t("input.available", undefined, { v: fmt(selectedMax) })}</span>
              </div>
              <div className="flex gap-2">
                <Input value={amountText} inputMode="decimal" placeholder="0.0" aria-label={t("input.amount", undefined, { unit: inputUnit })} disabled={working} onChange={(event) => { setAmountText(event.target.value); setReview(null); }} />
                <Button size="sm" type="button" variant="outline" className="h-10 shrink-0" disabled={working || selectedMax === 0n} onClick={() => { setAmountText(formatUnits(selectedMax, 18)); setReview(null); }}>{t("input.max")}</Button>
              </div>
              {parsedAmount > 0n ? (
                <p className="text-xs leading-5 text-[#D4D4D4]">
                  {t("input.estimate", undefined, { v: fmt(selectedEstimate.main), unit: estimateUnit })}
                  {selectedEstimate.reserve > 0n ? ` · ${t("review.reserve")} ${fmt(selectedEstimate.reserve)}` : ""}
                  {currentAction === "pair" ? ` · ${t("pair.needs", undefined, { v: fmt(dollarNeeded(parsedAmount)) })}` : ""}
                </p>
              ) : null}
              {currentAction !== "unstake" ? (
                <div className="flex flex-wrap items-center gap-2 text-xs text-[#9AA0A6]">
                  <span>{t("input.slippage")}</span>
                  {SLIPPAGE_CHOICES.map((bps) => (
                    <Button key={bps} size="sm" type="button" variant={slippageBps === bps ? "secondary" : "ghost"} disabled={working} onClick={() => { setSlippageBps(bps); setReview(null); }}>{pctBps(bps)}</Button>
                  ))}
                </div>
              ) : null}
            </div>
          ) : null}

          {tab === "yield" ? (
            <div className="divide-y divide-white/5">
              <Line label={t("pos.pendingStock")} value={`${fmt(account?.pendingStock)} ${stockSymbol}`} />
              <Line label={t("pos.pendingReward")} value={`${fmt(account?.pendingReward, 2)} ${t("unit.usd")}`} />
              <Line label={t("pos.pendingExtra")} value={`${fmt(account?.pendingExtra)} ${quoteSymbol}`} />
            </div>
          ) : null}

          {riskPrompt ? (
            <div className="space-y-2 rounded-[10px] border border-[#FF4A55]/50 bg-[#FF4A55]/10 p-3" role="dialog" aria-label={t("risk.title")}>
              <p className="text-sm font-semibold">{t("risk.title")}</p>
              <p className="text-sm leading-6">{t("risk.body")}</p>
              <label className="flex items-center gap-2 text-sm">
                <input type="checkbox" checked={riskChecked} onChange={(event) => setRiskChecked(event.target.checked)} />
                <span>{t("risk.ack")}</span>
              </label>
              <div className="flex flex-wrap gap-2">
                <Button size="sm" type="button" disabled={!riskChecked} onClick={acceptRisk}>{t("action.continue")}</Button>
                <Button size="sm" type="button" variant="ghost" onClick={() => setRiskPrompt(false)}>{t("action.cancel")}</Button>
              </div>
            </div>
          ) : null}

          {review ? (
            <div className="space-y-1 rounded-[10px] border border-[#D0FF00]/40 bg-[#101400] p-3" aria-label={t("review.title")}>
              <p className="text-sm font-semibold">{review.title}</p>
              <div className="divide-y divide-white/5">
                {review.rows.map(([label, value]) => <Line key={label} label={label} value={value} />)}
              </div>
              {review.note ? <p className="text-xs leading-5 text-[#9AA0A6]">{review.note}</p> : null}
              <div className="flex flex-wrap gap-2 pt-2">
                <TxButton type="button" className="flex-1" state={busy === review.action ? txState : "idle"} idleLabel={t("action.confirm")} disabled={working || wallet.isWrongNetwork || !connected} onClick={() => void confirm()}>
                  {busy === review.action ? t(TX_STATE_KEYS[txState]) : t("action.confirm")}
                </TxButton>
                <Button type="button" variant="ghost" disabled={working} onClick={() => setReview(null)}>{t("action.cancel")}</Button>
              </div>
            </div>
          ) : null}

          {tab === "more" ? (
            <div className="space-y-2">
              <p className="text-xs leading-5 text-[#9AA0A6]">{t("keeper.note")}</p>
              <div className="flex flex-wrap gap-2">
                {(["cycle", "cover", "sync"] as const).map((fn) => (
                  <Button key={fn} size="sm" type="button" variant="outline" loading={busy === fn} disabled={working || Boolean(selectedReason) || !exitOpen} onClick={() => void prepare(fn)}>{t(KEEPER_KEYS[fn])}</Button>
                ))}
              </div>
            </div>
          ) : !review && !riskPrompt ? (
            <div className="space-y-2">
              {selectedReason && !(selectedReason === t("gate.amount") && parsedAmount === 0n) ? <p className="text-xs leading-5 text-[#FFD166]">{selectedReason}</p> : null}
              <TxButton type="button" className="w-full" state={busy === currentAction ? txState : "idle"} idleLabel={primaryLabel} disabled={working || Boolean(selectedReason)} onClick={() => void prepare(currentAction)}>
                {busy === currentAction ? t(TX_STATE_KEYS[txState]) : primaryLabel}
              </TxButton>
              {tab === "lev" && levMode === "reduce" ? (
                <Button type="button" variant="outline" className="w-full" disabled={working || Boolean(blockReason("close", account?.tokenBalance ?? 0n))} onClick={() => void prepare("close", account?.tokenBalance ?? 0n)}>
                  {t("action.close")}
                </Button>
              ) : null}
            </div>
          ) : null}

          {txError ? <Alert tone="danger">{txError}</Alert> : null}
          {txDone ? <Alert tone="success">{txDone}</Alert> : null}
        </section>
      </div>

      <section aria-label={t("section.fees")} className="rounded-[14px] border border-white/10 bg-black/30 p-3 text-xs leading-5 text-[#D4D4D4] sm:p-4">
        <h3 className="mb-1 text-sm font-semibold text-white">{t("section.fees")}</h3>
        <p>
          {info
            ? t("fee.line", undefined, {
                mint: pctBps(mintFeeBps), staker: pctBps(info.fees.mintStakerBps), more: pctBps(info.fees.mintTreasuryBps),
                dollarMint: pctBps(info.fees.dollarMintFeeBps), redeem: pctBps(info.fees.dollarRedeemFeeBps), funding: pctWad(BigInt(info.fees.fundingAtTarget)),
                tax: taxBps === null ? "—" : pctBps(taxBps), taxMore: pctBps(info.taxMoreBps), taxStaker: pctBps(info.taxStakerBps), taxCushion: pctBps(info.taxCushionBps),
              })
            : t("state.loading")}
        </p>
      </section>

      <section aria-label={t("section.activity")} className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h3 className="text-sm font-semibold">{t("section.activity")}</h3>
          <Button size="sm" type="button" variant="outline" loading={activityBusy} disabled={activityBusy || !validVault} onClick={() => void loadActivity()}>
            {activity ? t("action.refresh") : t("activity.load")}
          </Button>
        </div>
        <p className="mt-1 text-xs text-[#9AA0A6]">{t("activity.window")}</p>
        {activityError ? <Alert tone="danger" className="mt-2">{activityError}</Alert> : null}
        {activity && activity.length === 0 ? <p className="mt-2 text-sm text-[#9AA0A6]">{t("activity.empty")}</p> : null}
        {activity && activity.length > 0 ? (
          <ul className="mt-2 divide-y divide-white/5">
            {activity.map((item) => (
              <li key={item.key} className="flex min-w-0 flex-wrap items-center justify-between gap-2 py-2 text-xs">
                <span className="min-w-0 break-words text-[#D4D4D4]"><span className="font-semibold text-white">{item.kind}</span> · {item.detail}</span>
                <span className="flex items-center gap-1 text-[#9AA0A6]">#{item.block.toString()} {shortHex(item.hash)} {item.hash ? <CopyButton value={item.hash} /> : null}</span>
              </li>
            ))}
          </ul>
        ) : null}
      </section>

      <section aria-label={t("section.addresses")} className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
        <h3 className="mb-1 text-sm font-semibold">{t("section.addresses")}</h3>
        <div className="divide-y divide-white/5">
          {([
            [t("addr.vault"), context.vaultAddress],
            [tokenSymbol, context.tokenAddress],
            [stockSymbol, addresses?.stock],
            [t("addr.pool"), addresses?.pool],
            [t("addr.stabilityPool"), addresses?.stabilityPool],
            [t("addr.dollar"), addresses?.dollarToken],
          ] as Array<[string, string | undefined]>).map(([label, value]) => (
            <div key={label} className="flex min-w-0 items-center justify-between gap-2 py-1.5 text-sm">
              <span className="min-w-0 truncate text-[#9AA0A6]">{label}</span>
              <span className="flex items-center gap-1 font-mono text-xs text-white">
                {isAddress(value) ? shortHex(value) : "—"}
                {isAddress(value) ? <CopyButton value={value} /> : null}
              </span>
            </div>
          ))}
        </div>
      </section>
    </div>
  );
}
