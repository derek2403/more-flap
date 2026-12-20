import { useRef, useState, type CSSProperties, type ReactNode } from "react";

// MORE Launcher UI (launcher-config-preview/v1) for the platform coin's presale (CoinLauncher, made by
// CoinLauncherFactory). Reads and actions are zero-argument getters and methods of CoinLauncher (SPEC-V2 4.3).
// Lots are bought in the MORE Mini App: a Launcher action cannot know the lot price (no single-value getter
// exists for it), so "buy" is a redirect. Creating the launch is only possible for MORE's own address.

type Messages = Record<string, string>;
type Identity = Readonly<{ chainId: number; factoryAddress: string }>;
type Wallet = Readonly<{
  account: string | null;
  chainId: number | null;
  pendingHash?: string | null;
  connect(): void;
  switchChain(): Promise<void>;
}>;
type Action = "launch" | "claim" | "refund" | "fail";
type Submission = { status: "success" | "pending" | "reverted" | "unverified"; hash: string; launcherAddress?: string };
type AbiParameter = { name: string; type: string; components?: readonly AbiParameter[] };
type DetailHost = Readonly<{
  available?: boolean;
  wallet?: Wallet;
  submit?(input: { kind: "action"; action: Action; valueWei?: string }): Promise<Submission>;
  checkReceipt?(hash: string): Promise<Submission>;
  refresh?(): void;
  redirect?(path: string): boolean;
}>;
type ConfigHost = Readonly<{
  wallet?: Wallet;
  quote?(): Promise<string | null>;
  findSalt?(): Promise<string>;
  encode?(parameters: readonly AbiParameter[], values: readonly unknown[]): string;
  submit?(input: { kind: "create"; configuration: string; valueWei: string }): Promise<Submission>;
  checkReceipt?(hash: string): Promise<Submission>;
  redirect?(path: string): boolean;
  openLauncher?(address: string): void;
}>;
type Snapshot = Readonly<{
  state?: string | null;
  lotsSold?: string | null;
  tokensPerLot?: string | null;
  presaleTokens?: string | null;
  deadline?: string | null;
  coin?: string | null;
  expectedCoin?: string | null;
  floorOk?: boolean | null;
  myLots?: string | null;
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
  host?: ConfigHost;
};

const APP_ROOT = "/apps/more";
const BPS = 10_000n;
const WAD = 10n ** 18n;
const DAY = 86_400n;
// LAUNCH_GRACE in CoinTypes.sol: after the deadline a sold-out sale can still be launched for this long.
const LAUNCH_GRACE = 3n * DAY;
const SALE = 0, LAUNCHED = 1, FAILED = 2, CANCELLED = 3;
const addressPattern = /^0x(?!0{40}$)[0-9a-f]{40}$/;
const hashPattern = /^0x[0-9a-f]{64}$/i;
const unsigned = /^(0|[1-9][0-9]{0,77})$/;

const ink = "#e9edf2";
const muted = "#9aa5b4";
const line = "#2b333d";
const panel = "#161b22";
const ground = "#0f1317";
const gold = "#f0b90b";
const green = "#38c79c";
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
const box: CSSProperties = { border: `1px solid ${line}`, borderRadius: 12, padding: 14, background: panel, display: "grid", gap: 10 };

