// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {ResilientFeed} from "../../../src/oracles/ResilientFeed.sol";
import {FeedReader} from "../../../src/oracles/FeedReader.sol";
import {PythFeedAdapter} from "../../../src/oracles/PythFeedAdapter.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";
import {HeavyFeed, HugeReturnFeed, DecimalsFeed, MonotonicPyth, NoRefundCaller, TryReadProbe} from "./OracleMocks.sol";

/// @notice The review fixes on MedianFeed: degraded two-source answers, honest age, construction checks.
contract MedianFeedRulesTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    uint256 internal constant BPS = 10_000;
    MockFeed internal a; // 18 decimals
    MockFeed internal b; // 8 decimals
    MockFeed internal c; // 8 decimals

    function setUp() public {
        vm.warp(T0);
        a = new MockFeed(18, "A", 100e18, address(this));
        b = new MockFeed(8, "B", 100e8, address(this));
        c = new MockFeed(8, "C", 100e8, address(this));
    }

    function _three() internal view returns (address[] memory f) {
        f = new address[](3);
        (f[0], f[1], f[2]) = (address(a), address(b), address(c));
    }

    function _ages(uint256 n, uint256 age) internal pure returns (uint256[] memory t) {
        t = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            t[i] = age;
        }
    }

    /// @dev Three sources, 2 needed, 2% from the median, 1% between the two of a two-source answer.
    function _median(uint256 maxAge) internal returns (MedianFeed) {
        return new MedianFeed("M", _three(), _ages(3, maxAge), 2, 200, 100);
    }

    function _down(address f) internal {
        vm.mockCallRevert(f, abi.encodeWithSelector(MockFeed.latestRoundData.selector), "down");
    }

    // ------------------------------------------------------------------
    // O1: an answer from exactly two sources uses the tighter bound
    // ------------------------------------------------------------------

    /// @dev The review case: b out of the live tier, c lies by +3%. The old feed answered $101.50 with a fresh
    ///      time. Now the live pair (100, 103) is 3% apart, above the 1% bound, so the live tier refuses; the
    ///      any-age tier drops the liar and answers $100 with b's old time, which the pool refuses for mints.
    function test_degraded_oneStaleOneLiar_liarCannotMoveTheAnswer() public {
        MedianFeed m = _median(1 hours);
        vm.warp(T0 + 2 hours);
        a.pushPrice(100e18);
        c.pushPrice(103e8);
        (uint256 price, uint256 at, uint256 used, bool live) = m.read();
        assertEq(price, 100e18, "the liar is dropped");
        assertEq(at, T0, "b's old time");
        assertEq(used, 2);
        assertFalse(live);
    }

    /// @dev b is down (not usable at any age) and c lies by +3%: no answer at all.
    function test_degraded_oneDownOneLiar_reverts() public {
        MedianFeed m = _median(1 hours);
        _down(address(b));
        c.pushPrice(103e8);
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.DegradedSpread.selector, 300, 100));
        m.read();
    }

    /// @dev Within the tighter bound the pair is accepted; the answer moves by at most half of the bound.
    function test_degraded_pairWithinTheBound_isAccepted() public {
        MedianFeed m = _median(1 hours);
        _down(address(b));
        c.pushPrice(101e8); // exactly 1% above a
        (uint256 price,, uint256 used, bool live) = m.read();
        assertEq(price, 100.5e18);
        assertEq(used, 2);
        assertTrue(live);
        c.pushPrice(101.00001e8); // just above 1%
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.DegradedSpread.selector, 101, 100));
        m.read();
    }

    /// @dev A feed with two sources always uses the tighter bound.
    function test_twoSourceFeed_alwaysUsesTheTighterBound() public {
        address[] memory f = new address[](2);
        (f[0], f[1]) = (address(a), address(b));
        MedianFeed m = new MedianFeed("M2", f, _ages(2, 1 hours), 2, 200, 50);
        b.pushPrice(100.5e8);
        (uint256 price,,,) = m.read();
        assertEq(price, 100.25e18);
        b.pushPrice(101.5e8); // within the 2% median filter, outside the 0.5% pair bound
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.DegradedSpread.selector, 150, 50));
        m.read();
    }

    /// @dev Also when the pair is what is left after the median filter drops a third live source.
    function test_degraded_pairLeftByTheFilter_usesTheTighterBound() public {
        MedianFeed m = _median(1 days);
        b.pushPrice(101.5e8); // 1.5% above a
        c.pushPrice(160e8); // dropped by the 2% filter
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.DegradedSpread.selector, 150, 100));
        m.read();
    }

    /// @dev One source down and one liar at any price: either no answer, or an answer within half the pair
    ///      bound of the honest price.
    function testFuzz_degraded_oneDownOneLiar_isBounded(uint256 honest, uint256 lie, uint8 who) public {
        honest = bound(honest, 1e8, 1e14);
        lie = bound(lie, 1, type(uint64).max);
        MockFeed[3] memory s = [MockFeed(address(new MockFeed(8, "X", 1, address(this)))), b, c];
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(s[0]), address(s[1]), address(s[2]));
        MedianFeed m = new MedianFeed("M", f, _ages(3, 1 hours), 2, 200, 100);
        uint8 liar = who % 3;
        uint8 dead = (liar + 1 + (who / 3) % 2) % 3;
        for (uint8 i; i < 3; ++i) {
            s[i].pushPrice(int256(i == liar ? lie : honest));
        }
        _down(address(s[dead]));
        try m.read() returns (uint256 price, uint256, uint256, bool) {
            uint256 h = honest * 1e10;
            uint256 diff = price > h ? price - h : h - price;
            assertLe(diff * BPS, 50 * h + BPS, "moved by at most half of the 1% pair bound");
        } catch {}
    }

    function test_config_degradedBound() public {
        address[] memory f = _three();
        uint256[] memory t = _ages(3, 1 days);
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 200, 0);
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 200, 101); // above half of 200
        MedianFeed m = new MedianFeed("x", f, t, 2, 200, 100);
        assertEq(m.degradedDeviationBps(), 100);
    }

    // ------------------------------------------------------------------
    // O2: never refuse on age alone, never hide age
    // ------------------------------------------------------------------

    /// @dev A quiet weekend: every source is past its max age. The old feed reverted; now it answers with the
    ///      oldest time used, so mints (120 s) and sUSD redeems (24 h) are refused by the pool's own rules
    ///      once the answer is too old, and reads of any age still work.
    function test_age_allSourcesPastMaxAge_answerWithTheOldestTime() public {
        MedianFeed m = _median(1 hours);
        vm.warp(T0 + 10);
        b.pushPrice(100e8);
        vm.warp(T0 + 3 days);
        (uint256 price, uint256 at, uint256 used, bool live) = m.read();
        assertEq(price, 100e18);
        assertEq(at, T0, "the oldest source used");
        assertEq(used, 3);
        assertFalse(live);
        (, int256 answer,, uint256 upd,) = m.latestRoundData();
        assertEq(answer, 100e18);
        assertEq(upd, T0);
    }

    function test_age_liveTierIsPreferred() public {
        MedianFeed m = _median(1 hours);
        vm.warp(T0 + 2 hours);
        a.pushPrice(100e18);
        b.pushPrice(100.2e8); // c is 2 h old
        (uint256 price, uint256 at, uint256 used, bool live) = m.read();
        assertEq(price, 100.1e18);
        assertEq(at, T0 + 2 hours, "the stale source is not used, so its time does not count");
        assertEq(used, 2);
        assertTrue(live);
    }

    function test_age_droppedOutlierTimeDoesNotCount() public {
        MedianFeed m = _median(1 days);
        vm.warp(T0 + 100);
        b.pushPrice(100e8);
        vm.warp(T0 + 200);
        a.pushPrice(100e18);
        c.pushPrice(150e8); // newest but dropped
        vm.warp(T0 + 300);
        (uint256 price, uint256 at, uint256 used,) = m.read();
        assertEq(price, 100e18);
        assertEq(at, T0 + 100);
        assertEq(used, 2);
    }

    function test_age_noUsableValue_reverts() public {
        MedianFeed m = _median(1 hours);
        _down(address(a));
        _down(address(b));
        _down(address(c));
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.NotEnoughSources.selector, 0, 2));
        m.read();
    }

    function test_age_oldSourcesThatDisagree_revert() public {
        MedianFeed m = _median(1 hours);
        a.pushPrice(80e18);
        c.pushPrice(120e8);
        vm.warp(T0 + 2 hours);
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.NotEnoughSources.selector, 1, 2));
        m.read();
    }

    function test_readSource_reportsUsableAndLive() public {
        MedianFeed m = _median(1 hours);
        vm.warp(T0 + 1 hours);
        (bool ok, bool live, uint256 price, uint256 at) = m.readSource(1);
        assertTrue(ok && live, "exactly the max age is live");
        assertEq(price, 100e18);
        assertEq(at, T0);
        vm.warp(T0 + 1 hours + 1);
        (ok, live,,) = m.readSource(1);
        assertTrue(ok);
        assertFalse(live);
        _down(address(b));
        (ok, live, price, at) = m.readSource(1);
        assertFalse(ok || live);
        assertEq(price + at, 0);
    }

    /// @dev Same price everywhere, random ages: the time is the oldest live source when two or more are live,
    ///      else the oldest of all.
    function testFuzz_age_isTheOldestOfTheTierUsed(uint32 ageA, uint32 ageB, uint32 ageC, uint32 maxAge) public {
        maxAge = uint32(bound(maxAge, 1, 7 days));
        uint256[3] memory ages = [bound(ageA, 0, 30 days), bound(ageB, 0, 30 days), bound(ageC, 0, 30 days)];
        MedianFeed m = _median(maxAge);
        vm.warp(T0 + 40 days);
        a.pushPriceAt(100e18, block.timestamp - ages[0]);
        b.pushPriceAt(100e8, block.timestamp - ages[1]);
        c.pushPriceAt(100e8, block.timestamp - ages[2]);
        uint256 liveN;
        uint256 oldestLive = type(uint256).max;
        uint256 oldestAll = type(uint256).max;
        for (uint256 i; i < 3; ++i) {
            uint256 t = block.timestamp - ages[i];
            if (t < oldestAll) oldestAll = t;
            if (ages[i] <= maxAge) {
                ++liveN;
                if (t < oldestLive) oldestLive = t;
            }
        }
        (uint256 price, uint256 at,, bool live) = m.read();
        assertEq(price, 100e18);
        assertEq(live, liveN >= 2);
        assertEq(at, liveN >= 2 ? oldestLive : oldestAll);
    }

    // ------------------------------------------------------------------
    // O4: the caller's gas cannot choose the sources
    // ------------------------------------------------------------------

    /// @dev At every gas limit the read either fails or uses all three sources; it never silently drops the
    ///      expensive one.
    function test_gas_lowGasFailsTheWholeRead_neverDropsASource() public {
        address[] memory f = _three();
        f[2] = address(new HeavyFeed(100e8));
        MedianFeed m = new MedianFeed("M", f, _ages(3, 1 hours), 2, 200, 100);
        uint256 successes;
        uint256 failures;
        for (uint256 g = 50_000; g <= 700_000; g += 5000) {
            (bool ok, bytes memory ret) = address(m).staticcall{gas: g}(abi.encodeCall(MedianFeed.read, ()));
            if (ok) {
                (,, uint256 used,) = abi.decode(ret, (uint256, uint256, uint256, bool));
                assertEq(used, 3, "never fewer sources because of the caller's gas");
                ++successes;
            } else {
                assertEq(ret.length, 0, "fails like an out-of-gas");
                ++failures;
            }
        }
        assertGt(successes, 0);
        assertGt(failures, 0);
    }

    /// @dev The pool reads a feed with a try-style call and treats a failure as "no price" (OracleLib). A read
    ///      that fails for lack of gas must leave that caller about 1/64 of its gas, so it cannot go on without
    ///      the price (for example to accrue funding without the equity clamp).
    function test_gas_failedReadLeavesTheCallerNoGas() public {
        MedianFeed m = _median(1 hours);
        TryReadProbe probe = new TryReadProbe();
        uint256 failures;
        for (uint256 g = 30_000; g <= 600_000; g += 2500) {
            (bool ok, bytes memory ret) =
                address(probe).staticcall{gas: g}(abi.encodeCall(TryReadProbe.probe, (address(m))));
            if (!ok) continue; // the probe itself ran out
            (bool readOk, uint256 left) = abi.decode(ret, (bool, uint256));
            if (readOk) continue;
            ++failures;
            assertLt(left, g / 50, "a failed read keeps at most about 1/64 of the gas");
        }
        assertGt(failures, 0);
    }

    /// @dev A source that returns about 280 KB costs the caller nothing to copy: at most `SOURCE_GAS` is spent on it.
    function test_gas_returnedDataIsNotCopied() public {
        MedianFeed plain = _median(1 hours);
        address[] memory f = _three();
        f[2] = address(new HugeReturnFeed());
        MedianFeed huge = new MedianFeed("M", f, _ages(3, 1 hours), 2, 200, 100);
        uint256 g = gasleft();
        plain.read();
        uint256 plainGas = g - gasleft();
        g = gasleft();
        (uint256 price,, uint256 used,) = huge.read();
        uint256 hugeGas = g - gasleft();
        assertEq(price, 100e18);
        assertEq(used, 3, "the first 160 bytes are a valid answer");
        emit log_named_uint("extra gas for a 280 KB answer", hugeGas - plainGas);
        assertLt(hugeGas, plainGas + FeedReader.SOURCE_GAS, "only the source's own stipend");
    }

    // ------------------------------------------------------------------
    // O6: construction and decimals
    // ------------------------------------------------------------------

    function test_config_rejectsItselfAsASource() public {
        address next = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        address[] memory f = _three();
        f[1] = next;
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, _ages(3, 1 days), 2, 200, 100);
    }

    function test_decimalsChange_sourceIsRefused() public {
        DecimalsFeed d = new DecimalsFeed();
        address[] memory f = _three();
        f[2] = address(d);
        MedianFeed m = new MedianFeed("x", f, _ages(3, 1 days), 2, 200, 100);
        (bool ok,, uint256 price,) = m.readSource(2);
        assertTrue(ok);
        assertEq(price, 100e18);
        d.setDecimals(18); // the answer is now 100e18 and would read as 100e28 with the old scale
        (ok,,,) = m.readSource(2);
        assertFalse(ok, "decimals changed");
        (uint256 p,, uint256 used,) = m.read();
        assertEq(p, 100e18);
        assertEq(used, 2);
        d.setDecimals(8);
        d.breakDecimals();
        (ok,,,) = m.readSource(2);
        assertFalse(ok, "decimals() reverts");
    }

    /// @dev A MedianFeed used as a source needs more than `SOURCE_GAS` for its own reads, so it never counts.
    function test_nestedMedian_neverCountsAsASource() public {
        MedianFeed inner = _median(1 hours);
        (, int256 innerAnswer,,,) = inner.latestRoundData();
        assertEq(innerAnswer, 100e18, "readable directly");
        address[] memory f = _three();
        f[0] = address(inner);
        MedianFeed outer = new MedianFeed("x", f, _ages(3, 1 hours), 2, 200, 100);
        (bool ok,,,) = outer.readSource(0);
        assertFalse(ok);
    }
}

