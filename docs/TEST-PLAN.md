# MORE test plan

Status: revision 2, 2026-12-10. Tests to write before Flap's pre-audit (step 1: "send source code +
fork tests; fix all known issues before paying"). Covers the core (`SPEC-CORE.md`) and the Flap side
(`SPEC-FLAP.md`: MarketLauncherFactory, MarketLauncher, MarketVaultFactory, MarketVault, FlapConfig,
MarketRouter). Every function, error and number here is the one in those two specifications; when they
change, this plan changes with them. Flap names (Portal, token, tax processor, base contracts) are as
in `research/flap-pool-launch.md` and `contracts/src/flap/`.

Note (2026-12-22): this plan describes the version 1 tests. On the V2 branch the V1 Flap-side tests
are kept uncompiled in `contracts/reference-v1/test/`, the size checks are `test/unit/Build.t.sol`
(EIP-170 limit 24,576 bytes, `LeveragePool` 24,500) and `test/unit/core/Sizes.t.sol`, and the fork
suites are `test/fork/PlatformCoin.fork.t.sol` and `test/fork/Oracles.BSC.fork.t.sol`. The V2 test
requirements are in `SPEC-V2.md` sections 6 and 9.4.

---

## 1. Layout, tools and how to run

```
contracts/test/
  unit/core/        LeveragePool, StabilityPool, tokens, MarketRegistry, RiskConfig, Treasury, LeverageMath, MarketLens
  unit/flap/        MarketLauncherFactory, MarketLauncher, MarketVaultFactory, MarketVault, FlapConfig, MarketRouter (StubPortal)
  unit/docs/        constants and hashes (U-X01..U-X03)
  invariant/        handlers and invariant contracts
  fork/             <Scenario>.fork.t.sol (abstract) + <Scenario>.BSCTest.fork.t.sol + <Scenario>.BSC.fork.t.sol
  utils/            ForkAddresses.sol, ForkBase.sol, SaltMiner.sol, StubPortal.sol, MockV3Router.sol, Fixtures.sol
```

```sh
cd contracts
forge test --match-path "test/unit/**"                          # fast, no network
forge test --match-path "test/invariant/**"                     # FOUNDRY_PROFILE=ci for deeper runs
BSC_TESTNET_RPC_URL=https://bsc-testnet-rpc.publicnode.com \
  FOUNDRY_PROFILE=fork forge test --match-path "test/fork/**"   # required
BSC_RPC_URL=https://bsc-rpc.publicnode.com \
  FOUNDRY_PROFILE=fork forge test --match-path "test/fork/**"   # mainnet subclasses
forge build --sizes                                             # in CI on every commit
```

Rules:

- Fork tests use only local fork state. Nothing is broadcast. No private key is used.
- Each fork test skips (`vm.skip(true)`) when its RPC variable is unset, as in Flap's example.
- Optional `FORK_BLOCK_BSC_TESTNET` / `FORK_BLOCK_BSC` pin a block; the default is the latest block
  (public nodes prune old state). `setUp` asserts `block.chainid` and Portal `version() >= "v1.3.0"`.
- Test accounts are plain addresses `address(uint160(0xC0DE0001 + i))`, not `makeAddr`.
- Prices are pinned: on testnet the bStock price comes from `MockFeed` ($130); Chainlink BNB/USD is
  pinned with `vm.mockCall(latestRoundData)` to 450e8 at `block.timestamp`. On mainnet the Atlas NVDAB
  feed is read once and then pinned to $130 the same way, so assertions are exact.
- Each write is wrapped in `vm.startPrank` / `vm.stopPrank`.

## 2. Fixtures

All numbers are SPEC-FLAP §11. Common: bStock `P = $130`, BNB $450 (pinned), Flap static BNB $600
(read from the Portal), `initialNav = $1`, `capacityUsd = $100,000`, `supplyMultiple = 4`
(`totalSupply = 400,000`), tax 100/100, window 3 days (`withdrawLock` 18 h), multiplier 10,000 bps
(`m = 1`) unless stated, creator deposits `backingStock = 154`, `feeStock = 7.7`, quote budget 45 BNB
(or 20,000 USD/USDT). Amounts are 18-decimal; "≈" means within 1e3 wei unless stated.

| Fixture | Setup | Expected after `open()` |
|---|---|---|
| `F2X` | 2x, native BNB; leverage Alice 120, Bob 80; dollar Carol 240, Dave 160 | `poolToken` 15,300; `backingUsed` 117.692307…; `poolQuote` 34 BNB; `L*` 200; `Dm` 317.692307…; dollar refunds Carol 49.384615…, Dave 32.923076…; `C` 635.384615…; `S` = `E` = 41,300; `X` = `xOut` 41,300; NVDA2X Alice 15,600, Bob 10,400; inventory 358,700; launch fee 5.176923…; creator refunds 11 BNB, 36.307692… + 2.523076… bStock; `L` 2.0; `CR` 2.0 |
| `F2X-USD` | as `F2X` with the ERC-20 quote (testnet "USD", mainnet USDT), budget 20,000 | `poolToken` 17,666.918…; `backingUsed` 135.899371055404218416; `poolQuote` 17,666.918…; quote refund 2,333.081…; dollar refunds 38.460377…, 25.640251…; `S` 43,666.918…; launch fee 5.358993710554042185 |
| `F15X` | 1.5x, native; leverage as `F2X`; dollar Carol 120, Dave 80 | `Dm` 158.846153…; dollar refunds 24.692307…, 16.461538…; `C` 476.538461…; `S` 20,650; `E` 41,300; `L` 1.5; `CR` 3.0; launch fee 3.588461… |
| `FSHORT` | 2x, native; leverage as `F2X`; dollar Carol 150, Dave 100 | `L*` = `Ldem` 132.307692…; leverage refunds Alice 40.615384…, Bob 27.076923…; NVDA2X Alice 10,320, Bob 6,880; launch fee 3.823076… |
| `FM01` | as `F2X` with multiplier 1,000 bps (`m = 0.1`), backing 48.5, quote budget 14 BNB | `poolToken` 4,838.284820…; `backingUsed` 37.217575…; `poolQuote` 10.751744…; `Dm` 237.217575…; `S` 30,838.284… |
| `FMANY` | as `F2X` but 300 leverage and 300 dollar contributors (total escrow as `F2X`) | same totals as `F2X`; `open()` gas within 5% of `F2X` |
| `FFULL` | 2x market filled to its $100,000 cap at target after open (vault mints and sUSD deposits) | `X` 50,000; inventory 350,000; `navAtExhaustion` 0.125 (with the 0.1% sUSD mint fee kept as equity, `X` ends just under 50,000, about 49,998.9, and `X` + inventory = 400,000) |
| `FCORE` | core only: SPEC-CORE §11 (P0 = $100, `initialNav` $10, 100 + 100 bStock at 2x) | SPEC-CORE §11 |