function buttonStyle(kind: "primary" | "secondary", disabled = false): CSSProperties {
  return {
    minHeight: 44, borderRadius: 10, padding: "8px 16px", font: "inherit", fontSize: 14, fontWeight: 700,
    border: kind === "secondary" ? `1px solid ${line}` : 0,
    background: kind === "primary" ? gold : "transparent", color: kind === "primary" ? "#16120a" : ink,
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

function stateColor(shown: string) {
  return shown === "open" ? gold : shown === "launched" ? green : shown === "soldOut" ? green
    : shown === "expired" || shown === "launchLate" ? warn : muted;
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
  const stateRaw = units(snapshot?.state);
  const state = stateRaw !== null && stateRaw <= 3n ? Number(stateRaw) : null;
  const lotsSold = units(snapshot?.lotsSold);
  const perLot = units(snapshot?.tokensPerLot);
  const presale = units(snapshot?.presaleTokens);
  const deadline = units(snapshot?.deadline);
  const myLots = units(snapshot?.myLots);
  const coin = cleanAddress(snapshot?.coin);
  const expected = cleanAddress(snapshot?.expectedCoin);
  // Lots in total = coin sold in lots / coin per lot (the factory requires an exact division).
  const lotCount = presale !== null && perLot !== null && perLot > 0n ? presale / perLot : null;
  const soldOut = lotCount !== null && lotCount > 0n && lotsSold !== null && lotsSold >= lotCount;
  const now = BigInt(Math.floor(Date.now() / 1000));
  const lastLaunch = deadline !== null ? deadline + LAUNCH_GRACE : null;
  const pastDeadline = deadline !== null && now >= deadline;
  const pastLaunch = lastLaunch !== null && now >= lastLaunch;

  // open: buying; soldOut: every lot sold, anyone can launch; expired: time is up with lots unsold;
  // launchLate: sold out but the launch window is over; both late states wait for fail().
  let shown: string | null = null;
  if (state === LAUNCHED) shown = "launched";
  else if (state === FAILED) shown = "failed";
  else if (state === CANCELLED) shown = "cancelled";
  else if (state === SALE && lotCount !== null && lotsSold !== null && deadline !== null) {
    shown = soldOut ? (pastLaunch ? "launchLate" : "soldOut") : pastDeadline ? "expired" : "open";
  }

  const wallet = host?.wallet;
  const account = cleanAddress(wallet?.account);
  const wrongChain = !!wallet && wallet.chainId !== identity.chainId;
  const canTransact = !!launcher && !!wallet && !!host?.submit && host?.available !== false;
  const current = result !== null && result.account === account ? result : null;
  const pendingHash = wallet?.pendingHash;
  const receipt: Submission | null = isHash(pendingHash) && current?.receipt.hash !== pendingHash
    ? { status: "pending", hash: pendingHash } : current?.receipt ?? null;
  const waiting = receipt?.status === "pending" || receipt?.status === "unverified";

  const hasLots = (myLots ?? 0n) > 0n;
  const allowed: Record<Action, boolean> = {
    launch: account !== null && shown === "soldOut" && snapshot?.floorOk !== false,
    fail: account !== null && (shown === "expired" || shown === "launchLate"),
    claim: account !== null && shown === "launched" && hasLots,
    refund: account !== null && (shown === "failed" || shown === "cancelled") && hasLots,
  };
  const labels: Record<Action, string> = {
    launch: tr(m, "launch"), claim: tr(m, "claim"), refund: tr(m, "refund"), fail: tr(m, "fail"),
  };
  const hints: Record<Action, string> = {
    launch: tr(m, "hint.launch"), claim: tr(m, "hint.claim"), refund: tr(m, "hint.refund"), fail: tr(m, "hint.fail"),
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
  const unitCoin = tr(m, "unit.coin");
  const visibleActions = (["launch", "fail", "claim", "refund"] as const).filter(action => actionReady(action));
  const myCoins = myLots !== null && perLot !== null ? myLots * perLot : null;
  const progress = lotCount !== null && lotCount > 0n && lotsSold !== null
    ? Number((lotsSold >= lotCount ? BPS : (lotsSold * BPS) / lotCount)) / 100 : 0;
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
            {shown !== null && <Chip color={stateColor(shown)}>{tr(m, "st." + shown)}</Chip>}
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
            <div style={box}>
              <div style={{ ...row, justifyContent: "space-between" }}>
                <strong style={{ fontSize: 16 }}>{tr(m, "lots")}</strong>
                <span style={{ ...value, fontSize: 14 }}>
                  {lotsSold !== null && lotCount !== null ? tr(m, "lots.of", { sold: group(lotsSold.toString()), total: group(lotCount.toString()) }) : unknown}
                </span>
              </div>
              <Bar filled={progress} color={green} label={tr(m, "lots")} />
            </div>

            <dl style={{ ...grid, margin: 0 }}>
              <Datum label={tr(m, "perLot")}>{perLot !== null ? `${amount(perLot)} ${unitCoin}` : unknown}</Datum>
              <Datum label={tr(m, "price")}>{tr(m, "inApp")}</Datum>
              <Datum label={tr(m, "raise")}>{tr(m, "inApp")}</Datum>
              <Datum label={tr(m, "deadline")}>{when(deadline, locale, unknown)}</Datum>
              {(shown === "open" || shown === "soldOut" || shown === "expired" || shown === "launchLate") && (
                <Datum label={tr(m, "launchBy")}>{when(lastLaunch, locale, unknown)}</Datum>
              )}
              {account && (
                <>
                  <Datum label={tr(m, "myLots")}>{myLots === null ? unknown : group(myLots.toString())}</Datum>
                  {myCoins !== null && myCoins > 0n && (shown === "launched" || shown === "open" || shown === "soldOut") && (
                    <Datum label={tr(m, "myCoins")}>{`${amount(myCoins)} ${unitCoin}`}</Datum>
                  )}
                </>
              )}
            </dl>

            <ul style={{ margin: 0, paddingInlineStart: 18, display: "grid", gap: 2, color: muted, fontSize: 13 }}>
              <li style={{ color: ink }}>{tr(m, "rule.pool")}</li>
              <li>{tr(m, "rule.vesting")}</li>
              <li>{tr(m, "rule.refund")}</li>
              <li>{tr(m, "rule.fee")}</li>
              <li>{tr(m, "rule.claim")}</li>
            </ul>

            {shown === "open" && <p style={small}>{tr(m, "hint.buy")}</p>}
            {shown === "soldOut" && snapshot.floorOk === false && <Notice color={warn}>{tr(m, "floor.fail")}</Notice>}
            {shown === "soldOut" && snapshot.floorOk !== false && <Notice color={green}>{tr(m, "hint.soldOut")}</Notice>}
            {shown === "expired" && <Notice color={warn}>{tr(m, "hint.expired")}</Notice>}
            {shown === "launchLate" && <Notice color={warn}>{tr(m, "hint.launchLate")}</Notice>}
            {shown === "failed" && <Notice color={muted}>{tr(m, "hint.failed")}</Notice>}
            {shown === "cancelled" && <Notice color={muted}>{tr(m, "hint.cancelled")}</Notice>}
            {shown === "launched" && <p style={small}>{tr(m, "hint.launched")}</p>}

            {shown === "open" && (
              <div style={{ display: "grid", gap: 8 }}>
                {host?.redirect ? (
                  <div style={row}>
                    <button type="button" style={buttonStyle("primary")} onClick={() => go(`${APP_ROOT}/coin`)}>
                      {tr(m, "buy")}<Icon path={ARROW} />
                    </button>
                  </div>
                ) : <Notice color={warn}>{tr(m, "redirectFailed")}</Notice>}
              </div>
            )}
            {shown === "launched" && host?.redirect && (
              <div style={row}>
                <button type="button" style={buttonStyle("secondary")} onClick={() => go(`${APP_ROOT}/coin`)}>
                  {tr(m, "openApp")}<Icon path={ARROW} />
                </button>
              </div>
            )}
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
                    style={buttonStyle(action === "launch" || action === "claim" || action === "refund" ? "primary" : "secondary", busy)}
                    onClick={() => startAction(action)}>
                    {busy ? tr(m, "working") : labels[action]}
                  </button>
                ))}
              </div>
            )}

            {review && launcher && (
              <div role="dialog" aria-label={labels[review.action]} style={box}>
                <strong style={{ fontSize: 16 }}>{labels[review.action]}</strong>
                <p style={small}>{hints[review.action]}</p>
                <dl style={{ ...grid, margin: 0 }}>
                  <Datum label={tr(m, "review.contract")}>{shortAddress(launcher)}</Datum>
                  {review.action === "claim" && myCoins !== null && (
                    <Datum label={tr(m, "review.receive")}>{`${amount(myCoins)} ${unitCoin}`}</Datum>
                  )}
                  {review.action === "refund" && myLots !== null && (
                    <Datum label={tr(m, "review.receive")}>{tr(m, "review.refund", { n: group(myLots.toString()) })}</Datum>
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
                <span style={{ color: receipt.status === "success" ? green : receipt.status === "reverted" ? bad : warn }}>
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
                {(coin || expected) && (
                  <Datum label={tr(m, coin ? "coin" : "coin.expected")}>
                    <span style={{ userSelect: "all", fontSize: 13 }}>{coin ?? expected}</span>
                  </Datum>
                )}
              </dl>
            </details>
          </>
        )}
        {launcher && refreshButton && <div style={row}>{refreshButton}</div>}
      </div>
    </section>
  );
}

