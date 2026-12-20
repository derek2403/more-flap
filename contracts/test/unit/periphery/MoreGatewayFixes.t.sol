// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PeripheryBase} from "./PeripheryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {IMoreGateway} from "../../../src/periphery/interfaces/IMoreGateway.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";

/// @notice SPEC-V2 §10 items 1 and 2: `pairExit` sized after accrual, and `requestUnstake` under a withdrawal delay.
contract MoreGatewayFixesTest is PeripheryBase {
    uint256 internal constant DELAY = 1 hours;

    function _needed(uint256 xIn) internal view returns (uint256) {
        return (xIn * sUSD.totalSupply() + xT.totalSupply() - 1) / xT.totalSupply();
    }

    function _setDelay() internal {
        vm.prank(address(timelock));
        risk.setSpWithdrawDelay(address(stock), uint32(DELAY));
    }

    // ------------------------------------------------------------------
    // pairExit after funding
    // ------------------------------------------------------------------

    function test_pairExit_allStaked_afterFunding_leavesNoDust() public {
        vm.startPrank(bob);
        uint256 x = gateway.depositLeverage(address(pool), 50e18, 0);
        gateway.depositDollar(address(pool), 30e18, 0);
        vm.stopPrank();
        assertEq(sUSD.balanceOf(bob), 0, "all sUSD staked");
        uint256 staked = sp.depositOf(bob);
        uint256 xIn = x / 10;

        _warp(3 hours);
        uint256 stale = _needed(xIn);
        uint256 snap = vm.snapshotState();
        pool.accrue();
        uint256 expected = _needed(xIn);
        assertGt(expected, stale, "funding raised the sUSD supply");
        assertTrue(vm.revertToState(snap));
        assertLt(expected, staked);

        vm.prank(bob);
        (uint256 sB,,) = gateway.pairExit(address(pool), xIn, 0, 0);
        assertEq(sB, expected);
        assertEq(sUSD.balanceOf(bob), 0, "no sUSD left in the wallet");
        assertEq(sp.depositOf(bob), staked - expected);
        assertEq(xT.balanceOf(bob), x - xIn);
        _assertGatewayEmpty();
    }

    function test_pairExit_allStaked_longGap() public {
        vm.startPrank(bob);
        uint256 x = gateway.depositLeverage(address(pool), 50e18, 0);
        gateway.depositDollar(address(pool), 30e18, 0);
        vm.stopPrank();
        _warp(1 hours);
        vm.prank(bob);
        gateway.pairExit(address(pool), x / 20, 0, 0);
        _warp(1 days);
        vm.prank(bob);
        (uint256 sB,,) = gateway.pairExit(address(pool), x / 20, 0, 0);
        assertGt(sB, 0);
        assertEq(sUSD.balanceOf(bob), 0);
        _assertGatewayEmpty();
    }

    // ------------------------------------------------------------------
    // requestUnstake and the withdrawal delay
    // ------------------------------------------------------------------

    function test_requestUnstake_recordsTheRequestForTheCaller() public {
        _setDelay();
        vm.prank(bob);
        gateway.depositDollar(address(pool), 20e18, 0);
        vm.expectEmit(true, false, false, true, address(sp));
        emit IStabilityPool.WithdrawRequested(bob, 5e18, block.timestamp + DELAY);
        vm.prank(bob);
        gateway.requestUnstake(address(pool), 5e18);
        (uint256 amount, uint256 readyAt) = sp.withdrawRequests(bob);
        assertEq(amount, 5e18);
        assertEq(readyAt, block.timestamp + DELAY);
        _assertGatewayEmpty();
    }

    function test_unstake_withDelay_requestWaitUnstake() public {
        _setDelay();
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), 20e18, 0);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, 0));
        gateway.unstake(address(pool), s);

        uint256 readyAt = block.timestamp + DELAY;
        vm.prank(bob);
        gateway.requestUnstake(address(pool), s);
        _warp(DELAY - 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, readyAt));
        gateway.unstake(address(pool), s);

        _warp(1);
        vm.prank(bob);
        uint256 w = gateway.unstake(address(pool), s);
        assertGt(w, 0);
        assertEq(sUSD.balanceOf(bob), w);
        assertEq(sp.depositOf(bob), 0);
        _assertGatewayEmpty();
    }

    function test_unstakeAndRedeem_withDelay() public {
        _setDelay();
        vm.prank(bob);
        uint256 s = gateway.depositDollar(address(pool), 20e18, 0);
        vm.prank(bob);
        gateway.requestUnstake(address(pool), s / 2);
        _warp(DELAY);

        uint256 stockBefore = stock.balanceOf(bob);
        vm.prank(bob);
        (uint256 so, uint256 ro) = gateway.unstakeAndRedeem(address(pool), s / 2, 0, 0);
        assertGt(so + ro, 0);
        assertEq(stock.balanceOf(bob), stockBefore + so);
        assertEq(usd.balanceOf(bob), ro);
        assertEq(sUSD.balanceOf(bob), 0);
        assertApproxEqAbs(sp.depositOf(bob), s - s / 2, 1e12);
        _assertGatewayEmpty();
    }

    function test_pairExit_withDelay_afterRequest() public {
        _setDelay();
        vm.startPrank(bob);
        uint256 x = gateway.depositLeverage(address(pool), 50e18, 0);
        uint256 s = gateway.depositDollar(address(pool), 30e18, 0);
        vm.stopPrank();
        uint256 xIn = x / 10;

        // Without a request the stake leg is not ready.
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, 0));
        gateway.pairExit(address(pool), xIn, 0, 0);

        vm.prank(bob);
        gateway.requestUnstake(address(pool), s);
        _warp(DELAY + 1 hours);
        uint256 snap = vm.snapshotState();
        pool.accrue();
        uint256 expected = _needed(xIn);
        assertTrue(vm.revertToState(snap));

        vm.prank(bob);
        (uint256 sB,,) = gateway.pairExit(address(pool), xIn, 0, 0);
        assertEq(sB, expected);
        assertEq(sUSD.balanceOf(bob), 0);
        assertEq(xT.balanceOf(bob), x - xIn);
        _assertGatewayEmpty();
    }

    function test_requestUnstake_zeroAmount() public {
        vm.prank(bob);
        vm.expectRevert(IMoreGateway.ZeroAmount.selector);
        gateway.requestUnstake(address(pool), 0);
    }

    function test_requestUnstake_unknownMarket() public {
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IMoreGateway.UnknownMarket.selector, address(sp)));
        gateway.requestUnstake(address(sp), 1e18);
    }

    function test_requestUnstake_blockedOperator() public {
        vm.prank(bob);
        gateway.depositDollar(address(pool), 20e18, 0);
        vm.startPrank(bob);
        pool.setOperatorBlocked(true);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.NotOperator.selector));
        gateway.requestUnstake(address(pool), 1e18);
        vm.stopPrank();
    }
}
