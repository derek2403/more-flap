// Pulls MORE market events into the store, block range by block range, and takes the value samples.
//
// Correctness rules (see README):
// - Only blocks at least `confirmations` below the head are processed.
// - Each range is committed in one transaction together with the cursor, so a restart resumes at the cursor.
// - A log is keyed by (chain id, block hash, log index): a duplicate from the provider is stored once.
// - Before every pass the stored hash of the cursor block is compared with the chain. On a mismatch the indexer walks
//   back through the stored headers to the newest block that still matches, deletes everything above it and replays.
// - A log whose block hash differs from the header fetched for its block aborts the range (the chain moved under us),
//   and so does a change of the range's first parent or last block between the start and the commit of the range.
// - A read that fails is a recorded gap, never a made-up value. After the ranges of a pass, a bounded number of gaps
//   that are due are read again (see refillGaps); a filled gap leaves the store as if the first read had succeeded.
import { decodeEventLog, encodeEventTopics, numberToHex } from 'viem'
import { factoryAbi, poolAbi, registryAbi } from './abi.mjs'
import { lower, mapLimit, withRetry } from './util.mjs'

const events = (abi, names) => abi.filter(x => x.type === 'event' && (!names || names.includes(x.name)))
export const FACTORY_EVENTS = events(factoryAbi, ['MarketCreated', 'TakenOver', 'CloseStarted', 'Settled'])
export const REGISTRY_EVENTS = events(registryAbi, ['MarketCreated'])
export const POOL_EVENTS = events(poolAbi, ['Bound', 'Seeded', 'DollarMinted', 'DollarRedeemed', 'LeverageMinted',
  'LeverageRedeemed', 'PairRedeemed', 'Settled'])
const WAD = 10n ** 18n

export class ReorgError extends Error { name = 'ReorgError' }
export class ProviderOutage extends Error { name = 'ProviderOutage' }
export class ConfigMismatch extends Error { name = 'ConfigMismatch' }

const lowerArgs = args => Object.fromEntries(Object.entries(args).map(([k, v]) => [k, typeof v === 'string' && /^0x[0-9a-fA-F]{40}$/.test(v) ? lower(v) : v]))

