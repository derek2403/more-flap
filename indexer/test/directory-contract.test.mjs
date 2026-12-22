// Every report the indexer can produce must be accepted by the real CreatorDirectory.
// 1. A pure mirror of CreatorDirectory._checkPool / _checkCreator / _checkAsOf, run over randomised histories.
// 2. End to end: the real indexer ingests a synthetic chain with the edge cases (settled in its opening block, no
//    samples, returns beyond int32, more than 100 markets and creators), and its reports are sent to the compiled
//    CreatorDirectory on a local anvil node (skipped when anvil or the Forge artifacts are missing).
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { createPublicClient, createWalletClient, http, zeroAddress } from 'viem'
import { bscTestnet } from 'viem/chains'
import { directoryAbi } from '../src/abi.mjs'
import { MAX_BATCH, reportAll, toCreatorStruct, toPoolStruct } from '../src/directory.mjs'
import { createIndexer } from '../src/ingest.mjs'
import { computeAll } from '../src/leaderboard.mjs'
import { NO_DRAWDOWN, NO_RETURN } from '../src/metrics.mjs'
import { buildModel } from '../src/model.mjs'
import { openStore } from '../src/store.mjs'
import { A, WAD, addr, baseConfig, fakeChain } from '../testkit/fakechain.mjs'
import { DAY, T, history } from '../testkit/history.mjs'

// ---------------------------------------------------------------------------------------- mirror of the contract
const U32 = 2 ** 32 - 1, I32 = 2 ** 31 - 1
const okReturn = r => Number.isInteger(r) && (r === NO_RETURN || (r >= -10_000 && r <= I32))
const okDrawdown = d => Number.isInteger(d) && (d === NO_DRAWDOWN || (d >= 0 && d <= 10_000))
const u32 = n => Number.isInteger(n) && n >= 0 && n <= U32
const u64 = n => n >= 0n && n < 2n ** 64n
const u128 = n => n >= 0n && n < 2n ** 128n
const okAsOf = (s, now) => u64(s.asOf) && s.asOf !== 0n && s.asOf <= now

export function poolReportOk(s, now) {
  return okAsOf(s, now) && [s.firstSampleAt, s.openedAt, s.settledAt].every(u64) && s.originalCreator !== zeroAddress &&
    s.openedAt !== 0n && s.openedAt <= s.asOf &&
    (s.settledAt === 0n || (s.settledAt >= s.openedAt && s.settledAt <= s.asOf)) &&
    (s.samples === 0) === (s.firstSampleAt === 0n) &&
    (s.firstSampleAt === 0n || (s.firstSampleAt >= s.openedAt && s.firstSampleAt <= s.asOf)) &&
    [s.samples, s.traders, s.traders30d].every(u32) && s.traders30d <= s.traders &&
    u128(s.volumeUsd) && u128(s.volume30dUsd) && s.volume30dUsd <= s.volumeUsd && okDrawdown(s.maxDrawdownBps) &&
    [s.return7d, s.return30d, s.return90d, s.return365d, s.returnAll].every(okReturn)
}

export function creatorReportOk(s, now) {
  return okAsOf(s, now) && [s.created, s.operated, s.live, s.survivalEligible, s.survived, s.traders, s.traders30d].every(u32) &&
    s.survived <= s.survivalEligible && s.survivalEligible <= s.created && s.created <= s.operated && s.live <= s.operated &&
    s.traders30d <= s.traders && u128(s.volumeUsd) && u128(s.volume30dUsd) && s.volume30dUsd <= s.volumeUsd &&
    okDrawdown(s.maxDrawdownBps) && [s.return30d, s.return90d, s.return365d, s.returnAll].every(okReturn)
}

// Small deterministic PRNG (mulberry32), so a failure is reproducible from its seed.
const rng = seed => () => {
  seed |= 0; seed = seed + 0x6D2B79F5 | 0
  let t = Math.imul(seed ^ seed >>> 15, 1 | seed)
  t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t
  return ((t ^ t >>> 14) >>> 0) / 4294967296
}

