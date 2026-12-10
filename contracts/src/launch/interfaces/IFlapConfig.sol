// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice USD valuation settings of a launch quote (SPEC-FLAP §2.3).
struct QuotePrice {
    bool enabled; // new launches may use it
    address usdFeed; // AggregatorV3 quote/USD; address(0) = exactly $1
    uint8 feedDecimals;
    uint8 quoteDecimals;
    uint32 maxAge; // launch checks
    uint32 convertMaxAge; // tax conversion minimums
}

/// @notice How a vault converts its quote revenue into bStock (SPEC-FLAP §2.3).
struct SwapRoute {
    uint8 kind; // 0 = PancakeSwap V2 router, 1 = V3 SmartRouter exactInput
    address router;
    uint16 maxSlippageBps;
    uint32 cooldown;
    uint128 maxChunkUsd;
    address[] tokens;
    uint24[] fees;
}

/// @title IFlapConfig
/// @notice Launch quotes and tax conversion routes (SPEC-FLAP §2.3).
interface IFlapConfig {
    event QuoteSet(
        address indexed quote,
        address usdFeed,
        uint8 feedDecimals,
        uint8 quoteDecimals,
        uint32 maxAge,
        uint32 convertMaxAge
    );
    event QuoteDisabled(address indexed quote);
    event RouteSet(
        address indexed quote,
        address indexed stock,
        uint8 kind,
        address router,
        address[] tokens,
        uint24[] fees,
        uint16 maxSlippageBps,
        uint32 cooldown,
        uint128 maxChunkUsd
    );
    event StockQuoteEnabledSet(bool enabled);

    error OutOfBounds(bytes32 field);
    error BadFeed();
    error BadPrice();
    error FeedMismatch();
    error BadPath();
    error RouterNotAllowed();

    /// @notice Enables `quote` for new launches with its USD feed. Timelock only.
    function setQuote(address quote, address usdFeed, uint32 maxAge, uint32 convertMaxAge) external;

    /// @notice Disables `quote` for new launches. Pauser, timelock or Guardian.
    function disableQuote(address quote) external;

    /// @notice Sets the conversion route of `quote` into `stock`. Timelock only; cannot be removed.
    function setRoute(address quote, address stock, SwapRoute calldata r) external;

    /// @notice Turns bStock-as-quote on (timelock) or off (pauser, timelock or Guardian).
    function setStockQuoteEnabled(bool enabled) external;

    /// @notice Valuation settings of `quote`.
    function quotePrice(address quote) external view returns (QuotePrice memory);

    /// @notice True when new launches may use `quote`.
    function isQuoteSupported(address quote) external view returns (bool);

    /// @notice True when `quote` can be converted into `stock` (`quote == stock`, or a route is set).
    function hasRoute(address quote, address stock) external view returns (bool);

    /// @notice USD value of one whole `quote` (WAD) and its timestamp.
    function quoteUsd(address quote, address stock) external view returns (uint256 usdWad, uint256 updatedAt);

    /// @notice The route of `quote` into `stock`.
    function route(address quote, address stock) external view returns (SwapRoute memory);

    /// @notice True when `router` is on the constructor allowlist.
    function isRouterAllowed(address router) external view returns (bool);

    /// @notice True when a listed bStock may be its own market's pool quote.
    function stockQuoteEnabled() external view returns (bool);

    /// @notice Wrapped native token.
    function wbnb() external view returns (address);

    /// @notice Core RiskConfig.
    function riskConfig() external view returns (address);
}