export function createIndexer({ client, store, config, log = () => {} }) {
  const chainId = config.chainId
  const factories = config.factories.map(lower)
  const registry = lower(config.registry)
  const cadence = BigInt(config.sampleSeconds)
  const retry = fn => withRetry(fn, config.retry)
  // Gap re-reads: at most `gapRetries` per gap, at most `gapRetryBatch` per pass, the first `gapRetrySeconds` of chain
  // time after the range was committed and then after doubling intervals (at most 30 days).
  const gapRetries = config.gapRetries ?? 8
  const gapRetryBatch = config.gapRetryBatch ?? 100
  const gapRetrySeconds = BigInt(config.gapRetrySeconds ?? 60)
  const MAX_RETRY_INTERVAL = 30n * 86_400n
  const retryInterval = attempts => {
    const t = gapRetrySeconds * 2n ** BigInt(Math.min(attempts, 32))
    return t < MAX_RETRY_INTERVAL ? t : MAX_RETRY_INTERVAL
  }
  // pool -> { created: block, settled: block | undefined }, rebuilt from the store after start and after a rollback.
  let lifecycle = new Map()

  const rebuildLifecycle = () => {
    lifecycle = new Map()
    for (const l of store.logs()) {
      if (l.kind === 'factory.MarketCreated') lifecycle.set(l.args.pool, { created: l.block, settled: undefined })
      else if (l.kind === 'factory.Settled' && lifecycle.has(l.args.pool)) lifecycle.get(l.args.pool).settled = l.block
    }
  }

  async function fetchHeader(number) {
    const b = await retry(() => client.getBlock({ blockNumber: number }))
    return { number: b.number, hash: b.hash, ts: b.timestamp }
  }

  async function rawLogs(addresses, abi, from, to) {
    const topics = [abi.map(e => encodeEventTopics({ abi: [e], eventName: e.name })[0])]
    return retry(() => client.request({ method: 'eth_getLogs',
      params: [{ address: addresses, topics, fromBlock: numberToHex(from), toBlock: numberToHex(to) }] }))
  }

  // Bounded range with retry; a range the provider keeps refusing is split in halves down to single blocks.
  async function getLogs(group, addresses, abi, from, to) {
    if (addresses.length === 0) return []
    const out = []
    for (let i = 0; i < addresses.length; i += config.addressBatch) {
      out.push(...await getLogsSplit(group, addresses.slice(i, i + config.addressBatch), abi, from, to))
    }
    return out
  }
  async function getLogsSplit(group, addresses, abi, from, to) {
    let raw
    try { raw = await rawLogs(addresses, abi, from, to) } catch (error) {
      if (to <= from) throw error
      const mid = from + (to - from) / 2n
      return [...await getLogsSplit(group, addresses, abi, from, mid), ...await getLogsSplit(group, addresses, abi, mid + 1n, to)]
    }
    const out = []
    for (const r of raw) {
      if (r.removed) continue
      const address = lower(r.address)
      if (!addresses.includes(address)) continue
      // strict decoding: a log that matches our topic but not our ABI means the ABI is stale; fail the range.
      const { eventName, args } = decodeEventLog({ abi, data: r.data, topics: r.topics, strict: true })
      out.push({ blockHash: r.blockHash, blockNumber: BigInt(r.blockNumber), logIndex: Number(BigInt(r.logIndex)),
        txHash: r.transactionHash, address, kind: `${group}.${eventName}`, args: lowerArgs(args) })
    }
    return out
  }

  async function readState(pool, blockNumber) {
    return retry(() => client.readContract({ address: pool, abi: poolAbi, functionName: 'state', blockNumber }))
  }

  async function reserveScale(pool) {
    let s = store.reserveScale(pool)
    if (s === undefined) {
      s = await retry(() => client.readContract({ address: pool, abi: poolAbi, functionName: 'reserveScale' }))
      store.putReserveScale(pool, s)
    }
    return s
  }

  // Smallest block in [lo, hi] whose timestamp is >= ts; header(hi).ts >= ts is guaranteed by the caller.
  async function firstBlockAtOrAfter(ts, lo, hi, headers) {
    const get = async n => { if (!headers.has(n)) headers.set(n, await fetchHeader(n)); return headers.get(n) }
    while (lo < hi) {
      const mid = lo + (hi - lo) / 2n
      if ((await get(mid)).ts >= ts) hi = mid; else lo = mid + 1n
    }
    return get(lo)
  }

  async function init() {
    const id = await retry(() => client.getChainId())
    if (id !== chainId) throw new ConfigMismatch('chain id')
    const fingerprint = JSON.stringify({ chainId, factories: [...factories].sort(), registry, start: String(config.startBlock) })
    const stored = store.meta('config')
    if (stored === undefined) store.setMeta('config', fingerprint)
    else if (stored !== fingerprint) throw new ConfigMismatch('store was built for another deployment')
    if (store.cursor() === undefined) {
      const start = BigInt(config.startBlock)
      if (start < 1n) throw new ConfigMismatch('start block')
      const h = await fetchHeader(start - 1n)
      store.transaction(() => { store.putBlock(h); store.setMeta('cursor', h.number) })
    }
    rebuildLifecycle()
  }

  // The canonical hash at `number`, or null when the chain is now shorter than that (a reorg to a shorter fork).
  async function canonicalHash(number) {
    const head = await retry(() => client.getBlockNumber())
    return number > head ? null : (await fetchHeader(number)).hash
  }

  // Returns the block rolled back to, or null when the cursor is still on the canonical chain.
  async function checkReorg() {
    const cursor = store.cursor()
    const mine = store.block(cursor)
    if (await canonicalHash(cursor) === mine.hash) return null
    const floor = cursor - BigInt(config.reorgWindow)
    for (const b of store.blocksDesc(cursor - 1n, floor < 0n ? 0n : floor)) {
      if (await canonicalHash(b.number) === b.hash) {
        store.rollbackTo(b.number)
        rebuildLifecycle()
        log('reorg', String(cursor), '->', String(b.number))
        return b.number
      }
    }
    throw new ReorgError('reorg deeper than the stored window; rebuild the store from the start block')
  }

  async function processChunk(from, to) {
    const prev = store.block(from - 1n)
    const headers = new Map([[from - 1n, prev]])
    const end = await fetchHeader(to)
    headers.set(to, end)

    const fLogs = await getLogs('factory', factories, FACTORY_EVENTS, from, to)
    const rLogs = await getLogs('registry', [registry], REGISTRY_EVENTS, from, to)
    const known = new Map(lifecycle)
    for (const l of fLogs) if (l.kind === 'factory.MarketCreated' && !known.has(l.args.pool)) known.set(l.args.pool, { created: l.blockNumber })
    for (const l of fLogs) if (l.kind === 'factory.Settled' && known.has(l.args.pool)) known.set(l.args.pool, { ...known.get(l.args.pool), settled: l.blockNumber })
    // A settled pool rejects every state-changing call, so it is not queried after the range of its settlement.
    const watched = [...known].filter(([, p]) => p.settled === undefined || p.settled >= from).map(([pool]) => pool)
    const pLogs = await getLogs('pool', watched, POOL_EVENTS, from, to)

    // De-duplicate (provider duplicates) and check every log against the header of its block.
    const unique = new Map()
    for (const l of [...fLogs, ...rLogs, ...pLogs]) unique.set(`${l.blockHash}:${l.logIndex}`, l)
    const logs = [...unique.values()].sort((a, b) => a.blockNumber === b.blockNumber ? a.logIndex - b.logIndex : a.blockNumber < b.blockNumber ? -1 : 1)
    await mapLimit([...new Set(logs.map(l => l.blockNumber))].filter(n => !headers.has(n)), config.concurrency,
      async n => headers.set(n, await fetchHeader(n)))
    for (const l of logs) {
      const h = headers.get(l.blockNumber)
      if (h.hash !== l.blockHash) throw new ReorgError('log block hash does not match its header')
      l.ts = h.ts
    }

    // Reads at historical blocks. A failed read becomes a recorded gap, never a made-up value. If every read of the
    // range failed the provider is probably down: abort and retry the range on the next pass.
    const samples = [], gaps = []
    let reads = 0, failed = 0
    // `state()` returns price 0 (and NAV 0) when no price is readable: that is a gap, not a NAV of zero.
    const read = async (pool, header) => {
      reads++
      try { return await readState(pool, header.number) } catch { failed++; return undefined }
    }
    const sampleAt = async (pool, header, kind) => {
      const s = await read(pool, header)
      if (!s || s.price === 0n) { gaps.push({ pool, block: header.number, ts: header.ts, reason: s ? 'no-price' : 'read-failed', kind }); return }
      samples.push({ pool, block: header.number, ts: header.ts, kind, nav: s.nav, value: s.valueUsd, price: s.price })
    }

    // Boundary samples: opening and takeover blocks (tenure edges), settlement from the pool's own Settled event.
    for (const l of logs) {
      const h = headers.get(l.blockNumber)
      if (l.kind === 'factory.MarketCreated') await sampleAt(l.args.pool, h, 'open')
      else if (l.kind === 'factory.TakenOver' && known.has(l.args.pool)) await sampleAt(l.args.pool, h, 'takeover')
      else if (l.kind === 'pool.Settled') {
        const a = l.args
        if (a.leverageSupply > 0n && a.price > 0n) {
          const value = a.collateral * a.price / WAD + a.reserve * await reserveScale(l.address)
          const nav = value > a.dollarSupply ? (value - a.dollarSupply) * WAD / a.leverageSupply : 0n
          samples.push({ pool: l.address, block: h.number, ts: h.ts, kind: 'settle', nav, value, price: a.price })
        }
      } else if (l.kind === 'pool.PairRedeemed') {
        // Pair exits carry no price; value them at the pool's price at that block.
        await reserveScale(l.address)
        const s = await read(l.address, h)
        l.price = s && s.price > 0n ? s.price : null
        // A failed read (not a missing price) is a price-only gap: a later re-read can price the exit.
        if (!s) gaps.push({ pool: l.address, block: h.number, ts: h.ts, reason: 'read-failed', kind: 'pair' })
      }
    }

    // Grid samples: every multiple of `cadence` seconds in (prev.ts, end.ts], at the first block at or after it.
    const gridBlocks = []
    for (let g = (prev.ts / cadence + 1n) * cadence; g <= end.ts; g += cadence) {
      const h = await firstBlockAtOrAfter(g, from, to, headers)
      if (!gridBlocks.some(x => x.number === h.number)) gridBlocks.push(h)
    }
    for (const h of gridBlocks) {
      const live = [...known].filter(([, p]) => p.created <= h.number && (p.settled === undefined || p.settled > h.number)).map(([pool]) => pool)
      await mapLimit(live, config.concurrency, pool => sampleAt(pool, h, 'grid'))
    }
    if (reads > 0 && failed === reads) throw new ProviderOutage('every state read of the range failed')

    // The chain must not have moved while this range was read: the block below it must still be the stored one and
    // the range's last block must still be the one fetched first (its hash commits to every block before it).
    const [below, last] = await Promise.all([fetchHeader(from - 1n), fetchHeader(to)])
    if (below.hash !== prev.hash || last.hash !== end.hash) throw new ReorgError('the chain changed while the range was read')

    let stored = 0
    store.transaction(() => {
      for (const h of headers.values()) store.putBlock(h)
      for (const l of logs) stored += store.putLog(chainId, l)
      for (const s of samples) store.putSample(s)
      for (const g of gaps) store.putGap({ ...g, retryAt: end.ts + gapRetrySeconds })
      store.setMeta('cursor', to)
    })
    lifecycle = known
    return { logs: stored, samples: samples.length, gaps: gaps.length }
  }

  // Reads recorded gaps again: those whose read failed (a missing price is a fact of the chain, not re-read), at or
  // below the cursor, with re-reads left and due by chain time; at most `gapRetryBatch` of them, one read each.
  // - Read succeeds with a price: the sample the gap was for is stored with the kind it would have had, the pair exits
  //   of that pool and block that had no price get it, and the gap is removed. Same result as a first-time success.
  // - Read succeeds without a price: a sample gap becomes 'no-price' (as a first read would have recorded it), and a
  //   price-only gap is removed (the exit stays unpriced, as it would have).
  // - Read fails: one attempt is counted and the next re-read is scheduled after twice the previous interval.
  // Everything is committed in one transaction, and only if the cursor block is still canonical after the reads (its
  // hash commits to every block below it, so every gap block was read on the stored chain).
  async function refillGaps() {
    const cursor = store.cursor()
    const top = store.block(cursor)
    if (gapRetries <= 0 || gapRetryBatch <= 0) return { retried: 0, filled: 0, failed: 0 }
    const due = store.dueGaps({ now: top.ts, cursor, maxAttempts: gapRetries, limit: gapRetryBatch })
    if (due.length === 0) return { retried: 0, filled: 0, failed: 0 }
    const results = await mapLimit(due, config.concurrency, async g => {
      try { return await client.readContract({ address: g.pool, abi: poolAbi, functionName: 'state', blockNumber: g.block }) } catch { return undefined }
    })
    const now = await fetchHeader(cursor)
    if (now.hash !== top.hash) throw new ReorgError('the chain changed while gaps were re-read')
    let filled = 0, failed = 0
    store.transaction(() => {
      due.forEach((g, i) => {
        const s = results[i]
        if (!s) { failed++; store.gapFailed(g, top.ts + retryInterval(g.attempts + 1)); return }
        filled++
        if (s.price === 0n) { if (g.kind === 'pair') store.deleteGap(g); else store.gapNoPrice(g); return }
        if (g.kind !== 'pair') store.putSample({ pool: g.pool, block: g.block, ts: g.ts, kind: g.kind, nav: s.nav, value: s.valueUsd, price: s.price })
        store.setPairPrice(g.pool, g.block, s.price)
        store.deleteGap(g)
      })
    })
    log('gaps', 'retried', due.length, 'filled', filled, 'failed', failed)
    return { retried: due.length, filled, failed }
  }

  // One pass: verify the cursor is still canonical, process ranges up to head - confirmations, then re-read due gaps.
  async function sync({ maxRanges = Infinity } = {}) {
    await checkReorg()
    const head = await retry(() => client.getBlockNumber())
    const target = head - BigInt(config.confirmations)
    let ranges = 0
    for (let cursor = store.cursor(); cursor < target && ranges < maxRanges; cursor = store.cursor(), ranges++) {
      const to = cursor + BigInt(config.maxRange) < target ? cursor + BigInt(config.maxRange) : target
      const r = await processChunk(cursor + 1n, to)
      log('range', String(cursor + 1n), String(to), 'logs', r.logs, 'samples', r.samples, 'gaps', r.gaps)
    }
    const gaps = await refillGaps()
    const cursor = store.cursor()
    return { cursor, asOf: store.block(cursor).ts, head, gaps }
  }

  return { init, sync, checkReorg, processChunk, refillGaps }
}
