# MORE indexer

Off-chain part of creator profiles and the leaderboard. It reads MORE market events and value samples from the
chain, computes the statistics of "Statistics definitions, version 1" (`docs/PROFILES.md`), writes
`leaderboard.json`, and can post the figures to `ICreatorDirectory` (`reportPools`, `reportCreators`).

**Trust statement.** The figures are computed off-chain by this program from public chain data. The directory
stores them as reported; nothing on-chain proves them. Every reader must show them as "reported by the MORE
indexer" with their `asOf` time, and show unavailable figures as unavailable. Anyone can rerun the indexer from the
same start block and compare.

## Run

Node 22.13 or later (it uses the built-in `node:sqlite`; no native dependency).

1. `cd contracts && forge build` from the repo root, then `node abi.mjs --check` here. The ABI items the indexer
   uses are committed in `abi/`; `npm run abi` refreshes them after a contract change (the tests fail if they drift).
2. `npm ci --ignore-scripts` and `npm test`. One test deploys the compiled `CreatorDirectory` on a local `anvil`
   node (from Foundry; `ANVIL_BIN` overrides the path) and sends real reports to it; it is skipped when anvil or
   the Forge artifacts are missing.
3. Export the settings below and run `node run.mjs --once` for one simulated pass, or `npm start` for the loop
   (every `INDEXER_INTERVAL_SECONDS`) under a process supervisor.

| Variable | Default | Meaning |
|---|---|---|
| `INDEXER_RPC` | required | JSON-RPC endpoint. Never printed. Needs archive state for history older than the node keeps (see below). |
| `INDEXER_CHAIN_ID` | required | 56 or 97. Checked against the RPC and the store. |
| `INDEXER_REGISTRY`, `INDEXER_FACTORY` | required | Registry and factory (comma-separated for several factories). Each factory's `registry()` must match. |
| `INDEXER_START_BLOCK` | required | First block to read: the deployment block of the factory. |
| `INDEXER_DB` | `data/indexer.sqlite` | The store. One store per deployment: a store built for another chain, factory, registry or start block is refused. |
| `INDEXER_OUT` | `data/leaderboard.json` | Output file, replaced atomically on every pass. |
| `INDEXER_SAMPLE_SECONDS` | 3600 | Value sample cadence. |
| `INDEXER_MAX_GAP_SECONDS` | 3 x cadence | Oldest sample accepted as "the value at" a time. |
| `INDEXER_CONFIRMATIONS` | 15 | Blocks below the head that are processed. |
| `INDEXER_MAX_RANGE` | 2000 | Largest `eth_getLogs` block range (refused ranges are split down to one block). |
| `INDEXER_REORG_WINDOW` | 1000 | How far back a reorg is searched for a common ancestor. |
| `INDEXER_GAP_RETRIES` | 8 | Re-reads of each failed historical read (gap), 0 to 100; 0 turns re-reads off. |
| `INDEXER_GAP_BATCH` | 100 | Most gaps re-read in one pass, 1 to 10,000. |
| `INDEXER_GAP_RETRY_SECONDS` | 60 | Chain time from recording a gap to its first re-read; the interval doubles after every failed re-read, up to 30 days. |
| `INDEXER_DIRECTORY` | unset | `ICreatorDirectory` address. Without it no report is prepared. |
| `INDEXER_REPORTER` | directory `reporter()` | Account the simulation runs as. |
| `INDEXER_REPORT_SECONDS` | 3600 | Least chain time between two report rounds. |
| `INDEXER_REFRESH_SECONDS` | 21600 | An unchanged entry is posted again once its stored report is this old, so it never looks stale. |
| `INDEXER_REPORT_BATCH` | 25 | Entries per transaction, 1 to 100 (`CreatorDirectory.MAX_BATCH`; a larger batch would revert). Measured on the compiled directory: 25 new entries cost about 2.65M gas (`reportPools`) and 3.15M (`reportCreators`), so above about 60 entries `INDEXER_MAX_GAS` must be raised too. A simulated pass shows such a batch as `gas limit exceeded`. |
| `INDEXER_LIVE`, `INDEXER_KEY`, `INDEXER_MAX_GAS_WEI`, `INDEXER_MAX_GAS` | off | Sending, see below. |

## Safety model (same as the keeper)

- Simulation by default: reports are simulated with `eth_call` as the directory's reporter, nothing is signed.
- A transaction is sent only with `INDEXER_LIVE=yes` (exactly), `INDEXER_KEY` from the environment or a secret
  manager, `INDEXER_DIRECTORY` and `INDEXER_MAX_GAS_WEI`. The key's address must be the directory's `reporter()`.
  `--once` refuses live mode. A call whose gas price exceeds the cap, or whose estimate (x1.2) exceeds
  `INDEXER_MAX_GAS` (default 8,000,000), is skipped with a log line
  (`skip reportPools <entries> gas limit exceeded <gas> > <cap>`).
