import test from 'node:test'
import assert from 'node:assert/strict'
import { NO_DRAWDOWN, NO_RETURN, WINDOWS, creatorStats, marketReturn, maxDrawdown, poolStats, returnBps, survival } from '../src/metrics.mjs'
import { buildModel, tradeOf } from '../src/model.mjs'
import { buildLeaderboard, computeAll } from '../src/leaderboard.mjs'
import { A, WAD, addr, poolAddr } from '../testkit/fakechain.mjs'
import { DAY, T, history } from '../testkit/history.mjs'

const HOUR = 3600n
const opts = { maxGap: 3n * HOUR }
const model = h => buildModel({ logs: h.sorted().logs, samples: h.samples, factories: [A.factory], gateways: [A.gateway] })
const usd = n => BigInt(n) * WAD

test('return and drawdown arithmetic', () => {
  assert.equal(returnBps(100n, 125n), 2500)
  assert.equal(returnBps(100n, 99n), -100)
  assert.equal(returnBps(3n, 2n), -3333) // truncated toward zero
  assert.equal(returnBps(3n, 4n), 3333)
  assert.equal(returnBps(0n, 5n), NO_RETURN)
  assert.equal(returnBps(1n, 10n ** 30n), 2 ** 31 - 1) // clamped, never the sentinel
  const s = navs => navs.map(nav => ({ nav: BigInt(nav) }))
  assert.equal(maxDrawdown(s([100, 120, 90, 130, 65])), 5000)
  assert.equal(maxDrawdown(s([100, 110, 120])), 0)
  assert.equal(maxDrawdown(s([100])), 0)
  assert.equal(maxDrawdown(s([0, 0])), 0)
  assert.equal(maxDrawdown([]), NO_DRAWDOWN)
})

test('window returns: available windows, the first-sample rule, exact boundaries and missing samples', () => {
  const h = history()
  const pool = h.open(1, A.alice, T)
  h.path(pool, T, DAY, [1.0, 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0])
  const m = model(h).markets[0]
  const at = T + 10n * DAY
  assert.equal(marketReturn(m, WINDOWS.d7, at, opts.maxGap), 5384) // 2.0 / 1.3 - 1
  assert.equal(marketReturn(m, WINDOWS.d30, at, opts.maxGap), NO_RETURN) // first sample after the window start
  assert.equal(marketReturn(m, 'all', at, opts.maxGap), 10000)
  assert.equal(marketReturn(m, WINDOWS.d7, T + 7n * DAY, opts.maxGap), 7000) // window starts exactly at the first sample
  assert.equal(marketReturn(m, WINDOWS.d7, T + 7n * DAY - 1n, opts.maxGap), NO_RETURN) // one second earlier: unavailable
  assert.equal(marketReturn(m, WINDOWS.d7, at + 4n * HOUR, opts.maxGap), NO_RETURN) // no recent sample: stale
  assert.equal(marketReturn(m, WINDOWS.d7, at + 2n * HOUR, opts.maxGap), 5384 - 0) // within the gap limit: last value holds
  // a hole around the window start
  const g = history()
  const p2 = g.open(2, A.alice, T)
  g.sample(p2, T, WAD); g.sample(p2, T + 12n * HOUR, WAD); g.sample(p2, T + 8n * DAY, 2n * WAD)
  assert.equal(marketReturn(model(g).markets[0], WINDOWS.d7, T + 8n * DAY, opts.maxGap), NO_RETURN)
  assert.equal(marketReturn(model(g).markets[0], 'all', T + 8n * DAY, opts.maxGap), 10000)
  // a zero NAV at the start
  const z = history()
  const p3 = z.open(3, A.alice, T)
  z.sample(p3, T, 0n); z.sample(p3, T + DAY, WAD)
  assert.equal(marketReturn(model(z).markets[0], 'all', T + DAY, opts.maxGap), NO_RETURN)
})

