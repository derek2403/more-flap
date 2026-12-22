# MORE V2 — TO DO

Hand-off for version 2 on branch `main`. It replaces the hand-off written at `32f2195` (committed as `a885011` on
`v2-platform-coin`). A plain summary of what this update changed is in `docs/UPDATE-2026-12-22.md`.

## Status

Since `32f2195` this branch has built the three requested features and fixed the review of `a885011`. A, B and C
exist in code with tests: the strategy backtest (Mini App only, no contract change), creator profiles and
rankings (`CreatorDirectory`, `indexer/`, Mini App) and market branding (`MarketBranding`, Mini App). The review
fixes changed `MarketFactory`, `MarketRegistry`, `MarketLens`, `StabilityPool`, `RevenueDistributor` and its
modules, `CoinVault` (version 1.1.0), the price feeds in `contracts/src/oracles/`, both deploy scripts, the keeper
and the Mini App. Every local suite passes (counts under "Verification commands"). Nothing is deployed or audited. All V2
addresses in the UIs are placeholders. No screen presents sample returns, creator figures or badges as real:
reported figures show "unavailable" until an indexer reports, and no badge shows until a verifier is appointed.

## Deployment status

**Version 2 is not deployed on testnet or anywhere else.** Everything on `main` has run only in local tests.

- BSC testnet (chain 97) holds version 1 only. It was deployed on 2026-12-10 and is recorded in
  `deployments/97.json`. Version 1 is the old per-market launch design; the Mini App on `main` does not talk to it.
  Its timelock setup batch was scheduled that day and had not been executed when last checked.
- `contracts/script/DeployTestnetV2.s.sol` has only been run as a dry run. `DeployRevenue.s.sol` has never been
  broadcast.
- The Mini App uses the placeholder addresses `0x…0a0001` to `0x…0a000a`.

**To settle before a testnet deployment of version 2 (owners).**

1. The platform coin's launch settings: name and symbol, supply split, tax, and reward schedule.
2. `MORE_MULTISIG` and `MORE_FEE_RECIPIENT`. A broadcast refuses to run unless both are set explicitly. In the
   version 1 testnet deployment the deployer wallet held both roles.
3. `MORE_FOUNDER_A` and `MORE_FOUNDER_B`. The script always needs both.
4. Testnet BNB in the deployer wallet for about a dozen contracts. Testnet keys are never used on mainnet.
5. `MORE_ALLOW_BROADCAST=true`, set by an owner for the run.

**Order (`docs/SPEC-V2.md` section 5).**

1. `DeployTestnetV2.s.sol`: the core, `MoreGateway`, `SettlementVault`, `CreatorDirectory` and the two coin
   factories.
2. Flap enables both coin factories. The multisig creates the launch through `Portal.newLauncher`.
3. The sale fills and anyone calls `launch()`. The coin and its vault now exist.
4. Deploy `MarketFactory` with the coin's address. **No script does this yet.** Neither deploy script contains it,
   and `DeployRevenue.s.sol` expects its address in `MORE_MARKET_FACTORY`. Add it to a script, or deploy it by hand,
   before step 5. Its constructor takes the registry, gateway, coin, settlement vault, risk config, lens, timelock,
   Guardian and pauser.
5. `DeployRevenue.s.sol`, with `MORE_TREASURY`, `MORE_MARKET_FACTORY` and `MORE_COIN_VAULT`: `RevenueDistributor`
   and `MarketBranding`.
6. Timelock batch, 24 hours' delay: `registry.setCreator(factory, true)`, `registry.setCloser(factory)` and
   `Treasury.setRevenueDistributor(distributor)`.
7. Timelock or Guardian: `CoinVault.setMarkets`.

**After deploying.**

- Replace the ten placeholder addresses in `flap-ui/miniapp/more/manifest.json` and `Component.tsx`, then run
  `bash flap-ui/scripts/build-miniapp.sh`. Give the vault UI build its real addresses too.
