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
node flap-ui/scripts/check-miniapp-abi.mjs       # manifest, ABI, component calls, addresses, i18n and error messages agree
# FLAP_WORK_DIR: scratch template checkout (default flap-ui/.template/main)
# FLAP_TEMPLATE_DIR: optional installed official checkout to seed it from
bash flap-ui/scripts/build-miniapp.sh            # gen-ui-abis --check, app:check, typecheck, app:e2e, state e2e, app:package, verify
```

The script resets its template checkout to `origin/main`, copies `miniapp/more/` to `src/vaults/more`,
registers the preview route and runs the template's App commands. It writes `dist/more.zip` and
`dist/more-e2e-report.json`. MORE contract addresses are placeholders until deployment (see
`docs/BUILD-NOTES.md`); replace them in both `manifest.json` and `Component.tsx`.

`check-miniapp-abi.mjs` also requires every custom error in `VaultABI.ts` `errorsAbi` to have a plain message in
`Component.tsx` `ERROR_KEYS` (English and Chinese), or to be listed in its `UNREACHABLE` table with the reason no Mini
App write can raise it (governance, keeper, deploy and wiring errors). A new contract error fails the check until it is
sorted into one of the two. Today 90 of the 164 errors have a message and 74 are listed as unreachable.

The market lists (home, My Positions, markets I opened, commissions and rebates) read every registry page,
newest market first, 50 markets at a time, and show a "loading more" line until all are read. At most the
newest 400 markets are read (`LIST_MAX` in `Component.tsx`); older ones are left out with a notice. Sorting
covers every loaded market and the home pages only split the sorted list. List rows are read without the two
`depositStatus` probes; only the cards on screen (and the markets listed on `/me`) are probed for their open or
closed chip, and a full list pass repeats every three minutes, to keep the read load per screen bounded.

Opening a market (`/create`) shows and approves exactly `MarketFactory.stakeFor(stock)`: the launch stake plus 25 %
(`slotStepBps`) for every unsettled market of that stock. The card shows the amount, the stock's open markets as
"n / 16" (`MarketRegistry.activeCount`, `MAX_ACTIVE`) and a "this stock is full" state at 16. The amount is read again
right before the approval; if it changed (another market of the stock opened or settled), nothing is approved and the
new amount is named. If it cannot be read, no amount is shown and opening waits. Taking over a closing market works the
same with `MarketFactory.takeOverStake(pool)`. The flat `launchStake` is no longer read or shown.

Announced fee changes on the market page follow `MarketLens.feeNoticeStatus(factory, pool)`: pending (with the date
it takes effect and the last date it can be applied), ready (the only state with **Apply**), expired (said so, and the
creator can file the same change again) or invalid (no longer fits the platform fee; the creator picks new rates). If
the lens cannot be read, the factory's notice is shown with a note and the `applyFee` simulation refuses an expired
or invalid notice with its own message.

Creator-funded staking campaigns: while a campaign runs, its creator can replace it. The form states the rule of
`StabilityPool.startCampaign` (end no earlier, pay at least the running campaign's remaining daily amount) and checks it
with the same arithmetic before anything is approved, naming the shortest length or the smallest budget that passes.
The old sponsor's unpaid rest becomes refundable; any wallet with a refundable amount sees it with a claim button. The membership card reads
`RevenueDistributor.treasury()` through the `revenue-treasury` resolver and then `Treasury.revenueDistributor()`
to show whether rebates are active; its discount tiers mirror `RevenueDistributor.discountPercent`, which has no
view of its table.

Market branding (`IMarketBranding`, root `more-branding`, placeholder `0x…0a0009`; the generator reads the
interface artifact, which has the deployed contract's ABI): home cards, the market page and `/creator/<address>` show
a market's name, logo, banner, description, strategy, links and declared risk level in a dashed box labelled
"provided by the creator". The record is shown only when `factory()` is this app's MarketFactory, the record is
`current`, not `hidden`, and its author is the market's current creator; otherwise the generated label is shown. The
generated symbols, the stock, the full pool address with a copy control, the leverage settings and the fee parts are
always shown; a card shows branding only once its xSTOCK symbol is known. A standard market has no own creator rate,
so its card shows "platform and creator" as one part instead of a creator part of 0 %. Names render in a `<bdi>` and
texts in a `dir="auto"` box, so right-to-left text cannot reorder the facts around it. Texts render through
`IpfsText`, images through `IpfsImage`. Each link shows its full host on its own line above an "Open link" control
(`ExternalLink`); a link that is not a plain https URL, or carries a user name or password, is not opened and is shown
as unsupported. The creator edits at `/market/<pool>/branding`, which is offered only while the branding contract is
known to answer to this app's factory (a placeholder or unreadable contract gets no editor and no uploads): images
upload with `sdk.uploadImage` on Upload, texts with `sdk.uploadText` on Publish after a preview. Fields are checked
with the contract's rules (the name check mirrors `MarketBranding._forbidden` exactly), and before any text is
uploaded the editor checks again that the wallet still runs the market and calls the contract's `validate()`. A
settled market's creator can still remove its branding. Both editors warn that pictures and texts are public, stay on
IPFS and are published with any location or camera data in the file.
`brandingsOf` is read for the markets on the visible page only. The state e2e serves IPFS images from a mock
route (a CID containing `broken` answers 404) and texts from the fixture world; uploads are recorded, never sent.

Creator profiles and rankings (`ICreatorDirectory`, root `more-directory`, placeholder `0x…0a000a`; the generator reads
the interface artifact). `/creator/<address>` shows the wallet's picture, username, badge and text next to its full
address, its live figures, its reported figures, the markets it runs now (with branding, Trade and Stake) and the markets
it opened that others run now. Each market shows who opened it (reported) and who runs it now (live) separately.
`/creators` lists the factory creator of every loaded market (settled ones included), every wallet the indexer reports
as a market's opener, and the directory list. The directory is scanned up to 2,000 entries: every wallet with reported
figures is kept, then wallets with only a profile up to 400 in all, so cheap profile entries cannot push real creators
out. Only wallets with a market or reported figures get a rank; profile-only wallets are listed after them, unranked
("–"), whatever the order. It sorts by any column, best first or reversed, and unavailable values always sort last.
Value locked and markets run now are "unavailable" (never $0) while the market list is incomplete or unreadable.
`/profile` edits the connected wallet's own profile: the username is checked with the contract's rule and against
`ownerOfUsername` and `isReserved` before the wallet opens, the picture uploads with `sdk.uploadImage` on Upload and the
text with `sdk.uploadText` on Save (an unchanged text keeps its CID); nothing can be uploaded or saved while the current
profile cannot be read. There is no badge control: the manifest does not allow `setVerified`, so a wallet can never
badge itself, and the badge is shown only when `verified`, not `hidden`, and a verifier is appointed (`verifier()` not
zero). A return capped at `type(int32).max` is shown as "more than" that figure.
Live figures come from the chain over every registry page: markets run now (live or closing) and current value locked,
which is `MarketFactory.closeStatus(pool).valueUsd` (collateral at the current price plus cash, so staked sUSD is never
added again); a market without a price is left out and counted in a note. Reported figures (markets opened, returns,
largest fall, volume, traders, survival rate) are labelled "reported by the MORE indexer" with their `asOf` time and show
as unavailable when `asOf` is 0, older than 48 hours, of a `STATS_VERSION` other than 1, `NO_RETURN`, `NO_DRAWDOWN`, or a
survival rate with no eligible market. A failed directory read leaves profiles empty and reported figures unavailable;
markets and live figures still show.

Strategy backtest on `/create` (`docs/BACKTEST.md`): **Run backtest** reads past prices with
`sdk.readBinanceTokenKlines` (the K-line URL is declared in `manifest.json` `endpoints`, for Flap's endpoint review) for 7D,
30D, 90D or 1Y, for the market's own stock token on the app's chain only, paging backwards with `endTime` (Binance refuses
`startTime` together with `endTime`), with a 15 s limit after which the card offers Retry. There is no reference token and
`walletChains` is `[97]`: on BSC testnet the stocks are test tokens Binance has no prices for, so the card says history is
unavailable there (a refused read is shown as "no history", not as a failure). It replays the presets
and advanced strength on the slider band with the form's deposit split and fees, plus the pool without rebalancing, the
stock alone and a labelled hypothetical opening with $1,000 cash. The stock settings come from `RiskConfig.config` (new
read-only resolver `risk-config` under `more-registry`, `MarketRegistry.riskConfig()`) and funding from `Treasury.fees()`
(added to `revenue-treasury`); each falls back to labelled defaults. History is read only on the button, and a failed or
empty read leaves the rest of `/create` unchanged. The simulator is the `BACKTEST-CORE` region of `Component.tsx` (pure,
no imports):

```sh
node --test flap-ui/scripts/backtest/sim.test.mjs      # simulator tests in Node (Node 22.18+ type stripping)
node flap-ui/scripts/backtest/make-trace.mjs [--check] # contracts/test/fixtures/backtest-trace.json (synthetic prices)
(cd contracts && forge test --offline --match-path 'test/unit/backtest/*')  # replays the traces and redeems against LeveragePool
```

`build-miniapp.sh` runs the first two. The state e2e answers K-line reads from synthetic specs in the fixture world
(`w.klines` by `"<chainId>:<token>"`, `w.klineFail`, `w.klineHang`, `w.klineRefuse`, `w.riskFail`, `w.feesFail`); no request
leaves the page. Like the live endpoint, the mock refuses a query with `startTime` ("illegal parameter") and answers
`endTime`-only pages whose bars close when the next opens, the last one still in progress.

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
recorded call may be checked against a struct argument (compared as JSON). A step `{ act: name }` runs the fixture's
`acts[name](world)` mid-flow (for example a takeover between the preview and Publish, or a bond that grows before Open),
and `--only` takes a comma-separated list of names. It applies the template's layout rules (`scripts/vault-e2e-layout.mjs`) and fails on any console error.
Nothing is written inside the template. `build-miniapp.sh` and `build-vault.mjs` run it after the template e2e;
reports and screenshots go to `dist/e2e/more-states/` and `dist/e2e/more-market-states/`.

Any Flap template checkout used by the scripts can go in `flap-ui/.template/` (the default for
`FLAP_TEMPLATE_DIR`), which git ignores.

## Mini App: manual review notes for the Flap submission

- **Creator-controlled outbound links.** `ExternalLink` destinations on market pages come from `MarketBranding.links`,
  set by each market's current creator. The contract limits them to at most 4 links of 9 to 128 bytes of printable
  ASCII starting with `https://`, without `"` `'` `<` `>` `\` or a backtick. The app also requires a parseable https URL
  with no user name or password and shows the full host next to each link; anything else is not opened. The checker
  does not raise a `manual-review/external-link` item for these dynamic destinations, so the submission must name them.
