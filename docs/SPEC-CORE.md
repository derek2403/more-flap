# MORE core contracts: specification

Status: specification, revision 2 (2026-12-10, after two reviews; the decisions are logged in
`SPEC-FLAP.md` §18). Nothing here is deployed or audited.

This document specifies MORE's core market contracts: the per-market `LeveragePool`, `StabilityPool`,
`DollarToken` (sUSD) and `LeverageToken` (xSTOCK), the shared `MarketRegistry` (factory and index),
`RiskConfig`, `Treasury`, the `LeverageMath` library, a read-only `MarketLens`, and the testnet
`MockBStock` and `MockFeed`. It does not cover the Flap side (MarketLauncherFactory, launcher,
MarketVaultFactory, MarketVault, tax conversion, Flap commission). Those contracts use the core
only through the hooks named in §3.4 and listed again in §13.

The core must be usable without Flap: MORE's own app, or any contract, can create, seed and use a
market through the same functions.

Facts used from research (`docs/research/flap-pool-launch.md`): the Atlas NVDAB/USD feed is an
AggregatorV3 feed with 18 decimals (`0xf25af12920d408baf6211e9e90eda89df3d8ccda`, answer
132.73e18 and 4 s old at a read on 2026-12-10); mainnet NVDAB is
`0x02fca66c1d1afb4e2a7884261eb00f63598a7436` (18 decimals, exposes `uiMultiplier()`); BSC USDT has
18 decimals; the PancakeSwap V2 router is `0x10ED43C718714eb63d5aA57B78B54704E256024E` (mainnet) and
`0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3` (testnet); the PancakeSwap V3 SmartRouter is
`0x13f4EA83D0bd40E75C8222255bc855a974568Dd4` (mainnet). Read-only calls on 2026-12-10 found NVDAB's
DEX liquidity on PancakeSwap **V3**, not V2: the V2 NVDAB/USDT pair holds 0.12 NVDAB and 15.89 USDT,
while the V3 NVDAB/USDT 0.25% pool `0x8FB4243b553aC29BA088aCf00B9B7dA24bD6690C` holds 5,059 NVDAB and
136,157 USDT (SPEC-FLAP §2.3). Whether the Atlas feed prices a raw NVDAB unit or a "UI" unit is not
yet confirmed, so it is a per-stock setting (§7, `uiScaled`).

---

## 1. Overview

### 1.1 One market

A market is four contracts created together by `MarketRegistry`:

| Contract | Role |
|---|---|
| `LeveragePool` | Holds the bStock collateral `C` and an optional stablecoin reserve `U`. Mints and redeems sUSD and xSTOCK at oracle prices. Accrues funding. Rebalances. |
| `StabilityPool` | Stakers deposit sUSD. Earns funding and other sUSD rewards, earns bStock fees, and buys bStock from the pool at a discount in the sell zone (the staked sUSD is burned). |
| `DollarToken` | sUSD: ERC-20, each unit a $1 claim on the pool. Minted and burned only by its pool. |
| `LeverageToken` | xSTOCK: ERC-20, owns the pool's equity. Minted and burned only by its pool. |

Markets are isolated: no contract holds or reads another market's assets. A market's band, tier,
reserve asset, capacity and leverage-minter rule are fixed when it is created. Only the shared
settings in `RiskConfig` and `Treasury` can change, within the bounds below.

### 1.2 Quantities

All USD amounts and prices are WAD (18 decimals). All rates in bps use `BPS = 10_000`.

| Symbol | Meaning | Source |
|---|---|---|
| `P` | USD price of one raw bStock unit (1e18 raw = one token), WAD | oracle, §2 |
| `C` | bStock held for the market (raw units) | pool storage `collateral` |
| `U` | reserve stablecoin held (token units) | pool storage `reserveBalance` |
| `u` | `U` in USD WAD: `U * reserveScale`, `reserveScale = 10**(18 - reserveDecimals)` | |
| `S` | sUSD supply | `DollarToken.totalSupply()` |
| `X` | xSTOCK supply | `LeverageToken.totalSupply()` |
| `exp` | exposure `C * P / WAD` | |
| `V` | pool value `exp + u` | |
| `E` | equity `V - S` (signed) | |
| `NAV` | xSTOCK net asset value `E * WAD / X`; `initialNav` when `X == 0`; 0 when `E <= 0` | |
| `L` | leverage `exp * WAD / E`; `type(uint256).max` when `E <= 0` | |
| `CR` | backing `V * WAD / S`; `type(uint256).max` when `S == 0` | |

Nobody borrows and nobody is liquidated. sUSD holders own a fixed dollar claim; xSTOCK holders own
whatever is left. Leverage moves with price and is pulled back into a band by rebalancing,
by mint and redeem gates, and by the funding rate.

### 1.3 Tiers and the band

Two tiers only. Constants in `LeverageMath`:

| Constant | Value |
|---|---|
| `TARGET_1_5X` | `1.50e18` |
| `TARGET_2X` | `2.00e18` |
| `BUY_GAP` | `0.15e18` (buy line = target - 0.15) |
| `SELL_GAP` | `0.10e18` (sell line = target + 0.10) |
| `HARD_CAP` | `2.10e18` (no sell line may exceed it) |
| `MIN_CEILING` | `1.30e18` |

Band at creation, stored once in the pool and never written again:

| Tier | buy | target | sell |
|---|---|---|---|
| `Tier.X1_5` | 1.35 | 1.50 | 1.60 |
| `Tier.X2` | 1.85 | 2.00 | 2.10 |

`sell = min(target + SELL_GAP, HARD_CAP)`. For the 2x tier the sell line equals the hard cap.

**Effective band.** `RiskConfig` holds a per-stock ceiling in `[MIN_CEILING, HARD_CAP]`; a cut ramps
down at 0.05 per day (§7.2), and `ceiling` below means `RiskConfig.effectiveCeiling(stock)`. It may
only tighten a market's band: when `ceiling < band.sell`, the whole band shifts down by
`shift = band.sell - ceiling`:

```
effBand = (buy - shift, target - shift, sell - shift)      if ceiling < sell
effBand = band                                             otherwise
```

With `MIN_CEILING = 1.30`, the lowest possible effective buy line is 1.05 for both tiers. Raising
the ceiling back can never loosen a market beyond its creation band. Every rule below uses the
effective band, read live.

Zones, from `L` rounded down:

| Zone | Condition |
|---|---|
| `Zone.Sell` | `L > effBand.sell` |
| `Zone.Buy` | `L < effBand.buy` |
| `Zone.InBand` | otherwise |

### 1.4 Rules every operation enforces

| Operation | Who | Max price age | Paused by mint pause | Leverage rule (effective band) | Other |
|---|---|---|---|---|---|
| `seed` | binder, once | `mintMaxAge` (120 s) | yes | lands on target by construction | dollar stock = leverage stock × (target − 1) |
| `mintDollar`, `mintDollarAndStake` | anyone | `mintMaxAge`, guarded | yes | `L_after <= sell` | `CR_before >= 1`; `V_after <= cap`; 0.1% fee kept in the pool (staking free) |
| `redeemDollar`, `redeemDollarFor` | anyone / operator | `redeemMaxAge` (24 h), guarded | no | none (never raises L) | 0.1% fee; stale spread above 120 s; haircut when `CR < 1` |
| `retireDollar` | anyone | none | no | none | burns caller's sUSD, no payout |
| `donateCollateral` | anyone | none | no | none (lowers L) | adds bStock to `C`, mints nothing |
| `mintLeverage` | leverage minter (or anyone if `leverageOpen`) | `mintMaxAge`, guarded | yes | `L_after >= buy` | `CR_before >= 1`; `V_after <= cap`; 0.4% fee |
| `redeemLeverage` | leverage minter (or anyone if open) | `mintMaxAge`, guarded | no | `L_after <= max(L_before, sell)`, delevering through the StabilityPool | 0.4% fee |
| `redeemPair` | leverage minter (or anyone if open) | none | no | L unchanged | fee = redeem fee / target |
| `rebalance` | anyone | `mintMaxAge`, guarded | no | moves L to target | sell zone: SP first, then one DEX chunk; buy zone: one DEX chunk from `U` |
| `accrue`, `pokePrice` | anyone | none | no | none | funding; records a price observation for the guard |

"Max price age" is `block.timestamp - updatedAt`. "Guarded" means the price must also pass the
price-jump guard (§2). Redeems and withdrawals are never paused; a guarded redeem waits at most
`confirmDelay` (15 min) after a price jump, and pair exit never waits.

---

## 2. Oracle

Each listed stock has an AggregatorV3 feed in `RiskConfig`. The pool reads it through an internal
library function `OracleLib.read(cfg, stock) returns (uint256 price, uint256 updatedAt)`:

1. `(, int256 answer, , uint256 updatedAt, ) = IAggregatorV3(cfg.feed).latestRoundData()`.
2. Revert `BadPrice()` if `answer <= 0`, `updatedAt == 0` or `updatedAt > block.timestamp`.
3. `price = uint256(answer) * 10**(18 - cfg.feedDecimals)` (`feedDecimals <= 18`, checked when the feed is set).
4. If `cfg.uiScaled`: `price = price * IUiMultiplier(stock).uiMultiplier() / WAD` (round down). Revert `BadPrice()` if the result is 0.

`OracleLib.readFresh(cfg, stock, maxAge)` additionally reverts
`StalePrice(uint256 age, uint256 maxAge)` when `block.timestamp - updatedAt > maxAge`.

`OracleLib.tryRead(cfg, stock) returns (bool ok, uint256 price)` never reverts. It wraps the
external calls (`latestRoundData`, and `uiMultiplier` when `uiScaled`) in `try/catch` (an internal
library function cannot itself be the target of `try`), applies the checks of steps 2 to 4, and
returns `ok = false` instead of reverting. It is used where a price is optional: `redeemPair`,
`accrue` and the `state()` view.

The reserve stablecoin is valued at exactly $1 per whole token, with no oracle. This is a stated
risk (§12).

**Price-jump guard.** A fresh but wrong price (a bad print, a split where the feed and `uiMultiplier`
do not change in the same block, a wrong `uiScaled` flag) would let one transaction mint or redeem
against a mispriced pool. Each pool therefore keeps, in its own storage:

| Name | Meaning |
|---|---|
| `lastGoodPrice`, `lastGoodAt` | last price accepted by a guarded read, and when |
| `lastMultiplier` | `stock.uiMultiplier()` at that read (0 if the stock has none) |
| `jumpPrice`, `jumpSeenAt` | a price outside the step limit, and when it was first observed |

`_guardedPrice(maxAge)` (used by every guarded operation in §1.4):

```
(P, updatedAt) = readFresh(cfg, stock, maxAge); mult = tryUiMultiplier(stock)
if lastGoodPrice == 0                                   → accept                  (first read, at seed)
jump = |P - lastGoodPrice| * BPS > maxStepBps * lastGoodPrice  and  now - lastGoodAt <= stepWindow
       or mult != lastMultiplier
if !jump                                                → accept
if jumpSeenAt != 0 and now >= jumpSeenAt + confirmDelay
   and |P - jumpPrice| * BPS <= maxStepBps * jumpPrice  → accept (the new level persisted)
otherwise                                               → revert PriceJump()
accept: lastGoodPrice = P; lastGoodAt = now; lastMultiplier = mult; jumpSeenAt = 0
```

A reverting call cannot record the jump, so `pokePrice()` (permissionless; also run by `accrue()`)
records it without reverting: it sets `jumpPrice = P` and `jumpSeenAt = now` when it sees a jump and
none is pending (or the pending one moved by more than `maxStepBps`), and accepts the price when no
jump is pending. Settings per stock in `RiskConfig` (§7): `maxStepBps` (default 1,500, bounds
[500, 5,000]), `stepWindow` (default 3,600 s, [600, 86,400]), `confirmDelay` (default 900 s, [300, 7,200]).
A move larger than 15% within an hour, or any `uiMultiplier` change, therefore pauses mints,
xSTOCK and sUSD redeems and rebalances for 15 minutes until the new level has held; pair exit,
StabilityPool withdrawals and claims are not affected. After a quiet period longer than
`stepWindow` (a weekend), the first price is accepted, so Monday's opening gap does not block anything.

**Stale spread.** sUSD redeems accept a price up to `redeemMaxAge` (24 h). A stale price that is
lower than the real price lets a redeemer take more than $1 of bStock per sUSD. When
`age > mintMaxAge`, `redeemDollar` prices the bStock against the redeemer:

```
staleSpreadBps = min(maxStaleSpreadBps, (age - mintMaxAge) * staleSpreadPerHourBps / 3600)
P_eff          = P * (BPS + staleSpreadBps) / BPS             (round up)
```

Defaults: `staleSpreadPerHourBps` 50 (bounds [0, 200]), `maxStaleSpreadBps` 500 ([0, 1,000]). The
difference stays in the pool (xSTOCK equity).

---

## 3. LeveragePool

### 3.1 Purpose

Holds a market's bStock and reserve, mints and redeems sUSD and xSTOCK at oracle prices, charges
fees, accrues funding to the dollar side, enforces the band, and rebalances. One instance per
market, deployed as a non-upgradeable minimal clone (`LibClone.cloneDeterministic`) of a single
implementation.