- Record the new addresses under `deployments/`.
- Point the keeper and the indexer at the new addresses and the start block. Both only simulate until switched to
  live.
- Appoint the directory's verifier, moderator and reporter and the branding moderator through the timelock, when
  wanted.
- Run each flow once against the deployed contracts. Nothing has been validated live.

## A. Strategy backtest

**Built.**
- **Run backtest** card on `/create` in `flap-ui/miniapp/more/Component.tsx` (section "Strategy backtest on
  `/create`"). It reuses the chosen stock, the slider band, the mode, advanced strength, the deposit split and the
  fees, for 7D (15m bars), 30D (1h), 90D (4h) and 1Y (12h).
- It compares Conservative, Balanced, Aggressive, Advanced strength (the user's choice marked), the pool without
  rebalancing and the stock alone. A separate box labelled "Not possible today" shows a hypothetical $9,000 of
  stock plus $1,000 cash. Every row is labelled a simulation.
- The main runs open with zero cash, the only mode the contracts allow. Deposits are counted once.
- Prices come from `sdk.readBinanceTokenKlines` for the market's own stock token. The Binance K-line URL is
  declared in `manifest.json` `endpoints`. Reads page backwards with `endTime` only (Binance refuses `startTime`
  with `endTime`), leave out the bar still in progress, and stop after 15 s with Retry. Missing, late, stale,
  duplicate and large-move bars are shown, never filled in.
- The simulator is the `BACKTEST-CORE` region of `Component.tsx`. It mirrors `LeverageMath`, `LeveragePool`
  (`seed`, `_spOffset`, `_sellDex`, `_buyZone`, `_accrue`, `_sizeRedeem`), `PriceGuardLib` and
  `StabilityPool.availableForOffset` in integer arithmetic.
- The exit line shows the largest single xSTOCK redeem at the last price, with the stakers' discount on the debt it
  retires. One redeem cannot take the whole holding while sUSD is outstanding.
- Chain settings come from `RiskConfig.config` (resolver `risk-config`) and `Treasury.fees()` (under
  `revenue-treasury`). Labelled defaults are used if a read fails.
- Design and every assumption: `docs/BACKTEST.md`. `walletChains` is `[97]`; the chain-56 reference token was removed.

**How it was checked.**
- `node --test flap-ui/scripts/backtest/sim.test.mjs`: 22 of 22.
- `contracts/test/unit/backtest/BacktestTrace.t.sol`: 12 of 12. It replays 11 traces from
  `contracts/test/fixtures/backtest-trace.json` (written by `flap-ui/scripts/backtest/make-trace.mjs`) against a real
  Range `LeveragePool`, then the traced redeems. Every value matches to the wei (no tolerance).
- Mini App state e2e: 81 backtest checks pass (19 states on 4 runs, 5 flows), including a hung read, a refused
  read and market creation while a read fails.
- Four mutations of the model each fail at least one Node test and one Foundry replay.

**Still needed before it is live.**
- Flap endpoint review of the K-line URL, and a host runtime with `sdkFeatures.binanceTokenMarketData = 1`.
- Data coverage. On BSC testnet the stocks are test tokens, so the card says history is unavailable. Real history
  needs a stock token Binance covers (BNB Chain). Checked: NVDAB on chain 56 at 1h. Not checked: 15m, 4h and 12h
  bars, 1Y depth, chain 97.
- Assumptions to confirm (`docs/BACKTEST.md` 2.8): all opening sUSD staked, execution one bar later, 25 bp DEX
  impact. Closures other than zero equity, and exits other than one redeem, are not modelled.

## B. Creator profiles and rankings

**Built.**
- `contracts/src/periphery/CreatorDirectory.sol` (interface `ICreatorDirectory`, 14,991 bytes): profiles
  (username, avatar, bio), a badge only an appointed verifier can grant (never to itself), a moderator's hide flag,
  reserved names, and reported statistics.
  - Reports come only from the `reporter` account: at most `MAX_BATCH` = 100 entries per call, `asOf` never
    older than the stored one, `BadReport` for inconsistent figures.
  - Verifier, moderator and reporter start at zero. `DeployTestnetV2.s.sol` deploys it.
- `indexer/` (Node). It reads factory and pool events and hourly value samples, and computes the version 1
  statistics of `docs/PROFILES.md` by tenure, with original creator and current operator kept apart.
  - It handles duplicate logs, reorgs within `INDEXER_REORG_WINDOW`, resume and gap re-reads.
  - It writes `leaderboard.json` and can call `reportPools` and `reportCreators`. It simulates unless
    `INDEXER_LIVE=yes` is set with a key and gas caps.
- Mini App:
  - `/creator/<address>`: profile, full address, live and reported figures, markets run now, markets opened that
    others run.
  - `/creators`: rankings by any column, best first or reversed; profile-only wallets listed unranked.
  - `/profile`: edit username, picture and text.
  - Reported figures carry "reported by the MORE indexer" and their `asOf`. They show "unavailable" for `asOf`
    0, a report over 48 hours old, another `STATS_VERSION`, `NO_RETURN` or `NO_DRAWDOWN`.
  - Live value locked is `MarketFactory.closeStatus(pool).valueUsd`, so staked sUSD is not added again.
  - The badge shows only when `verified`, not hidden, and `verifier()` is not zero. `setVerified` is not in the
    manifest.

**How it was checked.**
- `CreatorDirectory.t.sol` 45 and `CreatorDirectoryReview.t.sol` 6 tests pass. `DeployPeriphery.t.sol` (2)
  covers the deployment.
- `indexer/`: 45 of 45. This includes hand-computed statistics, reorgs, gap re-reads, the gas cap in simulation,
  and an end-to-end run against the compiled `CreatorDirectory` on a local anvil node.
- Mini App state e2e: 195 checks on `creator*` and `*profile*` fixtures (45 states on 4 runs, 15 flows). They
  cover duplicate names, takeovers, settled pools, empty history, more than 50 markets, 405 spam profiles, hidden
  profiles, no verifier and failed reads.

**Still needed before it is live.**
- Deploy `CreatorDirectory`, then replace the placeholder `0x…0a000a` in `manifest.json` and `Component.tsx`.
- Reserve the protocol's own usernames right after deploying.
- The timelock appoints a verifier with a published process, and a moderator with a written policy.
- Host the indexer: an archive-capable RPC, a durable disk, a start block and monitoring. The timelock appoints a
  dedicated low-balance reporter key. Until reports land, every reported figure shows "unavailable".
- Flap review of the `more-directory` root and of the dynamic IPFS content (profile pictures and texts).

## C. Market names and branding

**Built.**
- `contracts/src/periphery/MarketBranding.sol` (interface `IMarketBranding`, 9,614 bytes). It stores a market's
  name, logo, banner, description, strategy (IPFS CIDs), up to 4 links and a declared risk 0 to 5.
  - Only the pool's current factory creator may publish (`setBranding`, not after settlement) or clear
    (`clearBranding`, also after settlement). `current` is false after a takeover until the new creator publishes.
  - The moderator, pauser, timelock or Guardian can hide; only the moderator or timelock can unhide.
  - `BrandingSet` carries the chain id and pool. `DeployRevenue.s.sol` deploys it with no moderator.
- Mini App:
  - Display: home cards, the market page and `/creator/<address>` show a record only when the contract's
    `factory()` is this app's factory, the record is `current`, not `hidden`, and written by the current creator.
    Branding sits in a dashed box labelled "provided by the creator", with Trade and Stake actions.
  - Always shown, branded or not: generated symbols, stock, full pool address with copy, leverage settings, fee parts.
  - Rendering: names in `<bdi>`, texts in a `dir="auto"` box. Links show their full host; credentialed or invalid
    links are not opened.
  - Editor at `/market/<pool>/branding` with preview. Before any upload it rechecks the creator and calls
    `validate()`. Both editors warn that uploads are public and permanent.
- Rules and rendering requirements: `docs/BRANDING.md`.

**How it was checked.**
- `MarketBranding.t.sol` 55 and `MarketBrandingReview.t.sol` 7 tests pass: creator only, takeover, settlement,
  every validation rule at its boundary (fuzzed), hide and unhide rights, batch view, gas.
- Mini App state e2e: 181 checks on `*brand*` fixtures (41 states on 4 runs, 17 flows). They cover hidden, not
  current, other author, other factory, right-to-left names, hostile links, upload failures, a takeover before
  Publish, `validate()` refusals and removal after settlement.

**Still needed before it is live.**
- Deploy `MarketBranding` for the final `MarketFactory`, then replace the placeholder `0x…0a0009`. Until its
  `factory()` matches, nothing is shown or editable.
- The timelock appoints a moderator with a written policy.
- Flap media review: upload route, accepted types and sizes, scanning, and whether Flap strips image metadata (the app
  cannot; it warns).
- The Flap submission must name the creator-controlled link destinations; the checker does not flag them. The text
  is in `flap-ui/README.md`, "manual review notes".

The per-feature list of outside steps for the Mini App is in `flap-ui/README.md`, "what must happen outside the code".

## Review fixes

Findings of the review of `a885011`, then the issues the independent reviewers found during this job. "Owners"
means a decision listed below.

| Finding | Outcome |
| --- | --- |
| Markets 1: one actor holds a stock's cap and 16 slots cheaply | Fixed: bond `stakeFor(stock)` grows 25% per open pool (46 × `launchStake` for 16 slots); `MIN_LAUNCH_STAKE` 100,000 MORE. Filling the cap with real deposits is accepted and documented. |
| Markets 2: closer rotation strands pools; old factory skips the cap | Fixed: `closerOf(pool)` keeps the old closer's rights; a retired factory cannot open (`NotCloser`); every registry pool counts; timelock settle path for pools with no recorded closer. |
| Markets 3: 270k gas at 16 pools; `stockRoom` uses the raw price | Accepted and documented: it is the price the mint has just accepted. Measured at 16 pools: `mintCap` about 273k gas, `depositLeverage` about 578k. |
| Markets 4: no tests for 16 pools, ceiling shift, closer swap | Fixed: `MarketSlots.t.sol`, `CloserRotation.t.sol`, `RegistryChecks.t.sol`. |
| Markets 5: `createConfigured` ignores strength and target on fixed tiers | Fixed: reverts `BadParam`. |
| Markets, missed: launch stake could be set to 1 coin; non-closer pools skip the cap | Fixed with markets 1 and 2. |
| Fees 1: phantom dust strands a campaign refund | Fixed: `DUST_DEPOSITS` = 1e12 for the campaign and every reward stream (`StabilityPoolDust.t.sol`, `StabilityPoolCampaign*.t.sol`). |
| Fees 2: a 1 MORE, 90-day campaign blocks the next creator | Fixed: a running campaign can be replaced by one at least as good (`CampaignReplaced`). A shorter one still cannot (owners). |
| Fees 3: creator settings block `setPlatformFee` | Fixed: it adjusts the creator or staker rate. Residual `NoValidFees` at staker share 26 to 30 (owners). |
| Fees 4 and earlier review: fee notices never expire | Fixed: `FEE_NOTICE_WINDOW` 7 days, `FeeNoticeExpired`, `FeeNoticeInvalid`, `MarketLens.feeNoticeStatus`; the Mini App shows each state. |
| Fees 5: pair exits use the Treasury schedule in custom markets | Accepted: SPEC-V2 keeps pair exits unchanged (30 + 10 bp by default). |
| Fees 6: no test of several stakers, an offset and a refund | Fixed: fuzzed conservation and replacement tests; `test_settledMidCampaign`. |
| Fees, missed: non-factory creator gives a raw revert; taxed coin in `fundCampaign` | Fixed: `InvalidCampaign`. A taxing coin is untested; it would revert, not leak. |
| Revenue 1 and earlier review: rotation strands `pendingBuyback` | Fixed: `CoinVault.fundBuyback` accepts any sender. |
| Revenue 2 and earlier review: creator fee not credited while closing | Fixed: credited while closing at the creator's request; goes to the stock's reserve when closing for cause. |
| Revenue 3 and earlier review: one blocked founder blocks both | Fixed: `founderDue(stock, slot)` and `payFounder(stock, slot)`. |
| Revenue 4: stake rental through the trade recipient | Accepted and documented (SPEC-V2 "MORE membership"); bounded by the 5 bp and 20 bp floors. |
| Revenue 5: stray MORE stuck; taxed coin blocks `stakeMore` | Fixed: timelock `sweepCoin()`. A taxed coin still reverts cleanly (accepted). |
| Revenue 6: no invariant test for the distributor | Fixed: `RevenueInvariant.t.sol` with `RevenueHandler.sol`. |
| Oracles 1: one bad source moves a two-source median | Fixed: `degradedDeviationBps` for two-source answers. |
| Oracles 2 and 3: age rules and the timestamp rule | Fixed: live tier, then any-age tier; `updatedAt` is the oldest source used. |
| Oracles 4: ResilientFeed pivot age | Fixed differently: `MAX_PIVOT_AGE` 1 day; a fallback up to 7 days old may still check main (owners). |
| Oracles 5: gas stipend and return data | Fixed differently: each source gets exactly 200,000 gas, 160 bytes are copied, and too little gas burns all gas (owners). |
| Oracles 6: Pyth adapter has no age check | Fixed: `maxAge`, `StalePrice`, `InsufficientFee`, `RefundFailed`. Never use it as a pool feed (owners). |
| Oracles 7 and 8: construction checks, missing tests | Fixed: self-listing rejected, decimals re-read; seven new oracle test files. |
| Oracles, missed: `roundId` is not unique | Accepted: the pool does not read it (NatSpec says so). |
| Apps 1: 6 stale state tests block packaging | Fixed. |
| Apps 2: lists and sorting cover one page of 50 | Fixed: all pages, newest first, up to 400 markets. |
| Apps 3: wrong or missing error messages | Fixed: `check-miniapp-abi` now requires a message or a stated reason for each of the 164 decoded errors (90 have messages). |
| Apps 4: stale SPEC-V2 and README | Fixed. |
| Apps 5 and 6: keeper scan, receipts, empty drips, error logs | Fixed: bounded concurrency, no receipt waits, settled markets read once, empty drips skipped, decoded error names. |
| Apps 7: keeper cannot trigger the tax dispatch | Fixed: it calls `cycle()` when the processor's balance makes it worth it. |
| Apps 8: state-test gaps | Fixed. |
| Apps 9: membership card | Fixed differently: status read from the chain; the tier table mirrors `discountPercent` (no view exists). |
| Apps 10 and earlier review: personal names in `docs/more-fees.html` | Fixed: "Founder A" and "Founder B". The public repository URL in `README.md` is kept on purpose. |
| Earlier review: deploy script defaults the multisig and fee recipient to the deployer | Fixed: a broadcast needs both set explicitly. |
| Earlier review: CoinVault description omits the founder grants | Fixed: version 1.1.0 names both founders and the vesting. A new `CoinVaultInfo` must be linked at the upgrade. |
| Earlier review: `drawReserve` pays any address | Fixed: only into an unsettled pool of the stock, behind a marked mint pause; `releaseReserve` when no pool is open. |
| Earlier review: founder pay renewable with no end date | Documented, not changed (owners). |
| Reviewers, this job: self-takeover cut the growing bond to 16 × (high) | Fixed: `takeOverStake(pool)`. |
| Reviewers: lens showed a campaign rate for dust pools; voided notice shown as Pending | Fixed. |
| Reviewers: another registry creator fills 16 slots for free; no maximum-bond argument; timelock settle path | Left for the owners. The UI approves the exact bond. |
| Reviewers: junk factory data gave an empty revert; residual bound wording | Fixed. |
| Reviewers: dust pools still charged funding and sent fees | Partly fixed: CoinVault skips dust pools; `LeveragePool` and `PoolSwapLib` unchanged (156 bytes spare). |
| Reviewers: reserve draws captured by new holders (medium) | Fixed: pause, `markPaused`, wait, draw. Trust assumptions remain (owners). |
| Reviewers: stranded reserve; invariant gaps; CoinVault paid dust pools; `standard-input.sh` failed; NatSpec base; resumed broadcast; vault UI label | Fixed. |
| Reviewers: Pyth refusal lets anyone close a healthy market (medium); gas estimates make price reads silent; fallback age; `OracleLib.tryReadFeed` | Left for the owners. Documented in `docs/ORACLES.md`; the feeds are not wired. |
| Reviewers: unset moderator could hide (directory) | Fixed. |
| Reviewers: creator list grows through cheap profiles | Handled in the Mini App (profile-only wallets unranked, reported creators kept). Contract unchanged. |
| Reviewers: blank-looking name characters | Accepted (owners may widen the filter). |
| Reviewers: indexer batch above 100; invalid key printed; no gas cap in simulation; permanent gaps; creator window returns | Fixed. Gaps given up after 8 tries need a manual reset. |
| Mini App review: flat `launchStake` approved (high) | Fixed: exact `stakeFor` and `takeOverStake`, re-read before approval. |
| Mini App review: expired notices offered Apply; profile-only accounts ranked; $0 shown on failed reads; badge without verifier; link hosts; upload warning; bidi; missing symbol; editors uploading when unusable; name filter; settled removal; 400-entry directory cap; error decoders; review notes; standard-market creator 0%; endless skeleton; capped returns | Fixed. |
| Mini App review: 6 reads per market per screen | Partly fixed: list rows skip the two deposit probes; refresh every 3 minutes. The list is still not shared between screens. |
| Backtest review: Binance refuses the query (high) | Fixed: `endTime`-only paging. |
| Backtest review: exit return overstated (medium) | Fixed: exact single-redeem exit; the headline relabelled. |
| Backtest review: open bar, bar layout, surviving mutants, hung read, silent duplicates, multiplier text | Fixed. |
| Backtest review: testnet tokens shown as "could not be read" | Fixed differently: a refusal off chain 56 shows "no history". |
| Backtest review: chain-56 reference root | Removed, as recommended. |

## Decisions for the owners

Money and trust first. Each line gives the recommendation made, if any.

1. Founder pay has no end date: the timelock can renew 90-day budgets forever. No recommendation; a "no new
   budget after date X" rule would be a small change.
2. Takeover price: a takeover locks the slot's current price (`takeOverStake`). Recommended: keep. Reverting to the
   plain `launchStake` reopens the 16 × bypass; `max(launchStake, m.stake)` is the cheaper alternative.
3. Reserve draws: follow the pause, `markPaused`, wait, `drawReserve`, unpause procedure. Recommended rules:
   - never lift a pause on a pool with a pending draw, or cancel the draw;
   - send pause transactions privately;
   - prefer the market-level pause flag.
   Remaining trust: the pauser or Guardian could lift and re-apply a pause in one batch; a same-block mark is
   possible. Paying actual victims needs a separate claim contract.
4. `releaseReserve` sends the whole reserve of a stock with no open market. Decide whether a partial release is wanted.
5. Platform fee residual: at staker share 30 the platform fee of that market cannot exceed 10 bp.
   Recommended: accept. The alternative is capping the staker share at 25 bp, an economics change.
6. Other registry creators can fill a stock's 16 slots at gas cost. Recommended: keep `MarketFactory` as the only
   creator. Give any future creator its own bond.
7. Pool-side gas guard before wiring any feed (`OracleLib.tryReadFeed`). Recommended: Option A, a fixed feed gas and
   a named revert when too little gas is left. It also fixes wallet gas estimates for `pokePrice` and `accrue`.
8. Never wire `PythFeedAdapter` as a pool feed or into a quorum that needs it. Recommended: keep the age refusal.
9. Backtest on testnet without a chain-56 reference: accept "unavailable", or add `historyReference()` to the testnet
   `MockBStock`. That is a contract change; no recommendation.
10. A founder address the stock refuses keeps its `founderDue` forever. Recommended: accept, or let the timelock move
    a blocked slot's dues to `feeRecipient`.
11. Timelock settle path for pools with no recorded closer accepts any recipient and price. Recommended: keep it, and
    settle into `SettlementVault` with price override 0 unless the feed is broken.
12. No maximum-bond argument on `createRange` or `takeOver`. Recommended: add `maxStake` in a later version; until
    then the UI approves the exact amount.
13. Platform creators' share while closing for cause stays with MORE. Confirm, or route it to the reserve.
14. Directory: pauser and Guardian may zero the verifier, moderator and reporter at once. The pauser may release a
    reserved name. Recommended: keep both.
15. Directory: who are the verifier, moderator and reporter; the verification and appeal policy; the reserved-name
    list. Optionally block usernames starting with `0x`.
16. Directory: keep the extra report consistency checks (recommended). A reservation does not take a name from its
    holder (recommended: hide instead). Profile-only list entries: keep (recommended), or list only reported
    creators (two lines, no ABI change).
17. Branding: `hidden` belongs to the pool and survives a takeover. Recommended: keep. Keep the stricter name filter;
    widening it to other blank characters is optional. Clearing after settlement stays allowed.
18. Branding moderator and its policy; until appointed only the timelock can unhide.
19. `DUST_DEPOSITS` = 1e12 wei for every reward stream. Recommended: confirm. A stake under 1e-6 sUSD earns nothing.
20. A successor cannot replace a campaign with one that ends earlier. Recommended: keep.
21. `MAX_PIVOT_AGE` 1 day, live-tier time rule of `ResilientFeed`, oldest-time rule of `MedianFeed`, and the any-age
    tier. Recommended: keep. Set `pivotMaxAge` to the pivot's heartbeat plus a margin and consider a lower cap. Cap
    `fallbackMaxAge` at 1 day or keep it uncapped.
22. Too little gas burns all gas in feed reads. Recommended: confirm as a stopgap until item 7.
23. Default bond step 25% and the 100,000 MORE minimum: check against the real MORE price.
24. A factory that is no longer the closer cannot open markets. Confirm.
25. Deploy scripts accept an explicitly named deployer as multisig or fee recipient, with a warning. Choose whether to
    reject it.
26. `UnauthorizedDistributor` stays in `ICoinVault`, unused, for decoding. Keep or remove.
27. Keeper: skips empty drips (agreed); `STAKE_DUST` 1e15 versus `DUST_DEPOSITS` 1e12 (either is safe);
    `KEEPER_GAS_LIMIT` 4,000,000 rests on an extrapolated 16-market drip; it never rebalances a closing market (confirm).
    Confirm `marketAddress()` and `marketQuoteBalance()` exist on the live tax processor.
28. Indexer:
    - creator returns weighted by value locked rather than xSTOCK equity;
    - a closing market counts as live for survival;
    - an operator's own trades count as volume;
    - non-factory markets are excluded;
    - 3-hour gap tolerance;
    - a creator window return needs a covering tenure with a known start value;
    - gap retry defaults (8 tries).
29. Mini App:
    - an unreadable bond disables Open and Take over (confirm);
    - an unreadable lens still offers Apply once effective (the simulation refuses);
    - `LIST_MAX` 400 and a 3-minute refresh;
    - `DIR_SCAN_MAX` 2,000;
    - reports stale after 48 hours;
    - UI text limits: description 2,000 bytes, strategy 4,000, bio 1,000;
    - campaign pre-check uses the client clock;
    - ask Flap to strip image metadata;
    - whether `RevenueDistributor` should expose its tier table.
30. Backtest:
    - the exit is the largest single redeem; decide whether to add an exit of both sides;
    - `BT_BINANCE_CHAINS = [56]` decides "no history" versus "failed";
    - whether the $1,000 opening-cash comparison should become a contract proposal (`docs/BACKTEST.md` 2.3).

## Not done, on purpose

- **Oracle wiring.** `MedianFeed`, `ResilientFeed` and `PythFeedAdapter` are not wired into any market or deploy
  script. Decision 7 and the checklist in `docs/ORACLES.md` come first.
- **Deployment.** Nothing from version 2 is deployed; see "Deployment status" above for what is on testnet and
  what a deployment needs. The deploy scripts refuse `--broadcast` without `MORE_ALLOW_BROADCAST=true`.
  Placeholders `0x…0a0001` to `0x…0a000a` remain in `manifest.json` and `Component.tsx`. The CoinVault upgrade must
  link a new `CoinVaultInfo` library.
- **Live testnet validation.** No flow has run against deployed contracts. The Mini App tests use a mock host;
  the indexer tests use a synthetic chain and a local anvil node. The fork tests were not re-run in this final
  pass. The last run, on 2026-12-22, passed 17 of 17.
- **Shared Mini App market list.** Each screen still reads its own list. It is a larger refactor with timing risk
  to the list tests.
- **Dust threshold in `LeveragePool` and `PoolSwapLib`.** It needs bytes the pool does not have (156 spare).
- **Keeper and indexer watching `PauseMarked`, `PauseMarkCleared`, `ReserveReleased` and `CampaignReplaced`.** They
  are not part of the v1 statistics or the keeper's tasks. The keeper does not use `registry.activePools` yet.
- **Creator username on the market page.** The page shows the creator's address and a "View creator" link.
- **Audit.** Not started.
- **Version 1 documents.** `docs/TEST-PLAN.md`, `docs/MECHANISM.md`, `docs/BUILD-NOTES.md`, `docs/UI-PLAN.md` and the
  version 1 parts of `README.md` still describe version 1. `README.md`, `TEST-PLAN.md` and `UI-PLAN.md` say so; a
  V2 test plan and a V2 mechanism review do not exist.

## Verification commands

Run from the repository root after `forge build` and `npm ci --ignore-scripts` in `keeper/` and `indexer/`.
Counts seen on 2026-12-22:

```sh
(cd contracts && ~/.foundry/bin/forge test --offline --no-match-path 'test/fork/*')   # 78 suites, 1005 passed, 0 failed
(cd keeper && npm test)                                                               # 29 pass, 0 fail
(cd flap-ui && node scripts/gen-ui-abis.mjs --check && node scripts/check-miniapp-abi.mjs)
#   4 files up to date; 164 contract errors (90 with a message); 0 errors, 1 warning (placeholder addresses)
(cd indexer && npm test)                       # 45 pass, 0 fail, 0 skipped (the anvil test needs anvil and contracts/out)
node --test flap-ui/scripts/backtest/sim.test.mjs                                     # 22 pass, 0 fail
FLAP_WORK_DIR=<scratch template checkout> bash flap-ui/scripts/build-miniapp.sh
#   13 of 13 steps PASS; app:check 0 blocking, 16 manual-review warnings; state e2e 1030 of 1030
#   (221 states on 4 runs + 146 flows); dist/more.zip 120,599 bytes
```

`build-miniapp.sh` fetches the official Flap template from GitHub to confirm it is current, so it needs network access.
