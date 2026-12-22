// End-to-end dry run of run.mjs over HTTP JSON-RPC (fetch mocked by the synthetic chain): one pass in simulation
// mode writes leaderboard.json and simulates the directory reports, and nothing it prints contains the RPC URL.
import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { A, WAD, fakeChain } from '../testkit/fakechain.mjs'

test('one --once pass indexes, writes the leaderboard and simulates the reports', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'more-indexer-test-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const chain = fakeChain()
  chain.mine(1200)
  const pool = chain.open(1, A.alice)
  chain.mine(1300)
  chain.mintLev(pool, A.gateway, A.bob, 10n * WAD)
  chain.mine(1300)
  const rpc = async body => ({ jsonrpc: '2.0', id: body.id, result: await chain.request(body) })
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body)
    return Response.json(Array.isArray(body) ? await Promise.all(body.map(rpc)) : await rpc(body))
  })
  const printed = []
  for (const m of ['log', 'error', 'warn']) t.mock.method(console, m, (...x) => printed.push(x.join(' ')))
  const out = join(dir, 'leaderboard.json')
  Object.assign(process.env, { INDEXER_CHAIN_ID: '97', INDEXER_RPC: 'https://rpc.invalid/key-SECRET', INDEXER_REGISTRY: A.registry,
    INDEXER_FACTORY: A.factory, INDEXER_START_BLOCK: '1', INDEXER_DB: join(dir, 'db.sqlite'), INDEXER_OUT: out,
    INDEXER_DIRECTORY: A.directory, INDEXER_CONFIRMATIONS: '0', INDEXER_LIVE: 'no' })
  process.argv.push('--once')
  await import('../run.mjs')
  const board = JSON.parse(readFileSync(out, 'utf8'))
  assert.equal(board.source, 'indexed')
  assert.equal(board.chainId, 97)
  assert.equal(board.asOfBlock, String(chain.head().number))
  assert.equal(board.pools.length, 1)
  assert.equal(board.pools[0].traders, 1)
  assert.equal(board.creators[0].account.toLowerCase(), A.alice)
  assert.ok(chain.calls.includes('reportPools') && chain.calls.includes('reportCreators'))
  assert.ok(printed.some(l => l.startsWith('reportPools 1 simulated')))
  assert.ok(!printed.some(l => l.includes('SECRET') || l.includes('rpc.invalid')))
  assert.ok(!process.exitCode)
})