Inherits: Solady `ReentrancyGuardTransient` (every external state-changing function is
`nonReentrant`). Uses `SafeTransferLib`, `FixedPointMathLib`, the external library `LeverageMath`
and the internal `OracleLib`. No owner, no admin, no upgrade path.

### 3.2 Storage

Set once in `initialize` (never written again):

| Name | Type | Meaning |
|---|---|---|
| `registry` | `IMarketRegistry` | creator and pause source |
| `riskConfig` | `IRiskConfig` | live stock settings |
| `treasury` | `ITreasury` | live fee schedule and fee recipient |
| `stock` | `address` | the bStock |
| `dollarToken` | `IDollarToken` | sUSD of this market |
| `leverageToken` | `ILeverageToken` | xSTOCK of this market |
| `stabilityPool` | `IStabilityPool` | SP of this market |
| `reserveAsset` | `address` | stablecoin for the DEX route, copied from `RiskConfig` at creation; `address(0)` = no reserve |
| `reserveScale` | `uint256` | `10**(18 - decimals(reserveAsset))`, 1 if none |
| `tier` | `Tier` | |
| `band` | `Band` | creation band (§1.3) |
| `initialNav` | `uint256` | WAD, in `[1e16, 1e22]` |
| `capacityUsd` | `uint256` | WAD, market's own value cap |
| `leverageOpen` | `bool` | true: anyone may mint and redeem xSTOCK |
| `marketIndex` | `uint256` | index in the registry |

Set once later:

| Name | Type | Written by |
|---|---|---|
| `binder` | `address` | `initialize` sets the market creator; `seed` clears it to `address(0)` |
| `leverageMinter` | `address` | `bind`, once |
| `operator` | `address` | `bind`, once (may be `address(0)`) |
| `bound` | `bool` | `bind` |
| `seeded` | `bool` | `seed` |

Live state:

| Name | Type | Meaning |
|---|---|---|
| `collateral` | `uint256` | `C`, internal accounting; donations sent by plain transfer are ignored |
| `reserveBalance` | `uint256` | `U`, internal accounting |
| `lastAccrual` | `uint64` | timestamp of the last funding accrual |
| `fundingRate` | `uint64` | WAD per year, set at the end of each state change |
| `lastDexTime` | `uint64` | timestamp of the last DEX swap |
| `operatorBlocked` | `mapping(address => bool)` | account opted out of the operator |
| `lastGoodPrice`, `lastGoodAt`, `lastMultiplier`, `jumpPrice`, `jumpSeenAt` | | price-jump guard (§2) |

Constants: `LEV_TOLERANCE = 1e12` (0.000001x), `MIN_SEED_USD = 10e18`, `DEAD_SHARES = 1_000` (wei of
xSTOCK, `leverageOpen` markets only), `DEAD = address(0xdead)`.

### 3.3 Types (in `MoreTypes.sol`)

```solidity
enum Tier { X1_5, X2 }
enum Zone { InBand, Sell, Buy }

struct Band { uint64 buy; uint64 target; uint64 sell; }                 // WAD
struct FundingCurve { uint64 atBuy; uint64 atTarget; uint64 atSell; }    // WAD per year

struct PoolInit {
    address registry;
    address riskConfig;
    address treasury;
    address stock;
    address dollarToken;
    address leverageToken;
    address stabilityPool;
    address reserveAsset;
    Tier tier;
    uint256 initialNav;
    uint256 capacityUsd;
    bool leverageOpen;
    address binder;
    uint256 marketIndex;
}

struct PoolState {
    uint256 price;            // 0 if the feed read reverts
    uint256 priceUpdatedAt;
    uint256 collateral;       // C
    uint256 reserveBalance;   // U (token units)
    uint256 dollarSupply;     // S
    uint256 leverageSupply;   // X
    uint256 valueUsd;         // V, rounded down
    int256 equityUsd;         // E
    uint256 nav;              // WAD
    uint256 leverage;         // WAD, max if E <= 0
    uint256 backing;          // CR, WAD, max if S == 0
    uint256 fundingRate;      // WAD per year (stored)
    Zone zone;
    Band effBand;
    bool mintPriceFresh;      // age <= mintMaxAge and no unconfirmed price jump
    bool redeemPriceFresh;    // age <= redeemMaxAge and no unconfirmed price jump
    bool priceJumpPending;    // a jump is waiting for confirmDelay (§2)
}
```

### 3.4 External functions

```solidity
// ---- lifecycle ----
function initialize(PoolInit calldata p) external;
function bind(address leverageMinter_, address operator_) external;
function seed(uint256 leverageStock, uint256 dollarStock, address xTo, address sTo)
    external returns (uint256 xOut, uint256 sOut);

// ---- dollar side ----
function mintDollar(uint256 stockIn, uint256 minOut, address to) external returns (uint256 sOut);
function mintDollarAndStake(uint256 stockIn, uint256 minOut, address account) external returns (uint256 sOut);
function redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut, address to)
    external returns (uint256 stockOut, uint256 reserveOut);
function redeemDollarFor(address account, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
    external returns (uint256 stockOut, uint256 reserveOut);
function retireDollar(uint256 sIn) external;
function donateCollateral(uint256 stockIn) external;

// ---- leverage side ----
function mintLeverage(uint256 stockIn, uint256 minXOut, address to) external returns (uint256 xOut);
function redeemLeverage(uint256 xIn, uint256 minStockOut, address to)
    external returns (uint256 stockOut, uint256 deleverDebt);
function redeemPair(uint256 xIn, address dollarFrom, uint256 minStockOut, uint256 minReserveOut, address to)
    external returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);

// ---- keeper (permissionless) ----
function rebalance() external returns (uint256 levBefore, uint256 levAfter);
function accrue() external;
function pokePrice() external;

// ---- account ----
function setOperatorBlocked(bool blocked) external;

// ---- views ----
function state() external view returns (PoolState memory);
function effectiveBand() external view returns (Band memory);
function isOperatorFor(address op, address account) external view returns (bool);
function mintCap() external view returns (uint256);   // min(capacityUsd, RiskConfig.maxMarketValueUsd)
// plus the public getters of every storage variable in §3.2
```

Every amount-taking function reverts `ZeroAmount()` on a zero input and `ZeroAddress()` on a zero
recipient. Every function that pays out checks the caller's minimums and reverts
`Slippage(uint256 out, uint256 min)`.

Inbound bStock and reserve transfers use `safeTransferFrom` followed by a balance-delta check;
a mismatch reverts `TransferAmountMismatch()` (fee-on-transfer tokens are not supported).

#### `initialize`
Only callable once, only by the registry passed in `p.registry` and only when `msg.sender == p.registry`
(`NotRegistry()`). The implementation contract sets an `initialized` flag in its constructor so the
implementation itself can never be initialized. Validates `initialNav` in `[1e16, 1e22]` (`BadParam()`), stores
everything in §3.2, computes `band` from `tier`, sets `binder = p.binder`.

#### `bind`
`msg.sender == binder` (`NotBinder()`), `!bound` (`AlreadyBound()`). If `!leverageOpen`,
`leverageMinter_ != address(0)` (`ZeroAddress()`). If `leverageOpen`, `leverageMinter_` must be
`address(0)` (`BadParam()`). Stores both, sets `bound = true`, emits `Bound`.

The Flap launcher binds the MarketVault as both leverage minter and operator. MORE's own app may
create `leverageOpen` markets where users hold xSTOCK directly.

#### `seed` (opening)
Order of checks:
1. `msg.sender == binder`, `bound`, `!seeded`.
2. `!registry.mintsPaused(address(this))` (`MintsPaused()`).
3. `P = _guardedPrice(mintMaxAge)` (the first read; it sets `lastGoodPrice`).
4. `leverageStock > 0`; `dollarStock == leverageStock * (band.target - WAD) / WAD` exactly (round down)
   (`BadOpeningRatio()`). The creation band is used here, not the effective band.
5. `leverageStock * P / WAD >= MIN_SEED_USD` (`SeedTooSmall()`).
6. `(leverageStock + dollarStock) * P / WAD <= mintCap()` (`CapacityExceeded()`).

Effects: pull `leverageStock + dollarStock` bStock from `msg.sender`; `collateral = leverageStock + dollarStock`;
`xOut = leverageStock * P / initialNav` (down); `sOut = dollarStock * P / WAD` (down); mint `xOut` to
`xTo`, `sOut` to `sTo`; `seeded = true`; `binder = address(0)`; `lastAccrual = now`; record the price
as `lastGoodPrice` (§2); update the funding rate (§3.5). Emits `Seeded`. No fee is charged here (the
launch fee belongs to the launcher).

Dead shares: in a `leverageOpen` market, `DEAD_SHARES` of `xOut` are minted to `DEAD` instead of `xTo`,
and every later redeem requires `X >= DEAD_SHARES` afterwards, so `X` never returns to 0 and no one can
inflate the share price of a nearly empty market. Flap markets (`leverageOpen = false`) do not need
this: the NVDA2X in the LP-burned Flap pool always stays outstanding, so `X > 0`, and their xSTOCK
must all sit in the vault (SPEC-FLAP §14).

The opening rule is in bStock units because both sides escrow the same bStock: the ratio
`dollarStock / leverageStock = target - 1` holds at every price.

#### `mintDollar` / `mintDollarAndStake`
1. not paused; `P = _guardedPrice(mintMaxAge)`; `seeded` (`NotSeeded()`); `X > 0` (`MarketClosed()`); `_accrue()`.
2. `V_before >= S` (`Undercollateralized()`).
3. `sOut = stockIn * P / WAD` (down), then `sOut -= ceil(sOut * dollarMintFeeBps / BPS)` (default fee
   10 bps, at most 100; the fee stays in the pool); `sOut >= minOut`.
4. After-state: `C' = C + stockIn`, `S' = S + sOut`. Require `V'(down) <= mintCap()` and
   `L'(up) <= effBand.sell` (`LeverageTooHigh()`).
5. Pull `stockIn`, `collateral += stockIn`.
6. `mintDollar`: mint `sOut` to `to`. `mintDollarAndStake`: mint `sOut` to the StabilityPool and call
   `stabilityPool.creditDeposit(account, sOut)`.
7. Update the funding rate. Emit `DollarMinted` (`sOut` is net; the fee is `stockIn * P / WAD - sOut`).

sUSD mint fee (review finding 20, 2026-12-10): the whole `stockIn` enters `collateral` while only the
net `sOut` is minted, so the fee becomes xSTOCK equity (NAV rises by `fee / X`); nothing goes to MORE
or the StabilityPool. It is not split and needs no transfer. Staking (`mintDollarAndStake`'s stake,
`deposit`) and unstaking are free. The fee prices the oracle-latency risk of a mint at a price that is
about to step down (below).

#### `redeemDollar` / `redeemDollarFor`
`redeemDollarFor` requires `isOperatorFor(msg.sender, account)` (`NotOperator()`) and pays only to
`account`. `redeemDollar` burns from and acts for `msg.sender`.

1. `(P, age) = _guardedPrice(redeemMaxAge)`; `_accrue()`.
2. `payUsd = sIn` if `V(down) >= S`, else `sIn * V(down) / S` (down). Then
   `payUsd -= ceil(payUsd * dollarRedeemFeeBps / BPS)` (default fee 10 bps; the fee stays in the pool).
3. Reserve first: `reserveOut = min(payUsd, u) / reserveScale` (down); `rest = payUsd - reserveOut * reserveScale`.
4. `P_eff = P` if `age <= mintMaxAge`, else `P * (BPS + staleSpreadBps(age)) / BPS` (round up; §2).
   `stockOut = rest * WAD / P_eff` (down). Require `stockOut <= collateral` (always true when `CR >= 1`;
   in a haircut `payUsd <= V` keeps it true).
5. Burn `sIn` from the account (`DollarToken.burn`), `reserveBalance -= reserveOut`,
   `collateral -= stockOut`, transfer out, update the rate, emit `DollarRedeemed`.

Paying from the reserve leaves `L` unchanged; paying in bStock lowers it. No leverage gate is needed.

The fees and the spread exist because sUSD mints and redeems price at the oracle with no leverage gate
on the redeem. Without them, a holder could redeem at yesterday's close before a known gap up (example:
a full 2x market, `V = $250,000`, `S = E = $125,000`, `P = 130`; the stock gaps +8% while the feed is
stale; redeeming all sUSD at 130 takes 961.54 bStock instead of 890.31, and NVDA2X holders lose
$10,000), or mint at a price about to step down and redeem after it. The mint and redeem fees bound
that round trip: minting `q` bStock at the stale `P_s` and redeeming after the feed steps to `P_n`
returns `q · P_s · (1 − f_mint)(1 − f_redeem) / P_n` bStock (fresh price, no reserve), so it loses
unless the feed steps down by more than `1 − (1 − f_mint)(1 − f_redeem)` = **19.99 bps** at the
defaults (10 bps with a free mint, before 2026-12-10). Above that the trader keeps about
`step − f_mint − f_redeem`, taken from xSTOCK holders. The spread grows with the price's age. Gaps
larger than the fees and the spread still move value; §12 states it.

#### `retireDollar`
Burns `sIn` of the caller's sUSD with no payout (`S` falls, `E` rises). Used by the MarketVault to
top up backing from the cushion when `CR < 1`. `_accrue()` first. Emits `DollarRetired`.

