// Pure: turns stored logs into market histories (lifecycle, tenures, trades). No I/O.
//
// Positions are (block, log index); a tenure edge and a trade in the same block are ordered by log index.
// Times are block timestamps in seconds (several BSC blocks can share one second, so membership uses positions).
const WAD = 10n ** 18n
export const CLOSE_REASONS = ['None', 'Creator', 'Inactive', 'Broken', 'Emergency']
export const FOR_CAUSE = new Set(['Inactive', 'Broken', 'Emergency'])
export const TIERS = ['X1_5', 'X2', 'Range']

export const cmpPos = (a, b) => a.block === b.block ? a.index - b.index : a.block < b.block ? -1 : 1
const posOf = l => ({ block: l.block, index: l.index, ts: l.ts })

// The end account of a pool event (Statistics definitions v1, "Trader identity").
// A gateway call shows the gateway (the pool's operator) as caller: the trader is the account it acted for.
// A direct call: the caller itself. Returns { trader, usd } where usd is the notional in USD with 18 decimals,
// or null for a pair exit whose price could not be read.
export function tradeOf(log, operators, reserveScale) {
  const a = log.args
  const via = caller => operators.has(caller)
  switch (log.kind) {
    case 'pool.LeverageMinted': return { trader: via(a.caller) ? a.to : a.caller, usd: a.stockIn * a.price / WAD }
    case 'pool.LeverageRedeemed': return { trader: via(a.caller) ? a.to : a.caller, usd: a.grossUsd }
    case 'pool.DollarMinted': return { trader: via(a.payer) ? a.to : a.payer, usd: a.stockIn * a.price / WAD }
    // `account` is the holder whose sUSD was burned: the caller for a direct redeem, the user for redeemDollarFor.
    case 'pool.DollarRedeemed': return { trader: a.account, usd: a.sIn }
    case 'pool.PairRedeemed': return {
      trader: via(a.caller) ? a.dollarFrom : a.caller,
      usd: log.price === null || log.price === undefined || reserveScale === undefined ? null
        : (a.stockOut + a.fee) * log.price / WAD + a.reserveOut * reserveScale,
    }
    default: return null
  }
}

export function buildModel({ logs, samples = [], factories, gateways = [], reserveScales = {} }) {
  const factorySet = new Set(factories.map(f => f.toLowerCase()))
  const markets = new Map()
  const registryInfo = new Map()
  const bound = new Map()
  for (const l of logs) {
    const a = l.args
    if (l.kind === 'registry.MarketCreated') { registryInfo.set(a.pool, a); continue }
    if (l.kind === 'pool.Bound') { bound.set(l.address, a.operator); continue }
    if (l.kind === 'factory.MarketCreated') {
      if (!factorySet.has(l.address) || markets.has(a.pool)) continue
      markets.set(a.pool, {
        pool: a.pool, factory: l.address, stock: a.stock, tier: TIERS[Number(a.tier)] ?? String(a.tier),
        originalCreator: a.creator, opened: posOf(l), openedAt: l.ts, state: 'live', closeReason: null,
        settled: null, settledAt: null, tenures: [{ creator: a.creator, from: posOf(l), to: null }], trades: [],
      })
      continue
    }
    const pool = l.kind.startsWith('pool.') ? l.address : a.pool
    const m = markets.get(pool)
    if (!m) continue
    const tenure = m.tenures[m.tenures.length - 1]
    switch (l.kind) {
      case 'factory.TakenOver':
        tenure.to = posOf(l)
        m.tenures.push({ creator: a.newCreator, from: posOf(l), to: null })
        m.state = 'live'
        m.closeReason = null
        break
      case 'factory.CloseStarted':
        m.state = 'closing'
        m.closeReason = CLOSE_REASONS[Number(a.reason)] ?? 'Unknown'
        break
      case 'factory.Settled':
        tenure.to = posOf(l)
        m.state = 'settled'
        m.settled = posOf(l)
        m.settledAt = l.ts
        break
      default: {
        if (m.settled) break
        const operators = new Set([...gateways, ...(bound.has(pool) ? [bound.get(pool)] : [])])
        const t = tradeOf(l, operators, reserveScales[pool])
        if (!t) break
        // The market's operator (its creator at that moment) and the gateway never count as traders.
        const counts = t.trader !== tenure.creator && !operators.has(t.trader)
        m.trades.push({ ...posOf(l), kind: l.kind.slice(5), trader: t.trader, usd: t.usd, counts, creator: tenure.creator })
      }
    }
  }
  for (const m of markets.values()) {
    const info = registryInfo.get(m.pool)
    m.label = info?.label ?? null
    m.index = info?.index ?? null
    m.samples = []
  }
  for (const s of samples) markets.get(s.pool)?.samples.push(s)
  for (const m of markets.values()) m.samples.sort((x, y) => x.block === y.block ? 0 : x.block < y.block ? -1 : 1)
  const excluded = [...registryInfo.values()].filter(i => !markets.has(i.pool))
    .map(i => ({ pool: i.pool, creator: i.creator, reason: 'not opened through a configured factory' }))
  return { markets: [...markets.values()], excluded }
}
