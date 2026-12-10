# flap-ui

Front ends for MORE on Flap, built from Flap's official template (`flap-vault-component-template`,
branch `main`). Plan: `docs/UI-PLAN.md`; template research: `docs/research/flap-ui.md`.

| Path | Contents |
| --- | --- |
| `miniapp/more/` | Mini App (Flap App v2, slug `more`): `Component.tsx`, `VaultABI.ts` (ABI from the SPEC-FLAP signatures), `manifest.json`, `i18n.json` (zh, en). |
| `launcher/more-launcher/` | Launcher UI package source: exactly `Component.tsx`, `i18n.json` (zh, en, ko), `manifest.json`. |
| `launcher/LauncherABI.json` | MarketLauncher ABI from the SPEC-FLAP signatures (regenerate from the compiled contract later). |
| `vault/` | Vault UI: lets users interact with a deployed MORE vault. |
| `scripts/` | Build and helper scripts. |
| `dist/` | Build output (git-ignored): packages, reports, e2e screenshots. |

## Launcher UI

```sh
# An official template checkout on main after `yarn install --frozen-lockfile` (Node 22+, Yarn 1.22).
export FLAP_TEMPLATE_DIR=/path/to/flap-vault-component-template
node flap-ui/scripts/launcher-abi.mjs            # regenerate launcher/LauncherABI.json
node flap-ui/scripts/build-launcher.mjs          # check, lint, typecheck, e2e, package
# optional: MORE_LAUNCHER_FACTORY=0x… MORE_LAUNCHER_CHAIN_ID=97 (replaces the placeholder factory)
```

The build adds a temporary git worktree next to the template checkout, stages the three files under
`examples/launcher-runtime/more-launcher`, runs `yarn launcher:check-source`, `yarn lint`,
`yarn typecheck`, `scripts/launcher-e2e.mjs` (the template has no Launcher e2e) and
`yarn launcher:package`, then writes `dist/more-launcher-launcher.zip`,
`dist/more-launcher-launcher.report.json` and `dist/e2e/more-launcher/`.

## Mini App

```sh
node flap-ui/scripts/check-miniapp-abi.mjs       # manifest, ABI, addresses and i18n agree
# FLAP_WORK_DIR: scratch template checkout (default flap-ui/.template/main)
# FLAP_TEMPLATE_DIR: optional installed official checkout to seed it from
bash flap-ui/scripts/build-miniapp.sh            # app:check, typecheck, app:e2e, app:package, verify
```

The script resets its template checkout to `origin/main`, copies `miniapp/more/` to `src/vaults/more`,
registers the preview route and runs the template's App commands. It writes `dist/more.zip` and
`dist/more-e2e-report.json`. MORE contract addresses are placeholders until deployment (see
`docs/BUILD-NOTES.md`); replace them in both `manifest.json` and `Component.tsx`.

Any Flap template checkout used by the scripts can go in `flap-ui/.template/` (the default for
`FLAP_TEMPLATE_DIR`), which git ignores.
