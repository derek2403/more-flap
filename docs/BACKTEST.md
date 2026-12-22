# Strategy backtest (Mini App, TO DO item A)

The `/create` screen of the Mini App can replay a market's rebalancing rules on past prices before the market is
opened. This document records the data source, the model and every assumption. Everything the backtest shows is a
**simulation**: it is labelled as such on screen and is never presented as the result of a real market.

The simulator is the region between `BACKTEST-CORE START` and `BACKTEST-CORE END` in
`flap-ui/miniapp/more/Component.tsx`. It is plain TypeScript with integer (`bigint`, 18-decimal) arithmetic and no
imports, so `flap-ui/scripts/backtest/` can extract it and test it with Node outside the browser, and a Foundry test
(`contracts/test/unit/backtest/BacktestTrace.t.sol`) can replay its traces and exits against the real `LeveragePool`.

No contract changes. The backtest never blocks creating or trading: history is read only when the user presses
**Run backtest**, and a failed, missing or slow read shows a notice inside the backtest card while the rest of the screen
works unchanged.

## 1. Data source

### 1.1 Which price history

The only source is `sdk.readBinanceTokenKlines` for the **market's own stock token** on the app's chain: `chainId` =
`CHAIN_ID` (97 today), `contractAddress` = the stock. The card labels it "Trading prices of the stock token {symbol} on
chain {chain}" with the full, copyable address.

