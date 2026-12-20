// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// =========================================================================
// Bounds of the launch configuration (SPEC-V2 §4.1)
// =========================================================================

/// @dev Name length, in bytes.
uint256 constant MAX_NAME_LENGTH = 32;
/// @dev Symbol length, in characters of A-Z 0-9.
uint256 constant MAX_SYMBOL_LENGTH = 16;
/// @dev Metadata CID length, in bytes (empty is allowed).
uint256 constant MAX_META_LENGTH = 128;

uint256 constant MIN_COIN_SUPPLY = 1e24;
uint256 constant MAX_COIN_SUPPLY = 1e33;

uint16 constant MIN_POOL_BPS = 500;
uint16 constant MAX_POOL_BPS = 4499;

uint256 constant MIN_LOT_COUNT = 10;
uint256 constant MAX_LOT_COUNT = 100_000;

uint256 constant MIN_SALE_DURATION = 1 hours;
uint256 constant MAX_SALE_DURATION = 14 days;

uint16 constant MIN_COIN_TAX_BPS = 100;
uint16 constant MAX_COIN_TAX_BPS = 500;

uint256 constant MIN_REWARD_DURATION = 90 days;
uint256 constant MAX_REWARD_DURATION = 3650 days;

/// @dev The predicted token address must end in these 16 bits (Flap's rule).
uint16 constant TOKEN_SUFFIX = 0x7777;

/// @dev The single VAULT fee slot takes all of the tax: 10,000 bps.
uint16 constant VAULT_SLOT_BPS = 10_000;

/// @dev Flap's creation floor constant: $750 x multiplier x totalSupply / poolToken.
uint256 constant FLOOR_USD = 750e18;

// =========================================================================
// Timing and limits
// =========================================================================

/// @dev After the deadline of a sold-out sale, `launch()` has this long before `fail()` opens.
uint256 constant LAUNCH_GRACE = 3 days;
/// @dev Most emission one `drip()` releases: a gap longer than this leaves the rest in the reserve.
uint256 constant MAX_DRIP_PERIOD = 1 days;
/// @dev Length of the emission period `fund()` starts once the previous one has ended.
uint256 constant REFILL_PERIOD = 90 days;
/// @dev Least time between two `buyback()` calls.
uint256 constant BUYBACK_COOLDOWN = 10 minutes;
/// @dev Most markets the vault pays rewards to.
uint256 constant MAX_MARKETS = 16;
/// @dev Most the share of tax sent to MORE can be set to (bps).
uint16 constant MAX_MORE_BPS = 5000;

// =========================================================================
// Launch configuration (the ABI of Portal.newLauncher's `data`)
// =========================================================================

/// @notice The `data` of Portal.newLauncher(factory, data) is exactly abi.encode(CoinConfig).
/// @dev Wide integer types are used on purpose: Flap's schema language has no uint8 or uint32.
struct CoinConfig {
    string name; // 1..32 bytes
    string symbol; // 1..16 chars of [A-Z0-9]
    string meta; // Flap metadata CID, 0..128 bytes
    uint256 totalSupply; // 1e24 .. 1e33, 18 decimals
    uint16 poolBps; // share of supply paired with the raise in the pool, 500 .. 4,499
    uint16 presaleBps; // share of supply sold in lots; must equal poolBps
    uint256 lotCount; // 10 .. 100,000; `presaleTokens` must divide by it exactly
    uint256 lotPrice; // BNB per lot (wei), > 0; lotCount x lotPrice is the raise and the pool quote
    uint256 maxLotsPerWallet; // 0 = no limit
    uint256 saleDuration; // seconds, 1 hour .. 14 days
    uint16 taxBps; // buy tax = sell tax, 100 .. 500
    uint256 rewardDuration; // seconds the reward reserve is emitted over, 90 days .. 10 years
    bytes32 salt; // predicted token address must end in 0x7777
}

/// @notice Launcher state machine (SPEC-V2 §4.3).
enum LauncherState {
    Sale,
    Launched,
    Failed,
    Cancelled
}

// =========================================================================
// Views of the launcher
// =========================================================================

/// @notice Result of `ICoinLauncher.saleInfo()`.
struct SaleInfo {
    LauncherState state;
    uint256 lotsSold;
    uint256 lotCount;
    uint256 lotPrice;
    uint256 maxLotsPerWallet;
    uint256 deadline; // end of the sale
    uint256 launchDeadline; // deadline + LAUNCH_GRACE: after it a sold-out sale can be failed
    uint256 tokensPerLot;
    uint256 raise; // lotCount x lotPrice
    address coin; // zero until launched
    bool launchable; // whether `launch()` would pass now
}

/// @notice Result of `ICoinLauncher.accountInfo(account)`.
struct AccountInfo {
    uint256 lots;
    bool claimed; // the coin has been paid out
    uint256 claimable; // coin `claim()` would send now (0 before launch or once claimed)
    uint256 refundable; // BNB `refund()` would send now (0 unless Failed or Cancelled, or once refunded)
}

/// @notice What the vault factory reads from a launcher that is inside `launch()`.
struct LaunchTerms {
    address token; // the predicted coin address
    address vault; // the predicted vault address
    uint256 totalSupply;
    uint256 poolToken;
    uint256 presaleTokens;
    uint256 reserveTokens; // totalSupply - poolToken - presaleTokens, the Distribution amount minus presaleTokens
    uint256 rewardDuration;
    uint16 taxBps;
}

// =========================================================================
// Vault
// =========================================================================

/// @notice Passed by the vault factory to `ICoinVault.initialize` in the same call that deploys the proxy.
struct CoinVaultInit {
    address token; // the coin
    address launcher; // receives `presaleTokens` in `initializeDistribution`
    uint256 presaleTokens;
    uint256 reserveTokens; // gross before vesting: Distribution.amount - presaleTokens
    uint256 rewardDuration;
}

/// @notice Result of `ICoinVault.rewardInfo()`.
struct RewardInfo {
    uint256 reserve; // coin still held for emission
    uint256 rate; // coin per second
    uint256 start; // 0 until the first non-empty `setMarkets`
    uint256 end;
    uint256 lastDrip;
    address[] markets;
    uint16[] weightsBps;
    uint256 releasable; // what `drip()` would release now
}

/// @notice Result of `ICoinVault.taxInfo()`.
struct TaxInfo {
    uint256 bnbReceived; // booked so far
    uint256 sentToMore;
    uint256 parked; // owed to MORE, transfer failed, retried on the next `cycle()`
    uint256 buybackBudget;
    uint256 bnbSpentOnBuybacks;
    uint256 coinBought;
    uint16 moreBps;
    uint256 maxBuybackWei;
    uint256 lastBuyback; // timestamp, 0 if none
}
