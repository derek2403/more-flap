// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PeripheryBase, HookToken} from "./PeripheryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MoreGateway} from "../../../src/periphery/MoreGateway.sol";
import {IMoreGateway} from "../../../src/periphery/interfaces/IMoreGateway.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {StabilityPool} from "../../../src/core/StabilityPool.sol";
import {LeveragePool} from "../../../src/core/LeveragePool.sol";

contract MoreGatewayTest is PeripheryBase {
    uint256 internal constant IN = 10e18;

    // ------------------------------------------------------------------
    // Setup facts
    // ------------------------------------------------------------------

    function test_setup_v2Market() public view {
        assertTrue(pool.leverageOpen());
        assertEq(pool.operator(), address(gateway));
        assertEq(pool.leverageMinter(), address(0));
        assertEq(gateway.registry(), address(registry));
        assertEq(pool.state().leverage, 1.5e18);
    }

    function test_constructor_zeroRegistry() public {
        vm.expectRevert(IMoreGateway.ZeroAddress.selector);
        new MoreGateway(IMarketRegistry(address(0)));
    }

    // ------------------------------------------------------------------
    // depositLeverage
    // ------------------------------------------------------------------

    function test_depositLeverage_matchesPool() public {
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        uint256 direct = pool.mintLeverage(IN, 0, bob);
        assertGt(direct, 0);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        uint256 out = gateway.depositLeverage(address(pool), IN, direct);
        assertEq(out, direct);
        assertEq(xT.balanceOf(bob), direct);
        assertEq(stock.balanceOf(bob), 1000e18 - IN);
        _assertGatewayEmpty();
    }

    function test_depositLeverage_slippage() public {
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        uint256 direct = pool.mintLeverage(IN, 0, bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, direct, direct + 1));
        gateway.depositLeverage(address(pool), IN, direct + 1);
    }

    function test_depositLeverage_belowOldBuyLine() public {
        // Leverage floats down towards 1.0: a large mint lands under the old buy line without reverting.
        stock.mint(bob, 500e18);
        vm.prank(bob);
        gateway.depositLeverage(address(pool), 500e18, 0);
        assertLt(pool.state().leverage, 1.5e18);
        _assertGatewayEmpty();
    }

    function test_depositLeverage_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.depositLeverage(address(pool), 0, 0);
    }

    function test_depositLeverage_noApproval() public {
        vm.prank(bob);
        stock.approve(address(gateway), 0);
        vm.prank(bob);
        vm.expectRevert();
        gateway.depositLeverage(address(pool), IN, 0);
    }

    function test_strayBalanceGoesToCaller() public {
        stock.mint(address(gateway), 3e18);
        vm.prank(bob);
        gateway.depositLeverage(address(pool), IN, 0);
        assertEq(stock.balanceOf(bob), 1000e18 - IN + 3e18);
        _assertGatewayEmpty();
    }

    // ------------------------------------------------------------------
    // depositDollar
    // ------------------------------------------------------------------

    function test_depositDollar_matchesPool() public {
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        uint256 direct = pool.mintDollarAndStake(IN, 0, bob);
        uint256 directStake = sp.depositOf(bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        uint256 out = gateway.depositDollar(address(pool), IN, direct);
        assertEq(out, direct);
        assertEq(out, 1000e18 - 1e18); // 10 stock at $100 less the 10 bps fee
        assertEq(sp.depositOf(bob), directStake);
        assertEq(sp.depositOf(bob), out);
        assertEq(sUSD.balanceOf(bob), 0);
        assertEq(stock.balanceOf(bob), 1000e18 - IN);
        _assertGatewayEmpty();
    }

    function test_depositDollar_slippage() public {
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        uint256 direct = pool.mintDollarAndStake(IN, 0, bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, direct, direct + 1));
        gateway.depositDollar(address(pool), IN, direct + 1);
    }

    function test_depositDollar_aboveSellLineReverts() public {
        stock.mint(bob, 5000e18);
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        gateway.depositDollar(address(pool), 5000e18, 0);
    }

    // ------------------------------------------------------------------
    // redeemLeverage
    // ------------------------------------------------------------------

    function _bobHoldsX() internal returns (uint256 x) {
        vm.prank(bob);
        x = gateway.depositLeverage(address(pool), 50e18, 0);
    }

    function test_redeemLeverage_matchesPool() public {
        uint256 x = _bobHoldsX();
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        (uint256 direct,) = pool.redeemLeverage(x / 2, 0, bob);
        assertGt(direct, 0);
        assertTrue(vm.revertToState(snap));

        uint256 stockBefore = stock.balanceOf(bob);
        vm.prank(bob);
        uint256 out = gateway.redeemLeverage(address(pool), x / 2, direct);
        assertEq(out, direct);
        assertEq(stock.balanceOf(bob) - stockBefore, direct);
        assertEq(xT.balanceOf(bob), x - x / 2);
        _assertGatewayEmpty();
    }

    function test_redeemLeverage_slippage() public {
        uint256 x = _bobHoldsX();
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        (uint256 direct,) = pool.redeemLeverage(x, 0, bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, direct, direct + 1));
        gateway.redeemLeverage(address(pool), x, direct + 1);
        assertEq(xT.balanceOf(bob), x);
    }

    function test_redeemLeverage_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.redeemLeverage(address(pool), 0, 0);
    }

    // ------------------------------------------------------------------
    // stake / unstake
    // ------------------------------------------------------------------

    function test_stake_movesWalletSusdIntoStake() public {
        vm.prank(bob);
        uint256 s = pool.mintDollar(IN, 0, bob);
        assertEq(sUSD.balanceOf(bob), s);

        vm.prank(bob);
        gateway.stake(address(pool), s);
        assertEq(sUSD.balanceOf(bob), 0);
        assertEq(sp.depositOf(bob), s);
        _assertGatewayEmpty();
    }

    function test_stake_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.stake(address(pool), 0);
    }

    function test_unstake_matchesPool() public {
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), IN, 0);

        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        uint256 direct = sp.withdraw(s / 2, bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        uint256 out = gateway.unstake(address(pool), s / 2);
        assertEq(out, direct);
        assertEq(out, s / 2);
        assertEq(sUSD.balanceOf(bob), s / 2);
        assertEq(sp.depositOf(bob), s - s / 2);
        _assertGatewayEmpty();
    }

    function test_unstake_cappedAtDeposit() public {
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), IN, 0);
        vm.prank(bob);
        uint256 out = gateway.unstake(address(pool), s * 3);
        assertEq(out, s);
        assertEq(sUSD.balanceOf(bob), s);
    }

    function test_unstake_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.unstake(address(pool), 0);
    }

    // ------------------------------------------------------------------
    // unstakeAndRedeem / redeemDollar
    // ------------------------------------------------------------------

    function test_unstakeAndRedeem_matchesPool() public {
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), 20e18, 0);

        uint256 snap = vm.snapshotState();
        vm.startPrank(bob);
        sp.withdraw(s, bob);
        (uint256 dStock, uint256 dReserve) = pool.redeemDollar(s, 0, 0, bob);
        vm.stopPrank();
        uint256 directStock = stock.balanceOf(bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        (uint256 so, uint256 ro) = gateway.unstakeAndRedeem(address(pool), s, dStock, dReserve);
        assertEq(so, dStock);
        assertEq(ro, dReserve);
        assertEq(stock.balanceOf(bob), directStock);
        assertEq(sp.depositOf(bob), 0);
        assertEq(sUSD.balanceOf(bob), 0);
        _assertGatewayEmpty();
    }

    function test_unstakeAndRedeem_slippage() public {
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), 20e18, 0);
        uint256 snap = vm.snapshotState();
        vm.startPrank(bob);
        sp.withdraw(s, bob);
        (uint256 dStock,) = pool.redeemDollar(s, 0, 0, bob);
        vm.stopPrank();
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, dStock, dStock + 1));
        gateway.unstakeAndRedeem(address(pool), s, dStock + 1, 0);
        assertEq(sp.depositOf(bob), s);
    }

    function test_redeemDollar_matchesPool() public {
        vm.prank(bob);
        uint256 s = pool.mintDollar(20e18, 0, bob);

        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        (uint256 dStock, uint256 dReserve) = pool.redeemDollar(s, 0, 0, bob);
        assertTrue(vm.revertToState(snap));

        uint256 stockBefore = stock.balanceOf(bob);
        vm.prank(bob);
        (uint256 so, uint256 ro) = gateway.redeemDollar(address(pool), s, dStock, dReserve);
        assertEq(so, dStock);
        assertEq(ro, dReserve);
        assertEq(stock.balanceOf(bob) - stockBefore, dStock);
        assertEq(sUSD.balanceOf(bob), 0);
        _assertGatewayEmpty();
    }

    function test_redeemDollar_slippage() public {
        vm.prank(bob);
        uint256 s = pool.mintDollar(20e18, 0, bob);
        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        (uint256 dStock,) = pool.redeemDollar(s, 0, 0, bob);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, dStock, dStock + 1));
        gateway.redeemDollar(address(pool), s, dStock + 1, 0);
    }

    function test_redeemDollar_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.redeemDollar(address(pool), 0, 0, 0);
    }

    // ------------------------------------------------------------------
    // claim
    // ------------------------------------------------------------------

    function _bobStakesAndRewardsAccrue() internal {
        vm.prank(bob);
        gateway.depositDollar(address(pool), 20e18, 0);
        usd.mint(address(this), 300e18);
        usd.approve(address(sp), type(uint256).max);
        sp.addExtraReward(300e18);
        // A leverage mint pays a stock fee to stakers.
        vm.prank(alice);
        gateway.depositLeverage(address(pool), 50e18, 0);
        _warp(3 days);
    }

    function test_claim_matchesPool() public {
        _bobStakesAndRewardsAccrue();

        uint256 snap = vm.snapshotState();
        vm.prank(bob);
        (uint256 dStock, uint256 dReward, uint256 dExtra) = sp.claim(bob);
        assertGt(dExtra, 0);
        assertGt(dStock, 0);
        assertTrue(vm.revertToState(snap));

        uint256 stockBefore = stock.balanceOf(bob);
        uint256 usdBefore = usd.balanceOf(bob);
        vm.prank(bob);
        (uint256 so, uint256 ro, uint256 eo) = gateway.claim(address(pool));
        assertEq(so, dStock);
        assertEq(ro, dReward);
        assertEq(eo, dExtra);
        assertEq(stock.balanceOf(bob) - stockBefore, dStock);
        assertEq(usd.balanceOf(bob) - usdBefore, dExtra);
        _assertGatewayEmpty();
    }

    // ------------------------------------------------------------------
    // pairExit
    // ------------------------------------------------------------------

    function _needed(uint256 xIn) internal view returns (uint256) {
        return (xIn * sUSD.totalSupply() + xT.totalSupply() - 1) / xT.totalSupply();
    }

    /// @dev Bob holds xSTOCK plus sUSD split between stake and wallet.
    function _bobPair(uint256 staked, uint256 walletS) internal returns (uint256 x) {
        vm.startPrank(bob);
        x = gateway.depositLeverage(address(pool), 50e18, 0);
        if (staked > 0) gateway.depositDollar(address(pool), staked, 0);
        if (walletS > 0) pool.mintDollar(walletS, 0, bob);
        vm.stopPrank();
    }

    function _directPair(uint256 xIn, uint256 unstakeFirst)
        internal
        returns (uint256 sB, uint256 so, uint256 ro)
    {
        vm.startPrank(bob);
        if (unstakeFirst > 0) sp.withdraw(unstakeFirst, bob);
        (sB, so, ro) = pool.redeemPair(xIn, bob, 0, 0, bob);
        vm.stopPrank();
    }

    function test_pairExit_fullyFromStake() public {
        uint256 x = _bobPair(30e18, 0);
        uint256 staked = sp.depositOf(bob);
        uint256 xIn = x / 10;
        uint256 needed = _needed(xIn);
        assertLt(needed, staked);

        uint256 snap = vm.snapshotState();
        (uint256 dS, uint256 dSt, uint256 dR) = _directPair(xIn, needed);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        (uint256 sB, uint256 so, uint256 ro) = gateway.pairExit(address(pool), xIn, dSt, dR);
        assertEq(sB, dS);
        assertEq(sB, needed);
        assertEq(so, dSt);
        assertEq(ro, dR);
        assertEq(sp.depositOf(bob), staked - needed);
        assertEq(sUSD.balanceOf(bob), 0);
        assertEq(xT.balanceOf(bob), x - xIn);
        _assertGatewayEmpty();
    }

    function test_pairExit_stakeThenWallet() public {
        uint256 x = _bobPair(1e18, 30e18);
        uint256 staked = sp.depositOf(bob);
        uint256 walletBefore = sUSD.balanceOf(bob);
        uint256 xIn = x / 2;
        uint256 needed = _needed(xIn);
        assertGt(needed, staked);
        assertLe(needed, staked + walletBefore);

        uint256 snap = vm.snapshotState();
        (uint256 dS, uint256 dSt, uint256 dR) = _directPair(xIn, staked);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        (uint256 sB, uint256 so, uint256 ro) = gateway.pairExit(address(pool), xIn, dSt, dR);
        assertEq(sB, dS);
        assertEq(so, dSt);
        assertEq(ro, dR);
        assertEq(sp.depositOf(bob), 0);
        assertEq(sUSD.balanceOf(bob), walletBefore + staked - needed);
        _assertGatewayEmpty();
    }

    function test_pairExit_walletOnly() public {
        uint256 x = _bobPair(0, 30e18);
        uint256 walletBefore = sUSD.balanceOf(bob);
        uint256 xIn = x / 10;

        uint256 snap = vm.snapshotState();
        (uint256 dS, uint256 dSt, uint256 dR) = _directPair(xIn, 0);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        (uint256 sB, uint256 so, uint256 ro) = gateway.pairExit(address(pool), xIn, dSt, dR);
        assertEq(sB, dS);
        assertEq(so, dSt);
        assertEq(ro, dR);
        assertEq(sUSD.balanceOf(bob), walletBefore - sB);
        _assertGatewayEmpty();
    }

    function test_pairExit_slippage() public {
        uint256 x = _bobPair(30e18, 0);
        uint256 xIn = x / 10;
        uint256 snap = vm.snapshotState();
        (, uint256 dSt,) = _directPair(xIn, _needed(xIn));
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, dSt, dSt + 1));
        gateway.pairExit(address(pool), xIn, dSt + 1, 0);
    }

    function test_pairExit_notEnoughDollarReverts() public {
        uint256 x = _bobPair(0, 0);
        vm.prank(bob);
        vm.expectRevert();
        gateway.pairExit(address(pool), x / 2, 0, 0);
        assertEq(xT.balanceOf(bob), x);
    }

    function test_pairExit_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.pairExit(address(pool), 0, 0, 0);
    }

    // ------------------------------------------------------------------
    // UnknownMarket
    // ------------------------------------------------------------------

    function test_unknownMarket_everyFunction() public {
        address[4] memory bad = [address(0xBEEF), address(sp), address(sUSD), address(xT)];
        for (uint256 i; i < bad.length; ++i) {
            bytes memory err = abi.encodeWithSelector(IMoreGateway.UnknownMarket.selector, bad[i]);
            vm.startPrank(bob);
            vm.expectRevert(err);
            gateway.depositLeverage(bad[i], IN, 0);
            vm.expectRevert(err);
            gateway.depositDollar(bad[i], IN, 0);
            vm.expectRevert(err);
            gateway.redeemLeverage(bad[i], IN, 0);
            vm.expectRevert(err);
            gateway.unstake(bad[i], IN);
            vm.expectRevert(err);
            gateway.stake(bad[i], IN);
            vm.expectRevert(err);
            gateway.unstakeAndRedeem(bad[i], IN, 0, 0);
            vm.expectRevert(err);
            gateway.redeemDollar(bad[i], IN, 0, 0);
            vm.expectRevert(err);
            gateway.claim(bad[i]);
            vm.expectRevert(err);
            gateway.pairExit(bad[i], IN, 0, 0);
            vm.stopPrank();
        }
    }

    function test_tokenViews_returnTheMarketTokens() public view {
        assertEq(gateway.stockOf(address(pool)), address(stock));
        assertEq(gateway.leverageTokenOf(address(pool)), address(xT));
        assertEq(gateway.dollarTokenOf(address(pool)), address(sUSD));
    }

    function test_tokenViews_unknownMarket() public {
        address[4] memory bad = [address(0xBEEF), address(sp), address(sUSD), address(0)];
        for (uint256 i; i < bad.length; ++i) {
            bytes memory err = abi.encodeWithSelector(IMoreGateway.UnknownMarket.selector, bad[i]);
            vm.expectRevert(err);
            gateway.stockOf(bad[i]);
            vm.expectRevert(err);
            gateway.leverageTokenOf(bad[i]);
            vm.expectRevert(err);
            gateway.dollarTokenOf(bad[i]);
        }
    }

    function test_stockViews_passRiskConfigThrough() public {
        assertEq(gateway.stockCount(), risk.stockCount());
        assertGe(gateway.stockCount(), 1);
        assertEq(gateway.stockAt(0), risk.stocks(0));
        assertEq(gateway.stockAt(0), address(stock));
        assertTrue(gateway.stockListed(address(stock)));
        assertFalse(gateway.stockListed(address(0xBEEF)));

        vm.prank(address(timelock));
        risk.setListed(address(stock), false);
        assertFalse(gateway.stockListed(address(stock)));
        // An unlisted stock stays in the list: the list only grows.
        assertEq(gateway.stockCount(), risk.stockCount());
        assertEq(gateway.stockAt(0), address(stock));
    }

    function test_stockAt_outOfRangeReverts() public {
        uint256 n = gateway.stockCount();
        vm.expectRevert();
        gateway.stockAt(n);
    }

    function test_unknownMarket_zeroAddress() public {
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IMoreGateway.UnknownMarket.selector, address(0)));
        gateway.claim(address(0));
    }

    function test_secondMarketIsKnown() public {
        LeveragePool first = pool;
        _openV2(Tier.X1_5, bytes32("second"), 100e18, 25e18);
        assertTrue(address(pool) != address(first));
        _user(bob);
        vm.prank(bob);
        uint256 out = gateway.depositLeverage(address(pool), IN, 0);
        assertGt(out, 0);
        assertEq(xT.balanceOf(bob), out);
    }

    // ------------------------------------------------------------------
    // A user who blocked the operator
    // ------------------------------------------------------------------

    function test_blockedOperator() public {
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), 20e18, 0);
        vm.prank(bob);
        uint256 x = gateway.depositLeverage(address(pool), 20e18, 0);
        vm.prank(bob);
        pool.mintDollar(5e18, 0, bob);
        vm.prank(bob);
        pool.setOperatorBlocked(true);

        bytes memory notOp = abi.encodeWithSelector(ILeveragePool.NotOperator.selector);
        vm.startPrank(bob);
        vm.expectRevert(notOp);
        gateway.unstake(address(pool), s);
        vm.expectRevert(notOp);
        gateway.unstakeAndRedeem(address(pool), s, 0, 0);
        vm.expectRevert(notOp);
        gateway.redeemDollar(address(pool), 1e18, 0, 0);
        vm.expectRevert(notOp);
        gateway.claim(address(pool));
        vm.expectRevert(notOp);
        gateway.pairExit(address(pool), x / 10, 0, 0);
        vm.stopPrank();

        // Nothing moved, and the paths that need no operator right still work.
        assertEq(sp.depositOf(bob), s);
        assertEq(xT.balanceOf(bob), x);
        vm.prank(bob);
        gateway.depositLeverage(address(pool), IN, 0);
        vm.prank(bob);
        gateway.redeemLeverage(address(pool), x / 2, 0);
        _assertGatewayEmpty();

        // Direct use of the pool and StabilityPool still works for the blocked user.
        vm.prank(bob);
        assertEq(sp.withdraw(s, bob), s);
    }

    // ------------------------------------------------------------------
    // Reentrancy
    // ------------------------------------------------------------------

    function test_reentrancy_guardedDuringClaim() public {
        HookToken hook = new HookToken();
        // A second market whose extra reward token calls back into the gateway while the gateway pays a claim.
        MarketParams memory p = MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: true,
            label: "HOOK2X",
            salt: bytes32("hook"),
            extraRewardToken: address(hook)
        });
        vm.prank(creator);
        MarketAddresses memory m = registry.createMarket(p);
        LeveragePool hp = LeveragePool(m.pool);
        stock.mint(creator, 150e18);
        vm.startPrank(creator);
        hp.bind(address(0), address(gateway));
        stock.approve(address(hp), 150e18);
        hp.seed(100e18, 50e18, seedHolder, seedHolder);
        vm.stopPrank();

        vm.prank(bob);
        gateway.depositDollar(address(hp), 20e18, 0);
        hook.mint(address(this), 100e18);
        hook.approve(m.stabilityPool, type(uint256).max);
        StabilityPool(m.stabilityPool).addExtraReward(100e18);
        _warp(3 days);

        hook.arm(address(gateway), abi.encodeCall(MoreGateway.depositLeverage, (address(hp), IN, 0)));
        vm.prank(bob);
        (,, uint256 extra) = gateway.claim(address(hp));

        assertGt(extra, 0);
        assertTrue(hook.hookRan());
        assertFalse(hook.hookSucceeded());
        assertEq(bytes4(hook.hookReturn()), ReentrancyGuardTransient.Reentrancy.selector);
        assertEq(hook.balanceOf(bob), extra);
    }
}
