# Flap Pool Launch: engineer's reference for MORE

Status: research notes, written 2026-12-09. Everything below was read from Flap's docs and the
`FlapPoolLaunchVaultExample` repository, or checked on chain with read-only calls and local fork
simulations (no transaction was sent). Anything not confirmed one of those ways is marked
**UNVERIFIED**.

Sources used, with the short names used in this document:

| Short name | Source |
|---|---|
| `[DOC-MECH]` | https://docs.flap.sh/en/flap/v2/developers/pool-launch/basic-and-mechanism |
| `[DOC-BUILD]` | https://docs.flap.sh/en/flap/v2/developers/pool-launch/build-on-pool-launch |
| `[DOC-INDEX]` | https://docs.flap.sh/en/flap/v2/developers/pool-launch/build-an-indexer |
| `[DOC-LAUNCH]` | https://docs.flap.sh/en/flap/v2/developers/pool-launch/launch-tokens |
| `[DOC-ADDR]` | https://docs.flap.sh/en/flap/v2/developers/deployed-contract-addresses |
| `[DOC-TRIG]` | https://docs.flap.sh/en/flap/v2/developers/flap-infrastructures/flap-trigger-service |
| `[DOC-APPS]` | https://docs.flap.sh/en/flap/v2/developers/flap-apps |
| `[DOC-ECON]` | https://docs.flap.sh/en/flap/v2/developers/protocol-economics |
| `[DOC-TT3]` | https://docs.flap.sh/en/flap/v2/developers/bonding-curve/basic-and-mechanism/bonding-curve-tax-token-v3 |
| `[DOC-BC]` | https://docs.flap.sh/en/flap/v2/developers/bonding-curve/build-on-bonding-curve |
| `[DOC-VSPEC]` | https://docs.flap.sh/en/flap/developers/vault-developers/vault-and-vaultfactory-specification |
| `[DOC-VEX]` | https://docs.flap.sh/en/flap/v2/developers/flap-infrastructures/flap-vault-ex |
| `[EX]` | https://github.com/flap-sh/FlapPoolLaunchVaultExample (commit `29334f6`) |
| `[TPL-LR]` | https://github.com/flap-sh/flap-vault-component-template, branch `test/pool-launch-developer-preview`, `examples/launcher-runtime/README.md` |
| `[TPL-WALLET]` | same template, branch `feat/mini-app-v2`, `docs/mini-app-wallet.md` |
| `[TOKEN-SRC]` | `FlapDirectTaxToken` source, verified on Sourcify (full match) for `0x7777c57ff7dc441c1715b2e36fa581c48B782222` on chain 56 |
| `[CHAIN]` | read-only `cast call` on BSC testnet (`https://bsc-testnet-rpc.publicnode.com`) and BSC mainnet (`https://bsc-rpc.publicnode.com`), 2026-12-09 |
| `[FORK]` | local Foundry fork simulation against the live Portal: testnet block 147,440,628 and mainnet latest block (about 138,308,8xx) on 2026-12-09. On the mainnet fork the creation pause was lifted locally with the ProxyAdmin owner's key (`vm.prank`), as the example's tests do. Nothing was broadcast. |

---

## 1. The model in one page

Pool Launch is Flap's second launch protocol. It has no bonding curve. One transaction creates a
tax token (`FlapDirectTaxToken`), seeds a Uniswap-V2-style pool with `poolToken` tokens and
`poolQuote` quote, burns the LP, hands the rest of the supply to a `Distribution` target, and
the token trades on the DEX from that block `[DOC-MECH]`.

Contracts a project writes `[DOC-MECH]`, `[DOC-BUILD]`:

| Contract | Required | Called by | Spec version |
|---|---|---|---|
| Launcher Factory | Yes (Flap does not accept vault-only projects) | Portal only (`Portal.newLauncher`) | `"lf-v1"` |
| Launcher (one per launch) | Yes | Users; it calls `Portal.launchTaxTokenV2` itself, once | n/a |
| Vault Factory | Optional | Portal only, inside the launch (`newVault`) | `"pl-v1"` |
| Vault (one per token) | Optional | Tax processor pays it; Portal may hand it the reserve | n/a |

Beta, permissioned: `newLauncher` reverts `LauncherFactoryNotEnabled` unless Flap enabled the
factory. On BNB Chain, token creation is paused for everyone not covered by an enabled factory
`[DOC-MECH]` (Getting access). `[CHAIN]`: `featureFlags()` is `1` (paused) on mainnet and `0`
(open) on testnet. On testnet, anyone can call `launchTaxTokenV2` directly today `[FORK]`.

Launch flow with a paired vault `[EX]` README "How a Pool Launch Vault Gets Created":

```
creator ──Portal.newLauncher(factory, data){value}──▶ Portal ──newLauncher(creator, data){value}──▶ LauncherFactory ──deploys──▶ Launcher
users ──(your functions)──▶ Launcher
Launcher ──launchTaxTokenV2(p, distribution, creatorBuy){value}──▶ Portal
   Portal 1. parse p.feeConfigs, find the VAULT slot {vaultFactory, vaultData}
   Portal 2. vaultFactory.newVault(predictedToken, creator=Launcher, launchKind=0, abi.encode(p, distribution))
   Portal 3. deploy token (CREATE2 clone of the token impl, salt p.salt), seed and lock the V2 pool, burn LP
   Portal 4. if distribution.amount > 0: approve strategy for exactly amount; strategy.initializeDistribution(token, amount, configData, salt)
   Portal 5. optional creator first buy
   later: TaxProcessor pays the VAULT slot's share of the quote revenue to the vault
```

---

## 2. Addresses

### 2.1 Pool Launch protocol (same on BNB Chain 56 and BSC testnet 97 unless shown)

| Name | Address | Source |
|---|---|---|
| Portal (Pool Launch, the "Hub", proxy) | `0x000042108465206185A077Edc3F3fd2b49060000` | `[DOC-ADDR]`, `[EX]` `src/flap/LaunchVaultAddresses.sol`, `[CHAIN]` |
| Portal ProxyAdmin | `0x0000Ed588dfc01749C20bA69b5f8c77d706E0000` | `[EX]` `test/ForkAddresses.sol`; `[CHAIN]` EIP-1967 admin slot |
| Portal implementation | mainnet `0xb0f528abfcf25d5d95ae3be1328b1744e6bc0333`, testnet `0x1918b818cb7b175b23e643660da77ca827b74d14` | `[CHAIN]` EIP-1967 slot. Not verified on Sourcify (UNVERIFIED source) |
| Portal version | `"v1.3.0"` on both chains | `[CHAIN]` `version()`. The example's tests require `>= v1.1.2` (`test/ForkBase.sol` `_requirePortalVersion`) |
| ProxyAdmin owner (Flap admin; holds admin, manage and auditor roles) | `0xc68f29BfE2f6c3D95AdB5685592B9F86680968f2` (mainnet) | `[CHAIN]` `owner()` |
| `FlapDirectTaxToken` implementation | `0x7777c57ff7dc441c1715b2e36fa581c48B782222` | `[DOC-ADDR]`, `[EX]` `test/ForkAddresses.sol`; verified source `[TOKEN-SRC]` |
| TaxTokenHelper | mainnet `0x53841c73217735F37BC1775538b03b23feFD8346`, testnet `0xD64441e5FcD02D342B8cf6eBA10Ef6E40d0dA90f` | `[DOC-ADDR]` |
| AllocationStrategy | `0x000051353ef814E4779B692cb2Bb3A6Cb3710000` | `[DOC-ADDR]` |
| TokenDockRouter | `0x000048E888aBf09f690a952E1b386b2D031a0000` | `[DOC-ADDR]`, `[EX]` `LaunchVaultAddresses.sol` |
| OpenTokenDock | `0x0000E34C74b9eC7b52F35528249Aa9C4AdE00000` | same |
| VerifiedTokenDock | `0x00004B06D90Df7a39491264744BF187D90Df0000` | same |
| Flap Guardian, BNB Chain | `0x9e27098dcD8844bcc6287a557E0b4D09C86B8a4b` (a contract) | `[DOC-ADDR]`, `[EX]` `LaunchVaultAddresses.sol`, `[CHAIN]` |
| Flap Guardian, BSC testnet | `0x00004d58290854c5E9880F4b5B1993c6Ad8b0000` (no code on testnet today) | `[EX]` `LaunchVaultAddresses.sol`, `[CHAIN]` |

