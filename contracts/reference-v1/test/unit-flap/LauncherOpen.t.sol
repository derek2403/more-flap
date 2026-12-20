// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {Opening, Pots, OpenPreview} from "../../../src/launch/LaunchTypes.sol";
import {LauncherInfo} from "../../../src/launch/LauncherInfo.sol";

/// @notice SPEC-FLAP §11 fixtures through the stub Portal (TEST-PLAN U-L04..U-L11, U-L14..U-L16).
contract LauncherOpenTest is LaunchFixture {
    function test_UL04_F2X_values() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        assertEq(l.status(), 2, "Ready");
        assertEq(l.openBlocker(), 0, "no blocker");
        OpenPreview memory pv = l.preview();
        assertEq(pv.poolToken, 15_300e18, "preview poolToken");
        assertEq(pv.poolQuote, 34e18, "preview poolQuote");
        assertTrue(pv.meetsFloor, "meets floor");
        assertEq(pv.floorUsdWad, 19_607_843_137_254_901_960_785, "floor 19,607.84");
        uint256 g0 = gasleft();
        _open(l);
        uint256 used = g0 - gasleft();
        emit log_named_uint("open() gas (stub Portal)", used);
        assertLt(used, 8_000_000, "open() well under the block gas limit");
        _checkF2X(l);
    }

    function _checkF2X(MarketLauncher l) internal view {
        Opening memory o = l.opening();
        assertEq(o.poolToken, 15_300e18, "poolToken");
        assertEq(o.totalSupply, 400_000e18, "supply");
        assertEq(o.backingUsed, 117_692_307_692_307_692_308, "backingUsed");
        assertEq(o.poolQuote, 34e18, "poolQuote");
        assertEq(o.matchedLeverage, 200e18, "L*");
        _approx(o.matchedDollar, 317.692307692307692308e18, 1, "Dm");
        _approx(o.launchFee, 5.176923076923076924e18, 1, "fee");
        _approx(o.xOut, 41_300e18, 1e3, "xOut");
        _approx(o.userX, 26_000e18, 1e3, "userX");
        assertEq(xT.totalSupply(), o.xOut, "X");
        assertEq(xT.balanceOf(address(mv)), o.xOut, "vault holds all xSTOCK");
        _approx(sUSD.totalSupply(), 41_300e18, 1e3, "S");
        _approx(pool.collateral(), 635.384615384615384616e18, 2, "C");
        assertEq(mv.inventory() + xT.totalSupply(), 400_000e18, "1:1 backing");
        _approx(mv.inventory(), 358_700e18, 1e3, "inventory");
        assertEq(nvda.balanceOf(address(l)), o.userX, "userX at launcher");
        assertEq(StubDock(DOCK).balanceOf(address(nvda), address(mv)), mv.inventory(), "docked");
        assertEq(pool.state().leverage, 2e18, "L 2.0");
        assertEq(pool.state().backing, 2e18, "CR 2.0");
        assertEq(uint256(uint160(address(nvda))) & 0xffff, 0x7777, "vanity");
        assertEq(address(nvda), l.expectedToken(), "expected token");
        (address v, address f) = portal.getLaunchVault(address(nvda));
        assertEq(v, address(mv));
        assertEq(f, address(vf));
        Pots memory p = l.pots();
        assertEq(p.creatorQuoteRefund, 11e18, "quote refund");
        _approx(p.creatorStockRefund, 36.307692307692307692e18 + 2.523076923076923076e18, 2, "stock refund");
        assertEq(l.stockAccounted(), stock.balanceOf(address(l)), "U-L15 accounted = balance = refunds owed");
        _approx(p.dolRefundLeft, 82.307692307692307692e18, 1, "dollar refund");
        assertEq(p.levRefundLeft, 0, "no lev refund");
        assertEq(stock.balanceOf(feeTo), o.launchFee, "launch fee to MORE");
        assertEq(sp.depositOf(address(l)), o.sOut, "dollar side staked as one position");
        assertTrue(pool.operatorBlocked(address(l)), "launcher blocked the operator");
        assertEq(lf.launcherOfToken(address(nvda)), address(l), "recordOpen");
    }

    function test_UL16_settlement_F2X() public {
        _openF2X();
        _settleAll();
        _approx(nvda.balanceOf(alice), 15_600e18, 1e3, "alice");
        _approx(nvda.balanceOf(bob), 10_400e18, 1e3, "bob");
        assertEq(nvda.balanceOf(address(launcher)), 0, "all market tokens out");
        _approx(sp.depositOf(carol), 24_780e18, 1e3, "carol stake");
        _approx(sp.depositOf(dave), 16_520e18, 1e3, "dave stake");
        assertEq(sp.depositOf(address(launcher)), 0, "launcher position empty");
        vm.prank(carol);
        launcher.withdraw();
        vm.prank(dave);
        launcher.withdraw();
        _approx(stock.balanceOf(carol), 49.384615384615384615e18, 2, "carol refund");
        _approx(stock.balanceOf(dave), 32.923076923076923077e18, 2, "dave refund");
        uint256 b0 = creator.balance;
        vm.prank(creator);
        launcher.withdraw();
        assertEq(creator.balance - b0, 11e18, "creator BNB");
        assertEq(launcher.stockAccounted(), 0, "nothing owed");
        assertEq(stock.balanceOf(address(launcher)), 0, "no dust");
        vm.prank(alice);
        vm.expectRevert(MarketLauncher.NothingToWithdraw.selector);
        launcher.withdraw();
    }

    function test_UL16_settleOrder_lastTakesRemainder() public {
        MarketLauncher l = _create(_cfg());
        for (uint256 i; i < 7; ++i) {
            _escrow(l, acct(100 + i), SIDE_LEVERAGE, 13.333333333333333333e18 + i);
        }
        for (uint256 i; i < 5; ++i) {
            _escrow(l, acct(200 + i), SIDE_DOLLAR, 77.777777777777777777e18 + i);
        }
        _toDeadline(l);
        _open(l);
        uint256 userX = l.opening().userX;
        uint256 totalTok;
        for (uint256 i = 7; i > 0; --i) {
            l.settle(acct(100 + i - 1));
            totalTok += nvda.balanceOf(acct(100 + i - 1));
        }
        assertEq(totalTok, userX, "market tokens sum to userX exactly");
        uint256 dep0 = sp.depositOf(address(l));
        address[] memory d = new address[](5);
        for (uint256 i; i < 5; ++i) {
            d[i] = acct(200 + i);
        }
        l.settleMany(d);
        uint256 sum;
        for (uint256 i; i < 5; ++i) {
            sum += sp.depositOf(acct(200 + i));
        }
        assertEq(sum, dep0, "stakes sum to the launcher position");
        assertEq(sp.depositOf(address(l)), 0, "launcher position empty");
        uint256 refunds;
        for (uint256 i; i < 5; ++i) {
            vm.prank(acct(200 + i));
            l.withdraw();
            refunds += stock.balanceOf(acct(200 + i));
        }
        assertEq(refunds, l.dollarTotal() - l.opening().matchedDollar, "refunds sum to Dtot - Dm");
    }

    function test_UL05_F15X() public {
        LaunchConfig memory c = _cfg();
        c.tier = Tier.X1_5;
        MarketLauncher l = _create(c);
        _escrowF2X(l, 120e18, 80e18);
        _toDeadline(l);
        _open(l);
        Opening memory o = l.opening();
        assertEq(o.matchedLeverage, 200e18, "L*");
        _approx(o.matchedDollar, 158.846153846153846154e18, 1, "Dm");
        _approx(o.launchFee, 3.588461538461538462e18, 1, "fee");
        _approx(pool.collateral(), 476.538461538461538462e18, 2, "C");
        _approx(sUSD.totalSupply(), 20_650e18, 1e3, "S");
        assertEq(pool.state().leverage, 1.5e18, "L 1.5");
        assertEq(pool.state().backing, 3e18, "CR 3.0");
        _settleAll();
        vm.prank(carol);
        l.withdraw();
        vm.prank(dave);
        l.withdraw();
        _approx(stock.balanceOf(carol), 24.692307692307692307e18, 2, "carol refund");
        _approx(stock.balanceOf(dave), 16.461538461538461538e18, 2, "dave refund");
    }

    function test_UL06_FSHORT() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 150e18, 100e18);
        _toDeadline(l);
        _open(l);
        Opening memory o = l.opening();
        _approx(o.matchedLeverage, 132.307692307692307692e18, 1, "L* = Ldem");
        _approx(o.launchFee, 3.823076923076923077e18, 2, "fee");
        _settleAll();
        _approx(nvda.balanceOf(alice), 10_320e18, 1e3, "alice");
        _approx(nvda.balanceOf(bob), 6880e18, 1e3, "bob");
        vm.prank(alice);
        l.withdraw();
        vm.prank(bob);
        l.withdraw();
        _approx(stock.balanceOf(alice), 40.615384615384615385e18, 2, "alice refund");
        _approx(stock.balanceOf(bob), 27.076923076923076923e18, 2, "bob refund");
        assertEq(l.pots().dolRefundLeft, 0, "dollar side fully matched");
    }

    function test_UL09_F2X_USD() public {
        MarketLauncher l = _create(_cfgUsd());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _open(l);
        Opening memory o = l.opening();
        _approx(o.poolToken, 17_666.918237202548393979e18, 1e9, "poolToken");
        _approx(o.backingUsed, 135.899371055404218415e18, 1e9, "backingUsed");
        assertEq(o.poolQuote, o.poolToken, "poolQuote = poolToken at $1");
        _approx(sUSD.totalSupply(), 43_666.918237202548393979e18, 1e9, "S");
        _approx(o.launchFee, 5.358993710554042184e18, 1e9, "fee");
        assertEq(usd.allowance(address(l), HUB), 0, "Portal allowance reset");
        assertEq(l.pots().creatorQuoteRefund, 20_000e18 - o.poolQuote, "quote refund");
        uint256 u0 = usd.balanceOf(creator);
        vm.prank(creator);
        l.withdraw();
        assertEq(usd.balanceOf(creator) - u0, 20_000e18 - o.poolQuote, "creator USD back");
    }

    function test_UL09_FM01_multiplier() public {
        portal.setVaultFactoryMultiplier(address(vf), 1000, true);
        LaunchConfig memory c = _cfg();
        c.backingStock = 48.5e18;
        c.quoteBudget = 14e18;
        MarketLauncher l = _create(c);
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _open(l);
        Opening memory o = l.opening();
        _approx(o.poolToken, 4838.28482e18, 1e12, "poolToken");
        _approx(o.backingUsed, 37.217575538e18, 1e9, "backingUsed");
        _approx(o.poolQuote, 10.751744044e18, 1e9, "poolQuote");
        _approx(o.matchedDollar, 237.217575538e18, 1e9, "Dm");
    }

    function test_UL08_feeCapBinds() public {
        MarketLauncher l = _create(_cfg());
        _escrow(l, alice, SIDE_LEVERAGE, 400e18);
        _escrow(l, carol, SIDE_DOLLAR, 800e18);
        _toDeadline(l);
        _price(100e18); // P falls, so the capacity allows more than the fee budget pays for
        assertEq(l.openBlocker(), 5, "a 23% move must be confirmed first");
        l.open(); // records $100 as the reference
        assertFalse(l.opened());
        vm.warp(block.timestamp + 900);
        _refresh();
        assertEq(l.openBlocker(), 0, "opens");
        _open(l);
        Opening memory o = l.opening();
        uint256 lFee = (770e18 * 1e18 - o.backingUsed * 1e18) / 2e18;
        _approx(o.matchedLeverage, lFee, 2, "L* = Lfee");
        assertLe(o.launchFee, 7.7e18, "fee within budget");
        assertLt(o.matchedLeverage, 400e18, "fee cap binds");
    }

    function test_UL07_notMatched() public {
        uint256 bU = 117_692_307_692_307_692_308;
        MarketLauncher l = _create(_cfg());
        _escrow(l, alice, SIDE_LEVERAGE, 100e18);
        _escrow(l, carol, SIDE_DOLLAR, bU);
        _toDeadline(l);
        assertEq(l.openBlocker(), 10, "NotMatched");
        vm.expectRevert(LauncherInfo.NotMatched.selector);
        l.open();
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 10));
        l.abort(); // price-dependent: no abort (review fix)
        vm.prank(creator);
        l.cancel();
        assertEq(l.status(), 4, "cancelled -> Failed");
    }

    function test_UL07_exactRatioNoRefund() public {
        uint256 bU = 117_692_307_692_307_692_308;
        MarketLauncher l = _create(_cfg());
        _escrow(l, alice, SIDE_LEVERAGE, 100e18);
        _escrow(l, carol, SIDE_DOLLAR, 100e18 + bU); // Dtot = (Ltot + bU) x (T - 1)
        _toDeadline(l);
        _open(l);
        Pots memory p = l.pots();
        assertEq(p.levRefundLeft, 0, "no leverage refund");
        assertEq(p.dolRefundLeft, 0, "no dollar refund");
    }

    function test_UL10_stalePrice() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        vm.warp(block.timestamp + 121);
        bnbFeed.pushPrice(450e8);
        assertEq(l.openBlocker(), 3, "stale bStock price");
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.StalePrice.selector, 121, 120));
        l.open();
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 3));
        l.abort();
        feed.pushPriceAt(int256(P130), block.timestamp - 120);
        _open(l);
        assertEq(pool.lastGoodPrice(), P130, "guard starts at the seed price");
    }

    function test_UL11_mintsPaused() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        assertEq(l.openBlocker(), 2);
        vm.expectRevert(LauncherInfo.MintsPaused.selector);
        l.open();
        vm.prank(multisig);
        registry.setGlobalMintPaused(false);
        _open(l);
        assertTrue(l.opened());
    }

    function test_UL14_portalFailureRevertsEverything() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        uint256 bal = stock.balanceOf(address(l));
        for (uint256 step = 1; step <= 4; ++step) {
            portal.setFailAt(step);
            vm.expectRevert(abi.encodeWithSelector(StubPortal.InjectedFailure.selector, step));
            l.open();
            assertEq(stock.balanceOf(address(l)), bal, "escrow untouched");
            assertFalse(l.opened());
            assertEq(registry.marketCount(), 0, "no market");
        }
        portal.setFailAt(0);
        _open(l);
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.NotReady.selector, uint8(3)));
        l.open();
    }
}