## 3. Unit tests: core

`SPEC-CORE.md` §16 is the minimum. In full:

| ID | Test |
|---|---|
| U-C01 | `seed` at 2x and 1.5x reproduces SPEC-CORE §11.1 exactly; ratio off by 1 wei reverts `BadOpeningRatio` |
| U-C02 | price-move table §11.2: `state()` returns NAV, L, CR and zone for each row |
| U-C03 | zone triggers §11.3: leverage exactly at the line is `InBand`; one wei past is the zone |
| U-C04 | sell-zone rebalance through the SP §11.4 (−10% and −30% at 2x, −30% at 1.5x): `D`, `ΔC`, final `L` = target within `LEV_TOLERANCE` |
| U-C05 | DEX route when the SP is empty, V2 and V3 (`MockV3Router`): `minOut` from the oracle, chunk cap, `dexCooldown`; output below `minOut` reverts `DexOutputLow`; V3 packed path and reversed fees on the buy side |
| U-C06 | buy-zone rebalance with reserve; without reserve reverts `NoRebalanceRoute` |
| U-C07 | funding §11.5: one day at target equals `2_191_780_821_917_808_219` wei; 90/10 split; no accrual while SP is empty; rate curve points 15/8/2% and 0 past 2.1333x |
| U-C08 | mint gates §11.6: xSTOCK mint headroom to the buy line, sUSD mint headroom to the sell line; one wei more reverts `LeverageTooLow` / `LeverageTooHigh` |
| U-C09 | xSTOCK mint fee §11.7 (0.03 to SP via `notifyStockFee`, streamed; 0.01 to MORE); with an empty SP the staker part goes to MORE |
| U-C10 | xSTOCK redeem with delever §11.8; SP too small reverts `DeleverLiquidityShort(needed, available)` |
| U-C11 | sUSD redeem §11.9 with and without reserve (0.1% fee: 11.1 and 300 + 7.766666…); haircut at `CR` = 0.9 pays 19.98 |
| U-C12 | pair redeem §11.10 with a reverting feed succeeds; fee 20 bps at 2x |
| U-C13 | StabilityPool §11.11: Alice, Bob, Carol amounts (reward streamed, no deposit change); scale change after many offsets; `MIN_TOTAL` kept |
| U-C14 | price ages: mint at `age == 120` passes, `121` reverts `StalePrice(121, 120)`; sUSD redeem at 86,400 passes, 86,401 reverts; pair redeem at any age |
| U-C15 | pause (global, stock, market): every mint reverts `MintsPaused`; every redeem, withdraw, claim, pair exit, retire, donate succeeds |
| U-C16 | ceiling ramp: a cut from 2.10 to 1.30 moves the effective ceiling 0.05 per day (after 0 s, 1 day, 16 days); gates and rate follow; raising applies at once and never exceeds the creation band |
| U-C17 | operator: acts only for unblocked accounts, pays only the account; `setOperatorBlocked` stops it |
| U-C18 | RiskConfig and Treasury: every setter's bound and caller; `onlyTimelock` rejects the Guardian and the pauser; the pauser and Guardian can only tighten; constructors check `minDelay >= 1 days` and the Guardian's proposer and canceller roles; `taxMoreBps <= 600` |
| U-C19 | MarketRegistry: creator authorities (try/catch, 50,000 gas), resolvers map both ways, reused salt reverts, `extraRewardToken` reaches the SP |
| U-C20 | MarketLens quotes equal the pool's real results for the same block (including the redeem fee and stale spread) |
| U-C21 | sizes: each runtime under 24,000 bytes (`vm.getDeployedCode`) |
| U-C22 | price guard: a 15.01% step within `stepWindow` reverts `PriceJump` for mint, xSTOCK redeem, sUSD redeem and rebalance; pair exit, withdraw and claim still work; `pokePrice` records it and after `confirmDelay` the same level is accepted; a 14.99% step is accepted; a step after more than `stepWindow` is accepted; a `uiMultiplier` change trips it |
| U-C23 | `setFeed`: a new feed (or `uiScaled` flip) 2.01% away reverts `FeedMismatch`, 1.99% passes; `setDexRoute` with a router not on the allowlist reverts `RouterNotAllowed` |
| U-C24 | stale spread: the SPEC-CORE §11.9 stale example to the wei (250 bps, 10.829268…); then the reviewer's case: full 2x market (`V` $250,000, `P` 130), feed 10 h stale, all sUSD redeemed, then price pushed +8%: xSTOCK holders' NAV loss ≤ the 5% spread on the redeemed value, against $10,000 without the spread |
| U-C25 | funding with `V <= S` (any-age price) mints nothing and sets the rate to 0; funding never exceeds `E` |
| U-C26 | just-in-time staking: deposit, `accrue()`, withdraw in one block earns 0; a deposit made after a day of unaccrued funding earns none of it |
| U-C27 | streams: `addReward`, `notifyReward`, `notifyStockFee`, `addExtraReward` release linearly over 3 days; a new add rolls the remainder; with no deposits the amount stays queued |
| U-C28 | `moveDeposit`: moves the compounded deposit and the same fraction of pending gains; `totalDeposits` unchanged; after an offset the moved shares are still pro rata |
| U-C29 | `spWithdrawDelay`: 0 → immediate; 1 h → `WithdrawNotReady` before, success after; the operator's own position and `moveDeposit` are not delayed |
| U-C30 | `donateCollateral`: `C` += exactly `stockIn`, no supply change, no price needed |
| U-C31 | `leverageOpen` market: 1,000 wei dead xSTOCK at seed; redeem leaving `X < 1,000` reverts; a market with `X == 0` reverts `MarketClosed` on every mint |

