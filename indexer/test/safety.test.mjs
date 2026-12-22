import test from 'node:test'
import assert from 'node:assert/strict'
import { readConfig } from '../src/config.mjs'
import { openStore, encode, decode } from '../src/store.mjs'
import { safeErrorName, withRetry } from '../src/util.mjs'
import { A } from '../testkit/fakechain.mjs'

const KEY = '0x' + '11'.repeat(32) // a throwaway test value, not a real key
const env = over => ({ INDEXER_CHAIN_ID: '97', INDEXER_RPC: 'https://rpc.invalid/key-SECRET', INDEXER_REGISTRY: A.registry,
  INDEXER_FACTORY: A.factory, INDEXER_START_BLOCK: '100', ...over })

test('configuration: simulation by default, live needs directory, key and gas cap', () => {
  const c = readConfig(env())
  assert.equal(c.live, false)
  assert.equal(c.maxGap, 3n * 3600n)
  assert.throws(() => readConfig(env({ INDEXER_LIVE: 'yes' })), /INDEXER_DIRECTORY/)
  assert.throws(() => readConfig(env({ INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory })), /INDEXER_MAX_GAS_WEI/)
  assert.throws(() => readConfig(env({ INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory, INDEXER_MAX_GAS_WEI: '1' })), /INDEXER_KEY/)
  assert.equal(readConfig(env({ INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory, INDEXER_MAX_GAS_WEI: '1', INDEXER_KEY: KEY })).live, true)
  assert.throws(() => readConfig(env({ INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory, INDEXER_MAX_GAS_WEI: '1', INDEXER_KEY: KEY }), ['--once']), /simulation/)
  assert.equal(readConfig(env({ INDEXER_LIVE: 'true' })).live, false) // only the exact word enables sending
  assert.throws(() => readConfig(env({ INDEXER_CHAIN_ID: '1' })), /56 or 97/)
  assert.throws(() => readConfig(env({ INDEXER_START_BLOCK: '' })), /START_BLOCK/)
  // configuration errors never echo the RPC URL or the key
  for (const bad of [{ INDEXER_LIVE: 'yes' }, { INDEXER_START_BLOCK: 'x' }, { INDEXER_KEY: 'nope', INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory, INDEXER_MAX_GAS_WEI: '1' }]) {
    try { readConfig(env(bad)) } catch (e) { assert.ok(!/SECRET|nope/.test(e.message)) }
  }
})

test('error names never carry provider messages', () => {
  const leak = Object.assign(new Error('request to https://rpc.invalid/key-SECRET failed'), { name: 'HttpRequestError' })
  assert.equal(safeErrorName(leak), 'HttpRequestError')
  const nested = Object.assign(new Error('x'), { name: 'ContractFunctionExecutionError', cause: { data: { errorName: 'BadReport' } } })
  assert.equal(safeErrorName(nested), 'BadReport')
  assert.equal(safeErrorName({ name: 'https://rpc.invalid/key-SECRET' }), 'Error')
  assert.equal(safeErrorName(undefined), 'Error')
})

test('retry with backoff, then the last error', async () => {
  let n = 0
  assert.equal(await withRetry(async () => { if (++n < 3) throw new Error('x'); return 'ok' }, { attempts: 3, baseMs: 0 }), 'ok')
  await assert.rejects(withRetry(async () => { throw new Error('down') }, { attempts: 2, baseMs: 0 }), /down/)
})

test('store: duplicate logs are kept once, bigints round-trip, rollback removes everything above the ancestor', () => {
  const s = openStore()
  const log = (block, index, hash = '0xh' + block) => ({ blockHash: hash, logIndex: index, blockNumber: BigInt(block), ts: 1000n + BigInt(block),
    address: A.factory, kind: 'factory.TakenOver', args: { pool: A.alice, stake: 2n ** 200n, tier: 2 } })
  assert.equal(s.putLog(97, log(5, 0)), 1)
  assert.equal(s.putLog(97, log(5, 0)), 0)
  assert.equal(s.putLog(97, log(5, 0, '0xother')), 1) // same position on another fork is another log
  s.putLog(97, log(9, 1))
  assert.equal(s.logs()[0].args.stake, 2n ** 200n)
  assert.deepEqual(decode(encode({ a: [1n, 'x', { b: -3n }] })), { a: [1n, 'x', { b: -3n }] })
  for (const n of [4, 5, 9]) s.putBlock({ number: BigInt(n), hash: '0xh' + n, ts: BigInt(n) })
  s.putSample({ pool: A.alice, block: 9n, ts: 9n, kind: 'grid', nav: 1n, value: 1n, price: 1n })
  s.putGap({ pool: A.alice, block: 9n, ts: 9n, reason: 'no-price' })
  s.rollbackTo(5n)
  assert.deepEqual(s.logs().map(l => l.block), [5n, 5n])
  assert.equal(s.samples().length, 0)
  assert.deepEqual(s.gapCounts(), {})
  assert.equal(s.block(9n), undefined)
  assert.equal(s.cursor(), 5n)
  assert.throws(() => s.transaction(() => { s.setMeta('cursor', 7); throw new Error('boom') }), /boom/)
  assert.equal(s.cursor(), 5n) // the failed unit of work left nothing behind
})

test('the committed ABIs match the built contracts (run `npm run abi` after a contract change)', async t => {
  const { existsSync, readFileSync } = await import('node:fs')
  const { extract } = await import('../abi.mjs')
  if (!existsSync(new URL('../../contracts/out/IMarketFactory.sol/IMarketFactory.json', import.meta.url))) return t.skip('contracts not built')
  for (const name of ['MarketFactory', 'MarketRegistry', 'LeveragePool', 'CreatorDirectory']) {
    assert.deepEqual(JSON.parse(readFileSync(new URL(`../abi/${name}.json`, import.meta.url))), extract(name), name)
  }
})
