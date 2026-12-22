// Multi-pass behaviour of the scan engine against an in-memory chain (no network, no ABI encoding).
import test from 'node:test'
import assert from 'node:assert/strict'
import { createKeeper, STAKE_DUST, CYCLE_MIN_WEI, DISPATCH_BACKOFF } from './keeper.mjs'

const addr = n => '0x' + n.toString(16).padStart(40, '0')
const REGISTRY = addr(0xa1), LENS = addr(0xa2), VAULT = addr(0xa3), TOKEN = addr(0xa4), PROCESSOR = addr(0xa5)
const KEEPER = addr(0xee)
const named = (name, extra = {}) => Object.assign(new Error('fixture ' + name), { name }, extra)
const tick = () => new Promise(r => setImmediate(r))

// A view that is out of band and executable unless overridden.
const view = (o = {}) => ({ leverage: 195n, effBand: { buy: 160n, target: 175n, sell: 190n }, rebalanceable: true,
  price: 1n, zone: 2, settled: false, totalStaked: 10n ** 18n, ...o })

function world({ pools = 1, now = 1_000_000n } = {}) {
  const s = {
    now, pools: [], views: new Map(), closing: new Map(), failView: new Set(),
    vault: { registry: REGISTRY, reserve: 1000n, end: now + 86_400n * 30n, lastDrip: now - 3_700n, markets: [],
      unsplit: 0n, unbooked: 0n },
    tax: { processor: PROCESSOR, payee: VAULT, pending: 0n, dispatchFails: false, unreadable: false },
    gas: 200_000n, gasPrice: 1n,
    reads: [], sims: [], sent: [], receipts: new Map(), mempool: new Set(), active: 0, peak: 0, nonce: 0,
  }
  for (let i = 0; i < pools; i++) {
    const p = addr(0x1000 + i)
    s.pools.push(p)
    s.views.set(p, view())
    s.closing.set(p, false)
  }
  s.vault.markets = s.pools.slice(0, 1)
  const client = {
    getChainId: async () => 97,
    getBlock: async () => ({ number: 7n, timestamp: s.now }),
    readContract: async ({ address, functionName, args = [] }) => {
      s.reads.push([functionName, args[0] ?? address])
      s.active++
      s.peak = Math.max(s.peak, s.active)
      await tick()
      s.active--
      const v = s.vault
      switch (functionName) {
        case 'marketCount': return BigInt(s.pools.length)
        case 'poolAt': return s.pools[Number(args[0])]
        case 'marketView':
          if (s.failView.has(args[0])) throw named('HttpRequestError', { url: 'https://rpc.invalid/secret-token' })
          return s.views.get(args[0])
        case 'marketClosing': return s.closing.get(args[0])
        case 'registry': return v.registry
        case 'rewardInfo': return { reserve: v.reserve, rate: 1n, start: 1n, end: v.end, lastDrip: v.lastDrip,
          markets: v.markets, weightsBps: v.markets.map(() => 1n), releasable: 1n }
        case 'unsplitBnb': return v.unsplit
        case 'unbookedBnb': return v.unbooked
        case 'token': return TOKEN
        case 'taxProcessor': return s.tax.processor
        case 'marketAddress': if (s.tax.unreadable) throw named('ContractFunctionExecutionError'); return s.tax.payee
        case 'marketQuoteBalance': if (s.tax.unreadable) throw named('ContractFunctionExecutionError'); return s.tax.pending
      }
      throw new Error('unexpected read ' + functionName)
    },
    simulateContract: async call => {
      s.sims.push([call.functionName, call.address])
      if (call.functionName === 'dispatch' && s.tax.dispatchFails) {
        throw named('ContractFunctionExecutionError', { walk: () => ({ data: { errorName: 'Paused' } }) })
      }
      const result = call.functionName === 'rebalance' ? [195n, 175n] : call.functionName === 'drip' ? [1n, 1n] : undefined
      return { request: { ...call }, result }
    },
    estimateContractGas: async () => s.gas,
    getGasPrice: async () => s.gasPrice,
    getTransactionReceipt: async ({ hash }) => {
      if (!s.receipts.has(hash)) throw named('TransactionReceiptNotFoundError')
      return { status: s.receipts.get(hash), blockNumber: 8n }
    },
    getTransaction: async ({ hash }) => {
      if (!s.mempool.has(hash)) throw named('TransactionNotFoundError')
      return { hash }
    },
  }
  const wallet = {
    writeContract: async req => {
      const hash = '0x' + (++s.nonce).toString(16).padStart(64, '0')
      s.sent.push([req.functionName, req.address, hash])
      s.mempool.add(hash)
      return hash
    },
  }
  const lines = []
  const log = Object.fromEntries(['info', 'warn', 'error'].map(k => [k, (...a) => lines.push([k, a.map(String).join(' ')])]))
  const mine = (hash, status = 'success') => { s.receipts.set(hash, status); s.mempool.delete(hash) }
  return { s, client, wallet, lines, log, mine }
}

