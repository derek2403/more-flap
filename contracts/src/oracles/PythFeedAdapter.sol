// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";

/// @notice The part of Pyth's on-chain contract that the adapter uses.
interface IPythLike {
    struct Price {
        int64 price;
        uint64 conf;
        int32 expo;
        uint256 publishTime;
    }

    function getPriceUnsafe(bytes32 id) external view returns (Price memory);
    function getUpdateFee(bytes[] calldata updateData) external view returns (uint256);
    function updatePriceFeeds(bytes[] calldata updateData) external payable;
}

/// @title PythFeedAdapter
/// @notice Shows one Pyth price as an AggregatorV3 feed with 18 decimals, so MedianFeed can use it.
/// @dev    Pyth is pull-based: its price on chain changes only when someone sends signed update data, here
///         through `update` or directly to Pyth. Anyone may send any signed update whose publish time is newer
///         than the stored one, so the stored price can be one the sender chose from the whole period since
///         the last update. An old Pyth price is therefore not "the last known price" as with a push feed:
///         it may be a chosen one.
///         Age rule: the adapter refuses (`StalePrice`) a stored price older than its own `maxAge`. Pyth keeps
///         publish times monotonic, so a stored price can never be replaced by an older one; together the two
///         rules mean a sender can choose only among signed prices from the last `maxAge` seconds, and an old
///         signed update can never be shown as fresh. Keep `maxAge` short (for example 60 to 120 s).
///         The adapter also rejects a price whose confidence interval is wider than `maxConfBps`.
///         Use it only as a source of a MedianFeed or ResilientFeed, never as a pool's feed: past `maxAge` it
///         reverts, a pool reads a reverting feed as "no price" with a zero time, and the factory then treats the
///         market as stale, so anyone may close it as broken. For the same reason a MedianFeed whose quorum needs
///         this adapter (for example a push source plus Pyth, 2 of 2) reverts once Pyth is older than `maxAge`:
///         keep at least `minSources` sources that answer at any age. Because anyone may install a newer signed
///         update, including one with a wide confidence interval, anyone can also choose whether this source takes
///         part in an answer.
contract PythFeedAdapter is IAggregatorV3 {
    uint256 internal constant BPS = 10_000;
    /// @notice Largest allowed `maxAge`.
    uint256 public constant MAX_AGE_LIMIT = 1 days;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 2;

    /// @notice Pyth contract.
    IPythLike public immutable pyth;
    /// @notice Pyth price feed id, for example Equity.US.NVDA/USD.
    bytes32 public immutable priceId;
    /// @notice Largest confidence interval, in bps of the price.
    uint256 public immutable maxConfBps;
    /// @notice Largest age of the stored Pyth price that the adapter reports, in seconds.
    uint256 public immutable maxAge;
    /// @notice Short name, for example "PYTH NVDA/USD".
    string public description;

    error BadConfig();
    error BadPrice();
    error WideConfidence(uint256 confBps, uint256 maxConfBps);
    /// @notice The stored Pyth price is `age` seconds old, above `maxAge`.
    error StalePrice(uint256 age, uint256 maxAge);
    /// @notice `msg.value` does not cover Pyth's update fee.
    error InsufficientFee(uint256 paid, uint256 fee);
    /// @notice The unused part of `msg.value` could not be returned to the caller.
    error RefundFailed();

    /// @param pyth_ Pyth contract on this chain.
    /// @param priceId_ Pyth price feed id.
    /// @param maxConfBps_ Largest confidence interval, in bps (1 to 1,000, that is 0.01% to 10%).
    /// @param maxAge_ Largest age of a reported price, in seconds (1 s to `MAX_AGE_LIMIT`).
    /// @param description_ Short name of the feed.
    constructor(address pyth_, bytes32 priceId_, uint256 maxConfBps_, uint256 maxAge_, string memory description_) {
        if (pyth_.code.length == 0 || priceId_ == bytes32(0)) revert BadConfig();
        if (maxConfBps_ == 0 || maxConfBps_ > 1000) revert BadConfig();
        if (maxAge_ == 0 || maxAge_ > MAX_AGE_LIMIT) revert BadConfig();
        pyth = IPythLike(pyth_);
        priceId = priceId_;
        maxConfBps = maxConfBps_;
        maxAge = maxAge_;
        description = description_;
    }

    /// @notice Sends signed Pyth update data to Pyth. Anyone may call. Pays Pyth's fee from `msg.value`
    ///         and returns the rest to the caller. Reverts `StalePrice` when the stored price is still older
    ///         than `maxAge` afterwards, so a caller cannot pay to install an old update through the adapter.
    function update(bytes[] calldata updateData) external payable {
        uint256 fee = pyth.getUpdateFee(updateData);
        if (msg.value < fee) revert InsufficientFee(msg.value, fee);
        pyth.updatePriceFeeds{value: fee}(updateData);
        uint256 age = _age(pyth.getPriceUnsafe(priceId).publishTime);
        if (age > maxAge) revert StalePrice(age, maxAge);
        uint256 rest = msg.value - fee;
        if (rest != 0) {
            (bool ok,) = msg.sender.call{value: rest}("");
            if (!ok) revert RefundFailed();
        }
    }

    /// @inheritdoc IAggregatorV3
    /// @dev Reverts `StalePrice` when the stored price is older than `maxAge`, `BadPrice` on a bad price and
    ///      `WideConfidence` on a wide confidence interval. A publish time ahead of the block is passed on as
    ///      it is; FeedReader refuses it.
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        IPythLike.Price memory p = pyth.getPriceUnsafe(priceId);
        if (p.price <= 0 || p.expo > 0 || p.expo < -18 || p.publishTime == 0) revert BadPrice();
        uint256 age = _age(p.publishTime);
        if (age > maxAge) revert StalePrice(age, maxAge);
        uint256 raw = uint256(uint64(p.price));
        uint256 confBps = (uint256(p.conf) * BPS) / raw;
        if (confBps > maxConfBps) revert WideConfidence(confBps, maxConfBps);
        // `raw` is below 2^63 and the factor at most 10^18, so this cannot overflow.
        answer = int256(raw * 10 ** uint256(int256(18 + p.expo)));
        updatedAt = p.publishTime;
        startedAt = updatedAt;
        roundId = uint80(updatedAt);
        answeredInRound = roundId;
    }

    /// @dev Seconds since `publishTime`; zero when it is ahead of the block.
    function _age(uint256 publishTime) private view returns (uint256) {
        return publishTime >= block.timestamp ? 0 : block.timestamp - publishTime;
    }
}
