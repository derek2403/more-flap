// Pure statistics, "Statistics definitions, version 1" (DECISIONS.md / docs/PROFILES.md). No I/O.
//
// Units: values and NAVs are WAD (18 decimals), times are unix seconds (bigint), returns and drawdowns are basis
// points (number). Unavailable figures use the directory's sentinels NO_RETURN and NO_DRAWDOWN.
// Rounding: returns are truncated toward zero, drawdowns are rounded down. Both are clamped to their int32/uint32
// field (a return can never be below -10,000 bps because a NAV is never negative).
import { FOR_CAUSE } from './model.mjs'

export const STATS_VERSION = 1
export const NO_RETURN = -(2 ** 31)
export const NO_DRAWDOWN = 2 ** 32 - 1
export const DAY = 86_400n
export const WINDOWS = { d7: 7n * DAY, d30: 30n * DAY, d90: 90n * DAY, d365: 365n * DAY }
const ONE = 10n ** 18n
const BPS = 10_000n
const INT32_MAX = 2n ** 31n - 1n
const U32_MAX = 2 ** 32 - 1
const U128_MAX = 2n ** 128n - 1n

export const clampReturn = r => Number(r > INT32_MAX ? INT32_MAX : r < -INT32_MAX ? -INT32_MAX : r)
export const clamp32 = n => Math.min(n, U32_MAX)
export const clamp128 = n => n > U128_MAX ? U128_MAX : n

// (b / a - 1) in bps, truncated toward zero; NO_RETURN when a is zero.
export function returnBps(a, b) {
  if (a === 0n) return NO_RETURN
  return clampReturn((b - a) * BPS / a)
}

// Largest peak-to-trough fall over the samples in order, in bps; NO_DRAWDOWN without samples.
export function maxDrawdown(samples) {
  if (samples.length === 0) return NO_DRAWDOWN
  let peak = 0n, worst = 0n
  for (const s of samples) {
    if (s.nav > peak) peak = s.nav
    else if (peak > 0n) { const dd = (peak - s.nav) * BPS / peak; if (dd > worst) worst = dd }
  }
  return Number(worst)
}

// Latest sample at or before time `t` (samples are in block order, so times are non-decreasing), or null when there
// is none or it is older than `maxGap` seconds (the indexer missed the samples around `t`).
export function valueAtTime(samples, t, maxGap) {
  let found = null
  for (const s of samples) { if (s.ts <= t) found = s; else break }
  return found && t - found.ts <= maxGap ? found : null
}

// Latest sample at or before position `p` (end of block p.block), with the same age limit against p.ts.
export function valueAtPos(samples, p, maxGap) {
  let found = null
  for (const s of samples) { if (s.block <= p.block) found = s; else break }
  return found && p.ts - found.ts <= maxGap ? found : null
}

// Time-weighted integral of `value` over [from, to] (sample-and-hold), and the duration.
export function valueIntegral(samples, from, to) {
  let area = 0n, current = null
  for (const s of samples) {
    if (s.ts <= from) { current = s; continue }
    if (s.ts >= to) break
    if (current) area += current.value * (s.ts - (current.ts > from ? current.ts : from))
    else from = s.ts // no value before this sample: the integral starts here
    current = s
  }
  if (current) area += current.value * (to - (current.ts > from ? current.ts : from))
  return { area, duration: to > from ? to - from : 0n }
}

// ---------------------------------------------------------------------------------------------------------- markets

// Window return of one market: value now / value at the window start - 1. Unavailable when the first sample is later
// than the window start, when the market was settled before the window began, or when the samples at either end are
// missing. "Now" is the settlement for a settled market. `window` is a duration in seconds or 'all'.
export function marketReturn(m, window, asOf, maxGap) {
  const s = m.samples
  if (s.length === 0) return NO_RETURN
  const end = m.settledAt ?? asOf
  const start = window === 'all' ? s[0].ts : asOf - window
  if (start > end || s[0].ts > start) return NO_RETURN
  const a = window === 'all' ? s[0] : valueAtTime(s, start, maxGap)
  const b = m.settled ? valueAtPos(s, m.settled, maxGap) : valueAtTime(s, end, maxGap)
  if (!a || !b) return NO_RETURN
  return returnBps(a.nav, b.nav)
}

const inLast = (asOf, days) => t => t.ts > asOf - days * DAY
const sumUsd = trades => clamp128(trades.reduce((x, t) => x + (t.usd ?? 0n), 0n))
const distinct = trades => clamp32(new Set(trades.filter(t => t.counts).map(t => t.trader)).size)

export function poolStats(m, asOf, { maxGap }) {
  const recent = m.trades.filter(inLast(asOf, 30n))
  return {
    asOf,
    firstSampleAt: m.samples[0]?.ts ?? 0n,
    openedAt: m.openedAt,
    settledAt: m.settledAt ?? 0n,
    originalCreator: m.originalCreator,
    samples: clamp32(m.samples.length),
    traders: distinct(m.trades),
    traders30d: distinct(recent),
    maxDrawdownBps: maxDrawdown(m.samples),
    return7d: marketReturn(m, WINDOWS.d7, asOf, maxGap),
    return30d: marketReturn(m, WINDOWS.d30, asOf, maxGap),
    return90d: marketReturn(m, WINDOWS.d90, asOf, maxGap),
    return365d: marketReturn(m, WINDOWS.d365, asOf, maxGap),
    returnAll: marketReturn(m, 'all', asOf, maxGap),
    volumeUsd: sumUsd(m.trades),
    volume30dUsd: sumUsd(recent),
    unpricedTrades: m.trades.filter(t => t.usd === null).length,
  }
}

// --------------------------------------------------------------------------------------------------------- creators

