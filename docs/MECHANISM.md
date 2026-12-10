# MORE on Flap: mechanism review

Status: revision 2, 2026-12-10, for step 3 of Flap's process (mechanism review). Nothing is deployed
or audited. This document is derived from `SPEC-FLAP.md` (the Flap-side contracts, the source of
truth) and `SPEC-CORE.md` (the core); where they say more, they win. Every number here is the same as
in SPEC-FLAP §11. The review log of both specifications is SPEC-FLAP §18.

Facts about Flap come from `research/flap-pool-launch.md` and `research/flap-ui.md`, plus read-only
calls on 2026-12-10: `SALT_LOCK_FEE()` = 0.005 BNB on both chains; Portal `version()` = `v1.3.0`;
Flap's static quote prices: BNB $600, USDT and USD1 $1 (mainnet), testnet "USD" $1; Chainlink BNB/USD
$449.09; Atlas NVDAB/USD about $133; mainnet `featureFlags()` = 1 (creation paused), testnet 0.

---

## 中文摘要

**产品。** MORE 是 Flap 上的杠杆股票发射台（与 Corla、ONE 一样是 Flap 应用）。任何人都可以为白名单内的
代币化股票（bStock，例如 BNB Chain 上的 NVDAB，由 Atlas 喂价，18 位小数）开一个 1.5 倍或 2 倍的杠杆市场。
没有平台代币。

**每个市场相互隔离。** LeveragePool 持有 bStock。稳定方持有 sUSD（每枚是对池子价值的 1 美元债权），
杠杆方持有剩余价值 xSTOCK。没有借款，没有清算。市场的 Flap 代币（例如 NVDA2X）就是杠杆方：标准的 Flap
税代币，总量在发行时固定（容量 ÷ 初始净值 × 4），约 96% 放在该市场的 MarketVault 里作为库存，只有金库持有
等量 xSTOCK 时才 1:1 放出。xSTOCK 只能由金库铸造和赎回。sUSD 是 MORE 自己的代币，不在 Flap 上发行。

**流动性如何募集。** 双边托管，两边存入同一种 bStock。杠杆方只拿 NVDA2X；稳定方只拿 sUSD，并质押到该市场
的稳定池。开盘规则：稳定方价值 = 杠杆方价值 × (L − 1)（2 倍时相等，1.5 倍时为一半），创建者为池子提供的
bStock 计入杠杆方。较大一边的多余部分按比例退回。截止后才能开盘；`open()` 任何人都可以调用，一笔交易完成
建池、铸造、质押，最后通过 Flap Portal 发行 NVDA2X；任何一步失败，整笔回滚。未配平、被取消、或 4 天内未能
开盘，所有人原样取回 bStock。若开盘因创建者预算不足、地板不达标、白名单移除等无法等待解决的原因受阻，
任何人都可以调用 `abort()`，立即全额退回。

**池份额与地板。** NVDA2X 池的份额按 Flap 创建地板的最小值加 2% 设定，开盘价等于净值；池中的 NVDA2X 由
创建者存入的 bStock 1:1 支持，多余的 bStock 和报价退回。按地板倍数 1 计算，容量 10 万美元的市场池份额约 3.8%，
创建者成本约 3.1 万美元。我们建议地板倍数 **0.1**：成本降到约三分之一。理由：NVDA2X 的真正出口是金库按净值
申购赎回，而不是这个池子。

**税。** 买卖税各 1%（可设 1%–3%），永久有效，使 NVDA2X 贴近净值。只有池内交易被征税。Flap 先收协议费
（税的 10%）；Flap 佣金（1% 税时为余额的 6%，约为交易量的 0.054%）付给 MORE；其余全部进入市场金库，
80% 给 sUSD 质押者，20% 作为市场缓冲垫（协议自有的质押 sUSD）。MORE 不再从金库份额中抽成，总收入符合 Flap
金库佣金指引（约 0.06%）。分配比例在开盘时冻结，之后只能降低 MORE 的份额。

**费用。** 资金费：杠杆方按 sUSD 供应量向稳定方支付浮动利率（买入线 15%/年，目标 8%，卖出线 2%），
90% 给质押者，10% 给 MORE。NVDA2X 经金库申购、赎回各 0.4%（0.3% 质押者，0.1% MORE）。sUSD 铸造收 0.1%
（留在池中，归 NVDA2X 持有者，上限 1%），用于抵御预言机延迟抢跑；sUSD 质押、解押不收费；sUSD 赎回收 0.1%
（留在池中），价格超过 120 秒时另加随时间增长的价差。开盘募集额的 1% 作为发射费给 MORE。所有费率都有固定上限，
调整需要 24 小时时间锁，Flap Guardian 可以否决任何排队中的调整。

**风险边界。** 每个市场有价值上限（主网 NVDAB 默认 25 万美元）。铸造和 xSTOCK 赎回需要 120 秒内的价格，
sUSD 赎回接受 24 小时内的价格（加价差），配对退出不需要价格；价格一小时内跳动超过 15% 或拆股时，相关操作暂停
15 分钟确认。卖出区优先由稳定池以 1% 折价接走 bStock，DEX（PancakeSwap V3）只作后备且有预言机下限。MORE 多签
只能暂停新铸造、收紧参数（杠杆上限每天最多下调 0.05），不能暂停赎回和提取。金库和发射器由 Flap Guardian
通过 beacon 升级，因此 Guardian 能动用其中的资产，这一点在界面中明确说明。

---

## 1. What MORE is

MORE is a launchpad app on Flap. Anyone opens a leveraged market on a whitelisted tokenized stock
("bStock": an 18-decimal ERC-20 such as NVDAB, priced by an Atlas AggregatorV3 feed). Two tiers
only: 1.5x and 2x. There is no platform token.

Each market is isolated (as in Morpho Blue): no contract holds or reads another market's assets.