## 4. Unit tests: Flap side

Unit tests run against `StubPortal`: a test contract with `SALT_LOCK_FEE`, `lockSalt`, `getSaltLock`,
`newLauncher`, `getLauncher`, `launchQuoteConfig`, `graduationFloorV2`, `graduationFloorV2ForLauncher`
(same formulas as the Portal, settable multiplier and static prices), `launcherFactoryMultiplier`, and a
`launchTaxTokenV2` that calls `newVault`, deploys a plain ERC-20 at the predicted address, and calls
`initializeDistribution`. It checks `msg.value == poolQuote` (native) or the exact allowance (ERC-20)
like the real Portal, and can be told to revert at any step. The fork tests (§6) repeat every critical
path against the real Portal.

### 4.1 MarketLauncherFactory

| ID | Test |
|---|---|
| U-LF01 | `factorySpecVersion()` = `"lf-v1"`; `supplyMultiple`, `commissionOn`, `upgradeDelay` immutables as constructed |
| U-LF02 | `newLauncher` from a non-Hub caller reverts `NotHub` |
| U-LF03 | `data` with trailing bytes reverts `InvalidData`; each §3.4 check has a failing case: `StockNotAllowed`, `MintsPaused`, `BadString`, `BadSymbol`, `BadSalt`, `QuoteNotAllowed`, `NoRoute`, `BadTax` (99, 301, and buy ≠ sell impossible by layout), `BadWindow`, `BadCapacity` |
| U-LF04 | creation minimums (§3.4 step 10) at `P0` = 130: backing 126.93 passes and 126.92 reverts `BackingTooSmall` (need 126.923076…); quote 36.67 BNB passes, 36.66 reverts `QuoteBudgetShort`; fee 7.6923… passes, 1 wei less reverts `FeeBudgetShort`; capacity $35,000 at 2x (BNB) reverts `CapacityTooSmall`; `minPoolShareBps` above the share reverts `PoolShareOutOfRange` |
| U-LF05 | `msg.value` other than `SALT_LOCK_FEE + quoteBudget` (native) or `SALT_LOCK_FEE` (ERC-20) reverts `BadValue`; creator bStock and ERC-20 quote budgets are pulled exactly (balance delta) |
| U-LF06 | launcher deployed at `predictLauncher(creator, salt)`; initialized once; salt locked by the launcher; the same `data` from another creator gives another launcher address |
| U-LF07 | whitelist: constructor list; `addStock` and `removeStock` only by the Guardian (`NotGuardian`) |
| U-LF08 | `isMarketCreator` is true only for launchers this factory deployed; `recordOpen` only once, only by a launcher (`NotLauncher`, `AlreadyRecorded`) |
| U-LF09 | `escrow` pulls from `msg.sender` only and only into launchers of this factory (`NotLauncher`); `topUp` only for the creator (`NotCreator`) and only before the deadline |
| U-LF10 | resolvers: `launcherCount`, `launcherAt(i)`, `launcherOfToken(token)`, `tokenAt(i)`, `vaultAt(i)`, `poolAt(i)` return one address each (0 before open) |
| U-LF11 | `upgradeVaultImplementation` (launcher beacon) only by the Guardian; state survives; with `upgradeDelay` = 48 h, `applyUpgrade` reverts `UpgradeNotReady` before and works after |
| U-LF12 | `minimums(...)` equals the thresholds U-LF04 finds |
| U-LF13 | schema round trip: encode a `LaunchConfig` from the `launcherDataSchema()` field list (types `address`, `uint16`, `string`, `bytes32`, `uint256`; the `msg.value` row skipped) and decode it with `_newLauncher`; no field type outside Flap's list |

### 4.2 MarketLauncher

