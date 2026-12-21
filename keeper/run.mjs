import { readFileSync } from 'node:fs'
import { setTimeout as wait } from 'node:timers/promises'
import { createPublicClient, createWalletClient, getAddress, http, isAddressEqual, zeroAddress } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { bsc, bscTestnet } from 'viem/chains'
import { eligible, execute, planner, vaultTasks } from './keeper.mjs'

const env = process.env
const chain = [bsc, bscTestnet].find(c => String(c.id) === env.KEEPER_CHAIN_ID)
if (!chain || !env.KEEPER_RPC) throw new Error('Set KEEPER_CHAIN_ID and KEEPER_RPC')
const live = env.KEEPER_LIVE === 'yes'
const once = process.argv.includes('--once')
if (live && once) throw new Error('--once requires simulation mode')
const maxPrice = BigInt(env.KEEPER_MAX_GAS_WEI || 0)
if (live && maxPrice <= 0n) throw new Error('Set KEEPER_MAX_GAS_WEI')
const account = live ? privateKeyToAccount(env.KEEPER_KEY) : zeroAddress
const transport = http(env.KEEPER_RPC, { timeout: 10000, retryCount: 1, batch: true })
const client = createPublicClient({ chain, transport })
const wallet = live ? createWalletClient({ account, chain, transport }) : null
const plan = planner(env.KEEPER_ROLE || 'primary')
const abi = name => JSON.parse(readFileSync(new URL('../contracts/out/'+name+'.sol/'+name+'.json', import.meta.url))).abi
const poolAbi = abi('LeveragePool')
const registry = { address: getAddress(env.KEEPER_REGISTRY), abi: abi('MarketRegistry') }
const lens = { address: getAddress(env.KEEPER_LENS), abi: abi('MarketLens') }
const vault = { address: getAddress(env.KEEPER_VAULT), abi: abi('CoinVault') }
const read = (c, functionName, ...args) => client.readContract({ ...c, functionName, args })
const submit = async (contract, functionName) => {
  const result = await execute(client, wallet, account, { ...contract, functionName }, maxPrice)
  console.log(functionName, contract.address, result)
}
function report(id, error) {
  // Provider exceptions can contain credentials or signed transaction data.
  console.error('keeper error', id, error.name)
  if (once) process.exitCode = 1
}

async function scan() {
  if (await client.getChainId() !== chain.id) throw new Error('chain mismatch')
  const block = await client.getBlock()
  const now = block.timestamp
  if (Math.abs(Number(now) - Date.now()/1000) > 120) throw new Error('stale RPC')
  const count = await read(registry, 'marketCount')
  for (let i = 0n; i < count; i++) {
    try {
      const address = await read(registry, 'poolAt', i)
      const [view, closing] = await Promise.all([read(lens, 'marketView', address), read(registry, 'marketClosing', address)])
      if (plan(address, eligible(view, closing), now)) {
        await submit({ address, abi: poolAbi }, 'rebalance')
        plan(address, false, now)
      } else if (!view.settled && !closing && (!view.price || (view.zone && !view.rebalanceable))) {
        console.warn('check price or route', address)
      }
    } catch (error) { report(i, error) }
  }
  if (!isAddressEqual(await read(vault, 'registry'), registry.address)) throw new Error('vault registry mismatch')
  const values = await Promise.all(['lastDrip','reserve','unsplitBnb','unbookedBnb'].map(fn => read(vault, fn)))
  for (const [fn, due] of Object.entries(vaultTasks(now, ...values))) {
    if (!plan(fn, due, now)) continue
    try {
      await submit(vault, fn)
      plan(fn, false, now)
    } catch (error) { report(fn, error) }
  }
  console.log('heartbeat', block.number, count, live ? 'live' : 'simulation')
}
do {
  try { await scan() } catch (error) { report('scan', error) }
  if (!once) await wait(20000)
} while (!once)
