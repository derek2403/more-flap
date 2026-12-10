// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StockConfig} from "../core/MoreTypes.sol";

/// @notice Per-stock risk settings (SPEC-CORE §7).
interface IRiskConfig {
    event StockAdded(address indexed stock, StockConfig cfg);
    event StockConfigChanged(address indexed stock, bytes32 field, uint256 oldValue, uint256 newValue);
    event AddressConfigChanged(address indexed stock, bytes32 field, address oldValue, address newValue);

    error OutOfBounds(bytes32 field);
    error UnknownStock();
    error AlreadyListed();
    error BadFeed();
    error FeedMismatch();
    error RouterNotAllowed();

    /// @notice Lists a new stock. Timelock only.
    function addStock(address stock, StockConfig calldata cfg) external;

    /// @notice Lists (timelock) or delists (pauser, timelock or Guardian) a stock for new markets.
    function setListed(address stock, bool listed) external;

    /// @notice Replaces the feed; the new price must be within 2% of the old one. Timelock only.
    function setFeed(address stock, address feed, bool uiScaled) external;

    /// @notice Sets the mint and redeem price-age limits. Timelock only.
    function setPriceAges(address stock, uint32 mintMaxAge, uint32 redeemMaxAge) external;

    /// @notice Sets the price-jump guard. Timelock only.
    function setPriceGuard(address stock, uint16 maxStepBps, uint32 stepWindow, uint32 confirmDelay) external;

    /// @notice Sets the sUSD redeem stale spread. Timelock only.
    function setStaleSpread(address stock, uint16 perHourBps, uint16 maxBps) external;

    /// @notice Lowers (pauser, timelock or Guardian; ramped) or raises (timelock) the leverage ceiling.
    function setCeiling(address stock, uint64 ceiling) external;

    /// @notice Lowers (pauser, timelock or Guardian) or raises (timelock) the per-market value cap.
    function setMarketValueCap(address stock, uint128 cap) external;

    /// @notice Sets the StabilityPool discount. Timelock only.
    function setSpDiscount(address stock, uint16 bps) external;

    /// @notice Sets the StabilityPool withdrawal delay. Timelock only.
    function setSpWithdrawDelay(address stock, uint32 delay) external;

    /// @notice Sets the DEX route. Timelock only; the router must be on the allowlist.
    function setDexRoute(
        address stock,
        uint8 kind,
        address router,
        address mid,
        uint24 fee1,
        uint24 fee2,
        uint16 maxSlippageBps,
        uint128 maxChunkUsd,
        uint32 cooldown
    ) external;

    /// @notice Turns the DEX route off. Pauser, timelock or Guardian.
    function disableDex(address stock) external;

    /// @notice Sets the reserve stablecoin copied into new markets. Timelock only.
    function setReserveAsset(address stock, address asset) external;

    /// @notice Full settings of a stock.
    function config(address stock) external view returns (StockConfig memory);

    /// @notice Ceiling after the ramp, WAD.
    function effectiveCeiling(address stock) external view returns (uint64);

    /// @notice True when new markets on `stock` are allowed.
    function isListed(address stock) external view returns (bool);

    /// @notice Cap on each market's value, WAD.
    function maxMarketValueUsd(address stock) external view returns (uint256);

    /// @notice Number of stocks ever added.
    function stockCount() external view returns (uint256);

    /// @notice True when `router` is on the constructor allowlist.
    function isRouterAllowed(address router) external view returns (bool);
}