The bonding curve Portal (`0xe2cE6ab8…9De0` mainnet, `0x5bEacaF7…10e9` testnet) and the
VaultPortal are different contracts. Never use them for Pool Launch `[DOC-ADDR]`, `[EX]` README.

### 2.2 Infrastructure

| Name | BNB Chain | BSC testnet | Source |
|---|---|---|---|
| Flap Trigger Service | `0xcf4EE25035CF883895110f367F5BA8172416a7F9` | `0x560E9830926C9e0EB98a59c6b9902383Fc0D9Eb2` | `[DOC-TRIG]`, `[CHAIN]` |
| FlapVaultEx | `0x000048Df69f3d2af22Df6DC2d3B01FB592b90000` | `0xa35AE5b62bA52d91F4952EbD3eC015B87BceEF00` | `[DOC-VEX]` |
| WBNB | `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` | `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd` | `[EX]` `test/ForkAddresses.sol` |
| PancakeSwap V2 router (used by the tax token) | `0x10ED43C718714eb63d5aA57B78B54704E256024E` | `0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3` | `[EX]` `test/ForkAddresses.sol`; testnet `router()` of a live tax processor `[CHAIN]` |
| Testnet "USD" stablecoin (anyone can `mint`) | n/a | `0x190C989D5665a0e404B444b53CAE9AbCfb600157` (18 dec) | `[DOC-VEX]`, `[CHAIN]` |
| Chainlink BNB / USD | `0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE` (8 dec, about $449.8 on 2026-12-09) | `0x2514895c72f50D8bd4B4F9b1110F0D6bD2c97526` | `[CHAIN]` `description()` = "BNB / USD" |

### 2.3 The bStock we target

| Name | Address | Facts | Source |
|---|---|---|---|
| NVDAB (BNB Chain) | `0x02Fca66C1D1aFB4E2A7884261eB00F63598a7436` | name "NVIDIA Corp", 18 decimals, proxy, has `uiMultiplier()` = 1.0019e18 | address from public listings (CoinGecko, Coinbase); `[CHAIN]` |
| Atlas NVDAB/USD feed | `0xf25af12920d408baf6211e9e90eda89df3d8ccda` | `description()` = "SingleFeed NVDAB/USD", 18 decimals, `version()` 2, `latestRoundData()` answer 129.44e18, roundId 1 | `[CHAIN]` |

UNVERIFIED: whether the Atlas feed prices one raw NVDAB unit or one "UI" unit (raw × `uiMultiplier`).
The two differ by 0.19% today and the gap can grow. This must be settled before any price math.
NVDAB does not exist on BSC testnet; testnet work needs a mock bStock.

---

## 3. The Portal surface a Launcher and a Vault use

All signatures are from `[EX]` `src/flap/IPortal.sol` ("copied verbatim from the Portal") unless
another source is named.

### 3.1 Functions

```solidity
function SALT_LOCK_FEE() external view returns (uint256);
function lockSalt(bytes32 salt, uint8 kind) external payable;            // kind = 0
function getSaltLock(bytes32 salt) external view returns (address locker, uint8 launchKind, bool isUsed); // [DOC-BUILD]
function launchTaxTokenV2(
    IPortalTypes.CreateTaxTokenParams calldata p,
    Distribution calldata distribution,
    IPortalTypes.CreatorBuyParams calldata creatorBuy
) external payable returns (address token, address pool);
function newLauncher(address launcherFactory, bytes calldata data) external payable returns (address launcher);
function getLauncher(address launcher) external view returns (LauncherRecord memory record); // { launcherFactory }
function launcherFactoryMultiplier(address factory) external view returns (bool enabled, uint16 multiplierBps);
function getLaunchVault(address token) external view returns (address vault, address vaultFactory);
function featureFlags() external view returns (uint256);                 // bit 0 = creation paused
// Flap-only (fork tests call them to stand in for Flap):
function setCreationPaused(bool paused) external;
function setVaultFactoryMultiplier(address factory, uint16 newMultiplier, bool enabled) external;
function setLauncherFactoryMultiplier(address factory, uint16 newMultiplier, bool enabled) external;
```

Extra reads documented in `[DOC-INDEX]` §2 (all confirmed to exist on both chains `[CHAIN]` unless noted):

```solidity
function launchQuoteConfig(uint8 kind, address quoteToken) external view returns (bool enabled, uint256 quotePriceUsd);
function graduationFloorV2(GraduationFloorParams calldata) external view returns (GraduationFloorResultV2 memory);
function graduationFloorV2ForLauncher(GraduationFloorParams calldata, address launcher) external view returns (GraduationFloorResultV2 memory);
function getLaunchToken(address token) external view returns (LaunchTokenState memory);         // reverts LaunchTokenNotFound
function getLaunchAllocation(address token) external view returns (LaunchAllocationView memory); // {totalSupply, poolToken, poolQuote}
function getLaunchVaultInfo(address token) external view returns (LaunchVaultInfo memory);        // {vault, vaultFactory, isOfficial, riskLevel, category}
function version() external view returns (string memory);                                        // "v1.3.0"

struct GraduationFloorParams { address quoteToken; uint256 quotePriceUsd; uint256 poolQuote; uint256 poolToken; uint256 totalSupply; address vaultFactory; }
struct GraduationFloorResultV2 { bool meetsFloor; uint256 floorUsdWad; uint256 quoteUsdWad; uint16 multiplierBps; bool meetsCreateFloor; uint256 createFloorUsdWad; }
```

### 3.2 Launch parameter structs

```solidity
enum LaunchKind { DIRECT_V2_POOL_TAX }                          // 0, the only kind
enum FeeSlotType { NONE, DEFLATION, LP_BPS, MARKETING, VAULT, DIVIDEND }
struct FeeConfig { FeeSlotType feeType; uint16 bps; bytes configData; }
struct FeeConfigMarket { address marketingAddress; }
struct FeeConfigVault { address vaultFactory; bytes vaultData; }
struct FeeConfigDividend { address dividendToken; uint256 minimumShareBalance; }

struct CreateTaxTokenParams {
    string name;
    string symbol;
    string meta;                // metadata CID
    uint256 totalSupply;        // 18 decimals, [MIN_SUPPLY, MAX_SUPPLY]
    bytes32 salt;               // token address must end in 0x7777
    address quoteToken;         // address(0) = native
    uint8 dexId;                // 0
    uint256 poolQuote;          // > 0
    uint256 poolToken;          // > 0 and <= totalSupply
    uint16 buyTaxRate;          // bps
    uint16 sellTaxRate;         // bps
    uint32 taxDuration;         // seconds
    uint32 antiFarmerDuration;  // seconds
    FeeConfig[] feeConfigs;
    uint8 antiSniperMode;       // must be 0
    uint32 exemptWindow;        // pass 0
    address[] exemptAddrs;      // pass []
    uint256 creatorBuyQuote;    // 0 = none
    bytes32 extensionID;
    bytes extensionData;
    address commissionReceiver; // address(0) = no commission
}
struct CreatorBuyParams { uint256 minOutputAmount; bytes permitData; }

enum DistributionTarget { NONE, EXPLICIT, VAULT }
struct Distribution { DistributionTarget target; address strategy; uint128 amount; bytes configData; }
```

