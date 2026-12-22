// Simulation parity with the keeper: the gas cap is checked in simulation too, so a dry run shows a batch that live
// mode would skip as over INDEXER_MAX_GAS, with the same log line, and nothing reaches a signer.
import test from 'node:test'
import assert from 'node:assert/strict'
import { execute, reportAll } from '../src/directory.mjs'
import { NO_DRAWDOWN, NO_RETURN } from '../src/metrics.mjs'
import { A, baseConfig, fakeChain, poolAddr } from '../testkit/fakechain.mjs'

const stat = { asOf: 100n, firstSampleAt: 0n, openedAt: 50n, settledAt: 0n, originalCreator: A.alice, samples: 0, traders: 0,
  traders30d: 0, maxDrawdownBps: NO_DRAWDOWN, return7d: NO_RETURN, return30d: NO_RETURN, return90d: NO_RETURN,
  return365d: NO_RETURN, returnAll: NO_RETURN, volumeUsd: 0n, volume30dUsd: 0n }

test('execute estimates gas and applies the cap before the simulation-only return', async () => {
  const calls = []
  const client = {
    simulateContract: async c => { calls.push('simulate'); return { request: c } },
    estimateContractGas: async () => { calls.push('estimate'); return 1_000_000n },
    getGasPrice: async () => { calls.push('gasPrice'); return 1n },
  }
  const base = { client, wallet: null, account: A.reporter, directory: A.directory, functionName: 'reportPools', args: [[], []], maxGasPrice: 0n }
  // 1.2 x 1,000,000 = 1,200,000: over a cap of 1,199,999, exactly at a cap of 1,200,000
  assert.deepEqual(await execute({ ...base, maxGas: 1_199_999n }), { outcome: 'gas limit exceeded', gas: 1_200_000n })
  assert.deepEqual(await execute({ ...base, maxGas: 1_200_000n }), { outcome: 'simulated', gas: 1_200_000n })
  assert.deepEqual(calls, ['simulate', 'estimate', 'simulate', 'estimate']) // never the gas price, never a signer
})

test('a simulated report over the gas cap is skipped and logged as in live mode', async () => {
  const chain = fakeChain({ blocks: 2 })
  // gas grows with the batch: 100,000 per entry
  chain.gas = d => 100_000n * BigInt(d.args[0].length)
  const pools = new Map(Array.from({ length: 30 }, (_, i) => [poolAddr(i), stat]))
  const lines = []
  const results = await reportAll({ client: chain.client(), wallet: null, directory: A.directory, account: A.reporter,
    stats: { pools, creators: new Map() }, asOf: 100n, config: baseConfig({ reportBatch: 25, maxGas: 2_000_000n }),
    log: (...x) => lines.push(x.join(' ')) })
  // 25 entries: 2.5M x 1.2 = 3M > 2M, skipped; 5 entries: 0.6M, simulated
  assert.deepEqual(results.map(r => [r.count, r.result]), [[25, 'gas limit exceeded'], [5, 'simulated']])
  assert.deepEqual(chain.estimates, ['reportPools', 'reportPools'])
  assert.ok(lines.includes('skip reportPools 25 gas limit exceeded 3000000 > 2000000'), lines.join('\n'))
  assert.ok(lines.includes('reportPools 5 simulated gas 600000'), lines.join('\n'))
})
