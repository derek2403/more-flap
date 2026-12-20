"use client";

import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import type { VaultComponentProps } from "@/src/sdk";
import { formatPercentBps, formatTokenAmount, handleTxError, isActionAvailableForPhase, readTaxVaultHostContext, useFlapSdk } from "@/src/sdk";
import { Alert, Button, CopyButton, StatusBadge, TxButton, type TxButtonState } from "@/src/ui";
import { vaultAbi } from "./VaultABI";

// The vault of MORE's platform coin (SPEC-V2 §4.5). It reads only this vault; the only writes are the two
// keeper calls anyone may make, drip() and cycle(). Admin functions (setMarkets, buyback, upgrade) are
// described in text and never offered.
const REFRESH_MS = 10_000;
const ACTIVITY_BLOCKS = 20_000n;
const ACTIVITY_LIMIT = 20;
const SECONDS_PER_DAY = 86_400n;
// Site-relative path of the MORE Mini App on Flap (slug `more`). The Vault UI has no navigation API, so this is a
// plain in-site link.
const MINI_APP_PATH = "/apps/more";

type Hex = `0x${string}`;
type KeeperAction = "drip" | "cycle";

interface RewardInfo {
  reserve: bigint; rate: bigint; start: bigint; end: bigint; lastDrip: bigint;
  markets: readonly Hex[]; weightsBps: readonly number[]; releasable: bigint;
}
interface TaxInfo {
  bnbReceived: bigint; sentToMore: bigint; parked: bigint; buybackBudget: bigint; bnbSpentOnBuybacks: bigint; coinBought: bigint;
  moreBps: number; maxBuybackWei: bigint; lastBuyback: bigint;
}
interface Review { action: KeeperAction; rows: Array<[string, string]>; note: string }
interface ActivityItem { key: string; block: bigint; hash: string; kind: string; detail: string }
interface EventLog { eventName?: string; args?: Record<string, unknown>; blockNumber?: bigint | null; transactionHash?: string | null; logIndex?: number | null }

// Revert names the UI explains. Anything else shows the generic text.
const ERROR_KEYS: Record<string, string> = {
  ZeroAmount: "err.ZeroAmount", NotInitialized: "err.NotInitialized", NotAuthorized: "err.NotAuthorized",
  TransferAmountMismatch: "err.TransferAmountMismatch", Reentrancy: "err.Reentrancy",
};
const KNOWN_ERRORS = Object.keys(ERROR_KEYS);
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
  const [whole, fraction] = text.split(".");
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  return fraction ? `${grouped}.${fraction}` : grouped;
}

/** 18-decimal amount for display (rounded down). */
function fmt(value: bigint | null | undefined, precision = 4) {
  if (value === null || value === undefined) return "—";
  return groupDigits(formatTokenAmount(value, 18, precision));
}

function shortHex(value: string) {
  return value.length > 12 ? `${value.slice(0, 6)}…${value.slice(-4)}` : value;
}

function isAddress(value: string | undefined): value is Hex {
  return typeof value === "string" && /^0x[0-9a-fA-F]{40}$/.test(value) && !/^0x0{40}$/i.test(value);
}

function sameAddress(a: string | undefined, b: string | undefined) {
  return Boolean(a && b && a.toLowerCase() === b.toLowerCase());
}

function bigintAt(result: unknown, index: number): bigint {
  if (Array.isArray(result) && typeof result[index] === "bigint") return result[index] as bigint;
  return 0n;
}

