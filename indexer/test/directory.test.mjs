import test from 'node:test'
import assert from 'node:assert/strict'
import { decodeFunctionData, encodeFunctionData, zeroAddress } from 'viem'
import { directoryAbi } from '../src/abi.mjs'
import { batches, execute, prepare, reportAll, selectReports, toCreatorStruct, toPoolStruct } from '../src/directory.mjs'
import { NO_DRAWDOWN, NO_RETURN } from '../src/metrics.mjs'
import { A, WAD, baseConfig, fakeChain, poolAddr } from '../testkit/fakechain.mjs'

const poolStat = (over = {}) => ({ asOf: 100n, firstSampleAt: 0n, openedAt: 50n, settledAt: 0n, originalCreator: A.alice, samples: 0,
  traders: 0, traders30d: 0, maxDrawdownBps: NO_DRAWDOWN, return7d: NO_RETURN, return30d: NO_RETURN, return90d: NO_RETURN,
  return365d: NO_RETURN, returnAll: NO_RETURN, volumeUsd: 0n, volume30dUsd: 0n, unpricedTrades: 0, ...over })
const creatorStat = (over = {}) => ({ asOf: 100n, created: 1, operated: 1, live: 1, survivalEligible: 0, survived: 0, traders: 2,
  traders30d: 1, maxDrawdownBps: 12, return30d: -5, return90d: NO_RETURN, return365d: NO_RETURN, returnAll: 7, volumeUsd: 3n * WAD,
  volume30dUsd: WAD, returnMissing: 0, return7d: 1, ...over })

test('structs encode with the real directory ABI, sentinels included', () => {
  const data = encodeFunctionData({ abi: directoryAbi, functionName: 'reportPools', args: [[poolAddr(1)], [toPoolStruct(poolStat())]] })
  const { args } = decodeFunctionData({ abi: directoryAbi, data })
  assert.equal(args[1][0].returnAll, -(2 ** 31))
  assert.equal(args[1][0].maxDrawdownBps, 2 ** 32 - 1)
  assert.equal(args[1][0].asOf, 100n)
  const c = encodeFunctionData({ abi: directoryAbi, functionName: 'reportCreators', args: [[A.alice], [toCreatorStruct(creatorStat())]] })
  assert.equal(decodeFunctionData({ abi: directoryAbi, data: c }).args[1][0].return30d, -5)
  assert.ok(!('return7d' in toCreatorStruct(creatorStat()))) // the creator struct has no 7-day return
})

test('selects changed, stale and never-reported entries; never one older than the stored report', () => {
  const next = toPoolStruct(poolStat({ asOf: 10_000n }))
  const entries = [['a', next], ['b', next], ['c', next], ['d', next], ['e', next]]
  const stored = [
    toPoolStruct(poolStat({ asOf: 0n, openedAt: 0n, originalCreator: zeroAddress })), // never reported
    toPoolStruct(poolStat({ asOf: 9_000n })), // same figures, recent: skip
    toPoolStruct(poolStat({ asOf: 9_000n, traders: 3 })), // changed
    toPoolStruct(poolStat({ asOf: 1_000n })), // same figures but older than the refresh period
    toPoolStruct(poolStat({ asOf: 20_000n, traders: 3 })), // newer on chain (we rolled back): skip
  ]
  const { out, skipped } = selectReports('pools', entries, stored, 10_000n, 3600)
  assert.deepEqual(out.map(([k]) => k), ['a', 'c', 'd'])
  assert.deepEqual(skipped, { newer: 1, unchanged: 1 })
  assert.deepEqual(batches([1, 2, 3, 4, 5], 2), [[1, 2], [3, 4], [5]])
})

test('execution fails closed: simulation only without a wallet, caps on gas, nothing else reaches the signer', async () => {
  let sent = 0
  const wallet = { writeContract: async () => { sent++; return '0xhash' } }
  const client = {
    simulateContract: async c => ({ request: c }), getGasPrice: async () => 5n,
    estimateContractGas: async () => 1_000_000n, waitForTransactionReceipt: async () => ({ status: 'success' }),
  }
  const base = { client, account: A.reporter, directory: A.directory, functionName: 'reportPools', args: [[], []], maxGasPrice: 5n, maxGas: 8_000_000n }
  assert.equal((await execute({ ...base, wallet: null })).outcome, 'simulated')
  await assert.rejects(execute({ ...base, wallet, functionName: 'setReporter' }), /unexpected operation/)
  assert.equal((await execute({ ...base, wallet, maxGasPrice: 4n })).outcome, 'gas price too high')
  assert.equal((await execute({ ...base, wallet, maxGas: 1_100_000n })).outcome, 'gas limit exceeded') // 1.2 x estimate
  assert.equal(sent, 0)
  assert.deepEqual(await execute({ ...base, wallet }), { outcome: 'sent', hash: '0xhash', gas: 1_200_000n })
  assert.equal(sent, 1)
  client.simulateContract = async () => { throw new Error('BadReport') }
  await assert.rejects(execute({ ...base, wallet }))
  client.simulateContract = async c => ({ request: c })
  client.waitForTransactionReceipt = async () => ({ status: 'reverted' })
  await assert.rejects(execute({ ...base, wallet }), /reverted/)
})

test('prepare checks the definitions version and the reporter', async () => {
  const chain = fakeChain({ blocks: 2 })
  const client = chain.client()
  assert.equal((await prepare({ client, directory: A.directory, live: false })).toLowerCase(), A.reporter)
  assert.equal(await prepare({ client, directory: A.directory, live: false, simulateAs: A.bob }), A.bob)
  assert.equal(await prepare({ client, directory: A.directory, live: true, signer: A.reporter }), A.reporter)
  await assert.rejects(prepare({ client, directory: A.directory, live: true, signer: A.bob }), /not the directory reporter/)
  chain.directory.reporter = zeroAddress
  assert.equal(await prepare({ client, directory: A.directory, live: false }), null) // nothing to simulate as
  chain.directory.version = 2
  await assert.rejects(prepare({ client, directory: A.directory, live: false }), /other statistics definitions/)
})

test('reportAll simulates batched reports against the directory', async () => {
  const chain = fakeChain({ blocks: 2 })
  const pools = new Map(Array.from({ length: 60 }, (_, i) => [poolAddr(i), poolStat()]))
  const creators = new Map([[A.alice, creatorStat()]])
  const logs = []
  const results = await reportAll({ client: chain.client(), wallet: null, directory: A.directory, account: A.reporter,
    stats: { pools, creators }, asOf: 100n, config: baseConfig({ reportBatch: 25 }), log: (...x) => logs.push(x.join(' ')) })
  assert.deepEqual(results.map(r => [r.functionName, r.count, r.result]),
    [['reportPools', 25, 'simulated'], ['reportPools', 25, 'simulated'], ['reportPools', 10, 'simulated'], ['reportCreators', 1, 'simulated']])
  assert.equal(chain.calls.filter(c => c === 'reportPools').length, 3)
})