test('settled markets: returns end at settlement and stay in lifetime figures', () => {
  const h = history()
  const pool = h.open(1, A.alice, T)
  h.path(pool, T, DAY, [1.0, 1.1, 1.2, 1.3, 1.4])
  h.mint(pool, A.gateway, A.carol, usd(1000), T + DAY)
  h.close(pool, 1, T + 3n * DAY)
  h.settle(pool, A.alice, T + 4n * DAY)
  const asOf = T + 20n * DAY
  const md = model(h)
  const m = md.markets[0]
  assert.equal(m.state, 'settled')
  const s = poolStats(m, asOf, opts)
  assert.equal(s.return7d, NO_RETURN) // settled before the window began
  assert.equal(s.returnAll, 4000)
  assert.equal(s.settledAt, T + 4n * DAY)
  assert.equal(s.volumeUsd, usd(1000))
  assert.equal(s.traders, 1)
  const c = creatorStats(A.alice, md.markets, asOf, opts)
  assert.equal(c.created, 1)
  assert.equal(c.live, 0)
  assert.equal(c.returnAll, 4000)
  assert.equal(c.volumeUsd, usd(1000))
  assert.deepEqual([c.survivalEligible, c.survived], [1, 0]) // settled after 4 days
})

test('survival rule', () => {
  const m = (settledDays, reason, state = settledDays === null ? 'live' : 'settled') =>
    ({ openedAt: 0n, settledAt: settledDays === null ? null : BigInt(settledDays) * DAY, closeReason: reason, state })
  const at = days => BigInt(days) * DAY
  assert.deepEqual(survival(m(null, null), at(29)), { eligible: false, survived: false })
  assert.deepEqual(survival(m(null, null), at(30)), { eligible: true, survived: true })
  assert.deepEqual(survival(m(null, 'Inactive', 'closing'), at(40)), { eligible: true, survived: true }) // still live
  assert.deepEqual(survival(m(90, 'Creator'), at(200)), { eligible: true, survived: true })
  assert.deepEqual(survival(m(89, 'Creator'), at(200)), { eligible: true, survived: false })
  assert.deepEqual(survival(m(5, 'Creator'), at(6)), { eligible: true, survived: false }) // settled: eligible at any age
  for (const cause of ['Inactive', 'Broken', 'Emergency']) assert.deepEqual(survival(m(120, cause), at(200)), { eligible: true, survived: false })
})

test('takeover mid-window: tenure attribution, original creator and operator kept apart', () => {
  const h = history()
  const pool = h.open(1, A.alice, T)
  const navs = []
  for (let d = 0; d <= 20; d++) navs.push(d <= 10 ? 1 + 0.02 * d : 1.2 - 0.03 * (d - 10))
  h.path(pool, T, DAY, navs)
  h.mint(pool, A.gateway, A.carol, usd(1000), T + 5n * DAY)
  h.mint(pool, A.alice, A.alice, usd(500), T + 6n * DAY) // the operator trading: volume, not a trader
  h.close(pool, 2, T + 8n * DAY)
  h.takeOver(pool, A.alice, A.bob, T + 10n * DAY)
  h.mint(pool, A.gateway, A.alice, usd(200), T + 15n * DAY) // alice is now an ordinary trader
  h.mint(pool, A.gateway, A.bob, usd(300), T + 16n * DAY) // through the gateway, still the operator
  h.redeemDollar(pool, A.dave, usd(100), T + 18n * DAY)
  const asOf = T + 20n * DAY
  const md = model(h)
  const m = md.markets[0]
  assert.equal(m.state, 'live')
  assert.equal(m.closeReason, null) // the takeover cleared the close
  const p = poolStats(m, asOf, opts)
  assert.equal(p.originalCreator, A.alice)
  assert.equal(p.traders, 3) // carol, alice (after the takeover), dave
  assert.equal(p.volumeUsd, usd(2100))
  assert.equal(p.maxDrawdownBps, 2500)
  assert.equal(p.return30d, NO_RETURN)

  const a = creatorStats(A.alice, md.markets, asOf, opts)
  const b = creatorStats(A.bob, md.markets, asOf, opts)
  assert.deepEqual([a.created, a.operated, a.live], [1, 1, 0])
  assert.deepEqual([b.created, b.operated, b.live], [0, 1, 1])
  assert.equal(a.returnAll, 2000) // 1.0 -> 1.2 during alice's tenure
  assert.equal(b.returnAll, -2500) // 1.2 -> 0.9 during bob's
  assert.equal(a.return30d, NO_RETURN) // the window starts before alice's tenure began
  assert.equal(a.return7d, NO_RETURN) // no overlap: alice's tenure ended before the window
  assert.equal(b.return7d, -1891) // 0.9 / 1.11 - 1, truncated
  assert.equal(a.maxDrawdownBps, 0)
  assert.equal(b.maxDrawdownBps, 2500)
  assert.deepEqual([a.traders, a.volumeUsd], [1, usd(1500)])
  assert.deepEqual([b.traders, b.volumeUsd], [2, usd(600)])
})

