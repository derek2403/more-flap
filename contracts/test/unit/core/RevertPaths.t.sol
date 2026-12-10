// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {stdStorage, StdStorage} from "forge-std/StdStorage.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {IMarketToken} from "../../../src/interfaces/IMarketToken.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";

/// @notice Revert paths not covered elsewhere (TEST-PLAN §7, core rows).
contract RevertPathsTest is CoreFixture {
    using stdStorage for StdStorage;

    function test_notSeeded() public {
        _create(Tier.X2, false, "ns");
        vm.prank(creator);
        pool.bind(vault, vault);
        _fund(alice, 10e18, address(pool));
        _fund(vault, 10e18, address(pool));
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotSeeded.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.NotSeeded.selector);
        pool.mintLeverage(1e18, 0, vault);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotSeeded.selector);
        pool.donateCollateral(1e18);
        // keepers never revert before the seed
        pool.accrue();
        pool.pokePrice();
        assertEq(pool.lastGoodPrice(), 0);
    }

    /// xSTOCK redeems pay bStock only: when most equity sits in the reserve the bStock can run short.
    function test_insufficientStock() public {
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        _openCore(Tier.X2);
        stdstore.target(address(pool)).sig("reserveBalance()").checked_write(uint256(30_000e18));
        usd.mint(address(pool), 30_000e18);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.InsufficientStock.selector);
        pool.redeemLeverage(900e18, 0, vault);
    }

    function test_tokenAndSpInitZeroAddress() public {
        DollarToken t = DollarToken(LibClone.clone(address(new DollarToken())));
        vm.expectRevert(IMarketToken.ZeroAddress.selector);
        t.initialize(address(0), "a", "b");
        StabilityPool s = StabilityPool(LibClone.clone(address(new StabilityPool())));
        vm.expectRevert(IStabilityPool.ZeroAddress.selector);
        s.initialize(address(0), address(1), address(1), address(0));
    }

    function test_initialize_badNav_and_zeroAddresses() public {
        LeveragePool p = LeveragePool(LibClone.clone(address(new LeveragePool())));
        PoolInit memory i;
        i.registry = address(this);
        i.initialNav = 1e16 - 1;
        vm.expectRevert(ILeveragePool.BadParam.selector);
        p.initialize(i);
        i.initialNav = 1e18;
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        p.initialize(i);
    }
}
