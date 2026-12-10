// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {PriceGuardLib} from "../../../src/libraries/PriceGuardLib.sol";

/// @notice Funding (U-C07, U-C25), price ages (U-C14), price guard (U-C22) and stale spread (U-C24).
contract PoolOracleFundingTest is CoreFixture {
    uint256 internal constant DAY_AT_TARGET = 2_191_780_821_917_808_219;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
    }

    // ------------------------------------------------------------------
    // Funding
    // ------------------------------------------------------------------

    /// U-C07: one day at target, 90 / 10 split (SPEC-CORE §11.5).
    function test_funding_oneDayAtTarget() public {
        _stake(carol, 10_000e18);
        _warp(1 days);
        pool.accrue();
        uint256 toTreas = DAY_AT_TARGET * 1000 / 10_000;
        uint256 toStake = DAY_AT_TARGET - toTreas;
        assertEq(sUSD.totalSupply(), 10_000e18 + DAY_AT_TARGET);
        assertEq(sUSD.balanceOf(feeTo), toTreas);
        assertEq(sUSD.balanceOf(address(sp)), 10_000e18 + toStake);
        (, uint256 reward,) = sp.pendingOf(carol);
        assertApproxEqAbs(reward, toStake, 1);
        PoolState memory s = pool.state();
        assertEq(s.equityUsd, int256(10_000e18 - DAY_AT_TARGET));
        assertApproxEqAbs(s.nav, 9.997808e18, 1e12);
        // claim pays the funding in sUSD
        vm.prank(carol);
        (, uint256 got,) = sp.claim(carol);
        assertEq(got, reward);
    }

    function test_funding_noAccrualWhileSpEmpty() public {
        _warp(1 days);
        pool.accrue();
        assertEq(sUSD.totalSupply(), 10_000e18);
        assertEq(pool.lastAccrual(), block.timestamp);
        _stake(carol, 10_000e18);
        _warp(1 days);
        pool.accrue();
        assertEq(sUSD.totalSupply(), 10_000e18 + DAY_AT_TARGET);
    }

    /// U-C25: V <= S at a readable price of any age mints nothing and sets the rate to 0.
    function test_funding_stopsWhenUndercollateralized() public {
        _stake(carol, 10_000e18);
        _looseGuard();
        vm.warp(block.timestamp + 601);
        _price(45e18);
        pool.accrue();
        assertEq(sUSD.totalSupply(), 10_000e18);
        assertEq(pool.fundingRate(), 0);
    }

    /// U-C25: funding never exceeds E.
    function test_funding_cappedAtEquity() public {
        _stake(carol, 10_000e18);
        _looseGuard();
        vm.warp(block.timestamp + 365 days);
        _price(50.0001e18); // E = $0.02, a year of 8% would be $800
        uint256 e = uint256(pool.state().equityUsd);
        assertEq(e, 0.02e18);
        pool.accrue();
        assertEq(sUSD.totalSupply(), 10_000e18 + e);
        assertEq(pool.state().equityUsd, 0);
    }

    function test_funding_rateFollowsLeverage() public {
        _price(95e18); // L = 19,000 / 9,000 = 2.111: past the sell line, rate 1.33%
        pool.accrue();
        assertApproxEqAbs(pool.fundingRate(), 0.013333333333333333e18, 1e3);
        _price(105e18); // L = 21,000 / 11,000 = 1.909: 12.24%
        pool.accrue();
        assertApproxEqAbs(pool.fundingRate(), 0.122424242424242424e18, 1e3);
    }

    // ------------------------------------------------------------------
    // U-C14: price ages
    // ------------------------------------------------------------------

    function test_priceAge_mint() public {
        _fund(alice, 10e18, address(pool));
        _price(P0);
        vm.warp(block.timestamp + 120);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        vm.warp(block.timestamp + 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.mintDollar(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.redeemLeverage(1e18, 0, vault);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.rebalance();
    }

    function test_priceAge_redeemDollar_and_pair() public {
        _price(P0);
        vm.warp(block.timestamp + 86_400);
        vm.prank(carol);
        pool.redeemDollar(100e18, 0, 0, carol);
        vm.warp(block.timestamp + 1);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 86_401, 86_400));
        pool.redeemDollar(100e18, 0, 0, carol);
        // pair exit at any age
        vm.warp(block.timestamp + 30 days);
        vm.prank(carol);
        sUSD.transfer(vault, 100e18);
        vm.prank(vault);
        pool.redeemPair(10e18, vault, 0, 0, vault);
    }

    function test_badPrice() public {
        vm.mockCall(
            address(feed),
            abi.encodeWithSignature("latestRoundData()"),
            abi.encode(uint80(1), int256(0), block.timestamp, block.timestamp, uint80(1))
        );
        _fund(alice, 10e18, address(pool));
        vm.prank(alice);
        vm.expectRevert(OracleLib.BadPrice.selector);
        pool.mintDollar(1e18, 0, alice);
        // accrue and pokePrice never revert on a bad price
        pool.accrue();
        pool.pokePrice();
        PoolState memory s = pool.state();
        assertEq(s.price, 0);
        assertFalse(s.mintPriceFresh);
    }

    // ------------------------------------------------------------------
    // U-C22: price-jump guard
    // ------------------------------------------------------------------

    function test_guard_jumpBlocksGuardedOps_pairStillWorks() public {
        _stake(carol, 5000e18);
        _fund(alice, 10e18, address(pool));
        _fund(vault, 10e18, address(pool));
        vm.warp(block.timestamp + 60);
        _price(115.01e18);
        vm.prank(alice);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.mintLeverage(1e18, 0, vault);
        vm.prank(vault);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.redeemLeverage(1e18, 0, vault);
        vm.prank(carol);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.redeemDollar(1e18, 0, 0, carol);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.rebalance();
        assertTrue(pool.state().priceJumpPending);
        // pair exit, StabilityPool withdraw and claim still work
        vm.prank(carol);
        sUSD.transfer(vault, 200e18); // funding accrued since the stake makes sIn a little over 100
        vm.prank(vault);
        pool.redeemPair(10e18, vault, 0, 0, vault);
        vm.prank(carol);
        sp.withdraw(1e18, carol);
        vm.prank(carol);
        sp.claim(carol);
        // pokePrice records it; after confirmDelay the same level is accepted
        pool.pokePrice();
        assertEq(pool.jumpPrice(), 115.01e18);
        assertEq(pool.jumpSeenAt(), block.timestamp);
        vm.warp(block.timestamp + 899);
        _price(115.01e18);
        vm.prank(alice);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.warp(block.timestamp + 1);
        _price(115.01e18);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(pool.lastGoodPrice(), 115.01e18);
        assertEq(pool.jumpSeenAt(), 0);
    }

    function test_guard_smallStepAccepted() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 60);
        _price(114.99e18);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(pool.lastGoodPrice(), 114.99e18);
    }

    function test_guard_stepAfterWindowAccepted() public {
        _fund(alice, 10e18, address(pool));
        vm.warp(block.timestamp + 3601);
        _price(130e18);
        vm.prank(alice);
        pool.mintDollar(0.1e18, 0, alice);
        assertEq(pool.lastGoodPrice(), 130e18);
    }

    function test_guard_uiMultiplierChangeTrips() public {
        _fund(alice, 10e18, address(pool));
        stock.setUiMultiplier(1.1e18);
        vm.prank(alice);
        vm.expectRevert(PriceGuardLib.PriceJump.selector);
        pool.mintDollar(1e18, 0, alice);
        pool.pokePrice();
        vm.warp(block.timestamp + 900);
        _price(P0);
        vm.prank(alice);
        pool.mintDollar(1e18, 0, alice);
        assertEq(pool.lastMultiplier(), 1.1e18);
    }

    function test_guard_movedPendingJumpRestartsDelay() public {
        vm.warp(block.timestamp + 60);
        _price(120e18);
        pool.pokePrice();
        uint256 seen = pool.jumpSeenAt();
        vm.warp(block.timestamp + 600);
        _price(140e18); // moved > 15% from the pending jump: the delay restarts
        pool.pokePrice();
        assertEq(pool.jumpPrice(), 140e18);
        assertGt(pool.jumpSeenAt(), seen);
    }

    // ------------------------------------------------------------------
    // U-C24: stale spread
    // ------------------------------------------------------------------

    /// SPEC-CORE §11.9 stale example: 250 bps, 10.829268...
    function test_staleSpread_example() public {
        _price(90e18);
        vm.warp(block.timestamp + 18_120);
        vm.prank(carol);
        (uint256 out,) = pool.redeemDollar(1000e18, 0, 0, carol);
        assertEq(out, 10_829_268_292_682_926_829);
    }

    /// Reviewer's case: full 2x market (V $250,000, P $130), feed 10 h stale, all sUSD redeemed, then +8%.
    function test_staleSpread_boundsGapLoss() public {
        _create(Tier.X2, false, "full");
        vm.prank(creator);
        pool.bind(vault, vault);
        vm.warp(block.timestamp + 3601);
        _price(130e18);
        uint256 half = uint256(125_000e18) * 1e18 / 130e18; // 961.538... bStock each side
        _seed(half, half, vault, carol);
        uint256 s = sUSD.totalSupply();
        vm.warp(block.timestamp + 10 hours);
        vm.prank(carol);
        (uint256 out,) = pool.redeemDollar(s, 0, 0, carol);
        // the redeemer's gain at the true (+8%) price is the xSTOCK holders' loss
        uint256 truePrice = 140.4e18;
        uint256 gain = out * truePrice / 1e18 - s;
        uint256 noSpreadGain = s * 1e18 / 130e18 * truePrice / 1e18 - s; // $10,000 without fee or spread
        assertApproxEqAbs(noSpreadGain, 10_000e18, 1e6);
        assertLe(gain, s * 500 / 10_000); // within the 5% spread on the redeemed value
        assertLt(gain, 3500e18);
    }
}
