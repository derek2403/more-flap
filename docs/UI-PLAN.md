# MORE UI plan (Flap)

Status: revision 2, 2026-12-10. Plan for the three UIs MORE ships on Flap, built from Flap's official
templates (`research/flap-ui.md`): the **Mini App** (launchpad home), the **Launcher UI** (each launch
page) and the **Vault UI** (each market's full-screen trading screen). Every contract function, error
and status code here is the one in `SPEC-FLAP.md` (Flap side) and `SPEC-CORE.md` (core).

Note (2026-12-22): this plan describes version 1. The V2 Mini App in `flap-ui/miniapp/more/` differs, and
`flap-ui/README.md` describes it:
- **Routes.** `/`, `/create`, `/market/<pool>`, `/market/<pool>/branding`, `/me`, `/coin`, `/creator/<address>`,
  `/creators`, `/profile` and `/guide`. There are no launch pages.
- **Roots.** `walletChains` is `[97]`, with ten `walletContracts` roots on chain 97: gateway, registry, lens, the
  two coin factories, market factory, settlement vault, revenue distributor, `MarketBranding` and `CreatorDirectory`.
- **Endpoint.** One `endpoints` entry: the Binance K-line URL used by the backtest (`docs/BACKTEST.md`).
- **Links.** The app does link outside: creator links from `MarketBranding` open through `ExternalLink`, with
  their full host shown. The rule in section 0 no longer holds for V2.

---

## 0. Rules for all three UIs

- Chinese first (`zh` is the default locale), English second (`en`). The Launcher UI also needs `ko`
  (the template requires `en`, `zh` and `ko`).
- Mechanism copy is very short: one line per idea, numbers instead of prose.
- **No links to any outside website.** No `ExternalLink`, no explorer links. Addresses and
  transaction hashes are shown with `CopyButton`. Navigation stays inside flap.sh (§1).
- Every write: simulate, then write, then `waitForTx` and check `status === "success"`, then refetch.
  The button is disabled while pending. Before confirming, show token, amount, spender, minimum
  output and current allowance.
- Approvals are for the exact amount of the action, never unlimited. The declared caps (§2.8) are
  upper bounds the host enforces.
- States every screen handles: guest (no wallet), wrong network, loading, RPC error with retry,
  pending, rejected by the wallet, reverted (with the mapped reason, §6), success.
- Admin functions (pause, fees, whitelist, upgrades) never appear in any UI. Keeper functions appear
  only as an optional "推进 / Advance" button under "更多 / More".
- Gates are read before the user clicks: `MarketLens` returns `allowed` for each action, the vault's
  `marketInfo()` returns `mintOpen` and `redeemOpen`, and a launcher's `openBlocker()` gives the reason
  `open()` would fail. A blocked action shows its reason instead of a failing transaction.
- One line of risk disclosure on every launch and market screen (§5 `risk.upgrade`): launchers and
  vaults can be upgraded by the Flap Guardian, who can therefore move the assets they hold.

## 1. Surfaces and navigation

| Surface | Where | Role |
|---|---|---|
| Mini App | `/apps/more/…` | home: market list, open-a-market form, escrow, trading, my positions, guide |
| Launcher UI | `/create/launcher?factory=<MarketLauncherFactory>` and `/launcher/<launcher>` | the launch page: both sides, deadline, open, abort, withdraw; escrow hands off to the Mini App |
| Vault UI | `/{bnb or bnb-testnet}/<NVDA2X>/taxinfo` | the market's full-screen trading screen |

Navigation, all inside flap.sh:

```
Launcher config ──host.redirect("/apps/more/create")──▶ Mini App /create
Launcher page  ──host.redirect("/apps/more/launch/<launcher>?side=lev|usd")──▶ Mini App /launch/<launcher>
Launcher page (opened) ──host.redirect("/apps/more/market/<token>")──▶ Mini App /market/<token>
Mini App ──useMiniAppRouter().push(...)──▶ any Mini App route
```

- The Mini App has no host API to open a Launcher page or a token's tax-info page; `ExternalLink`
  would show the "leaving FLAP" warning, so the Mini App does not link there. It repeats the launch and
  trading flows itself and shows the token address with `CopyButton` (asked of Flap, §8).
- The Vault UI has no host API to open the Mini App. It is self-sufficient for trading.
- The Launcher page redirects only on a button press (`host.redirect` works at most once per visit).

## 2. Mini App (Flap App v2)

### 2.1 Manifest

```json
{
  "schemaVersion": 2,
  "mode": "mini-app",
  "appModel": "standalone",
  "slug": "more",
  "artifactId": "vaultui_more_<ULID>",
  "name": "MORE",
  "displayTitle": { "zh": "MORE 杠杆股票", "en": "MORE Leveraged Stocks" },
  "match": { "bindings": [] },
  "i18n": ["zh", "en"],
  "walletChains": [97],
  "walletContracts": [ "see §2.8" ]
}
```

`walletChains` becomes `[97, 56]` for mainnet. The slug and `artifactId` never change after the first
publication; whether `more` is free is not yet known.

### 2.2 Routes

| Route | Screen |
|---|---|
| `/` | 市场 Markets (home) |
| `/create` | 开市场 Open a market |
| `/launch/<launcher>` | 发射 Launch page (`?side=lev` or `?side=usd` preselects a side) |
| `/market/<token>` | 交易 Trade |
| `/me` | 我的 My positions |
| `/guide` | 说明 Guide |
| anything else | 页面不存在 Not found, with "返回市场 / Back to markets" |

### 2.3 `/` Markets

| Part | Content | Contract calls |
|---|---|---|
| Tabs | 募集中 Raising (status 0 Escrow, 1 Locked) · 待开盘 Ready (2) · 已开盘 Live (3) · 已结束 Ended (4 Failed) | `MarketLauncherFactory.launcherCount()`, `launcherAt(i)` → launcher `status()` |
| Launch card | stock, tier, leverage total vs dollar total (bar to the matched point), deadline, status chip; on Ready, the `openBlocker()` reason if non-zero | launcher reads (§3.3 list) |
| Market card | stock, tier, NAV, leverage vs band, backing CR, funding APR, price age, zone chip, "mint closed" chip when `mintOpen` is false | `tokenAt(i)`, `vaultAt(i)` → vault `marketInfo()`; `MarketLens` |
| Search | by stock or symbol | local filter |
| Button | 开市场 Open a market → `/create` | |

States: loading skeleton; empty ("还没有市场 / No markets yet"); price stale chip when
`mintPriceFresh` is false; "价格确认中 / Price being confirmed" when `priceJumpPending`.

### 2.4 `/create` Open a market

Steps on one page:

1. **Stock and tier.** Whitelisted bStocks (`stockCount()`, `stockAt(i)`). Tier 1.5x or 2x, shown as
   the band ("1.85 · 2.00 · 2.10").
2. **Token.** Name (≤ 32 bytes), symbol (prefilled, e.g. `NVDA2X`), image (`sdk.uploadImage` → `meta`),
   tax 1% (1–3%).
3. **Market.** Capacity in USD (≤ the stock's cap; $100,000 suggested), initial NAV ($1 suggested),
   escrow window (4 h – 14 days; 3 days suggested). Shown: supply = 4 × capacity / NAV, and the escrow
   lock rule ("截止前 {lock} 起不能取回 / No withdrawals in the last {lock}").
4. **Pool quote.** Mainnet default USDT; testnet default BNB; the testnet "USD" is offered too. Only
   quotes with a conversion route are listed (`FlapConfig.isQuoteSupported`, `hasRoute`).
5. **Deposits.** `factory.minimums(stock, tier, capacityUsd, initialNav, quote)` gives the creation
   minimums. The form suggests the larger of those and a `r = 1` sizing plus 15%:
   `suggested = sqrt(750 × m × supply × NAV0) × 1.15` USD as bStock backing and as quote, and
   `capacity / P × 1%` as the fee budget. For the `F2X` example: backing 154 bStock, quote 45 BNB,
   fee 7.7 bStock. The creator may enter more, never less than the minimums.
6. **Cost review.** Flap lock fee (`SALT_LOCK_FEE()`), quote budget, backing budget, fee budget, total;
   the expected cost at today's prices (slice at the floor + 2%) and the expected refund;
   "未用部分开盘后退回 / Unused amounts are returned after opening".
7. **Create.** Mine a salt locally so the token address ends in `7777` (CREATE2 prediction with viem,
   about 65,536 tries on average). Approve bStock (`backingStock + feeStock`, exact) and, for an ERC-20
   quote, the quote budget to MarketLauncherFactory. Then
   `Portal.newLauncher(MarketLauncherFactory, abi.encode(LaunchConfig))` with
   `value = SALT_LOCK_FEE() + quoteBudget` (native quote) or `value = SALT_LOCK_FEE()` (ERC-20 quote).
   Submit through a private RPC when the wallet offers one. On success,
   `push("/launch/<launcher>")` (`launcher = predictLauncher(creator, salt)`).

States: stock not whitelisted, no route for the quote, not enough BNB or tokens, deposits below the
minimums (button disabled, the failing item named), symbol invalid, approving, creating, failed.

### 2.5 `/launch/<launcher>` Launch page

| Part | Content | Contract calls |
|---|---|---|
| Header | stock, tier, status, deadline, and `deadline + 4 days` when Ready | `status()`, `deadline()` |
| Two columns | 杠杆方 Leverage side (gets NVDA2X) · 稳定方 Dollar side (gets staked sUSD): total, my escrow, my share | `leverageTotal()`, `dollarTotal()`, `leverageOf(me)`, `dollarOf(me)` |
| Rule line | "稳定方 = 杠杆方 × (L − 1)"; matched amounts and expected refunds at the current price | `preview()` (`matchedLeverage`, `matchedDollar`, `backingUsed`, `poolToken`, `poolQuote`, `launchFee`, `blocker`) |
| Escrow box | side picker, amount, balance, the lock rule; approve bStock to the factory, then `factory.escrow(launcher, side, amount)`; `withdrawEscrow(side, amount)` while status is Escrow | |
| Creator box (creator only, before the deadline) | top up backing, fee or quote: approve to the factory, then `factory.topUp(launcher, kind, amount)` (payable for a native quote) | `creatorBudgets()` |
| Open | 开盘 Open, enabled when `canOpen()`; otherwise the `openBlocker()` reason (§5) | launcher `open()` |
| Abort | 终止并退款 Abort and refund, shown when status is Ready and `openBlocker() >= 10` | launcher `abort()` |
| Withdraw | 取回 Withdraw, shown when `withdrawableOf(me)` or `tokenClaimableOf(me)` is non-zero; "取回到其他地址 / Withdraw to another address" uses `withdrawTo(to)` | launcher `withdraw()`, `withdrawTo(address)` |
| After open | my NVDA2X and my staked sUSD (`stakeClaimableOf(me)`); "领取 / Claim" calls `settle(me)` if not yet settled; "去交易 / Trade" → `/market/<token>` | `token()`, `settle(address)` |

States: Raising (escrow allowed; in Locked, withdrawals closed), Ready (waiting for `open()`; with a
temporary blocker such as "价格未更新，稍后再开盘 / Price not updated, open later"; with a permanent
blocker, the abort button), Opened, Ended (withdraw in kind).

### 2.6 `/market/<token>` Trade

Status strip: price and its age, NAV, leverage on a band bar (buy · target · sell), backing CR,
funding APR, zone chip, "铸造关闭 / Mint closed" or "赎回等待价格 / Redeem waiting for a price" when
`mintOpen` or `redeemOpen` is false ("池价可能偏离净值 / Pool price may differ from NAV"), circulating
NVDA2X and reserved inventory, my NVDA2X (value at NAV), my staked sUSD, my claimable yield.

| Tab | Action | Calls |
|---|---|---|
| 杠杆 Leverage | 加仓 Add: bStock → NVDA2X | approve bStock to MarketRouter; `MarketRouter.depositLeverage(vault, stockIn, minOut)`; quote `MarketLens.quoteMintLeverage` |
| | 减仓 Reduce / 平仓 Close: NVDA2X → bStock | approve NVDA2X to MarketRouter; `MarketRouter.redeemLeverage(vault, tokenIn, minStockOut)`; quote `quoteRedeemLeverage` |
| 稳定 Dollar | 存入 Deposit: bStock → staked sUSD | approve bStock to MarketRouter; `MarketRouter.depositDollar(vault, stockIn, minSOut)`; quote `quoteMintDollar` (net sUSD and the sUSD mint fee, default 0.1%, kept in the market; the rate shown is the quote's `fee / (sOut + fee)`) |
| | 解押 Unstake | vault `unstake(amount)` |
| | 赎回 Redeem: staked or wallet sUSD → bStock | vault `unstakeAndRedeem(amount, minStockOut, minReserveOut)` (staked) or `redeemDollar(sIn, minStockOut, minReserveOut)` (wallet); quote `quoteRedeemDollar` (shows the 0.1% fee and any stale spread) |
| 收益 Yield | 领取 Claim bStock, sUSD and quote rewards | vault `claimYield()`; `StabilityPool.pendingOf(me)` |
| 配对退出 Pair exit | NVDA2X + sUSD → bStock, no price needed | approve NVDA2X to MarketRouter; `MarketRouter.pairExit(vault, tokenIn, minStockOut, minReserveOut)`; quote `quoteRedeemPair` |
| 更多 More | 推进 Advance (optional) | pool `rebalance()`, `accrue()`, `pokePrice()`; vault `cycle()`, `cover()`, `sync()` |

`vault` is `MarketLauncherFactory.vaultAt(i)` for the market's index. Re-staking wallet sUSD needs an
sUSD approval to the StabilityPool, which the wallet policy does not allow; it is not offered on Flap.

Each action shows the fee, the minimum output (default slippage 0.5%) and the gate result. The first
leveraged deposit on each visit opens a risk dialog: "杠杆会放大涨跌，可能亏损大部分本金 / Leverage magnifies
moves; you can lose most of your deposit", with a checkbox "我已了解 / I understand". When a reduce
would revert `DeleverLiquidityShort`, the UI suggests a smaller amount or pair exit.

### 2.7 `/me` and `/guide`

`/me`: launches I joined (escrow per side, withdrawable, status), markets I hold (NVDA2X value, staked
sUSD, claimable yield), launches I created (budgets, refunds). Reads loop over `launcherCount()`
(newest 50) with account getters; there is no indexer.

`/guide`, six expandable steps, two lines each:

1. 什么是市场 · What a market is
2. 两边 · The two sides
3. 开盘与终止 · Opening and abort
4. 杠杆区间 · The leverage band
5. 费用 · Fees
6. 赎回与价格时效 · Redeems and price age

### 2.8 `walletContracts` allowlist (per chain)

Six fixed roots per chain (12 of the 16 allowed for testnet + mainnet). Per-market contracts are
reached only through resolvers on these roots.

| Root id | Contract | `allow` (writes) | `read` (examples) | Approvals and value caps | `resolvedContracts` |
|---|---|---|---|---|---|
| `flap-portal` | Portal `0x000042108465206185A077Edc3F3fd2b49060000` | `newLauncher(address launcherFactory, bytes data) payable returns (address)` | `SALT_LOCK_FEE()`, `launchQuoteConfig(uint8,address)`, `graduationFloorV2(...)`, `getLaunchVault(address)` | `maxValueWei`: 100 BNB on both chains (lock fee + a BNB quote budget for a $250,000 market at `m = 1`) | none |
| `more-launch-factory` | MarketLauncherFactory | `escrow(address launcher, uint8 side, uint256 amount)`, `topUp(address launcher, uint8 kind, uint256 amount) payable` | `stockCount()`, `stockAt(uint256)`, `isWhitelisted(address)`, `launcherCount()`, `minimums(...)`, `predictLauncher(address,bytes32)` | `erc20Approval`: allowlist = whitelisted bStocks and the ERC-20 quotes (USDT / testnet "USD"); spender = this factory; `maxValueWei` 100 BNB for `topUp` | `launcher` via `launcherAt(uint256)`: allow `open()`, `abort()`, `withdraw()`, `withdrawTo(address)`, `withdrawEscrow(uint8,uint256)`, `settle(address)`; read the §3.3 getters, `preview()`, `creatorBudgets()`, `stakeClaimableOf(address)`. `market-token` via `tokenAt(uint256)`: allow `approve(address,uint256)` with `approvalSpenders: [MarketRouter]`. `vault` via `vaultAt(uint256)`: allow `unstake(uint256)`, `redeemDollar(uint256,uint256,uint256)`, `unstakeAndRedeem(uint256,uint256,uint256)`, `claimYield()`, `cycle()`, `cover()`, `sync()`; read `marketInfo()`, `accountInfo(address)` |
| `more-router` | MarketRouter | `depositLeverage(address,uint256,uint256)`, `depositDollar(address,uint256,uint256)`, `redeemLeverage(address,uint256,uint256)`, `pairExit(address,uint256,uint256,uint256)` | none | `erc20Approval`: allowlist = whitelisted bStocks; spender = this router | none |
| `more-vault-factory` | MarketVaultFactory | none | `vaultOf(address)`, `vaultCount()` | none | none |
| `more-registry` | MarketRegistry | none | `marketCount()`, `marketAt(uint256)`, `poolOf(address)` | none | `pool` via `poolAt(uint256)`: allow `rebalance()`, `accrue()`, `pokePrice()`; read `state()`. `stability-pool` via `stabilityPoolAt(uint256)`: read `depositOf(address)`, `pendingOf(address)` |
| `more-lens` | MarketLens | none | every `quote*` and `max*` function | none | none |

Approval caps (`maxApprovalWei`); the UI always approves the exact amount:

| Token | Spender | Testnet cap | Mainnet cap | Why |
|---|---|---|---|---|
| bStock (mNVDAB / NVDAB) | MarketLauncherFactory, MarketRouter | 100,000e18 | 5,000e18 (≈ $665,000 at $133) | above any single action under the $250,000 market cap, including creator budgets |
| USDT / testnet "USD" | MarketLauncherFactory | 100,000e18 | 100,000e18 | the quote budget of a $250,000 market with headroom |
| NVDA2X (any market) | MarketRouter | 100,000,000e18 | 100,000,000e18 | the largest supply (4 × $250,000 / $0.01) |

No function in `allow` uses a forbidden name (`execute*`, `multicall`, `setConfig`, `setSplit`,
`upgradeTo*`, …); resolved writes take no `bytes`. Every root's upgrade authority is stated in the
handoff: core contracts and MarketRouter have none; launchers and vaults are upgradeable only by the
Flap Guardian.

If Flap allows a resolved vault as approval spender, MarketRouter can be dropped and the Mini App can
call the vault directly like the Vault UI does (§8).

## 3. Launcher UI

### 3.1 Manifest

```json
{
  "schemaVersion": 2,
  "kind": "launcher-ui",
  "artifactId": "more-launcher",
  "name": "MORE Launch",
  "chainId": 97,
  "factoryAddress": "<MarketLauncherFactory>",
  "configContract": "launcher-config-preview/v1",
  "surfaces": ["launcher-config", "launcher-ui"],
  "entry": "Component.tsx",
  "reads": { "see §3.3": {} },
  "transactions": { "actions": { "open": "nonpayable", "abort": "nonpayable", "withdraw": "nonpayable" } }
}
```

If `launcher-config-preview/v1` is not offered on mainnet, use `launcher-detail/v1` with
`surfaces: ["launcher-ui"]` and keep creation in the Mini App only.

### 3.2 `LauncherConfig` (`/create/launcher`)

One panel: title "在 MORE 开市场 / Open a market on MORE", one line "需要存入 bStock，请在 MORE 小程序中创建 /
Creating needs a bStock deposit; continue in the MORE app", button that calls
`host.redirect("/apps/more/create")`. If `redirect` is missing or returns `false`, show the text
"请打开 MORE 小程序 / Open the MORE app" instead. No `transactions.create`. The factory's
`launcherDataSchema()` (SPEC-FLAP §3.7) says the same in its description.

### 3.3 `Launcher` (`/launcher/<launcher>`)

Reads (SPEC-FLAP §4.9: zero-argument getters, or one `address` for account reads, each returning one
`address`, `bool` or `uint256`; 16 maximum with transactions, all 16 used):

| Key | Getter | Type |
|---|---|---|
| `stock` | `stock()` | address |
| `tier` | `tierBps()` | uint256 (15000 or 20000) |
| `deadline` | `deadline()` | uint256 |
| `status` | `status()` (0 Escrow, 1 Locked, 2 Ready, 3 Opened, 4 Failed) | uint256 |
| `levTotal` | `leverageTotal()` | uint256 |
| `usdTotal` | `dollarTotal()` | uint256 |
| `levMatched` | `matchedLeverage()` | uint256 |
| `priceFresh` | `priceFresh()` | bool |
| `canOpen` | `canOpen()` | bool |
| `blocker` | `openBlocker()` | uint256 (§5 `blocker.*`) |
| `token` | `token()` (zero before open) | address |
| `myLev` | `leverageOf(address)`, `account: true` | uint256 |
| `myUsd` | `dollarOf(address)`, `account: true` | uint256 |
| `myWithdrawable` | `withdrawableOf(address)`, `account: true` | uint256 |
| `myTokens` | `tokenClaimableOf(address)`, `account: true` | uint256 |
| `myStake` | `stakeClaimableOf(address)`, `account: true` (0 once settled) | uint256 |

`expectedToken()` was dropped for `myStake` (16-read limit): the predicted address only filled the contracts list before open.

Layout: header (stock, tier, status chip); two side boxes with totals and a bar to the matched point;
deadline shown as a date (`Intl.DateTimeFormat`; timers are not allowed) with a 刷新 Refresh button
(`host.refresh()`); my escrow, withdrawable bStock and claimable NVDA2X; the blocker reason; the
upgrade-risk line; buttons:

| Button | Shown when | Does |
|---|---|---|
| 去杠杆方托管 Escrow on leverage side | status 0 or 1 | `host.redirect("/apps/more/launch/<launcher>?side=lev")` |
| 去稳定方托管 Escrow on dollar side | status 0 or 1 | `host.redirect("/apps/more/launch/<launcher>?side=usd")` |
| 开盘 Open | `canOpen` | `host.submit({ kind: "action", action: "open" })` |
| 终止并退款 Abort and refund | status 2 and `blocker >= 10` | `host.submit({ kind: "action", action: "abort" })` |
| 取回 Withdraw | `myWithdrawable > 0` or `myTokens > 0`, or status 0 with escrow | `host.submit({ kind: "action", action: "withdraw" })` |
| 去交易 Trade | status 3 | `host.redirect("/apps/more/market/<token>")` |
| 领取质押 sUSD Claim staked sUSD | status 3 and `myStake > 0` (hidden once claimed) | `host.redirect("/apps/more/launch/<launcher>")` |

After a submit: show pending, then `host.checkReceipt(hash)`; on success call `host.refresh()`.

Source rules: inline styles, inline SVG icons, no `<a>`, `<img>`, timers, `fetch` or `window`. Each
of the three files ≤ 256,000 bytes, ≤ 512,000 in total; `i18n.json` with the same keys in `en`, `zh`
and `ko` (≤ 256 keys).

The design said the Launcher UI would also take escrow. It cannot: Launcher actions take no
arguments and cannot approve ERC-20 tokens, so escrow is one tap away in the Mini App.

## 4. Vault UI (full screen)

### 4.1 Manifest

```json
{
  "artifactId": "vaultui_more-market_<ULID>",
  "name": "MORE Market",
  "layout": "fullscreen",
  "match": { "bindings": [ {
    "chainId": 97,
    "factoryAddress": "<MarketVaultFactory>",
    "tokenAddresses": ["<a deployed NVDA2X ending in 7777, test proof only>"],
    "externalContracts": [ { "address": "<mNVDAB>", "label": "bStock mNVDAB" } ]
  } ] },
  "i18n": ["zh", "en"]
}
```

`layout: "fullscreen"` is requested in the mechanism review; without approval the same component
works in the 768 px body. Each whitelisted bStock on the chain is one `externalContracts` entry, so
adding a bStock needs a new Vault UI release. No `resolvedContracts`: every write goes to
`context.vaultAddress`. The Vault UI binds to the MarketVaultFactory, which Flap must enable
(SPEC-FLAP §15.3).

### 4.2 Rows

1. **Risk status** from `readTaxVaultHostContext(context.host).riskLevel` ("低风险 / Low risk" only when
   the host says so; a warning when missing), and the upgrade-risk line.
2. **Market status**: price and age, NAV, leverage on the band bar, CR, funding APR, zone, stale or
   jump warning, mint/redeem open, circulating vs reserved inventory, NAV at exhaustion, cushion
   (`vault.marketInfo()`).
3. **My position**: NVDA2X balance and value, staked sUSD, wallet sUSD, claimable bStock, sUSD and quote
   (`vault.accountInfo(user)`).
4. **Actions** (tabs as the Mini App, §2.6), all on the vault (SPEC-FLAP §7.5, §7.10):

| Action | Vault method | Approval |
|---|---|---|
| 加仓 Add | `depositLeverage(uint256 stockIn, uint256 minOut)` | bStock → vault, exact |
| 减仓 / 平仓 Reduce / Close | `redeemLeverage(uint256 tokenIn, uint256 minStockOut)` | NVDA2X (`taxToken`) → vault, exact |
| 存入 Deposit | `depositDollar(uint256 stockIn, uint256 minSOut)`; the review shows the sUSD mint fee at `marketInfo().fees.dollarMintFeeBps` | bStock → vault |
| 解押 Unstake | `unstake(uint256 amount)` | none |
| 赎回 Redeem | `unstakeAndRedeem(uint256 amount, uint256 minStockOut, uint256 minReserveOut)` (staked) or `redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut)` (wallet) | none (the pool burns sUSD) |
| 领取 Claim | `claimYield()` | none |
| 配对退出 Pair exit | `pairExit(uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)` | NVDA2X → vault |
| 推进 Advance (under More) | `cycle()`, `cover()`, `sync()` | none |

5. **Fees**: "申购/赎回 0.4%（0.3% 质押者 · 0.1% MORE）· sUSD 铸造 0.1%（留在市场）· sUSD 赎回 0.1% · 质押/解押免费 · 资金费 8%/年 @目标 · 税 1%（Flap 佣金归 MORE，
   其余 80% 质押者 · 20% 缓冲垫）" (live values from `vault.marketInfo()` and `taxSplit()`).
6. **Activity**: vault events from `getContractEvents` (last 20,000 blocks).
7. **Addresses**: vault, NVDA2X, bStock, pool, StabilityPool, sUSD with `CopyButton`.

Every write path checks `isActionAvailableForPhase(context.host.marketPhase, …)`; NVDA2X trades from
launch, so actions are enabled in the DEX-listed phase. Every `readContract` and `writeContract`
carries `contract: "vault"` or `contract: "token"`. Refetch interval 10 s.

## 5. Copy (key strings)

Mini App and Vault UI (`zh`, `en`):

| Key | zh | en |
|---|---|---|
| `nav.markets` | 市场 | Markets |
| `nav.create` | 开市场 | Open a market |
| `nav.me` | 我的 | My positions |
| `nav.guide` | 说明 | Guide |
| `status.raising` | 募集中 | Raising |
| `status.ready` | 待开盘 | Ready |
| `status.live` | 已开盘 | Live |
| `status.ended` | 已结束 | Ended |
| `side.lev` | 杠杆方 | Leverage side |
| `side.lev.gets` | 得到 NVDA2X | Gets NVDA2X |
| `side.usd` | 稳定方 | Dollar side |
| `side.usd.gets` | 得到 sUSD（已质押） | Gets sUSD (staked) |
| `rule.open` | 稳定方 = 杠杆方 × (L − 1) | Dollar side = leverage side × (L − 1) |
| `rule.refund` | 多出部分按比例退回 | The excess is refunded pro rata |
| `rule.fail` | 未配平或终止：全部原样退回 | Not matched or aborted: everything returned in kind |
| `rule.lock` | 截止前 {lock} 起不能取回，最长锁定 {days} 天 | No withdrawals in the last {lock}; locked at most {days} days |
| `action.escrow` | 托管 | Escrow |
| `action.open` | 开盘 | Open |
| `action.abort` | 终止并退款 | Abort and refund |
| `action.withdraw` | 取回 | Withdraw |
| `action.withdrawTo` | 取回到其他地址 | Withdraw to another address |
| `action.approve` | 授权 {amount} {symbol} | Approve {amount} {symbol} |
| `action.add` | 加仓 | Add |
| `action.reduce` | 减仓 | Reduce |
| `action.close` | 平仓 | Close |
| `action.deposit` | 存入 | Deposit |
| `action.unstake` | 解押 | Unstake |
| `action.redeem` | 赎回 | Redeem |
| `action.claim` | 领取收益 | Claim yield |
| `action.pairExit` | 配对退出 | Pair exit |
| `stat.nav` | 净值 | NAV |
| `stat.leverage` | 杠杆 | Leverage |
| `stat.backing` | 抵押率 | Backing |
| `stat.funding` | 资金费率 | Funding rate |
| `stat.priceAge` | 价格 {s} 秒前 | Price {s}s ago |
| `stat.circulating` | 流通 {n}，库存 {m}（仅供 1:1 申购） | Circulating {n}; inventory {m} (for 1:1 mints only) |
| `stat.mintClosed` | 铸造关闭，池价可能偏离净值 | Mint closed; pool price may differ from NAV |
| `stat.redeemWaiting` | 赎回等待价格，可配对退出 | Redeem waiting for a price; pair exit works |
| `stat.priceJump` | 价格确认中（约 15 分钟） | Price being confirmed (about 15 min) |
| `zone.sell` | 卖出区 | Sell zone |
| `zone.buy` | 买入区 | Buy zone |
| `zone.in` | 区间内 | In band |
| `fee.mint` | 费用 0.4%（0.3% 质押者 · 0.1% MORE） | Fee 0.4% (0.3% stakers · 0.1% MORE) |
| `fee.redeemDollar` | 赎回费 0.1%，价格过旧时另加价差 | Redeem fee 0.1%, plus a spread when the price is old |
| `fee.dollarMint` | sUSD 铸造费 {rate}，留在市场（归 {symbol} 持有者）；质押免费 | sUSD mint fee {rate}, kept in the market (to {symbol} holders); staking is free |
| `fee.none` | 无费用 | No fee |
| `cost.lockFee` | Flap 锁定费 | Flap lock fee |
| `cost.poolQuote` | 池子报价 | Pool quote |
| `cost.backing` | 池子支持 | Pool backing |
| `cost.launchFee` | 发射费 1% | Launch fee 1% |
| `cost.returned` | 未用部分开盘后退回 | Unused amounts are returned after opening |
| `floor.ok` | 满足 Flap 流动性下限 | Meets Flap's liquidity floor |
| `floor.low` | 低于 Flap 流动性下限 | Below Flap's liquidity floor |
| `risk.title` | 杠杆风险 | Leverage risk |
| `risk.body` | 杠杆会放大涨跌，可能亏损大部分本金 | Leverage magnifies moves; you can lose most of your deposit |
| `risk.ack` | 我已了解 | I understand |
| `risk.upgrade` | 发射器与金库可由 Flap Guardian 升级，其持有的资产受其控制 | Launchers and vaults can be upgraded by the Flap Guardian, which controls the assets they hold |
| `pair.hint` | 配对退出无需价格 | Pair exit needs no price |
| `guide.market` | 每个市场独立：bStock 抵押，sUSD 拿固定美元，NVDA2X 拿剩余 | Each market stands alone: bStock backs it, sUSD holds fixed dollars, NVDA2X holds the rest |
| `guide.open` | 截止后开盘；无法开盘时任何人可终止退款 | Opens after the deadline; if it cannot open, anyone can abort and refund |
| `guide.band` | 2x：1.85–2.10；1.5x：1.35–1.60，自动再平衡 | 2x: 1.85–2.10; 1.5x: 1.35–1.60, rebalanced automatically |
| `guide.funding` | 杠杆方付资金费给质押者（2%–15%/年） | The leverage side pays funding to stakers (2%–15% a year) |
| `guide.age` | 铸造需 120 秒内价格；sUSD 赎回 24 小时内 | Mints need a price under 120 s; sUSD redeems under 24 h |
| `wallet.connect` | 连接钱包 | Connect wallet |
| `wallet.wrongNetwork` | 请切换到 BNB Chain | Switch to BNB Chain |
| `tx.pending` | 交易处理中 | Transaction pending |
| `tx.rejected` | 已取消 | Cancelled |
| `tx.failed` | 交易失败：{reason} | Transaction failed: {reason} |
| `tx.success` | 完成 | Done |
| `empty.markets` | 还没有市场 | No markets yet |
| `notFound` | 页面不存在 | Page not found |
| `back.markets` | 返回市场 | Back to markets |

`openBlocker()` codes (SPEC-FLAP §4.6), in all three UIs (`ko` for the Launcher UI):

| Key | Code | zh | en | ko |
|---|---|---|---|---|
| `blocker.1` | 1 | 未到开盘时间 | Not ready to open | 개장 시간 전 |
| `blocker.2` | 2 | 新铸造已暂停 | Mints are paused | 신규 발행 일시중지 |
| `blocker.3` | 3 | 价格未更新 | Price not updated | 가격 미갱신 |
| `blocker.4` | 4 | 报价价格未更新 | Quote price not updated | 견적 가격 미갱신 |
| `blocker.10` | 10 | 当前价格下两边未配平 | Sides not matched at this price | 현재 가격에서 미매칭 |
| `blocker.11` | 11 | 池份额超出范围 | Pool share out of range | 풀 비율 범위 초과 |
| `blocker.12` | 12 | 创建者报价预算不足 | Creator's quote budget short | 생성자 견적 예산 부족 |
| `blocker.13` | 13 | 创建者手续费预算不足 | Creator's fee budget short | 생성자 수수료 예산 부족 |
| `blocker.14` | 14 | 未达 Flap 流动性下限 | Below Flap's liquidity floor | Flap 유동성 하한 미달 |
| `blocker.15` | 15 | 股票不在白名单 | Stock not whitelisted | 화이트리스트에 없음 |
| `blocker.16` | 16 | 报价或兑换路径不可用 | Quote or route unavailable | 견적 또는 경로 사용 불가 |
| `blocker.17` | 17 | 发射器工厂未启用 | Launcher factory not enabled | 런처 팩토리 미활성화 |
| `blocker.18` | 18 | 容量无效 | Capacity invalid | 용량 무효 |

Launcher UI only (`zh`, `en`, `ko`; keys separate from the Mini App's):

| Key | zh | en | ko |
|---|---|---|---|
| `status.escrow` | 募集中 | Raising | 모집 중 |
| `status.locked` | 募集中（不可取回） | Raising (withdrawals closed) | 모집 중 (인출 불가) |
| `status.ready` | 待开盘 | Ready | 개장 대기 |
| `status.opened` | 已开盘 | Opened | 개장됨 |
| `status.failed` | 已结束 | Ended | 종료 |
| `side.lev` | 杠杆方 | Leverage side | 레버리지 측 |
| `side.usd` | 稳定方 | Dollar side | 달러 측 |
| `matched` | 已配平 | Matched | 매칭됨 |
| `deadline` | 截止 | Deadline | 마감 |
| `myEscrow` | 我的托管 | My escrow | 내 예치금 |
| `withdrawable` | 可取回 | Withdrawable | 인출 가능 |
| `goLev` | 去杠杆方托管 | Escrow on leverage side | 레버리지 측 예치 |
| `goUsd` | 去稳定方托管 | Escrow on dollar side | 달러 측 예치 |
| `open` | 开盘 | Open | 개장 |
| `abort` | 终止并退款 | Abort and refund | 중단 및 환불 |
| `withdraw` | 取回 | Withdraw | 인출 |
| `trade` | 去交易 | Trade | 거래하기 |
| `refresh` | 刷新 | Refresh | 새로고침 |
| `rule` | 稳定方 = 杠杆方 × (L − 1) | Dollar side = leverage side × (L − 1) | 달러 측 = 레버리지 측 × (L − 1) |
| `riskUpgrade` | 发射器可由 Flap Guardian 升级 | The launcher can be upgraded by the Flap Guardian | 런처는 Flap Guardian이 업그레이드할 수 있음 |
| `config.title` | 在 MORE 开市场 | Open a market on MORE | MORE에서 시장 열기 |
| `config.body` | 需要存入 bStock，请在 MORE 小程序中创建 | Creating needs a bStock deposit; continue in the MORE app | bStock 예치가 필요합니다. MORE 앱에서 계속하세요 |

## 6. Revert reasons shown to users

| Error | zh | en |
|---|---|---|
| `StalePrice` | 价格未更新，请稍后再试 | Price not updated; try again shortly |
| `PriceJump` | 价格确认中，约 15 分钟后再试；配对退出可用 | Price being confirmed; try in about 15 min; pair exit works |
| `MintsPaused` | 新铸造已暂停，赎回不受影响 | New mints are paused; redeems still work |
| `LeverageTooHigh` | 杠杆已到上限，暂不能存入稳定方 | Leverage at its upper line; dollar deposits wait |
| `LeverageTooLow` | 杠杆低于下限，暂不能加仓 | Leverage under its lower line; adding waits |
| `CapacityExceeded` | 市场已满 | Market is full |
| `DeleverLiquidityShort` | 质押池不足，请减少数量或配对退出 | Not enough staked sUSD; reduce less or use pair exit |
| `InventoryExhausted` | NVDA2X 库存已用完 | NVDA2X inventory used up |
| `Slippage` | 价格变动超过滑点 | Price moved beyond slippage |
| `NotMatched` | 两边未配平 | Sides not matched |
| `NotReady` | 发射未就绪或已结束 | Launch not ready or ended |
| `NotAbortable` | 只能等待，暂不能终止 | Wait; this launch cannot be aborted now |
| `StockNotAllowed` | 该股票不在白名单 | This stock is not whitelisted |
| `QuoteNotAllowed`, `NoRoute` | 该报价不可用 | This quote is not available |
| `BackingTooSmall`, `QuoteBudgetShort`, `FeeBudgetShort`, `CapacityTooSmall` | 预算不足，请按建议金额 | Budget too small; use the suggested amounts |
| `FloorNotMet` | 未达 Flap 流动性下限 | Below Flap's liquidity floor |
| `NotCreator` | 仅创建者可操作 | Creator only |
| `NothingToWithdraw` | 没有可取回的资产 | Nothing to withdraw |
| `MarketClosed` | 市场已关闭 | Market closed |
| other | 交易失败 | Transaction failed |

## 7. The same flows in MORE's own app

Flap is one distribution channel. MORE's own app will offer the same flows (markets, open a market,
escrow, trade, stake, claim, pair exit) on the same contracts: MarketRegistry, MarketLens, the
pools and StabilityPools, MarketRouter, and the Flap launcher and vault for Flap markets. It can also
offer re-staking of wallet sUSD (`StabilityPool.deposit` with an sUSD approval). Nothing in the
contracts depends on Flap's UIs, and the core can also create markets without Flap (SPEC-CORE §6).
The Flap packages stay inside Flap's rules (no outside links, declared contracts); MORE's app is not
bound by them but reuses the copy keys and screen structure above.

## 8. Open UI questions for Flap

1. Can a Mini App navigate to `/launcher/<launcher>` or `/<chain>/<token>/taxinfo` without the
   third-party warning?
2. Will Flap approve `layout: "fullscreen"` for the Vault UI?
3. May a Mini App use a resolved per-market vault as an approval spender (removes MarketRouter)?
4. Is `launcher-config-preview/v1` available on chain 56?
5. Is the slug `more` available?
6. May the Vault UI offer an sUSD approval to the StabilityPool (sUSD is a per-market token learned
   from vault state), so wallet sUSD can be re-staked on Flap?
7. Does the generic `/create/launcher` form accept a `msg.value` field in a launcher data schema?