test('mirror: every report from 300 random histories passes the directory rules', () => {
  const people = [A.alice, A.bob, A.carol, A.dave, addr(0xe1), addr(0xe2)]
  const navs = [0n, 1n, WAD / 1000n, WAD / 2n, WAD, 2n * WAD, 10n ** 30n, 10n ** 40n]
  let checked = 0
  for (let seed = 1; seed <= 300; seed++) {
    const r = rng(seed)
    const pick = list => list[Math.floor(r() * list.length)]
    const h = history()
    const span = BigInt(1 + Math.floor(r() * 400)) * DAY
    const markets = 1 + Math.floor(r() * 6)
    let last = T
    for (let i = 0; i < markets; i++) {
      let creator = pick(people)
      const opened = T + BigInt(Math.floor(r() * Number(span)))
      const pool = h.open(i, creator, opened)
      let t = opened
      const settleInOpeningBlock = r() < 0.1
      const steps = settleInOpeningBlock ? 0 : Math.floor(r() * 40)
      if (r() < 0.8) h.sample(pool, opened, pick(navs), BigInt(Math.floor(r() * 1e6)) * WAD)
      for (let k = 0; k < steps; k++) {
        t += BigInt(1 + Math.floor(r() * 10 * 86_400))
        const what = r()
        if (what < 0.45) h.sample(pool, t, pick(navs), pick([0n, 1n, WAD, 10n ** 30n]))
        else if (what < 0.75) h.mint(pool, pick([A.gateway, ...people]), pick(people), pick([0n, 1n, 100n * WAD, 10n ** 40n]), t)
        else if (what < 0.85) h.redeemDollar(pool, pick(people), pick([1n, WAD, 10n ** 39n]), t)
        else if (what < 0.92) h.close(pool, 1 + Math.floor(r() * 4), t)
        else { const next = pick(people); h.takeOver(pool, creator, next, t); creator = next }
      }
      if (settleInOpeningBlock || r() < 0.4) h.settle(pool, creator, t)
      if (t > last) last = t
    }
    const asOf = last + BigInt(Math.floor(r() * 50 * 86_400))
    const md = buildModel({ logs: h.sorted().logs, samples: h.samples, factories: [A.factory], gateways: [A.gateway] })
    const stats = computeAll(md, asOf, { maxGap: BigInt(3600 * (1 + Math.floor(r() * 400))) })
    for (const [pool, s] of stats.pools) {
      const struct = toPoolStruct({ ...s, asOf })
      assert.ok(poolReportOk(struct, asOf), `seed ${seed} pool ${pool}: ${JSON.stringify(struct, (_, v) => typeof v === 'bigint' ? String(v) : v)}`)
      checked++
    }
    for (const [account, s] of stats.creators) {
      const struct = toCreatorStruct({ ...s, asOf })
      assert.ok(creatorReportOk(struct, asOf), `seed ${seed} creator ${account}: ${JSON.stringify(struct, (_, v) => typeof v === 'bigint' ? String(v) : v)}`)
      checked++
    }
  }
  assert.ok(checked > 1000)
})

// ---------------------------------------------------------------------------------------- the real contract
const OUT = new URL('../../contracts/out/', import.meta.url)
const artifactPath = name => new URL(`${name}.sol/${name}.json`, OUT)
const anvilBin = [process.env.ANVIL_BIN, join(homedir(), '.foundry', 'bin', 'anvil')].find(p => p && existsSync(p))
const haveArtifacts = existsSync(artifactPath('CreatorDirectory')) && existsSync(artifactPath('TimelockController'))
const skip = !anvilBin ? 'anvil not found (set ANVIL_BIN)' : !haveArtifacts ? 'build the contracts first (forge build)' : false

async function startAnvil(t) {
  const proc = spawn(anvilBin, ['--port', '0', '--host', '127.0.0.1', '--chain-id', '97', '--gas-limit', '300000000'],
    { stdio: ['ignore', 'pipe', 'ignore'] })
  t.after(() => proc.kill())
  return new Promise((resolve, reject) => {
    let buffer = ''
    const timer = setTimeout(() => reject(new Error('anvil did not start')), 20_000)
    proc.stdout.on('data', chunk => {
      buffer += chunk
      const m = buffer.match(/Listening on (127\.0\.0\.1:\d+)/)
      if (m) { clearTimeout(timer); resolve(`http://${m[1]}`) }
      if (buffer.length > 1_000_000) buffer = buffer.slice(-1000)
    })
    proc.on('exit', () => { clearTimeout(timer); reject(new Error('anvil exited')) })
  })
}