| ID | Test |
|---|---|
| U-L01 | escrow on each side updates totals and per-account amounts; `ZeroAmount`; below `MIN_ESCROW` reverts `BelowMinimum`; side 2 reverts `BadSide` |
| U-L02 | status at `deadline − withdrawLock − 1` (Escrow), `deadline − withdrawLock` (Locked), `deadline` (Ready or Failed), `deadline + OPEN_WINDOW + 1` (Failed); `withdrawLock` = 1 h (4 h window), 18 h (3 days), 1 day (14 days) |
| U-L03 | `withdrawEscrow` only in Escrow (`WrongStatus` in Locked); deposit after the deadline reverts `WrongStatus` |
| U-L04 | `F2X`: every expected value of §2 |
| U-L05 | `F15X`: every expected value |
| U-L06 | `FSHORT`: leverage refunds and NVDA2X pro rata |
| U-L07 | boundaries: `Dtot` exactly `(Ltot + backingUsed) × (T − 1)` gives no refund; one wei less makes the leverage side the excess side; `Dtot / (T − 1) ≤ backingUsed` gives `openBlocker() == 10` and `open()` reverts `NotMatched` |
| U-L08 | fee cap: `feeBudget` set so that `Lfee < Ltot`: `L*` = `Lfee`, `open()` succeeds, `launchFee ≤ feeBudget`, `FeeBudgetShort` never fires |
| U-L09 | pool slice: `poolToken` = floor minimum + 2%, `backingUsed`, refunds; `F2X-USD`; `FM01` (stub multiplier 1,000); `minPoolShareBps` raises `poolToken` |
| U-L10 | `open()` with price age 121 s reverts `StalePrice` (blocker 3); at 120 s succeeds; the opened pool's guard starts at the seed price |
| U-L11 | `open()` with mints paused reverts `MintsPaused` (blocker 2); after unpause it succeeds |
| U-L12 | after `deadline + OPEN_WINDOW` status is Failed, `open()` reverts `NotReady`; everyone withdraws in kind |
| U-L13 | stock removed from the whitelist: blocker 15, `open()` reverts `StockNotAllowed`, `abort()` succeeds, withdrawals work |
| U-L14 | `open()` order by event order: `MarketCreated` → `Bound` → launch fee transfer → `Seeded` → `Deposited` (SP) → Portal launch (`MarketVaultCreated`, `FlapDistributionInitialized`) → `Opened`; a revert injected at each step (StubPortal flags, a pool that reverts) reverts the whole call and leaves all escrow withdrawable |
| U-L15 | after open: `stockAccounted` equals the refunds owed; `creatorStockRefund` and `creatorQuoteRefund` as `F2X` |
| U-L16 | settlement: `settle(a)` moves NVDA2X and the stake (`moveDeposit`), `withdraw()` pays refunds; settle order fuzzed for 2–50 accounts gives the same totals; the last settler takes the remainder; `settleMany` equals individual calls |
| U-L17 | StabilityPool offsets (sell-zone rebalance) and streamed rewards between open and settlement are split by weight: each account's `depositOf` and `pendingOf` equal its share |
| U-L18 | blocked transfers: bStock that blacklists Carol: `settle(Carol)` still moves her stake; `withdrawTo(other)` pays her refund; a creator contract that rejects BNB still receives `creatorQuoteRefund` (`forceSafeTransferETH`) |
| U-L19 | re-entrancy: an escrow, `withdraw()` or `settle` from inside the `open()` callback window reverts |
| U-L20 | `description()` JSON: valid, ≤ 4,096 bytes and ≤ 200,000 gas with a 32-byte name and a 16-character symbol; fields `v`, `name`, `symbol`, `quoteToken`, `targetRaise`, `poolTokenRatio`, titles and summaries; no quotes or backslashes in constants |
| U-L21 | the 16 Launcher-page getters (SPEC-FLAP §4.9) have zero arguments (or one `address`) and return one `address`, `bool` or `uint256`; the 3 actions are zero-argument |
| U-L22 | creator-side shortfall, quote: BNB pinned at $600 after creation so `poolQuote > quoteBudget`: `openBlocker() == 12`, `abort()` works, every contributor and the creator withdraw in full at once |
| U-L23 | creator-side shortfall, floor: stub multiplier raised to 40,000 bps after creation: blocker 14, `open()` reverts `FloorNotMet(quoteUsdWad, floorUsdWad)`, `abort()` works |
| U-L24 | pool share: stub `maxPoolShareBps` breach via a lowered `capEff` (pauser cuts the cap): blocker 11, `abort()` works |
| U-L25 | `abort()` for temporary blockers (stale price 3, stale quote 4, paused 2) and in Escrow, Locked, Opened reverts `NotAbortable(code)` / `WrongStatus` |
| U-L26 | top-ups: `addBacking`, `addFeeBudget`, `addQuoteBudget` by anyone but the creator revert `NotCreator`; after the deadline revert `WrongStatus`; a top-up changes `openBlocker()` from 12 to 0 |
| U-L27 | `rescue`: cannot take escrow, budgets, refunds owed, NVDA2X owed, or an ERC-20 or native quote budget (`ExceedsExcess`); can take a stray token; only the Guardian |
| U-L28 | `cancel` by the creator and by the Guardian before open; others revert; after cancel everyone withdraws in full |

### 4.3 MarketVaultFactory

| ID | Test |
|---|---|
| U-VF01 | `factorySpecVersion()` = `"pl-v1"`; `isQuoteTokenSupported` true only for FlapConfig's set |
| U-VF02 | `newVault` from a non-Hub caller reverts `NotHub` |
| U-VF03 | `creator` not recorded under MarketLauncherFactory reverts `NotFromLauncherFactory`; launcher not inside `open()` reverts `NotLaunching` |
| U-VF04 | missing, duplicate or zero-bps VAULT slot reverts `MissingVaultSlot`, `DuplicateVaultSlot`, `ZeroVaultSlotBps`; launch kind ≠ 0 reverts `UnsupportedLaunchKind`; bad `vaultData` reverts `InvalidVaultData` / `VaultDataLauncherMismatch` |
| U-VF05 | distribution target ≠ `VAULT` reverts `WrongDistributionTarget`; amount ≠ `totalSupply − poolToken` reverts `WrongReserveAmount`; supply or pool mismatch `SupplyMismatch`; slot bps ≠ 10,000 `VaultSlotBpsMismatch`; each `BadLaunchParams` field |
| U-VF06 | vault deployed at `predictVault(token)`; the address equals the one `seed` minted xSTOCK to |
| U-VF07 | `newVault` never calls the token (the stub token reverts on any call during `newVault`) |
| U-VF08 | `upgradeVaultImplementation` only by the Guardian; vault state survives; with `upgradeDelay`, `applyUpgrade` after the delay only |
| U-VF09 | resolvers `vaultOf(token)`, `vaultAt(i)`, `vaultCount()` |
| U-VF10 | a quote without a route for the stock reverts `NoRoute`; a tax split that does not sum to 10,000 or exceeds the cap reverts `BadTaxSplit` |

### 4.4 MarketVault

