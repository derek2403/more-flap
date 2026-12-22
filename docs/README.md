# Docs

Index of the design and research notes for MORE. Start with `SPEC.md`.

| Path | Contents |
| --- | --- |
| `SPEC.md` | One-page index of the specification: the documents, decisions and defaults, open questions for Flap. |
| `SPEC-V2.md` | Version 2 design: one platform coin on Flap, markets opened by staking it (`MarketFactory`, growing opening bond, 16 slots per stock), closing and settlement, fees, campaigns, revenue sharing, founder pay, reserve draws, deploy scripts. |
| `UPDATE-2026-12-22.md` | Plain summary of the update of 22 December 2026: the review fixes by area, the three new features, what the independent reviews caught, and how to check. |
| `BRANDING.md` | `MarketBranding`: creator-published market names, images, links and risk level; validation rules, who may write, moderation, what interfaces must always show. |
| `PROFILES.md` | `CreatorDirectory`: creator profiles, the verified badge, reported statistics and their definitions (version 1), trust statement. |
| `ORACLES.md` | `MedianFeed`, `ResilientFeed`, `PythFeedAdapter` (not wired into any market): how they behave, and the checklist before wiring them. |
| `BACKTEST.md` | The Mini App's strategy backtest on `/create`: Binance K-line data and its limits, the simulator that mirrors `LeveragePool`, the strategies compared, the results shown (including the real xSTOCK exit), tests and outstanding dependencies. |
| `SPEC-CORE.md` | Specification of MORE's core market contracts: LeveragePool, StabilityPool, sUSD and xSTOCK tokens, MarketRegistry, RiskConfig, Treasury, LeverageMath, price-jump guard, testnet mocks. |
| `SPEC-FLAP.md` | Specification of the Flap-side contracts: MarketLauncherFactory, MarketLauncher (two-sided escrow, opening rule, `open()`, `abort()`), MarketVaultFactory, MarketVault (inventory, proxies, tax split, cushion), FlapConfig, MarketRouter; exact Portal calls, floor and pool-slice numbers, open Flap questions as configuration, review log. |
| `MECHANISM.md` | Mechanism review for Flap (step 3), Chinese summary first, derived from the specs: two-sided escrow, NVDA2X pool share and floor-multiplier proposal, the vault, the tax and its split, every fee and adjustable parameter, risks. |
| `TEST-PLAN.md` | Unit, invariant and fork tests (live BSC testnet and mainnet Portal) with fixtures from SPEC-FLAP §11 and a revert-path matrix. |
| `UI-PLAN.md` | Version 1 plan: screens, states and contract calls of the Mini App, Launcher UI and Vault UI; wallet allowlists and approval caps; zh/en (and ko) copy; in-Flap navigation. The V2 Mini App (markets, backtest, branding, profiles and rankings) is described in `../flap-ui/README.md`. |
| `research/` | Notes on Flap's vault framework, the Flap team's requirements, and external protocols MORE depends on. |
| `BUILD-NOTES.md` | Decisions taken while building where the specification was silent, wrong or self-contradictory, one dated line each. |
| `more-fees.html` | Interactive fee calculator for a standard V2 market (open locally in a browser). |

The keeper and the indexer are documented in `../keeper/README.md` and `../indexer/README.md`. The Mini App's
screens, its manual-review notes for Flap and what must happen outside the code before each feature is live are in
`../flap-ui/README.md`. Its state tests run 1,030 checks on a mock host (2026-12-22). The current hand-off, with
the review outcomes and the decisions left to the owners, is `../TO DO.md`.

Add each new document to this table and to `SPEC.md`.