| Object | What it is | Who holds it |
|---|---|---|
| bStock | collateral, `C` units at price `P` | the market's LeveragePool |
| sUSD (`sUSD-NVDA2X`) | a $1 claim on pool value, supply `S` | dollar-side users, almost always staked in the market's StabilityPool |
| xSTOCK (`xNVDA2X`) | the leveraged claim on what is left, supply `X` | only the market's MarketVault |
| NVDA2X | the market's Flap tax token, fixed supply; one NVDA2X outside the vault = one xSTOCK inside it | leverage-side users and the NVDA2X Flap pool |

Quantities (SPEC-CORE §1.2): `V = C·P + U` (U = stable reserve from DEX sells, usually 0),
`E = V − S`, `NAV = E / X`, leverage `L = C·P / E`, backing `CR = V / S`. Nobody borrows and nobody is
liquidated: sUSD holders own a fixed dollar claim, xSTOCK holders own the rest.

Band (live, SPEC-CORE §1.3):

| Tier | buy zone below | target | sell zone above |
|---|---|---|---|
| 1.5x | 1.35 | 1.50 | 1.60 |
| 2x | 1.85 | 2.00 | 2.10 (= hard cap) |

A per-stock ceiling in `RiskConfig` may only tighten a band (shift it down), and a cut ramps at 0.05
per day.

## 2. Contracts and who calls what

```
creator ── Portal.newLauncher(MarketLauncherFactory, data){value} ──▶ MarketLauncherFactory ──▶ MarketLauncher (one per launch)
users   ── factory.escrow(launcher, side, amount) (the fixed approval spender) ──▶ MarketLauncher
anyone  ── MarketLauncher.open() ──▶ MarketRegistry.createMarket → LeveragePool.bind / seed → StabilityPool.deposit
                                 └─▶ Portal.launchTaxTokenV2 (last) ──▶ MarketVaultFactory.newVault ──▶ MarketVault
                                                                     └─▶ NVDA2X + NVDA2X/quote pool (LP burned)
                                                                     └─▶ MarketVault.initializeDistribution (inventory)
anyone  ── MarketLauncher.settle / settleMany ──▶ each contributor's NVDA2X and own staked sUSD
TaxProcessor ── quote revenue ──▶ MarketVault ── cycle() (anyone) ──▶ stakers / cushion
```

| Contract | Kind | Upgrade | Notes |
|---|---|---|---|
| MarketLauncherFactory | Flap Launcher Factory (`lf-v1`, inherits `LauncherFactoryBase`) | immutable; launchers behind a Guardian-only beacon | one factory for every whitelisted bStock |
| MarketLauncher | one per launch | beacon proxy, Guardian-only upgrade | holds escrow; runs `open()`, `abort()`, settlement |
| MarketVaultFactory | Flap Vault Factory (`pl-v1`, inherits `DirectLaunchVaultFactoryBase`) | immutable; vaults behind a Guardian-only beacon | accepts only launchers recorded under MarketLauncherFactory |
| MarketVault | one per NVDA2X | beacon proxy, Guardian-only upgrade | inventory, xSTOCK custody, tax processing, user entry point |
| MarketRouter | periphery, stateless | none | fixed approval spender for the Mini App |
| FlapConfig | MORE settings for quotes and conversion routes | none (24 h timelock settings) | router allowlist fixed at deployment |
| LeveragePool, StabilityPool, sUSD, xSTOCK | core, one set per market | none (minimal clones) | SPEC-CORE §3–§5 |
| MarketRegistry, RiskConfig, Treasury, MarketLens | core, shared | none | SPEC-CORE §6–§10 |

The core does not depend on Flap. MORE's own app can create and use markets through the same
`MarketRegistry` and pool functions. Flap is one distribution channel.

## 3. How liquidity is raised: two-sided escrow in the bStock

### 3.1 Creating a launch

The creator uses the Mini App's "open a market" form, which calls
`Portal.newLauncher(MarketLauncherFactory, abi.encode(LaunchConfig))` with Flap's `SALT_LOCK_FEE`
(plus the quote budget when the quote is BNB). The factory checks `data` exactly (re-encode and
compare) and deploys a MarketLauncher, which locks its own salt (0.005 BNB today, read live).

The creator chooses:

| Field | Bound | Example (`F2X`) |
|---|---|---|
| bStock | on the factory whitelist and listed in `RiskConfig` | NVDAB (testnet: mNVDAB) |
| tier | 1.5x or 2x | 2x |
| name, symbol, meta | symbol 1–16 of A–Z 0–9, prefilled, e.g. `NVDA2X` | |
| capacity (USD) | at most the stock's market cap ($250,000 for NVDAB); large enough that the pool slice uses at most half of it | $100,000 |
| initial NAV | $0.01 – $10,000 | $1 |
| quote | native BNB, or an ERC-20 enabled at the Portal and in FlapConfig with a conversion route; mainnet default USDT | BNB |
| tax | 1%–3%, buy = sell | 1% |
| escrow window | 4 h – 14 days | 3 days |
| backing, quote and fee budgets | at least the creation minimums (below) | 154 bStock, 45 BNB, 7.7 bStock |

From these the factory derives `totalSupply = 4 × capacity / NAV0` (400,000 NVDA2X).

**Creation minimums.** The factory refuses a launch that could not open at today's prices: backing
and quote must cover Flap's floor minimum plus 10% at the creation price, and the fee budget must
cover 1% of the largest possible raise (`capacity / P0`). So no creator can set a launch that looks
ready but cannot open. The Mini App suggests deposits sized for a $1 quote (`r = 1`) plus 15%, which
also covers a correction of Flap's static BNB price.

**What the creator pays** (§11 and Appendix A): the lock fee (lost), the pool quote (locked in the LP),
the bStock backing of the pool's NVDA2X (it stays in the market as leverage-side equity; pool buyers
acquire it by paying quote into the locked pool), and the 1% launch fee. Unused backing, quote and fee
budget come back after open. The creator earns no tax share. We expect creators to be MORE itself or
a sponsor of a market (for example a stock issuer), not anonymous users: at `m = 1` a $100,000 market
costs about $31,000, at `m = 0.1` about $10,000.

