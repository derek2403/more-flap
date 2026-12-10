import { useRef, useState, type CSSProperties, type ReactNode } from "react";

// MORE Launcher UI (launcher-config-preview/v1). Reads, actions and status codes follow
// docs/SPEC-FLAP.md §4 and docs/UI-PLAN.md §3. Escrow needs an amount and a bStock approval, which a
// Launcher page cannot do, so the two escrow buttons hand off to the MORE Mini App.

type Messages = Record<string, string>;
type Identity = Readonly<{ chainId: number; factoryAddress: string }>;
type Wallet = Readonly<{
  account: string | null;
  chainId: number | null;
  pendingHash?: string | null;
  connect(): void;
  switchChain(): Promise<void>;
}>;
type Action = "open" | "abort" | "withdraw";
type Submission = { status: "success" | "pending" | "reverted" | "unverified"; hash: string };
type DetailHost = Readonly<{
  available?: boolean;
  wallet?: Wallet;
  submit?(input: { kind: "action"; action: Action; valueWei?: string }): Promise<Submission>;
  checkReceipt?(hash: string): Promise<Submission>;
  refresh?(): void;
  redirect?(path: string): boolean;
}>;
type Snapshot = Readonly<{
  stock?: string | null;
  tier?: string | null;
  deadline?: string | null;
  status?: string | null;
  levTotal?: string | null;
  usdTotal?: string | null;
  levMatched?: string | null;
  priceFresh?: boolean | null;
  canOpen?: boolean | null;
  blocker?: string | null;
  token?: string | null;
  myLev?: string | null;
  myUsd?: string | null;
  myWithdrawable?: string | null;
  myTokens?: string | null;
  myStake?: string | null;
}>;
type DetailProps = {
  context: Readonly<{
    identity: Identity;
    locale: string;
    launcherAddress: string | null;
    snapshot: Snapshot | null;
  }>;
  messages: Messages;
  host?: DetailHost;
};
type ConfigProps = {
  context: Readonly<{ identity: Identity; locale: string; previewOnly?: boolean }>;
  messages: Messages;
  host?: Readonly<{ redirect?(path: string): boolean }>;
};

const APP_ROOT = "/apps/more";
const BPS = 10_000n;
const WAD = 10n ** 18n;
const OPEN_WINDOW = 4n * 86_400n; // SPEC-FLAP §2.2
// openBlocker() codes that allow abort(): whitelist, quote or route, factory disabled, capacity (no price move
// can fix them). Price-dependent codes 10-14 wait for prices, a creator cancel or the end of the open window.
const ABORTABLE = [15n, 16n, 17n, 18n];
const PRICE_UNCONFIRMED = 5n; // open() records the price and opens on a later call (review fix)
const BLOCKER_CODES = ["1", "2", "3", "4", "5", "10", "11", "12", "13", "14", "15", "16", "17", "18"];
const STATUS_KEYS = ["status.escrow", "status.locked", "status.ready", "status.opened", "status.failed"];
const ESCROW = 0, LOCKED = 1, READY = 2, OPENED = 3, FAILED = 4;
const addressPattern = /^0x(?!0{40}$)[0-9a-f]{40}$/;
const hashPattern = /^0x[0-9a-f]{64}$/i;
const unsigned = /^(0|[1-9][0-9]{0,77})$/;

const ink = "#e9edf2";
const muted = "#9aa5b4";
const line = "#2b333d";
const panel = "#161b22";
const ground = "#0f1317";
const levColor = "#f0b90b";
const usdColor = "#38c79c";
const warn = "#ffb86b";
const bad = "#ff7a7a";
const mono = '"IBM Plex Mono", "SFMono-Regular", Menlo, monospace';

const shell: CSSProperties = {
  color: ink, background: ground, border: `1px solid ${line}`, borderRadius: 16, overflow: "hidden",
  fontFamily: 'system-ui, "PingFang SC", "Noto Sans SC", "Apple SD Gothic Neo", sans-serif',
  lineHeight: 1.5, colorScheme: "dark", overflowWrap: "anywhere", boxSizing: "border-box", width: "100%",
};
const section: CSSProperties = { padding: "clamp(14px, 4vw, 24px)", display: "grid", gap: 16 };
const grid: CSSProperties = {
  display: "grid", gap: 12, gridTemplateColumns: "repeat(auto-fit, minmax(min(100%, 220px), 1fr))",
};
const small: CSSProperties = { margin: 0, color: muted, fontSize: 13 };
const value: CSSProperties = { margin: 0, fontFamily: mono, fontVariantNumeric: "tabular-nums", fontSize: 15 };
const row: CSSProperties = { display: "flex", gap: 8, flexWrap: "wrap", alignItems: "center" };