function keeper(w, o = {}) {
  return createKeeper({
    client: w.client, wallet: o.simulate ? null : w.wallet, account: KEEPER, chainId: o.chainId ?? 97,
    registry: { address: REGISTRY, abi: [] }, lens: { address: LENS, abi: [] }, vault: { address: VAULT, abi: [] },
    poolAbi: [], role: o.role ?? 'primary', maxPrice: 5n, gasCap: o.gasCap ?? 4_000_000n,
    concurrency: o.concurrency ?? 8, txTimeout: o.txTimeout ?? 180n, log: w.log,
    clock: o.clock ?? (() => Number(w.s.now) * 1000),
  })
}
const sentOps = w => w.s.sent.map(([fn]) => fn)
const viewReads = (w, p) => w.s.reads.filter(([fn, a]) => fn === 'marketView' && (!p || a === p)).length

test('markets are scanned with bounded concurrency', async () => {
  const w = world({ pools: 40 })
  for (const p of w.s.pools) w.s.views.set(p, view({ leverage: 175n, zone: 0 }))
  await keeper(w, { concurrency: 4, simulate: true }).scan()
  assert.equal(viewReads(w), 40)
  // Each market task reads its view and closing flag together, so at most 2 x 4 reads are open at once.
  assert.ok(w.s.peak <= 8, 'peak ' + w.s.peak)
  assert.ok(w.s.peak > 2, 'reads overlap, peak ' + w.s.peak)
})

test('a send does not wait for its receipt and a target in flight is not sent again', async () => {
  const w = world({ pools: 3 })
  const k = keeper(w)
  await k.scan()
  // Every eligible pool and the due drip are sent in one pass, although no receipt exists yet.
  assert.deepEqual(sentOps(w).sort(), ['drip', 'rebalance', 'rebalance', 'rebalance'])
  const reads = viewReads(w)
  await k.scan()
  assert.equal(w.s.sent.length, 4, 'nothing is re-sent while in flight')
  assert.equal(viewReads(w), reads, 'pools with a pending transaction are not even re-read')
  w.mine(w.s.sent[0][2])
  await k.scan()
  assert.ok(w.lines.some(([k, l]) => k === 'info' && l.startsWith('confirmed')))
  assert.equal(viewReads(w), reads + 1, 'a confirmed target is evaluated again')
})

test('a reverted receipt is logged as an error and frees the target', async () => {
  const w = world({ pools: 1 })
  w.s.vault.lastDrip = w.s.now
  const k = keeper(w)
  await k.scan()
  w.mine(w.s.sent[0][2], 'reverted')
  await k.scan()
  assert.ok(w.lines.some(([k, l]) => k === 'error' && l.includes('reverted') && l.includes(w.s.sent[0][2])))
  assert.equal(w.s.sent.length, 2, 'the pool is simulated and sent again on fresh state')
})

test('an unconfirmed transaction past the timeout holds new sends until it is mined or dropped', async () => {
  const w = world({ pools: 2 })
  w.s.vault.lastDrip = w.s.now
  w.s.views.set(w.s.pools[1], view({ leverage: 175n, zone: 0 }))
  const k = keeper(w, { txTimeout: 180n })
  await k.scan()
  assert.equal(w.s.sent.length, 1)
  w.s.now += 200n
  w.s.vault.lastDrip = w.s.now
  w.s.views.set(w.s.pools[1], view())
  await k.scan()
  assert.equal(w.s.sent.length, 1, 'no new send while an earlier one is stuck')
  assert.ok(w.lines.some(([k, l]) => k === 'warn' && l.startsWith('unconfirmed')))
  assert.ok(w.lines.some(([k, l]) => k === 'warn' && l.startsWith('sending held')))
  w.s.mempool.clear()
  w.s.now += 20n
  w.s.vault.lastDrip = w.s.now
  await k.scan()
  assert.ok(w.lines.some(([k, l]) => k === 'warn' && l.startsWith('dropped')))
  assert.equal(w.s.sent.length, 3, 'both pools are sent once the stuck transaction is gone')
})

