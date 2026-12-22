import test from 'node:test'
import assert from 'node:assert/strict'
import { createIndexer, ProviderOutage, ReorgError, ConfigMismatch } from '../src/ingest.mjs'
import { buildModel } from '../src/model.mjs'
import { computeAll } from '../src/leaderboard.mjs'
import { openStore } from '../src/store.mjs'
import { A, WAD, baseConfig, fakeChain } from '../testkit/fakechain.mjs'

const HOUR = 3600n
const quiet = () => {}

// A small market history: alice opens a pool at ~1h, alice and bob trade through the gateway, carol trades directly.
function scenario(chain) {
  chain.mine(1200) // ~1 hour of 3 s blocks
  const pool = chain.open(1, A.alice)
  chain.setNav(pool, n => ({ nav: WAD + BigInt(n) * 10n ** 14n, value: 10_000n * WAD, price: 100n * WAD }))
  chain.mine(600)
  chain.mintLev(pool, A.gateway, A.bob, 10n * WAD)
  chain.mine(600)
  chain.mintLev(pool, A.carol, A.dave, 1n * WAD)
  chain.mine(2400)
  return pool
}

async function index(chain, store, over = {}) {
  const ix = createIndexer({ client: chain.client(), store, config: baseConfig(over), log: quiet })
  await ix.init()
  await ix.sync(over.sync)
  return ix
}

const snapshot = store => ({ logs: store.logs().map(l => [l.block, l.index, l.kind, l.address]), samples: store.samples().map(s => [s.pool, s.block, s.kind, s.nav]) })

test('ingests the factory, registry and pool events and samples hourly', async () => {
  const chain = fakeChain()
  const pool = scenario(chain)
  const store = openStore()
  await index(chain, store)
  assert.equal(store.cursor(), chain.head().number)
  const kinds = store.logs().map(l => l.kind)
  assert.deepEqual(kinds, ['registry.MarketCreated', 'pool.Bound', 'pool.Seeded', 'factory.MarketCreated', 'pool.LeverageMinted', 'pool.LeverageMinted'])
  const samples = store.samples()
  assert.equal(samples[0].kind, 'open')
  assert.equal(samples[0].block, store.logs()[0].block) // the opening block
  const grid = samples.filter(s => s.kind === 'grid')
  // every grid sample is the first block at or after a whole hour
  for (const s of grid) {
    assert.equal(s.ts % HOUR < 3n, true)
    assert.equal(chain.blocks[Number(s.block) - 1].ts < s.ts - s.ts % HOUR || s.ts % HOUR === 0n, true)
  }
  assert.equal(grid.length, 3) // hours 2, 3 and 4 after T0 (the pool opened after hour 1)
  const model = buildModel({ logs: store.logs(), samples, factories: [A.factory], gateways: [A.gateway] })
  const m = model.markets[0]
  assert.equal(m.pool, pool)
  assert.deepEqual(m.trades.map(t => t.trader), [A.bob, A.carol])
})

test('duplicate logs from the provider are stored once', async () => {
  const a = fakeChain(); scenario(a)
  const b = fakeChain(); scenario(b); b.duplicateLogs = true
  const sa = openStore(), sb = openStore()
  await index(a, sa); await index(b, sb)
  assert.deepEqual(snapshot(sb), snapshot(sa))
})

test('resumes from the stored cursor and ends where a single run ends', async () => {
  const chain = fakeChain(); scenario(chain)
  const one = openStore(); await index(chain, one)
  const parts = openStore()
  await index(chain, parts, { sync: { maxRanges: 3 } })
  assert.ok(parts.cursor() < chain.head().number)
  await index(chain, parts) // a new process on the same store
  assert.deepEqual(snapshot(parts), snapshot(one))
})

test('a reorg rolls back to the common ancestor and replays the new fork', async () => {
  const chain = fakeChain(); const pool = scenario(chain)
  const store = openStore()
  const ix = await index(chain, store)
  // Replace the last 3000 blocks (both trades) with a fork that has one different trade.
  chain.reorgFrom(2000n, 'fork')
  chain.mintLev(pool, A.gateway, A.dave, 5n * WAD, 100n * WAD)
  chain.mine(100)
  const back = await ix.checkReorg()
  assert.ok(back < 2000n)
  await ix.sync()
  const fresh = openStore(); await index(chain, fresh)
  assert.deepEqual(snapshot(store), snapshot(fresh))
  const traders = buildModel({ logs: store.logs(), samples: store.samples(), factories: [A.factory], gateways: [A.gateway] }).markets[0].trades.map(t => t.trader)
  assert.deepEqual(traders, [A.bob, A.dave])
})

