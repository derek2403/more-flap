#!/usr/bin/env bash
# Generates the standard-input.json files Flap asks for at its step 5 ("post factory addresses and
# standard-input.json, identical to the audited build") from a DeployTestnetV2 run.
#
#   ./script/standard-input.sh [chainId] [run-json]
#
# chainId defaults to 97. run-json defaults to the dry-run output
# broadcast/DeployTestnetV2.s.sol/<chainId>/dry-run/run-latest.json (use the non-dry-run file after a real deployment).
# Writes standard-input/<Contract>.json. Read-only: it compiles locally and sends nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
CHAIN="${1:-97}"
RUN="${2:-broadcast/DeployTestnetV2.s.sol/${CHAIN}/dry-run/run-latest.json}"
[ -f "$RUN" ] || { echo "missing $RUN: run forge script script/DeployTestnetV2.s.sol first (no --broadcast)"; exit 1; }
mkdir -p standard-input

# "<path>:<Contract>" for every MORE v2 contract that holds user funds or that Flap's factories call: the coin
# side, the periphery, the core (implementations cloned by the registry, governance, lens) and every linked library.
# MarketFactory is deployed after the coin launches (SPEC-V2 section 5 step 4), not by the deploy script, and
# RevenueDistributor and MarketBranding come from DeployRevenue.s.sol after that; their entries are skipped when the run
# has no address for them. Pass a later run file once they are deployed.
TARGETS=(
  "src/coin/CoinLauncherFactory.sol:CoinLauncherFactory"
  "src/coin/CoinVaultFactory.sol:CoinVaultFactory"
  "src/coin/CoinLauncher.sol:CoinLauncher"
  "src/coin/CoinVault.sol:CoinVault"
  "src/coin/FounderVesting.sol:FounderVesting"
  "src/coin/CoinVaultInfo.sol:CoinVaultInfo"
  "src/coin/CoinVaultSchema.sol:CoinVaultSchema"
  "src/periphery/MoreGateway.sol:MoreGateway"
  "src/periphery/SettlementVault.sol:SettlementVault"
  "src/periphery/MarketFactory.sol:MarketFactory"
  "src/periphery/MarketBranding.sol:MarketBranding"
  "src/periphery/CreatorDirectory.sol:CreatorDirectory"
  "src/revenue/RevenueDistributor.sol:RevenueDistributor"
  "src/core/MarketRegistry.sol:MarketRegistry"
  "src/core/RiskConfig.sol:RiskConfig"
  "src/core/Treasury.sol:Treasury"
  "src/core/LeveragePool.sol:LeveragePool"
  "src/core/StabilityPool.sol:StabilityPool"
  "src/core/DollarToken.sol:DollarToken"
  "src/core/LeverageToken.sol:LeverageToken"
  "src/core/MarketLens.sol:MarketLens"
  "src/libraries/LeverageMath.sol:LeverageMath"
  "src/libraries/PoolSwapLib.sol:PoolSwapLib"
  "src/libraries/PriceGuardLib.sol:PriceGuardLib"
  "lib/openzeppelin-contracts/contracts/governance/TimelockController.sol:TimelockController"
)

LIBS=$(python3 -I -c 'import json,sys; print(" ".join("--libraries " + l for l in json.load(open(sys.argv[1])).get("libraries", [])))' "$RUN")

for t in "${TARGETS[@]}"; do
  name="${t##*:}"
  # Address of the contract: its creation transaction, else the linked-library list of the run. Forge labels the
  # LeverageToken implementation "DollarToken" (identical creation code shape), so it is the second DollarToken
  # created, as in the MarketRegistry constructor arguments.
  addr=$(python3 -I -c 'import json,sys
d = json.load(open(sys.argv[1]))
name = sys.argv[2]
want = "DollarToken" if name == "LeverageToken" else name
a = [x["contractAddress"] for x in d["transactions"] if x.get("contractName") == want and x.get("contractAddress")]
if name == "LeverageToken":
    a = a[1:2]
elif name == "DollarToken":
    a = a[0:1]
if not a:
    a = [l.split(":")[2] for l in d.get("libraries", []) if l.split(":")[1] == name]
print(a[-1] if a else "")' "$RUN" "$name")
  if [ -z "$addr" ]; then
    case "$name" in
      MarketFactory | RevenueDistributor | MarketBranding)
        echo "skip $name (deployed after the coin launches)"; continue ;;
    esac
    echo "no address for $name in $RUN"; exit 1
  fi
  # shellcheck disable=SC2086
  forge verify-contract --show-standard-json-input $LIBS "$addr" "$t" > "standard-input/${name}.json"
  echo "$name $addr -> standard-input/${name}.json"
done
