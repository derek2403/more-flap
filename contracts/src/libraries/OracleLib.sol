// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StockConfig, WAD} from "../core/MoreTypes.sol";
import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {IUiMultiplier} from "../interfaces/IUiMultiplier.sol";

/// @title OracleLib
/// @notice Reads a stock's USD price from its AggregatorV3 feed (SPEC-CORE §2). Internal library.
library OracleLib {
    error BadPrice();
    error StalePrice(uint256 age, uint256 maxAge);

    /// @dev Reads the price and its feed timestamp; reverts `BadPrice` on a bad answer.
    function read(StockConfig memory cfg, address stock) internal view returns (uint256 price, uint256 updatedAt) {
        bool ok;
        (ok, price, updatedAt) = tryRead(cfg, stock);
        if (!ok) revert BadPrice();
    }

    /// @dev As `read`, and reverts `StalePrice(age, maxAge)` when the price is older than `maxAge`.
    function readFresh(StockConfig memory cfg, address stock, uint256 maxAge)
        internal
        view
        returns (uint256 price, uint256 updatedAt)
    {
        (price, updatedAt) = read(cfg, stock);
        uint256 age = block.timestamp - updatedAt;
        if (age > maxAge) revert StalePrice(age, maxAge);
    }

    /// @dev Never reverts. Low-level static calls so a feed or token that reverts, returns nothing
    ///      or returns garbage yields `ok = false`.
    function tryRead(StockConfig memory cfg, address stock)
        internal
        view
        returns (bool ok, uint256 price, uint256 updatedAt)
    {
        return tryReadFeed(cfg.feed, cfg.feedDecimals, cfg.uiScaled, stock);
    }

    /// @dev `tryRead` with the three feed settings passed directly.
    function tryReadFeed(address feed, uint8 feedDecimals, bool uiScaled, address stock)
        internal
        view
        returns (bool ok, uint256 price, uint256 updatedAt)
    {
        if (feed == address(0) || feedDecimals > 18) return (false, 0, 0);
        (bool success, bytes memory ret) =
            feed.staticcall(abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector));
        if (!success || ret.length < 160) return (false, 0, 0);
        // Decoded as full words so dirty high bits in the uint80 fields cannot make the decode revert.
        (, int256 answer,, uint256 at,) = abi.decode(ret, (uint256, int256, uint256, uint256, uint256));
        if (answer <= 0 || at == 0 || at > block.timestamp) return (false, 0, 0);
        // Bound the answer so the scaling below cannot overflow.
        if (uint256(answer) > type(uint128).max) return (false, 0, 0);
        price = uint256(answer) * 10 ** (18 - feedDecimals);
        if (uiScaled) {
            uint256 m = tryUiMultiplier(stock);
            if (m == 0 || m > type(uint128).max) return (false, 0, 0);
            price = (price * m) / WAD;
            if (price == 0) return (false, 0, 0);
        }
        return (true, price, at);
    }

    /// @dev `stock.uiMultiplier()`, or 0 when the stock has none (or the call fails).
    function tryUiMultiplier(address stock) internal view returns (uint256 m) {
        (bool success, bytes memory ret) = stock.staticcall(abi.encodeWithSelector(IUiMultiplier.uiMultiplier.selector));
        if (!success || ret.length < 32) return 0;
        m = abi.decode(ret, (uint256));
    }
}
