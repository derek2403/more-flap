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
bash flap-ui/scripts/build-miniapp.sh            # gen-ui-abis --check, app:check, typecheck, app:e2e, state e2e, app:package, verify
```

The script resets its template checkout to `origin/main`, copies `miniapp/more/` to `src/vaults/more`,
registers the preview route and runs the template's App commands. It writes `dist/more.zip` and
`dist/more-e2e-report.json`. MORE contract addresses are placeholders until deployment (see
`docs/BUILD-NOTES.md`); replace them in both `manifest.json` and `Component.tsx`.

The market lists (home, My Positions, markets I opened, commissions and rebates) read every registry page,
newest market first, 50 markets at a time, and show a "loading more" line until all are read. At most the
newest 400 markets are read (`LIST_MAX` in `Component.tsx`); older ones are left out with a notice. Sorting
covers every loaded market and the home pages only split the sorted list. The membership card reads
`RevenueDistributor.treasury()` through the `revenue-treasury` resolver and then `Treasury.revenueDistributor()`
to show whether rebates are active; its discount tiers mirror `RevenueDistributor.discountPercent`, which has no
view of its table.

Market branding (`IMarketBranding`, root `more-branding`, placeholder `0x…0a0009`; the generator reads the
interface artifact, which has the deployed contract's ABI): home cards, the market page and `/creator/<address>` show
a market's name, logo, banner, description, strategy, links and declared risk level in a dashed box labelled
"provided by the creator". The record is shown only when `factory()` is this app's MarketFactory, the record is
`current`, not `hidden`, and its author is the market's current creator; otherwise the generated label is shown. The
generated symbols, the stock, the full pool address with a copy control, the leverage settings and the fee parts are
always shown. Texts render through `IpfsText`, images through `IpfsImage`, links through `ExternalLink`. The creator
edits at `/market/<pool>/branding`: images upload with `sdk.uploadImage` on Upload, texts with `sdk.uploadText` on
Publish after a preview; fields are checked with the rules of `validate()` plus file type and size limits.
`brandingsOf` is read for the markets on the visible page only. The state e2e serves IPFS images from a mock
route (a CID containing `broken` answers 404) and texts from the fixture world; uploads are recorded, never sent.

Creator profiles and rankings (`ICreatorDirectory`, root `more-directory`, placeholder `0x…0a000a`; the generator reads
the interface artifact). `/creator/<address>` shows the wallet's picture, username, badge and text next to its full
address, its live figures, its reported figures, the markets it runs now (with branding, Trade and Stake) and the markets
it opened that others run now. Each market shows who opened it (reported) and who runs it now (live) separately.
`/creators` ranks every wallet in the directory list (at most the first 400) plus the factory creator of every loaded
market, settled ones included; it sorts by any column, best first or reversed, and unavailable values always sort last.
`/profile` edits the connected wallet's own profile: the username is checked with the contract's rule and against
`ownerOfUsername` and `isReserved` before the wallet opens, the picture uploads with `sdk.uploadImage` on Upload and the
text with `sdk.uploadText` on Save (an unchanged text keeps its CID). There is no badge control: the manifest does not
allow `setVerified`, so a wallet can never badge itself, and the badge is shown only when `verified` and not `hidden`.
Live figures come from the chain over every registry page: markets run now (live or closing) and current value locked,
which is `MarketFactory.closeStatus(pool).valueUsd` (collateral at the current price plus cash, so staked sUSD is never
added again); a market without a price is left out and counted in a note. Reported figures (markets opened, returns,
largest fall, volume, traders, survival rate) are labelled "reported by the MORE indexer" with their `asOf` time and show
as unavailable when `asOf` is 0, older than 48 hours, of a `STATS_VERSION` other than 1, `NO_RETURN`, `NO_DRAWDOWN`, or a
survival rate with no eligible market. A failed directory read leaves profiles empty and reported figures unavailable;
markets and live figures still show.

Strategy backtest on `/create` (`docs/BACKTEST.md`): **Run backtest** reads past prices with
`sdk.readBinanceTokenKlines` (the K-line URL is declared in `manifest.json` `endpoints`, for Flap's endpoint review) for 7D,
30D, 90D or 1Y, first for the market's own stock token on the app's chain, then, only for a BSC testnet mock listed in
`REFERENCE_HISTORY` (`mNVDAB` → NVDAB on chain 56), for that reference token, which the card labels. Flap's checker accepts
a fixed address only as a `walletContracts` root, so NVDAB is the read-only root `reference-nvdab` on chain 56 (one read,
`uiMultiplier()`, shown on the card) and `walletChains` is `[97, 56]`; no write is declared on chain 56. It replays the presets
and advanced strength on the slider band with the form's deposit split and fees, plus the pool without rebalancing, the
stock alone and a labelled hypothetical opening with $1,000 cash. The stock settings come from `RiskConfig.config` (new
read-only resolver `risk-config` under `more-registry`, `MarketRegistry.riskConfig()`) and funding from `Treasury.fees()`
(added to `revenue-treasury`); each falls back to labelled defaults. History is read only on the button, and a failed or
empty read leaves the rest of `/create` unchanged. The simulator is the `BACKTEST-CORE` region of `Component.tsx` (pure,
no imports):

```sh
node --test flap-ui/scripts/backtest/sim.test.mjs      # simulator tests in Node (Node 22.18+ type stripping)
node flap-ui/scripts/backtest/make-trace.mjs [--check] # contracts/test/fixtures/backtest-trace.json (synthetic prices)
(cd contracts && forge test --offline --match-path 'test/unit/backtest/*')  # replays the trace against LeveragePool
```

`build-miniapp.sh` runs the first two. The state e2e answers K-line reads from synthetic specs in the fixture world
(`w.klines` by `"<chainId>:<token>"`, `w.klineFail`, `w.klineHang`, `w.riskFail`, `w.feesFail`); no request leaves the page.

## Vault UI

```sh
node flap-ui/scripts/build-vault.mjs --work <scratch checkout> --cache <installed template checkout> \
  [--factory 0x… --token 0x…7777 --bstock 0x… --vault 0x…]