// ---------------------------------------------------------------------------------------------
// Creating the launch: CoinConfig of CoinTypes.sol, sent as abi.encode(CoinConfig) through the host.
// ---------------------------------------------------------------------------------------------

// CoinTypes.sol bounds (the factory checks them again and reverts on any miss).
const MIN_SUPPLY = 10n ** 24n, MAX_SUPPLY = 10n ** 33n;
const MIN_POOL_BPS = 500n, MAX_POOL_BPS = 4499n;
const MIN_LOTS = 10n, MAX_LOTS = 100_000n;
const MIN_SALE = 3600n, MAX_SALE = 14n * DAY;
const MIN_TAX = 100n, MAX_TAX = 500n;
const MIN_REWARD = 90n * DAY, MAX_REWARD = 3650n * DAY;

const COIN_CONFIG: readonly AbiParameter[] = [
  { name: "config", type: "tuple", components: [
    { name: "name", type: "string" },
    { name: "symbol", type: "string" },
    { name: "meta", type: "string" },
    { name: "totalSupply", type: "uint256" },
    { name: "poolBps", type: "uint16" },
    { name: "presaleBps", type: "uint16" },
    { name: "lotCount", type: "uint256" },
    { name: "lotPrice", type: "uint256" },
    { name: "maxLotsPerWallet", type: "uint256" },
    { name: "saleDuration", type: "uint256" },
    { name: "taxBps", type: "uint16" },
    { name: "rewardDuration", type: "uint256" },
    { name: "salt", type: "bytes32" },
  ] },
];

