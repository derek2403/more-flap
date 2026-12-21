# MORE v2: one platform coin on Flap, markets that work like Hylo

Status: specification for branch `v2-platform-coin`, 2026-12-18, revised 2026-12-20 (sections 8 to 10: stake to open a market, closing and settlement, review fixes). Nothing here is deployed or audited.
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
| Leverage | kept between the buy line and the sell line | floats from 1.0 up to the sell line (2.10 at the 2x setting, 1.60 at 1.5x) |
| Staker rewards | funding, fees, a share of the market token's tax | funding and fees as before, plus the platform coin streamed from a reserve |
| Markets per stock | any number | one per stock and setting |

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

### 3.2 `MarketOpener` (superseded by `MarketFactory`, section 8; delete this contract)
Inherits `MoreAuth`. It is registered in the registry as a creator (`setCreator`, timelock).

- Immutables: `registry`, `gateway`, `rewardToken` (the platform coin, or zero for no coin rewards).
- State: `opener` (the MORE multisig; set by the timelock), `marketOf[stock][tier] → pool`.
- `openMarket(stock, tier, initialNav, capacityUsd, label, salt, leverageStock, dollarStock, minXOut)`:
  callable by `opener` or the Guardian. Reverts `MarketExists` if `marketOf[stock][tier]` is set. It
  calls `registry.createMarket` (`leverageOpen: true`, `extraRewardToken: rewardToken`), then
  `pool.bind(address(0), gateway)`, pulls `leverageStock + dollarStock` of the stock from the caller,
  calls `pool.seed(leverageStock, dollarStock, caller, caller)`, records the pool and emits
  `MarketOpened`. Nothing is left in the opener.
- `setOpener(address)`: timelock.

### 3.3 `MarketLens` additions
- `marketView(pool)`: one struct with stock, tier, price and its age, collateral, sUSD supply, xSTOCK
  supply, NAV, leverage, backing ratio, effective band (buy, target, sell), funding rate, room left for
  dollar mints (to the sell line) and for leverage mints (to the value cap), total staked, the three
  reward stream rates of the StabilityPool, whether mints are paused, and the zone.