- As in the keeper, the gas estimate and the `INDEXER_MAX_GAS` check also run in simulation, so a dry run shows
  every batch that live mode would skip. Simulation never reads the gas price and never signs.
- Only `reportPools` and `reportCreators` on the configured directory reach the signer.
- Logs never contain the key, the RPC URL or a provider message: only error class names or decoded contract error
  names. Use a dedicated low-balance reporter key. Never commit keys or RPC tokens.
- The directory must use the same definitions (`STATS_VERSION` 1, the same `NO_RETURN` and `NO_DRAWDOWN`), else
  the indexer refuses to report.

## Correctness

- **Events.** Factory `MarketCreated`, `TakenOver`, `CloseStarted`, `Settled`; registry `MarketCreated` (labels,
  and markets outside the factory, listed under `excluded`); pool `Bound`, `Seeded`, `LeverageMinted`,
  `LeverageRedeemed`, `DollarMinted`, `DollarRedeemed`, `PairRedeemed`, `Settled`. The gateway emits no events:
  the end account is read from the pool events (see trader identity).
- **Duplicates.** A log is keyed by (chain id, block hash, log index) and stored once.
- **Reorgs.** Only blocks `INDEXER_CONFIRMATIONS` below the head are read. Every pass compares the stored hash of
  the cursor block with the chain; on a mismatch it walks back through the stored headers to the newest block that
  still matches, deletes everything above it (logs, samples, gaps, headers) and replays. A range is not committed if
  a log's block hash differs from its header, or if the block below the range or its last block changed while it
  was read. Gap re-reads (below) are not committed if the cursor block changed while they were read.
- **Resumable.** Each range is committed in one SQLite transaction together with the cursor.
- **Bounded reads.** `eth_getLogs` ranges are bounded, retried with backoff and split on refusal; address lists are
  sent in batches of 50.
- **Value samples.** `pool.state()` by `eth_call` at the first block at or after every whole multiple of the
  cadence (unix time), plus a sample at the opening block and at each takeover block (tenure edges). The
  settlement value comes from the pool's own `Settled` event (collateral at the settlement price plus reserve,
  less the sUSD supply, per xSTOCK). A sample is the state at the end of its block.
- **Gaps, never invented values.** A read that fails after retries, or a `state()` with price 0 (no readable
  price; the pool then reports NAV 0), is recorded as a gap, not a sample. If every read of a range fails the
  provider is treated as down and the range is retried later. `leaderboard.json` shows `sampleGaps` per pool.
- **Gaps are re-read.** A failed read (not a price of 0, which is a fact of that block) is read again on later
  passes: first `INDEXER_GAP_RETRY_SECONDS` of chain time after its range was committed, then after doubling
  intervals, at most `INDEXER_GAP_RETRIES` times per gap and `INDEXER_GAP_BATCH` gaps per pass (fewest attempts
  first), one read each. A successful re-read stores exactly what a first-time success would have stored: the
  sample with its kind, or the price of a pair exit whose price read had failed (such an exit counts in
  `unpricedTrades` until then). A re-read that finds no price turns the gap into a no-price gap. A gap that runs out
  of attempts stays a gap. Each pass logs `gaps retried <n> filled <n> failed <n>` when it re-read any. A test
  indexes the same chain twice, once with failing reads that later recover, and checks that the stores, the
  statistics and `leaderboard.json` are identical.
- **Not indexed.** StabilityPool events (stakes, rewards, campaigns including `CampaignReplaced`) and the registry's
  `activePools` view: staking and campaigns are not part of the version 1 statistics, and the open/settled state
  comes from the factory events.
- **History.** Reads at old blocks need an archive node, or a node that still keeps the state of those blocks.
  Without one, a back-fill records gaps and the affected returns are unavailable. Keeping up with the head needs
  only recent state.

## Definitions (version 1) and how they are applied

The definitions are those of `docs/PROFILES.md`. Where the text leaves a choice, the indexer does this:

- **Value sample**: xSTOCK NAV (`state().nav`) and market value (`state().valueUsd`) at a block.
- **Window return** of a market (7, 30, 90, 365 days, all): NAV at the end divided by NAV at the window start,
  minus one, in basis points truncated toward zero. Unavailable if the first sample is later than the window start. The value "at" a time is the latest sample at or before it, if not older than
  `INDEXER_MAX_GAP_SECONDS`; otherwise the return is unavailable. "All" runs from the first sample. The end of a
  settled market is its settlement; a window that starts after the settlement is unavailable. A start NAV of zero
  is unavailable.
