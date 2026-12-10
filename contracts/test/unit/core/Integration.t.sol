// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {IMarketToken} from "../../../src/interfaces/IMarketToken.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";

/// @notice Pool + StabilityPool together: just-in-time staking (U-C26), mintDollarAndStake, tokens.
contract IntegrationTest is CoreFixture {
    uint256 internal constant DAY_AT_TARGET = 2_191_780_821_917_808_219;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        vm.prank(carol);
        sUSD.transfer(alice, 2000e18);
        _stake(carol, 5000e18);
    }

    /// U-C26: deposit, accrue(), withdraw in one block earns 0.
    function test_jit_sameBlock_earnsNothing() public {
        _warp(1 days); // a day of unaccrued funding
        _stake(alice, 1000e18);
        pool.accrue();
        vm.prank(alice);
        sp.withdraw(type(uint256).max, alice);
        (uint256 st, uint256 rw, uint256 ex) = sp.pendingOf(alice);
        assertEq(st + rw + ex, 0);
        assertEq(sUSD.balanceOf(alice), 2000e18);
        // Carol, staked during the day, received the 90% share
        (, uint256 c,) = sp.pendingOf(carol);
        assertApproxEqAbs(c, DAY_AT_TARGET - DAY_AT_TARGET / 10, 2);
    }

    /// U-C26: a deposit made after a day of unaccrued funding earns none of it.
    function test_jit_lateDeposit_earnsNoneOfThePastDay() public {
        _warp(1 days);
        _stake(alice, 1000e18);
        (, uint256 a,) = sp.pendingOf(alice);
        assertEq(a, 0);
        // another day: Alice earns her share of the second day only
        _warp(1 days);
        pool.accrue();
        (, a,) = sp.pendingOf(alice);
        (, uint256 c,) = sp.pendingOf(carol);
        assertGt(a, 0);
        assertApproxEqRel(c - DAY_AT_TARGET * 9 / 10, a * 5, 1e15); // Carol has 5x Alice's stake
    }

    function test_mintDollarAndStake() public {
        _fund(bob, 5e18, address(pool));
        vm.prank(bob);
        uint256 sOut = pool.mintDollarAndStake(5e18, 499.5e18, dave);
        assertEq(sOut, 499.5e18); // $500 less the 0.1% sUSD mint fee; staking itself is free
        assertEq(sp.depositOf(dave), 499.5e18);
        assertEq(sUSD.balanceOf(dave), 0);
        assertEq(sp.totalDeposits(), 5499.5e18);
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.mintDollarAndStake(1e18, 0, address(0));
    }

    function test_tokens_onlyPool() public {
        vm.expectRevert(IMarketToken.NotPool.selector);
        sUSD.mint(alice, 1);
        vm.expectRevert(IMarketToken.NotPool.selector);
        sUSD.burn(carol, 1);
        vm.expectRevert(IMarketToken.NotPool.selector);
        xT.mint(alice, 1);
        vm.expectRevert(IMarketToken.NotPool.selector);
        xT.burn(vault, 1);
        assertEq(sUSD.pool(), address(pool));
        assertEq(sUSD.registry(), address(registry));
        assertEq(sUSD.decimals(), 18);
        // no implicit Permit2 allowance
        assertEq(sUSD.allowance(carol, 0x000000000022D473030F116dDEE9F6B43aC78BA3), 0);
    }

    /// Invariant 2 spot check: supplies match the pool's view after a mixed sequence.
    function test_supplies_match() public {
        _fund(bob, 20e18, address(pool));
        vm.prank(bob);
        pool.mintDollar(5e18, 0, bob);
        _fund(vault, 20e18, address(pool));
        vm.prank(vault);
        pool.mintLeverage(5e18, 0, vault);
        PoolState memory s = pool.state();
        assertEq(s.dollarSupply, sUSD.totalSupply());
        assertEq(s.leverageSupply, xT.totalSupply());
        assertGe(stock.balanceOf(address(pool)), pool.collateral());
    }
}
