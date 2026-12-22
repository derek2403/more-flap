# Price feeds: MedianFeed, ResilientFeed, PythFeedAdapter

Contracts: `contracts/src/oracles/` (`FeedReader.sol`, `MedianFeed.sol`, `ResilientFeed.sol`,
`PythFeedAdapter.sol`). Tests: `contracts/test/unit/oracles/` and `contracts/test/fork/Oracles.BSC.fork.t.sol`.

**Status: built and tested, not wired into any market.** No market reads these feeds and no deploy
script deploys them. Every market today reads the one AggregatorV3 feed set for its stock in
`RiskConfig`. Wiring a feed means `RiskConfig.setFeed` (24-hour timelock, 2% continuity check), and
it must wait for the checklist at the end of this page.

## How a pool uses a feed

The rules below follow from how the pool reads a feed (`OracleLib`, `PriceGuardLib`):

- Mints, rebalances and settlement need an answer at most `mintMaxAge` old (120 s by default), else
  `StalePrice`.
- sUSD redeems take an answer up to `redeemMaxAge` old (24 h), with the stale spread.
- Funding accrual (its equity clamp), the price-jump observer, `pool.state()`,
  `MarketRegistry.stockRoom` and the `RiskConfig.setFeed` continuity check take an answer of any age.
- `OracleLib.tryReadFeed` treats any failed feed call as "no price". `pool.state()` then reports a
  price time of 0, and `MarketFactory` reads that as a stale feed at once, so anyone may
  `closeBroken` the market.

So the three feeds never refuse an answer on age alone, and never report an answer as fresher than
it is. The pool's own age rules decide what an answer may be used for.

## Source reads (`FeedReader`, shared)

- **Usable and live.** A source answer is usable when the call succeeds, `decimals()` still returns
  the value read at construction, the answer is positive and at most 2^128, and its time is not zero
  and not in the future. It is live when it is also no older than that source's own `maxAge`.
- **Exact gas.** Each call to a source gets exactly 200,000 gas (`SOURCE_GAS`). When the caller has
  too little gas left to give the full amount (63/64 rule, after a 5,000-gas margin), the read
  executes `INVALID` and uses up all the gas of the feed call, like an out-of-gas.
  Why: the pool treats any feed failure as "no price". With a cheap revert, a caller could pick a gas
  limit at which an expensive source drops out, or the whole read fails, and the pool would go on
  without a price: accrue funding without its equity clamp, let the factory close a healthy market
  as broken, or skip the `setFeed` continuity check. After `INVALID` the pool keeps only about 1/64
  of its gas per call level (2/64 through `PriceGuardLib`), too little to continue.
  Cost: a read needs about 208,000 gas available at each source call, much more than it uses.
- **Bounded copy.** At most 160 bytes of a source's answer are copied.
- **Decimals** are checked on every read. A source whose decimals change, or whose `decimals()`
  reverts, is unusable.
- A `MedianFeed` or `ResilientFeed` used as a source of another feed never counts: its own reads need
  more than `SOURCE_GAS`.

## `MedianFeed` (version 2)

Constructor: `(description, feeds, maxAges, minSources, maxDeviationBps, degradedDeviationBps)`.
2 to 5 sources, no duplicates, not itself; each `maxAge` 1 s to 7 days; `minSources` at least 2 and a
majority; `maxDeviationBps` 10 to 2,000; `degradedDeviationBps` 1 to half of `maxDeviationBps`.

One read:
1. Live tier: combine the live sources. If that gives an answer, return it.
2. Any-age tier: otherwise, if some usable sources are not live, combine all usable sources.
3. Otherwise revert: `NotEnoughSources(agreeing, needed)`, or `DegradedSpread(spreadBps, maxBps)` for a
   2-of-2 feed whose sources are too far apart.

To combine: take the median, drop every source more than `maxDeviationBps` from it, and require at
least `minSources` left. When exactly two are left they must also be within `degradedDeviationBps` of
each other (relative to the lower price), and the answer is their average, so one wrong source moves
it by at most half that bound. A feed with two sources always uses this tighter bound.
**`updatedAt` is the oldest time among the sources used.**

