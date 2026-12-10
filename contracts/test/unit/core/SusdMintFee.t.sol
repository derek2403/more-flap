// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {ITreasury} from "../../../src/interfaces/ITreasury.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";

/// @notice Review finding 20 (R-03, oracle latency): the sUSD mint fee. Default 10 bps, kept in the pool (xSTOCK
///         NAV), at most `MAX_DOLLAR_MINT_FEE_BPS` (1%), changed only through the 24 h timelock; staking and
///         unstaking sUSD stay free.
///
///         Bound (no reserve, fresh price at the redeem): minting `q` bStock at the stale price `Ps`, waiting for
///         the feed to step to `Pn`, then redeeming the sUSD returns `q * Ps * (1 - fm) * (1 - fr) / Pn` bStock
///         (fm = sUSD mint fee, fr = sUSD redeem fee). The round trip loses unless the feed steps down by more than
///         `1 - (1 - fm)(1 - fr)`: 19.99 bps at the defaults (it was `fr` = 10 bps with a free mint). Above that the
///         trader keeps about `step - fm - fr` of the amount; see `test_F20_largerStepKeepsStepLessFees`.
contract SusdMintFeeTest is CoreFixture {
    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2); // C = 200 bStock at $100, S = 10,000 sUSD (Carol, not staked), X = 1,000, NAV $10
    }

    /// @dev bStock back from: mint sUSD with `stockIn` at the current (stale) feed price, the feed then steps to
    ///      `pNew` in the same block, redeem all the sUSD at `pNew`.
    function _roundTrip(uint256 stockIn, uint256 pNew) internal returns (uint256 stockOut) {
        _fund(bob, stockIn, address(pool));
        vm.prank(bob);
        uint256 sOut = pool.mintDollar(stockIn, 0, bob);
        _price(pNew);
        vm.prank(bob);
        (stockOut,) = pool.redeemDollar(sOut, 0, 0, bob);
    }

    // ------------------------------------------------------------------
    // Stale-price arbitrage
    // ------------------------------------------------------------------

    /// @dev Fails on the old code (free mint): a 15 bps feed step paid 4.99 bps; with the 10 bps fee it loses.
    function test_F20_staleMintRoundTripUnprofitableWithinBound() public {
        uint256 pNew = 99.85e18; // the feed steps down 15 bps after the mint
        uint256 snap = vm.snapshotState();
        _setDollarMintFee(0);
        uint256 outFree = _roundTrip(1e18, pNew);
        // 100 * 0.999 / 99.85 = 1.000500751...: profitable with a free mint.
        assertGt(outFree, 1e18, "free mint: the stale-price round trip was profitable");
        assertApproxEqAbs(outFree, 1.000500751126690035e18, 1e3);
        vm.revertToState(snap);

        assertEq(treasury.fees().dollarMintFeeBps, 10, "default fee");
        uint256 outFee = _roundTrip(1e18, pNew);
        // 100 * 0.999 * 0.999 / 99.85 = 0.999500250...: the round trip now loses.
        assertLt(outFee, 1e18, "with the 0.1% mint fee it is not profitable");
        assertApproxEqAbs(outFee, 0.999500250375563345e18, 1e3);
    }

    /// @dev Any feed step down of at most `1 - 0.999 * 0.999` (19.99 bps) leaves the round trip unprofitable.
    function testFuzz_F20_noProfitUpToBound(uint256 stockIn, uint256 pNew) public {
        stockIn = bound(stockIn, 1e12, 9e18); // within the sUSD headroom to the sell line
        // Ps / Pn <= 1 / (0.999 * 0.999)  <=>  Pn >= 100 * 0.998001
        pNew = bound(pNew, 99.8001e18, 100e18);
        uint256 out = _roundTrip(stockIn, pNew);
        assertLe(out, stockIn, "no profit within the bound");
    }

    /// @dev Documents the bound: above 19.99 bps the trader keeps the step less both fees (here 50 bps -> 30 bps).
    function test_F20_largerStepKeepsStepLessFees() public {
        uint256 pNew = 99.5e18;
        uint256 snap = vm.snapshotState();
        _setDollarMintFee(0);
        uint256 outFree = _roundTrip(1e18, pNew);
        vm.revertToState(snap);
        uint256 outFee = _roundTrip(1e18, pNew);
        // free mint: 100 * 0.999 / 99.5 = 1.004020...; with the fee: 100 * 0.998001 / 99.5 = 1.003016...
        assertApproxEqAbs(outFree, 1.004020100502512562e18, 1e3);
        assertApproxEqAbs(outFee, 1.00301608040201005e18, 1e3);
        // The fee takes exactly 0.1% of the sUSD minted (rounded up for the pool).
        assertApproxEqAbs(outFree - outFee, outFree / 1000, 1e3);
    }

    // ------------------------------------------------------------------
    // The fee stays in the pool and raises NAV
    // ------------------------------------------------------------------

    function test_F20_feeStaysInPoolAndRaisesNav() public {
        _stake(carol, 1000e18); // a staker exists, so a fee sent to stakers would show
        PoolState memory s0 = pool.state();
        assertEq(s0.nav, 10e18);
        uint256 feeToStock = stock.balanceOf(feeTo);
        uint256 feeToDollar = sUSD.balanceOf(feeTo);
        uint256 spStock = stock.balanceOf(address(sp));
        uint256 spDollar = sUSD.balanceOf(address(sp));

        _fund(alice, 10e18, address(pool));
        vm.prank(alice);
        uint256 sOut = pool.mintDollar(10e18, 0, alice);
        assertEq(sOut, 999e18, "$1,000 less 0.1%");

        PoolState memory s1 = pool.state();
        assertEq(s1.collateral, s0.collateral + 10e18, "all of stockIn enters collateral");
        assertEq(stock.balanceOf(address(pool)), s1.collateral, "no bStock parked outside collateral");
        assertEq(s1.dollarSupply, s0.dollarSupply + 999e18, "only the net sUSD is minted");
        assertEq(s1.equityUsd, s0.equityUsd + 1e18, "the $1 fee is xSTOCK equity");
        assertEq(s1.nav, 10.001e18, "NAV rises by fee / X");
        assertEq(stock.balanceOf(feeTo), feeToStock, "nothing to MORE in bStock");
        assertEq(sUSD.balanceOf(feeTo), feeToDollar, "nothing to MORE in sUSD");
        assertEq(stock.balanceOf(address(sp)), spStock, "nothing to stakers in bStock");
        assertEq(sUSD.balanceOf(address(sp)), spDollar, "nothing to stakers in sUSD");
        assertEq(pool.treasuryFeesOwed(), 0);
    }

    function test_F20_freeMintLeavesNavUnchanged() public {
        _setDollarMintFee(0);
        _fund(alice, 10e18, address(pool));
        vm.prank(alice);
        assertEq(pool.mintDollar(10e18, 0, alice), 1000e18);
        assertEq(pool.state().nav, 10e18);
    }

    // ------------------------------------------------------------------
    // Hard maximum and the timelock path
    // ------------------------------------------------------------------

    function test_F20_feeCannotExceedHardMax() public {
        assertEq(treasury.MAX_DOLLAR_MINT_FEE_BPS(), 100, "1% hard maximum");
        FeeSchedule memory f = treasury.fees();
        f.dollarMintFeeBps = 101;
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("dollarMintFeeBps")));
        treasury.setFees(f);
        f.dollarMintFeeBps = type(uint16).max;
        vm.prank(address(timelock));
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("dollarMintFeeBps")));
        treasury.setFees(f);
        // Constructor validates the same way.
        f.dollarMintFeeBps = 101;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("dollarMintFeeBps")));
        new Treasury(address(timelock), guardian, multisig, feeTo, f);
        // The maximum itself is accepted and charged.
        _setDollarMintFee(100);
        _fund(alice, 1e18, address(pool));
        vm.prank(alice);
        assertEq(pool.mintDollar(1e18, 0, alice), 99e18, "1% of $100");
    }

    function test_F20_changeNeedsTimelock() public {
        FeeSchedule memory f = treasury.fees();
        f.dollarMintFeeBps = 20;
        address[4] memory callers = [multisig, guardian, alice, address(pool)];
        for (uint256 i; i < callers.length; ++i) {
            vm.prank(callers[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            treasury.setFees(f);
        }

        bytes memory data = abi.encodeCall(Treasury.setFees, (f));
        // Shorter than the 24 h minimum delay: refused by the timelock.
        vm.prank(multisig);
        vm.expectRevert(
            abi.encodeWithSelector(TimelockController.TimelockInsufficientDelay.selector, 1 days - 1, 1 days)
        );
        timelock.schedule(address(treasury), 0, data, bytes32(0), bytes32("f20"), 1 days - 1);

        vm.prank(multisig);
        timelock.schedule(address(treasury), 0, data, bytes32(0), bytes32("f20"), 1 days);
        vm.warp(block.timestamp + 1 days - 1);
        vm.expectRevert(); // not ready
        timelock.execute(address(treasury), 0, data, bytes32(0), bytes32("f20"));
        assertEq(treasury.fees().dollarMintFeeBps, 10);
        vm.warp(block.timestamp + 1);
        vm.prank(keeper); // anyone executes after the delay
        timelock.execute(address(treasury), 0, data, bytes32(0), bytes32("f20"));
        assertEq(treasury.fees().dollarMintFeeBps, 20, "changed after 24 h");

        // The Flap Guardian can veto a queued change.
        f.dollarMintFeeBps = 100;
        data = abi.encodeCall(Treasury.setFees, (f));
        vm.prank(multisig);
        timelock.schedule(address(treasury), 0, data, bytes32(0), bytes32("f20b"), 1 days);
        bytes32 id = timelock.hashOperation(address(treasury), 0, data, bytes32(0), bytes32("f20b"));
        vm.prank(guardian);
        timelock.cancel(id);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert();
        timelock.execute(address(treasury), 0, data, bytes32(0), bytes32("f20b"));
        assertEq(treasury.fees().dollarMintFeeBps, 20, "veto held");
    }

    // ------------------------------------------------------------------
    // Staking and unstaking stay free
    // ------------------------------------------------------------------

    function test_F20_stakeAndUnstakeFree() public {
        uint256 bal0 = sUSD.balanceOf(carol);
        uint256 supply0 = sUSD.totalSupply();
        _stake(carol, 4000e18);
        assertEq(sp.depositOf(carol), 4000e18, "stake credited in full");
        assertEq(sUSD.balanceOf(carol), bal0 - 4000e18);
        vm.prank(carol);
        uint256 got = sp.withdraw(4000e18, carol);
        assertEq(got, 4000e18, "unstake pays in full");
        assertEq(sUSD.balanceOf(carol), bal0, "round trip costs nothing");
        assertEq(sUSD.totalSupply(), supply0, "no sUSD burned or minted");

        // mintDollarAndStake: the fee is the mint's only; the stake equals the sUSD a plain mint gives.
        _fund(bob, 2e18, address(pool));
        vm.prank(bob);
        uint256 sOut = pool.mintDollarAndStake(1e18, 0, dave);
        assertEq(sOut, 99.9e18);
        assertEq(sp.depositOf(dave), sOut, "stake credited with the whole net mint");
        vm.prank(bob);
        assertEq(pool.mintDollar(1e18, 0, bob), sOut, "same as a plain mint");
    }

    // ------------------------------------------------------------------
    // Quotes report the fee and match the pool
    // ------------------------------------------------------------------

    function testFuzz_F20_lensQuoteMatchesPool(uint16 feeBps, uint256 stockIn) public {
        feeBps = uint16(bound(feeBps, 0, 100));
        stockIn = bound(stockIn, 1e9, 9e18);
        _setDollarMintFee(feeBps);
        (uint256 q, bool ok, uint256 age, uint256 fee) = lens.quoteMintDollar(address(pool), stockIn);
        assertTrue(ok);
        assertEq(age, 0);
        uint256 gross = stockIn * P0 / 1e18;
        assertEq(q + fee, gross, "net + fee = gross");
        assertEq(fee, (gross * feeBps + 9999) / 10_000, "fee rounds up for the pool");
        _fund(bob, stockIn, address(pool));
        vm.prank(bob);
        assertEq(pool.mintDollar(stockIn, q, bob), q, "pool pays the quote");
    }

    function testFuzz_F20_maxMintDollarPassesGate(uint16 feeBps, uint256 price) public {
        feeBps = uint16(bound(feeBps, 0, 100));
        price = bound(price, 96e18, 114e18); // inside the 15% guard step; leverage from about 2.09 down to 1.78
        _setDollarMintFee(feeBps);
        _price(price);
        uint256 maxIn = lens.maxMintDollar(address(pool));
        vm.assume(maxIn > 0);
        _fund(alice, maxIn, address(pool));
        vm.prank(alice);
        pool.mintDollar(maxIn, 0, alice);
        uint256 sell = pool.effectiveBand().sell;
        assertLe(_lev(), sell);
        assertApproxEqAbs(_lev(), sell, 1e12, "lands on the sell line");
    }
}
