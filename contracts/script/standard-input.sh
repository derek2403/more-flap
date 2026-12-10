#!/usr/bin/env bash
# Generates the standard-input.json files Flap asks for at its step 5 ("post factory addresses and
# standard-input.json, identical to the audited build") from a DeployTestnet run.
#
#   ./script/standard-input.sh [chainId] [run-json]
#
# chainId defaults to 97. run-json defaults to the dry-run output
# broadcast/DeployTestnet.s.sol/<chainId>/dry-run/run-latest.json (use the non-dry-run file after a real deployment).
# Writes standard-input/<Contract>.json. Read-only: it compiles locally and sends nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
CHAIN="${1:-97}"
RUN="${2:-broadcast/DeployTestnet.s.sol/${CHAIN}/dry-run/run-latest.json}"
[ -f "$RUN" ] || { echo "missing $RUN: run forge script script/DeployTestnet.s.sol first (no --broadcast)"; exit 1; }
mkdir -p standard-input

# "<path>:<Contract>" for every MORE contract on the Flap side, plus its implementations and libraries.
TARGETS=(
  "src/launch/MarketLauncherFactory.sol:MarketLauncherFactory"
  "src/launch/MarketVaultFactory.sol:MarketVaultFactory"
  "src/launch/MarketLauncher.sol:MarketLauncher"
  "src/launch/MarketVault.sol:MarketVault"
  "src/launch/MarketRouter.sol:MarketRouter"
  "src/launch/FlapConfig.sol:FlapConfig"
  "src/launch/LaunchMath.sol:LaunchMath"
  "src/launch/LauncherInfo.sol:LauncherInfo"
  "src/launch/LauncherOpen.sol:LauncherOpen"
  "src/launch/VaultCycleLib.sol:VaultCycleLib"
  "src/launch/MarketVaultInfo.sol:MarketVaultInfo"
)

LIBS=$(python3 -I -c 'import json,sys; print(" ".join("--libraries " + l for l in json.load(open(sys.argv[1])).get("libraries", [])))' "$RUN")

for t in "${TARGETS[@]}"; do
  name="${t##*:}"
  addr=$(python3 -I -c 'import json,sys
d = json.load(open(sys.argv[1]))
a = [x["contractAddress"] for x in d["transactions"] if x.get("contractName") == sys.argv[2] and x.get("contractAddress")]
print(a[-1] if a else "")' "$RUN" "$name")
  [ -n "$addr" ] || { echo "no address for $name in $RUN"; exit 1; }
  # shellcheck disable=SC2086
  forge verify-contract --show-standard-json-input $LIBS "$addr" "$t" > "standard-input/${name}.json"
  echo "$name $addr -> standard-input/${name}.json"
done
