// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {PriceGuardLib} from "../../../src/libraries/PriceGuardLib.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";

/// @notice The real LeveragePool priced by a MedianFeed of three sources.
contract MedianFeedPoolTest is CoreFixture {
    MockFeed internal b;
    MockFeed internal c;
    MedianFeed internal median;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 days, 1 days, 1 days);
        median = new MedianFeed("MEDIAN mNVDAB/USD", f, t, 2, 200, 100);
        // The switch goes through the timelock in production.
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(median), false);
        assertEq(risk.config(address(stock)).feed, address(median));
    }

    function _all(uint256 p) internal {
        feed.pushPrice(int256(p));
        b.pushPrice(int256(p / 1e10));
        c.pushPrice(int256(p / 1e10));
    }

    function test_mint_usesTheMedian() public {
        _fund(alice, 10e18, address(pool));
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(sUSD.balanceOf(alice), 99.9e18, "1 bStock at $100, minus the 0.1% fee");
    }

    function test_mint_oneManipulatedFeedChangesNothing() public {
        _fund(alice, 10e18, address(pool));
        // One source says the stock doubled. With one feed this would trip the jump guard or pay out 2x.
        c.pushPrice(int256(2 * P0 / 1e10));
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(sUSD.balanceOf(alice), 99.9e18, "still priced at $100");
    }

    function test_mint_stopsWhenTwoFeedsAreDown() public {
        _fund(alice, 10e18, address(pool));
        vm.mockCallRevert(address(b), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "down");
        vm.mockCallRevert(address(c), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "down");
        vm.prank(alice);
        vm.expectRevert(OracleLib.BadPrice.selector);
        pool.mintDollar(1e18, 0, alice);
    }

    /// @dev All three sources are live (1 day max age), so the answer is as old as the oldest of them.
    ///      Refreshing one lagging source is not enough while another still lags.
    function test_mint_coreAgeCheckStillApplies() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 121);
        feed.pushPrice(int256(P0)); // only one source is fresh; the other two are 121 s old
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.mintDollar(1e18, 0, alice);
        b.pushPrice(int256(P0 / 1e10));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.mintDollar(1e18, 0, alice);
        c.pushPrice(int256(P0 / 1e10));
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
    }

    function test_jumpGuard_stillWorksOnTheMedian() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 60);
        _all(P0 * 120 / 100); // all three agree on a 20% jump
        vm.prank(alice);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.mintDollar(1e18, 0, alice);
    }
}