```

The script runs `gen-ui-abis --check`, resets its own template clone to `origin/main`, copies the four
files to `src/vaults/more-market` and runs `vault:register`, `vault:check`, `typecheck`, `vault:e2e`, the state e2e,
`vault:package` and `vault:verify-package`. It writes `dist/more-market.zip`,
`dist/more-market.qa-report.json` and `dist/more-market.build.json`. Without the address options the
package is a preview build (`previewBuild: true`) and must not be submitted.

## Data-state e2e (Mini App and Vault UI)

```sh
node flap-ui/scripts/state-e2e.mjs --target miniapp|vault --work <installed template checkout> [--only <name>]
```

`yarn app:e2e` and `yarn vault:e2e` read the live chain; until MORE is deployed they render only the
read-failed screen. `scripts/state-e2e.mjs` renders the real `Component.tsx` inside the template's own runtime
contexts (`src/sdk/runtimeStore.tsx`), UI components and Tailwind config, with a mock SDK whose reads come from
`scripts/state-e2e/<target>-fixtures.mjs`. It checks each state (loading, empty, read failed, populated, stale or
missing price, paused mints, inventory used up, wrong network, …) on PC, iPad and H5 in zh and on H5 in en, and
runs the flows (trade, approval and review, blocked actions, caps, revert messages) on H5, recording every host
call. A state may also list `steps` (click a preset, move a slider, wait for later list pages); they run on every
size before the checks. The Mini App fixtures can add markets beyond the first page (`many`) and make one market's
read hang or fail (`hangPools`, `failPools`). The creator directory mock holds profiles, creator and market reports,
the directory list and reserved names, and can fail all its reads (`dirFail`) or only the reports (`statsFail`). A step may also choose a file (`file: [selector, n, { name, mimeType, size }]`), and a
recorded call may be checked against a struct argument (compared as JSON). It applies the template's layout rules (`scripts/vault-e2e-layout.mjs`) and fails on any console error.
Nothing is written inside the template. `build-miniapp.sh` and `build-vault.mjs` run it after the template e2e;
reports and screenshots go to `dist/e2e/more-states/` and `dist/e2e/more-market-states/`.

Any Flap template checkout used by the scripts can go in `flap-ui/.template/` (the default for
`FLAP_TEMPLATE_DIR`), which git ignores.
