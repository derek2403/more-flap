# MORE V2 | Founder settings and economics

**Jing Yuan and Derek** — use this page to agree on the BSC testnet settings. The figures below are launch proposals and code defaults at `d5f9296`. The [V2 testnet core](../../deployments/97-v2-test.md) is deployed. The coin launch and audit are pending. Agreement here does not configure a contract.

## Decisions to make together

Reply with **keep** or a replacement value for each row. Keep production decisions separate from this test run.

| Review | Proposed testnet choice | Why it matters |
| --- | --- | --- |
| 1. Supply | MORE, 1 billion tokens, 70/10/10/5/5 split | Determines rewards, launch liquidity and both founder grants. |
| 2. Sale | 1,250 lots at 0.01 tBNB, 3 days, no wallet cap | Can testers fill all 12.5 tBNB? Check Flap's actual minimum before choosing a smaller raise. |
| 3. Token tax | 3% on buys and sells, split proceeds equally | Higher tax makes entering and exiting MORE more expensive. |
| 4. Market access | 1M MORE base bond, +250k per existing pool, $1,000 opening stock | Limits spam but can price out creators as MORE appreciates. |
| 5. Trading | Standard 0.40%, custom default 0.28% | Determines what traders pay and how much creators and stakers receive. |
| 6. Founder pay | Start with zero budgets, then test one capped budget | Agree on the stock, units per founder, expiry and whether renewals should ever stop. |
| 7. Rewards | 700M MORE over four years | Choose which pools qualify and how to divide the first 100% of weights. |
| 8. Wallets | Confirm both founder addresses, administrator, fee recipient and deployer | These roles have different powers. Verify each address together before deploying. |

