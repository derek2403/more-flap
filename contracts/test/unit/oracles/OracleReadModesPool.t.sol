// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import "../periphery/MarketFactoryBase.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {IRiskConfig} from "../../../src/interfaces/IRiskConfig.sol";
import {MedianFeed} from "../../../src/oracles/MedianFeed.sol";
import {ResilientFeed} from "../../../src/oracles/ResilientFeed.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";

/// @notice The real LeveragePool on a MedianFeed, under each of the pool's three read modes:
///         mints (at most 120 s old), sUSD redeems (at most 24 h old) and reads of any age.
contract MedianReadModesPoolTest is CoreFixture {
    MockFeed internal b;
    MockFeed internal c;
    MedianFeed internal median;
    uint256 internal start;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
        median = _make(1 hours, 1 hours, 1 hours);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(median), false);
        start = block.timestamp;
    }

    function _make(uint256 ta, uint256 tb, uint256 tc) internal returns (MedianFeed) {
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (ta, tb, tc);
        return new MedianFeed("MEDIAN mNVDAB/USD", f, t, 2, 200, 100);
    }

    /// @dev Formerly the median reverted after its sources' max age and sUSD redeems failed with `BadPrice`.
    ///      Now the pool's own 24 h rule decides: three hours of silence still allow a redeem (with the stale
    ///      spread), and mints are refused for age.
    function test_redeemMode_quietSources_redeemWorks_mintRefused() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(start + 3 hours);
        vm.prank(carol);
        (uint256 out,) = pool.redeemDollar(100e18, 0, 0, carol);
        assertGt(out, 0);
        assertLt(out, 1e18, "$100 of sUSD at $100, less fees and the stale spread");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 3 hours, 120));
        pool.mintDollar(1e18, 0, alice);
        vm.warp(start + 1 days + 1);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 1 days + 1, 1 days));
        pool.redeemDollar(100e18, 0, 0, carol);
    }

    /// @dev Reads of any age keep working, and the pool shows the honest age.
    function test_anyAgeMode_stateAndAccrualKeepWorking() public {
        vm.warp(start + 3 days);
        PoolState memory s = pool.state();
        assertEq(s.price, P0);
        assertEq(s.priceUpdatedAt, start);
        assertFalse(s.redeemPriceFresh);
        assertFalse(s.mintPriceFresh);
        pool.accrue();
        pool.pokePrice();
    }

    /// @dev Formerly a quiet median could not be read, so `setFeed` skipped its 2% continuity check and accepted
    ///      any new feed. Now the old answer is still readable and the check applies.
    function test_setFeed_continuityStillChecked_whenSourcesAreQuiet() public {
        vm.warp(start + 3 days);
        MockFeed off = new MockFeed(18, "OFF", int256(P0 * 105 / 100), address(this));
        vm.prank(address(timelock));
        vm.expectRevert(IRiskConfig.FeedMismatch.selector);
        risk.setFeed(address(stock), address(off), false);
    }

    /// @dev Mint mode. A source with a long max age that lags makes every answer as old as it; a short max age
    ///      keeps it out of the live tier while it lags, and the two fresh sources (within the 1% pair bound)
    ///      price the mint.
    function test_mintMode_maxAgeDecidesWhetherALaggingSourceCounts() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(start + 121);
        feed.pushPrice(int256(P0));
        b.pushPrice(int256(P0 / 1e10)); // c lags by 121 s
        MedianFeed shortC = _make(1 hours, 1 hours, 60);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(shortC), false);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);

        vm.warp(block.timestamp + 1);
        MedianFeed longC = _make(1 hours, 1 hours, 1 hours);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(longC), false);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 122, 120));
        pool.mintDollar(1e18, 0, alice);
    }

    /// @dev One source down and one 3% liar: the old median priced the mint at +1.5%; now there is no price.
    function test_mintMode_oneDownOneLiar_noPrice() public {
        _fund(alice, 10e18, address(pool));
        vm.mockCallRevert(address(b), abi.encodeWithSelector(MockFeed.latestRoundData.selector), "down");
        c.pushPrice(int256(P0 * 103 / 100 / 1e10));
        vm.prank(alice);
        vm.expectRevert(OracleLib.BadPrice.selector);
        pool.mintDollar(1e18, 0, alice);
    }
}

/// @notice The real LeveragePool on a ResilientFeed whose pivot goes quiet.
contract ResilientReadModesPoolTest is CoreFixture {
    MockFeed internal pivot;
    ResilientFeed internal rf;
    uint256 internal start;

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
        start = block.timestamp;
    }

    /// @dev Formerly a pivot past its max age made every read revert. Now the fresh main price is still
    ///      checked, but carries the pivot's time: mints are refused for age, sUSD redeems within 24 h work.
    function test_pivotPastMaxAge_mintRefused_redeemWorks() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(start + 3 hours);
        feed.pushPrice(int256(P0));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 3 hours, 120));
        pool.mintDollar(1e18, 0, alice);
        vm.prank(carol);
        (uint256 out,) = pool.redeemDollar(100e18, 0, 0, carol);
        assertGt(out, 0);
        assertEq(pool.state().priceUpdatedAt, start, "the pivot's time");
    }
}

/// @notice The factory reads a market as broken once its price is older than `staleFeedPeriod`. A feed that
///         reverts shows a zero time, which counts as stale at once.
contract MedianBrokenCloseTest is MarketFactoryBase {
    address internal p;
    uint256 internal start;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        MockFeed b = new MockFeed(8, "B", int256(P0 / 1e10), address(this));
        MockFeed c = new MockFeed(8, "C", int256(P0 / 1e10), address(this));
        address[] memory f = new address[](3);
        (f[0], f[1], f[2]) = (address(feed), address(b), address(c));
        uint256[] memory t = new uint256[](3);
        (t[0], t[1], t[2]) = (1 hours, 1 hours, 1 hours);
        MedianFeed m = new MedianFeed("MEDIAN mNVDAB/USD", f, t, 2, 200, 100);
        vm.prank(address(timelock));
        risk.setFeed(address(stock), address(m), false);
        start = block.timestamp;
    }

    /// @dev Formerly two quiet hours made the median revert, and anyone could then close the market as broken.
    ///      Now the honest old time is shown, and only `staleFeedPeriod` (14 days) of silence allows it.
    function test_quietSources_doNotMakeTheMarketBroken() public {
        vm.warp(start + 2 hours);
        IMarketFactory.CloseStatus memory s = factory.closeStatus(p);
        assertFalse(s.stale);
        assertEq(s.priceAge, 2 hours);
        vm.expectRevert(IMarketFactory.NotBroken.selector);
        factory.closeBroken(p);

        vm.warp(start + 14 days + 1);
        assertTrue(factory.closeStatus(p).stale);
        factory.closeBroken(p);
        assertEq(uint8(factory.marketInfo(p).reason), uint8(IMarketFactory.CloseReason.Broken));
    }
}
