// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ResilientFeed} from "../../../src/oracles/ResilientFeed.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";
import "../../utils/CoreFixture.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";

contract ResilientFeedTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    MockFeed internal atlas; // main: 18 decimals
    MockFeed internal apro; // pivot: 8 decimals
    MockFeed internal fb; // fallback: 8 decimals
    ResilientFeed internal noFb; // the Venus NVDAB set-up: main and pivot, no fallback
    ResilientFeed internal withFb;

    function setUp() public {
        vm.warp(T0);
        atlas = new MockFeed(18, "ATLAS", 134e18, address(this));
        apro = new MockFeed(8, "APRO", 134e8, address(this));
        fb = new MockFeed(8, "FALLBACK", 134e8, address(this));
        noFb = new ResilientFeed(
            "R", address(atlas), address(apro), address(0), [uint256(1 days), 2 hours, 0], 0.95e18, 1.05e18
        );
        withFb = new ResilientFeed(
            "R", address(atlas), address(apro), address(fb), [uint256(1 days), 2 hours, 1 days], 0.95e18, 1.05e18
        );
    }

    function _read(ResilientFeed f) internal view returns (uint256 price, uint256 at, ResilientFeed.Choice c) {
        (price, at, c,) = f.read();
    }

    function _down(MockFeed f) internal {
        vm.mockCallRevert(address(f), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "No access");
    }

    // ------------------------------------------------------------------
    // Configuration
    // ------------------------------------------------------------------

    function test_config_rejectsBadSettings() public {
        uint256[3] memory t = [uint256(1 days), 2 hours, 1 days];
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(atlas), address(0), t, 0.95e18, 1.05e18); // main = pivot
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(apro), t, 0.95e18, 1.05e18); // pivot = fallback
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(0), address(0), t, 0.95e18, 1.05e18); // no pivot
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(0xBEEF), address(apro), address(0), t, 0.95e18, 1.05e18); // main has no code
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(0), [uint256(0), 2 hours, 0], 0.95e18, 1.05e18);
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed(
            "R", address(atlas), address(apro), address(fb), [uint256(1 days), 2 hours, 0], 0.95e18, 1.05e18
        );
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(0), t, 0.79e18, 1.05e18); // lower too wide
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(0), t, 1e18, 1.05e18); // lower not below 1
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(0), t, 0.95e18, 1e18); // upper not above 1
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed("R", address(atlas), address(apro), address(0), t, 0.95e18, 1.21e18); // upper too wide
        vm.expectRevert(ResilientFeed.BadConfig.selector);
        new ResilientFeed(
            "R", address(atlas), address(apro), address(0), [uint256(1 days), 1 days + 1, 0], 0.95e18, 1.05e18
        ); // pivot max age above MAX_PIVOT_AGE
        new ResilientFeed(
            "R", address(atlas), address(apro), address(0), [uint256(1 days), 1 days, 0], 0.95e18, 1.05e18
        );
    }

    function test_agrees_boundsAreInclusive() public view {
        assertTrue(noFb.agrees(105e18, 100e18));
        assertTrue(noFb.agrees(95e18, 100e18));
        assertFalse(noFb.agrees(105.01e18, 100e18));
        assertFalse(noFb.agrees(94.99e18, 100e18));
    }

    // ------------------------------------------------------------------
    // Without a fallback (the Venus NVDAB set-up)
    // ------------------------------------------------------------------

    function test_rule1_mainAgreesWithPivot_returnsMain() public {
        vm.warp(T0 + 30 minutes);
        atlas.pushPrice(135e18); // fresh; APRO is 30 min old and 0.75% away
        (uint256 p, uint256 at, ResilientFeed.Choice c) = _read(noFb);
        assertEq(p, 135e18, "the pivot's price is never returned");
        assertEq(at, T0 + 30 minutes, "main's own time, so the core's 120 s check applies to main");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        (, int256 answer,, uint256 upd,) = noFb.latestRoundData();
        assertEq(answer, 135e18);
        assertEq(upd, T0 + 30 minutes);
    }

    function test_noFallback_disagreement_reverts() public {
        atlas.pushPrice(150e18); // 11.9% above APRO
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, true, true, false));
        noFb.latestRoundData();
    }

    function test_noFallback_pivotDown_reverts() public {
        _down(apro);
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, true, false, false));
        noFb.latestRoundData();
    }

    /// @dev Formerly reverted. A pivot past its max age still checks main, but the answer then carries the
    ///      pivot's time, so the pool's 120 s rule refuses it for mints.
    function test_noFallback_pivotStale_reportsThePivotTime() public {
        vm.warp(T0 + 2 hours + 1);
        atlas.pushPrice(134e18);
        (uint256 p, uint256 at, ResilientFeed.Choice c, bool live) = noFb.read();
        assertEq(p, 134e18, "main's price");
        assertEq(at, T0, "the stale pivot's time");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Main));
        assertFalse(live);
    }

    function test_noFallback_mainDown_reverts() public {
        _down(atlas);
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, false, true, false));
        noFb.latestRoundData();
    }

    // ------------------------------------------------------------------
    // With a fallback
    // ------------------------------------------------------------------

    function test_rule2_mainDown_fallbackAgreesWithPivot() public {
        _down(atlas);
        fb.pushPrice(133e8);
        (uint256 p,, ResilientFeed.Choice c) = _read(withFb);
        assertEq(p, 133e18);
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Fallback));
    }

    function test_rule2_mainWrong_fallbackAgreesWithPivot() public {
        atlas.pushPrice(200e18);
        (uint256 p,, ResilientFeed.Choice c) = _read(withFb);
        assertEq(p, 134e18, "a wrong main is replaced, not used");
        assertEq(uint256(c), uint256(ResilientFeed.Choice.Fallback));
    }

    function test_rule3_pivotDown_mainAgreesWithFallback() public {
        _down(apro);
        (uint256 p,, ResilientFeed.Choice c) = _read(withFb);
        assertEq(p, 134e18);
        assertEq(uint256(c), uint256(ResilientFeed.Choice.MainCheckedByFallback));
    }

    function test_allDisagree_reverts() public {
        atlas.pushPrice(100e18);
        fb.pushPrice(200e8);
        vm.expectRevert(abi.encodeWithSelector(ResilientFeed.NoValidPrice.selector, true, true, true));
        withFb.latestRoundData();
    }

    // ------------------------------------------------------------------
    // Fuzz: no returned price is outside the bounds of the source that checked it
    // ------------------------------------------------------------------

    function testFuzz_returnedPriceIsChecked(uint64 m, uint64 p, uint64 f, bool mainUp, bool pivotUp, bool fbUp)
        public
    {
        m = uint64(bound(m, 1e8, 1e12));
        p = uint64(bound(p, 1e8, 1e12));
        f = uint64(bound(f, 1e8, 1e12));
        atlas.pushPrice(int256(uint256(m)) * 1e10);
        apro.pushPrice(int256(uint256(p)));
        fb.pushPrice(int256(uint256(f)));
        if (!mainUp) _down(atlas);
        if (!pivotUp) _down(apro);
        if (!fbUp) _down(fb);
        try withFb.read() returns (uint256 price, uint256, ResilientFeed.Choice c, bool) {
            if (c == ResilientFeed.Choice.Main) {
                assertEq(price, uint256(m) * 1e10);
                assertTrue(withFb.agrees(price, uint256(p) * 1e10));
            } else if (c == ResilientFeed.Choice.Fallback) {
                assertEq(price, uint256(f) * 1e10);
                assertTrue(withFb.agrees(price, uint256(p) * 1e10));
            } else {
                assertEq(price, uint256(m) * 1e10);
                assertTrue(withFb.agrees(price, uint256(f) * 1e10));
            }
        } catch {}
    }
}

