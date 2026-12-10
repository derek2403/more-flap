# MORE on Flap: specification of the Flap-side contracts

Status: specification, revision 2 (2026-12-10, after two reviews; see the Review log, §18). Nothing
here is deployed or audited. This document is the source of truth for the Flap side; `MECHANISM.md`,
`TEST-PLAN.md` and `UI-PLAN.md` are derived from it. `SPEC.md` is the index.

This document specifies the contracts that put MORE markets on Flap's Pool Launch: the
`MarketLauncherFactory`, one `MarketLauncher` per launch, the `MarketVaultFactory`, one `MarketVault`
per market token, the shared `FlapConfig`, and the `MarketRouter` that the Mini App uses as a fixed
approval spender. They sit on top of the core in `docs/SPEC-CORE.md` (LeveragePool, StabilityPool,
sUSD, xSTOCK, MarketRegistry, RiskConfig, Treasury) and use the core only through the hooks in
SPEC-CORE §13.

Facts about Flap come from `docs/research/flap-pool-launch.md` (cited as `[R §n]`), from Flap's
example repository (`contracts/src/flap/*`, cited as `[EX]`) and from read-only calls made on
2026-12-10 (cited as `[CHAIN-1210]`). Anything not confirmed one of those ways is marked
**UNVERIFIED**.

The core stays usable without Flap (MORE's own app can create and seed markets through
`MarketRegistry`). Nothing in this document is required for that path.

---

## 0. Conventions

- WAD = 1e18. USD amounts and prices are WAD. Rates in bps use `BPS = 10_000`.
- `T` is the market's target leverage (WAD): 1.5e18 or 2e18. `g = T - WAD` (0.5e18 or 1e18).
- `P` is the bStock USD price read through the core `OracleLib` with `RiskConfig.config(stock)`,
  and, once a market exists, its price-jump guard (SPEC-CORE §2). "Fresh" means
  `block.timestamp - updatedAt <= mintMaxAge` (120 s default) and, for a market's pool, no unconfirmed
  jump. The guard starts at `seed`, so a launcher's `open()` checks age only.
- `NAV0` is the market's `initialNav` (WAD). NVDA2X and xSTOCK are 1:1, so NVDA2X's NAV is xSTOCK's NAV.
- "NVDA2X" stands for the market token of any market (a `FlapDirectTaxToken`). "bStock" is the
  whitelisted stock token (NVDAB on mainnet, a `MockBStock` on testnet).
- `r` is the market price of the pool quote divided by Flap's static price for it
  (`launchQuoteConfig(0, quote).quotePriceUsd`). USDT/USD1: `r = 1`. Native BNB: `r = 450 / 600 = 0.75`
  at the 2026-12-10 prices.
- Every amount paid out rounds down; every amount pulled in or required rounds up.
- Every external state-changing function is `nonReentrant` (Solady `ReentrancyGuardTransient`)
  unless stated otherwise. `receive()` is not.
- Inbound ERC-20 transfers are checked by balance delta (`TransferAmountMismatch()` on a shortfall).
  Fee-on-transfer and rebasing tokens are not supported.
- Use `if (...) revert Error();` (no `require` with custom errors; `via_ir = false`).

---

## 1. Overview

### 1.1 Contracts

| Contract | Kind | Count | Role |
|---|---|---|---|
| `MarketLauncherFactory` | Flap launcher factory (inherits Flap `LauncherFactoryBase`) | 1 for all stocks | Called by `Portal.newLauncher`. Deploys launchers behind a beacon. Holds the bStock whitelist (Guardian-controlled). Pulls the creator's deposits. Escrow and top-up pass-through and resolvers for the Mini App. Creator authority for `MarketRegistry`. |
| `MarketLauncher` | Flap launcher (inherits Flap `LauncherBase`) | 1 per launch | Two-sided bStock escrow, opening rule, refunds, `abort()`, `open()` (creates and seeds the market, then calls `Portal.launchTaxTokenV2` last), and post-open settlement. |
| `MarketVaultFactory` | Flap vault factory (inherits Flap `DirectLaunchVaultFactoryBase`) | 1 | Called by the Portal inside the launch (`newVault`). Accepts only launchers of the paired `MarketLauncherFactory`. Deploys one vault per token behind a beacon. |
| `MarketVault` | Flap vault (inherits Flap `DirectLaunchVaultBase`, implements `IStrategy`) | 1 per market | Receives the NVDA2X inventory and the tax revenue. Leverage minter and operator of its LeveragePool. Releases NVDA2X 1:1 against xSTOCK. All Vault UI actions. Tax split (frozen at open) and cushion cycle. |
| `FlapConfig` | MORE config (inherits core `MoreAuth`) | 1 | Allowed launch quotes and their USD feeds; swap routes (PancakeSwap V2 or V3) for converting tax to bStock, limited to a router allowlist fixed at deployment; the bStock-as-quote switch. |
| `MarketRouter` | MORE periphery, stateless, no admin | 1 | Fixed approval spender for the Mini App: deposits and redeems through a market's vault. |

The Flap base contracts (`contracts/src/flap/*.sol`, 14 files) are byte-identical copies of
`flap-sh/FlapPoolLaunchVaultExample` at commit `29334f6` (checked with `cmp` on 2026-12-10). They are
never edited. A test hashes them against the copies recorded at that commit. They import only each
other and `solady/utils/LibString.sol`. MORE's contracts use Solady `Initializable`.

### 1.2 What Flap imposes (and how it shapes the design)

| Fact | Source | Consequence |
|---|---|---|
| A launcher factory is mandatory and must inherit `LauncherFactoryBase`; vault-only projects are not accepted. | `[R §1, §5.1]` | `MarketLauncherFactory` is the entry; every market is created through a launcher. |
| `newVault` runs inside `launchTaxTokenV2`, before the token exists; the reserve arrives through `IStrategy.initializeDistribution` in the same call. | `[R §1, §12.9]` | The MarketVault cannot exist before the launch. `open()` binds the pool to the vault's **predicted** address, seeds, and then launches. |
| `totalSupply - poolToken` must be handed out in the launch through `Distribution`. | `[R §3.3]` | `Distribution{target: VAULT, amount: totalSupply - poolToken}` puts the inventory in the vault. |
| Pool Launch floor: `poolQuote × quotePriceUsd ≥ 750 × m × totalSupply / poolToken`, with Flap's **static** `quotePriceUsd` (BNB = $600; USDT, USD1 and testnet "USD" = $1). | `[R §3.4]`, `[CHAIN-1210]` | The pool slice is sized from the floor at open (§4.6). The launcher checks it with the Portal's own view before launching. |
| Tax: each side ≤ 1000 bps, `max(buy, sell) ≥ 100`; one side may be 0. | `[R §3.3]` | MORE requires both sides equal and in `[100, maxTaxBps]` bps, so the tax is never 0. |
| `taxDuration` up to `type(uint32).max` accepted; after it the token is tax-free forever. | `[R §3.3]` | Default `type(uint32).max` (permanent tax). |
| Only transfers to/from the main pool are taxed (after the anti-farmer window). | `[R §4]` | Vault mint and redeem transfers are untaxed. `antiFarmerDuration = 0`. |
| Commission: `commissionBps = effTax ≤ 100 ? 600 : 60000 / effTax`, of the tax remaining after Flap's protocol fee, taken from the fee slots (the vault's share). | `[R §4.1]` (fork-measured) | Default model: `commissionReceiver` = MORE's fee recipient and the vault keeps no MORE share (§9.2). |
| Vault commission guidance: about 0.06% of volume (6% of vault revenue at ≤1% tax, `6 / taxRate` above); "the audit will ask you to justify" anything else. | `[R §6.4]` (Flap docs, build-on-bonding-curve §1.3) | MORE's total cut of the tax is Flap's own commission, 5.4 bps of taxed volume at every tax rate. |
| `receive()` of a vault must be light, idempotent and must not revert; ERC-20 revenue arrives by transfer plus a zero-value ping; add a permissionless `sync()`. | `[R §6.2]` | `receive()` only books the balance delta. All work is in `cycle()`. `sync()` is in the UI schema. |
| Every permissioned vault function must also accept the Guardian; upgrades only through Guardian-held beacons. | `[EX]` `DirectLaunchVaultBase`, `[R §6.2]` | §10, §7.13. |
| Do not move a reserve into a Token Dock until both docks are excluded from the token's dividends. | `[EX]` `DirectLaunchVaultBase` | MORE tokens have no DIVIDEND slot; a fork test checks the dock behaviour anyway (TEST-PLAN FT-26). |
| Launcher UI: at most 8 zero-argument actions, at most 16 reads (zero-argument or one `address`), no approvals. | `[R §9]` | Escrow with an amount runs in the Mini App; the launcher page uses `open()`, `abort()` and `withdraw()` (§4.10). |
| `FieldDescriptor.fieldType` is one of `string`, `address`, `uint16`, `uint256`, `uint128`, `bool`, `bytes`, `bytes32`, `time` (a Unix timestamp), `msg.value`. | `[EX]` `IVaultSchemas.sol` | §3.7 declares `tier` as `uint16` and `window` as `uint256` seconds. |
| Vault UI: writes only to the vault, the token, or declared fixed contracts; no approvals of addresses read from vault state. | `docs/research/flap-ui.md` §5.4 | The vault is the single entry for every Vault UI action; users approve only bStock and NVDA2X to the vault. |

### 1.3 Lifecycle in one page

```
1 Create   creator ──approve bStock (and an ERC-20 quote) to MarketLauncherFactory──▶ token
           creator ──Portal.newLauncher(factory, abi.encode(LaunchConfig)){value: lockFee (+ quoteBudget if native)}
               Portal ──newLauncher(creator, data){value}──▶ MarketLauncherFactory
                   checks (§3.4, incl. creation minimums and a conversion route),
                   deploy MarketLauncher (beacon proxy, salt = keccak256(creator, salt)),
                   pull creator deposits (backing, fee budget, ERC-20 quote budget),
                   launcher.initialize{value}: Portal.lockSalt(salt, 0) with SALT_LOCK_FEE
2 Escrow   users ──factory.escrow(launcher, side, amount) (Mini App) or launcher.deposit──▶ launcher
           side 0 = leverage (will receive NVDA2X), side 1 = dollar (will receive staked sUSD)
           withdrawals allowed until deadline - withdrawLock; deposits and creator top-ups until the deadline
3 Open     anyone ──open()──▶ launcher   (after the deadline, canOpen(), within OPEN_WINDOW)
              a. pool slice from Flap's floor (+2%), backing used, matching (capped by fees and capacity),
                 pool quote at parity, launch fee; check Flap's floor with the Portal view
              b. MarketRegistry.createMarket → LeveragePool, StabilityPool, sUSD, xSTOCK
              c. pool.bind(predictedVault, predictedVault); pool.setOperatorBlocked(true) for itself
              d. pay the launch fee; pool.seed(lev, dollar, xTo = predictedVault, sTo = launcher)
              e. stake all sUSD in the StabilityPool as one launcher position
              f. Portal.launchTaxTokenV2(p, Distribution{VAULT, totalSupply - poolToken}, {})   ← last
                    Portal → MarketVaultFactory.newVault → MarketVault at predictedVault
                    Portal deploys NVDA2X, seeds the NVDA2X/quote pool with poolToken + poolQuote, burns LP
                    Portal → vault.initializeDistribution: vault pulls inventory,
                                sends userX NVDA2X to the launcher, keeps the rest as inventory
              g. read-only checks (token, vault, balances); any failure reverts everything
   Abort   anyone ──abort()──▶ launcher when Ready and open() is blocked for a reason time cannot fix
           (creator budgets short, floor, pool share, whitelist removal, quote or route gone): status Failed
4 Settle   anyone ──settle(a) / settleMany([...])──▶ moves a's sUSD stake into a's own StabilityPool position
           (with its gains) and sends a's NVDA2X; each account ──withdraw() / withdrawTo(to)──▶ bStock refunds
5 Trade    users ──MarketVault (Vault UI) or MarketRouter (Mini App)──▶ LeveragePool / StabilityPool
           keeper ──cycle(), cover(), sync() on the vault; rebalance(), accrue(), pokePrice() on the pool
```

---

## 2. Shared types, constants and `FlapConfig`

### 2.1 Types (`contracts/src/launch/LaunchTypes.sol`)

```solidity
import {Tier} from "src/core/MoreTypes.sol";

uint8 constant SIDE_LEVERAGE = 0;
uint8 constant SIDE_DOLLAR = 1;
uint8 constant BUDGET_BACKING = 0;
uint8 constant BUDGET_FEE = 1;
uint8 constant BUDGET_QUOTE = 2;

/// The `data` of Portal.newLauncher(factory, data) is exactly abi.encode(LaunchConfig).
struct LaunchConfig {
    address stock;          // whitelisted bStock
    Tier tier;              // Tier.X1_5 (0) or Tier.X2 (1); encoded as one word, so the schema says uint16
    string name;            // market token name, 1..32 bytes
    string symbol;          // market token symbol and market label: 1..16 chars of [A-Z0-9]
    string meta;            // Flap metadata CID, 1..128 bytes
    bytes32 salt;           // non-zero; the predicted token address must end in 0x7777
    address quoteToken;     // market token pool quote: address(0) = native BNB, or an enabled ERC-20
    uint256 quoteBudget;    // most quote the creator will put in the market token pool
    uint256 backingStock;   // bStock budget backing the market tokens in the Flap pool (creator pays)
    uint256 feeStock;       // bStock budget for the launch fee (creator pays)
    uint256 capacityUsd;    // WAD, the market's value cap
    uint256 initialNav;     // WAD, NAV of one market token at open
    uint16 taxBps;          // buy tax = sell tax
    uint32 window;          // escrow window in seconds; encoded as one word, so the schema says uint256
}

enum LaunchStatus { Escrow, Locked, Ready, Opened, Failed }   // status() returns 0..4

struct OpeningTerms {       // valid only while the launcher is inside open() (launching == true)
    address pool;
    address stabilityPool;
    address dollarToken;
    address leverageToken;
    address stock;
    address quoteToken;     // raw: address(0) = native
    uint256 totalSupply;
    uint256 poolToken;
    uint256 xOut;           // xSTOCK minted to the vault by seed
    uint256 userX;          // market tokens owed to the leverage side (= xOut - poolToken)
    uint16 taxBps;
    uint32 taxDuration;
    address commissionReceiver;
    uint16 taxMoreBps;      // vault split, frozen for this market (§7.6)
    uint16 taxStakerBps;
    uint16 taxCushionBps;
}

struct OpenPreview {        // for the UIs; computed at the latest price without the age check
    uint256 blocker;        // openBlocker() code (§4.6); 0 = open() would succeed now
    bool priceFresh;
    uint256 price;
    uint256 matchedLeverage;    // L*
    uint256 matchedDollar;      // Dm
    uint256 backingUsed;        // bUsed
    uint256 poolToken;
    uint256 totalSupply;
    uint256 poolQuote;
    uint256 launchFee;
    bool meetsFloor;            // Flap's creation floor, from the Portal view
    uint256 quoteUsdWad;        // Flap's valuation of poolQuote
    uint256 floorUsdWad;        // Flap's creation floor
    uint16 multiplierBps;       // floor multiplier the Portal applies
}
```

### 2.2 Constants and factory immutables

| Name | Value | Where | Meaning |
|---|---|---|---|
| `MIN_TAX_BPS` | 100 | factory | lower bound of `taxBps` (tax never 0) |
| `MIN_WINDOW` / `MAX_WINDOW` | 4 h / 14 days | factory | escrow window bounds |
| `withdrawLock()` | `min(1 day, max(1 h, window / 4))` | launcher | no escrow withdrawals during the last `withdrawLock` of the window |
| `OPEN_WINDOW` | 4 days | launcher | after the deadline, `open()` may succeed until `deadline + OPEN_WINDOW` (covers a weekend feed pause) |
| `MIN_ESCROW` | 1e15 | launcher | smallest escrow deposit (0.001 bStock) |
| `MIN_CAPACITY_USD` | 1,000e18 | factory | smallest market capacity (the creation minimums in §3.4 usually bind first) |
| `MIN_SUPPLY` / `MAX_SUPPLY` | 100e18 / 1e33 | factory | Flap's supply range (100 to 10^15 tokens) `[R §3.3]` |
| `NAV_MIN` / `NAV_MAX` | 1e16 / 1e22 | factory | same bounds as the core's `initialNav` |
| `OPEN_FLOOR_HEADROOM_BPS` | 200 | launcher | pool slice at open = Flap's floor minimum + 2% |
| `CREATE_HEADROOM_BPS` | 1,000 | factory | creation minimums use +10% over the floor minimum |
| `supplyMultiple` | immutable, default 4, bounds [2, 10] | factory | `totalSupply = supplyMultiple × capEff / NAV0` |
| `MIN_CHUNK_USD` | 1e18 | vault | conversion chunks below $1 are skipped |
| `NO_ROUTE_FALLBACK` | 7 days | vault | after this long without a successful conversion, the stakers' quote share is paid in the quote (§7.6) |

### 2.3 `FlapConfig`

Purpose: the settings the Flap side reads that are not per-stock risk settings: which pool quotes a
launch may use and how each is priced in USD, and how a vault converts tax revenue into bStock.
Inherits the core `MoreAuth` (SPEC-CORE §9): `timelock` (24 h `TimelockController`; the Flap Guardian
is a proposer and a canceller), `guardian` (immutable), `pauser` (MORE multisig).