/// @notice The review fixes on ResilientFeed: pivot age, honest age, gas, construction.
contract ResilientFeedRulesTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    MockFeed internal main;
    MockFeed internal pivot;
    MockFeed internal fb;
    ResilientFeed internal r;

    function setUp() public {
        vm.warp(T0);
        main = new MockFeed(18, "MAIN", 100e18, address(this));
        pivot = new MockFeed(8, "PIVOT", 100e8, address(this));
        fb = new MockFeed(8, "FALLBACK", 100e8, address(this));
        r = new ResilientFeed(
            "R", address(main), address(pivot), address(fb), [uint256(1 days), 2 hours, 1 days], 0.95e18, 1.05e18
        );
    }

    function _down(MockFeed f) internal {
        vm.mockCallRevert(address(f), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "down");
    }

    function test_liveTier_reportsTheReturnedSourceTime() public {
        vm.warp(T0 + 2 hours); // the pivot is exactly at its max age
        main.pushPrice(101e18);
        (uint256 p, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        assertEq(p, 101e18);
        assertEq(at, T0 + 2 hours);
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        assertTrue(live);
    }

    function test_pivotPastMaxAge_answerCarriesThePivotTime() public {
        _down(fb);
        vm.warp(T0 + 2 hours + 1);
        main.pushPrice(101e18);
        (uint256 p, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        assertEq(p, 101e18);
        assertEq(at, T0, "the pivot that checked the price is T0");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        assertFalse(live);
    }

    function test_mainPastMaxAge_answerCarriesTheMainTime() public {
        _down(fb);
        vm.warp(T0 + 1 days + 1);
        pivot.pushPrice(100e8);
        (uint256 p, uint256 at,, bool live) = r.read();
        assertEq(p, 100e18);
        assertEq(at, T0);
        assertFalse(live);
    }

    function test_rule2_anyAge_fallbackPastMaxAge() public {
        _down(main);
        vm.warp(T0 + 1 days + 1);
        pivot.pushPrice(100e8);
        (uint256 p, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        assertEq(p, 100e18);
        assertEq(at, T0, "the fallback's time");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Fallback));
        assertFalse(live);
    }

    function test_rule3_anyAge_staleFallbackChecksMain() public {
        _down(pivot);
        vm.warp(T0 + 1 days + 1);
        main.pushPrice(102e18);
        (uint256 p, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        assertEq(p, 102e18);
        assertEq(at, T0, "the stale fallback's time");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.MainCheckedByFallback));
        assertFalse(live);
    }

    function test_noRuleAtAnyAge_reverts() public {
        _down(pivot);
        _down(fb);
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, true, false, false));
        r.read();
    }

    /// @dev Random ages, prices and outages: the reported time is never newer than the returned source, and in
    ///      the any-age tier never newer than the checking source; in the live tier both were within max age.
    function testFuzz_ageIsNeverHidden(
        uint32[3] memory ages,
        uint64[3] memory prices,
        bool mainUp,
        bool pivotUp,
        bool fbUp
    ) public {
        vm.warp(T0 + 10 days);
        MockFeed[3] memory s = [main, pivot, fb];
        uint256[3] memory at;
        for (uint256 i; i < 3; ++i) {
            at[i] = block.timestamp - bound(ages[i], 0, 5 days);
            uint256 p = bound(prices[i], 90e8, 110e8);
            s[i].pushPriceAt(i == 0 ? int256(p * 1e10) : int256(p), at[i]);
        }
        if (!mainUp) _down(main);
        if (!pivotUp) _down(pivot);
        if (!fbUp) _down(fb);
        try r.read() returns (uint256, uint256 upd, ResilientFeed.Choice c, bool live) {
            (uint256 used, uint256 checker, uint256 checkerMax) = c == ResilientFeed.Choice.Main
                ? (at[0], at[1], 2 hours)
                : c == ResilientFeed.Choice.Fallback ? (at[2], at[1], 2 hours) : (at[0], at[2], 1 days);
            assertLe(upd, used, "never newer than the returned price");
            if (live) {
                assertEq(upd, used);
                assertLe(block.timestamp - checker, checkerMax, "a live check is within its max age");
            } else {
                assertLe(upd, checker, "an old check is reported");
            }
        } catch {}
    }

    function test_gas_lowGasFailsTheWholeRead() public {
        HeavyFeed heavy = new HeavyFeed(100e8);
        ResilientFeed h = new ResilientFeed(
            "R", address(heavy), address(pivot), address(fb), [uint256(1 days), 2 hours, 1 days], 0.95e18, 1.05e18
        );
        heavy.set(102e8); // main differs from fallback, so a dropped main would show as Choice.Fallback
        uint256 successes;
        for (uint256 g = 50_000; g <= 700_000; g += 5000) {
            (bool ok, bytes memory ret) = address(h).staticcall{gas: g}(abi.encodeCall(ResilientFeed.read, ()));
            if (ok) {
                (uint256 p,, ResilientFeed.Choice c,) = abi.decode(ret, (uint256, uint256, ResilientFeed.Choice, bool));
                assertEq(uint256(c), uint256(ResilientFeed.Choice.Main), "main is never dropped for lack of gas");
                assertEq(p, 102e18);
                ++successes;
            }
        }
        assertGt(successes, 0);
    }

    function test_decimalsChange_mainIsRefused() public {
        DecimalsFeed d = new DecimalsFeed();
        ResilientFeed x = new ResilientFeed(
            "R", address(d), address(pivot), address(fb), [uint256(1 days), 2 hours, 1 days], 0.95e18, 1.05e18
        );
        (,, ResilientFeed.Choice c,) = x.read();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        d.setDecimals(6);
        (,, c,) = x.read();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Fallback), "main refused after its decimals changed");
    }

    function test_config_rejectsItselfAndALongPivotAge() public {
        address next = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(main), next, address(fb), [uint256(1 days), 2 hours, 1 days], 0.95e18, 1.05e18);
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed(
            "R", address(main), address(pivot), address(fb), [uint256(1 days), 1 days + 1, 1 days], 0.95e18, 1.05e18
        );
        assertEq(r.MAX_PIVOT_AGE(), 1 days);
    }
}

