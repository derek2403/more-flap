// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {IFlapConfig, QuotePrice} from "../../../src/launch/interfaces/IFlapConfig.sol";

/// @notice FlapConfig (TEST-PLAN U-FC01..U-FC03).
contract FlapConfigTest is LaunchFixture {
    function test_UFC01_roles() public {
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.setQuote(address(usd), address(0), 7200, 3600);
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.setQuote(address(usd), address(0), 7200, 3600);
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.setRoute(address(usd), address(stock), _route(address(usd), 0));
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.disableQuote(address(usd));
        vm.prank(guardian);
        fc.disableQuote(address(usd));
        assertFalse(fc.isQuoteSupported(address(usd)), "new launches only");
        (uint256 usdWad,) = fc.quoteUsd(address(usd), address(stock));
        assertEq(usdWad, 1e18, "live vaults still value it");
        vm.prank(multisig);
        fc.disableQuote(address(0));
        (uint256 bnb,) = fc.quoteUsd(address(0), address(stock));
        assertEq(bnb, 450e18);
        vm.expectRevert(IFlapConfig.BadFeed.selector);
        fc.quoteUsd(address(weth), address(stock));
        // bStock as its own quote
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.setStockQuoteEnabled(true);
        vm.prank(address(timelock));
        fc.setStockQuoteEnabled(true);
        assertTrue(fc.isQuoteSupported(address(stock)));
        assertTrue(fc.hasRoute(address(stock), address(stock)));
        (uint256 p,) = fc.quoteUsd(address(stock), address(stock));
        assertEq(p, P130);
        vm.prank(guardian);
        fc.setStockQuoteEnabled(false);
        assertFalse(fc.isQuoteSupported(address(stock)));
    }

    function test_UFC02_routes() public {
        vm.startPrank(address(timelock));
        SwapRoute memory r = _route(address(usd), 0);
        r.router = alice;
        vm.expectRevert(IFlapConfig.RouterNotAllowed.selector);
        fc.setRoute(address(usd), address(stock), r);
        r = _route(address(weth), 0);
        vm.expectRevert(IFlapConfig.BadPath.selector);
        fc.setRoute(address(usd), address(stock), r); // first token must be the quote
        r = _route(address(usd), 0);
        r.tokens[1] = address(weth);
        vm.expectRevert(IFlapConfig.BadPath.selector);
        fc.setRoute(address(usd), address(stock), r); // last token must be the stock
        r = _route(address(usd), 1);
        r.fees = new uint24[](2);
        vm.expectRevert(IFlapConfig.BadPath.selector);
        fc.setRoute(address(usd), address(stock), r);
        r = _route(address(usd), 1);
        r.fees[0] = 3000;
        vm.expectRevert(IFlapConfig.BadPath.selector);
        fc.setRoute(address(usd), address(stock), r);
        r = _route(address(usd), 0);
        r.maxSlippageBps = 301;
        vm.expectRevert(abi.encodeWithSelector(IFlapConfig.OutOfBounds.selector, bytes32("maxSlippageBps")));
        fc.setRoute(address(usd), address(stock), r);
        r = _route(address(usd), 0);
        r.maxChunkUsd = 9e18;
        vm.expectRevert(abi.encodeWithSelector(IFlapConfig.OutOfBounds.selector, bytes32("maxChunkUsd")));
        fc.setRoute(address(usd), address(stock), r);
        r = _route(address(usd), 1);
        fc.setRoute(address(usd), address(stock), r);
        vm.stopPrank();
        assertEq(fc.route(address(usd), address(stock)).kind, 1, "replaced, never removed");
        assertTrue(fc.isRouterAllowed(address(swap)));
        assertFalse(fc.isRouterAllowed(alice));
    }

    function test_UFC03_feedContinuity() public {
        MockFeed f2 = new MockFeed(8, "BNB / USD 2", 459.0e8, address(this)); // +2.0%
        MockFeed f3 = new MockFeed(8, "BNB / USD 3", 459.05e8, address(this)); // +2.01%
        vm.startPrank(address(timelock));
        vm.expectRevert(IFlapConfig.FeedMismatch.selector);
        fc.setQuote(address(0), address(f3), 7200, 3600);
        fc.setQuote(address(0), address(f2), 7200, 3600);
        vm.stopPrank();
        QuotePrice memory q = fc.quotePrice(address(0));
        assertEq(q.usdFeed, address(f2));
        assertEq(q.feedDecimals, 8);
        assertEq(q.quoteDecimals, 18);
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(IFlapConfig.OutOfBounds.selector, bytes32("convertMaxAge")));
        fc.setQuote(address(0), address(f2), 7200, 3601);
    }
}
