// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {MockPool} from "../../utils/MockPool.sol";
import {FeeOnTransferToken} from "../../utils/MockERC20.sol";

/// @notice StabilityPool accounting with a test-driven pool (U-C13, U-C27..U-C29, revert paths).
contract StabilityPoolTest is CoreFixture {
    MockPool internal mp;
    StabilityPool internal s;
    DollarToken internal d;

    uint256 internal constant D1 = 2020.408163265306122448e18; // SPEC-CORE §11.4 / §11.11
    uint256 internal constant Q1 = 22.675736961451247165e18;

    function setUp() public override {
        super.setUp();
        mp = new MockPool(address(risk), address(stock), vault);
        d = DollarToken(LibClone.clone(address(new DollarToken())));
        d.initialize(address(mp), "MORE Dollar T", "sUSD-T");
        s = StabilityPool(LibClone.clone(address(new StabilityPool())));
        s.initialize(address(mp), address(d), address(stock), address(usd));
        mp.wire(address(s), address(d));
        stock.mint(address(mp), 1_000_000e18);
    }

    function _give(address who, uint256 amount) internal {
        mp.mintDollar(who, amount);
        vm.prank(who);
        d.approve(address(s), type(uint256).max);
    }

    function _dep(address who, uint256 amount) internal {
        _give(who, amount);
        vm.prank(who);
        s.deposit(amount);
    }

    function _reward(uint256 amount) internal {
        _give(keeper, amount);
        vm.prank(keeper);
        s.addReward(amount);
    }

    /// U-C13: SPEC-CORE §11.11 Alice, Bob, Carol.
    function test_worked_example() public {
        _dep(alice, 6000e18);
        _dep(bob, 4000e18);
        mp.doOffset(D1, Q1);
        assertApproxEqAbs(s.depositOf(alice), 4787.755102040816326531e18, 2);
        assertApproxEqAbs(s.depositOf(bob), 3191.83673469387755102e18, 2);
        (uint256 aStock,,) = s.pendingOf(alice);
        (uint256 bStock,,) = s.pendingOf(bob);
        assertApproxEqAbs(aStock, 13.605442176870748299e18, 2);
        assertApproxEqAbs(bStock, 9.070294784580498866e18, 2);
        assertEq(s.totalDeposits(), 10_000e18 - D1);
        _dep(carol, 2000e18);
        _reward(100e18);
        vm.warp(block.timestamp + 3 days);
        (, uint256 aR,) = s.pendingOf(alice);
        (, uint256 bR,) = s.pendingOf(bob);
        (, uint256 cR,) = s.pendingOf(carol);
        assertApproxEqAbs(aR, 47.9755e18, 1e14);
        assertApproxEqAbs(bR, 31.9836e18, 1e14);
        assertApproxEqAbs(cR, 20.0409e18, 1e14);
        assertLe(aR + bR + cR, 100e18);
        assertApproxEqAbs(aR + bR + cR, 100e18, 10);
        // claims pay exactly the pending amounts
        vm.prank(alice);
        (uint256 st, uint256 rw,) = s.claim(alice);
        assertEq(st, aStock);
        assertEq(rw, aR);
        assertEq(stock.balanceOf(alice), aStock);
    }

    /// U-C13: a scale change after deep offsets; MIN_TOTAL kept; shares stay pro rata.
    function test_scaleChange() public {
        _dep(alice, 1_000_000e18);
        mp.doOffset(1_000_000e18 - 1e18, 1000e18);
        assertEq(s.totalDeposits(), 1e18);
        assertEq(s.availableForOffset(), 0);
        _dep(bob, 1_000_000e18);
        uint256 t = s.totalDeposits();
        mp.doOffset(t - 1e18, 1000e18);
        assertEq(s.currentScale(), 1);
        assertEq(s.totalDeposits(), 1e18);
        assertGe(s.P(), 1e27);
        uint256 a = s.depositOf(alice);
        uint256 b = s.depositOf(bob);
        assertLe(a + b, s.totalDeposits());
        assertApproxEqRel(b, 1e18 * 1_000_000e18 / t, 1e9);
        (uint256 aStock,,) = s.pendingOf(alice);
        (uint256 bStock,,) = s.pendingOf(bob);
        // Alice took all of the first gain and 1e-6 of the second
        assertApproxEqRel(aStock, 1000e18 + 1000e18 * 1e18 / t, 1e9);
        assertApproxEqRel(bStock, 1000e18 * 1_000_000e18 / t, 1e9);
        assertLe(aStock + bStock, stock.balanceOf(address(s)));
        // later rewards still reach both in proportion
        _reward(1e18);
        vm.warp(block.timestamp + 3 days);
        (, uint256 bR,) = s.pendingOf(bob);
        assertApproxEqRel(bR, 1e18 * 1_000_000e18 / t, 1e12);
    }

    function test_offset_reverts() public {
        vm.expectRevert(IStabilityPool.NoDeposits.selector);
        mp.doOffset(1, 0);
        _dep(alice, 10e18);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.OffsetTooLarge.selector, 9e18 + 1, 9e18));
        mp.doOffset(9e18 + 1, 0);
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        mp.doOffset(0, 0);
        vm.expectRevert(IStabilityPool.NotPool.selector);
        s.offset(1, 0);
        vm.expectRevert(IStabilityPool.NotPool.selector);
        s.notifyReward(1);
        vm.expectRevert(IStabilityPool.NotPool.selector);
        s.notifyStockFee(1);
        vm.expectRevert(IStabilityPool.NotPool.selector);
        s.creditDeposit(alice, 1);
    }

    /// U-C27: streams release linearly over 3 days; a new add rolls the remainder.
    function test_streams_linear_and_roll() public {
        _dep(alice, 100e18);
        _reward(300e18);
        vm.warp(block.timestamp + 1 days);
        (, uint256 r1,) = s.pendingOf(alice);
        assertApproxEqAbs(r1, 100e18, 1e6);
        _reward(300e18); // 200 left + 300 new over a fresh 3 days
        assertApproxEqAbs(s.streamOf(0).remaining, 500e18, 1e6);
        vm.warp(block.timestamp + 3 days);
        (, uint256 r2,) = s.pendingOf(alice);
        assertApproxEqAbs(r2, 600e18, 10);
        assertLe(r2, 600e18);
    }

    function test_streams_stockFee_and_extra() public {
        _dep(alice, 100e18);
        mp.fee(3e18);
        usd.mint(keeper, 30e18);
        vm.startPrank(keeper);
        usd.approve(address(s), 30e18);
        s.addExtraReward(30e18);
        vm.stopPrank();
        vm.warp(block.timestamp + 1.5 days);
        (uint256 st,, uint256 ex) = s.pendingOf(alice);
        assertApproxEqAbs(st, 1.5e18, 1e6);
        assertApproxEqAbs(ex, 15e18, 1e6);
        vm.warp(block.timestamp + 2 days);
        vm.prank(alice);
        (uint256 so,, uint256 eo) = s.claim(alice);
        assertApproxEqAbs(so, 3e18, 10);
        assertApproxEqAbs(eo, 30e18, 10);
        assertEq(usd.balanceOf(alice), eo);
    }

    /// U-C27: with no deposits the released amount stays queued, then streams again.
    function test_streams_queuedWithoutDeposits() public {
        _reward(300e18);
        vm.warp(block.timestamp + 1 days);
        _dep(alice, 100e18);
        assertApproxEqAbs(s.streamOf(0).queued, 100e18, 1e6);
        (, uint256 r0,) = s.pendingOf(alice);
        assertEq(r0, 0); // not paid at once to the first depositor
        vm.warp(block.timestamp + 1);
        _dep(bob, 100e18); // releases and restarts the queued amount
        assertEq(s.streamOf(0).queued, 0);
        vm.warp(block.timestamp + 3 days);
        (, uint256 a,) = s.pendingOf(alice);
        (, uint256 b,) = s.pendingOf(bob);
        assertApproxEqAbs(a + b, 300e18, 1e6);
        assertLe(a + b, 300e18);
    }

    /// Funding is distributed at once to current stakers (BUILD-NOTES).
    function test_notifyReward_immediate() public {
        _dep(alice, 100e18);
        _dep(bob, 300e18);
        mp.fund(4e18);
        (, uint256 a,) = s.pendingOf(alice);
        (, uint256 b,) = s.pendingOf(bob);
        assertEq(a, 1e18);
        assertEq(b, 3e18);
    }

    /// U-C28: moveDeposit moves the compounded deposit and the same fraction of pending gains.
    function test_moveDeposit() public {
        _dep(alice, 6000e18);
        _dep(bob, 4000e18);
        mp.doOffset(D1, Q1);
        mp.fund(10e18);
        uint256 total = s.totalDeposits();
        uint256 aDep = s.depositOf(alice);
        (uint256 aSt, uint256 aRw,) = s.pendingOf(alice);
        vm.prank(alice);
        s.moveDeposit(dave, aDep / 2);
        assertEq(s.totalDeposits(), total);
        assertApproxEqAbs(s.depositOf(dave), aDep / 2, 1);
        assertApproxEqAbs(s.depositOf(alice), aDep - aDep / 2, 1);
        (uint256 dSt, uint256 dRw,) = s.pendingOf(dave);
        (uint256 a2St, uint256 a2Rw,) = s.pendingOf(alice);
        assertApproxEqAbs(dSt, aSt / 2, 2);
        assertApproxEqAbs(dRw, aRw / 2, 2);
        assertEq(dSt + a2St, aSt);
        assertEq(dRw + a2Rw, aRw);
        // after another offset the moved shares stay pro rata
        mp.doOffset(1000e18, 10e18);
        assertApproxEqAbs(s.depositOf(dave), s.depositOf(alice), 2);
        // the last move takes everything
        vm.prank(alice);
        s.moveDeposit(dave, type(uint256).max);
        assertEq(s.depositOf(alice), 0);
        (uint256 a3St, uint256 a3Rw,) = s.pendingOf(alice);
        assertEq(a3St + a3Rw, 0);
        vm.prank(alice);
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        s.moveDeposit(dave, 1);
        vm.prank(dave);
        vm.expectRevert(IStabilityPool.ZeroAddress.selector);
        s.moveDeposit(address(0), 1);
    }

    /// U-C29: the withdrawal delay.
    function test_withdrawDelay() public {
        _dep(alice, 100e18);
        _dep(vault, 100e18);
        vm.prank(alice);
        s.withdraw(10e18, alice); // delay 0: immediate
        vm.prank(address(timelock));
        risk.setSpWithdrawDelay(address(stock), 1 hours);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, 0));
        s.withdraw(10e18, alice);
        vm.prank(alice);
        s.requestWithdraw(20e18);
        uint256 readyAt = block.timestamp + 1 hours;
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, readyAt));
        s.withdraw(10e18, alice);
        vm.warp(readyAt);
        vm.prank(alice);
        assertEq(s.withdraw(50e18, alice), 20e18); // capped at the request
        // the operator's own position is never delayed
        vm.prank(vault);
        assertEq(s.withdraw(100e18, vault), 100e18);
        // moveDeposit is never delayed
        vm.prank(alice);
        s.moveDeposit(bob, 10e18);
        assertEq(s.depositOf(bob), 10e18);
    }

    function test_depositFor_and_operator() public {
        _give(bob, 50e18);
        vm.prank(bob);
        s.depositFor(alice, 50e18);
        assertEq(s.depositOf(alice), 50e18);
        assertEq(s.depositOf(bob), 0);
        assertEq(d.balanceOf(bob), 0);
        assertGt(mp.accrueCalls(), 0);
        mp.fund(5e18);
        // the operator withdraws and claims for Alice, paying only Alice
        vm.prank(vault);
        s.withdrawFor(alice, 20e18);
        assertEq(d.balanceOf(alice), 20e18);
        vm.prank(vault);
        (, uint256 rw,) = s.claimFor(alice);
        assertEq(rw, 5e18);
        assertEq(d.balanceOf(alice), 25e18);
        assertEq(d.balanceOf(vault), 0);
        vm.prank(bob);
        vm.expectRevert(IStabilityPool.NotOperator.selector);
        s.withdrawFor(alice, 1);
        vm.prank(bob);
        vm.expectRevert(IStabilityPool.NotOperator.selector);
        s.claimFor(alice);
        mp.setBlocked(alice, true);
        vm.prank(vault);
        vm.expectRevert(IStabilityPool.NotOperator.selector);
        s.withdrawFor(alice, 1);
        // pool-credited deposit (mintDollarAndStake path)
        mp.mintAndStake(carol, 7e18);
        assertEq(s.depositOf(carol), 7e18);
    }

    function test_reverts_misc() public {
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        s.deposit(0);
        vm.expectRevert(IStabilityPool.ZeroAddress.selector);
        s.depositFor(address(0), 1);
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        s.withdraw(0, alice);
        vm.expectRevert(IStabilityPool.ZeroAddress.selector);
        s.withdraw(1, address(0));
        vm.expectRevert(IStabilityPool.ZeroAddress.selector);
        s.claim(address(0));
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        s.addReward(0);
        vm.expectRevert(IStabilityPool.ZeroAmount.selector);
        s.requestWithdraw(0);
        vm.expectRevert(IStabilityPool.AlreadyInitialized.selector);
        s.initialize(address(1), address(1), address(1), address(0));
        // a StabilityPool without an extra token
        StabilityPool s2 = StabilityPool(LibClone.clone(address(new StabilityPool())));
        s2.initialize(address(mp), address(d), address(stock), address(0));
        vm.expectRevert(IStabilityPool.NoExtraToken.selector);
        s2.addExtraReward(1);
        // a fee-on-transfer token as the pulled asset trips the balance-delta check
        FeeOnTransferToken fot = new FeeOnTransferToken();
        StabilityPool s3 = StabilityPool(LibClone.clone(address(new StabilityPool())));
        s3.initialize(address(mp), address(fot), address(stock), address(0));
        fot.mint(alice, 100e18);
        vm.startPrank(alice);
        fot.approve(address(s3), 100e18);
        vm.expectRevert(IStabilityPool.TransferAmountMismatch.selector);
        s3.deposit(100e18);
        vm.stopPrank();
    }

    function test_withdrawAll_and_neverBlockedBelowMinTotal() public {
        _dep(alice, 1e18);
        vm.prank(alice);
        assertEq(s.withdraw(type(uint256).max, alice), 1e18);
        assertEq(s.totalDeposits(), 0);
    }

    function testFuzz_equalDepositsEqualOutcomes(uint96 a, uint96 q, uint96 r) public {
        uint256 amt = bound(a, 2e18, 1e27);
        _dep(alice, amt);
        _dep(bob, amt);
        uint256 debt = bound(q, 1, s.availableForOffset());
        mp.doOffset(debt, bound(r, 0, 1e24));
        mp.fund(bound(r, 0, 1e24));
        assertApproxEqAbs(s.depositOf(alice), s.depositOf(bob), 1);
        (uint256 as_, uint256 ar,) = s.pendingOf(alice);
        (uint256 bs, uint256 br,) = s.pendingOf(bob);
        assertApproxEqAbs(as_, bs, 1);
        assertApproxEqAbs(ar, br, 1);
        assertLe(s.depositOf(alice) + s.depositOf(bob), s.totalDeposits());
        assertLe(as_ + bs, stock.balanceOf(address(s)));
    }
}
