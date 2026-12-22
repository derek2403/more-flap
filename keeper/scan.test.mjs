// End-to-end dry run using the actual Forge ABIs and a local JSON-RPC fixture.
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { decodeFunctionData, encodeFunctionResult } from 'viem'

test('one scan simulates an eligible pool and both vault operations without a signer', async t => {
  const addr = i => '0x' + String(i).padStart(40,'0')
  const now = BigInt(Math.floor(Date.now()/1000))
  const artifacts = ['MarketRegistry','MarketLens','CoinVault','LeveragePool']
  const contracts = artifacts.map(name => JSON.parse(readFileSync(new URL('../contracts/out/'+name+'.sol/'+name+'.json',import.meta.url))).abi)
  const calls = []
  const rpc = ({id,method,params}) => {
    let result
    if (method === 'eth_chainId') result = '0x61'
    else if (method === 'eth_getBlockByNumber') result = { timestamp:'0x'+now.toString(16), number:'0x1' }
    else if (method === 'eth_estimateGas') {
      calls.push('estimate')
      result = '0x30d40'
    } else {
      assert.equal(method,'eth_call')
      const {to,data} = params[0]
      const abi = contracts[Number(BigInt(to))-1]
      const {functionName} = decodeFunctionData({abi,data})
      calls.push(functionName)
      const values = { marketCount:1n, poolAt:addr(4), marketClosing:false, registry:addr(1),
        rewardInfo:{ reserve:100n, rate:1n, start:1n, end:now+86400n, lastDrip:now-3700n, markets:[addr(4)],
          weightsBps:[10000], releasable:1n },
        unsplitBnb:10n**16n,unbookedBnb:0n,
        rebalance:[195n,175n],drip:[10n,10n],cycle:undefined }
      if (functionName === 'marketView') {
        const fields = abi.find(f => f.name === 'marketView').outputs[0].components
        const view = Object.fromEntries(fields.map(f => [f.name,f.type==='address'?addr(5):f.type==='bool'?false:0n]))
        values.marketView = {...view,effBand:{buy:160n,target:175n,sell:190n},leverage:195n,rebalanceable:true,price:1n,
          totalStaked:10n**18n}
      }
      result = encodeFunctionResult({abi,functionName,result:values[functionName]})
    }
    return {jsonrpc:'2.0',id,result}
  }
  t.mock.method(globalThis,'fetch',async (url,options) => {
    const body = JSON.parse(options.body)
    return Response.json(Array.isArray(body) ? body.map(rpc) : rpc(body))
  })
  Object.assign(process.env,{ KEEPER_CHAIN_ID:'97',KEEPER_LIVE:'no',KEEPER_ROLE:'primary',KEEPER_RPC:'https://fixture.invalid',
    KEEPER_REGISTRY:addr(1),KEEPER_LENS:addr(2),KEEPER_VAULT:addr(3) })
  process.argv.push('--once')
  await import('./run.mjs')
  // Each operation is simulated, then its gas is estimated against the cap, even without a signer.
  assert.deepEqual(calls.filter(x => ['rebalance','drip','cycle','estimate'].includes(x)),
    ['rebalance','estimate','drip','estimate','cycle','estimate'])
  assert.ok(!process.exitCode)
})
