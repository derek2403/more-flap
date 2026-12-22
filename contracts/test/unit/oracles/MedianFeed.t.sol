// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {PythFeedAdapter, IPythLike} from "../../../src/oracles/PythFeedAdapter.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";

/// @dev A feed that always reverts.
contract RevertingFeed {
    function decimals() external pure returns (uint8) {
        return 8;
    }

    function latestRoundData() external pure returns (uint80, int256, uint256, uint256, uint80) {
        revert("down");
    }
}

/// @dev A feed that returns too few bytes.
contract ShortFeed {
    function decimals() external pure returns (uint8) {
        return 8;
    }

    fallback() external {
        assembly {
            mstore(0, 1)
            return(0, 32)
        }
    }
}

/// @dev A feed that burns all the gas it gets.
contract GasBurnFeed {
    function decimals() external pure returns (uint8) {
        return 8;
    }

    function latestRoundData() external pure returns (uint80, int256, uint256, uint256, uint80) {
        while (true) {}
        return (0, 0, 0, 0, 0);
    }
}

/// @dev Stands in for the Pyth contract.
contract MockPyth {
    IPythLike.Price internal _p;
    uint256 public fee = 1;

    function set(int64 price, uint64 conf, int32 expo, uint256 publishTime) external {
        _p = IPythLike.Price(price, conf, expo, publishTime);
    }

    function getPriceUnsafe(bytes32) external view returns (IPythLike.Price memory) {
        return _p;
    }

    function getUpdateFee(bytes[] calldata) external view returns (uint256) {
        return fee;
    }

    function updatePriceFeeds(bytes[] calldata) external payable {
        require(msg.value == fee, "fee");
        _p.publishTime = block.timestamp;
    }
}