test('creator return weights markets by their time-averaged value', () => {
  const h = history()
  const p1 = h.open(1, A.alice, T), p2 = h.open(2, A.alice, T)
  h.sample(p1, T, WAD, usd(1000)); h.sample(p1, T + DAY, 11n * WAD / 10n, usd(1000))
  h.sample(p2, T, WAD, usd(3000)); h.sample(p2, T + DAY, 9n * WAD / 10n, usd(3000))
  assert.equal(creatorStats(A.alice, model(h).markets, T + DAY, opts).returnAll, -500)

  const g = history()
  const q1 = g.open(1, A.alice, T), q2 = g.open(2, A.alice, T)
  g.sample(q1, T, WAD, usd(1000)); g.sample(q1, T + 12n * HOUR, 105n * WAD / 100n, usd(3000)); g.sample(q1, T + DAY, 11n * WAD / 10n, usd(3000))
  g.sample(q2, T, WAD, usd(2000)); g.sample(q2, T + DAY, 9n * WAD / 10n, usd(2000))
  assert.equal(creatorStats(A.alice, model(g).markets, T + DAY, opts).returnAll, 0) // 2,000 average vs 2,000
})

test('trader identity: the gateway resolves to the account it acted for', () => {
  const ops = new Set([A.gateway])
  const l = (kind, args, price) => ({ kind, args, price })
  assert.equal(tradeOf(l('pool.LeverageMinted', { caller: A.gateway, to: A.alice, stockIn: WAD, price: WAD }), ops).trader, A.alice)
  assert.equal(tradeOf(l('pool.LeverageMinted', { caller: A.carol, to: A.dave, stockIn: WAD, price: WAD }), ops).trader, A.carol)
  assert.equal(tradeOf(l('pool.LeverageRedeemed', { caller: A.gateway, to: A.bob, grossUsd: 7n }), ops).usd, 7n)
  assert.equal(tradeOf(l('pool.DollarMinted', { payer: A.gateway, to: A.bob, stockIn: 2n * WAD, price: 3n * WAD }), ops).usd, 6n * WAD)
  assert.equal(tradeOf(l('pool.DollarRedeemed', { account: A.alice, to: A.alice, sIn: 5n }), ops).trader, A.alice)
  const pair = tradeOf(l('pool.PairRedeemed', { caller: A.gateway, dollarFrom: A.carol, stockOut: 2n * WAD, fee: WAD / 100n, reserveOut: 5_000_000n }, 100n * WAD), ops, 10n ** 12n)
  assert.deepEqual(pair, { trader: A.carol, usd: 206n * WAD }) // (2 + 0.01) x $100 + 5 USDC
  assert.equal(tradeOf(l('pool.PairRedeemed', { caller: A.carol, dollarFrom: A.carol, stockOut: WAD, fee: 0n, reserveOut: 0n }, null), ops, 1n).usd, null)
  assert.equal(tradeOf(l('pool.Seeded', {}), ops), null) // the opening deposit is not volume
  // a pool bound to another operator: that operator is resolved too, and never counted itself
  const h = history()
  const pool = h.open(1, A.alice, T)
  h.logs.find(x => x.kind === 'pool.Bound').args.operator = A.dave
  h.mint(pool, A.dave, A.carol, usd(10), T + 1n)
  h.redeemDollar(pool, A.dave, usd(10), T + 2n)
  const t = model(h).markets[0].trades
  assert.deepEqual(t.map(x => [x.trader, x.counts]), [[A.carol, true], [A.dave, false]])
})

