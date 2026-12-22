// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {PythFeedAdapter} from "../../../src/oracles/PythFeedAdapter.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";
import {MonotonicPyth} from "./OracleMocks.sol";

/// @notice A Pyth source can be updated by anyone, so anyone can choose whether it takes part in a MedianFeed
///         answer: install a newer signed update to bring it in, install one with a wide confidence interval
///         (or let it age past the adapter's `maxAge`) to take it out. These tests bound what that choice is worth.
contract OracleSourceChoiceTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    bytes32 internal constant ID = bytes32(uint256(1));
    MockFeed internal a;
    MockFeed internal b;
    MonotonicPyth internal pyth;
    PythFeedAdapter internal adapter;
    MedianFeed internal m;

    function setUp() public {
        vm.warp(T0);
        a = new MockFeed(8, "A", 100e8, address(this));
        b = new MockFeed(8, "B", 100e8, address(this));
        pyth = new MonotonicPyth();
        adapter = new PythFeedAdapter(address(pyth), ID, 100, 120, "PYTH");
        _push(100e8, 0, T0);
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(a), address(b), address(adapter));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 120);
        m = new MedianFeed("M", f, t, 2, 200, 100);
    }

    function _push(int64 price, uint64 conf, uint256 publishTime) internal {
        bytes[] memory d = new bytes[](1);
        d[0] = abi.encode(price, conf, int32(-8), publishTime);
        pyth.updatePriceFeeds{value: 1}(d);
    }

    /// @dev B lags 0.8% above. With Pyth in, the median is $100. Anyone can take Pyth out with a newer signed
    ///      update whose confidence is too wide; the answer is then the A/B pair's average, $100.40, still live.
    ///      The move is bounded by half of `degradedDeviationBps` (0.5%).
    function test_anyoneCanTakeAPythSourceOut_moveIsBoundedByHalfTheDegradedBound() public {
        b.pushPrice(100.8e8);
        (uint256 withPyth,, uint256 used,) = m.read();
        assertEq(withPyth, 100e18);
        assertEq(used, 3);

        vm.warp(T0 + 1);
        _push(100e8, 2e8, T0 + 1); // signed, newer, confidence 2% > 1%
        (uint256 without,, uint256 used2, bool live) = m.read();
        assertEq(used2, 2);
        assertTrue(live, "still the live tier: fresh enough for mints");
        assertEq(without, 100.4e18);
        assertLe((without - withPyth) * 10_000, m.degradedDeviationBps() * withPyth / 2, "at most half the bound");
    }

    /// @dev Past the 1% pair bound the choice gives no price at all instead of a worse one.
    function test_takingPythOut_pairTooFarApart_noPrice() public {
        b.pushPrice(101.5e8);
        (uint256 withPyth,,,) = m.read();
        assertEq(withPyth, 100e18);
        vm.warp(T0 + 1);
        _push(100e8, 2e8, T0 + 1);
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.DegradedSpread.selector, 150, 100));
        m.read();
    }
}
