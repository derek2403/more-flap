import { getAddress } from 'viem'
import { KeeperError } from './keeper.mjs'

// Every message below is fixed text: a configuration error must never echo a key, an RPC URL or other input.
const integer = (value, fallback, min, max, name) => {
  if (value === undefined || value === '') return fallback
  if (!/^[0-9]{1,30}$/.test(value)) throw new KeeperError('Set ' + name + ' to a whole number')
  const n = BigInt(value)
  if (n < min || n > max) throw new KeeperError(name + ' must be between ' + min + ' and ' + max)
  return n
}
const address = (value, name) => {
  try {
    return getAddress(value)
  } catch {
    throw new KeeperError('Set ' + name + ' to a contract address')
  }
}

/// Reads and checks the environment. Simulation unless KEEPER_LIVE=yes; live also needs a well-formed key and
/// a gas price ceiling. The key is only returned in live mode.
export function loadConfig(env, argv) {
  const chainId = Number(env.KEEPER_CHAIN_ID)
  if (![56, 97].includes(chainId) || !env.KEEPER_RPC) throw new KeeperError('Set KEEPER_CHAIN_ID (56 or 97) and KEEPER_RPC')
  const live = env.KEEPER_LIVE === 'yes'
  const once = argv.includes('--once')
  if (live && once) throw new KeeperError('--once requires simulation mode')
  const maxPrice = integer(env.KEEPER_MAX_GAS_WEI, 0n, 0n, 10n ** 30n, 'KEEPER_MAX_GAS_WEI')
  if (live && maxPrice <= 0n) throw new KeeperError('Set KEEPER_MAX_GAS_WEI')
  if (live && !/^0x[0-9a-fA-F]{64}$/.test(env.KEEPER_KEY ?? '')) throw new KeeperError('Set KEEPER_KEY to a 32-byte hex key')
  const role = env.KEEPER_ROLE || 'primary'
  if (!['primary', 'backup'].includes(role)) throw new KeeperError('Set KEEPER_ROLE to primary or backup')
  return {
    chainId,
    rpc: env.KEEPER_RPC,
    live,
    once,
    key: live ? env.KEEPER_KEY : null,
    role,
    maxPrice,
    gasCap: integer(env.KEEPER_GAS_LIMIT, 4_000_000n, 100_000n, 30_000_000n, 'KEEPER_GAS_LIMIT'),
    concurrency: Number(integer(env.KEEPER_CONCURRENCY, 8n, 1n, 32n, 'KEEPER_CONCURRENCY')),
    txTimeout: integer(env.KEEPER_TX_TIMEOUT, 180n, 30n, 3600n, 'KEEPER_TX_TIMEOUT'),
    registry: address(env.KEEPER_REGISTRY, 'KEEPER_REGISTRY'),
    lens: address(env.KEEPER_LENS, 'KEEPER_LENS'),
    vault: address(env.KEEPER_VAULT, 'KEEPER_VAULT'),
  }
}
