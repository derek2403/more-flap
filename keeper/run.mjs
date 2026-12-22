import { readFileSync } from 'node:fs'
import { setTimeout as wait } from 'node:timers/promises'
import { createPublicClient, createWalletClient, http, zeroAddress } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { bsc, bscTestnet } from 'viem/chains'
import { loadConfig } from './config.mjs'
import { createKeeper, describeError, KeeperError } from './keeper.mjs'

const config = loadConfig(process.env, process.argv)
const chain = [bsc, bscTestnet].find(c => c.id === config.chainId)
let account = zeroAddress
if (config.live) {
  try {
    account = privateKeyToAccount(config.key)
  } catch {
    throw new KeeperError('KEEPER_KEY is not a valid private key')
  }
}
const transport = http(config.rpc, { timeout: 10000, retryCount: 1, batch: true })
const client = createPublicClient({ chain, transport })
const wallet = config.live ? createWalletClient({ account, chain, transport }) : null
const abi = name => JSON.parse(readFileSync(new URL('../contracts/out/' + name + '.sol/' + name + '.json', import.meta.url))).abi

const keeper = createKeeper({
  client,
  wallet,
  account,
  chainId: chain.id,
  registry: { address: config.registry, abi: abi('MarketRegistry') },
  lens: { address: config.lens, abi: abi('MarketLens') },
  vault: { address: config.vault, abi: abi('CoinVault') },
  poolAbi: abi('LeveragePool'),
  role: config.role,
  maxPrice: config.maxPrice,
  gasCap: config.gasCap,
  concurrency: config.concurrency,
  txTimeout: config.txTimeout,
  onError: () => {
    if (config.once) process.exitCode = 1
  },
})

do {
  try {
    await keeper.scan()
  } catch (error) {
    // Provider exceptions can contain credentials or signed transaction data: log the safe description only.
    console.error('keeper error', 'scan', describeError(error))
    if (config.once) process.exitCode = 1
  }
  if (!config.once) await wait(20000)
} while (!config.once)