**Who controls what?** The launch team chooses the coin terms once. Governance controls protocol settings through a timelock. Individual creators choose stock, deposits, leverage strategy and eligible fees. The [creator controls](#what-a-market-creator-can-choose) below are available independently for each market.

## One coin for the platform

| Allocation | MORE | Purpose and control |
| --- | ---: | --- |
| Staking rewards · 70% | 700,000,000 | Remainder after the other allocations. Streams to eligible sUSD stakers in selected markets. |
| Liquidity · 10% | 100,000,000 | Paired with the BNB raised so people can trade MORE. Launch team chooses 5%–44.99%. |
| Presale · 10% | 100,000,000 | Goes to lot buyers. Must match the liquidity percentage so buyers and the pool start at the same price. |
| Founder A · 5% | 50,000,000 | Fixed grant to the first founder address. |
| Founder B · 5% | 50,000,000 | Fixed grant to the second founder address. |

Changing both liquidity and presale to 15% would leave 60% for staking. Each founder still receives 5%.

**Vesting.** Each grant unlocks zero at launch, 12.5M after 365 days and the remaining 37.5M in 36 monthly instalments. All 50M vest by day 1,460. The recipients are fixed. Trading compensation below is separate.

**Staking rewards.** The launch team chooses 90 days to 10 years. Four years gives an initial schedule of about 479,452 MORE per day across all selected pools. The clock starts with the first nonempty market list. The timelock or Guardian can assign up to 16 pools across the protocol, with weights totaling 100%. A 20% weight initially schedules about 95,890 MORE per day for that pool. Skipped allocations stay in the reserve. Actual payouts depend on eligible stakes, distributions and refills. There is no fixed APR.

### How the sale works

- **Lot size** controls the smallest purchase. 100M ÷ 1,250 = 80,000 MORE per lot. The launch team can choose 10–100,000 lots. The allocation must divide evenly.
- **Price** controls the raise. At 0.01 tBNB per lot, one MORE costs 0.000000125 tBNB. All 12.5 tBNB raised goes into liquidity. This leaves no presale proceeds for operations.
- **Wallet cap** defaults to zero, meaning unlimited. A cap of 10 lots would limit each address to 800,000 MORE and require at least 125 buying addresses to fill the sale.
- **Deadline** can be 1 hour to 14 days. All lots must sell before launch. An unsuccessful sale needs the failure and refund flow.
- **Flap approval** is required for both factories. The Portal checks its minimum at creation and launch. The proposed 12.5 tBNB is a target, not a verified network minimum.

### Two different buybacks

| Source | Where the money goes | Effect on MORE |
| --- | --- | --- |
| Trading MORE | Equal buy and sell tax, 1%–5% at launch. Default 3%. Of BNB the vault receives, 50% goes to the fee recipient and 50% funds buybacks. Governance can set the recipient share to 0%–50%. | Purchased MORE replenishes staking rewards and can circulate again. |
| Eligible xSTOCK trading | A share of stock fees is accumulated, converted and used to buy MORE. See the worked example below. | Purchased MORE goes to the burn address `0xdead`. Reported total supply stays unchanged. |

For every 1 BNB of tax **received by the vault**, the default split sends 0.5 BNB to the recipient and budgets 0.5 BNB for purchases. Purchases require execution by an authorized operator. The token-tax buyback defaults to at most 1 BNB per call with a 10-minute cooldown.

## What a market creator can choose

### 1. Stock, bond and opening deposits

Choose a supported stock. Multiple creators can offer different strategies for the same stock. Each pool has a unique address. Up to 16 unsettled pools can share one stock, independently of the 16 reward slots across the platform.

**Bond.** The creator locks MORE to hold a market slot. It earns no yield and is returned on settlement or eligible takeover. Governance chooses the base and increment. The default adds 25% of the original base for every existing unsettled pool of that stock.

| Slot opened | MORE required | Illustrative cost at $0.001 per MORE |
| --- | ---: | ---: |
| First | 1,000,000 | $1,000 |
| Second | 1,250,000 | $1,250 |
| Fifth | 2,000,000 | $2,000 |
| Sixteenth | 4,750,000 | $4,750 |

Recheck the quote before signing. Another opening can change it. The factory allows a base of 100,000–1 billion MORE and a step of 0%–100%. An eligible takeover prices the slot at its current cost, refunds the previous bond and directs future commissions to the new creator.

**Collateral.** Deposit at least $1,000 of underlying stock in total, separately from the bond. The leverage side issues xSTOCK, which carries leveraged exposure. The optional dollar side issues sUSD, which can be staked separately.

| Example deposit | Result |
| --- | --- |
| $1,000 leverage side + $0 dollar side | Opens at 1.00×. A higher target alone cannot buy additional stock. |
| $1,000 leverage side + $750 dollar side | Opens at 1.75× because $1,750 ÷ $1,000 = 1.75. Requires a target of at least 1.75×. |

Both deposits enter the same stock pool. Staked sUSD can absorb a sell by exchanging debt for discounted stock. A DEX sale can build cash for future buys. Opening cash is zero. Neither staking rewards nor the platform risk reserve supplies that cash.

### 2. Leverage sliders and strategy

The lower slider sets when to buy. The upper slider sets when to sell. At either boundary or inside the range, the pool does nothing. The Mini App starts at 1.40×–1.60× in Balanced mode.

| Setting | Allowed values | Effect |
| --- | --- | --- |
| Lower trigger | 1.05×–1.95× | Below this level a keeper can attempt to buy stock. |
| Upper trigger | 1.15×–2.10× | Above this level a keeper can attempt to reduce exposure. |
| Width | 0.10×–0.30× | A narrower band can trigger more trades and execution costs. Midpoint must be at most 2.00×. Stock ceilings also apply. |
| Fixed target | 1.10×–2.00×, at least 0.05× inside both edges | Presets choose the destination for either direction. Also limits opening leverage. |
| Advanced strength | 20%–80%, initially 50% | Sets how far across the band each trade aims. The midpoint remains the opening limit and funding reference. |

For a **1.60×–1.90×** range, the same trigger can produce different trades.

| Mode | Buy toward | Sell toward |
| --- | ---: | ---: |
| Conservative | 1.65× | 1.65× |
| Balanced | 1.75× | 1.75× |
| Aggressive | 1.85× | 1.85× |
| Advanced at 20% | 1.66× | 1.84× |
| Advanced at 80% | 1.84× | 1.66× |

At 80%, the destination is 0.24× across a 0.30× band. Advanced targets are clamped to 1.10×–2.00×. Actual leverage can remain outside the range because of reserves, execution delays, liquidity or price checks. Treat the strategy as fixed when opening a market.

### 3. Trading fees

Choose **Standard** (initial selection) or **Custom**. The combined taker fee applies on each eligible standalone xSTOCK mint or redemption. Entering and exiting are separate transactions. There is no extra taker charge on top of the total.

| Component | Standard default | Custom default | Who sets custom rates |
| --- | ---: | ---: | --- |
| Staker incentive | 0.30% | 0.15% | Creator picks 0.10%–0.30%. Rewards sUSD stakers in stock. |
| Creator commission | Included in platform fee | 0.03% | Creator picks 0%–0.15%. Rewards the market operator. |
| Platform fee | 0.10% | 0.10% | Governance sets 0.05%–0.15%. Funds operations, buybacks and reserves. |
| Total | **0.40%** | **0.28%** | Must stay within 0.20%–0.40%. Total buttons adjust the staker rate. |

All limits apply together. For example, 0.30% for stakers plus 0.05% commission plus 0.10% platform would total 0.45% and fail. At 0.30% for stakers, at most 0.10% remains for platform and commission combined.

**After opening**, a custom creator can change commission and staker rates. Increasing commission, cutting the staker rate or increasing the total requires seven days of public notice. Anyone can apply the change during the next seven days. If that window closes, refile. Other valid changes take effect immediately.

### 4. Optional extras after opening

- **Reward campaign.** A creator can supply at least 1 MORE for 1–90 days. One campaign runs at a time. A 300,000 MORE budget over 30 days schedules 10,000 per day, shared by eligible stakers. This comes from the sponsor's wallet.
- **Branding.** Edit the name, logo, banner, description, strategy, risk label and social links. The underlying stock and pool address still identify the market.
- **Creator profile.** Choose username, avatar and bio. A separate verifier grants badges. Reported performance requires an operating indexer.

## Where a $10,000 trade goes

Assume an eligible standalone transaction, active distribution, an independent creator, eligible stakers, no rebate and sufficient approved founder budgets. Amounts are dollar equivalents of underlying stock before rounding.

| Final recipient or use | Standard | Custom default |
| --- | ---: | ---: |
| sUSD stakers | $30.00 | $15.00 |
| Market creator | $3.00 | $3.00 |
| MORE buyback and burn | $3.00 | $4.00 |
| Risk reserve | $1.00 | $1.50 |
| Operations after founder pay | $2.00 | $3.50 |
| Founder A | $0.50 | $0.50 |
| Founder B | $0.50 | $0.50 |
| **Total paid by trader** | **$40.00** | **$28.00** |

**Standard** includes the creator's 30% inside the $10 platform fee. The other shares are 30% burn, 10% reserve and 30% operations before founder pay. **Custom** charges the creator's $3 separately. The remaining $10 splits into 40% burn, 15% reserve and 45% operations before founder pay.

**Founder compensation** accrues on eligible trades. Opening a market alone earns neither founder a payment. Each can receive up to 5% of the eligible allocation base from operations. The timelock must approve a per-founder cap in units of each stock for at most 90 days. Without approval, both founders receive $0 in this example and operations retains $3 standard or $4.50 custom. The code permits repeated renewals. The risk reserve has a controlled withdrawal process and provides no automatic insurance payout.

## Other protocol settings creators cannot change

| Testnet setting | What it does |
| --- | --- |
| sUSD mint and redemption · 0.10% each | Charges for entering and exiting the dollar side. Staking existing sUSD has no separate staking fee. |
| Annual funding · 15% lower, 8% target, 2% upper | Reference rates on outstanding sUSD when funding applies. Funding increases debt against xSTOCK equity. Treasury gets 10% of accrued funding and stakers get the rest. Realized staking yield varies. |
| Offset discount · 1%, withdrawal delay · 0 | Stakers may receive discounted stock in exchange for sUSD during deleveraging. They bear stock price risk. No configured withdrawal wait on testnet. |
| Stock cap · $1M | Limits new deposits across pools sharing the mock stock. |
| DEX chunk · $5,000, cooldown · 5 minutes, slippage · 1% | Limits each swap, spacing between swaps and acceptable execution price. Large adjustments may need several calls. |
| Closure · 7 days ordinary, 1 day broken | Gives holders time before settlement. A market below $1,000 for 14 days can qualify for inactivity closure. |
| Governance delay · 24 hours | Scheduled governance actions wait before execution. Emergency pause is a separate power. |

**MORE membership** is a separate deposit for trading rebates. At 10k, 50k, 100k, 500k, 1M and 5M MORE, the nominal platform-fee discounts are 5%, 10%, 15%, 20%, 30% and 40%, respectively. A top-up restarts the 24-hour wait for the full balance. Withdrawals are available anytime. Eligible recipients claim stock rebates later. The platform must retain 0.05% and the effective total must stay at least 0.20%. A 40% rebate on a $10 platform fee saves at most $4.

## Testnet handoff

1. Exchange **public addresses only** for both founders. Verify each independently. Keep private keys and recovery phrases out of chat, Git and this checklist.
2. Record the test administrator (`MORE_MULTISIG`), fee recipient (`MORE_FEE_RECIPIENT`), and both founder addresses (`MORE_FOUNDER_A`, `MORE_FOUNDER_B`) in local deployment configuration. A single test administrator can act alone. Test multisig approvals separately before production.
3. Fund the deployer with testnet gas separately from the sale. Verify Flap factory approvals, minimum raise and the required token address suffix `7777`.
4. Follow the [deployment handoff](../../TO%20DO.md). Run `DeployMarketFactory.s.sol` after coin launch. Activate revenue distribution and reward weights before checking payouts.
5. Test one standard and one custom market. Compare a trade with the table above, repeat with no founder budget, then with a rebate. Test a blocked buy with zero cash and a sell that replenishes cash. The testnet stock, feed and swap router are mocks.

### Check the implementation

[Launch and market specification](../SPEC-V2.md) · [Testnet settings](../../contracts/script/DeployTestnetV2.s.sol) · [Market factory](../../contracts/src/periphery/MarketFactory.sol) · [Fee distribution](../../contracts/src/revenue/RevenueDistributor.sol) · [Founder budgets](../../contracts/src/revenue/FounderBudget.sol) · [Creation screen](../../flap-ui/miniapp/more/Component.tsx)