type Form = {
  name: string; symbol: string; supply: string; pool: string; lots: string; price: string;
  limit: string; days: string; tax: string; reward: string;
};
// SPEC-V2 4.1 defaults (placeholders the owner confirms before deployment).
const initialForm: Form = {
  name: "MORE", symbol: "MORE", supply: "1000000000", pool: "10", lots: "1250", price: "0.01",
  limit: "0", days: "3", tax: "3", reward: "1460",
};
type Values = {
  name: string; symbol: string; supply: bigint; poolBps: bigint; lots: bigint; price: bigint; limit: bigint;
  duration: bigint; taxBps: bigint; rewardDuration: bigint; raise: bigint; perLot: bigint;
};

function whole(text: string, max = 12): bigint | null {
  return /^[0-9]+$/.test(text) && text.length <= max ? BigInt(text) : null;
}

/** "0.01" -> wei. At most 18 decimals. */
function decimal(text: string): bigint | null {
  const hit = /^([0-9]{1,12})(?:\.([0-9]{1,18}))?$/.exec(text);
  return hit ? BigInt(hit[1]) * WAD + BigInt((hit[2] ?? "").padEnd(18, "0")) : null;
}

/** "10" -> 1000 bps, "2.5" -> 250 bps. */
function percentBps(text: string): bigint | null {
  const hit = /^([0-9]{1,2})(?:\.([0-9]{1,2}))?$/.exec(text);
  return hit ? BigInt(hit[1]) * 100n + BigInt((hit[2] ?? "").padEnd(2, "0")) : null;
}

