// Recorded gaps are re-read on later passes: a gap that is filled gives the same store and the same statistics as a
// run where the read succeeded the first time. Re-reads are bounded per gap and per pass, spaced out in chain time,
// never invent a value, and stay reorg-safe and idempotent.
import test from 'node:test'
import assert from 'node:assert/strict'
import { readConfig } from '../src/config.mjs'
import { createIndexer, ReorgError } from '../src/ingest.mjs'
import { buildLeaderboard, computeAll } from '../src/leaderboard.mjs'
import { buildModel } from '../src/model.mjs'
import { openStore } from '../src/store.mjs'
import { A, WAD, baseConfig, fakeChain } from '../testkit/fakechain.mjs'

const HOUR = 3600n
const quiet = () => {}
const json = x => JSON.stringify(x, (_, v) => typeof v === 'bigint' ? String(v) : v)

// Blocks of the scenario below (3 s blocks from T0; whole hours fall on blocks 934 + 1200 k).
const OPEN = 1199n, GRID2 = 2134n, TAKEOVER = 2399n, PAIR = 2699n, GRID3 = 3334n, GRID4 = 4534n, GRID5 = 5734n
// The pool's state: price 0 (no readable price) at GRID4, otherwise values that change with every block.
const truth = n => n === GRID4 ? { nav: 0n, value: 0n, price: 0n }
  : { nav: WAD + n * 10n ** 14n, value: 10_000n * WAD + n * WAD, price: 100n * WAD + n }

// `fails(n, count)`: whether the read at block n fails; `count` is the number of reads at n so far, `onRead` a hook.
function scenario({ fails = () => false, onRead } = {}) {
  const chain = fakeChain()
  chain.reserveScale = 10n ** 12n
  const reads = new Map()
  chain.mine(1200)
  const pool = chain.open(1, A.alice)
  chain.setNav(pool, n => {
    const count = (reads.get(n) ?? 0) + 1
    reads.set(n, count)
    onRead?.(n)
    return fails(n, count) ? new Error('flaky provider') : truth(n)
  })
  chain.mine(600)
  chain.mintLev(pool, A.gateway, A.bob, 10n * WAD)
  chain.mine(600)
  chain.takeOver(pool, A.alice, A.bob)
  chain.mine(300)
  chain.pair(pool, A.gateway, A.dave, WAD, 0n, 1_000_000n)
  chain.mine(600)
  chain.mintLev(pool, A.carol, A.carol, WAD)
  chain.mine(3000)
  return { chain, pool, reads }
}

const config = over => baseConfig({ maxRange: 100_000, gapRetries: 8, gapRetryBatch: 100, gapRetrySeconds: 0, ...over })

function indexer(chain, store, over = {}) {
  return createIndexer({ client: chain.client(), store, config: config(over), log: quiet })
}

// Everything the statistics are computed from, plus the statistics and the leaderboard themselves.
function view(store) {
  const asOf = store.block(store.cursor()).ts
  const model = buildModel({ logs: store.logs(), samples: store.samples(), factories: [A.factory], gateways: [A.gateway],
    reserveScales: store.reserveScales() })
  const stats = computeAll(model, asOf, { maxGap: 3n * HOUR })
  const board = buildLeaderboard({ model, stats, chainId: 97, asOf, asOfBlock: store.cursor(), gaps: store.gapCounts(),
    config: { factories: [A.factory], registry: A.registry, sampleSeconds: 3600 } })
  return {
    logs: json(store.logs()), samples: json(store.samples()),
    gaps: json(store.gaps().map(g => [g.pool, g.block, g.ts, g.kind, g.reason])),
    stats: json({ pools: [...stats.pools], creators: [...stats.creators] }), board: json(board),
  }
}

async function reference() {
  const { chain } = scenario()
  const store = openStore()
  const ix = indexer(chain, store)
  await ix.init(); await ix.sync()
  return { store, view: view(store) }
}

