// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @notice `marketView` and `accountView` (SPEC-V2 §3.3) and the lens without the buy line.
contract MarketLensV2Test is CoreFixture {
    using FixedPointMathLib for uint256;

    address internal operatorAcct = acct(20);

    function setUp() public override {
        super.setUp();
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        _stake(carol, 6000e18);
    }

    function test_marketView_atOpening() public view {
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(m.stock, address(stock));
        assertEq(uint8(m.tier), uint8(Tier.X2));
        assertTrue(m.leverageOpen);
        assertEq(m.price, P0);
        assertEq(m.priceAge, 0);
        assertEq(m.collateral, 200e18);
        assertEq(m.dollarSupply, 10_000e18);
        assertEq(m.leverageSupply, 1000e18);
        assertEq(m.nav, 10e18);
        assertEq(m.leverage, 2e18);
        assertEq(m.backing, 2e18);
        assertEq(m.effBand.buy, 1.85e18);
        assertEq(m.effBand.target, 2e18);
        assertEq(m.effBand.sell, 2.1e18);
        assertEq(m.fundingRate, 0.08e18);
        assertEq(m.totalStaked, 6000e18);
        assertEq(m.extraRewardToken, address(coin));
        assertEq(m.dollarRewardRate, 0);
        assertEq(m.stockRewardRate, 0);
        assertEq(m.extraRewardRate, 0);
        assertFalse(m.mintsPaused);
        assertEq(uint8(m.zone), uint8(Zone.InBand));
    }

    function test_marketView_rooms_matchTheGates() public {
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(m.dollarMintRoom, lens.maxMintDollar(address(pool)));
        assertEq(m.leverageMintRoom, lens.maxMintLeverage(address(pool)));
        assertGt(m.dollarMintRoom, 0);
        // Leverage-mint room: (CAP - V) / P grossed up for the 0.4% fee.
        assertApproxEqAbs(m.leverageMintRoom, uint256(9800e18) * 10_000 / 9960, 1e3);
        _fund(bob, m.leverageMintRoom, address(pool));
        vm.prank(bob);
        pool.mintLeverage(m.leverageMintRoom, 0, bob);
        assertEq(lens.marketView(address(pool)).leverageMintRoom < 1e15, true);
    }

    function test_marketView_streamRatesAndPause() public {
        coin.mint(dave, 3000e18);
        vm.startPrank(dave);
        coin.approve(address(sp), 3000e18);
        sp.addExtraReward(3000e18);
        vm.stopPrank();
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(m.extraRewardRate, uint256(3000e18).mulDiv(WAD, 3 days));
        assertTrue(m.mintsPaused);
        // The stream is over after its period.
        vm.warp(block.timestamp + 3 days);
        assertEq(lens.marketView(address(pool)).extraRewardRate, 0);
    }

    function test_marketView_sellZoneAndStalePrice() public {
        _jumpTo(80e18);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Sell));
        assertEq(m.price, 80e18);
        pool.accrue(); // the view already counted this funding
        assertEq(m.leverage, pool.state().leverage);
        assertEq(m.dollarMintRoom, 0);
        vm.warp(block.timestamp + 1 hours);
        assertEq(lens.marketView(address(pool)).priceAge, 1 hours);
    }

    function test_marketView_includesPendingFunding() public {
        vm.warp(block.timestamp + 30 days);
        _price(P0);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        uint256 expected = uint256(10_000e18).mulDiv(0.08e18 * 30 days, WAD * 365 days);
        assertEq(m.dollarSupply, 10_000e18 + expected);
        pool.accrue();
        assertEq(sUSD.totalSupply(), m.dollarSupply);
    }

    function test_accountView() public {
        coin.mint(dave, 3000e18);
        vm.startPrank(dave);
        coin.approve(address(sp), 3000e18);
        sp.addExtraReward(3000e18);
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);
        _price(P0);

        MarketLens.AccountView memory a = lens.accountView(address(pool), alice);
        assertEq(a.leverageBalance, 1000e18 - 1000);
        // The value uses the NAV after the day's funding the next call would mint (marketView's NAV), not the stale one.
        assertEq(a.leverageValueUsd, uint256(1000e18 - 1000).mulDiv(lens.marketView(address(pool)).nav, WAD));
        assertLt(a.leverageValueUsd, (1000e18 - 1000) * 10);
        pool.accrue();
        assertEq(a.leverageValueUsd, uint256(1000e18 - 1000).mulDiv(pool.state().nav, WAD));
        assertEq(a.dollarBalance, 0);
        assertEq(a.stake, 0);
        assertFalse(a.operatorBlocked);

        MarketLens.AccountView memory c = lens.accountView(address(pool), carol);
        assertEq(c.leverageBalance, 0);
        assertEq(c.dollarBalance, 4000e18); // 10,000 minted, 6,000 staked
        assertEq(c.stake, 6000e18);
        (uint256 st, uint256 rw, uint256 ex) = sp.pendingOf(carol);
        assertEq(c.pendingStock, st);
        assertEq(c.pendingReward, rw);
        assertEq(c.pendingExtra, ex);
        assertApproxEqAbs(c.pendingExtra, 1000e18, 1e6);

        vm.prank(carol);
        pool.setOperatorBlocked(true);
        assertTrue(lens.accountView(address(pool), carol).operatorBlocked);
    }

    function test_quoteMintLeverage_belowOldBuyLine_allowed() public {
        // A big leverage mint that takes leverage from 2.0 to about 1.1 is quoted as allowed.
        (uint256 q,, bool ok,) = lens.quoteMintLeverage(address(pool), 800e18);
        assertTrue(ok);
        _fund(bob, 800e18, address(pool));
        vm.prank(bob);
        assertEq(pool.mintLeverage(800e18, 0, bob), q);
        assertLt(pool.state().leverage, 1.85e18);
    }

    function test_quoteMintLeverage_overCapNotAllowed() public view {
        (,, bool ok,) = lens.quoteMintLeverage(address(pool), 20_000e18);
        assertFalse(ok);
    }

    function test_maxMintLeverage_zeroWhenCapReached() public {
        uint256 room = lens.maxMintLeverage(address(pool));
        _fund(bob, room, address(pool));
        vm.prank(bob);
        pool.mintLeverage(room, 0, bob);
        assertLt(lens.maxMintLeverage(address(pool)), 1e15);
    }
}