- **Maximum drawdown**: largest peak-to-trough fall over all samples, rounded down; unavailable without samples.
- **Volume** (USD, 18 decimals): leverage mints `stockIn x price`, leverage redemptions `grossUsd`, dollar mints
  `stockIn x price`, dollar redemptions `sIn` (sUSD face value), pair redemptions `(stockOut + fee) x price +
  reserveOut x reserveScale` at the pool price of that block. A pair exit whose price cannot be read adds nothing and
  is counted in `unpricedTrades`. The opening deposit (`Seeded`), rebalances and staking are not volume. Trades by
  the market's own operator count as volume (the definition only excludes them from traders).
- **Trader identity**: when the caller is the pool's operator (the `Bound` operator, the MoreGateway), the trader
  is the account it acted for (`to` of a mint or leverage redemption, `account` of a dollar redemption,
  `dollarFrom` of a pair exit). A direct call: the caller (`payer` for a dollar mint, `account` for a dollar
  redemption). The market's creator at the moment of the trade and the gateway are never counted.
- **Tenure**: from the opening or a takeover until the next takeover or the settlement, ordered by (block, log
  index). Trades and samples are attributed by position, not by second (several BSC blocks share a second).
- **Creator window return** (7, 30, 90, 365 days): available only if at least one of the creator's tenures was
  already running at the start of the window (it began at or before the start and had not ended) and that
  market's value at the start is known, as for a market. Otherwise it is unavailable (`null`, `NO_RETURN` on
  chain): a creator whose markets are 4 days old has no 7-day return. When available, it is the average over its
  markets of the return over the overlap of the window with the creator's tenures (several tenures in one market
  are chain-linked; a market whose tenure began inside the window counts from that start), weighted by the
  market's time-averaged `valueUsd` over that overlap (sample-and-hold). "All" needs no such tenure: it runs from
  the creator's first sample in each market. A market whose overlap lacks a sample at either end is left out and
  counted in `marketsWithoutReturnData` (for "all").
- **Creator drawdown**: the worst drawdown inside any of its tenures (each tenure separately).
- **Live** (creator figure): markets it operates now, that is, where it is the current creator and the market is
  not settled (live or in its closing notice).
- **Survival**: eligible = markets it opened that are settled or at least 30 days old; survived = not settled
  (still live under any operator, including a market in its closing notice), or settled at least 90 days after
  opening with a final close reason that is not Inactive, Broken or Emergency. A market rescued by a takeover is
  judged by its final close only.
- **Current value locked** is not computed here: the UI reads it live.

## Output: `leaderboard.json`

`schema: "more-leaderboard"`, `version: 1`, `statsVersion: 1`, `source: "indexed"`, `chainId`, `asOf` (timestamp
of the last processed block), `asOfBlock`, the factories and registry, `sampleSeconds`, and:

- `creators[]`: account, created, operated, live, survival figures (`survivalBps` null when nothing is eligible),
  traders, 30-day traders, volumes (decimal strings), `maxDrawdownBps`, `returnsBps` {d7, d30, d90, d365, all},
  the markets it created and operated. Sorted by lifetime volume.
- `pools[]`: pool, stock, tier, label, registry index, original creator, current operator, state, close reason,
  times, sample count and gaps, traders, volumes, unpriced trades, drawdown, returns, and the tenures.
- `excluded[]`: registry markets not opened through a configured factory.

`null` means unavailable. The on-chain reports use `NO_RETURN` and `NO_DRAWDOWN` for the same cases.

## Outstanding dependencies

- Hosting: a supervised host with a durable disk for the store, an archive-capable RPC for back-fills, and
  monitoring of heartbeats, `ReorgError`, `ProviderOutage`, gap counts and the `gaps retried` lines (a
  `failed` count that never falls means reads at those blocks keep failing: check the provider's archive state).
- Reporter key: the timelock must appoint `reporter` on the deployed `CreatorDirectory`; until then reports are
  skipped (simulation needs a reporter to simulate as, or `INDEXER_REPORTER`).
- Start block and addresses per deployment (V2 addresses are placeholders today).
- The UI's staleness threshold: `INDEXER_REFRESH_SECONDS` plus `INDEXER_REPORT_SECONDS` must stay below it. (The
  directory's batch limit, 100, is enforced at startup.)
- Scale: every pass recomputes from the whole store in memory. That is fine for hundreds of markets; beyond that,
  make the statistics incremental.