/// @notice The review fixes on PythFeedAdapter: its own age rule, fee and refund errors.
contract PythAdapterRulesTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    bytes32 internal constant ID = bytes32(uint256(1));
    MonotonicPyth internal pyth;
    PythFeedAdapter internal adapter;

    function setUp() public {
        vm.warp(T0);
        pyth = new MonotonicPyth();
        adapter = new PythFeedAdapter(address(pyth), ID, 100, 60, "PYTH NVDA/USD");
    }

    function _signed(int64 price, uint256 publishTime) internal pure returns (bytes[] memory d) {
        d = new bytes[](1);
        d[0] = abi.encode(price, uint64(0), int32(-8), publishTime);
    }

    function _push(int64 price, uint256 publishTime) internal {
        pyth.updatePriceFeeds{value: 1}(_signed(price, publishTime));
    }

    function test_maxAge_refusesAnOldPrice() public {
        _push(100e8, T0 - 60);
        (, int256 answer,, uint256 at,) = adapter.latestRoundData();
        assertEq(answer, 100e18);
        assertEq(at, T0 - 60, "exactly the max age");
        vm.warp(T0 + 1);
        vm.expectRevert(abi.encodeWithSelector(PythFeedAdapter.StalePrice.selector, 61, 60));
        adapter.latestRoundData();
    }

    /// @dev The stored price is two hours old. A sender who kept a signed update from one hour ago, at a
    ///      price it likes, can install it on Pyth, but the adapter never shows it, and `update` refuses it.
    function test_oldSignedUpdate_cannotBeShownAsFresh() public {
        _push(100e8, T0 - 2 hours);
        _push(120e8, T0 - 1 hours); // installed directly on Pyth
        vm.expectRevert(abi.encodeWithSelector(PythFeedAdapter.StalePrice.selector, 1 hours, 60));
        adapter.latestRoundData();
        // Through the adapter the newer, still old update is stored by Pyth, then refused as stale.
        vm.expectRevert(abi.encodeWithSelector(PythFeedAdapter.StalePrice.selector, 50 minutes, 60));
        adapter.update{value: 1}(_signed(121e8, T0 - 50 minutes));
    }

    /// @dev Pyth keeps publish times monotonic: once a fresh price is stored, an older signed update is ignored.
    function test_olderUpdate_cannotReplaceAFreshPrice() public {
        adapter.update{value: 1}(_signed(100e8, T0 - 10));
        adapter.update{value: 1}(_signed(120e8, T0 - 30));
        (, int256 answer,, uint256 at,) = adapter.latestRoundData();
        assertEq(answer, 100e18);
        assertEq(at, T0 - 10);
    }

    function test_update_feeAndRefund() public {
        vm.expectRevert(abi.encodeWithSelector(PythFeedAdapter.InsufficientFee.selector, 0, 1));
        adapter.update(_signed(100e8, T0));

        address caller = address(0xCA11);
        vm.deal(caller, 1 ether);
        vm.prank(caller);
        adapter.update{value: 10}(_signed(100e8, T0));
        assertEq(caller.balance, 1 ether - 1);

        NoRefundCaller nr = new NoRefundCaller();
        vm.expectRevert(PythFeedAdapter.RefundFailed.selector);
        nr.call{value: 5}(address(adapter), _signed(101e8, T0));
    }

    /// @dev A publish time ahead of the block is passed on; the feeds' reader refuses it.
    function test_futurePublishTime_isRefusedByTheReader() public {
        _push(100e8, T0 + 5);
        (,,, uint256 at,) = adapter.latestRoundData();
        assertEq(at, T0 + 5);
        MockFeed x = new MockFeed(8, "X", 100e8, address(this));
        MockFeed y = new MockFeed(8, "Y", 100e8, address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(x), address(y), address(adapter));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 1 hours);
        MedianFeed m = new MedianFeed("M", f, t, 2, 200, 100);
        (bool ok,,,) = m.readSource(2);
        assertFalse(ok);
    }

    function test_config_maxAge() public {
        vm.expectRevert(PythFeedAdapter.BadConfig.selector);
        new PythFeedAdapter(address(pyth), ID, 100, 0, "x");
        vm.expectRevert(PythFeedAdapter.BadConfig.selector);
        new PythFeedAdapter(address(pyth), ID, 100, 1 days + 1, "x");
        assertEq(new PythFeedAdapter(address(pyth), ID, 100, 1 days, "x").maxAge(), 1 days);
    }
}