#### `donateCollateral`
Pulls `stockIn` bStock from the caller (balance-delta check) and adds it to `collateral`; mints
nothing and needs no price. `V` and `E` rise, `L` falls. Used by the MarketVault's `cover()` to put the
cushion's pending bStock into the market when `CR < 1` (SPEC-FLAP §7.7). `_accrue()` first. Emits
`CollateralDonated(from, stockIn)`.

#### `mintLeverage`
Access: `leverageOpen || msg.sender == leverageMinter` (`NotLeverageMinter()`).
1. not paused; `P = _guardedPrice(mintMaxAge)`; `seeded`; `X > 0` (`MarketClosed()`: a fully exited
   market stays closed); `_accrue()`.
2. `E(down) > 0` and `V(down) >= S` (`Undercollateralized()`).
3. Fee (§3.6): `fee = ceil(stockIn * (mintStakerBps + mintTreasuryBps) / BPS)`; `net = stockIn - fee`.
4. `netUsd = net * P / WAD` (down).
   `xOut = netUsd * X / E(up)` (down). Require `xOut >= minXOut`, `xOut > 0`.
5. After-state: `C' = C + net`. Require `V'(down) <= mintCap()` and `L'(down) >= effBand.buy`
   (`LeverageTooLow()`).
6. Pull `stockIn`; `collateral += net`; pay the fee (§3.6); mint `xOut` to `to`; update rate; emit
   `LeverageMinted`.

The buy-line gate means the leverage side can only grow while the dollar side supports it. At
open (2x, `S = E`) the leverage side can add 17.6% of its equity before reaching 1.85x (§11.6).

#### `redeemLeverage`
Access as `mintLeverage`. Burns `xIn` from `msg.sender` (the vault in Flap markets).
1. `P = _guardedPrice(mintMaxAge)`; `_accrue()`. In a `leverageOpen` market, `X - xIn >= DEAD_SHARES`.
2. `E(down) > 0` (`NoEquity()`). `L_before = L(up)`.
3. Gross value `g = xIn * E(down) / X` (down).
4. Delever amount: `L_lim = max(L_before, effBand.sell)`;
   `D = LeverageMath.redeemDeleverDebt(exp, E, g, L_lim)` (§10).
5. `D_sp = min(D, stabilityPool.availableForOffset())`.
   `spStock = ceil(D_sp * WAD * BPS / (P * (BPS - spDiscountBps)))`.
6. Redeemer's bStock before fee: `q = (g + D_sp) * WAD / P - spStock` (first term rounded down).
   Revert `InsufficientStock()` if `q + spStock > collateral` (unreachable while `L >= 1`).
7. Fee: `fee = ceil(q * (redeemStakerBps + redeemTreasuryBps) / BPS)`; `stockOut = q - fee`;
   require `stockOut >= minStockOut`.
8. Effects: burn `xIn`; `collateral -= q + spStock`; if `D_sp > 0`: transfer `spStock` to the SP,
   `stabilityPool.offset(D_sp, spStock)`, `dollarToken.burn(stabilityPool, D_sp)`; pay the fee (§3.6);
   transfer `stockOut` to `to`.
9. Post check: `L_after(down) <= L_lim + LEV_TOLERANCE`, else revert
   `DeleverLiquidityShort(uint256 needed, uint256 available)`. This fires only when the SP cannot
   absorb `D`. The user can redeem less, wait for SP deposits, or use `redeemPair`.
10. Update rate; emit `LeverageRedeemed`.

The redeemer pays the stability-pool discount on the debt retired for them, so remaining xSTOCK
holders keep their NAV. A redeem that keeps `L` at or under the sell line costs no discount.

#### `redeemPair`
Access as `mintLeverage`. Needs no price.
1. `X > 0`, `xIn <= X` (in a `leverageOpen` market, `X - xIn >= DEAD_SHARES`); `_accrue()`.
2. `sIn = ceil(xIn * S / X)`; `stockOut = xIn * C / X` (down); `reserveOut = xIn * U / X` (down).
3. sUSD source: if `dollarFrom != msg.sender`, require `isOperatorFor(msg.sender, dollarFrom)` and
   `to == dollarFrom` (`NotOperator()`, `BadRecipient()`).
4. Fee on the bStock part only:
   `pairFeeBps = (redeemStakerBps + redeemTreasuryBps) * WAD / effBand.target` (down);
   `fee = ceil(stockOut * pairFeeBps / BPS)`. The xSTOCK share of a pair payout is about `1 / L`,
   so this charges the redeem fee on the xSTOCK share without a price.
5. Burn `xIn` from `msg.sender` and `sIn` from `dollarFrom`; `collateral -= stockOut`;
   `reserveBalance -= reserveOut`; pay the fee (§3.6); transfer `stockOut - fee` and `reserveOut` to `to`.
6. Read the price with no age limit through `OracleLib.tryRead` and update the rate on success; keep
   the old rate on failure. Emit `PairRedeemed`.

`L`, `NAV` and `CR` are unchanged up to rounding, which favours the pool.

#### `rebalance`
Permissionless. Steps:
1. `P = _guardedPrice(mintMaxAge)`; `_accrue()`; `E(down) > 0` (`NoEquity()`).
2. `L_before = L(down)`, `T = effBand.target`. Zone from `L_before`; revert `InBand()` if in band.
3. **Sell zone** (`L_before > sell`):
   - SP route: `y = LeverageMath.sellSizeSp(exp, E, T, spDiscountBps)`; `D = y * (BPS - spDiscountBps) / BPS` (down);
     `D = min(D, stabilityPool.availableForOffset())`;
     `spStock = D * WAD * BPS / (P * (BPS - spDiscountBps))` (down, the SP receives at most fair).
     If `D > 0`: `collateral -= spStock`, transfer `spStock` to the SP, `stabilityPool.offset(D, spStock)`,
     `dollarToken.burn(stabilityPool, D)`.
   - DEX route, only if after the SP route `L(down) > T + LEV_TOLERANCE`, `dexRouter != 0`,
     `reserveAsset != 0` and `block.timestamp >= lastDexTime + dexCooldown`:
     `yUsd = min(exp - T * E / WAD, maxDexChunkUsd)`; `stockIn = yUsd * WAD / P` (down);
     `minOut = ceil(stockIn * P / WAD * (BPS - maxSlippageBps) / BPS / reserveScale)`;
     swap `stockIn` bStock for `reserveAsset` (§3.8); `collateral -= stockIn`; `reserveBalance += out`;
     `lastDexTime = now`.
4. **Buy zone** (`L_before < buy`): requires `reserveBalance > 0`, `dexRouter != 0` and the cooldown;
   otherwise revert `NoRebalanceRoute()`.
   `yUsd = min(T * E / WAD - exp, u, maxDexChunkUsd)`; `reserveIn = yUsd / reserveScale` (down);
   `minOut = ceil(reserveIn * reserveScale * WAD / P * (BPS - maxSlippageBps) / BPS)`;
   swap `reserveIn` for bStock; `reserveBalance -= reserveIn`; `collateral += out`; `lastDexTime = now`.
5. If neither route moved anything, revert `NoRebalanceRoute()`.
6. Update rate; emit `Rebalanced`. Return `(L_before, L_after)`.

In the buy zone the pool can only buy back with the reserve that earlier DEX sells created. The
other ways back to the band are sUSD mints (allowed up to the sell line, and paid the highest
funding rate in this zone) and xSTOCK redeems. See §12.

#### `accrue` and `pokePrice`
`accrue()`: `_accrue()`, then `OracleLib.tryRead` (any age), update the rate on success, and run the
`pokePrice` observation (§2). `pokePrice()`: the observation only. Both permissionless, never revert on
a bad price (a failed read is skipped).

#### `setOperatorBlocked`
Stores `operatorBlocked[msg.sender] = blocked`. Emits `OperatorBlocked`. The operator then can no
longer redeem, withdraw or claim for this account in the pool or its StabilityPool.

`isOperatorFor(op, account) = op != address(0) && op == operator && !operatorBlocked[account]`.

### 3.5 Funding

The leverage side pays the dollar side a floating rate on `S`, by minting new sUSD (which lowers `E`).

```
_accrue():
    dt = block.timestamp - lastAccrual
    if dt == 0: return
    lastAccrual = block.timestamp
    if fundingRate == 0 or S == 0 or stabilityPool.totalDeposits() == 0: return
    amount   = S * fundingRate * dt / (WAD * YEAR)            (round down; YEAR = 365 days)
    (ok, P)  = OracleLib.tryRead(cfg, stock)                  (any age)
    if ok:
        if V(down at P) <= S: fundingRate = 0; return         (no equity to pay from: mint nothing)
        amount = min(amount, E(down at P))                    (never pay more than the equity)
    toTreas  = amount * fundingTreasuryBps / BPS              (round down; default 1000 = 10%)
    toStake  = amount - toTreas                               (default 90%)
    mint toStake to the StabilityPool; stabilityPool.notifyReward(toStake)   (skip if 0)
    mint toTreas to treasury.feeRecipient()                                  (skip if 0)
    emit FundingAccrued(dt, fundingRate, amount, toStake, toTreas)
```

The rate for the interval is the one stored at the previous state change. Accrual does not need a
price, but uses one of any age when it can read it: after a crash with no transaction in between, a
market with `E <= 0` stops minting funding instead of diluting unstaked sUSD holders. When nobody is
staked, no funding is charged for that interval. The StabilityPool calls `accrue()` before any deposit
or withdrawal (§4.4), so each interval's funding goes to the stakers who were staked during it.

**Rate curve** (`LeverageMath.fundingRate`), points from `Treasury` (`atBuy` 15%, `atTarget` 8%,
`atSell` 2% per year), positions from the effective band:

```
L <= buy            : atBuy
buy < L <= target   : atBuy - (atBuy - atTarget) * (L - buy) / (target - buy)
L > target          : max(0, atTarget - (atTarget - atSell) * (L - target) / (sell - target))
L = max (E <= 0)    : 0
```

The last segment continues past the sell line until it reaches 0 (2.1333x for the 2x tier,
1.6333x for the 1.5x tier). Result is always within `[0, atBuy]`. The divisions round down.

**Rate update** (`_updateRate(P)`): `fundingRate = fundingRate(L(down) of the post-operation state at P)`;
emit `FundingRateUpdated(L, rate)` when it changes.

### 3.6 Fees on xSTOCK mint and redeem (`_payFees`)

All fees are taken in bStock (no price conversion):

```
stakerPart   = fee * stakerBps / (stakerBps + treasuryBps)        (round down)
treasuryPart = fee - stakerPart
if stabilityPool.totalDeposits() == 0: treasuryPart += stakerPart; stakerPart = 0
if stakerPart > 0: transfer stakerPart to the SP; stabilityPool.notifyStockFee(stakerPart)
transfer treasuryPart to treasury.feeRecipient()
emit FeesPaid(stakerPart, treasuryPart)
```

`notifyStockFee(q)` is a bStock gain for stakers, streamed over `REWARD_PERIOD` (§4.4) so that a
deposit placed around a large mint or redeem cannot take it. Fees never enter `collateral`.

### 3.7 Valuation and rounding helpers

| Helper | Formula | Rounding |
|---|---|---|
| `exp(down)` | `C * P / WAD` | down |
| `exp(up)` | `ceil(C * P / WAD)` | up |
| `V(down)`, `V(up)` | `exp(·) + U * reserveScale` | as named |
| `E(down)` | `int256(V(down)) - int256(S)` | down |
| `E(up)` | `int256(V(up)) - int256(S)` | up |
| `L(down)` | `exp(down) * WAD / E(up)` | down (used for lower-limit checks, zone, rate) |
| `L(up)` | `ceil(exp(up) * WAD / E(down))` | up (used for upper-limit checks) |

Rule: every amount paid out rounds down, every amount pulled in or burned from a user rounds up,
and every limit check uses the conservative side.

### 3.8 DEX swap (`_swap`)

```
safeApproveWithRetry(tokenIn, dexRouter, amountIn)
balBefore = balanceOf(tokenOut)
if dexKind == 0 (PancakeSwap V2):
    path = dexMid == 0 ? [tokenIn, tokenOut] : [tokenIn, dexMid, tokenOut]
    IPancakeRouter02(dexRouter).swapExactTokensForTokens(amountIn, minOut, path, address(this), block.timestamp)
else (PancakeSwap V3 SmartRouter):
    path = dexMid == 0 ? abi.encodePacked(tokenIn, dexFee1, tokenOut)
                       : abi.encodePacked(tokenIn, dexFee1, dexMid, dexFee2, tokenOut)   (fees reversed for the buy side)
    ISmartRouter(dexRouter).exactInput(ExactInputParams(path, address(this), amountIn, minOut))
out = balanceOf(tokenOut) - balBefore;  require out >= minOut (DexOutputLow())
safeApprove(tokenIn, dexRouter, 0)
```

Mainnet NVDAB uses V3 (`dexKind = 1`, NVDAB-2500-USDT, the 0.25% pool), because the V2 pairs are
nearly empty (header).

The minimum is oracle-bounded (§3.4, `rebalance`), and one call moves at most one chunk of
`maxDexChunkUsd`. Consecutive DEX chunks are spaced by `dexCooldown`.

### 3.9 Events