### 3.2 The two sides

| Side | Escrows | Receives at open |
|---|---|---|
| Leverage side | bStock | NVDA2X only (minted 1:1 with xSTOCK held by the vault) |
| Dollar side | bStock | sUSD only, staked in the market's StabilityPool |

Both sides escrow the same bStock, so the opening rule holds at every price and nobody needs a
stablecoin. Escrow calls take an amount and an ERC-20 approval, so they run in the Mini App, through
the MarketLauncherFactory as the fixed approval spender (`escrow(launcher, side, amount)`). There is
no cap on the number of contributors: `open()` stakes the dollar side as one position and settlement
is pulled per account, so `open()` costs the same gas for 2 or 2,000 contributors.

### 3.3 Opening rule and matching

At tier `T` (1.5 or 2.0):

```
dollar side value = leverage side value × (T − 1)
```

The creator's backing that enters the pool (`backingUsed`, §4.2) counts on the leverage side, because
the NVDA2X in the Flap pool is leveraged exposure like any other. All in bStock units, with leverage
escrow `Ltot`, dollar escrow `Dtot`:

```
Ldem = Dtot / (T − 1) − backingUsed          what the dollar side can carry
Lcap = capacity / (T × P) − backingUsed       what fits under the market cap
Lfee = what the creator's fee budget covers   (so the fee can never block the open)
L*   = min(Ltot, Ldem, Lcap, Lfee)            matched leverage escrow
Dm   = (L* + backingUsed) × (T − 1)           matched dollar escrow
```

The excess of each side (`Ltot − L*`, `Dtot − Dm`) is refunded pro rata, in bStock.
`LeveragePool.seed` re-checks `dollarStock == leverageStock × (T − 1)` exactly (SPEC-CORE §3.4).

### 3.4 `open()`

Callable by anyone **after the deadline** and until `deadline + 4 days`, when `canOpen()` is true:
matched, the bStock price under 120 s old, the quote price fresh, mints
not paused, the bStock still whitelisted, the quote still enabled with a route, and Flap's floor met.
One transaction, in this order (SPEC-FLAP §4.7):

1. Compute the pool slice, `backingUsed`, the matched amounts, the pool quote and the launch fee;
   check Flap's floor with the Portal's own view (`graduationFloorV2ForLauncher`).
2. `MarketRegistry.createMarket` (LeveragePool, StabilityPool, sUSD, xSTOCK).
3. Predict the NVDA2X and MarketVault addresses; `LeveragePool.bind(vault, vault)`.
4. Pay the launch fee (1% of the matched raise, in bStock) to MORE's fee recipient.
5. `LeveragePool.seed(lev, Dm, xTo = vault, sTo = launcher)`: xSTOCK for the leverage side and for the
   pool's NVDA2X goes to the vault's address; sUSD comes to the launcher.
6. Stake all sUSD in the StabilityPool as one launcher position.
7. **Last:** `Portal.launchTaxTokenV2`. The Portal calls `MarketVaultFactory.newVault` (the vault is
   created at its predicted address and checks the launcher is inside `open()`), deploys NVDA2X, seeds
   the NVDA2X/quote pool with `poolToken` and `poolQuote`, burns the LP, and delivers
   `totalSupply − poolToken` NVDA2X to the vault through `Distribution{target: VAULT}`; the vault sends
   the leverage side's NVDA2X to the launcher and keeps the rest as inventory.
8. Read-only checks (token address, vault, balances). Any failure reverts everything.

The approved design listed "mint xSTOCK to the vault, release NVDA2X, stake sUSD, then launch". The
vault only exists inside the launch, so xSTOCK is minted to its predicted address before it exists and
the NVDA2X is released inside the launch. The result is the same, in one transaction.

### 3.5 Settlement after open

Nothing is pushed in a loop. Each contributor's share is pulled:

- `settle(account)` and `settleMany(accounts)` (anyone; MORE's keeper runs them right after open) move
  the account's NVDA2X to it and move its share of the launcher's StabilityPool position, with every
  gain since open, into the account's own position (`StabilityPool.moveDeposit`; no sUSD leaves the
  StabilityPool). Neither can be blocked by a token blacklist.
- `withdraw()` (or `withdrawTo(to)`) pays the account's bStock refunds, and the creator's unused
  backing, fee budget and quote.

The dollar side is staked from the first block, as the design requires.

### 3.6 Timing, refunds, failure and abort

| Case | What happens |
|---|---|
| During the window | deposits allowed; withdrawals allowed until `deadline − withdrawLock` (`min(1 day, max(1 h, window / 4))`: 18 h for a 3-day window) |
| Side excess after matching | refunded pro rata after `open()`, in bStock |
| A side below the minimum at the deadline | everyone withdraws in kind; the creator withdraws the quote and both budgets |
| Matched but `open()` not done by `deadline + 4 days` (covers a weekend feed pause) | as above |
| `open()` blocked for a reason no price move can fix: bStock removed from the whitelist, quote or route gone, factory disabled by Flap, capacity cut | anyone calls `abort()`; everyone withdraws in kind at once |
| `open()` blocked by a price-dependent check: creator budgets short, floor not met, pool share out of range, not matched at this price | no `abort()` (a one-round price dip must not end a launch for good); `open()` works again when prices recover; the creator or the Guardian may cancel; otherwise the launch fails after 4 days |
| The bStock price moved more than the guard's step (15%) since the launch last saw it | the first `open()` only records the new price; `open()` works once a price within the step of it has held for the guard's `confirmDelay` (15 min), so one bad print cannot seed the market |
| Mints paused or price stale | `open()` waits; if it never succeeds, the launch fails after 4 days |
| Creator or Guardian cancels before open | as a failed launch |

