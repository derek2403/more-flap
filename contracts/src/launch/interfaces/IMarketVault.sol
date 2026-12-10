// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolState, Band, FeeSchedule} from "../../core/MoreTypes.sol";

/// @notice MarketVault settings, set once by the vault factory (SPEC-FLAP §7.2).
struct VaultInit {
    address taxToken; // market token (predicted address at this point)
    address launcher;
    address stock;
    address quoteToken; // raw: address(0) = native
    address wbnb;
    address pool;
    address stabilityPool;
    address dollarToken;
    address leverageToken;
    address registry;
    address riskConfig;
    address treasury;
    address flapConfig;
    address router; // MarketRouter (allowed to call pairExitFor)
    bool dockInventory;
    uint256 totalSupply;
    uint256 reserve; // totalSupply - poolToken
    uint256 userX; // released to the launcher in initializeDistribution
    uint16 taxBps;
    address commissionReceiver;
    uint16 taxMoreBps;
    uint16 taxStakerBps;
    uint16 taxCushionBps;
}

/// @notice MarketVault live accounting (SPEC-FLAP §7.2).
struct VaultState {
    uint256 inventory;
    bool distributionInitialized;
    uint256 accountedQuote;
    uint256 unsplitQuote;
    uint256 pendingMoreQuote;
    uint256 pendingStakerQuote;
    uint256 pendingCushionQuote;
    uint256 pendingStakerStock;
    uint256 pendingCushionStock;
    uint64 lastConvertTime;
    uint64 lastConvertSuccess;
    uint256 totalRevenue;
    uint256 totalToMore;
    uint256 totalStakerSusd;
    uint256 totalStakerQuote;
    uint256 totalCushionSusd;
    uint256 totalCovered;
}

/// @notice What one `cycle()` did.
struct CycleReport {
    uint256 booked;
    uint256 split;
    uint256 paidMore;
    uint256 quoteIn;
    uint256 stockOut;
    uint256 stakerQuotePaid;
    uint256 stakerSusd;
    uint256 cushionSusd;
    uint256 covered;
    uint16 skippedMask; // bit i set = step i skipped
}

/// @notice Market overview for the Vault UI (SPEC-FLAP §7.8). `band` is the creation band; `state.effBand` the
///         effective one; the tax split is the effective split now.
struct VaultMarketInfo {
    PoolState state;
    Band band;
    FeeSchedule fees;
    uint16 taxMoreBps;
    uint16 taxStakerBps;
    uint16 taxCushionBps;
    uint256 circulating;
    uint256 inventory;
    uint256 navAtExhaustion;
    uint256 cushionStaked;
    uint256 cushionPendingStock;
    uint256 priceAge;
    bool mintOpen;
    bool redeemOpen;
    bool mintsPaused; // MORE's mint pause for this market (review fix: the Vault UI gates sUSD deposits on it)
}

/// @notice One account's position in the market (SPEC-FLAP §7.8).
struct VaultAccountInfo {
    uint256 tokenBalance;
    uint256 staked;
    uint256 liquidDollar;
    uint256 pendingStock;
    uint256 pendingReward;
    uint256 pendingExtra;
    bool operatorBlocked;
    uint256 valueUsd;
}

/// @notice MarketVault surface used by the factory and the MarketRouter.
interface IMarketVault {
    /// @notice One-time setup by the vault factory.
    function initialize(VaultInit calldata v) external;

    /// @notice The market token.
    function taxToken() external view returns (address);

    /// @notice The bStock.
    function stock() external view returns (address);

    /// @notice Mints market tokens 1:1 with xSTOCK against bStock of the caller.
    function depositLeverage(uint256 stockIn, uint256 minOut) external returns (uint256 tokenOut);

    /// @notice Redeems market tokens of the caller for bStock.
    function redeemLeverage(uint256 tokenIn, uint256 minStockOut) external returns (uint256 stockOut);

    /// @notice Mints sUSD with the caller's bStock and stakes it for `account`.
    function depositDollarFor(address account, uint256 stockIn, uint256 minSOut) external returns (uint256 sOut);

    /// @notice Pair exit for `account` with market tokens from the caller. Router only.
    function pairExitFor(address account, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
        external
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);
}