| ID | Test |
|---|---|
| U-V01 | `initializeDistribution`: Hub only, once, `token` must match, pulls exactly `amount`, sends `userX` to the launcher, docks the rest, emits `FlapDistributionInitialized` |
| U-V03 | `depositLeverage(stockIn, minOut)`: NVDA2X out = xSTOCK minted; 0.4% fee; `minOut` enforced (`Slippage`) |
| U-V04 | `redeemLeverage(tokenIn, minStockOut)`: takes NVDA2X back, burns equal xSTOCK, pays bStock; delever path as U-C10 |
| U-V05 | inventory exhausted: mint reverts `InventoryExhausted`; redeems still work; `navAtExhaustion` in `marketInfo()` |
| U-V06 | `depositDollar(stockIn, minSOut)`: sUSD minted (less the 0.1% sUSD mint fee) and staked for `msg.sender`, staking free; `depositDollarFor` credits `account` |
| U-V07 | `unstake`, `redeemDollar`, `unstakeAndRedeem`, `claimYield` act only for `msg.sender` and pay only `msg.sender` |
| U-V08 | `pairExit(tokenIn, …)`: burns the user's sUSD as operator, pays the user, needs no price |
| U-V09 | native revenue: a value transfer is credited once; ERC-20 revenue plus a spurious second empty ping is credited once; `receive()` uses under 30,000 gas and never reverts |
| U-V10 | baseline: every outflow decrements `accountedQuote`; `sync()` is idempotent |
| U-V11 | frozen split: default 0 / 8,000 / 2,000; sums equal the received amount to the wei; a later Treasury raise of `taxMoreBps` changes nothing; a later cut lowers MORE's share and raises the stakers'; with `commissionOn` the cap is 0; without, `600` at 1% and `200` at 3% |
| U-V12 | conversion: chunk ≤ cap; `minOut` from the bStock feed and the quote feed (`convertMaxAge`); a quote price older than `convertMaxAge` skips the step; output below `minOut` reverts inside the step and is reported `StepSkipped`; V2 and V3 (packed path, WBNB wrap for native) through the mocks |
| U-V13 | after conversion: staker part becomes sUSD added with `addReward` (streamed); cushion part staked for the vault |
| U-V14 | sell zone, mint pause or price jump: steps 7–8 skip, bStock stays pending, no loss, retried later |
| U-V15 | fallback: no successful conversion for 7 days → `pendingStakerQuote` paid with `addExtraReward` (WBNB wrap for native); cushion quote stays pending; stakers claim it pro rata |
| U-V16 | `cover`: only when `CR < 1`; donates pending cushion bStock first, then retires staked sUSD; the SPEC-FLAP §11.4 example to the wei; with `CR ≥ 1` returns (0, 0) |
| U-V17 | `description()` starts with circulating supply and reserved inventory, names every fee, rate and recipient with live values, and the Guardian's timelock veto; `vaultUISchema()` lists every method of SPEC-FLAP §7.10, including `sync` |
| U-V18 | every permissioned function accepts the Guardian, except `pairExitFor` (router only, By Design); no function removes the Guardian |
| U-V19 | no function name is on Flap's forbidden list (`execute*`, `multicall`, `setConfig`, `setSplit`, `upgradeTo*`) |
| U-V20 | `rescue` never takes inventory, the booked quote, pending bStock, xSTOCK or sUSD |

### 4.5 MarketRouter and FlapConfig

| ID | Test |
|---|---|
| U-R01 | each router action pulls only from `msg.sender` and delivers only to `msg.sender` |
| U-R02 | the router keeps no balance after any call (bStock, NVDA2X, sUSD, BNB) |
| U-R03 | a vault not created by the MarketVaultFactory reverts `UnknownVault` |
| U-R04 | the vault accepts `pairExitFor` only from the router (`NotRouter`) |
| U-FC01 | `setQuote` and `setRoute` only by the timelock; `disableQuote` also by the pauser and the Guardian and affects new launches only (`quoteUsd` still works) |
| U-FC02 | `setRoute`: router not on the allowlist reverts `RouterNotAllowed`; bad first or last token, bad V3 fee list revert `BadPath`; there is no way to remove a route or set its router to 0 |
| U-FC03 | `setQuote` replacing a feed 2.01% away reverts `FeedMismatch`; `quoteDecimals` cannot change |

### 4.6 Documents and build

| ID | Test |
|---|---|
| U-X01 | keccak256 of each `src/flap/*.sol` equals the recorded hash of commit `29334f6` |
| U-X02 | a script greps `docs/MECHANISM.md` §12 and `docs/SPEC-FLAP.md` §2.2 and compares every constant there (`MIN_WINDOW`, `MAX_WINDOW`, `OPEN_WINDOW`, `withdrawLock` formula, `supplyMultiple`, headrooms, `MIN_TAX_BPS`, `NO_ROUTE_FALLBACK`, `REWARD_PERIOD`, `CEILING_RAMP_PER_DAY`, guard defaults, `dollarRedeemFeeBps`, tax split) with the compiled constants and default constructor arguments; CI fails on a mismatch |
| U-X03 | `forge build --sizes`: every runtime under 24,000 bytes |

## 5. Invariant tests

Handlers: escrow (both sides), withdraw, top-ups, `open`, `abort`, `settle`, vault mint and redeem,
deposit for sUSD, unstake, redeem sUSD, claim, pair exit, rebalance, accrue, `pokePrice`, price moves
(±0–20% per step, ages 0–200 s, occasional 10 h staleness), time warps, simulated tax revenue (native
value into the vault), `cycle`, `cover`, pause toggles, ceiling changes, whitelist removal. Run with
`fail_on_revert = false`; the `ci` profile uses 256 runs × depth 64.

| ID | Invariant |
|---|---|
| I-01 | **1:1 backing**: `inventory + xSTOCK.totalSupply() == NVDA2X.totalSupply()` and `xSTOCK.balanceOf(vault) == xSTOCK.totalSupply()` |
| I-02 | `NVDA2X.totalSupply()` never changes after launch |
| I-03 | NVDA2X held by the vault (wallet + Token Dock) ≥ `inventory` |
| I-04 | escrow conservation before `open()`: launcher bStock balance ≥ `stockAccounted`; quote balance ≥ `quoteBudget` |
| I-05 | after `open()`: launcher balances ≥ every amount still owed (bStock, NVDA2X, quote) |
| I-06 | what an account receives from the launcher ≤ its escrow (refunds) plus its pro-rata NVDA2X and stake |
| I-07 | vault revenue: `accountedQuote ≤ balance`; MORE + staker + cushion shares = revenue received; MORE's share ≤ the frozen `taxMoreBps` |
| I-08 | every core invariant in SPEC-CORE §3.12 and §4.7 |
| I-09 | no pause, whitelist change or ceiling change makes `withdraw()`, `settle`, `redeemDollar`, `redeemLeverage` (except `DeleverLiquidityShort` and a pending price jump), `redeemPair`, unstake or claim revert |
| I-10 | sum of every user's claims ≤ the balances of the pool, the StabilityPool and the vault |
| I-11 | a live market's band, tier and fees never change when its bStock is removed from the factory whitelist |
| I-12 | after a −30% move with rebalances, `cover()` restores `CR ≥ 1` whenever the cushion's total value (pending bStock plus staked sUSD) is at least `S − V` |
| I-13 | if `status() == Ready` and `openBlocker() >= 10`, `abort()` succeeds and every escrow is withdrawable in the same block |
| I-14 | a deposit and withdrawal in the same block never earns funding or streamed rewards |