Sources: `[EX]` `src/flap/IPortal.sol`, `src/flap/Distribution.sol`; field comments from `[DOC-BUILD]` "Launch parameters".

Sentinels `[EX]` `src/flap/IPortal.sol`:
`MAGIC_DIVIDEND_SELF = 0xfEEDFEEDfeEDFEedFEEdFEEDFeEdfEEdFeEdFEEd`,
`MAGIC_DIVIDEND_COMPUTED = 0xC0Dec0dec0DeC0Dec0dEc0DEC0DEC0DEC0DEC0dE`.

Creator-display extension `[EX]` `src/flap/LaunchExtensionHelper.sol`:
`CREATOR_EXTENSION_ID = keccak256("flap.extension.creator.v1")`,
`EXTENSION_ARRAY_ID = keccak256("flap.extensions.v1")`; `encodeCreator(creator)` returns
`(CREATOR_EXTENSION_ID, abi.encode(creator))`. Only a recorded Launcher may use it
(`CreatorOverrideUnauthorized` otherwise) `[DOC-BUILD]` Errors.

### 3.3 Launch rules (each verified where marked)

| Rule | Value | Source |
|---|---|---|
| `SALT_LOCK_FEE()` | **0.005 BNB** on both chains (docs say 0.01 BNB; always read it live) | `[CHAIN]`; `[DOC-BUILD]` says 0.01 |
| Salt lock | Optional but recommended. Locker = `msg.sender`; the launch requires `locker == Launcher`; a factory-taken lock makes the launch revert `FlapSaltLockedByAnotherUser`. Lock once, no expiry, consumed by the launch, fee not refundable | `[DOC-BUILD]` Launcher rules; `[EX]` `src/flap/LauncherFactoryBase.sol` natspec |
| Vanity | Token = CREATE2 clone of `0x7777c57f…2222` from the Portal with `p.salt`; address must end `0x7777` | `[DOC-BUILD]`; `[EX]` `test/ForkBase.sol` `_mineSalt` |
| Native value | `msg.value == poolQuote + creatorBuyQuote` exactly (`IncorrectNativeValue`) | `[DOC-BUILD]`; `[EX]` `src/flap/LauncherBase.sol` |
| ERC-20 value | `msg.value == 0`, approve the Portal for `poolQuote + creatorBuyQuote` | `[DOC-BUILD]`; `[FORK]` (testnet "USD" launch succeeded with `value = 0`) |
| Quote pair | `(kind, quoteToken)` must be enabled (`LaunchQuotePairNotEnabled(kind, quote)`); WBNB as an ERC-20 quote reverts `InvalidQuoteTokenConfiguration()` | `[DOC-BUILD]`; `[FORK]` |
| Total supply | 100 to 10^15 tokens (18 dec). 99 tokens and 10^15+1 tokens revert `SupplyOutOfRange(uint256)` | `[DOC-BUILD]`; `[FORK]` |
| Tax rates | Each side at most 1000 bps; `max(buy, sell)` at least 100 bps. 0/0 and 50/50 revert `InvalidTaxBps(uint256)`; 0/100 is accepted (so one side may be 0) | `[DOC-BUILD]` says "at most 1000"; minimum found by `[FORK]` on both chains |
| `taxDuration` | Every value tried from 0 to `type(uint32).max` (≈136 years) was accepted on both chains. 0 means the token becomes tax-free on the first sell | `[FORK]` both chains; `[TOKEN-SRC]`. The bounds are protocol settings and may change: UNVERIFIED that they stay open |
| `antiFarmerDuration` | 0 and 30 days accepted; the token requires `taxDuration >= antiFarmerDuration` | `[FORK]`; `[TOKEN-SRC]` `initialize` |
| `antiSniperMode` | must be 0 (`AntiSniperDisabled()`) | `[DOC-BUILD]` |
| Fee slots | At most 4, each type once, active bps sum to exactly 10000; `MARKETING` and `VAULT` exclusive (`VaultAndMarketingMutuallyExclusive()` = `0x04de8922`, reproduced) | `[DOC-BUILD]`; `[FORK]` |
| Dividend slot | `minimumShareBalance` in [0.001%, 0.1%] of supply; non-quote dividend asset only with `bps == 0` | `[EX]` `src/flap/IPortal.sol` natspec; `[DOC-BUILD]` |
| Remainder | `totalSupply - poolToken` must be handed out in the launch via `distribution`; ≤ 1 token dust is burned; more reverts `ExcessiveRemainder` | `[DOC-BUILD]`; `[EX]` README "Receiving the dev-reserved token remainder" |
| Distribution targets | `NONE` (amount 0), `EXPLICIT` (any `IStrategy` you name; `ExplicitStrategyRequired()` if zero), `VAULT` (this launch's vault; `NoLaunchVault` if no VAULT slot) | `[EX]` `src/flap/Distribution.sol`; `[DOC-BUILD]` |
| Launch once | A Launcher launches exactly once (`LauncherAlreadyLaunched`) | `[DOC-BUILD]`; `[EX]` `test/launcher/MintLauncher.fork.t.sol` `test_04` |
| Description | Portal reads `description()` at `newLauncher` with at most 200,000 gas and 4,096 bytes; failure or overflow stores `""` silently | `[DOC-BUILD]` Describe the Launcher; `[EX]` README |

### 3.4 Graduation and creation floors

```
quoteUsd        = poolQuote × quotePriceUsd            (quotePriceUsd from launchQuoteConfig, a static WAD set by Flap)
creationFloor   = $750   × multiplier × totalSupply / poolToken
graduationFloor = $1,500 × multiplier × totalSupply / poolToken
launch allowed  ⇔ quoteUsd ≥ creationFloor   (else LaunchLiquidityTooLow(quoteUsdWad, requiredUsdWad))
graduated       ⇔ quoteUsd ≥ graduationFloor (decided once, in the launch tx; FlapTokenGraduated)
multiplier      = vault factory's multiplier if that factory is enabled, else the launcher factory's, else 1 (10000 bps)
```

Sources: `[DOC-MECH]` Graduation; `[DOC-INDEX]` graduationFloorV2; `[EX]` README "Liquidity floor".

Verified `[FORK]` on both chains: 1% of supply in the pool, 5 BNB → revert
`LaunchLiquidityTooLow(3000e18, 75000e18)`; 130 BNB → launch succeeds; `graduationFloorV2`
returned create floor $75,000, graduation floor $150,000, `multiplierBps` 10000.

**The floor uses Flap's static `quotePriceUsd`, not the market.** `[CHAIN]` on 2026-12-09:

| Chain | Quote | enabled | quotePriceUsd |
|---|---|---|---|
| 56 | native BNB (`address(0)`) | true | 600e18 (market was about $450) |
| 56 | USDT `0x55d398326f99059fF775485246999027B3197955` | true | 1e18 |
| 56 | USD1 `0x8d0D000Ee44948FC98c9B98A4FA4921476f08B0d` | true | 1e18 |
| 56 | WBNB, USDC `0x8AC76a51…580d` | false | 0 |
| 56 | **NVDAB** `0x02Fca66C…7436` | **false** | 0 (`[FORK]`: launch reverts `LaunchQuotePairNotEnabled(0, NVDAB)`) |
| 97 | native BNB | true | 600e18 |
| 97 | testnet "USD" `0x190C989D…0157` | **true** | 1e18 (`[FORK]`: launch with this ERC-20 quote succeeded) |
| 97 | WBNB, testnet USDT `0x337610d2…4dDd` | false | 0 |

So the testnet allows an ERC-20 quote today ("USD"); it is not native-only.

#### What the floor costs MORE

With the NVDA2X pool opened at NAV (pool price = NAV, both in USD):
`poolQuoteUsd = poolToken × NAV` and the creation floor needs
`poolQuoteUsd ≥ 750 · m · S / poolToken`. Eliminating `poolToken`:

```
poolQuoteUsd ≥ sqrt(750 · m · S · NAV) = sqrt(750 · m · capacityUsd)        (creation)
poolQuoteUsd ≥ sqrt(1500 · m · capacityUsd)                                 (graduation, shows "Graduated")
pool share of supply = poolToken / S = poolQuoteUsd / capacityUsd
```

where `S` = NVDA2X `totalSupply`, `capacityUsd = S × NAV`, `m` = multiplier (≤ 1).
The formula is ours; it follows from the floor above. Examples at `m = 1`:

| capacityUsd | creation quote | graduation quote | pool share at creation floor |
|---|---|---|---|
| $10,000 | $2,739 | $3,873 | 27.4% |
| $100,000 | $8,660 | $12,247 | 8.7% |
| $1,000,000 | $27,386 | $38,730 | 2.7% |

Because Flap values BNB at its static $600, the BNB actually needed is `floorUsd / 600` BNB,
while the pool price in BNB must be set from the market BNB/USD (Chainlink) to open at NAV.

---

## 4. The token: `FlapDirectTaxToken`

All facts in this section are from the verified source `[TOKEN-SRC]` (`src/FlapDirectTaxToken.sol`,
`src/interfaces/IFlapDirectTaxToken.sol`, `src/interfaces/Tax/ITaxProcessor.sol`) unless marked.

- Solady ERC-20 with Permit/Permit2, 18 decimals, fixed `maxSupply` minted once to the Portal at
  `initialize`. No mint function after that. Owner = the Portal (`[CHAIN]`: `owner()` of a live
  token is the Portal).
- States: `Initialized(0) → Migrating(1) → TaxEnforcedAntiFarmer(2) → TaxEnforced(3) → TaxFree(4)`.
- **Which transfers are taxed** (`_getTaxWithPoolState`):
  - state 2 (anti-farmer window): a transfer *from* any registered pool is a buy, *to* any
    registered pool is a sell; both taxed.
  - state 3: only transfers from/to `mainPool` are taxed.
  - every other transfer (wallet to wallet, contract to contract, our vault releasing or taking
    back NVDA2X) is **not taxed**. `[FORK]` confirmed: a 1,000-token transfer from a strategy
    contract arrived in full.
  - Addresses in `exemptAddrs` pay no tax until `launchTime + exemptWindow` (we pass 0 / []).
  - Tax amount = `amount × rate / 10000`, kept by the token contract.
- **Tax expiry**: at `finalizeMigration` the token sets `taxExpirationTime = launch timestamp + taxDuration`.
  On the first sell after that time it switches to `TaxFree` and sets both rates to 0 forever.
  The anti-farmer window ends at `launch + antiFarmerDuration`.
- **Liquidation**: on every sell into `mainPool` (not from the processor itself) the token passes
  its whole accumulated tax balance to `taxProcessor.processTaxTokens(amount)`, which swaps it to
  the quote in bounded rounds ("chunk + cooldown + rearm"). A failed swap emits
  `FlapTaxLiquidationError(bytes)` and the trade still succeeds. So tax is sold into the
  NVDA2X pool, which pushes the pool price down a little on each sell.
- **Dividend tracker**: always deployed; `setShare` on every transfer except the token, zero,
  `0xdead`, the dividend contract, the processor and pools. The Portal excludes the launch's vault
  from dividends `[EX]` README "Token Dock"; `[EX]` `src/vault/StakeMineVault.sol` trade-offs.
- Useful reads: `mainPool()`, `quoteToken()` (WBNB for a native launch), `taxProcessor()`,
  `dividendContract()`, `buyTaxRate()`, `sellTaxRate()`, `taxRate()` (= max), `taxExpirationTime()`,
  `antiFarmerExpirationTime()`, `launchTime()`, `launchBlock()`, `state()`, `maxSupply()`, `metaURI()`.
- Events: `FlapTokenBalanceChanged(from, to, value, fromBalance, toBalance)`,
  `FlapPoolStateChanged(old, new)`, `FlapTaxLiquidationError(reason)`.

### 4.1 Tax processor, protocol fee and commission

`ITaxProcessor` (`[TOKEN-SRC]` `src/interfaces/Tax/ITaxProcessor.sol`): per-token beacon proxy
(`[CHAIN]`: testnet beacon `0xd481d988…6e6f`, implementation `0x886FebC9…924b`, source not
verified, UNVERIFIED internals). Relevant surface:

```solidity
function processTaxTokens(uint256 taxAmount) external;   // called by the token
function dispatch() external;                            // permissionless: pays fee, commission, slots
function feeConfigV2() external view returns (PackedFeeConfigV2 memory);
// PackedFeeConfigV2 { uint16 marketBps; uint16 deflationBps; uint16 lpBps; uint16 dividendBps;
//                     uint16 feeRate; bool isWeth; uint16 commissionBps; address dividendToken; }
function feeReceiver() external view returns (address);       // Flap's protocol fee receiver
function marketAddress() external view returns (address);     // the VAULT (or MARKETING) recipient
function commissionReceiver() external view returns (address);
function commissionBps() external view returns (uint16);
function feeQuoteBalance() external view returns (uint256);
function marketQuoteBalance() external view returns (uint256);
function commissionQuoteBalance() external view returns (uint256);
function lpQuoteBalance() external view returns (uint256);
function pendingDividendQuoteTokenBalance() external view returns (uint256);
```

The VAULT slot is paid through the "market" bucket: for a token launched with a VAULT slot,
`marketAddress()` is the vault (`[CHAIN]`: testnet token `0x4387…7777` has `marketAddress` =
its `getLaunchVault` vault `0x0d3E…cD6e`).

**Protocol fee (`feeRate`, share of the tax taken by Flap first)**, observed `[FORK]` on both
chains and on live testnet tokens `[CHAIN]`:

| effective tax = max(buy, sell) | feeRate | protocol fee as % of volume |
|---|---|---|
| 100, 200, 300 bps | 1000 (10% of tax) | 0.10%, 0.20%, 0.30% |
| 500 bps | 500 (5% of tax) | 0.25% |
| 1000 bps | 300 (3% of tax) | 0.30% |

`[DOC-ECON]` says the tax-token protocol rate is "up to 0.3% of trade volume, regardless of the
token's tax rate". The exact formula between the observed points is UNVERIFIED.

**Commission (`commissionReceiver`)**: `commissionBps = effTax <= 100 ? 600 : floor(60000 / effTax)`
(`_commissionForTax`), in bps of the **remainder after the protocol fee** `[DOC-TT3]` §2,
`[TOKEN-SRC]` ITaxProcessor natspec, `[EX]` `IPortal.sol` natspec. `[FORK]` reproduced every value
(100→600, 200→300, 300→200, 500→120, 1000→60, buy 100/sell 500→120) on both chains.

`[FORK]` measured where the commission comes from (1% tax, one MARKETING slot at 10000 bps,
six buy/sell rounds, then `dispatch()`): protocol fee 10.00% of the tax, commission 5.40%,
marketing slot 84.60%. **The commission is taken from the creator's remainder (it reduces the
fee slots, including a VAULT slot), not from Flap's protocol fee.** At 1% tax:
`fee = 10%`, `commission = 6% × 90% = 5.4%`, `slots = 84.6%` of the tax.

