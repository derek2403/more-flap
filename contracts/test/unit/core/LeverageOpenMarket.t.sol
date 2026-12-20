// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @notice v2 markets (SPEC-V2 §2): `leverageOpen`, no buy line on leverage mints, openings from 1.0 up to the
///         target, funding at low leverage, and the unchanged upper bound and sell-zone rebalance.
contract LeverageOpenMarketTest is CoreFixture {
    using FixedPointMathLib for uint256;

    uint256 internal constant DEAD_SHARES = 1000;
    address internal constant DEAD = address(0xdead);
    address internal operatorAcct = acct(20);

    // ------------------------------------------------------------------
    // Openings
    // ------------------------------------------------------------------

    function test_open_leverageOnly_at1x() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 100e18);
        assertEq(s.valueUsd, 10_000e18);
        assertEq(s.dollarSupply, 0);
        assertEq(s.leverageSupply, 1000e18);
        assertEq(s.equityUsd, 10_000e18);
        assertEq(s.leverage, 1e18);
        assertEq(s.backing, type(uint256).max);
        assertEq(xT.balanceOf(alice), 1000e18 - DEAD_SHARES); // the dead shares are carved out of the opening mint
        assertEq(xT.balanceOf(DEAD), DEAD_SHARES);
        assertEq(sUSD.totalSupply(), 0);
        assertEq(sUSD.balanceOf(carol), 0);
        assertTrue(pool.seeded());
        assertTrue(pool.leverageOpen());
        assertEq(pool.leverageMinter(), address(0));
        assertEq(pool.operator(), operatorAcct);
        // Leverage 1.0 is below the buy line: the funding rate is the flat buy-line rate, but nothing accrues
        // on a zero sUSD supply.
        assertEq(pool.fundingRate(), 0.15e18);
        assertEq(uint8(s.zone), uint8(Zone.Buy));
    }

    function test_open_partialDollarSide() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 40e18, alice, carol);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 140e18);
        assertEq(s.dollarSupply, 4000e18);
        assertEq(s.equityUsd, 10_000e18);
        assertEq(s.leverage, 1.4e18);
        assertEq(sUSD.balanceOf(carol), 4000e18);
        assertEq(pool.fundingRate(), 0.15e18);
    }

    function test_open_atTarget_2x_and_1_5x() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        assertEq(pool.state().leverage, 2e18);
        assertEq(pool.fundingRate(), 0.08e18);
    }

    function test_open_atTarget_1_5x() public {
        _openV2(Tier.X1_5, operatorAcct, 100e18, 50e18, alice, carol);
        assertEq(pool.state().leverage, 1.5e18);
        assertEq(pool.fundingRate(), 0.08e18);
    }

    function test_open_aboveTarget_reverts() public {
        _createWithExtra(Tier.X2, true, bytes32("v2"), address(_platformCoin()));
        vm.prank(creator);
        pool.bind(address(0), operatorAcct);
        stock.mint(creator, 1000e18);
        vm.startPrank(creator);
        stock.approve(address(pool), type(uint256).max);
        vm.expectRevert(ILeveragePool.BadOpeningRatio.selector);
        pool.seed(100e18, 100e18 + 1, alice, carol);
        pool.seed(100e18, 100e18, alice, carol);
        vm.stopPrank();
    }

    function test_open_deadSharesNeedLargerSeed() public {
        _createWithExtra(Tier.X2, true, bytes32("v2"), address(_platformCoin()));
        vm.prank(creator);
        pool.bind(address(0), operatorAcct);
        stock.mint(creator, 1000e18);
        vm.startPrank(creator);
        stock.approve(address(pool), type(uint256).max);
        // $10 of stock is the minimum, and at $100 and NAV $10 it still gives 1 xSTOCK, far above the dead shares.
        pool.seed(0.1e18, 0, alice, carol);
        vm.stopPrank();
        assertEq(xT.balanceOf(alice), 1e18 - DEAD_SHARES);
        assertEq(xT.totalSupply(), 1e18);
    }

    function test_open_bindRejectsLeverageMinter() public {
        _createWithExtra(Tier.X2, true, bytes32("v2"), address(_platformCoin()));
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.BadParam.selector);
        pool.bind(vault, operatorAcct);
    }

    // ------------------------------------------------------------------
    // Leverage mints near 1.0 (no lower bound)
    // ------------------------------------------------------------------

    function test_mintLeverage_atOnePointZero_exact() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        _fund(bob, 10e18, address(pool));
        vm.prank(bob);
        uint256 xOut = pool.mintLeverage(10e18, 0, bob);
        // fee 0.4% = 0.04 bStock; net 9.96 bStock = $996 at NAV $10 on 1,000 xSTOCK against $10,000.
        assertEq(xOut, uint256(996e18).mulDiv(1000e18, 10_000e18));
        assertEq(xT.balanceOf(bob), xOut);
        assertEq(pool.collateral(), 109.96e18);
        assertEq(pool.state().leverage, 1e18);
        // Fee: 0.04 bStock, no stakers, so all of it goes to the fee recipient.
        assertEq(stock.balanceOf(feeTo), 0.04e18);
    }

    function test_mintLeverage_belowOldBuyLine_succeeds() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 40e18, alice, carol); // L = 1.4, buy line 1.85
        _fund(bob, 50e18, address(pool));
        vm.prank(bob);
        pool.mintLeverage(50e18, 0, bob);
        assertLt(pool.state().leverage, 1.4e18);
        assertGt(pool.state().leverage, 1e18);
    }

    function test_mintLeverage_doesNotLowerNav() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 40e18, alice, carol);
        uint256 nav0 = pool.state().nav;
        _fund(bob, 80e18, address(pool));
        vm.prank(bob);
        pool.mintLeverage(80e18, 0, bob);
        assertGe(pool.state().nav, nav0);
    }

    function test_mintLeverage_quoteMatchesBelowBuyLine() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        (uint256 q, uint256 fee, bool ok,) = lens.quoteMintLeverage(address(pool), 10e18);
        assertTrue(ok);
        assertEq(fee, 0.04e18);
        _fund(bob, 10e18, address(pool));
        vm.prank(bob);
        assertEq(pool.mintLeverage(10e18, 0, bob), q);
    }

    function test_mintLeverage_valueCapStillApplies() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        uint256 room = lens.maxMintLeverage(address(pool));
        _fund(bob, room + 1e18, address(pool));
        vm.startPrank(bob);
        pool.mintLeverage(room, 0, bob);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        pool.mintLeverage(1e18, 0, bob);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // End to end: mint, redeem, dead shares
    // ------------------------------------------------------------------

    function test_flow_mintRedeem_deadSharesStay() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        _fund(bob, 10e18, address(pool));
        vm.prank(bob);
        uint256 bobX = pool.mintLeverage(10e18, 0, bob);

        // Alice redeems every xSTOCK she holds.
        uint256 aliceX = xT.balanceOf(alice);
        PoolState memory b = pool.state();
        uint256 e = uint256(b.equityUsd);
        uint256 g = aliceX.mulDiv(e, b.leverageSupply);
        uint256 gross = (g).mulDiv(WAD, P0);
        uint256 fee = gross.mulDivUp(40, BPS);
        vm.prank(alice);
        (uint256 out, uint256 debt) = pool.redeemLeverage(aliceX, 0, alice);
        assertEq(debt, 0);
        assertEq(out, gross - fee);
        assertEq(stock.balanceOf(alice), out);
        assertEq(xT.balanceOf(alice), 0);
        assertEq(xT.balanceOf(DEAD), DEAD_SHARES);

        // Bob redeems everything too; only the dead shares are left.
        vm.prank(bob);
        pool.redeemLeverage(bobX, 0, bob);
        assertEq(xT.totalSupply(), DEAD_SHARES);
        assertEq(xT.balanceOf(DEAD), DEAD_SHARES);
        assertGt(pool.collateral(), 0, "dust stays behind the dead shares");
    }

    function test_flow_redeemBelowDeadShares_reverts() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        uint256 supply = xT.totalSupply();
        vm.startPrank(alice);
        vm.expectRevert(ILeveragePool.BadParam.selector);
        pool.redeemLeverage(supply - DEAD_SHARES + 1, 0, alice);
        vm.stopPrank();
    }

    function test_flow_anyoneMintsAndRedeemsLeverage() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        _fund(dave, 5e18, address(pool));
        vm.startPrank(dave);
        uint256 x = pool.mintLeverage(5e18, 0, dave);
        assertEq(xT.balanceOf(dave), x);
        pool.redeemLeverage(x, 0, dave);
        vm.stopPrank();
        assertEq(xT.balanceOf(dave), 0);
        assertGt(stock.balanceOf(dave), 4.9e18);
        assertLt(stock.balanceOf(dave), 5e18);
    }

    function test_flow_pairExit_openMarket() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        // Carol hands Alice the sUSD that matches half of her xSTOCK, and Alice exits the pair without a price.
        uint256 xIn = xT.balanceOf(alice) / 2;
        uint256 sIn = xIn.mulDivUp(sUSD.totalSupply(), xT.totalSupply());
        vm.prank(carol);
        sUSD.transfer(alice, sIn);
        vm.prank(alice);
        (uint256 sBurned, uint256 stockOut,) = pool.redeemPair(xIn, alice, 0, 0, alice);
        assertEq(sBurned, sIn);
        assertGt(stockOut, 0);
        assertEq(xT.balanceOf(DEAD), DEAD_SHARES);
    }

    // ------------------------------------------------------------------
    // Funding at low leverage
    // ------------------------------------------------------------------

    function test_funding_atLowLeverage_flatBuyRate() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 40e18, alice, carol); // L = 1.4, below the buy line
        _stake(carol, 4000e18);
        uint256 s0 = sUSD.totalSupply();
        _warp(365 days);
        pool.accrue();
        // 15% of 4,000 sUSD for a year, 10% of it to the fee recipient and the rest to stakers.
        uint256 funding = 600e18;
        assertEq(sUSD.totalSupply() - s0, funding);
        assertEq(sUSD.balanceOf(feeTo), 60e18);
        assertEq(sUSD.balanceOf(address(sp)), 4000e18 + 540e18);
    }

    function test_funding_belowBuyLineEqualsAtBuyLine() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        assertEq(pool.fundingRate(), 0.15e18);
        _fund(bob, 10e18, address(pool));
        vm.prank(bob);
        pool.mintDollar(5e18, 0, bob); // L moves from 1.0 to ~1.05, still below 1.85
        assertEq(pool.fundingRate(), 0.15e18);
    }

    // ------------------------------------------------------------------
    // Upper bound and sell zone are unchanged
    // ------------------------------------------------------------------

    function test_dollarMint_fromOnePointZero_upToSellLine() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        _fund(bob, 200e18, address(pool));
        vm.startPrank(bob);
        pool.mintDollar(60e18, 0, bob); // $6,000: L = 1.6
        assertLt(pool.state().leverage, 2.1e18);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(120e18, 0, bob); // another $12,000 would pass 2.10
        vm.stopPrank();
    }

    function test_dollarMint_atMaxStaysUnderSellLine() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 0, alice, carol);
        uint256 room = lens.maxMintDollar(address(pool));
        _fund(bob, room + 1e18, address(pool));
        vm.startPrank(bob);
        pool.mintDollar(room, 0, bob);
        assertLe(pool.state().leverage, 2.1e18);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(1e15, 0, bob);
        vm.stopPrank();
    }

    function test_sellZone_rebalanceThroughStabilityPool() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        _stake(carol, 10_000e18);
        _jumpTo(80e18); // E = 6,000 on exposure 16,000: L = 2.67
        assertEq(uint8(pool.state().zone), uint8(Zone.Sell));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(1e18, 0, bob);

        uint256 spStockBefore = stock.balanceOf(address(sp));
        (uint256 before, uint256 afterL) = pool.rebalance();
        assertGt(before, 2.1e18);
        assertApproxEqAbs(afterL, 2e18, 1e12);
        assertGt(stock.balanceOf(address(sp)), spStockBefore, "StabilityPool received discounted stock");
        assertLt(sUSD.totalSupply(), 10_000e18 + 1, "sUSD burned");
    }

    function test_leverageMint_inSellZone_stillAllowed() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        _jumpTo(80e18);
        uint256 lev0 = pool.state().leverage;
        _fund(bob, 20e18, address(pool));
        vm.prank(bob);
        pool.mintLeverage(20e18, 0, bob);
        assertLt(pool.state().leverage, lev0);
    }

    // ------------------------------------------------------------------
    // Operator and platform coin wiring
    // ------------------------------------------------------------------

    function test_operator_redeemsDollarForAccount() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        vm.prank(operatorAcct);
        (uint256 stockOut,) = pool.redeemDollarFor(carol, 1000e18, 0, 0);
        assertGt(stockOut, 0);
        assertEq(stock.balanceOf(carol), stockOut);
        vm.prank(carol);
        pool.setOperatorBlocked(true);
        vm.prank(operatorAcct);
        vm.expectRevert(ILeveragePool.NotOperator.selector);
        pool.redeemDollarFor(carol, 1e18, 0, 0);
    }

    function test_platformCoin_streamsToStakers() public {
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        assertEq(sp.extraToken(), address(coin));
        _stake(carol, 10_000e18);
        coin.mint(dave, 3000e18);
        vm.startPrank(dave);
        coin.approve(address(sp), 3000e18);
        sp.addExtraReward(3000e18);
        vm.stopPrank();
        vm.warp(block.timestamp + 3 days);
        _price(P0);
        (,, uint256 extra) = sp.pendingOf(carol);
        assertApproxEqAbs(extra, 3000e18, 1e6);
        vm.prank(carol);
        (,, uint256 extraOut) = sp.claim(carol);
        assertEq(coin.balanceOf(carol), extraOut);
    }
}