test('30-day figures', () => {
  const h = history()
  const pool = h.open(1, A.alice, T)
  h.mint(pool, A.gateway, A.bob, usd(100), T + 5n * DAY)
  h.mint(pool, A.gateway, A.carol, usd(40), T + 20n * DAY)
  const s = poolStats(model(h).markets[0], T + 45n * DAY, opts)
  assert.deepEqual([s.traders, s.traders30d, s.volumeUsd, s.volume30dUsd], [2, 1, usd(140), usd(40)])
})

test('empty history is unavailable, never zero', () => {
  const h = history()
  h.open(1, A.alice, T)
  const md = model(h)
  const s = poolStats(md.markets[0], T + DAY, opts)
  assert.deepEqual([s.firstSampleAt, s.samples, s.maxDrawdownBps, s.returnAll, s.return7d, s.volumeUsd], [0n, 0, NO_DRAWDOWN, NO_RETURN, NO_RETURN, 0n])
  const c = creatorStats(A.alice, md.markets, T + DAY, opts)
  assert.deepEqual([c.returnAll, c.return30d, c.maxDrawdownBps], [NO_RETURN, NO_RETURN, NO_DRAWDOWN])
  const board = buildLeaderboard({ model: md, stats: computeAll(md, T + DAY, opts), chainId: 97, asOf: T + DAY, asOfBlock: 1n,
    config: { factories: [A.factory], registry: A.registry, sampleSeconds: 3600 } })
  assert.deepEqual(board.pools[0].returnsBps, { d7: null, d30: null, d90: null, d365: null, all: null })
  assert.equal(board.pools[0].maxDrawdownBps, null)
  assert.equal(board.creators[0].survivalBps, null)
  assert.equal(board.source, 'indexed')
})

test('more than 50 markets, and markets outside the factory', () => {
  const h = history()
  const owners = [A.alice, A.bob, A.carol]
  for (let i = 0; i < 60; i++) {
    const pool = h.open(i, owners[i % 6 === 0 ? 2 : i % 2], T + BigInt(i))
    h.sample(pool, T + BigInt(i), WAD)
    h.mint(pool, A.gateway, addr(0xf000 + i), usd(1), T + DAY)
  }
  // a registry market by another creator, and a factory event from an unconfigured factory
  h.logs.push({ block: 1n, index: 9999, ts: T, address: A.registry, kind: 'registry.MarketCreated', args: { index: 99n, creator: A.dave, pool: poolAddr(999), label: 'X' } })
  h.logs.push({ block: 2n, index: 9998, ts: T, address: addr(0xbad), kind: 'factory.MarketCreated', args: { pool: poolAddr(998), creator: A.dave, stock: A.stock, tier: 2 } })
  const md = model(h)
  assert.equal(md.markets.length, 60)
  const stats = computeAll(md, T + 2n * DAY, opts)
  const board = buildLeaderboard({ model: md, stats, chainId: 97, asOf: T + 2n * DAY, asOfBlock: 9n,
    config: { factories: [A.factory], registry: A.registry, sampleSeconds: 3600 } })
  assert.equal(board.pools.length, 60)
  const byAccount = Object.fromEntries(board.creators.map(c => [c.account.toLowerCase(), c]))
  assert.equal(byAccount[A.carol].created, 10)
  assert.equal(byAccount[A.bob].created, 30) // odd indices
  assert.equal(byAccount[A.alice].created, 20) // even indices that are not multiples of 6
  assert.equal(byAccount[A.alice].traders, 20)
  assert.equal(Object.keys(byAccount).length, 3) // dave's markets are not attributed
  assert.equal(board.excluded.length, 1)
  assert.equal(board.excluded[0].pool.toLowerCase(), poolAddr(999))
})