---

## 5. Launcher and Launcher Factory

### 5.1 Interfaces (from `[EX]` `src/flap/ILauncher.sol`, `LauncherFactoryBase.sol`, `LauncherBase.sol`, `LauncherHelper.sol`)

```solidity
struct LauncherRecord { address launcherFactory; }

interface ILauncherFactory {
    function newLauncher(address creator, bytes calldata data) external payable returns (address launcher); // onlyHub
    function factorySpecVersion() external pure returns (string memory);   // "lf-v1"
    function launcherDataSchema() external pure returns (LauncherDataSchema memory);
    function upgradeVaultImplementation(address newImplementation) external; // Guardian-only; immutable launchers revert
}

interface ILauncherDescription { function description() external view returns (string memory); }

abstract contract LauncherFactoryBase is ILauncherFactory {
    // newLauncher is onlyHub and calls _newLauncher(creator, data); factorySpecVersion returns "lf-v1"
    function _newLauncher(address creator, bytes calldata data) internal virtual returns (address launcher);
    function _getHub() internal view virtual returns (address);      // LaunchVaultAddresses.hub()
    function _getGuardian() internal view virtual returns (address); // LaunchVaultAddresses.guardian()
}

abstract contract LauncherBase is ILauncherDescription {
    modifier onlyHub(); modifier onlyGuardian();
    function _description() internal view virtual returns (LauncherDescription memory);
    function _getHub() internal view virtual returns (address);     // you store it
    function _launchOnHub(CreateTaxTokenParams calldata p, Distribution calldata d, CreatorBuyParams calldata b) internal returns (address token, address pool);
    function _launchOnHub(..., uint256 value) internal returns (address token, address pool); // value 0 for ERC-20 quote
}

struct LauncherDescription {
    string name; string symbol; address quoteToken; uint256 targetRaise; uint256 poolTokenRatio; // 1e18 = 100%
    string titleZh; string titleEn; string summaryZh; string summaryEn;
}
```