function buttonStyle(kind: "primary" | "secondary" | "danger", disabled = false): CSSProperties {
  const fill = kind === "primary" ? levColor : kind === "danger" ? "#3a1d1d" : "transparent";
  return {
    minHeight: 44, borderRadius: 10, padding: "8px 16px", font: "inherit", fontSize: 14, fontWeight: 700,
    border: kind === "secondary" ? `1px solid ${line}` : kind === "danger" ? `1px solid ${bad}` : 0,
    background: fill, color: kind === "primary" ? "#16120a" : kind === "danger" ? bad : ink,
    opacity: disabled ? 0.5 : 1, cursor: disabled ? "default" : "pointer",
    display: "inline-flex", alignItems: "center", gap: 6, maxWidth: "100%",
  };
}

/** Looks up a message and fills `{name}` placeholders. */
function tr(m: Messages, key: string, params?: Record<string, string>) {
  const text = Object.hasOwn(m, key) ? m[key] : key;
  if (!params) return text;
  return text.replace(/\{([A-Za-z]+)\}/g, (whole: string, name: string) =>
    Object.hasOwn(params, name) ? params[name] : whole);
}

/** Parses a host `uint256` decimal string; null when absent or malformed. */
function units(raw: string | null | undefined): bigint | null {
  return typeof raw === "string" && unsigned.test(raw) ? BigInt(raw) : null;
}

function group(digits: string) {
  return digits.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
}

/** Formats an 18-decimal amount with at most `places` decimals (truncated, never rounded up). */
function amount(raw: bigint, places = 4) {
  const whole = group((raw / WAD).toString());
  const fraction = (raw % WAD).toString().padStart(18, "0").slice(0, places).replace(/0+$/, "");
  if (whole === "0" && !fraction && raw > 0n) return `< 0.${"0".repeat(places - 1)}1`;
  return fraction ? `${whole}.${fraction}` : whole;
}

/** Basis points as a plain decimal: 15000 -> "1.5", 10000 -> "1". */
function bpsText(bps: bigint) {
  const fraction = (bps % BPS).toString().padStart(4, "0").replace(/0+$/, "");
  return fraction ? `${bps / BPS}.${fraction}` : `${bps / BPS}`;
}

function percent(part: bigint, whole: bigint) {
  if (whole <= 0n) return 0;
  const scaled = part >= whole ? BPS : (part * BPS) / whole;
  return Number(scaled) / 100;
}

/** Formats a unix time with Intl (timers are not allowed on Launcher pages; the page refreshes on demand). */
function when(seconds: bigint | null, locale: string, fallback: string) {
  if (seconds === null || seconds <= 0n || seconds > 253_402_300_799n) return fallback;
  const options: Intl.DateTimeFormatOptions = {
    year: "numeric", month: "short", day: "numeric", hour: "2-digit", minute: "2-digit",
    hourCycle: "h23", timeZoneName: "short",
  };
  try {
    return Intl.DateTimeFormat(locale, options).format(Number(seconds) * 1000);
  } catch {
    return Intl.DateTimeFormat("en", options).format(Number(seconds) * 1000);
  }
}

function cleanAddress(raw: string | null | undefined) {
  const lower = typeof raw === "string" ? raw.toLowerCase() : "";
  return addressPattern.test(lower) ? lower : null;
}

function shortAddress(address: string) {
  return `${address.slice(0, 6)}…${address.slice(-4)}`;
}

function errorText(cause: unknown, m: Messages) {
  const codes: Record<string, string> = {
    walletUnavailable: "wallet.unavailable", connectWallet: "wallet.connect", wrongChain: "wallet.switch",
    walletRejected: "tx.rejected", walletBusy: "tx.busy", simulationFailed: "tx.simulation",
    invalidTransaction: "tx.error", receiptUnavailable: "tx.receiptError",
  };
  const code = cause instanceof Error ? cause.message : "";
  return tr(m, Object.hasOwn(codes, code) ? codes[code] : "tx.error");
}