contract MedianFeedTest is Test {
    uint256 internal constant T0 = 1_700_000_000;
    MockFeed internal a; // like Atlas: 18 decimals
    MockFeed internal b; // like Chainlink: 8 decimals
    MockFeed internal c; // a third source: 8 decimals
    MedianFeed internal m;

    function setUp() public {
        vm.warp(T0);
        a = new MockFeed(18, "A", 130e18, address(this));
        b = new MockFeed(8, "B", 131e8, address(this));
        c = new MockFeed(8, "C", 132e8, address(this));
        m = _make(_three(), 2, 200);
    }

    function _three() internal view returns (address[] memory f) {
        f = new address[](3);
        f[0] = address(a);
        f[1] = address(b);
        f[2] = address(c);
    }

    function _ages(uint256 n, uint256 age) internal pure returns (uint256[] memory t) {
        t = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            t[i] = age;
        }
    }

    function _make(address[] memory f, uint256 minSources, uint256 devBps) internal returns (MedianFeed) {
        return new MedianFeed("MEDIAN NVDAB/USD", f, _ages(f.length, 1 days), minSources, devBps, devBps / 2);
    }

    function _answer(MedianFeed feed) internal view returns (int256 answer, uint256 updatedAt) {
        (, answer,, updatedAt,) = feed.latestRoundData();
    }

    // ------------------------------------------------------------------
    // Configuration
    // ------------------------------------------------------------------

    function test_config_rejectsBadSettings() public {
        address[] memory f = _three();
        uint256[] memory t = _ages(3, 1 days);

        address[] memory one = new address[](1);
        one[0] = address(a);
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", one, _ages(1, 1 days), 1, 200, 100); // one source

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 1, 200, 100); // minSources below 2

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 4, 200, 100); // minSources above the count

        address[] memory four = new address[](4);
        (four[0], four[1], four[2]) = (address(a), address(b), address(c));
        four[3] = address(new MockFeed(8, "D", 130e8, address(this)));
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", four, _ages(4, 1 days), 2, 200, 100); // 2 of 4 is not a majority

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 5, 2); // deviation too small

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 2001, 100); // deviation too large

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, _ages(2, 1 days), 2, 200, 100); // length mismatch

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, _ages(3, 0), 2, 200, 100); // zero max age

        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, _ages(3, 8 days), 2, 200, 100); // max age too long

        f[2] = address(a);
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 200, 100); // duplicate source

        f[2] = address(0xBEEF);
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 200, 100); // source without code

        f[2] = address(new MockFeed(19, "E", 1, address(this)));
        vm.expectRevert(MedianFeed.BadConfig.selector);
        new MedianFeed("x", f, t, 2, 200, 100); // more than 18 decimals
    }

    function test_config_views() public view {
        assertEq(m.decimals(), 18);
        assertEq(m.sourceCount(), 3);
        assertEq(m.minSources(), 2);
        assertEq(m.maxDeviationBps(), 200);
        assertEq(m.degradedDeviationBps(), 100);
        (address f, uint256 scale, uint256 maxAge) = m.source(1);
        assertEq(f, address(b));
        assertEq(scale, 1e10);
        assertEq(maxAge, 1 days);
    }

    // ------------------------------------------------------------------
    // Median
    // ------------------------------------------------------------------

    function test_median_ofThree_mixedDecimals() public view {
        (int256 answer, uint256 at) = _answer(m);
        assertEq(answer, 131e18, "middle of 130, 131, 132");
        assertEq(at, T0);
    }

    function test_median_oneBadFeedCannotMoveIt() public {
        // The example from the design: an average would give $174.
        c.pushPrice(260e8);
        (int256 answer,) = _answer(m);
        assertEq(answer, 130.5e18, "260 is dropped; median of 130 and 131");
        (,, uint256 used, bool live) = m.read();
        assertEq(used, 2);
        assertTrue(live);
    }

    function test_median_oneLowFeedCannotMoveIt() public {
        a.pushPrice(1e18);
        (int256 answer,) = _answer(m);
        assertEq(answer, 131.5e18, "1 is dropped; median of 131 and 132");
    }

    function test_median_evenCount() public {
        address[] memory f = new address[](4);
        (f[0], f[1], f[2]) = (address(a), address(b), address(c));
        f[3] = address(new MockFeed(8, "D", 133e8, address(this)));
        MedianFeed m4 = _make(f, 3, 200);
        (int256 answer,) = _answer(m4);
        assertEq(answer, 131.5e18);
    }

    // ------------------------------------------------------------------
    // Failure of sources
    // ------------------------------------------------------------------

    function test_staleSourceIsSkipped() public {
        address[] memory f = _three();
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 days, 1 hours, 1 days);
        MedianFeed m2 = new MedianFeed("x", f, t, 2, 200, 100);
        vm.warp(T0 + 2 hours);
        a.pushPrice(130e18);
        c.pushPrice(131e8);
        (uint256 price, uint256 at, uint256 used, bool live) = m2.read();
        assertEq(price, 130.5e18, "b is 2 h old and out of the live tier; median of 130 and 131");
        assertEq(at, T0 + 2 hours, "the time of the two live sources");
        assertEq(used, 2);
        assertTrue(live);
        (bool ok, bool bLive,,) = m2.readSource(1);
        assertTrue(ok, "still usable at any age");
        assertFalse(bLive);
    }

    /// @dev Formerly reverted. The feed no longer refuses on age alone: it falls back to every usable source
    ///      and reports the oldest time used, so the pool's own age rules decide.
    function test_twoStaleSources_returnTheOldAnswerHonestly() public {
        address[] memory f = _three();
        MedianFeed m2 = new MedianFeed("x", f, _ages(3, 1 hours), 2, 200, 100);
        vm.warp(T0 + 2 hours);
        a.pushPrice(130e18);
        (uint256 price, uint256 at, uint256 used, bool live) = m2.read();
        assertEq(price, 131e18, "median of 130 (fresh), 131 and 132 (2 h old)");
        assertEq(at, T0, "the oldest source used");
        assertEq(used, 3);
        assertFalse(live, "any-age tier");
    }

    function test_sourcesThatDisagree_revert() public {
        // 100, 131, 160: every source is more than 2% from the median of 131, except 131 itself.
        a.pushPrice(100e18);
        c.pushPrice(160e8);
        vm.expectRevert(abi.encodeWithSelector(MedianFeed.NotEnoughSources.selector, 1, 2));
        m.latestRoundData();
    }

    function test_brokenSourcesAreSkipped() public {
        address[] memory f = new address[](5);
        (f[0], f[1], f[2]) = (address(a), address(b), address(c));
        f[3] = address(new RevertingFeed());
        f[4] = address(new ShortFeed());
        MedianFeed m5 = _make(f, 3, 200);
        (int256 answer,) = _answer(m5);
        assertEq(answer, 131e18);
    }

    function test_gasBurningSourceIsSkipped() public {
        address[] memory f = _three();
        f[2] = address(new GasBurnFeed());
        MedianFeed m2 = _make(f, 2, 200);
        uint256 g = gasleft();
        (int256 answer,) = _answer(m2);
        assertEq(answer, 130.5e18);
        assertLt(g - gasleft(), 300_000, "the bad source uses at most SOURCE_GAS");
    }

    function test_futureTimestamp_isSkipped() public {
        vm.warp(T0 + 100);
        a.pushPrice(130e18);
        b.pushPrice(131e8);
        c.pushPrice(132e8);
        // A source cannot report a future time through MockFeed, so mock the call.
        vm.mockCall(
            address(c),
            abi.encodeWithSelector(MockFeed.latestRoundData.selector),
            abi.encode(uint80(9), int256(132e8), block.timestamp + 1, block.timestamp + 1, uint80(9))
        );
        (,, uint256 used,) = m.read();
        assertEq(used, 2);
    }

    // ------------------------------------------------------------------
    // Timestamp
    // ------------------------------------------------------------------

    /// @dev Formerly the second newest (T0 + 100). Now the oldest of the sources used, so no price behind the
    ///      answer is older than the age the pool checks.
    function test_updatedAt_isTheOldestUsed() public {
        vm.warp(T0 + 100);
        a.pushPrice(130e18); // T0 + 100
        vm.warp(T0 + 200);
        b.pushPrice(131e8); // T0 + 200; c stays at T0
        (, uint256 at) = _answer(m);
        assertEq(at, T0, "oldest of T0, T0+100, T0+200");
    }

    // ------------------------------------------------------------------
    // Fuzz: the answer stays between the honest prices while at most one source lies
    // ------------------------------------------------------------------

    function testFuzz_oneLiarOfThree(uint256 honest, uint256 spreadBps, uint256 lie, uint8 who) public {
        honest = bound(honest, 1e8, 1e14); // $1 to $1,000,000 with 8 decimals
        spreadBps = bound(spreadBps, 0, 99); // honest sources within 0.99% of each other
        lie = bound(lie, 1, type(uint64).max);
        uint256 hi = honest + (honest * spreadBps) / 10_000;
        MockFeed[3] memory s = [a, b, c];
        uint8 liar = who % 3;
        uint256 k;
        for (uint8 i; i < 3; ++i) {
            uint256 dec = i == 0 ? 1e10 : 1;
            uint256 v = i == liar ? lie : (k++ == 0 ? honest : hi);
            s[i].pushPrice(int256(v * dec));
        }
        (int256 answer,) = _answer(m);
        assertGe(uint256(answer), honest * 1e10, "not below the honest range");
        assertLe(uint256(answer), hi * 1e10, "not above the honest range");
    }

    // ------------------------------------------------------------------
    // Pyth adapter
    // ------------------------------------------------------------------

    function test_pythAdapter_scalesAndChecks() public {
        MockPyth pyth = new MockPyth();
        PythFeedAdapter p = new PythFeedAdapter(address(pyth), bytes32(uint256(1)), 100, 1 hours, "PYTH NVDA/USD");
        pyth.set(13_100_000, 10_000, -5, block.timestamp); // $131.00000, conf 0.076%
        (, int256 answer,, uint256 at,) = p.latestRoundData();
        assertEq(answer, 131e18);
        assertEq(at, block.timestamp);

        pyth.set(13_100_000, 200_000, -5, block.timestamp); // conf 1.5%
        vm.expectRevert(abi.encodeWithSelector(PythFeedAdapter.WideConfidence.selector, 152, 100));
        p.latestRoundData();

        pyth.set(0, 0, -5, block.timestamp);
        vm.expectRevert(PythFeedAdapter.BadPrice.selector);
        p.latestRoundData();

        pyth.set(1, 0, 1, block.timestamp);
        vm.expectRevert(PythFeedAdapter.BadPrice.selector);
        p.latestRoundData();

        vm.expectRevert(PythFeedAdapter.BadConfig.selector);
        new PythFeedAdapter(address(pyth), bytes32(uint256(1)), 0, 1 hours, "x");
        vm.expectRevert(PythFeedAdapter.BadConfig.selector);
        new PythFeedAdapter(address(0xBEEF), bytes32(uint256(1)), 100, 1 hours, "x");
    }

    function test_pythAdapter_insideMedian_andUpdate() public {
        MockPyth pyth = new MockPyth();
        PythFeedAdapter p = new PythFeedAdapter(address(pyth), bytes32(uint256(1)), 100, 1 hours, "PYTH NVDA/USD");
        pyth.set(13_200_000, 1000, -5, T0 - 2 hours); // 2 h old
        address[] memory f = _three();
        f[2] = address(p);
        MedianFeed m2 = new MedianFeed("x", f, _ages(3, 1 hours), 2, 200, 100);
        (,, uint256 used, bool live) = m2.read();
        assertEq(used, 2, "the adapter refuses a Pyth price older than its own max age");
        assertTrue(live);

        address caller = address(0xCA11);
        vm.deal(caller, 1 ether);
        vm.prank(caller);
        p.update{value: 10}(new bytes[](0));
        assertEq(caller.balance, 1 ether - 1, "only the fee is kept");
        (,, used,) = m2.read();
        assertEq(used, 3, "fresh Pyth is used");
    }
}
