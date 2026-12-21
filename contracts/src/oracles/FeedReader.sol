// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";

/// @title FeedReader
/// @notice Reads one AggregatorV3 source without reverting. Shared by MedianFeed and ResilientFeed.
library FeedReader {
    /// @dev Gas given to each source read, so one source cannot use all the gas of a transaction.
    uint256 internal constant SOURCE_GAS = 200_000;

    /// @dev Returns `10 ** (18 - decimals)` for a source. `ok` is false when the source has no code or
    ///      more than 18 decimals. Reverts when `decimals()` reverts.
    function scaleOf(address feed) internal view returns (bool ok, uint256 scale) {
        if (feed == address(0) || feed.code.length == 0) return (false, 0);
        uint8 d = IAggregatorV3(feed).decimals();
        if (d > 18) return (false, 0);
        return (true, 10 ** (18 - d));
    }

    /// @dev Reads `feed`. `ok` is false when the call reverts or returns too few bytes, or the answer is
    ///      not positive, too large, in the future or older than `maxAge`. `price` has 18 decimals.
    function read(address feed, uint256 scale, uint256 maxAge)
        internal
        view
        returns (bool ok, uint256 price, uint256 updatedAt)
    {
        (bool success, bytes memory ret) =
            feed.staticcall{gas: SOURCE_GAS}(abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector));
        if (!success || ret.length < 160) return (false, 0, 0);
        // Decoded as full words, so dirty high bits cannot make the decode revert.
        (, int256 answer,, uint256 at,) = abi.decode(ret, (uint256, int256, uint256, uint256, uint256));
        if (answer <= 0 || uint256(answer) > type(uint128).max) return (false, 0, 0);
        if (at == 0 || at > block.timestamp || block.timestamp - at > maxAge) return (false, 0, 0);
        return (true, uint256(answer) * scale, at);
    }
}
