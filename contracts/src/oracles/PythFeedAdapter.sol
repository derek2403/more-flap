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
/// @dev    Pyth is pull-based: its price on chain changes only when someone sends signed update data
///         (`update`). Without a keeper or a UI that sends updates, the price goes stale and MedianFeed
///         skips it. The adapter does not check age; MedianFeed does.
///         The adapter rejects a price whose confidence interval is wider than `maxConfBps`.
contract PythFeedAdapter is IAggregatorV3 {
    uint256 internal constant BPS = 10_000;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 1;

    /// @notice Pyth contract.
    IPythLike public immutable pyth;
    /// @notice Pyth price feed id, for example Equity.US.NVDA/USD.
    bytes32 public immutable priceId;
    /// @notice Largest confidence interval, in bps of the price.
    uint256 public immutable maxConfBps;
    /// @notice Short name, for example "PYTH NVDA/USD".
    string public description;

    error BadConfig();
    error BadPrice();
    error WideConfidence(uint256 confBps, uint256 maxConfBps);

    /// @param pyth_ Pyth contract on this chain.
    /// @param priceId_ Pyth price feed id.
    /// @param maxConfBps_ Largest confidence interval, in bps (1 to 1,000, that is 0.01% to 10%).
    constructor(address pyth_, bytes32 priceId_, uint256 maxConfBps_, string memory description_) {
        if (pyth_.code.length == 0 || priceId_ == bytes32(0)) revert BadConfig();
        if (maxConfBps_ == 0 || maxConfBps_ > 1000) revert BadConfig();
        pyth = IPythLike(pyth_);
        priceId = priceId_;
        maxConfBps = maxConfBps_;
        description = description_;
    }

    /// @notice Sends signed Pyth update data to Pyth. Anyone may call. Pays Pyth's fee from `msg.value`
    ///         and returns the rest to the caller.
    function update(bytes[] calldata updateData) external payable {
        uint256 fee = pyth.getUpdateFee(updateData);
        pyth.updatePriceFeeds{value: fee}(updateData);
        uint256 rest = msg.value - fee;
        if (rest != 0) {
            (bool ok,) = msg.sender.call{value: rest}("");
            if (!ok) revert BadConfig();
        }
    }

    /// @inheritdoc IAggregatorV3
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        IPythLike.Price memory p = pyth.getPriceUnsafe(priceId);
        if (p.price <= 0 || p.expo > 0 || p.expo < -18 || p.publishTime == 0) revert BadPrice();
        uint256 raw = uint256(uint64(p.price));
        uint256 confBps = (uint256(p.conf) * BPS) / raw;
        if (confBps > maxConfBps) revert WideConfidence(confBps, maxConfBps);
        answer = int256(raw * 10 ** uint256(int256(18 + p.expo)));
        updatedAt = p.publishTime;
        startedAt = updatedAt;
        roundId = uint80(updatedAt);
        answeredInRound = roundId;
    }
}
