// Builds stored-format logs and samples for the pure model and metrics tests (synthetic data, tests only).
import { A, WAD, addr, poolAddr } from './fakechain.mjs'

export const DAY = 86_400n
export const T = 1_700_000_000n // start of the synthetic history
const blockAt = ts => (ts - T) / 3n + 10n

export function history() {
  const logs = [], samples = []
  let seq = 0
  const ev = (ts, address, kind, args, price) => logs.push({ block: blockAt(ts), index: seq++, ts, address, kind, args, price })
  const h = {
    logs, samples,
    open(i, creator, ts) {
      const pool = poolAddr(i)
      ev(ts, A.registry, 'registry.MarketCreated', { index: BigInt(i), stock: A.stock, creator: A.factory, tier: 2, pool, label: `TST R${i}` })
      ev(ts, pool, 'pool.Bound', { leverageMinter: addr(0), operator: A.gateway })
      ev(ts, A.factory, 'factory.MarketCreated', { pool, stock: A.stock, tier: 2, creator, stake: WAD })
      return pool
    },
    takeOver: (pool, oldCreator, newCreator, ts) => ev(ts, A.factory, 'factory.TakenOver', { pool, oldCreator, newCreator, stake: WAD }),
    close: (pool, reason, ts) => ev(ts, A.factory, 'factory.CloseStarted', { pool, reason, by: A.bob, settleAfter: ts + DAY }),
    settle: (pool, creator, ts) => ev(ts, A.factory, 'factory.Settled', { pool, creator, stakeReturned: WAD, priceOverride: 0n }),
    mint: (pool, caller, to, usd, ts) => ev(ts, pool, 'pool.LeverageMinted', { caller, to, stockIn: usd / 100n, fee: 0n, xOut: 0n, price: 100n * WAD }),
    redeemDollar: (pool, account, sIn, ts) => ev(ts, pool, 'pool.DollarRedeemed', { account, to: account, sIn, stockOut: 0n, reserveOut: 0n, price: 100n * WAD }),
    mintDollar: (pool, payer, to, stockIn, ts) => ev(ts, pool, 'pool.DollarMinted', { payer, to, stockIn, sOut: 0n, price: 100n * WAD, staked: true }),
    pair: (pool, caller, dollarFrom, stockOut, fee, reserveOut, ts, price) => ev(ts, pool, 'pool.PairRedeemed', { caller, dollarFrom, to: dollarFrom, xIn: WAD, sIn: WAD, stockOut, reserveOut, fee }, price),
    sample(pool, ts, nav, value = 1_000n * WAD, kind = 'grid') { samples.push({ pool, block: blockAt(ts), ts, kind, nav, value, price: 100n * WAD }) },
    // NAVs given as numbers (1.25 = 1.25 WAD) every `step` seconds from `from`.
    path(pool, from, step, navs, value) { navs.forEach((n, i) => h.sample(pool, from + BigInt(i) * step, BigInt(Math.round(n * 1e6)) * 10n ** 12n, value)) },
    sorted() { logs.sort((a, b) => a.block === b.block ? a.index - b.index : a.block < b.block ? -1 : 1); return h },
  }
  return h
}
