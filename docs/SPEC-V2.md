# MORE v2: one platform coin on Flap, markets that work like Hylo

Status: specification for branch `v2-platform-coin`, 2026-12-18, revised 2026-12-20 (sections 8 to 10: stake to open a market, closing and settlement, review fixes) and 2026-12-22 (growing opening bond, closer rotation, fee notice expiry, campaign replacement, revenue fixes, sections 11 to 16). The [V2 core](../deployments/97-v2-test.md) was deployed on BSC testnet on 23 December 2026. An audit is pending.
This document replaces the Flap-side design of `SPEC-FLAP.md` (v1). The core rules in `SPEC-CORE.md`
still apply except where section 2 changes them. The v1 Flap wrapper is kept, uncompiled, under
`contracts/reference-v1/` as a template to read; it will be deleted before this branch merges.

Values marked **(setting)** are constructor or launch parameters. Their defaults here are placeholders
that the owner confirms before any deployment.

---

## 1. What changes

| | v1 | v2 |
|---|---|---|
| On Flap | one tax token per market, wrapped around the leveraged claim | **one** platform coin for all of MORE, a plain tax token that nothing backs |
| Who opens a market | any creator, who funds a Flap pool | anyone who stakes the platform coin (`MarketFactory`, section 8), no pool to fund |
| Opening | two-sided escrow, matched at exactly 1.5x or 2x after a deadline | at once, with a leverage-side deposit; the dollar side may be added later |
| Leveraged token | xSTOCK held only by the market's vault; users hold the Flap token | users hold xSTOCK directly; minted and burned on demand |
| Leverage | kept between the buy line and the sell line | floats from 1.0; dollar mints stop at the sell line (2.10 at most), and price moves can carry leverage past either trigger until a rebalance |
| Staker rewards | funding, fees, a share of the market token's tax | funding and fees as before, plus the platform coin streamed from a reserve |
| Markets per stock | any number | at most 16 unsettled pools per stock, by any creator, at an opening bond that grows with each open pool (section 8) |

## 2. Core changes (already applied to `LeveragePool.sol`)

1. **No lower leverage bound on leverage mints.** The check that reverted `LeverageTooLow` in
   `_sizeMintLeverage` is removed. Leverage is at least 1 by construction.
2. **Opening with any dollar side up to the target.** `seed` now reverts `BadOpeningRatio` only when
   `dollarStock > leverageStock × (target − 1)`. `dollarStock = 0` is allowed (the market opens at 1.0).
3. Everything else in the pool is unchanged: the upper bound on dollar mints (`LeverageTooHigh` above
   the sell line), the sell-zone rebalance through the StabilityPool at a discount, the funding curve
   (flat at the buy-line rate, 15% a year by default, whenever leverage is at or below the buy line),
   fees, price ages, the price guard, the market value cap.
4. v2 markets are created with `leverageOpen = true`, bound with `bind(address(0), gateway)`, and with
   `extraRewardToken = the platform coin`.
5. `MarketLens` must stop applying the buy line to leverage-mint quotes and headroom, and gains the
   views of section 3.3.
6. The error `LeverageTooLow` stays declared in `ILeveragePool` (unused) so the ABI does not change.

## 3. Periphery (new, `contracts/src/periphery/`)

### 3.1 `MoreGateway`
Stateless, immutable, no owner, no upgrade. It is the `operator` of every v2 market and the one fixed
approval spender the Mini App uses. Constructor: `(IMarketRegistry registry)`.

Every function is `nonReentrant`, takes the market's pool address, and reverts `UnknownMarket` unless
the registry lists that pool. The gateway never keeps a balance: every function ends with zero stock,
sUSD and xSTOCK in the gateway (send any dust to the caller).

