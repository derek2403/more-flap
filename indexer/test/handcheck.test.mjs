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
  // Every window starts before alice's first tenure (B): no tenure of hers was running at the window start, so the
  // window returns are unavailable, as for a market whose first sample is later than the window start.
  assert.deepEqual([a.return7d, a.return30d, a.return90d, a.return365d], [NO_RETURN, NO_RETURN, NO_RETURN, NO_RETURN])
  assert.equal(a.returnMissing, 2) // P3, P4 have no samples

  const b = creatorStats(A.bob, md.markets, asOf, opts)
  assert.deepEqual([b.created, b.operated, b.live, b.survivalEligible], [0, 1, 1, 0])
  assert.deepEqual([b.traders, b.volumeUsd], [2, usd(706)]) // dave, alice; 206 + 300 + 200
  assert.equal(b.returnAll, 5000) // 0.90 at the takeover block -> 1.35
  assert.equal(b.return7d, NO_RETURN) // bob's tenure began at B+2d, after the 7-day window start B-3d
  assert.equal(b.maxDrawdownBps, 0) // 0.90, 1.08, 1.35

  const board = buildLeaderboard({ model: md, stats: computeAll(md, asOf, opts), chainId: 97, asOf, asOfBlock: 1n,
    config: { factories: [A.factory], registry: A.registry, sampleSeconds: 3600 } })
  const alice = board.creators.find(c => c.account.toLowerCase() === A.alice)
  assert.equal(alice.survivalBps, 5000)
  assert.equal(board.pools.find(p => p.pool.toLowerCase() === p1).currentOperator.toLowerCase(), A.bob)
})

// Creator window returns: available only when one of the creator's tenures was already running at the window start
// (with a value at that start, as for a market). Markets whose tenure begins inside the window then count from their
// first block. Every expected figure below is worked out by hand.
test('hand-computed creator window returns: the tenure must already run at the window start', () => {
  const h = history()
  // Q1: alice opens at T. NAV 1.00 + 0.05 per day (1.65 at T+13d, 2.00 at T+20d); value $1,000 throughout.
  const q1 = h.open(1, A.alice, T)
  h.path(q1, T, DAY, Array.from({ length: 21 }, (_, d) => 1 + 0.05 * d), usd(1000))
  // Q2: alice opens at T+15d. NAV 1.00 for five days, then 0.80 at T+20d; value $3,000 throughout.
  const q2 = h.open(2, A.alice, T + 15n * DAY)
  h.path(q2, T + 15n * DAY, DAY, [1.0, 1.0, 1.0, 1.0, 1.0, 0.8], usd(3000))
  // Q3: bob opens at T, but the samples around T+13d are missing (first at T+2d, next at T+20d).
  const q3 = h.open(3, A.bob, T)
  h.sample(q3, T + 2n * DAY, WAD, usd(1000)); h.sample(q3, T + 20n * DAY, 2n * WAD, usd(1000))
  // Q4: bob opens at T+15d. NAV 1.00 -> 1.10; value $1,000.
  const q4 = h.open(4, A.bob, T + 15n * DAY)
  h.path(q4, T + 15n * DAY, DAY, [1.0, 1.0, 1.0, 1.0, 1.0, 1.1], usd(1000))
  const md = buildModel({ logs: h.sorted().logs, samples: h.samples, factories: [A.factory], gateways: [A.gateway] })

  const asOf = T + 20n * DAY
  const a = creatorStats(A.alice, md.markets, asOf, opts)
  // 7 days (start T+13d): Q1 was running at the start. Q1: 2.00 / 1.65 - 1 = +21.2121 % at $1,000. Q2 counts from
  // its opening: 0.80 / 1.00 - 1 = -20 % at $3,000. (0.212121 x 1000 - 0.2 x 3000) / 4000 = -0.0969697 -> -969 bps.
  assert.equal(a.return7d, -969)
  // 30 days (start T-10d), 90, 365: neither tenure had begun at the start.
  assert.deepEqual([a.return30d, a.return90d, a.return365d], [NO_RETURN, NO_RETURN, NO_RETURN])
  // All: Q1 +100 % at $1,000, Q2 -20 % at $3,000: (1000 - 600) / 4000 = +10 % = 1000 bps.
  assert.equal(a.returnAll, 1000)

  // Exact boundary: at T+7d the 7-day window starts exactly at Q1's opening (and first sample): 1.35 / 1.00 - 1.
  assert.equal(creatorStats(A.alice, md.markets, T + 7n * DAY, opts).return7d, 3500)
  // One second earlier the window starts before the opening: unavailable.
  assert.equal(creatorStats(A.alice, md.markets, T + 7n * DAY - 1n, opts).return7d, NO_RETURN)

  // Bob's Q3 was running at T+13d but has no value there (the nearest sample is 11 days older than the 3-hour limit),
  // so his 7-day return is unavailable rather than Q4's five days alone (+10 %).
  const b = creatorStats(A.bob, md.markets, asOf, opts)
  assert.equal(b.return7d, NO_RETURN)
  // All: Q3 2.00 / 1.00 from its first sample (+100 %, $1,000), Q4 +10 % ($1,000): +55 % = 5500 bps.
  assert.equal(b.returnAll, 5500)
})