test('settled markets are read once, then skipped; closing markets are still read', async () => {
  const w = world({ pools: 3 })
  const [settled, closing] = w.s.pools
  w.s.views.set(settled, view({ settled: true, rebalanceable: false }))
  w.s.closing.set(closing, true)
  const k = keeper(w, { simulate: true })
  await k.scan()
  await k.scan()
  await k.scan()
  assert.equal(viewReads(w, settled), 1)
  assert.equal(viewReads(w, closing), 3)
  assert.equal(w.s.reads.filter(([fn]) => fn === 'poolAt').length, 3, 'registry entries are read once')
  w.s.pools.push(addr(0x2000))
  w.s.views.set(addr(0x2000), view())
  w.s.closing.set(addr(0x2000), false)
  await k.scan()
  assert.equal(w.s.reads.filter(([fn]) => fn === 'poolAt').length, 4, 'only the new entry is read')
  assert.ok(!w.s.sims.some(([fn, a]) => fn === 'rebalance' && (a === settled || a === closing)))
})

test('the drip is skipped when it would move nothing', async () => {
  const cases = [
    ['no stakers', w => w.s.views.set(w.s.pools[0], view({ totalStaked: 0n })), false],
    ['dust only', w => w.s.views.set(w.s.pools[0], view({ totalStaked: STAKE_DUST - 1n })), false],
    ['all listed settled', w => w.s.views.set(w.s.pools[0], view({ settled: true })), false],
    ['no markets listed', w => { w.s.vault.markets = [] }, false],
    ['staker above dust', w => w.s.views.set(w.s.pools[0], view({ totalStaked: STAKE_DUST })), true],
    ['one of two listed has stakers', w => {
      w.s.vault.markets = w.s.pools
      w.s.views.set(w.s.pools[0], view({ totalStaked: 0n }))
    }, true],
    ['unknown market state counts as live', w => w.s.failView.add(w.s.pools[0]), true],
    ['period ended restarts the stream', w => {
      w.s.views.set(w.s.pools[0], view({ totalStaked: 0n }))
      w.s.vault.end = w.s.now
    }, true],
    ['not an hour yet', w => { w.s.vault.lastDrip = w.s.now - 3_599n }, false],
    ['empty reserve', w => { w.s.vault.reserve = 0n }, false],
  ]
  for (const [name, setup, expected] of cases) {
    const w = world({ pools: 2 })
    for (const p of w.s.pools) w.s.views.set(p, { ...w.s.views.get(p), leverage: 175n, zone: 0 })
    setup(w)
    await keeper(w, { simulate: true }).scan()
    assert.equal(w.s.sims.some(([fn]) => fn === 'drip'), expected, name)
    if (!expected && w.s.vault.reserve && w.s.vault.lastDrip + 3_600n <= w.s.now) {
      assert.ok(w.lines.some(([, l]) => l.startsWith('skip drip')), name + ' logs why')
    }
  }
})

test('a skip reason is logged when it changes, not on every pass', async () => {
  const w = world({ pools: 1 })
  w.s.views.set(w.s.pools[0], view({ totalStaked: 0n, leverage: 175n, zone: 0 }))
  const k = keeper(w, { simulate: true })
  await k.scan()
  await k.scan()
  assert.equal(w.lines.filter(([, l]) => l.startsWith('skip drip')).length, 1)
})

test('a call whose gas estimate is over the cap is skipped with a log line', async () => {
  const w = world({ pools: 1 })
  w.s.gas = 3_500_000n
  await keeper(w, { gasCap: 4_000_000n }).scan()
  assert.equal(w.s.sent.length, 0)
  assert.ok(w.lines.some(([, l]) => l.includes('over gas cap') && l.includes('4200000')))
  const w2 = world({ pools: 1 })
  w2.s.gas = 3_000_000n
  await keeper(w2, { gasCap: 4_000_000n }).scan()
  assert.equal(w2.s.sent.length, 2)
})

test('tax held by the processor triggers a cycle, which dispatches it', async () => {
  const w = world({ pools: 1 })
  w.s.vault.lastDrip = w.s.now
  w.s.tax.pending = CYCLE_MIN_WEI
  await keeper(w).scan()
  assert.ok(w.s.sims.some(([fn, a]) => fn === 'dispatch' && a === PROCESSOR), 'dispatch is simulated first')
  assert.deepEqual(w.s.sent.filter(([fn]) => fn !== 'rebalance').map(([fn, a]) => [fn, a]), [['cycle', VAULT]])
  assert.ok(!w.s.sent.some(([, a]) => a === PROCESSOR), 'the signer never calls the processor directly')
})

