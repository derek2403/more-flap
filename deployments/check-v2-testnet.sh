#!/bin/bash
# Public RPC reads and simulations only. Requires Foundry cast.
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"
rpc=${BSC_TESTNET_RPC_URL:-https://bsc-testnet-rpc.publicnode.com}
command -v cast >/dev/null || { echo 'Install Foundry cast first.' >&2; exit 1; }
[[ "$(cast chain-id --rpc-url "$rpc")" == 97 ]] || exit 1
portal=0x000042108465206185A077Edc3F3fd2b49060000
launcher=0x3c0afd1549a023cececa58baa30816907aa558f7
vault=0xc091cca65f6d7eb842b1610167693f1027f6fe1d
stock=0xa6790371a1fa8dcfc12af74fbbc8b74dd878dd33
directory=0xdbd7d0411be8f0021bc5aded1acdb9666b40ccb8
# A disposable simulated caller. This does not require access to the account.
caller=0x0000000000000000000000000000000000000097
read97() { cast call --rpc-url "$rpc" "$@"; }
expect97() {
  local expected="$1" result
  shift
  result=$(read97 "$@") || return 1
  result=${result%% *}
  printf '%s → %s\n' "$2" "$result"
  if [[ "$result" != "$expected" ]]; then
    echo "Unexpected chain state for $1. Expected $expected" >&2
    return 1
  fi
}
echo "BSC testnet, chain 97, starting block $(cast block-number --rpc-url "$rpc")"
echo 'Mock stock symbol and listing status'
expect97 '"mNVDAB"' "$stock" 'symbol()(string)'
expect97 true 0x754c910805fd7a59900ea91739ec2743644242a7 'stockListed(address)(bool)' "$stock"
echo 'Timelock in seconds'
expect97 86400 0x84d508ece4b5a64ccb9abd117a3545a09ed1ca71 'getMinDelay()(uint256)'
echo 'Launcher and vault approvals (enabled, multiplier in basis points)'
read97 "$portal" 'launcherFactoryMultiplier(address)(bool,uint16)' "$launcher"
read97 "$portal" 'vaultFactoryMultiplier(address)(bool,uint16)' "$vault"
echo 'Coin address and market count'
read97 "$launcher" 'coin()(address)'
read97 0xc253d3206d587692a8e4a48b24e8424d9e5a6907 'marketCount()(uint256)'
echo 'Simulating faucet and profile edits. No changes will persist.'
expect97 0x "$stock" 'faucet()' --from "$caller"
expect97 0x "$directory" 'setProfile(string,string,string)' "trial_$(date +%s)" '' '' --from "$caller"
echo 'Both simulations completed.'