```solidity
struct QuotePrice {
    bool enabled;           // new launches may use it
    address usdFeed;        // AggregatorV3 for quote/USD; address(0) = valued at exactly $1 (stablecoin)
    uint8 feedDecimals;     // cached from usdFeed.decimals(), <= 18
    uint8 quoteDecimals;    // 18 for native; decimals() of the ERC-20, <= 18
    uint32 maxAge;          // s; [60, 86_400]; for launch checks
    uint32 convertMaxAge;   // s; [30, 3_600]; for tax conversion minimums
}
struct SwapRoute {
    uint8 kind;             // 0 = PancakeSwap V2 router, 1 = PancakeSwap V3 SmartRouter exactInput
    address router;         // must be on the constructor allowlist; never 0 once set
    uint16 maxSlippageBps;  // [10, 300]; default 100 on mainnet and testnet (review 2026-12-10: 50 left too little headroom on mainnet)
    uint32 cooldown;        // s between chunks; [60, 86_400], default 300
    uint128 maxChunkUsd;    // WAD; [10e18, 50_000e18], default 1_000e18
    address[] tokens;       // 2..4; tokens[0] = WBNB for native or the quote; last = the bStock
    uint24[] fees;          // V3 only: tokens.length - 1 pool fees, each in {100, 500, 2500, 10000}; empty for V2
}

constructor(address timelock, address guardian, address pauser, address riskConfig, address wbnb,
            address[] memory allowedRouters);       // allowlist fixed forever

function setQuote(address quote, address usdFeed, uint32 maxAge, uint32 convertMaxAge) external;  // timelock
function disableQuote(address quote) external;                     // pauser | timelock | guardian; new launches only
function setRoute(address quote, address stock, SwapRoute calldata r) external;                   // timelock
function setStockQuoteEnabled(bool enabled) external;   // true: timelock, with the Guardian's veto intact; false: pauser | timelock | guardian

function quotePrice(address quote) external view returns (QuotePrice memory);
function isQuoteSupported(address quote) external view returns (bool);
function hasRoute(address quote, address stock) external view returns (bool);   // quote == stock, or a route is set
function quoteUsd(address quote, address stock) external view returns (uint256 usdWad, uint256 updatedAt);
function route(address quote, address stock) external view returns (SwapRoute memory);
function isRouterAllowed(address router) external view returns (bool);
function stockQuoteEnabled() external view returns (bool);
```

- `isQuoteSupported(q)`: `quotes[q].enabled`, or (`stockQuoteEnabled` and `RiskConfig.isListed(q)`), the
  second case being a bStock used as its own market's pool quote.
- `quoteUsd(q, stock)`: if `q == stock`, the bStock price through `OracleLib.read`; else if `usdFeed == 0`,
  `(1e18, block.timestamp)`; else the feed answer scaled to WAD. Reverts `BadPrice()` on a non-positive
  answer. It keeps working for a disabled quote, so live vaults can still convert.
- `setQuote`: reads `decimals()` of the feed and of the ERC-20 quote and requires one positive
  `latestRoundData()`. **Continuity:** if the quote already has a feed, the new feed's answer must be
  within 2% of the old feed's answer at execution (`FeedMismatch()`), and `quoteDecimals` may not change.
- `setRoute`: `router` on the allowlist (`RouterNotAllowed()`), `tokens[0]` (WBNB if `quote == address(0)`,
  else the quote), `tokens[last] == stock`, V3 fee list length and values, bounds (`OutOfBounds`, `BadPath()`).
  There is no function that removes a route or sets its router to 0: a route can only be replaced
  through the timelock, which the Guardian can cancel (§10). This keeps every live market convertible.
- Events: `QuoteSet`, `QuoteDisabled`, `RouteSet(quote, stock, kind, router, tokens, fees, maxSlippageBps, cooldown, maxChunkUsd)`,
  `StockQuoteEnabledSet`. Errors: `NotAuthorized()`, `OutOfBounds(bytes32 field)`, `BadFeed()`,
  `FeedMismatch()`, `BadPath()`, `RouterNotAllowed()`, `ZeroAddress()`.

Defaults:

| Setting | BSC testnet (97) | BNB Chain (56) |
|---|---|---|
| router allowlist | `MockSwapRouter` (§17) | PancakeSwap V2 router `0x10ED43C718714eb63d5aA57B78B54704E256024E`, PancakeSwap V3 SmartRouter `0x13f4EA83D0bd40E75C8222255bc855a974568Dd4` |
| native quote | enabled; Chainlink BNB/USD `0x2514895c72f50D8bd4B4F9b1110F0D6bD2c97526`, `maxAge` 7,200, `convertMaxAge` 3,600 (the feed was 23 min old on 2026-12-10) | enabled; Chainlink BNB/USD `0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE` ($449.09 on 2026-12-10), `maxAge` 3,600, `convertMaxAge` 300 |
| ERC-20 quotes | testnet "USD" `0x190C989D5665a0e404B444b53CAE9AbCfb600157`, `usdFeed = 0` (Portal: enabled, $1 `[CHAIN-1210]`) | USDT `0x55d398326f99059fF775485246999027B3197955`, `usdFeed = 0` (Portal: enabled, $1 `[CHAIN-1210]`). USD1 is enabled at the Portal but not here (no route checked) |
| default quote in the Mini App | native BNB | USDT (the floor then does not drift with BNB, and no BNB feed is needed) |
| `stockQuoteEnabled` | false | false (NVDAB is not an enabled Portal quote `[R §3.4]`) |
| route native → bStock | `MockSwapRouter`, kind 0, tokens `[WBNB, mock bStock]`, slippage 100 | V3 SmartRouter, tokens `[WBNB, USDT, NVDAB]`, fees `[100, 2500]`, slippage 100 |
| route USD stable → bStock | `MockSwapRouter`, kind 0, tokens `[USD, mock bStock]` | V3 SmartRouter, tokens `[USDT, NVDAB]`, fees `[2500]`, slippage 100 |

Liquidity behind the mainnet routes, read on 2026-12-10 `[CHAIN-1210]`: the PancakeSwap **V2** NVDAB
pairs are nearly empty (NVDAB/USDT `0x9540E735…acc2`: 0.12 NVDAB and 15.89 USDT; NVDAB/WBNB
`0x217e9ed1…a567`: 51.6 NVDAB and 15.3 WBNB), so no V2 route is set. **V3** pools (factory
`0x0BFbCF9fa4f9C56B0F40a671Ad40E0805A091865`): NVDAB/USDT 0.25% `0x8FB4243b553aC29BA088aCf00B9B7dA24bD6690C`
holds 5,059 NVDAB and 136,157 USDT; 1% pool 1,947 NVDAB and 16,759 USDT; WBNB/USDT 0.01%
`0x172fcD41…f849` holds 13,886 WBNB and 696,599 USDT. The SmartRouter's `exactInput((bytes,address,uint256,uint256))`
(selector `0xb858183f`, no deadline field) is present in its bytecode.

WBNB: testnet `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd`, mainnet `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c`.

---

## 3. MarketLauncherFactory

### 3.1 Purpose

One factory for every whitelisted bStock. It is the only contract the Portal calls to start a MORE
launch. It is immutable (no owner, no pause, no fee withdrawal); its only privileged functions are the
whitelist and the launcher beacon upgrade, both Guardian-only, as Flap requires.

Inherits Flap `LauncherFactoryBase` (unmodified), Solady `ReentrancyGuardTransient`, and implements the
core's `IMarketCreatorAuthority`.

### 3.2 Constructor and storage

```solidity
struct FactoryInit {
    address hub;               // Pool Launch Portal 0x000042108465206185A077Edc3F3fd2b49060000
    address guardian;          // Flap Guardian of the chain
    address registry;          // MORE MarketRegistry
    address riskConfig;        // MORE RiskConfig
    address treasury;          // MORE Treasury
    address flapConfig;        // FlapConfig
    address vaultFactory;      // the paired MarketVaultFactory
    address launcherImpl;      // MarketLauncher implementation (initializers disabled)
    address tokenImpl;         // FlapDirectTaxToken implementation 0x7777c57ff7dc441c1715b2e36fa581c48B782222
    uint32 taxDuration;        // default type(uint32).max
    uint16 maxTaxBps;          // default 300; [100, 1000]
    uint16 minPoolShareBps;    // default 0; see §12
    uint16 maxPoolShareBps;    // default 5000
    uint8 supplyMultiple;      // default 4; [2, 10]
    bool commissionOn;         // default true: commissionReceiver = Treasury.feeRecipient() (§9.2, model A)
    uint32 upgradeDelay;       // default 0 (Flap's standard); 48 h if Flap agrees (§12)
    address[] initialStocks;   // whitelist at deployment
}
constructor(FactoryInit memory i);
```

All fields are `immutable` except the whitelist. `beacon = address(new UpgradeableBeacon(address(this), launcherImpl))`.
The constructor requires every address non-zero, `MarketVaultFactory(vaultFactory).launcherFactory() == address(this)`
(the two factories are deployed with predicted addresses, §15.3), `taxDuration > 0`,
`minPoolShareBps <= maxPoolShareBps <= 9000`, `supplyMultiple` in bounds, and each initial stock listed
in `RiskConfig` with 18 decimals. `_getHub()` and `_getGuardian()` return the stored `hub` and `guardian`.

Storage: `EnumerableSetLib.AddressSet _whitelist`; `address[] launchers`; `mapping(address => bool) isLauncher`;
`mapping(address token => address) launcherOfToken` (written by the launcher's `open()` through
`recordOpen`); `mapping(address launcher => address) tokenOfLauncher`; `mapping(bytes32 salt => address) launcherOfSalt`
(keyed by the Flap salt); upgrade queue (`pendingImpl`, `pendingAt`) when `upgradeDelay > 0`.

### 3.3 External functions

```solidity
// ---- Flap (LauncherFactoryBase) ----
function newLauncher(address creator, bytes calldata data) external payable returns (address); // base: onlyHub → _newLauncher
function factorySpecVersion() external pure returns (string memory);                             // "lf-v1"
function launcherDataSchema() external pure returns (LauncherDataSchema memory);
function upgradeVaultImplementation(address newImplementation) external;                         // onlyGuardian → launcher beacon
function applyUpgrade() external;   // only when upgradeDelay > 0: onlyGuardian, after the delay (name avoids "execute*")

// ---- whitelist (Guardian only after deployment) ----
function addStock(address stock) external;        // onlyGuardian; requires RiskConfig listed and 18 decimals
function removeStock(address stock) external;     // onlyGuardian
function isWhitelisted(address stock) external view returns (bool);
function stockCount() external view returns (uint256);
function stockAt(uint256 i) external view returns (address);

// ---- Mini App pass-through (fixed approval spender) ----
function escrow(address launcher, uint8 side, uint256 amount) external;
function topUp(address launcher, uint8 kind, uint256 amount) external payable;   // creator top-ups (§4.5)

// ---- MarketRegistry creator authority ----
function isMarketCreator(address account) external view returns (bool);   // isLauncher[account]
function recordOpen(address token) external;                               // only a launcher of this factory, once

// ---- index and resolvers (each returns one address) ----
function launcherCount() external view returns (uint256);
function launcherAt(uint256 i) external view returns (address);
function launcherOfToken(address token) external view returns (address);
function tokenAt(uint256 i) external view returns (address);              // market token of launcher i, 0 before open
function vaultAt(uint256 i) external view returns (address);              // vault of launcher i, 0 before open
function poolAt(uint256 i) external view returns (address);               // LeveragePool of launcher i, 0 before open
function predictToken(bytes32 salt) external view returns (address);
function predictLauncher(address creator, bytes32 salt) external view returns (address);
function beaconImplementation() external view returns (address);

// ---- Mini App form helper ----
function minimums(address stock, uint8 tier, uint256 capacityUsd, uint256 initialNav, address quoteToken)
    external view returns (uint256 backing, uint256 quote, uint256 fee, uint256 totalSupply);  // §3.4 step 10 at the latest prices
```

### 3.4 `_newLauncher(creator, data)` (called by the Portal)

Checks, in order (all revert before anything is deployed):

1. Strict decode: `c = abi.decode(data, (LaunchConfig))` and `keccak256(abi.encode(c)) == keccak256(data)`
   (`InvalidData()`; `abi.decode` ignores trailing bytes `[R §5.3]`).
2. `isWhitelisted(c.stock) && RiskConfig.isListed(c.stock)` (`StockNotAllowed(stock)`).
3. `!registry.globalMintPaused() && !registry.stockMintPaused(c.stock)` (`MintsPaused()`).
4. Strings: `name` 1..32 bytes, `meta` 1..128 bytes (`BadString()`); `symbol` 1..16 characters of
   `A-Z`/`0-9` (`BadSymbol()`; the same rule as the core label, SPEC-CORE §5).
5. `c.salt != 0` and `uint16(uint160(predictToken(c.salt))) == 0x7777` (`BadSalt()`), and
   `launcherOfSalt[c.salt] == address(0)`.
6. Quote: `FlapConfig.isQuoteSupported(c.quoteToken)`; if the quote is a bStock it must equal `c.stock`;
   `IPortalReads(hub).launchQuoteConfig(0, c.quoteToken).enabled` (`QuoteNotAllowed(quote)`); and
   `FlapConfig.hasRoute(c.quoteToken, c.stock)` (`NoRoute()`), so the vault can always convert its revenue.
7. `MIN_TAX_BPS <= c.taxBps <= maxTaxBps` (`BadTax(bps)`).
8. `MIN_WINDOW <= c.window <= MAX_WINDOW` (`BadWindow()`).
9. `NAV_MIN <= c.initialNav <= NAV_MAX`; `MIN_CAPACITY_USD <= c.capacityUsd <= RiskConfig.maxMarketValueUsd(c.stock)`;
   `supply = supplyMultiple * c.capacityUsd * WAD / c.initialNav` within `[MIN_SUPPLY, MAX_SUPPLY]` (`BadCapacity()`).
10. **Creation minimums** (the launch must be openable at today's prices, so a launch cannot trap
    contributors on purpose or by mistake). With `P0` (fresh bStock price), `qMkt` (fresh
    `FlapConfig.quoteUsd`), `qFlap = launchQuoteConfig(0, quote).quotePriceUsd`, and `m` from
    `IPortalReads(hub).graduationFloorV2(params with vaultFactory)` (`multiplierBps`; the vault factory's
    multiplier applies when Flap has enabled it, which §15.3 requires; **UNVERIFIED** that the view without
    a launcher returns it, checked by TEST-PLAN FT-06):
    ```
    poolUsdMin0 = sqrt(750e18 * m * supply * NAV0 * qMkt / qFlap)        (USD, WAD)
    need        = poolUsdMin0 * (BPS + CREATE_HEADROOM_BPS) / BPS
    c.backingStock >= ceil(need * WAD / P0)                               else BackingTooSmall(have, need)
    c.quoteBudget  >= ceil(need * 10**qDec / qMkt)                        else QuoteBudgetShort(have, need)
    c.feeStock     >= ceil(c.capacityUsd * WAD / P0 * launchFeeBps / BPS) else FeeBudgetShort(have, need)
    poolUsdMin0 * T <= c.capacityUsd / 2                                  else CapacityTooSmall()
    poolUsdMin0 / NAV0 within [minPoolShareBps, maxPoolShareBps] of supply else PoolShareOutOfRange(...)
    ```
    `CapacityTooSmall` keeps at least half of the market's capacity for contributors (the pool's market
    tokens are leverage-side equity, §4.6). At `m = 1` and `supplyMultiple = 4` this means a capacity of at
    least $48,000 (2x, `r = 1`), $36,000 (2x, BNB), $27,000 (1.5x, `r = 1`); at `m = 0.1`, a tenth of that.
11. Value: `lockFee = IPortal(hub).SALT_LOCK_FEE()` (read live; 0.005 BNB on both chains `[CHAIN-1210]`).
    Native quote: `msg.value == lockFee + c.quoteBudget`. ERC-20 quote: `msg.value == lockFee`
    (`BadValue(got, expected)`).

Effects:

12. `launcher = LibClone.deployDeterministicERC1967BeaconProxy(beacon, keccak256(abi.encode(creator, c.salt)))`.
    Mixing in `creator` means a copied `data` cannot take the honest creator's launcher address. (A
    copier can still take the Flap salt lock, and does not need a full launch for it: any wallet can call
    `Portal.lockSalt{value: SALT_LOCK_FEE}(salt, 0)` first, which costs it 0.005 BNB and makes the
    creation revert (fork FT-22, review 2026-12-10). Nothing of the creator's is lost; this is known and
    By Design for the audit. The Mini App then mines a new salt and retries, and submits through a
    private RPC where one is available.)
13. Pull the creator's tokens straight into the launcher with `safeTransferFrom(creator, launcher, …)`:
    bStock `backingStock + feeStock`; and the quote budget if the quote is an ERC-20 (for a bStock quote,
    one pull of `backingStock + feeStock + quoteBudget`). `creator` is the wallet that called the Portal.
14. `snapshotFeeBps = Treasury.fees().launchFeeBps` (default 100, max 200; frozen for this launch).
15. `MarketLauncher(launcher).initialize{value: msg.value}(hub, creator, c, snapshotFeeBps)`. The
    launcher checks its balances (step 13) and locks the salt itself.
16. Index: `launchers.push(launcher)`, `isLauncher[launcher] = true`, `launcherOfSalt[c.salt] = launcher`.
    Emit `LauncherCreated`.

### 3.5 `escrow(launcher, side, amount)` and `topUp(launcher, kind, amount)`

For the Mini App, whose ERC-20 approvals must name a fixed spender. Both require `isLauncher[launcher]`
(`NotLauncher(launcher)`). `escrow` pulls `amount` bStock from `msg.sender` into the launcher, then calls
`MarketLauncher(launcher).depositFrom(msg.sender, side, amount)`. `topUp` pulls bStock (kinds 0, 1) or the
ERC-20 quote (kind 2) from `msg.sender` into the launcher, or forwards `msg.value` (native kind 2), then calls
`addBudgetFrom{value}(msg.sender, kind, amount)`, which requires `msg.sender == creator`. Each launcher checks
the balance delta against its own accounting. The factory never holds funds.