test('a log whose block hash differs from its header aborts the range without moving the cursor', async () => {
  const chain = fakeChain(); scenario(chain)
  chain.logs[chain.logs.length - 1].blockHash = '0x' + 'ab'.repeat(32)
  const store = openStore()
  const ix = createIndexer({ client: chain.client(), store, config: baseConfig({ maxRange: 100_000 }), log: quiet })
  await ix.init()
  await assert.rejects(ix.sync(), ReorgError)
  assert.equal(store.cursor(), 0n)
  assert.equal(store.logs().length, 0)
})

test('ranges the provider refuses are split', async () => {
  const chain = fakeChain(); scenario(chain)
  const ref = openStore(); await index(chain, ref)
  chain.maxRange = 64
  const store = openStore(); await index(chain, store, { maxRange: 1000 })
  assert.deepEqual(snapshot(store), snapshot(ref))
})

test('an unreadable price is a gap, not a NAV of zero; a dead provider does not advance the cursor', async () => {
  const chain = fakeChain(); const pool = scenario(chain)
  chain.setNav(pool, n => n >= 3000n ? { nav: 0n, value: 0n, price: 0n } : { nav: WAD, value: 10_000n * WAD, price: 100n * WAD })
  const store = openStore(); await index(chain, store)
  assert.ok(store.samples().every(s => s.nav === WAD))
  assert.ok(store.gapCounts()[pool] >= 1)

  const dead = fakeChain(); scenario(dead); dead.failCalls = true
  const s2 = openStore()
  const ix = createIndexer({ client: dead.client(), store: s2, config: baseConfig({ maxRange: 100_000 }), log: quiet })
  await ix.init()
  await assert.rejects(ix.sync(), ProviderOutage)
  assert.equal(s2.cursor(), 0n)
})

test('refuses another chain or a store built for another deployment', async () => {
  const chain = fakeChain({ chainId: 56 }); chain.mine(10)
  const store = openStore()
  await assert.rejects(createIndexer({ client: chain.client(), store, config: baseConfig(), log: quiet }).init(), ConfigMismatch)
  const ok = fakeChain(); ok.mine(10)
  await createIndexer({ client: ok.client(), store, config: baseConfig(), log: quiet }).init()
  await assert.rejects(createIndexer({ client: ok.client(), store, config: baseConfig({ startBlock: 5n }), log: quiet }).init(), ConfigMismatch)
})

test('settlement adds a final sample from the pool event and stops sampling', async () => {
  const chain = fakeChain(); const pool = scenario(chain)
  chain.settle(pool, A.alice, { collateral: 200n * WAD, reserve: 0n, dollarSupply: 10_000n * WAD, leverageSupply: 100n * WAD, price: 100n * WAD })
  const settledAt = chain.head().number
  chain.mine(3000)
  const store = openStore(); await index(chain, store)
  const samples = store.samples().filter(s => s.pool === pool)
  const last = samples[samples.length - 1]
  assert.equal(last.kind, 'settle')
  assert.equal(last.block, settledAt)
  assert.equal(last.value, 20_000n * WAD)
  assert.equal(last.nav, 100n * WAD) // (20,000 - 10,000) / 100
  const stats = computeAll(buildModel({ logs: store.logs(), samples: store.samples(), factories: [A.factory], gateways: [A.gateway] }), chain.head().ts, { maxGap: 3n * HOUR })
  assert.equal(stats.pools.get(pool).settledAt, chain.blocks[Number(settledAt)].ts)
})

test('a reorg below the cursor during a pass is caught before the next range commits', async () => {
  const chain = fakeChain(); const pool = scenario(chain)
  const store = openStore()
  const ix = createIndexer({ client: chain.client(), store, config: baseConfig({ maxRange: 500 }), log: quiet })
  await ix.init()
  // After a few ranges have committed, replace blocks from 1500 on (both trades) with a fork that has another trade.
  chain.onLogs = n => {
    if (n !== 13) return
    chain.onLogs = null
    chain.reorgFrom(1500n, 'fork')
    chain.mintLev(pool, A.gateway, A.dave, 5n * WAD, 100n * WAD)
  }
  await assert.rejects(ix.sync(), ReorgError)
  assert.ok(store.cursor() >= 1500n) // ranges on the old fork had committed
  await ix.sync() // the next pass finds the common ancestor and replays
  const fresh = openStore(); await index(chain, fresh)
  assert.deepEqual(snapshot(store), snapshot(fresh))
})

test('a reorg to a shorter chain below the cursor is recovered', async () => {
  const chain = fakeChain(); scenario(chain)
  const store = openStore()
  const ix = await index(chain, store)
  chain.reorgFrom(2000n, 'short', 500) // the new head is far below the stored cursor
  await ix.sync()
  assert.equal(store.cursor(), chain.head().number)
  const fresh = openStore(); await index(chain, fresh)
  assert.deepEqual(snapshot(store), snapshot(fresh))
})
