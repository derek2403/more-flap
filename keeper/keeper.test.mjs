import test from 'node:test'
import assert from 'node:assert/strict'
import { CYCLE_MIN_WEI, cycleTask, describeError, dispatchGuard, dripTask, eligible, execute, KeeperError, mapLimit,
  planner, STAKE_DUST } from './keeper.mjs'

test('only executable routes outside the band', () => {
  const view = { leverage: 175n, effBand: { buy:160n, sell:190n }, rebalanceable:true }
  for (const l of [159n,160n,175n,190n,191n]) {
    assert.equal(eligible({...view,leverage:l},false), l<160n || l>190n)
  }
  view.leverage = 155n
  assert.equal(eligible(view,true),false)
  assert.equal(eligible({...view,rebalanceable:false},false),false)
  assert.equal(eligible({...view,settled:true},false),false)
})
test('backup waits and resets independently per pool', () => {
  assert.equal(planner('primary')('a',true,1n),true)
  const due = planner('backup')
  assert.equal(due('a',true,1n),false)
  assert.equal(due('a',true,60n),false)
  assert.equal(due('b',true,61n),false)
  assert.equal(due('a',true,61n),true)
  due('a',false,62n)
  assert.equal(due('a',true,90n),false)
  assert.throws(() => planner('other'))
})
test('emission thresholds', () => {
  const live = [{ settled:false, staked:STAKE_DUST }]
  const at = o => dripTask({ now:3601n, lastDrip:1n, reserve:1n, end:10n**9n, markets:live, ...o }).due
  assert.equal(at({}), true)
  assert.equal(at({ now:3600n }), false)
  assert.equal(at({ lastDrip:0n }), false)
  assert.equal(at({ reserve:0n }), false)
  assert.equal(at({ markets:[{ settled:false, staked:STAKE_DUST-1n }] }), false)
  assert.equal(at({ markets:[{ settled:true }] }), false)
  assert.equal(at({ markets:[] }), false)
  assert.equal(at({ markets:[{}] }), true, 'unknown counts as live')
  assert.equal(at({ markets:[], end:3601n }), true, 'an ended period is restarted')
})
test('tax thresholds', () => {
  assert.deepEqual(cycleTask({ unsplit:1n, unbooked:CYCLE_MIN_WEI-1n }), { due:true, dispatch:false })
  assert.deepEqual(cycleTask({ unsplit:0n, unbooked:CYCLE_MIN_WEI-1n }), { due:false, dispatch:false })
  assert.deepEqual(cycleTask({ unsplit:0n, unbooked:1n, pending:CYCLE_MIN_WEI-1n }), { due:true, dispatch:true })
  assert.deepEqual(cycleTask({ unsplit:0n, unbooked:0n, pending:CYCLE_MIN_WEI-1n }), { due:false, dispatch:false })
  assert.deepEqual(cycleTask({ unsplit:CYCLE_MIN_WEI, unbooked:0n, pending:5n }), { due:true, dispatch:false })
})
test('dispatch guard backs off only after a cycle that moved nothing', () => {
  const g = dispatchGuard()
  assert.deepEqual(g.observe(0n, 10n), { allowed:true, stalled:false })
  g.sent(10n)
  assert.deepEqual(g.observe(5n, 4n), { allowed:true, stalled:false })
  g.sent(10n)
  assert.deepEqual(g.observe(5n, undefined), { allowed:true, stalled:false }, 'not read: no verdict')
  g.sent(10n)
  assert.deepEqual(g.observe(5n, 10n), { allowed:false, stalled:true })
  assert.deepEqual(g.observe(3604n, 10n), { allowed:false, stalled:false })
  assert.deepEqual(g.observe(3605n, 10n), { allowed:true, stalled:false })
})
test('mapLimit keeps order and its bound', async () => {
  let open = 0, peak = 0
  const out = await mapLimit([1,2,3,4,5,6,7], 3, async x => {
    peak = Math.max(peak, ++open)
    await new Promise(r => setImmediate(r))
    open--
    return x * 2
  })
  assert.deepEqual(out, [2,4,6,8,10,12,14])
  assert.equal(peak, 3)
  assert.deepEqual(await mapLimit([], 3, async () => 1), [])
})
test('error descriptions carry names only', () => {
  const inner = { name:'ContractFunctionRevertedError', data:{ errorName:'InBand' } }
  const e = Object.assign(new Error('https://rpc.invalid/key'), { name:'ContractFunctionExecutionError',
    walk: fn => (fn(inner) ? inner : null) })
  assert.equal(describeError(e), 'ContractFunctionExecutionError InBand')
  const sig = { name:'ContractFunctionRevertedError', signature:'0x12345678' }
  assert.equal(describeError({ name:'X', walk: fn => (fn(sig) ? sig : null) }), 'X 0x12345678')
  assert.equal(describeError({ name:'bad name https://x' }), 'Error')
  assert.equal(describeError(new KeeperError('chain mismatch')), 'KeeperError chain mismatch')
  assert.equal(describeError(new Error('secret')), 'Error')
  assert.equal(describeError(undefined), 'Error')
})
test('fail closed on simulation errors, gas price and gas cap; never wait for a receipt', async () => {
  const call = { functionName:'rebalance' }
  let sent = 0
  const wallet = { writeContract:async () => { sent++; return 'hash' } }
  const client = { simulateContract:async () => ({request:call,result:[190n,175n]}),
    getGasPrice:async () => 2n, estimateContractGas:async () => 200000n,
    waitForTransactionReceipt:async () => { throw new Error('must not wait') } }
  const limits = { maxPrice:3n, gasCap:4_000_000n }
  assert.deepEqual(await execute(client,null,null,call,limits),{ outcome:'simulated', gas:240000n })
  await assert.rejects(execute(client,wallet,null,{functionName:'buyback'},limits))
  await assert.rejects(execute(client,wallet,null,{functionName:'drip',args:[1n]},limits))
  assert.equal((await execute(client,wallet,null,call,{ ...limits, maxPrice:1n })).outcome,'gas price too high')
  assert.deepEqual(await execute(client,wallet,null,call,{ ...limits, gasCap:239_999n }),{ outcome:'over gas cap', gas:240000n })
  assert.equal(sent,0)
  assert.deepEqual(await execute(client,wallet,null,call,limits),{ outcome:'sent', hash:'hash', gas:240000n })
  client.simulateContract = async () => ({ request:call, result:[190n,190n] })
  assert.deepEqual(await execute(client,wallet,null,call,limits),{ outcome:'no progress' })
  client.simulateContract = async () => { throw new Error('in band') }
  await assert.rejects(execute(client,wallet,null,call,limits))
  assert.equal(sent,1)
})
