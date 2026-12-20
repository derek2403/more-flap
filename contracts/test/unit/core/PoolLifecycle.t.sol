// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {IMarketToken} from "../../../src/interfaces/IMarketToken.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";

/// @notice initialize, bind, seed (U-C01, U-C31) and their revert paths.
contract PoolLifecycleTest is CoreFixture {
    /// U-C01: 2x opening reproduces SPEC-CORE §11.1 exactly.
    function test_seed_2x_opening() public {
        _openCore(Tier.X2);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 200e18);
        assertEq(s.valueUsd, 20_000e18);
        assertEq(s.dollarSupply, 10_000e18);
        assertEq(s.equityUsd, 10_000e18);
        assertEq(s.leverageSupply, 1000e18);
        assertEq(s.nav, 10e18);
        assertEq(s.leverage, 2e18);
        assertEq(s.backing, 2e18);
        assertEq(uint8(s.zone), uint8(Zone.InBand));
        assertEq(xT.balanceOf(vault), 1000e18);
        assertEq(sUSD.balanceOf(carol), 10_000e18);
        assertEq(pool.binder(), address(0));
        assertTrue(pool.seeded());
        assertEq(pool.lastGoodPrice(), P0);
        assertEq(pool.fundingRate(), 0.08e18);
        assertTrue(s.mintPriceFresh && s.redeemPriceFresh && !s.priceJumpPending);
    }

    /// U-C01: 1.5x opening.
    function test_seed_15x_opening() public {
        _openCore(Tier.X1_5);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 150e18);
        assertEq(s.valueUsd, 15_000e18);
        assertEq(s.dollarSupply, 5000e18);
        assertEq(s.equityUsd, 10_000e18);
        assertEq(s.leverageSupply, 1000e18);
        assertEq(s.nav, 10e18);
        assertEq(s.leverage, 1.5e18);
        assertEq(s.backing, 3e18);
    }

    /// U-C01: the dollar side may be anything up to the target ratio; one wei above it reverts BadOpeningRatio.
    function test_seed_badRatio() public {
        _create(Tier.X2, false, "r");
        vm.prank(creator);
        pool.bind(vault, vault);
        stock.mint(creator, 1000e18);
        vm.startPrank(creator);
        stock.approve(address(pool), type(uint256).max);
        vm.expectRevert(ILeveragePool.BadOpeningRatio.selector);
        pool.seed(100e18, 100e18 + 1, vault, carol);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.seed(0, 0, vault, carol);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.seed(100e18, 100e18, address(0), carol);
        // $10 minimum on the leverage side.
        vm.expectRevert(ILeveragePool.SeedTooSmall.selector);
        pool.seed(0.09e18, 0.09e18, vault, carol);
        // One wei under the target ratio opens the market, below the target leverage.
        pool.seed(100e18, 100e18 - 1, vault, carol);
        vm.stopPrank();
        PoolState memory s = pool.state();
        assertEq(s.dollarSupply, 10_000e18 - 100);
        assertLt(s.leverage, 2e18);
        assertTrue(pool.seeded());
    }

    function test_seed_capacity() public {
        _create(Tier.X2, false, "c");
        vm.prank(multisig);
        risk.setMarketValueCap(address(stock), 19_999e18);
        vm.prank(creator);
        pool.bind(vault, vault);
        stock.mint(creator, 200e18);
        vm.startPrank(creator);
        stock.approve(address(pool), type(uint256).max);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        pool.seed(100e18, 100e18, vault, carol);
        vm.stopPrank();
    }

    function test_seed_access_and_order() public {
        _create(Tier.X2, false, "a");
        stock.mint(creator, 400e18);
        vm.prank(creator);
        stock.approve(address(pool), type(uint256).max);
        // seed before bind
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.NotBound.selector);
        pool.seed(100e18, 100e18, vault, carol);
        // bind by a stranger
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotBinder.selector);
        pool.bind(vault, vault);
        // zero leverage minter in a closed market
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.bind(address(0), vault);
        vm.prank(creator);
        pool.bind(vault, vault);
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.AlreadyBound.selector);
        pool.bind(vault, vault);
        // seed by a stranger
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotBinder.selector);
        pool.seed(100e18, 100e18, vault, carol);
        vm.prank(creator);
        pool.seed(100e18, 100e18, vault, carol);
        // seed runs once: the binder is cleared
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.NotBinder.selector);
        pool.seed(100e18, 100e18, vault, carol);
    }

    function test_seed_stalePrice_and_pause() public {
        _create(Tier.X2, false, "s");
        vm.prank(creator);
        pool.bind(vault, vault);
        stock.mint(creator, 200e18);
        vm.prank(creator);
        stock.approve(address(pool), type(uint256).max);
        vm.warp(block.timestamp + 121);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 121, 120));
        pool.seed(100e18, 100e18, vault, carol);
        _price(P0);
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        pool.seed(100e18, 100e18, vault, carol);
    }

    function test_bind_leverageOpenRejectsMinter() public {
        _create(Tier.X2, true, "o");
        vm.prank(creator);
        vm.expectRevert(ILeveragePool.BadParam.selector);
        pool.bind(vault, vault);
    }

    function test_initialize_onlyOnce_and_implLocked() public {
        _openCore(Tier.X2);
        PoolInit memory p;
        p.registry = address(this);
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        pool.initialize(p);
        LeveragePool impl = new LeveragePool();
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        impl.initialize(p);
        vm.expectRevert(IMarketToken.AlreadyInitialized.selector);
        sUSD.initialize(address(1), "a", "b");
        vm.expectRevert(IStabilityPool.AlreadyInitialized.selector);
        sp.initialize(address(1), address(1), address(1), address(0));
    }

    function test_initialize_rejectsWrongCaller() public {
        // A clone initialized by someone other than p.registry reverts NotRegistry.
        LeveragePool fresh = LeveragePool(address(new ProxyLike(address(new LeveragePool()))));
        PoolInit memory p;
        p.registry = alice;
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        fresh.initialize(p);
    }

    /// U-C31: leverageOpen market keeps 1,000 wei of dead xSTOCK; redeems leaving X < 1,000 revert.
    function test_deadShares() public {
        _openCoreOpen(Tier.X2);
        assertEq(xT.balanceOf(pool.DEAD()), 1000);
        assertEq(xT.balanceOf(alice), 1000e18 - 1000);
        uint256 all = xT.balanceOf(alice);
        // anyone may mint and redeem in an open market; redeeming everything is fine (dead shares stay)
        vm.prank(carol);
        sUSD.transfer(alice, 10_000e18);
        vm.prank(alice);
        pool.redeemPair(all, alice, 0, 0, alice);
        assertEq(xT.totalSupply(), 1000);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.BadParam.selector);
        pool.redeemPair(1, alice, 0, 0, alice);
    }

    /// U-C31: a market with X == 0 is closed for every mint.
    function test_marketClosed_whenXZero() public {
        _openCore(Tier.X2);
        vm.prank(carol);
        sUSD.transfer(vault, 10_000e18);
        vm.prank(vault);
        pool.redeemPair(1000e18, vault, 0, 0, vault);
        assertEq(xT.totalSupply(), 0);
        _fund(alice, 10e18, address(pool));
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MarketClosed.selector);
        pool.mintDollar(1e18, 0, alice);
        _fund(vault, 10e18, address(pool));
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.MarketClosed.selector);
        pool.mintLeverage(1e18, 0, vault);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.MarketClosed.selector);
        pool.redeemPair(1, vault, 0, 0, vault);
    }
}

/// @dev Minimal EIP-1167-like forwarder so a fresh clone can be initialized by a chosen caller.
contract ProxyLike {
    address internal immutable impl;

    constructor(address i) {
        impl = i;
    }

    fallback() external payable {
        address i = impl;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let ok := delegatecall(gas(), i, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            if iszero(ok) { revert(0, returndatasize()) }
            return(0, returndatasize())
        }
    }
}