`[DOC-BUILD]`: "Flap only enables factories that inherit [`LauncherFactoryBase`]."
`_launchOnHub` takes calldata structs; launchers that build params in memory call
`IPortal(hub).launchTaxTokenV2{value: …}(p, dist, creatorBuy)` directly (`[EX]`
`src/launcher/MintLauncher.sol` `_launch`).

Description JSON v1 (`[EX]` `LauncherHelper.toJson`, `[DOC-INDEX]` Launcher description):
`{"v":1,"name":…,"symbol":…,"quoteToken":"0x…","targetRaise":"…","poolTokenRatio":"…","titleZh":…,"titleEn":…,"summaryZh":…,"summaryEn":…}`.
Only `name`/`symbol` are escaped; titles and summaries must contain no quotes or backslashes
(Chinese constants as `unicode"…"` literals). Unknown keys may be appended without bumping `v`.

### 5.2 Rules a Launcher must follow `[DOC-BUILD]`, `[EX]` README "The Launcher Interfaces"

1. Lock the salt from the Launcher itself (typically in `initialize`, paid from the factory-forwarded
   `msg.value`, exactly `SALT_LOCK_FEE()`).
2. Launch once.
3. Send exactly `poolQuote + creatorBuyQuote` for native, `0` for ERC-20 (approve first).
4. Show the real creator with `LaunchExtensionHelper.encodeCreator(creator)`.
5. Give the Guardian recovery paths (`onlyGuardian` on emergency functions).
6. Keep `description()` under 4 KB and display-only.

### 5.3 Example patterns worth copying (in spirit, not code)

- `[EX]` `src/launcher/MintLauncherFactory.sol`: immutable factory; `beacon = new UpgradeableBeacon(address(this), impl)`;
  `LibClone.deployDeterministicERC1967BeaconProxy(beacon, config.salt)`; `initialize{value: msg.value}(hub, creator, config)`;
  `upgradeVaultImplementation` is `onlyGuardian` and forwards to the beacon. No owner, pause, fee withdrawal or allowlist.
- `[EX]` `src/launcher-vault/CrowdLauncherFactory.sol`: strict `data` decode — `abi.decode` ignores
  trailing bytes, so it re-encodes and compares `keccak256(abi.encode(c)) == keccak256(data)`;
  bounds-checks every field; accepts only its paired vault factory.
- `[EX]` `src/launcher/MintLauncher.sol` / `CrowdLauncher.sol`:
  `bool launching` set around the Portal call; it authorizes the `initializeDistribution`
  callback and blocks re-entry into `contribute()`. The Launcher can itself be the `EXPLICIT`
  strategy and receive the reserved half (`initializeDistribution` is `onlyHub`, single-use,
  checks `amount`, pulls with `safeTransferFrom`).
- `[EX]` `src/launcher-vault/CrowdVaultFactory.sol`: a vault factory that trusts only Launchers
  created by its paired launcher factory: `IPortal(hub).getLauncher(creator).launcherFactory == launcherFactory`
  (in `newVault`, `creator` is the Launcher because the Launcher called the Portal), checks the
  `vaultData` names the calling Launcher, and calls back into the Launcher (`launching()`,
  `raised()`) before deploying. Calling the Launcher from `newVault` is fine; calling the token is not.

### 5.4 Enabling and the pause

Since Portal v1.1.2 a recorded Launcher is covered by its own launcher factory alone: the paired
vault factory does not need to be enabled for the launch to pass the pause, its enabled flag only
sets the floor multiplier. If Flap disables the launcher factory, its launchers cannot launch while
creation is paused (`CreationPaused()`) `[DOC-MECH]` Getting access; `[EX]`
`test/launcher-vault/Crowd.fork.t.sol` `test_05`, `test_05b`.

---

## 6. Vault and Vault Factory

### 6.1 Interfaces (from `[EX]` `src/flap/ILaunchVaultSpec.sol`, `IStrategy.sol`, `DirectLaunchVaultBase.sol`, `DirectLaunchVaultFactoryBase.sol`)

```solidity
interface IDirectLaunchVault {
    function description() external view returns (string memory);       // MUST disclose every fee and every recipient
    function vaultUISchema() external pure returns (VaultUISchema memory);
}
interface IDirectLaunchVaultFactory {
    function newVault(address token, address creator, uint8 launchKind, bytes calldata launchParams) external returns (address vault);
    function isQuoteTokenSupported(address quoteToken) external view returns (bool); // truthful, address(0) = native
    function factorySpecVersion() external pure returns (string memory);           // "pl-v1"
    function vaultDataSchema() external pure returns (VaultDataSchema memory);
    function tokenCreationPolicies() external view returns (FactoryPolicy[] memory);
    function upgradeVaultImplementation(address newImplementation) external;       // Guardian-only
}
interface IStrategy {
    event FlapDistributionInitialized(address token, uint256 amount);
    function initializeDistribution(address token, uint256 amount, bytes calldata configData, bytes32 salt) external;
}
interface ITokenDock {   // a vault only talks to TokenDockRouter, never caches it
    function deposit(address token, uint256 amount) external;              // pulls with transferFrom
    function withdraw(address token, uint256 amount, address to) external; // never gated
    function balanceOf(address token, address owner) external view returns (uint256);
    function totalReserved(address token) external view returns (uint256);
    function isWhitelisted(address vault, address token) external view returns (bool);
}
interface IVaultFactoryDividend { // optional, only for MAGIC_DIVIDEND_COMPUTED
    function resolveDividendToken(address predictedToken, address quoteToken, address creator, bytes calldata vaultData) external view returns (address);
}
```

`DirectLaunchVaultFactoryBase` helpers: `_validateLaunch(token, creator, launchKind, launchParams)`
returns `(CreateTaxTokenParams p, Distribution d, bytes vaultData)` after checking non-zero
`token`/`creator`, exactly one VAULT slot naming this factory with non-zero bps, and
`isQuoteTokenSupported(p.quoteToken)`; `_requireNoReserveDistribution(d)`;
`_decodeLaunchParams` (reverts `UnsupportedLaunchKind` for kind ≠ 0); `_vaultDataFor`.
Errors: `NotHub`, `NotGuardian`, `ZeroAddress`, `MissingVaultSlot`, `DuplicateVaultSlot`,
`ZeroVaultSlotBps`, `UnsupportedQuoteToken`, `UnexpectedDistributionTarget`,
`UnexpectedDistributionAmount`, `InvalidVaultData`, `VaultDataNotFound`, `UnsupportedLaunchKind`.

