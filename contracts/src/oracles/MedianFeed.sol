// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {FeedReader} from "./FeedReader.sol";

/// @title MedianFeed
/// @notice Combines 2 to 5 AggregatorV3 price feeds into one AggregatorV3 feed.
///         The answer is the median of the sources that are fresh and agree.
///         RiskConfig.setFeed accepts this contract like any other feed, so the core does not change.
/// @dev    Rules for one read:
///         1. Read each source. Skip a source that reverts, returns a bad answer or is older than `maxAge`.
///         2. Take the median of the remaining prices.
///         3. Skip a source more than `maxDeviationBps` away from that median.
///         4. If fewer than `minSources` remain, revert `NotEnoughSources`.
///         5. Return the median of the remaining prices, scaled to 18 decimals.
///         `updatedAt` is the time of the `minSources`-th newest remaining source, so the core's
///         age checks apply to the sources that make the answer valid.
///         All sources must price the same unit (for example one NVDAB in USD).
///         The sources and settings are immutable. To change them, deploy a new MedianFeed and
///         switch to it with RiskConfig.setFeed (24 h timelock, 2% continuity check).
contract MedianFeed is IAggregatorV3 {
    uint256 internal constant BPS = 10_000;
    uint256 public constant MAX_SOURCES = 5;
    /// @dev Gas given to each source read, so one source cannot use all the gas of a transaction.
    uint256 public constant SOURCE_GAS = FeedReader.SOURCE_GAS;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 1;

    /// @notice Short name, for example "MEDIAN NVDAB/USD".
    string public description;
    /// @notice Smallest number of fresh, agreeing sources for a valid answer.
    uint256 public immutable minSources;
    /// @notice Largest distance of a source from the median, in bps.
    uint256 public immutable maxDeviationBps;

    uint256 internal immutable _count;
    address internal immutable _feed0;
    address internal immutable _feed1;
    address internal immutable _feed2;
    address internal immutable _feed3;
    address internal immutable _feed4;
    uint256 internal immutable _scale0;
    uint256 internal immutable _scale1;
    uint256 internal immutable _scale2;
    uint256 internal immutable _scale3;
    uint256 internal immutable _scale4;
    uint256 internal immutable _maxAge0;
    uint256 internal immutable _maxAge1;
    uint256 internal immutable _maxAge2;
    uint256 internal immutable _maxAge3;
    uint256 internal immutable _maxAge4;

    error BadConfig();
    error NotEnoughSources(uint256 valid, uint256 needed);

    /// @param description_ Short name of the feed.
    /// @param feeds Source feeds, 2 to 5, no duplicates, each with code and at most 18 decimals.
    /// @param maxAges Largest age of each source's answer, in seconds (1 s to 7 days).
    /// @param minSources_ Smallest number of fresh, agreeing sources: at least 2 and a majority of `feeds`.
    /// @param maxDeviationBps_ Largest distance from the median, in bps (10 to 2,000, that is 0.1% to 20%).
    constructor(
        string memory description_,
        address[] memory feeds,
        uint256[] memory maxAges,
        uint256 minSources_,
        uint256 maxDeviationBps_
    ) {
        uint256 n = feeds.length;
        if (n < 2 || n > MAX_SOURCES || maxAges.length != n) revert BadConfig();
        // A majority stops a minority of sources from setting the answer alone.
        if (minSources_ < 2 || minSources_ > n || minSources_ * 2 <= n) revert BadConfig();
        if (maxDeviationBps_ < 10 || maxDeviationBps_ > 2000) revert BadConfig();

        address[MAX_SOURCES] memory f;
        uint256[MAX_SOURCES] memory s;
        uint256[MAX_SOURCES] memory a;
        for (uint256 i; i < n; ++i) {
            address feed = feeds[i];
            if (feed == address(0) || feed.code.length == 0) revert BadConfig();
            for (uint256 j; j < i; ++j) {
                if (f[j] == feed) revert BadConfig();
            }
            uint8 d = IAggregatorV3(feed).decimals();
            if (d > 18) revert BadConfig();
            if (maxAges[i] == 0 || maxAges[i] > 7 days) revert BadConfig();
            f[i] = feed;
            s[i] = 10 ** (18 - d);
            a[i] = maxAges[i];
        }

        description = description_;
        minSources = minSources_;
        maxDeviationBps = maxDeviationBps_;
        _count = n;
        (_feed0, _feed1, _feed2, _feed3, _feed4) = (f[0], f[1], f[2], f[3], f[4]);
        (_scale0, _scale1, _scale2, _scale3, _scale4) = (s[0], s[1], s[2], s[3], s[4]);
        (_maxAge0, _maxAge1, _maxAge2, _maxAge3, _maxAge4) = (a[0], a[1], a[2], a[3], a[4]);
    }

    /// @notice Number of source feeds.
    function sourceCount() external view returns (uint256) {
        return _count;
    }

    /// @notice Source feed `i`, its decimal scale and its largest age.
    function source(uint256 i) public view returns (address feed, uint256 scale, uint256 maxAge) {
        if (i >= _count) revert BadConfig();
        if (i == 0) return (_feed0, _scale0, _maxAge0);
        if (i == 1) return (_feed1, _scale1, _maxAge1);
        if (i == 2) return (_feed2, _scale2, _maxAge2);
        if (i == 3) return (_feed3, _scale3, _maxAge3);
        return (_feed4, _scale4, _maxAge4);
    }

    /// @notice Reads source `i`. Never reverts.
    /// @return ok True when the answer is positive, not in the future and not older than the source's `maxAge`.
    /// @return price The answer scaled to 18 decimals.
    /// @return updatedAt The source's timestamp.
    function readSource(uint256 i) public view returns (bool ok, uint256 price, uint256 updatedAt) {
        (address feed, uint256 scale, uint256 maxAge) = source(i);
        return FeedReader.read(feed, scale, maxAge);
    }

    /// @notice The combined answer and the number of sources used. Reverts `NotEnoughSources`.
    function read() public view returns (uint256 price, uint256 updatedAt, uint256 used) {
        uint256 n = _count;
        uint256[] memory prices = new uint256[](n);
        uint256[] memory times = new uint256[](n);
        uint256 valid;
        for (uint256 i; i < n; ++i) {
            (bool ok, uint256 p, uint256 at) = readSource(i);
            if (ok) {
                prices[valid] = p;
                times[valid] = at;
                ++valid;
            }
        }
        if (valid < minSources) revert NotEnoughSources(valid, minSources);

        uint256 mid = _median(prices, valid);
        // Keep only the sources near the median.
        for (uint256 i; i < valid; ++i) {
            if (_within(prices[i], mid, maxDeviationBps)) {
                prices[used] = prices[i];
                times[used] = times[i];
                ++used;
            }
        }
        if (used < minSources) revert NotEnoughSources(used, minSources);

        price = _median(prices, used);
        updatedAt = _kthNewest(times, used, minSources);
    }

    /// @inheritdoc IAggregatorV3
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        uint256 price;
        (price, updatedAt,) = read();
        roundId = uint80(updatedAt);
        // `price` is at most 2^128 * 10^18, which fits in int256.
        answer = int256(price);
        startedAt = updatedAt;
        answeredInRound = roundId;
    }

    /// @dev Median of the first `len` values. Sorts a copy, so `prices[i]` still matches `times[i]`.
    ///      `len` is at least 1.
    function _median(uint256[] memory values, uint256 len) private pure returns (uint256) {
        uint256[] memory v = new uint256[](len);
        for (uint256 i; i < len; ++i) {
            v[i] = values[i];
        }
        _sort(v, len);
        uint256 h = len / 2;
        if (len % 2 == 1) return v[h];
        // Average of the two middle values, without overflow.
        return v[h - 1] / 2 + v[h] / 2 + (v[h - 1] % 2 + v[h] % 2) / 2;
    }

    /// @dev The `k`-th largest of the first `len` timestamps (k = 1 is the newest). Sorts them in place.
    function _kthNewest(uint256[] memory t, uint256 len, uint256 k) private pure returns (uint256) {
        _sort(t, len);
        return t[len - k];
    }

    /// @dev Insertion sort, ascending. At most 5 values.
    function _sort(uint256[] memory v, uint256 len) private pure {
        for (uint256 i = 1; i < len; ++i) {
            uint256 x = v[i];
            uint256 j = i;
            while (j > 0 && v[j - 1] > x) {
                v[j] = v[j - 1];
                --j;
            }
            v[j] = x;
        }
    }

    /// @dev |a - ref| * BPS <= bps * ref.
    function _within(uint256 a, uint256 ref, uint256 bps) private pure returns (bool) {
        uint256 diff = a > ref ? a - ref : ref - a;
        return diff * BPS <= bps * ref;
    }
}