`read()` returns `(price, updatedAt, used, live)`; `readSource(i)` returns `(ok, live, price, updatedAt)`.

Choosing `maxAge` per source: with the oldest-time rule, a slow source with a long `maxAge` makes every
live answer as old as that source, so mints (120 s) stop until it updates. With a short `maxAge` it
drops out of the live tier while it lags, and the feed runs on the rest (with the tighter bound if two
remain) until it updates.

## `ResilientFeed` (version 2)

A main, a pivot and an optional fallback source, with the decision rules of Venus Protocol's
ResilientOracle. One source gives the price and another checks it (`lowerBound <= price / reference
<= upperBound`; lower bound 0.8 to below 1, upper bound above 1 to 1.2):
1. main agrees with the pivot: return main;
2. else fallback agrees with the pivot: return fallback;
3. else main agrees with fallback: return main.

- Live tier first: the rules on live sources. `updatedAt` is the returned source's own time. The
  checking source is within its own max age. The pivot's max age is capped at `MAX_PIVOT_AGE`
  (1 day; the constructor rejects more). The fallback's max age is not capped (up to 7 days), so in
  rule 3 a fallback days old can check main, and the answer carries main's fresh time.
- Any-age tier: the rules again on all usable sources. `updatedAt` is the older of the returned and
  the checking source's times.
- Revert `NoValidPrice(mainOk, pivotOk, fallbackOk)` only when no rule holds at any age (the flags
  say which sources were usable at any age).

`read()` returns `(price, updatedAt, choice, live)`; `readSources()` returns three `FeedReader.Reading`
structs `(ok, live, price, updatedAt)`. Limits, as in Venus: a wrong main within the pivot's bounds
moves the price by up to the bound, and in rule 3 a pivot that disagrees with both is outvoted.

## `PythFeedAdapter` (version 2)

Shows one Pyth price as an 18-decimal AggregatorV3 feed for use inside a `MedianFeed` or
`ResilientFeed`. Constructor: `(pyth, priceId, maxConfBps, maxAge, description)`; `maxConfBps` 1 to
1,000; `maxAge` 1 s to `MAX_AGE_LIMIT` (1 day), recommended 60 to 120 s.

- Pyth is pull-based: anyone may install any signed update newer than the stored one, so an old
  stored price may be one the sender chose, not just the last known price. The adapter therefore
  refuses a stored price older than `maxAge` (`StalePrice(age, maxAge)`). With Pyth's monotonic
  publish times, a sender can choose only among signed prices from the last `maxAge` seconds.
- `latestRoundData` also reverts `BadPrice` on a bad price and `WideConfidence` on a confidence
  interval wider than `maxConfBps`.
- `update(updateData)` (anyone, payable) pays Pyth's fee from `msg.value` and returns the rest. It
  reverts `InsufficientFee(paid, fee)`, `StalePrice` when the stored price is still older than
  `maxAge` afterwards, and `RefundFailed`.
- Unlike the other two feeds, this adapter does fail on age alone. That is why it must never be a
  pool's own feed or a required member of a quorum (checklist below).
- Anyone can bring the Pyth source into a `MedianFeed` answer or take it out (a newer signed update,
  a wide-confidence update, or letting it age). The move is bounded by the median filter, or by half
  of `degradedDeviationBps` for a two-source answer.

## Independent sources

The median and the resilient rules protect against one wrong source only if the sources are
independent. Two relays of the same upstream (two relays of one Pyth price, or a proxy and its own
aggregator) count as two sources but fail together. The deployer must check this.

## Measured

Fork run of 2026-12-22 on BSC mainnet (live state, so it changes): APRO NVDAB/USD refused
non-allowlisted contracts ("No access"); Atlas was 16 s old; APRO read as a wallet 49 min; Chainlink
NVDA/USD about 11.9 h; on-chain Pyth NVDA/USD stale. A 3-source median read costs about 57,500 gas and
a resilient read about 29,700. With a 3-source `MedianFeed` as the pool feed (unit tests), `pokePrice`
uses about 174,000 gas and `accrue` about 397,000. `test_fork_atlasPlusApro_needsAllowlist` is
expected to fail once APRO allowlists contracts.