```solidity
event Bound(address leverageMinter, address operator);
event Seeded(address indexed binder, uint256 leverageStock, uint256 dollarStock, uint256 price,
             uint256 xOut, uint256 sOut, address xTo, address sTo);
event DollarMinted(address indexed payer, address indexed to, uint256 stockIn, uint256 sOut, uint256 price, bool staked);
event DollarRedeemed(address indexed account, address indexed to, uint256 sIn, uint256 stockOut,
                     uint256 reserveOut, uint256 price);
event DollarRetired(address indexed account, uint256 amount);
event LeverageMinted(address indexed caller, address indexed to, uint256 stockIn, uint256 fee, uint256 xOut, uint256 price);
event LeverageRedeemed(address indexed caller, address indexed to, uint256 xIn, uint256 grossUsd,
                       uint256 deleverDebt, uint256 spStock, uint256 stockOut, uint256 fee, uint256 price);
event PairRedeemed(address indexed caller, address indexed dollarFrom, address indexed to, uint256 xIn,
                   uint256 sIn, uint256 stockOut, uint256 reserveOut, uint256 fee);
event Rebalanced(Zone zone, uint256 price, uint256 spDebtBurned, uint256 spStock, uint256 dexAmountIn,
                 uint256 dexAmountOut, uint256 levBefore, uint256 levAfter);
event FundingAccrued(uint256 dt, uint256 rate, uint256 amount, uint256 toStakers, uint256 toTreasury);
event FundingRateUpdated(uint256 leverage, uint256 rate);
event FeesPaid(uint256 stakerStock, uint256 treasuryStock);
event OperatorBlocked(address indexed account, bool blocked);
event CollateralDonated(address indexed from, uint256 stockIn);
event PriceJumpSeen(uint256 lastGoodPrice, uint256 jumpPrice, uint256 lastMultiplier, uint256 multiplier);
event PriceAccepted(uint256 price, uint256 multiplier);
```

### 3.10 Errors

```solidity
error NotRegistry(); error NotBinder(); error AlreadyBound(); error NotBound(); error AlreadySeeded();
error NotSeeded(); error NotLeverageMinter(); error NotOperator(); error BadRecipient(); error BadParam();
error ZeroAmount(); error ZeroAddress(); error MintsPaused();
error BadPrice(); error StalePrice(uint256 age, uint256 maxAge); error PriceJump(); error MarketClosed();
error BadOpeningRatio(); error SeedTooSmall(); error CapacityExceeded();
error Undercollateralized(); error NoEquity(); error LeverageTooHigh(); error LeverageTooLow();
error DeleverLiquidityShort(uint256 needed, uint256 available); error InsufficientStock();
error InBand(); error NoRebalanceRoute(); error DexOutputLow();
error Slippage(uint256 out, uint256 min); error TransferAmountMismatch();
```

### 3.11 Access control summary

| Function | Allowed caller |
|---|---|
| `initialize` | the registry, once |
| `bind`, `seed` | `binder` (the market creator), once each; `seed` clears `binder` |
| `mintLeverage`, `redeemLeverage`, `redeemPair` | `leverageMinter`, or anyone if `leverageOpen` |
| `redeemDollarFor` | `operator`, for accounts that have not blocked it; proceeds only to the account |
| everything else | anyone |

There is no owner and no admin function. The mint pause is read from the registry. Changes to
stock settings and fees reach a live market only through `RiskConfig` and `Treasury`, within the
bounds of §7 and §8.

### 3.12 Invariants (each becomes a Foundry invariant or unit test)

1. `IERC20(stock).balanceOf(pool) >= collateral` and `IERC20(reserveAsset).balanceOf(pool) >= reserveBalance`.
2. `S == dollarToken.totalSupply()` and `X == leverageToken.totalSupply()`; only the pool changes them.
3. `mintLeverage`, `redeemLeverage` and `redeemPair` never lower NAV for remaining holders
   (`NAV_after >= NAV_before - 1 wei` at the same price, excluding funding accrued in the same call).
4. `mintDollar` never leaves `L(up) > effBand.sell`; `mintLeverage` never leaves `L(down) < effBand.buy`.
5. `redeemLeverage` never leaves `L > max(L_before, effBand.sell) + LEV_TOLERANCE`.
6. `redeemPair` leaves `L`, `NAV` and `CR` unchanged within rounding that favours the pool.
7. A rebalance in the sell zone never takes `L` below `target - LEV_TOLERANCE`; in the buy zone
   never above `target + LEV_TOLERANCE` (with zero slippage).
8. No pause, no setting and no role can block `redeemDollar`, `redeemLeverage` (except for
   `DeleverLiquidityShort`), `redeemPair`, `retireDollar`, or any StabilityPool withdrawal or claim.
9. `seed` runs at most once, and only before any other mint.
10. Funding never mints when the StabilityPool has no deposits or when `V <= S` at a readable price;
    `toStake + toTreas == amount`; `amount <= E`.
11. No guarded operation succeeds at a price that moved more than `maxStepBps` from `lastGoodPrice`
    within `stepWindow`, or after a `uiMultiplier` change, until the new level has held `confirmDelay`.
12. An sUSD redeem at a price older than `mintMaxAge` never pays more bStock than `rest / P_eff`.
13. In a `leverageOpen` market `X >= DEAD_SHARES` after seed; no mint succeeds when `X == 0`.
14. `donateCollateral` raises `collateral` by exactly `stockIn` and changes no supply.

---

## 4. StabilityPool

### 4.1 Purpose

Holds staked sUSD for one market. Stakers earn four things pro rata to their compounded deposit:
sUSD rewards (90% of funding, and the tax share the MarketVault adds), bStock fees (0.3% of xSTOCK
mint and redeem), bStock bought at a discount when the pool delevers, and, only as a fallback, the
market's quote token (the MarketVault's tax share when it cannot convert, SPEC-FLAP §7.6). In a
sell-zone offset the pool burns staked sUSD and hands the SP bStock worth `1 / (1 - discount)` times
as much.

Commitment rules (so that liquidity and rewards are not taken just in time):
- every deposit, withdrawal and claim calls `ILeveragePool(pool).accrue()` first, so funding for an
  interval goes only to those staked during it;
- sUSD rewards, bStock fees and extra rewards are **streamed** over `REWARD_PERIOD = 3 days` instead of
  being added at once; offsets (delever gains) are paid at once, because they are compensation for the
  risk borne at that moment;
- an optional withdrawal delay (`RiskConfig.spWithdrawDelay`, default 0, maximum 1 day) can make staked
  liquidity reliable for rebalances. With the default 0 the StabilityPool route is best-effort
  (MECHANISM §9).

Accounting is a product-sum scheme (as in Liquity): no loop over depositors.
Inherits Solady `ReentrancyGuardTransient`. Non-upgradeable clone.

### 4.2 Storage

| Name | Type | Meaning |
|---|---|---|
| `pool` | `address` | its LeveragePool (set in `initialize`) |
| `dollarToken` | `IERC20` | sUSD |
| `stock` | `IERC20` | bStock |
| `totalDeposits` | `uint256` | sum of compounded deposits, exact |
| `P` | `uint256` | running product, starts at `P_PRECISION = 1e36` |
| `currentScale` | `uint128` | incremented when `P` is rescaled |
| `extraToken` | `IERC20` | the market's fallback reward token (WBNB or the ERC-20 quote), or `address(0)`; set in `initialize` |
| `stockSum` | `mapping(uint128 scale => uint256)` | cumulative bStock gain per unit (B) |
| `rewardSum` | `mapping(uint128 scale => uint256)` | cumulative sUSD reward per unit (G) |
| `extraSum` | `mapping(uint128 scale => uint256)` | cumulative extra-token reward per unit |
| `stockError`, `rewardError`, `extraError` | `uint256` | division remainders carried to the next update |
| `streams` | `Stream[3]` (0 sUSD, 1 bStock fee, 2 extra) | `{rate, periodFinish, lastUpdate, queued}` per asset |
| `deposits` | `mapping(address => Deposit)` | per account |
| `withdrawRequests` | `mapping(address => Request)` | `{amount, readyAt}`; used only when `spWithdrawDelay > 0` |

```solidity
struct Deposit {
    uint256 amount;        // deposit at the last snapshot
    uint256 P;             // snapshot of P
    uint128 scale;         // snapshot of currentScale
    uint256 stockSum;      // snapshot of stockSum[scale]
    uint256 rewardSum;     // snapshot of rewardSum[scale]
    uint256 extraSum;      // snapshot of extraSum[scale]
    uint256 pendingStock;  // settled bStock gains not yet claimed
    uint256 pendingReward; // settled sUSD rewards not yet claimed
    uint256 pendingExtra;  // settled extra-token rewards not yet claimed
}
```

Constants: `P_PRECISION = 1e36`, `SCALE_FACTOR = 1e9`, `MIN_TOTAL = 1e18` (one sUSD stays after any
offset), `MAX_SCALE_SPAN = 4`, `REWARD_PERIOD = 3 days`.

### 4.3 External functions

```solidity
function initialize(address pool_, address dollarToken_, address stock_, address extraToken_) external; // registry only, once

function deposit(uint256 amount) external;                              // pulls from msg.sender
function depositFor(address account, uint256 amount) external;          // pulls from msg.sender, credits account
function creditDeposit(address account, uint256 amount) external;        // pool only; sUSD already minted to the SP
function moveDeposit(address to, uint256 amount) external;               // moves part of msg.sender's position to `to`
function requestWithdraw(uint256 amount) external;                       // only when spWithdrawDelay > 0
function withdraw(uint256 amount, address to) external returns (uint256 withdrawn);   // amount = type(uint256).max for all
function withdrawFor(address account, uint256 amount) external returns (uint256 withdrawn); // operator; pays account
function claim(address to) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut);
function claimFor(address account) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut); // operator; pays account

function addReward(uint256 amount) external;            // anyone; pulls sUSD from msg.sender; streamed
function addExtraReward(uint256 amount) external;       // anyone; pulls extraToken from msg.sender; streamed
function notifyReward(uint256 amount) external;         // pool only; sUSD already minted to the SP; streamed
function notifyStockFee(uint256 amount) external;       // pool only; bStock already sent to the SP; streamed
function offset(uint256 debtToBurn, uint256 stockAdded) external;   // pool only; debtToBurn > 0; immediate

// views
function depositOf(address account) external view returns (uint256);          // compounded
function pendingOf(address account) external view returns (uint256 stock, uint256 reward, uint256 extra); // settled + unsettled, incl. released stream
function availableForOffset() external view returns (uint256);                 // totalDeposits > MIN_TOTAL ? totalDeposits - MIN_TOTAL : 0
```

Operator checks call `ILeveragePool(pool).isOperatorFor(msg.sender, account)` (`NotOperator()`).

Reentrancy: `deposit`, `depositFor`, `moveDeposit`, `requestWithdraw`, `withdraw`, `withdrawFor`,
`claim` and `claimFor` first call `ILeveragePool(pool).accrue()` and only then enter their
`nonReentrant` body. `creditDeposit`, `notifyReward`, `notifyStockFee` and `offset` are pool-only and
are **not** `nonReentrant` (the pool is itself `nonReentrant`), so `accrue()` → `notifyReward` from
inside a deposit works. `creditDeposit` does not call `accrue()` (the pool has just accrued).

### 4.4 Maths

**Settle** an account (`_settle(a)`), run at the start of every deposit, withdraw and claim:

```
d = deposits[a]
if d.amount == 0: snapshot and return
span = currentScale - d.scale
compounded = span > MAX_SCALE_SPAN ? 0 : d.amount * P / d.P / SCALE_FACTOR**span          (down)
gainStock  = sum over k = d.scale .. min(currentScale, d.scale + MAX_SCALE_SPAN):
               d.amount * (stockSum[k] - (k == d.scale ? d.stockSum : 0)) / (d.P * SCALE_FACTOR**(k - d.scale))   (each term down)
gainReward = same with rewardSum and d.rewardSum
d.pendingStock  += gainStock
d.pendingReward += gainReward
d.amount = compounded; d.P = P; d.scale = currentScale;
d.stockSum = stockSum[currentScale]; d.rewardSum = rewardSum[currentScale]
```

Use `FixedPointMathLib.fullMulDiv` for every product so `amount * sum` cannot overflow.

**Offset** (`offset(D, Q)`, pool only). The pool has already transferred `Q` bStock to the SP and
will burn `D` sUSD from the SP right after this call.

```
T = totalDeposits
require T > 0 (NoDeposits)
require D <= availableForOffset() (OffsetTooLarge)
// bStock gain per unit, with error carry
num = Q * P + stockError
delta = num / T;  stockError = num - delta * T
stockSum[currentScale] += delta
// product update
if D > 0:
    newP = P * (T - D) / T                     (down)
    while newP < P_PRECISION / SCALE_FACTOR: newP *= SCALE_FACTOR; currentScale += 1
    P = newP
    totalDeposits = T - D
emit Offset(D, Q, P, currentScale)
```

The gain is recorded with the `P` that applied before the offset. `MIN_TOTAL` keeps `P > 0`, so
no epoch counter is needed.

**Distribute** (internal, used by streams): add `R` of an asset to its sum.