### 3.6 Whitelist rules

- Set in the constructor; afterwards only the Guardian can add or remove (`addStock`, `removeStock`).
- Removal blocks `newLauncher` for the stock and blocks `open()` of launchers of that stock that have
  not opened; anyone may then `abort()` them, which refunds everyone at once. It never touches an
  opened market: vault, pool and StabilityPool keep working.
- MORE's own control is separate: `RiskConfig.setListed(stock, false)` (pauser or timelock) has the
  same effect on new launches, because `newLauncher` and `MarketRegistry.createMarket` both require
  the stock to be listed.

### 3.7 `launcherDataSchema()`

`description`: "MORE market launch. Pick a whitelisted bStock and a tier (0 = 1.5x, 1 = 2x). Leverage
side and dollar side escrow the bStock; at open the leverage side receives the market token and the
dollar side receives staked sUSD. The creator pays the Flap lock fee, the pool quote, the bStock backing
of the pool's market tokens and a 1% launch fee; unused amounts are returned. Creation needs a bStock
approval to this factory, so use the MORE Mini App to create."

Fields, in `LaunchConfig` order (the ABI layout `_newLauncher` decodes):

| name | fieldType | decimals | description |
|---|---|---|---|
| `stock` | `address` | 0 | whitelisted bStock |
| `tier` | `uint16` | 0 | 0 = 1.5x, 1 = 2x |
| `name` | `string` | 0 | token name, 1-32 bytes |
| `symbol` | `string` | 0 | 1-16 characters A-Z 0-9 |
| `meta` | `string` | 0 | metadata CID |
| `salt` | `bytes32` | 0 | vanity salt (token address ends 7777) |
| `quoteToken` | `address` | 0 | pool quote, 0x0 = BNB |
| `quoteBudget` | `uint256` | 18 | most pool quote the creator pays |
| `backingStock` | `uint256` | 18 | bStock backing budget |
| `feeStock` | `uint256` | 18 | bStock launch-fee budget |
| `capacityUsd` | `uint256` | 18 | market value cap in USD |
| `initialNav` | `uint256` | 18 | opening NAV in USD |
| `taxBps` | `uint16` | 0 | buy and sell tax in bps (100-300) |
| `window` | `uint256` | 0 | escrow window in seconds (14400-1209600) |
| `value` | `msg.value` | 18 | lock fee + quote budget (BNB); not ABI-encoded |

`tier` and `window` are declared as one-word types (`uint16`, `uint256`); the ABI encoding of `Tier` and
`uint32` is the same 32-byte word, and `abi.decode` rejects out-of-range values. A unit test encodes
from this field list and decodes with `_newLauncher` (TEST-PLAN U-LF13). If Flap's generic form does not
accept a `msg.value` field in a launcher schema, the last row is dropped (§12).

### 3.8 Events and errors

```solidity
event LauncherCreated(address indexed launcher, address indexed creator, address indexed stock, Tier tier,
                      bytes32 salt, address quoteToken, uint256 capacityUsd, uint256 initialNav, uint16 taxBps);
event StockWhitelisted(address indexed stock, bool allowed);
event FlapLauncherImplementationUpgraded(address implementation);
event LauncherUpgradeQueued(address implementation, uint256 readyAt);
event LaunchOpenedRecorded(address indexed launcher, address indexed token);

error InvalidData(); error StockNotAllowed(address stock); error MintsPaused(); error BadString(); error BadSymbol();
error BadSalt(); error QuoteNotAllowed(address quote); error NoRoute(); error BadTax(uint16 bps); error BadWindow();
error BadCapacity(); error CapacityTooSmall(); error BackingTooSmall(uint256 have, uint256 need);
error QuoteBudgetShort(uint256 have, uint256 need); error FeeBudgetShort(uint256 have, uint256 need);
error PoolShareOutOfRange(uint256 poolToken, uint256 totalSupply); error StalePrice(uint256 age, uint256 maxAge);
error ZeroAmount(); error ZeroAddress(); error BadValue(uint256 got, uint256 expected); error NotLauncher(address account);
error AlreadyRecorded(); error VaultFactoryMismatch(); error UpgradeNotReady(uint256 readyAt);
```

---

## 4. MarketLauncher

### 4.1 Purpose

Runs one launch: holds both sides' bStock and the creator's deposits, applies the opening rule, opens
the market and launches the market token in one transaction, and lets every participant settle
afterwards without loops. Deployed as an ERC-1967 beacon proxy by the factory; the Guardian can upgrade
the beacon (Flap's model, the same as Flap's `CrowdLauncher`, which also holds contributions). Inherits
Flap `LauncherBase` (unmodified), Solady `Initializable` and `ReentrancyGuardTransient`. The
implementation's constructor calls `_disableInitializers()`.

### 4.2 Storage

Set in `initialize`: `hub`, `factory` (= `msg.sender`), `creator`, `stock`, `tier`, `target` (`T`),
`name`, `symbol`, `meta`, `salt`, `quoteToken`, `capacityUsd`, `initialNav`, `taxBps`, `launchFeeBps`,
`createdAt`, `deadline = createdAt + window`, `withdrawLock`, `priceAtCreation` (display only), and copies
of the factory's immutables it needs (`registry`, `riskConfig`, `treasury`, `flapConfig`, `vaultFactory`,
`tokenImpl`, `taxDuration`, `minPoolShareBps`, `maxPoolShareBps`, `supplyMultiple`, `commissionOn`).

Escrow:

| Name | Type | Meaning |
|---|---|---|
| `leverageOf[a]`, `dollarOf[a]` | `mapping(address => uint256)` | each account's escrow |
| `leverageTotal`, `dollarTotal` | `uint256` | `Ltot`, `Dtot` |
| `backingStock` | `uint256` | `b`, the creator's backing budget |
| `feeBudget` | `uint256` | creator's bStock fee budget |
| `quoteBudget` | `uint256` | creator's pool quote budget (native or ERC-20) |
| `stockAccounted` | `uint256` | bStock this launcher owes to anyone; the balance-delta baseline |
| `cancelled`, `aborted` | `bool` | creator/Guardian cancelled; anyone aborted (§4.6) |

Opening (written once by `open()`): `launching` (true only during `open()`), `opened`, `token`,
`flapPool`, `vault`, `pool`, `stabilityPool`, `dollarToken`, `leverageToken`, `openPrice`,
`matchedLeverage` (`L*`), `matchedDollar` (`Dm`), `backingUsed`, `totalSupply`, `poolToken`, `poolQuote`,
`xOut`, `userX`, `launchFee`.

Settlement pots (§4.8): `levWeight`, `levTokenLeft`, `levRefundLeft`, `dolWeight`, `dolRefundLeft`,
`creatorStockRefund`, `creatorQuoteRefund`; per account `stakeDone[a]`, `tokenDone[a]`, `refundDone[a]`;
`creatorDone`.

### 4.3 Status

```
status():
    if opened                                            → Opened
    if cancelled or aborted                              → Failed
    if now < deadline - withdrawLock                     → Escrow
    if now < deadline                                    → Locked
    if !matchable() or now > deadline + OPEN_WINDOW      → Failed
    otherwise                                            → Ready
matchable() = leverageTotal >= MIN_ESCROW and dollarTotal >= MIN_ESCROW
```

`matchable()` uses no price. `canOpen()` and `openBlocker()` (§4.6) say whether `open()` would succeed
now; if a blocker is one that time cannot fix, anyone may `abort()`.

| Action | Escrow | Locked | Ready | Opened | Failed |
|---|---|---|---|---|---|
| `deposit`, `depositFrom` | yes | yes | no | no | no |
| `withdrawEscrow` (partial, Mini App) | yes | **no** | no | no | no |
| `withdraw()`, `withdrawTo(to)` | full escrow exit | no | no | settle and refunds | full refund |
| `settle(a)`, `settleMany` | no | no | no | yes | no |
| `addBacking`, `addFeeBudget`, `addQuoteBudget` (creator only) | yes | yes | no | no | no |
| `cancel` (creator or Guardian) | yes | yes | yes | no | no |
| `abort` (anyone) | no | no | if `openBlocker() >= 10` | no | no |
| `open` | no | no | if `canOpen()` | no | no |

### 4.4 Escrow functions

```solidity
function deposit(uint8 side, uint256 amount) external;                          // pulls from msg.sender
function depositFrom(address account, uint8 side, uint256 amount) external;     // factory only; tokens already moved
function withdrawEscrow(uint8 side, uint256 amount) external;                   // Escrow status only
```

- `deposit`: status `Escrow` or `Locked`; `side <= 1` (`BadSide()`); `amount >= MIN_ESCROW`; pull
  with `safeTransferFrom` and check the balance delta; credit `msg.sender`.
- `depositFrom`: `msg.sender == factory` (`NotFactory()`); same status and amount checks; requires
  `stock.balanceOf(this) >= stockAccounted + amount` (`TransferAmountMismatch()`); credit `account`.
- Both: `stockAccounted += amount`; add to the side's mapping and total; emit `Escrowed(account, side, amount)`.
- `withdrawEscrow`: status `Escrow` only; `amount <= escrow` of that side; reduce, transfer to
  `msg.sender`; emit `EscrowWithdrawn`.

**Anti-griefing.**

1. No escrow leaves during the last `withdrawLock` of the window (`min(1 day, max(1 h, window / 4))`:
   1 h for a 4 h window, 18 h for a 3-day window, 1 day for 4 days or more). A large contributor who
   fills a side and leaves must do it early enough for others to refill.
2. Deposits remain open until the deadline. Any excess on the larger side is refunded pro rata after
   open (§4.6).
3. After the deadline nothing moves until the launch resolves: `open()` succeeds, or the launch is
   `Failed` (unmatched at the deadline, cancelled, aborted, or not opened within `OPEN_WINDOW`), after
   which every escrow is returned in full.
4. The creator cannot make a launch that looks ready but cannot open: creation minimums (§3.4 step 10),
   the fee budget caps the match instead of failing it (§4.6), top-ups are creator-only and end at the
   deadline (§4.5), and `abort()` ends a launch at once when it is blocked for a creator-side or
   permanent reason.

The cost: a contributor's bStock is locked for at most `withdrawLock + OPEN_WINDOW` (at most 5 days),
and for less when `abort()` applies. The launcher page and the Mini App state this before every deposit.

### 4.5 Creator functions

```solidity
function addBacking(uint256 amount) external;          // creator only; status Escrow or Locked
function addFeeBudget(uint256 amount) external;        // creator only; status Escrow or Locked
function addQuoteBudget(uint256 amount) external payable; // creator only; native: msg.value == amount; ERC-20: pulled
function addBudgetFrom(address account, uint8 kind, uint256 amount) external payable; // factory only (topUp); account == creator
function cancel() external;                            // creator or Guardian; before open
```

Top-ups exist because prices move between creation and open. They are creator-only and end at the
deadline, so no third party can change the opening terms (`NotCreator()`, `WrongStatus()`). Unused
backing, fee budget and quote are refunded after open (§4.8). `cancel` sets `cancelled`; all escrow
and creator deposits become withdrawable. The salt lock fee is not refundable (`[R §3.3]`).

### 4.6 The opening rule, the pool slice, `canOpen()`, `openBlocker()` and `abort()`

All amounts are bStock units (18 decimals) unless named USD. Prices are read as in §3.4 step 10.

```
g        = T - WAD
capEff   = min(capacityUsd, RiskConfig.maxMarketValueUsd(stock))          // pauser may only lower the latter
supply   = supplyMultiple * capEff * WAD / initialNav                     (down)   // totalSupply

// pool slice: the cheapest slice that meets Flap's creation floor, plus 2%
m             = multiplierBps from graduationFloorV2ForLauncher(params, this)   (first call)
poolTokenMin  = ceil(sqrt(750e18 * m/BPS * supply * NAV0 * qMkt / qFlap) / NAV0 * (BPS + OPEN_FLOOR_HEADROOM_BPS) / BPS)
poolToken     = max(min(b * P / NAV0, poolTokenMin), ceil(supply * minPoolShareBps / BPS))
backingUsed   = ceil(poolToken * NAV0 / P)          // creator backing that enters the pool; b - backingUsed is refunded
poolQuote     = ceil(poolToken * NAV0 * 10**qDec / qMkt)               // price parity: pool price = NAV0

// matching: the leverage side includes backingUsed
Ldem    = Dtot * WAD / g                     (down);  Ldem = Ldem > backingUsed ? Ldem - backingUsed : 0
Lcap    = capEff * WAD / P * WAD / T         (down);  Lcap = Lcap > backingUsed ? Lcap - backingUsed : 0
Lfee    = largest L with ceil((L*T + backingUsed*g) / WAD * launchFeeBps / BPS) <= feeBudget
L*      = min(Ltot, Ldem, Lcap, Lfee)
lev     = L* + backingUsed                                               // leverage stock passed to seed
Dm      = lev * g / WAD                       (down)                     // exactly LeveragePool.seed's rule
launchFee = ceil((L* + Dm) * launchFeeBps / BPS)                         // <= feeBudget by construction

xOut    = lev * P / initialNav                (down)                     // what seed will mint
userX   = xOut - poolToken                                               // market tokens owed to the leverage side
reserve = supply - poolToken                                             // Distribution.amount, to the vault
```

Opening rule in words: the dollar side's matched value equals `(T - 1)` times the leverage side's
value, where the leverage side includes the creator's backing (the market tokens in the Flap pool are
leveraged equity like any other). Equal at 2x, half at 1.5x. Both sides hold the same bStock, so the
rule holds in bStock units at every price; the capacity cap and the backing used depend on `P`.

Why the slice is the floor minimum: the floor depends only on `supply`, `NAV0`, `m` and `r`, not on `P`.
Using the minimum keeps the most capacity for contributors and turns any extra creator backing into a
refund. Flap's static BNB price ($600 against $449 at market) makes a BNB-quoted floor about 13%
cheaper than a USD-quoted one; the Mini App sizes deposits at `r = 1` plus 15%, so that discount only
becomes a refund, and a later correction of Flap's static price cannot make the launch fail (§11.2).

`openBlocker()` returns the first failing check, in this order; `canOpen() == (openBlocker() == 0)`.
`open()` reverts with the named error. Codes 1-9 are temporary. Codes 15-18 cannot be fixed by any price
move, and `abort()` is allowed for them. Codes 10-14 depend on the bStock or quote price, so they can clear
when prices move: `abort()` is not allowed for them (review 2026-12-10: a one-round dip let anyone end a
launch for good); such a launch opens when prices allow, is cancelled by the creator or the Guardian, or
fails at `deadline + OPEN_WINDOW`. Code 5 (added in the review): the bStock price is not yet confirmed,
see the note under the table.

| Code | Check | Error in `open()` |
|---|---|---|
| 1 | status is `Ready` | `NotReady(status)` |
| 15 | `factory.isWhitelisted(stock) && RiskConfig.isListed(stock)` | `StockNotAllowed()` |
| 16 | `FlapConfig.isQuoteSupported(quote)`, Portal `launchQuoteConfig(0, quote).enabled`, `FlapConfig.hasRoute(quote, stock)` | `QuoteNotAllowed()` / `NoRoute()` |
| 17 | Portal `launcherFactoryMultiplier(factory).enabled` (else the Portal would reject the launch) | `FactoryNotEnabled()` |
| 2 | `!registry.mintsPaused` for the stock | `MintsPaused()` |
| 3 | `P` fresh (`mintMaxAge`) | `StalePrice(age, maxAge)` |
| 4 | quote price fresh (`maxAge`; for a bStock quote, `mintMaxAge`) | `StalePrice(age, maxAge)` |
| 5 | `P` within the stock's `maxStepBps` of the launch's reference price, and the reference at least `confirmDelay` old | `PriceUnconfirmed(readyAt)`; `open()` itself records the price and returns instead |
| 10 | `L* > 0`, `userX > 0`, `lev * P >= $10` (the core's `MIN_SEED_USD`) | `NotMatched()` |
| 18 | `supply` within `[MIN_SUPPLY, MAX_SUPPLY]`, `reserve <= type(uint128).max` | `BadCapacity()` |
| 11 | `poolToken` within `[minPoolShareBps, maxPoolShareBps]` of `supply` | `PoolShareOutOfRange(poolToken, supply)` |
| 12 | `poolQuote <= quoteBudget` | `QuoteBudgetShort(needed, have)` |
| 13 | `launchFee <= feeBudget` (cannot fail; kept as an assertion) | `FeeBudgetShort(needed, have)` |
| 14 | `b * P / NAV0 >= poolTokenMin` (backing covers the floor) and the Portal's `meetsCreateFloor` (§5.3) | `FloorNotMet(quoteUsdWad, floorUsdWad)` |

```solidity
function canOpen() external view returns (bool);
function openBlocker() external view returns (uint256 code);
function abort() external;   // permissionless; status Ready and openBlocker() in 15..18, else NotAbortable(code); sets aborted
```

**Price confirmation (code 5, review 2026-12-10).** The launcher keeps a reference price: the first fresh
bStock price it sees (at creation, escrow, top-ups and `open()`) and the time it saw it; a fresh price more
than `maxStepBps` (SPEC-CORE §2) from the reference replaces it and restarts the time. `open()` needs the
current price within `maxStepBps` of a reference at least `confirmDelay` old, the same rule as the pool's
price-jump guard, which has no previous price to compare at the seed. When code 5 is the blocker, `open()`
records the price and returns without opening, so the next call after `confirmDelay` can open.

`LeveragePool.seed` re-checks the opening ratio, the $10 minimum, the cap and the mint pause.

**Excess refund, pro rata.** The leverage side keeps `L*` of `Ltot`; each leverage contributor gets
back `(Ltot - L*) * e_i / Ltot`. The dollar side keeps `Dm` of `Dtot`; each dollar contributor gets back
`(Dtot - Dm) * d_i / Dtot`. Settlement (§4.8) pays these without loops and without dust loss.

### 4.7 `open()`

Permissionless, `nonReentrant`, zero arguments (it is a Launcher page action). Steps in order:

1. Run every check in §4.6 and store `openPrice`, `L*`, `Dm`, `backingUsed`, `supply`, `poolToken`,
   `poolQuote`, `xOut`, `userX`, `launchFee`. Snapshot the vault's tax split (§7.6) into `OpeningTerms`.
   Set `launching = true`.
2. **Market.** `m = MarketRegistry.createMarket(MarketParams{stock, tier, initialNav, capacityUsd: capEff,
   leverageOpen: false, label: symbol, salt, extraRewardToken: native ? WBNB : (quote == stock ? 0 : quote)})`.
   The registry accepts the call because `MarketLauncherFactory.isMarketCreator(this)` is true. The
   launcher is the pool's `binder`.
3. **Predict addresses.** `token = LibClone.predictDeterministicAddress(tokenImpl, salt, hub)` (must equal
   `expectedToken()`), and `vault = MarketVaultFactory(vaultFactory).predictVault(token)`.
4. **Bind.** `pool.bind(vault, vault)`: the vault is the only xSTOCK minter and the operator.
   `pool.setOperatorBlocked(true)` so the operator can never act on the launcher's own positions.
5. **Launch fee.** Transfer `launchFee` bStock to `Treasury.feeRecipient()`. The transfer does not revert: if the bStock refuses it (for example the issuer froze the recipient), the fee stays in the launcher as `launchFeeOwed()`, counted in `stockAccounted`, and anyone can later call `payLaunchFee()` to send it to the then-current `feeRecipient()` (review 2026-12-10, finding 23). A frozen recipient cannot block `open()`.
6. **Seed.** Approve the pool for `lev + Dm`; `(x, s) = pool.seed(lev, Dm, vault, address(this))`.
   Require `x == xOut` (`SeedMismatch()`). xSTOCK `x` is minted to the vault's address (no code yet; a
   mint does not need any). sUSD `s` comes to the launcher.
