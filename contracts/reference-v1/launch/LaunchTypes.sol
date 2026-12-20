// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier} from "../core/MoreTypes.sol";

// =========================================================================
// Sides, budget kinds and constants (SPEC-FLAP §2.1, §2.2)
// =========================================================================

uint8 constant SIDE_LEVERAGE = 0;
uint8 constant SIDE_DOLLAR = 1;
uint8 constant BUDGET_BACKING = 0;
uint8 constant BUDGET_FEE = 1;
uint8 constant BUDGET_QUOTE = 2;

uint16 constant MIN_TAX_BPS = 100;
uint256 constant MIN_WINDOW = 4 hours;
uint256 constant MAX_WINDOW = 14 days;
uint256 constant OPEN_WINDOW = 4 days;
uint256 constant MIN_ESCROW = 1e15;
uint256 constant MIN_CAPACITY_USD = 1000e18;
uint256 constant MIN_SUPPLY = 100e18;
uint256 constant MAX_SUPPLY = 1e33;
uint256 constant NAV_MIN = 1e16;
uint256 constant NAV_MAX = 1e22;
uint16 constant OPEN_FLOOR_HEADROOM_BPS = 200;
uint16 constant CREATE_HEADROOM_BPS = 1000;
uint256 constant MIN_CHUNK_USD = 1e18;
uint256 constant NO_ROUTE_FALLBACK = 7 days;
/// @dev Flap's creation floor constant: $750 x multiplier x totalSupply / poolToken.
uint256 constant FLOOR_USD = 750e18;
/// @dev The core's smallest seed (LeveragePool MIN_SEED_USD).
uint256 constant MIN_SEED_USD = 10e18;
/// @dev Most accounts one `settleMany` call may settle (keeps every loop bounded).
uint256 constant MAX_SETTLE_BATCH = 256;
/// @dev `openBlocker()` code: the bStock price has not held near one level for `confirmDelay` (temporary).
uint256 constant BLOCKER_PRICE_UNCONFIRMED = 5;

// =========================================================================
// Launch configuration (the ABI of Portal.newLauncher's `data`)
// =========================================================================

/// @notice The `data` of Portal.newLauncher(factory, data) is exactly abi.encode(LaunchConfig).
struct LaunchConfig {
    address stock; // whitelisted bStock
    Tier tier; // Tier.X1_5 (0) or Tier.X2 (1)
    string name; // market token name, 1..32 bytes
    string symbol; // 1..16 chars of [A-Z0-9]
    string meta; // Flap metadata CID, 1..128 bytes
    bytes32 salt; // non-zero; the predicted token address must end in 0x7777
    address quoteToken; // address(0) = native BNB, or an enabled ERC-20
    uint256 quoteBudget; // most quote the creator will put in the market token pool
    uint256 backingStock; // bStock backing the market tokens in the Flap pool
    uint256 feeStock; // bStock budget for the launch fee
    uint256 capacityUsd; // WAD, the market's value cap
    uint256 initialNav; // WAD, NAV of one market token at open
    uint16 taxBps; // buy tax = sell tax
    uint32 window; // escrow window in seconds
}

/// @notice Launcher status, as `status()` returns it (0..4).
enum LaunchStatus {
    Escrow,
    Locked,
    Ready,
    Opened,
    Failed
}

/// @notice What the vault factory reads from a launcher inside `open()` (SPEC-FLAP §2.1).
struct OpeningTerms {
    address pool;
    address stabilityPool;
    address dollarToken;
    address leverageToken;
    address stock;
    address quoteToken;
    uint256 totalSupply;
    uint256 poolToken;
    uint256 xOut;
    uint256 userX;
    uint16 taxBps;
    uint32 taxDuration;
    address commissionReceiver;
    uint16 taxMoreBps;
    uint16 taxStakerBps;
    uint16 taxCushionBps;
}

/// @notice The UIs' view of `open()` at the latest price (SPEC-FLAP §2.1).
struct OpenPreview {
    uint256 blocker;
    bool priceFresh;
    uint256 price;
    uint256 matchedLeverage;
    uint256 matchedDollar;
    uint256 backingUsed;
    uint256 poolToken;
    uint256 totalSupply;
    uint256 poolQuote;
    uint256 launchFee;
    bool meetsFloor;
    uint256 quoteUsdWad;
    uint256 floorUsdWad;
    uint16 multiplierBps;
}

/// @notice Factory settings every launcher copies at initialize (the factory's immutables).
struct LauncherSettings {
    address registry;
    address riskConfig;
    address treasury;
    address flapConfig;
    address vaultFactory;
    address tokenImpl;
    address guardian;
    uint32 taxDuration;
    uint16 minPoolShareBps;
    uint16 maxPoolShareBps;
    uint8 supplyMultiple;
    bool commissionOn;
}

