// A synthetic JSON-RPC chain for tests only: blocks, logs encoded with the real ABIs, and eth_call handlers.
// Every value here is made up and must never appear outside tests.
import { createPublicClient, custom, decodeFunctionData, encodeAbiParameters, encodeEventTopics, encodeFunctionResult,
  keccak256, numberToHex, stringToHex } from 'viem'
import { directoryAbi, factoryAbi, poolAbi, registryAbi } from '../src/abi.mjs'

export const addr = n => '0x' + n.toString(16).padStart(40, '0')
export const WAD = 10n ** 18n
export const T0 = 1_700_000_000n

export const A = {
  registry: addr(0x1001), factory: addr(0x1002), gateway: addr(0x1003), directory: addr(0x1004), stock: addr(0x2001),
  alice: addr(0xa11ce), bob: addr(0xb0b), carol: addr(0xca401), dave: addr(0xda7e), reporter: addr(0x4e9),
}
export const poolAddr = i => addr(0x5000 + i)

function encodeLog(abi, eventName, args) {
  const item = abi.find(x => x.type === 'event' && x.name === eventName)
  const topics = encodeEventTopics({ abi: [item], eventName, args: Object.fromEntries(item.inputs.filter(i => i.indexed).map(i => [i.name, args[i.name]])) })
  const plain = item.inputs.filter(i => !i.indexed)
  return { topics, data: encodeAbiParameters(plain, plain.map(i => args[i.name])) }
}

