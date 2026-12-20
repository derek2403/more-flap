// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier, Zone, Band, PoolInit, PoolState} from "../core/MoreTypes.sol";

/// @notice Per-market LeveragePool (SPEC-CORE §3).
interface ILeveragePool {
    // ---- events (SPEC-CORE §3.9) ----
    event Bound(address leverageMinter, address operator);
    event Seeded(
        address indexed binder,
        uint256 leverageStock,
        uint256 dollarStock,
        uint256 price,
        uint256 xOut,
        uint256 sOut,
        address xTo,
        address sTo
    );
    event DollarMinted(
        address indexed payer, address indexed to, uint256 stockIn, uint256 sOut, uint256 price, bool staked
    );
    event DollarRedeemed(
        address indexed account, address indexed to, uint256 sIn, uint256 stockOut, uint256 reserveOut, uint256 price
    );
    event DollarRetired(address indexed account, uint256 amount);
    event LeverageMinted(
        address indexed caller, address indexed to, uint256 stockIn, uint256 fee, uint256 xOut, uint256 price
    );
    event LeverageRedeemed(
        address indexed caller,
        address indexed to,
        uint256 xIn,
        uint256 grossUsd,
        uint256 deleverDebt,
        uint256 spStock,
        uint256 stockOut,
        uint256 fee,
        uint256 price
    );
    event PairRedeemed(
        address indexed caller,
        address indexed dollarFrom,
        address indexed to,
        uint256 xIn,
        uint256 sIn,
        uint256 stockOut,
        uint256 reserveOut,
        uint256 fee
    );
    event Rebalanced(
        Zone zone,
        uint256 price,
        uint256 spDebtBurned,
        uint256 spStock,
        uint256 dexAmountIn,
        uint256 dexAmountOut,
        uint256 levBefore,
        uint256 levAfter
    );
    event FundingAccrued(uint256 dt, uint256 rate, uint256 amount, uint256 toStakers, uint256 toTreasury);
    event FundingRateUpdated(uint256 leverage, uint256 rate);
    event FeesPaid(uint256 stakerStock, uint256 treasuryStock);
    event OperatorBlocked(address indexed account, bool blocked);
    event CollateralDonated(address indexed from, uint256 stockIn);
    event PriceJumpSeen(uint256 lastGoodPrice, uint256 jumpPrice, uint256 lastMultiplier, uint256 multiplier);
    event PriceAccepted(uint256 price, uint256 multiplier);
    event Settled(
        address indexed to,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    );

    // ---- errors (SPEC-CORE §3.10) ----
    error NotRegistry();
    error NotBinder();
    error AlreadyBound();
    error NotBound();
    error AlreadySeeded();
    error NotSeeded();
    error NotLeverageMinter();
    error NotOperator();
    error BadRecipient();
    error BadParam();
    error ZeroAmount();
    error ZeroAddress();
    error MintsPaused();
    error BadPrice();
    error StalePrice(uint256 age, uint256 maxAge);
    error PriceJump();
    error MarketClosed();
    error BadOpeningRatio();
    error SeedTooSmall();
    error CapacityExceeded();
    error Undercollateralized();
    error NoEquity();
    error LeverageTooHigh();
    error LeverageTooLow();
    error DeleverLiquidityShort(uint256 needed, uint256 available);
    error InsufficientStock();
    error InBand();
    error NoRebalanceRoute();
    error DexOutputLow();
    error Slippage(uint256 out, uint256 min);
    error TransferAmountMismatch();
    error MarketSettled();

    // ---- lifecycle ----
    /// @notice One-time setup by the registry.
    function initialize(PoolInit memory p) external;

    /// @notice Sets the leverage minter and the operator. Binder only, once.
    function bind(address leverageMinter_, address operator_) external;

    /// @notice Opens the market with both sides' bStock. Binder only, once.
    function seed(uint256 leverageStock, uint256 dollarStock, address xTo, address sTo)
        external
        returns (uint256 xOut, uint256 sOut);

    // ---- dollar side ----
    /// @notice Mints sUSD at the oracle price against `stockIn` bStock, less the sUSD mint fee
    ///         (`FeeSchedule.dollarMintFeeBps`, kept in the pool).
    function mintDollar(uint256 stockIn, uint256 minOut, address to) external returns (uint256 sOut);

    /// @notice Mints sUSD (sUSD mint fee withheld) and stakes it in the StabilityPool for `account`. Staking is free.
    function mintDollarAndStake(uint256 stockIn, uint256 minOut, address account) external returns (uint256 sOut);