| Result of the read | What the card shows |
| --- | --- |
| Candles inside the window | The results, with the source and every data-quality note of 1.4. |
| No candles | "No price history is available for this stock." On a chain Binance is not known to cover (any chain but 56, so BSC testnet today) the text says instead that this is a test token Binance has no prices for. |
| Binance refuses the query (the SDK's "returned API code ..." error) | On a chain other than 56: the same "no history" notice (a test token is expected to be refused). On chain 56: "could not be read" with Retry. |
| A network failure, or no answer within 15 s | "Price history could not be read, or reading it took too long" with Retry. |

On BSC testnet the stocks are test tokens (`MockBStock`) without any market, so Binance almost certainly has no candles
for them; the card says so in a line under its introduction before anything is read ("On BSC testnet ... the backtest
will usually show that none is available"). Real results need a stock token Binance covers, which means a build on
BNB Chain (56). `BT_BINANCE_CHAINS = [56]` in `Component.tsx` is the list of chains treated as covered.

**No reference token.** An earlier version read, for the testnet mock `mNVDAB`, the candles of the real NVDAB token on
BNB Chain (`0x02fca66c1d1afb4e2a7884261eb00f63598a7436`) and declared that address as a read-only `walletContracts`
root on chain 56, with `walletChains` `[97, 56]`. The independent review recommended dropping it, and it is gone: no
`reference-nvdab` root, `walletChains` is `[97]`, and no constant, read or copy mentions a reference. The reasons:

- It gave nothing at the time: the app's query shape was refused by Binance (1.3), so even the reference showed "could not
  be read".
- Its only on-chain use was a cosmetic `uiMultiplier()` read, which the earlier text of this document misread (NVDAB's
  multiplier is 1.0019 without any split).
- A mainnet chain in a testnet-only app is an avoidable review objection, and the mapping was keyed by symbol.

The root could not write (it had no `allow` list, and every write used the chain-97 SDK), so the risk was review, not
funds. A cleaner route, if the owner wants real history on testnet later, needs no chain-56 wallet root: give the testnet
`MockBStock` a view such as `historyReference() returns (uint256 chainId, address token)` (set by `DeployTestnetV2`,
V2 is not deployed yet), add it to the `read` list of the existing chain-97 stock resolver, and pass the address it
returns to the K-line call (`chainId` there is only a query parameter). Real bStocks lack the view, so the read fails
and the card stays "unavailable". This is a contract change and is not made here (owner decision, 6).

**What the data source check found** (the reviewer, 2026-12-22 09:40 UTC; four GETs to the declared URL and one
`symbol()` call on BSC; this build made no request):

- Binance serves NVDAB (chain 56) 1h candles. `data = { klineInfos, decimals: 5 }`; each row is `[openMs (number),
  open, high, low, close, volume (strings), closeMs (number)]` with plain decimal prices such as `"139.9779508578483"`.
- Rows ascend one interval apart, and **`closeMs` equals the next row's `openMs`** (not `− 1`).
- The **last row is the bar still in progress** (open 09:00, close 10:00 at a 09:40 read).
- Weekend bars are present (the token trades every day).
- `interval=1h&limit=300&endTime=<ms>` returned 300 continuous rows ending at the bar containing `endTime`; a request
  without times (`limit=48`) also worked.
- `startTime` + `endTime` + `limit` was refused twice: HTTP 200 with `{"code":"000002","message":"illegal parameter"}`.
- Not verified: the 15m, 4h and 12h intervals, how far back history goes (the 1Y window and the late-start note depend on
  it), and whether Binance covers chain 97 at all.
- `symbol()` of `0x02fc…7436` on BSC is `NVDAB`. Running this simulator on the 300 real rows gave 300 candles, no gaps,
  no dropped rows, no large moves, and 301 price points 3,600 s apart.

### 1.2 Flap rules

- `readBinanceTokenKlines` is a reviewed SDK method. Its exact query-free URL
  `https://web3.binance.com/bapi/defi/v1/public/wallet-direct/buw/wallet/dex/market/token/kline/ai` is declared in
  `manifest.json` `endpoints` (template `docs/sdk.md`, "Binance token market data"). The other three Binance
  endpoints are not used and not declared. There is no direct `fetch`.
- There is one call site, a direct `sdk.readBinanceTokenKlines({ chainId, contractAddress, interval, limit: 300, endTime },
  { signal })` call with a literal object (checker rule `endpoint-policy/binance-direct-call-required`); `yarn app:check`
  reports it as `manual-review/external-endpoint` with its parameters.
- The host must report `sdkFeatures.binanceTokenMarketData === 1`; older hosts reject the call and the backtest
  shows its failure notice.
- A declared endpoint is a review input, not an approval. Until Flap approves it, it stays an open item (see 6).
  Endpoint review item: URL above; purpose: price history for a pre-creation simulation; request: `chainId`,
  `contractAddress`, `interval`, `limit` (300), `endTime` (never `startTime`); response: `{ decimals, klineInfos }`; data
  sensitivity: public market data, no user data is sent; on-chain reads and `sdk.readOracle` are insufficient
  because the pool feed has no history API; fallback: the card shows "history unavailable" and nothing else changes.

### 1.3 Windows, intervals and paging

| Window | Interval | Intervals in the window | Reads (limit 300, `endTime` only) |
| --- | --- | --- | --- |
| 7D | 15m | 672 | 3 |
| 30D | 1h | 720 | 3 |
| 90D | 4h | 540 | 2 |
| 1Y | 12h | 730 | 3 |

The window is `[read time − window, read time]`. Pages go **backwards** (`btReadBack`): the first read sends
`endTime` = the read time and gets the 300 bars up to the one containing it; each next read sends `endTime` = one
millisecond before the earliest bar received. Reading stops when a page reaches the window start, comes back empty, does
not move back (an endpoint ignoring `endTime`), or after four reads. `startTime` is never sent: Binance refuses it
together with `endTime` and `limit` (1.1).

Then (`btCandles`, `btHistory`): rows are validated (`[openMs, open, high, low, close, _, closeMs]`, integer times with
`closeMs > openMs`, positive plain-decimal prices); a row that does not parse is dropped and counted. Rows that open before
the window start are skipped (the last page overlaps it). The bar still in progress (its `closeMs` is after the read
time) is **left out**, so no price is ever placed at a future time. Rows are sorted by open time; a repeated open time
keeps the later row and is counted (1.4). Because the read time is not on a bar boundary, the bars wholly inside the
window are normally one fewer than the intervals in the table.

**Time limits.** One run's history reads must finish within 15 s (`BT_READ_TIMEOUT_MS`): the SDK call gets an
`AbortSignal` that is aborted then, and the wait is also cut off in the app in case a host ignores the signal. The card
then shows the failure notice with Retry, and the Run button works again. The settings reads of 2.8 have 8 s
(`BT_SETTINGS_TIMEOUT_MS`) before the labelled defaults are used.

### 1.4 What is recorded and shown

- Token identity: chain id, the stock's symbol and its full, copyable contract address.
- Interval, first candle open time, last candle close time (never after the read time, see 1.3) and the candle count.
- **Missing intervals**: every expected interval start (from the first to the last candle) that has no candle.
  Nothing is interpolated: there is no price inside a gap, so the pool cannot act there (see 2.4).
- **Late start**: the first candle starts more than one interval after the window start. The window is then shorter
  than chosen and the card says from when history exists.
- **Stale history**: the last candle closed more than two intervals before the read time. Shown with its time.
- **Large moves**: a candle-to-candle move above 25% is flagged as "possible split, multiplier change or bad
  print" (see 1.5).
- **Duplicates**: rows that repeat an open time. Identical repeats are merged and counted in a plain line ("{n} repeated
  price bars were identical and were merged"); if any repeat has a different open, close or close time, a warning says
  how many disagreed and that the later row was kept.
- **Unreadable rows**: counted ("{n} rows could not be read and were left out").
- Each of these is shown, with its reason, next to a result that is still computed; nothing is filled in or changed
  silently.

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
  multiplier, so this pause is not modelled; large moves are flagged instead (1.4). A token's current multiplier would not
  settle the question either: it can differ from 1 without a split (`docs/research/flap-pool-launch.md` records NVDAB at
  1.0019), and the candles do not say whether past prices were adjusted. The app reads no multiplier.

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

Price points come from the candles (`btPoints`): each candle's close at its close time, and its open only when no
earlier point covers that time. Binance bars close exactly when the next one opens (1.1), so contiguous bars give **one
price point per bar boundary** (candles + 1 points); after a gap, the first bar's open is a point of its own.
At each point, in this order (the order a keeper and the Foundry replay use):

1. If the feed is paused at this point (weekend switch), skip it entirely.
2. `accrue()`: funding for the time since the last accrual at the **stored** rate (2.6), then the rate is reset
   from the leverage at this price, then the price guard observes the price (`PriceGuardLib.observe`).
3. If a rebalance is **due** at this point, call `rebalance()` (2.5) at this point's price.
4. Decide: if the leverage at this price is outside the band and no rebalance is pending, schedule one for the
   **next** price point (`delay = 1` point). The decision uses only prices up to now; the action happens at the next,
   later price. A pending rebalance that finds the pool back inside the band does nothing (the contract reverts
   `InBand`).

In practice the pool therefore acts **one bar after** leverage leaves the range (15 minutes on 7D, 1 hour on 30D, 4
hours on 90D, 12 hours on 1Y), and sells **at most one DEX chunk per bar**. The 300 s DEX cooldown is modelled but never
binds at these intervals (every bar is at least 900 s); the tests use shorter steps to exercise it. The card states this
in its assumptions line.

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

- **Change in xSTOCK value, less the redeem fee** (`netBps`): `E_end × (1 − redeem fee) / E_0 − 1`, a mark-to-market
  figure. The opening has no fee (`seed` charges none) and rebalances pay no user fee. The label says that other exit
  costs are not included: a real exit pays more, see the next line.
- **Redeeming the xSTOCK at the end** (`exit`, `btExit` / `btExitMax`): what `redeemLeverage` would pay for the opener's
  xSTOCK at the last price, mirrored from `LeveragePool._sizeRedeem` with its rounding:
  - the opener holds the xSTOCK supply `X = leverage value / NAV` (`seed`; `MarketFactory` opens at NAV 1) minus the
    1,000 dead shares;
  - `g = xIn × E / X`; `lLim = max(_levUp now, effective sell line)`;
  - `debt = redeemDeleverDebt(ceil(C·P), E, g, lLim)`: the sUSD the redeem must retire so leverage stays at or under
    `lLim`; the stakers take `dSp = min(debt, D − 1 sUSD)` and receive `spStock = ceil(dSp / (P·(1 − discount)))`;
  - the redeemer gets `q = (g + dSp)/P − spStock` of stock, less the redeem fee `ceil(q × fee)`: the redeemer pays
    the stakers' discount on the debt the exit retires;
  - the post-check of the contract: if leverage after the redeem would exceed `lLim`, the redeem reverts
    (`DeleverLiquidityShort`).

  Because the StabilityPool always keeps 1 sUSD, **the whole holding can never be redeemed at once while sUSD is
  outstanding**. The card therefore shows the largest share one redeem can take at the last price (found by bisection on
  the exact model) and the return on that share, `value received / (E_0 × xIn / X) − 1`; "all of it" when the whole
  holding passes (for example with no dollar side); "not possible at the last price" when nothing passes (or the price
  guard holds the last price). A line under the assumptions explains this. Example (a test and a Foundry replay): at the
  opening (lev 100 / dol 50 at $100, all 5,000 sUSD staked, band 1.40/1.50/1.60) half the xSTOCK pays $4,959.88, not
  the $4,980.00 of `value × (1 − fee)`: another 40 bp from the 1% discount on $2,000 of retired debt; the whole holding
  reverts `DeleverLiquidityShort`. Sequential smaller redeems, unstaking, `redeemPair` (the opener also holds the sUSD)
  and settlement are other exits and are not modelled.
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

- `node --test flap-ui/scripts/backtest/sim.test.mjs` (run by `build-miniapp.sh`; 22 tests) extracts the core from
  `Component.tsx` and covers: flat prices, exact band boundaries, jumps (price guard), depleted reserves, partial fills
  (chunk limit), delayed execution and no look-ahead, weekends, missing prices, zero equity, the hypothetical cash
  opening, K-line parsing with duplicates (counted, conflicts counted), the backward pager against a fake endpoint that
  behaves like the live one (3 / 3 / 2 / 3 reads for the four windows, a late start, an endpoint that ignores
  `endTime`), the bar in progress left out, one point per bar boundary, the buy cooldown after a DEX sale, the 2.00x
  clamp of the directional target, the funding cap at the equity, the exact rounding of the stakers' stock, and the exit
  model (the half and whole redeems above, the largest redeem, no dollar side). All prices in these tests are synthetic.
  `BACKTEST_COMPONENT=<file>` runs the suite (and `make-trace.mjs`) against another copy of `Component.tsx`; this was
  used to check that four mutations of the model (stakers' stock rounded up, buys ignoring the cooldown, the strength
  target unclamped, funding uncapped) each fail a Node test and a Foundry replay.
- `node flap-ui/scripts/backtest/make-trace.mjs` writes `contracts/test/fixtures/backtest-trace.json`: deterministic
  traces of the simulator on labelled **synthetic** price paths, stored one array per field, with the opener's redeems at
  the last step (the largest that passes, half, all). Eleven traces: three on a shared path (balanced, advanced strength
  60%, a conservative fixed target) exercising offsets, partial DEX fills, buys from the reserve, the cooldown, blocked
  buys, the price guard and funding; and eight that each isolate one case: a partial stakers' offset followed by a DEX
  chunk in the same call, buys blocked without cash, a 25% jump across the whole band held then confirmed, a pending buy
  meeting a price with no equity, a DEX fill below the slippage limit undoing the offset of the same call, directional
  strength 80% with a buy blocked by the cooldown and a buy to the clamped 2.00x, the redeems at the opening, and thirty
  quiet years where funding is capped at the equity. `--check` fails when the file is out of date.
- `contracts/test/unit/backtest/BacktestTrace.t.sol` (12 tests) replays every trace against a real Range
  `LeveragePool` with `MockFeed`, `MockV2Router` (fills at the trace's cost) and a staked StabilityPool. After every step
  it asserts that `collateral`, `reserveBalance`, sUSD supply, `totalDeposits`, the funding rate, `lastDexTime` and the
  outcome (done, in band, blocked, price check, no equity, DEX output too low) equal the trace; then each traced redeem
  must pay exactly the traced stock and retired debt, or revert `DeleverLiquidityShort` with the traced numbers. It also
  checks that the traced redeem fee is the market's. **Tolerance: none** (every comparison is exact to the wei). The
  traces may stake less than the whole sUSD (`staked`) so that the DEX path is reached quickly; the app always stakes all
  of it. The fixture opens at NAV 10 (`CoreFixture.NAV0`); the app's markets open at 1, which only scales `X`.
- State e2e (`miniapp-fixtures.mjs`): the mock endpoint refuses `startTime` like Binance and answers `endTime` pages with
  bars that close when the next opens, the last one in progress. States: history loaded, read only on Run, the testnet
  note, a refused test token ("no history"), no history, read failure with Retry, a hung read (loading, and Retry after
  the 15 s time-out), incomplete and stale history, duplicates (identical, and with conflicts), zero equity, assumed
  settings, the weekend switch, deposit splits, the presets, 7D and 1Y, a guest, the hypothetical box, and that creating
  a market still works while a read hangs or fails, on PC, iPad and H5.

## 6. Outstanding dependencies

- Flap endpoint review of the K-line URL (an open item until approved), and a host runtime with
  `sdkFeatures.binanceTokenMarketData = 1`.
- Real history needs a stock token Binance covers. Verified by the reviewer: NVDAB on chain 56 at 1h. Not verified: the
  15m, 4h and 12h intervals, history depth for the 1Y window, and chain 97 (assumed not covered: the testnet card shows
  "unavailable"). The first mainnet build should check one read per interval.
- Owner decision: accept "unavailable" on testnet, or add the `historyReference()` view to the testnet mock stock
  (a contract change, 1.1) to show a labelled reference there without a chain-56 wallet root.
- The `risk-config` resolver and the added `Treasury.fees()` read go into the manifest; they are reads only.
- Real DEX depth and price impact, feed update hours and holidays are assumptions (2.8, 1.5); exits other than one
  xSTOCK redeem at the last price are not modelled (4).