function blockerText(code: bigint, m: Messages) {
  const key = code.toString();
  return BLOCKER_CODES.includes(key) ? tr(m, "blocker." + key) : tr(m, "blocker.other", { code: key });
}

function Icon({ path }: { path: string }) {
  return (
    <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"
      strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" focusable="false">
      <path d={path} />
    </svg>
  );
}

const ARROW = "M5 12h14M13 6l6 6-6 6";
const REFRESH = "M20 11a8 8 0 1 0-2.3 5.7M20 4v7h-7";
const SHIELD = "M12 3l8 3v6c0 4.5-3.4 8.3-8 9-4.6-.7-8-4.5-8-9V6l8-3z";

function Chip({ children, color }: { children: ReactNode; color: string }) {
  return (
    <span style={{
      display: "inline-block", padding: "2px 10px", borderRadius: 999, fontSize: 12, fontWeight: 700,
      border: `1px solid ${color}`, color, whiteSpace: "nowrap",
    }}>{children}</span>
  );
}

function Datum({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div style={{ minWidth: 0 }}>
      <dt style={small}>{label}</dt>
      <dd style={{ ...value, marginTop: 2 }}>{children}</dd>
    </div>
  );
}

function Bar({ filled, color, label }: { filled: number; color: string; label: string }) {
  return (
    <div role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={filled}
      style={{ height: 8, borderRadius: 8, background: "#252c35", overflow: "hidden" }}>
      <div style={{ width: `${filled}%`, height: "100%", background: color }} />
    </div>
  );
}

type SideProps = {
  title: string;
  gets: string;
  color: string;
  total: bigint | null;
  matched: bigint | null;
  matchedLabel: string;
  mine: bigint | null;
  m: Messages;
};

function SideBox({ title, gets, color, total, matched, matchedLabel, mine, m }: SideProps) {
  const unit = tr(m, "unit.stock");
  const shown = (v: bigint | null) => (v === null ? tr(m, "unknown") : `${amount(v)} ${unit}`);
  const filled = total !== null && matched !== null ? percent(matched, total) : 0;
  return (
    <div style={{ border: `1px solid ${line}`, borderTop: `3px solid ${color}`, borderRadius: 12, padding: 14,
      background: panel, display: "grid", gap: 10, minWidth: 0 }}>
      <div style={{ ...row, justifyContent: "space-between" }}>
        <strong style={{ fontSize: 16 }}>{title}</strong>
        <span style={small}>{gets}</span>
      </div>
      <dl style={{ margin: 0, display: "grid", gap: 8 }}>
        <Datum label={tr(m, "total")}>{shown(total)}</Datum>
        <Datum label={matchedLabel}>{shown(matched)}</Datum>
      </dl>
      <Bar filled={filled} color={color} label={matchedLabel} />
      {mine !== null && (
        <p style={{ ...small, display: "flex", gap: 8, flexWrap: "wrap" }}>
          <span>{tr(m, "myEscrow")}</span>
          <span style={{ ...value, fontSize: 13, color: ink }}>{shown(mine)}</span>
        </p>
      )}
    </div>
  );
}

function Notice({ children, color }: { children: ReactNode; color: string }) {
  return (
    <p role="status" style={{ margin: 0, padding: "8px 12px", borderRadius: 10, border: `1px solid ${color}`,
      color, fontSize: 13, background: "#141a20" }}>{children}</p>
  );
}

function receiptKey(status: Submission["status"]) {
  return status === "success" ? "tx.success" : status === "reverted" ? "tx.reverted"
    : status === "pending" ? "tx.pending" : "tx.unverified";
}

function isHash(raw: unknown): raw is string {
  return typeof raw === "string" && hashPattern.test(raw);
}

function statusColor(status: number | null) {
  return status === READY ? levColor : status === OPENED ? usdColor : status === FAILED ? muted : "#6cb6ff";
}

