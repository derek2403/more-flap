// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {SettleReceiver} from "./PoolSettle.t.sol";

/// @notice SPEC-V2 §10 item 7: `settled` and `rebalanceable`, funding in `accountView`, the leverage-after quotes
///         and `depositStatus`, each compared with the real pool.
contract MarketLensFixesTest is CoreFixture {
    using FixedPointMathLib for uint256;

    address internal operatorAcct = acct(20);

    function setUp() public virtual override {
        super.setUp();
        _openV2(Tier.X2, operatorAcct, 100e18, 100e18, alice, carol);
        _stake(carol, 6000e18);
    }

    function _status(bool dollar, uint256 stockIn) internal view returns (MarketLens.DepositStatus) {
        return lens.depositStatus(address(pool), dollar, stockIn);
    }

    function _settle() internal {
        SettleReceiver rcv = new SettleReceiver();
        vm.prank(closer);
        registry.settleMarket(address(pool), address(rcv), 0);
    }

    // ------------------------------------------------------------------
    // marketView: settled and rebalanceable
    // ------------------------------------------------------------------

    function test_marketView_settled() public {
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertFalse(m.settled);
        assertFalse(m.rebalanceable);
        _settle();
        m = lens.marketView(address(pool));
        assertTrue(m.settled);
        assertTrue(pool.settled());
        assertEq(m.collateral, 0);
        assertFalse(m.rebalanceable);
    }

    function test_rebalanceable_sellZoneWithStabilityPool() public {
        _jumpTo(80e18);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Sell));
        assertTrue(m.rebalanceable);
        vm.prank(keeper);
        (, uint256 levAfter) = pool.rebalance();
        assertLt(levAfter, m.leverage);
        assertFalse(lens.marketView(address(pool)).rebalanceable);
    }

    function test_rebalanceable_sellZoneNoRoute() public {
        vm.prank(carol);
        sp.withdraw(6000e18, carol);
        _jumpTo(80e18);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Sell));
        assertFalse(m.rebalanceable);
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
    }

    function test_rebalanceable_buyZoneWithoutReserve() public {
        _jumpTo(130e18);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Buy));
        assertFalse(m.rebalanceable);
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
    }

    function test_rebalanceable_falseWhenPriceStale() public {
        _jumpTo(80e18);
        assertTrue(lens.marketView(address(pool)).rebalanceable);
        vm.warp(block.timestamp + 121);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Sell));
        assertFalse(m.rebalanceable);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.StalePrice.selector, 121, 120));
        pool.rebalance();
    }

    function test_rebalanceable_falseInBand() public view {
        assertFalse(lens.marketView(address(pool)).rebalanceable);
    }

    // ------------------------------------------------------------------
    // accountView: funding and NAV
    // ------------------------------------------------------------------

    function test_accountView_includesFundingTheNextCallPays() public {
        vm.prank(carol);
        sUSD.transfer(dave, 2000e18);
        _stake(dave, 2000e18);
        vm.warp(block.timestamp + 10 days);
        _price(P0);

        MarketLens.AccountView memory c = lens.accountView(address(pool), carol);
        MarketLens.AccountView memory d = lens.accountView(address(pool), dave);
        (, uint256 stale,) = sp.pendingOf(carol);
        assertGt(c.pendingReward, stale, "includes unminted funding");

        pool.accrue();
        (, uint256 rewardC,) = sp.pendingOf(carol);
        (, uint256 rewardD,) = sp.pendingOf(dave);
        assertApproxEqAbs(c.pendingReward, rewardC, 2);
        assertApproxEqAbs(d.pendingReward, rewardD, 2);
        assertEq(lens.accountView(address(pool), carol).pendingReward, rewardC);
        // Carol staked 6,000 and Dave 2,000, so the funding splits 3 to 1.
        assertApproxEqRel(c.pendingReward, d.pendingReward * 3, 1e12);
    }

    function test_accountView_noFundingWithoutStakers() public {
        vm.prank(carol);
        sp.withdraw(6000e18, carol);
        vm.warp(block.timestamp + 10 days);
        _price(P0);
        assertEq(lens.accountView(address(pool), carol).pendingReward, 0);
    }

    function test_accountView_noFundingAddedWhenAccruedThisBlock() public {
        vm.warp(block.timestamp + 10 days);
        _price(P0);
        pool.accrue();
        (, uint256 reward,) = sp.pendingOf(carol);
        assertEq(lens.accountView(address(pool), carol).pendingReward, reward);
    }

    function test_accountView_leverageValueUsesSimulatedNav() public {
        vm.warp(block.timestamp + 20 days);
        _price(P0);
        MarketLens.AccountView memory a = lens.accountView(address(pool), alice);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        uint256 bal = xT.balanceOf(alice);
        assertEq(a.leverageBalance, bal);
        assertEq(a.leverageValueUsd, bal.mulDiv(m.nav, WAD));
        assertLt(m.nav, pool.state().nav, "funding the pool has not minted yet lowers the NAV");
        pool.accrue();
        assertEq(a.leverageValueUsd, bal.mulDiv(pool.state().nav, WAD));
    }

    // ------------------------------------------------------------------
    // Leverage after a deposit
    // ------------------------------------------------------------------

    function test_quoteLeverageAfterMintLeverage_matchesPool() public {
        vm.warp(block.timestamp + 7 days);
        _price(P0);
        uint256 q = lens.quoteLeverageAfterMintLeverage(address(pool), 40e18);
        assertLt(q, pool.state().leverage + 1);
        _fund(bob, 40e18, address(pool));
        vm.prank(bob);
        pool.mintLeverage(40e18, 0, bob);
        assertEq(q, pool.state().leverage);
    }

    function test_quoteLeverageAfterMintDollar_matchesPool() public {
        vm.warp(block.timestamp + 7 days);
        _price(P0);
        uint256 before_ = lens.marketView(address(pool)).leverage;
        uint256 q = lens.quoteLeverageAfterMintDollar(address(pool), 2e18);
        assertGt(q, before_, "a dollar mint raises leverage");
        _fund(bob, 2e18, address(pool));
        vm.prank(bob);
        pool.mintDollar(2e18, 0, bob);
        assertEq(q, pool.state().leverage);
    }

    function test_quoteLeverageAfter_zeroStockIsTheCurrentLeverage() public {
        vm.warp(block.timestamp + 3 days);
        _price(P0);
        uint256 cur = lens.marketView(address(pool)).leverage;
        assertEq(lens.quoteLeverageAfterMintLeverage(address(pool), 0), cur);
        assertEq(lens.quoteLeverageAfterMintDollar(address(pool), 0), cur);
    }

    // ------------------------------------------------------------------
    // depositStatus
    // ------------------------------------------------------------------

    function test_depositStatus_open_andTheMintsPass() public {
        assertEq(uint8(_status(false, 10e18)), uint8(MarketLens.DepositStatus.Open));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.Open));
        _fund(bob, 11e18, address(pool));
        vm.startPrank(bob);
        pool.mintLeverage(10e18, 0, bob);
        pool.mintDollar(1e18, 0, bob);
        vm.stopPrank();
    }

    function test_depositStatus_paused() public {
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Paused));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.Paused));
        _fund(bob, 2e18, address(pool));
        vm.startPrank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(1e18, 0, bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollar(1e18, 0, bob);
        vm.stopPrank();
    }

    function test_depositStatus_closing() public {
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        assertTrue(registry.mintsPaused(address(pool)));
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Closing));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.Closing));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(1e18, 0, bob);
    }

    function test_depositStatus_closingWinsOverPause() public {
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Closing));
    }

    function test_depositStatus_settled() public {
        _settle();
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Settled));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.Settled));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MarketSettled.selector);
        pool.mintLeverage(1e18, 0, bob);
    }

    function test_depositStatus_priceTooOld() public {
        vm.warp(block.timestamp + 121);
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.PriceTooOld));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.PriceTooOld));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.StalePrice.selector, 121, 120));
        pool.mintLeverage(1e18, 0, bob);
        // Exactly at the age limit it is still open.
        vm.warp(block.timestamp - 1);
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Open));
    }

    function test_depositStatus_priceJumpPending() public {
        _looseGuard();
        _price(P0);
        pool.pokePrice();
        vm.warp(block.timestamp + 10);
        _price(200e18); // a 100% step inside the window: held back by the guard until confirmed
        assertTrue(pool.state().priceJumpPending);
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.PriceTooOld));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.PriceTooOld));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.PriceJump.selector);
        pool.mintLeverage(1e18, 0, bob);
    }

    function test_depositStatus_noRoom() public {
        uint256 levRoom = lens.maxMintLeverage(address(pool));
        uint256 dolRoom = lens.maxMintDollar(address(pool));
        assertEq(uint8(_status(false, levRoom / 2)), uint8(MarketLens.DepositStatus.Open));
        assertEq(uint8(_status(false, levRoom * 2)), uint8(MarketLens.DepositStatus.NoRoom));
        assertEq(uint8(_status(true, dolRoom / 2)), uint8(MarketLens.DepositStatus.Open));
        assertEq(uint8(_status(true, dolRoom * 2)), uint8(MarketLens.DepositStatus.NoRoom));
        assertEq(uint8(_status(false, 0)), uint8(MarketLens.DepositStatus.NoRoom));
        assertEq(uint8(_status(true, 0)), uint8(MarketLens.DepositStatus.NoRoom));

        _fund(bob, levRoom * 2 + dolRoom * 2, address(pool));
        vm.startPrank(bob);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        pool.mintLeverage(levRoom * 2, 0, bob);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(dolRoom * 2, 0, bob);
        vm.stopPrank();
    }

    function test_depositStatus_noRoom_sellLine() public {
        // A dollar deposit that would push leverage over the sell line is NoRoom, a leverage deposit is not.
        _jumpTo(88e18);
        assertEq(uint8(lens.marketView(address(pool)).zone), uint8(Zone.Sell));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.NoRoom));
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.Open));
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(1e18, 0, bob);
    }

    function test_depositStatus_notSeeded() public {
        _create(Tier.X2, true, bytes32("unseeded"));
        assertFalse(pool.seeded());
        assertEq(uint8(_status(false, 1e18)), uint8(MarketLens.DepositStatus.NotSeeded));
        assertEq(uint8(_status(true, 1e18)), uint8(MarketLens.DepositStatus.NotSeeded));
        vm.prank(creator);
        pool.bind(address(0), operatorAcct);
        _fund(bob, 1e18, address(pool));
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.NotSeeded.selector);
        pool.mintLeverage(1e18, 0, bob);
    }
}

