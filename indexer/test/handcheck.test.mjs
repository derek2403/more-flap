// Independent check of every "Statistics definitions, version 1" figure on a small synthetic history whose expected
// values were worked out by hand (the arithmetic is in the comments), not by running the code.
import test from 'node:test'
import assert from 'node:assert/strict'
import { NO_DRAWDOWN, NO_RETURN, creatorStats, poolStats } from '../src/metrics.mjs'
import { buildModel } from '../src/model.mjs'
import { buildLeaderboard, computeAll } from '../src/leaderboard.mjs'
import { A, WAD } from '../testkit/fakechain.mjs'
import { DAY, T, history } from '../testkit/history.mjs'

const HOUR = 3600n
const opts = { maxGap: 3n * HOUR }
const usd = n => BigInt(n) * WAD
const B = T + 200n * DAY // base time, so the older markets below still sit after T

function scenario() {
  const h = history()
  // P1: alice opens at B; bob takes over at B+2d. NAV 1.00, 1.20, 0.90, 1.08, 1.35 daily; value $1,000 throughout.
  const p1 = h.open(1, A.alice, B)
  h.path(p1, B, DAY, [1.0, 1.2, 0.9, 1.08, 1.35], usd(1000))
  h.mint(p1, A.gateway, A.carol, usd(1000), B + DAY) // gateway for carol: trader carol, $1,000
  h.mint(p1, A.alice, A.alice, usd(500), B + DAY + 12n * HOUR) // the operator itself: volume, not a trader
  h.takeOver(p1, A.alice, A.bob, B + 2n * DAY)
  // gateway pair exit for dave: (2 + 0.01) x $100 + 5 USDC (6 decimals, scale 1e12) = $206
  h.pair(p1, A.gateway, A.dave, 2n * WAD, WAD / 100n, 5_000_000n, B + 3n * DAY, 100n * WAD)
  h.mint(p1, A.gateway, A.bob, usd(300), B + 3n * DAY + 12n * HOUR) // bob is now the operator: not a trader
  h.mint(p1, A.gateway, A.alice, usd(200), B + 3n * DAY + 14n * HOUR) // alice is now an ordinary trader
  // P2: alice opens at B. NAV 1.00, 0.95, 0.90, 0.85, 0.80; value $3,000 for two days, then $1,000.
  const p2 = h.open(2, A.alice, B)
  h.sample(p2, B, WAD, usd(3000)); h.sample(p2, B + DAY, 95n * WAD / 100n, usd(3000))
  h.sample(p2, B + 2n * DAY, 90n * WAD / 100n, usd(1000)); h.sample(p2, B + 3n * DAY, 85n * WAD / 100n, usd(1000))
  h.sample(p2, B + 4n * DAY, 80n * WAD / 100n, usd(1000))
  // P3: alice, opened B-100d, closed by its creator, settled B-5d (95 days). No samples.
  const p3 = h.open(3, A.alice, B - 100n * DAY)
  h.close(p3, 1, B - 6n * DAY); h.settle(p3, A.alice, B - 5n * DAY)
  // P4: alice, opened B-60d, closed as inactive, settled B-10d (50 days). No samples.
  const p4 = h.open(4, A.alice, B - 60n * DAY)
  h.close(p4, 2, B - 11n * DAY); h.settle(p4, A.alice, B - 10n * DAY)
  return { h, p1, p2, p3, p4 }
}

test('hand-computed v1 statistics match the code', () => {
  const { h, p1, p2, p3 } = scenario()
  const md = buildModel({ logs: h.sorted().logs, samples: h.samples, factories: [A.factory], gateways: [A.gateway],
    reserveScales: { [p1]: 10n ** 12n } })
  const asOf = B + 4n * DAY
  const m = Object.fromEntries(md.markets.map(x => [x.pool, x]))

  const s1 = poolStats(m[p1], asOf, opts)
  assert.equal(s1.returnAll, 3500) // 1.35 / 1.00 - 1
  assert.equal(s1.return7d, NO_RETURN) // window starts B-3d, first sample at B is later
  assert.equal(s1.maxDrawdownBps, 2500) // peak 1.20, trough 0.90
  assert.deepEqual([s1.traders, s1.traders30d], [3, 3]) // carol, dave, alice (after the takeover)
  assert.equal(s1.volumeUsd, usd(2206)) // 1000 + 500 + 206 + 300 + 200
  assert.deepEqual([s1.samples, s1.firstSampleAt, s1.openedAt, s1.settledAt], [5, B, B, 0n])
  assert.equal(s1.originalCreator, A.alice)

  const s2 = poolStats(m[p2], asOf, opts)
  assert.deepEqual([s2.returnAll, s2.maxDrawdownBps, s2.traders, s2.volumeUsd], [-2000, 2000, 0, 0n])

  const s3 = poolStats(m[p3], asOf, opts)
  assert.deepEqual([s3.samples, s3.firstSampleAt, s3.returnAll, s3.maxDrawdownBps, s3.settledAt],
    [0, 0n, NO_RETURN, NO_DRAWDOWN, B - 5n * DAY])

  const a = creatorStats(A.alice, md.markets, asOf, opts)
  assert.deepEqual([a.created, a.operated, a.live], [4, 4, 1]) // P1 went to bob, P3/P4 settled
  assert.deepEqual([a.survivalEligible, a.survived], [2, 1]) // P3 survived (95 d, Creator); P4 for cause; P1/P2 too young
  assert.deepEqual([a.traders, a.volumeUsd], [1, usd(1500)]) // carol; alice's own $500 is volume only
  assert.equal(a.maxDrawdownBps, 2500) // P1 within [B, B+2d]: 1.2 -> 0.9; P2: 1.0 -> 0.8 = 2000
  // P1 tenure return -10 % with weight $1,000; P2 -20 % with time-averaged value (3000*2 + 1000*2) / 4 = $2,000.
  // (-0.1 * 1000 - 0.2 * 2000) / 3000 = -0.16667 -> -1666 bps (truncated toward zero).
  assert.equal(a.returnAll, -1666)
  assert.equal(a.return7d, -1666) // the window covers both tenures entirely
  assert.equal(a.returnMissing, 2) // P3, P4 have no samples

  const b = creatorStats(A.bob, md.markets, asOf, opts)
  assert.deepEqual([b.created, b.operated, b.live, b.survivalEligible], [0, 1, 1, 0])
  assert.deepEqual([b.traders, b.volumeUsd], [2, usd(706)]) // dave, alice; 206 + 300 + 200
  assert.equal(b.returnAll, 5000) // 0.90 at the takeover block -> 1.35
  assert.equal(b.maxDrawdownBps, 0) // 0.90, 1.08, 1.35

  const board = buildLeaderboard({ model: md, stats: computeAll(md, asOf, opts), chainId: 97, asOf, asOfBlock: 1n,
    config: { factories: [A.factory], registry: A.registry, sampleSeconds: 3600 } })
  const alice = board.creators.find(c => c.account.toLowerCase() === A.alice)
  assert.equal(alice.survivalBps, 5000)
  assert.equal(board.pools.find(p => p.pool.toLowerCase() === p1).currentOperator.toLowerCase(), A.bob)
})
