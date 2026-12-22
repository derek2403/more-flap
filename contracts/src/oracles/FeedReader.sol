// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";

/// @title FeedReader
/// @notice Reads one AggregatorV3 source for MedianFeed and ResilientFeed.
/// @dev    Two properties make a read independent of the caller:
///         1. Exact gas. Every call to a source gets exactly `SOURCE_GAS`. When the caller has too little gas
///            left to give the full amount, the read does not let the source fail: it stops with the INVALID
///            opcode, which uses up all the gas of the feed's call, exactly like running out of gas. A caller
///            therefore cannot pick its gas limit so that an expensive source drops out and the others decide
///            the answer. Using up the gas (instead of a cheap revert) matters because the pool reads a feed
///            with a try-style call and treats any failure as "no price" (OracleLib.tryReadFeed): after this
///            failure the pool keeps only about 1/64 of its gas per call level (2/64 through PriceGuardLib), far
///            too little to go on without the price (for example to accrue funding without its equity clamp, or
///            to let the factory close a healthy market as broken). A cheap revert would hand the gas back.
///            Cost: a read needs about `SOURCE_GAS` available at each source call, much more than it uses. A call
///            that may go on without a price (`pokePrice`, `accrue`, and the funding-rate update at the end of
///            some pool calls) still succeeds when its read fails this way, so a gas limit estimated from the
///            gas used (as wallets do) can make that read silently do nothing. Such calls need a manual limit.
///         2. Bounded copy. At most 160 bytes of a source's answer are copied, so a source that returns a huge
///            answer cannot make the caller pay to copy it.
library FeedReader {
    /// @dev Gas given to each call to a source.
    uint256 internal constant SOURCE_GAS = 200_000;
    /// @dev Gas kept back for the cost of the call itself (cold account access is 2,600) and the checks around
    ///      it, so the 63/64 rule is applied to a conservative amount.
    uint256 internal constant GAS_MARGIN = 5000;

    /// @notice One source's answer.
    /// @param ok The answer is usable at any age: the call succeeded with exactly `SOURCE_GAS`, `decimals()`
    ///        still returns the value read at construction, the answer is positive and at most 2^128, and its
    ///        time is not zero and not in the future.
    /// @param live `ok`, and the answer is not older than the source's own `maxAge`.
    /// @param price The answer scaled to 18 decimals. Zero when not `ok`.
    /// @param updatedAt The source's own timestamp. Zero when not `ok`.
    struct Reading {
        bool ok;
        bool live;
        uint256 price;
        uint256 updatedAt;
    }

    /// @dev Decimals of a source at construction. `ok` is false when the source is the zero address, has no
    ///      code or has more than 18 decimals. Reverts when `decimals()` reverts.
    function decimalsOf(address feed) internal view returns (bool ok, uint8 d) {
        if (feed == address(0) || feed.code.length == 0) return (false, 0);
        d = IAggregatorV3(feed).decimals();
        return (d <= 18, d);
    }

    /// @dev Reads `feed`, expecting `dec` decimals. Never reverts; uses up all gas (INVALID) when too little is
    ///      left to give the source its full `SOURCE_GAS`.
    function read(address feed, uint8 dec, uint256 maxAge) internal view returns (Reading memory r) {
        // Decimals are checked on every read, so a source whose decimals change (for example after a proxy
        // upgrade) is refused instead of being priced 10^k off.
        (bool success, uint256 size, uint256[5] memory w) = _call(feed, IAggregatorV3.decimals.selector);
        if (!success || size < 32 || w[0] != dec) return r;
        (success, size, w) = _call(feed, IAggregatorV3.latestRoundData.selector);
        if (!success || size < 160) return r;
        // Read as full words, so dirty high bits in the uint80 fields cannot make the decode revert.
        uint256 answer = w[1];
        uint256 at = w[3];
        // `answer` is an int256: a negative value has its top bit set and is above 2^128 as a uint256.
        if (answer == 0 || answer > type(uint128).max) return r;
        if (at == 0 || at > block.timestamp) return r;
        r.ok = true;
        r.live = block.timestamp - at <= maxAge;
        r.price = answer * 10 ** (18 - dec);
        r.updatedAt = at;
    }

    /// @dev Static call of `selector` on `target` with exactly `SOURCE_GAS`, copying at most 160 bytes back.
    ///      Uses up all gas (INVALID) when the full amount cannot be given.
    function _call(address target, bytes4 selector)
        private
        view
        returns (bool success, uint256 size, uint256[5] memory out)
    {
        uint256 g = SOURCE_GAS;
        uint256 margin = GAS_MARGIN;
        assembly ("memory-safe") {
            let avail := gas()
            if lt(avail, margin) { invalid() }
            avail := sub(avail, margin)
            // The call forwards at most 63/64 of the gas left; that must cover the full amount.
            if iszero(gt(sub(avail, div(avail, 64)), g)) { invalid() }
            mstore(0x00, selector)
            success := staticcall(g, target, 0x00, 0x04, out, 0xa0)
            size := returndatasize()
        }
    }
}