```
require totalDeposits >= DUST_DEPOSITS (else keep R queued)
num = R * P + error[asset]
delta = num / totalDeposits; error[asset] = num - delta * totalDeposits
sum[asset][currentScale] += delta
```

**Streams** (`addReward`, `notifyReward` for sUSD; `notifyStockFee` for bStock; `addExtraReward` for
the extra token). `_release()` runs first in every external function (before `_settle`, before any
change of `totalDeposits`, and before an offset):

```
for each asset s:
    t = min(now, s.periodFinish)
    if t > s.lastUpdate: R = s.rate * (t - s.lastUpdate) / WAD (+ s.queued); Distribute(R) if totalDeposits >= DUST_DEPOSITS, else s.queued = R
    s.lastUpdate = now
add(amount) to stream s:
    _release()
    left = now < s.periodFinish ? s.rate * (s.periodFinish - now) / WAD : 0
    s.rate = (amount + left + s.queued) * WAD / REWARD_PERIOD;  s.queued = 0
    s.periodFinish = now + REWARD_PERIOD
```

A stream credits only deposits present while it runs, so a deposit placed just before a reward and
withdrawn just after earns only the seconds it stayed. Rounding dust stays queued.

`DUST_DEPOSITS` = 1e12 wei (1e-6 sUSD; V2, SPEC-V2 "Creator-funded MORE campaigns"). Below it the
pool counts as having no stakers: offsets round compounded deposits down, so `totalDeposits` can keep
a few wei that no account owns after every real staker has left. Stream amounts (and funding from
`notifyReward`) are then queued instead of credited to those wei.

**Deposit** `amount` for `a`: `_settle(a)`; pull (or, for `creditDeposit`, trust the pool's mint);
`d.amount += amount`; `totalDeposits += amount`.

**Move** `amount` from `msg.sender` to `to` (`moveDeposit`): `_settle(msg.sender)`, `_settle(to)`;
`m = min(amount, d.amount)`; move `m` of the compounded deposit and the same fraction
`m / d.amount` of `pendingStock`, `pendingReward` and `pendingExtra` (the last move takes all);
`totalDeposits` unchanged; never delayed. The MarketLauncher uses it to hand each dollar contributor
their share of the launch position (SPEC-FLAP §4.8): no sUSD leaves the StabilityPool.

**Withdraw** `amount` for `a`: `_settle(a)`; `w = min(amount, d.amount, totalDeposits)`;
`d.amount -= w`; `totalDeposits -= w`; transfer `w` sUSD. Withdrawals are never blocked, including
the step that would take `totalDeposits` below `MIN_TOTAL` (only offsets respect it). If
`spWithdrawDelay > 0` (default 0), `w` is further limited to an earlier `requestWithdraw` whose
`readyAt` has passed; requested sUSD stays staked, earns and bears offsets until withdrawn. The
pool's operator (the MarketVault) withdrawing its own cushion position is never delayed.

**Claim**: `_settle(a)`; pay `pendingStock` in bStock, `pendingReward` in sUSD and `pendingExtra` in
the extra token; zero all three.

Why this is pro rata: during scale `k`, a deposit that entered at `(P_s, s)` holds
`d * P_now / (P_s * 1e9^(k - s))` units of the current total. Its share of a gain `Q` is
`Q * that / T = d * (Q * P_now / T) / (P_s * 1e9^(k - s))`, which is exactly the term summed above.

### 4.5 Events and errors

```solidity
event Deposited(address indexed payer, address indexed account, uint256 amount, uint256 newDeposit);
event Withdrawn(address indexed account, address indexed to, uint256 amount, uint256 newDeposit);
event Claimed(address indexed account, address indexed to, uint256 stock, uint256 reward);
event StreamAdded(uint8 indexed asset, address indexed from, uint256 amount, uint256 rate, uint256 periodFinish);
event Offset(uint256 debtBurned, uint256 stockAdded, uint256 newP, uint128 scale);
event DepositMoved(address indexed from, address indexed to, uint256 amount);
event WithdrawRequested(address indexed account, uint256 amount, uint256 readyAt);

error NotRegistry(); error NotPool(); error NotOperator(); error ZeroAmount(); error ZeroAddress();
error NoDeposits(); error OffsetTooLarge(uint256 requested, uint256 available); error AlreadyInitialized();
error NoExtraToken(); error WithdrawNotReady(uint256 readyAt);
```

### 4.6 Access control

`creditDeposit`, `notifyReward`, `notifyStockFee`, `offset`: pool only. `withdrawFor`, `claimFor`: the
pool's operator, paying only the account. Everything else: anyone, acting for `msg.sender` (deposit
gifts via `depositFor` are allowed). No admin, no pause.

### 4.7 Invariants

1. `sum over accounts of depositOf(a) <= totalDeposits <= dollarToken.balanceOf(SP)`.
2. `dollarToken.balanceOf(SP) >= totalDeposits + sum of reward owed` (owed = pending + unsettled).
3. `stock.balanceOf(SP) >= sum of bStock owed`.
4. After any offset that started with `totalDeposits >= MIN_TOTAL`, `totalDeposits >= MIN_TOTAL`.
5. `P > 0` always; `currentScale` only increases.
6. Two depositors with equal deposits made at the same time always have equal compounded deposits
   and gains (within 1 wei per update).
7. Streamed amounts released never exceed amounts added; `queued + unreleased + released == added` per asset.
8. `moveDeposit` leaves `totalDeposits` and the sum of all accounts' pending gains unchanged.
9. A deposit made and withdrawn within one block earns no funding, streamed reward or streamed fee
   (offset gains, which pay for risk borne, are the only exception).

---

## 5. DollarToken (sUSD) and LeverageToken (xSTOCK)

Both are Solady `ERC20` (18 decimals, EIP-2612 permit), non-upgradeable clones, with storage-based
name and symbol.

```solidity
function initialize(address pool_, string calldata name_, string calldata symbol_) external; // registry only, once
function pool() external view returns (address);
function mint(address to, uint256 amount) external;     // pool only
function burn(address from, uint256 amount) external;   // pool only; no allowance needed
function name() external view returns (string memory);
function symbol() external view returns (string memory);
// standard ERC-20 and permit
```

Errors: `NotPool()`, `NotRegistry()`, `AlreadyInitialized()`. Events: the standard `Transfer` and `Approval`.

Names from the market `label` (validated by the registry: 1 to 16 characters, `A-Z` and `0-9`):

| Token | name | symbol | example (`label = "NVDA2X"`) |
|---|---|---|---|
| sUSD | `string.concat("MORE Dollar ", label)` | `string.concat("sUSD-", label)` | `sUSD-NVDA2X` |
| xSTOCK | `string.concat("MORE Leverage ", label)` | `string.concat("x", label)` | `xNVDA2X` |

Invariant: `totalSupply` changes only through the pool.

---

## 6. MarketRegistry (factory and index)

### 6.1 Purpose

Creates every market (four clones), stores the index the UIs read, holds the mint pause, and
decides who may create markets. One registry for all stocks. Not upgradeable.

### 6.2 Storage

| Name | Type |
|---|---|
| `poolImpl`, `stabilityPoolImpl`, `dollarTokenImpl`, `leverageTokenImpl` | `address immutable` |
| `riskConfig`, `treasury` | `address immutable` |
| `timelock`, `guardian` | `address immutable` (from `MoreAuth`, §9) |
| `pauser` | `address` |
| `markets` | `MarketInfo[]` |
| `marketIndexPlusOne` | `mapping(address => uint256)` for the pool, SP and both tokens |
| `stockMarkets` | `mapping(address stock => address[] pools)` |
| `isCreator` | `mapping(address => bool)` |
| `creatorAuthorities` | `address[]`, at most 4 |
| `globalMintPaused` | `bool` |
| `stockMintPaused` | `mapping(address => bool)` |
| `marketMintPaused` | `mapping(address pool => bool)` |

```solidity
struct MarketParams {
    address stock;
    Tier tier;
    uint256 initialNav;     // WAD
    uint256 capacityUsd;    // WAD; must be > 0 and <= RiskConfig.maxMarketValueUsd(stock)
    bool leverageOpen;
    string label;
    bytes32 salt;
    address extraRewardToken; // StabilityPool fallback reward token (Flap markets: WBNB or the ERC-20 quote); 0 = none
}
struct MarketAddresses { address pool; address stabilityPool; address dollarToken; address leverageToken; }
struct MarketInfo {
    MarketAddresses addrs; address stock; Tier tier; address creator; uint64 createdAt; string label;
}
```

### 6.3 External functions

```solidity
function createMarket(MarketParams calldata p) external returns (MarketAddresses memory m);
function predictMarket(address creator, bytes32 salt) external view returns (MarketAddresses memory);

function setCreator(address account, bool allowed) external;              // timelock
function setCreatorAuthority(address authority, bool allowed) external;   // timelock
function isMarketCreator(address account) external view returns (bool);

function setGlobalMintPaused(bool paused) external;                       // pauser | timelock | guardian
function setStockMintPaused(address stock, bool paused) external;         // pauser | timelock | guardian
function setMarketMintPaused(address pool, bool paused) external;         // pauser | timelock | guardian
function mintsPaused(address pool) external view returns (bool);          // global || stock || market

// resolvers for the UIs (each returns one address)
function marketCount() external view returns (uint256);
function poolAt(uint256 i) external view returns (address);
function stabilityPoolAt(uint256 i) external view returns (address);
function dollarTokenAt(uint256 i) external view returns (address);
function leverageTokenAt(uint256 i) external view returns (address);
function poolOf(address marketContract) external view returns (address);     // pool, SP or token -> pool; 0 if unknown
function stabilityPoolOf(address marketContract) external view returns (address);
function stockMarketCount(address stock) external view returns (uint256);
function stockPoolAt(address stock, uint256 i) external view returns (address);
function marketAt(uint256 i) external view returns (MarketInfo memory);
```

`createMarket`:
1. `isMarketCreator(msg.sender)` (`NotCreator()`): `isCreator[msg.sender]` or any
   `IMarketCreatorAuthority(a).isMarketCreator(msg.sender)` returns true (each call in a
   `try/catch` with a 50,000 gas limit; a revert counts as false).
2. `RiskConfig.isListed(p.stock)` (`StockNotListed()`).
3. `p.capacityUsd > 0 && p.capacityUsd <= maxMarketValueUsd(stock)` (`BadParam()`); `initialNav` in
   `[1e16, 1e22]`; `label` valid (`BadLabel()`); fewer than `MAX_ACTIVE` (16) unsettled pools of the
   stock, whoever created them (`TooManyPools()`; V2, SPEC-V2 section 8 "Slots and the shared cap").
4. Clone four contracts with `LibClone.cloneDeterministic(impl, keccak256(abi.encode(msg.sender, p.salt, kind)))`,
   `kind` = 0 pool, 1 SP, 2 sUSD, 3 xSTOCK. A reused salt reverts in `LibClone` (`DeploymentFailed`).
5. Initialize tokens (`pool` = the pool clone), the SP (with `p.extraRewardToken`), then the pool with
   `binder = msg.sender` and `reserveAsset = RiskConfig.config(stock).reserveAsset`.
6. Index and emit `MarketCreated`. The pool joins the stock's unsettled pools (`activePools`) until
   `settleMarket`; if the creator is the current `closer`, it is recorded as the pool's closer
   (`closerOf`, SPEC-V2 section 9.2).

The creator (for Flap markets, the launcher, inside its `open()`) then calls `bind` and `seed` on
the pool in the same transaction. A market that is never seeded rejects every mint except `seed`;
UIs hide markets where `seeded()` is false.

### 6.4 Interface for creator authorities

```solidity
interface IMarketCreatorAuthority {
    function isMarketCreator(address account) external view returns (bool);
}
```

The Flap MarketLauncherFactory implements it ("is this a launcher I deployed"). MORE's own app can
be added with `setCreator`.

### 6.5 Events and errors

```solidity
event MarketCreated(uint256 indexed index, address indexed stock, address indexed creator, Tier tier,
                    address pool, address stabilityPool, address dollarToken, address leverageToken, string label);
event CreatorSet(address indexed account, bool allowed);
event CreatorAuthoritySet(address indexed authority, bool allowed);
event MintPauseSet(uint8 scope, address indexed target, bool paused);   // scope 0 global, 1 stock, 2 market

error NotCreator(); error StockNotListed(); error BadParam(); error BadLabel(); error UnknownPool();
error TooManyAuthorities();
```

### 6.6 Invariants

1. Every indexed address maps back to its own index; indexes never change or disappear.
2. Delisting a stock or pausing never touches existing markets' redeems, withdrawals or claims.

---

## 7. RiskConfig

### 7.1 Purpose

Per-stock settings: the whitelist for new markets, the feed, price-age limits, the price-jump guard,
the leverage ceiling, value caps, the SP discount, the StabilityPool withdrawal delay and the DEX
route. Live markets read it on every operation. Tightening is immediate for the pauser and the
Guardian (except ceiling cuts, which ramp); loosening needs the 24 h timelock.

### 7.2 Storage

