// Regression tests for the independent review: report batch limit and startup key handling.
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readConfig } from '../src/config.mjs'
import { MAX_BATCH, reportAll } from '../src/directory.mjs'
import { A, baseConfig, fakeChain, poolAddr } from '../testkit/fakechain.mjs'
import { NO_DRAWDOWN, NO_RETURN } from '../src/metrics.mjs'

const env = over => ({ INDEXER_CHAIN_ID: '97', INDEXER_RPC: 'http://127.0.0.1:9/key-SECRET', INDEXER_REGISTRY: A.registry,
  INDEXER_FACTORY: A.factory, INDEXER_START_BLOCK: '100', ...over })

test('a report batch above the directory limit (100) is refused at startup and never sent', async () => {
  assert.equal(readConfig(env({ INDEXER_REPORT_BATCH: '100' })).reportBatch, 100)
  assert.throws(() => readConfig(env({ INDEXER_REPORT_BATCH: '101' })), /INDEXER_REPORT_BATCH/)
  // and reportAll cuts an oversized batch itself, whatever built the config
  const chain = fakeChain({ blocks: 2 })
  const stat = { asOf: 100n, firstSampleAt: 0n, openedAt: 50n, settledAt: 0n, originalCreator: A.alice, samples: 0, traders: 0,
    traders30d: 0, maxDrawdownBps: NO_DRAWDOWN, return7d: NO_RETURN, return30d: NO_RETURN, return90d: NO_RETURN,
    return365d: NO_RETURN, returnAll: NO_RETURN, volumeUsd: 0n, volume30dUsd: 0n }
  const pools = new Map(Array.from({ length: 130 }, (_, i) => [poolAddr(i), stat]))
  const results = await reportAll({ client: chain.client(), wallet: null, directory: A.directory, account: A.reporter,
    stats: { pools, creators: new Map() }, asOf: 100n, config: baseConfig({ reportBatch: 500 }), log: () => {} })
  assert.deepEqual(results.map(r => r.count), [MAX_BATCH, 30])
})

test('an unusable INDEXER_KEY stops the start without printing its value', t => {
  const dir = mkdtempSync(join(tmpdir(), 'more-indexer-review-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const run = fileURLToPath(new URL('../run.mjs', import.meta.url))
  // 32 bytes of 0xff passes the format check but is not a valid secp256k1 key; viem's message would echo it in decimal.
  const key = '0x' + 'ff'.repeat(32)
  const r = spawnSync(process.execPath, [run], { encoding: 'utf8', timeout: 20_000,
    env: { PATH: process.env.PATH, ...env({ INDEXER_LIVE: 'yes', INDEXER_DIRECTORY: A.directory, INDEXER_MAX_GAS_WEI: '1',
      INDEXER_KEY: key, INDEXER_DB: join(dir, 'db.sqlite'), INDEXER_OUT: join(dir, 'out.json') }) } })
  assert.notEqual(r.status, 0)
  const printed = r.stdout + r.stderr
  assert.ok(printed.includes('INDEXER_KEY is not a valid private key'), printed.slice(0, 400))
  assert.ok(!printed.includes(BigInt(key).toString()) && !printed.includes('ff'.repeat(32)) && !printed.includes('SECRET'))
})
