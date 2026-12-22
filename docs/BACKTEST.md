# Strategy backtest (Mini App, TO DO item A)

The `/create` screen of the Mini App can replay a market's rebalancing rules on past prices before the market is
opened. This document records the data source, the model and every assumption. Everything the backtest shows is a
**simulation**: it is labelled as such on screen and is never presented as the result of a real market.

The simulator is the region between `BACKTEST-CORE START` and `BACKTEST-CORE END` in
`flap-ui/miniapp/more/Component.tsx`. It is plain TypeScript with integer (`bigint`, 18-decimal) arithmetic and no
imports, so `flap-ui/scripts/backtest/` can extract it and test it with Node outside the browser, and a Foundry test
(`contracts/test/unit/backtest/BacktestTrace.t.sol`) can replay one of its traces against the real `LeveragePool`.

No contract changes. The backtest never blocks creating or trading: history is read only when the user presses
**Run backtest**, and a failed or missing read shows a notice inside the backtest card while the rest of the screen
works unchanged.

## 1. Data source

### 1.1 Which price history

| Order | Source | When it is used | Label on screen |
| --- | --- | --- | --- |
| 1 | `sdk.readBinanceTokenKlines` for the **market's own stock token**: `chainId` = the app's chain (`CHAIN_ID`, 97 today), `contractAddress` = the stock. | Always tried first. | "Prices of this stock token" with chain and full address. |
| 2 | A **declared reference token** from `REFERENCE_HISTORY` in `Component.tsx`. | Only when step 1 returned no candles or failed, the app runs on BSC testnet (97) and the stock's symbol is listed there. | A warning box: "This test stock has no trading history. The backtest uses the prices of the reference token NVDAB on BNB Chain, which this test stock stands for. The results describe NVDAB prices, not this test stock." with chain and full address. |
| 3 | Nothing. | Neither returned candles. | "No price history is available for this stock." The rest of the screen works. |

Why a reference token: on BSC testnet the stock is `MockBStock` (`mNVDAB`), a faucet token with no market and
therefore no candles, while Binance has candles for the real tokenized stock on BNB Chain (chain 56). The mapping
is a fixed, reviewable constant (not derived from user input):

| App chain | Stock symbol | Reference chain | Reference token | Source of the address |
| --- | --- | --- | --- | --- |
| 97 | `mNVDAB` | 56 | NVDAB `0x02fca66c1d1afb4e2a7884261eb00f63598a7436` | `docs/SPEC-CORE.md` (mainnet NVDAB, 18 decimals, `uiMultiplier()`) |

**How the reference is declared.** Flap's checker blocks any fixed 0x address in the source
(`security/hardcoded-address`) unless the manifest declares it, and a standalone App can declare a fixed address
only as a `walletContracts` root, whose chain must be listed in `walletChains`. The reference token is therefore the
read-only root `reference-nvdab` (chain 56, address above, one read: `uiMultiplier()`, no writes, no approvals), and
`walletChains` is `[97, 56]`. Every wallet action of the app still uses `useFlapSdk({ chainId: 97 })`; nothing can be
sent on chain 56 because the root has no `allow` list. The constant is `NVDAB_REFERENCE` in `Component.tsx`. The
backtest reads the token's current `uiMultiplier()` on chain 56 (through `useFlapSdk({ chainId: 56 })`, created inside
a `try` so a host without chain 56 only loses this line) and shows it under the source as "Multiplier of the
reference token now". Removing the reference is a two-line change: empty `REFERENCE_HISTORY`, and remove the root and
56 from the manifest.

The reference call is a separate direct `sdk.readBinanceTokenKlines({ chainId: ref.chainId, contractAddress:
ref.address, ... })` call so Flap's endpoint review records it with its arguments. The mapping is keyed by symbol
because the V2 testnet mock is deployed by `DeployTestnetV2.s.sol` and its address is not known before deployment;
only stocks listed by governance in the gateway reach `/create`, so a symbol cannot be injected by a user. On chain
56 (a future mainnet build) no reference is used: a stock without its own history shows "unavailable".

