// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @dev 18-decimal fixed point unit used for every USD amount, price and leverage value.
uint256 constant WAD = 1e18;
/// @dev Basis points denominator.
uint256 constant BPS = 10_000;
/// @dev Funding year (SPEC-CORE §3.5).
uint256 constant YEAR = 365 days;

/// @notice Leverage tier of a market (SPEC-CORE §1.3).
enum Tier {
    X1_5,
    X2,
    Range
}

/// @notice Leverage zone relative to the effective band.
enum Zone {
    InBand,
    Sell,
    Buy
}

/// @notice Leverage band, WAD.
struct Band {
    uint64 buy;
    uint64 target;
    uint64 sell;
}

/// @notice Funding curve points, WAD per year.
struct FundingCurve {
    uint64 atBuy;
    uint64 atTarget;
    uint64 atSell;
}

/// @notice Arguments of `LeveragePool.initialize`.
struct PoolInit {
    address registry;
    address riskConfig;
    address treasury;
    address stock;
    address dollarToken;
    address leverageToken;
    address stabilityPool;
    address reserveAsset;
    Tier tier;
    uint256 initialNav;
    uint256 capacityUsd;
    bool leverageOpen;
    address binder;
    uint256 marketIndex;
    Band openingBand;
}

/// @notice Snapshot of a pool for UIs and quotes (SPEC-CORE §3.3).
struct PoolState {
    uint256 price;
    uint256 priceUpdatedAt;
    uint256 collateral;
    uint256 reserveBalance;
    uint256 dollarSupply;
    uint256 leverageSupply;
    uint256 valueUsd;
    int256 equityUsd;
    uint256 nav;
    uint256 leverage;
    uint256 backing;
    uint256 fundingRate;
    Zone zone;
    Band effBand;
    bool mintPriceFresh;
    bool redeemPriceFresh;
    bool priceJumpPending;
}

/// @notice Arguments of `MarketRegistry.createMarket` (SPEC-CORE §6.2).
struct MarketParams {
    address stock;
    Tier tier;
    uint256 initialNav;
    uint256 capacityUsd;
    bool leverageOpen;
    string label;
    bytes32 salt;
    address extraRewardToken;
}

/// @notice The four contracts of one market.
struct MarketAddresses {
    address pool;
    address stabilityPool;
    address dollarToken;
    address leverageToken;
}

/// @notice Registry index entry of one market.
struct MarketInfo {
    MarketAddresses addrs;
    address stock;
    Tier tier;
    address creator;
    uint64 createdAt;
    string label;
}

/// @notice Per-stock settings held by `RiskConfig` (SPEC-CORE §7.2).
struct StockConfig {
    address feed;
    uint8 feedDecimals;
    bool uiScaled;
    bool listed;
    uint32 mintMaxAge;
    uint32 redeemMaxAge;
    uint16 maxStepBps;
    uint32 stepWindow;
    uint32 confirmDelay;
    uint16 staleSpreadPerHourBps;
    uint16 maxStaleSpreadBps;
    uint64 ceilingTarget;
    uint64 ceilingFrom;
    uint64 ceilingSetAt;
    uint16 spDiscountBps;
    uint32 spWithdrawDelay;
    uint16 maxSlippageBps;
    uint32 dexCooldown;
    address reserveAsset;
    uint8 dexKind;
    address dexRouter;
    address dexMid;
    uint24 dexFee1;
    uint24 dexFee2;
    uint128 maxMarketValueUsd;
    uint128 maxDexChunkUsd;
}

/// @notice Shared fee schedule held by `Treasury` (SPEC-CORE §8.2).
struct FeeSchedule {
    uint16 mintStakerBps;
    uint16 mintTreasuryBps;
    uint16 redeemStakerBps;
    uint16 redeemTreasuryBps;
    /// @dev sUSD mint fee, kept in the pool (accrues to xSTOCK holders); bounds stale-price mints (review finding 20).
    uint16 dollarMintFeeBps;
    uint16 dollarRedeemFeeBps;
    uint16 fundingTreasuryBps;
    uint16 launchFeeBps;
    uint16 taxMoreBps;
    uint16 taxStakerBps;
    uint16 taxCushionBps;
    uint64 fundingAtBuy;
    uint64 fundingAtTarget;
    uint64 fundingAtSell;
}