- `accountView(pool, account)`: xSTOCK balance and value, sUSD in wallet, compounded stake, pending
  sUSD, stock and coin gains, operator-blocked flag.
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
- `drip()` (anyone): releases `rate × (now − lastDrip)`, never more than the reserve left, and splits
  it over the listed markets by weight. For each market it approves and calls
  `StabilityPool.addExtraReward(share)`, which streams the coin to that market's stakers over the
  StabilityPool's reward period. A market whose call fails, or whose StabilityPool holds no stake, is
  skipped and its share stays in the reserve for the next `drip()`.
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
(use v1's `MarketVaultInfo` and `MarketVaultSchema` as the pattern); every permissioned function
accepts the Guardian; `rescue` of tokens other than the coin and of BNB above the booked balance, by
the Guardian only. Views: `rewardInfo()` (reserve, rate, start, end, last drip, markets and weights,
amount releasable now), `taxInfo()` (BNB received, sent to MORE, parked, buyback budget, BNB spent on
buybacks, coin bought).

## 5. Order of operations on a chain
1. Deploy the core (timelock, `RiskConfig`, `Treasury`, token and pool implementations,
   `MarketRegistry`, `MarketLens`), `MoreGateway`, the two coin factories.
2. Flap enables both coin factories. The creator creates the launch through `Portal.newLauncher`.
3. The sale fills; anyone calls `launch()`; the coin and its vault exist.
4. Deploy `MarketOpener` with the coin as `rewardToken`. Timelock: `registry.setCreator(opener)`.
5. MORE opens markets with `openMarket` and adds the dollar side with `gateway.depositDollar`.
6. Timelock or Guardian: `CoinVault.setMarkets`. A keeper calls `drip()` and `cycle()`.

## 6. Invariants and tests required
- Core: the remaining v1 unit and invariant tests pass with the two rule changes; new tests for
  leverage mints at leverage near 1, a leverage-only opening, `leverageOpen` flows end to end (mint,
  redeem, dead shares), the sell-zone rebalance and `LeverageTooHigh` unchanged, funding at low
  leverage; invariants run with `leverageOpen = true`. `LeveragePool` stays under 24,000 bytes.
- Gateway: every function, the zero-balance rule, `UnknownMarket`, a blocked operator, slippage
  minimums.
- Opener: authority, one market per stock and setting, opening at 1.0 and at the target, nothing left
  in the opener.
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
  | `launchStake` | 1,000,000e18 coin | 1e18 to 1e27; applies to markets opened or taken over afterwards |
  | `closeNotice` | 7 days | 1 to 30 days |
  | `brokenNotice` | 1 day | 1 hour to 7 days |
  | `inactiveValueUsd` | 1,000e18 | 0 to 1,000,000e18 |
  | `inactivePeriod` | 14 days | 1 to 90 days |
  | `staleFeedPeriod` | 14 days | 3 to 90 days |
  | `underbackedPeriod` | 1 day | 1 hour to 30 days |

- Markets may share the same stock, leverage and fees. Each has its own pool address, registry
  index, creator bond, collateral and settlement. Use the registry to enumerate pools. The legacy
  `marketOf` lookup returns one recent matching pool and must never identify a transaction.
- `createMarket(stock, tier, leverageStock, dollarStock, minXOut) → pool`: anyone. Pulls `launchStake` coin from the caller (exact amount,
  balance-checked). The label is the stock's symbol followed by `2X`
  or `15X`, the opening value is 1e18, the capacity is the stock's value cap in `RiskConfig`, the salt
  is derived from a nonce. It calls `registry.createMarket` (`leverageOpen: true`,
  `extraRewardToken: coin`), `pool.bind(address(0), gateway)`, pulls `leverageStock + dollarStock` of
  the stock from the caller and calls `pool.seed(leverageStock, dollarStock, caller, caller)`, checks
  `minXOut`, records `{creator, stake, state: Live}` and emits `MarketCreated`. Nothing but the stake
  stays in the factory.
- The stake is locked while the market is live. It earns nothing and is never slashed. It goes back
  to the creator when the market is settled, or when someone takes the market over.
- Views: `marketInfo(pool)` (creator, stake, state, close reason, when closing began, earliest
  settlement time, the two flag times), `marketOf(stock, tier)`, `closeStatus(pool)` (which closing
  paths are open right now and why).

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
Existing fixed-tier entry points remain available. Each factory pool counts against the stock's
shared USD deposit cap until settlement. At most 16 unsettled pools per stock keep checks bounded.
Price moves can raise exposure above the cap. The cap restricts deposits, never exits.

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
from the original contract if governance replaces it.

### Operations

Use a primary keeper and a delayed backup with separate low-balance wallets. Public execution
remains possible. Only simulate and submit eligible rebalances, reward drips and tax cycles.
Buybacks, conversions and governance remain privileged. See [keeper runbook](../keeper/README.md).
The keeper uses the existing on-chain price checks. Feed selection is unchanged.

### Custom markets

Both factory paths require at least $1,000 in total opening stock value at execution. The same
stock backs both sides. The leverage deposit mints xSTOCK. The optional dollar deposit mints
sUSD to the creator, who can stake it separately for rewards. The MORE bond is separate.
Opening leverage equals total stock divided by leverage-side stock. With equal deposits it is
2×, allowed only in the 2× tier. With zero dollar deposit it is 1× in either tier.
The Mini App uses `openingInfo` for an indicative preview. Execution still enforces current
oracle, exposure, capacity and minimum output checks.

`createConfiguredMarket` adds three inputs to the standard factory call. Buy and sell gaps are
hundredths of leverage below and above target, fixed at creation. Buy accepts 5–15 and sell
accepts 5–10. At 2× with gaps of 10 and 5, the thresholds are 1.90× and 2.05×. The risk
ceiling can move the entire band down. A caller must submit a rebalance transaction.
Execution depends on liquidity, reserves, trading permissions and risk checks.

### Trading fee limits

One basis point (bp) equals 0.01%. The **taker fee** is the combined charge on each standalone
xSTOCK mint or redemption. There is no additional taker charge or fee to stake existing sUSD.
The staker incentive is paid in underlying stock. With no deposits its share goes to treasury.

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
the hard bounds. The custom platform split is 40% for buyback and burn, 15% for reserve and
45% for operations before approved founder budgets (up to 5% each of platform revenue).
The distributor computes the creator part proportionally, rounding down. The platform gets
the remainder. Distribution requires activation as described below.

The live creator can submit both rates with `changeFees` or commission alone with `changeFee`.
A commission increase, a staker rate cut or a higher total requires seven days of public notice.
Other changes are immediate. Submitting current rates cancels any notice. A replacement starts
a fresh wait. Anyone can call `applyFee` after the deadline. Execution checks the latest
platform rate and rejects out-of-range totals. Closing clears the notice. A takeover preserves
active rates and previously earned commissions.

### Creator-funded MORE campaigns

After opening a market, its live creator can fund one additional campaign at a time from
their own wallet. Approve the market's StabilityPool for the exact budget, then call
`startCampaign(amount, duration)` with at least 1 MORE and 1–90 days in seconds.
The Mini App uses its existing MarketFactory approval instead. Its `fundCampaign(pool, amount, duration)`
forwards the exact amount atomically and records the creator as sponsor. The pool must receive the full amount. The budget is separate from the creation bond and
CoinVault reserve. A 300,000 MORE campaign over 30 days schedules 10,000 MORE per day.
There is no guaranteed APR. Staking involves exposure to stock offsets and withdrawal delays.

The schedule is fixed, fully funded and cannot be shortened or topped up. The cumulative
amount is budget times elapsed time divided by duration, rounded down and capped at the full
budget. Every stake change checkpoints the old balances. Eligible rewards accrue pro rata
and are claimed alongside existing MORE rewards. Time with no stakers earns nobody a windfall.
The original sponsor can recover only those empty intervals via `claimUnusedCampaign`.
Closing or takeover does not redirect the campaign. The existing schedule runs to its end,
including after settlement, and only a live creator may start a subsequent one.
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
  the current `launchStake`, the previous creator's stake is returned, the caller becomes the
  creator, the state returns to `Live`, the flags are cleared and deposits reopen.

### 9.2 Registry and pool changes
- `MarketRegistry`: a `closer` address set by the timelock. `setClosing(pool, bool)` (closer only)
  sets a per-market flag that the pool's mint-pause check includes, separate from the pauser's own
  pause. `settleMarket(pool, to, priceOverride)` (closer only) calls `pool.settle`.
- `LeveragePool.settle(address to, uint256 priceOverride)`: registry only, once. It accrues funding a
  last time; takes the price (`priceOverride` if non-zero, otherwise the guarded price no older than
  the mint age limit); records collateral `C`, reserve `U`, sUSD supply `S`, xSTOCK supply `X`; sets
  `settled`; zeroes `C` and `U`; transfers all stock and reserve asset to `to`; calls
  `ISettlementVault(to).onSettle(stock, reserveAsset, C, U, S, X, price)`; emits `Settled`.
- After settlement every mint, redeem, pair redeem, retire, donate and rebalance on the pool reverts
  `MarketSettled`. `accrue()` and `pokePrice()` do nothing and do not revert, so the StabilityPool
  keeps working: stakers can still withdraw their sUSD and claim what they have earned.
- `LeveragePool` must stay under the 24,576-byte limit. Raise the limit in `Sizes.t.sol` to 24,500
  if needed and report the size.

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
`MORE_FEE_RECIPIENT`. Verify all addresses before accepting presale funds.

At distribution, the vault creates a standalone FounderVesting contract with fixed recipients.
For the 1 billion default, each receives a grant of 50 million. The cliff ends after 365 days,
when 12.5 million per grant become available. The other 36 monthly tranches use equal fractions
of a 365-day year. All remaining units vest at day 1,460. Call `CoinVault.vesting()` to locate
the contract, then `release(0)` or `release(1)`. Anyone can trigger payment only to the original
recipient. The two slots track withdrawals independently even for a shared multisig.

Compensation is off by default. After reviewing expenses, the timelock can call
`RevenueDistributor.setBudget(stock, limitEach, expires)` for a maximum 90-day period.
The cap uses raw bStock units per founder per approval. A new approval replaces the remaining cap.
A zero cap stops accrual. While active, each slot accrues up to 5% of eligible platform fees,
leaving 20% for operations with the default split and a third-party creator. Unused portions
remain treasury revenue. Expiration does not erase earned balances. Anyone may call
`payFounders(stock)` to settle both slots to the fixed recipients. Their transfers are atomic.
Creator commissions follow separate eligibility rules. Designate protocol-funded wallets
with `setPlatformCreator` before opening their markets.

## Market revenue sharing

This extension applies to standalone xSTOCK mints and redemptions once the timelock activates
`Treasury.revenueDistributor`. The following example uses a standard market. Its platform share
follows the Treasury schedule and defaults to 10 basis points of the underlying bStock.
At the default rates a trade on 10,000 bStock pays 40 bStock in total.

| Destination | bStock | Rule |
| --- | ---: | --- |
| Stability Pool | 30 | If empty, MORE retains all 30 outside the split |
| Market creator | 3 | Only while Live, paid in bStock |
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
For each stock its balance must cover `outstanding + reserve + pendingBuyback + 2 × dueEach`.
No swap or payment to an individual creator runs inside a trade.

- Creators call `claim(stock)` from their own wallet. My Positions groups commissions by stock
  across the Mini App's displayed markets (50 registry entries per page). The contract also accepts
  direct claims for stocks outside that list. Prior commissions survive takeover and settlement.
- During Closing the commission returns to MORE. The successor earns future commissions after
  takeover. The treasury recipient and accounts marked by `setPlatformCreator` earn no commission.
  The initial MORE multisig is marked at deployment. Update the list explicitly after wallet changes.
- Timelock-only `setSplit(creator, buyback, risk)` uses basis points of the platform fee.
  Caps are 4,000, 5,000 and 3,000 respectively, with a combined maximum of 9,000.
  Changes only affect future trades. These caps are engineering defaults for review.
- The timelock can draw only the stock's booked reserve with
  `drawReserve(stock, recipient, amount, incident)`. Use a nonzero incident reference and
  publish the loss assessment with the proposal. No automatic insurance payout is implied.

### Setup and buyback operations

1. After launching the coin and deploying MarketFactory, set `MORE_TREASURY`, `MORE_MARKET_FACTORY`
   and `MORE_COIN_VAULT` (initialized proxy). From contracts run
   `forge script script/DeployRevenue.s.sol --rpc-url bsc_testnet --sender <deployer>`
   for a dry run. The script prints the activation calldata. It does not schedule governance.
2. Check the factory, vault, stock routes and operator addresses. Include
   `Treasury.setRevenueDistributor(distributor)` in the timelock batch before opening markets.
   Set the Mini App's more-revenue address in the manifest and Component.tsx. Zero disables
   new allocations. Convert pending stock before rotation because the vault accepts new buyback
   funding only from the active distributor. Past claims and reserves stay in the original contract.
3. Use direct PancakeSwap V2 stock/WBNB liquidity or configure one bridge with timelocked
   `setIntermediate(stock, mid)`. Confirm sufficient liquidity for each stock. The testnet mock
   stock does not automatically have a live pair. The treasury pauser or Guardian batches
   `convert(stock, amount, minBnb, deadline)` using a fresh quote and a nonzero minimum in wei.
   The contract checks actual BNB received and exact stock spent. Failed conversions roll back.
4. `CoinVault.fundBuyback` credits all converted BNB to `marketBudget`. The operator calls
   `buybackMarket(bnbIn, minCoinOut)` to send the actual MORE purchased to 0xdead. The vault
   measures the received balance and the dead-address increase. This burns tokens by sending them to 0xdead
   while ERC-20 totalSupply stays unchanged. `retired` records the cumulative token amount.
   The separate `buyback(bnbIn, minCoinOut)` spends only the tax budget and replenishes staking
   rewards. Both routes share one cooldown and maximum. Conversion and purchases require
   operator transactions.