### 6.2 What a vault and its factory must do `[DOC-BUILD]` Checklist, `[EX]` README

Factory:
- `newVault` is `onlyHub`; call `_validateLaunch` first; validate everything the vault depends on
  (exact `vaultData` with no trailing bytes, slot bps, distribution shape, dividend slot) and revert
  **before** deploying; never call `token` (it has no code yet; it is a CREATE2 prediction).
- Deploy one vault per token deterministically (`LibClone.deployDeterministicERC1967BeaconProxy(beacon, bytes32(uint256(uint160(token))))`)
  and initialize it in the same call. Gate with `onlyHub` or a squatter can pre-deploy the
  deterministic address and make the real launch revert.
- `p.quoteToken` is raw (`address(0)` = native; no WBNB normalization). The examples pass WETH to
  the vault for native and compare `quoteToken == weth` (`[EX]` `src/vault/SplitVaultFactory.sol`).
- Factory is immutable; vaults sit behind a solady `UpgradeableBeacon` owned by the factory;
  `upgradeVaultImplementation` is Guardian-only and there is no other upgrade path (no owner,
  proxy admin, upgrader role, multisig, deployer EOA). Give the implementation a `version()`.
- If the vault depends on the reserve: check `d.target == VAULT`, `d.amount` exactly as expected,
  `p.poolToken + d.amount == p.totalSupply` (`[EX]` `src/vault/StakeMineVaultFactory.sol`).

Vault:
- Initializers disabled in the constructor; re-check invariants in `initialize`.
- Revenue by balance delta: keep `accountedQuote`; new revenue = `balance - accountedQuote`;
  **every outflow decrements the baseline**. Native revenue arrives by value transfer into
  `receive()`; ERC-20 revenue arrives by plain `transfer` followed by a zero-value, empty-calldata
  "ping" into `receive()` that may fire spuriously. `receive()` must be light, idempotent and must
  not revert (heavy work makes the tax dispatch fail). Add a permissionless `sync()`.
  (`[EX]` README "Quote Revenue"; `src/vault/SplitVault.sol`, `src/vault/StakeMineVault.sol` `_syncRevenue`/`_spendBaseline`.)
- If it takes the reserve: implement `IStrategy.initializeDistribution`, `onlyHub`, once,
  `token == taxToken`, pull exactly `amount` with `transferFrom` (the Portal reverts
  `AllowanceNotFullyConsumed` if allowance is left), check the balance delta, emit
  `FlapDistributionInitialized`, then deposit into the Token Dock via `_getTokenDockRouter()`.
  The reserve sits in the OpenTokenDock until Flap whitelists `(vault, token)`, then the router
  moves it to the VerifiedTokenDock by itself. Withdrawals are never blocked. Do not dock until
  both docks are excluded from dividends (`[EX]` `src/flap/DirectLaunchVaultBase.sol` Token Dock rules).
- Every permissioned function must also accept the Guardian, and no one but the Guardian may
  remove the Guardian's access (with OZ AccessControl, override `revokeRole`) `[DOC-BC]` §1.1,
  `[DOC-VSPEC]` "The Flap Guardian".
- `description()` names every fee, every commission and every party that receives revenue or
  reserved tokens, with current figures; `vaultUISchema()` lists every user/keeper method and its
  ERC-20 approvals.

### 6.3 UI schema structs (`[EX]` `src/flap/IVaultSchemas.sol`)

```solidity
struct FieldDescriptor { string name; string fieldType; string description; uint8 decimals; }
// fieldType: "string"|"address"|"uint16"|"uint256"|"uint128"|"bool"|"bytes"|"bytes32"|"time"|"msg.value"
struct VaultDataSchema { string description; FieldDescriptor[] fields; bool isArray; }
struct LauncherDataSchema { string description; FieldDescriptor[] fields; bool isArray; }
struct ApproveAction { string tokenType; string amountFieldName; }   // known tokenType: "taxToken", "lpToken" only
struct VaultMethodSchema { string name; string description; FieldDescriptor[] inputs; FieldDescriptor[] outputs;
                           ApproveAction[] approvals; bool isInputArray; bool isOutputArray; bool isWriteMethod; }
struct VaultUISchema { string vaultType; string description; VaultMethodSchema[] methods; }
struct FactoryPolicy { string target; string operator; bytes value; string description; } // operator in eq,neq,gt,gte,lt,lte,in,notIn
```

### 6.4 Vault commission guidance

`[DOC-BC]` §1.3: a vault may keep a commission on its revenue if `description()` states it.
The recommended rate makes the commission about 0.06% of volume: 6% of vault revenue at ≤1% tax,
`revenue * 6 / taxRateBps` above. "A different formula is possible, but the audit will ask you to
justify it." That page is for bonding-curve vaults; UNVERIFIED that the same guidance is applied to
Pool Launch vaults, but expect the same question.

---

## 7. Flap Trigger Service (scheduled callbacks)

`[DOC-TRIG]`, values confirmed `[CHAIN]` on both chains: `getFee()` = 0.0002 BNB,
`getMaxCallbackGas()` = 2,000,000.

```solidity
interface IFlapTriggerService {
    function requestTrigger(uint64 executeAfter) external payable returns (uint256 requestId); // msg.value >= getFee(); 0 = asap
    function retryTrigger(uint256 requestId) external;      // anyone, for FAILED requests; forwards all gas
    function getFee() external view returns (uint256);
    function getMaxCallbackGas() external view returns (uint256);
    function getRequest(uint256 requestId) external view returns (TriggerRequest memory);
    function isRequestReady(uint256 requestId) external view returns (bool);
}
interface ITriggerReceiver { function trigger(uint256 requestId) external; } // must check msg.sender == service
```

It is not a cron that calls arbitrary functions. It calls back `trigger(requestId)` on the
contract that requested and paid. A recurring keeper means the contract re-requests inside its
callback (paying 0.0002 BNB each time, from its own BNB). `executeAfter` is a lower bound only;
callbacks over the gas limit become `FAILED` and can be retried by anyone. Overpayment is not
refunded; always read `getFee()`.

Consequence for MORE: `rebalance`, `accrue` and the cushion cycle can stay permissionless, and a
MORE contract can additionally schedule itself through the Trigger Service, with each callback
bounded to 2M gas. The live testnet vault `0xa0670774…7250` already describes itself as paying
"its live native fee" to the Trigger (`[CHAIN]` `description()`).

## 8. FlapVaultEx (optional swap executor)

`[DOC-VEX]`: async intent swaps for vaults. `requestSwap(inputToken, outputToken, inputAmount)`
custodies the input; an off-chain executor settles via `fulfillSwap` with an on-chain minimum and
calls `onFlapVaultExSettled(requestId, status, outputToken, netOutput)` (200,000 gas, must not
revert or settlement reverts). Fee 0.5%, also charged on refunds. No deadline. Fee-on-transfer and
rebasing tokens are rejected. **Testnet settles at fixed mock prices and supports only WBNB and the
testnet "USD" token**, so a testnet bStock cannot be swapped through it. Candidate for converting
tax revenue to bStock on mainnet; UNVERIFIED that NVDAB (which has a `uiMultiplier`) is accepted.

---

## 9. UI constraints that reach the contracts

From `[DOC-BUILD]` §2, `[TPL-LR]`, `[TPL-WALLET]`, `[DOC-APPS]`:

- Pages: Launcher config `/create/launcher`, Launcher page `/launcher/{launcher}`, tax info
  `/bnb/{token}/taxinfo` (`/bnb-testnet/` on testnet), Mini App `/apps/{slug}/…`. There is no
  default Launcher page: a project must ship a `Launcher` component, or a small one that redirects
  to the Mini App. The home list `/board?tab=launch-pages` is built from the description JSON.