- **Dynamic IPFS content.** `IpfsImage`, `IpfsText` and `sdk.readIpfsText` CIDs come from `MarketBranding` and
  `CreatorDirectory` records written by creators and wallets (the checker reports them as `manual-review/ipfs-content`).
  Records hidden by the moderator are not shown.
- **Uploads.** `sdk.uploadImage` and `sdk.uploadText` run only from a visible button, after type and size checks. The
  files are published as chosen: the app cannot strip camera or location data without browser APIs the checker blocks,
  so the editors warn about it. Whether Flap strips or scans uploads is an open question for Flap.
- **Endpoint.** The backtest's Binance K-line endpoint (`manifest.endpoints`, the only one) is described in
  `docs/BACKTEST.md`. No chain other than 97 is declared.

## Mini App: what must happen outside the code before each feature is live

| Feature | Outstanding |
| --- | --- |
| Everything | Deploy the v2 contracts and replace the placeholder addresses `0x…0a0001` to `0x…0a000a` in both `manifest.json` (`walletContracts`) and `Component.tsx` (the constants at its top), then run `gen-ui-abis --check` and `check-miniapp-abi`. Flap review of the package, its `walletContracts` roots and resolvers (`revenue-treasury`, `risk-config` included) and runtime 0.1.39-next.0 or later. |
| Markets, opening, takeover | `MarketFactory` must be the registry's closer and an allowed market creator (otherwise opening and closing are refused with "not allowed" messages). The bond step (`slotStepBps`, 25 %) and `launchStake` are governance settings; the app reads them through `stakeFor` / `takeOverStake`. |
| Fee notices | `MarketLens` with `feeNoticeStatus` deployed next to the factory (an older lens makes the page fall back to the factory's notice). |
| Campaigns | The market coin set as each StabilityPool's extra reward token (otherwise every campaign is refused). |
| Branding | Deploy `MarketBranding` for the final `MarketFactory` (until its `factory()` answers with this app's factory, nothing is shown or editable). The timelock appoints a moderator with a written policy. Flap media review: upload route, accepted types and sizes, scanning, metadata. |
| Profiles and badges | Deploy `CreatorDirectory` and reserve the initial names. The timelock appoints a verifier with a published process (no badge is shown while `verifier()` is zero) and a moderator. |
| Reported figures and rankings | Host the indexer (`indexer/`) with a start block and monitoring, and have the timelock appoint a dedicated reporter key. Until reports arrive every reported figure shows "unavailable"; reports older than 48 hours show as stale. |
| Strategy backtest | Flap's endpoint review of the Binance K-line URL and `sdkFeatures.binanceTokenMarketData`. Real history needs a stock token Binance covers (BNB Chain, a future mainnet build); on BSC testnet the card shows "unavailable" (see `docs/BACKTEST.md`). |
| Membership rebates | The Treasury must name the deployed `RevenueDistributor` (`revenueDistributor()`); until then new MORE stakes are blocked in the app. |