test('a filled gap gives the same store and statistics as a read that succeeded the first time', async () => {
  const ref = await reference()
  // the reference itself: one no-price gap at GRID4, the pair exit priced, samples at the boundaries
  assert.deepEqual(ref.store.gaps().map(g => [g.block, g.kind, g.reason]), [[GRID4, 'grid', 'no-price']])

  let healed = false
  const failing = new Set([OPEN, GRID2, TAKEOVER, PAIR, GRID4])
  const { chain, pool } = scenario({ fails: n => !healed && failing.has(n) })
  const store = openStore()
  const ix = indexer(chain, store)
  await ix.init(); await ix.sync()
  // first pass: five failed reads, recorded as gaps; the pair exit is unpriced; the figures differ from the reference
  assert.deepEqual(store.gaps().map(g => [g.block, g.kind, g.reason]), [[OPEN, 'open', 'read-failed'],
    [GRID2, 'grid', 'read-failed'], [TAKEOVER, 'takeover', 'read-failed'], [PAIR, 'pair', 'read-failed'], [GRID4, 'grid', 'read-failed']])
  assert.equal(store.logs().find(l => l.kind === 'pool.PairRedeemed').price, null)
  assert.notEqual(view(store).stats, ref.view.stats)
  assert.equal(store.gapCounts()[pool], 4) // a price-only gap of a pair exit is not a missing sample

  // the provider recovers: the next pass re-reads the gaps; GRID4 turns out to have no price, which stays a gap
  healed = true
  await ix.sync()
  assert.deepEqual(view(store), ref.view)
  assert.equal(store.logs().find(l => l.kind === 'pool.PairRedeemed').price, truth(PAIR).price)

  // idempotent: a further pass reads nothing more at the old gaps and changes nothing
  const before = view(store)
  await ix.sync()
  assert.deepEqual(view(store), before)
})

test('re-reads are bounded per pass and per gap, and spaced out in chain time', async () => {
  const ref = await reference()
  // per pass: at most gapRetryBatch gaps are read; a later pass continues with the rest
  {
    let healed = false
    const failing = new Set([OPEN, GRID2, TAKEOVER, PAIR, GRID4])
    const { chain, reads } = scenario({ fails: n => !healed && failing.has(n) })
    const store = openStore()
    const ix = indexer(chain, store, { gapRetryBatch: 2 })
    await ix.init(); await ix.sync()
    healed = true
    const readsAtGaps = () => [...failing].reduce((x, n) => x + (reads.get(n) ?? 0), 0)
    for (const expected of [2, 2, 1, 0]) {
      const before = readsAtGaps()
      await ix.sync()
      assert.equal(readsAtGaps() - before, expected)
    }
    assert.deepEqual(view(store), ref.view)
  }
  // per gap: a read that keeps failing is tried gapRetries more times, then left as a gap; nothing is invented
  {
    const { chain, reads } = scenario({ fails: n => n === GRID2 })
    const store = openStore()
    const ix = indexer(chain, store, { gapRetries: 3 })
    await ix.init()
    // with gapRetrySeconds 0 a gap is due at once, so the first pass already re-reads it after its range
    for (let i = 0; i < 7; i++) await ix.sync()
    assert.equal(reads.get(GRID2), baseConfig().retry.attempts + 3) // the in-range read with its retries, then 3
    const g = store.gaps().find(x => x.block === GRID2)
    assert.deepEqual([g.reason, g.attempts], ['read-failed', 3])
    assert.ok(!store.samples().some(s => s.block === GRID2))
  }
  // spacing: a gap is first re-read gapRetrySeconds after it was recorded, then after doubling intervals
  {
    const { chain, reads } = scenario({ fails: n => n === GRID2 })
    const store = openStore()
    const ix = indexer(chain, store, { gapRetrySeconds: 3600 })
    await ix.init(); await ix.sync()
    const count = () => reads.get(GRID2)
    const first = count()
    await ix.sync(); assert.equal(count(), first) // no chain time has passed
    chain.mine(1200); await ix.sync(); assert.equal(count(), first + 1) // one hour later
    chain.mine(1200); await ix.sync(); assert.equal(count(), first + 1) // next only two hours after that one
    chain.mine(1200); await ix.sync(); assert.equal(count(), first + 2)
  }
  // the interval stops doubling at 30 days, so many attempts never overflow the stored time
  {
    const { chain } = scenario({ fails: n => n === GRID2 })
    const store = openStore()
    const ix = indexer(chain, store, { gapRetries: 100, gapRetrySeconds: 30 * 86_400 })
    await ix.init(); await ix.sync()
    const now = store.block(store.cursor()).ts
    store.db.prepare('UPDATE gaps SET attempts = 90, retry_at = 0').run()
    await ix.sync()
    const g = store.gaps().find(x => x.block === GRID2)
    assert.deepEqual([g.attempts, g.retryAt], [91, now + 30n * 86_400n])
  }
})