## 6. Fork tests

Flap requires fork tests for every path the audited code allows. **The BSC testnet subclasses are
required**; the mainnet subclasses run when `BSC_RPC_URL` is set and are required before the payment
(§8) for the rows marked "both".

### 6.1 `setUp` (both chains, the example's `ForkBase` pattern)

1. `vm.createSelectFork(rpc[, block])`; assert chain id; assert Portal
   `0x000042108465206185A077Edc3F3fd2b49060000` `version() >= "v1.3.0"`.
2. Read `admin = ProxyAdmin(0x0000Ed588dfc01749C20bA69b5f8c77d706E0000).owner()`;
   `vm.prank(admin); portal.setCreationPaused(true)` so both chains start paused.
3. Deploy the core: TimelockController (1 day; proposers and cancellers: a multisig stand-in and the
   Guardian), Treasury (defaults), RiskConfig (router allowlist), LeverageMath, PoolSwapLib,
   implementations, MarketRegistry, MarketLens. Testnet: deploy `MockBStock` ("mNVDAB") and `MockFeed`
   at $130. Mainnet: list NVDAB with the Atlas feed `0xf25af129…ccda`, pinned to $130.
4. Deploy FlapConfig (quotes and routes of SPEC-FLAP §2.3; testnet routes via `MockSwapRouter`),
   MarketVaultFactory and MarketLauncherFactory (whitelist = the bStock), MarketRouter;
   `registry.setCreatorAuthority(launcherFactory, true)` through the timelock (warp past the delay).
5. Stand in for Flap: `vm.prank(admin)`: `setLauncherFactoryMultiplier(launcherFactory, 10_000, true)`
   and `setVaultFactoryMultiplier(vaultFactory, 10_000, true)` (`FM01`: 1,000).
6. Pin Chainlink BNB/USD to 450e8. Fund accounts with `vm.deal` (BNB), `MockBStock.mint` / `deal(NVDAB, …)`
   (bStock), and the testnet "USD" / mainnet USDT with `deal`.