### 1.2 Flap rules

- `readBinanceTokenKlines` is a reviewed SDK method. Its exact query-free URL
  `https://web3.binance.com/bapi/defi/v1/public/wallet-direct/buw/wallet/dex/market/token/kline/ai` is declared in
  `manifest.json` `endpoints` (template `docs/sdk.md`, "Binance token market data"). The other three Binance
  endpoints are not used and not declared. There is no direct `fetch`.
- Every call site is a direct `sdk.readBinanceTokenKlines(query)` call (checker rule
  `endpoint-policy/binance-direct-call-required`); `yarn app:check` reports each as `manual-review/external-endpoint`.
- The host must report `sdkFeatures.binanceTokenMarketData === 1`; older hosts reject the call and the backtest
  shows its failure notice.
- A declared endpoint is a review input, not an approval. Until Flap approves it, it stays an open item (see 6).
  Endpoint review item: URL above; purpose: price history for a pre-creation simulation; request: `chainId`,
  `contractAddress`, `interval`, `limit` (300), `startTime`, `endTime`; response: `{ decimals, klineInfos }`; data
  sensitivity: public market data, no user data is sent; on-chain reads and `sdk.readOracle` are insufficient
  because the pool feed has no history API; fallback: the card shows "history unavailable" and nothing else changes.

### 1.3 Windows, intervals and paging

| Window | Interval | Candles | Calls (limit 300, `startTime`/`endTime` in ms) |
| --- | --- | --- | --- |
| 7D | 15m | 672 | 3 |
| 30D | 1h | 720 | 3 |
| 90D | 4h | 540 | 2 |
| 1Y | 12h | 730 | 3 |

The window ends at the moment of the read (`end = now`), starts at `end - window`, and is split into consecutive
pages of 300 intervals. Rows are validated (`[openMs, open, high, low, close, _, closeMs]`, positive plain-decimal
prices), sorted by open time and de-duplicated. A row that does not parse is dropped and counted as missing.

### 1.4 What is recorded and shown

- Token identity: chain id, full contract address, the symbol label, and whether it is the stock's own token or the
  declared reference.
- Interval, first candle open time, last candle close time, the read time and the candle count.
- **Missing intervals**: every expected interval start (from the first to the last candle) that has no candle.
  Nothing is interpolated: there is no price inside a gap, so the pool cannot act there (see 2.4).
- **Late start**: the first candle starts more than one interval after the window start. The window is then shorter
  than chosen and the card says from when history exists.
- **Stale history**: the last candle closed more than two intervals before the read time. Shown with its time.
- **Large moves**: a candle-to-candle move above 25% is flagged as "possible split, multiplier change or bad
  print" (see 1.5).
- A result is marked **incomplete** whenever any of these apply; it is still shown, with the reason.

### 1.5 What these prices are

- They are **token trading prices** on BNB Chain as aggregated by Binance Web3, not prices of the stock on its home
  exchange. The pool itself prices with its oracle feed; the backtest uses the token price as both the feed price
  and the DEX price. Real feeds and DEX fills can differ from it.
- **Sessions and weekends**: tokens trade around the clock, while the home exchange is closed at night and on
  weekends. The default assumes the feed follows the token at every candle. The **"Feed pauses on weekends"**
  switch assumes instead that the feed does not update from Saturday 00:00 to Sunday 23:59 UTC: no price is
  accepted, nothing is rebalanced, and the pool is valued at the last accepted price until Monday. Exchange holidays
  are not modelled.
- **Splits**: a candle row is a price per token. A tokenized stock reflects a split through its `uiMultiplier`; on
  chain a multiplier change trips the price guard and pauses rebalancing until it is confirmed. The candles carry no
  multiplier, so this pause is not modelled; large moves are flagged instead (1.4). For the reference token the card
  shows the multiplier read on chain 56 now, so a value other than 1 reveals that a split happened at some point.

## 2. Model

Everything is mirrored from `contracts/src/core/LeveragePool.sol`, `contracts/src/libraries/LeverageMath.sol`,
`PoolSwapLib.sol`, `PriceGuardLib.sol` and `StabilityPool.availableForOffset`, with the same integer rounding
(`mulDiv` down or up exactly where the contract rounds).