test('a reorg while gaps are re-read commits nothing; the next pass recovers and matches a fresh run', async () => {
  let healed = false, reorged = false
  const failing = new Set([OPEN, GRID2, TAKEOVER, PAIR, GRID4])
  let chain
  const s = scenario({
    fails: n => !healed && failing.has(n),
    onRead: () => {
      if (!healed || reorged) return
      reorged = true
      // replace everything from block 2500 (the pair exit and later) with a fork without those events
      chain.reorgFrom(2500n, 'fork')
    },
  })
  chain = s.chain
  const store = openStore()
  const ix = indexer(chain, store)
  await ix.init(); await ix.sync()
  const gapsBefore = json(store.gaps())
  const samplesBefore = json(store.samples())
  healed = true
  await assert.rejects(ix.sync(), ReorgError)
  assert.equal(json(store.gaps()), gapsBefore) // nothing from the interrupted re-read was committed
  assert.equal(json(store.samples()), samplesBefore)
  await ix.sync() // rolls back to the common ancestor, replays the fork, fills the gaps that remain below it
  assert.ok(!store.gaps().some(g => g.block >= 2500n && g.reason === 'read-failed'))

  const fresh = openStore()
  const f = indexer(chain, fresh)
  await f.init(); await f.sync()
  assert.deepEqual(view(store), view(fresh))
})

test('a gap recorded above a reorg point is discarded with the blocks it belongs to', async () => {
  const { chain } = scenario({ fails: n => n === GRID4 })
  const store = openStore()
  const ix = indexer(chain, store)
  await ix.init(); await ix.sync()
  assert.ok(store.gaps().some(g => g.block === GRID4))
  chain.reorgFrom(4000n, 'fork')
  await ix.sync()
  const fresh = openStore()
  const f = indexer(chain, fresh)
  await f.init(); await f.sync()
  assert.deepEqual(view(store), view(fresh))
})

test('gap re-read settings: defaults and bounds', () => {
  const env = over => ({ INDEXER_CHAIN_ID: '97', INDEXER_RPC: 'https://rpc.invalid/key-SECRET', INDEXER_REGISTRY: A.registry,
    INDEXER_FACTORY: A.factory, INDEXER_START_BLOCK: '100', ...over })
  const c = readConfig(env())
  assert.deepEqual([c.gapRetries, c.gapRetryBatch, c.gapRetrySeconds], [8, 100, 60])
  assert.equal(readConfig(env({ INDEXER_GAP_RETRIES: '0' })).gapRetries, 0) // 0 turns re-reads off
  assert.throws(() => readConfig(env({ INDEXER_GAP_RETRIES: '101' })), /INDEXER_GAP_RETRIES/)
  assert.throws(() => readConfig(env({ INDEXER_GAP_BATCH: '0' })), /INDEXER_GAP_BATCH/)
  assert.throws(() => readConfig(env({ INDEXER_GAP_BATCH: '10001' })), /INDEXER_GAP_BATCH/)
  assert.throws(() => readConfig(env({ INDEXER_GAP_RETRY_SECONDS: '-1' })), /INDEXER_GAP_RETRY_SECONDS/)
})