/** The form as contract values, or the key of the first field that is wrong. */
function readForm(f: Form): { values: Values } | { bad: string } {
  const name = f.name.trim();
  if (!/^[\x20-\x7e]{1,32}$/.test(name)) return { bad: "name" };
  if (!/^[A-Z0-9]{1,16}$/.test(f.symbol)) return { bad: "symbol" };
  const supplyCoins = whole(f.supply, 16);
  const supply = supplyCoins === null ? null : supplyCoins * WAD;
  if (supply === null || supply < MIN_SUPPLY || supply > MAX_SUPPLY) return { bad: "supply" };
  const poolBps = percentBps(f.pool);
  if (poolBps === null || poolBps < MIN_POOL_BPS || poolBps > MAX_POOL_BPS) return { bad: "pool" };
  const lots = whole(f.lots);
  if (lots === null || lots < MIN_LOTS || lots > MAX_LOTS) return { bad: "lots" };
  const price = decimal(f.price);
  if (price === null || price === 0n) return { bad: "price" };
  const limit = whole(f.limit);
  if (limit === null) return { bad: "limit" };
  const days = whole(f.days, 3);
  const duration = days === null ? null : days * DAY;
  if (duration === null || duration < MIN_SALE || duration > MAX_SALE) return { bad: "days" };
  const taxBps = percentBps(f.tax);
  if (taxBps === null || taxBps < MIN_TAX || taxBps > MAX_TAX) return { bad: "tax" };
  const rewardDays = whole(f.reward, 5);
  const rewardDuration = rewardDays === null ? null : rewardDays * DAY;
  if (rewardDuration === null || rewardDuration < MIN_REWARD || rewardDuration > MAX_REWARD) return { bad: "reward" };
  // Tokens sold in lots must divide by the lot count exactly (the factory reverts otherwise).
  const presale = (supply * poolBps) / BPS;
  if (presale % lots !== 0n) return { bad: "lots" };
  return { values: { name, symbol: f.symbol, supply, poolBps, lots, price, limit, duration, taxBps, rewardDuration,
    raise: lots * price, perLot: presale / lots } };
}

type Draft = { values: Values; fee: string | null };

function Field({ label, hint, bad: wrong, children }: { label: string; hint?: string; bad?: boolean; children: ReactNode }) {
  return (
    <label style={{ display: "grid", gap: 4, minWidth: 0 }}>
      <span style={{ fontSize: 13, fontWeight: 700, color: wrong ? bad : ink }}>{label}</span>
      {children}
      {hint && <span style={small}>{hint}</span>}
    </label>
  );
}

const inputStyle: CSSProperties = {
  minHeight: 44, borderRadius: 10, border: `1px solid ${line}`, background: panel, color: ink,
  padding: "8px 12px", font: "inherit", fontSize: 14, boxSizing: "border-box", width: "100%", minWidth: 0,
};