```solidity
struct StockConfig {
    address feed;                // AggregatorV3
    uint8 feedDecimals;          // cached from feed.decimals(), <= 18
    bool uiScaled;               // price = feed price * stock.uiMultiplier() / 1e18
    bool listed;                 // new markets allowed
    uint32 mintMaxAge;           // s; default 120; [30, 600]
    uint32 redeemMaxAge;         // s; default 86_400; [120, 259_200]
    uint16 maxStepBps;           // price-jump guard; default 1_500; [500, 5_000]
    uint32 stepWindow;           // s; default 3_600; [600, 86_400]
    uint32 confirmDelay;         // s; default 900; [300, 7_200]
    uint16 staleSpreadPerHourBps;// sUSD redeem spread; default 50; [0, 200]
    uint16 maxStaleSpreadBps;    // default 500; [0, 1_000]
    uint64 ceilingTarget;        // WAD; default 2.10e18; [1.30e18, 2.10e18]
    uint64 ceilingFrom;          // WAD; effective ceiling when the last cut was set
    uint64 ceilingSetAt;         // timestamp of the last cut
    uint16 spDiscountBps;        // default 100; [50, 300]
    uint32 spWithdrawDelay;      // s; default 0; [0, 86_400]
    uint16 maxSlippageBps;       // default 100; [10, 300]
    uint32 dexCooldown;          // s; default 300; [60, 86_400]
    address reserveAsset;        // copied into new markets only; decimals <= 18
    uint8 dexKind;               // 0 = PancakeSwap V2 router, 1 = PancakeSwap V3 SmartRouter
    address dexRouter;           // on the constructor allowlist; 0 = DEX route off
    address dexMid;              // optional middle hop; 0 = direct
    uint24 dexFee1;              // V3 only: fee of the first hop (stock side)
    uint24 dexFee2;              // V3 only: fee of the second hop, if dexMid != 0
    uint128 maxMarketValueUsd;   // WAD; cap on V for each market
    uint128 maxDexChunkUsd;      // WAD; cap per DEX swap
}
mapping(address => StockConfig) internal _config;
address[] public stocks;
mapping(address => bool) public isRouterAllowed;   // fixed in the constructor
```

**Effective ceiling.** A cut ramps down so a live market is never pushed deep into its sell zone at once:

```
effectiveCeiling(stock) = max(ceilingTarget, ceilingFrom - CEILING_RAMP_PER_DAY * (now - ceilingSetAt) / 1 days)
CEILING_RAMP_PER_DAY = 0.05e18
```

Lowering the ceiling of a 2x market from 2.10 to 1.30 therefore takes 16 days; each day the band
shifts by 0.05, which the market absorbs through ordinary rebalances and funding. Without the ramp, an
instant cut would move a market at `L = 2.0` into a band of (1.05, 1.20, 1.30) and anyone could
`rebalance()` it, selling about $8,097 of bStock to the StabilityPool at a 1% discount on a $10,000
equity market (§11 opening state). Raising the ceiling (timelock) takes effect at once
(`ceilingFrom = ceilingTarget = new value`). `LeverageMath.effectiveBand` uses `effectiveCeiling`.

### 7.3 External functions and who may call them

```solidity
constructor(address timelock, address guardian, address pauser, address[] memory allowedRouters,
            address[] memory initialStocks, StockConfig[] memory cfgs);

function addStock(address stock, StockConfig calldata cfg) external;               // timelock
function setListed(address stock, bool listed) external;                           // true: timelock; false: pauser | timelock | guardian
function setFeed(address stock, address feed, bool uiScaled) external;              // timelock; continuity check
function setPriceAges(address stock, uint32 mintMaxAge, uint32 redeemMaxAge) external; // timelock
function setPriceGuard(address stock, uint16 maxStepBps, uint32 stepWindow, uint32 confirmDelay) external; // timelock
function setStaleSpread(address stock, uint16 perHourBps, uint16 maxBps) external;  // timelock
function setCeiling(address stock, uint64 ceiling) external;                        // lower: pauser | timelock | guardian (ramped); raise: timelock
function setMarketValueCap(address stock, uint128 cap) external;                     // lower: pauser | timelock | guardian; raise: timelock
function setSpDiscount(address stock, uint16 bps) external;                          // timelock
function setSpWithdrawDelay(address stock, uint32 delay) external;                   // timelock
function setDexRoute(address stock, uint8 kind, address router, address mid, uint24 fee1, uint24 fee2,
                     uint16 maxSlippageBps, uint128 maxChunkUsd, uint32 cooldown) external; // timelock; router on the allowlist
function disableDex(address stock) external;                                         // pauser | timelock | guardian
function setReserveAsset(address stock, address asset) external;                     // timelock; new markets only
function setPauser(address pauser) external;                                         // timelock

function config(address stock) external view returns (StockConfig memory);
function effectiveCeiling(address stock) external view returns (uint64);
function isListed(address stock) external view returns (bool);
function maxMarketValueUsd(address stock) external view returns (uint256);
function stockCount() external view returns (uint256);
```

`addStock` and `setFeed` read `decimals()` from the feed and require one successful
`latestRoundData()` with a positive answer. `addStock` requires `IERC20Metadata(stock).decimals() == 18`.
**Feed continuity:** `setFeed` computes the stock's price with the new feed and the new `uiScaled`
flag and requires it within 2% of the price with the old feed and flag at execution (`FeedMismatch()`),
so even a timelocked feed change cannot step the price. `setDexRoute` requires the router on the
allowlist (`RouterNotAllowed()`) and V3 fees in {100, 500, 2500, 10000}. The constructor lists initial
stocks without a timelock wait (deployment only).

Validation errors: `OutOfBounds(bytes32 field)`, `UnknownStock()`, `AlreadyListed()`, `BadFeed()`,
`FeedMismatch()`, `RouterNotAllowed()`, `NotAuthorized()`. Events: `StockAdded(stock, cfg)`,
`StockConfigChanged(stock, bytes32 field, uint256 oldValue, uint256 newValue)`,
`AddressConfigChanged(stock, bytes32 field, address oldValue, address newValue)`, `PauserSet(pauser)`.

Invariants: every stored value is within its bounds; the effective ceiling never exceeds `HARD_CAP`
and never falls faster than `CEILING_RAMP_PER_DAY`; changing `reserveAsset` never changes an existing
market.

Testnet defaults: `dexRouter = address(0)` (no bStock pair exists), `reserveAsset` = Flap's mintable
testnet "USD" `0x190C989D5665a0e404B444b53CAE9AbCfb600157` or `address(0)`. Mainnet NVDAB:
`reserveAsset` = USDT `0x55d398326f99059fF775485246999027B3197955`, `dexKind = 1`, router = SmartRouter
`0x13f4EA83D0bd40E75C8222255bc855a974568Dd4`, `dexMid = 0`, `dexFee1 = 2500` (the NVDAB/USDT 0.25%
pool, about $810,000 of liquidity on 2026-12-10). Start with `maxDexChunkUsd = 5_000e18` and
`maxMarketValueUsd = 250_000e18`, and prefer the SP route. Router allowlist on mainnet: PancakeSwap V2
router and V3 SmartRouter.

---

## 8. Treasury

### 8.1 Purpose

Holds the fee schedule for every market, its fixed maxima, and the address that receives MORE's
fees (the MORE multisig). Fees are sent straight to `feeRecipient`; the Treasury holds no funds.

### 8.2 Storage

```solidity
struct FeeSchedule {
    uint16 mintStakerBps;       // default 30;   range 10–30
    uint16 mintTreasuryBps;     // default 10;   range 5–15
    uint16 redeemStakerBps;     // default 30;   range 10–30
    uint16 redeemTreasuryBps;   // default 10;   range 5–15
    uint16 dollarMintFeeBps;    // default 10;   max 100  (kept by the pool, to xSTOCK NAV; bounds stale-price mints)
    uint16 dollarRedeemFeeBps;  // default 10;   max 50   (kept by the pool; bounds mint-redeem round trips)
    uint16 fundingTreasuryBps;  // default 1000; max 2000 (share of funding to MORE)
    uint16 launchFeeBps;        // default 100;  max 200  (snapshotted by each launcher at creation)
    uint16 taxMoreBps;          // default 0;    max 600  (snapshotted by each MarketVault at open, capped by its tax rate; SPEC-FLAP §7.6)
    uint16 taxStakerBps;        // default 8000
    uint16 taxCushionBps;       // default 2000; taxMore + taxStaker + taxCushion == 10000
    uint64 fundingAtBuy;        // default 0.15e18; max 0.30e18
    uint64 fundingAtTarget;     // default 0.08e18
    uint64 fundingAtSell;       // default 0.02e18; atBuy >= atTarget >= atSell
}
FeeSchedule internal _fees;
address public feeRecipient;
```

### 8.3 External functions

```solidity
constructor(address timelock, address guardian, address feeRecipient_, FeeSchedule memory initial);
function setFees(FeeSchedule calldata f) external;           // timelock; validated against maxima
function setFeeRecipient(address r) external;                // timelock; non-zero
function fees() external view returns (FeeSchedule memory);
function mintFee() external view returns (uint16 stakerBps, uint16 treasuryBps);
function redeemFee() external view returns (uint16 stakerBps, uint16 treasuryBps);
function fundingCurve() external view returns (FundingCurve memory);
```

Events: `FeesSet(FeeSchedule)`, `FeeRecipientSet(address)`. Errors: `FeeTooHigh(bytes32 field)`,
`BadSplit()`, `BadCurve()`, `ZeroAddress()`, `NotAuthorized()`.

Invariants: every field within its maximum; the tax split sums to 10,000; the curve is non-increasing.

---

## 9. Governance (`MoreAuth`, shared base)

`RiskConfig`, `Treasury` and `MarketRegistry` inherit an abstract `MoreAuth`:

```solidity
address public immutable timelock;   // OpenZeppelin TimelockController
address public immutable guardian;   // Flap Guardian
address public pauser;               // MORE multisig

modifier onlyTimelock() {
    if (msg.sender != timelock) revert NotAuthorized();
    _;
}
modifier onlyPauser() {
    if (msg.sender != pauser && msg.sender != timelock && msg.sender != guardian) revert NotAuthorized();
    _;
}
```

Use `if (...) revert Error();` everywhere: `require(bool, CustomError())` needs the via-IR pipeline
in Solidity 0.8.26, and `foundry.toml` has `via_ir = false`.

- The constructor requires `TimelockController(timelock).getMinDelay() >= 1 days`, and that the
  Guardian holds `PROPOSER_ROLE` and `CANCELLER_ROLE` on it.
- Deploy the timelock with `minDelay = 86_400`, proposers = cancellers = [MORE multisig, Flap Guardian],
  executors = `[address(0)]` (anyone executes after the delay), admin = `address(0)` (no one can
  change the roles later).
- The Guardian does **not** bypass the timelock. It can cancel any queued change during the 24 h delay
  (a veto over every MORE setting, including those live Flap vaults read), propose changes itself, and
  use the pauser's tightening powers at once. This keeps the promise that core parameters sit behind a
  24 h timelock, and no single transaction can point a live market at another feed. The core is not a
  Flap contract; Flap's "every permissioned function accepts the Guardian" rule applies to MORE's Flap
  vaults and launchers (SPEC-FLAP §7.13). If Flap requires direct setter power anyway, `onlyTimelock`
  admits the Guardian and MECHANISM §8 says so (SPEC-FLAP §12).
- Guardian addresses: BNB Chain `0x9e27098dcD8844bcc6287a557E0b4D09C86B8a4b`, BSC testnet
  `0x00004d58290854c5E9880F4b5B1993c6Ad8b0000`. The Guardian is immutable; no function can remove it.
- The pauser (and the Guardian) can only pause mints, delist, and tighten (`setCeiling` down, ramped;
  `setMarketValueCap` down; `disableDex`). It can never touch redeems, withdrawals, claims or funds.
- Keepers have no role: `rebalance`, `accrue` and the StabilityPool are permissionless.
- No core contract is upgradeable. Markets are minimal clones without a proxy admin.

Admin function names avoid Flap's forbidden wallet names (`setConfig`, `execute*`, `multicall`,
`setSplit`, `upgradeTo*`); admin functions never appear in a UI.

---

## 10. LeverageMath (external library)

Deployed once and linked (`public` functions), so the pool's bytecode stays small. All inputs and
outputs WAD unless noted; `int256` only for equity.

```solidity
library LeverageMath {
    function bandFor(Tier tier) public pure returns (Band memory);
    function effectiveBand(Band memory b, uint64 ceiling) public pure returns (Band memory);
    function leverage(uint256 expo, int256 equity, bool roundUp) public pure returns (uint256);
    function zoneOf(uint256 lev, Band memory b) public pure returns (Zone);
    function fundingRate(uint256 lev, Band memory b, FundingCurve memory c) public pure returns (uint256);
    function fundingAmount(uint256 supply, uint256 rate, uint256 dt) public pure returns (uint256);
    function sellSizeSp(uint256 expo, uint256 equity, uint256 target, uint256 discBps) public pure returns (uint256 y);
    function redeemDeleverDebt(uint256 expo, uint256 equity, uint256 g, uint256 lLim) public pure returns (uint256 D);
}
```

Formulas:

- `sellSizeSp`: selling `y` USD of bStock to the SP lowers exposure by `y` and equity by `y·δ`
  (`δ = discBps / BPS`). Solving `(expo - y) / (E - y·δ) = T`:
  `y = (expo - T·E) / (1 - T·δ)`, in integers
  `y = (expo - T*E/WAD) * WAD / (WAD - T*discBps/BPS)` (down; 0 if `expo <= T*E/WAD`).
  Requires `T·δ < 1` (true: `T <= 2.1`, `δ <= 3%`).