- **Launcher page actions** (`launcher-detail/v1`, `launcher-config-preview/v1`): at most 8
  **zero-argument** methods on the Launcher, each declared `payable` or `nonpayable`; reads are at
  most 8 (16 with transactions) **zero-argument** getters returning one `address`, `bool` or
  `uint256`; an `account: true` read takes exactly one `address` (the connected wallet).
  So "escrow X bStock" (needs an amount and an ERC-20 approve) cannot run on the Launcher page;
  it must run in the Mini App. Expose an `expectedToken()`-style getter so the Launcher page can
  redirect to `/apps/<slug>/…/<token>`.
- **Mini App wallet policy**: every callable contract is declared with exact function signatures;
  payable calls need a `maxValueWei`; ERC-20 approvals need fixed `approvalSpenders` and a
  `maxApprovalWei` (no unlimited approvals). Per-market contracts are reached through a
  **resolver**: a reviewed `view`/`pure` function on a fixed root contract with a single `address`
  output (for example `function vaultOf(address token) view returns (address)`). The returned
  target must have code. Our factory/registry must expose such resolvers for every per-market
  contract the UI writes to (launcher, vault, pool, stability pool, sUSD, xSTOCK).
- Copy: `en`, `zh` (and `ko` keys for launcher packages); no `window.location`, `new URL()`,
  `<style>` tags or undeclared endpoints.

---

## 10. Fork-test patterns from the example (`[EX]` `test/`)

- **Layout**: one abstract scenario contract per example (`<Example>.fork.t.sol`) plus two thin
  subclasses `<Example>.BSC.fork.t.sol` and `<Example>.BSCTest.fork.t.sol` that return
  `ForkAddresses.bsc()` / `bscTest()`. Each test skips (`vm.skip(true)`) when its RPC env var
  (`BSC_RPC_URL`, `BSC_TESTNET_RPC_URL`) is unset. Run with
  `forge test --match-path "test/**/*.fork.t.sol"`.
- **Config** `[EX]` `foundry.toml`: `solc 0.8.26`, `evm_version = "cancun"`, optimizer 99,999 runs.
  Remappings: `forge-std/`, `@openzeppelin/` (contracts), `@openzeppelin-contracts-upgradeable/`,
  `solady/`. Libraries are git submodules (forge-std, OZ, OZ-upgradeable, solady).
- **setUp** (`test/ForkBase.sol`): `vm.createSelectFork(rpc)`; assert `block.chainid`; assert the
  table's Hub and Guardian equal `LaunchVaultAddresses.hub()/guardian()`; read
  `admin = ProxyAdmin(0x0000Ed58…0000).owner()`; require Portal `version() >= v1.1.2`; fund plain
  test accounts `address(uint160(0xC0DE0001…))` (not `makeAddr`: a hashed address once collided
  with a mainnet account carrying EIP-7702 code); `vm.prank(admin); portal.setCreationPaused(true)`
  so both chains start paused.
- **Stand in for Flap**: `portal.setLauncherFactoryMultiplier(factory, 10_000, true)` and
  `portal.setVaultFactoryMultiplier(factory, 10_000, true)` from `admin`; `setCreationPaused(false)`
  for a direct launch.
- **Salt mining**: loop `salt = keccak256(seed, i)` computed in scratch space (an `abi.encode` per
  try runs out of gas) until
  `uint16(uint160(ClonesUpgradeable.predictDeterministicAddress(TOKEN_IMPL, salt, PORTAL))) == 0x7777`.
- **Generating tax**: `vm.warp(+601)`, buy on the V2 router with
  `swapExactETHForTokensSupportingFeeOnTransferTokens`, then sell 30% and rebuy until the processor
  shows a non-zero `feeQuoteBalance`/`marketQuoteBalance`/`pendingDividendQuoteTokenBalance`/
  `lpQuoteBalance`, then call `ITaxProcessor(token.taxProcessor()).dispatch()`.
