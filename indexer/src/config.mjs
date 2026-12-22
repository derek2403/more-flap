// Reads the configuration from the environment. Never echoes INDEXER_RPC or INDEXER_KEY.
import { getAddress } from 'viem'

const int = (env, name, fallback, min = 1, max = Number.MAX_SAFE_INTEGER) => {
  const raw = env[name]
  const v = raw === undefined || raw === '' ? fallback : Number(raw)
  if (!Number.isSafeInteger(v) || v < min || v > max) throw new Error(`Set ${name} to an integer from ${min} to ${max}`)
  return v
}

export function readConfig(env, argv = []) {
  const chainId = Number(env.INDEXER_CHAIN_ID)
  if (![56, 97].includes(chainId)) throw new Error('Set INDEXER_CHAIN_ID to 56 or 97')
  if (!env.INDEXER_RPC) throw new Error('Set INDEXER_RPC')
  if (!env.INDEXER_REGISTRY || !env.INDEXER_FACTORY) throw new Error('Set INDEXER_REGISTRY and INDEXER_FACTORY')
  if (!env.INDEXER_START_BLOCK) throw new Error('Set INDEXER_START_BLOCK (the block of the deployment)')
  const live = env.INDEXER_LIVE === 'yes'
  const once = argv.includes('--once')
  if (live && once) throw new Error('--once requires simulation mode')
  const sampleSeconds = int(env, 'INDEXER_SAMPLE_SECONDS', 3600, 60)
  const config = {
    chainId,
    rpc: env.INDEXER_RPC,
    registry: getAddress(env.INDEXER_REGISTRY).toLowerCase(),
    factories: env.INDEXER_FACTORY.split(',').map(a => getAddress(a.trim()).toLowerCase()),
    startBlock: BigInt(int(env, 'INDEXER_START_BLOCK', undefined, 1)),
    db: env.INDEXER_DB || new URL('../data/indexer.sqlite', import.meta.url).pathname,
    out: env.INDEXER_OUT || new URL('../data/leaderboard.json', import.meta.url).pathname,
    sampleSeconds,
    maxGap: BigInt(int(env, 'INDEXER_MAX_GAP_SECONDS', 3 * sampleSeconds, sampleSeconds)),
    confirmations: int(env, 'INDEXER_CONFIRMATIONS', 15, 0),
    maxRange: int(env, 'INDEXER_MAX_RANGE', 2000),
    reorgWindow: int(env, 'INDEXER_REORG_WINDOW', 1000),
    addressBatch: int(env, 'INDEXER_ADDRESS_BATCH', 50),
    concurrency: int(env, 'INDEXER_CONCURRENCY', 8),
    interval: int(env, 'INDEXER_INTERVAL_SECONDS', 30),
    retry: { attempts: 4, baseMs: 250 },
    // Re-reads of failed historical reads (gaps): attempts per gap (0 = never), gaps per pass, first delay in chain
    // seconds (doubled after every failed re-read).
    gapRetries: int(env, 'INDEXER_GAP_RETRIES', 8, 0, 100),
    gapRetryBatch: int(env, 'INDEXER_GAP_BATCH', 100, 1, 10_000),
    gapRetrySeconds: int(env, 'INDEXER_GAP_RETRY_SECONDS', 60, 0, 30 * 86_400),
    directory: env.INDEXER_DIRECTORY ? getAddress(env.INDEXER_DIRECTORY) : null,
    simulateAs: env.INDEXER_REPORTER ? getAddress(env.INDEXER_REPORTER) : undefined,
    reportSeconds: int(env, 'INDEXER_REPORT_SECONDS', 3600, 0),
    refreshSeconds: int(env, 'INDEXER_REFRESH_SECONDS', 6 * 3600),
    // CreatorDirectory.MAX_BATCH is 100: a larger batch reverts BadReport and no report would ever land.
    reportBatch: int(env, 'INDEXER_REPORT_BATCH', 25, 1, 100),
    maxGas: BigInt(int(env, 'INDEXER_MAX_GAS', 8_000_000)),
    maxGasPrice: BigInt(env.INDEXER_MAX_GAS_WEI || 0),
    live,
    once,
  }
  if (live) {
    if (!config.directory) throw new Error('INDEXER_LIVE=yes needs INDEXER_DIRECTORY')
    if (config.maxGasPrice <= 0n) throw new Error('Set INDEXER_MAX_GAS_WEI')
    if (!/^0x[0-9a-fA-F]{64}$/.test(env.INDEXER_KEY || '')) throw new Error('Set INDEXER_KEY')
  }
  return config
}