`withdraw()` takes no argument and is never paused. Only Flap's salt-lock fee is lost on failure. A
contributor's bStock is locked for at most `withdrawLock + 4 days` (5 days), less when `abort()` or a cancel applies.

## 4. NVDA2X supply, pool share and price parity

### 4.1 Supply

NVDA2X `totalSupply` is fixed at launch: `4 × capacity / NAV0` (400,000 for a $100,000 market at $1).
NVDA2X outside the vault stays backed 1:1 by xSTOCK in the vault, so supply bounds how much leverage
the market can ever issue. A market full to its cap at target holds `E = capacity / T`; with four
times the supply, inventory lasts until NAV falls to `capacity / T / totalSupply` = $0.125 (−87.5%).
If it runs out, vault mints revert; pool trades and all redeems continue. `marketInfo()` shows the
inventory and this "NAV at exhaustion".

### 4.2 The pool opens at NAV, and only circulating NVDA2X is anyone's

The pool slice is the cheapest one that meets Flap's creation floor, plus 2% (§4.3):

```
poolToken   = sqrt(750 × m × totalSupply × NAV0 × r) / NAV0 × 1.02     r = quote market price / Flap static price
backingUsed = poolToken × NAV0 / P   bStock (creator's, the rest refunded)
poolQuote   = poolToken × NAV0 / quote market price                      pool price = NAV0 exactly
```

Every NVDA2X in the pool is backed by xSTOCK in the vault, paid for by the creator's backing.

Flap and terminals value a token as `totalSupply × pool price`, so every NVDA2X will show a market cap
equal to `4 × capacity` at NAV. Only the circulating NVDA2X (= xSTOCK; $41,300 in Appendix A) is owned
by anyone. The inventory (about 96% of supply) sits in the Flap Token Dock and cannot be sold without
first depositing bStock at NAV in the vault; it is "reserved", not a holding. `vault.description()`
puts circulating supply and value first.

### 4.3 Flap's floor and our multiplier proposal

Flap's creation floor: `quoteUsd(Flap) ≥ $750 × m × totalSupply / poolToken`, with Flap's static
quote price (BNB = $600, USDT = $1). With the pool at NAV the cheapest quote that passes is
`sqrt(750 × m × totalSupply × NAV0 × r)` in market USD, where `r = 1` for USDT and `0.75` for BNB today.
The static BNB price makes a BNB-quoted floor about 13% cheaper; MORE sizes deposits at `r = 1` and
treats that discount only as a refund, so a correction of Flap's static price cannot make a launch fail.

Cost of the pool slice (`supply = 4 × capacity / NAV0`; the creator pays this amount twice, as quote
and as bStock backing):

| capacity | m | USDT quote (`r = 1`) | BNB quote (`r = 0.75`) | pool share (BNB) |
|---|---|---|---|---|
| $100,000 | 1.0 | $17,320.51 | $15,000.00 | 3.75% |
| $250,000 | 1.0 | $27,386.13 | $23,717.08 | 2.37% |
| $100,000 | **0.1** | **$5,477.23** | **$4,743.42** | **1.19%** |
| $250,000 | **0.1** | **$8,660.25** | **$7,500.00** | **0.75%** |

All numbers in this document assume `m = 1`, the case MORE must be able to afford. **Proposal:
`m = 0.1` (1,000 bps) for MarketLauncherFactory and MarketVaultFactory.** Reasons:

1. The floor protects buyers of a token whose only exit is its pool. NVDA2X has a second, larger exit:
   the vault redeems any NVDA2X at NAV (in bStock) up to the whole market, and mints at NAV. The pool
   is a small trading venue, not the token's backing.
2. Every NVDA2X in the pool is backed 1:1 by xSTOCK paid for by the creator. The creator pays the slice
   twice (quote plus backing), on top of the launch fee.
3. At `m = 1` a $100,000 market costs the creator about $31,000; at `m = 0.1` about $10,000, still a
   serious commitment, and the floor still grows with supply.

We do not need the graduated label; the launcher checks `graduationFloorV2ForLauncher` before launching.

### 4.4 Keeping the pool near NAV

NAV moves with the stock price (about 2× the move at 2x). The pool price moves only by trades.
Arbitrage through the vault closes the gap:

- Pool below NAV: buy NVDA2X in the pool (1% buy tax, 0.25% pool fee), redeem at NAV (0.4% fee).
  Profitable below about NAV × 0.9836 at 1% tax (NAV × 0.9637 at 3%).
- Pool above NAV: mint at NAV (0.4%), sell in the pool (1% sell tax, 0.25%). Profitable above about
  NAV × 1.0167 at 1% tax (NAV × 1.0377 at 3%).

So the band is about ±1.7% at 1% tax, while vault mints and redeems are open. It widens when mints are
gated (price older than 120 s, a price jump being confirmed, leverage below the buy line after a
rally of about +8.8% at 2x, mint pause, inventory exhausted) or redeems are gated (price older than
120 s, `DeleverLiquidityShort`). The Vault UI says "mint closed" or "redeem waiting for a price" when
that happens, so buyers know the pool may be away from NAV. Tax liquidation sells NVDA2X into the pool
on each sell, which pushes the pool slightly under NAV; arbitrage absorbs it.

## 5. The vault (MarketVault)

One per NVDA2X, created by the Portal through MarketVaultFactory during `open()` (SPEC-FLAP §7).

