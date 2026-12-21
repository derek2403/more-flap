# MORE V2 — TO DO

Handoff for branch `v2-platform-coin` at `32f2195`. The three features below are requested and still unimplemented. Start with A. Document assumptions before coding, commit each feature separately and keep the existing creation and trading flows usable without analytics. Leave oracle changes and deployment for later.

## First, distinguish the balances

Both opening deposits are the same underlying stock pooled in LeveragePool. The leverage side receives xSTOCK and the dollar side receives sUSD. Staking sUSD is a separate action. When leverage is too high, StabilityPool can exchange staked sUSD for discounted stock. The pool burns that sUSD, reducing debt. This creates no cash for buying stock.

A DEX stock sale builds the market's `reserveBalance`. A buy requires that balance, a route and an expired cooldown. CoinVault's MORE rewards and the platform risk reserve are separate. See `contracts/src/core/LeveragePool.sol` functions `seed`, `_spOffset`, `_sellDex` and `_buyZone`.

**No change to opening reserves approved.** Model zero opening cash first. Optionally compare a hypothetical $9,000 stock plus $1,000 cash scenario against $10,000 stock. Specify who supplies and owns cash, how debt and initial leverage change, and how exits and settlement work before proposing any contract change. Never double count deposits.

## A. Strategy backtesting

- Add Run Backtest before market creation in `flap-ui/miniapp/more/Component.tsx`. Reuse the chosen stock, range sliders, seed ratio, fee settings, presets and advanced strength. Offer 7D, 30D, 90D and 1Y. Compare strategies on identical prices, dates and opening capital.
- Select a reviewed historical data source compatible with Flap. Record timestamps, stock identity, splits, market sessions, missing intervals and data freshness. Show unavailable or incomplete history explicitly. Keep synthetic fixtures confined to tests or clearly labelled demos.
- Mirror `contracts/src/libraries/LeverageMath.sol` and LeveragePool. Use stock exposure divided by equity, including cash and subtracting sUSD debt. Trade only outside the band. Use fixed targets or directional advanced targets. Apply funding when eligible, available staked offsets first on sells, DEX chunk limits, slippage, cooldown, execution delays, closures and finite reserves. Apply user fees only to eligible operations. Explain assumptions and avoid future price information.
- Show net xSTOCK return, maximum drawdown, executed rebalances, execution costs, funding, elapsed time outside range and blocked buys. Label simulations separately from actual results.
- Test flat prices, exact boundaries, jumps, depleted reserves, partial fills, delayed execution, weekends, missing prices and zero equity. Compare deterministic traces to Foundry scenarios.

## B. Creator profiles and leaderboard

- Index factory creation, takeovers, closing and settlement plus pool mint and redemption events and timestamped NAV snapshots. Handle duplicate logs and chain reorganizations. Preserve original creator and current operator separately. Attribute results by tenure.
- Add wallet-linked profiles, username and a revocable verified badge. Define who may verify before enabling badges. Always display wallet addresses. Prevent users self-verifying.
- Show markets created, current TVL, historical returns, maximum drawdown, trading volume, unique active traders and survival rate. Define windows, weighting, survival denominator and trader identity through gateway calls. Avoid double counting staked sUSD as extra TVL. Include closed markets. Show missing data as unavailable.
- Add sortable rankings and drill-down to markets. Aggregate across all registry pages. Test duplicate names, takeovers, settled pools, empty history and more than 50 markets.

## C. Custom market names and branding

- Add optional market name, logo, banner, description, strategy explanation, social links and creator-declared risk level. Preview before publication. Show branding on market cards, details and creator profiles with Trade and Stake actions.
- Authorize updates against the current factory creator. Test takeover permission changes. Bind metadata to chain and pool address. Preserve generated token symbols and show underlying stock, full copyable pool address, real leverage settings and fee breakdown independently of branding.
- Check Flap SDK media and endpoint restrictions before choosing storage. Validate file types, sizes, links and text. Render plain text, provide safe fallbacks and keep creator claims separate from verification and protocol risk information.

## Verification and release

Read `docs/SPEC-V2.md`, `flap-ui/README.md` and the installed Flap template rules. Add English and Chinese copy. Run affected unit tests, Mini App typecheck and browser checks for desktop and mobile. If contracts change, rebuild and regenerate UI ABIs before checking them.

```sh
(cd contracts && ~/.foundry/bin/forge test --offline --no-match-path 'test/fork/*')
(cd keeper && npm test)
(cd flap-ui && node scripts/gen-ui-abis.mjs --check && node scripts/check-miniapp-abi.mjs)
```

V2 addresses are placeholders. Historical data integration, indexer hosting, verification authority, media review and live testnet validation remain open. Record outstanding dependencies with each feature. Do not present sample returns, creator stats or badges as real.