export function fakeChain({ chainId = 97, blockTime = 3n, blocks = 0 } = {}) {
  const chain = {
    chainId, blockTime, salt: 'a', blocks: [], logs: [], calls: [],
    duplicateLogs: false, maxRange: Infinity, failCalls: false, logRequests: 0,
    // eth_estimateGas answer: a number, or a function of the decoded directory call.
    gas: 1_000_000n, estimates: [],
    // pool -> (blockNumber) => PoolState fields; tests replace these.
    state: new Map(),
    reserveScale: 1n,
    directory: { reporter: A.reporter, version: 1, stored: new Map() },
    gateway: A.gateway,
  }
  const hashOf = (salt, n) => keccak256(stringToHex(`${salt}:${n}`))
  chain.mine = (n = 1, gap = blockTime) => {
    for (let i = 0; i < n; i++) {
      const number = BigInt(chain.blocks.length)
      const parent = chain.blocks[chain.blocks.length - 1]
      chain.blocks.push({ number, hash: hashOf(chain.salt, number), parentHash: parent?.hash ?? '0x' + '0'.repeat(64),
        ts: parent ? parent.ts + gap : T0 })
    }
    return chain.head()
  }
  chain.head = () => chain.blocks[chain.blocks.length - 1]
  chain.mineUntil = ts => { while (chain.head().ts < ts) chain.mine() ; return chain.head() }
  // Replaces every block from `n` on with blocks of a new fork and drops their logs.
  chain.reorgFrom = (n, salt, count = chain.blocks.length - Number(n)) => {
    chain.blocks.length = Number(n)
    chain.logs = chain.logs.filter(l => l.blockNumber < n)
    chain.salt = salt
    chain.mine(count)
  }
  // Appends a log to the newest block (or to `block`).
  chain.emit = (address, abi, eventName, args, block = chain.head().number) => {
    const b = chain.blocks[Number(block)]
    const { topics, data } = encodeLog(abi, eventName, args)
    const logIndex = chain.logs.filter(l => l.blockNumber === b.number).length
    chain.logs.push({ address, topics, data, blockNumber: b.number, blockHash: b.hash, logIndex, transactionHash: keccak256(stringToHex(`tx:${b.hash}:${logIndex}`)) })
  }

  // ---- protocol helpers (the event sequence the real factory produces) ----
  chain.open = (i, creator, { tier = 2, nav = WAD, value = 10_000n * WAD, price = 100n * WAD } = {}) => {
    const pool = poolAddr(i)
    chain.emit(A.registry, registryAbi, 'MarketCreated', { index: BigInt(i), stock: A.stock, creator: A.factory, tier, pool,
      stabilityPool: addr(0x6000 + i), dollarToken: addr(0x7000 + i), leverageToken: addr(0x8000 + i), label: `TST R${i}` })
    chain.emit(pool, poolAbi, 'Bound', { leverageMinter: addr(0), operator: chain.gateway })
    chain.emit(pool, poolAbi, 'Seeded', { binder: A.factory, leverageStock: 100n * WAD, dollarStock: 0n, price, xOut: 100n * WAD, sOut: 0n, xTo: creator, sTo: creator })
    chain.emit(A.factory, factoryAbi, 'MarketCreated', { pool, stock: A.stock, tier, creator, stake: WAD, leverageStock: 100n * WAD, dollarStock: 0n, xOut: 100n * WAD, sOut: 0n })
    if (!chain.state.has(pool)) chain.setNav(pool, () => ({ nav, value, price }))
    return pool
  }
  chain.setNav = (pool, fn) => chain.state.set(pool, fn)
  chain.takeOver = (pool, oldCreator, newCreator) => chain.emit(A.factory, factoryAbi, 'TakenOver', { pool, oldCreator, newCreator, stake: WAD })
  chain.closeStart = (pool, reason, by) => chain.emit(A.factory, factoryAbi, 'CloseStarted', { pool, reason, by, settleAfter: chain.head().ts + 86400n })
  chain.settle = (pool, creator, { collateral, reserve = 0n, dollarSupply, leverageSupply, price }) => {
    chain.emit(pool, poolAbi, 'Settled', { to: addr(0x9999), collateral, reserve, dollarSupply, leverageSupply, price })
    chain.emit(A.factory, factoryAbi, 'Settled', { pool, creator, stakeReturned: WAD, priceOverride: 0n })
  }
  chain.mintLev = (pool, caller, to, stockIn, price = 100n * WAD) =>
    chain.emit(pool, poolAbi, 'LeverageMinted', { caller, to, stockIn, fee: 0n, xOut: stockIn, price })
  chain.redeemLev = (pool, caller, to, grossUsd) =>
    chain.emit(pool, poolAbi, 'LeverageRedeemed', { caller, to, xIn: WAD, grossUsd, deleverDebt: 0n, spStock: 0n, stockOut: WAD, fee: 0n, price: 100n * WAD })
  chain.pair = (pool, caller, dollarFrom, stockOut, fee = 0n, reserveOut = 0n) =>
    chain.emit(pool, poolAbi, 'PairRedeemed', { caller, dollarFrom, to: dollarFrom, xIn: WAD, sIn: WAD, stockOut, reserveOut, fee })

  const stateResult = (pool, blockNumber) => {
    const f = chain.state.get(pool)
    if (!f) throw new Error('no state')
    const s = f(blockNumber)
    if (s instanceof Error) throw s
    return { price: s.price, priceUpdatedAt: 0n, collateral: 0n, reserveBalance: 0n, dollarSupply: 0n, leverageSupply: 0n,
      valueUsd: s.value, equityUsd: 0n, nav: s.nav, leverage: 0n, backing: 0n, fundingRate: 0n, zone: 0,
      effBand: { buy: 0n, target: 0n, sell: 0n }, mintPriceFresh: true, redeemPriceFresh: true, priceJumpPending: false }
  }

  function call({ to, data }, tag) {
    const blockNumber = tag === 'latest' || tag === undefined ? chain.head().number : BigInt(tag)
    const target = to.toLowerCase()
    if (chain.failCalls) throw Object.assign(new Error('missing trie node https://rpc.example/key-SECRET'), { code: -32000 })
    if (target === A.factory) {
      const { functionName } = decodeFunctionData({ abi: factoryAbi, data })
      chain.calls.push(functionName)
      return encodeFunctionResult({ abi: factoryAbi, functionName, result: functionName === 'registry' ? A.registry : chain.gateway })
    }
    if (target === A.directory) {
      const { functionName, args } = decodeFunctionData({ abi: directoryAbi, data })
      chain.calls.push(functionName)
      const d = chain.directory
      const blank = item => Object.fromEntries(directoryAbi.find(x => x.name === item).outputs[0].components.map(c =>
        [c.name, c.type === 'address' ? addr(0) : c.type.startsWith('uint') && Number(c.type.slice(4)) > 48 ? 0n : c.type.startsWith('int') && Number(c.type.slice(3)) > 48 ? 0n : 0]))
      const results = {
        STATS_VERSION: d.version, NO_RETURN: -(2 ** 31), NO_DRAWDOWN: 2 ** 32 - 1, reporter: d.reporter,
        poolStatsOf: args && functionName === 'poolStatsOf' ? args[0].map(p => d.stored.get(p.toLowerCase()) ?? blank('poolStats')) : undefined,
        creatorStatsOf: args && functionName === 'creatorStatsOf' ? args[0].map(p => d.stored.get(p.toLowerCase()) ?? blank('creatorStats')) : undefined,
        reportPools: undefined, reportCreators: undefined,
      }
      return encodeFunctionResult({ abi: directoryAbi, functionName, result: results[functionName] })
    }
    const { functionName } = decodeFunctionData({ abi: poolAbi, data })
    chain.calls.push(functionName)
    if (functionName === 'reserveScale') return encodeFunctionResult({ abi: poolAbi, functionName, result: chain.reserveScale })
    return encodeFunctionResult({ abi: poolAbi, functionName, result: stateResult(target, blockNumber) })
  }

  chain.request = async ({ method, params }) => {
    switch (method) {
      case 'eth_chainId': return numberToHex(chain.chainId)
      case 'eth_blockNumber': return numberToHex(chain.head().number)
      case 'eth_getBlockByNumber': {
        const b = chain.blocks[Number(BigInt(params[0]))]
        if (!b) return null
        return { number: numberToHex(b.number), hash: b.hash, parentHash: b.parentHash, timestamp: numberToHex(b.ts) }
      }
      case 'eth_getLogs': {
        chain.logRequests++
        chain.onLogs?.(chain.logRequests)
        const { address, topics, fromBlock, toBlock } = params[0]
        const from = BigInt(fromBlock), to = BigInt(toBlock)
        if (to - from + 1n > chain.maxRange) throw Object.assign(new Error('block range too large'), { code: -32005 })
        const addrs = (Array.isArray(address) ? address : [address]).map(a => a.toLowerCase())
        const out = chain.logs.filter(l => l.blockNumber >= from && l.blockNumber <= to && addrs.includes(l.address.toLowerCase()) && topics[0].includes(l.topics[0]))
          .map(l => ({ ...l, blockNumber: numberToHex(l.blockNumber), logIndex: numberToHex(l.logIndex), removed: false }))
        return chain.duplicateLogs ? [...out, ...out] : out
      }
      case 'eth_call': return call(params[0], params[1])
      case 'eth_estimateGas': {
        const decoded = params[0].to.toLowerCase() === A.directory ? decodeFunctionData({ abi: directoryAbi, data: params[0].data }) : null
        chain.estimates.push(decoded?.functionName)
        return numberToHex(typeof chain.gas === 'function' ? chain.gas(decoded) : chain.gas)
      }
      default: throw new Error(`unsupported ${method}`)
    }
  }
  chain.client = () => createPublicClient({ transport: custom({ request: chain.request }, { retryCount: 0 }), cacheTime: 0 })
  if (blocks) chain.mine(blocks)
  return chain
}

export const baseConfig = (over = {}) => ({
  chainId: 97, registry: A.registry, factories: [A.factory], startBlock: 1n, sampleSeconds: 3600, maxGap: 3n * 3600n,
  confirmations: 0, maxRange: 500, reorgWindow: 100_000, addressBatch: 50, concurrency: 4,
  retry: { attempts: 2, baseMs: 0 }, directory: null, reportSeconds: 0, refreshSeconds: 21600, reportBatch: 25,
  maxGas: 8_000_000n, maxGasPrice: 0n, live: false, out: null, ...over,
})