export function LauncherConfig({ context, messages, host }: ConfigProps) {
  const m = messages;
  const [form, setForm] = useState<Form>(initialForm);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [prepared, setPrepared] = useState<{ configuration: string; account: string; valueWei: string } | null>(null);
  const [result, setResult] = useState<{ account: string; receipt: Submission } | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [redirectFailed, setRedirectFailed] = useState(false);
  const lock = useRef(false);

  const { identity } = context;
  const wallet = host?.wallet;
  const account = cleanAddress(wallet?.account);
  const wrongChain = !!wallet && wallet.chainId !== identity.chainId;
  const canTransact = !!wallet && !!host?.quote && !!host?.findSalt && !!host?.encode && !!host?.submit;
  const parsed = readForm(form);
  const wrongField = "bad" in parsed ? parsed.bad : null;
  const sameWallet = !!account && prepared?.account === account;
  const pendingHash = wallet?.pendingHash;
  const receipt: Submission | null = isHash(pendingHash) && result?.receipt.hash !== pendingHash
    ? { status: "pending", hash: pendingHash } : result?.account === account ? result.receipt : null;
  const waiting = receipt?.status === "pending" || receipt?.status === "unverified";
  const finished = receipt?.status === "success";
  const created = finished && typeof receipt?.launcherAddress === "string" ? cleanAddress(receipt.launcherAddress) : null;
  const unknown = tr(m, "unknown");
  const network = identity.chainId === 56 ? "net.mainnet" : "net.testnet";

  function update(key: keyof Form, text: string) {
    setForm(prev => ({ ...prev, [key]: text }));
    setDraft(null);
    setPrepared(null);
    setError(null);
  }

  async function showReview() {
    if (!("values" in parsed) || lock.current) return;
    lock.current = true;
    setBusy(true);
    setError(null);
    try {
      const fee = canTransact ? await host?.quote?.() : null;
      if (canTransact && (fee == null || !unsigned.test(fee))) setError(tr(m, "feeUnavailable"));
      setDraft({ values: parsed.values, fee: fee != null && unsigned.test(fee) ? fee : null });
    } catch {
      setError(tr(m, "feeUnavailable"));
      setDraft({ values: parsed.values, fee: null });
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  async function prepare() {
    if (!canTransact || !draft || finished || waiting || lock.current) return;
    if (!account) { wallet?.connect(); return; }
    lock.current = true;
    setBusy(true);
    setError(null);
    setPrepared(null);
    try {
      if (wrongChain) { await wallet?.switchChain(); return; }
      const fee = await host?.quote?.();
      if (fee == null || !unsigned.test(fee)) { setError(tr(m, "feeUnavailable")); return; }
      if (fee !== draft.fee) { setDraft({ ...draft, fee }); setError(tr(m, "feeChanged")); return; }
      const salt = await host?.findSalt?.();
      if (!isHash(salt)) { setError(tr(m, "saltError")); return; }
      const v = draft.values;
      const configuration = host?.encode?.(COIN_CONFIG, [{
        name: v.name, symbol: v.symbol, meta: "", totalSupply: v.supply, poolBps: Number(v.poolBps),
        presaleBps: Number(v.poolBps), lotCount: v.lots, lotPrice: v.price, maxLotsPerWallet: v.limit,
        saleDuration: v.duration, taxBps: Number(v.taxBps), rewardDuration: v.rewardDuration, salt,
      }]);
      if (!configuration) { setError(tr(m, "prepareError")); return; }
      setPrepared({ configuration, account, valueWei: fee });
    } catch (cause) {
      setError(errorText(cause, m));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  async function confirm() {
    if (!canTransact || !prepared || !account || !sameWallet || wrongChain || finished || waiting || lock.current) return;
    lock.current = true;
    setBusy(true);
    setError(null);
    setResult(null);
    try {
      let next = await host?.submit?.({ kind: "create", configuration: prepared.configuration, valueWei: prepared.valueWei });
      if (next && (next.status === "pending" || next.status === "unverified") && isHash(next.hash)) {
        try { next = (await host?.checkReceipt?.(next.hash)) ?? next; }
        catch { /* keep the pending result; "check result" retries */ }
      }
      if (next) setResult({ account, receipt: next });
      setPrepared(null);
    } catch (cause) {
      setPrepared(null);
      setError(errorText(cause, m));
    } finally {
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
      if (next) setResult({ account, receipt: next });
    } catch (cause) {
      setError(errorText(cause, m));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  }

  function field(key: keyof Form, label: string, hint?: string, mode: "text" | "numeric" | "decimal" = "numeric") {
    return (
      <Field label={tr(m, label)} hint={hint ? tr(m, hint) : undefined} bad={wrongField === key}>
        <input name={key} value={form[key]} inputMode={mode} autoComplete="off" maxLength={key === "name" ? 32 : 24}
          aria-invalid={wrongField === key} style={inputStyle} onChange={event => update(key, event.target.value)} />
      </Field>
    );
  }

  const v = draft?.values;
  return (
    <section style={shell} aria-label={tr(m, "config.title")}>
      <div style={{ ...section, background: panel }}>
        <div style={{ ...row, justifyContent: "space-between" }}>
          <h2 style={{ margin: 0, fontSize: "clamp(20px, 4.5vw, 28px)", lineHeight: 1.2 }}>{tr(m, "config.title")}</h2>
          <Chip color={muted}>{tr(m, network)}</Chip>
        </div>
        <p style={{ margin: 0, fontSize: 15 }}>{tr(m, "config.body")}</p>
        <Notice color={warn}>{tr(m, "config.creator")}</Notice>
      </div>

      <div style={section}>
        <fieldset disabled={busy || waiting || finished} style={{ border: 0, padding: 0, margin: 0, display: "grid", gap: 14, minWidth: 0 }}>
          <div style={grid}>
            {field("name", "f.name", undefined, "text")}
            {field("symbol", "f.symbol", "f.symbol.hint", "text")}
            {field("supply", "f.supply", "f.supply.hint")}
            {field("pool", "f.pool", "f.pool.hint", "decimal")}
            {field("lots", "f.lots", "f.lots.hint")}
            {field("price", "f.price", "f.price.hint", "decimal")}
            {field("limit", "f.limit", "f.limit.hint")}
            {field("days", "f.days", "f.days.hint")}
            {field("tax", "f.tax", "f.tax.hint", "decimal")}
            {field("reward", "f.reward", "f.reward.hint")}
          </div>
        </fieldset>
        {wrongField && <Notice color={warn}>{tr(m, "bad." + wrongField)}</Notice>}
        <p style={small}>{tr(m, "floor.note")}</p>

        {v && (
          <dl style={{ ...grid, margin: 0, ...box }}>
            <Datum label={tr(m, "f.name")}>{`${v.name} (${v.symbol})`}</Datum>
            <Datum label={tr(m, "r.lots")}>{tr(m, "r.lots.of", { n: group(v.lots.toString()), price: amount(v.price, 6) })}</Datum>
            <Datum label={tr(m, "raise")}>{`${amount(v.raise, 6)} BNB`}</Datum>
            <Datum label={tr(m, "perLot")}>{`${amount(v.perLot)} ${tr(m, "unit.coin")}`}</Datum>
            <Datum label={tr(m, "f.days")}>{tr(m, "r.days", { n: (v.duration / DAY).toString() })}</Datum>
            <Datum label={tr(m, "f.tax")}>{`${Number(v.taxBps) / 100}%`}</Datum>
            <Datum label={tr(m, "r.fee")}>{draft?.fee ? `${amount(BigInt(draft.fee), 6)} BNB` : unknown}</Datum>
            {sameWallet && account && <Datum label={tr(m, "wallet.account")}>{shortAddress(account)}</Datum>}
          </dl>
        )}

        <p role="status" style={small}>
          {!draft ? tr(m, wrongField ? "draft.incomplete" : "draft.ready")
            : canTransact ? tr(m, sameWallet ? "confirm.ready" : "prepare.help") : tr(m, "review.only")}
        </p>
        {error && <p role="alert" style={{ margin: 0, color: bad, fontSize: 13 }}>{error}</p>}
        {receipt && (
          <div role="status" style={{ display: "grid", gap: 6 }}>
            <span style={{ color: receipt.status === "success" ? green : receipt.status === "reverted" ? bad : warn }}>
              {tr(m, receiptKey(receipt.status))}
            </span>
            {isHash(receipt.hash) && <span style={{ ...value, fontSize: 12, color: muted, userSelect: "all" }}>{receipt.hash}</span>}
          </div>
        )}
        {created && (
          <div style={{ display: "grid", gap: 8 }}>
            <p style={{ ...value, fontSize: 13, userSelect: "all" }}>{created}</p>
            {host?.openLauncher && (
              <div style={row}>
                <button type="button" style={buttonStyle("primary")} onClick={() => host?.openLauncher?.(created)}>
                  {tr(m, "openLauncher")}<Icon path={ARROW} />
                </button>
              </div>
            )}
          </div>
        )}

        <div style={row}>
          {waiting && host?.checkReceipt && (
            <button type="button" disabled={busy} style={buttonStyle("secondary", busy)} onClick={() => void checkAgain()}>
              {tr(m, "tx.check")}
            </button>
          )}
          {!waiting && !finished && draft && canTransact && (
            <button type="button" disabled={busy} style={buttonStyle("primary", busy)}
              onClick={sameWallet && !wrongChain ? () => void confirm() : () => void prepare()}>
              {busy ? tr(m, "working") : !account ? tr(m, "wallet.connect") : wrongChain ? tr(m, "wallet.switch")
                : sameWallet ? tr(m, "create.confirm") : tr(m, "create.prepare")}
            </button>
          )}
          {!waiting && !finished && (
            <button type="button" disabled={busy || (!draft && wrongField !== null)} style={buttonStyle(draft ? "secondary" : "primary", busy || (!draft && wrongField !== null))}
              onClick={draft ? () => { setDraft(null); setPrepared(null); setError(null); } : () => void showReview()}>
              {draft ? tr(m, "create.edit") : busy ? tr(m, "working") : tr(m, "create.review")}
            </button>
          )}
          {host?.redirect && (
            <button type="button" style={buttonStyle("secondary")}
              onClick={() => setRedirectFailed(host?.redirect?.(`${APP_ROOT}/coin`) !== true)}>
              {tr(m, "config.go")}<Icon path={ARROW} />
            </button>
          )}
        </div>
        {(!host?.redirect || redirectFailed) && <Notice color={warn}>{tr(m, "redirectFailed")}</Notice>}
      </div>
    </section>
  );
}