- **Events**: `FlapDirectLaunched(address,uint8,address,bytes32,bytes)` (decode `creator` to check
  the creator extension), `FlapNewLauncherCreated(address,address,address,string)` (the fourth
  field must equal the Launcher's `description()`).
- **Minimum suite before audit** `[EX]` README "Testing Before Audit": Hub creates the vault at
  the expected address; non-Hub `newVault` reverts `NotHub`; bad `vaultData`/quote/kind revert
  before deploying; native revenue credited; ERC-20 revenue plus a spurious second ping credited
  once; every outflow decrements the baseline; core actions and their gates; Guardian-only upgrade
  with state surviving; `initializeDistribution` Hub-only and exact. Use `vm.startPrank`/`vm.stopPrank`.
- **Description test without a chain** (`test/LauncherDescription.t.sol`): a `StubPortal` with
  `SALT_LOCK_FEE()`/`lockSalt` lets a cloned Launcher initialize so its JSON can be checked against
  the 4,096-byte limit and escaping rules.
- The public RPCs rate-limit and prune; `[EX]` `.env.example` recommends a provider key.
  `bsc-rpc.publicnode.com` refused `eth_getLogs` from block 0 ("archive requests require a
  personal token") and the testnet node limits `eth_getLogs` to 50,000 blocks `[CHAIN]`.

Our own probe (`[FORK]`) used the same pattern plus direct `launchTaxTokenV2` calls through a
low-level `call` so the revert data could be logged. It is how the tax-rate, duration, supply,
quote, floor and commission facts above were measured.

---

## 11. Flap's process (from the Flap team, cross-checked with docs)

0. A Launcher Factory is mandatory; a Vault Factory is optional; vault-only projects are not accepted.
1. Pre-audit: send source and fork tests; fix known issues first.
2. Payment 600 USDT on BSC mainnet (`[DOC-BC]` §1.4 describes `VaultPortal.payAudit(orderId)` for
   bonding-curve factories; UNVERIFIED that Pool Launch uses the same entry).
3. Mechanism review: how liquidity is raised, the pool share, the vault, the tax split; the floor
   multiplier is agreed here (`[DOC-MECH]` Getting access).
4. Code audit: mark each finding TP / FP / By Design with reasons.
5. Deploy and enable: post factory addresses and `standard-input.json`; must be identical to the
   audited code. Factories are immutable; a change means a new factory and a new audit
   (`[DOC-BUILD]` §1.3).
6. UI from the templates (§9).
7. Launch: book the first launch 1 h ahead; the auditor binds the UI and adds the Low Risk badge.

---

## 12. What the MORE design must change or decide to fit

Each item states the fact, its source, and the consequence. Items marked "config" should become
constructor or launcher parameters so the design works whichever way Flap answers.

1. **Commission is paid from our side of the tax, not from Flap's fee.** `[FORK]` measured
   fee 10% / commission 5.4% / slots 84.6% at 1% tax. Setting `commissionReceiver = MORE treasury`
   therefore moves 6% of the post-fee tax from the market vault to MORE. Decide whether that 6% is
   part of MORE's 10% tax share (then the vault's internal split must use the remainder it really
   receives) or additional. The vault must read what arrives (balance delta), never assume a share.
   Answers the open question "6% of tax or of Flap's fee": it is `commissionBps` of
   `tax × (1 − feeRate)`. Disclose it in `description()`.
2. **Tax minimum and maximum.** `max(buy, sell)` must be in [100, 1000] bps; one side may be 0.
   "Never 0" therefore needs our own check that **both** sides are ≥ 100 bps. Protocol fee share
   drops at higher tax (table in §4.1), commission share drops too.
3. **The tax ends at `taxDuration`.** After `launch + taxDuration` the token becomes `TaxFree`
   forever. Launch with the largest accepted value (`type(uint32).max`, accepted on both chains
   `[FORK]`, ≈136 years). Treat the accepted range as config; UNVERIFIED that Flap keeps it open.
4. **Taxed transfers are only pool trades.** Vault mint/redeem transfers of NVDA2X (inventory out,
   NVDA2X back in) are not taxed, so the 0.3% + 0.1% mint/redeem fee is our only charge on that
   path. During the anti-farmer window every registered pool is taxed; afterwards only `mainPool`.
   Use `antiFarmerDuration = 0` or a short value; it only has to be ≤ `taxDuration`.
5. **Tax liquidation sells NVDA2X into its own pool on every sell**, in bounded rounds. This pushes
   the pool below NAV; vault arbitrage (buy in pool, redeem at NAV) corrects it. Model this in the
   peg/arbitrage analysis. Revenue reaches the vault only after `dispatch()` (permissionless) —
   add it to the keeper cycle.
6. **NVDAB is not an enabled quote on mainnet.** `[FORK]` reverts `LaunchQuotePairNotEnabled`.
   Mainnet quotes today: native BNB, USDT, USD1. Testnet quotes: native BNB and the mintable
   testnet "USD" (so testnet is not native-only). Make the NVDA2X pool quote a launcher parameter
   (native / USD stable / bStock if Flap enables it), and make `isQuoteTokenSupported` truthful
   for the chosen set. If Flap ever enables a bStock quote, its `quotePriceUsd` is a static number
   set by Flap, so the floor would drift from the real NVDAB price.
7. **Floor cost.** With the pool at NAV, the creator must seed `sqrt(750 · m · capacityUsd)` USD
   of quote (graduation at `sqrt(1500 · m · capacityUsd)`), valued at Flap's static quote price
   (BNB = $600 while the market was ≈ $450). Fix `totalSupply` so capacity covers the planned
   leverage side, and derive `poolToken = poolQuote × quotePriceMarket / NAV`. Read the floor live
   with `graduationFloorV2ForLauncher` before `open()`. The multiplier `m` comes from the audit.
8. **Inventory must be handed out inside the launch.** `totalSupply − poolToken` must go to a
   `Distribution` target in the same transaction (dust ≤ 1 token). Two options, both verified to
   work for a 99% reserve (`EXPLICIT` reproduced in `[FORK]`; `VAULT` per spec and the StakeMine
   example): `target = VAULT` (MarketVault implements `IStrategy`, Hub-only, once, exact amount)
   or `target = EXPLICIT` naming the Launcher, which then moves it to the vault. `VAULT` is cleaner:
   the Portal excludes the vault from dividends and the spec expects the reserve in the Token Dock
   (`withdraw` is never gated, so docking does not block releases). This answers the open question
   "can almost all supply go to the vault": yes, at the cost of a higher floor.
9. **`open()` order must change.** The MarketVault is created by our vault factory **inside**
   `launchTaxTokenV2` (`newVault`, before the token exists), and the inventory arrives through
   `initializeDistribution` in that same call. So `open()` cannot mint xSTOCK to the vault or
   release NVDA2X before the launch. New order, still one atomic transaction: check match and
   price → create the LeveragePool and sUSD/StabilityPool state → call `launchTaxTokenV2` (vault
   created, inventory delivered) → mint xSTOCK to the vault, release NVDA2X to the leverage side,
   mint and stake sUSD for the dollar side, back the pool's NVDA2X. Any failure reverts all.
   `newVault` may call back into the Launcher to read the matched amounts (CrowdVaultFactory
   pattern) but must never call the token.
10. **Vault factory pairing.** Our MarketVaultFactory must accept only Launchers recorded under our
    MarketLauncherFactory (`getLauncher(creator).launcherFactory`), check `vaultData` names the
    calling Launcher, require the Launcher to be mid-`open()`, and require the exact distribution
    shape. Both factories are immutable and audited; one MarketLauncherFactory serves every
    whitelisted bStock.
11. **Native value and escrow.** On a native quote the Launcher must send exactly
    `poolQuote + creatorBuyQuote` (set `creatorBuyQuote = 0`), so it must hold the creator's BNB
    from creation time (`newLauncher` is payable and forwards `msg.value`; it also funds the salt
    lock, `SALT_LOCK_FEE()` = 0.005 BNB today). Keep the creator's BNB separate from bStock escrow
    and refundable if the window fails.
12. **Guardian rights everywhere.** Every permissioned function (MORE multisig pause of new mints,
    the 24 h timelocked parameter setters, the bStock whitelist add/remove) must also accept the
    Guardian, and nobody may revoke the Guardian. Upgrades of launchers and vaults go only through
    Guardian-held beacons; MORE keeps no upgrade path. The design already gives whitelist changes
    to the Guardian; extend the same rule to every role. Note the testnet Guardian address has no
    code; tests must prank it.
13. **Keeper.** Keep `rebalance`, `accrue`, cushion cycle and `dispatch` permissionless. Optionally
    let a contract self-schedule through the Trigger Service (0.0002 BNB per call, ≤ 2M gas per
    callback, re-request inside the callback). It cannot call our functions directly on a schedule.
14. **Tax → bStock conversion.** On a native or USD quote the vault holds BNB/USD. Either swap on
    PancakeSwap in oracle-bounded chunks (our design) or use FlapVaultEx on mainnet (0.5% fee, async,
    200k-gas callback). FlapVaultEx cannot serve a testnet bStock (mock prices, WBNB and USD only).
15. **`receive()` stays light.** All splitting (10/70/20), conversion and staking happen in a
    separate permissionless function; `receive()` only books the balance delta.
16. **Vault commission scrutiny.** MORE's 10% tax share plus the 6% Flap-level commission will be
    compared with Flap's "about 0.06% of volume" vault-commission guidance; prepare the
    justification for the mechanism review.
17. **UI-driven contract surface.** Add resolver views (`vaultOf(token)`, `launcherOf(token)`,
    `marketOf(...)`, single address output) on a fixed root for the Mini App wallet policy; add an
    `expectedToken()` (or similar) zero-arg getter on the Launcher for redirects; make Launcher
    actions that the Launcher page may call zero-argument (for example `open()`, `refund()`,
    `withdrawEscrow()`); keep amount-taking escrow functions for the Mini App. The generic
    `ApproveAction` only knows `taxToken`/`lpToken`, so approvals of bStock or sUSD need the custom
    Vault UI.
18. **Description and disclosures.** Launcher `description()` JSON ≤ 4 KB with `quoteToken`,
    `targetRaise` (18-dec) and `poolTokenRatio` (1e18 = 100%). Vault `description()` must list the
    protocol fee, commission receiver and rate, MORE treasury share, staker share, cushion share and
    mint/redeem fees with live numbers.
19. **NVDAB units.** NVDAB exposes `uiMultiplier()` (1.0019e18). Confirm with Atlas/BTech whether the
    feed prices raw units and whether balances ever change without transfers; until then treat it as
    a risk (FlapVaultEx rejects rebasing tokens).
20. **Do not rely on testnet being open.** Testnet `featureFlags()` = 0 lets anyone launch without a
    Launcher today; mainnet is paused and only an enabled MarketLauncherFactory gets through. Fork
    tests should start paused, as the example does.

## 13. Open questions still for Flap

| Question | What we know now |
|---|---|
| Can a launcher factory use a bStock as the quote? | Not today: NVDAB pair disabled on mainnet. Needs Flap to call the quote config setter with a static USD price. |
| Can almost all supply go to the vault as inventory? | Protocol allows it (99% verified); floor rises as 1/poolShare. Flap's mechanism review may still object. |
| Is the 6% commission of tax or of Flap's fee? | Of the post-protocol-fee remainder, taken from the slots (`[FORK]`). |
| May the vault call MORE contracts? | No protocol restriction found; `receive()` must stay light; `newVault` must not call the token. Audit question. |
| `taxDuration` bounds | 0 … `type(uint32).max` accepted on both chains at the fork blocks; settings can change. |
| Floor multiplier for MORE's factories | Agreed during the audit. |
| Exact `feeRate` formula | Observed points only (§4.1). |
| Does Pool Launch use the same audit payment entry (`payAudit`) | UNVERIFIED. |