- `redeemDeleverDebt`: after paying `g` and retiring `D` of sUSD through the SP (redeemer pays the
  discount), exposure falls by `g + D` and equity by `g`. Solving `(expo - g - D) / (E - g) = L_lim`:
  `D = expo - g - L_lim·(E - g)`, in integers
  `k = lLim * (E - g) / WAD` (down, which makes `D` larger, the safe side);
  `D = expo > g + k ? expo - g - k : 0`.
- `fundingAmount = supply * rate * dt / (WAD * 365 days)` using `fullMulDiv`, rounded down.

`OracleLib` (internal library, in the pool) holds §2.

`MarketLens` (periphery, read-only, no storage) computes UI quotes from a pool's public state,
`RiskConfig` and `Treasury`, using the latest price without the age check, and returns the age so
the UI can warn:

```solidity
function quoteMintDollar(address pool, uint256 stockIn) external view
    returns (uint256 sOut, bool allowed, uint256 priceAge, uint256 fee);    // sOut net of the sUSD mint fee; fee in sUSD, last
function quoteRedeemDollar(address pool, uint256 sIn) external view returns (uint256 stockOut, uint256 reserveOut, uint256 priceAge);
function quoteMintLeverage(address pool, uint256 stockIn) external view returns (uint256 xOut, uint256 fee, bool allowed, uint256 priceAge);
function quoteRedeemLeverage(address pool, uint256 xIn) external view
    returns (uint256 stockOut, uint256 fee, uint256 deleverDebt, bool allowed, uint256 priceAge);
function quoteRedeemPair(address pool, uint256 xIn) external view returns (uint256 sIn, uint256 stockOut, uint256 reserveOut, uint256 fee);
function maxMintDollar(address pool) external view returns (uint256 stockIn);     // headroom to the sell line and cap (fee included)
function maxMintLeverage(address pool) external view returns (uint256 stockIn);   // headroom to the buy line and cap
```

`allowed` reports the gate result (leverage, cap, pause, price age, SP liquidity) so the UI can
disable the button instead of letting the transaction revert.

---

## 11. Worked numbers

Unless stated: bStock price `P0 = $100`, `initialNav = $10`, SP discount 1%, fees 0.3% + 0.1%,
funding curve 15% / 8% / 2%, no reserve (`U = 0`), no funding accrued. Values rounded for reading;
the contracts use the integer formulas above.

### 11.1 Opening split

Both sides escrow bStock. Dollar stock = leverage stock × (target − 1).

| | 2x | 1.5x |
|---|---|---|
| Leverage side escrow `A` | 100 bStock ($10,000) | 100 bStock ($10,000) |
| Dollar side escrow `B = A·(T−1)` | 100 bStock ($10,000) | 50 bStock ($5,000) |
| `C` | 200 | 150 |
| `V` | $20,000 | $15,000 |
| `S` (sUSD to the dollar side) | 10,000 | 5,000 |
| `E` | $10,000 | $10,000 |
| `X` (xSTOCK to the leverage minter) | 1,000 | 1,000 |
| `NAV` | $10.00 | $10.00 |
| `L` | 2.000 | 1.500 |
| `CR` | 2.00 | 3.00 |

If the escrows were 100 and 130 bStock at 2x, the matched dollar stock is 100 and 30 bStock is
refunded (launcher side). At 1.5x with 100 and 80, the matched dollar stock is 50 and 30 is refunded.

### 11.2 Price moves without rebalancing

`C` and `S` fixed, `V = C·P`, `E = V − S`.

2x tier (band 1.85 / 2.00 / 2.10):

| Move | P | V | E | NAV | NAV change | L | CR | Zone |
|---|---|---|---|---|---|---|---|---|
| 0 | 100 | 20,000 | 10,000 | 10.00 | 0 | 2.000 | 2.00 | in band |
| +10% | 110 | 22,000 | 12,000 | 12.00 | +20% | 1.833 | 2.20 | buy (< 1.85) |
| −10% | 90 | 18,000 | 8,000 | 8.00 | −20% | 2.250 | 1.80 | sell (> 2.10) |
| −30% | 70 | 14,000 | 4,000 | 4.00 | −60% | 3.500 | 1.40 | sell |

1.5x tier (band 1.35 / 1.50 / 1.60):

| Move | P | V | E | NAV | NAV change | L | CR | Zone |
|---|---|---|---|---|---|---|---|---|
| 0 | 100 | 15,000 | 10,000 | 10.00 | 0 | 1.500 | 3.00 | in band |
| +10% | 110 | 16,500 | 11,500 | 11.50 | +15% | 1.435 | 3.30 | in band |
| −10% | 90 | 13,500 | 8,500 | 8.50 | −15% | 1.588 | 2.70 | in band |
| −30% | 70 | 10,500 | 5,500 | 5.50 | −45% | 1.909 | 2.10 | sell (> 1.60) |

### 11.3 Zone triggers from the opening state

With `p = P / P0` and no flows, `L(p) = T·p / (T·p − (T − 1))`, so the price at which leverage
reaches a line `x` is `p = x·(T − 1) / (T·(x − 1))`.

| Tier | Sell zone starts | Buy zone starts |
|---|---|---|
| 2x | `p < 0.95455` (price −4.55%) | `p > 1.08824` (price +8.82%) |
| 1.5x | `p < 0.88889` (price −11.11%) | `p > 1.28571` (price +28.57%) |

### 11.4 Sell-zone rebalance through the StabilityPool

2x tier, price −10% (`P = 90`, `C = 200`, `S = 10,000`, `E = 8,000`, `L = 2.25`), target 2.00:

```
y  = (18,000 − 2.0 × 8,000) / (1 − 2.0 × 0.01) = 2,000 / 0.98 = 2,040.816 USD
D  = y × 0.99                                  = 2,020.408 sUSD burned from the SP
ΔC = D / (90 × 0.99)                           = 22.6757 bStock to the SP
after: C = 177.3243, S = 7,979.592, E = 7,979.592, L = 2.000, NAV = 7.9796
SP: lost 2,020.41 sUSD, gained 22.6757 bStock worth 2,040.82 (+20.41, +1.01%)
xSTOCK holders paid the 20.41 discount (E 8,000 → 7,979.59)
```

2x tier, price −30% (`P = 70`, `E = 4,000`, `L = 3.5`): `y = 6,000 / 0.98 = 6,122.449`,
`D = 6,061.224`, `ΔC = 87.4636`; after `C = 112.5364`, `S = 3,938.776`, `E = 3,938.776`, `L = 2.000`,
`NAV = 3.9388`. The SP needs at least 6,062.22 sUSD staked (6,061.22 + `MIN_TOTAL`); it has 10,000.

1.5x tier, price −30% (`P = 70`, `C = 150`, `S = 5,000`, `E = 5,500`, `L = 1.909`), target 1.50:
`y = (10,500 − 8,250) / 0.985 = 2,284.264`, `D = 2,261.421`, `ΔC = 32.6323`; after
`C = 117.3677`, `S = 2,738.579`, `E = 5,477.157`, `L = 1.500`.

If the SP is empty, the DEX route sells one chunk instead: for the 2x −10% case,
`yUsd = 18,000 − 16,000 = 2,000` (capped at `maxDexChunkUsd`), `stockIn = 22.222` bStock,
`minOut = 2,000 × 0.99 = 1,980` USDT. Afterwards `U ≈ 1,980–2,000`, `C = 177.778`, `S` unchanged,
`L ≈ 2.00`.

### 11.5 Funding for one day

`amount = S × rate × 86,400 / 31,536,000`; 90% to stakers, 10% to MORE.

Rate by leverage:

| 2x tier L | rate | | 1.5x tier L | rate |
|---|---|---|---|---|
| ≤ 1.85 | 15.00% | | ≤ 1.35 | 15.00% |
| 1.90 | 12.67% | | 1.435 | 11.04% |
| 2.00 | 8.00% | | 1.50 | 8.00% |
| 2.05 | 5.00% | | 1.588 | 2.71% |
| 2.10 | 2.00% | | 1.60 | 2.00% |
| 2.12 | 0.80% | | ≥ 1.6333 | 0 |
| ≥ 2.1333 | 0 | | | |

One day at target:

| | 2x (`S = 10,000`, 8%) | 1.5x (`S = 5,000`, 8%) |
|---|---|---|
| amount | 2.191781 sUSD | 1.095890 sUSD |
| to stakers (90%) | 1.972603 | 0.986301 |
| to MORE (10%) | 0.219178 | 0.109589 |
| `E` after | 9,997.808 | 9,998.904 |
| `NAV` after | 9.997808 | 9.998904 |

In integers (2x): `10_000e18 * 0.08e18 * 86_400 / (1e18 * 31_536_000) = 2_191_780_821_917_808_219`.

### 11.6 Mint and redeem gates at the opening state

| | 2x | 1.5x |
|---|---|---|
| xSTOCK mint headroom (to the buy line): `E_max = S / (buy − 1)` | `10,000 / 0.85 − 10,000 = $1,764.71` | `5,000 / 0.35 − 10,000 = $4,285.71` |
| sUSD mint headroom (to the sell line), no fee: `S_max = (sell − 1) · E` | `1.1 × 10,000 − 10,000 = $1,000` | `0.6 × 10,000 − 5,000 = $1,000` |
| the same with the sUSD mint fee `f` (kept in `E`): bStock value `n = (sell · E − expo) / (1 − sell · f)` | `1,000 / 0.9979 = $1,002.10` (1,001.10 sUSD) | `1,000 / 0.9984 = $1,001.60` (1,000.60 sUSD) |
| xSTOCK redeem without any SP delever (to the sell line): `g = (sell·E − V) / (sell − 1)` | `(21,000 − 20,000) / 1.1 = $909.09` | `(16,000 − 15,000) / 0.6 = $1,666.67` |

### 11.7 xSTOCK mint with fee (2x, opening state)

`stockIn = 10` bStock: `fee = 10 × 0.004 = 0.04` (0.03 to the SP as a bStock gain, 0.01 to MORE),
`net = 9.96`, `netUsd = 996`, `xOut = 996 × 1,000 / 10,000 = 99.6` xSTOCK. After: `C = 209.96`,
`E = 10,996`, `X = 1,099.6`, `NAV = 10.00`, `L = 20,996 / 10,996 = 1.909` (≥ 1.85, allowed).

### 11.8 xSTOCK redeem that needs a delever (2x, opening state)

`xIn = 100`: `g = 100 × 10,000 / 1,000 = $1,000`. A plain redeem would leave
`L = 19,000 / 9,000 = 2.111 > 2.10`. `L_lim = max(2.00, 2.10) = 2.10`.

```
D       = 20,000 − 1,000 − 2.10 × 9,000 = 100 sUSD retired from the SP
spStock = 100 / (100 × 0.99)            = 1.010101 bStock to the SP
q       = (1,000 + 100) / 100 − 1.010101 = 9.989899 bStock
fee     = 9.989899 × 0.004               = 0.039960
stockOut                                 = 9.949939 bStock to the user
after: C = 189.0, S = 9,900, E = 9,000, X = 900, NAV = 10.00, L = 2.100
```

The redeemer paid the $1.01 SP discount on the $100 retired plus the 0.4% fee.

### 11.9 sUSD redeem

At the 2x −10% state (`P = 90`, `CR = 1.8`), `sIn = 1,000`, fresh price: `payUsd = 1,000 − 1 (0.1% fee) = 999`,
`stockOut = 999 / 90 = 11.1`. If the pool held `U = 300` USDT, the user would receive 300 USDT and
`699 / 90 = 7.766667` bStock.

Stale price: the same redeem with the price 5 h 2 min old (`age = 18,120 s`): spread
`(18,120 − 120) × 50 / 3,600 = 250` bps, `P_eff = 90 × 1.025 = 92.25`, `stockOut = 999 / 92.25 = 10.829268`.

Haircut: at `P = 45` (`V = 9,000 < S = 10,000`, `CR = 0.9`), `sIn = 1,000` pays `900 − 0.9 = 899.1 USD = 19.98` bStock.

### 11.10 Pair redeem (2x, opening state)

`xIn = 100` (10% of `X`): `sIn = 1,000` sUSD, `stockOut = 20` bStock. Pair fee rate
`= 40 bps / 2.0 = 20 bps`, so `fee = 0.04` bStock and the user receives 19.96 bStock. No price read.

### 11.11 StabilityPool accounting

Alice deposits 6,000 sUSD, Bob 4,000 (`T = 10,000`, `P = 1e36`). The 2x −10% offset arrives:
`D = 2,020.408`, `Q = 22.675737`.

```
stockSum += Q × P / T                         -> per unit 0.0022675737
P = 1e36 × (10,000 − 2,020.408) / 10,000      = 0.7979592e36
Alice: deposit 6,000 × 0.7979592 = 4,787.755; bStock gain 6,000 × Q / T = 13.605442
Bob:   deposit 4,000 × 0.7979592 = 3,191.837; bStock gain 9.070295
```

Carol then deposits 2,000 (snapshot `P = 0.7979592e36`), so `T = 9,979.592`. A 100 sUSD reward
is streamed over 3 days with no deposit change in between; its releases add up to `rewardSum += 100 × P / T`.

