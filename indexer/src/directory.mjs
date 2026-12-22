// Reports the statistics to ICreatorDirectory (reportPools / reportCreators) under the keeper's safety model:
// simulation by default; a transaction only with INDEXER_LIVE=yes, a key from the environment and a gas price cap.
import { isAddressEqual, zeroAddress } from 'viem'
import { directoryAbi } from './abi.mjs'
import { NO_DRAWDOWN, NO_RETURN, STATS_VERSION } from './metrics.mjs'

const POOL_FIELDS = ['firstSampleAt', 'openedAt', 'settledAt', 'originalCreator', 'samples', 'traders', 'traders30d',
  'maxDrawdownBps', 'return7d', 'return30d', 'return90d', 'return365d', 'returnAll', 'volumeUsd', 'volume30dUsd']
const CREATOR_FIELDS = ['created', 'operated', 'live', 'survivalEligible', 'survived', 'traders', 'traders30d',
  'maxDrawdownBps', 'return30d', 'return90d', 'return365d', 'returnAll', 'volumeUsd', 'volume30dUsd']
/// CreatorDirectory.MAX_BATCH: a larger report reverts BadReport (the constant is not in ICreatorDirectory's ABI).
export const MAX_BATCH = 100
const U64 = new Set(['asOf', 'firstSampleAt', 'openedAt', 'settledAt'])
const U128 = new Set(['volumeUsd', 'volume30dUsd'])

const struct = (fields, s) => Object.fromEntries(['asOf', ...fields].map(f =>
  [f, U64.has(f) || U128.has(f) ? BigInt(s[f]) : f === 'originalCreator' ? s[f] : Number(s[f])]))
export const toPoolStruct = s => struct(POOL_FIELDS, s)
export const toCreatorStruct = s => struct(CREATOR_FIELDS, s)

const same = (fields, a, b) => fields.every(f => f === 'originalCreator' ? isAddressEqual(a[f], b[f]) : BigInt(a[f]) === BigInt(b[f]))

// Which entries to post: never one whose stored asOf is newer (the directory would reject it after a local reorg
// rollback); otherwise those whose figures changed, and the unchanged ones whose stored report is older than
// `refreshSeconds` so readers do not see them as stale.
export function selectReports(kind, entries, stored, asOf, refreshSeconds) {
  const fields = kind === 'pools' ? POOL_FIELDS : CREATOR_FIELDS
  const out = [], skipped = { newer: 0, unchanged: 0 }
  entries.forEach(([key, next], i) => {
    const prev = stored[i]
    if (prev && prev.asOf > asOf) { skipped.newer++; return }
    if (prev && prev.asOf !== 0n && same(fields, prev, next) && asOf - prev.asOf < BigInt(refreshSeconds)) { skipped.unchanged++; return }
    out.push([key, next])
  })
  return { out, skipped }
}

export const batches = (list, size) => Array.from({ length: Math.ceil(list.length / size) }, (_, i) => list.slice(i * size, (i + 1) * size))

// Only the two report functions of the configured directory ever reach the signer.
// Like the keeper: simulate, estimate (x1.2) and apply the gas cap, also in simulation, so a dry run shows a batch
// that live mode would skip. Outcomes: 'gas limit exceeded', 'simulated', 'gas price too high', 'sent' (with `hash`).
export async function execute({ client, wallet, account, directory, functionName, args, maxGasPrice, maxGas }) {
  if (!['reportPools', 'reportCreators'].includes(functionName)) throw new Error('unexpected operation')
  const call = { address: directory, abi: directoryAbi, functionName, args }
  const { request } = await client.simulateContract({ ...call, account })
  const gas = await client.estimateContractGas({ ...call, account }) * 12n / 10n
  if (gas > maxGas) return { outcome: 'gas limit exceeded', gas }
  if (!wallet) return { outcome: 'simulated', gas }
  if (!isAddressEqual(request.address, directory)) throw new Error('unexpected target')
  const gasPrice = await client.getGasPrice()
  if (gasPrice > maxGasPrice) return { outcome: 'gas price too high', gas }
  const hash = await wallet.writeContract({ ...request, gasPrice, gas })
  const receipt = await client.waitForTransactionReceipt({ hash, timeout: 120_000 })
  if (receipt.status !== 'success') throw new Error('reverted')
  return { outcome: 'sent', hash, gas }
}

// Checks the directory follows the same definitions and resolves who the simulation runs as. A live run must sign
// with the appointed reporter. Returns null when nothing can be simulated (no reporter appointed yet).
export async function prepare({ client, directory, live, signer, simulateAs }) {
  const read = functionName => client.readContract({ address: directory, abi: directoryAbi, functionName })
  const [version, noReturn, noDrawdown, reporter] = await Promise.all(['STATS_VERSION', 'NO_RETURN', 'NO_DRAWDOWN', 'reporter'].map(read))
  if (Number(version) !== STATS_VERSION || Number(noReturn) !== NO_RETURN || Number(noDrawdown) !== NO_DRAWDOWN) {
    throw new Error('directory uses other statistics definitions')
  }
  if (live) {
    if (!isAddressEqual(signer, reporter)) throw new Error('INDEXER_KEY is not the directory reporter')
    return signer
  }
  const as = simulateAs ?? reporter
  return isAddressEqual(as, zeroAddress) ? null : as
}

export async function reportAll({ client, wallet, directory, account, stats, asOf, config, log }) {
  const results = []
  for (const [kind, map, functionName, view, toStruct] of [
    ['pools', stats.pools, 'reportPools', 'poolStatsOf', toPoolStruct],
    ['creators', stats.creators, 'reportCreators', 'creatorStatsOf', toCreatorStruct],
  ]) {
    const entries = [...map].map(([k, s]) => [k, toStruct({ ...s, asOf })])
    const stored = []
    for (const part of batches(entries, 100)) {
      stored.push(...await client.readContract({ address: directory, abi: directoryAbi, functionName: view, args: [part.map(([k]) => k)] }))
    }
    const { out, skipped } = selectReports(kind, entries, stored, asOf, config.refreshSeconds)
    log('report', kind, 'due', out.length, 'unchanged', skipped.unchanged, 'newer on chain', skipped.newer)
    for (const part of batches(out, Math.min(config.reportBatch, MAX_BATCH))) {
      const args = [part.map(([k]) => k), part.map(([, s]) => s)]
      const r = await execute({ client, wallet, account, directory, functionName, args, maxGasPrice: config.maxGasPrice, maxGas: config.maxGas })
      if (r.outcome === 'gas limit exceeded') log('skip', functionName, part.length, r.outcome, String(r.gas), '>', String(config.maxGas))
      else log(functionName, part.length, r.hash ?? r.outcome, 'gas', String(r.gas))
      // `result` is the transaction hash once sent, otherwise the outcome.
      results.push({ functionName, count: part.length, result: r.hash ?? r.outcome })
    }
  }
  return results
}