| Duty | How |
|---|---|
| Inventory | receives `totalSupply − poolToken` NVDA2X via `initializeDistribution` (Hub only, once, exact amount) and keeps it in Flap's Token Dock; dock withdrawals are never gated. MORE tokens have no dividend slot |
| 1:1 release | NVDA2X leaves the vault only against xSTOCK minted to the vault, and comes back only to burn xSTOCK. Invariant: `inventory + xSTOCK supply = totalSupply` |
| xSTOCK custody | the vault is the pool's only leverage minter; xSTOCK never leaves it |
| User entry point | `depositLeverage`, `redeemLeverage`, `depositDollar`, `unstake`, `redeemDollar`, `unstakeAndRedeem`, `claimYield`, `pairExit`. Approvals only of bStock and NVDA2X |
| Tax revenue | `receive()` and `sync()` only book the balance delta (light, never revert). `cycle()` (anyone) dispatches, splits and converts |
| Tax conversion | converts the quote to bStock in chunks of at most $1,000 every 300 s on PancakeSwap V3 (WBNB→USDT→NVDAB or USDT→NVDAB), with a minimum from the oracles (quote price under 300 s, bStock under 120 s) less 0.5%; then mints sUSD through the pool. If no conversion has worked for 7 days, the stakers' share is paid to them in the quote |
| Cushion | protocol-owned staked sUSD. If `CR < 1`, `cover()` (anyone) first donates the cushion's pending bStock to the pool, then retires staked cushion sUSD, to restore backing |
| Disclosure | `description()` lists circulating supply, every fee, rate and recipient with live figures; `vaultUISchema()` lists every user and keeper method (including `sync`) |
| Guardian | every permissioned function accepts the Flap Guardian, except three system-internal ones marked By Design (SPEC-FLAP §7.13); upgrades only through the Guardian-held beacon |

The vault calls MORE contracts (pool, StabilityPool, Treasury, FlapConfig, RiskConfig). It never
calls the token during `newVault`. Vault mint and redeem transfers are wallet-to-contract transfers,
which the Flap token does not tax; the 0.4% fee is the only charge on that path.

## 6. Tax: low, permanent, not relied on

### 6.1 Launch parameters passed to `launchTaxTokenV2`

| Parameter | Value | Why |
|---|---|---|
| `buyTaxRate`, `sellTaxRate` | 100 bps each by default; equal, in [100, 300] (our own check) | low tax keeps NVDA2X near NAV; never 0 |
| `taxDuration` | `type(uint32).max` (accepted on both chains at the fork blocks) | tax never expires |
| `antiFarmerDuration` | 0 | no extra taxed pools |
| `feeConfigs` | one `VAULT` slot, 10,000 bps, `vaultFactory = MarketVaultFactory` | |
| `distribution` | `{target: VAULT, amount: totalSupply − poolToken}` | inventory to the vault, no dust |
| `commissionReceiver` | MORE's fee recipient (`Treasury.feeRecipient()` at `open()`) | MORE's only share of the tax |
| `creatorBuyQuote`, `antiSniperMode`, `exemptWindow`, `exemptAddrs` | 0, 0, 0, [] | |
| creator extension | the real creator (`LaunchExtensionHelper.encodeCreator`) | |

### 6.2 Split

Flap takes its protocol fee first (10% of tax for taxes up to 3%). Flap's commission is set by the
protocol: 6% of the post-fee remainder when the tax is ≤ 1%, else `6 / taxPercent` % of it. Measured on
forks, **the commission is taken from the slots' remainder, not from Flap's protocol fee**, so it
reduces what the vault receives. MORE's model (A, the deployed default): the commission goes to MORE
and is MORE's whole share of the tax; the vault keeps 0% for MORE and splits what arrives 80% to
stakers, 20% to the cushion.

| Tax (buy = sell) | Flap protocol fee | Flap commission → MORE | Vault receives | Stakers (80%) | Cushion (20%) | MORE total |
|---|---|---|---|---|---|---|
| 1% | 0.100% | 0.054% | 0.846% | 0.6768% | 0.1692% | 0.054% |
| 2% | 0.200% | 0.054% | 1.746% | 1.3968% | 0.3492% | 0.054% |
| 3% | 0.300% | 0.054% | 2.646% | 2.1168% | 0.5292% | 0.054% |

MORE's cut is 0.054% of taxed volume at every tax rate, which is Flap's vault-commission guidance
(about 0.06%). The split is frozen in each vault at open; a later Treasury change can only lower
MORE's share (and MORE's vault share is capped at Flap's formula `6 / taxRate` and at 0 while the
commission is on). Model B, if Flap prefers it: no commission, and the vault pays MORE by Flap's
formula (6% at ≤ 1% tax), again 0.054% of volume.

The stakers' and cushion shares are converted to bStock, minted to sUSD (paying the 0.1% sUSD mint fee,
which stays in the market), and added as StabilityPool
rewards streamed over 3 days (stakers) or staked for the vault (cushion). If the market is in the sell
zone or mints are paused, minting waits; nothing is lost.

### 6.3 Why the design does not depend on tax

Flap tokens' volume usually fades within a week, and vault mints and redeems are untaxed. The durable
income of a market is funding on the sUSD it carries (§7). Tax is a launch-week bonus for stakers
and the cushion.

## 7. Every fee and its recipient, and every MORE-adjustable parameter

