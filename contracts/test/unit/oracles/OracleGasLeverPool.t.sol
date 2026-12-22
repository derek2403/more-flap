// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import "../periphery/MarketFactoryBase.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {ResilientFeed} from "../../../src/oracles/ResilientFeed.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";
import {HeavyFeed} from "./OracleMocks.sol";

/// @notice The pool treats a failed feed read as "no price" (OracleLib.tryReadFeed). A caller who could make the
///         feed fail by choosing its gas limit, and still finish the transaction, would get the no-price branch on
///         demand: funding accrued without the equity clamp, or a market closed as broken. These tests sweep the
///         caller's gas limit on the real pool and factory and check that no gas limit gets there.
contract OracleGasLeverAccrueTest is CoreFixture {
    uint256 internal constant P_LOW = 50.0001e18; // equity $0.02, a year of funding would be about $800

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        _stake(carol, 10_000e18);
    }

    function _median3() internal returns (MedianFeed m, MockFeed b, MockFeed c) {
        b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 1 hours);
        m = new MedianFeed("M", f, t, 2, 200, 100);
    }

    /// @dev One `accrue()` with `g` gas, undone afterwards. A success must respect the equity clamp.
    function _try(uint256 g, uint256 s0, uint256 e) internal returns (bool success) {
        uint256 snap = vm.snapshotState();
        (success,) = address(pool).call{gas: g}(abi.encodeCall(pool.accrue, ()));
        if (success) assertLe(sUSD.totalSupply() - s0, e, "funding above the equity clamp");
        vm.revertToState(snap);
    }

    /// @dev Finds the smallest gas limit that succeeds (coarse), then tries every `fine` step in the `window`
    ///      below it, where a failed feed read leaves the callers the most gas.
    function _sweep(uint256 from, uint256 coarse, uint256 window, uint256 fine) internal returns (uint256 first) {
        uint256 e = uint256(pool.state().equityUsd);
        assertEq(e, 0.02e18);
        uint256 s0 = sUSD.totalSupply();
        for (uint256 g = from; first == 0; g += coarse) {
            if (_try(g, s0, e)) first = g;
        }
        assertGt(first, from, "the smallest limit already succeeds");
        for (uint256 g = first - window; g < first; g += fine) {
            _try(g, s0, e);
        }
        emit log_named_uint("first coarse success", first);
    }

    /// @dev Three cheap sources: the read needs about 210k gas available at each source call.
    function test_accrueGasSweep_median3_neverSkipsTheClamp() public {
        (MedianFeed m, MockFeed b, MockFeed c) = _median3();
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
        _looseGuard();
        vm.warp(block.timestamp + 365 days);
        feed.pushPrice(int256(P_LOW));
        b.pushPrice(int256(P_LOW / 1e10));
        c.pushPrice(int256(P_LOW / 1e10));
        _sweep(60_000, 5000, 20_000, 20);
    }

    /// @dev Worst case for the defence: five sources that each spend 100k gas per answer, so the feed has
    ///      already used a lot of gas when its last source call fails, and the callers keep more of it.
    function test_accrueGasSweep_heavySources_neverSkipsTheClamp() public {
        address[] memory f = new address[](5);
        f[0] = address(feed);
        HeavyFeed[] memory h = new HeavyFeed[](4);
        for (uint256 i; i < 4; ++i) {
            h[i] = new HeavyFeed(int256(P0 / 1e10));
            f[i + 1] = address(h[i]);
        }
        uint256[] memory t = new uint256[](5);
        for (uint256 i; i < 5; ++i) {
            t[i] = 1 hours;
        }
        MedianFeed m = new MedianFeed("M", f, t, 3, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
        _looseGuard();
        vm.warp(block.timestamp + 365 days);
        feed.pushPrice(int256(P_LOW));
        for (uint256 i; i < 4; ++i) {
            h[i].set(int256(P_LOW / 1e10));
        }
        _sweep(200_000, 20_000, 20_000, 100);
    }

    /// @dev The same sweep on a ResilientFeed (main, pivot, fallback).
    function test_accrueGasSweep_resilient_neverSkipsTheClamp() public {
        MockFeed pv = new MockFeed(8, "P", int256(P0 / 1e10), address(this));
        MockFeed fb = new MockFeed(8, "F", int256(P0 / 1e10), address(this));
        ResilientFeed rf = new ResilientFeed(
            "R", address(feed), address(pv), address(fb), [uint256(1 days), 1 days, 1 days], 0.95e18, 1.05e18
        );
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(rf), false);
        _looseGuard();
        vm.warp(block.timestamp + 365 days);
        feed.pushPrice(int256(P_LOW));
        pv.pushPrice(int256(P_LOW / 1e10));
        fb.pushPrice(int256(P_LOW / 1e10));
        _sweep(60_000, 5000, 20_000, 20);
    }
}

/// @notice A failed read makes `pool.state()` report a zero time, which the factory reads as a stale feed. No gas
///         limit may let `closeBroken` succeed on a market whose sources are fresh.
contract OracleGasLeverCloseTest is MarketFactoryBase {
    address internal p;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
    }

    /// @dev `closeBroken` with every `step` gas limit from `from` to `to`: it must never succeed.
    function _sweep(uint256 from, uint256 to, uint256 step) internal returns (uint256 notBroken) {
        for (uint256 g = from; g <= to; g += step) {
            uint256 snap = vm.snapshotState();
            (bool success, bytes memory ret) = address(factory).call{gas: g}(abi.encodeCall(factory.closeBroken, (p)));
            assertFalse(success, "closed as broken by choosing the gas limit");
            if (ret.length >= 4 && bytes4(ret) == IMarketFactory.NotBroken.selector) ++notBroken;
            vm.revertToState(snap);
        }
    }

    function test_closeBrokenGasSweep_median3() public {
        MockFeed b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        MockFeed c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 1 hours);
        MedianFeed m = new MedianFeed("M", f, t, 2, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
        assertGt(_sweep(60_000, 600_000, 100), 0);
    }

    function test_closeBrokenGasSweep_heavySources() public {
        address[] memory f = new address[](5);
        f[0] = address(feed);
        for (uint256 i; i < 4; ++i) {
            f[i + 1] = address(new HeavyFeed(int256(P0 / 1e10)));
        }
        uint256[] memory t = new uint256[](5);
        for (uint256 i; i < 5; ++i) {
            t[i] = 1 hours;
        }
        MedianFeed m = new MedianFeed("M", f, t, 3, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
        assertGt(_sweep(1_000_000, 1_700_000, 1000), 0);
    }
}