```
Alice: 6,000 × (100 × 0.7979592 / 9,979.592) / 1.0       = 47.9755
Bob:   4,000 × ...                                        = 31.9836
Carol: 2,000 × (100 × 0.7979592 / 9,979.592) / 0.7979592  = 20.0409
sum = 100.0000
```

---

## 12. Design decisions and stated risks

1. **Buy zone.** The pool buys bStock back only with the reserve `U` created by earlier DEX sells.
   Without a reserve, the buy zone is closed by sUSD mints (allowed up to the sell line, paid the
   top funding rate) and xSTOCK redeems; `rebalance` reverts `NoRebalanceRoute`. xSTOCK mints are
   blocked while they would leave `L` below the buy line, so new NVDA2X cannot be minted from the
   vault after a rally of about +8.8% (2x) until the dollar side grows.
2. **xSTOCK redeems delever through the SP at the redeemer's cost**, only for the part that would
   push leverage above `max(L_before, sell)`. If the SP cannot absorb it, the redeem reverts and
   pair exit stays open. Keep most sUSD staked (the dollar side is staked at open, and only stakers
   earn).
3. **Fees are paid in bStock.** Staker shares become SP bStock gains; MORE's share goes to the fee
   recipient. sUSD rewards come from funding and from the MarketVault's tax share.
4. **Oracle risk.** Mints and xSTOCK redeems need a price under 120 s, sUSD redeems under 24 h. If the
   feed stops on weekends for longer, only pair exit, SP withdrawals and claims work until it updates.
   `redeemMaxAge` is configurable up to 72 h. A stale-**low** price (the real price has risen, the feed
   has not) lets sUSD redeemers take more than $1 of bStock per sUSD at the expense of xSTOCK holders;
   a stale-high price short-changes the redeemer. The 0.1% redeem fee and the stale spread (up to 5%
   after 10 h) bound this; a gap larger than the spread still moves value from xSTOCK to redeemers,
   and RiskConfig can lower `redeemMaxAge`. A bad print, a split or a feed swap that moves the price in
   one step is stopped by the price-jump guard (§2) for `confirmDelay`, and `setFeed` must keep the
   price within 2%. **Oracle latency:** a trader who sees a move before the feed shows it can mint or
   redeem at the old price. For sUSD, the 0.1% mint fee and 0.1% redeem fee make a mint-then-redeem
   round trip lose on any feed step up to 19.99 bps (§3.4); larger steps keep about `step − 0.2%`.
   The timelock can raise the sUSD mint fee to 1% (`MAX_DOLLAR_MINT_FEE_BPS`) once the feed's deviation
   threshold is known.
9. **StabilityPool liquidity is best-effort.** Stakers may withdraw at any time (unless the owner sets
   `spWithdrawDelay`), including just before a rebalance. The sell zone then falls back to one DEX chunk
   per cooldown, and xSTOCK redeems that need a delever revert `DeleverLiquidityShort` (pair exit stays
   open). Rewards and fees are streamed and funding is accrued before every deposit change, so staking
   just in time earns nothing.
10. **Ceiling cuts ramp.** The pauser can tighten a stock's ceiling at most 0.05 per day, so a live 2x
    market is never moved into deep sell-zone deleveraging by one transaction. Mint pauses and value-cap
    cuts remain instant (they only block mints).
11. **Empty markets.** A `leverageOpen` market keeps 1,000 wei of dead xSTOCK; a market whose `X` reaches
    0 is closed (`MarketClosed`). Flap markets cannot reach `X = 0` because NVDA2X in the LP-burned pool
    is always outstanding.
5. **Reserve stablecoin is valued at $1** without an oracle.
6. **Unit of the Atlas price** (raw vs `uiMultiplier` units) is unconfirmed; `uiScaled` covers both.
   Internal accounting (`collateral`) ignores any balance change without a transfer.
7. **Funding is charged on all of `S`** but paid only to stakers, so stakers earn more than the
   headline rate when some sUSD is unstaked. When nobody is staked, nothing is charged.
8. **Capacity.** Each market's value is capped at `min(capacityUsd, maxMarketValueUsd)` because
   bStock DEX liquidity is thin.

---

## 13. Hooks used by other MORE contracts

| Hook | Used by | Purpose |
|---|---|---|
| `IMarketCreatorAuthority.isMarketCreator` | MarketLauncherFactory | lets its launchers call `createMarket` |
| `createMarket`, `bind`, `seed` | launcher `open()`, or MORE's own app | create, bind the vault, open with both sides |
| `leverageMinter` | MarketVault | only it mints and redeems xSTOCK in Flap markets |
| `operator` (`redeemDollarFor`, `withdrawFor`, `claimFor`, `redeemPair` with `dollarFrom`) | MarketVault | Vault UI proxy actions; proceeds only to the account |
| `mintDollarAndStake`, `deposit` | MarketVault, launcher | stake sUSD for a user, the launch position or the cushion |
| `moveDeposit` | launcher | hand each dollar contributor their share of the launch position |
| `addReward`, `addExtraReward` | MarketVault | add the tax share as streamed sUSD rewards, or in the quote as a fallback |
| `retireDollar`, `donateCollateral` | MarketVault | cushion top-up when `CR < 1` |
| `MarketParams.extraRewardToken` | launcher | the StabilityPool's fallback reward token |
| `Treasury.fees()` (`launchFeeBps`, tax split) | launcher (snapshot at creation and open) | shared fee schedule |
| `RiskConfig.effectiveCeiling`, price guard state | MarketVault, Mini App | band and price status in the UIs |
| registry resolvers (`poolAt`, `poolOf`, ...) | Mini App, Vault UI | one-address resolvers for the wallet policy |

---

## 14. Files, sizes and build

```
contracts/src/core/
  MoreTypes.sol            types and enums (§3.3, §6.2, §7.2, §8.2)
  MoreAuth.sol             governance base (§9)
  LeverageMath.sol         external library (§10)
  OracleLib.sol            internal library (§2)
  LeveragePool.sol
  StabilityPool.sol
  DollarToken.sol
  LeverageToken.sol
  MarketRegistry.sol
  RiskConfig.sol
  Treasury.sol
  MarketLens.sol
  interfaces/ IAggregatorV3.sol IUiMultiplier.sol IPancakeRouter02.sol ISmartRouter.sol IMarketCreatorAuthority.sol
              ILeveragePool.sol IStabilityPool.sol IDollarToken.sol ILeverageToken.sol
              IMarketRegistry.sol IRiskConfig.sol ITreasury.sol
contracts/src/mocks/
  MockBStock.sol
  MockFeed.sol
```

Expected runtime sizes (EIP-170 limit 24,576 bytes): LeveragePool about 18–21 KB with
`LeverageMath` linked and quotes moved to `MarketLens`; StabilityPool about 7 KB; each token about
4 KB; MarketRegistry about 9 KB; RiskConfig about 7 KB; Treasury about 3 KB; LeverageMath about
4 KB; MarketLens about 10 KB. A unit test reads `vm.getDeployedCode` for each artifact and fails
above 24,000 bytes, and CI runs `forge build --sizes` from the first commit. The price guard, the
stale spread, `donateCollateral` and the V3 swap path add to LeveragePool, so `_swap` (V2/V3) and the
rebalance sizing go into a second linked library (`PoolSwapLib`) from the start; StabilityPool grows to
about 10-12 KB with the streams and `moveDeposit`.

Compiler: Solidity 0.8.26, `evm_version = "cancun"` (transient reentrancy guard), optimizer on
(`foundry.toml`). Dependencies: Solady (`ERC20`, `LibClone`, `SafeTransferLib`,
`FixedPointMathLib`, `ReentrancyGuardTransient`, `Ownable` for mocks), OpenZeppelin
(`TimelockController`, `IERC20Metadata`).

Deployment order: TimelockController (proposers and cancellers: MORE multisig and Flap Guardian) →
Treasury → RiskConfig (router allowlist, initial stocks) → LeverageMath, PoolSwapLib → the four
implementations → MarketRegistry → MarketLens. Testnet adds MockBStock and MockFeed first.

---

## 15. Testnet mocks

### 15.1 MockBStock

Purpose: a bStock stand-in on BSC testnet (NVDAB does not exist there).

```solidity
contract MockBStock is ERC20, Ownable {          // Solady
    uint256 public constant FAUCET_AMOUNT = 1_000e18;
    uint256 public constant FAUCET_COOLDOWN = 1 hours;
    uint256 public uiMultiplier;                  // default 1e18
    mapping(address => uint256) public lastFaucet;

    constructor(string memory name_, string memory symbol_, address owner_);
    function decimals() public pure override returns (uint8);      // 18
    function faucet() external;                                    // mints FAUCET_AMOUNT to msg.sender
    function mint(address to, uint256 amount) external;            // onlyOwner
    function setUiMultiplier(uint256 m) external;                  // onlyOwner; [0.5e18, 2e18]
}
event FaucetUsed(address indexed account, uint256 amount);
event UiMultiplierSet(uint256 value);
error FaucetCooldown(uint256 readyAt);
error OutOfBounds();
```

`faucet` reverts `FaucetCooldown(lastFaucet[msg.sender] + FAUCET_COOLDOWN)` when called again too
early. Suggested deployment: name "Mock NVIDIA bStock", symbol "mNVDAB".

### 15.2 MockFeed

Purpose: an AggregatorV3 feed whose price is pushed by an allowed account, so tests and the
testnet can move the price and its age.

```solidity
contract MockFeed is Ownable {
    uint8 public immutable decimals;              // 18 by default; 8 also supported
    string public description;                    // e.g. "MOCK NVDAB/USD"
    uint256 public constant version = 1;
    mapping(address => bool) public isPusher;

    constructor(uint8 decimals_, string memory description_, int256 initialAnswer, address owner_);
    function pushPrice(int256 answer) external;                          // pusher; updatedAt = block.timestamp
    function pushPriceAt(int256 answer, uint256 updatedAt) external;     // pusher; previous updatedAt <= updatedAt <= now
    function setPusher(address account, bool allowed) external;          // onlyOwner
    function latestRoundData() external view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
    function getRoundData(uint80 roundId) external view
        returns (uint80, int256, uint256, uint256, uint80);
}
event PricePushed(uint80 indexed roundId, int256 answer, uint256 updatedAt);
event PusherSet(address indexed account, bool allowed);
error NotPusher(); error BadAnswer(); error BadTimestamp(); error UnknownRound();
```

Each push increments `roundId` (starting at 1), stores the round, and returns
`startedAt = updatedAt` and `answeredInRound = roundId`. `answer <= 0` reverts `BadAnswer()`. The
owner is a pusher from deployment. A testnet keeper may copy the mainnet Atlas NVDAB price into it.

---

## 16. Test plan (minimum before audit)

Unit:
- Opening at 1.5x and 2x reproduces §11.1 exactly; wrong ratios revert `BadOpeningRatio`.
- Every row of §11.2 to §11.11 as a test with integer expectations.
- Gates: each revert in §3.10 has a test that triggers it.
- Price ages: 120 s and 24 h boundaries (`age == max` passes, `max + 1` reverts); pair redeem with a
  reverting feed succeeds.
- Pause: mints revert; every redeem, withdrawal and claim still works.
- Ceiling: a cut ramps at 0.05 per day (band after 1 day, 16 days, and the floor at `MIN_CEILING`);
  raising applies at once and never exceeds the creation band.
- Operator: acts only for unblocked accounts and pays only the account.
- Price guard: a 15.01% step within the hour reverts `PriceJump` for every guarded operation, pair exit
  still works, `pokePrice` then `confirmDelay` accepts it; a `uiMultiplier` change does the same; a
  step after more than `stepWindow` is accepted; `setFeed` to a feed 2.01% away reverts `FeedMismatch`.
- Stale spread: the §11.9 stale example to the wei; redeem at a stale price, then a +8% price push,
  and NAV loss of xSTOCK holders ≤ the spread on the redeemed amount (TEST-PLAN U-C24).
- Funding with `V <= S` mints nothing and sets the rate to 0.
- StabilityPool: `accrue` runs before deposit and withdraw (a just-in-time deposit earns 0); streams
  release linearly; `moveDeposit` moves pending gains in proportion; `addExtraReward`; withdrawal delay
  when set.
- `donateCollateral`; dead shares and `MarketClosed` in `leverageOpen` markets.
- sUSD mint fee (finding 20, `test/unit/core/SusdMintFee.t.sol`): a stale-price mint-then-redeem round
  trip that paid with a free mint loses at 10 bps (and never profits for feed steps up to 19.99 bps,
  fuzzed); the fee stays in the pool and raises NAV; `FeeTooHigh` above 100 bps; only the 24 h timelock
  changes it (the Guardian can cancel); staking and unstaking are free; the lens quote and
  `maxMintDollar` match the pool for every fee in [0, 100] bps.
- DEX route on a fork (mainnet NVDAB/USDT V3 0.25% pool, local fork only): minimum enforced, chunk cap,
  cooldown.

Invariant (handlers: mint, redeem, pair, rebalance, accrue, deposit, withdraw, claim, price moves):
§3.12 and §4.7, plus "sum of all user claims never exceeds the pool's and SP's balances".

Size: §14.