async function deployDirectory(url) {
  const transport = http(url)
  const client = createPublicClient({ chain: bscTestnet, transport })
  const [deployer, multisig, guardian, reporter] = await client.request({ method: 'eth_accounts' })
  const wallet = account => createWalletClient({ account, chain: bscTestnet, transport })
  const load = name => JSON.parse(readFileSync(artifactPath(name)))
  const deploy = async (name, args) => {
    const a = load(name)
    const hash = await wallet(deployer).deployContract({ abi: a.abi, bytecode: a.bytecode.object, args })
    return (await client.waitForTransactionReceipt({ hash })).contractAddress
  }
  const tl = await deploy('TimelockController', [86_400n, [multisig, guardian], [zeroAddress], zeroAddress])
  const directory = await deploy('CreatorDirectory', [tl, guardian, multisig])
  await client.request({ method: 'anvil_impersonateAccount', params: [tl] })
  await client.request({ method: 'anvil_setBalance', params: [tl, '0xde0b6b3a7640000'] })
  const abi = load('CreatorDirectory').abi
  await client.waitForTransactionReceipt({ hash: await wallet(tl).writeContract({ address: directory, abi, functionName: 'setReporter', args: [reporter] }) })
  return { client, directory, reporter, reporterWallet: wallet(reporter) }
}

// The real indexer over a synthetic chain with every edge case the directory rules care about.
async function indexEdgeCases() {
  const chain = fakeChain()
  chain.reserveScale = 10n ** 12n
  chain.mine(1200)
  const p1 = chain.open(1, A.alice) // ordinary market, traded and taken over
  chain.setNav(p1, n => ({ nav: WAD + BigInt(n) * 10n ** 14n, value: 10_000n * WAD, price: 100n * WAD }))
  const p2 = chain.open(2, A.alice) // settled in its opening block
  chain.settle(p2, A.alice, { collateral: 100n * WAD, reserve: 0n, dollarSupply: 0n, leverageSupply: 100n * WAD, price: 100n * WAD })
  const p3 = chain.open(3, A.carol) // never a readable price: no samples at all
  chain.setNav(p3, () => ({ nav: 0n, value: 0n, price: 0n }))
  const p4 = chain.open(4, A.dave) // NAV from 1 wei to 1e30: a return far beyond int32
  chain.setNav(p4, n => ({ nav: n < 2500n ? 1n : 10n ** 30n, value: 10n ** 22n, price: 100n * WAD }))
  const p5 = chain.open(5, A.dave) // NAV to zero: -100 % and a full drawdown
  chain.setNav(p5, n => ({ nav: n < 2500n ? WAD : 0n, value: n < 2500n ? 10n ** 22n : 0n, price: 100n * WAD }))
  for (let i = 0; i < 130; i++) chain.open(100 + i, addr(0xc0000 + (i % 120))) // more than 100 markets and creators
  chain.mine(600)
  chain.mintLev(p1, A.gateway, A.bob, 10n * WAD)
  chain.mintLev(p1, A.carol, A.carol, WAD)
  chain.mine(600)
  chain.takeOver(p1, A.alice, A.bob)
  chain.pair(p1, A.gateway, A.dave, WAD, 0n, 1_000_000n)
  chain.mine(2400)
  const store = openStore()
  const ix = createIndexer({ client: chain.client(), store, config: baseConfig({ maxRange: 1000 }), log: () => {} })
  await ix.init()
  const { asOf } = await ix.sync()
  const model = buildModel({ logs: store.logs(), samples: store.samples(), factories: [A.factory], gateways: [A.gateway],
    reserveScales: store.reserveScales() })
  return { stats: computeAll(model, asOf, { maxGap: 3n * 3600n }), asOf, pools: { p1, p2, p3, p4, p5 } }
}