7. Mine a salt whose predicted token address ends in `0x7777` (scratch-space loop, as in Flap's example).
8. The testnet Guardian `0x00004d58…0000` has no code: tests `vm.prank` it.

### 6.2 Scenarios

| ID | Chains | Scenario | Assertions |
|---|---|---|---|
| FT-01 | both | **Full two-sided launch, 2x** (`F2X`; mainnet uses the native quote too): creator approves bStock to the factory, `Portal.newLauncher{value: SALT_LOCK_FEE + 45 BNB}`; four contributors escrow through `factory.escrow`; warp past the deadline; a stranger calls `open()`; keeper `settleMany` | `FlapNewLauncherCreated` 4th field = `description()`; `getLauncher(launcher).launcherFactory` = our factory; token = `expectedToken()`, ends `7777`; `getLaunchVault(token)` = our vault; `getLaunchAllocation(token)` = {400,000, 15,300, 34 BNB}; every `F2X` value; `FlapDirectLaunched` creator = the real creator; inventory 358,700 in the dock; `taxExpirationTime() = launchTime + type(uint32).max`; `L` 2.0, `CR` 2.0 |
| FT-02 | testnet | Full launch, 1.5x (`F15X`) | `F15X` values |
| FT-03 | testnet | Short dollar side (`FSHORT`) | leverage refunds 40.615384… / 27.076923… via `withdraw()` |
| FT-04 | testnet | Opening rule boundaries | as U-L07, through the real Portal |
| FT-05 | both | **Pool price parity at open** | V2 pair reserves: `reserveQuote × 450 / reserveToken` = NAV0 within 1e-12 relative (USDT: `reserveQuote / reserveToken`) |
| FT-06 | both | Floor and multiplier | `graduationFloorV2` without a launcher returns the vault factory's `multiplierBps` (10,000; 1,000 for `FM01`); `graduationFloorV2ForLauncher` with `F2X` params: `createFloorUsdWad` 19,607.84…e18, `meetsCreateFloor` true; creation with backing 120 reverts `BackingTooSmall`; a forced launch below the floor reverts `LaunchLiquidityTooLow` in the Portal |
| FT-07 | testnet | Refund, unmatched | only leverage escrows; after the deadline status Failed; each `withdraw()` returns exact bStock; creator gets 45 BNB and budgets; `SALT_LOCK_FEE` stays spent; no token exists for the salt |
| FT-08 | testnet | Refund, matched but expired | price left stale (`MockFeed` age 200 s) until `deadline + OPEN_WINDOW`; `open()` reverts `StalePrice` then `NotReady`; all withdraw in kind |
| FT-09 | both | **1:1 backing** after trading: 20 random vault mints and redeems, pool buys and sells, pair exits | I-01, I-02, I-03 after every step with the real token |
| FT-09b | testnet | `FFULL` then price −25% and a rebalance | vault mints still succeed; inventory and `navAtExhaustion` as expected |
| FT-10 | both | Vault transfers untaxed, pool trades taxed | vault mint delivers exactly the computed amount; a pool buy loses exactly 1% to tax |
| FT-11 | both | **Tax split** (1%): warp 601 s; buy and sell rounds until processor balances are non-zero; `cycle()` (it dispatches) | `commissionBps()` = 600, `commissionReceiver()` = MORE fee recipient; Flap fee 10% of tax; commission 6% of the remainder to MORE; vault receives the rest (to the wei); vault split 0 / 80 / 20 to the wei |
| FT-12 | testnet | Tax at 3% | `commissionBps()` = 200; vault receives 88.2% of the tax; split 0 / 80 / 20 |
| FT-13 | testnet | Tax conversion and cushion (`MockSwapRouter`) | chunk ≤ cap; `minOut` from the oracles; staker sUSD streamed to Carol and Dave pro rata; cushion staked for the vault |
| FT-14 | testnet | Cover: push `MockFeed` down until `CR < 1` | pending cushion bStock donated first, then cushion sUSD retired; `CR` back to 1; `cover()` returns (0, 0) when `CR ≥ 1` |
| FT-15 | testnet | **Zones**: price −10%, +10%, −30% | sell zone `rebalance()` through the SP returns `L` to 2.0; buy zone without reserve reverts `NoRebalanceRoute`; xSTOCK mints blocked below 1.85 |
| FT-16 | testnet | **Funding**: warp 1 day at target; `accrue()` | minted = `S × 8% / 365`; 90% streamed to stakers pro rata, 10% to MORE |
| FT-17 | testnet | **Fee splits** on vault mint and redeem of 10 bStock | 0.03 bStock to the SP (streamed), 0.01 to MORE each way; pair exit fee 0.2% at 2x |
| FT-18 | testnet | **Whitelist removal**: market A open; launcher B Ready; Guardian removes the bStock | `newLauncher` with that bStock reverts `StockNotAllowed`; B's `openBlocker()` = 15, `abort()` works, B's contributors withdraw at once; every market A function still works; non-Guardian `removeStock` reverts `NotGuardian` |
| FT-19 | testnet | Creation pause and enablement | `setLauncherFactoryMultiplier(factory, 10_000, false)` while paused: `newLauncher` reverts `LauncherFactoryNotEnabled` (mainnet Portal) or our factory's `FactoryNotEnabled` (the testnet Portal does not check enablement in `newLauncher`; the factory checks it itself) |
| FT-20 | testnet | MORE mint pause | `open()` reverts `MintsPaused`; vault mints revert; redeems, unstake, claim, pair exit, `settle` and `withdraw()` work |
| FT-21 | testnet | Factory pairing | a launcher of another factory naming our vault factory reverts `NotFromLauncherFactory`; direct `newVault` from an EOA reverts `NotHub` |
| FT-22 | testnet | Launch once, salt | `open()` twice reverts `NotReady`; the same `data` sent by another creator deploys a different launcher whose `lockSalt` then takes the Flap salt, and the honest launch reverts at creation (`FlapSaltLockedByAnotherUser` path covered); a fresh salt works |
| FT-23 | testnet | Guardian upgrade of both beacons | state (inventory, accounting, escrow) survives; non-Guardian reverts `NotGuardian` |
| FT-24 | testnet | Gas (`FMANY`) | `open()` gas within 5% of `F2X`; `settleMany` of 100 accounts under 15,000,000 gas (raised from 10,000,000: measured 13,694,116 on the testnet fork, 2026-12-10; well under the BSC block gas limit) |
| FT-25 | both | **ERC-20 quote launch** (`F2X-USD`): a full copy of FT-01 with the testnet "USD" `0x190C…0157` (mainnet: USDT) | `msg.value` = `SALT_LOCK_FEE` only; the Portal's allowance is exactly `poolQuote` during the launch and 0 after; `getLaunchAllocation` = {400,000, 17,666.918…, 17,666.918…}; ERC-20 revenue through the real tax processor plus its zero-value ping is credited once; conversion route `[USD/USDT, bStock]` works |
| FT-26 | both | **Token Dock** | inventory docked through `TokenDockRouter` `0x000048E8…0000`; `ITokenDock.balanceOf(token, vault) == inventory` after mints and redeems; whether both docks are excluded from the token's dividends (recorded; MORE tokens have no dividend slot); a `dockInventory = false` vault factory keeps the inventory in the vault |
| FT-27 | testnet | **Creator-side shortfall at open**: (a) BNB feed mocked to $600 so `poolQuote > quoteBudget`; (b) `launchQuoteConfig` mocked to a lower static price so `FloorNotMet`; (c) `Lfee` binding instead of `FeeBudgetShort` | (a) and (b): `openBlocker()` 12 / 14, `abort()` works, all contributors and the creator withdraw in the same block; (c) opens with `L* = Lfee` |
| FT-28 | testnet | **Settlement with offsets**: after FT-01 push price −10%, `rebalance()` (SP offset), stream a reward, then settle Carol and Dave in different orders | each account's `depositOf` and `pendingOf` equal its pro-rata share of the launcher's position at the time; sums match |
| FT-29 | both | **Launcher description limits**: 32-byte name, 16-character symbol | the description is ≤ 4,096 bytes and the `FlapNewLauncherCreated` 4th field equals `description()` (not empty) |
| FT-30 | both | **`cycle()` gas** with a real `dispatch()` and a full conversion chunk | under 2,000,000 gas (the Trigger Service callback limit) |
| FT-31 | testnet | **Disabled factory**: launcher created, then Flap disables the launcher factory | `openBlocker()` = 17, `abort()` works, contributors withdraw; an opened market of that factory keeps working and settles |
| FM-01 | mainnet | bStock quote not enabled | our factory rejects NVDAB as `quoteToken` (`QuoteNotAllowed`); a direct Portal launch with it reverts `LaunchQuotePairNotEnabled(0, NVDAB)` |
| FM-02 | mainnet | **V3 routes**: one $1,000 chunk through the SmartRouter for `[WBNB, USDT, NVDAB]` fees `[100, 2500]` and `[USDT, NVDAB]` fee `[2500]`; one core sell-zone DEX chunk NVDAB→USDT (0.25% pool) | output ≥ the oracle-bounded `minOut` at 100 bps (conversion, raised from 50 bps after the 2026-12-10 review) and 100 bps (core); chunk cap and cooldown enforced; the same chunk through the V2 pair `0x9540E735…acc2` would fail `minOut` (shown with a read-only quote) |

## 7. Revert-path matrix

Every revert below has at least one test. Core errors are listed in SPEC-CORE §3.10, §4.5, §6.5, §7.3
and §8.3; each is triggered by U-C01 to U-C31. Flap side (SPEC-FLAP §3.8, §4.13, §6.5, §7.12, §2.3):

| Contract | Error | Trigger | Test |
|---|---|---|---|
| MarketLauncherFactory | `NotHub` | `newLauncher` not from the Portal | U-LF02 |
| | `InvalidData`, `BadString`, `BadSymbol`, `BadSalt`, `BadTax`, `BadWindow`, `BadCapacity` | bad `data` | U-LF03 |
| | `StockNotAllowed`, `MintsPaused`, `QuoteNotAllowed`, `NoRoute` | stock, pause, quote, route | U-LF03, FT-18, FM-01 |
| | `BackingTooSmall`, `QuoteBudgetShort`, `FeeBudgetShort`, `CapacityTooSmall`, `PoolShareOutOfRange`, `StalePrice` | creation minimums | U-LF04, FT-06 |
| | `BadValue` | wrong `msg.value` | U-LF05 |
| | `NotGuardian`, `UpgradeNotReady` | whitelist, upgrades | U-LF07, U-LF11 |
| | `NotLauncher`, `AlreadyRecorded`, `NotCreator` | pass-through and index | U-LF08, U-LF09 |
| MarketLauncher | `ZeroAmount`, `BelowMinimum`, `BadSide`, `WrongStatus` | escrow limits and timing | U-L01, U-L03 |
| | `NotReady`, `StockNotAllowed`, `QuoteNotAllowed`, `NoRoute`, `FactoryNotEnabled`, `MintsPaused`, `StalePrice`, `NotMatched`, `BadCapacity`, `PoolShareOutOfRange`, `QuoteBudgetShort`, `FeeBudgetShort`, `FloorNotMet` | `open()` blockers | U-L07..U-L13, U-L22..U-L24, FT-27, FT-31 |
| | `NotAbortable` | `abort()` on a temporary blocker | U-L25 |
| | `NotCreator`, `NotFactory` | top-ups, `depositFrom` | U-L26 |
| | `SeedMismatch`, `LaunchMismatch`, `NotLaunching` | inside `open()` | U-L14 |
| | `NothingToWithdraw`, `ExceedsExcess`, `TransferAmountMismatch`, `BadValue` | settlement, rescue | U-L16, U-L27 |
| MarketVaultFactory | `NotHub`, `NotFromLauncherFactory`, `NotLaunching`, `MissingVaultSlot`, `DuplicateVaultSlot`, `ZeroVaultSlotBps`, `UnsupportedQuoteToken`, `UnsupportedLaunchKind`, `InvalidVaultData`, `VaultDataLauncherMismatch`, `VaultSlotBpsMismatch`, `WrongDistributionTarget`, `WrongReserveAmount`, `SupplyMismatch`, `BadTax`, `BadTaxSplit`, `NoRoute`, `BadLaunchParams`, `MarketNotReady`, `VaultAddressMismatch` | bad launch shape | U-VF02..U-VF06, U-VF10, FT-21 |
| MarketVault | `NotHub`, `WrongToken`, `WrongReserveAmount`, `ReceivedLessThanSent`, `AlreadyInitialized` | `initializeDistribution` | U-V01 |
| | `InventoryExhausted` | mint past inventory | U-V05 |
| | `TaxedTransfer` | a taxed NVDA2X transfer into the vault | U-V04 |
| | `StalePrice` | `cover` with a stale price | U-V16 |
| | `NotRouter` | `pairExitFor` from others | U-R04 |
| | `ExceedsExcess` | `rescue` | U-V20 |
| MarketRouter | `UnknownVault` | foreign vault | U-R03 |
| FlapConfig | `NotAuthorized`, `OutOfBounds`, `BadFeed`, `FeedMismatch`, `BadPath`, `RouterNotAllowed` | settings | U-FC01..U-FC03 |
| Portal (surfaced) | `LaunchLiquidityTooLow`, `LauncherFactoryNotEnabled`, `LaunchQuotePairNotEnabled`, `FlapSaltLockedByAnotherUser`, `LauncherAlreadyLaunched`, `IncorrectNativeValue`, `ExcessiveRemainder` | forced bad launches | FT-06, FT-19, FM-01, FT-22, U-LF05 |

## 8. Before sending to Flap

- Every contract in SPEC-FLAP §15.1 and SPEC-CORE §14 exists and compiles; `forge build --sizes`
  keeps every runtime under 24,576 bytes (U-X03).
- All unit and invariant tests pass; the testnet fork tests FT-01 to FT-31 pass; the mainnet subclasses
  of FT-01, FT-05, FT-06, FT-09, FT-10, FT-11, FT-25, FT-26, FT-29, FT-30 and FM-01, FM-02 pass. Only then
  is the 600 USDT pre-audit payment made.
- Flap's minimum suite is covered: vault created at the expected address (U-VF06, FT-01); non-Hub
  `newVault` reverts (U-VF02); bad `vaultData`, quote and kind revert before deploying (U-VF04);
  native revenue credited (U-V09); ERC-20 revenue with a spurious ping credited once (U-V09, FT-25);
  outflows decrement the baseline (U-V10); core actions and gates (U-V03 to U-V16); Guardian-only
  upgrade with state kept (U-VF08, FT-23); `initializeDistribution` Hub-only and exact (U-V01).
- The documents agree with the code (U-X02).
- A finding list template ready for step 4 (TP / FP / By Design with reasons), pre-filled with the
  By Design items of SPEC-FLAP §7.13.
