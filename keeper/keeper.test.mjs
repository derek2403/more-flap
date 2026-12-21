import test from 'node:test'
import assert from 'node:assert/strict'
import { eligible, execute, planner, vaultTasks } from './keeper.mjs'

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
})
test('emission and tax thresholds', () => {
  assert.deepEqual(vaultTasks(3601n,1n,1n,1n,10n**15n-1n),{drip:true,cycle:true})
  assert.deepEqual(vaultTasks(3600n,1n,1n,0n,0n),{drip:false,cycle:false})
})
test('fail closed on simulation errors and gas limits', async () => {
  const call = { functionName:'rebalance' }
  let sent = 0
  const wallet = { writeContract:async () => { sent++; return 'hash' } }
  const client = { simulateContract:async () => ({request:call,result:[190n,175n]}),
    getGasPrice:async () => 2n, estimateContractGas:async () => 200000n, waitForTransactionReceipt:async () => ({status:'success'}) }
  assert.equal(await execute(client,null,null,call,3n),'simulated')
  await assert.rejects(execute(client,wallet,null,{functionName:'buyback'},3n))
  assert.equal(await execute(client,wallet,null,call,1n),'gas price too high')
  assert.equal(sent,0)
  assert.equal(await execute(client,wallet,null,call,3n),'hash')
  client.simulateContract = async () => { throw new Error('in band') }
  await assert.rejects(execute(client,wallet,null,call,3n))
  assert.equal(sent,1)
})