| Function | What it does |
|---|---|
| `depositLeverage(pool, stockIn, minXOut) → xOut` | pulls stock from the caller, `pool.mintLeverage` with the caller as recipient |
| `depositDollar(pool, stockIn, minSOut) → sOut` | pulls stock, `pool.mintDollarAndStake` for the caller (sUSD is staked in the market's StabilityPool) |
| `redeemLeverage(pool, xIn, minStockOut) → stockOut` | pulls xSTOCK from the caller, `pool.redeemLeverage`, pays the caller (a leverage redeem pays no reserve asset, so there is no reserve minimum) |
| `unstake(pool, amount) → withdrawn` | `StabilityPool.withdrawFor(caller, amount)` as operator; sUSD goes to the caller's wallet |
| `unstakeAndRedeem(pool, amount, minStockOut, minReserveOut)` | `withdrawFor` then `pool.redeemDollarFor(caller, …)` |
| `redeemDollar(pool, sIn, minStockOut, minReserveOut)` | `pool.redeemDollarFor(caller, …)` on sUSD in the caller's wallet |
| `stake(pool, amount)` | moves sUSD from the caller's wallet into the caller's stake, if the StabilityPool has a deposit-for-account entry the operator may use; otherwise this function is omitted and documented |
| `claim(pool)` | `StabilityPool.claimFor(caller)`: sUSD rewards, stock gains, platform coin |
| `pairExit(pool, xIn, minStockOut, minReserveOut)` | redeems xSTOCK together with the matching sUSD (taken from the caller's stake first, then wallet) through `pool.redeemPair`; needs no price |

The exact pool and StabilityPool signatures are in the notes (`pool.md`, `staking.md`). The gateway acts
only for `msg.sender`; it never takes an `account` argument. A user who has called
`setOperatorBlocked(true)` uses the pool and StabilityPool directly.

### 3.2 `MarketOpener` (removed)
This contract no longer exists. `MarketFactory` (section 8) replaced it: anyone opens a market by
locking the platform coin. The heading is kept so section numbers stay stable.

### 3.3 `MarketLens` additions
- `marketView(pool)`: one struct with stock, tier, price and its age, collateral, sUSD supply, xSTOCK
  supply, NAV, leverage, backing ratio, effective band (buy, target, sell), funding rate, room left for
  dollar mints (to the sell line) and for leverage mints (to the value cap), total staked, the three
  reward stream rates of the StabilityPool, whether mints are paused, and the zone. The extra (coin)
  reward rate includes a running campaign only while the StabilityPool holds at least
  `DUST_DEPOSITS` (1e12 wei of sUSD); below that the campaign time is refunded to its sponsor.
- `accountView(pool, account)`: xSTOCK balance and value, sUSD in wallet, compounded stake, pending
  sUSD, stock and coin gains, operator-blocked flag.
- `feeNoticeStatus(factory, pool)`: the state of a creator's fee notice (section 8, "Trading fee
  limits"), with the noticed creator fee and staker share, `effectiveAt` and `expiresAt`.
- Existing quote functions keep their signatures.

## 4. The platform coin (new, `contracts/src/coin/`)

### 4.1 Shape of the launch
A fixed-price lot sale in BNB funds the coin's pool. All of the BNB raised becomes the pool's quote.

| Setting | Default (placeholder) | Rule |
|---|---|---|
| `name`, `symbol`, `meta` | "MORE", "MORE", "" | symbol 1 to 16 of A–Z 0–9 |
| `totalSupply` | 1,000,000,000e18 | 1e24 to 1e33 |
| `poolBps` | 1,000 (10%) | 500 to 4,499 |
| `presaleBps` | 1,000 (10%) | must equal `poolBps`, so buyers pay the pool's opening price |
| founder grants | 5% each | each grant equals floor(totalSupply / 20), held in FounderVesting |
| reward reserve | the rest (70%) | total supply less pool, presale and both founder grants |
| `lotCount` | 1,250 | 10 to 100,000 |
| `lotPrice` | 0.01 BNB | > 0; `lotCount × lotPrice` is the raise and the pool quote |
| `maxLotsPerWallet` | 0 (no limit) | 0 or ≥ 1 |
| `saleDuration` | 3 days | 1 hour to 14 days |
| `taxBps` (buy = sell) | 300 | 100 to 500 |
| `rewardDuration` | 4 × 365 days | 90 days to 10 years |
| `salt` | mined off chain | token address must end in `7777` |

`poolToken = totalSupply × poolBps / 10,000`, `presaleTokens = totalSupply × presaleBps / 10,000`,
`tokensPerLot = presaleTokens / lotCount` (the factory requires this to divide exactly).

Flap's creation floor for a BNB quote is `poolQuote × staticBnbUsd ≥ $750 × m × totalSupply / poolToken`.
With 10% of supply in the pool that is 12.5 BNB at `m = 1` and 1.25 BNB at `m = 0.1` (static BNB price
$600). The factory checks the floor with the Portal's own view at creation and the launcher checks it
again at launch; neither hard-codes the price or the multiplier.

Launch parameters passed to `Portal.launchTaxTokenV2`: native BNB quote; `buyTaxRate = sellTaxRate =
taxBps`; `taxDuration = type(uint32).max`; `antiFarmerDuration = 0`; one `VAULT` fee slot at 10,000 bps
with `vaultFactory = CoinVaultFactory`; `commissionReceiver = Treasury.feeRecipient()`;
`Distribution{target: VAULT, amount: totalSupply − poolToken}`; no creator buy; the creator extension
names the real creator. Native value sent is exactly the raise.

### 4.2 `CoinLauncherFactory` (inherits Flap's `LauncherFactoryBase`, version `lf-v1`)
Immutable. Launchers are beacon proxies whose beacon only the Flap Guardian can upgrade, as in v1.

- Immutables: the Portal (hub), the Guardian, `vaultFactory`, `treasury`, `creator` (the one address
  allowed to create the launch, the MORE multisig).
- `_newLauncher(creator, data)` (reached only through `Portal.newLauncher`): reverts `NotCreator`
  unless `creator` is the immutable creator; reverts `LaunchActive` while a previous launcher exists
  that is neither failed nor cancelled; reverts `AlreadyLaunched` once the coin exists; decodes
  `CoinConfig`, re-encodes and compares it byte for byte with `data`; checks every bound of 4.1, the
  exact divisions, the floor, that the predicted token address ends in `7777`, and (its own check, as
  v1 does) that the factory is enabled at the Portal. It deploys the launcher and initializes it with
  exactly `SALT_LOCK_FEE()` so the launcher locks its own salt.
- Views: `launcher()`, `coin()` (zero until launched), `vault()`, `isLauncher(address)`,
  `predictTokenAddress(salt)`, `creationFee()`, `launcherDataSchema()`, `floorFor(config)` (the BNB
  the floor needs now, and whether the config passes).
- Guardian only: `upgradeLauncherImplementation`.

### 4.3 `CoinLauncher` (one per launch, beacon proxy)
States: `Sale`, `Launched`, `Failed`, `Cancelled`.

| Function | Who | Rule |
|---|---|---|
| `buyLots(uint32 n) payable` | anyone | `Sale`, before the deadline, `msg.value == n × lotPrice`, within the wallet limit and the lots left |
| `buyLot() payable` | anyone | the same for one lot; exists because Flap's Launcher UI actions take no arguments |
| `launch()` | anyone | all lots sold; re-checks the floor; calls `launchTaxTokenV2` with the raise; then checks the token address is the predicted one, the vault exists and this launcher holds exactly `presaleTokens`; state `Launched` |
| `claim()` | buyer | `Launched`; sends `lots × tokensPerLot` once |
| `claimFor(address)` | anyone | the same, paid to that buyer (lets a keeper finish distribution) |
| `refund()` | buyer | `Failed` or `Cancelled`; returns the buyer's BNB once |
| `fail()` | anyone | after the deadline with lots unsold, or sold out but not launched within `LAUNCH_GRACE` (3 days) of the deadline: state `Failed` |
| `cancel()` | creator or Guardian | only in `Sale`: state `Cancelled` |

`refund()` and `claim()` are never paused. Only Flap's salt-lock fee is lost when a sale fails. The
launcher implements Flap's launcher description (`description()` JSON through Flap's `LauncherHelper`)
and exposes `saleInfo()` (state, lots sold and total, lot price, deadline, tokens per lot, raise, coin
address, whether `launch()` would pass now) and `accountInfo(address)` (lots, claimed, refundable).

### 4.4 `CoinVaultFactory` (inherits Flap's `DirectLaunchVaultFactoryBase`, version `pl-v1`)
Immutable. `newVault` is reachable only from the Portal. It accepts only a launcher recorded by
`CoinLauncherFactory` that is inside `launch()`, checks the shape (one `VAULT` slot at 10,000 bps,
`Distribution` target `VAULT` with the expected amount), and creates the vault as a beacon proxy at
the address the launcher predicted. Guardian-only `upgradeVaultImplementation`. View `vaultOf(token)`.

### 4.5 `CoinVault` (one, beacon proxy)
It holds the reward reserve, pays it out to sUSD stakers, and handles the coin's tax.

**Reserve intake.** `initializeDistribution(token, amount, configData, salt)`: Portal only, once,
exact amount; it sends `presaleTokens` to the launcher and funds both founder grants before booking staking rewards.
The launcher and vault config field `reserveTokens` is gross before vesting. Use `rewardInfo().reserve`
for the net balance. Pool and presale each top out at 44.99% to leave a positive staking allocation.

**Emission.** The reserve is paid out linearly.
- The clock starts at the first `setMarkets` call that sets a non-empty list (`rewardStart`), and ends
  `rewardDuration` later. `rate = reserve / rewardDuration`.
- `drip()` (anyone): releases `rate × (now − lastDrip)` (elapsed time capped at `MAX_DRIP_PERIOD`,
  section 10 item 5), never more than the reserve left, and splits it over the listed markets by
  weight. For each market it approves and calls `StabilityPool.addExtraReward(share)`, which streams
  the coin to that market's stakers over the StabilityPool's reward period. A market whose call
  fails, or whose StabilityPool holds less than 1e12 wei of staked sUSD (the StabilityPool's
  `DUST_DEPOSITS`; the vault keeps the same value as an internal constant), is skipped, and its
  share stays in the reserve and is spread over the time left.
- `fund(amount)` (anyone): pulls coin into the reserve. If the clock is running, the rate becomes
  `reserve left / time left`; if it has ended, a new period of `REFILL_PERIOD` (90 days) starts.
- `setMarkets(pools[], weightsBps[])`: timelock or Guardian. Weights sum to 10,000 (or the list is
  empty). Each pool must be a registry market whose StabilityPool's extra token is the coin. At most
  16 markets. It calls `drip()` first.

**Tax.** The coin's tax arrives as BNB. `receive()` only accepts it and never reverts; `sync()` and
`cycle()` book the balance change.
- `cycle()` (anyone): splits newly booked BNB: `moreBps` **(setting, default 5,000)** to
  `Treasury.feeRecipient()` and the rest to `buybackBudget`. If the transfer to the fee recipient
  fails, that amount is parked and retried on the next `cycle()`.
- `buyback(bnbIn, minCoinOut)`: the pauser (MORE multisig) or the Guardian. `bnbIn ≤ buybackBudget`
  and `≤ maxBuybackWei` **(setting, default 1 BNB)**; at most once per `BUYBACK_COOLDOWN` (10
  minutes). It buys the coin on the immutable PancakeSwap V2 router with
  `swapExactETHForTokensSupportingFeeOnTransferTokens`, requires at least `minCoinOut` to arrive, and
  adds what arrived to the reserve as `fund` does.
- `setMoreBps(bps)`: timelock, at most 5,000. `setMaxBuybackWei`: timelock.

**Disclosure and Flap rules.** `description()` and `vaultUISchema()` as Flap requires for a vault
(built by the linked libraries `CoinVaultInfo` and `CoinVaultSchema`). Since implementation
version 1.1.0 (`version()` returns `"1.1.0"`) `description()` also states the founder grants: 10% of
the supply, 5% each to founder A and founder B (both addresses printed), held in FounderVesting
(its address printed once it exists), nothing before day 365, a quarter at day 365, then monthly,
all of it by day 1,460; and that the founders may receive time-limited pay from MORE's share of
market fees, in the market's stock, at most 5% each of the eligible platform fee, within a budget
the timelock approves for at most 90 days at a time. `vaultUISchema().description` gains one
sentence on the grants. The text also says that anyone can fund market buybacks through
`fundBuyback`. `CoinVaultInfo.description` takes a larger struct, so a beacon upgrade to 1.1.0
must deploy and link a new `CoinVaultInfo` library. Every permissioned function
accepts the Guardian; `rescue` of tokens other than the coin and of BNB above the booked balance, by
the Guardian only. Views: `rewardInfo()` (reserve, rate, start, end, last drip, markets and weights,
amount releasable now), `taxInfo()` (BNB received, sent to MORE, parked, buyback budget, BNB spent on
buybacks, coin bought).

## 5. Order of operations on a chain
1. Deploy the core (timelock, `RiskConfig`, `Treasury`, token and pool implementations,
   `MarketRegistry`, `MarketLens`), `MoreGateway`, `SettlementVault`, `CreatorDirectory` (section 12)
   and the two coin factories (`script/DeployTestnetV2.s.sol`, section 16).
2. Flap enables both coin factories. The creator creates the launch through `Portal.newLauncher`.
3. The sale fills; anyone calls `launch()`; the coin and its vault exist.
4. Run `script/DeployMarketFactory.s.sol` with the launched coin as its stake and reward token. Run
   `script/DeployRevenue.s.sol`, which deploys `RevenueDistributor` and `MarketBranding`
   (section 11). Timelock batch: `registry.setCreator(factory, true)`, `registry.setCloser(factory)`
   and `Treasury.setRevenueDistributor(distributor)`.
5. Anyone, MORE included, opens markets through the factory (section 8). The dollar side can be
   added later with `gateway.depositDollar`.
6. Timelock or Guardian: `CoinVault.setMarkets`. A keeper calls `drip()` and `cycle()` (section 13).

## 6. Invariants and tests required
- Core: the remaining v1 unit and invariant tests pass with the two rule changes; new tests for
  leverage mints at leverage near 1, a leverage-only opening, `leverageOpen` flows end to end (mint,
  redeem, dead shares), the sell-zone rebalance and `LeverageTooHigh` unchanged, funding at low
  leverage; invariants run with `leverageOpen = true`. `LeveragePool` stays under 24,500 bytes
  (`test/unit/Build.t.sol`; section 9.2; 24,420 today).
- Gateway: every function, the zero-balance rule, `UnknownMarket`, a blocked operator, slippage
  minimums.
- Factory (replaces the removed opener tests): see section 9.4.
- Launcher and factory: every bound, the byte-for-byte data check, the creator rule, buying to the
  limit, sold out then `launch()` through the stub Portal, `claim` once, `fail` and `refund`, `cancel`,
  a taken salt, a floor that no longer passes at launch.
- Vault: intake amounts, the emission arithmetic over time, the split over two real StabilityPools,
  skipped markets, `fund` before and after the end, `cycle` split and a failing recipient, `buyback`
  limits with a mock router, access control on every permissioned function.
- One end-to-end test: launch the coin through the stub Portal, open a market with the coin as the
  extra reward token, stake, `setMarkets`, `drip`, and claim the coin through the gateway.
- One fork test on BSC testnet against Flap's live Portal: enable the factories as Flap's admin, run
  the sale and `launch()`, trade the coin on the V2 router to produce tax, `cycle()`, `buyback`,
  `drip` into a real market. It must skip cleanly without an RPC.
- A build test: Flap's base files under `src/flap/` are byte-identical (hash check), and every
  deployable contract is under the size limit.

## 7. Files and owners for the build
| Area | Files |
|---|---|
| core | `src/core/MarketLens.sol`, `src/interfaces/` for the lens, `test/unit/core/**`, `test/invariant/**`, `test/utils/CoreFixture.sol` |
| periphery | `src/periphery/**`, `test/unit/periphery/**` |
| coin launch | `src/coin/CoinTypes.sol`, `CoinLauncherFactory.sol`, `CoinLauncher.sol`, launcher libraries and interfaces, `test/utils/StubPortal.sol`, `test/unit/coin/Launcher*.t.sol` |
| coin vault | `src/coin/CoinVaultFactory.sol`, `CoinVault.sol`, vault libraries and interfaces, `test/unit/coin/Vault*.t.sol` |
| integration | `test/unit/coin/EndToEnd.t.sol`, `test/fork/**`, `test/unit/Build.t.sol`, `script/**` |

Shared interface files that two areas need (`src/coin/interfaces/ICoinLauncher.sol`,
`ICoinLauncherFactory.sol`, `ICoinVault.sol`, `ICoinVaultFactory.sol`) are written first, from this
document, and then changed only by their owner area.

---

## 8. Staking the platform coin to open a market (`contracts/src/periphery/MarketFactory.sol`)

`MarketFactory` replaces `MarketOpener`. Anyone can open a market for a whitelisted stock by locking
the platform coin. There is no Flap launch, no pool to fund and nothing to "graduate": the market is
live in the same transaction. MORE opens its own markets the same way.

- Inherits `MoreAuth`. Registered at the registry as a creator and as the `closer` (section 9.2).
- Immutables: `registry`, `gateway`, `coin` (the stake token, and the extra reward token of every
  market it creates), `settlementVault`, `riskConfig`, `lens`.
- Settings, changed only by the timelock, each within fixed bounds:

  | Setting | Default (placeholder) | Bounds |
  |---|---|---|
  | `launchStake` | 1,000,000e18 coin | 100,000e18 (`MIN_LAUNCH_STAKE`) to 1e27; applies to markets opened or taken over afterwards |
  | `slotStepBps` | 2,500 (+25% of `launchStake` per open pool) | 0 to 10,000 |
  | `closeNotice` | 7 days | 1 to 30 days |
  | `brokenNotice` | 1 day | 1 hour to 7 days |
  | `inactiveValueUsd` | 1,000e18 | 0 to 1,000,000e18 |
  | `inactivePeriod` | 14 days | 1 to 90 days |
  | `staleFeedPeriod` | 14 days | 3 to 90 days |
  | `underbackedPeriod` | 1 day | 1 hour to 30 days |

- Markets may share the same stock, leverage and fees. Each has its own pool address, registry
  index, creator bond, collateral and settlement. Use the registry to enumerate pools. The legacy
  `marketOf` lookup returns one recent matching pool and must never identify a transaction.
- `createMarket(stock, tier, leverageStock, dollarStock, minXOut) → pool`: anyone. Reverts
  `IMarketRegistry.NotCloser` unless the factory is still the registry's `closer` (section 9.2).
  Pulls `stakeFor(stock)` coin from the caller (exact amount, balance-checked). The label is the
  stock's symbol followed by `2X` or `15X` (`R` and the factory nonce for a range pool), the opening
  value is 1e18, the capacity is the stock's value cap in `RiskConfig`, the salt
  is derived from a nonce. It calls `registry.createMarket` (`leverageOpen: true`,
  `extraRewardToken: coin`), `pool.bind(address(0), gateway)`, pulls `leverageStock + dollarStock` of
  the stock from the caller and calls `pool.seed(leverageStock, dollarStock, caller, caller)`, checks
  `minXOut`, records `{creator, stake, state: Live}` and emits `MarketCreated`. Nothing but the stake
  stays in the factory. `createRange`, `createConfiguredMarket` and `createWithFees` take the same
  bond and the same closer check.
- The stake is locked while the market is live or closing. It earns nothing and is never slashed.
  The amount taken is stored per market (`marketInfo(pool).stake`) and exactly that amount goes back
  to the creator when the market is settled, or when someone takes the market over (if that
  transfer fails, the amount is parked for the creator's `withdrawOwed`).
- Views: `marketInfo(pool)` (creator, stake, state, close reason, when closing began, earliest
  settlement time, the two flag times), `marketOf(stock, tier)`, `closeStatus(pool)` (which closing
  paths are open right now and why), `stakeFor(stock)`, `takeOverStake(pool)`, `slotStepBps()`,
  `FEE_NOTICE_WINDOW()`.

### Opening bond

The bond grows with the number of open markets of the same stock, so holding many slots of one
stock costs more than holding one:

    bond = launchStake × (10,000 + slotStepBps × n) / 10,000

`n` is the number of unsettled registry pools of that stock when the market opens
(`registry.activeCount(stock)`), counted over every creator and wallet, so splitting slots across
wallets does not lower the price. `stakeFor(stock)` returns the bond for the next opening. With the
defaults the first market costs 1 × `launchStake`, the sixteenth 4.75 ×, and all 16 slots of one
stock 46 × `launchStake` in total. When the stock already has 16 unsettled pools `stakeFor` still
returns a number, but opening reverts `TooManyPools`. The timelock changes the step with
`setSlotStepBps` (0 to 10,000, emits `SettingChanged("slotStepBps", old, new)`).

A takeover locks `takeOverStake(pool)`: the same formula with `n` = the other unsettled pools of the
stock (the market's own slot is not counted twice), that is, what opening this slot would cost now.
Without this, a creator could open at the growing bond, close at its own request and take the market
over from a second wallet for the plain `launchStake`, holding every slot for 16 × instead of
46 × `launchStake`. The previous creator gets back exactly the bond it locked.

The bond can change between reading `stakeFor` (or `takeOverStake`) and the transaction landing, if
another pool of the stock opens or settles first. There is no maximum-bond argument. Interfaces
should approve exactly the amount read: a race then fails on the allowance instead of locking up to
one step (25% of `launchStake` at the default) more than shown.

### Competing markets and leverage ranges

The Mini App uses
`createRange(stock, leverageStock, dollarStock, minXOut, lower, upper, commission, staker, strength, target)`.
Zero commission and zero staker together select standard fees. It sends lower and upper triggers
in hundredths of leverage. The default mode uses one target for buying and selling.
With strength set to zero, choose the midpoint (target zero), or a target in hundredths from
1.10× to 2.00× and at least 0.05× inside both boundaries. This sets the opening limit and
funding reference. The presets aim near the lower end, midpoint or upper end.
For a 1.60–1.90× range those are 1.65×, 1.75× and 1.85× respectively.

Advanced mode sets target zero and strength to 20–80%. The midpoint remains the opening and
funding reference. Strength controls how far a trade moves across the range.
Below the lower trigger, buy toward lower + strength × width. Above the upper trigger, sell toward
upper − strength × width. Targets are clamped to 1.10–2.00×. For 1.60–1.90× and 80% the two
destinations are 1.84× and 1.66×. At or between the boundaries no rebalance executes.
Strength sets the destination. Liquidity or a per-trade limit can stop a trade short.
A range must span 0.10× to 0.30×, with a lower bound of at least 1.05×, an upper bound
of at most 2.10× and a midpoint no higher than 2.00×. Half steps are exact.
A new range must fit the current stock ceiling. A later risk reduction can shift all three
values down. The triggers guide rebalancing and do not guarantee actual leverage.
Existing fixed-tier entry points remain available. Price moves can raise exposure above the cap.
The cap restricts deposits, never exits.

### Slots and the shared cap

- Every pool the registry creates, whoever creates it, takes one of the stock's 16 slots
  (`MAX_ACTIVE`; the 17th `createMarket` reverts `TooManyPools`) and counts toward the stock's shared
  USD value cap (`RiskConfig.maxMarketValueUsd`) until it is settled. `registry.activePools(stock)`
  lists these unsettled pools (order not stable) and `registry.activeCount(stock)` counts them.
- `stockRoom(stock, exclude)` values the other pools at the stock's current feed price. A pool
  checks the cap only inside a mint or a seed, after its own guarded read of the same feed in the
  same block has accepted that price, so the two prices are the same.
- Gas with 16 pools of one stock, measured with cold storage
  (`test_gas_of_the_shared_cap_with_sixteen_pools`): `mintCap()` 273,060, a full
  `gateway.depositLeverage` 578,262.
- Filling the shared cap with real deposits is allowed: that is the cap doing its job. There is no
  per-pool share limit. One actor can fill a stock's cap and keep it until it exits. The cost is the
  bond, the trading fees and keeping its market above `inactiveValueUsd`.
- Only the factory charges a bond and requires the $1,000 opening value. Any other account the
  timelock adds as a registry creator (`setCreator`, or a creator authority) could fill all 16 slots
  of a stock at gas cost, and only the timelock could clear them, one `settleMarket` each. Keep the
  factory as the only creator, or give any other creator a bond of its own.

### MORE membership

Stake MORE separately from the creator bond and sUSD. A deposit or top-up starts a 24-hour
qualification period for the whole balance. Withdrawals are available at any time and immediately
lower eligibility. At 10k, 50k, 100k, 500k, 1M and 5M MORE, the nominal rebates on the platform
fee are 5%, 10%, 15%, 20%, 30% and 40%. The platform must retain at least 5 bp before its
internal split and the effective total must remain at least 20 bp. Independent creator fees
and the staker share are preserved. Gross quotes remain unchanged. With distribution active,
eligible standalone mint and redemption recipients claim rebates in the underlying stock
alongside commissions. Pair exits, sUSD, failed distributions and trading tax are excluded.
Stake only through the active distributor. Withdraw principal and claim accrued balances
from the original contract if governance replaces it (`unstakeMore` works whether or not the
distributor is active).

**Stake rental (accepted, bounded).** A rebate follows the recipient (`to`) of a standalone xSTOCK
mint or redemption, not the caller. A member can therefore lend its tier: a router or aggregator
can name an aged large staker as the recipient of other users' trades and share the rebate with
them. Tiers are per wallet and cannot be combined across wallets. MORE accepts this. The cost is
bounded because both fee floors hold after every rebate: the platform keeps at least 5 bp of the
eligible trade (rebate ≤ platform fee − 5 bp) and the trade's total fee stays at least 20 bp
(rebate ≤ total − 20 bp). The largest rebate is 40% of the platform fee (5,000,000 MORE staked for
24 hours), and a top-up restarts the 24-hour wait. Pair exits, sUSD mint and redeem, and funding
never earn a rebate. Rebates apply only while the distributor is `Treasury.revenueDistributor`.

### Operations

Use a primary keeper and a delayed backup with separate low-balance wallets. Public execution
remains possible. Only simulate and submit eligible rebalances, reward drips and tax cycles.
Buybacks, conversions and governance remain privileged. See [keeper runbook](../keeper/README.md).
The keeper uses the existing on-chain price checks. Feed selection is unchanged.

### Custom markets

Both factory paths require at least $1,000 in total opening stock value at execution. The same
stock backs both sides. The leverage deposit mints xSTOCK. The optional dollar deposit mints
sUSD to the creator, who can stake it separately for rewards. The MORE bond is separate.
Opening leverage equals total stock divided by leverage-side stock and may not exceed the
market's target (`seed` reverts `BadOpeningRatio` when `dollarStock > leverageStock × (target − 1)`).
With equal deposits it is 2×, allowed in the 2× tier and in a range pool whose target is 2.00×.
With zero dollar deposit it is 1×, allowed in every tier.
The Mini App uses `openingInfo` for an indicative preview. Execution still enforces current
oracle, exposure, capacity and minimum output checks.

`createConfiguredMarket` adds three inputs to the standard factory call. Buy and sell gaps are
hundredths of leverage below and above target, fixed at creation. Buy accepts 5–15 and sell
accepts 5–10. At 2× with gaps of 10 and 5, the thresholds are 1.90× and 2.05×. The risk
ceiling can move the entire band down. A caller must submit a rebalance transaction.
Execution depends on liquidity, reserves, trading permissions and risk checks.
Strength and target apply only to range pools: `registry.createConfigured` reverts `BadParam`
when either is non-zero for the fixed 1.5× or 2× tier.

### Trading fee limits

One basis point (bp) equals 0.01%. The **taker fee** is the combined charge on each standalone
xSTOCK mint or redemption. There is no additional taker charge or fee to stake existing sUSD.
The staker incentive is paid in underlying stock. With no deposits at all its share goes to
treasury. With only dust staked (under `DUST_DEPOSITS`) the pool still sends it, and the
StabilityPool queues it for the next stakers.

| Component | Minimum | Default custom | Maximum | Who chooses |
| --- | ---: | ---: | ---: | --- |
| Staker incentive | 10 bp | 15 bp | 30 bp | Live creator |
| Creator commission | 0 bp | 3 bp | 15 bp | Live creator |
| Platform | 5 bp | 10 bp | 15 bp | Protocol timelock |
| Combined trading fee | 20 bp | 28 bp | 40 bp | Sum of the three |

All limits apply together. At 20 bp for stakers, 5 bp commission and 10 bp platform, a
$10,000 trade pays $35 equivalent, divided into $20, $5 and $10 respectively before rounding.
A proposed 30 + 5 + 10 is rejected. To target a particular total, subtract platform and
commission from that total to get the required staker rate. In the Mini App the total fee
buttons adjust the staker rate in steps of 1 bp while keeping the other two shares fixed.
Standard markets keep their
Treasury schedule (30 + 10 by default) with the same staker, platform and combined bounds
on both directions. Their creator share remains inside the platform fee.

For custom markets use `createWithFees` with commission and staker bp after the two gaps.
The original `createConfiguredMarket` defaults to 15 bp for stakers. The platform starts at
10 bp. Governance can raise or lower it per custom pool through `MarketRegistry.setPlatformFee`
via the existing timelock. Standard markets use `Treasury.setFees`. Neither path can bypass
the hard bounds.

`setPlatformFee(pool, platform)` cannot be blocked by a creator's settings. It reverts
`BadParam` for a platform fee outside 5 to 15 bp, for a standard (not configured) market and for a
closing market. Otherwise it adjusts the other two rates:
- if the new total would pass 40 bp, the creator fee is cut by the excess;
- if the new total would fall under 20 bp, the staker share is raised by the shortfall (it then stays
  at or under 15 bp, inside its 30 bp limit);
- the staker share is never cut. The call reverts `NoValidFees` only when the staker share plus
  the new platform fee alone pass 40 bp.
`MarketFeesSet(pool, staker, creator, platform)` carries the resulting rates. Residual: the platform
fee of a market can never exceed 40 bp minus its staker share. A creator that sets a staker share
of 30 bp (under the usual notice rules below) keeps the platform fee of its market at or under
10 bp. It pays for this by giving its own fee to stakers. This is accepted.

The custom platform split is 40% for buyback and burn, 15% for reserve and 45% for operations,
taken from the platform fee left after the creator commission and any membership rebate, before
approved founder budgets (up to 5% each of that amount).
The distributor computes the creator part proportionally, rounding down. The platform gets
the remainder. Distribution requires activation as described below.

The live creator can submit both rates with `changeFees` or commission alone with `changeFee`.
A commission increase, a staker rate cut or a higher total requires seven days of public notice.
Other changes are immediate. Submitting current rates cancels any notice. A replacement starts
a fresh wait. Anyone can call `applyFee` from the notice's effective time (filing + 7 days) until
`FEE_NOTICE_WINDOW` (7 days) after it. Later, `applyFee` reverts `FeeNoticeExpired` and the creator
must file again, which restarts the 7-day wait. If a platform fee change has made the noticed rates
invalid, `applyFee` reverts `FeeNoticeInvalid` and the creator can file a new notice at once. An
expired notice stays stored until the creator files a new one; nothing deletes it on-chain.
Closing clears the notice, so none can exist after a takeover. A takeover preserves active rates
and previously earned commissions.

`MarketLens.feeNoticeStatus(factory, pool)` returns `(status, fee, staker, effectiveAt, expiresAt)`.
`status` is checked in this order: `None` (no notice), `Expired` (after `expiresAt`), `Invalid`
(the market is not live, or the noticed rates are not valid at the current platform fee; shown
before `effectiveAt` too), `Pending` (valid, before `effectiveAt`), `Ready` (`applyFee` would pass).

### Creator-funded MORE campaigns

After opening a market, its live creator can fund one additional campaign at a time from
their own wallet. Approve the market's StabilityPool for the exact budget, then call
`startCampaign(amount, duration)` with at least 1 MORE and 1–90 days in seconds. The market must
be Live and its registry creator must be a MarketFactory; otherwise the call reverts
`InvalidCampaign` (also for a creator contract that returns malformed data).
The Mini App uses its existing MarketFactory approval instead. Its `fundCampaign(pool, amount, duration)`
forwards the exact amount atomically and records the creator as sponsor. The pool must receive the full amount. The budget is separate from the creation bond and
CoinVault reserve. A 300,000 MORE campaign over 30 days schedules 10,000 MORE per day.
There is no guaranteed APR. Staking involves exposure to stock offsets and withdrawal delays.

The schedule is fixed and fully funded. The cumulative amount is budget times elapsed time
divided by duration, rounded down and capped at the full budget. Every stake change checkpoints
the old balances. Eligible rewards accrue pro rata and are claimed alongside existing MORE rewards.

**No stakers.** The StabilityPool counts as having no stakers while its staked total is below
`DUST_DEPOSITS` = 1e12 wei (1e-6 sUSD), not only at exactly zero. Reason: after an offset, rounding
can leave a few wei in `totalDeposits` that no account owns; before this rule those wei absorbed
every later reward and the campaign refund. The threshold applies to the campaign and to every
reward stream: sUSD rewards, funding (`notifyReward`), bStock fees and coin rewards. Below it,
campaign time is refundable to the sponsor and stream amounts are queued; they restart as a new
3-day stream at the first release after the pool is staked again, so a deposit and withdrawal in
the same block earn nothing. While the pool's total stake is below 1e12 wei nobody earns, so a
staker alone in a pool with less than that earns nothing. `unusedCampaign(sponsor)` and
the release use the same test, so the view always matches the claim. `LeveragePool` still charges
funding while only dust is staked (it checks for exactly zero); that funding is queued for the
next stakers. CoinVault skips such a pool (section 4.5).

**Refunds.** A sponsor can recover, through `claimUnusedCampaign`, the campaign time that passed
with no stakers and the unvested remainder of a campaign that was replaced (below). Conservation:
budget = paid to stakers + refunded to sponsors + a residual. The residual is floor rounding plus
the share of the phantom wei: while real stakers exist, phantom wei keep their pro-rata share of
each distribution in the pool, at most phantom / `DUST_DEPOSITS` of it (a few parts in 1e12 when
the real stake sits just above the threshold, far less at normal stake sizes).

**Replacement.** Only one campaign runs at a time, but a running campaign can be replaced by one
that is at least as good for stakers from now on: the new campaign must end no earlier than the
old one, and pay at least its remaining rate, that is
`amount × (oldEnd − now) ≥ (budget − released) × duration`. Stakers then receive at least the old
schedule at every later moment. The old campaign is released up to now first; its unvested
remainder becomes refundable to the old sponsor and `CampaignReplaced(previousSponsor, remainder)`
is emitted. Anything else reverts `InvalidCampaign`. The 1 MORE minimum and the 1 to 90 day limits
still apply, and the caller must be the live creator (directly or through
`MarketFactory.fundCampaign`). A creator tops up by replacing its own campaign with a better one.
After a takeover the new creator can replace the old creator's campaign; the old creator keeps its
refund. A successor cannot run a campaign that ends before the current one, so a short campaign
stays blocked while a long one runs.

Closing or takeover does not redirect the campaign. The existing schedule runs to its end,
including after settlement; stakers can still claim and withdraw, and the sponsor recovers time
after everyone has left. A new campaign or a replacement needs the market to be Live.
No keeper or protocol emission allocation is required for the campaign.

## 9. Closing a market

### 9.1 States and who can start a close
`Live → Closing → Settled`. Starting a close stops new deposits at once; redemptions, unstaking and
claims continue as normal until settlement.

| Path | Who | Condition | Notice before settlement |
|---|---|---|---|
| Creator close | the market's creator | none | `closeNotice` |
| Inactive | anyone | the market's total value has been under `inactiveValueUsd` for `inactivePeriod` | `closeNotice` |
| Broken | anyone | the stock is no longer listed in `RiskConfig`; or its price is older than `staleFeedPeriod`; or the market has been under-backed (value below the sUSD supply) for `underbackedPeriod` | `brokenNotice` |
| Emergency | timelock or Guardian | none | none |

- `requestClose(pool)`: the creator.
- `flag(pool)` (anyone): records now as `inactiveSince` if the value is under the threshold and it is
  not already set, and as `underbackedSince` if the market is under-backed and it is not already set.
  `unflag(pool)` (anyone): clears each time whose condition no longer holds. Values use the pool's
  current state and the latest price, whatever its age.
- `closeInactive(pool)`, `closeBroken(pool)` (anyone): require the condition to hold now and, for the
  flagged conditions, to have been flagged for the full period.
- `emergencyClose(pool)`: timelock or Guardian.
- `takeOver(pool)` (anyone): only while `Closing` by the creator or for inactivity. The caller locks
  `takeOverStake(pool)` (section 8, "Opening bond"), the previous creator's stake is returned
  exactly, the caller becomes the creator, the state returns to `Live`, the flags are cleared and
  deposits reopen. `TakenOver` carries the amount actually locked.

### 9.2 Registry and pool changes
- `MarketRegistry`: a `closer` address set by the timelock (`setCloser`). `setClosing(pool, bool)`
  sets a per-market flag that the pool's mint-pause check includes, separate from the pauser's own
  pause. `settleMarket(pool, to, priceOverride)` calls `pool.settle` and frees the pool's slot.
- Closer rotation. The registry records the closer that created each pool (`closerOf(pool)`; set
  only when the creating account is the current closer). That address keeps its `setClosing` and
  `settleMarket` rights over its own pools after `setCloser` names a new closer; the new closer
  cannot touch them. A factory that is no longer the closer cannot open markets: every opening
  path reverts `IMarketRegistry.NotCloser`, so a retired factory cannot open pools it could never
  close. Before retiring a factory, the timelock should also remove it as a creator
  (`setCreator(factory, false)`).
- Pools made by a creator that is not the closer have no recorded closer (`closerOf` returns 0).
  The current closer can close and settle them, and the timelock can call `settleMarket` on them
  directly, with any `to` and any `priceOverride`. That adds no power the timelock did not have
  (it could already make itself the closer), and pools with a recorded closer are excluded. Only
  the 24-hour delay and the Guardian's veto protect it. Settle into the `SettlementVault` with
  `priceOverride` 0 unless the feed is broken. So no pool can hold a slot with no way to remove it.
- `LeveragePool.settle(address to, uint256 priceOverride)`: registry only, once. It accrues funding a
  last time; takes the price (`priceOverride` if non-zero, otherwise the guarded price no older than
  the mint age limit); records collateral `C`, reserve `U`, sUSD supply `S`, xSTOCK supply `X`; sets
  `settled`; zeroes `C` and `U`; transfers all stock and reserve asset to `to`; calls
  `ISettlementVault(to).onSettle(stock, reserveAsset, C, U, S, X, price)`; emits `Settled`.
- After settlement every mint, redeem, pair redeem, retire, donate and rebalance on the pool reverts
  `MarketSettled`. `accrue()` and `pokePrice()` do nothing and do not revert, so the StabilityPool
  keeps working: stakers can still withdraw their sUSD and claim what they have earned.
- `LeveragePool` must stay under the 24,576-byte limit. `test/unit/Build.t.sol` holds it to
  24,500 bytes (24,420 today).

### 9.3 Settlement (`MarketFactory.settle` and `contracts/src/periphery/SettlementVault.sol`)
- `settle(pool)` (anyone): `Closing` and the notice has passed. Calls
  `registry.settleMarket(pool, settlementVault, 0)`, which needs a fresh guarded price. Then it
  returns the creator's stake, frees shared capacity and sets the state to `Settled`.
- `settleWithPrice(pool, price)`: timelock or Guardian only, for a market whose price feed is dead.
  Same as `settle` with the given price.
- `SettlementVault` is immutable, has no owner and holds the collateral of every settled market.
  `onSettle` accepts a call only from a pool the registry lists, once per pool, and checks that the
  stock and reserve asset really arrived. It fixes the split forever:
  - if value `C × price + U` is at least `S`: the dollar side is owed `S` dollars, paid from the
    reserve asset first and the rest in stock at `price`; the leverage side gets everything else;
  - otherwise the dollar side gets all of it pro rata and the leverage side gets nothing.
- `claim(pool, sAmount, xAmount)` (anyone): pulls those amounts of the market's sUSD and xSTOCK from
  the caller (they stay locked in the vault) and pays the caller's share: `sAmount / S` of the dollar
  side's stock and reserve, `xAmount / X` of the leverage side's. Rounds down. No deadline. Claims
  never depend on a price or on the other side.
- Views: `settlementOf(pool)` (the fixed amounts and what is left), `quoteClaim(pool, sAmount, xAmount)`.
- `CoinVault.drip()` skips a settled pool (its share stays in the reserve), and `setMarkets` rejects
  one.

### 9.4 Tests required
- Pool: `settle` only by the registry and once; the split inputs recorded exactly; every blocked
  function reverts `MarketSettled`; `accrue` and `pokePrice` do not revert; StabilityPool withdraw and
  claim still work after settlement; the price override path; the size limit.
- Registry: `setCloser`, `setClosing`, `settleMarket` authority; the closing flag pauses mints and
  only mints; it is independent of the pauser's pause.
- Factory: stake pulled and returned exactly; concurrent markets; label, capacity and salt derivation;
  every closing path with its condition true and false and the full period not yet passed; `flag`
  and `unflag`; `takeOver` (only in the two allowed cases, stake swap, deposits reopen); `settle`
  before and after the notice; `settleWithPrice` authority; the slot reopening after settlement;
  settings bounds and authority.
- SettlementVault: conservation (everything claimed plus what is left equals what arrived) as a fuzz
  test over random holder sets; the backed and the under-backed split; reserve asset first; two
  settled markets sharing one stock keep separate books; `onSettle` only from a registry pool and
  once; a claim of zero.
- End to end: create a market by staking, use it, creator close, users exit during the notice,
  settle, the remaining holders claim, the creator gets the stake back, a new creator opens the same
  slot.

Test files added on this branch for the 2026-12-22 revision (all pass; 1,005 contract tests in 78 suites):
- Markets: `test/unit/periphery/MarketSlots.t.sol` (growing bond, 16 slots, exact refund),
  `CloserRotation.t.sol`, `FeeNotices.t.sol`, `RegistryChecks.t.sol`, `MarketsReview.t.sol`.
- Campaigns and dust: `test/unit/core/StabilityPoolCampaign.t.sol`, `StabilityPoolCampaignReview.t.sol`,
  `StabilityPoolDust.t.sol`; `test/unit/coin/VaultDust.t.sol`.
- Revenue: `test/unit/periphery/RevenueFixes.t.sol`, `ReserveDraw.t.sol` (with the helper `RevenueBase.sol`),
  `test/unit/coin/VaultFounderDisclosure.t.sol`, and the invariant suite `test/invariant/RevenueInvariant.t.sol`
  with `RevenueHandler.sol`.
- Price feeds: `test/unit/oracles/OracleRules.t.sol`, `OracleReadModesPool.t.sol`, `OracleSourceChoice.t.sol`,
  `PythDirectFeed.t.sol`, `ResilientCheckerAge.t.sol`, `OracleGasEstimatePool.t.sol`, `OracleGasLeverPool.t.sol`
  (mocks in `OracleMocks.sol`).
- Branding and directory: `test/unit/periphery/MarketBranding.t.sol`, `MarketBrandingReview.t.sol`,
  `CreatorDirectory.t.sol`, `CreatorDirectoryReview.t.sol`.
- Deploy scripts: `test/unit/script/DeployRoles.t.sol`, `DeployPeriphery.t.sol`.
- Mini App backtest: `test/unit/backtest/BacktestTrace.t.sol` replays the simulator's traces
  (`test/fixtures/backtest-trace.json`) and the opener's redeems against a real Range `LeveragePool`, exact to the wei.

Off-chain and Mini App tests:
- `keeper/` (`npm test`, 29 tests; new `config.test.mjs`, `loop.test.mjs`, `review.test.mjs`).
- `indexer/` (`npm test`, 45 tests, including an end-to-end run against the compiled `CreatorDirectory` on anvil).
- `flap-ui/scripts/backtest/sim.test.mjs` (22 tests of the backtest simulator in Node).
- The Mini App state tests (`flap-ui/scripts/state-e2e.mjs`, fixtures in
  `flap-ui/scripts/state-e2e/miniapp-fixtures.mjs`; 1,030 checks). Besides the earlier screens they cover:
  - the bond shown and approved as exactly `stakeFor(stock)` or `takeOverStake(pool)`, re-read before approval, and
    a full stock at 16 open pools;
  - fee notices by `MarketLens.feeNoticeStatus` (pending, ready, expired, invalid, unreadable);
  - campaign replacement and its pre-check;
  - the strategy backtest (`docs/BACKTEST.md`);
  - branding display and editor (section 11, `BRANDING.md`);
  - creator pages, rankings and the profile editor (section 12, `PROFILES.md`);
  - an EN and ZH message, or a stated reason it cannot happen, for every decoded contract error
    (`check-miniapp-abi.mjs`).

## 10. Fixes from the first review (2026-12-18)
1. `MoreGateway.pairExit`: accrue the pool (or withdraw from the stake) before sizing the sUSD needed,
   so a user whose sUSD is all staked can always pair-exit. Add a regression test with time passing.
2. `MoreGateway.requestUnstake(pool, amount)`: calls `StabilityPool.requestWithdrawFor(caller, amount)`
   so unstaking works when a withdrawal delay is set. Test with a one-hour delay.
3. `CoinLauncher.launch()` reverts `LaunchWindowOver` once `block.timestamp ≥ deadline + LAUNCH_GRACE`,
   so `launch()` and `fail()` are never both valid.
4. `CoinLauncher.cancel()`: the creator cannot cancel once every lot is sold; the Guardian still can.
5. `CoinVault.drip()` releases at most `MAX_DRIP_PERIOD` (1 day) of emission per call; the rest stays
   in the reserve and is spread over the time left. A late staker cannot capture a backlog.
6. `CoinVault` description text states that the Guardian can call `setMarkets`, `setMoreBps` and
   `setMaxBuybackWei` without delay and is the only caller of `rescue`.
7. `MarketLens`: `marketView` gains `settled` and `rebalanceable` (true only when a rebalance call
   would have a route); `accountView` includes the funding the next pool call would pay the account;
   new views `quoteLeverageAfterMintLeverage(pool, stockIn)` and
   `quoteLeverageAfterMintDollar(pool, stockIn)`; a view that says why a deposit would fail (paused,
   closing, settled, price too old, no room) without reverting.
8. Fork test: add a launch with Flap's multiplier at 1 and the default raise, and one with the raise
   one lot short of the floor.


## Founder grants and compensation

Set public addresses `MORE_FOUNDER_A` and `MORE_FOUNDER_B` before deploying the V2 vault
implementation. Neither defaults to the deployer. Using the same multisig in both fields sends both
grants and both compensation shares to that wallet. Its signers must manage any subsequent division.
Configure the protocol pauser and operating recipient separately with `MORE_MULTISIG` and
`MORE_FEE_RECIPIENT` (a broadcast requires both, section 16). Verify all addresses before accepting
presale funds. The vault's `description()` names both founder addresses and the vesting contract
(section 4.5).

At distribution, the vault creates a standalone FounderVesting contract with fixed recipients.
For the 1 billion default, each receives a grant of 50 million. The cliff ends after 365 days,
when 12.5 million per grant become available. The other 36 monthly tranches use equal fractions
of a 365-day year. All remaining units vest at day 1,460. Call `CoinVault.vesting()` to locate
the contract, then `release(0)` or `release(1)`. Anyone can trigger payment only to the original
recipient. The two slots track withdrawals independently even for a shared multisig.

Compensation is off by default. After reviewing expenses, the timelock can call
`RevenueDistributor.setBudget(stock, limitEach, expires)` for a maximum 90-day period.
The cap uses raw bStock units per founder per approval. A new approval replaces the remaining cap.
A zero cap stops accrual. Unused portions remain treasury revenue. Expiration does not erase
earned balances.

Rate cap, fixed in code: on every eligible trade each founder accrues at most 1/20 (5%) of the
allocation base, which is never more than MORE's eligible platform fee. In a market with a
configured creator fee the base is that fee less the creator commission and any membership
rebate. In a standard market the commission is embedded in the split, so the base is the eligible
fee less only the (scaled) rebate; the creator's 30% is not subtracted. Example: an eligible fee of
0.01 stock gives 0.0005 stock to each founder, leaving 20% for operations with the default split
and a third-party creator. Accrual is further limited by the approved budget and stops at expiry.
**Approvals are renewable: the timelock may approve a new 90-day budget any number of times, and
there is no end date for founder pay in code.**

Each founder's accrued pay is tracked separately: `founderDue(stock, slot)`, slot 0 = founder A,
slot 1 = founder B. Anyone may call `payFounder(stock, slot)` to pay one founder at its fixed
address, so a recipient the stock refuses never blocks the other. `payFounders(stock)` pays every
slot that has something due and reverts if either transfer fails or nothing is due. Each payment
emits `CompensationPaid(stock, slot, recipient, amount)`. A founder address that the stock refuses
for good keeps its `founderDue` in the distributor: the distributor copies both addresses from
the CoinVault at construction, they cannot change, and there is no redirect.

Creator commissions follow separate eligibility rules. Designate protocol-funded wallets with
`setPlatformCreator` before opening their markets.

## Market revenue sharing

This extension applies to standalone xSTOCK mints and redemptions once the timelock activates
`Treasury.revenueDistributor`. The following example uses a standard market. Its platform share
follows the Treasury schedule and defaults to 10 basis points of the underlying bStock.
At the default rates a trade on 10,000 bStock pays 40 bStock in total.

| Destination | bStock | Rule |
| --- | ---: | --- |
| Stability Pool | 30 | If empty, MORE retains all 30 outside the split |
| Market creator | 3 | While Live, and while closing at the creator's own request; paid in bStock. Closing for cause: goes to the protocol reserve |
| MORE buyback budget | 3 | Accumulate by stock until conversion |
| MORE treasury | 3 | With a fully funded compensation budget, 2 go to operations and 0.5 to each founder |
| Protocol reserve | 1 | Held in the original bStock |

Pair exits, sUSD mint and redeem charges, funding, the bond and the token-tax split are unchanged.
`PoolSwapLib` rounds the eligible platform share down, and any rounding dust stays with MORE.
Only current trades are eligible. Retried treasury transfers never enter the split again.
The pool grants the distributor an allowance capped at the eligible amount and clears it after
the call. If collection reverts, the treasury keeps that trade's platform fee and the pool emits
`DistributionSkipped`. Monitor this event and reconcile `Allocated` with the pool's `FeesPaid`,
which reports the staker and **retained** treasury amounts.

### Creator payments and controls

`RevenueDistributor` includes the CreatorRewards and ProtocolReserve accounting modules.
For each stock its balance must cover
`outstanding + reserve + pendingBuyback + founderDue(stock, 0) + founderDue(stock, 1)`
(exact equality in the tests). No swap or payment to an individual creator runs inside a trade.

- Creators call `claim(stock)` from their own wallet. My Positions groups commissions by stock
  across every market the Mini App has loaded (all registry pages, at most the newest 400 markets). The
  contract also accepts direct claims for stocks outside that list. Prior commissions survive takeover and settlement.
- The creator's share is credited while the market is Live and while it is closing at its
  creator's own request (close reason `Creator`), until takeover or settlement. While it closes
  for cause (`Inactive`, `Broken` or `Emergency`, including a creator close later tightened to one
  of these), the creator's share goes to that stock's risk reserve: `Allocated` then reports a
  commission of 0 and its `risk` figure includes that share. The successor earns future
  commissions after takeover. The treasury recipient and accounts marked by `setPlatformCreator`
  earn no commission in any state; their share stays with MORE. The initial MORE multisig is
  marked at deployment. Update the list explicitly after wallet changes.
- Timelock-only `setSplit(creator, buyback, risk)` uses basis points of the platform fee.
  Caps are 4,000, 5,000 and 3,000 respectively, with a combined maximum of 9,000.
  Changes only affect future trades. These caps are engineering defaults for review.
- Reserve draws, see "Drawing the reserve" below. No automatic insurance payout is implied.
- Timelock-only `sweepCoin()` sends MORE held above everything the distributor owes in MORE
  (`totalMembership`, plus any coin-denominated ledger entries) to `Treasury.feeRecipient`, and
  emits `CoinSwept`. It reverts `NothingToSweep` when there is no excess. Staked MORE leaves only
  through `unstakeMore`.

### Drawing the reserve

The timelock can draw only the stock's booked reserve, and only into a registry `LeveragePool` of
the same stock that is not settled: `drawReserve(stock, pool, amount, incident, mark)`. The stock
enters through `LeveragePool.donateCollateral` (event `CollateralDonated`) and raises the value
behind that pool's xSTOCK and sUSD holders. Nobody can receive the reserve directly, and a settled
market cannot receive it (`SettlementVault` has no donation entry point). `incident` must be a
non-zero reference to the published loss assessment. `ReserveDrawn(stock, recipient, amount,
incident)` names the pool as `recipient`.

A donation goes pro rata to whoever holds the pool's xSTOCK when the call runs. The timelock call
is public for its whole delay, so without a guard anyone could mint just before it runs and redeem
just after. A draw therefore needs proof that nobody could mint into the pool after it was
scheduled:

1. The pauser, the timelock or the Guardian pauses the pool's mints at the registry:
   `setMarketMintPaused(pool, true)`, or the stock or global flag. The closing flag does not count,
   because anyone can lift it through `MarketFactory.takeOver`.
2. Anyone calls `markPaused(pool)`. It stores a mark id that mixes in the parent block hash and a
   counter, so it cannot be known before the block it is stored in, and the time. Read the id from
   `PauseMarked` or `pauseMark(pool)`. A second call returns the stored id; nobody can move a mark.
3. The timelock schedules `drawReserve(stock, pool, amount, incident, id)`.
4. After the delay the call runs only if the same mark is still stored, it is at least
   max(timelock minimum delay, 1 day) old (`MarkTooYoung(readyAt)` otherwise), and one of the three
   pause flags still covers the pool (`NotPaused` otherwise). The draw uses up the mark (emits
   `PauseMarkCleared`).
5. Unpause, and call `clearMark(pool)` if a mark is left.

Anyone may call `clearMark(pool)` as soon as no pause flag covers the pool (`StillPaused` while one
does), and every draw scheduled against that mark then fails (`BadMark`). A second draw needs a
new mark and a new full delay. Holders can still redeem while mints are paused; they leave without
the donation. The pause stops minting only: xSTOCK can still change hands, and whoever holds it at
execution receives the donation.

Remaining trust assumptions:
- The pauser or the Guardian could lift and re-apply a mint pause in one atomic multisig batch
  without anyone calling `clearMark`, which opens an entry window the contract cannot see. They are
  trusted roles. Operating rule: never lift a pause on a pool with a pending draw, or cancel the
  draw if you do.
- A proposer could schedule a draw and mark the pool in the same block, because the parent hash is
  already known then. Only a same-block front-run could use this, and only if the steps are done in
  the wrong order. The Guardian can cancel such an operation.
- The pause transaction itself can be front-run in the public mempool by someone who guesses a draw
  will follow. Send pause transactions privately where possible.
- A draw keeps the pool's mints paused for at least the timelock delay (24 h). Prefer the market
  flag to limit the impact.
- Paying the actual victims of an incident, rather than the holders at execution, would need a
  separate claim contract. That is not built.

**Releasing a stranded reserve.** When the registry has no unsettled pool of a stock, no market can
receive a draw. `releaseReserve(stock, reason)` (timelock only) then sends all of that stock's
reserve to `Treasury.feeRecipient` and emits `ReserveReleased(stock, recipient, amount, reason)`.
It reverts `MarketsOpen(count)` while `registry.activeCount(stock)` is not zero, checked at
execution, so a market opened after scheduling blocks it. `reason` must be non-zero. There is no
partial release.

### Setup and buyback operations

1. After launching the coin and deploying MarketFactory, set `MORE_TREASURY`, `MORE_MARKET_FACTORY`
   and `MORE_COIN_VAULT` (initialized proxy). From contracts run
   `forge script script/DeployRevenue.s.sol --rpc-url bsc_testnet --sender <deployer>`
   for a dry run. The script prints the activation calldata. It does not schedule governance.
2. Check the factory, vault, stock routes and operator addresses. Include
   `Treasury.setRevenueDistributor(distributor)` in the timelock batch before opening markets.
   Set the Mini App's more-revenue address in the manifest and Component.tsx. Zero disables
   new allocations. A retired distributor's pauser or Guardian can still `convert` its pending
   stock after a rotation, because `CoinVault.fundBuyback` accepts BNB from any sender. Past
   claims, reserves and founder dues stay in the original contract and stay claimable there.
3. Use direct PancakeSwap V2 stock/WBNB liquidity or configure one bridge with timelocked
   `setIntermediate(stock, mid)`. Confirm sufficient liquidity for each stock. The testnet mock
   stock does not automatically have a live pair. The treasury pauser or Guardian batches
   `convert(stock, amount, minBnb, deadline)` using a fresh quote and a nonzero minimum in wei.
   The contract checks actual BNB received and exact stock spent. Failed conversions roll back.
4. `CoinVault.fundBuyback` credits all converted BNB to `marketBudget`. It is open to any sender
   (a donation) and reverts `ZeroAmount` on zero value. It credits `marketBudget` and
   `marketBuybackBnb` only; this BNB is never booked or split as tax, and `rescue` cannot take it.
   `marketBuybackBnb` therefore counts converted market fees plus any donations. The
   `UnauthorizedDistributor` error stays in `ICoinVault` but is no longer raised. The operator calls
   `buybackMarket(bnbIn, minCoinOut)` to send the actual MORE purchased to 0xdead. The vault
   measures the received balance and the dead-address increase. This burns tokens by sending them to 0xdead
   while ERC-20 totalSupply stays unchanged. `retired` records the cumulative token amount.
   The separate `buyback(bnbIn, minCoinOut)` spends only the tax budget and replenishes staking
   rewards. Both routes share one cooldown and maximum. Conversion and purchases require
   operator transactions.

## 11. Market branding (`contracts/src/periphery/MarketBranding.sol`)

An optional presentation a market's creator publishes for its market: a display name, logo,
banner, description, strategy text (IPFS CIDs), up to four links and a self-declared risk level.
Everything in it is a claim by the creator; it changes nothing about how the market works. One
contract per chain, tied to one `MarketFactory`; it holds no funds and its only outside call is
`MarketFactory.marketInfo(pool)`. No market path reads it. Constructor:
`(timelock, guardian, pauser, factory)`. Only the pool's current factory creator may publish
(`setBranding`, not after settlement) or clear (`clearBranding`). The moderator, pauser, timelock
or Guardian can hide a record; only the moderator or the timelock can unhide it. No moderator is
appointed at deployment. Interfaces show a record only when `current` is true and `hidden` is
false, and always show the protocol facts next to it. Rules, limits, gas and rendering
requirements: [BRANDING.md](BRANDING.md). Runtime size 9,614 bytes. Not deployed.

## 12. Creator directory (`contracts/src/periphery/CreatorDirectory.sol`)

Creator profiles (username, avatar, bio), a verified badge granted only by an appointed verifier,
and market and creator statistics posted by a reporter account. Constructor:
`(timelock, guardian, pauser)`; verifier, moderator and reporter start at zero. The directory holds
no funds, makes no external calls, and no market path (open, trade, stake, close, takeover, settle,
pause) reads it. The statistics are reported, not proven on-chain: the contract checks only that a
report is in order and internally consistent (`BadReport` otherwise, at most `MAX_BATCH` = 100
entries per call). Rules, roles, the statistics definitions (version 1) and the trust statement:
[PROFILES.md](PROFILES.md). Runtime size 14,991 bytes. Deployed on chain 97 for testing.

## 13. Keeper (`keeper/`)

An off-chain loop, run as a primary and a delayed backup, that only simulates and submits
permissionless calls: `rebalance()` on eligible registry pools, and `drip()` and `cycle()` on the
CoinVault. It needs no role and must never hold one. It simulates and estimates gas before every
send, and sends nothing unless live mode is set explicitly. It skips a drip that would move
nothing (no listed market, all settled, or less than 0.001 sUSD staked in every live listed
market) and never rebalances a market in its closing notice. Settings, safety model, gas figures
and logs: [keeper/README.md](../keeper/README.md). The keeper does not yet use
`registry.activePools`; it walks the registry list.

## 14. Indexer (`indexer/`)

An off-chain program that reads market events and hourly value samples, computes the statistics
of PROFILES.md ("Statistics definitions, version 1"), writes `leaderboard.json` and can post the
figures to `CreatorDirectory.reportPools` and `reportCreators` as the directory's reporter. It
simulates by default and sends only in live mode with a key and gas caps. It needs an
archive-capable RPC for back-fills. It does not index StabilityPool events (campaigns included).
How it applies the definitions, settings and outstanding dependencies:
[indexer/README.md](../indexer/README.md).

## 15. Price feeds (not wired)

`MedianFeed`, `ResilientFeed` and `PythFeedAdapter` in `contracts/src/oracles/` are built and
tested but not wired into any market, and no deploy script deploys them. How they behave and what
must be done before wiring them: [ORACLES.md](ORACLES.md).

## 16. Deploy scripts

- `script/DeployTestnetV2.s.sol` (BSC testnet only) deploys the core, `MoreGateway`,
  `SettlementVault`, `CreatorDirectory` and the coin factories. It refuses `--broadcast` (and a
  resumed broadcast) unless `MORE_ALLOW_BROADCAST=true`. `MORE_FOUNDER_A` and `MORE_FOUNDER_B` are
  always required. A broadcast also requires `MORE_MULTISIG` and `MORE_FEE_RECIPIENT`, each set
  explicitly to a non-zero address; it never falls back to the deployer. A dry run without them
  uses the sender as the multisig and the multisig as the fee recipient, and logs a warning for
  each. Naming the deployer explicitly is allowed and logs a warning.
- `script/DeployMarketFactory.s.sol` runs on chain 97 after launch. Provide `MORE_REGISTRY`, `MORE_GATEWAY`,
  `MORE_SETTLEMENT_VAULT`, `MORE_LENS`, `MORE_COIN` and the launched proxy `MORE_COIN_VAULT`.
  It checks the registry connections and coin, derives risk and administrator roles from the registry,
  then prints `MORE_MARKET_FACTORY` and two registry calls for the timelock. It does not schedule them.
  Broadcast and resume require `MORE_ALLOW_BROADCAST=true`.
- `script/DeployRevenue.s.sol` (BSC testnet only, after the coin launch and the `MarketFactory`)
  deploys `RevenueDistributor` and `MarketBranding`, and prints the timelock payload for
  `Treasury.setRevenueDistributor`. It also refuses a broadcast or resumed broadcast unless
  `MORE_ALLOW_BROADCAST=true`. Both contracts take the Treasury's timelock, Guardian and pauser.
- Both new periphery contracts are deployed with no role appointed: `CreatorDirectory` with no
  verifier, moderator or reporter, `MarketBranding` with no moderator. The timelock appoints them
  later. Reserve the protocol's own usernames right after deploying the directory.
- `script/standard-input.sh` writes Flap's verification inputs. It covers `CreatorDirectory` and
  `MarketBranding`, and skips `MarketFactory`, `RevenueDistributor` and `MarketBranding` when the run
  file has no address for them; pass a later run file once they exist.

### Optional operator tools for a fresh chain 97 deployment

These tools can send transactions. For testing the existing deployment use the
[read-only check](../deployments/97-v2-test.md) instead.

From `contracts/`, provide fresh public addresses in the environment or a trusted, ignored
`.env.testnet.local` file. Set `DEPLOYER_ADDRESS`, `MORE_FOUNDER_A`, `MORE_FOUNDER_B`, `MORE_MULTISIG`
and `MORE_FEE_RECIPIENT`. Keep signing keys out of the file. Use a clean workspace with Foundry,
Solidity 0.8.26 and Python 3 installed. Do not reuse the December administrator.

- `bash script/DeployTestnet.command --check` runs a dry run with a 0.1 gwei legacy gas price.
  Review every transaction in the printed plan. The helper stops above 0.01 tBNB estimated gas cost.
  For an authorized new deployment, export the reviewed digest as `MORE_REVIEWED_PLAN` and run
  `bash script/DeployTestnet.command --broadcast`. This repeats the checks, enables broadcasting
  for the child process and prompts locally for a signer. The helper stops if prior receipts or
  pending transactions exist. Reconcile those with the chain before doing anything else.
- Alternatively, after reviewing the dry run, run `node --env-file=.env.testnet.local script/testnet-wallet.mjs`
  with Node 22 or later. Review the transaction list on `http://127.0.0.1:8797/` and confirm individually
  with a browser wallet on chain 97. Receipt hashes persist in that browser. Stop the server with Ctrl+C.
  Use one signing method per deployment. Do not send unrelated transactions from the same account during deployment.
