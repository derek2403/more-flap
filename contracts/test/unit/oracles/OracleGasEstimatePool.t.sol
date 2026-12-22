// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";

/// @notice Gas estimation against the pool's reads that tolerate "no price" (`pokePrice`, `accrue`).
///         A wallet or keeper estimates a gas limit from the gas a call uses (eth_estimateGas). If a feed needs much
///         more gas available than it uses, a limit near the gas used makes the feed read fail, the pool takes the
///         "no price" branch, and the call still succeeds: the price is silently not observed.
///         These tests record the current behaviour of the exact-gas FeedReader (an open owner decision); a pool-side
///         fix that reverts on too little gas for a feed read would turn the second one around.
contract OracleGasEstimatePoolTest is CoreFixture {
    MockFeed internal b;
    MockFeed internal c;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
    }

    function _useMedian() internal {
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 1 hours);
        MedianFeed m = new MedianFeed("M", f, t, 2, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
    }

    /// @dev A 20% move inside the step window: the guard needs `pokePrice` to record it before it can be
    ///      confirmed.
    function _jump() internal {
        vm.warp(block.timestamp + 60);
        feed.pushPrice(int256(P0 * 120 / 100));
        b.pushPrice(int256(P0 * 120 / 100 / 1e10));
        c.pushPrice(int256(P0 * 120 / 100 / 1e10));
    }

    /// @dev Gas `pokePrice` uses with a generous limit, then whether it records the jump with `mul / 100` of that
    ///      (plus the 63/64 margin estimators add).
    function _pokeAt(uint256 mul) internal returns (uint256 used, bool ok, bool recorded) {
        uint256 snap = vm.snapshotState();
        uint256 g = gasleft();
        (ok,) = address(pool).call{gas: 10_000_000}(abi.encodeCall(pool.pokePrice, ()));
        used = g - gasleft();
        assertTrue(ok);
        assertGt(pool.jumpSeenAt(), 0, "a generous limit records the jump");
        vm.revertToState(snap);
        uint256 limit = (used * mul / 100 + 2300) * 64 / 63;
        (ok,) = address(pool).call{gas: limit}(abi.encodeCall(pool.pokePrice, ()));
        recorded = pool.jumpSeenAt() > 0;
    }

    /// @dev Reference: with a plain feed, a limit of the gas used plus 5% records the jump.
    function test_plainFeed_estimatedLimitRecordsTheJump() public {
        _jump();
        (uint256 used, bool ok, bool recorded) = _pokeAt(105);
        emit log_named_uint("pokePrice gas used, plain feed", used);
        assertTrue(ok);
        assertTrue(recorded);
    }

    /// @dev With a MedianFeed, `pokePrice` at the gas it uses plus 5% still succeeds, but records nothing. (A sweep
    ///      showed that every limit below about 1.66 times the gas used behaves this way.)
    function test_median_estimatedLimitSilentlySkipsTheObservation() public {
        _useMedian();
        _jump();
        (uint256 used, bool ok, bool recorded) = _pokeAt(105);
        emit log_named_uint("pokePrice gas used, median", used);
        assertTrue(ok, "the call succeeds");
        assertFalse(recorded, "but the jump is not recorded");
    }
}
