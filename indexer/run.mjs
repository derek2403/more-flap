import { mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
import { createPublicClient, createWalletClient, http } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { bsc, bscTestnet } from 'viem/chains'
import { createApp } from './src/app.mjs'
import { readConfig } from './src/config.mjs'
import { openStore } from './src/store.mjs'
import { safeErrorName } from './src/util.mjs'

const config = readConfig(process.env, process.argv)
const chain = [bsc, bscTestnet].find(c => c.id === config.chainId)
const transport = http(config.rpc, { timeout: 20_000, retryCount: 1, batch: true })
const client = createPublicClient({ chain, transport })
let account = null
if (config.live) {
  // The library's message for an out-of-range key contains the key itself: replace it with fixed text.
  try { account = privateKeyToAccount(process.env.INDEXER_KEY) } catch { throw new Error('INDEXER_KEY is not a valid private key') }
}
const wallet = account ? createWalletClient({ account, chain, transport }) : null
for (const path of [config.db, config.out]) mkdirSync(dirname(path), { recursive: true })
const store = openStore(config.db)

function report(where, error) {
  // Provider exceptions can contain credentials or signed transaction data: print the error name only.
  console.error('indexer error', where, safeErrorName(error))
  if (config.once) process.exitCode = 1
}

let app
try { app = await createApp({ client, wallet, signer: account?.address ?? null, store, config }) } catch (error) {
  report('start', error)
  process.exit(1)
}
do {
  try { await app.pass() } catch (error) { report('pass', error) }
  if (!config.once) await wait(config.interval * 1000)
} while (!config.once)
store.close()
