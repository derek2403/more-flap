// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {DirectLaunchVaultBase} from "../../../src/flap/DirectLaunchVaultBase.sol";
import {VaultUISchema} from "../../../src/flap/IVaultSchemas.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {VaultMarketInfo, VaultAccountInfo} from "../../../src/launch/interfaces/IMarketVault.sol";

/// @notice MarketVault user actions, inventory, rescue, text (TEST-PLAN U-V01, U-V03..U-V08, U-V17..U-V20, U-R01..U-R04).
contract VaultTest is LaunchFixture {
    function setUp() public override {
        super.setUp();
        _openF2X();
        _settleAll();
    }

    function _backing() internal view {
        assertEq(mv.inventory() + xT.totalSupply(), nvda.totalSupply(), "I-01 inventory + X = supply");
        assertEq(xT.balanceOf(address(mv)), xT.totalSupply(), "I-01 vault holds all xSTOCK");
        assertGe(StubDock(DOCK).balanceOf(address(nvda), address(mv)), mv.inventory(), "I-03 docked >= inventory");
    }

    function test_UV01_initializeDistribution() public {
        vm.expectRevert(abi.encodeWithSelector(DirectLaunchVaultBase.NotHub.selector, address(this)));
        mv.initializeDistribution(address(nvda), 1, "", bytes32(0));
        uint256 reserve = mv.config().reserve;
        vm.startPrank(HUB);
        vm.expectRevert(abi.encodeWithSelector(MarketVault.WrongToken.selector, address(stock)));
        mv.initializeDistribution(address(stock), reserve, "", bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(MarketVault.WrongReserveAmount.selector, reserve - 1, reserve));
        mv.initializeDistribution(address(nvda), reserve - 1, "", bytes32(0));
        vm.expectRevert(MarketVault.AlreadyInitialized.selector);
        mv.initializeDistribution(address(nvda), reserve, "", bytes32(0));
        vm.stopPrank();
        assertEq(mv.accounting().distributionInitialized, true);
        _backing();
    }

    function test_UV03_depositLeverage() public {
        _fund(alice, 10e18, address(mv));
        uint256 t0 = nvda.balanceOf(alice);
        uint256 spStock0 = stock.balanceOf(address(sp));
        uint256 more0 = stock.balanceOf(feeTo);
        vm.prank(alice);
        uint256 out = mv.depositLeverage(10e18, 0);
        _approx(out, 1294.8e18, 1e6, "9.96 bStock x $130");
        assertEq(nvda.balanceOf(alice) - t0, out, "released 1:1 with xSTOCK");
        assertEq(stock.balanceOf(address(sp)) - spStock0, 0.03e18, "0.3% to stakers");
        assertEq(stock.balanceOf(feeTo) - more0, 0.01e18, "0.1% to MORE");
        _backing();
        _fund(alice, 10e18, address(mv));
        vm.prank(alice);
        vm.expectPartialRevert(ILeveragePool.Slippage.selector);
        mv.depositLeverage(10e18, 1300e18);
    }

    function test_UV04_redeemLeverage() public {
        uint256 x0 = xT.totalSupply();
        uint256 inv0 = mv.inventory();
        vm.startPrank(alice);
        nvda.approve(address(mv), 1000e18);
        uint256 got = mv.redeemLeverage(1000e18, 0);
        vm.stopPrank();
        assertEq(x0 - xT.totalSupply(), 1000e18, "xSTOCK burned 1:1");
        assertEq(mv.inventory() - inv0, 1000e18, "tokens back in inventory");
        assertEq(stock.balanceOf(alice), got);
        _approx(got, uint256(1000e18) * 1e18 / 130e18 * 9960 / 10_000, 1e16, "about 7.66 bStock after 0.4%");
        _backing();
    }

    function test_UV05_inventoryExhausted() public {
        _looseGuard();
        vm.warp(block.timestamp + 601);
        _price(71.5e18); // NAV ~ $0.10: the inventory is worth about $35,900
        _fund(bob, 600e18, address(mv));
        vm.prank(bob);
        vm.expectPartialRevert(MarketVault.InventoryExhausted.selector);
        mv.depositLeverage(510e18, 0);
        VaultMarketInfo memory i = mv.marketInfo();
        assertEq(i.navAtExhaustion, 0.125e18, "navAtExhaustion = (cap / T) / supply");
        // redeems still work
        vm.startPrank(alice);
        nvda.approve(address(mv), 100e18);
        mv.redeemLeverage(100e18, 0);
        vm.stopPrank();
        _backing();
    }

    function test_UV06_depositDollar() public {
        _fund(alice, 10e18, address(mv));
        vm.prank(alice);
        uint256 s = mv.depositDollar(5e18, 0);
        assertEq(s, 649.35e18, "5 x $130 less the 0.1% sUSD mint fee");
        assertEq(sp.depositOf(alice), 649.35e18, "staked for alice, staking free");
        vm.prank(alice);
        mv.depositDollarFor(bob, 5e18, 0);
        assertEq(sp.depositOf(bob), 649.35e18, "a gift to bob");
        assertEq(stock.balanceOf(address(mv)), 0, "vault keeps nothing");
    }

    function test_UV07_unstakeRedeemClaim() public {
        uint256 d0 = sp.depositOf(carol);
        vm.prank(carol);
        mv.unstake(1000e18);
        assertEq(sUSD.balanceOf(carol), 1000e18, "liquid sUSD to carol");
        assertEq(sp.depositOf(carol), d0 - 1000e18);
        uint256 s0 = stock.balanceOf(carol);
        vm.prank(carol);
        (uint256 out,) = mv.redeemDollar(1000e18, 0, 0);
        assertEq(stock.balanceOf(carol) - s0, out, "paid to carol");
        _approx(out, uint256(1000e18) * 9990 / 10_000 * 1e18 / 130e18, 1e6, "0.1% redeem fee");
        vm.prank(dave);
        (uint256 o2,) = mv.unstakeAndRedeem(500e18, 0, 0);
        assertGt(o2, 0);
        assertEq(sUSD.balanceOf(dave), 0, "nothing left liquid");
        vm.warp(block.timestamp + 1 days);
        _refresh();
        vm.prank(carol);
        (uint256 st, uint256 rw,) = mv.claimYield();
        assertGt(st + rw, 0, "fees or funding accrued to carol");
        // blocked accounts cannot be acted for
        vm.prank(dave);
        pool.setOperatorBlocked(true);
        vm.prank(dave);
        vm.expectRevert();
        mv.unstake(1e18);
    }

    function test_UV08_pairExitNeedsNoPrice() public {
        vm.prank(alice);
        nvda.transfer(dave, 1000e18);
        vm.warp(block.timestamp + 2 days); // price far too old for any mint or redeem
        uint256 s0 = sp.depositOf(dave);
        vm.startPrank(dave);
        nvda.approve(address(mv), 1000e18);
        (uint256 sBurned, uint256 stockOut,) = mv.pairExit(1000e18, 0, 0);
        vm.stopPrank();
        assertGt(sBurned, 0);
        assertEq(s0 - sp.depositOf(dave), sBurned, "unstaked exactly what the pair needed");
        assertEq(stock.balanceOf(dave), stockOut);
        _backing();
        vm.expectRevert(MarketVault.NotRouter.selector);
        mv.pairExitFor(dave, 1, 0, 0);
    }

    function test_UV17_descriptionAndSchema() public view {
        string memory d = mv.description();
        assertTrue(_has(d, "Circulating "), "circulating first");
        assertTrue(_has(d, "Inventory "), "inventory");
        assertTrue(_has(d, "Tax 1% buy and sell"), "tax");
        assertTrue(_has(d, "0% to MORE, 80% to sUSD stakers"), "split");
        assertTrue(_has(d, "20% to the market cushion"), "cushion");
        assertTrue(_has(d, "Mint fee 0.4%: 0.3% to stakers, 0.1% to MORE (0x"), "fees");
        assertTrue(_has(d, "Flap commission to MORE ("), "commission receiver");
        assertTrue(_has(d, "6% of the remainder"), "commission 6%");
        assertTrue(_has(d, "which the Flap Guardian can cancel"), "guardian veto");
        VaultUISchema memory s = mv.vaultUISchema();
        assertEq(s.vaultType, "MoreMarketVault");
        assertEq(s.methods.length, 14);
        bool hasSync;
        for (uint256 i; i < s.methods.length; ++i) {
            if (keccak256(bytes(s.methods[i].name)) == keccak256("sync")) hasSync = true;
        }
        assertTrue(hasSync, "sync in the schema");
        assertEq(s.methods[1].approvals[0].tokenType, "taxToken", "redeem approves the market token");
    }

    function test_UV17_marketAndAccountInfo() public view {
        VaultMarketInfo memory i = mv.marketInfo();
        assertEq(i.state.leverage, 2e18);
        assertEq(i.band.target, 2e18);
        assertEq(i.taxStakerBps, 8000);
        assertEq(i.circulating, xT.totalSupply());
        assertTrue(i.mintOpen && i.redeemOpen);
        VaultAccountInfo memory a = mv.accountInfo(alice);
        assertEq(a.tokenBalance, nvda.balanceOf(alice));
        _approx(a.valueUsd, 15_600e18, 1e6, "alice value at NAV");
    }

    function test_UV20_rescue() public {
        usd.mint(address(mv), 5e18);
        vm.prank(alice);
        nvda.transfer(address(mv), 7e18); // a donation; inventory is docked
        vm.deal(address(mv), 0);
        vm.startPrank(guardian);
        mv.rescue(address(usd), bob, 5e18);
        mv.rescue(address(nvda), bob, 7e18);
        vm.expectRevert(MarketVault.ExceedsExcess.selector);
        mv.rescue(address(xT), bob, 1);
        vm.expectRevert(MarketVault.ExceedsExcess.selector);
        mv.rescue(address(sUSD), bob, 0);
        vm.stopPrank();
        (bool ok,) = address(mv).call{value: 1 ether}("");
        assertTrue(ok);
        vm.prank(guardian);
        vm.expectRevert(MarketVault.ExceedsExcess.selector);
        mv.rescue(address(0), bob, 1); // booked revenue
        vm.expectRevert(abi.encodeWithSelector(DirectLaunchVaultBase.NotGuardian.selector, address(this)));
        mv.rescue(address(usd), bob, 0);
        assertEq(usd.balanceOf(bob), 5e18);
        _approx(nvda.balanceOf(bob), 10_400e18 + 7e18, 1e3, "stray tokens rescued");
        _backing();
    }

    // ---- MarketRouter (U-R01..U-R04) ----

    function test_UR01_routerRoundTrip() public {
        _fund(bob, 10e18, address(router));
        uint256 t0 = nvda.balanceOf(bob);
        vm.prank(bob);
        uint256 out = router.depositLeverage(address(mv), 10e18, 0);
        assertEq(nvda.balanceOf(bob) - t0, out, "tokens to the caller");
        vm.startPrank(bob);
        nvda.approve(address(router), out);
        uint256 got = router.redeemLeverage(address(mv), out, 0);
        vm.stopPrank();
        assertEq(stock.balanceOf(bob), got, "bStock to the caller");
        _fund(bob, 1e18, address(router));
        vm.prank(bob);
        router.depositDollar(address(mv), 1e18, 0);
        assertEq(sp.depositOf(bob), 129.87e18, "stake for the caller (0.1% sUSD mint fee)");
        vm.prank(alice);
        nvda.transfer(dave, 100e18);
        vm.startPrank(dave);
        nvda.approve(address(router), 100e18);
        (uint256 sB, uint256 so,) = router.pairExit(address(mv), 100e18, 0, 0);
        vm.stopPrank();
        assertGt(sB, 0);
        assertEq(stock.balanceOf(dave), so, "pair exit pays the caller");
        assertEq(stock.balanceOf(address(router)), 0, "U-R02 no bStock left");
        assertEq(nvda.balanceOf(address(router)), 0, "U-R02 no market token left");
        assertEq(sUSD.balanceOf(address(router)), 0, "U-R02 no sUSD left");
        assertEq(address(router).balance, 0, "U-R02 no BNB");
        _backing();
    }

    function test_UR03_unknownVault() public {
        vm.expectRevert(MarketRouter.UnknownVault.selector);
        router.depositLeverage(alice, 1, 0);
        MarketVault fake = new MarketVault();
        vm.expectRevert();
        router.depositLeverage(address(fake), 1, 0);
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
