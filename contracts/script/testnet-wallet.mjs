// Local signing view for a reviewed Forge dry run. No key handling or remote assets.
// Run from contracts/ with node --env-file=.env.testnet.local script/testnet-wallet.mjs
import { readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { createHash } from 'node:crypto'

const file = 'broadcast/DeployTestnetV2.s.sol/97/dry-run/run-latest.json'
const sender = process.env.DEPLOYER_ADDRESS?.toLowerCase()
const {transactions, chain} = JSON.parse(readFileSync(file))
if (Number(chain) !== 97 || !/^0x[a-f0-9]{40}$/.test(sender)) throw Error('Check chain and deployer')
const plan = transactions.map(({transaction:t, transactionType:type, contractName:name, contractAddress:address, function:fn},i) => {
  if (t.from !== sender || Number(t.chainId)!==97 || BigInt(t.value ?? 0)!==0n ||
      !/^0x[a-f0-9]+$/i.test(t.input) || !/^0x[a-f0-9]{40}$/i.test(address) ||
      !/^[a-zA-Z0-9]+$/.test(name) || (i && Number(t.nonce)!==Number(transactions[i-1].transaction.nonce)+1))
    throw Error('Unexpected transaction '+i)
  if (type==='CALL') {
    if (t.to!==address || !transactions.slice(0,i).some(x=>x.transactionType==='CREATE' && x.contractAddress===address) ||
        !['setStock(address,address,uint16)','mint(address,uint256)'].includes(fn)) throw Error('Unexpected call')
  } else if (type==='CREATE2') {
    if(t.to!=='0x4e59b44847b379578588920ca78fbf26c0b4956c') throw Error('Unexpected CREATE2 proxy')
  } else if(type!=='CREATE' || t.to) throw Error('Unexpected deployment')
  return {type,name,address,fn,tx:{from:sender,to:t.to??undefined,chainId:'0x61',nonce:t.nonce,gas:t.gas,data:t.input,value:'0x0'}}
})
if(plan.at(-1)?.name!=='CoinLauncherFactory') throw Error('Incomplete plan')
const id = createHash('sha256').update(JSON.stringify(plan)).digest('hex')
const host = '127.0.0.1:8797'
const html = `<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>MORE · Testnet deployment</title>
<style>body{background:#101715;color:#eef6f1;font:16px/1.55 system-ui;max-width:760px;margin:5vh auto;padding:1rem;overflow-wrap:anywhere}button{padding:14px;background:#ceff77;border:0;border-radius:8px;font-weight:bold}button:disabled{opacity:.5}li{padding:6px}code{color:#bcd6cf}#status{color:#ceff77}summary{cursor:pointer}</style>
<h1>MORE · BSC testnet 97</h1><p>Core deployment · ${plan.length} transactions · 0 tBNB transferred, plus gas. No presale purchase.</p>
<p>Deployer, administrator and fee recipient<br><code>${sender}</code></p>
<p>Use this account only for this deployment until it finishes. Addresses depend on transaction order. Review each request in MetaMask. Stop if the network, recipient, data or cost is unexpected.</p>
<button id="start">Connect wallet and check progress</button>
<button id="send" disabled>Review next in wallet</button>
<p id="status" role="status"></p><ol id="list"></ol><small>Plan SHA-256 · ${id}</small><script src="/wallet.js"></script>`

function wallet(plan,id) {
  const $ = s => document.getElementById(s)
  const rpc = (method,...params) => window.ethereum.request({method,params})
  const from = plan[0].tx.from
  const rows = plan.map(p=>{
    const li=document.createElement('li')
    const title=document.createElement('summary')
    const details=document.createElement('details')
    const code=document.createElement('code')
    title.textContent=p.type+' · '+p.name+' '+(p.fn||'')+' · nonce '+Number(p.tx.nonce)
    code.textContent='Expected contract '+p.address+' · '+JSON.stringify(p.tx)
    details.append(title,code)
    li.append(details)
    $('list').append(li)
    return title
  })
  async function guard() {
    if(Number(await rpc('eth_chainId'))!==97) throw Error('Select BSC Testnet (97)')
    if((await rpc('eth_accounts'))[0]?.toLowerCase()!==from) throw Error('Select '+from)
  }
  let index=0
  async function verify(i,hash) {
    const p=plan[i]
    const receipt=await rpc('eth_getTransactionReceipt',hash)
    if(!receipt) throw Error('Pending '+hash+'. Recheck progress after confirmation.')
    const tx=await rpc('eth_getTransactionByHash',hash)
    if(Number(receipt.status)!==1 || tx.from.toLowerCase()!==from || Number(tx.nonce)!==Number(p.tx.nonce) ||
       tx.to?.toLowerCase()!==p.tx.to || tx.input!==p.tx.data || BigInt(tx.value)!==0n ||
       (p.type==='CREATE' && receipt.contractAddress?.toLowerCase()!==p.address) ||
       await rpc('eth_getCode',p.address,'latest')==='0x') throw Error('Stop and check transaction '+hash)
    rows[i].textContent='✓ '+p.name+' · '+hash
  }
  async function check() {
    await guard()
    if(index===plan.length) { $('status').textContent='Core confirmed. Save the transaction hashes for verification.'; return }
    if(Number(await rpc('eth_getTransactionCount',from,'pending'))!==Number(plan[index].tx.nonce))
      throw Error('Account nonce changed. Stop and reconcile transactions before continuing.')
    $('status').textContent='Next '+(index+1)+' of '+plan.length+' · '+plan[index].name
    $('send').disabled=false
  }
  async function run(action) {
    $('send').disabled=$('start').disabled=true
    try { await action(); await check() }
    catch(e) { $('status').textContent=e.message }
    finally { $('start').disabled=false }
  }
  $('start').onclick=()=>run(async()=>{
    if(!window.ethereum) throw Error('Open in a browser with MetaMask enabled.')
    await rpc('eth_requestAccounts')
    await guard()
    $('status').textContent='Checking receipts…'
    index=0
    while(index<plan.length) {
      const hash=localStorage.getItem(id+index)
      if(!hash) break
      await verify(index,hash)
      index++
    }
  })
  $('send').onclick=()=>run(async()=>{
    await guard()
    const {tx}=plan[index]
    if(localStorage.getItem(id+index) || Number(await rpc('eth_getTransactionCount',from,'pending'))!==Number(tx.nonce))
      throw Error('Check progress again before signing.')
    const hash=await rpc('eth_sendTransaction',tx)
    localStorage.setItem(id+index,hash)
    $('status').textContent='Waiting for '+hash
    for(let n=0;n<60;n++){
      if(await rpc('eth_getTransactionReceipt',hash)) break
      await new Promise(resolve=>setTimeout(resolve,2000))
    }
    await guard()
    await verify(index,hash)
    index++
  })
}
const js='('+wallet.toString()+')('+JSON.stringify(plan)+',"'+id+'")'
createServer((req,res)=>{
  if(req.headers.host!==host || req.method!=='GET' || !['/','/wallet.js'].includes(req.url)){
    res.writeHead(404).end(); return
  }
  res.writeHead(200,{'Content-Type':req.url==='/'?'text/html; charset=utf-8':'text/javascript',
    'Cache-Control':'no-store','X-Content-Type-Options':'nosniff',
    'Content-Security-Policy':"default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"})
  res.end(req.url==='/'?html:js)
}).listen(8797,'127.0.0.1',()=>console.log('http://'+host+'/',id))