### 2.1 State

`C` stock held (units), `U` cash reserve (USD, 18 decimals), `S` sUSD supply, `D` staked sUSD (`totalDeposits`),
the stored funding rate, `lastAccrual`, `lastDexTime`, and the price guard (`lastGoodPrice`, `lastGoodAt`,
`jumpPrice`, `jumpSeenAt`). Derived: value `V = C·P + U`, equity `E = V − S` (the xSTOCK side), leverage
`L = C·P / E` with the contract's `_levDown` rounding; `L` is "infinite" when `E ≤ 0`.

### 2.2 Opening (zero opening cash, the only mode the contracts allow)

- Leverage side: stock worth **$10,000** at the first price. Dollar side: the same stock, in the ratio of the opening
  deposit on the form (dollar side / leverage side). With an empty form the dollar side is the most the setting
  allows, `lev × (target − 1)`, which opens at the reference leverage. The same split is used for every strategy.
  A strategy whose opening rule rejects that split (`dollarStock > lev × (target − 1)`, `seed`) is shown as "not
  possible with this deposit split" instead of being run with different capital.
- `seed`: `C = lev + dol`, `S = dol × P`, `U = 0`. The opener receives xSTOCK worth `lev × P` and sUSD `S`.
  Nothing is double counted: the dollar side is collateral once (`C`) and debt once (`S`); staked sUSD is the same
  `S`, never added again.