test('the real CreatorDirectory accepts every report the indexer produces, edge cases included', { skip, timeout: 120_000 }, async t => {
  const url = await startAnvil(t)
  const { client, directory, reporter, reporterWallet } = await deployDirectory(url)
  const { stats, asOf, pools } = await indexEdgeCases()

  // the edge cases are really present
  const p = k => stats.pools.get(pools[k])
  assert.equal(p('p2').openedAt, p('p2').settledAt)
  assert.deepEqual([p('p3').samples, p('p3').firstSampleAt, p('p3').returnAll], [0, 0n, NO_RETURN])
  assert.equal(p('p4').returnAll, I32)
  assert.equal(stats.creators.get(A.dave).returnAll > 0, true)
  assert.deepEqual([p('p5').returnAll, p('p5').maxDrawdownBps], [-10_000, 10_000])
  assert.ok(stats.pools.size > MAX_BATCH && stats.creators.size > MAX_BATCH)
  for (const s of stats.pools.values()) assert.ok(poolReportOk(toPoolStruct({ ...s, asOf }), asOf))
  for (const s of stats.creators.values()) assert.ok(creatorReportOk(toCreatorStruct({ ...s, asOf }), asOf))

  const config = baseConfig({ reportBatch: MAX_BATCH, maxGas: 100_000_000n, maxGasPrice: 10n ** 12n })
  const run = (wallet, over = {}) => reportAll({ client, wallet, directory, account: reporter, stats, asOf,
    config: { ...config, ...over }, log: () => {} })

  // simulation first, then real transactions, in full batches of MAX_BATCH
  const simulated = await run(null)
  assert.ok(simulated.every(r => r.result === 'simulated'))
  assert.ok(simulated.some(r => r.count === MAX_BATCH))
  const sent = await run(reporterWallet)
  assert.ok(sent.every(r => /^0x[0-9a-f]{64}$/.test(r.result)), JSON.stringify(sent))

  // what is stored is exactly what was computed
  const keys = [...stats.pools.keys()]
  const stored = await client.readContract({ address: directory, abi: directoryAbi, functionName: 'poolStatsOf', args: [keys] })
  keys.forEach((k, i) => assert.deepEqual({ ...stored[i], originalCreator: stored[i].originalCreator.toLowerCase() },
    toPoolStruct({ ...stats.pools.get(k), asOf })))
  const accounts = [...stats.creators.keys()]
  const storedC = await client.readContract({ address: directory, abi: directoryAbi, functionName: 'creatorStatsOf', args: [accounts] })
  accounts.forEach((k, i) => assert.deepEqual(storedC[i], toCreatorStruct({ ...stats.creators.get(k), asOf })))
  assert.equal(await client.readContract({ address: directory, abi: directoryAbi, functionName: 'creatorCount' }), BigInt(accounts.length))

  // a second pass at the same asOf has nothing to send
  assert.deepEqual(await run(reporterWallet), [])

  // a configured batch above the contract limit is cut to MAX_BATCH instead of failing every report
  const later = asOf + 60n
  const again = await reportAll({ client, wallet: null, directory, account: reporter, stats, asOf: later,
    config: { ...config, reportBatch: MAX_BATCH + 50, refreshSeconds: 0 }, log: () => {} })
  assert.ok(again.length > 0 && again.every(r => r.result === 'simulated' && r.count <= MAX_BATCH))

  // gas of a default batch of 25 fresh entries, for the README (estimate only)
  const fresh = n => Array.from({ length: n }, (_, i) => addr(0xf00000 + i))
  const ps = toPoolStruct({ ...p('p1'), asOf })
  const cs = toCreatorStruct({ ...stats.creators.get(A.alice), asOf })
  const gasPools = await client.estimateContractGas({ address: directory, abi: directoryAbi, functionName: 'reportPools', account: reporter, args: [fresh(25), fresh(25).map(() => ps)] })
  const gasCreators = await client.estimateContractGas({ address: directory, abi: directoryAbi, functionName: 'reportCreators', account: reporter, args: [fresh(25), fresh(25).map(() => cs)] })
  t.diagnostic(`gas for 25 new entries: reportPools ${gasPools}, reportCreators ${gasCreators}`)
  assert.ok(gasPools * 12n / 10n < 8_000_000n && gasCreators * 12n / 10n < 8_000_000n) // under the default INDEXER_MAX_GAS
})
