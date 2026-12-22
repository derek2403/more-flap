#!/usr/bin/env bash
# Build, test and package the MORE Mini App with Flap's official template.
#
# Flap accepts a Mini App ZIP only when it comes from an unmodified checkout of the official template
# (flap-sh/flap-vault-component-template, branch main) at a published runtime. This script therefore
# keeps that checkout outside the source tree, copies flap-ui/miniapp/<app> into it, and runs the
# template's own commands for this target:
#
#   gen-ui-abis.mjs --check --package miniapp   VaultABI.ts and manifest signatures equal the compiled contracts
#   check-miniapp-abi.mjs     manifest <-> VaultABI.ts <-> Component.tsx <-> i18n.json consistency
#   backtest/sim.test.mjs     the strategy-backtest simulator (BACKTEST-CORE of Component.tsx) in Node
#   backtest/make-trace.mjs   --check: contracts/test/fixtures/backtest-trace.json matches the simulator (the Foundry
#                             test test/unit/backtest/BacktestTrace.t.sol replays it against LeveragePool)
#   yarn app:check <app>      Flap's source checker (blocking rules and review findings)
#   yarn typecheck            tsc --noEmit over the template, including the app
#   yarn app:e2e <app>        Playwright: PC, iPad and H5, guest and connected (six checks)
#   state-e2e.mjs             data states and flows against a mock host (flap-ui/dist/e2e/<app>-states)
#   yarn app:package <app>    freshness check against origin/main, then dist/<app>.zip
#   yarn app:verify-package   ZIP format and hashes
#
# The ZIP and the e2e report are copied to flap-ui/dist/. No transaction is sent by any step.
#
# Environment:
#   FLAP_WORK_DIR      template checkout to use (default: flap-ui/.template/main, git-ignored)
#   FLAP_TEMPLATE_DIR  optional existing official checkout with node_modules, used to seed WORK
#   APP                app folder under flap-ui/miniapp (default: more)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UI="$(cd "$HERE/.." && pwd)"
APP="${APP:-more}"
SRC="$UI/miniapp/$APP"
OUT="$UI/dist"
WORK="${FLAP_WORK_DIR:-$UI/.template/main}"
SEED="${FLAP_TEMPLATE_DIR:-}"
REPO="https://github.com/flap-sh/flap-vault-component-template"

RESULTS=()
summary() {
  echo
  echo "==== build-miniapp summary ($APP) ===="
  for r in "${RESULTS[@]}"; do echo "  $r"; done
}
step() {
  local name="$1"; shift
  echo
  echo "==> $name"
  local start=$SECONDS
  if "$@"; then
    RESULTS+=("PASS  $name ($((SECONDS - start)) s)")
  else
    RESULTS+=("FAIL  $name ($((SECONDS - start)) s)")
    summary
    exit 1
  fi
}

for f in Component.tsx VaultABI.ts manifest.json i18n.json; do
  [[ -f "$SRC/$f" ]] || { echo "missing $SRC/$f" >&2; exit 1; }
done

step "ABIs and manifest signatures match contracts/out (gen-ui-abis --check --package miniapp)" node "$HERE/gen-ui-abis.mjs" --check --package miniapp
step "source consistency (check-miniapp-abi)" node "$HERE/check-miniapp-abi.mjs" "$SRC"
step "backtest simulator tests (node --test backtest/sim.test.mjs)" node --test "$HERE/backtest/sim.test.mjs"
step "backtest trace fixture is current (make-trace --check)" node "$HERE/backtest/make-trace.mjs" --check

prepare_checkout() {
  mkdir -p "$(dirname "$WORK")"
  if [[ ! -d "$WORK/.git" ]]; then
    if [[ -n "$SEED" && -d "$SEED/.git" ]]; then
      git clone --quiet "$SEED" "$WORK"
      git -C "$WORK" remote set-url origin "$REPO"
    else
      git clone --quiet --branch main "$REPO" "$WORK"
    fi
  fi
  [[ "$(git -C "$WORK" remote get-url origin)" == "$REPO" ]] || { echo "origin of $WORK is not $REPO" >&2; return 1; }
  git -C "$WORK" fetch --quiet origin main
  # Only the scratch checkout is reset: it must equal official main before the app is copied in.
  git -C "$WORK" reset --quiet --hard
  git -C "$WORK" clean -fdq
  git -C "$WORK" checkout --quiet -B main origin/main
  git -C "$WORK" reset --quiet --hard origin/main
  echo "template main at $(git -C "$WORK" rev-parse --short HEAD), version $(node -p "require('$WORK/package.json').version")"

  local lock_sha; lock_sha="$(shasum -a 256 "$WORK/yarn.lock" | cut -d' ' -f1)"
  if [[ ! -f "$WORK/node_modules/.more-lock-sha" || "$(cat "$WORK/node_modules/.more-lock-sha")" != "$lock_sha" ]]; then
    if [[ -n "$SEED" && -d "$SEED/node_modules" && "$(shasum -a 256 "$SEED/yarn.lock" | cut -d' ' -f1)" == "$lock_sha" ]]; then
      echo "copying node_modules from $SEED (same yarn.lock)"
      rm -rf "$WORK/node_modules"
      cp -Rc "$SEED/node_modules" "$WORK/node_modules" 2>/dev/null || cp -R "$SEED/node_modules" "$WORK/node_modules"
    else
      (cd "$WORK" && yarn install --frozen-lockfile --silent)
    fi
    echo "$lock_sha" > "$WORK/node_modules/.more-lock-sha"
  fi
}
step "prepare official template checkout ($WORK)" prepare_checkout

install_app() {
  rm -rf "$WORK/src/vaults/$APP"
  mkdir -p "$WORK/src/vaults/$APP"
  cp "$SRC/Component.tsx" "$SRC/VaultABI.ts" "$SRC/manifest.json" "$SRC/i18n.json" "$WORK/src/vaults/$APP/"
  (cd "$WORK" && node scripts/vault-register.mjs "$APP" >/dev/null)
  grep -q "\"$APP\"" "$WORK/src/vaults/index.ts"
}
step "copy app into the template and register its preview route" install_app

in_work() { (cd "$WORK" && "$@"); }
step "yarn app:check $APP" in_work yarn --silent app:check "$APP"
step "yarn typecheck" in_work yarn --silent typecheck
step "yarn app:e2e $APP" in_work yarn --silent app:e2e "$APP"
# The template e2e reads the live chain, where MORE is not deployed yet, so it renders the read-failed screen
# only. state-e2e.mjs renders the data states and flows against a mock host (template runtime, UI and CSS).
step "state e2e (mock host: data states and flows)" node "$HERE/state-e2e.mjs" --target miniapp --work "$WORK" \
  --source "$WORK/src/vaults/$APP" --out "$OUT/e2e/$APP-states"
step "yarn app:package $APP" in_work yarn --silent app:package "$APP"
step "yarn app:verify-package dist/$APP.zip" in_work yarn --silent app:verify-package "dist/$APP.zip"

collect() {
  mkdir -p "$OUT"
  cp "$WORK/dist/$APP.zip" "$OUT/$APP.zip"
  if [[ -f "$WORK/dist/e2e/$APP/qa-report.json" ]]; then cp "$WORK/dist/e2e/$APP/qa-report.json" "$OUT/$APP-e2e-report.json"; fi
  ls -l "$OUT/$APP.zip"
  shasum -a 256 "$OUT/$APP.zip"
}
step "copy package to $OUT" collect
summary