export function Launcher({ context, messages, host }: DetailProps) {
  const m = messages;
  const [review, setReview] = useState<{ action: Action; account: string } | null>(null);
  const [result, setResult] = useState<{ account: string; action: Action | null; receipt: Submission } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [redirectFailed, setRedirectFailed] = useState(false);
  const lock = useRef(false);

  const { identity, locale, snapshot } = context;
  const launcher = cleanAddress(context.launcherAddress);
  const statusRaw = units(snapshot?.status);
  const status = statusRaw !== null && statusRaw <= 4n ? Number(statusRaw) : null;
  const tier = units(snapshot?.tier);
  const deadline = units(snapshot?.deadline);
  const levTotal = units(snapshot?.levTotal);
  const usdTotal = units(snapshot?.usdTotal);
  const levMatched = units(snapshot?.levMatched);
  const blocker = units(snapshot?.blocker);
  const myLev = units(snapshot?.myLev);
  const myUsd = units(snapshot?.myUsd);
  const myWithdrawable = units(snapshot?.myWithdrawable);
  const myTokens = units(snapshot?.myTokens);
  const stock = cleanAddress(snapshot?.stock);
  const token = cleanAddress(snapshot?.token);
  const myStake = units(snapshot?.myStake);
  // Staked sUSD still to claim (stakeClaimableOf); 0 once settled. Without the read, fall back to having a dollar deposit.
  const stakeToClaim = myStake !== null ? myStake > 0n : (myUsd ?? 0n) > 0n;

  // The dollar side matches (L* + backingUsed) x (T - 1); backingUsed is not a Launcher read, so the page
  // shows L* x (T - 1) as a lower bound (the Mini App shows the exact preview()).
  const gap = tier !== null && tier > BPS ? tier - BPS : null;
  const usdFloor = levMatched !== null && gap !== null ? (levMatched * gap) / BPS : null;
  const usdMatched = usdFloor !== null && usdTotal !== null && usdFloor > usdTotal ? usdTotal : usdFloor;

  const wallet = host?.wallet;
  const account = cleanAddress(wallet?.account);
  const wrongChain = !!wallet && wallet.chainId !== identity.chainId;
  const canTransact = !!launcher && !!wallet && !!host?.submit && host?.available !== false;
  const current = result !== null && result.account === account ? result : null;
  const pendingHash = wallet?.pendingHash;
  const receipt: Submission | null = isHash(pendingHash) && current?.receipt.hash !== pendingHash
    ? { status: "pending", hash: pendingHash } : current?.receipt ?? null;
  const waiting = receipt?.status === "pending" || receipt?.status === "unverified";

  const hasEscrow = (myLev ?? 0n) > 0n || (myUsd ?? 0n) > 0n;
  const hasClaim = (myWithdrawable ?? 0n) > 0n || (myTokens ?? 0n) > 0n;
  const allowed: Record<Action, boolean> = {
    open: status === READY && (snapshot?.canOpen === true || blocker === PRICE_UNCONFIRMED),
    abort: status === READY && blocker !== null && ABORTABLE.includes(blocker),
    withdraw: account !== null && ((status === ESCROW && (hasEscrow || hasClaim))
      || ((status === OPENED || status === FAILED) && hasClaim)),
  };
  const labels: Record<Action, string> = { open: tr(m, "open"), abort: tr(m, "abort"), withdraw: tr(m, "withdraw") };
  const hints: Record<Action, string> = {
    open: tr(m, "hint.open"), abort: tr(m, "hint.abort"), withdraw: tr(m, "hint.withdraw"),
  };

  function actionReady(action: Action) {
    const done = receipt?.status === "success" && current?.action === action;
    return allowed[action] && !done;
  }

  function go(path: string) {
    setRedirectFailed(host?.redirect?.(path) !== true);
  }

  async function switchNetwork() {
    if (!wrongChain || lock.current) return;
    lock.current = true;
    setBusy(true);
    setError(null);
    try { await wallet?.switchChain(); }
    catch (cause) { setError(errorText(cause, m)); }
    finally { lock.current = false; setBusy(false); }
  }

  function startAction(action: Action) {
    if (!canTransact || !account || wrongChain || !actionReady(action) || waiting || lock.current) return;
    setError(null);
    setReview({ action, account });
  }

  function record(next: Submission, owner: string, action: Action | null) {
    setResult({ account: owner, action, receipt: next });
    if (next.status === "success" || next.status === "reverted") host?.refresh?.();
  }

  async function confirmAction() {
    if (!review || review.account !== account || wrongChain || !actionReady(review.action) || lock.current) return;
    const { action, account: owner } = review;
    lock.current = true;
    setBusy(true);
    setError(null);
    setResult(null);
    try {
      let next = await host?.submit?.({ kind: "action", action });
      if (next && (next.status === "pending" || next.status === "unverified") && isHash(next.hash)) {
        try { next = (await host?.checkReceipt?.(next.hash)) ?? next; }
        catch { /* keep the pending result; "check result" retries */ }
      }
      if (next) record(next, owner, action);
    } catch (cause) {
      setError(errorText(cause, m));
    } finally {
      setReview(null);
      lock.current = false;
      setBusy(false);
    }
  }

  async function checkAgain() {
    if (!account || !receipt || !isHash(receipt.hash) || lock.current) return;
    lock.current = true;
    setBusy(true);
    setError(null);
    try {
      const next = await host?.checkReceipt?.(receipt.hash);
      if (next) record(next, account, current?.action ?? null);
    } catch (cause) {
      setError(errorText(cause, m));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  const reviewStale = !!review && (review.account !== account || wrongChain || !actionReady(review.action));
  const unknown = tr(m, "unknown");
  const stockUnit = tr(m, "unit.stock");
  const raising = status === ESCROW || status === LOCKED;
  const visibleActions = (["open", "abort", "withdraw"] as const).filter(action => actionReady(action));
  const shownStock = (v: bigint | null) => (v === null ? unknown : `${amount(v)} ${stockUnit}`);
  const refreshButton = host?.refresh ? (
    <button type="button" disabled={busy} style={buttonStyle("secondary", busy)} onClick={() => host?.refresh?.()}>
      <Icon path={REFRESH} />{tr(m, "refresh")}
    </button>
  ) : null;

  return (
    <section style={shell} aria-label={tr(m, "title")}>
      <header style={{ ...section, gap: 8, background: panel, borderBottom: `1px solid ${line}` }}>
        <div style={{ ...row, justifyContent: "space-between" }}>
          <h2 style={{ margin: 0, fontSize: "clamp(20px, 4.5vw, 28px)", lineHeight: 1.2 }}>{tr(m, "title")}</h2>
          <div style={row}>
            {tier !== null && <Chip color={levColor}>{tr(m, "tier", { x: bpsText(tier) })}</Chip>}
            {status !== null && <Chip color={statusColor(status)}>{tr(m, STATUS_KEYS[status])}</Chip>}
            <Chip color={muted}>{tr(m, identity.chainId === 56 ? "net.mainnet" : "net.testnet")}</Chip>
          </div>
        </div>
        <p style={small}>{tr(m, "intro")}</p>
        <p style={{ ...small, color: warn, display: "flex", gap: 6, alignItems: "center" }}>
          <Icon path={SHIELD} /><span>{tr(m, "riskUpgrade")}</span>
        </p>
      </header>

      <div style={section}>
        {!launcher ? (
          <p role="status" style={small}>{tr(m, "noInstance")}</p>
        ) : !snapshot ? (
          <Notice color={warn}>{tr(m, "noData")}</Notice>
        ) : (
          <>
            <dl style={{ ...grid, margin: 0 }}>
              <Datum label={tr(m, "deadline")}>{when(deadline, locale, unknown)}</Datum>
              {(status === LOCKED || status === READY) && deadline !== null && (
                <Datum label={tr(m, "openBy")}>{when(deadline + OPEN_WINDOW, locale, unknown)}</Datum>
              )}
              {status !== OPENED && (
                <Datum label={tr(m, "price")}>
                  <span style={{ color: snapshot.priceFresh === true ? usdColor : warn }}>
                    {tr(m, snapshot.priceFresh === true ? "price.fresh" : "price.stale")}
                  </span>
                </Datum>
              )}
              <Datum label={tr(m, "stock")}>{stock ? shortAddress(stock) : unknown}</Datum>
            </dl>

            <div style={grid}>
              <SideBox title={tr(m, "side.lev")} gets={tr(m, "side.lev.gets")} color={levColor} total={levTotal}
                matched={levMatched} matchedLabel={tr(m, "matched")} mine={account ? myLev : null} m={m} />
              <SideBox title={tr(m, "side.usd")} gets={tr(m, "side.usd.gets")} color={usdColor} total={usdTotal}
                matched={usdMatched} matchedLabel={tr(m, "matchedMin")} mine={account ? myUsd : null} m={m} />
            </div>

            <ul style={{ margin: 0, paddingInlineStart: 18, display: "grid", gap: 2, color: muted, fontSize: 13 }}>
              <li style={{ color: ink }}>
                {gap !== null && tier !== null ? tr(m, "rule.tier", { x: bpsText(tier), g: bpsText(gap) }) : tr(m, "rule")}
              </li>
              <li>{tr(m, "rule.backing")}</li>
              <li>{tr(m, "rule.refund")}</li>
              <li>{tr(m, "rule.fail")}</li>
            </ul>

            {status === READY && blocker !== null && blocker > 0n && (
              <Notice color={ABORTABLE.includes(blocker) ? bad : warn}>
                {blockerText(blocker, m)}
                {ABORTABLE.includes(blocker) ? "" : ` · ${tr(m, blocker >= 10n ? "blocker.waitPrice" : "blocker.wait")}`}
              </Notice>
            )}
            {status === LOCKED && <Notice color={warn}>{tr(m, "hint.locked")}</Notice>}
            {status === OPENED && <p style={small}>{tr(m, "hint.opened")}</p>}

            {account && (
              <dl style={{ ...grid, margin: 0, padding: 14, border: `1px solid ${line}`, borderRadius: 12 }}>
                <Datum label={tr(m, "wallet.account")}>{shortAddress(account)}</Datum>
                <Datum label={tr(m, "withdrawable")}>{shownStock(myWithdrawable)}</Datum>
                <Datum label={tr(m, "claimable")}>
                  {myTokens === null ? unknown : `${amount(myTokens)} ${tr(m, "unit.token")}`}
                </Datum>
              </dl>
            )}

            {raising && (
              <div style={{ display: "grid", gap: 8 }}>
                {host?.redirect ? (
                  <div style={row}>
                    <button type="button" style={buttonStyle("primary")}
                      onClick={() => go(`${APP_ROOT}/launch/${launcher}?side=lev`)}>
                      {tr(m, "goLev")}<Icon path={ARROW} />
                    </button>
                    <button type="button" style={{ ...buttonStyle("secondary"), borderColor: usdColor }}
                      onClick={() => go(`${APP_ROOT}/launch/${launcher}?side=usd`)}>
                      {tr(m, "goUsd")}<Icon path={ARROW} />
                    </button>
                  </div>
                ) : <Notice color={warn}>{tr(m, "redirectFailed")}</Notice>}
                <p style={small}>{tr(m, "hint.escrow")}</p>
              </div>
            )}

            {status === OPENED && token && host?.redirect && (
              <div style={row}>
                <button type="button" style={buttonStyle("primary")} onClick={() => go(`${APP_ROOT}/market/${token}`)}>
                  {tr(m, "trade")}<Icon path={ARROW} />
                </button>
                {stakeToClaim && (
                  <button type="button" style={{ ...buttonStyle("secondary"), borderColor: usdColor }}
                    onClick={() => go(`${APP_ROOT}/launch/${launcher}`)}>
                    {tr(m, "claimStake")}<Icon path={ARROW} />
                  </button>
                )}
              </div>
            )}
            {status === OPENED && stakeToClaim && <p style={small}>{tr(m, "hint.claimStake")}</p>}
            {redirectFailed && <Notice color={warn}>{tr(m, "redirectFailed")}</Notice>}

            {canTransact && !review && !waiting && (
              <div style={row}>
                {!account ? (
                  <button type="button" style={buttonStyle("primary")} onClick={() => wallet?.connect()}>
                    {tr(m, "wallet.connect")}
                  </button>
                ) : wrongChain ? (
                  <button type="button" disabled={busy} style={buttonStyle("primary", busy)} onClick={() => void switchNetwork()}>
                    {tr(m, "wallet.switch")}
                  </button>
                ) : visibleActions.map(action => (
                  <button key={action} type="button" disabled={busy}
                    style={buttonStyle(action === "abort" ? "danger" : action === "open" ? "primary" : "secondary", busy)}
                    onClick={() => startAction(action)}>
                    {busy ? tr(m, "working") : labels[action]}
                  </button>
                ))}
              </div>
            )}

            {review && (
              <div role="dialog" aria-label={labels[review.action]}
                style={{ border: `1px solid ${line}`, borderRadius: 12, padding: 14, background: panel, display: "grid", gap: 10 }}>
                <strong style={{ fontSize: 16 }}>{labels[review.action]}</strong>
                <p style={small}>{hints[review.action]}</p>
                <dl style={{ ...grid, margin: 0 }}>
                  <Datum label={tr(m, "review.contract")}>{shortAddress(launcher)}</Datum>
                  {review.action === "withdraw" && (
                    <Datum label={tr(m, "review.receive")}>
                      {shownStock(myWithdrawable)}
                      {myTokens !== null && myTokens > 0n ? ` · ${amount(myTokens)} ${tr(m, "unit.token")}` : ""}
                    </Datum>
                  )}
                </dl>
                <p style={small}>{tr(m, "review.noApproval")}</p>
                <div style={row}>
                  <button type="button" disabled={busy || reviewStale} style={buttonStyle("primary", busy || reviewStale)}
                    onClick={() => void confirmAction()}>
                    {busy ? tr(m, "working") : tr(m, "confirm")}
                  </button>
                  <button type="button" disabled={busy} style={buttonStyle("secondary", busy)} onClick={() => setReview(null)}>
                    {tr(m, "back")}
                  </button>
                </div>
              </div>
            )}

            {error && <p role="alert" style={{ margin: 0, color: bad, fontSize: 13 }}>{error}</p>}
            {receipt && (
              <div role="status" style={{ display: "grid", gap: 6 }}>
                <span style={{ color: receipt.status === "success" ? usdColor : receipt.status === "reverted" ? bad : warn }}>
                  {tr(m, receiptKey(receipt.status))}
                </span>
                {isHash(receipt.hash) && <span style={{ ...value, fontSize: 12, color: muted, userSelect: "all" }}>{receipt.hash}</span>}
                {waiting && host?.checkReceipt && (
                  <div style={row}>
                    <button type="button" disabled={busy} style={buttonStyle("secondary", busy)} onClick={() => void checkAgain()}>
                      {tr(m, "tx.check")}
                    </button>
                  </div>
                )}
              </div>
            )}

            <details style={{ borderTop: `1px solid ${line}`, paddingTop: 12 }}>
              <summary style={{ cursor: "pointer", fontWeight: 700, fontSize: 14 }}>{tr(m, "contracts")}</summary>
              <dl style={{ margin: "12px 0 0", display: "grid", gap: 10 }}>
                <Datum label={tr(m, "launcher")}><span style={{ userSelect: "all", fontSize: 13 }}>{launcher}</span></Datum>
                <Datum label={tr(m, "factory")}><span style={{ userSelect: "all", fontSize: 13 }}>{identity.factoryAddress}</span></Datum>
                {stock && <Datum label={tr(m, "stock")}><span style={{ userSelect: "all", fontSize: 13 }}>{stock}</span></Datum>}
                {token && <Datum label={tr(m, "token")}><span style={{ userSelect: "all", fontSize: 13 }}>{token}</span></Datum>}
              </dl>
            </details>
          </>
        )}
        {launcher && refreshButton && <div style={row}>{refreshButton}</div>}
      </div>
    </section>
  );
}

export function LauncherConfig({ context, messages, host }: ConfigProps) {
  const [failed, setFailed] = useState(false);
  const canRedirect = typeof host?.redirect === "function";
  const network = context.identity.chainId === 56 ? "net.mainnet" : "net.testnet";

  function continueInApp() {
    setFailed(host?.redirect?.(`${APP_ROOT}/create`) !== true);
  }

  return (
    <section style={shell} aria-label={tr(messages, "config.title")}>
      <div style={{ ...section, background: panel }}>
        <div style={{ ...row, justifyContent: "space-between" }}>
          <h2 style={{ margin: 0, fontSize: "clamp(20px, 4.5vw, 28px)", lineHeight: 1.2 }}>{tr(messages, "config.title")}</h2>
          <Chip color={muted}>{tr(messages, network)}</Chip>
        </div>
        <p style={{ margin: 0, fontSize: 15 }}>{tr(messages, "config.body")}</p>
        <ul style={{ margin: 0, paddingInlineStart: 18, color: muted, fontSize: 13 }}>
          <li>{tr(messages, "rule")}</li>
          <li>{tr(messages, "rule.fail")}</li>
        </ul>
        {canRedirect && (
          <div style={row}>
            <button type="button" style={buttonStyle("primary")} onClick={continueInApp}>
              {tr(messages, "config.go")}<Icon path={ARROW} />
            </button>
          </div>
        )}
        {(!canRedirect || failed) && <Notice color={warn}>{tr(messages, "redirectFailed")}</Notice>}
      </div>
    </section>
  );
}
