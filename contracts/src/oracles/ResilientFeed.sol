// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {FeedReader} from "./FeedReader.sol";

/// @title ResilientFeed
/// @notice One AggregatorV3 feed built from a main source, a pivot source and an optional fallback
///         source. It follows the decision rules of Venus Protocol's ResilientOracle.
///         RiskConfig.setFeed accepts this contract like any other feed, so the core does not change.
/// @dev    In every rule one source gives the price and another source checks it. The checking source's
///         own price is never returned. "Agree" means `lowerBound <= price / reference <= upperBound`.
///         The rules, in order:
///         1. Main agrees with the pivot: return main (checked by the pivot).
///         2. Else, fallback agrees with the pivot: return fallback (checked by the pivot).
///         3. Else, main agrees with fallback: return main (checked by the fallback).
///         A source is "usable" when it answers (see `FeedReader.Reading`) and "live" when it is also not
///         older than its own max age.
///         Live tier: the rules are applied to live sources only. `updatedAt` is the returned source's own
///         time, so the pool's age checks (120 s for mints, 24 h for sUSD redeems) apply to the price that is
///         used. The checking source is at most its own max age old; the pivot's max age is capped at
///         `MAX_PIVOT_AGE`. The fallback's is not (up to 7 days), and in rule 3 the fallback checks main: a main
///         price checked against a fallback that is days old is returned with main's fresh time. Keep
///         `fallbackMaxAge` short if that matters.
///         Any-age tier: when no rule holds among live sources, the rules are applied again to all usable
///         sources. `updatedAt` is then the OLDER of the returned source's time and the checking source's
///         time, so a check made against a source past its max age is never reported as fresher than that
///         source. The pool's age rules then decide: such an answer is usually too old for mints, and is
///         still available to funding accrual, the price-jump observer and other reads of any age.
///         When no rule holds at any age, the read reverts `NoValidPrice`: there is no checked value.
///         The feed therefore never refuses on age alone (a refusal makes `pool.state()` report a zero time,
///         which the factory reads as a stale feed) and never reports an answer as fresher than it is.
///         Limits of the design (as in Venus): one wrong main that stays within the bounds of the pivot moves
///         the price by up to the bound, and in rule 3 a pivot that disagrees with both is outvoted. Main,
///         pivot and fallback must be independent; two relays of the same upstream fail together.
///         With no fallback, rules 2 and 3 never apply.
///         Source reads use `FeedReader`: each source gets exactly `FeedReader.SOURCE_GAS` (with too little gas
///         the read uses up all its gas, like an out-of-gas, rather than run a source short), and decimals are
///         checked on every read. All sources must price the same unit (for example one NVDAB in USD).
///         The sources and settings are immutable. To change them, deploy a new ResilientFeed and
///         switch to it with RiskConfig.setFeed (24 h timelock, 2% continuity check).
contract ResilientFeed is IAggregatorV3 {
    uint256 internal constant WAD = 1e18;
    /// @notice Largest max age of the pivot, which checks the price in rules 1 and 2.
    uint256 public constant MAX_PIVOT_AGE = 1 days;

    /// @notice Answer decimals. Always 18.
    uint8 public constant decimals = 18;
    uint256 public constant version = 2;

    /// @notice Short name, for example "RESILIENT NVDAB/USD".
    string public description;

    /// @notice Source whose price is used when the checks pass.
    address public immutable main;
    /// @notice Source that checks the main (or fallback) price. Its price is never returned.
    address public immutable pivot;
    /// @notice Optional source used when main fails. `address(0)` when there is none.
    address public immutable fallbackFeed;

    /// @notice Largest age of each source's answer for the live tier, in seconds.
    uint256 public immutable mainMaxAge;
    uint256 public immutable pivotMaxAge;
    uint256 public immutable fallbackMaxAge;

    /// @notice Smallest and largest allowed `price / reference`, WAD. For example 0.95e18 and 1.05e18.
    uint256 public immutable lowerBound;
    uint256 public immutable upperBound;

    uint8 internal immutable _mainDec;
    uint8 internal immutable _pivotDec;
    uint8 internal immutable _fallbackDec;

    /// @notice Which rule a read used.
    enum Choice {
        Main,
        Fallback,
        MainCheckedByFallback
    }

    error BadConfig();
    /// @notice No rule holds at any age. The flags say which sources were usable.
    error NoValidPrice(bool mainOk, bool pivotOk, bool fallbackOk);

    /// @param description_ Short name of the feed.
    /// @param main_ Main source.
    /// @param pivot_ Pivot source. Required, as in the Venus NVDAB market.
    /// @param fallback_ Fallback source, or `address(0)` for none (the Venus NVDAB market has none).
    /// @param maxAges Live-tier max age of main, pivot and fallback, in seconds: 1 s to 7 days each, and the
    ///        pivot at most `MAX_PIVOT_AGE`.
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
        // This feed has no code yet, so the code check also stops it; the explicit check documents it.
        if (main_ == address(this) || pivot_ == address(this) || fallback_ == address(this)) revert BadConfig();
        bool ok;
        (ok, _mainDec) = FeedReader.decimalsOf(main_);
        if (!ok) revert BadConfig();
        (ok, _pivotDec) = FeedReader.decimalsOf(pivot_);
        if (!ok) revert BadConfig();
        if (fallback_ != address(0)) {
            (ok, _fallbackDec) = FeedReader.decimalsOf(fallback_);
            if (!ok) revert BadConfig();
        }
        for (uint256 i; i < 3; ++i) {
            if (i == 2 && fallback_ == address(0)) break;
            if (maxAges[i] == 0 || maxAges[i] > 7 days) revert BadConfig();
        }
        if (maxAges[1] > MAX_PIVOT_AGE) revert BadConfig();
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

    /// @notice Reads main, pivot and fallback. Never reverts (with too little gas it runs out of gas, see
    ///         `FeedReader`).
    ///         With no fallback, its reading is all zero.
    function readSources()
        public
        view
        returns (FeedReader.Reading memory m, FeedReader.Reading memory p, FeedReader.Reading memory f)
    {
        m = FeedReader.read(main, _mainDec, mainMaxAge);
        p = FeedReader.read(pivot, _pivotDec, pivotMaxAge);
        if (fallbackFeed != address(0)) f = FeedReader.read(fallbackFeed, _fallbackDec, fallbackMaxAge);
    }

    /// @notice The price, its time and the rule used. Reverts `NoValidPrice` when no rule holds at any age.
    /// @return price The returned source's price, 18 decimals.
    /// @return updatedAt Live tier: the returned source's time. Any-age tier: the older of the returned and
    ///         the checking source's times.
    /// @return choice The rule used.
    /// @return live True when the answer comes from the live tier.
    function read() public view returns (uint256 price, uint256 updatedAt, Choice choice, bool live) {
        (FeedReader.Reading memory m, FeedReader.Reading memory p, FeedReader.Reading memory f) = readSources();
        bool found;
        (found, price, updatedAt, choice) = _decide(m, p, f, true);
        if (found) return (price, updatedAt, choice, true);
        (found, price, updatedAt, choice) = _decide(m, p, f, false);
        if (found) return (price, updatedAt, choice, false);
        revert NoValidPrice(m.ok, p.ok, f.ok);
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
        (price, updatedAt,,) = read();
        roundId = uint80(updatedAt);
        answer = int256(price);
        startedAt = updatedAt;
        answeredInRound = roundId;
    }

    /// @dev Applies rules 1 to 3 to live sources (`liveTier`) or to all usable sources.
    function _decide(
        FeedReader.Reading memory m,
        FeedReader.Reading memory p,
        FeedReader.Reading memory f,
        bool liveTier
    ) private view returns (bool found, uint256 price, uint256 updatedAt, Choice choice) {
        (bool mOk, bool pOk, bool fOk) = liveTier ? (m.live, p.live, f.live) : (m.ok, p.ok, f.ok);
        if (mOk && pOk && agrees(m.price, p.price)) return (true, m.price, _time(m, p, liveTier), Choice.Main);
        if (fOk && pOk && agrees(f.price, p.price)) return (true, f.price, _time(f, p, liveTier), Choice.Fallback);
        if (mOk && fOk && agrees(m.price, f.price)) {
            return (true, m.price, _time(m, f, liveTier), Choice.MainCheckedByFallback);
        }
    }

    /// @dev The returned source's time in the live tier; the older of the two times in the any-age tier.
    function _time(FeedReader.Reading memory used, FeedReader.Reading memory checker, bool liveTier)
        private
        pure
        returns (uint256)
    {
        if (liveTier || used.updatedAt <= checker.updatedAt) return used.updatedAt;
        return checker.updatedAt;
    }
}