| Fee | Rate (default) | Maximum | Paid by | Goes to | Changed by |
|---|---|---|---|---|---|
| Flap salt-lock fee | `SALT_LOCK_FEE()`, 0.005 BNB | Flap | creator | Flap | Flap |
| NVDA2X pool quote | `poolQuote` (§4.2) | creator's budget | creator | locked in the NVDA2X pool (LP burned) | n/a |
| Pool backing | `backingUsed` bStock (§4.2) | creator's budget | creator | market collateral, owned via the vault's xSTOCK | n/a |
| Launch fee | 1% of the matched raise (`L* + Dm`), in bStock | 2% | creator | MORE fee recipient | timelock; snapshotted per launch |
| NVDA2X mint through the vault | 0.4% of bStock in: 0.3% stakers (streamed), 0.1% MORE | 1% + 0.5% | minter | StabilityPool, MORE | timelock |
| NVDA2X redeem through the vault | 0.4% of bStock out: 0.3% stakers, 0.1% MORE | 1% + 0.5% | redeemer | same | timelock |
| Pair exit | 0.4% / target, on the bStock paid (0.2% at 2x) | follows the redeem fee | redeemer | same | timelock |
| sUSD mint | 0.1% of the sUSD value of the bStock in (withheld from the sUSD minted) | 1% | minter (also the vault's cycle when it mints stakers' and cushion sUSD) | pool equity (xSTOCK NAV) | timelock |
| sUSD stake, unstake, claim | 0 | n/a | | | |
| sUSD redeem | 0.1% | 0.5% | redeemer | pool equity (xSTOCK) | timelock |
| sUSD redeem stale spread | 0.5% per hour of price age above 120 s | 2%/h, capped at 10% | redeemer | pool equity | timelock |
| Funding | on `S`: 15%/yr at the buy line, 8% at target, 2% at the sell line, clamped to [0, 15%]; 0 when `V ≤ S` | 30%/yr at the buy line | xSTOCK holders (NAV) | 90% stakers (streamed), 10% MORE | timelock |
| Sell-zone discount | 1% below oracle price | 3% | xSTOCK holders | stakers (bStock bought below price) | timelock |
| Delever discount on redeem | 1% on the sUSD retired for the redeemer | 3% | that redeemer | stakers | timelock |
| NVDA2X tax | 1% buy, 1% sell on pool trades only | 3% each (our bound) | pool traders | §6.2 | fixed at launch |
| Flap commission | protocol-set (§6.2) | Flap | from the tax remainder | MORE fee recipient | Flap |
| Vault tax split | MORE 0 / stakers 80% / cushion 20% | MORE ≤ `6 / taxRate`, 0 with commission | | | frozen per market at open; MORE share can only fall |
| DEX costs | PancakeSwap 0.01%–0.25% per hop | | the market (rebalance) or tax revenue (conversion) | liquidity providers | |

Every other MORE-adjustable parameter, with its bounds (SPEC-CORE §7, §8; SPEC-FLAP §2.3). All
loosening goes through the 24 h timelock, which the Flap Guardian can cancel.

| Parameter | Default | Bounds | Who |
|---|---|---|---|
| `mintMaxAge` / `redeemMaxAge` | 120 s / 24 h | [30, 600] s / [120 s, 72 h] | timelock |
| price guard `maxStepBps`, `stepWindow`, `confirmDelay` | 15%, 1 h, 15 min | [5%, 50%], [10 min, 24 h], [5 min, 2 h] | timelock |
| ceiling | 2.10 | [1.30, 2.10]; cuts ramp 0.05/day | cut: pauser or Guardian; raise: timelock |
| market value cap | $250,000 (NVDAB) | > 0 | cut: pauser or Guardian; raise: timelock |
| SP discount | 1% | [0.5%, 3%] | timelock |
| SP withdrawal delay | 0 | [0, 1 day] | timelock |
| core DEX route | V3 SmartRouter, NVDAB-0.25%-USDT, chunk $5,000, slippage 1%, cooldown 300 s | router on a fixed allowlist; slippage [0.1%, 3%]; cooldown [60 s, 1 day] | timelock; `disableDex` also pauser |
| feeds | Atlas NVDAB/USD | new feed within 2% of the old at execution | timelock |
| conversion routes (FlapConfig) | V3 SmartRouter, chunk $1,000, slippage 0.5%, cooldown 300 s | router on a fixed allowlist; chunk [$10, $50,000]; slippage [0.1%, 3%]; never removable | timelock |
| quote feeds (FlapConfig) | Chainlink BNB/USD; stables at $1 | new feed within 2% of the old | timelock; `disableQuote` (new launches only) also pauser |
| fee recipient | MORE multisig | non-zero | timelock |

"MORE fee recipient" is `Treasury.feeRecipient()`, the MORE multisig. Funding example: a market with
100,000 sUSD at target pays 8,000 sUSD a year: 7,200 to stakers, 800 to MORE.

## 8. Roles and governance

| Role | Can | Cannot |
|---|---|---|
| Flap Guardian | add and remove bStocks on the factory whitelist; upgrade launcher and vault implementations through their beacons; `rescue` excess tokens; cancel a launch; **cancel any queued MORE timelock change** and propose changes; pause new mints and tighten limits at once | be removed by anyone; change a core setting without the 24 h delay |
| 24 h timelock (proposers and cancellers: MORE multisig and Flap Guardian; anyone executes after the delay) | change fees within maxima, change stock settings, conversion routes and quote feeds within the rules of §7, loosen risk limits | exceed maxima; touch funds; upgrade anything; remove a conversion route |
| MORE multisig (pauser) | pause new mints (global, per stock, per market), delist a stock, cut a ceiling (ramped) or a cap, turn off the core DEX route, disable a quote for new launches | pause or block redeems, withdrawals, claims, settlements, refunds or pair exits; move funds |
| Keeper (no role) | call permissionless functions: `rebalance`, `accrue`, `pokePrice`, `cycle`, `cover`, `sync`, `settleMany`, `open`, `abort` | anything else |

Whitelist rules: the factory's whitelist is set in its constructor; afterwards only the Guardian adds
or removes bStocks. Removal stops new launches and the `open()` of launches not yet opened (which can
then be aborted). It never affects opened markets. Core contracts have no upgrade path.

## 9. Risks and how they are bounded

