// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {ISettlementVault} from "../../../src/interfaces/ISettlementVault.sol";
import {LeverageMath} from "../../../src/libraries/LeverageMath.sol";
import {OracleLib} from "../../../src/libraries/OracleLib.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Test-only settlement receiver: records what `onSettle` was called with and what it held at that moment.
contract SettleReceiver is ISettlementVault {
    uint256 public calls;
    address public lastCaller;
    address public stock_;
    address public reserveAsset_;
    uint256 public collateral_;
    uint256 public reserve_;
    uint256 public dollarSupply_;
    uint256 public leverageSupply_;
    uint256 public price_;
    uint256 public stockHeldAtCall;
    uint256 public reserveHeldAtCall;

    function onSettle(
        address stock,
        address reserveAsset,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    ) external {
        ++calls;
        lastCaller = msg.sender;
        stock_ = stock;
        reserveAsset_ = reserveAsset;
        collateral_ = collateral;
        reserve_ = reserve;
        dollarSupply_ = dollarSupply;
        leverageSupply_ = leverageSupply;
        price_ = price;
        stockHeldAtCall = IERC20(stock).balanceOf(address(this));
        reserveHeldAtCall = reserveAsset == address(0) ? 0 : IERC20(reserveAsset).balanceOf(address(this));
        emit MarketSettled(msg.sender, stock, reserveAsset, collateral, reserve, dollarSupply, leverageSupply, price);
    }
}

