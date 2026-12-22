// ABI items copied from the Forge artifacts by `node abi.mjs` (check with `node abi.mjs --check`).
import { readFileSync } from 'node:fs'

const load = name => JSON.parse(readFileSync(new URL(`../abi/${name}.json`, import.meta.url)))
export const factoryAbi = load('MarketFactory')
export const registryAbi = load('MarketRegistry')
export const poolAbi = load('LeveragePool')
export const directoryAbi = load('CreatorDirectory')