// The tenures of `account` in market `m`, each with its end position (the next takeover or the settlement) or
// null while it lasts.
export const tenuresOf = (m, account) => m.tenures.filter(t => t.creator === account)
const inTenure = (t, p) => p.block >= t.from.block && (!t.to || p.block <= t.to.block)
const tradeInTenure = (t, x) => (x.block > t.from.block || (x.block === t.from.block && x.index > t.from.index)) &&
  (!t.to || x.block < t.to.block || (x.block === t.to.block && x.index < t.to.index))

// One market's contribution to a creator's window return: the chain-linked return over the overlap of the window and
// the creator's tenures, and the market's time-averaged value over that overlap (the weight). null when there is no
// overlap with positive duration; { missing: true } when the overlap has no samples at one of its ends.
// `covers` is true when one of the tenures was already running at the window start (it began at or before it and
// ended after it) and its value at that start is known: the creator-level counterpart of a market's first-sample rule.
export function tenureReturn(m, account, window, asOf, maxGap) {
  const s = m.samples
  if (s.length === 0) return { missing: true }
  const wStart = window === 'all' ? s[0].ts : asOf - window
  let ratio = ONE, area = 0n, duration = 0n, any = false, covers = false
  for (const t of tenuresOf(m, account)) {
    const endTs = t.to ? t.to.ts : asOf
    // The start of the overlap: the window start inside the tenure, else the tenure's first block.
    let a, from
    if (wStart > t.from.ts) {
      if (wStart >= endTs) continue
      if (s[0].ts > wStart) return { missing: true }
      a = valueAtTime(s, wStart, maxGap); from = wStart
    } else {
      if (endTs <= t.from.ts) continue
      a = valueAtPos(s, t.from, maxGap); from = t.from.ts
      // "All" runs from the first sample: a tenure that began before any sample starts at the first sample.
      if (!a && window === 'all') { a = s.find(x => inTenure(t, x)); from = a?.ts }
    }
    const b = t.to ? valueAtPos(s, t.to, maxGap) : valueAtTime(s, asOf, maxGap)
    if (!a || !b) return { missing: true }
    if (endTs <= from) continue
    if (a.nav === 0n) return { missing: true }
    any = true
    if (t.from.ts <= wStart) covers = true
    ratio = ratio * b.nav / a.nav
    const v = valueIntegral(s, from, endTs)
    area += v.area; duration += v.duration
  }
  if (!any || duration === 0n) return null
  return { r: ratio - ONE, weight: area / duration, covers }
}

// Value-weighted average of the markets' tenure returns, in bps. A 7/30/90/365-day return is unavailable unless one
// of the creator's tenures was already running at the window start with a known value there (otherwise a creator
// whose markets are 4 days old would show the same figure for every window). "All" needs no such tenure: it runs
// from the creator's first sample.
export function creatorReturn(markets, account, window, asOf, maxGap) {
  let num = 0n, den = 0n, missing = 0, covered = window === 'all'
  for (const m of markets) {
    const x = tenureReturn(m, account, window, asOf, maxGap)
    if (!x) continue
    if (x.missing) { missing++; continue }
    if (x.covers) covered = true
    num += x.r * x.weight; den += x.weight
  }
  return { bps: den === 0n || !covered ? NO_RETURN : clampReturn(num * BPS / (den * ONE)), missing }
}

export function survival(m, asOf) {
  const settled = m.settledAt !== null
  const eligible = settled || asOf - m.openedAt >= 30n * DAY
  // "Still live (under any operator)": not settled. A market in its closing notice is still live.
  const survived = eligible && (!settled || (m.settledAt - m.openedAt >= 90n * DAY && !FOR_CAUSE.has(m.closeReason)))
  return { eligible, survived }
}

export function creatorStats(account, markets, asOf, { maxGap }) {
  const operated = markets.filter(m => m.tenures.some(t => t.creator === account))
  const created = markets.filter(m => m.originalCreator === account)
  const trades = operated.flatMap(m => m.trades.filter(x => tenuresOf(m, account).some(t => tradeInTenure(t, x))))
  const recent = trades.filter(inLast(asOf, 30n))
  let worst = NO_DRAWDOWN
  for (const m of operated) for (const t of tenuresOf(m, account)) {
    const dd = maxDrawdown(m.samples.filter(x => inTenure(t, x)))
    if (dd !== NO_DRAWDOWN && (worst === NO_DRAWDOWN || dd > worst)) worst = dd
  }
  const surv = created.map(m => survival(m, asOf))
  const ret = w => creatorReturn(operated, account, w, asOf, maxGap)
  const r = { d7: ret(WINDOWS.d7), d30: ret(WINDOWS.d30), d90: ret(WINDOWS.d90), d365: ret(WINDOWS.d365), all: ret('all') }
  return {
    asOf,
    created: clamp32(created.length),
    operated: clamp32(operated.length),
    // Markets it operates now: the current creator of a market that is not settled (live or in its closing notice).
    live: clamp32(operated.filter(m => m.state !== 'settled' && m.tenures[m.tenures.length - 1].creator === account).length),
    survivalEligible: clamp32(surv.filter(x => x.eligible).length),
    survived: clamp32(surv.filter(x => x.survived).length),
    traders: distinct(trades),
    traders30d: distinct(recent),
    maxDrawdownBps: worst,
    return7d: r.d7.bps,
    return30d: r.d30.bps,
    return90d: r.d90.bps,
    return365d: r.d365.bps,
    returnAll: r.all.bps,
    volumeUsd: sumUsd(trades),
    volume30dUsd: sumUsd(recent),
    returnMissing: r.all.missing,
  }
}

export function accountsOf(markets) {
  const set = new Set()
  for (const m of markets) { set.add(m.originalCreator); for (const t of m.tenures) set.add(t.creator) }
  return [...set].sort()
}