test('the processor is not counted when it pays elsewhere, cannot be read, or dispatch would fail', async () => {
  for (const [name, setup] of [
    ['pays another address', w => { w.s.tax.payee = addr(0xbad) }],
    ['unreadable', w => { w.s.tax.unreadable = true }],
    ['dispatch would fail', w => { w.s.tax.dispatchFails = true }],
    ['no processor', w => { w.s.tax.processor = addr(0) }],
    ['below threshold', w => { w.s.tax.pending = CYCLE_MIN_WEI / 2n; w.s.vault.unsplit = CYCLE_MIN_WEI / 2n - 1n }],
  ]) {
    const w = world({ pools: 1 })
    w.s.vault.lastDrip = w.s.now
    w.s.tax.pending = CYCLE_MIN_WEI
    setup(w)
    await keeper(w, { simulate: true }).scan()
    assert.ok(!w.s.sims.some(([fn]) => fn === 'cycle'), name)
  }
  const w = world({ pools: 1 })
  w.s.vault.lastDrip = w.s.now
  w.s.tax.dispatchFails = true
  w.s.tax.pending = CYCLE_MIN_WEI
  await keeper(w, { simulate: true }).scan()
  assert.ok(w.lines.some(([, l]) => l.startsWith('skip cycle') && l.includes('Paused')), 'logs the decoded error name')
})

test('vault BNB alone still triggers a cycle without reading the processor', async () => {
  const w = world({ pools: 1 })
  w.s.vault.lastDrip = w.s.now
  w.s.vault.unbooked = CYCLE_MIN_WEI
  await keeper(w, { simulate: true }).scan()
  assert.ok(w.s.sims.some(([fn]) => fn === 'cycle'))
  assert.ok(!w.s.reads.some(([fn]) => fn === 'marketQuoteBalance'))
})

test('a dispatch cycle that moves nothing backs off for an hour', async () => {
  const w = world({ pools: 1 })
  w.s.views.set(w.s.pools[0], view({ leverage: 175n, zone: 0 }))
  w.s.vault.lastDrip = w.s.now
  w.s.tax.pending = CYCLE_MIN_WEI
  const k = keeper(w)
  await k.scan()
  assert.deepEqual(sentOps(w), ['cycle'])
  w.mine(w.s.sent[0][2])
  w.s.vault.lastDrip = w.s.now += 20n
  await k.scan()
  assert.deepEqual(sentOps(w), ['cycle'], 'the processor still holds the same amount: no second cycle')
  assert.ok(w.lines.some(([k, l]) => k === 'warn' && l.startsWith('tax dispatch made no progress')))
  w.s.vault.lastDrip = w.s.now += DISPATCH_BACKOFF
  await k.scan()
  assert.deepEqual(sentOps(w), ['cycle', 'cycle'], 'tried again after the back-off')
  w.mine(w.s.sent[1][2])
  w.s.tax.pending = 0n
  w.s.vault.lastDrip = w.s.now += 20n
  await k.scan()
  w.s.tax.pending = CYCLE_MIN_WEI * 2n
  w.s.vault.lastDrip = w.s.now += 20n
  await k.scan()
  assert.deepEqual(sentOps(w), ['cycle', 'cycle', 'cycle'], 'progress clears the guard')
})

test('errors log the class and decoded revert name, never messages or URLs', async () => {
  const w = world({ pools: 2 })
  w.s.failView.add(w.s.pools[0])
  w.client.simulateContract = async call => {
    if (call.functionName !== 'rebalance') return { request: call, result: [1n, 1n] }
    const inner = { name: 'ContractFunctionRevertedError', data: { errorName: 'NoRebalanceRoute' } }
    throw Object.assign(new Error('call to https://rpc.invalid/secret-token failed'), {
      name: 'ContractFunctionExecutionError', walk: fn => (fn(inner) ? inner : null) })
  }
  await keeper(w).scan()
  const text = w.lines.map(([, l]) => l).join('\n')
  assert.ok(text.includes('HttpRequestError'))
  assert.ok(text.includes('ContractFunctionExecutionError NoRebalanceRoute'))
  assert.ok(!text.includes('https://') && !text.includes('secret'))
})

test('a backup still waits for 60 seconds of observed eligibility', async () => {
  const w = world({ pools: 1 })
  w.s.vault.lastDrip = w.s.now
  const k = keeper(w, { role: 'backup' })
  await k.scan()
  assert.equal(w.s.sent.length, 0)
  w.s.now += 60n
  w.s.vault.lastDrip = w.s.now
  await k.scan()
  assert.deepEqual(sentOps(w), ['rebalance'])
})

test('chain, clock and vault checks still stop a pass', async () => {
  const w = world({ pools: 1 })
  await assert.rejects(keeper(w, { chainId: 56 }).scan(), /chain mismatch/)
  await assert.rejects(keeper(w, { clock: () => (Number(w.s.now) + 500) * 1000 }).scan(), /stale RPC/)
  assert.equal(w.s.sent.length, 0, 'nothing is sent on a wrong chain or a stale node')
  w.s.vault.registry = addr(0xbad)
  await assert.rejects(keeper(w).scan(), /vault registry mismatch/)
  assert.deepEqual(sentOps(w), ['rebalance'], 'no vault operation after a registry mismatch')
})