    /// @notice Redeems the caller's sUSD for reserve first, then bStock.
    function redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut, address to)
        external
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice Redeems `account`'s sUSD and pays `account`. Operator only.
    function redeemDollarFor(address account, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        external
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice Burns the caller's sUSD with no payout.
    function retireDollar(uint256 sIn) external;

    /// @notice Adds bStock to the collateral and mints nothing.
    function donateCollateral(uint256 stockIn) external;

    // ---- leverage side ----
    /// @notice Mints xSTOCK against `stockIn` bStock (0.4% fee).
    function mintLeverage(uint256 stockIn, uint256 minXOut, address to) external returns (uint256 xOut);

    /// @notice Redeems xSTOCK for bStock, delevering through the StabilityPool when needed.
    function redeemLeverage(uint256 xIn, uint256 minStockOut, address to)
        external
        returns (uint256 stockOut, uint256 deleverDebt);

    /// @notice Redeems xSTOCK together with the matching sUSD, with no price.
    function redeemPair(uint256 xIn, address dollarFrom, uint256 minStockOut, uint256 minReserveOut, address to)
        external
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);

    // ---- keeper ----
    /// @notice Moves leverage back to target when outside the band.
    function rebalance() external returns (uint256 levBefore, uint256 levAfter);

    /// @notice Accrues funding, updates the rate and records a price observation.
    function accrue() external;

    /// @notice Records a price observation for the price-jump guard.
    function pokePrice() external;

    // ---- account ----
    /// @notice Opts the caller out of (or back into) the operator.
    function setOperatorBlocked(bool blocked) external;

    // ---- views ----
    /// @notice Snapshot of the market at the latest readable price.
    function state() external view returns (PoolState memory);

    /// @notice Effective band (creation band shifted down by the ceiling).
    function effectiveBand() external view returns (Band memory);

    /// @notice True when `op` may act for `account`.
    function isOperatorFor(address op, address account) external view returns (bool);

    /// @notice min(capacityUsd, RiskConfig.maxMarketValueUsd).
    function mintCap() external view returns (uint256);

    /// @notice The registry that created the market.
    function registry() external view returns (address);
    /// @notice Shared RiskConfig.
    function riskConfig() external view returns (address);
    /// @notice Shared Treasury.
    function treasury() external view returns (address);
    /// @notice The bStock.
    function stock() external view returns (address);
    /// @notice The market sUSD.
    function dollarToken() external view returns (address);
    /// @notice The market xSTOCK.
    function leverageToken() external view returns (address);
    /// @notice The market StabilityPool.
    function stabilityPool() external view returns (address);
    /// @notice Reserve stablecoin, 0 if none.
    function reserveAsset() external view returns (address);
    /// @notice 10**(18 - reserve decimals).
    function reserveScale() external view returns (uint256);
    /// @notice Leverage tier.
    function tier() external view returns (Tier);
    /// @notice xSTOCK NAV at open, WAD.
    function initialNav() external view returns (uint256);
    /// @notice The market value cap, WAD.
    function capacityUsd() external view returns (uint256);
    /// @notice True when anyone may mint and redeem xSTOCK.
    function leverageOpen() external view returns (bool);
    /// @notice Index in the registry.
    function marketIndex() external view returns (uint256);
    /// @notice Account allowed to bind and seed; 0 after seed.
    function binder() external view returns (address);
    /// @notice Only xSTOCK minter when not leverageOpen.
    function leverageMinter() external view returns (address);
    /// @notice Operator acting for accounts that did not block it.
    function operator() external view returns (address);
    /// @notice True after bind.
    function bound() external view returns (bool);
    /// @notice True after seed.
    function seeded() external view returns (bool);
    /// @notice bStock held for the market (C).
    function collateral() external view returns (uint256);
    /// @notice Reserve held for the market (U, token units).
    function reserveBalance() external view returns (uint256);
    /// @notice True once the registry settled the market; every state-changing function then reverts.
    function settled() external view returns (bool);
    /// @notice Registry only, once: hands all collateral and reserve to `to` and records the split inputs.
    /// @param to Settlement vault that receives the assets and the `onSettle` call.
    /// @param priceOverride Price to use when non-zero; otherwise the guarded price no older than the mint age.
    function settle(address to, uint256 priceOverride) external;
    /// @notice Timestamp of the last funding accrual.
    function lastAccrual() external view returns (uint64);
    /// @notice Funding rate, WAD per year.
    function fundingRate() external view returns (uint64);
    /// @notice Timestamp of the last DEX swap.
    function lastDexTime() external view returns (uint64);
    /// @notice True when `account` opted out of the operator.
    function operatorBlocked(address account) external view returns (bool);
    /// @notice Last price accepted by the guard.
    function lastGoodPrice() external view returns (uint256);
    /// @notice uiMultiplier at the last accepted price.
    function lastMultiplier() external view returns (uint256);
    /// @notice Pending jump price.
    function jumpPrice() external view returns (uint256);
    /// @notice When the pending jump was first seen; 0 if none.
    function jumpSeenAt() external view returns (uint256);
}