/// @notice `rebalanceable` when the route is the DEX: needs a reserve asset, a router and an elapsed cooldown.
contract MarketLensRebalanceDexTest is CoreFixture {
    function setUp() public override {
        super.setUp();
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        _openV2(Tier.X2, acct(20), 100e18, 100e18, alice, carol);
        usd.mint(address(v2), 1_000_000e18);
        stock.mint(address(v2), 1_000_000e18);
        vm.prank(address(timelock));
        risk.setDexRoute(address(stock), 0, address(v2), address(0), 0, 0, 100, 500e18, 300);
        v2.setRate(address(stock), address(usd), 90e18);
    }

    function test_rebalanceable_dexRouteAndCooldown() public {
        _jumpTo(90e18);
        assertEq(address(pool.stabilityPool()), address(sp));
        assertEq(sp.totalDeposits(), 0);
        assertTrue(lens.marketView(address(pool)).rebalanceable);
        pool.rebalance();
        assertEq(uint8(lens.marketView(address(pool)).zone), uint8(Zone.Sell));
        assertFalse(lens.marketView(address(pool)).rebalanceable, "cooldown");
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
        _warp(300);
        assertTrue(lens.marketView(address(pool)).rebalanceable);
        pool.rebalance();
    }

    function test_rebalanceable_buyZoneWithReserve() public {
        _jumpTo(90e18);
        pool.rebalance();
        assertGt(pool.reserveBalance(), 0);
        _warp(300);
        _jumpTo(140e18);
        v2.setRate(address(usd), address(stock), 0.007142857142857142e18);
        MarketLens.MarketView memory m = lens.marketView(address(pool));
        assertEq(uint8(m.zone), uint8(Zone.Buy));
        assertTrue(m.rebalanceable);
        pool.rebalance();
    }
}