| Risk | Bound |
|---|---|
| **Upgrade risk (stated plainly)** | The MarketVault holds all of its market's xSTOCK and the NVDA2X inventory, and an unsettled MarketLauncher holds escrow and the dollar side's stake. Both are beacon proxies that only the Flap Guardian can upgrade, as Flap requires; an upgrade (or a compromised Guardian) could move those assets. Bounds: the core is immutable; MORE has no upgrade power; settlement is pushed out of the launcher by keepers right after open; an upgrade delay (48 h) is offered to Flap as a factory setting. The UIs show this in one line. |
| Oracle wrong or stale (single Atlas feed) | mints and xSTOCK redeems need a price under 120 s; sUSD redeems under 24 h with a stale spread (0.5%/h above 120 s, up to 5%) and a 0.1% fee; pair exit needs no price. A step of more than 15% within an hour, or a `uiMultiplier` change, pauses guarded operations for 15 minutes; a feed swap must keep the price within 2%. A gap larger than the spread on a stale feed still moves value from NVDA2X holders to sUSD redeemers |
| Price unit of the feed (raw vs `uiMultiplier` units, 0.19% today) | per-stock `uiScaled` setting; multiplier changes trip the guard; to confirm with Atlas before mainnet |
| Thin bStock DEX liquidity | per-market value cap ($250,000 first); the V2 NVDAB pairs are nearly empty, so all routes use PancakeSwap V3 (NVDAB/USDT 0.25% pool about $810,000 on 2026-12-10); sell zone uses the StabilityPool first; DEX chunks capped ($5,000 core, $1,000 conversion) with cooldown and oracle-bounded minimum |
| StabilityPool liquidity is best-effort | stakers can withdraw at any time (unless a withdrawal delay is set), including before a rebalance; then the sell zone sells one DEX chunk per cooldown and delevering NVDA2X redeems revert (pair exit stays open). Just-in-time staking earns nothing: funding accrues before every deposit change, rewards and fees stream over 3 days |
| Leverage drifts past the band in a fast drop | rebalance is permissionless and SP-first; funding falls to 0 past the sell line; xSTOCK redeems delever through the SP at the redeemer's cost; the hard cap bounds the band, not the instantaneous leverage |
| sUSD under-backed (`CR < 1`) | xSTOCK absorbs losses first; funding stops; `cover()` donates cushion bStock and retires cushion sUSD; sUSD redeems take a pro-rata haircut instead of failing |
| Buy zone with no reserve | closed by sUSD mints (highest funding there) and xSTOCK redeems; xSTOCK mints wait |
| NVDA2X pool away from NAV | vault arbitrage at NAV, about ±1.7% at 1% tax while mint and redeem are open (§4.4) |
| Inventory exhausted | supply 4× capacity / NAV0; exhaustion only below NAV $0.125 for a full market; redeems and pool trades continue |
| Launch half-done or trapped | `open()` is one transaction; creation minimums, fee-capped matching, creator-only top-ups, `abort()` for blockers no price can fix, and a 4-day open window (§3.6) |
| Bad oracle print at open | `open()` needs a price within the 15% step of a reference the launch saw at least 15 minutes earlier (§3.6) |
| **Oracle latency (traders ahead of the feed)** | Vault mints and redeems and sUSD mints settle at the current feed price. A trader who sees a move before the feed updates (Nasdaq, or the bStock's DEX price) can mint or redeem at the old price and take the difference from other holders: about 2.1% of a 2x position on a 2% move the feed has not yet shown (review test: 76.08 instead of 74.40 bStock on a 10,000 NVDA2X redeem). Bounds: the 0.4% xSTOCK fee each way, the 0.1% sUSD mint fee and 0.1% sUSD redeem fee (both kept in the pool), the buy and sell lines, StabilityPool delever liquidity. **Decided 2026-12-10 (finding 20):** sUSD mints pay 0.1% (kept in the pool for NVDA2X holders, the side a stale-price mint dilutes; hard maximum 1%, changed only through the 24 h timelock); staking and unstaking stay free. An sUSD mint at a stale price followed by a redeem after the feed steps down now loses unless the step exceeds `1 − 0.999 × 0.999` = 19.99 bps (10 bps before); above that the trader keeps about the step less 0.2%. The Atlas feed's heartbeat and deviation threshold are not published on chain (`roundId` stays 1; it updated 11 s before a 2026-12-10 read) and must be obtained from Atlas; if its deviation threshold is above about 0.2%, the timelock can raise the sUSD mint fee (up to 1%) and the xSTOCK fees (up to 1.5% each way) |
| Salt front-running | any wallet can take a launch's Flap salt for `SALT_LOCK_FEE` (0.005 BNB) by calling `Portal.lockSalt` first; creation then reverts and nothing is lost but the attacker's fee. The Mini App mines a new salt and retries |
| Pauser abuse | pauser only tightens; a ceiling cut ramps at 0.05/day, so a live 2x market is never forced into a large immediate delever |
| Timelock abuse | 24 h delay, fixed maxima, router allowlist, feed continuity, per-market frozen tax split, and the Guardian's veto; the timelock may have no outside admin, and every loosening call reverts while the Guardian lacks its proposer or canceller role |
| Tax dies | design income comes from funding; tax is a bonus |
| Tax conversion sandwiching | quote price under 300 s and 1% slippage on mainnet (raised from 0.5% after the 2026-12-10 review: the Atlas answer sits 20-45 bps under the V3 price, so 0.5% left almost no headroom; at most about $10 is exposed per $1,000 chunk and 300 s cooldown); mainnet default quote USDT needs no BNB price |
| Flap settings change (`taxDuration` bounds, quote configs, `feeRate`) | launch parameters within factory bounds; vault reads actual receipts, never assumes a share |
| bStock issuer risk (tokenized stock) | outside MORE's control; disclosed in the UIs; `withdrawTo` lets a blacklisted wallet receive refunds elsewhere; a Treasury fee recipient the bStock refuses never blocks a mint, redeem or pair exit (the fee is parked in the pool and retried with the next fee) |

## 10. Configuration for Flap's open questions

| Question | What we measured | How the design handles either answer |
|---|---|---|
| Can a launcher factory use a bStock as the quote token? | NVDAB is not an enabled quote on mainnet (`LaunchQuotePairNotEnabled`) | quote token is a launch parameter; `stockQuoteEnabled` in FlapConfig. With a bStock quote, tax arrives in bStock and needs no conversion |
| Can almost all supply go to the vault as inventory? | 99% to a `VAULT` distribution works on forks | about 96% by default; `minPoolShareBps` and `supplyMultiple` are factory settings; a larger pool share raises the creator's cost (§4.3) |
| Is the commission 6% of tax or of Flap's fee? | 6% (or `6 / taxPercent` %) of the post-fee remainder, taken from the slots | model A (commission to MORE, vault keeps none) or model B (no commission, vault pays MORE by Flap's formula) |
| May the vault call MORE contracts? | no protocol restriction found | needed for the pool and StabilityPool; `receive()` stays light |
| `taxDuration` bounds | 0 to `type(uint32).max` accepted | factory setting; default `type(uint32).max` |
| Floor multiplier | agreed in this review | proposal `m = 0.1`; all numbers shown at `m = 1` too |