function Stat({ label, value, hint, tone }: { label: string; value: ReactNode; hint?: ReactNode; tone?: "good" | "warn" | "bad" }) {
  const valueTone = tone === "good" ? "text-[#2EDEDB]" : tone === "warn" ? "text-[#FFD166]" : tone === "bad" ? "text-[#FF4A55]" : "text-white";
  return (
    <div className="min-w-0 rounded-[10px] border border-white/10 bg-black/30 px-3 py-2">
      <div className="break-words text-[11px] font-medium leading-4 text-[#84888C]">{label}</div>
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

function Section({ label, children }: { label: string; children: ReactNode }) {
  return (
    <section aria-label={label} className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
      <h3 className="mb-2 text-sm font-semibold">{label}</h3>
      {children}
    </section>
  );
}

export default function MorePlatformCoinVault(_props: VaultComponentProps) {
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
  // drip() and cycle() are keeper calls that move no holder's funds, so they are open in every market phase.
  const actionOpen = isActionAvailableForPhase("both", marketPhase);
  const validVault = isAddress(context.vaultAddress) && isAddress(context.tokenAddress);
  const symbol = context.tokenSymbol || "MORE";

  const [reward, setReward] = useState<RewardInfo | null>(null);
  const [tax, setTax] = useState<TaxInfo | null>(null);
  const [unbooked, setUnbooked] = useState<bigint | null>(null);
  const [marketBudget, setMarketBudget] = useState<bigint | null>(null);
  const [retired, setRetired] = useState<bigint | null>(null);
  const [marketBnb, setMarketBnb] = useState<bigint | null>(null);
  const [unsplit, setUnsplit] = useState<bigint | null>(null);
  const [loading, setLoading] = useState(true);
  const [readError, setReadError] = useState<string | null>(null);
  const [review, setReview] = useState<Review | null>(null);
  const [busy, setBusy] = useState<KeeperAction | null>(null);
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
      setReward(null);
      setTax(null);
      setReadError(t("read.binding"));
      setLoading(false);
      return;
    }
    try {
      const read = <T,>(functionName: "token" | "rewardInfo" | "taxInfo" | "unbookedBnb" | "unsplitBnb" | "marketBuybackBnb" | "marketBudget" | "retired") =>
        sdk.readContract<T>({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName });
      const [coin, nextReward, nextTax, nextUnbooked, nextUnsplit, nextMarketBnb, nextBudget, nextRetired] = await Promise.all([
        read<Hex>("token"), read<RewardInfo>("rewardInfo"), read<TaxInfo>("taxInfo"), read<bigint>("unbookedBnb"), read<bigint>("unsplitBnb"), read<bigint>("marketBuybackBnb"),
        read<bigint>("marketBudget"), read<bigint>("retired"),
      ]);
      if (revision !== readRevision.current) return;
      if (!sameAddress(coin, context.tokenAddress)) {
        setReward(null);
        setTax(null);
        setReadError(t("read.binding"));
        return;
      }
      setReward(nextReward);
      setTax(nextTax);
      setUnbooked(nextUnbooked);
      setUnsplit(nextUnsplit);
      setMarketBnb(nextMarketBnb);
      setMarketBudget(nextBudget);
      setRetired(nextRetired);
      setReadError(null);
    } catch {
      if (revision === readRevision.current) setReadError(t("read.failed"));
    } finally {
      if (revision === readRevision.current) setLoading(false);
    }
  }, [context.tokenAddress, context.vaultAddress, sdk, t, validVault]);

  useEffect(() => {
    setLoading(true);
    void loadData();
    const timer = setInterval(() => void loadData(), REFRESH_MS);
    return () => {
      clearInterval(timer);
      readRevision.current += 1;
    };
  }, [loadData, sdk.refetchNonce]);

  const connected = Boolean(context.userAddress) && wallet.isConnected;
  const perDay = reward ? reward.rate * SECONDS_PER_DAY : null;
  const nowSeconds = BigInt(Math.floor(Date.now() / 1000));
  const started = Boolean(reward && reward.start > 0n);
  const ended = Boolean(reward && reward.start > 0n && reward.end > 0n && nowSeconds >= reward.end);
  const waitingBnb = unbooked !== null && unsplit !== null ? unbooked + unsplit : null;

  function when(seconds: bigint | undefined) {
    if (!seconds || seconds === 0n) return null;
    return Intl.DateTimeFormat(i18n.locale, { dateStyle: "medium", timeStyle: "short" }).format(Number(seconds) * 1000);
  }

  function blockReason(action: KeeperAction): string | null {
    if (!validVault) return t("read.binding");
    if (readError) return readError;
    if (loading || !reward) return t("state.loading");
    if (!actionOpen) return t("gate.phase");
    if (!connected) return t("wallet.connectFirst");
    if (wallet.isWrongNetwork) return t("wallet.wrongNetwork");
    if (action === "drip" && reward.releasable === 0n) return t("gate.noRelease");
    return null;
  }

  async function simulateVault(fn: KeeperAction) {
    return sdk.simulateContract({ contract: "vault", address: context.vaultAddress, abi: vaultAbi, functionName: fn, args: [], account: context.userAddress });
  }

  async function prepare(action: KeeperAction) {
    if (writeLock.current) return;
    setTxError(null);
    setTxDone(null);
    setReview(null);
    const reason = blockReason(action);
    if (reason) {
      setTxError(reason);
      return;
    }
    writeLock.current = true;
    setBusy(action);
    setTxState("simulating");
    try {
      const simulation = await simulateVault(action);
      const rows: Array<[string, string]> = [
        [t("review.call"), `${action}()`],
        [t("review.contract"), shortHex(context.vaultAddress)],
      ];
      if (action === "drip") rows.push([t("review.releasable"), `${fmt(bigintAt(simulation.result, 0))} ${symbol}`]);
      setReview({ action, rows, note: t("review.cost") });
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
      setTxState("simulating");
      const simulation = await simulateVault(current.action);
      setTxState("writing");
      const hash = await sdk.writeContract(simulation.request);
      setTxState("confirming");
      const receipt = await sdk.waitForTx(hash);
      if (receipt.status !== "success") throw new Error("reverted");
      setTxDone(t("tx.success"));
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

  function describeEvent(log: EventLog): ActivityItem {
    const args = log.args ?? {};
    const n = (key: string) => (typeof args[key] === "bigint" ? (args[key] as bigint) : 0n);
    const hash = log.transactionHash ?? "";
    const block = log.blockNumber ?? 0n;
    const key = `${hash}-${log.logIndex ?? 0}-${log.eventName ?? ""}`;
    if (log.eventName === "Dripped") {
      return { key, block, hash, kind: t("activity.dripped"), detail: t("activity.dripDetail", undefined, { released: fmt(n("released")), distributed: fmt(n("distributed")), kept: fmt(n("kept")), symbol }) };
    }
    if (log.eventName === "Cycled") {
      return { key, block, hash, kind: t("activity.cycled"), detail: t("activity.cycleDetail", undefined, { more: fmt(n("toMore")), budget: fmt(n("toBudget")) }) };
    }
    return { key, block, hash, kind: t("activity.boughtBack"), detail: t("activity.buybackDetail", undefined, { bnb: fmt(n("bnbIn")), coin: fmt(n("coinOut")), symbol }) };
  }

  async function loadActivity() {
    if (activityBusy || !validVault) return;
    setActivityBusy(true);
    setActivityError(null);
    try {
      const latest = await sdk.getBlockNumber();
      const fromBlock = latest > ACTIVITY_BLOCKS ? latest - ACTIVITY_BLOCKS : 0n;
      const items: ActivityItem[] = [];
      for (const eventName of ["Dripped", "Cycled", "BoughtBack"]) {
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

  const working = busy !== null;
  const dripReason = blockReason("drip");
  const cycleReason = blockReason("cycle");
  const endText = !reward ? "—" : !started ? t("reward.notStarted") : (when(reward.end) ?? "—");

  return (
    <div className="w-full min-w-0 space-y-3 text-white">
      <section className="rounded-[14px] border border-white/10 bg-black/30 p-3 sm:p-4">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <div className="min-w-0">
            <h2 className="break-words text-base font-semibold leading-6">{t("title", undefined, { symbol })}</h2>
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

      <Section label={t("section.about")}>
        <p className="text-sm leading-6 text-[#D4D4D4]">{t("about.body", undefined, { symbol })}</p>
      </Section>

      {readError ? (
        <Alert tone="danger">
          <span className="mr-2">{readError}</span>
          <Button size="sm" variant="outline" type="button" onClick={() => { setLoading(true); void loadData(); }}>{t("action.retry")}</Button>
        </Alert>
      ) : null}

      <Section label={t("section.rewards")}>
        {loading && !reward ? <p className="text-sm text-[#9AA0A6]">{t("state.loading")}</p> : null}
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
          <Stat label={t("reward.reserve")} value={reward ? `${fmt(reward.reserve, 2)} ${symbol}` : "—"} />
          <Stat label={t("reward.perDay")} value={perDay === null ? "—" : `${fmt(perDay, 2)} ${symbol}`} />
          <Stat label={t("reward.releasable")} value={reward ? `${fmt(reward.releasable, 2)} ${symbol}` : "—"} tone={reward && reward.releasable > 0n ? "good" : undefined} hint={t("reward.perDayHint")} />
          <Stat label={t("reward.end")} value={endText} tone={ended ? "warn" : undefined} hint={ended ? t("reward.ended") : undefined} />
          <Stat label={t("reward.lastDrip")} value={reward ? (when(reward.lastDrip) ?? t("reward.never")) : "—"} />
        </div>
        <h4 className="mt-3 text-xs font-semibold text-[#9AA0A6]">{t("reward.markets")}</h4>
        {reward && reward.markets.length === 0 ? <p className="mt-1 text-sm text-[#FFD166]">{t("reward.noMarkets")}</p> : null}
        {reward && reward.markets.length > 0 ? (
          <div className="mt-1 divide-y divide-white/5">
            {reward.markets.map((pool, index) => (
              <div key={`${pool}-${index}`} className="flex min-w-0 items-center justify-between gap-2 py-1.5 text-sm">
                <span className="flex min-w-0 items-center gap-1 font-mono text-xs text-white">{shortHex(pool)} <CopyButton value={pool} /></span>
                <span className="font-semibold">{t("reward.share", undefined, { pct: formatPercentBps(reward.weightsBps[index] ?? 0) })}</span>
              </div>
            ))}
          </div>
        ) : null}
        <p className="mt-2 text-xs leading-5 text-[#9AA0A6]">{t("reward.hint")}</p>
      </Section>

      <Section label={t("section.tax")}>
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
          <Stat label={t("tax.received")} value={tax ? `${fmt(tax.bnbReceived)} BNB` : "—"} />
          <Stat label={t("tax.toMore")} value={tax ? `${fmt(tax.sentToMore)} BNB` : "—"} />
          <Stat label={t("tax.budget")} value={tax ? `${fmt(tax.buybackBudget)} BNB` : "—"} />
          <Stat label={t("tax.spent")} value={tax ? `${fmt(tax.bnbSpentOnBuybacks)} BNB` : "—"} />
          <Stat label={t("tax.bought")} value={tax ? `${fmt(tax.coinBought, 2)} ${symbol}` : "—"} tone={tax && tax.coinBought > 0n ? "good" : undefined} />
          <Stat label={t("tax.waiting")} value={waitingBnb === null ? "—" : `${fmt(waitingBnb)} BNB`} />
        </div>
        {tax && tax.parked > 0n ? <Alert tone="warning" className="mt-2">{`${t("tax.parked")}: ${fmt(tax.parked)} BNB`}</Alert> : null}
        <div className="mt-2 divide-y divide-white/5">
          <Line label={t("tax.market")} value={tax && marketBnb !== null ? `${fmt(marketBnb)} BNB` : "—"} />
          <Line label={t("tax.marketBudget")} value={tax && marketBudget !== null ? `${fmt(marketBudget)} BNB` : "—"} />
          <Line label={t("tax.retired")} value={tax && retired !== null ? `${fmt(retired)} ${symbol}` : "—"} />
          <Line label={t("tax.lastBuyback")} value={tax ? (when(tax.lastBuyback) ?? t("reward.never")) : "—"} />
        </div>
        <p className="mt-2 text-xs leading-5 text-[#9AA0A6]">
          {tax ? `${t("tax.split", undefined, { more: formatPercentBps(tax.moreBps), rest: formatPercentBps(10_000 - tax.moreBps) })} · ${t("tax.limit", undefined, { v: fmt(tax.maxBuybackWei) })}` : "—"}
        </p>
      </Section>

      <Section label={t("section.who")}>
        <ul className="list-disc space-y-1 pl-5 text-sm leading-6 text-[#D4D4D4]">
          <li>{t("who.anyone")}</li>
          <li>{t("who.buyback")}</li>
          <li>{t("who.markets")}</li>
          <li>{t("who.upgrade")}</li>
        </ul>
      </Section>

      <Section label={t("section.actions")}>
        {!connected ? (
          <Alert tone="info" className="mb-2">
            <span className="mr-2">{t("wallet.connectFirst")}</span>
            <Button size="sm" type="button" onClick={() => wallet.connect()}>{t("wallet.connect")}</Button>
          </Alert>
        ) : null}
        {connected && wallet.isWrongNetwork ? (
          <Alert tone="warning" className="mb-2">
            <span className="mr-2">{t("wallet.wrongNetwork")}</span>
            <Button size="sm" type="button" disabled={!wallet.canSwitchChain || wallet.isSwitchingChain} onClick={() => void wallet.switchChain()}>{t("wallet.switch")}</Button>
          </Alert>
        ) : null}
        {!actionOpen ? <Alert tone="warning" className="mb-2">{t("gate.phase")}</Alert> : null}
        <div className="grid gap-3 sm:grid-cols-2">
          <div className="min-w-0 space-y-2">
            <p className="text-xs leading-5 text-[#9AA0A6]">{t("mech.drip")}</p>
            <Button type="button" className="w-full" variant="outline" loading={busy === "drip" && !review} disabled={working || Boolean(dripReason) || Boolean(review)} onClick={() => void prepare("drip")}>{t("action.drip")}</Button>
            {dripReason === t("gate.noRelease") ? <p className="text-xs leading-5 text-[#FFD166]">{dripReason}</p> : null}
          </div>
          <div className="min-w-0 space-y-2">
            <p className="text-xs leading-5 text-[#9AA0A6]">{t("mech.cycle")}</p>
            <Button type="button" className="w-full" variant="outline" loading={busy === "cycle" && !review} disabled={working || Boolean(cycleReason) || Boolean(review)} onClick={() => void prepare("cycle")}>{t("action.cycle")}</Button>
          </div>
        </div>

        {review ? (
          <div className="mt-3 space-y-1 rounded-[10px] border border-[#D0FF00]/40 bg-[#101400] p-3" aria-label={t("review.title")}>
            <p className="text-sm font-semibold">{t(review.action === "drip" ? "action.drip" : "action.cycle")}</p>
            <div className="divide-y divide-white/5">
              {review.rows.map(([label, value]) => <Line key={label} label={label} value={value} />)}
            </div>
            <p className="text-xs leading-5 text-[#9AA0A6]">{review.note}</p>
            <div className="flex flex-wrap gap-2 pt-2">
              <TxButton type="button" className="flex-1" state={busy === review.action ? txState : "idle"} idleLabel={t("action.confirm")} disabled={working || wallet.isWrongNetwork || !connected} onClick={() => void confirm()}>
                {busy === review.action ? t(TX_STATE_KEYS[txState]) : t("action.confirm")}
              </TxButton>
              <Button type="button" variant="ghost" disabled={working} onClick={() => setReview(null)}>{t("action.cancel")}</Button>
            </div>
          </div>
        ) : null}
        {txError ? <Alert tone="danger" className="mt-2">{txError}</Alert> : null}
        {txDone ? <Alert tone="success" className="mt-2">{txDone}</Alert> : null}
      </Section>

      <Section label={t("section.app")}>
        <p className="text-sm leading-6 text-[#D4D4D4]">{t("app.body")}</p>
        <a className="mt-2 inline-flex h-9 items-center rounded-[10px] border border-[#D0FF00]/50 px-3 text-sm font-semibold text-[#D0FF00]" href={MINI_APP_PATH}>{t("app.open")}</a>
      </Section>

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

      <Section label={t("section.addresses")}>
        <div className="divide-y divide-white/5">
          {([[t("addr.vault"), context.vaultAddress], [symbol, context.tokenAddress]] as Array<[string, string | undefined]>).map(([label, value]) => (
            <div key={label} className="flex min-w-0 items-center justify-between gap-2 py-1.5 text-sm">
              <span className="min-w-0 truncate text-[#9AA0A6]">{label}</span>
              <span className="flex items-center gap-1 font-mono text-xs text-white">
                {isAddress(value) ? shortHex(value) : "—"}
                {isAddress(value) ? <CopyButton value={value} /> : null}
              </span>
            </div>
          ))}
        </div>
      </Section>
    </div>
  );
}