## Before wiring these feeds

None of these is done. Each must be closed or consciously accepted by the owner first.

1. **Pool-side gas guard in `OracleLib.tryReadFeed`.** Today it forwards all gas and maps every
   failure, including one caused by the caller's gas limit, to "no price". Proposed: call the feed
   with a fixed `FEED_GAS` (sized to the feeds, for example 1.5M) and revert with a named error when
   `gasleft()` is below about `FEED_GAS × 64 / 63` plus a margin before the call. Feed failure then
   never depends on the caller's gas, wallet estimates become correct, and `FeedReader` could go back
   to a cheap revert. The code is inlined into `PriceGuardLib`, `RiskConfig`, `MarketRegistry` and
   `MarketFactory`, not into `LeveragePool`'s own bytecode; `MarketFactory` has 289 bytes spare.
2. **Never use `PythFeedAdapter` as a pool's feed, and never in a required quorum.** Past `maxAge` it
   reverts, the pool shows a zero price time, and anyone may close the market as broken
   (`PythDirectFeed.t.sol`: 121 s after the last Pyth update with `maxAge` 120 s). In a `MedianFeed`,
   keep at least `minSources` sources that answer at any age (push feeds). An Atlas plus Pyth 2-of-2
   median becomes closable as broken about 2 minutes after the last Pyth update.
3. **Tune each source's `maxAge` under the oldest-time rule.** Give slow sources a short `maxAge`, or
   every live answer is as old as the slowest source and mints stop.
4. **ResilientFeed checker ages.** Set `pivotMaxAge` to the pivot's heartbeat plus a margin (for
   example 1.5 to 2 h, not 1 day). Decide whether to cap `fallbackMaxAge` at `MAX_PIVOT_AGE`: uncapped,
   a fallback up to 7 days old can check main in rule 3 and the answer looks fresh
   (`ResilientCheckerAge.t.sol`, with the fork test's own setting of 4 days); capped, rule 3 cannot
   keep mints open over a weekend while the pivot is quiet. Consider lowering `MAX_PIVOT_AGE` and
   using tight bounds (2 to 3%).
5. **Wallet gas estimates.** Calls that may go on without a price (`pokePrice`, `accrue`, and the
   funding-rate update at the end of `redeemPair`, `retireDollar` and `donateCollateral`) succeed even
   when their feed read fails for lack of gas. A wallet's estimate from gas used lands exactly there,
   so the read silently does nothing (`OracleGasEstimatePool.t.sol`: `pokePrice` needs about 1.66 times
   its gas used before it records the jump; `accrue` fails below about 1.2 times and records the jump
   only from about 1.35 times). Until item 1 is done, such calls need a manual gas limit of about
   1.7 times their gas used, or at least about 450,000 for a 3-source median. Calls that need a price
   and get too little gas fail with an out-of-gas and no error name.
6. **The factory treats an unreadable price as stale.** A feed that reverts makes
   `pool.state().priceUpdatedAt` 0, which `MarketFactory` treats as stale at once, so anyone may
   `closeBroken`. Check every feed configuration for any way it can revert while the market is
   healthy (item 2 is one).
7. **Constructor arguments.** A deploy must pass `degradedDeviationBps` (MedianFeed) and `maxAge`
   (PythFeedAdapter). No script does this yet.
8. **Owner confirmations.** The live-tier time rule of `ResilientFeed` (the pivot's age is not folded
   into `updatedAt`), `MAX_PIVOT_AGE` = 1 day, the `INVALID` choice as a stopgap until item 1, the
   oldest-time rule of `MedianFeed`, and the any-age tier (the accrual clamp, jump observer,
   `stockRoom` and `setFeed` continuity check will act on honest old prices from these feeds, as they
   already do with an old single feed).
9. **Source independence** (section above) for every configuration.