## 11. What we ask Flap to agree in this review

1. Floor multiplier 0.1 (1,000 bps) for both MORE factories, and enabling **both** factories
   (`setLauncherFactoryMultiplier` and `setVaultFactoryMultiplier`) (§4.3).
2. About 96% of supply to the vault through `Distribution{target: VAULT}`, held in the Token Dock (§4.1).
3. Tax model A: `commissionReceiver` = MORE's fee recipient, vault MORE share 0 (§6.2); or model B.
4. Permanent tax (`taxDuration = type(uint32).max`), each side in [1%, 3%].
5. The Flap Guardian as proposer and canceller of MORE's timelock, instead of direct setter power over
   MORE's core settings (§8).
6. Whether Flap wants a 48 h delay on its own beacon upgrades of MORE launchers and vaults (§9).
7. Whether `graduationFloorV2` without a launcher returns the vault factory's multiplier (used for the
   creation minimums).
8. A full-screen layout for MORE's Vault UI; whether a Mini App may navigate to a Launcher page or a
   token's tax-info page without the third-party warning; whether a `msg.value` field is accepted in a
   launcher data schema.

## 12. Parameters (the same values as SPEC-FLAP §2.2 and SPEC-CORE; a CI test greps them)

| Name | Value |
|---|---|
| `MIN_WINDOW` / `MAX_WINDOW` | 4 h / 14 days |
| `withdrawLock` | `min(1 day, max(1 h, window / 4))` |
| `OPEN_WINDOW` | 4 days |
| `supplyMultiple` | 4 (bounds 2–10) |
| `OPEN_FLOOR_HEADROOM_BPS` / `CREATE_HEADROOM_BPS` | 200 / 1,000 |
| `MIN_TAX_BPS` / `maxTaxBps` | 100 / 300 |
| `NO_ROUTE_FALLBACK` | 7 days |
| `REWARD_PERIOD` | 3 days |
| `CEILING_RAMP_PER_DAY` | 0.05 |
| `maxStepBps` / `stepWindow` / `confirmDelay` | 1,500 / 1 h / 15 min |
| `dollarMintFeeBps` (max `MAX_DOLLAR_MINT_FEE_BPS`) | 10 (100) |
| `dollarRedeemFeeBps` | 10 |
| tax split (MORE / stakers / cushion) | 0 / 8,000 / 2,000 |

## Appendix A. Worked launch (fixture `F2X`; the fork tests use these numbers)

Testnet, native BNB quote. bStock price $130, BNB $450 (market, pinned), Flap static BNB $600
(`r = 0.75`), `m = 1`, capacity $100,000, NAV0 $1, `totalSupply` 400,000, 2x, tax 1%.

| Step | Value |
|---|---|
| Creator deposits | backing 154 bStock, quote budget 45 BNB, fee budget 7.7 bStock (sized at `r = 1` + 15%) |
| Creation minimums at $130 | backing ≥ 126.923, quote ≥ 36.667 BNB, fee ≥ 7.6923, slice × 2 = $30,000 ≤ half the capacity: pass |
| Escrows | leverage: Alice 120, Bob 80 (`Ltot` = 200); dollar: Carol 240, Dave 160 (`Dtot` = 400) |
| Pool slice | `poolToken` = 15,000 × 1.02 = 15,300 NVDA2X (3.825%); `backingUsed` = 117.692308 bStock; `poolQuote` = 34 BNB |
| Floor check | Flap value 34 × $600 = $20,400 ≥ $750 × 400,000 / 15,300 = $19,607.84 |
| Matching | `Ldem` = 282.307692, `Lcap` = 266.923077, `Lfee` = 326.153846; `L*` = 200; `Dm` = 317.692308; dollar excess 82.307692 (Carol 49.384615, Dave 32.923077) |
| Seed | `C` = 635.384615, `V` = $82,600, `S` = 41,300 sUSD, `X` = 41,300, `E` = $41,300, NAV $1, `L` = 2.000, `CR` = 2.00 |
| NVDA2X | pool 15,300; Alice 15,600; Bob 10,400; vault inventory 358,700 |
| sUSD staked (after settlement) | Carol 24,780; Dave 16,520 |
| Launch fee | 1% × (200 + 317.692308) = 5.176923 bStock to MORE |
| Creator refunds | 11 BNB; 36.307692 bStock backing; 2.523077 bStock fee budget |
| Creator cost | 0.005 BNB + 34 BNB ($15,300) + 117.692308 bStock ($15,300) + 5.176923 bStock ($673) ≈ $31,276 |
| Headroom after open | NVDA2X mint to the buy line: 41,300 / 0.85 − 41,300 = $7,288.24 of equity |

At 1.5x (`F15X`, dollar side Carol 120, Dave 80): `Dm` = 158.846154, dollar excess 41.153846;
`C` = 476.538462, `S` = 20,650, `E` = $41,300, `L` = 1.500, `CR` = 3.00; launch fee 3.588462 bStock.

With USDT on mainnet (`F2X-USD`): `poolToken` 17,666.918, `backingUsed` 135.899371, `poolQuote`
17,666.92 USDT. With `m = 0.1` (`FM01`): `poolToken` 4,838.28 (1.21%), `backingUsed` 37.217576,
`poolQuote` 10.751744 BNB.
