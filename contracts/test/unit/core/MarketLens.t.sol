// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";

/// @notice U-C20: lens quotes equal the pool's real results in the same block.
contract MarketLensTest is CoreFixture {
    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
        vm.prank(carol);
        sUSD.transfer(alice, 3000e18);
        _stake(carol, 5000e18);
        _warp(1 days); // pending funding the next call will accrue
    }

    function test_quoteMintDollar() public {
        (uint256 q, bool ok, uint256 age, uint256 fee) = lens.quoteMintDollar(address(pool), 3e18);
        assertTrue(ok);
        assertEq(age, 0);
        assertEq(fee, 0.3e18); // 0.1% of $300
        assertEq(q, 299.7e18);
        _fund(bob, 3e18, address(pool));
        vm.prank(bob);
        assertEq(pool.mintDollar(3e18, 0, bob), q);
        (, bool tooMuch,,) = lens.quoteMintDollar(address(pool), 50e18);
        assertFalse(tooMuch);
    }

    function test_quoteMintLeverage() public {
        (uint256 q, uint256 fee, bool ok,) = lens.quoteMintLeverage(address(pool), 10e18);
        assertTrue(ok);
        assertEq(fee, 0.04e18);
        _fund(vault, 10e18, address(pool));
        vm.prank(vault);
        assertEq(pool.mintLeverage(10e18, 0, vault), q);
    }

    function test_quoteRedeemLeverage_withDelever() public {
        (uint256 q, uint256 fee, uint256 debt, bool ok,) = lens.quoteRedeemLeverage(address(pool), 100e18);
        assertTrue(ok);
        assertGt(debt, 0);
        vm.prank(vault);
        (uint256 out, uint256 d) = pool.redeemLeverage(100e18, 0, vault);
        assertEq(out, q);
        assertEq(d, debt);
        assertGt(fee, 0);
    }

    function test_quoteRedeemDollar_staleSpread() public {
        vm.warp(block.timestamp + 5 hours); // stale: spread applies
        (uint256 q, uint256 r, uint256 age) = lens.quoteRedeemDollar(address(pool), 1000e18);
        assertEq(age, 5 hours);
        vm.prank(alice);
        (uint256 out, uint256 rOut) = pool.redeemDollar(1000e18, 0, 0, alice);
        assertEq(out, q);
        assertEq(rOut, r);
    }

    function test_quoteRedeemPair() public {
        (uint256 sIn, uint256 out, uint256 r, uint256 fee) = lens.quoteRedeemPair(address(pool), 10e18);
        vm.prank(alice);
        sUSD.transfer(vault, 1000e18);
        vm.prank(vault);
        (uint256 s2, uint256 o2, uint256 r2) = pool.redeemPair(10e18, vault, 0, 0, vault);
        assertEq(s2, sIn);
        assertEq(o2, out);
        assertEq(r2, r);
        assertGt(fee, 0);
    }

    function test_quote_disallowedWhenPausedOrStale() public {
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        (, bool ok,,) = lens.quoteMintDollar(address(pool), 1e18);
        assertFalse(ok);
        vm.prank(multisig);
        registry.setGlobalMintPaused(false);
        vm.warp(block.timestamp + 121);
        (, ok,,) = lens.quoteMintDollar(address(pool), 1e18);
        assertFalse(ok);
        (,,, bool ok2,) = lens.quoteRedeemLeverage(address(pool), 1e18);
        assertFalse(ok2);
    }
}
