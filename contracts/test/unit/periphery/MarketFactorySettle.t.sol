// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase, BlockableCoin} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {ISettlementVaultViews} from "../../../src/periphery/interfaces/ISettlementVaultViews.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice `MarketFactory.settle` and `settleWithPrice`, the stake's return, the slot reopening and the whole life of
///         a market from the stake to the last claim (SPEC-V2 §9.3 and §9.4).
contract MarketFactorySettleTest is MarketFactoryBase {
    address internal p;

    function setUp() public override {
        super.setUp();
        p = _open(alice);
        _approveHolder(alice);
    }

    function _close() internal {
        vm.prank(alice);
        factory.requestClose(p);
    }

    function _book() internal view returns (ISettlementVaultViews.Settlement memory) {
        return sv.settlementOf(p);
    }

    // ---------------------------------------------------------------- settle

    function test_settle_needs_a_closing_market() public {
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Live));
        factory.settle(p);
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Live));
        factory.settleWithPrice(p, P0);
    }

    function test_settle_waits_for_the_notice() public {
        _close();
        uint256 at = _info(p).settleAfter;
        assertFalse(factory.closeStatus(p).canSettle);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NoticeNotElapsed.selector, at));
        factory.settle(p);
        vm.warp(at - 1);
        _fresh();
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NoticeNotElapsed.selector, at));
        factory.settle(p);

        vm.warp(at);
        _fresh();
        assertTrue(factory.closeStatus(p).canSettle);
        vm.prank(carol);
        factory.settle(p);
        assertEq(uint8(_info(p).state), uint8(IMarketFactory.State.Settled));
    }

    function test_settle_moves_the_market_into_the_vault_and_returns_the_stake() public {
        _close();
        skip(7 days);
        _fresh();
        PoolState memory st = pool.state();
        uint256 aliceCoin = stakeCoin.balanceOf(alice);

        vm.expectEmit(true, true, false, true, address(factory));
        emit IMarketFactory.Settled(p, alice, STAKE, 0);
        vm.prank(carol);
        factory.settle(p);

        IMarketFactory.Market memory m = _info(p);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Settled));
        assertEq(m.stake, 0);
        assertEq(m.creator, alice, "creator is kept for the record");
        assertEq(factory.marketOf(address(stock), Tier.X2), address(0), "slot freed");
        assertEq(stakeCoin.balanceOf(alice) - aliceCoin, STAKE, "stake returned");
        assertEq(stakeCoin.balanceOf(address(factory)), 0);
        assertEq(factory.totalStaked(), 0);
        _assertStakeBooks();

        assertTrue(pool.settled());
        assertEq(stock.balanceOf(p), 0, "pool is empty");
        assertEq(stock.balanceOf(address(sv)), st.collateral, "everything is in the vault");
        ISettlementVaultViews.Settlement memory b = _book();
        assertTrue(b.settled);
        assertEq(b.stock, address(stock));
        assertEq(b.collateral, st.collateral);
        assertEq(b.reserve, 0);
        assertEq(b.dollarSupply, st.dollarSupply);
        assertEq(b.leverageSupply, st.leverageSupply);
        assertEq(b.price, P0);
        assertEq(b.dollarToken, address(sUSD));
        assertEq(b.leverageToken, address(xT));
        // Backed: the dollar side is owed S dollars in stock at the price, the leverage side the rest.
        assertEq(b.dollarStock, 50e18);
        assertEq(b.leverageStock, st.collateral - 50e18);
        assertEq(sv.held(address(stock)), st.collateral);
    }

    function test_settle_twice_reverts() public {
        _close();
        skip(7 days);
        _fresh();
        factory.settle(p);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.WrongState.selector, IMarketFactory.State.Settled));
        factory.settle(p);
    }

    function test_settle_needs_a_fresh_price() public {
        _close();
        skip(7 days);
        vm.expectRevert();
        factory.settle(p);
        assertEq(uint8(_info(p).state), uint8(IMarketFactory.State.Closing), "nothing changed");
        assertEq(factory.totalStaked(), STAKE);
        assertFalse(pool.settled());
    }

    function test_settle_pool_is_dead_afterwards() public {
        _close();
        skip(7 days);
        _fresh();
        factory.settle(p);
        // Deposits stay paused by the closing flag; everything else reverts as settled.
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(p, 10e18, 0);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.MarketSettled.selector);
        gateway.redeemLeverage(p, 1e18, 0);
    }

    function test_vault_accepts_only_the_real_pool_once() public {
        _close();
        skip(7 days);
        _fresh();
        factory.settle(p);
        ISettlementVaultViews.Settlement memory b = _book();
        vm.prank(address(sp));
        vm.expectRevert(ISettlementVaultViews.NotRegistryPool.selector);
        sv.onSettle(address(stock), address(0), 0, 0, 1, 1, P0);
        vm.prank(p);
        vm.expectRevert(ISettlementVaultViews.AlreadySettled.selector);
        sv.onSettle(address(stock), address(0), 0, 0, 1, 1, P0);
        assertEq(_book().collateral, b.collateral);
    }

    // ---------------------------------------------------------------- settleWithPrice

    function test_settleWithPrice_authority() public {
        _close();
        skip(7 days);
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.settleWithPrice(p, P0);
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.settleWithPrice(p, P0);
        vm.prank(guardian);
        vm.expectRevert(IMarketFactory.ZeroPrice.selector);
        factory.settleWithPrice(p, 0);
    }

    function test_settleWithPrice_waits_for_the_notice() public {
        _close();
        uint256 at = _info(p).settleAfter;
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.NoticeNotElapsed.selector, at));
        factory.settleWithPrice(p, P0);
    }

    function test_settleWithPrice_for_a_dead_feed_by_the_guardian() public {
        _close();
        skip(30 days);
        PoolState memory st = pool.state();
        vm.expectRevert();
        factory.settle(p);

        vm.expectEmit(true, true, false, true, address(factory));
        emit IMarketFactory.Settled(p, alice, STAKE, 120e18);
        vm.prank(guardian);
        factory.settleWithPrice(p, 120e18);

        ISettlementVaultViews.Settlement memory b = _book();
        assertEq(b.price, 120e18);
        assertEq(b.collateral, st.collateral);
        // 5,000 dollars owed at $120: ceil(5000 / 120) stock.
        assertEq(b.dollarStock, (uint256(5000e18) * 1e18 + 120e18 - 1) / 120e18);
        assertEq(b.leverageStock, st.collateral - b.dollarStock);
        assertEq(uint8(_info(p).state), uint8(IMarketFactory.State.Settled));
        assertEq(factory.totalStaked(), 0);
    }

    function test_settleWithPrice_by_the_timelock_underbacked_gives_the_dollar_side_everything() public {
        _close();
        skip(7 days);
        vm.prank(address(timelock));
        factory.settleWithPrice(p, 30e18);
        ISettlementVaultViews.Settlement memory b = _book();
        assertEq(b.price, 30e18);
        assertEq(b.dollarStock, b.collateral);
        assertEq(b.leverageStock, 0);
    }

    function test_settleWithPrice_works_for_an_emergency_in_the_same_block() public {
        vm.prank(guardian);
        factory.emergencyClose(p);
        vm.prank(guardian);
        factory.settleWithPrice(p, P0);
        assertEq(uint8(_info(p).state), uint8(IMarketFactory.State.Settled));
    }

    // ---------------------------------------------------------------- slot and stake

    function test_slot_reopens_after_settlement() public {
        _close();
        skip(7 days);
        _fresh();
        factory.settle(p);

        vm.prank(bob);
        address p2 = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        assertTrue(p2 != p);
        assertEq(factory.marketOf(address(stock), Tier.X2), p2);
        assertEq(_info(p2).creator, bob);
        assertEq(uint8(_info(p2).state), uint8(IMarketFactory.State.Live));
        assertEq(uint8(_info(p).state), uint8(IMarketFactory.State.Settled), "old market stays settled");
        assertEq(registry.marketCount(), 2);
        assertEq(factory.totalStaked(), STAKE);
        _assertStakeBooks();
    }

    function test_peerSurvivesSettlement() public {
        _close();
        vm.prank(bob);
        address peer = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        assertTrue(peer != p);
        vm.warp(block.timestamp + 8 days);
        _price(100e18);
        factory.settle(p);
        assertEq(factory.marketOf(address(stock), Tier.X2), peer);
    }

    function test_two_markets_hold_separate_stakes() public {
        // The second open pool of the stock locks one slot step more (M1).
        uint256 bond = factory.stakeFor(address(stock));
        assertEq(bond, STAKE * 5 / 4);
        address p2 = _openTier(bob, Tier.X1_5);
        assertEq(factory.totalStaked(), STAKE + bond);
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(guardian);
        factory.emergencyClose(p);
        _fresh();
        factory.settle(p);
        assertEq(factory.totalStaked(), bond, "bob's stake is still locked");
        assertEq(_info(p2).stake, bond);
        assertEq(uint8(_info(p2).state), uint8(IMarketFactory.State.Live));
        _assertStakeBooks();
    }

    function test_blocked_refund_does_not_stop_settlement_and_is_withdrawable_later() public {
        BlockableCoin bc = new BlockableCoin();
        MarketFactory f = _deployFactory(address(bc));
        _fundCreatorWith(carol, address(bc), address(f));
        stock.mint(carol, 1000e18);
        uint256 bond = f.stakeFor(address(stock));
        vm.prank(carol);
        address pc = f.createMarket(address(stock), Tier.X1_5, LEV, 0, 0);

        bc.setBlocked(carol, true);
        vm.prank(carol);
        f.requestClose(pc);
        skip(7 days);
        _fresh();
        vm.expectEmit(true, false, false, true, address(f));
        emit IMarketFactory.StakeRefundDeferred(carol, bond);
        f.settle(pc);

        assertEq(uint8(f.marketInfo(pc).state), uint8(IMarketFactory.State.Settled));
        assertEq(f.owed(carol), bond);
        assertEq(f.totalOwed(), bond);
        assertEq(f.totalStaked(), 0);
        assertEq(bc.balanceOf(address(f)), bond);

        vm.prank(carol);
        vm.expectRevert(SafeTransferLib.TransferFailed.selector);
        f.withdrawOwed();
        assertEq(f.owed(carol), bond, "still owed");

        bc.setBlocked(carol, false);
        uint256 before = bc.balanceOf(carol);
        vm.expectEmit(true, false, false, true, address(f));
        emit IMarketFactory.OwedWithdrawn(carol, bond);
        vm.prank(carol);
        f.withdrawOwed();
        assertEq(bc.balanceOf(carol) - before, bond);
        assertEq(f.owed(carol), 0);
        assertEq(f.totalOwed(), 0);
        assertEq(bc.balanceOf(address(f)), 0);

        vm.prank(carol);
        vm.expectRevert(IMarketFactory.NothingOwed.selector);
        f.withdrawOwed();
    }

    function test_blocked_refund_does_not_stop_a_takeover() public {
        BlockableCoin bc = new BlockableCoin();
        MarketFactory f = _deployFactory(address(bc));
        _fundCreatorWith(carol, address(bc), address(f));
        _fundCreatorWith(dave, address(bc), address(f));
        stock.mint(carol, 1000e18);
        uint256 bond = f.stakeFor(address(stock));
        vm.prank(carol);
        address pc = f.createMarket(address(stock), Tier.X1_5, LEV, 0, 0);
        vm.prank(carol);
        f.requestClose(pc);
        bc.setBlocked(carol, true);

        uint256 again = f.takeOverStake(pc);
        assertEq(again, bond, "a takeover locks what opening this slot costs now");
        vm.prank(dave);
        f.takeOver(pc);
        assertEq(f.marketInfo(pc).creator, dave);
        assertEq(f.owed(carol), bond);
        assertEq(f.totalStaked(), again);
        assertEq(bc.balanceOf(address(f)), bond + again);
    }

    // ---------------------------------------------------------------- end to end

    function test_end_to_end_stake_use_close_exit_settle_claim_reopen() public {
        // Users arrive: bob goes long, carol takes the dollar side and stakes it.
        _fund(bob, 100e18, address(gateway));
        _fund(carol, 100e18, address(gateway));
        _approveHolder(bob);
        _approveHolder(carol);
        vm.prank(bob);
        gateway.depositLeverage(p, 40e18, 0);
        vm.prank(carol);
        gateway.depositDollar(p, 30e18, 0);
        assertGt(sp.depositOf(carol), 0, "carol is staked");

        // The creator closes; deposits stop, exits continue.
        _close();
        vm.prank(bob);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        gateway.depositLeverage(p, 1e18, 0);
        uint256 bobX = xT.balanceOf(bob);
        vm.prank(bob);
        gateway.redeemLeverage(p, bobX / 4, 0);
        _warp(3 days);

        // Settlement after the notice.
        skip(4 days);
        _fresh();
        PoolState memory st = pool.state();
        uint256 aliceCoin = stakeCoin.balanceOf(alice);
        factory.settle(p);
        assertEq(stakeCoin.balanceOf(alice) - aliceCoin, STAKE, "creator has the stake back");
        assertEq(stock.balanceOf(address(sv)), st.collateral);

        // Carol leaves the stake and everyone claims.
        uint256 staked = sp.depositOf(carol);
        vm.prank(carol);
        gateway.unstake(p, staked);
        ISettlementVaultViews.Settlement memory b = _book();
        uint256 carolS = sUSD.balanceOf(carol);
        uint256 aliceS = sUSD.balanceOf(alice);
        uint256 aliceX = xT.balanceOf(alice);
        uint256 bobX2 = xT.balanceOf(bob);
        assertGt(carolS, 0);

        vm.startPrank(carol);
        sUSD.approve(address(sv), carolS);
        (uint256 cStock,) = sv.claim(p, carolS, 0);
        vm.stopPrank();
        // A backed dollar holder gets her dollars' worth of stock at the settlement price.
        assertApproxEqAbs(cStock, carolS * 1e18 / b.price, 2, "carol is made whole");

        vm.prank(alice);
        (uint256 aStock,) = sv.claim(p, aliceS, aliceX);
        vm.prank(bob);
        (uint256 bStock,) = sv.claim(p, 0, bobX2);
        assertGt(aStock, 0);
        assertGt(bStock, 0);

        // Nothing is lost: what was paid plus what is left is what arrived. Dust and the dead shares stay.
        (uint256 left,) = sv.remaining(p);
        assertEq(cStock + aStock + bStock + left, b.collateral, "conservation");
        assertEq(stock.balanceOf(address(sv)), left);
        assertEq(sUSD.balanceOf(address(sv)), carolS + aliceS, "claimed sUSD stays locked");
        assertEq(xT.balanceOf(address(sv)), aliceX + bobX2);

        // A new creator opens the same slot.
        vm.prank(bob);
        address p2 = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        assertEq(factory.marketOf(address(stock), Tier.X2), p2);
        assertTrue(p2 != p);
        assertEq(_info(p2).creator, bob);
        _assertStakeBooks();
    }
}