7. **Stake the dollar side.** Approve the StabilityPool for `s`; `stabilityPool.deposit(s)`. The launcher
   now holds one StabilityPool position for the whole dollar side (§4.8).
8. **Quote.** Native: send `poolQuote` as `msg.value` in step 9. ERC-20: `safeApprove(quoteToken, hub, poolQuote)`.
9. **Launch, last.** `(t, flapPool) = IPortal(hub).launchTaxTokenV2{value: native ? poolQuote : 0}(p, d, cb)`
   with the exact parameters in §5.2. Inside this call the Portal calls `MarketVaultFactory.newVault`
   (which reads `openingTerms()`), deploys the token at `token`, seeds and locks the pool, and calls
   `vault.initializeDistribution`, which sends `userX` market tokens to this launcher.
10. **Read-only checks.** `t == token`; `IPortal(hub).getLaunchVault(t) == (vault, vaultFactory)`;
    `IERC20(t).balanceOf(this) == userX`; ERC-20 quote: reset the Portal allowance to 0 (`LaunchMismatch()`).
11. **Record.** Store the addresses, `opened = true`, `launching = false`, initialise the settlement
    pots (§4.8): `creatorQuoteRefund = quoteBudget - poolQuote`,
    `creatorStockRefund = (feeBudget - launchFee) + (backingStock - backingUsed)`;
    `stockAccounted -= lev + Dm + launchFee` (what is left is exactly the refunds owed).
    Call `factory.recordOpen(t)`. Emit `Opened`.

Any revert in any step reverts the whole `open()`; escrow is untouched and `open()` can be retried
until the open window ends (or `abort()` applies).

Why this order: the vault can only be created by the Portal inside the launch, and the inventory only
arrives there. Binding the pool to the vault's predicted address and minting xSTOCK to it first lets
the Portal call be the last state-changing call, as the approved design asks, while the leverage
side's market tokens still come out of the vault's inventory (step 9).

### 4.8 Settlement after open

No loop ever runs over contributors. Each pot is paid by the "share of what is left" rule:
`pay = (w == weightLeft) ? left : left * w / weightLeft`, then `left -= pay`. The last account to settle
takes the remainder, so nothing is lost to rounding.

| Pot | Weight | Starts at | Paid as | Can a transfer block it? |
|---|---|---|---|---|
| leverage tokens | `leverageOf[a]` of `levWeight = Ltot` | `levTokenLeft = userX` | NVDA2X to `a` | no (Flap token, untaxed wallet transfer) |
| dollar stake | `dollarOf[a]` of `dolWeight = Dtot` | the launcher's StabilityPool position | `stabilityPool.moveDeposit(a, share)`: the deposit and the same fraction of its pending gains move into `a`'s own position | no (no token leaves the StabilityPool) |
| leverage refund | `leverageOf[a]` | `levRefundLeft = Ltot - L*` | bStock | yes (issuer blacklist) |
| dollar refund | `dollarOf[a]` | `dolRefundLeft = Dtot - Dm` | bStock | yes (issuer blacklist) |
| creator refunds | creator only | `creatorStockRefund`, `creatorQuoteRefund` | bStock; native (`forceSafeTransferETH`) or ERC-20 quote | ERC-20 or bStock blacklist only |

Dollar-stake share: `dep = stabilityPool.depositOf(this)`; `share = (w == dolWeight) ? dep : dep * w / dolWeight`;
`dolWeight -= w`. All dollar contributors entered the position together at open, so moving a weight
share of the compounded deposit and of the pending gains is exactly their pro-rata share of every
funding payment, reward, fee and offset since open. Offsets in the StabilityPool shrink the launcher's
deposit for everyone in proportion.

Why one aggregate position: `StabilityPool.depositFor` per account costs about 100k gas for a new
account; a few hundred contributors would push `open()` past safe block limits alongside the launch.
The aggregate position is staked from the first block, as the design requires.

```solidity
function settle(address account) external;            // permissionless: stake move and NVDA2X for `account`
function settleMany(address[] calldata accounts) external;   // permissionless batch (keeper)
function withdraw() external;                         // zero-argument; msg.sender's pots to msg.sender (Launcher page action)
function withdrawTo(address to) external;             // msg.sender's pots to `to` (Mini App), for a blacklisted wallet
function payLaunchFee() external;                     // anyone; sends a launch fee open() could not pay (§4.7 step 5)
function launchFeeOwed() external view returns (uint256); // 0 unless the bStock refused the fee recipient at open
```

- `settle` and `settleMany` move only what cannot be blocked (stake and NVDA2X), so a keeper can move
  every account out of the launcher soon after open; this keeps little value in the upgradeable
  launcher (MECHANISM §9). Each pot sets its flag before its transfer.
- `withdraw()` / `withdrawTo(to)` by status: `Escrow`: all of `msg.sender`'s escrow on both sides;
  `Opened`: any unsettled stake and NVDA2X (to `msg.sender`; the stake always moves to `msg.sender`'s
  own position), then bStock refunds to `to`, and for the creator `creatorStockRefund` and
  `creatorQuoteRefund` to `to`; `Failed`: all of `msg.sender`'s escrow, and for the creator
  `backingStock`, `feeBudget` and `quoteBudget`; `Locked` / `Ready`: `NothingToWithdraw()`.

### 4.9 Views

Launcher page reads (16 with the transactions; each zero-argument or one `address`, returning one
`address`, `bool` or `uint256`):

| Getter | Returns |
|---|---|
| `stock()` | address |
| `tierBps()` | 15000 or 20000 |
| `deadline()` | uint256 |
| `status()` | `LaunchStatus` as uint256: 0 Escrow, 1 Locked, 2 Ready, 3 Opened, 4 Failed |
| `leverageTotal()`, `dollarTotal()` | uint256 |
| `matchedLeverage()` | `L*` at the latest price (before open), the stored value after |
| `priceFresh()` | bool |
| `canOpen()` | bool |
| `openBlocker()` | uint256 (§4.6) |
| `token()` | market token after open, else 0 |
| `expectedToken()` | predicted market token address |
| `leverageOf(address)`, `dollarOf(address)` | uint256 |
| `withdrawableOf(address)` | bStock the account would receive from `withdraw()` now |
| `tokenClaimableOf(address)` | market tokens the account would receive from `withdraw()` now |
| `stakeClaimableOf(address)` | staked sUSD `settle(account)` would move now (0 once settled) |

The Launcher UI manifest reads the last row in place of `expectedToken()` (BUILD-NOTES, 2026-12-10 UI fee pass), so it
can hide its "Claim staked sUSD" redirect once the stake is claimed; `expectedToken()` remains a contract getter.

Mini App reads: `preview() returns (OpenPreview memory)`, `stakeClaimableOf(address) returns (uint256)`,
`creatorBudgets() returns (uint256 backing, uint256 fee, uint256 quote)`, `withdrawLock()`, `opened()`,
`backingStock()`, `backingUsed()`, `matchedDollar()`, `market()` (the market addresses and the vault),
`openingTerms()` (reverts `NotLaunching()` unless `launching`; read by the vault factory), and
`description()` (§4.11).

### 4.10 Launcher UI binding

- Actions (zero-argument): `open()` (shown when `canOpen()`), `abort()` (shown when `status() == 2` and
  `openBlocker() >= 10`), and `withdraw()` (shown when `withdrawableOf` or `tokenClaimableOf` is non-zero,
  or status is `Escrow` and the account has escrow).
- Escrow with an amount and an approval cannot run on the Launcher page (`[R §9]`). The page offers
  two buttons that `host.redirect` to the Mini App's launch page for each side.

### 4.11 `description()`

`LauncherBase.description()` renders `_description()` with `LauncherHelper.toJson`:
`name`, `symbol` from the config; `quoteToken = stock` (the asset contributors escrow);
`targetRaise = capacityUsd * WAD / P0` in bStock (P0 = price at creation, display only);
`poolTokenRatio = poolTokenMin0 * WAD / supply`. Titles and summaries are constant `unicode` literals
without quotes or backslashes, Chinese first: titleZh `杠杆市场发射`, titleEn `Leveraged market launch`,
summaryZh `杠杆方与稳定方托管同一股票代币。配平后开盘：杠杆方得到市场代币，稳定方得到已质押的 sUSD。未配平可原样退回。`,
summaryEn `Both sides escrow the same stock token. When matched the market opens: the leverage side gets the market token, the dollar side gets staked sUSD. Unmatched escrow is returned in kind.`
The JSON stays under 4,096 bytes with a 32-byte name and a 16-character symbol (TEST-PLAN U-L20, FT-29).
Flap's board may read `quoteToken` as the market token's pool quote; this is asked in §12.

### 4.12 Guardian functions

```solidity
function cancel() external;                                   // creator or Guardian, before open
function rescue(address token, address to, uint256 amount) external; // Guardian; only balance above liabilities
```

`rescue` reverts `ExceedsExcess()` if it would take bStock below `stockAccounted` (escrow, budgets and
every bStock refund owed), market tokens below `levTokenLeft`, or the quote token (native or ERC-20)
below `quoteBudget` (before open) or `creatorQuoteRefund` (after). The launcher holds no sUSD after
open (the stake is a StabilityPool position, which `rescue` cannot move). There is no other path for
anyone to move escrow.

### 4.13 Events and errors

```solidity
event Escrowed(address indexed account, uint8 side, uint256 amount);
event EscrowWithdrawn(address indexed account, uint8 side, uint256 amount);
event BudgetAdded(address indexed creator, uint8 kind, uint256 amount);     // 0 backing, 1 fee, 2 quote
event Cancelled(address indexed by);
event Aborted(address indexed by, uint256 code);
event Opened(address indexed token, address indexed vault, address pool, address flapPool, uint256 price,
             uint256 matchedLeverage, uint256 matchedDollar, uint256 backingUsed, uint256 poolToken,
             uint256 poolQuote, uint256 xOut, uint256 sOut, uint256 launchFee);
event Settled(address indexed account, uint256 tokenOut, uint256 stakeMoved);
event Refunded(address indexed account, address indexed to, uint256 stock, uint256 quote);

error NotFactory(); error NotCreator(); error BadSide(); error ZeroAmount(); error BelowMinimum();
error WrongStatus(uint8 status); error NotReady(uint8 status); error StockNotAllowed(); error StalePrice(uint256 age, uint256 maxAge);
error NotMatched(); error PoolShareOutOfRange(uint256 poolToken, uint256 totalSupply); error BadCapacity();
error QuoteBudgetShort(uint256 needed, uint256 have); error FeeBudgetShort(uint256 needed, uint256 have);
error QuoteNotAllowed(); error NoRoute(); error FactoryNotEnabled(); error MintsPaused();
error FloorNotMet(uint256 quoteUsdWad, uint256 floorUsdWad); error NotAbortable(uint256 code);
error SeedMismatch(); error LaunchMismatch(); error NotLaunching(); error NothingToWithdraw();
error TransferAmountMismatch(); error ExceedsExcess(); error BadValue();
```

---

## 5. Portal calls, exactly

