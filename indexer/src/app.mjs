// One indexer pass: sync, compute, write leaderboard.json and (when configured and due) report to the directory.
import { isAddressEqual } from 'viem'
import { factoryAbi } from './abi.mjs'
import { prepare, reportAll } from './directory.mjs'
import { createIndexer } from './ingest.mjs'
import { buildLeaderboard, computeAll, writeJson } from './leaderboard.mjs'
import { buildModel } from './model.mjs'

export async function createApp({ client, wallet = null, signer = null, store, config, log = console.log }) {
  // The factories must belong to the configured registry; their gateways are the operators whose calls are resolved
  // to the account they acted for.
  const gateways = []
  for (const factory of config.factories) {
    const [registry, gateway] = await Promise.all(['registry', 'gateway'].map(functionName =>
      client.readContract({ address: factory, abi: factoryAbi, functionName })))
    if (!isAddressEqual(registry, config.registry)) throw new Error('factory registry mismatch')
    gateways.push(gateway.toLowerCase())
  }
  const indexer = createIndexer({ client, store, config, log })
  await indexer.init()
  let lastReport = 0n

  async function pass() {
    const { cursor, asOf } = await indexer.sync()
    const model = buildModel({ logs: store.logs(), samples: store.samples(), factories: config.factories, gateways,
      reserveScales: store.reserveScales() })
    const stats = computeAll(model, asOf, { maxGap: config.maxGap })
    const board = buildLeaderboard({ model, stats, chainId: config.chainId, asOf, asOfBlock: cursor, config, gaps: store.gapCounts() })
    writeJson(config.out, board)
    let reports = []
    if (config.directory && asOf - lastReport >= BigInt(config.reportSeconds)) {
      const account = await prepare({ client, directory: config.directory, live: config.live, signer, simulateAs: config.simulateAs })
      if (account === null) log('report skipped: the directory has no reporter yet')
      else {
        reports = await reportAll({ client, wallet, directory: config.directory, account, stats, asOf, config, log })
        lastReport = asOf
      }
    }
    log('heartbeat', String(cursor), 'markets', model.markets.length, 'creators', board.creators.length, config.live ? 'live' : 'simulation')
    return { board, reports, cursor, asOf }
  }
  return { pass, indexer }
}
