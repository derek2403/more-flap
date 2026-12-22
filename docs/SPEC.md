# MORE on Flap: specification index

Status: revision 2, 2026-12-10. Nothing is deployed or audited.

MORE is a launchpad app on Flap: anyone opens an isolated 1.5x or 2x market on a whitelisted
tokenized stock (bStock). The leverage side holds the market's Flap token (for example NVDA2X); the
dollar side holds MORE's sUSD, staked in the market's StabilityPool.

## Documents

| Document | What it is | Role |
|---|---|---|
| [SPEC-CORE.md](SPEC-CORE.md) | Core contracts: LeveragePool, StabilityPool, sUSD, xSTOCK, MarketRegistry, RiskConfig, Treasury, LeverageMath, MarketLens, testnet mocks | source of truth for the core |
| [SPEC-FLAP.md](SPEC-FLAP.md) | Flap-side contracts: MarketLauncherFactory, MarketLauncher, MarketVaultFactory, MarketVault, FlapConfig, MarketRouter; Portal calls; worked numbers; review log (§18) | source of truth for the Flap side |
| [MECHANISM.md](MECHANISM.md) | Mechanism review for Flap's step 3, Chinese summary first | derived from the two specs |
| [TEST-PLAN.md](TEST-PLAN.md) | Unit, invariant and fork tests, fixtures, revert matrix, the gate before Flap's payment | derived from the two specs |
| [UI-PLAN.md](UI-PLAN.md) | Mini App, Launcher UI and Vault UI: screens, calls, wallet allowlist, zh/en/ko copy | derived from the two specs (version 1) |
| [research/](research/) | Flap Pool Launch and Flap UI research notes | facts the specs cite |
| [SPEC-V2.md](SPEC-V2.md) | Version 2: one platform coin, markets opened by staking it, growing opening bond, closing and settlement, fees, campaigns, revenue sharing, reserve draws, deploy scripts | source of truth for V2; replaces SPEC-FLAP |
| [BRANDING.md](BRANDING.md) | `MarketBranding`: creator-published market names, images, links and risk level; validation, moderation, what interfaces must always show | V2 periphery |
| [PROFILES.md](PROFILES.md) | `CreatorDirectory`: profiles, the verified badge, reported statistics (definitions version 1), trust statement | V2 periphery |
| [ORACLES.md](ORACLES.md) | `MedianFeed`, `ResilientFeed`, `PythFeedAdapter` (not wired into any market) and the checklist before wiring them | V2 price feeds |
| [BACKTEST.md](BACKTEST.md) | The Mini App's strategy backtest: data source, model, assumptions, tests | V2 Mini App; no contract change |
| [UPDATE-2026-12-22.md](UPDATE-2026-12-22.md) | Plain summary of the update of 22 December 2026: review fixes, new features, how they were checked | V2 change summary |

When documents disagree, the specs win and the derived document is wrong. A CI test compares the
shared constants (TEST-PLAN U-X02).

## Decisions and defaults

1. **Launch.** Two-sided bStock escrow; window 4 h – 14 days; withdrawals close `min(1 day, max(1 h, window / 4))`
   before the deadline; `open()` only after the deadline and within 4 days; one atomic transaction that
   ends with `Portal.launchTaxTokenV2`. Opening rule: dollar value = leverage value × (T − 1), the
   creator's pool backing counted on the leverage side; excess refunded pro rata.
2. **No trapped launches.** Creation minimums at today's prices, fee-capped matching, creator-only
   top-ups until the deadline, `canOpen()` / `openBlocker()`, and a permissionless `abort()` for
   blockers that time cannot fix.
3. **Supply and pool slice.** `totalSupply = 4 × capacity / NAV0`; about 96% to the vault as inventory
   (Token Dock); the Flap pool slice is the floor minimum + 2%, at NAV; unused creator backing and quote
   refunded. Numbers assume floor multiplier `m = 1`; MORE proposes `m = 0.1`.
4. **Quotes.** Mainnet default USDT, testnet default native BNB (testnet "USD" also supported); a quote
   needs a conversion route; Mini App sizes deposits at `r = 1` + 15%.
5. **Tax.** 1% buy and sell (1–3%), permanent. Model A: Flap's commission (5.4 bps of volume) is MORE's
   only share; the vault splits 80% stakers, 20% cushion, frozen per market at open.
6. **Fees.** NVDA2X mint and redeem 0.4% each way (0.3% stakers, 0.1% MORE); sUSD mint 0.1% (kept in
   the pool for NVDA2X holders, max 1%); sUSD stake and unstake free; sUSD redeem 0.1% plus a stale spread (0.5% per hour above 120 s, up to 5%); funding
   15% / 8% / 2% a year, 90% stakers, 10% MORE; launch fee 1%.
7. **Prices.** Mints and xSTOCK redeems need a price under 120 s; sUSD redeems up to 24 h; pair exit
   none. A price-jump guard (15% within an hour, or a `uiMultiplier` change) holds guarded operations for
   15 minutes; feed changes must stay within 2%.
8. **Swaps.** PancakeSwap V3 SmartRouter (the V2 NVDAB pairs are nearly empty); conversion chunks of
   $1,000 every 300 s with a 0.5% oracle bound; routes cannot be removed; 7-day fallback pays stakers in
   the quote.
9. **StabilityPool.** Accrues funding before every deposit change; rewards and fees stream over 3
   days; contributors' stakes move with `moveDeposit`; withdrawal delay available, default 0.
10. **Governance.** 24 h timelock for all loosening, with the Flap Guardian as proposer and canceller;
    the Guardian does not bypass it. The MORE multisig and the Guardian can pause mints and tighten at
    once; ceiling cuts ramp at 0.05 per day. Launchers and vaults upgrade only through Guardian beacons.
11. **Contract size.** Linked libraries planned from the first commit; `forge build --sizes` in CI.

Deviations from the approved design are listed in SPEC-FLAP §13; every reviewer objection and its
decision is in SPEC-FLAP §18.

## Open questions for Flap

1. Can a launch use the bStock itself as the pool quote? (Default: no; USDT on mainnet.)
2. Is about 96% of supply as vault inventory, with a pool share near 4%, acceptable?
3. Tax model A (commission to MORE, vault keeps nothing for MORE) or model B (no commission, vault pays
   MORE by Flap's `6 / taxRate` formula)?
4. May the vault call MORE contracts (pool, StabilityPool, Treasury, FlapConfig, RiskConfig)?
5. Will `taxDuration = type(uint32).max` stay accepted?
6. Floor multiplier `m = 0.1` for both factories, and enabling both factories.
7. Is the Guardian as proposer and canceller of MORE's timelock, instead of direct setter power over
   MORE's core settings, acceptable for the Low Risk badge?
8. Does Flap want a 48 h delay on its own beacon upgrades of MORE launchers and vaults?
9. Does `graduationFloorV2` without a launcher return the vault factory's multiplier?
10. Is a `msg.value` field accepted in a launcher data schema?
11. Should the launcher `description()` `quoteToken` be the escrowed bStock or the pool quote?
12. UI: full-screen Vault UI; in-host navigation from the Mini App; a resolved vault as approval
    spender; `launcher-config-preview/v1` on chain 56; the slug `more`; an sUSD approval in the Vault UI.
