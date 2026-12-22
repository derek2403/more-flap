// Independent review: simulation mode never signs, over several passes, with every task due (rebalance, drip and a
// tax-processor cycle), and keeps nothing in flight.
import test from 'node:test'
import assert from 'node:assert/strict'
import { createKeeper } from './keeper.mjs'

const addr = n => '0x' + n.toString(16).padStart(40, '0')
const REGISTRY = addr(0xa1), LENS = addr(0xa2), VAULT = addr(0xa3), POOL = addr(0x1000)

test('simulation mode never reaches a signing method, whatever is due', async () => {
  const now = 1_000_000n
  const signing = []
  const trap = name => async () => { signing.push(name); throw new Error('must not be called') }
  const client = {
    getChainId: async () => 97,
    getBlock: async () => ({ number: 7n, timestamp: now }),
    readContract: async ({ functionName }) => ({
      marketCount: 1n, poolAt: POOL, marketClosing: false, registry: REGISTRY, token: addr(0xa4), taxProcessor: addr(0xa5),
      marketAddress: VAULT, marketQuoteBalance: 10n ** 16n, unsplitBnb: 0n, unbookedBnb: 0n,
      marketView: { leverage: 195n, effBand: { buy: 160n, target: 175n, sell: 190n }, rebalanceable: true, price: 1n,
        zone: 2, settled: false, totalStaked: 10n ** 18n },
      rewardInfo: { reserve: 1000n, rate: 1n, start: 1n, end: now + 86_400n, lastDrip: now - 3_700n, markets: [POOL],
        weightsBps: [10000], releasable: 1n },
    })[functionName],
    simulateContract: async call => ({ request: call, result: call.functionName === 'rebalance' ? [195n, 175n] : undefined }),
    estimateContractGas: async () => 100_000n,
    getGasPrice: async () => 1n,
    writeContract: trap('writeContract'), sendTransaction: trap('sendTransaction'),
    sendRawTransaction: trap('sendRawTransaction'), signTransaction: trap('signTransaction'),
    getTransactionReceipt: trap('getTransactionReceipt'), getTransaction: trap('getTransaction'),
  }
  const lines = []
  const log = Object.fromEntries(['info', 'warn', 'error'].map(k => [k, (...a) => lines.push(a.map(String).join(' '))]))
  const k = createKeeper({ client, wallet: null, account: addr(0), chainId: 97, registry: { address: REGISTRY, abi: [] },
    lens: { address: LENS, abi: [] }, vault: { address: VAULT, abi: [] }, poolAbi: [], role: 'primary', maxPrice: 5n,
    gasCap: 4_000_000n, concurrency: 4, txTimeout: 180n, log, clock: () => Number(now) * 1000 })
  for (let i = 0; i < 3; i++) await k.scan()
  assert.deepEqual(signing, [])
  for (const op of ['rebalance', 'drip', 'cycle']) assert.equal(lines.filter(l => l.startsWith(op + ' ') && l.endsWith('simulated')).length, 3, op)
  assert.ok(lines.filter(l => l.startsWith('heartbeat')).every(l => l.includes('simulation') && l.includes('in-flight 0')))
})