/// @notice The real LeveragePool priced by a ResilientFeed (Atlas-like main, APRO-like pivot, no fallback).
contract ResilientFeedPoolTest is CoreFixture {
    MockFeed internal pivot;
    ResilientFeed internal rf;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        pivot = new MockFeed(8, "PIVOT", int256(P0 / 1e10), address(this));
        rf = new ResilientFeed(
            "RESILIENT mNVDAB/USD",
            address(feed),
            address(pivot),
            address(0),
            [uint256(1 days), 2 hours, 0],
            0.95e18,
            1.05e18
        );
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(rf), false);
    }

    function test_mint_mainFresh_pivotHourOld_works() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 1 hours);
        feed.pushPrice(int256(P0)); // main fresh; the pivot is 1 h old, like APRO between updates
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(sUSD.balanceOf(alice), 99.9e18);
    }

    function test_mint_mainStale_stopsAtTheCore() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 121);
        pivot.pushPrice(int256(P0 / 1e10)); // a fresh pivot does not make an old main fresh
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.mintDollar(1e18, 0, alice);
    }

    function test_mint_mainWrong_stops() public {
        _fund(alice, 10e18, address(pool));
        feed.pushPrice(int256(P0 * 110 / 100)); // main 10% above the pivot
        vm.prank(alice);
        vm.expectRevert(OracleLib.BadPrice.selector);
        pool.mintDollar(1e18, 0, alice);
    }

    function test_mint_pivotDown_stops() public {
        _fund(alice, 10e18, address(pool));
        vm.mockCallRevert(address(pivot), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "No access");
        vm.prank(alice);
        vm.expectRevert(OracleLib.BadPrice.selector);
        pool.mintDollar(1e18, 0, alice);
    }

    function test_redeemPair_worksWhenTheFeedRefuses() public {
        // Pair exit needs no price (SPEC-CORE), so users can still leave when the feed refuses.
        vm.mockCallRevert(address(pivot), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "No access");
        (bool ok,) = address(rf).staticcall(abi.encodeWithSignature("latestRoundData()"));
        assertFalse(ok, "the feed refuses");
        vm.prank(carol);
        sUSD.transfer(vault, 1000e18);
        vm.prank(vault);
        (uint256 sIn, uint256 out,) = pool.redeemPair(100e18, vault, 19.96e18, 0, vault);
        assertEq(sIn, 1000e18);
        assertEq(out, 19.96e18);
    }
}
