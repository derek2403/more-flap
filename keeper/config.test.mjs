import test from 'node:test'
import assert from 'node:assert/strict'
import { loadConfig } from './config.mjs'

const base = { KEEPER_CHAIN_ID: '97', KEEPER_RPC: 'https://rpc.invalid/secret-token',
  KEEPER_REGISTRY: '0x' + '1'.repeat(40), KEEPER_LENS: '0x' + '2'.repeat(40), KEEPER_VAULT: '0x' + '3'.repeat(40) }
const KEY = '0x' + 'ab'.repeat(32)
const live = { ...base, KEEPER_LIVE: 'yes', KEEPER_KEY: KEY, KEEPER_MAX_GAS_WEI: '3000000000' }

test('simulation is the default and needs no key', () => {
  const c = loadConfig({ ...base, KEEPER_KEY: KEY }, [])
  assert.equal(c.live, false)
  assert.equal(c.key, null, 'a key in the environment is ignored unless live')
  assert.equal(c.gasCap, 4_000_000n)
  assert.equal(c.concurrency, 8)
  assert.equal(c.txTimeout, 180n)
})

test('live needs KEEPER_LIVE=yes, a well-formed key and a gas price cap', () => {
  assert.equal(loadConfig(live, []).live, true)
  assert.equal(loadConfig({ ...live, KEEPER_LIVE: 'true' }, []).live, false)
  assert.throws(() => loadConfig({ ...live, KEEPER_MAX_GAS_WEI: '' }, []), /KEEPER_MAX_GAS_WEI/)
  assert.throws(() => loadConfig({ ...live, KEEPER_MAX_GAS_WEI: '0' }, []), /KEEPER_MAX_GAS_WEI/)
  assert.throws(() => loadConfig({ ...live, KEEPER_KEY: undefined }, []), /KEEPER_KEY/)
  assert.throws(() => loadConfig(live, ['--once']), /--once/)
})

test('configuration errors never echo a key or the RPC URL', () => {
  const badKey = KEY.slice(0, 60) + 'zzzz'
  for (const env of [{ ...live, KEEPER_KEY: badKey }, { ...live, KEEPER_MAX_GAS_WEI: 'x' + KEY },
    { ...base, KEEPER_CHAIN_ID: '1' }, { ...base, KEEPER_GAS_LIMIT: KEY }]) {
    assert.throws(() => loadConfig(env, []), e => !e.message.includes(KEY.slice(2, 40)) && !e.message.includes('secret'))
  }
})

test('gas cap, concurrency and receipt timeout are bounded', () => {
  assert.equal(loadConfig({ ...base, KEEPER_GAS_LIMIT: '6000000' }, []).gasCap, 6_000_000n)
  assert.throws(() => loadConfig({ ...base, KEEPER_GAS_LIMIT: '50000' }, []), /KEEPER_GAS_LIMIT/)
  assert.throws(() => loadConfig({ ...base, KEEPER_GAS_LIMIT: '30000001' }, []), /KEEPER_GAS_LIMIT/)
  assert.equal(loadConfig({ ...base, KEEPER_CONCURRENCY: '1' }, []).concurrency, 1)
  assert.throws(() => loadConfig({ ...base, KEEPER_CONCURRENCY: '0' }, []), /KEEPER_CONCURRENCY/)
  assert.throws(() => loadConfig({ ...base, KEEPER_CONCURRENCY: '33' }, []), /KEEPER_CONCURRENCY/)
  assert.throws(() => loadConfig({ ...base, KEEPER_TX_TIMEOUT: '10' }, []), /KEEPER_TX_TIMEOUT/)
  assert.throws(() => loadConfig({ ...base, KEEPER_ROLE: 'tertiary' }, []), /KEEPER_ROLE/)
  assert.throws(() => loadConfig({ ...base, KEEPER_VAULT: 'nope' }, []), /KEEPER_VAULT/)
})
