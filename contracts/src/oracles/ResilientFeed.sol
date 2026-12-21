// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {FeedReader} from "./FeedReader.sol";

/// @title ResilientFeed
/// @notice One AggregatorV3 feed built from a main source, a pivot source and an optional fallback
///         source. It follows the decision rules of Venus Protocol's ResilientOracle.
///         RiskConfig.setFeed accepts this contract like any other feed, so the core does not change.
/// @dev    The pivot only checks a price. Its own price is never returned. "Agree" means
///         `lowerBound <= price / reference <= upperBound`. The rules, in order:
///         1. Main is valid and agrees with the pivot: return main.
///         2. Else, fallback is valid and agrees with the pivot: return fallback.
///         3. Else, main and fallback are valid and main agrees with fallback: return main.
///         4. Else revert `NoValidPrice`.
///         With no fallback, rules 2 and 3 never apply: an invalid main, an invalid pivot or a
///         disagreement reverts. A "valid" source answers, has a positive price and is not older than its
///         `maxAge`. The returned `updatedAt` is the returned source's own time, so the core's own age
///         checks (120 s for mints) apply to that source.
///         All sources must price the same unit (for example one NVDAB in USD).
///         The sources and settings are immutable. To change them, deploy a new ResilientFeed and
///         switch to it with RiskConfig.setFeed (24 h timelock, 2% continuity check).
contract ResilientFeed is IAggregatorV3 {
    uint256 internal constant WAD = 1e18;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 1;

    /// @notice Short name, for example "RESILIENT NVDAB/USD".
    string public description;

    /// @notice Source whose price is used when the checks pass.
    address public immutable main;
    /// @notice Source that checks the main (or fallback) price. Its price is never returned.
    address public immutable pivot;
    /// @notice Optional source used when main fails. `address(0)` when there is none.
    address public immutable fallbackFeed;

    /// @notice Largest age of each source's answer, in seconds.
    uint256 public immutable mainMaxAge;
    uint256 public immutable pivotMaxAge;
    uint256 public immutable fallbackMaxAge;

    /// @notice Smallest and largest allowed `price / reference`, WAD. For example 0.95e18 and 1.05e18.
    uint256 public immutable lowerBound;
    uint256 public immutable upperBound;

    uint256 internal immutable _mainScale;
    uint256 internal immutable _pivotScale;
    uint256 internal immutable _fallbackScale;

    /// @notice Which source a read returned.
    enum Choice {
        Main,
        Fallback,
        MainCheckedByFallback
    }

    error BadConfig();
    error NoValidPrice(bool mainOk, bool pivotOk, bool fallbackOk);

    /// @param description_ Short name of the feed.
    /// @param main_ Main source.
    /// @param pivot_ Pivot source. Required, as in the Venus NVDAB market.
    /// @param fallback_ Fallback source, or `address(0)` for none (the Venus NVDAB market has none).
    /// @param maxAges Largest age of main, pivot and fallback, in seconds (1 s to 7 days each).
    /// @param lowerBound_ Smallest `price / reference`, WAD, from 0.8e18 to below 1e18.
    /// @param upperBound_ Largest `price / reference`, WAD, from above 1e18 to 1.2e18.
    constructor(
        string memory description_,
        address main_,
        address pivot_,
        address fallback_,
        uint256[3] memory maxAges,
        uint256 lowerBound_,
        uint256 upperBound_
    ) {
        if (main_ == pivot_ || main_ == fallback_ || pivot_ == fallback_) revert BadConfig();
        bool ok;
        (ok, _mainScale) = FeedReader.scaleOf(main_);
        if (!ok) revert BadConfig();
        (ok, _pivotScale) = FeedReader.scaleOf(pivot_);
        if (!ok) revert BadConfig();
        if (fallback_ != address(0)) {
            (ok, _fallbackScale) = FeedReader.scaleOf(fallback_);
            if (!ok) revert BadConfig();
        }
        for (uint256 i; i < 3; ++i) {
            if (i == 2 && fallback_ == address(0)) break;
            if (maxAges[i] == 0 || maxAges[i] > 7 days) revert BadConfig();
        }
        if (lowerBound_ < 0.8e18 || lowerBound_ >= WAD) revert BadConfig();
        if (upperBound_ <= WAD || upperBound_ > 1.2e18) revert BadConfig();

        description = description_;
        main = main_;
        pivot = pivot_;
        fallbackFeed = fallback_;
        mainMaxAge = maxAges[0];
        pivotMaxAge = maxAges[1];
        fallbackMaxAge = fallback_ == address(0) ? 0 : maxAges[2];
        lowerBound = lowerBound_;
        upperBound = upperBound_;
    }

    /// @notice Reads main, pivot and fallback. Never reverts.
    function readSources()
        public
        view
        returns (
            bool mainOk,
            uint256 mainPrice,
            uint256 mainAt,
            bool pivotOk,
            uint256 pivotPrice,
            bool fallbackOk,
            uint256 fallbackPrice,
            uint256 fallbackAt
        )
    {
        (mainOk, mainPrice, mainAt) = FeedReader.read(main, _mainScale, mainMaxAge);
        (pivotOk, pivotPrice,) = FeedReader.read(pivot, _pivotScale, pivotMaxAge);
        if (fallbackFeed != address(0)) {
            (fallbackOk, fallbackPrice, fallbackAt) = FeedReader.read(fallbackFeed, _fallbackScale, fallbackMaxAge);
        }
    }

    /// @notice The price, its source's time and which source was used. Reverts `NoValidPrice`.
    function read() public view returns (uint256 price, uint256 updatedAt, Choice choice) {
        (
            bool mainOk,
            uint256 mainPrice,
            uint256 mainAt,
            bool pivotOk,
            uint256 pivotPrice,
            bool fallbackOk,
            uint256 fallbackPrice,
            uint256 fallbackAt
        ) = readSources();

        // Rule 1.
        if (mainOk && pivotOk && agrees(mainPrice, pivotPrice)) return (mainPrice, mainAt, Choice.Main);
        // Rule 2.
        if (fallbackOk && pivotOk && agrees(fallbackPrice, pivotPrice)) {
            return (fallbackPrice, fallbackAt, Choice.Fallback);
        }
        // Rule 3.
        if (mainOk && fallbackOk && agrees(mainPrice, fallbackPrice)) {
            return (mainPrice, mainAt, Choice.MainCheckedByFallback);
        }
        revert NoValidPrice(mainOk, pivotOk, fallbackOk);
    }

    /// @notice True when `lowerBound <= price / reference <= upperBound`.
    function agrees(uint256 price, uint256 reference_) public view returns (bool) {
        // Both prices are at most 2^128 * 1e18, so the product cannot overflow.
        uint256 ratio = (price * WAD) / reference_;
        return ratio >= lowerBound && ratio <= upperBound;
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
        answer = int256(price);
        startedAt = updatedAt;
        answeredInRound = roundId;
    }
}
