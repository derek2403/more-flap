// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {stdStorage, StdStorage} from "forge-std/StdStorage.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {FeeOnTransferToken} from "../../utils/MockERC20.sol";

/// @notice Mints, redeems, fees, gates and operator rules (U-C08..U-C12, U-C17, U-C30).
contract PoolMintRedeemTest is CoreFixture {
    using stdStorage for StdStorage;

    function setUp() public override {
        super.setUp();
        _openCore(Tier.X2);
    }

    // ------------------------------------------------------------------
    // U-C08: mint gates at the opening state (SPEC-CORE §11.6)
    // ------------------------------------------------------------------

    function test_mintDollar_headroomToSellLine() public {
        // SPEC-CORE §11.6 without the fee: $1,000 of sUSD lands exactly on 2.10.
        _setDollarMintFee(0);
        _fund(alice, 20e18, address(pool));
        vm.prank(alice);
        uint256 sOut = pool.mintDollar(10e18, 1000e18, alice);
        assertEq(sOut, 1000e18);
        assertEq(_lev(), 2.1e18);
        assertEq(sUSD.balanceOf(alice), 1000e18);
        assertEq(pool.collateral(), 210e18);
    }

    function test_mintDollar_oneWeiPastSellLine_reverts() public {
        _setDollarMintFee(0);
        _fund(alice, 20e18, address(pool));
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(10e18 + 1, 0, alice);
    }

    function test_mintDollar_headroomToSellLine_withFee() public {
        // Default 0.1% fee: the same 10 bStock gives 999 sUSD; the $1 fee stays in equity, so L stays under 2.10.
        _fund(alice, 20e18, address(pool));
        vm.prank(alice);
        uint256 sOut = pool.mintDollar(10e18, 999e18, alice);
        assertEq(sOut, 999e18);
        assertEq(pool.collateral(), 210e18);
        assertEq(pool.state().equityUsd, 10_001e18);
        assertLt(_lev(), 2.1e18);
    }

    /// The buy line no longer limits leverage mints: the only headroom is the market value cap.
    function test_mintLeverage_headroomToValueCap() public {
        uint256 maxIn = lens.maxMintLeverage(address(pool));
        // (CAP - V) / P grossed up for the 0.4% fee: (1,000,000 - 20,000) / 100 / 0.996 bStock.
        assertApproxEqAbs(maxIn, uint256(9800e18) * 10_000 / 9960, 1e3);
        _fund(vault, maxIn, address(pool));
        vm.prank(vault);
        pool.mintLeverage(maxIn, 0, vault);
        assertLt(_lev(), 1.85e18, "below the old buy line");
        assertLe(pool.state().valueUsd, CAP);
        assertApproxEqAbs(pool.state().valueUsd, CAP, 1e18);
        _fund(vault, 1e18, address(pool));
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        pool.mintLeverage(1e18, 0, vault);
    }

    function test_lens_maxMintDollar_matchesGate() public {
        uint256 maxIn = lens.maxMintDollar(address(pool));
        // n = 1,000 / (1 - 2.1 x 0.001) USD = 10.021044... bStock at $100 (0.1% sUSD mint fee kept in equity).
        assertApproxEqAbs(maxIn, uint256(1000e18) * 1e18 / 0.9979e18 / 100, 1e3);
        _fund(alice, 20e18, address(pool));
        vm.prank(alice);
        pool.mintDollar(maxIn, 0, alice);
        assertLe(_lev(), 2.1e18);
        assertApproxEqAbs(_lev(), 2.1e18, 1e12);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.LeverageTooHigh.selector);
        pool.mintDollar(1e15, 0, alice);
    }

    function test_lens_maxMintDollar_matchesGate_noFee() public {
        _setDollarMintFee(0);
        uint256 maxIn = lens.maxMintDollar(address(pool));
        assertApproxEqAbs(maxIn, 10e18, 1e3);
        _fund(alice, 20e18, address(pool));
        vm.prank(alice);
        pool.mintDollar(maxIn, 0, alice);
        assertLe(_lev(), 2.1e18);
    }

    // ------------------------------------------------------------------
    // U-C09: xSTOCK mint fee (SPEC-CORE §11.7)
    // ------------------------------------------------------------------

    function test_mintLeverage_fee_split() public {
        _stake(carol, 10_000e18);
        _fund(vault, 10e18, address(pool));
        vm.prank(vault);
        uint256 xOut = pool.mintLeverage(10e18, 99.6e18, vault);
        assertEq(xOut, 99.6e18);
        assertEq(stock.balanceOf(address(sp)), 0.03e18);
        assertEq(stock.balanceOf(feeTo), 0.01e18);
        assertEq(sp.streamOf(1).remaining, 0.03e18);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 209.96e18);
        assertEq(s.equityUsd, 10_996e18);
        assertEq(s.leverageSupply, 1099.6e18);
        assertEq(s.nav, 10e18);
        assertApproxEqAbs(s.leverage, 1.909421607857402691e18, 1e6);
        // the staker part streams to Carol over 3 days
        vm.warp(block.timestamp + 3 days);
        (uint256 st,,) = sp.pendingOf(carol);
        assertApproxEqAbs(st, 0.03e18, 10);
    }

    function test_mintLeverage_emptySp_allFeeToTreasury() public {
        _fund(vault, 10e18, address(pool));
        vm.prank(vault);
        pool.mintLeverage(10e18, 0, vault);
        assertEq(stock.balanceOf(feeTo), 0.04e18);
        assertEq(stock.balanceOf(address(sp)), 0);
    }

    function test_mint_reverts() public {
        _fund(alice, 10e18, address(pool));
        _fund(vault, 10e18, address(pool));
        vm.startPrank(alice);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.mintDollar(0, 0, alice);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.mintDollar(1e18, 0, address(0));
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 99.9e18, 101e18));
        pool.mintDollar(1e18, 101e18, alice);
        vm.expectRevert(ILeveragePool.NotLeverageMinter.selector);
        pool.mintLeverage(1e18, 0, alice);
        vm.expectRevert(ILeveragePool.NotLeverageMinter.selector);
        pool.redeemLeverage(1e18, 0, alice);
        vm.expectRevert(ILeveragePool.NotLeverageMinter.selector);
        pool.redeemPair(1e18, alice, 0, 0, alice);
        vm.stopPrank();
        vm.prank(vault);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 9.96e18, 10e18));
        pool.mintLeverage(1e18, 10e18, vault);
        // cap
        vm.prank(multisig);
        risk.setMarketValueCap(address(stock), 20_050e18);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        pool.mintDollar(1e18, 0, alice);
        assertEq(pool.mintCap(), 20_050e18);
    }

    /// Undercollateralized: no mint while V < S (price −55%, guard loosened).
    function test_mint_undercollateralized() public {
        _jumpTo(45e18);
        _fund(alice, 10e18, address(pool));
        _fund(vault, 10e18, address(pool));
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.Undercollateralized.selector);
        pool.mintDollar(1e18, 0, alice);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.Undercollateralized.selector);
        pool.mintLeverage(1e18, 0, vault);
    }

    // ------------------------------------------------------------------
    // U-C10: xSTOCK redeem with delever (SPEC-CORE §11.8)
    // ------------------------------------------------------------------

    function test_redeemLeverage_withDelever() public {
        _stake(carol, 10_000e18);
        uint256 spStock = FixedPointMathLib.fullMulDivUp(100e18, 1e22, 100e18 * 9900);
        uint256 q = 11e18 - spStock;
        uint256 fee = FixedPointMathLib.mulDivUp(q, 40, 10_000);
        vm.prank(vault);
        (uint256 out, uint256 debt) = pool.redeemLeverage(100e18, 0, alice);
        assertEq(debt, 100e18);
        assertEq(out, q - fee);
        assertApproxEqAbs(out, 9.949939e18, 1e12);
        assertEq(stock.balanceOf(alice), out);
        assertEq(stock.balanceOf(address(sp)), spStock + fee * 3 / 4);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 189e18);
        assertEq(s.dollarSupply, 9900e18);
        assertEq(s.equityUsd, 9000e18);
        assertEq(s.leverageSupply, 900e18);
        assertEq(s.nav, 10e18);
        assertEq(s.leverage, 2.1e18);
        assertEq(sp.totalDeposits(), 9900e18);
    }

    function test_redeemLeverage_noDeleverUnderSellLine() public {
        vm.prank(vault);
        (uint256 out, uint256 debt) = pool.redeemLeverage(50e18, 0, alice); // g = $500 < $909.09
        assertEq(debt, 0);
        assertEq(out, 5e18 - FixedPointMathLib.mulDivUp(5e18, 40, 10_000));
    }

    function test_redeemLeverage_spTooSmall_reverts() public {
        _stake(carol, 50e18);
        vm.prank(vault);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.DeleverLiquidityShort.selector, 100e18, 49e18));
        pool.redeemLeverage(100e18, 0, alice);
    }

    function test_redeemLeverage_reverts() public {
        vm.startPrank(vault);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.redeemLeverage(0, 0, alice);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.redeemLeverage(1e18, 0, address(0));
        vm.expectRevert(ILeveragePool.BadParam.selector);
        pool.redeemLeverage(1001e18, 0, alice);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 0.0996e18, 1e18));
        pool.redeemLeverage(1e18, 1e18, alice);
        vm.stopPrank();
    }

    function test_redeemLeverage_noEquity() public {
        _jumpTo(45e18);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.NoEquity.selector);
        pool.redeemLeverage(1e18, 0, alice);
    }

    // ------------------------------------------------------------------
    // U-C11: sUSD redeem (SPEC-CORE §11.9)
    // ------------------------------------------------------------------

    function test_redeemDollar_fresh() public {
        _price(90e18);
        vm.prank(carol);
        (uint256 out, uint256 r) = pool.redeemDollar(1000e18, 11.1e18, 0, carol);
        assertEq(out, 11.1e18);
        assertEq(r, 0);
        assertEq(stock.balanceOf(carol), 11.1e18);
        assertEq(sUSD.balanceOf(carol), 9000e18);
        assertEq(pool.collateral(), 200e18 - 11.1e18);
    }

    function test_redeemDollar_withReserve() public {
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        _create(Tier.X2, false, "reserve");
        vm.prank(creator);
        pool.bind(vault, vault);
        _seed(100e18, 100e18, vault, carol);
        stdstore.target(address(pool)).sig("reserveBalance()").checked_write(uint256(300e18));
        usd.mint(address(pool), 300e18);
        _price(90e18);
        vm.prank(carol);
        (uint256 out, uint256 r) = pool.redeemDollar(1000e18, 0, 300e18, carol);
        assertEq(r, 300e18);
        assertEq(out, uint256(699e18) * 1e18 / 90e18);
        assertApproxEqAbs(out, 7.766666666666666666e18, 1);
        assertEq(usd.balanceOf(carol), 300e18);
        assertEq(pool.reserveBalance(), 0);
    }

    function test_redeemDollar_haircut() public {
        _jumpTo(45e18);
        vm.prank(carol);
        (uint256 out,) = pool.redeemDollar(1000e18, 0, 0, carol);
        assertEq(out, 19.98e18);
    }

    function test_redeemDollar_reverts() public {
        vm.startPrank(carol);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.redeemDollar(0, 0, 0, carol);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.redeemDollar(1e18, 0, 0, address(0));
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 9.99e18, 10e18));
        pool.redeemDollar(1000e18, 10e18, 0, carol);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 0, 1));
        pool.redeemDollar(1000e18, 0, 1, carol);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // U-C12: pair redeem (SPEC-CORE §11.10)
    // ------------------------------------------------------------------

    function test_redeemPair_withRevertingFeed() public {
        vm.prank(carol);
        sUSD.transfer(vault, 1000e18);
        vm.mockCallRevert(address(feed), abi.encodeWithSignature("latestRoundData()"), "dead");
        vm.prank(vault);
        (uint256 sIn, uint256 out, uint256 r) = pool.redeemPair(100e18, vault, 19.96e18, 0, vault);
        assertEq(sIn, 1000e18);
        assertEq(out, 19.96e18);
        assertEq(r, 0);
        assertEq(stock.balanceOf(feeTo), 0.04e18); // empty SP: the whole fee to MORE
        assertEq(pool.collateral(), 180e18);
        vm.clearMockedCalls();
        PoolState memory s = pool.state();
        assertEq(s.leverage, 2e18);
        assertEq(s.nav, 10e18);
        assertEq(s.backing, 2e18);
    }

    function test_redeemPair_reverts() public {
        vm.startPrank(vault);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.redeemPair(0, vault, 0, 0, vault);
        vm.expectRevert(ILeveragePool.ZeroAddress.selector);
        pool.redeemPair(1e18, address(0), 0, 0, vault);
        vm.expectRevert(abi.encodeWithSelector(ILeveragePool.Slippage.selector, 0.1996e18, 1e18));
        pool.redeemPair(1e18, vault, 1e18, 0, vault);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // U-C17: operator
    // ------------------------------------------------------------------

    function test_operator_actsOnlyForUnblocked_andPaysAccount() public {
        vm.prank(vault);
        (uint256 out,) = pool.redeemDollarFor(carol, 100e18, 0, 0);
        assertEq(stock.balanceOf(carol), out);
        assertEq(stock.balanceOf(vault), 0);
        // pair exit with Carol's sUSD: proceeds only to Carol
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.BadRecipient.selector);
        pool.redeemPair(1e18, carol, 0, 0, vault);
        vm.prank(vault);
        pool.redeemPair(1e18, carol, 0, 0, carol);
        // strangers are not operators
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotOperator.selector);
        pool.redeemDollarFor(carol, 1e18, 0, 0);
        // Carol blocks the operator
        vm.prank(carol);
        pool.setOperatorBlocked(true);
        assertFalse(pool.isOperatorFor(vault, carol));
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.NotOperator.selector);
        pool.redeemDollarFor(carol, 1e18, 0, 0);
        vm.prank(vault);
        vm.expectRevert(ILeveragePool.NotOperator.selector);
        pool.redeemPair(1e18, carol, 0, 0, carol);
    }

    // ------------------------------------------------------------------
    // retire, donate (U-C30), transfer checks
    // ------------------------------------------------------------------

    function test_retireDollar() public {
        vm.prank(carol);
        pool.retireDollar(1000e18);
        assertEq(sUSD.totalSupply(), 9000e18);
        assertEq(pool.state().equityUsd, 11_000e18);
        vm.prank(carol);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.retireDollar(0);
    }

    /// U-C30: C rises by exactly stockIn, no supply change, no price needed.
    function test_donateCollateral() public {
        _fund(alice, 5e18, address(pool));
        uint256 s0 = sUSD.totalSupply();
        uint256 x0 = xT.totalSupply();
        vm.mockCallRevert(address(feed), abi.encodeWithSignature("latestRoundData()"), "dead");
        vm.prank(alice);
        pool.donateCollateral(5e18);
        vm.clearMockedCalls();
        assertEq(pool.collateral(), 205e18);
        assertEq(sUSD.totalSupply(), s0);
        assertEq(xT.totalSupply(), x0);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.ZeroAmount.selector);
        pool.donateCollateral(0);
    }

    function test_plainTransferIsIgnored() public {
        stock.mint(address(pool), 50e18);
        assertEq(pool.collateral(), 200e18);
        assertEq(pool.state().leverage, 2e18);
    }

    function test_feeOnTransferStock_reverts() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        StockConfig memory c = _stockCfg(address(feed));
        vm.prank(address(timelock));
        risk.addStock(address(fot), c);
        MarketParams memory p = MarketParams({
            stock: address(fot),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: false,
            label: "FOT",
            salt: "fot",
            extraRewardToken: address(0)
        });
        vm.prank(creator);
        MarketAddresses memory m = registry.createMarket(p);
        vm.prank(creator);
        LeveragePool(m.pool).bind(vault, vault);
        fot.mint(creator, 200e18);
        vm.startPrank(creator);
        fot.approve(m.pool, type(uint256).max);
        vm.expectRevert(ILeveragePool.TransferAmountMismatch.selector);
        LeveragePool(m.pool).seed(100e18, 100e18, vault, carol);
        vm.stopPrank();
    }
}
