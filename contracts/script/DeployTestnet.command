#!/bin/bash
# One local Foundry prompt. Never supply secrets in command arguments.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:/usr/bin:/bin"
mkdir -p cache
case "${1:---check}" in
  --check|--broadcast) ;;
  *) echo "Usage: $0 [--check|--broadcast]" >&2; exit 1 ;;
esac
statusfile=cache/deploy97-stage
stage() { echo "$1" > "$statusfile"; }
stage preflight
trap 'stage "stopped at line $LINENO"' ERR
rpc=https://bsc-testnet-rpc.publicnode.com
set -a
if [[ -f .env.testnet.local ]]; then source .env.testnet.local; fi
: "${DEPLOYER_ADDRESS:?Set the public deployer address}"
: "${MORE_FOUNDER_A:?Set founder A}" "${MORE_FOUNDER_B:?Set founder B}"
: "${MORE_MULTISIG:?Set the administrator}" "${MORE_FEE_RECIPIENT:?Set the fee recipient}"
set +a
stop() { stage "$1"; echo "$1" >&2; exit 1; }
[[ "$(cast chain-id --rpc-url "$rpc")" == 97 ]] || stop 'Wrong network'
nonce=$(cast nonce "$DEPLOYER_ADDRESS" --block pending --rpc-url "$rpc")
[[ "$nonce" == "$(cast nonce "$DEPLOYER_ADDRESS" --rpc-url "$rpc")" ]] || stop 'Pending transactions detected'
if [[ -e broadcast/DeployTestnetV2.s.sol/97/run-latest.json ]]; then
  python3 - "$nonce" "$DEPLOYER_ADDRESS" <<'CHECK'
import json,sys
d=json.load(open('broadcast/DeployTestnetV2.s.sol/97/run-latest.json'))
rows=d['transactions']
if d['receipts'] or d['pending'] or any(t['hash'] for t in rows):
    sys.exit('Existing broadcast detected. Check receipts before continuing.')
first=rows[0]['transaction']
if int(first['nonce'],16)!=int(sys.argv[1]) or first['from'].lower()!=sys.argv[2].lower():
    sys.exit('Account or nonce changed. Check transactions first.')
CHECK
fi
gasprice=100000000 # Fixed 0.1 gwei for the reviewed batch
echo "BSC testnet 97 | core only | sender $DEPLOYER_ADDRESS | nonce $nonce"
echo "Founder A $MORE_FOUNDER_A | Founder B $MORE_FOUNDER_B"
echo "Administrator $MORE_MULTISIG | Fee recipient $MORE_FEE_RECIPIENT"
args=(script/DeployTestnetV2.s.sol --offline --rpc-url "$rpc" --sender "$DEPLOYER_ADDRESS" --legacy --with-gas-price "$gasprice" --slow)
stage simulation
forge script "${args[@]}"
python3 - "$DEPLOYER_ADDRESS" "$nonce" "$gasprice" "${1:---check}" <<'PY'
import json,sys,hashlib,os
def plan(path):
    return json.load(open('broadcast/DeployTestnetV2.s.sol/97/dry-run/'+path))['transactions']
new=plan('run-latest.json')
def checks(rows):
    return [(r['transactionType'],r['contractAddress'],r['transaction'].get('to'),r['transaction']['input']) for r in rows]
if not new or new[-1]['contractName']!='CoinLauncherFactory': sys.exit('Incomplete deployment')
digest=hashlib.sha256(json.dumps(checks(new)).encode()).hexdigest()
print('Review broadcast/DeployTestnetV2.s.sol/97/dry-run/run-latest.json')
print('Plan SHA-256',digest)
if sys.argv[4]=='--broadcast' and os.getenv('MORE_REVIEWED_PLAN')!=digest:
    sys.exit('Review the dry run and set MORE_REVIEWED_PLAN to its digest before broadcasting.')
gas=0
for i,row in enumerate(new):
    t=row['transaction']
    if t['from'].lower()!=sys.argv[1].lower() or int(t['nonce'],16)!=int(sys.argv[2])+i or int(t['chainId'],16)!=97 or int(t.get('value','0x0'),16)!=0: sys.exit('Transaction mismatch')
    gas+=int(t['gas'],16)
cost=gas*int(sys.argv[3])/1e18
if cost>0.01: sys.exit('Gas estimate above 0.01 tBNB')
print(f'{len(new)} transactions, zero value, estimated gas budget {cost:.8f} tBNB')
PY
if [[ "${1:---check}" == --check ]]; then stage simulated; exit 0; fi
[[ -t 0 ]] || stop 'Run in a local terminal'
[[ "$(cast nonce "$DEPLOYER_ADDRESS" --block pending --rpc-url "$rpc")" == "$nonce" ]] || stop 'Nonce changed'
echo 'Enter the testnet key only at the hidden Foundry prompt. This broadcasts the core batch.'
stage signing
MORE_ALLOW_BROADCAST=true forge script "${args[@]}" --interactive --broadcast
python3 - <<'PY'
import json,sys
d=json.load(open('broadcast/DeployTestnetV2.s.sol/97/run-latest.json'))
if not d['receipts'] or len(d['receipts'])!=len(d['transactions']) or not all(int(r['status'],16)==1 for r in d['receipts']): sys.exit('Check receipts before continuing')
print(len(d['receipts']), 'core receipts confirmed')
for t in d['transactions']:
    if t['contractName'] in ('CoinVaultFactory','CoinLauncherFactory'): print(t['contractName'],t['contractAddress'])
PY
stage confirmed
