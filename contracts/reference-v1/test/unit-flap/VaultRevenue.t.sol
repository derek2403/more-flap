// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {StubTaxProcessor} from "../../utils/StubPortal.sol";
import {CycleReport, VaultState} from "../../../src/launch/interfaces/IMarketVault.sol";
import {VaultCycleLib} from "../../../src/launch/VaultCycleLib.sol";

/// @notice Tax revenue, conversion, rewards, cushion and cover (TEST-PLAN U-V09..U-V16).
contract VaultRevenueTest is LaunchFixture {
    function setUp() public override {
        super.setUp();
        _openF2X();
        _settleAll();
    }

    /// @dev Native tax revenue waiting in the token's processor.
    function _revenue(uint256 amount) internal {
        address proc = nvda.taxProcessor();
        vm.deal(address(this), amount);
        (bool ok,) = proc.call{value: amount}("");
        require(ok);
    }

    function _cycle() internal returns (CycleReport memory r) {
        vm.prank(keeper);
        r = mv.cycle();
    }

    function test_UV09_nativeRevenueBookedOnce() public {
        vm.deal(address(this), 3 ether);
        uint256 g0 = gasleft();
        (bool ok,) = address(mv).call{value: 1 ether, gas: 100_000}("");
        uint256 first = g0 - gasleft();
        assertTrue(ok, "first booking (fresh storage slots) under 100,000 gas");
        emit log_named_uint("first receive gas (incl. call)", first);
        (ok,) = address(mv).call{value: 1 ether, gas: 30_000}("");
        assertTrue(ok, "later bookings under 30,000 gas");
        (ok,) = address(mv).call{value: 0, gas: 30_000}("");
        assertTrue(ok, "spurious ping");
        mv.sync();
        VaultState memory s = mv.accounting();
        assertEq(s.unsplitQuote, 2 ether, "each value booked once");
        assertEq(s.totalRevenue, 2 ether);
        assertEq(s.accountedQuote, address(mv).balance, "baseline = balance");
    }

    function test_UV09_erc20RevenueWithPingBookedOnce() public {
        LaunchConfig memory c = _cfgUsd();
        c.salt = SALTS[1];
        c.symbol = "NVDA2XU";
        MarketLauncher l = _create(c);
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _open(l);
        usd.mint(address(mv), 100e18);
        (bool ok,) = address(mv).call{gas: 100_000}("");
        assertTrue(ok, "transfer + ping booked");
        (ok,) = address(mv).call{gas: 30_000}("");
        assertTrue(ok, "spurious second ping");
        mv.sync();
        assertEq(mv.accounting().unsplitQuote, 100e18, "ERC-20 revenue plus two pings booked once");
        CycleReport memory r = _cycle();
        assertEq(r.split, 100e18);
        assertEq(r.quoteIn, 100e18, "converted through the USD route");
        _approx(r.stockOut, uint256(100e18) * 1e18 / 130e18, 1e6, "at the oracle price");
        assertEq(mv.accountedQuote(), usd.balanceOf(address(mv)), "U-V10 baseline follows outflows");
    }

    function test_UV11_UV12_UV13_cycle() public {
        _revenue(10 ether);
        uint256 more0 = feeTo.balance;
        CycleReport memory r = _cycle();
        assertEq(r.split, 10 ether, "dispatched and booked");
        assertEq(r.paidMore, 0, "model A: MORE 0 from the vault");
        assertEq(feeTo.balance, more0);
        // one $1,000 chunk at $450/BNB, oracle-bounded
        _approx(r.quoteIn, uint256(1000e18) * 1e18 / 450e18, 1, "chunk cap");
        _approx(r.stockOut, uint256(1000e18) * 1e18 / 130e18, 1e6, "7.6923 bStock");
        _approx(r.stakerSusd, 799.2e18, 1e6, "stakers' 80% -> 800 sUSD less the 0.1% mint fee, streamed");
        _approx(r.cushionSusd, 199.8e18, 1e6, "cushion 20% -> 200 sUSD less the 0.1% mint fee, staked");
        _approx(sp.depositOf(address(mv)), 199.8e18, 1e6, "vault's own position");
        assertEq(r.skippedMask, 0, "nothing skipped");
        (,, uint256 sq, uint256 cq, uint256 ss, uint256 cs) = mv.pendingRevenue();
        _approx(sq + cq, 10 ether - r.quoteIn, 1, "rest waits");
        _approx(sq * 2000, cq * 8000, 1e22, "80/20 kept in the buckets");
        assertEq(ss + cs, 0, "stock buckets emptied");
        assertEq(mv.accountedQuote(), address(mv).balance, "baseline = balance");
        (uint16 m, uint16 st, uint16 cu) = mv.taxSplit();
        assertEq(m, 0);
        assertEq(st, 8000);
        assertEq(cu, 2000);
        // cooldown: no second chunk now
        r = _cycle();
        assertEq(r.quoteIn, 0, "cooldown");
        vm.warp(block.timestamp + 300);
        _refresh();
        r = _cycle();
        assertGt(r.quoteIn, 0, "next chunk after the cooldown");
    }

    function test_UV11_frozenSplit() public {
        FeeSchedule memory f = treasury.fees();
        (f.taxMoreBps, f.taxStakerBps) = (600, 7400);
        vm.prank(address(timelock));
        treasury.setFees(f);
        _revenue(1 ether);
        CycleReport memory r = _cycle();
        assertEq(r.paidMore, 0, "a later Treasury raise changes nothing");
        (uint16 m, uint16 st,) = mv.taxSplit();
        assertEq(m, 0);
        assertEq(st, 8000);
    }

    function test_UV12_staleQuoteSkips_and_outputLowReported() public {
        _revenue(10 ether);
        vm.warp(block.timestamp + 3601);
        _price(P130); // bStock fresh, BNB/USD older than convertMaxAge
        CycleReport memory r = _cycle();
        assertEq(r.quoteIn, 0, "stale quote: no conversion");
        bnbFeed.pushPrice(450e8);
        swap.setStock(address(stock), address(feed), 300); // fills 3% under the oracle, slippage allows 1%
        r = _cycle();
        assertEq(r.quoteIn, 0);
        assertTrue(r.skippedMask & (1 << 5) != 0, "output below minOut reported");
        swap.setStock(address(stock), address(feed), 0);
        r = _cycle();
        assertGt(r.quoteIn, 0, "retried and converted");
    }

    function test_UV12_v3RouteWrapsNative() public {
        vm.prank(address(timelock));
        fc.setRoute(address(0), address(stock), _route(address(weth), 1));
        _revenue(10 ether);
        uint256 w0 = weth.balanceOf(address(swap));
        CycleReport memory r = _cycle();
        assertGt(r.quoteIn, 0);
        assertEq(weth.balanceOf(address(swap)) - w0, r.quoteIn, "native wrapped to WBNB for exactInput");
        assertEq(weth.allowance(address(mv), address(swap)), 0, "approval reset");
    }

    function test_UV14_pausedMintsKeepStockPending() public {
        _revenue(10 ether);
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), true);
        CycleReport memory r = _cycle();
        assertGt(r.stockOut, 0, "converted");
        assertTrue(r.skippedMask & (1 << 7) != 0, "staker mint skipped");
        assertTrue(r.skippedMask & (1 << 8) != 0, "cushion mint skipped");
        (,,,, uint256 ss, uint256 cs) = mv.pendingRevenue();
        assertEq(ss + cs, r.stockOut, "bStock kept pending, nothing lost");
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), false);
        vm.warp(block.timestamp + 300);
        _refresh();
        r = _cycle();
        assertGt(r.stakerSusd, 0, "retried later");
    }

    function test_UV15_fallbackPaysStakersInQuote() public {
        _revenue(10 ether);
        swap.setStock(address(stock), address(feed), 300); // every conversion fails
        _cycle();
        (,, uint256 sq0, uint256 cq0,,) = mv.pendingRevenue();
        assertEq(sq0, 8 ether);
        vm.warp(block.timestamp + 7 days + 1);
        _refresh();
        CycleReport memory r = _cycle();
        assertEq(r.stakerQuotePaid, 8 ether, "stakers' share paid in WBNB");
        (,, uint256 sq, uint256 cq,,) = mv.pendingRevenue();
        assertEq(sq, 0);
        assertEq(cq, cq0, "the cushion's quote stays");
        assertEq(weth.balanceOf(address(sp)), 8 ether, "streamed through addExtraReward");
        vm.warp(block.timestamp + 3 days);
        _refresh();
        vm.prank(carol);
        (,, uint256 ex) = mv.claimYield();
        assertGt(ex, 0, "carol claims her share");
        assertEq(mv.accountedQuote(), address(mv).balance, "baseline");
    }

    function test_UV16_coverDonatesThenRetires() public {
        (uint256 z0, uint256 z1) = mv.cover();
        assertEq(z0 + z1, 0, "CR >= 1: cover returns (0, 0)");
        // pending cushion bStock: mints paused while converting
        _revenue(10 ether);
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), true);
        _cycle();
        (,,,,, uint256 cs) = mv.pendingRevenue();
        assertGt(cs, 0);
        _crash();
        PoolState memory b = pool.state();
        assertLt(b.backing, 1e18, "CR < 1");
        (uint256 donated, uint256 retired) = mv.cover();
        assertEq(donated, cs, "pending cushion bStock donated first");
        assertEq(retired, 0, "no staked cushion yet");
        assertGt(pool.state().backing, b.backing, "backing raised");
    }

    function test_UV16_coverRetiresStakedCushion() public {
        _revenue(10 ether);
        _cycle();
        uint256 staked = sp.depositOf(address(mv));
        assertGt(staked, 0);
        _crash();
        uint256 s0 = sUSD.totalSupply();
        (uint256 donated, uint256 retired) = mv.cover();
        assertEq(donated, 0);
        assertEq(retired, staked, "staked cushion retired (need is larger)");
        assertEq(s0 - sUSD.totalSupply(), retired, "S lowered, no payout");
        assertEq(sp.depositOf(address(mv)), 0);
        vm.warp(block.timestamp + 200);
        vm.expectRevert(VaultCycleLib.StalePrice.selector);
        mv.cover();
    }

    /// @dev 130 -> 80 -> 60: V falls under S.
    function _crash() internal {
        _looseGuard();
        vm.warp(block.timestamp + 601);
        _price(80e18);
        pool.pokePrice();
        vm.warp(block.timestamp + 601);
        _price(60e18);
        bnbFeed.pushPrice(450e8);
    }
}
