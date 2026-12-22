// Builds leaderboard.json (schema "more-leaderboard", version 1) from the model. Pure apart from the optional write.
import { renameSync, writeFileSync } from 'node:fs'
import { getAddress } from 'viem'
import { NO_DRAWDOWN, NO_RETURN, STATS_VERSION, accountsOf, creatorStats, poolStats } from './metrics.mjs'

export const SCHEMA = 'more-leaderboard'
export const SCHEMA_VERSION = 1

const ret = r => r === NO_RETURN ? null : r
const dd = d => d === NO_DRAWDOWN ? null : d
const time = t => t === 0n || t === null || t === undefined ? null : Number(t)
const returns = s => ({ d7: ret(s.return7d), d30: ret(s.return30d), d90: ret(s.return90d), d365: ret(s.return365d), all: ret(s.returnAll) })

// Statistics for every market and every account, keyed by lowercase address (shared by the JSON and the reports).
export function computeAll(model, asOf, opts) {
  const pools = new Map(model.markets.map(m => [m.pool, poolStats(m, asOf, opts)]))
  const creators = new Map(accountsOf(model.markets).map(a => [a, creatorStats(a, model.markets, asOf, opts)]))
  return { pools, creators }
}

export function buildLeaderboard({ model, stats, chainId, asOf, asOfBlock, config, gaps = {} }) {
  const pools = model.markets.map(m => {
    const s = stats.pools.get(m.pool)
    const current = m.tenures[m.tenures.length - 1].creator
    return {
      pool: getAddress(m.pool), stock: getAddress(m.stock), tier: m.tier, label: m.label,
      index: m.index === null ? null : String(m.index),
      originalCreator: getAddress(m.originalCreator), currentOperator: getAddress(current),
      state: m.state, closeReason: m.closeReason,
      openedAt: Number(m.openedAt), settledAt: time(m.settledAt), firstSampleAt: time(s.firstSampleAt),
      samples: s.samples, sampleGaps: gaps[m.pool] ?? 0,
      traders: s.traders, traders30d: s.traders30d,
      volumeUsd: s.volumeUsd.toString(), volume30dUsd: s.volume30dUsd.toString(), unpricedTrades: s.unpricedTrades,
      maxDrawdownBps: dd(s.maxDrawdownBps), returnsBps: returns(s),
      tenures: m.tenures.map(t => ({ operator: getAddress(t.creator), from: Number(t.from.ts), to: t.to ? Number(t.to.ts) : null })),
    }
  })
  const creators = [...stats.creators].map(([account, s]) => {
    const created = model.markets.filter(m => m.originalCreator === account).map(m => getAddress(m.pool))
    const operated = model.markets.filter(m => m.tenures.some(t => t.creator === account)).map(m => getAddress(m.pool))
    return {
      account: getAddress(account),
      created: s.created, operated: s.operated, live: s.live,
      survivalEligible: s.survivalEligible, survived: s.survived,
      survivalBps: s.survivalEligible === 0 ? null : Math.floor(s.survived * 10_000 / s.survivalEligible),
      traders: s.traders, traders30d: s.traders30d,
      volumeUsd: s.volumeUsd.toString(), volume30dUsd: s.volume30dUsd.toString(),
      maxDrawdownBps: dd(s.maxDrawdownBps), returnsBps: returns(s), marketsWithoutReturnData: s.returnMissing,
      createdMarkets: created, operatedMarkets: operated,
    }
  })
  // Stable order for diffs: by lifetime volume, then address. The UI sorts as the user chooses.
  creators.sort((a, b) => BigInt(b.volumeUsd) === BigInt(a.volumeUsd) ? (a.account < b.account ? -1 : 1) : BigInt(b.volumeUsd) > BigInt(a.volumeUsd) ? 1 : -1)
  pools.sort((a, b) => a.openedAt - b.openedAt || (a.pool < b.pool ? -1 : 1))
  return {
    schema: SCHEMA, version: SCHEMA_VERSION, statsVersion: STATS_VERSION, source: 'indexed',
    trust: 'Computed off-chain by the MORE indexer from on-chain events and value samples. Reported, not proven on-chain.',
    chainId, asOf: Number(asOf), asOfBlock: String(asOfBlock),
    factories: config.factories.map(f => getAddress(f)), registry: getAddress(config.registry),
    sampleSeconds: Number(config.sampleSeconds), units: { usd: 'decimal string, 18 decimals', returns: 'bps, null = unavailable', times: 'unix seconds' },
    creators, pools,
    excluded: model.excluded.map(e => ({ pool: getAddress(e.pool), creator: getAddress(e.creator), reason: e.reason })),
  }
}

// Atomic write: readers never see a half-written file.
export function writeJson(path, data) {
  const tmp = `${path}.tmp`
  writeFileSync(tmp, JSON.stringify(data, null, 1) + '\n')
  renameSync(tmp, path)
}
