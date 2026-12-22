# Docs

Index of the design and research notes for MORE. Start with `SPEC.md`.

| Path | Contents |
| --- | --- |
| `SPEC.md` | One-page index of the specification: the documents, decisions and defaults, open questions for Flap. |
| `SPEC-V2.md` | Version 2 design: one platform coin on Flap, markets opened by staking it (`MarketFactory`, growing opening bond, 16 slots per stock), closing and settlement, fees, campaigns, revenue sharing, founder pay, reserve draws, deploy scripts. |
| `BRANDING.md` | `MarketBranding`: creator-published market names, images, links and risk level; validation rules, who may write, moderation, what interfaces must always show. |
| `PROFILES.md` | `CreatorDirectory`: creator profiles, the verified badge, reported statistics and their definitions (version 1), trust statement. |
| `ORACLES.md` | `MedianFeed`, `ResilientFeed`, `PythFeedAdapter` (not wired into any market): how they behave, and the checklist before wiring them. |
| `BACKTEST.md` | Strategy backtesting in the Mini App: data source, model and assumptions. Not written yet; the Mini App work adds it. |
| `SPEC-CORE.md` | Specification of MORE's core market contracts: LeveragePool, StabilityPool, sUSD and xSTOCK tokens, MarketRegistry, RiskConfig, Treasury, LeverageMath, price-jump guard, testnet mocks. |
| `SPEC-FLAP.md` | Specification of the Flap-side contracts: MarketLauncherFactory, MarketLauncher (two-sided escrow, opening rule, `open()`, `abort()`), MarketVaultFactory, MarketVault (inventory, proxies, tax split, cushion), FlapConfig, MarketRouter; exact Portal calls, floor and pool-slice numbers, open Flap questions as configuration, review log. |
| `MECHANISM.md` | Mechanism review for Flap (step 3), Chinese summary first, derived from the specs: two-sided escrow, NVDA2X pool share and floor-multiplier proposal, the vault, the tax and its split, every fee and adjustable parameter, risks. |
| `TEST-PLAN.md` | Unit, invariant and fork tests (live BSC testnet and mainnet Portal) with fixtures from SPEC-FLAP §11 and a revert-path matrix. |
| `UI-PLAN.md` | Screens, states and contract calls of the Mini App, Launcher UI and Vault UI; wallet allowlists and approval caps; zh/en (and ko) copy; in-Flap navigation. |
| `research/` | Notes on Flap's vault framework, the Flap team's requirements, and external protocols MORE depends on. |
| `BUILD-NOTES.md` | Decisions taken while building where the specification was silent, wrong or self-contradictory, one dated line each. |
| `more-fees.html` | Interactive fee calculator for a standard V2 market (open locally in a browser). |

The keeper and the indexer are documented in `../keeper/README.md` and `../indexer/README.md`.

Add each new document to this table and to `SPEC.md`.