/// @notice `LeveragePool.settle` (SPEC-V2 §9.2): once, registry only, exact split inputs, everything blocked.
contract PoolSettleTest is CoreFixture {
    SettleReceiver internal rcv;

    function setUp() public override {
        super.setUp();
        rcv = new SettleReceiver();
        _openCore(Tier.X2);
        _stake(carol, 5000e18);
        _fund(alice, 100e18, address(pool));
        _fund(vault, 100e18, address(pool));
        _fund(keeper, 100e18, address(pool));
    }

    function _settle() internal {
        vm.prank(closer);
        registry.settleMarket(address(pool), address(rcv), 0);
    }

    function test_settledFlag_startsFalse() public view {
        assertFalse(pool.settled());
    }

    function test_settle_onlyRegistry() public {
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        pool.settle(address(rcv), 0);
        vm.prank(closer);
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        pool.settle(address(rcv), 0);
        vm.prank(address(timelock));
        vm.expectRevert(ILeveragePool.NotRegistry.selector);
        pool.settle(address(rcv), 0);
        assertFalse(pool.settled());
        assertEq(rcv.calls(), 0);
    }

    /// Exact balances moved and the recorded numbers equal the pool state just before.
    function test_settle_movesEverythingAndRecordsState() public {
        PoolState memory s = pool.state();
        uint256 c = pool.collateral();
        assertEq(c, 200e18);
        assertEq(pool.reserveBalance(), 0);
        assertEq(stock.balanceOf(address(pool)), c);

        vm.expectEmit(true, false, false, true, address(pool));
        emit ILeveragePool.Settled(address(rcv), c, 0, s.dollarSupply, s.leverageSupply, P0);
        _settle();

        assertTrue(pool.settled());
        assertEq(rcv.calls(), 1);
        assertEq(rcv.lastCaller(), address(pool));
        assertEq(rcv.stock_(), address(stock));
        assertEq(rcv.reserveAsset_(), address(0));
        assertEq(rcv.collateral_(), c);
        assertEq(rcv.reserve_(), 0);
        assertEq(rcv.dollarSupply_(), s.dollarSupply);
        assertEq(rcv.leverageSupply_(), s.leverageSupply);
        assertEq(rcv.price_(), P0);
        assertEq(rcv.stockHeldAtCall(), c);
        assertEq(stock.balanceOf(address(rcv)), c);
        assertEq(stock.balanceOf(address(pool)), 0);
        assertEq(pool.collateral(), 0);
        assertEq(pool.reserveBalance(), 0);
        // supplies are untouched: holders keep their tokens
        assertEq(sUSD.totalSupply(), s.dollarSupply);
        assertEq(xT.totalSupply(), s.leverageSupply);
        assertEq(pool.state().collateral, 0);
    }

    /// The final funding accrual lands before the supplies are recorded.
    function test_settle_accruesFundingLastTime() public {
        uint256 s0 = sUSD.totalSupply();
        uint256 rate = pool.fundingRate();
        assertGt(rate, 0);
        _warp(1 days);
        uint256 amount = LeverageMath.fundingAmount(s0, rate, 1 days);
        uint256 toTreas = (amount * treasury.fees().fundingTreasuryBps) / BPS;
        assertGt(amount, 0);
        _settle();
        assertEq(rcv.dollarSupply_(), s0 + amount);
        assertEq(sUSD.totalSupply(), s0 + amount);
        assertEq(sUSD.balanceOf(feeTo), toTreas);
        assertEq(pool.lastAccrual(), block.timestamp);
        (, uint256 reward,) = sp.pendingOf(carol);
        assertEq(reward, amount - toTreas);
    }

    /// A reserve asset is transferred too and recorded as U.
    function test_settle_movesReserveAsset() public {
        // fresh market with a reserve asset, filled by a DEX sell
        vm.prank(address(timelock));
        risk.setReserveAsset(address(stock), address(usd));
        _create(Tier.X2, false, bytes32("reserve"));
        vm.prank(creator);
        pool.bind(vault, vault);
        _seed(100e18, 100e18, vault, carol);
        usd.mint(address(v2), 1_000_000e18);
        stock.mint(address(v2), 1_000_000e18);
        vm.prank(address(timelock));
        risk.setDexRoute(address(stock), 0, address(v2), address(0), 0, 0, 100, 5000e18, 300);
        v2.setRate(address(stock), address(usd), 90e18);
        _price(90e18);
        vm.prank(keeper);
        pool.rebalance();
        uint256 c = pool.collateral();
        uint256 u = pool.reserveBalance();
        assertGt(u, 0);
        assertEq(usd.balanceOf(address(pool)), u);
        uint256 s0 = sUSD.totalSupply();
        uint256 x0 = xT.totalSupply();

        vm.prank(closer);
        registry.settleMarket(address(pool), address(rcv), 0);

        assertEq(rcv.reserveAsset_(), address(usd));
        assertEq(rcv.collateral_(), c);
        assertEq(rcv.reserve_(), u);
        assertEq(rcv.dollarSupply_(), s0);
        assertEq(rcv.leverageSupply_(), x0);
        assertEq(rcv.price_(), 90e18);
        assertEq(rcv.stockHeldAtCall(), c);
        assertEq(rcv.reserveHeldAtCall(), u);
        assertEq(usd.balanceOf(address(rcv)), u);
        assertEq(usd.balanceOf(address(pool)), 0);
        assertEq(stock.balanceOf(address(pool)), 0);
        assertEq(pool.reserveBalance(), 0);
        assertEq(pool.collateral(), 0);
    }

    function test_settle_priceOverride() public {
        _warp(1000); // feed now 1000 s old, over the 120 s mint age
        vm.prank(closer);
        registry.settleMarket(address(pool), address(rcv), 77e18);
        assertEq(rcv.price_(), 77e18);
        assertEq(rcv.collateral_(), 200e18);
        assertTrue(pool.settled());
    }

    function test_settle_priceOverrideIgnoresDeadFeed() public {
        vm.warp(block.timestamp + 40 days);
        vm.prank(closer);
        registry.settleMarket(address(pool), address(rcv), 55e18);
        assertEq(rcv.price_(), 55e18);
    }

    function test_settle_stalePriceRevertsWithoutOverride() public {
        vm.warp(block.timestamp + 1000);
        vm.prank(closer);
        vm.expectRevert(abi.encodeWithSelector(OracleLib.StalePrice.selector, 1000, 120));
        registry.settleMarket(address(pool), address(rcv), 0);
        assertFalse(pool.settled());
        assertEq(pool.collateral(), 200e18);
        assertEq(rcv.calls(), 0);
    }

    function test_settle_onlyOnce() public {
        _settle();
        vm.prank(closer);
        vm.expectRevert(ILeveragePool.MarketSettled.selector);
        registry.settleMarket(address(pool), address(rcv), 0);
        vm.prank(closer);
        vm.expectRevert(ILeveragePool.MarketSettled.selector);
        registry.settleMarket(address(pool), address(rcv), 50e18);
        assertEq(rcv.calls(), 1);
    }

    function test_settle_receiverRevertRollsBack() public {
        vm.prank(closer);
        vm.expectRevert();
        registry.settleMarket(address(pool), address(alice), 0); // not a contract
        assertFalse(pool.settled());
        assertEq(pool.collateral(), 200e18);
        assertEq(stock.balanceOf(address(pool)), 200e18);
    }

    // ------------------------------------------------------------------
    // After settlement
    // ------------------------------------------------------------------

    function test_blocked_everyFunction() public {
        // give alice sUSD and the vault xSTOCK so only the settled check can stop them
        vm.prank(carol);
        sUSD.transfer(alice, 1000e18);
        _settle();
        bytes4 sel = ILeveragePool.MarketSettled.selector;

        vm.startPrank(alice);
        vm.expectRevert(sel);
        pool.mintDollar(1e18, 0, alice);
        vm.expectRevert(sel);
        pool.mintDollarAndStake(1e18, 0, alice);
        vm.expectRevert(sel);
        pool.redeemDollar(10e18, 0, 0, alice);
        vm.expectRevert(sel);
        pool.retireDollar(1e18);
        vm.expectRevert(sel);
        pool.donateCollateral(1e18);
        vm.stopPrank();

        vm.startPrank(vault);
        vm.expectRevert(sel);
        pool.redeemDollarFor(alice, 10e18, 0, 0);
        vm.expectRevert(sel);
        pool.mintLeverage(1e18, 0, vault);
        vm.expectRevert(sel);
        pool.redeemLeverage(1e18, 0, vault);
        vm.expectRevert(sel);
        pool.redeemPair(1e18, vault, 0, 0, vault);
        vm.stopPrank();

        vm.prank(keeper);
        vm.expectRevert(sel);
        pool.rebalance();
    }

    /// Even a price move that would put the market in a rebalance zone cannot reopen anything.
    function test_blocked_rebalanceAfterPriceMove() public {
        _jumpTo(90e18);
        _settle();
        vm.expectRevert(ILeveragePool.MarketSettled.selector);
        pool.rebalance();
    }

    function test_accrue_and_pokePrice_doNothing() public {
        _settle();
        uint256 supply = sUSD.totalSupply();
        uint64 at = pool.lastAccrual();
        uint64 rate = pool.fundingRate();
        uint256 good = pool.lastGoodPrice();
        vm.warp(block.timestamp + 30 days); // feed long dead
        pool.accrue();
        pool.pokePrice();
        assertEq(sUSD.totalSupply(), supply);
        assertEq(pool.lastAccrual(), at);
        assertEq(pool.fundingRate(), rate);
        assertEq(pool.lastGoodPrice(), good);
        assertEq(sUSD.balanceOf(address(sp)), 5000e18);
    }

    function test_stabilityPool_withdrawAndClaim_afterSettlement() public {
        _warp(1 days);
        _settle();
        (, uint256 reward,) = sp.pendingOf(carol);
        assertGt(reward, 0);
        uint256 before = sUSD.balanceOf(carol);

        vm.prank(carol);
        sp.withdraw(2000e18, carol);
        assertEq(sp.depositOf(carol), 3000e18);
        assertEq(sUSD.balanceOf(carol), before + 2000e18);

        vm.prank(carol);
        (uint256 stockOut, uint256 rewardOut,) = sp.claim(carol);
        assertEq(stockOut, 0);
        assertEq(rewardOut, reward);
        assertEq(sUSD.balanceOf(carol), before + 2000e18 + reward);

        vm.prank(carol);
        sp.withdraw(3000e18, carol);
        assertEq(sp.depositOf(carol), 0);
        assertEq(sUSD.balanceOf(address(sp)), 0);
    }

    /// Tokens stay transferable and the view keeps answering.
    function test_tokensAndViews_stillWork() public {
        _settle();
        vm.prank(carol);
        sUSD.transfer(alice, 1e18);
        assertEq(sUSD.balanceOf(alice), 1e18);
        PoolState memory s = pool.state();
        assertEq(s.collateral, 0);
        assertEq(s.dollarSupply, sUSD.totalSupply());
    }
}
