// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {LauncherInfo} from "../../../src/launch/LauncherInfo.sol";
import {LauncherBase} from "../../../src/flap/LauncherBase.sol";

/// @notice MarketLauncher lifecycle (TEST-PLAN U-L01..U-L03, U-L12, U-L13, U-L18, U-L20..U-L28).
contract LauncherTest is LaunchFixture {
    function test_UL01_escrow() public {
        MarketLauncher l = _create(_cfg());
        _escrow(l, alice, SIDE_LEVERAGE, 5e18);
        _escrow(l, alice, SIDE_DOLLAR, 3e18);
        assertEq(l.leverageOf(alice), 5e18);
        assertEq(l.dollarOf(alice), 3e18);
        assertEq(l.leverageTotal(), 5e18);
        assertEq(l.dollarTotal(), 3e18);
        stock.mint(bob, 10e18);
        vm.startPrank(bob);
        stock.approve(address(l), type(uint256).max);
        l.deposit(SIDE_LEVERAGE, 2e18);
        vm.expectRevert(MarketLauncher.ZeroAmount.selector);
        l.deposit(SIDE_LEVERAGE, 0);
        vm.expectRevert(MarketLauncher.BelowMinimum.selector);
        l.deposit(SIDE_LEVERAGE, 1e15 - 1);
        vm.expectRevert(MarketLauncher.BadSide.selector);
        l.deposit(2, 1e18);
        vm.stopPrank();
        assertEq(l.leverageTotal(), 7e18);
        assertEq(l.stockAccounted(), 7e18 + 3e18 + 154e18 + 7.7e18, "escrow + budgets");
        vm.expectRevert(MarketLauncher.NotFactory.selector);
        l.depositFrom(alice, SIDE_LEVERAGE, 1e18);
    }

    function test_UL02_statusTimeline() public {
        MarketLauncher l = _create(_cfg());
        assertEq(l.withdrawLock(), 18 hours, "3-day window -> 18 h lock");
        uint256 dl = l.deadline();
        _escrowF2X(l, 240e18, 160e18);
        vm.warp(dl - 18 hours - 1);
        assertEq(l.status(), 0, "Escrow");
        vm.warp(dl - 18 hours);
        assertEq(l.status(), 1, "Locked");
        vm.warp(dl);
        assertEq(l.status(), 2, "Ready");
        vm.warp(dl + 4 days);
        assertEq(l.status(), 2, "Ready until the open window ends");
        vm.warp(dl + 4 days + 1);
        assertEq(l.status(), 4, "Failed after OPEN_WINDOW");

        _refresh();
        LaunchConfig memory c = _cfg();
        c.salt = SALTS[1];
        c.window = 4 hours;
        assertEq(_create(c).withdrawLock(), 1 hours, "4 h window -> 1 h");
        c.salt = SALTS[2];
        c.window = 14 days;
        assertEq(_create(c).withdrawLock(), 1 days, "14 days -> 1 day");
    }

    function test_UL03_withdrawEscrowOnlyInEscrow() public {
        MarketLauncher l = _create(_cfg());
        _escrow(l, alice, SIDE_LEVERAGE, 10e18);
        vm.prank(alice);
        l.withdrawEscrow(SIDE_LEVERAGE, 4e18);
        assertEq(stock.balanceOf(alice), 4e18);
        assertEq(l.leverageOf(alice), 6e18);
        vm.warp(l.deadline() - 1 hours);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.WrongStatus.selector, uint8(1)));
        l.withdrawEscrow(SIDE_LEVERAGE, 1e18);
        vm.prank(alice);
        vm.expectRevert(MarketLauncher.NothingToWithdraw.selector);
        l.withdraw();
        vm.warp(l.deadline());
        stock.mint(bob, 1e18);
        vm.startPrank(bob);
        stock.approve(address(lf), 1e18);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.WrongStatus.selector, uint8(4)));
        lf.escrow(address(l), SIDE_LEVERAGE, 1e18);
        vm.stopPrank();
    }

    function test_UL12_openWindowEnds() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        vm.warp(l.deadline() + 4 days + 1);
        _refresh();
        assertEq(l.status(), 4);
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.NotReady.selector, uint8(4)));
        l.open();
        _withdrawAllInKind(l);
    }

    function test_UL13_whitelistRemoval() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        vm.expectRevert(abi.encodeWithSelector(LauncherBase.NotGuardian.selector, address(this)));
        l.rescue(address(usd), alice, 1);
        vm.prank(guardian);
        lf.removeStock(address(stock));
        assertEq(l.openBlocker(), 15);
        vm.expectRevert(LauncherInfo.StockNotAllowed.selector);
        l.open();
        vm.prank(keeper);
        l.abort();
        _withdrawAllInKind(l);
    }

    function test_blocker16_quoteDisabled_and_17_factoryDisabled() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        portal.setLauncherFactoryMultiplier(address(lf), 10_000, false);
        assertEq(l.openBlocker(), 17, "factory disabled");
        vm.expectRevert(LauncherInfo.FactoryNotEnabled.selector);
        l.open();
        portal.setLauncherFactoryMultiplier(address(lf), 10_000, true);
        vm.prank(multisig);
        fc.disableQuote(address(0));
        assertEq(l.openBlocker(), 16, "quote disabled");
        vm.expectRevert(LauncherInfo.QuoteNotAllowed.selector);
        l.open();
        l.abort();
        _withdrawAllInKind(l);
    }

    /// @dev Review fix: a quote shortfall from a BNB dip is not abortable; the launch opens once BNB recovers.
    function test_UL22_quoteShortfall_notAbortable() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        vm.warp(l.deadline() + 1);
        _price(P130);
        bnbFeed.pushPrice(200e8); // BNB falls: more BNB is needed for the same USD slice
        assertEq(l.openBlocker(), 12, "quote short");
        (uint256 need, uint256 have) = (l.preview().poolQuote, 45e18);
        assertGt(need, have);
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.QuoteBudgetShort.selector, need, have));
        l.open();
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 12));
        l.abort();
        vm.warp(block.timestamp + 60);
        _price(P130);
        bnbFeed.pushPrice(450e8); // a minute later BNB is back
        assertEq(l.openBlocker(), 0, "openable again");
        _open(l);
        assertTrue(l.opened());
    }

    /// @dev Review fix: a floor shortfall is not abortable; the creator (or the Guardian) can cancel instead.
    function test_UL23_floorNotMet_cancel() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        portal.setVaultFactoryMultiplier(address(vf), 40_000, true);
        assertEq(l.openBlocker(), 14, "floor");
        vm.expectPartialRevert(LauncherInfo.FloorNotMet.selector);
        l.open();
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 14));
        l.abort();
        vm.prank(creator);
        l.cancel();
        _withdrawAllInKind(l);
    }

    /// @dev Review fix: a pool-share blocker is not abortable; the launch fails at `deadline + OPEN_WINDOW`.
    function test_UL24_poolShare_failsAtWindowEnd() public {
        _deployFlap(true, 0, 500, 0); // max pool share 5%
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        portal.setVaultFactoryMultiplier(address(vf), 20_000, true);
        assertEq(l.openBlocker(), 11, "pool share");
        vm.expectPartialRevert(LauncherInfo.PoolShareOutOfRange.selector);
        l.open();
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 11));
        l.abort();
        vm.warp(l.deadline() + OPEN_WINDOW + 1);
        assertEq(l.status(), 4, "Failed after the open window");
        _withdrawAllInKind(l);
    }

    function test_UL25_abortOnlyForPermanentBlockers() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 1));
        l.abort();
        _toDeadline(l);
        vm.warp(block.timestamp + 7201);
        _price(P130);
        assertEq(l.openBlocker(), 4, "stale quote price");
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 4));
        l.abort();
        bnbFeed.pushPrice(450e8);
        vm.prank(multisig);
        registry.setStockMintPaused(address(stock), true);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 2));
        l.abort();
        vm.prank(multisig);
        registry.setStockMintPaused(address(stock), false);
        _open(l);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 1));
        l.abort();
    }

    function test_UL26_topUps() public {
        LaunchConfig memory c = _cfg();
        MarketLauncher a = _create(c);
        c.salt = SALTS[1];
        MarketLauncher b = _create(c);
        _escrowF2X(a, 240e18, 160e18);
        _escrowF2X(b, 240e18, 160e18);
        // only the creator, only before the deadline
        vm.deal(alice, 10 ether);
        vm.prank(alice);
        vm.expectRevert(MarketLauncher.NotCreator.selector);
        b.addQuoteBudget{value: 1 ether}(1 ether);
        vm.prank(alice);
        vm.expectRevert(MarketLauncher.NotCreator.selector);
        lf.topUp{value: 1 ether}(address(b), BUDGET_QUOTE, 1 ether);
        vm.deal(creator, 10 ether);
        vm.prank(creator);
        lf.topUp{value: 7 ether}(address(b), BUDGET_QUOTE, 7 ether);
        (,, uint256 q) = b.creatorBudgets();
        assertEq(q, 52e18, "quote budget topped up");
        stock.mint(creator, 2e18);
        vm.startPrank(creator);
        stock.approve(address(b), 2e18);
        b.addBacking(1e18);
        b.addFeeBudget(1e18);
        vm.stopPrank();
        vm.warp(b.deadline() + 1);
        _price(P130);
        bnbFeed.pushPrice(200e8);
        assertEq(a.openBlocker(), 12, "without top-up: quote short");
        assertEq(b.openBlocker(), 0, "with top-up: opens");
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.WrongStatus.selector, uint8(2)));
        b.addQuoteBudget{value: 1 ether}(1 ether);
    }

    function test_UL27_rescue() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        usd.mint(address(l), 5e18);
        stock.mint(address(l), 1e18);
        vm.startPrank(guardian);
        l.rescue(address(usd), alice, 5e18);
        l.rescue(address(stock), alice, 1e18);
        vm.expectRevert(MarketLauncher.ExceedsExcess.selector);
        l.rescue(address(stock), alice, 1);
        vm.expectRevert(MarketLauncher.ExceedsExcess.selector);
        l.rescue(address(0), alice, 1);
        vm.stopPrank();
        assertEq(usd.balanceOf(alice), 5e18);
        assertEq(stock.balanceOf(alice), 1e18);
        _toDeadline(l);
        _open(l);
        vm.startPrank(guardian);
        vm.expectRevert(MarketLauncher.ExceedsExcess.selector);
        l.rescue(address(nvda), alice, 1);
        vm.expectRevert(MarketLauncher.ExceedsExcess.selector);
        l.rescue(address(0), alice, 11e18 + 1);
        vm.stopPrank();
    }

    function test_UL28_cancel() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        vm.prank(alice);
        vm.expectRevert(MarketLauncher.NotCreator.selector);
        l.cancel();
        vm.prank(creator);
        l.cancel();
        assertEq(l.status(), 4);
        _withdrawAllInKind(l);

        LaunchConfig memory c = _cfg();
        c.salt = SALTS[1];
        MarketLauncher g = _create(c);
        vm.prank(guardian);
        g.cancel();
        assertEq(g.status(), 4, "Guardian can cancel");
    }

    function test_UL18_withdrawTo_and_forcedBnbRefund() public {
        _openF2X();
        vm.prank(carol);
        launcher.withdrawTo(acct(77));
        _approx(stock.balanceOf(acct(77)), 49.384615384615384615e18, 2, "refund to the chosen address");
        assertGt(sp.depositOf(carol), 0, "stake still moved to carol");
        vm.etch(creator, hex"fe"); // the creator now rejects BNB
        vm.prank(creator);
        launcher.withdraw();
        assertEq(creator.balance, 11e18, "forceSafeTransferETH delivered anyway");
    }

    function test_UL20_description() public {
        LaunchConfig memory c = _cfg();
        c.name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"; // 32 bytes
        c.symbol = "ABCDEFGHIJKLMNOP"; // 16 characters
        MarketLauncher l = _create(c);
        uint256 g0 = gasleft();
        string memory d = l.description();
        uint256 used = g0 - gasleft();
        assertLe(bytes(d).length, 4096, "<= 4 KB");
        assertLe(used, 200_000, "<= 200k gas");
        assertTrue(_has(d, '{"v":1,"name":"ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"'), "v and name");
        assertTrue(_has(d, '"symbol":"ABCDEFGHIJKLMNOP"'), "symbol");
        assertTrue(
            _has(d, string.concat('"quoteToken":"', vm.toLowercase(vm.toString(address(stock))), '"')), "quote = bStock"
        );
        assertTrue(_has(d, '"targetRaise":"769230769230769230769"'), "capacity / P0 in bStock");
        assertTrue(_has(d, '"poolTokenRatio":"38250000000000000"'), "3.825% pool share");
        assertTrue(_has(d, '"titleEn":"Leveraged market launch"'), "title");
    }

    function test_UL21_launcherPageReads() public {
        MarketLauncher l = _create(_cfg());
        l.stock();
        assertEq(l.tierBps(), 20_000);
        l.deadline();
        l.status();
        l.leverageTotal();
        l.dollarTotal();
        l.matchedLeverage();
        l.priceFresh();
        l.canOpen();
        l.openBlocker();
        assertEq(l.token(), address(0), "0 before open");
        assertEq(uint256(uint160(l.expectedToken())) & 0xffff, 0x7777);
        l.leverageOf(alice);
        l.dollarOf(alice);
        l.withdrawableOf(alice);
        l.tokenClaimableOf(alice);
    }

    // ------------------------------------------------------------------

    function _withdrawAllInKind(MarketLauncher l) internal {
        uint256 a0 = l.leverageOf(alice);
        uint256 c0 = l.dollarOf(carol);
        vm.prank(alice);
        l.withdraw();
        vm.prank(bob);
        l.withdraw();
        vm.prank(carol);
        l.withdraw();
        vm.prank(dave);
        l.withdraw();
        assertEq(stock.balanceOf(alice), a0, "alice in kind");
        assertEq(stock.balanceOf(carol), c0, "carol in kind");
        uint256 b0 = creator.balance;
        uint256 s0 = stock.balanceOf(creator);
        vm.prank(creator);
        l.withdraw();
        assertEq(creator.balance - b0, 45e18, "creator quote back");
        assertEq(stock.balanceOf(creator) - s0, 154e18 + 7.7e18, "creator bStock back");
        assertEq(l.stockAccounted(), 0);
        assertEq(stock.balanceOf(address(l)), 0);
    }

    function _has(string memory h, string memory n) internal pure returns (bool) {
        bytes memory hb = bytes(h);
        bytes memory nb = bytes(n);
        if (nb.length > hb.length) return false;
        for (uint256 i; i <= hb.length - nb.length; ++i) {
            bool ok = true;
            for (uint256 j; j < nb.length; ++j) {
                if (hb[i + j] != nb[j]) {
                    ok = false;
                    break;
                }
            }
            if (ok) return true;
        }
        return false;
    }
}
