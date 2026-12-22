// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {FeedReader} from "./FeedReader.sol";

/// @title MedianFeed
/// @notice Combines 2 to 5 AggregatorV3 price feeds into one AggregatorV3 feed.
///         The answer is the median of the sources that agree with each other.
///         RiskConfig.setFeed accepts this contract like any other feed, so the core does not change.
/// @dev    How a pool uses a feed (OracleLib, PriceGuardLib): mints, rebalances and settlement need an answer
///         at most `mintMaxAge` old (120 s by default); sUSD redeems need at most `redeemMaxAge` (24 h); funding
///         accrual, the price-jump observer, `pool.state()`, the registry's cap and the feed-switch continuity
///         check take an answer of any age. A revert means "no price" to all of them, and `pool.state()` then
///         reports a zero time, which the factory reads as a stale feed (it allows a broken close).
///         This feed therefore never refuses on age alone and never reports an answer as fresher than it is:
///         the pool's own age rules decide what an answer may be used for.
///
///         Rules for one read:
///         1. Read each source once. A source is "usable" when it answers (see `FeedReader.Reading`), and
///            "live" when it is also not older than its own `maxAge`.
///         2. Live tier: combine the live sources (below). If that gives an answer, return it.
///         3. Any-age tier: otherwise, if some usable sources are not live, combine all usable sources.
///            This answer is old, and its `updatedAt` says so.
///         4. Otherwise revert: no `minSources` sources agree at any age, so there is no usable value.
///         To combine a set of sources:
///         a. Take the median of their prices.
///         b. Drop every source more than `maxDeviationBps` away from that median.
///         c. At least `minSources` must remain.
///         d. When exactly two remain, they must also be within `degradedDeviationBps` of each other
///            (`|a - b| <= degradedDeviationBps * min(a, b)`). The answer is their average, so one wrong source
///            can move it by at most half of `degradedDeviationBps`. This is the normal case of a feed with two
///            sources, and the case of a three-source feed with one source down or rejected.
///         e. The answer is the median of the remaining prices, scaled to 18 decimals. `updatedAt` is the
///            OLDEST time among them, so the age the pool checks is the age of every price behind the answer.
///         Choosing `maxAge` per source: a source's `maxAge` decides when it takes part in the live tier. A slow
///         source with a long `maxAge` makes every live answer as old as that source. A short `maxAge` keeps it
///         out of the live tier while it lags, at the cost of running on fewer sources until it updates.
///         A source that refuses old answers itself (for example PythFeedAdapter past its own `maxAge`) is not
///         usable at any age, so it cannot keep the any-age tier going. Keep at least `minSources` sources that
///         answer at any age; otherwise the feed reverts while they are quiet, and a pool then shows a zero time,
///         which the factory treats as a stale feed (anyone may close the market as broken).
///         Independence: the median protects against one wrong source only if the sources are independent.
///         Two feeds that relay the same upstream (for example two relays of the same Pyth price, or a proxy
///         and its own aggregator) count as two sources here but fail together. The deployer must check this.
///         Source reads use `FeedReader`: each source gets exactly `SOURCE_GAS` (with too little gas the read
///         uses up all its gas, like an out-of-gas, rather than run a source short), and a source's decimals
///         are checked on every read. Do not use a MedianFeed or ResilientFeed as a source: their own reads need
///         more than `SOURCE_GAS`, so they always fail as a source.
///         All sources must price the same unit (for example one NVDAB in USD).
///         `roundId` and `answeredInRound` are `updatedAt`; they do not identify a round.
///         The sources and settings are immutable. To change them, deploy a new MedianFeed and
///         switch to it with RiskConfig.setFeed (24 h timelock, 2% continuity check).
contract MedianFeed is IAggregatorV3 {
    uint256 internal constant BPS = 10_000;
    uint256 public constant MAX_SOURCES = 5;
    /// @dev Gas given to each source call.
    uint256 public constant SOURCE_GAS = FeedReader.SOURCE_GAS;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 2;

    /// @notice Short name, for example "MEDIAN NVDAB/USD".
    string public description;
    /// @notice Smallest number of agreeing sources for an answer.
    uint256 public immutable minSources;
    /// @notice Largest distance of a source from the median, in bps.
    uint256 public immutable maxDeviationBps;
    /// @notice Largest distance between the two sources of an answer made from exactly two, in bps of the lower.
    uint256 public immutable degradedDeviationBps;

    uint256 internal immutable _count;
    address internal immutable _feed0;
    address internal immutable _feed1;
    address internal immutable _feed2;
    address internal immutable _feed3;
    address internal immutable _feed4;
    uint8 internal immutable _dec0;
    uint8 internal immutable _dec1;
    uint8 internal immutable _dec2;
    uint8 internal immutable _dec3;
    uint8 internal immutable _dec4;
    uint256 internal immutable _maxAge0;
    uint256 internal immutable _maxAge1;
    uint256 internal immutable _maxAge2;
    uint256 internal immutable _maxAge3;
    uint256 internal immutable _maxAge4;

    error BadConfig();
    /// @notice Fewer than `needed` sources agree (`agreeing` is the count in the last tier tried).
    error NotEnoughSources(uint256 agreeing, uint256 needed);
    /// @notice The answer would come from two sources that are `spreadBps` apart, above `maxBps`.
    error DegradedSpread(uint256 spreadBps, uint256 maxBps);

    /// @param description_ Short name of the feed.
    /// @param feeds Source feeds, 2 to 5, no duplicates, not this feed, each with code and at most 18 decimals.
    /// @param maxAges Largest age of each source's answer for the live tier, in seconds (1 s to 7 days).
    /// @param minSources_ Smallest number of agreeing sources: at least 2 and a majority of `feeds`.
    /// @param maxDeviationBps_ Largest distance from the median, in bps (10 to 2,000, that is 0.1% to 20%).
    /// @param degradedDeviationBps_ Largest distance between the two sources of a two-source answer, in bps
    ///        (1 to half of `maxDeviationBps_`). A feed with two sources always uses this tighter bound.
    constructor(
        string memory description_,
        address[] memory feeds,
        uint256[] memory maxAges,
        uint256 minSources_,
        uint256 maxDeviationBps_,
        uint256 degradedDeviationBps_
    ) {
        uint256 n = feeds.length;
        if (n < 2 || n > MAX_SOURCES || maxAges.length != n) revert BadConfig();
        // A majority stops a minority of sources from setting the answer alone.
        if (minSources_ < 2 || minSources_ > n || minSources_ * 2 <= n) revert BadConfig();
        if (maxDeviationBps_ < 10 || maxDeviationBps_ > 2000) revert BadConfig();
        if (degradedDeviationBps_ == 0 || degradedDeviationBps_ * 2 > maxDeviationBps_) revert BadConfig();

        address[MAX_SOURCES] memory f;
        uint8[MAX_SOURCES] memory d;
        uint256[MAX_SOURCES] memory a;
        for (uint256 i; i < n; ++i) {
            address feed = feeds[i];
            // This feed has no code yet, so the code check also stops it; the explicit check documents it.
            if (feed == address(this)) revert BadConfig();
            for (uint256 j; j < i; ++j) {
                if (f[j] == feed) revert BadConfig();
            }
            (bool ok, uint8 dec) = FeedReader.decimalsOf(feed);
            if (!ok) revert BadConfig();
            if (maxAges[i] == 0 || maxAges[i] > 7 days) revert BadConfig();
            f[i] = feed;
            d[i] = dec;
            a[i] = maxAges[i];
        }

        description = description_;
        minSources = minSources_;
        maxDeviationBps = maxDeviationBps_;
        degradedDeviationBps = degradedDeviationBps_;
        _count = n;
        (_feed0, _feed1, _feed2, _feed3, _feed4) = (f[0], f[1], f[2], f[3], f[4]);
        (_dec0, _dec1, _dec2, _dec3, _dec4) = (d[0], d[1], d[2], d[3], d[4]);
        (_maxAge0, _maxAge1, _maxAge2, _maxAge3, _maxAge4) = (a[0], a[1], a[2], a[3], a[4]);
    }

    /// @notice Number of source feeds.
    function sourceCount() external view returns (uint256) {
        return _count;
    }

    /// @notice Source feed `i`, its decimal scale (`10 ** (18 - decimals)`) and its live-tier `maxAge`.
    function source(uint256 i) public view returns (address feed, uint256 scale, uint256 maxAge) {
        uint8 d;
        (feed, d, maxAge) = _source(i);
        scale = 10 ** (18 - d);
    }

    /// @notice Reads source `i`. Never reverts (with too little gas it runs out of gas, see `FeedReader`).
    /// @return ok The answer is usable at any age.
    /// @return live `ok`, and not older than the source's `maxAge`.
    /// @return price The answer scaled to 18 decimals.
    /// @return updatedAt The source's timestamp.
    function readSource(uint256 i) public view returns (bool ok, bool live, uint256 price, uint256 updatedAt) {
        FeedReader.Reading memory r = _read(i);
        return (r.ok, r.live, r.price, r.updatedAt);
    }

    /// @notice The combined answer. Reverts `NotEnoughSources` or `DegradedSpread` only when no `minSources`
    ///         sources agree at any age.
    /// @return price The answer, 18 decimals.
    /// @return updatedAt The oldest time among the sources used.
    /// @return used Number of sources used.
    /// @return live True when the answer comes from the live tier (every source used was within its `maxAge`).
    function read() public view returns (uint256 price, uint256 updatedAt, uint256 used, bool live) {
        uint256 n = _count;
        FeedReader.Reading[] memory r = new FeedReader.Reading[](n);
        uint256 usable;
        uint256 liveCount;
        for (uint256 i; i < n; ++i) {
            r[i] = _read(i);
            if (r[i].ok) ++usable;
            if (r[i].live) ++liveCount;
        }

        uint256 spread;
        (used, price, updatedAt, spread) = _combine(r, true, liveCount);
        if (_accepted(used, spread)) return (price, updatedAt, used, true);
        if (usable > liveCount) {
            (used, price, updatedAt, spread) = _combine(r, false, usable);
            if (_accepted(used, spread)) return (price, updatedAt, used, false);
        }
        if (used == 2 && minSources == 2) revert DegradedSpread(spread, degradedDeviationBps);
        revert NotEnoughSources(used, minSources);
    }

    /// @inheritdoc IAggregatorV3
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        uint256 price;
        (price, updatedAt,,) = read();
        roundId = uint80(updatedAt);
        // `price` is at most 2^128 * 10^18, which fits in int256.
        answer = int256(price);
        startedAt = updatedAt;
        answeredInRound = roundId;
    }

    function _source(uint256 i) private view returns (address feed, uint8 dec, uint256 maxAge) {
        if (i >= _count) revert BadConfig();
        if (i == 0) return (_feed0, _dec0, _maxAge0);
        if (i == 1) return (_feed1, _dec1, _maxAge1);
        if (i == 2) return (_feed2, _dec2, _maxAge2);
        if (i == 3) return (_feed3, _dec3, _maxAge3);
        return (_feed4, _dec4, _maxAge4);
    }

    function _read(uint256 i) private view returns (FeedReader.Reading memory) {
        (address feed, uint8 dec, uint256 maxAge) = _source(i);
        return FeedReader.read(feed, dec, maxAge);
    }

    /// @dev True when `used` sources make an answer: at least `minSources`, and a pair is close enough.
    function _accepted(uint256 used, uint256 spread) private view returns (bool) {
        return used >= minSources && (used != 2 || spread <= degradedDeviationBps);
    }

    /// @dev Combines the `count` sources that are live (`liveOnly`) or usable. Returns the number of agreeing
    ///      sources, the median of their prices, the oldest of their times and, for exactly two, their spread in
    ///      bps of the lower price, rounded up.
    function _combine(FeedReader.Reading[] memory r, bool liveOnly, uint256 count)
        private
        view
        returns (uint256 used, uint256 price, uint256 updatedAt, uint256 spread)
    {
        if (count == 0) return (0, 0, 0, 0);
        uint256[] memory prices = new uint256[](count);
        uint256[] memory times = new uint256[](count);
        uint256 k;
        for (uint256 i; i < r.length; ++i) {
            if (liveOnly ? r[i].live : r[i].ok) {
                prices[k] = r[i].price;
                times[k] = r[i].updatedAt;
                ++k;
            }
        }

        uint256 mid = _median(prices, count);
        // Keep only the sources near the median.
        for (uint256 i; i < count; ++i) {
            if (_within(prices[i], mid, maxDeviationBps)) {
                prices[used] = prices[i];
                times[used] = times[i];
                ++used;
            }
        }
        if (used == 0) return (0, 0, 0, 0);

        price = _median(prices, used);
        updatedAt = times[0];
        for (uint256 i = 1; i < used; ++i) {
            if (times[i] < updatedAt) updatedAt = times[i];
        }
        if (used == 2) {
            (uint256 lo, uint256 hi) = prices[0] < prices[1] ? (prices[0], prices[1]) : (prices[1], prices[0]);
            spread = ((hi - lo) * BPS + lo - 1) / lo;
        }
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