- The opener is assumed to **stake all its sUSD** (`D = S`), so funding is paid and offsets are available
  (`availableForOffset = D − 1 sUSD`, the StabilityPool's `MIN_TOTAL`). Nobody else trades, mints or stakes.

### 2.3 Hypothetical comparison: $9,000 stock plus $1,000 cash (not possible today)

Shown in its own box labelled "Hypothetical: the contracts do not allow opening cash". Same prices, dates and total
capital: the leverage side is $9,000 of stock plus $1,000 of the reserve asset instead of $10,000 of stock.

- **Who supplies and owns the cash**: the opener supplies it in the same transaction as the stock. It becomes the
  pool's `reserveBalance`, is part of `V` and belongs to the xSTOCK side exactly like the stock: the opener's xSTOCK
  is minted on $10,000 of value. Stakers and sUSD holders gain no claim on it beyond the existing `V ≥ S` backing.
- **Debt and leverage**: the sUSD debt is unchanged (the dollar side). Opening leverage falls from
  `(10,000 + D$)/10,000` to `(9,000 + D$)/10,000`, because cash is value but not exposure.
- **Exits and settlement**: an xSTOCK redeem pays stock only, so the cash stays to fund buys; an sUSD redeem pays
  from the reserve first (`_sizeRedeemDollar`); a pair exit pays stock and cash pro rata; settlement sends stock and
  cash to the SettlementVault, which splits both by its books. Buys use the cash immediately, so a buy-zone move can
  be answered from the start instead of only after a DEX sale has built a reserve.
- A contract change would be needed (`seed` takes stock only). None is proposed; this box only informs that decision.

### 2.4 Time steps (no look-ahead)

Each candle gives two price points, its open (at the open time) and its close (at the close time), in time order.
At each point, in this order (the order a keeper and the Foundry replay use):

1. If the feed is paused at this point (weekend switch), skip it entirely.
2. `accrue()`: funding for the time since the last accrual at the **stored** rate (2.6), then the rate is reset
   from the leverage at this price, then the price guard observes the price (`PriceGuardLib.observe`).
3. If a rebalance is **due** at this point, call `rebalance()` (2.5) at this point's price.
4. Decide: if the leverage at this price is outside the band and no rebalance is pending, schedule one for the
   **next** price point (`delay = 1` point). The decision uses only prices up to now; the action happens at the next,
   later price. A pending rebalance that finds the pool back inside the band does nothing (the contract reverts
   `InBand`).

Missing intervals have no points. A pending rebalance waits for the next available point. Funding for a gap is
charged at the next point at the stored rate, exactly as `_accrue` does after a quiet period.

### 2.5 Rebalance (`LeveragePool.rebalance`)

- Price guard first (`guardedPrice`): a move above `maxStepBps` (15%) within `stepWindow` (1 h) of the last
  accepted price blocks the call until the jump has been seen for `confirmDelay` (15 min) and the price stays within
  the step of the jump price. Blocked calls count as **price-check pauses**.
- `E ≤ 0`: the market has **no equity** (see 2.7).
- Zone from the effective band (`effectiveBand` with the stock's ceiling); the destination from
  `LeverageMath.destination`: the reference (target) for the presets, or the directional strength target for
  advanced strength (clamped to 1.10–2.00).
- **Sell zone**: StabilityPool offset first (`sellSizeSp`, `d = y·(1 − discount)`, capped at `D − 1 sUSD`,
  `spStock = d / (P·(1 − discount))`; `C −= spStock`, `S −= d`, `D −= d`). Then, if still above the target and a
  DEX route and reserve asset exist and the cooldown has passed, **one** DEX chunk: sell
  `min(excess, maxDexChunkUsd)` of stock for cash. An excess larger than the chunk is a **partial fill**; the rest
  waits for a later point after the cooldown.
- **Buy zone**: needs `U > 0`, a route and the cooldown passed, else the buy is **blocked**. Buys
  `min(shortfall, U, maxDexChunkUsd)` of stock with cash.
- DEX fills: the DEX pays the pool price less an **execution cost** (2.8). The contract's minimum output is
  `price × (1 − maxSlippageBps)`; a cost above the slippage limit makes the swap revert and the whole rebalance
  fail (blocked).
- A call that moves nothing reverts `NoRebalanceRoute` (blocked). A reverted call changes no state, including
  `lastDexTime`.

### 2.6 Funding (`_accrue`, `LeverageMath.fundingRate`)

Charged only when the stored rate, `S` and `D` are all above zero: `S × rate × dt / year`, capped at `E`; the
whole amount is new sUSD (debt of the xSTOCK side), split between stakers and the treasury by
`fundingTreasuryBps`. The rate is the piecewise-linear funding curve at the leverage after each operation (15% at
the buy line, 8% at the target, 2% at the sell line by default). Funding is shown as a cost to the xSTOCK side.

### 2.7 Closures and zero equity

When `V ≤ S` the xSTOCK side is worth nothing: the run stops, the strategy shows "−100%, no equity left" with the
time it happened. Closing for inactivity, a broken feed or an emergency is not modelled.

### 2.8 Parameters

Read from the chain when the backtest runs, each read failing soft to the default below with an "assumed" label:

| Parameter | Read from | Default (testnet deploy values) |
| --- | --- | --- |
| Offset discount, max slippage, DEX cooldown, DEX chunk, DEX route and reserve asset, price-guard step, window, confirm delay | `RiskConfig.config(stock)` through the new `risk-config` resolver (`MarketRegistry.riskConfig()`) | 1%, 1%, 300 s, $5,000, route present, 15%, 1 h, 15 min |
| Ceiling | `MarketFactory.openingInfo(stock)` (already read by `/create`) | 2.10 |
| Funding curve and treasury share of funding | `Treasury.fees()` through `revenue-treasury` | 15% / 8% / 2%, 10% |
| xSTOCK redeem fee (exit fee) | the form's fee settings (custom total, or the standard schedule) | 0.40% |

Fixed assumptions (not on chain): DEX execution cost = the V3 route's pool fee (`dexFee1 / 100` bps) or 25 bps for
a V2 route, plus 25 bps of price impact; the reserve asset has 18 decimals (BSC USDT); the keeper acts at every
price point; the pool price is the token price.

## 3. Strategies compared

All on identical prices, dates and opening capital, with the band (buy and sell lines) from the sliders:

| Row | Rule |
| --- | --- |
| Your settings | The chosen mode (preset or advanced strength) and fees. |
| Conservative, Balanced, Aggressive | The presets on the same band: target `buy + 0.05`, the middle, `min(2.00, sell − 0.05)`. |
| Advanced strength | Directional targets at the chosen strength (50% when another mode is selected). |
| Pool without rebalancing | The same pool, never rebalanced (funding still applies). |
| Stock only (1x) | Holding the same $10,000 of stock. |

## 4. Results shown (per strategy)

- **Net xSTOCK return**: `E_end × (1 − exit fee) / E_0 − 1`. The opening has no fee (`seed` charges none); the exit
  fee is the xSTOCK redeem fee, the only user fee that applies to this position. Rebalances pay no user fee.
- **Largest fall**: maximum peak-to-trough fall of `E` over all points.
- **Rebalances**: executed calls, split into stakers' offsets and DEX trades, and partial fills.
- **Execution costs**: value given up in rebalances: the offset discount (`spStock × P − d`) plus DEX costs
  (sold value minus cash received, or cash paid minus stock value received), in USD and as a share of `E_0`.
- **Funding paid**: total sUSD funding charged to the xSTOCK side.
- **Time outside the range**: share of time the leverage was outside the band.
- **Blocked buys / blocked sells (price points)**: price points where a due rebalance could not move anything (no
  cash, no route, cooldown, DEX output below the limit, no stakers). A keeper retries at every point, so a long stretch
  in the buy zone without cash counts once per point.
- **Price-check pauses**, **no equity left** (with time) and the data-quality notes of 1.4.

## 5. Tests

- `node flap-ui/scripts/backtest/sim.test.mjs` (run by `build-miniapp.sh`) extracts the core from `Component.tsx`
  and covers: flat prices, exact band boundaries, jumps (price guard), depleted reserves, partial fills (chunk
  limit), delayed execution, weekends, missing prices, zero equity, the hypothetical cash opening, kline parsing,
  paging and gap detection. All prices in these tests are synthetic.
- `node flap-ui/scripts/backtest/make-trace.mjs` writes `contracts/test/fixtures/backtest-trace.json`, a
  deterministic trace of the simulator on a labelled **synthetic** price path that exercises offsets, DEX sells with
  partial fills, buys from the reserve, the cooldown, blocked buys, the price guard and funding. `--check` fails
  when the file is out of date.
- `contracts/test/unit/backtest/BacktestTrace.t.sol` replays that trace against a real Range `LeveragePool` with
  `MockFeed`, `MockV2Router` (fills at the trace's cost) and a staked StabilityPool, and asserts after every step that
  `collateral`, `reserveBalance`, sUSD supply, `totalDeposits`, the funding rate, `lastDexTime` and the outcome
  (done, blocked, price check, in band) equal the trace. Tolerance: the test allows 10 wei on each amount and on the
  rate; the observed difference is 0 wei on every step of all three traces (balanced, advanced strength 60%, a
  conservative fixed target), because the simulator uses the same integer rounding. The traces may stake less than the
  whole sUSD (`staked`) so that the DEX path is reached quickly; the app always stakes all of it.
- State e2e (`miniapp-fixtures.mjs`): history loaded from the stock token, from the reference, unavailable, read
  failure, incomplete and stale history, the weekend switch, the hypothetical box, and that creation still works
  while a read hangs or fails, on PC, iPad and H5.

## 6. Outstanding dependencies

- Flap endpoint review of the K-line URL (an open item until approved), and a host runtime with
  `sdkFeatures.binanceTokenMarketData = 1`.
- Binance coverage of NVDAB on chain 56 was not verified (no network access in the build). If it has none, the
  testnet backtest shows "unavailable".
- Approval of the reference mapping (`mNVDAB` → NVDAB) as an honest stand-in, and its update if the testnet stock
  list changes.
- The `risk-config` resolver and the added `Treasury.fees()` read go into the manifest; they are reads only.
- Owner and Flap review decision: `walletChains` now lists 56 only to declare the read-only reference root. If that is
  not acceptable, drop the reference (see 1.1); the testnet backtest then shows "unavailable".
- Real DEX depth and price impact, feed update hours and holidays are assumptions (2.8, 1.5).
