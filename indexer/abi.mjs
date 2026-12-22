// Copies the ABI items the indexer uses from the Forge artifacts in ../contracts/out into ./abi.
// Build the contracts first (`cd contracts && forge build`). `node abi.mjs --check` only compares.
import { readFileSync, writeFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

const pick = {
  MarketFactory: { from: 'IMarketFactory', items: ['event:MarketCreated', 'event:TakenOver', 'event:CloseStarted',
    'event:Settled', 'function:registry', 'function:gateway'] },
  MarketRegistry: { from: 'IMarketRegistry', items: ['event:MarketCreated'] },
  LeveragePool: { from: 'ILeveragePool', items: ['event:Bound', 'event:Seeded', 'event:DollarMinted',
    'event:DollarRedeemed', 'event:LeverageMinted', 'event:LeverageRedeemed', 'event:PairRedeemed', 'event:Settled',
    'function:state', 'function:reserveScale'] },
  CreatorDirectory: { from: 'ICreatorDirectory', items: ['function:*', 'error:*'] },
}

export function extract(name) {
  const { from, items } = pick[name]
  const artifact = new URL(`../contracts/out/${from}.sol/${from}.json`, import.meta.url)
  const abi = JSON.parse(readFileSync(artifact)).abi
  const out = []
  for (const want of items) {
    const [type, itemName] = want.split(':')
    const found = abi.filter(x => x.type === type && (itemName === '*' || x.name === itemName))
    if (found.length !== 1 && itemName !== '*') throw new Error(`${from}: expected one ${want}, found ${found.length}`)
    out.push(...found)
  }
  return out
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const check = process.argv.includes('--check')
  let stale = 0
  for (const name of Object.keys(pick)) {
    const text = JSON.stringify(extract(name), null, 1) + '\n'
    const file = new URL(`./abi/${name}.json`, import.meta.url)
    let current = ''
    try { current = readFileSync(file, 'utf8') } catch {}
    if (current === text) continue
    if (check) { console.error('stale ABI', name); stale++ } else { writeFileSync(file, text); console.log('wrote', name) }
  }
  if (stale) process.exitCode = 1
}
