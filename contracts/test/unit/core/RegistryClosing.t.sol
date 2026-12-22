// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {SettleReceiver} from "./PoolSettle.t.sol";

/// @notice Closer role, per-market closing flag and `settleMarket` on the registry (SPEC-V2 §9.2).
contract RegistryClosingTest is CoreFixture {
    SettleReceiver internal rcv;

    function setUp() public override {
        super.setUp();
        rcv = new SettleReceiver();
        _openCore(Tier.X2);
        _stake(carol, 5000e18);
        _fund(alice, 100e18, address(pool));
        _fund(vault, 100e18, address(pool));
    }

    // ---- setCloser ----

    function test_closer_isSetByTheFixture() public view {
        assertEq(registry.closer(), closer);
    }

    function test_setCloser_timelockOnly() public {
        address[4] memory nots = [alice, closer, multisig, guardian];
        for (uint256 i; i < nots.length; ++i) {
            vm.prank(nots[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            registry.setCloser(alice);
        }
        assertEq(registry.closer(), closer);
    }

    function test_setCloser_swapsAndEmits() public {
        vm.expectEmit(true, false, false, true, address(registry));
        emit IMarketRegistry.CloserSet(dave);
        vm.prank(address(timelock));
        registry.setCloser(dave);
        assertEq(registry.closer(), dave);

        vm.prank(closer);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.setClosing(address(pool), true);
        vm.prank(dave);
        registry.setClosing(address(pool), true);
        assertTrue(registry.marketClosing(address(pool)));
    }

    function test_setCloser_zeroDisablesTheRole() public {
        vm.prank(address(timelock));
        registry.setCloser(address(0));
        assertEq(registry.closer(), address(0));
        vm.prank(closer);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.setClosing(address(pool), true);
        vm.prank(closer);
        vm.expectRevert(IMarketRegistry.NotCloser.selector);
        registry.settleMarket(address(pool), address(rcv), 0);
    }

    // ---- setClosing ----

    function test_setClosing_closerOnly() public {
        address[5] memory nots = [alice, multisig, guardian, address(timelock), creator];
        for (uint256 i; i < nots.length; ++i) {
            vm.prank(nots[i]);
            vm.expectRevert(IMarketRegistry.NotCloser.selector);
            registry.setClosing(address(pool), true);
        }
        assertFalse(registry.marketClosing(address(pool)));
    }

    function test_setClosing_unknownPool() public {
        vm.startPrank(closer);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.setClosing(address(0xBEEF), true);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.setClosing(address(0), true);
        // another contract of a known market is not the pool
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.setClosing(address(sUSD), true);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.setClosing(address(sp), true);
        vm.stopPrank();
    }

    function test_setClosing_setsAndClearsWithEvents() public {
        vm.expectEmit(true, false, false, true, address(registry));
        emit IMarketRegistry.MarketClosingSet(address(pool), true);
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        assertTrue(registry.marketClosing(address(pool)));
        assertTrue(registry.mintsPaused(address(pool)));

        vm.expectEmit(true, false, false, true, address(registry));
        emit IMarketRegistry.MarketClosingSet(address(pool), false);
        vm.prank(closer);
        registry.setClosing(address(pool), false);
        assertFalse(registry.marketClosing(address(pool)));
        assertFalse(registry.mintsPaused(address(pool)));
    }

    // ---- settleMarket ----

    function test_settleMarket_closerOnly() public {
        // The timelock may settle a pool with no recorded closer (M2); see RegistrySlots.t.sol.
        address[4] memory nots = [alice, multisig, guardian, creator];
        for (uint256 i; i < nots.length; ++i) {
            vm.prank(nots[i]);
            vm.expectRevert(IMarketRegistry.NotCloser.selector);
            registry.settleMarket(address(pool), address(rcv), 0);
        }
        assertFalse(pool.settled());
    }

    function test_settleMarket_unknownPool() public {
        vm.startPrank(closer);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.settleMarket(address(0xBEEF), address(rcv), 0);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.settleMarket(address(sUSD), address(rcv), 0);
        vm.stopPrank();
    }

    function test_settleMarket_settlesOnlyThatMarket() public {
        LeveragePool first = pool;
        _create(Tier.X2, false, bytes32("second"));
        vm.prank(creator);
        pool.bind(vault, vault);
        _seed(100e18, 100e18, vault, carol);
        LeveragePool second = pool;

        vm.prank(closer);
        registry.settleMarket(address(first), address(rcv), 0);
        assertTrue(first.settled());
        assertFalse(second.settled());
        assertEq(first.collateral(), 0);
        assertEq(second.collateral(), 200e18);
        assertEq(rcv.collateral_(), 200e18);
    }

    function test_settleMarket_worksWithClosingFlagSet() public {
        vm.startPrank(closer);
        registry.setClosing(address(pool), true);
        registry.settleMarket(address(pool), address(rcv), 0);
        vm.stopPrank();
        assertTrue(pool.settled());
        assertTrue(registry.marketClosing(address(pool)));
    }

    // ---- the closing flag pauses mints, and only mints ----

    function test_closing_blocksEveryMint() public {
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollarAndStake(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintLeverage(1e18, 0, vault);
    }

    function test_closing_leavesExitsWorking() public {
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.prank(carol);
        pool.redeemDollar(10e18, 0, 0, carol);
        vm.prank(vault);
        pool.redeemLeverage(1e18, 0, vault);
        vm.prank(carol);
        sUSD.transfer(vault, 20e18);
        vm.prank(vault);
        pool.redeemPair(1e18, vault, 0, 0, vault);
        vm.prank(carol);
        pool.retireDollar(1e18);
        vm.prank(alice);
        pool.donateCollateral(1e18);
        vm.prank(carol);
        sp.withdraw(1e18, carol);
        vm.prank(carol);
        sp.claim(carol);
        vm.prank(vault);
        pool.redeemDollarFor(carol, 1e18, 0, 0);
        pool.accrue();
    }

    function test_closing_doesNotTouchOtherFlagsOrMarkets() public {
        address first = address(pool);
        _create(Tier.X2, false, bytes32("second"));
        address second = address(pool);
        vm.prank(closer);
        registry.setClosing(first, true);
        assertTrue(registry.mintsPaused(first));
        assertFalse(registry.mintsPaused(second));
        assertFalse(registry.globalMintPaused());
        assertFalse(registry.stockMintPaused(address(stock)));
        assertFalse(registry.marketMintPaused(first));
        assertFalse(registry.marketClosing(second));
    }

    function test_independence_closerCannotClearThePausers() public {
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), true);
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.prank(closer);
        registry.setClosing(address(pool), false);
        assertTrue(registry.marketMintPaused(address(pool)));
        assertTrue(registry.mintsPaused(address(pool)));

        // global and stock pauses likewise survive a cleared closing flag
        vm.prank(multisig);
        registry.setMarketMintPaused(address(pool), false);
        assertFalse(registry.mintsPaused(address(pool)));
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.prank(closer);
        registry.setClosing(address(pool), false);
        assertTrue(registry.mintsPaused(address(pool)));
        vm.prank(multisig);
        registry.setGlobalMintPaused(false);
        vm.prank(multisig);
        registry.setStockMintPaused(address(stock), true);
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.prank(closer);
        registry.setClosing(address(pool), false);
        assertTrue(registry.mintsPaused(address(pool)));
    }

    function test_independence_pauserCannotClearTheClosing() public {
        vm.prank(closer);
        registry.setClosing(address(pool), true);
        vm.startPrank(multisig);
        registry.setMarketMintPaused(address(pool), true);
        registry.setMarketMintPaused(address(pool), false);
        registry.setGlobalMintPaused(true);
        registry.setGlobalMintPaused(false);
        registry.setStockMintPaused(address(stock), true);
        registry.setStockMintPaused(address(stock), false);
        vm.stopPrank();
        assertTrue(registry.marketClosing(address(pool)));
        assertTrue(registry.mintsPaused(address(pool)));
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.mintDollar(1e18, 0, alice);
    }
}
