# flap-ui

Front ends for MORE on Flap, built from Flap's official template (`flap-vault-component-template`,
branch `main`). Plan: `docs/UI-PLAN.md`; template research: `docs/research/flap-ui.md`.

| Path | Contents |
| --- | --- |
| `miniapp/more/` | Mini App (Flap App v2, slug `more`): `Component.tsx`, `VaultABI.ts` (generated), `manifest.json` (its `walletContracts` signatures are generated), `i18n.json` (zh, en). |
| `launcher/more-launcher/` | Launcher UI package source: exactly `Component.tsx`, `i18n.json` (zh, en, ko), `manifest.json`. |
| `launcher/LauncherABI.json` | Compiled MarketLauncher ABI (generated), used to check the Launcher manifest. |
| `vault/more-market/` | Vault UI: `Component.tsx`, `VaultABI.ts` (generated), `manifest.json`, `i18n.json` (zh, en). |
| `scripts/` | ABI generator, consistency check and build scripts. |
| `dist/` | Build output (git-ignored): packages, reports, e2e screenshots. |

## ABIs from the compiled contracts

```sh
(cd contracts && forge build)
node flap-ui/scripts/gen-ui-abis.mjs             # write; add --check to compare only
```

`scripts/gen-ui-abis.mjs` (with `scripts/forge-abi.mjs`) reads `contracts/out` and writes
`launcher/LauncherABI.json`, `miniapp/more/VaultABI.ts`, the allow, read and resolver signatures of
`miniapp/more/manifest.json`, and `vault/more-market/VaultABI.ts`. Its lists name only the functions each
UI calls; a function missing from the compiled ABI fails the run. Signatures keep the compiled parameter
names, so decoded structs have the contract's field names. Every build script runs it with `--check`.

## Launcher UI

```sh
# An official template checkout on main after `yarn install --frozen-lockfile` (Node 22+, Yarn 1.22).
export FLAP_TEMPLATE_DIR=/path/to/flap-vault-component-template
node flap-ui/scripts/build-launcher.mjs          # ABI check, check-source, lint, typecheck, e2e, package
# optional: MORE_LAUNCHER_FACTORY=0x… MORE_LAUNCHER_CHAIN_ID=97 (replaces the placeholder factory)
```

The build checks that `LauncherABI.json` is current and that every manifest read and action exists in it
with the shape the Launcher host accepts. It then adds a temporary git worktree next to the template
checkout, stages the three files under `examples/launcher-runtime/more-launcher`, runs
`yarn launcher:check-source`, `yarn lint`, `yarn typecheck`, `scripts/launcher-e2e.mjs` (the template has
no Launcher e2e) and `yarn launcher:package`, and writes `dist/more-launcher-launcher.zip`,
`dist/more-launcher-launcher.report.json` and `dist/e2e/more-launcher/`.

## Mini App

```sh
node flap-ui/scripts/check-miniapp-abi.mjs       # manifest, ABI, component calls, addresses and i18n agree
# FLAP_WORK_DIR: scratch template checkout (default flap-ui/.template/main)
# FLAP_TEMPLATE_DIR: optional installed official checkout to seed it from
bash flap-ui/scripts/build-miniapp.sh            # gen-ui-abis --check, app:check, typecheck, app:e2e, app:package, verify
```

The script resets its template checkout to `origin/main`, copies `miniapp/more/` to `src/vaults/more`,
registers the preview route and runs the template's App commands. It writes `dist/more.zip` and
`dist/more-e2e-report.json`. MORE contract addresses are placeholders until deployment (see
`docs/BUILD-NOTES.md`); replace them in both `manifest.json` and `Component.tsx`.

## Vault UI

```sh
node flap-ui/scripts/build-vault.mjs --work <scratch checkout> --cache <installed template checkout> \
  [--factory 0x… --token 0x…7777 --bstock 0x… --vault 0x…]
```

The script runs `gen-ui-abis --check`, resets its own template clone to `origin/main`, copies the four
files to `src/vaults/more-market` and runs `vault:register`, `vault:check`, `typecheck`, `vault:e2e`,
`vault:package` and `vault:verify-package`. It writes `dist/more-market.zip`,
`dist/more-market.qa-report.json` and `dist/more-market.build.json`. Without the address options the
package is a preview build (`previewBuild: true`) and must not be submitted.

Any Flap template checkout used by the scripts can go in `flap-ui/.template/` (the default for
`FLAP_TEMPLATE_DIR`), which git ignores.