All structs and signatures are from `contracts/src/flap/IPortal.sol` and `Distribution.sol` unless
marked `IPortalReads` (declared by MORE in `src/launch/interfaces/IPortalReads.sol`, because the
example's `IPortal` omits these views; they exist on both chains `[R §3.1]`, `[CHAIN-1210]`).

### 5.1 Creation and salt lock

```solidity
// Mini App (creator wallet):
IPortal(hub).newLauncher{value: lockFee + (native ? quoteBudget : 0)}(marketLauncherFactory, abi.encode(c));

// MarketLauncher.initialize, from the launcher itself (the Portal records msg.sender as locker):
uint256 fee = IPortal(hub).SALT_LOCK_FEE();                    // 0.005 BNB today; never hard-code
IPortal(hub).lockSalt{value: fee}(c.salt, uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX));
// the rest of msg.value (native) is quoteBudget; initialize checks msg.value == fee + quoteBudget
```

### 5.2 `launchTaxTokenV2` parameters built in `open()`

```solidity
IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
fees[0] = IPortalTypes.FeeConfig({
    feeType: IPortalTypes.FeeSlotType.VAULT,
    bps: 10_000,                                                // the whole post-fee, post-commission remainder
    configData: abi.encode(IPortalTypes.FeeConfigVault({vaultFactory: vaultFactory, vaultData: abi.encode(address(this))}))
});

IPortalTypes.CreateTaxTokenParams memory p;
p.name = name; p.symbol = symbol; p.meta = meta;
p.totalSupply = supply;                                         // supplyMultiple * capEff / initialNav
p.salt = salt;                                                  // locked by this launcher
p.quoteToken = quoteToken;                                      // address(0) native, or the ERC-20 (bStock where enabled)
p.dexId = 0;
p.poolQuote = poolQuote;                                        // price parity: poolQuote * qMkt = poolToken * NAV0
p.poolToken = poolToken;                                        // floor minimum + 2% (§4.6)
p.buyTaxRate = taxBps; p.sellTaxRate = taxBps;                  // equal, in [100, maxTaxBps]
p.taxDuration = taxDuration;                                    // type(uint32).max by default
p.antiFarmerDuration = 0;
p.feeConfigs = fees;
p.antiSniperMode = 0;                                           // required
p.exemptWindow = 0; p.exemptAddrs = new address[](0);
p.creatorBuyQuote = 0;
(p.extensionID, p.extensionData) = LaunchExtensionHelper.encodeCreator(creator);  // show the real creator
p.commissionReceiver = commissionOn ? ITreasury(treasury).feeRecipient() : address(0);

Distribution memory d = Distribution({
    target: DistributionTarget.VAULT, strategy: address(0),     // ignored for VAULT; the Portal resolves the vault
    amount: uint128(supply - poolToken), configData: ""
});
IPortalTypes.CreatorBuyParams memory cb = IPortalTypes.CreatorBuyParams({minOutputAmount: 0, permitData: ""});

(address t, address flapPool) = IPortal(hub).launchTaxTokenV2{value: native ? poolQuote : 0}(p, d, cb);
```

Notes:
- Native: `msg.value` must equal `poolQuote + creatorBuyQuote` exactly (`IncorrectNativeValue`). ERC-20:
  value 0 and an exact allowance to the Portal, reset to 0 afterwards.
- `commissionReceiver` is baked into the token at launch. A later change of `Treasury.feeRecipient`
  does not move an existing token's commission. The receiver must accept native BNB (a Safe does).
- `p.totalSupply - p.poolToken == d.amount` exactly, so no dust is burned (`[R §3.3]` Remainder).
- The VAULT slot excludes MARKETING (`VaultAndMarketingMutuallyExclusive`); no DIVIDEND, LP or
  DEFLATION slot is used.

### 5.3 Floor check (before launching)

```solidity
(bool enabled, uint256 flapQuoteUsd) = IPortalReads(hub).launchQuoteConfig(0, quoteToken);   // static, set by Flap
GraduationFloorResultV2 memory r = IPortalReads(hub).graduationFloorV2ForLauncher(
    GraduationFloorParams({quoteToken: quoteToken, quotePriceUsd: flapQuoteUsd, poolQuote: poolQuote,
                           poolToken: poolToken, totalSupply: supply, vaultFactory: vaultFactory}),
    address(this));
if (!enabled) revert QuoteNotAllowed();
if (!r.meetsCreateFloor) revert FloorNotMet(r.quoteUsdWad, r.createFloorUsdWad);
```

The Portal applies the same rule in the launch (`LaunchLiquidityTooLow`); checking first gives the UI
a clear reason. The multiplier is the vault factory's if Flap enabled it, else the launcher factory's,
else 1x. A read on both chains on 2026-12-10 with revision 1's numbers returned `multiplierBps` 10,000
and `meetsCreateFloor` as computed `[CHAIN-1210]`; the §11 numbers are re-checked by TEST-PLAN FT-06.

### 5.4 Other Portal reads

`getLauncher(launcher).launcherFactory` (vault factory pairing), `getLaunchVault(token)` (post-launch
check), `launcherFactoryMultiplier(factory)` (blocker 17 and UI), `featureFlags()` (UI; testnet `0`,
mainnet `1` = paused for everyone except enabled factories `[R §1]`).

---

## 6. MarketVaultFactory

### 6.1 Purpose and storage

Creates the MarketVault of a launch inside `launchTaxTokenV2`. Inherits Flap
`DirectLaunchVaultFactoryBase` (unmodified). Immutable: `launcherFactory`, `flapConfig`, `router`
(MarketRouter), `wbnb`, `dockInventory` (default true), `upgradeDelay` (as §3.2), `beacon` (Solady
`UpgradeableBeacon` owned by this factory). `_getHub()`/`_getGuardian()` use `LaunchVaultAddresses`.
Storage: `mapping(address token => address vault) vaultOf`, `address[] vaults`.

```solidity
constructor(address launcherFactory_, address vaultImpl, address flapConfig_, address router_, address wbnb_,
            bool dockInventory_, uint32 upgradeDelay_);
```

### 6.2 External functions

```solidity
function newVault(address token, address creator, uint8 launchKind, bytes calldata launchParams)
    external returns (address vault);                                    // onlyHub
function isQuoteTokenSupported(address quoteToken) public view returns (bool);     // FlapConfig.isQuoteSupported
function vaultDataSchema() public pure returns (VaultDataSchema memory);
function factorySpecVersion() public pure returns (string memory);                // "pl-v1"
function tokenCreationPolicies() public view returns (FactoryPolicy[] memory);
function upgradeVaultImplementation(address newImplementation) external;           // onlyGuardian → beacon (queued if upgradeDelay > 0)
function applyUpgrade() external;                                                  // onlyGuardian, after the delay
function beaconImplementation() external view returns (address);
function predictVault(address token) external view returns (address);
// = LibClone.predictDeterministicAddressERC1967BeaconProxy(beacon, bytes32(uint256(uint160(token))), address(this))
function vaultOf(address token) external view returns (address);
function vaultCount() external view returns (uint256);
function vaultAt(uint256 i) external view returns (address);
```

`isQuoteTokenSupported` is truthful for the quote alone; `newVault` additionally requires a conversion
route for the launch's stock (step 5).

### 6.3 `newVault` checks (all before deploying; never calls `token`)

1. `onlyHub`. `(p, d, vaultData) = _validateLaunch(token, creator, launchKind, launchParams)`: non-zero
   `token`/`creator`, launch kind 0, exactly one VAULT slot naming this factory with non-zero bps,
   `isQuoteTokenSupported(p.quoteToken)`.
2. Pairing: `IPortal(hub).getLauncher(creator).launcherFactory == launcherFactory`
   (`NotFromLauncherFactory(creator)`). `creator` here is the launcher, because the launcher called the Portal.
3. `vaultData.length == 32` and `abi.decode(vaultData, (address)) == creator` (`InvalidVaultData()`,
   `VaultDataLauncherMismatch`).
4. `terms = IMarketLauncher(creator).openingTerms()` (reverts unless the launcher is inside `open()`).
5. Launch shape: `p.feeConfigs.length == 1` and that slot's bps `== 10_000` (`VaultSlotBpsMismatch`);
   `d.target == VAULT` (`WrongDistributionTarget`); `p.totalSupply == terms.totalSupply`,
   `p.poolToken == terms.poolToken`, `d.amount == p.totalSupply - p.poolToken`
   (`WrongReserveAmount`, `SupplyMismatch`); `p.quoteToken == terms.quoteToken`;
   `FlapConfig.hasRoute(p.quoteToken, terms.stock)` (`NoRoute`);
   `p.buyTaxRate == p.sellTaxRate == terms.taxBps` and `>= 100` (`BadTax`);
   `p.taxDuration == terms.taxDuration`; `p.commissionReceiver == terms.commissionReceiver`;
   `p.creatorBuyQuote == 0`; `p.exemptAddrs.length == 0` (`BadLaunchParams(bytes32 field)`);
   the tax split in `terms` sums to 10,000 and respects §7.6's cap (`BadTaxSplit`).
6. Market state: `vault = predictVault(token)`; `ILeveragePool(terms.pool).leverageMinter() == vault`
   and `.operator() == vault`; `ILeverageToken(terms.leverageToken).balanceOf(vault) == terms.xOut`;
   `terms.xOut == terms.poolToken + terms.userX` (`MarketNotReady`).
7. Deploy: `LibClone.deployDeterministicERC1967BeaconProxy(beacon, bytes32(uint256(uint160(token))))`;
   require the result equals step 6's `vault`; `MarketVault(vault).initialize(VaultInit{...})` (§7.2).
8. Index: `vaultOf[token] = vault`, `vaults.push(vault)`; emit `MarketVaultCreated(vault, token, creator)`.

`onlyHub` also stops anyone from squatting the deterministic address before the launch.

### 6.4 Schema and policies

`vaultDataSchema()`: description "MORE market vault: holds the market token inventory, mints and
redeems it 1:1 against xSTOCK, and passes tax revenue to sUSD stakers and the market cushion. Set by
the MarketLauncher, not by hand." One field: `launcher` (address, "The MarketLauncher that is opening").

`tokenCreationPolicies()` (informational; `newVault` enforces):

| target | operator | value | description |
|---|---|---|---|
| `distribution.target` | `eq` | `uint8(VAULT)` | The inventory goes to this launch's vault. |
| `vaultSlotBps` | `eq` | 10000 | The VAULT slot takes the whole remainder. |
| `quoteToken` | `in` | supported quotes | Quotes enabled in FlapConfig with a route to the stock. |
| `buyTaxRate` | `gte` | 100 | Tax is never 0; buy equals sell. |
| `taxDuration` | `eq` | factory value | Permanent tax by default. |
| `creator` | `eq` | MarketLauncher | Only launchers of the paired MarketLauncherFactory. |

### 6.5 Events and errors

```solidity
event MarketVaultCreated(address indexed vault, address indexed token, address indexed launcher);
event FlapVaultImplementationUpgraded(address implementation);
event VaultUpgradeQueued(address implementation, uint256 readyAt);

error NotFromLauncherFactory(address launcher); error VaultDataLauncherMismatch(address expected, address got);
error VaultSlotBpsMismatch(uint16 got, uint16 expected); error WrongDistributionTarget(uint8 got);
error WrongReserveAmount(uint256 got, uint256 expected); error SupplyMismatch(); error BadTax(); error BadTaxSplit();
error NoRoute(); error BadLaunchParams(bytes32 field); error MarketNotReady(); error VaultAddressMismatch();
error UpgradeNotReady(uint256 readyAt);
```
(The base also defines `NotHub`, `NotGuardian`, `ZeroAddress`, `MissingVaultSlot`, `DuplicateVaultSlot`,
`ZeroVaultSlotBps`, `UnsupportedQuoteToken`, `InvalidVaultData`, `UnsupportedLaunchKind`.)

---

## 7. MarketVault

### 7.1 Purpose

One per market token. It is the LeveragePool's only xSTOCK minter and its operator, so it is the
single door between users and the leveraged side:

- holds the market token inventory (`totalSupply - circulating`), in Flap's Token Dock by default;
- releases market tokens 1:1 for xSTOCK it mints, takes them back 1:1 for xSTOCK it redeems;
- offers every Vault UI action as a proxy that acts only for `msg.sender` (§7.5);
- receives tax revenue, splits it with the split frozen at open, converts it to bStock, and turns it
  into sUSD rewards and the market's cushion (§7.6);
- tops up backing from the cushion when the market's backing falls under 100% (§7.7).

Inherits Flap `DirectLaunchVaultBase` (unmodified), implements `IStrategy`, Solady `Initializable` and
`ReentrancyGuardTransient`. Behind the factory's beacon; the implementation disables initializers.
The vault holds all xSTOCK of its market; a Guardian upgrade of the vault beacon could therefore move
every market's leveraged equity. This is Flap's trust model for vaults; MECHANISM §9 states it plainly
and §12 asks Flap about an upgrade delay.

### 7.2 Storage

Set in `initialize(VaultInit)` (factory only, once):

```solidity
struct VaultInit {
    address taxToken;        // market token (predicted address at this point)
    address launcher;
    address stock;
    address quoteToken;      // raw: address(0) = native
    address wbnb;
    address pool; address stabilityPool; address dollarToken; address leverageToken;
    address registry; address riskConfig; address treasury; address flapConfig;
    address router;          // MarketRouter (allowed to call pairExitFor)
    bool dockInventory;
    uint256 totalSupply;
    uint256 reserve;         // totalSupply - poolToken
    uint256 userX;           // released to the launcher in initializeDistribution
    uint16 taxBps;
    address commissionReceiver;
    uint16 taxMoreBps; uint16 taxStakerBps; uint16 taxCushionBps;   // frozen split (§7.6)
}
```

Live state:

| Name | Meaning |
|---|---|
| `inventory` | market tokens held for future mints (internal accounting; donations are ignored) |
| `distributionInitialized` | `initializeDistribution` ran |
| `accountedQuote` | quote balance already booked (balance-delta baseline) |
| `unsplitQuote` | booked revenue not yet split |
| `pendingMoreQuote` | MORE's share (0 under the default model), to be paid in the quote |
| `pendingStakerQuote`, `pendingCushionQuote` | shares waiting for conversion to bStock |
| `pendingStakerStock`, `pendingCushionStock` | bStock waiting to be minted into sUSD (or donated by `cover`) |
| `lastConvertTime`, `lastConvertSuccess` | route cooldown; start of the fallback clock (set at initialize) |
| totals | `totalRevenue`, `totalToMore`, `totalStakerSusd`, `totalStakerQuote`, `totalCushionSusd`, `totalCovered` (for `description()`) |

### 7.3 Flap entry points

```solidity
function initializeDistribution(address token, uint256 amount, bytes calldata, bytes32) external; // onlyHub, once
receive() external payable;
function sync() external;
function description() public view returns (string memory);
function vaultUISchema() public pure returns (VaultUISchema memory);
function vaultSpecVersion() public pure returns (string memory);   // "pl-v1"
function version() public pure returns (string memory);            // "1.0.0"
```

`initializeDistribution` (Hub only, once, inside the launch):
1. `token == taxToken` (`WrongToken`), `amount == reserve` (`WrongReserveAmount`), `!distributionInitialized`.
2. Pull `amount` with `safeTransferFrom(msg.sender, this, amount)`; require the balance delta equals
   `amount` (`ReceivedLessThanSent`). The Portal approved exactly `amount`.
3. Transfer `userX` market tokens to `launcher` (a plain wallet-to-wallet transfer; untaxed `[R §4]`).
4. `inventory = amount - userX`. If `dockInventory`: `router = _getTokenDockRouter()` (never cached),
   `safeApprove(router, inventory)`, `ITokenDock(router).deposit(taxToken, inventory)`.
5. Emit `FlapDistributionInitialized(token, amount)`.

`receive()` and `sync()` call `_sync()`, which only books: `bal = quote balance` (native: `address(this).balance`;
ERC-20: `balanceOf`); if `bal > accountedQuote`: `unsplitQuote += bal - accountedQuote`,
`totalRevenue += …`, `accountedQuote = bal`, emit `RevenueBooked`. No other external call, no loop, no
revert. Native sent to a vault whose quote is an ERC-20 is accepted and left for Guardian `rescue`.

Baseline rule: every outflow of the quote token calls `_spend(amount)` (`accountedQuote -= min(amount, accountedQuote)`)
after the transfer; every non-revenue inflow of the quote token (only possible when the quote is the
bStock: StabilityPool gains claimed by the vault) calls `_noteInflow(amount)`. User proxy calls move
bStock in and out within one call and never call `_sync` in between.

### 7.4 Inventory helpers

```
_release(to, amount):  if amount > inventory revert InventoryExhausted(amount, inventory)
                       inventory -= amount
                       dockInventory ? ITokenDock(_getTokenDockRouter()).withdraw(taxToken, amount, to)
                                     : safeTransfer(taxToken, to, amount)
_takeBack(from, amount): pull with safeTransferFrom; require exact balance delta (TaxedTransfer())
                       inventory += amount
                       dockInventory ? (safeApprove(router, amount); ITokenDock(router).deposit(taxToken, amount)) : no-op
```

Dock withdrawals are never gated by Flap (`[R §6.1]`), so releases cannot be blocked by the dock.

### 7.5 User actions (Vault UI and MORE's own app)

Every function below is `nonReentrant`, acts for `msg.sender`, and pays `msg.sender` (except the two
`…For` functions). Price-age rules, the price-jump guard, leverage gates, fees and pauses are the
core's (SPEC-CORE §1.4).

```solidity
function depositLeverage(uint256 stockIn, uint256 minOut) external returns (uint256 tokenOut);
function redeemLeverage(uint256 tokenIn, uint256 minStockOut) external returns (uint256 stockOut);
function depositDollar(uint256 stockIn, uint256 minSOut) external returns (uint256 sOut);
function depositDollarFor(address account, uint256 stockIn, uint256 minSOut) external returns (uint256 sOut);
function unstake(uint256 amount) external returns (uint256 withdrawn);
function redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut) external returns (uint256 stockOut, uint256 reserveOut);
function unstakeAndRedeem(uint256 amount, uint256 minStockOut, uint256 minReserveOut) external returns (uint256 stockOut, uint256 reserveOut);
function claimYield() external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut);
function pairExit(uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut) external returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);
function pairExitFor(address account, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut) external returns (uint256, uint256, uint256); // router only
```

| Function | Steps | User approvals |
|---|---|---|
| `depositLeverage` (open or add) | pull `stockIn` bStock (delta check); approve pool; `x = pool.mintLeverage(stockIn, minOut, this)`; `_release(msg.sender, x)` | bStock to the vault |
| `redeemLeverage` (reduce or close) | `_takeBack(msg.sender, tokenIn)`; `pool.redeemLeverage(tokenIn, minStockOut, msg.sender)` | market token to the vault (`taxToken`) |
| `depositDollar` | pull bStock; approve pool; `pool.mintDollarAndStake(stockIn, minSOut, msg.sender)` | bStock to the vault |
| `depositDollarFor` | same, credits `account` (a gift; anyone may call) | bStock to the vault |
| `unstake` | `stabilityPool.withdrawFor(msg.sender, amount)` (pays the account liquid sUSD) | none |
| `redeemDollar` | `pool.redeemDollarFor(msg.sender, sIn, …)` (the pool burns the account's sUSD as operator) | none |
| `unstakeAndRedeem` | `withdrawFor` then `redeemDollarFor` for the withdrawn amount | none |
| `claimYield` | `stabilityPool.claimFor(msg.sender)` (bStock gains, sUSD rewards and quote rewards to the account) | none |
| `pairExit` | `pool.accrue()`; `sIn = ceil(tokenIn * S / X)`; if the account's liquid sUSD `< sIn`, `withdrawFor(account, sIn - liquid)`; `_takeBack(account, tokenIn)`; `pool.redeemPair(tokenIn, account, minStockOut, minReserveOut, account)` | market token to the vault |
| `pairExitFor` | as `pairExit` for `account`; `msg.sender == router` (`NotRouter()`) | market token to the router |

Notes:
- The market token fees each way are the core pool's xSTOCK fees: 0.3% to stakers and 0.1% to MORE,
  taken in bStock (SPEC-CORE §3.6). The vault adds no fee of its own. An sUSD mint pays the core's sUSD
  mint fee (0.1% default, kept by the pool; finding 20, 2026-12-10); stake and unstake have no fee; an sUSD redeem pays the core's redeem fee (0.1% default, kept by the pool) and, when the price
  is older than 120 s, the stale spread (SPEC-CORE §3.4).
- An account that called `pool.setOperatorBlocked(true)` cannot use the vault's sUSD proxies; it can
  still use the pool and StabilityPool directly.
- sUSD and xSTOCK never need a user approval in the Vault UI: xSTOCK never leaves the vault, and the
  pool burns sUSD by role. Re-staking wallet sUSD needs an sUSD approval to the StabilityPool and is
  not offered on Flap.

Pair exit needs no price, so it works on weekends when the feed is stale. A market-token-only exit
(`redeemLeverage`) needs a price under 120 s, as the approved design says.

### 7.6 Tax revenue and the cushion cycle

What arrives: after Flap's protocol fee and the commission, 100% of the remainder (the single VAULT
slot), in the launch quote: native BNB (value transfer) or the ERC-20 quote (transfer plus ping). It
arrives only after someone calls the token's tax processor `dispatch()` `[R §12.5]`; `cycle()` does.

**Frozen split.** At open the launcher snapshots `Treasury.fees()` into `taxMoreBps`, `taxStakerBps`,
`taxCushionBps` with MORE's share capped by the tax rate:
`moreCap = commissionReceiver != 0 ? 0 : (taxBps <= 100 ? 600 : 60000 / taxBps)` (Flap's vault-commission
guidance); `taxMoreBps = min(Treasury.taxMoreBps, moreCap)`; any excess goes to stakers. Afterwards the
vault uses `more = min(taxMoreBps, Treasury.fees().taxMoreBps)` live, adding the difference to stakers,
so a later change can only lower MORE's share. Defaults: model A (commission on) gives
MORE 0 / stakers 80% / cushion 20% of what the vault receives.

```solidity
function cycle() external returns (CycleReport memory r);   // permissionless, nonReentrant
function cover() external returns (uint256 donated, uint256 retired);   // permissionless, nonReentrant
```

`cycle()` runs these steps; each external step is wrapped so a failing step is skipped and reported
(`StepSkipped`), never blocking the others:

1. **Dispatch.** `try ITaxProcessor(IFlapTaxToken(taxToken).taxProcessor()).dispatch() {} catch {}`.
2. **Book.** `_sync()`.
3. **Split** `u = unsplitQuote` with the frozen split: `more = u * moreBps / BPS`,
   `cushion = u * taxCushionBps / BPS`, `staker = u - more - cushion`. Add to the pending buckets;
   `unsplitQuote = 0`.
4. **Pay MORE** `pendingMoreQuote`, if any, to `Treasury.feeRecipient()` in the quote (native with
   `SafeTransferLib.forceSafeTransferETH`). `_spend`.
5. **Convert one chunk** of `pendingStakerQuote + pendingCushionQuote` to bStock:
   - If `quoteToken == stock`: move both buckets to the stock buckets; no swap.
   - Else `route = FlapConfig.route(quote, stock)`; skip if `block.timestamp < lastConvertTime + route.cooldown`,
     or a price is stale.
   - `qUsd` = quote price, fresh by `convertMaxAge` (300 s on mainnet); `P` = bStock price, fresh by
     `mintMaxAge` with no unconfirmed jump.
   - `capIn = route.maxChunkUsd * 10**qDec / qUsd`; `amountIn = min(total, capIn)`; skip if
     `amountIn * qUsd / 10**qDec < MIN_CHUNK_USD`.
   - `minOut = ceil(amountIn * qUsd / 10**qDec * WAD / P * (BPS - route.maxSlippageBps) / BPS)`.
   - Kind 0 (V2): native `swapExactETHForTokens{value: amountIn}(minOut, tokens, this, block.timestamp)`;
     ERC-20 `swapExactTokensForTokens(amountIn, minOut, tokens, this, block.timestamp)`.
     Kind 1 (V3 SmartRouter): native first `IWETH(wbnb).deposit{value: amountIn}()`; then approve exactly
     `amountIn` and call `exactInput(ExactInputParams{path: abi.encodePacked(t0, f0, t1, f1, …), recipient: this,
     amountIn, amountOutMinimum: minOut})`. Reset the approval to 0.
   - Measure `out` by the bStock balance delta; require `out >= minOut`.
   - Take `amountIn` from the two buckets in proportion; split `out` the same way into
     `pendingStakerStock` and `pendingCushionStock`. `_spend(amountIn)`; `lastConvertTime = lastConvertSuccess = now`.
   - **Fallback.** If `now > lastConvertSuccess + NO_ROUTE_FALLBACK` (7 days) and
     `stabilityPool.totalDeposits() > 0`, pay `pendingStakerQuote` to stakers in the quote:
     native is wrapped to WBNB; approve; `stabilityPool.addExtraReward(amount)` (SPEC-CORE §4). The
     cushion's quote stays pending. Revenue is therefore never stranded for stakers.
6. **Compound the cushion.** `(st, rw, ex) = stabilityPool.claim(this)`; restake `rw` with
   `stabilityPool.deposit(rw)`; `pendingCushionStock += st` (and `_noteInflow(st)` if the quote is the
   bStock); `ex` (quote rewards) joins `pendingCushionQuote` after `_noteInflow` (unwrap WBNB first for native).
7. **Staker rewards.** If `pendingStakerStock > 0` and `stabilityPool.totalDeposits() > 0`:
   approve; `s = pool.mintDollar(pendingStakerStock, 1, this)`; `stabilityPool.addReward(s)` (streamed
   over 3 days, SPEC-CORE §4). On revert (sell zone, backing under 100%, cap, pause, stale price or
   price jump) the bStock stays pending.
8. **Cushion.** If `pendingCushionStock > 0`: `pool.mintDollarAndStake(pendingCushionStock, 1, this)`.
   The vault's own StabilityPool position is the cushion: protocol-owned staked sUSD. On revert the
   bStock stays pending and `cover` can still use it (§7.7).
9. **Cover** (§7.7).

`mintDollar` and `mintDollarAndStake` price sUSD at the oracle (less the 0.1% sUSD mint fee, which stays in
the market), so a `minOut` of 1 is enough; the
oracle-bounded `minOut` of step 5 protects the swap. One `cycle()` moves at most one chunk; its gas
with a real `dispatch()` is measured against the Flap Trigger Service's 2,000,000-gas callback limit
(TEST-PLAN FT-30), in case the service is used later.

### 7.7 Cover

```
cover():
    st = pool.state()
    if !st.mintPriceFresh: revert StalePrice()
    if st.backing >= WAD: return (0, 0)                     // V >= S
    need = st.dollarSupply - st.valueUsd + 1                // USD
    // 1. cushion bStock first: raise V without minting
    q = min(pendingCushionStock, ceil(need * WAD / st.price))
    if q > 0: approve; pool.donateCollateral(q); pendingCushionStock -= q; need -= min(need, q * price / WAD)
    // 2. then retire staked cushion sUSD: lower S
    amt = min(need, stabilityPool.depositOf(this))
    if amt > 0: stabilityPool.withdraw(amt, this); pool.retireDollar(amt)
    totalCovered += value; emit Covered(q, amt, st.backing)
```

Donating bStock raises `V`; retiring sUSD lowers `S` with no payout. Both move the cushion's value to
the market while backing is under 100%, and nothing else. The cushion is never paid to anyone else: no
function moves it out of the market except `cover`.

### 7.8 Views

```solidity
function inventory() external view returns (uint256);
function circulating() external view returns (uint256);              // totalSupply - inventory (= xSTOCK supply)
function cushion() external view returns (uint256 staked, uint256 pendingStock);
function taxSplit() external view returns (uint16 more, uint16 staker, uint16 cushion);   // effective now
function pendingRevenue() external view returns (uint256 unsplit, uint256 more, uint256 stakerQuote,
                                                 uint256 cushionQuote, uint256 stakerStock, uint256 cushionStock);
function marketInfo() external view returns (MarketInfo memory);
// MarketInfo: pool state, band, fees, tax split, circulating, inventory, navAtExhaustion, cushion, price age,
//             mintOpen (leverage mint allowed now), redeemOpen (price fresh)
function accountInfo(address account) external view returns (AccountInfo memory);
// AccountInfo: token balance, staked sUSD, liquid sUSD, pending (stock, reward, extra), operatorBlocked, value at NAV
```

`navAtExhaustion = (mintCap / T) * WAD / totalSupply`: the NAV below which a market filled to its cap at
target leverage could no longer be refilled from inventory ($0.125 in §11). The vault also exposes the
market addresses (`pool()`, `stabilityPool()`, `dollarToken()`, `leverageToken()`, `stock()`,
`taxToken()`, `launcher()`, `quoteToken()`); it never lets the UI write to them directly.

### 7.9 `description()`

Live text, cheap enough for `eth_call`. It must name every fee and every recipient `[EX]`:

- "Circulating {circulating} {symbol} (= xSTOCK held by this vault). Inventory {inventory} reserved for
  1:1 mints, not owned by anyone (Flap Token Dock). MORE market vault for {symbol} on {stock}, {tier}."
- "Tax {taxBps/100}% buy and sell, permanent. Flap protocol fee: {feeRate} of the tax. Flap commission
  to MORE ({commissionReceiver}): {commissionBps/100}% of the remainder."
- "This vault receives the rest: {more}% to MORE, {staker}% to sUSD stakers as rewards, {cushion}% to
  the market cushion (staked sUSD owned by the market). Split frozen at open; MORE's share can only fall."
- "Mint and redeem fee {mintStaker+mintTreasury}/100 % each way: {stakers}% to stakers, {MORE}% to MORE.
  Funding: {fundingTreasury}% of funding to MORE, the rest to stakers."
- "Cushion {cushion} sUSD + {pending} bStock; covered so far {totalCovered}. Revenue so far {totalRevenue};
  paid to MORE {totalToMore}. Upgrades: Flap Guardian only. MORE settings: 24 h timelock, which the Flap
  Guardian can cancel."

`feeRate` and `commissionBps` are read from the tax processor (`feeConfigV2()`, `commissionBps()`) with
`try/catch`; on failure the text says "see Flap tax info".

### 7.10 `vaultUISchema()`

`vaultType` "MoreMarketVault". Methods (inputs in units of 18 decimals unless shown):

| name | inputs | approvals | write |
|---|---|---|---|
| `depositLeverage` | `stockIn`, `minOut` | none in the schema (`ApproveAction` knows only `taxToken`/`lpToken`; the custom Vault UI approves the declared bStock) | yes |
| `redeemLeverage` | `tokenIn`, `minStockOut` | `("taxToken", "tokenIn")` | yes |
| `depositDollar` | `stockIn`, `minSOut` | as `depositLeverage` | yes |
| `unstake` | `amount` | none | yes |
| `redeemDollar` | `sIn`, `minStockOut`, `minReserveOut` | none | yes |
| `unstakeAndRedeem` | `amount`, `minStockOut`, `minReserveOut` | none | yes |
| `claimYield` | none | none | yes |
| `pairExit` | `tokenIn`, `minStockOut`, `minReserveOut` | `("taxToken", "tokenIn")` | yes |
| `cycle` | none | none | yes (keeper) |
| `cover` | none | none | yes (keeper) |
| `sync` | none | none | yes (keeper) |
| `marketInfo` | none | outputs | no |
| `accountInfo` | `account` | outputs | no |

The Vault UI declares the bStock in `externalContracts` (one per whitelisted bStock per chain) and
approves it to `context.vaultAddress`; the market token is `context.tokenAddress`.

### 7.11 Guardian function

`rescue(address token, address to, uint256 amount)`: Guardian only. Never the market token below
`inventory` (counting the dock balance), never the quote below `accountedQuote`, never bStock below
the pending stock buckets, never xSTOCK or sUSD (xSTOCK is all owned by circulating market tokens;
the cushion is a StabilityPool position, not a balance). `ExceedsExcess()` otherwise.

### 7.12 Events and errors

```solidity
event RevenueBooked(uint256 amount, uint256 accountedQuote);
event RevenueSplit(uint256 amount, uint256 toMore, uint256 toStakers, uint256 toCushion);
event MorePaid(address indexed to, uint256 amount);
event Converted(uint256 quoteIn, uint256 stockOut, uint256 minOut, uint256 quoteUsd, uint256 price);
event StakerQuotePaid(uint256 amount);
event StakerRewardAdded(uint256 stockIn, uint256 sUsd);
event CushionStaked(uint256 stockIn, uint256 sUsd);
event CushionCompounded(uint256 stockGain, uint256 rewardRestaked, uint256 extraGain);
event Covered(uint256 stockDonated, uint256 sUsdRetired, uint256 backingBefore);
event LeverageDeposited(address indexed account, uint256 stockIn, uint256 tokenOut);
event LeverageRedeemed(address indexed account, uint256 tokenIn, uint256 stockOut);
event DollarDeposited(address indexed payer, address indexed account, uint256 stockIn, uint256 sOut);
event PairExited(address indexed account, uint256 tokenIn, uint256 sBurned, uint256 stockOut, uint256 reserveOut);
event StepSkipped(uint8 step, bytes reason);

error WrongToken(address token); error WrongReserveAmount(uint256 got, uint256 expected);
error ReceivedLessThanSent(uint256 received, uint256 sent); error AlreadyInitialized(); error NotFactory();
error InventoryExhausted(uint256 needed, uint256 available); error TaxedTransfer(); error NotRouter();
error StalePrice(); error ZeroAmount(); error ExceedsExcess(); error TransferAmountMismatch();
```

### 7.13 Permissioned functions that do not accept the Guardian (By Design)

Flap's base says every permissioned vault function must also accept the Guardian `[EX]`. Five
functions are restricted to a system caller and give that caller no admin power; the Guardian gains
nothing by calling them, and allowing it would let it forge accounting. The natspec of each says so,
and the code-audit answer is **By Design**:

| Function | Caller | Why only that caller |
|---|---|---|
| `MarketLauncher.depositFrom(account, side, amount)` | the factory | credits `account` with bStock the factory has just moved in; any other caller could credit escrow it did not pay |
| `MarketLauncher.addBudgetFrom(account, kind, amount)` | the factory, for the creator | same, for creator budgets |
| `MarketLauncherFactory.recordOpen(token)` | a launcher of this factory, once | indexes the launcher's own token |
| `MarketVault.pairExitFor(account, …)` | the MarketRouter | burns `account`'s sUSD as operator; the router passes its own `msg.sender` as `account` |
| `MarketVault.cycleStep(uint8)` | the vault itself | self-call only, so each `cycle()` step reverts alone; gives no admin power, and anyone (the Guardian included) runs it through `cycle()` |

Every other permissioned function (`rescue`, `cancel`, whitelist, upgrades) accepts the Guardian.

---

## 8. MarketRouter (Mini App periphery)

The Mini App may approve ERC-20s only to fixed spenders (`docs/research/flap-ui.md` §3.3). Launch
escrow and creator top-ups use the factory (§3.5). Trading uses this router: stateless, immutable (it
stores only `vaultFactory`), no admin, no balances between calls.

```solidity
function depositLeverage(address vault, uint256 stockIn, uint256 minOut) external returns (uint256 tokenOut);
function depositDollar(address vault, uint256 stockIn, uint256 minSOut) external returns (uint256 sOut);
function redeemLeverage(address vault, uint256 tokenIn, uint256 minStockOut) external returns (uint256 stockOut);
function pairExit(address vault, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
    external returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);
```

Each function requires `vaultFactory.vaultOf(IMarketVault(vault).taxToken()) == vault` (`UnknownVault()`),
pulls the user's bStock or market token (fixed spender = router), calls the vault, and forwards every
output to `msg.sender` in the same call. `depositDollar` uses `depositDollarFor(msg.sender, …)`;
`pairExit` uses `pairExitFor(msg.sender, …)`. Actions that need no approval (unstake, redeem sUSD,
claim, cycle, cover, sync) go straight to the vault, which the Mini App reaches through a resolver
(`MarketLauncherFactory.vaultAt(uint256)`); the market token for the router approval is reached
through `MarketLauncherFactory.tokenAt(uint256)`.

---

## 9. Money

### 9.1 Who pays what, and where it goes

| Flow | Payer | Amount | Recipient | Contract |
|---|---|---|---|---|
| Salt lock | creator | `SALT_LOCK_FEE()` (0.005 BNB) | Flap | Portal |
| Market token pool quote | creator | `poolQuote` (§4.6) | the Flap pool (LP burned) | Portal |
| Backing of pool market tokens | creator | `backingUsed` bStock | LeveragePool collateral (leverage side) | launcher → pool |
| Launch fee | creator | `ceil((L* + Dm) × 1%)` bStock | MORE (`Treasury.feeRecipient`) | launcher |
| Market token mint and redeem | user | 0.3% + 0.1% of the bStock each way | stakers (bStock gain, streamed) / MORE | LeveragePool |
| sUSD redeem | user | 0.1% (default) + stale spread when the price is over 120 s old | stays in the pool (xSTOCK equity) | LeveragePool |
| Funding | leverage side | 15% / 8% / 2% per year on `S` (SPEC-CORE §3.5) | 90% stakers, 10% MORE | LeveragePool |
| Tax: Flap protocol fee | traders | 10% of the tax (tax ≤ 3%) | Flap | tax processor |
| Tax: commission | traders | 6% of the post-fee remainder at 1% tax; `60000/taxBps` bps above | MORE (`commissionReceiver`) | tax processor |
| Tax: vault share | traders | the rest | MarketVault → 0% MORE, 80% stakers (sUSD rewards), 20% cushion (staked sUSD) | MarketVault |

The approved design said the commission is "paid out of Flap's protocol fee". The fork measurement
says otherwise: it is taken from the remainder, so it reduces the vault's share `[R §4.1]`.

All MORE rates are read from `Treasury` and adjustable under its fixed maxima through the 24 h timelock
(SPEC-CORE §8), except the launch fee (snapshotted per launch) and the vault tax split (frozen per
market, §7.6). MECHANISM §7 lists every adjustable parameter with its maximum.

### 9.2 Tax split per $1,000,000 of taxed volume (deployed default: model A)

Model A (default): `commissionOn = true`, `Treasury.taxMoreBps = 0`. MORE earns only Flap's own
commission, about 5.4 bps of taxed volume at every tax rate, which is Flap's vault-commission guidance.

| Tax (buy = sell) | Tax | Flap fee | Commission → MORE | Vault | → stakers 80% | → cushion 20% | MORE, bps of volume |
|---|---|---|---|---|---|---|---|
| 1% (default) | 10,000 | 1,000 | 540 (6%) | 8,460 | 6,768 | 1,692 | 5.4 |
| 2% | 20,000 | 2,000 | 540 (3%) | 17,460 | 13,968 | 3,492 | 5.4 |
| 3% | 30,000 | 3,000 | 540 (2%) | 26,460 | 21,168 | 5,292 | 5.4 |

Model B (alternative, a different factory deployment): `commissionOn = false`; the vault receives the
whole post-fee remainder (9,000 at 1% tax) and takes MORE's share by Flap's formula,
`taxMoreBps = taxBps <= 100 ? 600 : 60000 / taxBps` (540 at 1% tax, again 5.4 bps). Under either model
the cap is relative to the token's tax rate (§7.6), and the Treasury's hard maximum for `taxMoreBps` is 600.

Market-token volume on Flap tends to fade within a week, so the design does not depend on tax; the
durable revenue is funding (MORE keeps 10% of it) and the mint/redeem fee on assets that stay in each market.

### 9.3 Price parity of the market token

The Flap pool opens at NAV. Afterwards arbitrage holds it near NAV: if the pool trades above NAV, mint
through the vault (0.4% fee) and sell in the pool (tax plus the 0.25% PancakeSwap fee); if below, buy
in the pool and redeem through the vault. At 1% tax the no-arbitrage band is about ±1.65% around NAV.
The band holds only while vault mints and redeems are open: when the price is over 120 s old, in a
price-jump confirmation window, below the buy line (mints closed) or with the StabilityPool short
(`DeleverLiquidityShort`), the pool can drift further. `marketInfo()` reports `mintOpen` and
`redeemOpen` so the UIs can say so.

---

## 10. Governance and roles (Flap side)

| Contract | Function | Allowed |
|---|---|---|
| `MarketLauncherFactory` | `addStock`, `removeStock` | Flap Guardian (initial list in the constructor) |
| `MarketLauncherFactory` | `upgradeVaultImplementation` (launcher beacon), `applyUpgrade` | Flap Guardian |
| `MarketVaultFactory` | `upgradeVaultImplementation` (vault beacon), `applyUpgrade` | Flap Guardian |
| `MarketLauncher` | `cancel` | creator or Guardian, before open |
| `MarketLauncher` | `abort`, `open`, `settle`, `settleMany` | anyone |
| `MarketLauncher`, `MarketVault` | `rescue` (excess only) | Guardian |
| `FlapConfig` | `setQuote`, `setRoute`, `setStockQuoteEnabled(true)` | 24 h timelock |
| `FlapConfig` | `disableQuote` (new launches only), `setStockQuoteEnabled(false)` | MORE pauser, timelock or Guardian |
| core `MarketRegistry` | pause new mints (also blocks `open()` and new launchers) | MORE pauser, timelock or Guardian |
| core `Treasury` | fee rates and recipient | 24 h timelock |
| core `RiskConfig` | listing, caps, ceilings, feeds, routes | as SPEC-CORE §7 (loosening: timelock; tightening: also pauser and Guardian) |

- **Timelock.** One OpenZeppelin `TimelockController`, `minDelay = 86_400`, proposers = [MORE multisig,
  Flap Guardian], cancellers = [MORE multisig, Flap Guardian], executors = anyone, admin = none. The
  Guardian can therefore veto any queued MORE change during the 24 h delay, and propose its own. The
  core constructors check the Guardian's roles (SPEC-CORE §9). `vault.description()` states this.
- Nobody can block a redeem, an escrow refund after failure, a settlement after open, a StabilityPool
  withdrawal or a claim. The only escrow restrictions are `withdrawLock` and the open window (§4.4).
- MORE keeps no upgrade path. Factories are immutable; launchers and vaults upgrade only through the
  Guardian-owned beacons, as Flap requires `[R §6.2]`, optionally behind `upgradeDelay` (§12).
- Keepers have no role. `cycle`, `cover`, `sync`, `settle`, `settleMany`, `open`, `abort` and the core's
  `rebalance`, `accrue` and `pokePrice` are permissionless. The Flap Trigger Service (0.0002 BNB per
  callback, 2M gas) is an optional later addition.
- Admin function names avoid Flap's forbidden wallet names (`execute*`, `multicall`, `setConfig`,
  `setSplit`, `upgradeTo*`). No admin function appears in any UI.