// =========================================================================
// Launcher storage, shared with the LauncherInfo library (delegatecall)
// =========================================================================

/// @notice Set once in `initialize`.
struct LaunchCfg {
    address hub;
    address factory;
    address creator;
    address stock;
    address quoteToken;
    uint8 quoteDecimals;
    Tier tier;
    uint16 taxBps;
    uint16 launchFeeBps;
    uint64 createdAt;
    uint64 deadline;
    uint32 withdrawLock;
    bytes32 salt;
    uint256 capacityUsd;
    uint256 initialNav;
    uint256 priceAtCreation;
    uint256 poolTokenRatio;
    string name;
    string symbol;
    string meta;
    LauncherSettings s;
}

/// @notice Escrow totals, creator budgets and flags.
struct Book {
    uint256 leverageTotal;
    uint256 dollarTotal;
    uint256 backingStock;
    uint256 feeBudget;
    uint256 quoteBudget;
    uint256 stockAccounted;
    bool cancelled;
    bool aborted;
    bool launching;
    bool opened;
    // Reference price for `open()` (review fix, BUILD-NOTES): the first fresh bStock price seen at its current
    // level, and when it was first seen. `open()` needs a price within `maxStepBps` of it, `confirmDelay` old.
    uint64 refAt;
    uint256 refPrice;
    // Launch fee kept by `open()` because the transfer to the fee recipient failed (bStock freeze); counted in
    // `stockAccounted` until `payLaunchFee()` sends it (review fix, finding 23).
    uint256 launchFeeOwed;
}

/// @notice Written once by `open()`.
struct Opening {
    address token;
    address flapPool;
    address vault;
    address pool;
    address stabilityPool;
    address dollarToken;
    address leverageToken;
    address commissionReceiver;
    uint16 taxMoreBps;
    uint16 taxStakerBps;
    uint16 taxCushionBps;
    uint256 openPrice;
    uint256 matchedLeverage;
    uint256 matchedDollar;
    uint256 backingUsed;
    uint256 totalSupply;
    uint256 poolToken;
    uint256 poolQuote;
    uint256 xOut;
    uint256 userX;
    uint256 launchFee;
    uint256 sOut;
}

/// @notice Settlement pots after open (SPEC-FLAP §4.8). Each pot has its own weight left.
struct Pots {
    uint256 levWeight;
    uint256 levTokenLeft;
    uint256 levRefundWeight;
    uint256 levRefundLeft;
    uint256 dolWeight;
    uint256 dolRefundWeight;
    uint256 dolRefundLeft;
    uint256 creatorStockRefund;
    uint256 creatorQuoteRefund;
    bool creatorDone;
}

/// @notice Everything `open()` would do at the latest prices; `blocker == 0` means it would succeed.
struct Plan {
    uint256 blocker;
    uint8 status;
    bool priceOk;
    bool priceFresh;
    uint256 price;
    uint256 priceAge;
    uint256 maxAge;
    uint256 quoteAge;
    uint256 quoteMaxAge;
    uint256 qMkt;
    uint256 qFlap;
    bool priceConfirmed;
    uint256 confirmedAt;
    uint16 multiplierBps;
    uint256 capEff;
    uint256 supply;
    uint256 poolTokenMin;
    uint256 poolToken;
    uint256 backingUsed;
    uint256 poolQuote;
    uint256 matchedLeverage;
    uint256 lev;
    uint256 matchedDollar;
    uint256 launchFee;
    uint256 xOut;
    uint256 userX;
    bool meetsFloor;
    uint256 quoteUsdWad;
    uint256 floorUsdWad;
}

/// @notice Launcher status (SPEC-FLAP §4.3), shared by the launcher and its libraries.
/// @param c Launch configuration.
/// @param b Escrow book.
/// @return The status as uint8 (0 Escrow, 1 Locked, 2 Ready, 3 Opened, 4 Failed).
function launchStatus(LaunchCfg storage c, Book storage b) view returns (uint8) {
    if (b.opened) return uint8(LaunchStatus.Opened);
    if (b.cancelled || b.aborted) return uint8(LaunchStatus.Failed);
    uint256 t = block.timestamp;
    uint256 deadline = c.deadline;
    if (t < deadline - c.withdrawLock) return uint8(LaunchStatus.Escrow);
    if (t < deadline) return uint8(LaunchStatus.Locked);
    if (b.leverageTotal < MIN_ESCROW || b.dollarTotal < MIN_ESCROW || t > deadline + OPEN_WINDOW) {
        return uint8(LaunchStatus.Failed);
    }
    return uint8(LaunchStatus.Ready);
}

/// @notice Target leverage of a tier, WAD.
/// @param tier The tier.
/// @return T (1.5e18 or 2e18).
function tierTarget(Tier tier) pure returns (uint256) {
    return tier == Tier.X2 ? 2e18 : 1.5e18;
}
