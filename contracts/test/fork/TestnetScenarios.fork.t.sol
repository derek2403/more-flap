// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "./LaunchMore.fork.t.sol";

/// @notice Testnet-only fork scenarios against the live Flap Portal (TEST-PLAN FT-09b, FT-13, FT-14, FT-15, FT-28).
///         They move the `MockFeed` price and convert through `MockSwapRouter`, which only the testnet setup has
///         (TEST-PLAN §6 marks them "testnet"). Run by `LaunchBSCTestForkTest`.
abstract contract LaunchForkTestnetTest is LaunchForkMoreTest {
    uint256 internal constant LEV_TOL = 1e13;

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _settleAll() internal {
        address[] memory a = new address[](4);
        (a[0], a[1], a[2], a[3]) = (alice, bob, carol, dave);
        vm.prank(keeper);
        launcher.settleMany(a);
    }

    /// @dev Moves the bStock to `p` one step window later, so the pool's price guard accepts any step
    ///      (`updatedAt > lastGoodAt + stepWindow`); BNB stays pinned at $450.
    function _moveTo(uint256 p) internal {
        vm.warp(block.timestamp + 3601);
        feed.pushPrice(int256(p));
        _pinBnb(450e8);
    }

    /// @dev Native revenue for the vault, booked by `receive()` (as the tax processor's dispatch is).
    function _revenue(uint256 amount) internal {
        vm.deal(address(this), amount);
        (bool ok,) = address(vault).call{value: amount}("");
        assertTrue(ok, "revenue booked");
    }

    function _cycle() internal returns (CycleReport memory r) {
        vm.prank(keeper);
        r = vault.cycle();
    }

    function _approveVault(address who) internal {
        vm.startPrank(who);
        stock.approve(address(vault), type(uint256).max);
        IERC20(token).approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    function _assertBacking(string memory where) internal view {
        uint256 x = _xSupply();
        assertEq(vault.inventory() + x, 400_000e18, where);
        assertEq(IERC20(pool.leverageToken()).balanceOf(address(vault)), x, where);
    }

    // ------------------------------------------------------------------
    // FT-09b FFULL (filled to the $100,000 cap at target), then price -25% and a rebalance
    // ------------------------------------------------------------------

    /// @dev Fills the F2X market to its cap at L = 2: equal USD amounts of sUSD and xSTOCK per round.
    function _fillToCap() internal {
        address f = alice;
        stock.mint(f, 1000e18);
        _approveVault(f);
        uint256 p = pool.state().price;
        vm.startPrank(f);
        for (uint256 i; i < 40; ++i) {
            uint256 room = pool.mintCap() - pool.state().valueUsd;
            if (room < 1e12) break;
            uint256 usd = room / 2 < 2000e18 ? room / 2 : 2000e18;
            vault.depositDollar(usd * 1e18 / p, 0);
            // xSTOCK mint fee 0.4% is taken from stockIn: net = usd / P
            vault.depositLeverage(usd * 1e18 * 10_000 / (p * 9960), 0);
        }
        vm.stopPrank();
    }

    function test_FT09b_fullThenDropAndRebalance() public {
        _openF2X();
        _settleAll();
        _fillToCap();
        _approx(pool.state().valueUsd, 100_000e18, 1e13, "V at the $100,000 cap");
        // The 0.1% sUSD mint fee stays in the pool as equity, so NAV ends a little above $1 and the fill mints a
        // little under 50,000 X (49,998.94 on this path); X plus the inventory is still the 400,000 supply.
        uint256 xFull = _xSupply();
        assertLe(xFull, 50_000e18, "FFULL X at most 50,000 (the sUSD mint fee raises NAV)");
        _approx(xFull, 50_000e18, 5e18, "FFULL X 50,000 within 0.01%");
        _approx(vault.inventory() + xFull, 400_000e18, 1e13, "FFULL X + inventory 400,000");
        assertGt(pool.state().nav, 1e18, "sUSD mint fees kept in the pool raise NAV");
        assertEq(vault.marketInfo().navAtExhaustion, 0.125e18, "navAtExhaustion 0.125");
        _approx(pool.state().leverage, 2e18, 1e15, "filled at target");
        _assertBacking("I-01 at the cap");

        stock.mint(bob, 20e18);
        _approveVault(bob);
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        vault.depositLeverage(1e18, 0);

        // price -25%: sell zone; the StabilityPool takes the offset and L returns to 2.0
        _moveTo(97.5e18);
        PoolState memory s = pool.state();
        assertEq(uint8(s.zone), uint8(Zone.Sell), "sell zone at -25%");
        _approx(s.leverage, 3e18, 1e16, "L about 3.0 at -25%");
        uint256 inv = vault.inventory();
        vm.prank(keeper);
        (, uint256 lAfter) = pool.rebalance();
        _approx(lAfter, 2e18, LEV_TOL, "L back to 2.0");
        assertEq(vault.inventory(), inv, "rebalance leaves the inventory");
        assertEq(vault.marketInfo().navAtExhaustion, 0.125e18, "navAtExhaustion unchanged");

        // vault mints still succeed and draw on the inventory 1:1
        uint256 b0 = IERC20(token).balanceOf(bob);
        vm.prank(bob);
        uint256 out = vault.depositLeverage(10e18, 0);
        assertGt(out, 0, "mint after the rebalance");
        assertEq(vault.inventory(), inv - out, "inventory falls by the tokens minted");
        assertEq(IERC20(token).balanceOf(bob) - b0, out, "untaxed delivery");
        _assertBacking("I-01 after the rebalance and mint");
    }

    // ------------------------------------------------------------------
    // FT-13 tax conversion and cushion through MockSwapRouter
    // ------------------------------------------------------------------

    function test_FT13_conversionAndCushion() public {
        _openF2X();
        _settleAll();
        address proc = IFlapTaxToken(token).taxProcessor();
        _generateTax(proc);
        uint256 dispatched = ITaxBalances(proc).marketQuoteBalance();
        assertGt(dispatched, 0, "real tax waiting in the processor");
        _revenue(10 ether); // enough revenue that the $1,000 chunk cap binds
        _warp(block.timestamp);
        uint256 dc = sp.depositOf(carol);
        uint256 dd = sp.depositOf(dave);

        CycleReport memory r = _cycle();
        assertEq(r.split, 10 ether + dispatched, "dispatched tax and direct revenue split once");
        SwapRoute memory rt = fc.route(address(0), address(stock));
        _approx(r.quoteIn, uint256(rt.maxChunkUsd) * 1e18 / 450e18, 1, "one chunk at the $1,000 cap");
        assertLe(r.quoteIn * 450, uint256(rt.maxChunkUsd) * 1e18, "chunk <= cap");
        uint256 fair = r.quoteIn * 450e18 / 130e18;
        uint256 minOut = fair * (10_000 - rt.maxSlippageBps) / 10_000;
        assertGe(r.stockOut, minOut, "output >= the oracle-bounded minOut");
        _approx(r.stockOut, fair, 1e6, "filled at the oracle prices");
        // sUSD minted at $130 less the 0.1% sUSD mint fee (kept in the pool).
        _approx(r.stakerSusd, r.stockOut * 8000 / 10_000 * 130 * 999 / 1000, 1e9, "stakers' 80% minted as sUSD");
        _approx(r.cushionSusd, r.stockOut * 2000 / 10_000 * 130 * 999 / 1000, 1e9, "cushion 20% minted as sUSD");
        (uint256 staked,) = vault.cushion();
        assertEq(staked, sp.depositOf(address(vault)), "cushion staked in the vault's own position");
        _approx(staked, r.cushionSusd, 1, "the whole cushion sUSD staked");
        assertEq(r.skippedMask, 0, "nothing skipped");
        assertEq(vault.accountedQuote(), address(vault).balance, "baseline = balance");

        // the stakers' sUSD streams over 3 days, pro rata to the deposits
        (, uint256 rc0,) = sp.pendingOf(carol);
        _warp(block.timestamp + 3 days);
        pool.accrue(); // books the funding of those days too (paid pro rata as well)
        (, uint256 rc,) = sp.pendingOf(carol);
        (, uint256 rd,) = sp.pendingOf(dave);
        assertGt(rc, rc0, "streamed, not paid at once");
        assertApproxEqRel(rc * 1e18 / rd, dc * 1e18 / dd, 1e9, "Carol : Dave = their deposits");
        uint256 dv = sp.depositOf(address(vault));
        assertGe(rc + rd, r.stakerSusd * (dc + dd) / (dc + dd + dv) * 999 / 1000, "stakers received the stream");
        (, uint256 rew,, uint256 paid) = _claim(carol);
        _approx(rew, rc, 1e6, "Carol claims her streamed sUSD");
        assertEq(paid, rew, "paid to Carol in sUSD");
    }

    // ------------------------------------------------------------------
    // FT-14 cover: the price falls until CR < 1; pending cushion bStock first, then staked cushion sUSD
    // ------------------------------------------------------------------

    function test_FT14_cover() public {
        _openF2X();
        _settleAll();
        (uint256 z0, uint256 z1) = vault.cover();
        assertEq(z0 + z1, 0, "CR >= 1: cover returns (0, 0)");

        // a cushion in both forms: staked sUSD (mints open), then pending bStock (mints paused)
        _revenue(10 ether);
        _cycle();
        _warp(block.timestamp + 300);
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), true);
        CycleReport memory r = _cycle();
        assertTrue(r.skippedMask & (1 << 8) != 0, "cushion mint skipped while paused");
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), false);
        (uint256 staked, uint256 pendingStock) = vault.cushion();
        assertGt(staked, 0, "staked cushion");
        assertGt(pendingStock, 0, "pending cushion bStock");

        // push the MockFeed down until CR is about 0.995
        PoolState memory s = pool.state();
        _moveTo(s.dollarSupply * 0.995e18 / s.collateral);
        s = pool.state();
        assertLt(s.backing, 1e18, "CR < 1");
        uint256 need = s.dollarSupply - s.valueUsd;
        assertGt(need, pendingStock * s.price / 1e18, "the bStock alone is not enough");

        uint256 sSupply = IERC20(pool.dollarToken()).totalSupply();
        uint256 c0 = pool.collateral();
        (uint256 donated, uint256 retired) = vault.cover();
        assertEq(donated, pendingStock, "pending cushion bStock donated first, all of it");
        assertEq(pool.collateral() - c0, donated, "donated to the collateral");
        assertGt(retired, 0, "then staked sUSD retired");
        assertLt(retired, staked, "only what CR = 1 needs");
        assertEq(sSupply - IERC20(pool.dollarToken()).totalSupply(), retired, "S lowered by the retired sUSD");
        (uint256 stakedAfter, uint256 pendingAfter) = vault.cushion();
        assertEq(stakedAfter, staked - retired, "cushion position reduced");
        assertEq(pendingAfter, 0, "no pending bStock left");
        PoolState memory a = pool.state();
        assertGe(a.backing, 1e18, "CR back to 1");
        assertLe(a.backing, 1e18 + 1e12, "and not more than needed");
        (z0, z1) = vault.cover();
        assertEq(z0 + z1, 0, "CR >= 1 again: (0, 0)");
        assertEq(vault.accounting().totalCovered, donated * s.price / 1e18 + retired, "totalCovered");
    }

    // ------------------------------------------------------------------
    // FT-15 zones: -10% (sell, SP rebalance), +10% (buy, no reserve, xSTOCK mints blocked), -30% (sell)
    // ------------------------------------------------------------------

    function test_FT15_zones() public {
        _openF2X();
        _settleAll();
        stock.mint(bob, 50e18);
        _approveVault(bob);

        // -10%: L 2.25, sell zone; the StabilityPool offset returns L to 2.0
        _moveTo(117e18);
        PoolState memory s = pool.state();
        assertEq(uint8(s.zone), uint8(Zone.Sell), "-10%: sell zone");
        _approx(s.leverage, 2.25e18, 1e15, "L 2.25");
        uint256 dep0 = sp.totalDeposits();
        vm.prank(keeper);
        (uint256 lb, uint256 la) = pool.rebalance();
        assertGt(lb, la);
        _approx(la, 2e18, LEV_TOL, "L back to 2.0");
        assertLt(sp.totalDeposits(), dep0, "sUSD burned from the StabilityPool");
        assertGt(stock.balanceOf(address(sp)), 0, "bStock to the StabilityPool");

        // +10% (143): buy zone; no reserve asset, so no route; xSTOCK mints are blocked below 1.85
        _moveTo(143e18);
        s = pool.state();
        assertEq(uint8(s.zone), uint8(Zone.Buy), "+10%: buy zone");
        assertLt(s.leverage, 1.85e18, "under the buy line");
        vm.expectRevert(ILeveragePool.NoRebalanceRoute.selector);
        pool.rebalance();
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.LeverageTooLow.selector);
        vault.depositLeverage(1e18, 0);
        vm.prank(bob);
        uint256 sOut = vault.depositDollar(5e18, 0);
        assertEq(sOut, 5e18 * 143 * 999 / 1000, "sUSD mints still open (they raise L); 0.1% mint fee");

        // -30% (91): sell zone again; the StabilityPool takes it back to 2.0
        _moveTo(91e18);
        s = pool.state();
        assertEq(uint8(s.zone), uint8(Zone.Sell), "-30%: sell zone");
        vm.prank(keeper);
        (, la) = pool.rebalance();
        _approx(la, 2e18, LEV_TOL, "L back to 2.0 after -30%");
        vm.prank(bob);
        assertGt(vault.depositLeverage(1e18, 0), 0, "xSTOCK mints open again in band");
        _assertBacking("I-01 through the zones");
    }

    // ------------------------------------------------------------------
    // FT-28 settlement with offsets: price -10%, rebalance (SP offset), stream a reward, settle in either order
    // ------------------------------------------------------------------

    function test_FT28_settleWithOffsets() public {
        _openF2X(); // nobody settled: the launcher holds the whole dollar-side stake
        uint256 dep0 = sp.depositOf(address(launcher));
        _moveTo(117e18);
        vm.prank(keeper);
        pool.rebalance();
        assertLt(sp.depositOf(address(launcher)), dep0, "the offset hit the launcher's stake");
        (uint256 gain,,) = sp.pendingOf(address(launcher));
        assertGt(gain, 0, "bStock gain from the offset");
        _revenue(10 ether);
        _warp(block.timestamp);
        assertGt(_cycle().stakerSusd, 0, "a sUSD reward is streaming");
        _warp(block.timestamp + 1 days);
        pool.accrue();

        uint256 snap = vm.snapshotState();
        _ft28Order(dave, 160e18, carol);
        vm.revertToState(snap);
        _ft28Order(carol, 240e18, dave);
    }

    /// @dev Settles `first` (dollar weight `w` of 400) now and `second` one hour later; each gets its pro-rata
    ///      share of the launcher's position at the time it settles.
    function _ft28Order(address first, uint256 w, address second) internal {
        uint256 dep = sp.depositOf(address(launcher));
        (uint256 st, uint256 rw,) = sp.pendingOf(address(launcher));
        assertEq(launcher.stakeClaimableOf(first), dep * w / 400e18, "claimable = pro-rata share");
        launcher.settle(first);
        _approx(sp.depositOf(first), dep * w / 400e18, 2, "first: deposit share");
        (uint256 st1, uint256 rw1,) = sp.pendingOf(first);
        _approx(st1, st * w / 400e18, st / 1e9 + 2, "first: bStock gain share");
        _approx(rw1, rw * w / 400e18, rw / 1e9 + 2, "first: reward share");
        _approx(sp.depositOf(address(launcher)), dep - dep * w / 400e18, 2, "the rest stays");
        _ft28Second(first, second);
    }

    function _ft28Second(address first, address second) internal {
        _warp(block.timestamp + 1 hours); // the stream keeps paying both positions
        pool.accrue(); // and that hour's funding
        uint256 depL = sp.depositOf(address(launcher));
        (uint256 stL, uint256 rwL,) = sp.pendingOf(address(launcher));
        launcher.settle(second);
        _approx(sp.depositOf(second), depL, 2, "second: all that is left");
        (uint256 st2, uint256 rw2,) = sp.pendingOf(second);
        _approx(st2, stL, stL / 1e9 + 2, "second: bStock gain");
        _approx(rw2, rwL, rwL / 1e9 + 2, "second: reward");
        assertEq(sp.depositOf(address(launcher)), 0, "launcher position empty");
        _approx(
            sp.depositOf(first) + sp.depositOf(second),
            sp.totalDeposits() - sp.depositOf(address(vault)),
            4,
            "sums match the pool's deposits"
        );
    }

    function _claim(address who) internal returns (uint256 s, uint256 rew, uint256 ex, uint256 bal) {
        address d = pool.dollarToken();
        uint256 b0 = IERC20(d).balanceOf(who);
        vm.prank(who);
        (s, rew, ex) = vault.claimYield();
        bal = IERC20(d).balanceOf(who) - b0;
    }
}
