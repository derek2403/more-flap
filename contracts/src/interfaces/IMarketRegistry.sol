// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier, MarketParams, MarketAddresses, MarketInfo} from "../core/MoreTypes.sol";

/// @notice Market factory, index and mint pause (SPEC-CORE §6).
interface IMarketRegistry {
    event MarketCreated(
        uint256 indexed index,
        address indexed stock,
        address indexed creator,
        Tier tier,
        address pool,
        address stabilityPool,
        address dollarToken,
        address leverageToken,
        string label
    );
    event CreatorSet(address indexed account, bool allowed);
    event CreatorAuthoritySet(address indexed authority, bool allowed);
    event MintPauseSet(uint8 scope, address indexed target, bool paused);
    event CloserSet(address indexed closer);
    event MarketClosingSet(address indexed pool, bool closing);

    error NotCreator();
    error StockNotListed();
    error BadParam();
    error BadLabel();
    error UnknownPool();
    error TooManyAuthorities();
    error NotCloser();

    /// @notice Creates the four contracts of a market; the caller becomes the pool's binder.
    function createMarket(MarketParams calldata p) external returns (MarketAddresses memory m);

    /// @notice Factory only. Range pools pass absolute triggers in hundredths. Fixed tiers pass gaps.
    function createConfigured(
        MarketParams calldata p,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee,
        uint8 staker,
        uint8 strength,
        uint8 target
    ) external returns (MarketAddresses memory);
    function rebalanceStrength(address pool) external view returns (uint8);
    function stockRoom(address stock, address exclude) external view returns (uint256);
    function latestPool(address stock, Tier tier, address factory) external view returns (address);
    event MarketFeesSet(address indexed pool, uint8 staker, uint8 creator, uint8 platform);
    function platformFee(address pool) external view returns (uint8);
    function setPlatformFee(address pool, uint8 platform) external;
    function tradeFee(address pool, bool mint) external view returns (uint16 staker, uint16 other);
    function creatorFee(address pool) external view returns (bool configured, uint8 fee);
    function updateMarketFees(address pool, uint8 fee, uint8 staker) external;

    /// @notice Addresses `createMarket(p)` with `p.salt == salt` would use for `creator`.
    function predictMarket(address creator, bytes32 salt) external view returns (MarketAddresses memory);

    /// @notice Allows or disallows an account to create markets. Timelock only.
    function setCreator(address account, bool allowed) external;

    /// @notice Adds or removes a creator authority (at most 4). Timelock only.
    function setCreatorAuthority(address authority, bool allowed) external;

    /// @notice True when `account` may create markets.
    function isMarketCreator(address account) external view returns (bool);

    /// @notice Pauses or unpauses every mint. Pauser, timelock or Guardian.
    function setGlobalMintPaused(bool paused) external;

    /// @notice Pauses or unpauses mints of every market on `stock`. Pauser, timelock or Guardian.
    function setStockMintPaused(address stock, bool paused) external;

    /// @notice Pauses or unpauses mints of one market. Pauser, timelock or Guardian.
    function setMarketMintPaused(address pool, bool paused) external;

    /// @notice True when mints of `pool` are paused at any scope or the market is closing.
    function mintsPaused(address pool) external view returns (bool);

    /// @notice Global mint pause flag.
    function globalMintPaused() external view returns (bool);

    /// @notice Per-stock mint pause flag.
    function stockMintPaused(address stock) external view returns (bool);

    /// @notice Per-market mint pause flag.
    function marketMintPaused(address pool) external view returns (bool);

    /// @notice Sets the closer (starts and settles market closes). Timelock only.
    function setCloser(address closer_) external;

    /// @notice Sets the per-market closing flag, which stops new mints on `pool`. Closer only.
    function setClosing(address pool, bool closing) external;

    /// @notice Settles `pool` into `to` through `LeveragePool.settle`. Closer only.
    function settleMarket(address pool, address to, uint256 priceOverride) external;

    /// @notice The address allowed to call `setClosing` and `settleMarket`.
    function closer() external view returns (address);

    /// @notice True while `pool` is flagged as closing (separate from the pauser's flags).
    function marketClosing(address pool) external view returns (bool);

    /// @notice Number of markets.
    function marketCount() external view returns (uint256);

    /// @notice Pool of market `i`.
    function poolAt(uint256 i) external view returns (address);

    /// @notice StabilityPool of market `i`.
    function stabilityPoolAt(uint256 i) external view returns (address);

    /// @notice sUSD of market `i`.
    function dollarTokenAt(uint256 i) external view returns (address);

    /// @notice xSTOCK of market `i`.
    function leverageTokenAt(uint256 i) external view returns (address);

    /// @notice Pool of the market a pool, StabilityPool or token belongs to; 0 if unknown.
    function poolOf(address marketContract) external view returns (address);

    /// @notice StabilityPool of the market a contract belongs to; 0 if unknown.
    function stabilityPoolOf(address marketContract) external view returns (address);

    /// @notice Number of markets on `stock`.
    function stockMarketCount(address stock) external view returns (uint256);

    /// @notice Pool of the `i`-th market on `stock`.
    function stockPoolAt(address stock, uint256 i) external view returns (address);

    /// @notice Index entry of market `i`.
    function marketAt(uint256 i) external view returns (MarketInfo memory);
}
