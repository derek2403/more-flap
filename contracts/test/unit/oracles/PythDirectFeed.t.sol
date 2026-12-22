// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../periphery/MarketFactoryBase.sol";
import {PythFeedAdapter} from "../../../src/oracles/PythFeedAdapter.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {MonotonicPyth} from "./OracleMocks.sol";

/// @notice PythFeedAdapter refuses a price older than its own `maxAge`. That is right for a source of a
///         MedianFeed or ResilientFeed, which keep answering with an honest old time. Used directly as a pool's
///         feed it is not: `pool.state()` then shows a zero time, which the factory reads as a stale feed.
contract PythDirectFeedTest is MarketFactoryBase {
    bytes32 internal constant ID = bytes32(uint256(1));

    /// @dev Two minutes without a Pyth update and anyone may close the market as broken.
    function test_adapterAsThePoolFeed_quietPythMakesTheMarketBroken() public {
        address p = _open(alice);
        MonotonicPyth pyth = new MonotonicPyth();
        PythFeedAdapter adapter = new PythFeedAdapter(address(pyth), ID, 100, 120, "PYTH");
        bytes[] memory d = new bytes[](1);
        d[0] = abi.encode(int64(100e8), uint64(0), int32(-8), block.timestamp);
        pyth.updatePriceFeeds{value: 1}(d);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(adapter), false);

        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);
        vm.warp(block.timestamp + 121);
        assertEq(LeveragePool(p).state().priceUpdatedAt, 0, "no time at all");
        factory.closeBroken(p);
        assertEq(uint8(factory.marketInfo(p).reason), uint8(IMarketFactory.CloseReason.Broken));
    }

    /// @dev The same through a MedianFeed whose quorum needs the Pyth source (Atlas plus Pyth, 2 of 2, as in the
    ///      fork test): once Pyth is older than the adapter's `maxAge`, the median has one source at any age,
    ///      reverts, and anyone may close the market as broken. The push source alone is still answering.
    function test_medianWhoseQuorumNeedsPyth_quietPythMakesTheMarketBroken() public {
        address p = _open(alice);
        MonotonicPyth pyth = new MonotonicPyth();
        PythFeedAdapter adapter = new PythFeedAdapter(address(pyth), ID, 100, 120, "PYTH");
        bytes[] memory d = new bytes[](1);
        d[0] = abi.encode(int64(100e8), uint64(0), int32(-8), block.timestamp);
        pyth.updatePriceFeeds{value: 1}(d);
        address[] memory f = new address[](2);
        (f[0], f[1]) = (address(feed), address(adapter));
        uint256[] memory t = new uint256[](2);
        (t[0], t[1]) = (1 days, 120);
        MedianFeed m = new MedianFeed("M", f, t, 2, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);

        vm.warp(block.timestamp + 121);
        feed.pushPrice(int256(P0)); // the push source is fresh
        assertEq(LeveragePool(p).state().priceUpdatedAt, 0, "the median reverts");
        factory.closeBroken(p);
        assertEq(uint8(factory.marketInfo(p).reason), uint8(IMarketFactory.CloseReason.Broken));
    }
}
