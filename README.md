# MORE

**[Founder settings and economics](docs/founders/README.md)** — launch decisions, creator controls and a $10,000 trade breakdown.

MORE is a leveraged-stock product on [Flap](https://flap.sh), the token launchpad on BNB Smart Chain. Each
market takes a whitelisted tokenized stock (a "bStock", for example NVDAB) and splits it into two tokens:
**sUSD**, a stock-backed dollar that is staked in the market's StabilityPool, and **xSTOCK**, the leveraged
side. Actual leverage floats and can cross either rebalance trigger.

## Test the V2 core on BSC testnet

**[Open the testing guide](deployments/97-v2-test.md)** · [Addresses and 25 transaction hashes](deployments/97-v2-core.json) · [Read-only script](deployments/check-v2-testnet.sh)

**[Presale rehearsal and test results](deployments/qa-2026-12-23/README.md)** · [19 fork checks](deployments/qa-2026-12-23/fork-results.txt) · [Searchable QA report](deployments/qa-2026-12-23/MORE-test-results.html)

The local replay confirmed the public launch gate. A simulated Flap approval allowed the presale and
refund tests to proceed. Market creation needed a fresh mock price, and stock buybacks needed a liquid
conversion route. No public sale was created.

On 23 December 2026 the core deployment confirmed 25 transactions on chain 97 for 0.0052002721 tBNB.
The gateway lists mock NVIDIA stock. The two Flap factories are deployed but were disabled at the last check.
The presale, MORE token, markets, trading, staking and revenue distribution are still pending.

> **Use this deployment for read-only testing.** Treat administrator access as compromised.
> Do not deposit assets, approve spending or rely on this deployment for a launch.

From the repository root with [Foundry](https://getfoundry.sh/) installed, both testers can run the same check.

```bash
bash deployments/check-v2-testnet.sh
```

No wallet, private key, gas or deployment step is needed. Expect `mNVDAB`, listing status `true`, a delay of
`86400` seconds and **Both simulations completed.** The faucet and profile calls leave no persistent state.
Record the starting block and output so the other tester can compare results.

## Version 2 (branch `main`, developed on `v2-platform-coin`)

Version 2 replaces the per-market Flap token of version 1 with **one platform coin** on Flap and opens markets
without a Flap launch:

- **Platform coin.** A fixed-price lot sale in BNB creates one Flap tax token for all of MORE
  (`CoinLauncherFactory`, `CoinLauncher`, `CoinVaultFactory`, `CoinVault`). The defaults allocate 70% to sUSD
  staking rewards, 10% each to liquidity and presale and 5% per founder with four-year vesting.
  Tax buybacks refill rewards. Market fees fund buyback and burn via 0xdead. Reported total supply stays unchanged.
- **Open a market by staking.** Anyone who locks the coin at `MarketFactory` opens a market on a whitelisted stock
  and setting, live in the same transaction. A stock holds at most 16 unsettled markets, and the bond grows by
  25% of the launch stake for each one already open ([opening bond](docs/SPEC-V2.md#opening-bond)). The bond
  comes back, exactly, when the market is settled or taken over.
- **Competing markets.** Multiple pools can share a stock and leverage range. Creators set two
  triggers and a conservative, balanced or aggressive target. Advanced mode sets how far to move
  across the range after a trigger. The [primary and backup keeper](keeper/README.md) can submit eligible trades.
- **MORE membership.** A 24-hour qualifying stake earns [platform fee rebates](docs/SPEC-V2.md#more-membership)
  when distribution is active. Users claim the stock in My Positions. This stake is separate
  from a market creation bond and from sUSD staked in a StabilityPool.
- **Custom markets.** All factory creation paths require at least $1,000 of stock in total. The Mini App
  previews opening collateral, tokens and leverage. [Custom settings](docs/SPEC-V2.md#custom-markets)
  let creators choose rebalance thresholds, a 0.10–0.30% staker incentive and a 0–0.15% commission.
  The timelock controls the 0.05–0.15% platform share. [Trading fee limits](docs/SPEC-V2.md#trading-fee-limits)
  keep the total between 0.20% and 0.40%. Creators can also [fund MORE rewards](docs/SPEC-V2.md#creator-funded-more-campaigns)
  for 1–90 days from their own wallets.
- **Standard market fees.** Once activated, [revenue sharing](docs/SPEC-V2.md#market-revenue-sharing) allocates the
  platform share of xSTOCK mints and redemptions to creator commissions (30%), buybacks (30%),
  MORE (30%) and the protocol reserve (10%). A timelock-approved budget can pay each founder
  up to 5% of the platform fee from MORE's share. The default user fee remains 0.4%.
- **Closing.** The creator, anyone (inactive or broken markets) or the timelock/Guardian (emergency) can start a
  close; after the notice the pool settles into `SettlementVault`, where sUSD and xSTOCK holders claim fixed
  shares forever.
- **Gateway and lens.** `MoreGateway` handles trading approvals; `MarketLens` gives the app one-call views.
- **Branding and profiles.** `MarketBranding` stores a creator's optional market name, images, links and declared
  risk ([docs/BRANDING.md](docs/BRANDING.md)). `CreatorDirectory` stores creator profiles, a verified badge and
  statistics that the indexer reports ([docs/PROFILES.md](docs/PROFILES.md)). Neither affects how a market works.
- **Keeper and indexer.** [`keeper/`](keeper/README.md) submits permissionless rebalances, reward drips and tax
  cycles. [`indexer/`](indexer/README.md) computes creator and market statistics and can report them to the
  directory. Both simulate by default.
- **Mini App.** Besides markets, trading, staking, closing and membership, the [Mini App](flap-ui/README.md) has:
  - a **strategy backtest** on `/create` that replays the chosen range, presets and fees on past token prices from
    Binance K-lines, labelled as a simulation ([docs/BACKTEST.md](docs/BACKTEST.md));
  - **market branding** on cards, the market page and a creator page, with an editor at `/market/<pool>/branding`;
  - **creator profiles and rankings** at `/creator/<address>`, `/creators` and `/profile`. Figures are live from
    the chain or labelled as reported by the indexer.

  Opening and takeover approve exactly `stakeFor` and `takeOverStake`. Fee notices follow
  `MarketLens.feeNoticeStatus`. A running campaign can be replaced from the market page.
- **Price feeds.** `MedianFeed`, `ResilientFeed` and `PythFeedAdapter` are built and tested but not wired into any
  market ([docs/ORACLES.md](docs/ORACLES.md)).

The [interactive fee calculator](docs/more-fees.html) models standard markets and compares founder budgets, trading costs and burns. Open the HTML file locally.

The design is in [docs/SPEC-V2.md](docs/SPEC-V2.md). The earlier core rules are in
[docs/SPEC-CORE.md](docs/SPEC-CORE.md).

V2 is under development. Run `forge test --offline --no-match-path 'test/fork/*'` in contracts for local tests,
and `npm test` in `keeper/` and in `indexer/` (after `npm ci --ignore-scripts`). Results on 2026-12-22:
- 1,005 unit, fuzz and invariant contract tests in 78 suites pass.
- 17 fork tests in 2 suites pass (`Oracles.BSC.fork.t.sol`, `PlatformCoin.fork.t.sol`).
- 29 keeper tests and 45 indexer tests pass.
- The Mini App build passes all 13 steps, including 1,030 of 1,030 state checks on a mock host.

The Mini App, launcher and vault sources target V2 and still use placeholder addresses. The revenue
extension has local mock-router coverage. Only the V2 core is deployed. Full integration and an audit are
pending. The Foundry deployment scripts default to dry runs. What is done, what is open and what the owners must decide:
[TO DO.md](TO%20DO.md).

**Version 1** (one Flap token per market, two-sided escrow) is on `main` and deployed on BSC testnet; its
addresses are below. Its source is kept, uncompiled, in `contracts/reference-v1/` and is deleted before this
branch merges. Everything below this line that mentions launchers, vaults per market, `MarketRouter` or
`FlapConfig` describes version 1.

## Version 1: BSC testnet deployment

Deployed on 2026-12-10 from `0xCcFbc2c07B5EB353E190f82394a7899647505e51`. Every address and transaction is in
[deployments/97.json](deployments/97.json). Main contracts:

| Contract | Address |
|---|---|
| MarketLauncherFactory (Flap launcher factory) | `0x0780EEc2795eBd5969B27205E89141877A6100C0` |
| MarketVaultFactory (Flap vault factory) | `0x955C7a284Aa0091029668E2b283e622Cb10822F4` |
| MarketRouter | `0x0e0669a9120a13194C0DAA8c3E0539376EedF9a9` |
| MarketRegistry | `0x52C65d7318611d459E995127090C31bDa9DE6726` |
| MarketLens | `0x83aB192aDf64376296fba00BF58Ee4B72126fe3d` |
| FlapConfig | `0x43C347561FFFA9F8b0107AAcAA150F3df43465f4` |
| TimelockController (24 h) | `0xF8D90F8F67c0a0cfA314D57D24a90F8F4580eB47` |
| Mock bStock mNVDAB / mock feed | `0x01AD118aB67f6C47c6DdAc8B2f570E4788567aB7` / `0x20671d93e12674455Ec433cFA542701072d38031` |

Before the first launch: the setup batch (quotes, routes, creator authority) becomes executable through the
timelock at 2026-12-11 15:04 UTC; Flap must enable both factories on the Portal; the mock feed needs a price
keeper (mints need a price under 120 s old).

## Folder map

| Path | Contents |
| --- | --- |
| `contracts/` | Foundry project (Solidity 0.8.26, `cancun`, optimizer 200 runs). |
| `contracts/src/core/` | Core market contracts: `LeveragePool`, `StabilityPool`, `DollarToken` (sUSD), `LeverageToken` (xSTOCK), `MarketToken`, `MarketRegistry`, `RiskConfig`, `Treasury`, `MarketLens`, `MoreTypes`, `MoreAuth`. |
| `contracts/src/libraries/` | `LeverageMath`, `OracleLib`, `PoolSwapLib`, `PriceGuardLib`, `TradingFees`. The linked libraries keep `LeveragePool` under the size limit. |
| `contracts/src/coin/` | V2 platform coin: `CoinLauncherFactory`, `CoinLauncher`, `CoinVaultFactory`, `CoinVault` (with `CoinVaultInfo`, `CoinVaultSchema`), `FounderVesting`, `CloneAddress`, `CoinTypes` and their interfaces. |
| `contracts/src/periphery/` | V2 periphery: `MarketFactory`, `MoreGateway`, `SettlementVault`, `MarketBranding`, `CreatorDirectory` and their interfaces. |
| `contracts/src/revenue/` | `RevenueDistributor` with its modules `CreatorRewards`, `ProtocolReserve`, `FounderBudget`. |
| `contracts/src/oracles/` | `MedianFeed`, `ResilientFeed`, `PythFeedAdapter`, `FeedReader`. Not wired into any market ([docs/ORACLES.md](docs/ORACLES.md)). |
| `contracts/src/interfaces/` | Core interfaces and external ones (Chainlink feed, PancakeSwap routers). |
| `contracts/src/mocks/` | Testnet mocks: `MockBStock`, `MockFeed`, `MockSwapRouter`. |
| `contracts/src/flap/` | Flap's base contracts and interfaces, copied unmodified from Flap's official example (commit `29334f6`; `test/unit/Build.t.sol` hash-checks them). Never edit these files. |
| `contracts/reference-v1/` | Version 1 Flap-side sources (`launch/`), deploy script and tests, kept uncompiled for reference; deleted before this branch merges. |
| `contracts/test/unit/` | Unit and fuzz tests: `core/`, `coin/`, `periphery/`, `oracles/`, `script/`, `backtest/` (replays of the Mini App backtest's traces against `LeveragePool`), and `Build.t.sol`. |
| `contracts/test/fixtures/` | `backtest-trace.json`, written by `flap-ui/scripts/backtest/make-trace.mjs` (synthetic prices). |
| `contracts/test/invariant/` | Invariant tests (`CoreInvariant`, `LeverageOpenInvariant`, `RevenueInvariant`) and their handlers. |
| `contracts/test/fork/` | Fork tests: `PlatformCoin.fork.t.sol` (BSC testnet, live Flap Portal) and `Oracles.BSC.fork.t.sol` (BSC mainnet price sources). |
| `contracts/test/utils/` | Fixtures, the stub Portal, mock routers and tokens used by the tests. |
| `contracts/script/` | `DeployTestnetV2.s.sol`, `DeployMarketFactory.s.sol` and `DeployRevenue.s.sol` (dry run by default), `standard-input.sh` (verification inputs). |
| `contracts/lib/` | Git submodules: forge-std, OpenZeppelin Contracts, Solady. |
| `keeper/` | Keeper for permissionless rebalances, reward drips and tax cycles (Node). See [keeper/README.md](keeper/README.md). |
| `indexer/` | Indexer for creator and market statistics, `leaderboard.json` and reports to `CreatorDirectory` (Node). See [indexer/README.md](indexer/README.md). |
| `deployments/` | V2 testing guide and deployment record. The separate `97.json` is V1 only. |
| `flap-ui/miniapp/more/` | Flap Mini App (slug `more`): markets, trading, staking, closing, membership, the strategy backtest, branding, creator profiles and rankings. |
| `flap-ui/launcher/` | Launcher UI package `more-launcher/` (shown on a launch's page) and `LauncherABI.json`. |
| `flap-ui/vault/more-market/` | Vault UI. |
| `flap-ui/scripts/` | ABI generator (`gen-ui-abis.mjs` with `forge-abi.mjs`), the Mini App consistency check, one build script per UI target, the mock-host state tests (`state-e2e.mjs`, `state-e2e/`) and the backtest simulator tests (`backtest/`). |
| `flap-ui/dist/` | Build output (git-ignored): ZIP packages, e2e and build reports. |
| `docs/` | Specifications, mechanism review, test plan, UI plan and research. See [docs/README.md](docs/README.md). |
| `docs/BUILD-NOTES.md` | Each decision the build took where the specification was silent or wrong, one dated line each. |

## Requirements

- [Foundry](https://getfoundry.sh) (`forge`, `cast`). Run every contract command in `contracts/`.
- Node 22 and Yarn 1.22 for the UI builds; Node 22.18 or later for the backtest simulator tests (they use
  Node's type stripping). Node 22 or later for `keeper/`; Node 22.13 or later for `indexer/` (it uses the
  built-in `node:sqlite`).
- For the UI builds, a checkout of Flap's official template
  [flap-sh/flap-vault-component-template](https://github.com/flap-sh/flap-vault-component-template) on
  `main`, after `yarn install --frozen-lockfile`. The build scripts never edit it. They work in a
  separate clone or a git worktree, because Flap accepts only packages built from an unmodified official
  checkout.
- Network access to BSC testnet and BSC mainnet RPCs for the fork tests (default: the public nodes).

```sh
git clone --recurse-submodules https://github.com/derek2403/more-flap.git
cd more-flap/contracts
forge build
```

If you cloned without `--recurse-submodules`, run `git submodule update --init --recursive` first. Copy
`.env.example` to `.env` only to use your own RPC URLs. The example lists variable names only. Never
commit `.env`.

## Contracts: build and test

All commands run in `contracts/`.

| What | Command |
| --- | --- |
| Build, with runtime sizes (limit 24,576 bytes) | `forge build --sizes` |
| Unit, fuzz and invariant tests (1,005 tests in 78 suites on 2026-12-22) | `forge test --offline --no-match-path 'test/fork/*'` |
| Stricter fuzz and invariant runs (5,000 fuzz runs, 256 x 64 invariant) | `FOUNDRY_PROFILE=ci forge test --no-match-path 'test/fork/*'` |
| Fork tests (36 tests across four suites, including two pinned to the V2 testnet snapshot) | `FOUNDRY_PROFILE=fork forge test --match-path 'test/fork/*'` |
| Deployment dry run (simulation only, nothing is sent) | `forge script script/DeployTestnetV2.s.sol --rpc-url bsc_testnet --sender <address>` |
| Revenue distributor and branding, after the coin launch and the factory (dry run) | `forge script script/DeployRevenue.s.sol --rpc-url bsc_testnet --sender <address>` |
| Verification inputs from a deployment run | `./script/standard-input.sh 97` |

- The fork suites read `BSC_TESTNET_RPC_URL` (default: `https://bsc-testnet-rpc.publicnode.com`) and
  `BSC_RPC_URL` (default: `https://bsc-rpc.publicnode.com`). Set `SKIP_FORK=true` to skip fork tests. The pinned suites require historical state.
  The other two suites may skip when the RPC is unavailable, so check the skipped count. Public nodes reset connections under
  parallel load: use few threads. The oracle fork tests depend on live chain state (see
  [docs/ORACLES.md](docs/ORACLES.md)).
- All three Solidity deployment scripts refuse `--broadcast` unless `MORE_ALLOW_BROADCAST=true` is set.
  `DeployTestnetV2.s.sol` always needs `MORE_FOUNDER_A` and `MORE_FOUNDER_B`; a broadcast also needs
  `MORE_MULTISIG` and `MORE_FEE_RECIPIENT` set explicitly (a dry run falls back to the sender and warns).
- `test/unit/Build.t.sol` fails if a deployable contract's runtime goes above 24,576 bytes, or
  `LeveragePool`'s above 24,500; `test/unit/core/Sizes.t.sol` holds the other core contracts it lists
  under 24,000. On 2026-12-22 `LeveragePool` (24,420 bytes) and `MarketFactory` (24,287 bytes) are the
  closest to the limit.

## UIs: generate ABIs, check, test and package

The three UIs are built with Flap's template tooling. Their ABIs are generated from the compiled
contracts, so run `forge build` first.

```sh
cd contracts && forge build && cd ..
node flap-ui/scripts/gen-ui-abis.mjs           # writes the ABIs below; --check only compares
```

`gen-ui-abis.mjs` reads `contracts/out` and writes `flap-ui/launcher/LauncherABI.json`,
`flap-ui/miniapp/more/VaultABI.ts`, the signature lists of `flap-ui/miniapp/more/manifest.json`
(`walletContracts` allow, read and resolver entries; other fields are kept) and
`flap-ui/vault/more-market/VaultABI.ts`. It lists only the functions each UI calls, and it fails if one
of them is missing from the compiled ABI. Every build script below runs `gen-ui-abis.mjs --check` first.

| Target | Command | Steps |
| --- | --- | --- |
| Launcher UI | `FLAP_TEMPLATE_DIR=<template checkout> node flap-ui/scripts/build-launcher.mjs` | ABI current, manifest reads and actions match the compiled `MarketLauncher`, `launcher:check-source`, lint, typecheck, e2e (`launcher-e2e.mjs`), `launcher:package` |
| Mini App | `FLAP_WORK_DIR=<scratch dir> FLAP_TEMPLATE_DIR=<template checkout> bash flap-ui/scripts/build-miniapp.sh` | `gen-ui-abis --check`, `check-miniapp-abi.mjs`, backtest simulator tests, `make-trace --check`, `app:check`, typecheck, `app:e2e`, state e2e, `app:package`, `app:verify-package` |
| Vault UI | `node flap-ui/scripts/build-vault.mjs --work <scratch dir> --cache <template checkout>` | `gen-ui-abis --check`, `vault:register`, `vault:check`, typecheck, `vault:e2e`, `vault:package`, `vault:verify-package` |

- `check-miniapp-abi.mjs` checks that `manifest.json`, `VaultABI.ts`, `Component.tsx` and `i18n.json`
  agree: same signatures, no declared function the component never calls, every fixed address declared,
  same i18n keys in zh and en, and a message (or a stated reason it cannot happen) for every decoded
  contract error.
- After deployment, pass the real addresses: `MORE_LAUNCHER_FACTORY=0x…` for the Launcher UI;
  `--factory`, `--token`, `--bstock` (and optionally `--vault`) for the Vault UI; and, for the Mini App,
  replace the `0x…0a000N` placeholders in both `manifest.json` and `Component.tsx`. A package built with
  placeholders is a build proof and must not be submitted.
- Outputs go to `flap-ui/dist/`: `more-launcher-launcher.zip`, `more.zip`, `more-market.zip` and their
  reports. See [flap-ui/README.md](flap-ui/README.md).

## Latest results, version 2 (2026-12-22)

| Check | Result |
| --- | --- |
| `forge build --offline --sizes` | compiles; every runtime under 24,576 bytes (closest: `LeveragePool` 24,420, `MarketFactory` 24,287) |
| `forge test --offline --no-match-path 'test/fork/*'` (default profile) | 78 suites, 1,005 passed, 0 failed, 0 skipped |
| `FOUNDRY_PROFILE=fork forge test --match-path 'test/fork/*'` (public RPCs) | 2 suites, 17 passed, 0 failed, 0 skipped |
| `keeper/`: `npm test` | 29 passed, 0 failed |
| `indexer/`: `npm test` | 45 passed, 0 failed, 0 skipped (includes the end-to-end test against the compiled `CreatorDirectory` on a local anvil node) |
| `gen-ui-abis.mjs --check`, `check-miniapp-abi.mjs` | all four generated files up to date; 0 errors, 1 warning (placeholder addresses); 164 decoded contract errors, 90 with a message and 74 listed as unreachable |
| `node --test flap-ui/scripts/backtest/sim.test.mjs` | 22 passed, 0 failed |
| Mini App build (`build-miniapp.sh`) | 13 of 13 steps pass; `app:check` 0 blocking, 16 review warnings (`manual-review/standalone-wallet` 10, `ipfs-content` 4, `external-endpoint` 2); `app:e2e` pass; state e2e 1,030 of 1,030 (221 states on PC, iPad and H5 in zh and H5 in en, plus 146 flows); `more.zip` 120,599 bytes |

## Version 1 results (2026-12-10, sUSD mint fee and UI verification run)

These figures describe version 1 and are kept for the record.

| Check | Result |
| --- | --- |
| `forge build --sizes` | compiles; every runtime under 24,576 bytes (largest: `LeveragePool` 23,900, `MarketLauncherFactory` 23,251, `MarketLauncher` 22,137, `MarketVault` 20,404) |
| `forge test --no-match-path "test/fork/*"` (default profile) | 27 suites, 246 passed, 0 failed, 0 skipped (13 invariant functions in 2 suites) |
| `FOUNDRY_PROFILE=ci forge test --no-match-path "test/fork/*"` | 27 suites, 246 passed, 0 failed, 0 skipped (5,000 fuzz runs; invariants 256 x 64) |
| Testnet fork, `LaunchBSCTestForkTest` | 34 of 34 pass on the publicnode RPC (FT-01 to FT-31; FT-06 and FT-09 have two tests each; FT-24 `settleMany(100)` 13,694,116 gas) |
| Mainnet fork, real assets (`MainnetLaunch`, `MainnetRoutes`) | 13 of 13 pass (FT-01, 05, 06, 09+10, 11, 25, 26, 29, 30, FM-01, FM-02 a/b/c) |
| Mainnet fork, mock-asset subclass `LaunchBSCForkTest` | 30 of 30 pass |
| `gen-ui-abis.mjs --check` | all four generated files up to date |
| Launcher UI build | 11 of 11 steps pass; e2e 103 of 103; `more-launcher-launcher.zip` 13,762 bytes |
| Mini App build | 11 of 11 steps pass; `check-miniapp-abi` 0 errors, 1 warning (placeholder addresses); `app:check` 0 blocking, 6 review warnings (`manual-review/standalone-wallet`); `app:e2e` pass; state e2e 126 of 126; `more.zip` 48,070 bytes |
| Vault UI build | 7 of 7 steps pass; `vault:check` 0 blocking, 2 review warnings (`manual-review/fullscreen-layout`, `manual-review/external-contract`); `vault:e2e` pass; state e2e 66 of 66; `more-market.zip` 31,371 bytes |

The UI packages use placeholder addresses. The template e2e runs render the read-failed state; the
mock-host state e2e (`flap-ui/scripts/state-e2e.mjs`) covers data states and flows. No flow has run
against deployed contracts.

## Flap audit-and-launch checklist

This checklist was written for version 1 and has not been updated for version 2. Flap's process, from the Flap team and Flap's docs ([docs/research/flap-pool-launch.md](docs/research/flap-pool-launch.md)
§11, SPEC-FLAP §15.3 and §16, TEST-PLAN §8). Status as of 2026-12-10.

| Step | What Flap asks | Status |
| --- | --- | --- |
| 0 | A Launcher Factory (mandatory) and, optionally, a Vault Factory | Done: `MarketLauncherFactory` and `MarketVaultFactory`, both built and tested. |
| Gate | Before step 1 (TEST-PLAN §8): every contract exists and compiles under the size limit | Done. |
| Gate | All unit and invariant tests pass | Done (246 unit and invariant tests, 13 invariant functions across two suites). |
| Gate | Testnet fork tests FT-01 to FT-31 pass | Done: 34 tests cover FT-01 to FT-31 and pass. Two bounds differ from TEST-PLAN and are recorded there (FT-19, FT-24). |
| Gate | Mainnet fork subclasses (FT-01, 05, 06, 09, 10, 11, 25, 26, 29, 30; FM-01, FM-02 on the NVDAB V3 route) | Done: 13 real-asset tests (real NVDAB, Atlas feed, V3 SmartRouter) pass, plus 30 in the mock-asset subclass. |
| Gate | Flap's minimum suite (vault at the expected address, non-Hub `newVault` reverts, bad data reverts before deploying, native and ERC-20 revenue credited once, outflows decrement the baseline, Guardian-only upgrade, `initializeDistribution` Hub-only) | Covered by unit tests and FT-01, FT-23, FT-25. |
| Gate | Documents agree with the code (U-X02 constants test) | Not written. Deviations are listed in `docs/BUILD-NOTES.md`. |
| Gate | Finding-list template for step 4 (TP / FP / By Design), pre-filled with SPEC-FLAP §7.13 | Not prepared. |
| 1 | Pre-audit: send source code and fork tests; fix known issues first | Not sent. Blocked on the gate rows above. |
| 2 | Pay 600 USDT on BSC mainnet | Not done (only after the gate). Whether Pool Launch uses `VaultPortal.payAudit` is unverified. |
| 3 | Mechanism review: how liquidity is raised, pool share, vault, tax split; floor multiplier agreed | `docs/MECHANISM.md` is ready for review. Floor multiplier not agreed (MORE proposes 0.1). |
| 4 | Code audit: answer each finding TP / FP / By Design | Not started. |
| 5 | Deploy and enable: post factory addresses and `standard-input.json`, identical to the audited code; Flap enables both factories | Dry run only (`DeployTestnet.s.sol`, 29 simulated transactions). After deployment: the 24 h timelock batch (quotes, routes, creator authority), then Flap's `setLauncherFactoryMultiplier` and `setVaultFactoryMultiplier`. |
| 6 | UIs from Flap's templates | Built: Launcher UI, Mini App and Vault UI packages pass the template's checks, e2e and packaging, with placeholder addresses. Rebuild with the deployed addresses and submit the ZIPs to the Workbench. Mainnet (chain 56) bindings not added. |
| 7 | Launch: book the first launch 1 h ahead; the auditor binds the UI and adds the Low Risk badge | Not started. |

## Open questions for Flap

From [docs/SPEC.md](docs/SPEC.md) (the defaults MORE uses until Flap answers are in SPEC-FLAP §12):

1. Can a launch use the bStock itself as the pool quote? (Default: no; USDT on mainnet.)
2. Is about 96% of supply as vault inventory, with a pool share near 4%, acceptable?
3. Tax model A (Flap's commission is MORE's only share) or model B (no commission; the vault pays MORE by
   Flap's `6 / taxRate` formula)?
4. May the vault call MORE contracts (pool, StabilityPool, Treasury, FlapConfig, RiskConfig)?
5. Will `taxDuration = type(uint32).max` stay accepted?
6. Floor multiplier `m = 0.1` for both factories, and enabling both factories.
7. Is the Guardian as proposer and canceller of MORE's timelock, instead of direct setter power over
   MORE's core settings, acceptable for the Low Risk badge?
8. Does Flap want a 48 h delay on its own beacon upgrades of MORE launchers and vaults?
9. Does `graduationFloorV2` without a launcher return the vault factory's multiplier?
10. Is a `msg.value` field accepted in a launcher data schema?
11. Should the launcher `description()` `quoteToken` be the escrowed bStock or the pool quote?
12. UI: full-screen Vault UI; in-host navigation from the Mini App; a resolved vault as approval spender;
    `launcher-config-preview/v1` on chain 56; the slug `more`; an sUSD approval in the Vault UI.

Raised while building (details in `docs/BUILD-NOTES.md`):

13. Does the host pass launcher `data` as one ABI-encoded struct tuple (as Flap's example decodes it)?
    MORE decodes `abi.decode(data, (LaunchConfig))`.
14. What metadata format does the Portal expect in `meta`? The Mini App sends the image CID from
    `sdk.uploadImage`.
15. The salt is mined against the EIP-1167 clone init code (OpenZeppelin `Clones`), as the live Portal
    deploys tokens; SPEC-FLAP named Solady's `LibClone`, whose init code differs. FT-01 confirms the
    prediction on testnet. Please confirm mainnet uses the same clone.
16. The vault's first revenue booking inside `receive()` costs about 70,000 gas (later bookings and pings
    stay under 30,000). Is that within the tax processor's gas stipend on mainnet?

## License

MIT. See `LICENSE`.
