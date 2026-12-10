# Flap UI targets: research notes for MORE

Researched on 2026-12-09. This page covers the three UI surfaces MORE must ship on Flap: the **Mini App** (Flap App v2), the **Launcher UI** (Pool Launch launch page), and the **Vault UI** (the market panel on a token's tax-info page). It records what each one needs, what the template's own checkers enforce, and a proposed screen list for MORE.

Tags used below:

- **[verified]**: read in the source named, and where possible confirmed by running the template's checker.
- **[docs]**: stated in Flap's documentation or template docs, not tested here.
- **[unverified]**: inferred or not yet confirmed. Ask Flap before relying on it.

## 0. Sources

| Ref | Source | Version read |
| --- | --- | --- |
| T | `github.com/flap-sh/flap-vault-component-template`, branch `main` | commit `9df27fe`, template and runtime `0.1.53` |
| TL | same repo, branch `test/pool-launch-developer-preview` | commit `3a7fa02`, template `0.1.42` |
| E | `github.com/flap-sh/FlapPoolLaunchVaultExample` | commit `29334f6` |
| D1 | https://docs.flap.sh/en/flap/v2/developers/flap-apps | fetched 2026-12-09 |
| D2 | https://docs.flap.sh/en/flap/v2/developers/pool-launch/build-on-pool-launch | fetched 2026-12-09 |
| C, O | Published Corla and ONE Mini App artifacts (manifest, i18n and bundle), found through the registry record embedded in `https://flap.sh/apps/corla` and `https://flap.sh/apps/one` | versions `v20261203094824208_mint-launchpad_95a79febcf5a` and `v20261204075811436_one_526c6cde64b8` |

Key template files: `examples/launcher-runtime/README.md`, `examples/launcher-runtime/testnet-example.md`, `examples/launcher-runtime/developer-testnet-onboarding.zh-CN.md`, `examples/launcher-runtime/*/` (three Launcher demos), `scripts/launcher-check-source.mjs`, `scripts/launcher-component-policy.mjs`, `docs/from-zero-mini-app.md`, `docs/mini-app-wallet.md`, `docs/mini-app-routing.md`, `docs/standalone-mini-apps.md`, `src/sdk/appWalletPolicy.mjs`, `scripts/standalone-wallet-policy.mjs`, `docs/manifest.md`, `docs/from-zero-vault-ui.md`, `docs/resolved-contracts.md`, `src/sdk/resolvedContractPolicy.mjs`, `docs/safety-boundaries.md`, `docs/artifact-intake.md`, `docs/launch-config.md`, `docs/sdk.md`, `src/sdk/types.ts`.

Everything third-party was cloned or downloaded to the session scratchpad, not into this repo.

## 1. Which branch to use

- Use **`main`** for all three targets. **[verified]** The Chinese Launcher handoff guide (TL and T, `developer-testnet-onboarding.zh-CN.md` §1) says that if you used `test/pool-launch-developer-preview` before, you should move the Launcher source to the latest official `main` before packaging.
- `main` has `yarn launcher:package`. The test branch does not: running it there fails with `Command "launcher:package" not found`. **[verified]**
- Toolchain: Node.js 24 (the `package.json` engine is `>=22`) and Yarn Classic `1.22.22`, with `yarn install --frozen-lockfile`. **[verified]** Node v24.19.0 was used here.
- Mini App and Vault UI ZIPs carry provenance: the exact published `@flapsdk/vault-runtime` version and npm `gitHead`, plus an unmodified official `main` checkout. Local SDK edits, forks or private canaries are rejected (`package/runtime-unpublished`). **[docs]** (T `docs/from-zero-mini-app.md` §6–7, `docs/artifact-intake.md`.) MORE's UI sources must therefore be copied into a clean official checkout for checking and packaging. They cannot be packaged from a fork.

## 2. The three targets at a glance

| | Mini App (App v2) | Launcher UI | Vault UI |
| --- | --- | --- | --- |
| Where it runs | `/apps/{slug}` and subroutes | `/create/launcher?factory=…` (creation) and `/launcher/{launcher}` (detail) | `/{bnb or bnb-testnet}/{token}/taxinfo`, inside the host's "Vault Information" frame |
| Bound to | nothing (`match.bindings: []`) | one chain plus one Launcher Factory | chain plus Vault Factory (factory mode) |
| Files | `Component.tsx`, `manifest.json`, `VaultABI.ts`, `i18n.json` | `Component.tsx`, `manifest.json`, `i18n.json` (exactly these three) | `Component.tsx`, `manifest.json`, `VaultABI.ts`, `i18n.json` (+ optional `LaunchConfig.tsx`) |
| Locales | as declared in `manifest.i18n` (Corla ships `en`, `zh` only) | **`en`, `zh` and `ko` are all required** | as declared in `manifest.i18n` |
| Wallet | full SDK `useFlapSdk({ chainId })`, limited by `walletContracts` | host bridge only: zero-argument actions and the create call | `useFlapSdk()`, raw writes limited to the Vault, token, factory and declared targets |
| Commands | `app:check / app:e2e / app:package / app:verify-package` | `launcher:check-source` then `launcher:package` | `vault:register / vault:check / vault:e2e / vault:package / vault:verify-package` |
| Package | `dist/<slug>.zip`, source format 7 | `dist/<artifactId>-launcher.zip`, three root files | `dist/<folder>.zip`, source format 6 |

Pool Launch "accepts only the Launcher flow for now". Every launch must deploy a Launcher through `Portal.newLauncher`, and a Launcher page can redirect to a Mini App subpage, at most once per visit. **[docs]** (D2 §2.) No default Launcher Config or Launcher page exists yet, so MORE must provide its own. **[docs]** (D2.)

## 3. Mini App (Flap App v2)

### 3.1 File layout

```text
src/vaults/<slug>/            # in the template checkout; the folder name equals the slug
  Component.tsx               # default export: the whole app
  VaultABI.ts                 # parsed ABI fragments (parseAbi); filename kept for tooling
  manifest.json
  i18n.json
```

`yarn app:scaffold <slug>` creates the folder and registers the local preview route in `src/vaults/index.ts`. **[verified]** No helper files, sub-folders or relative imports other than `./VaultABI` are allowed. Shared code must live inside `Component.tsx`. **[docs]** (T `docs/manifest.md` "ABI Requirement", `docs/safety-boundaries.md`.) Allowed imports are `react`, `viem`, `decimal.js`, `lucide-react`, `@/src/sdk` and `@/src/ui`. **[verified]** (T `scripts/vault-check.mjs` `ALLOWED_IMPORTS`.)

Local preview runs at `http://localhost:3000/<slug>`. Rendering fixtures are available at `?appSession=guest` and `?appSession=connected`, and do not authorize transactions. **[docs]**

### 3.2 Manifest

```json
{
  "schemaVersion": 2,
  "mode": "mini-app",
  "appModel": "standalone",
  "slug": "more",
  "artifactId": "vaultui_more_<26-char ULID>",
  "name": "MORE",
  "displayTitle": { "zh": "MORE 杠杆股票", "en": "MORE" },
  "match": { "bindings": [] },
  "i18n": ["zh", "en"],
  "walletChains": [97],
  "walletContracts": [ ... ]
}
```

- `slug`: 3–64 characters, lowercase kebab-case, not a reserved route. **It is immutable after first publication.** Keep `artifactId` unchanged across updates too. **[docs]** (T `docs/standalone-mini-apps.md`.) Whether the slug `more` is free is **[unverified]**.
- `displayTitle` needs both `zh` and `en`. It is the title shown on flap.sh. **[verified]** (checker message in T `scripts/vault-check.mjs`.)
- Optional: `endpoints` (reviewed HTTPS data endpoints), `capabilities: ["three-r3f-v1"]`. MORE needs neither.

### 3.3 Wallet contract allowlist (`walletChains`, `walletContracts`)

The rules below come from the parser shared by the checker and the host (T `src/sdk/appWalletPolicy.mjs`, `scripts/standalone-wallet-policy.mjs`). Each was confirmed against `yarn app:check` with probe manifests in the scratch checkout. **[verified]**

- `walletChains`: 1–8 unique chain IDs. Every contract's `chainId` must be listed.
- `walletContracts`: **at most 16 fixed root entries**. Each has a kebab-case `id` (≤64 characters), `chainId`, a non-zero `address`, optional `codeHash` (pins runtime bytecode), `allow` (write signatures), `read` (view/pure signatures) and, optionally, `maxValueWei`, `approvalSpenders`, `maxApprovalWei`, `erc20Approval`, `presaleApproval` and `resolvedContracts`. Corla and ONE both use exactly 16 roots.
- `allow` and `read`: at most 32 signatures each, ≤2048 characters each, no duplicate selectors.
- **Forbidden write names**: `execute`, `executeCall`, `executeBatch`, `multicall`, `delegatecall`, `setApprovalForAll`, `transferOwnership`, `acceptOwnership`, `upgradeTo*`, `setConfig`, `setSwapPath`, `setSplit`, `increaseAllowance` and `decreaseAllowance`, plus some fixed selectors. **MORE user-facing functions must not use these names.**
- A `payable` write requires `maxValueWei` (a positive decimal string). It caps each transaction, not the total.
- `approve` in `allow` requires `approvalSpenders` (1–8 fixed addresses) and a finite `maxApprovalWei`.
- `erc20Approval` on a fixed root lets the app approve tokens for that root (the root is the spender). `allowlist` holds 1–64 fixed token addresses, or `["*"]`, which gets its own review finding (`manual-review/any-erc20-approval`). `maxApprovalWei` must be below `2^256-1`. Use `sdk.readErc20Approval` and `sdk.approveErc20`. ONE uses this pattern: its fixed factory is the spender for whitelisted quote tokens and exposes `contributeERC20(uint256 index, uint256 amount)`. **[verified]** (O manifest.)
- `resolvedContracts` (≤8 per root): `resolver` is a view/pure function on the root with 0–32 inputs and exactly one `address` output. Writes must go through a genuine handle from `await sdk.resolveContract(id, args)`. Addresses from APIs or copied handles do not authorize anything. A dynamic target written by address fails `standalone-wallet/dynamic-target`.
- **`bytes` arguments**: allowed on a fixed root's `allow` list (a probe with `newLauncher(address,bytes)` passed, and Corla and ONE both list Portal `newLauncher`). **Not allowed** on resolved writes (`app-wallet/nested-calldata-not-allowed`) unless `writeConstraints` with `codeHash` pins exact lengths.
- Resolved `approve` with a fixed spender is allowed: `allow: ["function approve(address spender, uint256 amount) returns (bool)"]`, `approvalSpenders: [<fixed router>]` and `maxApprovalWei`. Corla uses this for per-launch quote tokens. A probe passed `app:check`.
- `useFlapSdk` must be called with an explicit `{ chainId }` (`standalone-wallet/explicit-chain`).
- Every declaration raises `manual-review/standalone-wallet`. Workbench shows the full policy to a human reviewer, and nothing is approved automatically. Upgrade authority for every declared contract must be explained in the handoff. **[docs]** (D1, T `docs/from-zero-mini-app.md` §6.)

ERC-20 reads of any address (`sdk.readErc20Metadata`, `sdk.readErc20Balance`) need no declaration. **[docs]** (T `docs/mini-app-wallet.md`.)

**Consequence for MORE (design input):** every per-market contract (launcher, LeveragePool, StabilityPool, sUSD, xSTOCK, NVDA2X) is dynamic. The Mini App therefore needs:

1. A fixed root (the MarketLauncherFactory or a MORE router) exposing index-based resolvers, for example `launcherAt(uint256)`, `marketAt(uint256)` and `tokenAt(uint256)`. This follows the ONE pattern.
2. A **fixed spender** for every ERC-20 approval. bStocks are a fixed whitelist, so `erc20Approval.allowlist` on the fixed router works. Per-market tokens (NVDA2X, sUSD) need a resolved `approve` with `approvalSpenders: [router]`, or no approval at all because the market contracts burn or pull them by role. **[unverified]** which option the contracts will choose. It must be settled with the contract design.
3. User write functions with plain value arguments (no `bytes`, no forbidden names).

### 3.4 Routing and deep links

- `useMiniAppRouter()` returns `{ pathname, segments, search, push, replace, back }`. Paths are relative to `/apps/{slug}`. External URLs, `..`, encoded separators and hashes are rejected. Unknown routes must render an app-made "unavailable" page. Routing grants no contract permission. **[docs]** (T `docs/mini-app-routing.md`.) The runtime advertises `sdkFeatures.miniAppRouting = 1`, and Corla and ONE both use it in production. **[verified]** (C, O bundles.)
- The preview keeps `lang` and `appSession` across navigation. **[docs]**
- **Inbound deep link from a Launcher page**: the Launcher detail calls `host.redirect("/apps/more/launch/<launcher>?side=…")`. The host carries `ref` and `lang` over, replaces the history entry and redirects at most once per visit. Appending `view=launcher` to the Launcher URL suppresses the redirect. **[docs]** (T `examples/launcher-runtime/README.md` "Redirect from Launcher details".)
- **Outbound link from a Mini App to a flap.sh page** (token page, tax-info page, Launcher page): **no in-host navigation API was found** in the Mini App SDK. **[verified]** (no redirect or navigate API in `src/sdk`.) Corla and ONE link to `https://flap.sh/bnb/<token>/taxinfo` through `ExternalLink` from `@/src/ui`. **[verified]** (C, O bundles.) `ExternalLink` first shows a "You are leaving FLAP" third-party warning. **[verified]** (T `src/ui/ExternalLink.tsx`.) This conflicts with the owner's rule of "no links to any outside website" in spirit. **Ask Flap** whether a Mini App can navigate to `/launcher/…` or `/{chain}/{token}/taxinfo` without the warning. Until then, MORE should keep every action inside the Mini App, as Corla and ONE do, and show contract addresses with `CopyButton`.
- Explorer links: `sdk.openExplorerTx(hash)`, `AddressLink`, or `window.open` to the current chain explorer only (bscscan.com or testnet.bscscan.com). **[docs]**

### 3.5 Full screen

The Mini App artifact area is full screen by design. No manifest field is needed. **[docs]** (T `res/content.json` "Mini App is a fullscreen business component", `AGENTS.md`.)

### 3.6 i18n format

`i18n.json` is one object per locale holding flat key-to-string maps, for example `{ "zh": { "markets.title": "市场" }, "en": { … } }`. Use `const { i18n } = useFlapSdk({ chainId })`, then `i18n.t(key, fallback?, params?)`. Placeholders take the form `{name}`. Every declared locale must define every key used. Hardcoded visible text in `Component.tsx` is flagged. Addresses or URLs inside `i18n.json` are also checked. **[verified]** (T `src/sdk/types.ts` `FlapI18n`, `docs/manifest.md` "Locale Validation", `docs/safety-boundaries.md`.) Corla and ONE use flat camelCase keys with `{amount}`-style placeholders. **[verified]**

### 3.7 Commands (run from the template root)

```sh
yarn app:scaffold <slug>
yarn dev                                   # http://localhost:3000/<slug>
yarn app:check <slug>
yarn playwright install chromium           # once
yarn app:e2e <slug>
yarn app:package <slug>                    # runs a freshness check against origin/main first
yarn app:verify-package dist/<slug>.zip
```

Results in the scratch checkout of `main`: **[verified]**

| Command | Result |
| --- | --- |
| `yarn app:check standalone-example` | ok, 0 blocking, verdict `package-ready` |
| `yarn app:check routing-example` | ok |
| `yarn app:e2e standalone-example` | ok in about 41 s. Six checks: PC 1440x900, iPad 834x1194 and H5 390x844, each as guest and connected. Writes `dist/e2e/<slug>/qa-report.json`, screenshots and traces |
| `yarn app:package standalone-example` | `dist/standalone-example.zip`, format 7, runtime `0.1.53`, gitHead `9df27fe…` |
| `yarn app:verify-package dist/standalone-example.zip` | ok. Entries: `flap-vault-package.json`, `package-metadata.json`, `qa/e2e-report.json`, `schemas/manifest.schema.json`, `config/mini-app-capability-profiles.json` and the four source files |
| `app:check` on a probe with Portal `newLauncher(address,bytes)`, a router with `erc20Approval` and resolvers | ok, with `manual-review/standalone-wallet` warnings |
| probe with `bytes` in a resolved write | blocked: `app-wallet/nested-calldata-not-allowed` |
| probe with `multicall(bytes[])` | blocked: `standalone-wallet/invalid-contracts` |

### 3.8 Submission

Submit only the generated ZIP to the App v2 testing Workbench, together with the slug, display titles, a feature summary, endpoint declarations and contract upgrade-authority notes. Testing happens on BNB Chain testnet (`testnet.flap.sh`). Contracts must pass an audit by a Flap partner firm. After review, Flap publishes the app at `https://flap.sh/apps/{slug}`. No on-chain registration is needed. **[docs]** (D1, T `docs/from-zero-mini-app.md` §6.)

### 3.9 Size limits

No source-size limit for Mini App or Vault UI packages was found in the checker, apart from audio (5 MiB per file, 12 MiB total) and 3D assets. **[verified]** (T `scripts/vault-check.mjs`.) Whether Workbench enforces another limit is **[unverified]**. For reference, Corla's built `component.mjs` is about 0.9 MB and ONE's about 2.1 MB (ONE includes 3D). **[verified]**

## 4. Launcher UI

### 4.1 Choosing the adapter

| `configContract` | Surfaces | Exports | Use |
| --- | --- | --- | --- |
| `launcher-detail/v1` | `["launcher-ui"]` | `Launcher` | detail only (the Launcher is created elsewhere, for example by a Mini App) |
| `launcher-config-preview/v1` | `["launcher-config", "launcher-ui"]` | `LauncherConfig`, `Launcher` | custom creation form plus detail on `/create/launcher` |
| `crowd-native-create/v1` | both | both | only the native adapter for Flap's demo factory `0xc574…0a38` on chain 97. Not usable for MORE |

The checker accepts any non-zero factory on chain 56 or 97 for the two generic adapters. **[verified]** (T `scripts/launcher-check-source.mjs` `checkWorkbenchProfile`.) Whether `launcher-config-preview/v1` is offered on mainnet in production, given the word "preview" in its name, is **[unverified]**.

For a project with a Mini App, the README's first option is a Mini App plus a lightweight `Launcher` detail that shows status or redirects. **[docs]** (T `examples/launcher-runtime/README.md` "Choose a creation flow".)

### 4.2 Files and manifest

Exactly three regular files, with nothing else in the folder:

```json
{
  "schemaVersion": 2,
  "kind": "launcher-ui",
  "artifactId": "more-launcher",
  "name": "MORE Launch",
  "chainId": 97,
  "factoryAddress": "<MarketLauncherFactory>",
  "configContract": "launcher-config-preview/v1",
  "surfaces": ["launcher-config", "launcher-ui"],
  "entry": "Component.tsx",
  "reads": { "...": { "functionName": "...", "returns": "uint256", "account": false } },
  "transactions": { "actions": { "open": "nonpayable", "withdraw": "nonpayable" } }
}
```

- `artifactId`: `^[a-z][a-z0-9-]{0,63}$`. This differs from the `vaultui_…` form. `name`: 2–100 characters. **[verified]**
- `reads`: up to 8 keys, or **16 when `transactions` is declared**. Keys start with a lowercase letter, followed by letters or digits. Each maps to a **zero-argument getter** on the Launcher instance returning a single `address`, `bool` or `uint256`. With `account: true`, the getter takes one `address` and the host passes the connected wallet. Results arrive in `context.snapshot`: addresses as lowercase strings, `uint256` as decimal strings, and `null` on failure or a zero address. **[verified]** (README and checker.)
- `transactions.actions`: **1–8 zero-argument methods** on the verified Launcher, each `payable` or `nonpayable`. Call them with `host.submit({ kind: "action", action, valueWei? })`. A probe with `escrowLeverage(uint256)` failed `launcher-source/transactions`, and zero-argument `openMarket`, `refund` and `withdraw` passed. **[verified]**
- `transactions.create: true`, allowed only on `launcher-config-preview/v1`, enables `host.quote()` (the factory creation fee), `host.findSalt()`, `host.encode(abiParams, values)` and `host.submit({ kind: "create", configuration, valueWei })`. The host wraps the call as `Portal.newLauncher(factory, data)`. **[docs]** The green presale example passes exactly the `quote()` value as `valueWei`. Whether a larger value can be sent, for example to include a BNB pool quote, is **[unverified]**.
- The Launcher UI has **no ERC-20 approval and no method arguments**. **MORE's escrow (bStock, amount, side) cannot be done on the Launcher page.** It must happen in the Mini App, which the Launcher page reaches through `host.redirect`. **[verified]**

### 4.3 Component contract

- `export function Launcher({ context, messages, host })`. `context` holds `previewOnly`, `locale`, `identity` (`chainId`, `factoryAddress`), `launcherAddress | null`, `snapshot | null` and `tokenTaxInfoHref`. `messages` is the selected locale's `Record<string,string>`. `host` offers `available`, `wallet` (`account`, `chainId`, `pendingHash`, `connect()`, `switchChain()`), `submit`, `checkReceipt(hash)`, `refresh()` and `redirect(path) => boolean`, each optional. **[verified]** (T `examples/launcher-runtime/green-presale-launcher/Component.tsx`.)
- `export function LauncherConfig({ context, messages, host })` is rendered at `/create/launcher`. It must name each prop it reads. Passing the whole props object is blocked. **[verified]** (T `scripts/launcher-component-policy.mjs`.)
- Submission results have status `success`, `pending`, `reverted` or `unverified`. Recheck with `host.checkReceipt(hash)`. After a successful create, call `host.openLauncher(launcherAddress)`. **[docs]**

### 4.4 Source rules (Launcher only, stricter than the other two targets)

These are from T `scripts/launcher-component-policy.mjs`, ported from Workbench. **[verified]**

- Forbidden identifiers: `window`, `document`, `globalThis`, `fetch`, `XMLHttpRequest`, `WebSocket`, `navigator`, `location`, `history`, `localStorage`, `sessionStorage`, `indexedDB`, `Worker`, `postMessage`, `eval`, `Function`, `require`, `process`, `Buffer`, `ethereum`, `writeContract`, `sendTransaction`, `request`, `constructor`, `__proto__`, **`setTimeout`, `setInterval`**, and others in the same list.
- Forbidden tags: `script`, `style`, `iframe`, `img`, `video`, `audio`, `link`, **`a`**, `form`, `meta` and similar, plus `src`, `href` and `dangerouslySetInnerHTML` attributes. No `url(...)`, `data:` or `http(s):` strings. The single exception is an `<a href={context.tokenTaxInfoHref}>` with `target="_blank"`, and only on `crowd-native-create/v1`.
- Use inline JSX styles only (no Tailwind classes, no `<style>`). Use inline SVG paths for icons. Use named React imports. No dynamic import. `new URL()` is blocked. Format dates with `Intl.DateTimeFormat(locale, opts).format(ms)` (called, not constructed).
- **Consequence:** a Launcher page cannot run a live countdown timer, because `setTimeout` and `setInterval` are forbidden. It shows the deadline as a date plus a "refresh" button that calls `host.refresh()`. The Mini App can show the live countdown.

### 4.5 Size and i18n limits

- Each file 1–256,000 bytes. The three files together ≤512,000 bytes, before compression. **[verified]**
- `i18n.json` must contain the **same non-empty keys in `en`, `zh` and `ko`**. At most 256 keys, each matching `^[A-Za-z][A-Za-z0-9_.-]{0,79}$`. Each message ≤2,000 characters. **[verified]** MORE must therefore ship Korean strings for the Launcher even though the product is Chinese-first.

### 4.6 What the Launcher list shows

The Launch Pages list (`/board?tab=launch-pages`) shows the raise target and pool-token ratio from the Launcher's `description()` JSON. **[docs]** (D2 §2; T `developer-testnet-onboarding.zh-CN.md` §5.) The JSON fields are `v` (number 1), `name`, `symbol`, `quoteToken`, `targetRaise`, `poolTokenRatio`, `titleZh`, `titleEn`, `summaryZh` and `summaryEn`. All values except `v` are strings, with amounts as decimal strings and addresses as lowercase hex. The read is capped at 200,000 gas and 4,096 bytes. It is display only. **[docs]** (D2.) The example base `LauncherBase.description()` in E builds this JSON. **[verified]** (E `src/flap/LauncherBase.sol`.)

### 4.7 Commands

```sh
yarn launcher:check-source "$dir"          # checks the three files and the manifest
yarn launcher:check-source --local "$dir"  # only for the separate launcher-local format
yarn typecheck
yarn launcher:package "$dir" [out.zip]     # main only; writes dist/<artifactId>-launcher.zip
```

Results: **[verified]**

| Command | Result |
| --- | --- |
| `launcher:check-source` on `launcher-detail-demo`, `green-presale-launcher` and `launcher-demo` (main and test branch) | ok |
| `launcher:check-source --local launcher-redirect-demo` | ok |
| `launcher:package examples/launcher-runtime/launcher-detail-demo` | `dist/launcher-detail-demo-launcher.zip`, three files, dated 2000-01-01, no extra fields |
| `yarn typecheck` (main and test branch) | passes |
| `yarn lint` (main) | passes, one existing `<img>` warning in a 3D example |

ZIPs made with other tools can fail `launcher-preview/zip-entry`. **[docs]**

### 4.8 Handoff and preview

Send Flap the ZIP, the chain, the Launcher Factory address, the ABI or source of the read getters, a real testnet Launcher address, the operations to test, and any redirect target path with its trigger. Flap builds the ZIP in Workbench and returns preview links using `artifactPath`, for example `/launcher/<launcher>?chain=bnb-testnet&kind=launcher-detail&artifactPath=…`. For normal routing, a caller with `AUDITOR_ROLE` maps the Launcher Factory to the Launcher artifact at scope 5, and the Vault Factory to a custom Vault UI at scope 3. **[docs]** (T `examples/launcher-runtime/README.md` "Preview and publish", `testnet-example.md`.) A companion Vault UI is submitted separately through the Vault UI workflow. **[docs]**

## 5. Vault UI

### 5.1 File layout and manifest

```text
src/vaults/<folder>/   Component.tsx  manifest.json  VaultABI.ts  i18n.json  [LaunchConfig.tsx]
```

```json
{
  "artifactId": "vaultui_<folder>_<ULID>",
  "name": "MORE Market",
  "layout": "fullscreen",
  "match": { "bindings": [ {
    "chainId": 97,
    "factoryAddress": "<MORE Vault Factory>",
    "tokenAddresses": ["<real deployed ERC-20 ending in 7777, test proof only>"],
    "externalContracts": [ { "address": "<bStock>", "label": "bStock NVDAB" } ],
    "resolvedContracts": [ ... ]
  } ] },
  "i18n": ["zh", "en"]
}
```

- `artifactId` must be `vaultui_<folder>_<ULID>`, and the folder segment must match the folder name. `vault:scaffold` generates it. **[docs]**
- Every manifest needs at least one binding `tokenAddresses` entry: a real deployed ERC-20 ending in `7777` or `8888`. In factory mode this is test proof only, not a production restriction. The production CA restriction is chosen in Workbench (`none`, `reserved` or `verified`). The public testnet proof CA is `0xf8ac72e7adefbce6ff22d9a9238512933e247777`. **[docs]** (T `docs/manifest.md`, `docs/from-zero-vault-ui.md`.) NVDA2X is a Flap tax token, so it will itself end in `7777`.
- Do **not** add `mode` (that is for token-bound v1 Mini Apps only), `id`, `version`, `actions`, `contracts`, `oracles` or `chainIds`. **[docs]**
- `layout: "fullscreen"` is allowed **only when Flap explicitly asks** for a full-screen Vault body. It raises `manual-review/fullscreen-layout`, and flap.sh keeps its own token header around the artifact. **[verified]** (probe output.) The owner's design calls for a full-screen Vault UI, so **MORE must request this in the mechanism review**. Without approval the default is a 768 px body.
- Optional `surfaces: ["vault-ui", "launch-config"]` with `LaunchConfig.tsx` renders the vault-configuration form at token launch from `vaultDataSchema()`. **[docs]** (T `docs/launch-config.md`.) MORE probably does not need it, because the MarketLauncherFactory fixes the vault data. **[unverified]**

### 5.2 Component contract and SDK

- Default export. `const sdk = useFlapSdk()` provides `context.chainId`, `tokenAddress`, `vaultAddress`, `factoryAddress`, `userAddress`, `tokenName`, `tokenSymbol`, `tokenImageUrl`, `explorerBaseUrl` and `host` (tax info, vault info, `riskLevel`, `marketPhase`). It also provides `wallet` (`isWrongNetwork`, `switchChain()`) and `i18n`. **[docs]** (T `docs/sdk.md`, `src/sdk/types.ts`.)
- SDK methods: `readContract`, `simulateContract`, `writeContract`, `waitForTx`, `getBlockNumber`, `getContractEvents` (at most 20,000 blocks of lookback, split into 1,000-block ranges), `refetch`, `openExplorerTx`, `resolveContract`, `readOracle` and others. **[docs]**
- Every `readContract`/`writeContract` call needs a `contract` label of `vault`, `token` or `nft`. **[verified]** (`contract-boundary/missing-contract-label`.)
- Multi-output view functions return tuple arrays, not objects. **[docs]**
- Refetch intervals must be ≥5,000 ms. **[verified]** (`performance/refetch-too-fast`.)

### 5.3 Required UI elements (blocking if missing)

- **Risk status**: read `riskLevel` with `readTaxVaultHostContext(context.host)` and render it within the **first three business rows**, before any hero, chart or large visual. Show a prominent warning if it is missing. Never hardcode "Low risk"; show it only when the host sets `riskLevel === 1`. The auditor's "Low Risk" badge is what sets this. **[verified]** (`risk-status/missing-host-risk-state`; T `docs/from-zero-vault-ui.md` step 4.)
- **Phase gating**: any write path must reference `context.host.marketPhase` or `isActionAvailableForPhase(...)`. **[verified]** (`manual-review/action-stage-gating`.)
- A wrong-network state that blocks writes is checked by E2E. **[verified]**

### 5.4 Contract-call boundary (important for MORE)

From T `docs/safety-boundaries.md` and `docs/resolved-contracts.md`, confirmed with a probe in the scratch checkout:

- Raw writes may target only the current Vault, token or factory, the payment, quote or dividend token, or a fixed address declared in the binding's `externalContracts`. A write to an address read from Vault state (for example `sUSD = vault.sUsd()`, then `approve`) is **blocked** (`contract-boundary/undeclared-contract-address`) and also flagged `manual-review/legacy-derived-write-target`. **[verified]**
- The policy says: "Do not use `externalContracts` for dynamic addresses learned from Vault state … add a Vault view or user-facing Vault proxy method instead." **[docs]**
- `resolvedContracts` (Vault UI flavour, declared per factory binding): at most 8. `label` must be `vault`, `token` or `nft` (a probe with another label failed `resolved-contract/invalid-label`). The resolver is a view on **the Vault** with **1–32 inputs** (a zero-input resolver is invalid) and one `address` output. At most 16 `allow` writes, no `bytes` arguments, and **no approvals**. Optional fixed checks are `owner`, `ownerOf`, `recipient` and `balance`. **[verified]**
- `approve` on a fixed, declared bStock with spender `context.vaultAddress` passed the checker, with a `manual-review/external-contract` review item. **[verified]**

**Consequence for MORE (design input):** the MarketVault (`context.vaultAddress`) must be the single user entry point for the Vault UI. It should offer proxy methods with plain arguments for mint and redeem of NVDA2X, deposit and stake for sUSD, unstake, sUSD redeem, claim and pair exit. Approvals should be limited to bStock (declared in `externalContracts`, one entry per whitelisted bStock per chain) and the market token (`context.tokenAddress`). sUSD and xSTOCK must never need a user approval inside the Vault UI. Either the market contracts move or burn them by role, or the user's sUSD stays staked inside the market. **[unverified]** whether the bStock counts as the "quote token" raw target if Flap enables a bStock quote on mainnet. Adding a new bStock to the whitelist requires a new Vault UI release, because `externalContracts` is fixed per artifact.

### 5.5 Other boundaries

No `fetch` unless the endpoint is declared and reviewed. No localStorage, clipboard (use `CopyButton`) or `window.open` except to the explorer. No raw `<iframe>`. At most one `ReviewedFrame` chart (TradingView, DexScreener or GeckoTerminal) with a static URL. No remote images. No local imports except `./VaultABI` (and `./LaunchConfig`). No hardcoded addresses unless declared. Addresses and URLs inside `i18n.json` are scanned too. External links to sites other than the explorer or `x.com` must use `ExternalLink`, which shows a warning. **[docs]** (T `docs/safety-boundaries.md`.) The Vault UI has no API to open the MORE Mini App. **[verified]** (no such SDK method.)

### 5.6 Commands

```sh
yarn vault:scaffold <folder> --name "MORE Market" --chain 97 --factory <vaultFactory> --token <7777 CA> --locales zh,en
yarn vault:register <folder>          # adds the local preview route
yarn vault:check <folder>
yarn vault:e2e <folder> --chain 97 --factory <f> --token <t> --vault <v>
yarn vault:package <folder>           # syncs the freshness check against origin/main, then zips
yarn vault:verify-package dist/<folder>.zip
yarn --silent vault:ai-context > ctx.md   # optional context pack
```

Results: **[verified]**

| Command | Result |
| --- | --- |
| `yarn vault:check vault-demo` | ok, 0 blocking. Review sections: `standaloneWallet`, `resolvedContracts`, `legacyDerivedWrites`, `externalEndpoints`, `oracles`, `externalFrames`, `externalLinks`, `externalContracts`, `fullscreenLayouts` and others |
| `yarn vault:e2e vault-demo --chain 97 --factory <demo factory> --token <demo 7777 token> --vault <demo vault>` (the public demo addresses from Flap's `testnet-example.md`) | ok in about 43 s. 12 checks: PC, iPad and H5, each in phases default, internal-market and dex-listed plus a wrong-network state. Layout checks: horizontal overflow, scope out of viewport, text overflow, control covered or overlapping, risk status, wrong-network state, render errors |
| `yarn vault:package vault-demo` | format 6 ZIP |
| `yarn vault:verify-package dist/vault-demo.zip` | ok |
| probe Vault UI (fullscreen, a declared bStock approve, a derived sUSD approve, a resolved stake) | blocked only on the derived write and on risk-status placement. Everything else returned review warnings |

`verify-package` checks format and hashes only. Workbench re-runs the full `vault:check` on upload. **[docs]** (T `docs/safety-boundaries.md` "Verification Boundary".)

## 6. Review gotchas (all three targets)

1. Hand-made ZIPs are rejected for the Mini App and the Vault UI. Use `app:package` or `vault:package`. For the Launcher, use `launcher:package`. **[docs]**
2. The package must come from an unmodified official `main` checkout at a published runtime. Do not edit `src/sdk`, `src/ui` or `scripts` in the checkout used for packaging. **[docs]**
3. The slug and `artifactId` never change after first publication. **[docs]**
4. Launcher translations need `ko`. **[verified]**
5. Launcher actions take no arguments and cannot approve ERC-20 tokens. Escrow belongs in the Mini App. **[verified]**
6. Launcher components cannot use timers, `<a>`, `<img>`, `<style>` or `fetch`. **[verified]**
7. A Mini App is limited to 16 wallet roots, 8 resolvers per root and 32 signatures per list. Forbidden names include `execute*`, `multicall` and `setConfig`. Resolved writes cannot take `bytes`. **[verified]**
8. Every write needs simulate, then write, then `waitForTx` with a check of `status === "success"`, then refresh. Repeat clicks must be disabled while pending. Show token, amount, spender, minimum output and allowance before confirmation. Handle the disconnected, wrong-network, pending, rejected and failed states. **[docs]** (T `docs/mini-app-wallet.md`.)
9. Vault UI: risk status in the first three rows, phase gating on writes, contract labels on every call, no derived write targets, fullscreen only on request. **[verified]**
10. Admin functions (pause, parameter changes) must not appear in any UI. Keeper functions (`rebalance`, `accrue`, cushion cycle) may appear as optional permissionless buttons, but not under forbidden names. **[docs]** (T `docs/safety-boundaries.md` "Operator/admin configuration methods".)
11. Declared endpoints, external contracts, frames and fullscreen requests are review inputs, not approvals. Each must be justified in the handoff. **[docs]**
12. Launcher `description()` must stay under 4,096 bytes and 200,000 gas. **[docs]**
13. Mini Apps cannot link inside flap.sh without the third-party warning. Raise this with Flap (see §3.4). **[verified]**

## 7. Corla and ONE: UX patterns

Both are live Flap launchpad Mini Apps on chain 56. The facts below come from their published manifests, i18n files and bundles. **[verified]**

| | Corla (`/apps/corla`, "Corla Mint 发射台") | ONE (`/apps/one`, "ONE 发射台") |
| --- | --- | --- |
| Locales | `zh`, `en` (1,054 keys) | `en`, `zh`, `ko` (770 keys) |
| Navigation | Mint list (Mint 列表), Create Mint (创建 Mint), search (by name, symbol or CA), Agent deploy, Guide (使用教程, nine expandable steps) | Project list, Create project (创建项目), My participation (我的参与), My creations (我的创建), search |
| List | status filter chips (募集中 / 募满待发射 / 已发射 / 可退款 / 已关闭); sort by trending, newest or progress; progress bar; empty-state hint | sort by upcoming deadline or funding progress; refundable amount shown; empty state "No indexed projects" |
| Create form | image, name, symbol, description, social links; supply, lots, price per lot, whitelist; quote token; vault type; buy and sell tax; tax split | sections: Token details / Funding and liquidity / Taxes and publication / Token profile. Supply presets (100 to 1T), image ≤3 MB, quote asset, presale or subscription mode, public or allowlist, launch timing, goal, min and max contribution, opening-price multiple, pool %, backstop, buy and sell tax, tax split |
| Project page | progress, countdown, "Refunds open in …", refund status, Continue Mint, claim, transaction links (`sdk.openExplorerTx`) | issue and opening price, locked CA, launch-schedule countdown (天/小时/分/秒), contribution panel with balance, an opening-price risk dialog ("I understand the risk"), claim, refund, timeout refund, settle, approval progress states |
| Refund copy | explains when refunds open and what is refunded, based on contract state | "Exit presale" (voluntary), "Claim refund", "Enable refunds after timeout" |
| Contracts | fixed factory root with `createMint…` (tuple and `bytes` arguments), Portal `newLauncher`, resolvers `mintForLaunchSalt(bytes32)` and `quoteTokenFor(bytes32)` (resolved `approve` to the fixed factory), several vault-factory roots with `vaultForToken(address)` resolvers | fixed launcher factory with `erc20Approval` for 7 quote tokens, index resolvers `launcherAt(uint256)` and `vaultAt(uint256)`, reader contracts with `codeHash`, Portal `newLauncher` |
| Links out | `ExternalLink` to `https://flap.sh/bnb/<token>/taxinfo` ("View tax details on Flap") | `ExternalLink` to the flap.sh taxinfo page; share URL `/apps/one/project/<id>` |
| Data | on-chain reads plus the FSI indexer endpoint `https://fsi.taxed.fun/fsi/v1` | the same FSI endpoint plus a Binance token-info endpoint |

Takeaways for MORE: keep every action inside the Mini App; use index-based resolvers on one fixed factory; put a fixed contract as the approval spender; use short Chinese status chips; add a guide page of expandable steps; show a risk-confirmation dialog before leveraged actions; show approval progress states; offer per-project share routes. MORE has no indexer yet and must read lists from the factory (`marketCount`/`marketAt`). Declaring the FSI endpoint would need its own review. **[unverified]** whether FSI indexes MORE events.

## 8. Proposed screens for MORE

Mechanism copy is very short and Chinese first. The default locale is `zh`, with `en` as the second locale. The Launcher adds `ko`. No external links. Addresses are shown with `CopyButton`, and transactions with `openExplorerTx`.

### 8.1 Mini App (`/apps/more`): the launchpad and the main place to act

| Route | Screen | Content |
| --- | --- | --- |
| `/` | 市场 Markets (home) | Tabs: 全部 / 募集中 / 已开盘. Cards show stock, tier (1.5x or 2x), NAV per NVDA2X, current leverage against target, backing CR, funding APR, price age and status chip. Search by stock or symbol. "开市场" button |
| `/create` | 开市场 Open a market | Pick a whitelisted bStock and a tier (1.5x or 2x). Escrow window. Token name and symbol (prefilled, for example NVDA2X), image (`sdk.uploadImage`), tax rate (≥1%). A cost review lists the Flap lock fee, pool quote (BNB on testnet), pool backing in bStock and the 1% launch fee, plus a floor check (pool quote USD ≥ about √(750 × capacity USD), with the exact formula and multiplier from the contracts). Then approve bStock to the fixed factory and call `Portal.newLauncher`. On success, go to `/launch/<launcher>` |
| `/launch/<launcher>` | 发射页 Launch page | Two columns: 杠杆方 (receives NVDA2X) and 稳定方 (receives staked sUSD), each with total, my escrow and share. The rule line reads "稳定方 = 杠杆方 × (L−1)". Matched amount, expected pro-rata refund, live countdown. Side picker, amount, approve then escrow. "退回" withdraw (unmatched or expired, returned in kind). "开盘" open (permissionless, enabled when matched and the price is fresh). Share route |
| `/market/<token>` | 交易 Trade (mirrors the Vault UI) | Status strip: price and age, NAV, leverage, CR, band, funding rate. Tabs: 杠杆 (deposit bStock for NVDA2X, add, reduce, close), 稳定 (deposit bStock for staked sUSD, unstake, redeem sUSD), 收益 (claim), 配对退出 (pair exit, no price needed). Each action shows the fee and minimum output, then simulate, write and wait. A risk-confirmation dialog appears on the first leveraged deposit |
| `/me` | 我的 My positions | Launches joined (escrow, withdrawable), markets held (NVDA2X, staked sUSD, claimable yield), and launches created |
| `/guide` | 说明 Guide | 5–7 expandable steps: what a market is, the two sides, open, leverage band, fees, redeems and price freshness, risks |
| anything else | 页面不存在 | App-made unavailable page with a "back to markets" link |

### 8.2 Launcher UI (`launcher-config-preview/v1`)

- **`LauncherConfig`** (`/create/launcher?factory=<MORE factory>`): one short panel ("在 MORE 小程序开市场") and a button that calls `host.redirect("/apps/more/create")`. If `redirect` is missing or returns `false`, show a text fallback. No `transactions.create`, because creation needs a bStock deposit, which the Mini App handles.
- **`Launcher`** (`/launcher/<launcher>`), **without** automatic redirect, so the launch page stays the launch page:
  - Header: stock, tier, status (募集中 / 已配平 / 已开盘 / 已过期).
  - Leverage-side and dollar-side totals with a progress bar towards the matched point, the matched amount, the deadline (shown as a date because timers are not allowed) and a refresh button.
  - Account reads: my leverage escrow, my dollar escrow, my withdrawable amount.
  - Actions (zero-argument): `open()`, shown when matched, not opened and the price is fresh, and `withdraw()`, shown when something is withdrawable. Two buttons "去杠杆方托管" and "去稳定方托管" call `host.redirect("/apps/more/launch/<launcher>?side=lev|usd")`.
  - After open, "去交易" calls `host.redirect("/bnb-testnet/<token>")` (or `/bnb/…` on mainnet). This is a same-origin path, allowed by the README pattern used in the green presale example.
- Read budget (16 maximum with transactions). Proposed getters on the Launcher: `bStock`, `tierBps`, `deadline`, `status`, `leverageTotal`, `dollarTotal`, `matchedLeverage`, `priceFresh` (bool), `opened` (bool), `token` and `expectedToken`, plus account reads `leverageOf`, `dollarOf` and `withdrawableOf`. That is 13 of 16. These getters must be zero-argument or `(address)` and return a single `address`, `bool` or `uint256`. This is a contract requirement.

### 8.3 Vault UI (full screen requested, 768 px fallback)

Rows, top to bottom:

1. Risk status (required in the first three rows).
2. Market status: NAV, leverage against target and band, CR, funding APR, price age, and a stale-price warning.
3. Action panel tabs:
   - 杠杆: mint NVDA2X with bStock, redeem NVDA2X for bStock.
   - 稳定: deposit bStock for staked sUSD, unstake, redeem sUSD.
   - 收益: claim.
   - 配对退出: pair exit.

   All of these go through MarketVault proxy methods. Approvals go only to the declared bStock and the market token. Every write is gated on `marketPhase` (use `both` if the token trades from launch).
4. Fee line (0.3% + 0.1% each way, shown as the total).
5. Recent activity from `getContractEvents` (last 20,000 blocks).
6. Contract addresses (copy buttons).

Keeper calls (`rebalance`, `accrue`, cushion cycle) may appear as an optional "推进" button only if their names are allowed and the Vault exposes them. **[unverified]**

## 9. Questions for Flap (UI side)

1. Can a Mini App navigate inside flap.sh (to `/launcher/…` or `/{chain}/{token}/taxinfo`) without the `ExternalLink` third-party warning?
2. Will Flap approve `layout: "fullscreen"` for MORE's Vault UI?
3. Can `host.submit({ kind: "create" })` carry more native value than `host.quote()`? (MORE creation also pays the pool quote.)
4. Is `launcher-config-preview/v1` available on chain 56 in production, or only `launcher-detail/v1`?
5. On mainnet, if the bStock is the NVDA2X quote token, does the Vault UI treat it as the allowed "quote token" raw target, or must it stay in `externalContracts`?
6. Does Workbench enforce a size limit on Mini App or Vault UI source or built bundles?
7. Can MORE's Mini App reach 16 wallet roots (Portal, factory, router, readers) on both chains? Do mainnet and testnet roots share the 16-root budget?
8. Does FSI index MORE's events, and may the Mini App declare `https://bsc-testnet-debug.butterfly.army/fsi/v1` and `https://fsi.taxed.fun/fsi/v1`?

## 10. Proposed repo layout for the UIs

```text
flap-ui/
  miniapp/more/            Component.tsx, VaultABI.ts, manifest.json, i18n.json
  launcher/more-launcher/  Component.tsx, manifest.json, i18n.json
  vault/more-market/       Component.tsx, VaultABI.ts, manifest.json, i18n.json
  scripts/                 copies each folder into a clean official template checkout
                           (main, pinned commit, outside the repo), runs the target's
                           check, e2e and package commands there, and copies the ZIP back
```

The template checkout is created by the script, outside the repository, so that packaging keeps official provenance (§1). **[unverified]** whether Flap accepts this flow. It matches the "reapply the App folder onto the official template" instruction in T `docs/from-zero-mini-app.md` §7.