---

## 11. Worked numbers

Assumptions: NVDAB `P = $130` (the Atlas feed read $133.15 on 2026-12-10), BNB market price $450
(Chainlink read $449.09), Flap's static BNB price $600 `[CHAIN-1210]`, so `r = 0.75` for BNB and
`r = 1` for USDT; `initialNav = $1`; multiplier `m = 1` (the conservative case; MORE proposes
`m = 0.1`, shown as a variant); `capacityUsd = $100,000`; `supplyMultiple = 4`, so
`totalSupply = 400,000` market tokens; launch fee 1%.

### 11.1 The floor and the pool slice

With the pool at NAV (`poolToken × NAV0 = poolQuote × qMkt`), Flap's creation floor
`poolQuote × qFlap ≥ 750 × m × totalSupply / poolToken` becomes

```
poolToken × NAV0  ≥  sqrt(750 × m × totalSupply × NAV0 × r)  =  sqrt(750 × m × supplyMultiple × capacityUsd × r)
pool share       =  poolToken / totalSupply
graduation       :  sqrt(1500 × m × supplyMultiple × capacityUsd × r)   (not needed; display only)
```

`supplyMultiple = 4` doubles the floor cost compared with a supply of `capacity / NAV0`.

| capacityUsd (supply) | m | stable quote (`r = 1`) | BNB quote (`r = 0.75`) | pool share (BNB) | Mini App suggested deposit (`r = 1`, +15%) |
|---|---|---|---|---|---|
| $50,000 (200,000) | 1 | $12,247.45 | $10,606.60 | 5.30% | $14,084.57 |
| $100,000 (400,000) | 1 | $17,320.51 | $15,000.00 | 3.75% | $19,918.58 |
| $250,000 (1,000,000) | 1 | $27,386.13 | $23,717.08 | 2.37% | $31,494.05 |
| $100,000 (400,000) | 0.1 | $5,477.23 | $4,743.42 | 1.19% | $6,298.81 |
| $250,000 (1,000,000) | 0.1 | $8,660.25 | $7,500.00 | 0.75% | $9,959.29 |

At open the slice is these minimums plus 2% (`OPEN_FLOOR_HEADROOM_BPS`). The creator pays the slice
twice: once as quote (locked in the LP) and once as bStock backing (held in the market as the pool
tokens' equity).

### 11.2 The creator's deposits and the slice at open (fixture `F2X`, native BNB)

Mini App sizing at `r = 1` + 15%: $19,918.58, so `backingStock = 154` bStock and `quoteBudget = 45` BNB;
`feeStock = 7.7` bStock (`100,000 / 130 × 1% = 7.6923`). Creation checks (§3.4 step 10, `P0 = 130`,
`r = 0.75`, +10%): backing ≥ 126.923 bStock, quote ≥ 36.667 BNB, fee ≥ 7.6923 bStock, and
`15,000 × 2 = 30,000 ≤ 50,000` (half the capacity): all pass.

At open (`P = 130`, BNB $450):

```
poolTokenMin = sqrt(750 × 400,000 × 0.75) × 1.02 = 15,000 × 1.02 = 15,300 market tokens   (3.825% of supply)
poolToken    = min(154 × 130, 15,300)            = 15,300
backingUsed  = 15,300 / 130                      = 117.692308 bStock   (refund 36.307692)
poolQuote    = 15,300 / 450                      = 34 BNB              (refund 11 BNB)
Flap value   = 34 × 600                          = $20,400
floor        = 750 × 400,000 / 15,300            = $19,607.84          → meets the creation floor
graduation   = 1,500 × 400,000 / 15,300          = $39,215.69          → not graduated (display only)
```

The same launch with USDT (`F2X-USD`, mainnet default): `poolToken = 17,320.51 × 1.02 = 17,666.918`,
`backingUsed = 135.899371`, `poolQuote = 17,666.918` USDT (budget 20,000; refund 2,333.08), floor
$16,980.89.

Sensitivity: the slice does not depend on `P`; only `backingUsed` does. With `b = 154` the floor holds
while `154 × P ≥ poolTokenMin × NAV0`: down to `P = $99.35` (−23.6%) with BNB, or `$114.72` (−11.8%) with
USDT. If Flap corrects its static BNB price to the market ($450, `r = 1`), the BNB launch needs the USDT
numbers, which the `r = 1` sizing already covers.

### 11.3 Matching (`F2X`, 2x, native)

Escrow: leverage side Alice 120 + Bob 80 (`Ltot = 200`); dollar side Carol 240 + Dave 160 (`Dtot = 400`).

```
Ldem = 400 / 1 − 117.692308                = 282.307692
Lcap = 100,000 / (2 × 130) − 117.692308    = 266.923077
Lfee = (7.7 / 1% − 117.692308 × 1) / 2      = 326.153846
L*   = min(200, 282.31, 266.92, 326.15)    = 200          leverage refund 0
lev  = 200 + 117.692308                    = 317.692308
Dm   = 317.692308                          dollar refund 82.307692 (Carol 49.384615, Dave 32.923077)
C = 635.384615, V = $82,600, E = $41,300, S = 41,300 sUSD (Carol 24,780, Dave 16,520), L = 2.000, CR = 2.000
xOut = 41,300; poolToken 15,300; userX 26,000 (Alice 15,600, Bob 10,400); inventory 358,700
launch fee = 1% × (200 + 317.692308) = 5.176923 bStock ($673); fee refund 2.523077
```

Creator's total cost: 0.005 BNB + 34 BNB ($15,300) + 117.692308 bStock ($15,300) + 5.176923 bStock ($673),
about $31,276 for an $82,600 market; 11 BNB and 38.830769 bStock come back.

1.5x (`F15X`, `Dtot = 200`, Carol 120, Dave 80): `Ldem = 282.307692`, `Lcap = 100,000 / 195 − 117.692308 = 395.128205`,
`L* = 200`, `Dm = 158.846154`, dollar refund 41.153846; `C = 476.538462`, `V = $61,950`, `E = $41,300`,
`S = 20,650`, `L = 1.500`, `CR = 3.000`; launch fee 3.588462 bStock.

Short dollar side, 2x (`FSHORT`, `Dtot = 250`, Carol 150, Dave 100): `Ldem = 132.307692 = L*`, leverage
refund 67.692308 (Alice 40.615385, Bob 27.076923); `userX = 17,200` (Alice 10,320, Bob 6,880); launch fee
3.823077.

Variant `m = 0.1` (`FM01`, `backingStock = 48.5`, `quoteBudget = 14` BNB): `poolToken = 4,838.284820` (1.21%),
`backingUsed = 37.217576`, `poolQuote = 10.751744` BNB; with the `F2X` escrow `L* = 200`, `Dm = 237.217576`,
`S = 30,838.28`.

### 11.4 After open (2x state of §11.3)

- **Market token mint**, 10 bStock: fee 0.04 (0.03 to stakers, streamed; 0.01 to MORE), net 9.96 =
  $1,294.80, `tokenOut = 1,294.80`; `L` after = 1.970 (≥ 1.85); inventory 358,700 → 357,405.20.
- **Headroom**: leverage side can add `41,300 / 0.85 − 41,300 = $7,288.24` of equity before the buy line;
  dollar side `0.1 × 41,300 = $4,130` before the sell line (SPEC-CORE §11.6).
- **Inventory**: `navAtExhaustion = (100,000 / 2) / 400,000 = $0.125`; a full 2x market can be refilled
  from inventory until NAV falls 87.5%.
- **One cycle** (USDT quote), 1,000 USDT of vault revenue: MORE 0; stakers 800, cushion 200; one chunk
  ($1,000 cap) at `P = 130`: expected 7.6923 bStock, `minOut` (100 bps) 7.6154; stakers' 6.1538 bStock →
  800 sUSD of rewards streamed over 3 days; cushion's 1.5385 bStock → 200 sUSD staked by the vault.
- **Cover**: `V = $40,000`, `S = 41,000` (backing 97.6%), the vault holds 5 pending cushion bStock at
  `P = 100` and 1,500 staked sUSD. `need = $1,000`: `cover()` donates 5 bStock (`V = 40,500`), then retires
  500 sUSD (+1 wei): `S = 40,500`, backing 100%.

---

## 12. Open Flap questions as configuration

| Question | Default (safe) | Setting | If Flap answers otherwise |
|---|---|---|---|
| Can a launch use the bStock as the pool quote? | No. Mainnet: USDT; testnet: native BNB (NVDAB is not an enabled Portal quote `[R §3.4]`). | `FlapConfig.setStockQuoteEnabled`, per-launch `quoteToken` | Turn it on; the creator pays the quote in bStock, the vault skips conversion. Flap's static price for the bStock drifts from the market; the `r` term in §4.6 handles it. |
| Can almost all supply go to the vault as inventory? | Yes: about 96% (pool share 3.8% in §11) `[R §12.8]`; share bounds 0-50%. | factory immutables `minPoolShareBps`, `maxPoolShareBps`, `supplyMultiple` | If Flap requires a larger pool share, set `minPoolShareBps`; the creator's cost grows to `share × supply × NAV0`. |
| Is the commission 6% of the tax or of Flap's fee? | Measured: of the post-fee remainder, taken from the vault's slot. | factory immutable `commissionOn` | Model B (§9.2): `commissionOn = false`, vault takes Flap's formula. |
| MORE's cut against Flap's ~0.06%-of-volume guidance | Model A: commission only, 5.4 bps at every tax rate; vault MORE share 0. | `commissionOn`; `Treasury.taxMoreBps` (max 600, capped per tax rate, frozen per market) | Model B. |
| May the vault call MORE contracts? | Yes (pool, StabilityPool, Treasury, FlapConfig, RiskConfig). No protocol restriction was found `[R §13]`; `receive()` stays light and `newVault` never calls the token. | none | Fallback: a pure revenue vault forwarding to a fixed MORE address, inventory via `Distribution{EXPLICIT}` to a MORE desk contract. Needs a new vault factory; not built until Flap answers. |
| `taxDuration` bounds | `type(uint32).max` | factory immutable `taxDuration` | Deploy the factory with Flap's maximum. |
| Tax range | 1% default, 1-3% allowed, buy = sell | factory immutable `maxTaxBps` | Change before audit. |
| Floor multiplier | 1x assumed in all sizing; 0.1x proposed | Portal (`setLauncherFactoryMultiplier`, `setVaultFactoryMultiplier`), read live | Lower `m` lowers the creator's cost by `sqrt(m)`. |
| Inventory in the Token Dock | yes (as Flap's StakeMine example); MORE tokens have no dividend slot | `MarketVaultFactory` immutable `dockInventory` | Deploy with `false` to keep the inventory in the vault. |
| Guardian powers over MORE's core settings | Guardian is a proposer and canceller of MORE's timelock and holds the pauser's tightening powers, but cannot change a live market's oracle or loosen limits without the 24 h delay | timelock roles at deployment | If Flap requires direct Guardian setters, `onlyTimelock` also admits the Guardian; MECHANISM §8 then says "the Guardian can change a live market's oracle instantly". |
| Delay on Guardian beacon upgrades | 0 (Flap's standard) | factory immutable `upgradeDelay` | 48 h if Flap agrees: upgrades are queued and applied by the Guardian after the delay. |
| `msg.value` field in `launcherDataSchema` | declared | schema | Drop the row. |
| Launcher `description()` `quoteToken` meaning | the bStock (what contributors escrow) | display only | Switch to the pool quote and append `escrowToken`. |
| `graduationFloorV2` (no launcher) multiplier at creation | assumed to be the vault factory's | none | Use `graduationFloorV2ForLauncher` with the launcher's predicted address, if the Portal accepts an unregistered launcher. |
| Full-screen Vault UI | requested | UI manifest | 768 px fallback. |

---

## 13. Deviations from the approved design

1. **`open()` order.** The vault is created by the Portal inside the launch, so `open()` binds the pool
   to the vault's predicted address, seeds (xSTOCK minted to that address), stakes the dollar side,
   then launches last; the leverage side's market tokens leave the vault's inventory inside the launch.
   Same result, one atomic transaction.
2. **Dollar-side staking.** sUSD is staked in one launcher-owned StabilityPool position at open and
   moved into each contributor's own position by `settle`/`settleMany` (anyone) or `withdraw`. Leverage
   tokens are likewise claimed, not pushed.
3. **Creator's pool backing counts as leverage-side value** in the opening rule.
4. **MORE's tax share.** The approved design has the vault pay 10% of its share to MORE in addition to
   Flap's commission. The default here is Flap's commission only (5.4 bps of volume, Flap's guidance),
   with stakers 80% and cushion 20% of the vault's share (§9.2). The split is frozen per market.
5. **Commission source.** Measured to come out of the vault's remainder, not Flap's fee (§9.1).
6. **Quotes.** Testnet also has an enabled ERC-20 quote ("USD"); mainnet defaults to USDT while the
   bStock is not an enabled quote.
7. **No double fee.** The 0.3% + 0.1% market-token fee is charged once, by the core pool.
8. **Whitelist removal** also stops `open()` of launches that have not opened; `abort()` refunds them.
9. **Two added contracts:** `FlapConfig` and `MarketRouter`.
10. **Supply** is `supplyMultiple × capacity / NAV0` (4x by default), so a full market can be refilled
    until NAV falls 87.5%. The creator's floor cost doubles compared with 1x.
11. **Pool slice from the floor.** The slice is Flap's floor minimum plus 2%; unused creator backing is
    refunded. Creation requires deposits that can open at today's prices, and `abort()` exists.
12. **Escrow lock** is `withdrawLock` (up to 1 day) plus `OPEN_WINDOW` (4 days).
13. **Fallback payment of the stakers' tax share in the quote** after 7 days without a conversion.

---

## 14. Invariants (each becomes a test)

Launcher:
1. Before open: `stock.balanceOf(launcher) >= stockAccounted = Ltot + Dtot + backingStock + feeBudget (+ quoteBudget if the quote is the bStock)`;
   quote balance (native or ERC-20) `>= quoteBudget`.
2. After open: bStock owed (`levRefundLeft + dolRefundLeft + creatorStockRefund`) ≤ balance;
   market tokens owed (`levTokenLeft`) ≤ balance; quote owed (`creatorQuoteRefund`) ≤ balance.
3. Sum of market tokens paid to the leverage side `== userX` once all have settled; refunds sum to
   exactly `Ltot − L*` and `Dtot − Dm`; the stakes moved sum to the launcher's position at open plus its gains.
4. `open()` either completes every step or changes nothing.
5. Escrow can leave the launcher only through `withdrawEscrow`/`withdraw`/`withdrawTo`/`settle` to its
   owner (or the owner's chosen `to`), or as `lev + Dm` into the pool and `launchFee` to MORE in `open()`.
6. If `status() == Ready` and `openBlocker() >= 10`, `abort()` succeeds; afterwards every account can
   withdraw its full escrow at once.

Vault:
7. `inventory + leverageToken.totalSupply() == totalSupply` at all times after `initializeDistribution`.
8. `leverageToken.balanceOf(vault) == leverageToken.totalSupply()` (all xSTOCK is held by the vault).
9. Market tokens held (dock balance + vault balance) ≥ `inventory`.
10. Quote balance ≥ `accountedQuote` ≥ `unsplitQuote` + the pending quote buckets (+ the pending
    stock buckets when the quote is the bStock).
11. A market-token mint or redeem through the vault moves exactly as many market tokens as xSTOCK.
12. `receive()` never reverts on a revenue delta and makes no call other than a `balanceOf`.
13. No vault function moves value out of the market except user payouts to `msg.sender`/`account`,
    MORE's tax share, the swap input and the stakers' quote fallback; the cushion leaves only through `cover`.
14. MORE's effective tax share never exceeds the frozen `taxMoreBps`.

Factories:
15. `newVault` reverts for any caller but the Portal, for any launcher not created by the paired
    factory, for a quote without a route, and for any launch shape other than §5.2, before deploying anything.
16. Only the Guardian can change the whitelist or upgrade a beacon; implementation state survives an upgrade.

---

## 15. Files, sizes, build and deployment

### 15.1 Files

```
contracts/src/flap/                      Flap bases, unmodified (14 files, commit 29334f6)
contracts/src/launch/
  LaunchTypes.sol                        §2.1
  LaunchMath.sol                         external linked library: slice, matching, quote, fee, settlement shares (§4.6, §4.8)
  FlapConfig.sol                         §2.3
  MarketLauncherFactory.sol              §3
  MarketLauncher.sol                     §4
  LauncherInfo.sol                       external linked library: description(), preview(), withdrawableOf, openBlocker body
  MarketVaultFactory.sol                 §6
  MarketVault.sol                        §7
  VaultCycleLib.sol                      external linked library: cycle() conversion (V2/V3) and fallback
  MarketVaultInfo.sol                    external linked library: description(), vaultUISchema(), marketInfo()
  MarketRouter.sol                       §8
  interfaces/ IPortalReads.sol IFlapTaxToken.sol ITaxProcessor.sol IMarketLauncher.sol IMarketVault.sol
              IFlapConfig.sol IMarketVaultFactory.sol ISmartRouter.sol IWETH.sol ITokenDock.sol
contracts/src/mocks/MockSwapRouter.sol   §17 (testnet only)
```

`IPortalReads` declares `launchQuoteConfig`, `graduationFloorV2`, `graduationFloorV2ForLauncher`,
`getSaltLock`, `getLaunchAllocation`, `launcherFactoryMultiplier`, `version` and the
`GraduationFloorParams` / `GraduationFloorResultV2` structs exactly as in `[R §3.1]`.
`IFlapTaxToken`: `taxProcessor()`, `mainPool()`, `quoteToken()`, `taxRate()`. `ITaxProcessor`:
`dispatch()`, `feeConfigV2()`, `commissionBps()`, `commissionReceiver()`.
`ISmartRouter`: `exactInput((bytes,address,uint256,uint256))`.

### 15.2 Requirements on the core

- `MarketRegistry.globalMintPaused()`, `stockMintPaused(address)` and `mintsPaused(address)` are public.
- `MarketParams.extraRewardToken`, `StabilityPool.moveDeposit`, `addExtraReward`,
  `LeveragePool.donateCollateral` and the price guard (SPEC-CORE §2, §3, §4).
- `OracleLib` (SPEC-CORE §2) is importable by `MarketLauncher`, `MarketLauncherFactory`, `FlapConfig`
  and `MarketVault`.
- `MarketRegistry.setCreatorAuthority(marketLauncherFactory, true)` through the timelock (24 h) before
  the first launch.

### 15.3 Deployment order

1. Core (SPEC-CORE §14), including the TimelockController with the Guardian as proposer and canceller;
   then `FlapConfig` with the router allowlist, quotes and routes of §2.3.
2. Implementations: `MarketLauncher`, `MarketVault` (initializers disabled); linked libraries.
3. With deployer nonce `n`: `MarketVaultFactory` at `n` with `launcherFactory = computeCreateAddress(deployer, n + 1)`,
   then `MarketLauncherFactory` at `n + 1`; its constructor checks the pairing.
4. `MarketRouter(vaultFactory)`.
5. Registry creator authority (timelock), RiskConfig listing of each bStock.
6. Flap: audit, then enable **both** factories: `setLauncherFactoryMultiplier(launcherFactory, m, true)`
   and `setVaultFactoryMultiplier(vaultFactory, m, true)`. The vault factory must pass the audit and be
   enabled for its floor multiplier, for Vault UI binding and for the Low Risk badge, which are per vault
   factory. Post factory addresses and `standard-input.json`, identical to the audited build.

### 15.4 Sizes and build

Solidity 0.8.26, `evm_version = cancun`, optimizer on, `via_ir = false` (`contracts/foundry.toml`).
Expected runtime sizes (limit 24,576 bytes) with the splits of §15.1 planned from the first commit:
MarketLauncher 14-18 KB (matching and settlement in `LaunchMath`, views and JSON in `LauncherInfo`),
MarketVault 14-18 KB (conversion in `VaultCycleLib`, text and schema in `MarketVaultInfo`), each factory
8-12 KB, FlapConfig 7 KB, MarketRouter 4 KB. `open()` passes its state through one memory struct
(`OpenState`) to stay clear of stack-too-deep without `via_ir`. CI runs `forge build --sizes` on every
commit, and a size test fails above 24,000 bytes.

---

## 16. Test plan

The full plan, with fixtures from §11 and every name from this document, is `TEST-PLAN.md`. Minimum
before Flap's step 1: every contract of §15.1 exists, all unit and invariant tests pass, and the fork
tests FT-01 to FT-31 pass on the testnet fork (and the mainnet fork where marked).

---

## 17. Testnet mock: `MockSwapRouter`

NVDAB does not exist on BSC testnet, so no real DEX route to the mock bStock exists. This testnet-only
contract stands in for the routers in `FlapConfig.route` on chain 97 (kind 0) and in unit tests (both
kinds):

```solidity
contract MockSwapRouter is Ownable {                         // Solady
    constructor(address wbnb, address bnbUsdFeed, address owner_);
    function setStock(address stock, address stockFeed, uint16 spreadBps) external;   // onlyOwner; spread <= 300
    function swapExactETHForTokens(uint256 amountOutMin, address[] calldata path, address to, uint256 deadline)
        external payable returns (uint256[] memory amounts);   // path = [WBNB, stock]
    function swapExactTokensForTokens(uint256 amountIn, uint256 amountOutMin, address[] calldata path, address to,
        uint256 deadline) external returns (uint256[] memory amounts);              // path = [quote, stock]; WBNB priced by the feed, others at $1
    function exactInput(ExactInputParams calldata p) external returns (uint256 amountOut);   // V3 shape; first and last token of the packed path
    function withdraw(address token, address to, uint256 amount) external;         // onlyOwner; token 0 = native
}
```

It fills at the feeds' prices minus `spreadBps` from a mock-bStock balance the owner funds, reverts
`InsufficientOutput()` below the minimum, and `Expired()` after `deadline`. It is never deployed on mainnet.

---

## 18. Review log

Two reviews of revision 1 raised the objections below. Each was checked against the sources named.
"Accepted" means this revision (and the documents named) changed; "partly accepted" and "rejected"
give the reason.

| # | Objection | Decision | Reason and where fixed |
|---|---|---|---|
| 1 | MECHANISM, TEST-PLAN, UI-PLAN describe a different launch | Accepted | Verified: they predate this spec (pricing, floor timing, push settlement, contributor cap, grace, order, names, status enum, value, fixtures). All three regenerated from this spec; `tokenAt(uint256)` added (§3.3). |
| 2 | A launch that can never open locks contributors | Accepted | Verified: revision 1 checked only `> 0` at creation and `matchable()` ignored budgets. Creation minimums (§3.4 step 10), fee cap in matching (`Lfee`), creator-only top-ups until the deadline (§4.5), `abort()`, `canOpen()`, `openBlocker()` (§4.6); tests U-L22..U-L26, FT-27. |
| 3 | MORE's cut of the tax exceeds Flap's guidance | Accepted | Verified: 13.9 bps at 1% tax and 26.5 bps (vault share alone) at 3% against Flap's ~6 bps (`[R §6.4]`, Flap docs §1.3). Model A default (commission only), MORE share capped by tax rate, frozen per market (§7.6, §9.2). |
| 4 | Mainnet V2 route is empty; liquidity is on V3 | Accepted | Verified on 2026-12-10: V2 NVDAB/USDT 0.12 NVDAB + 15.89 USDT, NVDAB/WBNB 51.6 + 15.3 WBNB; V3 USDT 0.25% pool 5,059 NVDAB + 136,157 USDT. `SwapRoute` supports V3 SmartRouter `exactInput` (§2.3, §7.6); core DEX fallback too (SPEC-CORE §3.8, §7); FM-02 replaced. |
| 5 | A quote without a route strands revenue | Accepted | Verified: no route check at creation or open; pauser could disable a route. Route required at creation, open and `newVault` (`NoRoute`); routes cannot be removed or zeroed; 7-day fallback pays stakers in the quote through `StabilityPool.addExtraReward` (§2.3, §7.6). |
| 6 | MORE's timelock can change audited vaults | Accepted | Guardian is proposer and canceller on the timelock (§10); tax split frozen per market, MORE share can only fall (§7.6); router allowlist and 2% feed continuity (§2.3, SPEC-CORE §7); every adjustable parameter with its maximum in MECHANISM §7. |
| 7 | Fork tests missing for supported paths | Accepted | TEST-PLAN FT-25..FT-31 (ERC-20 quote, Token Dock, creator-side shortfall, settlement with offsets, description limits, cycle gas, disabled factory); §8 of TEST-PLAN requires every §15.1 contract before payment. |
| 8 | `launcherDataSchema` field types | Accepted | Verified in `[EX]` `IVaultSchemas.sol`: `uint8` not allowed, `time` is a timestamp. Fixed in §3.7 with a `msg.value` row and a schema round-trip test (U-LF13). |
| 9 | Launcher page cannot tell whether `open()` will succeed | Accepted | `canOpen()` and `openBlocker()` replace `opened()` and `backingStock()` in the 16 reads (§4.9, §4.10). |
| 10 | Floor sizing depends on Flap's stale BNB price | Accepted | Verified: Portal BNB = $600, Chainlink $449.09. Mini App sizes at `r = 1` + 15%; unused backing and quote refunded; USDT is the mainnet default (§2.3, §4.6, §11.2). |
| 11 | Vault UI schema and Guardian notes incomplete | Accepted | `sync()` in the schema (§7.10); By Design table (§7.13); both factories enabled (§15.3). |
| 12 | Terminals show full capacity as market cap | Accepted | `description()` leads with circulating supply and reserved inventory (§7.9); MECHANISM §4.2. |
| 13 | Zero-fee sUSD plus 24 h redeem price lets sUSD holders take value | Partly accepted | Verified with the reviewer's numbers ($10,000 loss on an 8% gap) and the wrong direction in SPEC-CORE §12.4. Stale spread on sUSD redeems older than 120 s (SPEC-CORE §3.4), §12.4 corrected, test U-C24. Instead of an sUSD mint fee (the approved design says sUSD mint has no fee), the existing sUSD redeem fee defaults to 0.1%, which bounds a mint-then-redeem round trip the same way. Superseded 2026-12-10 (review finding 20, owner decision): sUSD mints now pay 0.1% too (SPEC-CORE §3.4). |
| 14 | No price-continuity check | Accepted | Per-pool price guard (`maxStepBps`, `stepWindow`, `confirmDelay`, `uiMultiplier` change), `pokePrice()`, 2% feed continuity on `setFeed` (SPEC-CORE §2, §7). |
| 15 | Guardian-upgradeable vault and launcher hold the value | Partly accepted | True, and stated plainly in MECHANISM §9 and the UIs. Not moved to an immutable desk: Flap requires Guardian-upgradeable vaults and launchers (`[EX]`, its own `CrowdLauncher` holds contributions the same way), the approved design puts inventory and xSTOCK in the vault, and an unlabeled MORE contract holding ~96% of supply would look like a dev wallet to terminals. Exposure reduced: `settleMany` moves stakes and tokens out of the launcher right after open, the stake moves without leaving the StabilityPool, and an optional `upgradeDelay` is asked of Flap (§12). |
| 16 | Guardian bypasses the core timelock | Accepted | `onlyTimelock` is the timelock only; the Guardian keeps the pauser's tightening powers and is proposer and canceller (SPEC-CORE §9, §10 here). Asked of Flap in §12. |
| 17 | Supply of 1x capacity runs out after a ~23% fall | Accepted | Verified: `X ≤ cap/NAV0` with `E ≈ cap/2` gives exhaustion at NAV0/2. `supplyMultiple` (default 4, [2, 10]); `navAtExhaustion` in `marketInfo()`; test FT-09b. |
| 18 | Cushion becomes stranded bStock when needed | Accepted | Verified: steps 7-8 revert in the sell zone and under 100% backing; `cover()` used only staked sUSD. `LeveragePool.donateCollateral`; `cover()` uses pending cushion bStock first (§7.7); invariant I-12. |
| 19 | StabilityPool liquidity not committed; JIT rewards | Partly accepted | Verified. StabilityPool deposits and withdrawals accrue funding first; sUSD rewards, extra rewards and bStock fee gains stream over 3 days (SPEC-CORE §4). A withdrawal delay is built as a setting with default 0 (owner's decision; the approved design promises unblocked withdrawals); MECHANISM §9 says the SP route is best-effort. |
| 20 | MECHANISM contradicts SPEC-FLAP | Accepted | Same as 1; one NAV0 rule (creator-set), one supply multiple (4), multiplier assumption `m = 1` with `m = 0.1` as the proposal; parameter table in MECHANISM and a CI test that greps the constants (TEST-PLAN U-X02). |
| 21 | Pauser can turn a 2x market into 1.2x at once | Accepted | Verified with the reviewer's numbers ($8,097 sold, $81 cost). Ceiling cuts ramp at 0.05 per day (SPEC-CORE §7.3); mint pause and cap cuts stay instant. |
| 22 | NVDA2X vault exit freezes when the price is over 120 s | Partly accepted | The UI now shows when vault mint or redeem is closed (`mintOpen`, `redeemOpen`). Rejected: a 1 h redeem age for xSTOCK (at 2x a stale price moves NAV twice as much as for sUSD, so the hole of objection 13 would be larger; the approved design says 120 s) and a balanced mint in v1 (it hands leverage users sUSD they did not ask for; the buy zone already closes by sUSD mints at the top funding rate). Pair exit stays the price-free exit. |
| 23 | Funding keeps minting when CR < 1 | Accepted | `_accrue` skips minting when `V ≤ S` at any-age price and caps funding at `E` (SPEC-CORE §3.5). |
| 24 | Anyone can grief through `addBacking`; 1 h lock is short | Accepted | Top-ups creator-only until the deadline; slice from the floor minimum with backing refund (§4.6); `withdrawLock = min(1 day, max(1 h, window / 4))`. |
| 25 | Settlement and rescue gaps | Accepted | `rescue` protects every quote type; pots settle independently with flags set first; `withdrawTo`; `forceSafeTransferETH`; stake moves inside the StabilityPool (§4.8, §4.12). |
| 26 | Contract-size and stack-depth risk | Accepted | Linked libraries planned (§15.1), `OpenState` struct, `forge build --sizes` in CI (§15.4). |
| 27 | Empty market bricked; donation vector | Accepted for core markets | Flap markets cannot empty (the LP-burned pool always holds NVDA2X, so `X > 0`). `leverageOpen` markets mint 1,000 wei dead xSTOCK at seed and keep `X ≥ 1,000`; a fully exited market reverts `MarketClosed` (SPEC-CORE §3.4). |
| 28 | Conversion with a 1 h BNB price and 1% slippage can be sandwiched | Accepted | `convertMaxAge` 300 s on mainnet; default slippage 100 bps on a $1,000 chunk with a 300 s cooldown, so at most about $10 a chunk is exposed (raised from 50 bps after review 2026-12-10: on the mainnet fork the Atlas NVDAB answer sat 20-45 bps under the V3 execution price and a 50 bps minimum passed by as little as 0.8 bps, so conversions would often skip with `OutputLow`); mainnet default quote USDT needs no BNB price. A keeper allowlist was not added: `cycle()` stays permissionless as Flap recommends. |
| 29 | Creator capital burned; salt front-running | Partly accepted | Launcher salt mixes in the creator (§3.4 step 12), so a copier cannot take the launcher address; taking the Flap salt lock costs only `SALT_LOCK_FEE` (0.005 BNB), which delays creation but loses the creator nothing (review 2026-12-10, By Design). MECHANISM §3.1 states the creator is expected to be MORE or a sponsor and shows the cost. Rejected: a creator tax slot, which would change the approved split. |
