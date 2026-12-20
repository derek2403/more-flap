// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Initializable} from "solady/utils/Initializable.sol";
import {LibString} from "solady/utils/LibString.sol";

import {LauncherFixture} from "./LauncherFixture.sol";
import {CoinLauncher} from "../../../src/coin/CoinLauncher.sol";
import {ICoinLauncher} from "../../../src/coin/interfaces/ICoinLauncher.sol";
import {LauncherBase} from "../../../src/flap/LauncherBase.sol";
import {CoinConfig, LauncherState, SaleInfo, AccountInfo, LAUNCH_GRACE} from "../../../src/coin/CoinTypes.sol";
import {MockERC20} from "../../utils/MockERC20.sol";

/// @notice SPEC-V2 §4.3: the sale (lots, limits, deadline), `fail()`, `cancel()`, `refund()`, the Guardian rescue and
///         the views. Launching and claiming are in LauncherLaunch.t.sol.
contract LauncherTest is LauncherFixture {
    CoinLauncher internal l;

    function setUp() public override {
        super.setUp();
        l = _createDefault();
    }

    // ---------------------------------------------------------------- lot arithmetic

    function test_lotArithmetic() public view {
        // 1,000,000,000 coin: pool 10% = 100M, presale 10% = 100M in 1,250 lots of 80,000 coin, gross vault allocation 80% before vesting
        assertEq(l.poolToken(), 100_000_000e18);
        assertEq(l.presaleTokens(), 100_000_000e18);
        assertEq(l.tokensPerLot(), 80_000e18);
        assertEq(l.tokensPerLot() * 1250, l.presaleTokens());
        SaleInfo memory s = l.saleInfo();
        assertEq(s.raise, 12.5 ether);
        assertEq(s.lotCount, 1250);
        assertEq(s.lotPrice, 0.01 ether);
        assertEq(s.tokensPerLot, 80_000e18);
        assertEq(s.deadline, block.timestamp + 3 days);
        assertEq(s.launchDeadline, block.timestamp + 3 days + LAUNCH_GRACE);
        assertEq(s.lotsSold, 0);
        assertEq(s.coin, address(0));
        assertFalse(s.launchable);
        assertEq(uint8(s.state), uint8(LauncherState.Sale));
    }

    // ---------------------------------------------------------------- buying

    function test_buyLots_exact() public {
        vm.deal(alice, 1 ether);
        vm.expectEmit(true, false, false, true, address(l));
        emit ICoinLauncher.LotsBought(alice, 5, 0.05 ether, 5);
        vm.prank(alice);
        l.buyLots{value: 0.05 ether}(5);
        assertEq(l.lotsSold(), 5);
        assertEq(l.lotsOf(alice), 5);
        assertEq(address(l).balance, 0.05 ether);
        assertEq(alice.balance, 0.95 ether);
        AccountInfo memory a = l.accountInfo(alice);
        assertEq(a.lots, 5);
        assertEq(a.claimable, 0);
        assertEq(a.refundable, 0);
    }

    function test_buyLot_one() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        l.buyLot{value: 0.01 ether}();
        vm.prank(alice);
        l.buyLot{value: 0.01 ether}();
        assertEq(l.lotsOf(alice), 2);
        assertEq(l.lotsSold(), 2);
    }

    function test_buyLots_badValue() public {
        vm.deal(alice, 1 ether);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.BadValue.selector, 0.05 ether - 1, 0.05 ether));
        l.buyLots{value: 0.05 ether - 1}(5);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.BadValue.selector, 0.05 ether + 1, 0.05 ether));
        l.buyLots{value: 0.05 ether + 1}(5);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.BadValue.selector, 0, 0.01 ether));
        l.buyLot();
        vm.stopPrank();
        assertEq(l.lotsSold(), 0);
    }

    function test_buyLots_zero() public {
        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.ZeroLots.selector);
        l.buyLots(0);
    }

    function test_buyLots_moreThanLeft() public {
        _buy(l, alice, 1249);
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.NoLotsLeft.selector, 2, 1));
        l.buyLots{value: 0.02 ether}(2);
        _buy(l, bob, 1);
        assertEq(l.lotsSold(), 1250);
        vm.deal(carol, 1 ether);
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.NoLotsLeft.selector, 1, 0));
        l.buyLot{value: 0.01 ether}();
    }

    function test_walletLimit() public {
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        c.maxLotsPerWallet = 100;
        vm.prank(creator);
        l.cancel();
        CoinLauncher lim = _create(c);
        _buy(lim, alice, 60);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WalletLimit.selector, 101, 100));
        lim.buyLots{value: 0.41 ether}(41);
        _buy(lim, alice, 40); // exactly the limit
        assertEq(lim.lotsOf(alice), 100);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WalletLimit.selector, 101, 100));
        lim.buyLot{value: 0.01 ether}();
        _buy(lim, bob, 100); // the limit is per wallet
        assertEq(lim.lotsSold(), 200);
    }

    function test_walletLimit_zeroMeansNone() public {
        _buy(l, alice, 1250);
        assertEq(l.lotsOf(alice), 1250);
    }

    function test_buy_atDeadlineReverts_oneSecondBeforeWorks() public {
        vm.warp(l.deadline() - 1);
        _buy(l, alice, 1);
        vm.warp(l.deadline());
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.SaleEnded.selector);
        l.buyLot{value: 0.01 ether}();
        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.SaleEnded.selector);
        l.buyLots{value: 0.01 ether}(1);
    }

    function test_buy_afterCancelOrFail() public {
        vm.prank(creator);
        l.cancel();
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Cancelled));
        l.buyLot{value: 0.01 ether}();
    }

    function test_plainBnbRefused() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(l).call{value: 1 ether}("");
        assertFalse(ok);
        assertEq(address(l).balance, 0);
    }

    // ---------------------------------------------------------------- fail()

    function test_fail_beforeDeadline() public {
        _buy(l, alice, 10);
        vm.warp(l.deadline() - 1);
        vm.expectRevert(ICoinLauncher.SaleNotEnded.selector);
        l.fail();
    }

    function test_fail_afterDeadlineUnsold_byAnyone() public {
        _buy(l, alice, 10);
        vm.warp(l.deadline());
        vm.expectEmit(false, false, false, true, address(l));
        emit ICoinLauncher.SaleFailed(10);
        vm.prank(stranger);
        l.fail();
        assertEq(uint8(l.state()), uint8(LauncherState.Failed));
    }

    function test_fail_soldOutBeforeGrace() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE - 1);
        vm.expectRevert(ICoinLauncher.GracePending.selector);
        l.fail();
        vm.warp(l.deadline() - 1);
        vm.expectRevert(ICoinLauncher.GracePending.selector);
        l.fail();
    }

    function test_fail_soldOutAfterGrace() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE);
        l.fail();
        assertEq(uint8(l.state()), uint8(LauncherState.Failed));
        assertFalse(l.saleInfo().launchable);
    }

    function test_fail_twiceOrAfterCancel() public {
        vm.warp(l.deadline());
        l.fail();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Failed));
        l.fail();
    }

    // ---------------------------------------------------------------- refund()

    function test_refund_afterFail_exactAmountsOnce() public {
        _buy(l, alice, 7);
        _buy(l, bob, 3);
        assertEq(address(l).balance, 0.1 ether);
        vm.warp(l.deadline());
        l.fail();

        assertEq(l.accountInfo(alice).refundable, 0.07 ether);
        vm.expectEmit(true, false, false, true, address(l));
        emit ICoinLauncher.Refunded(alice, 0.07 ether);
        vm.prank(alice);
        l.refund();
        assertEq(alice.balance, 0.07 ether);
        assertEq(address(l).balance, 0.03 ether);
        assertEq(l.accountInfo(alice).refundable, 0);

        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.NothingToRefund.selector);
        l.refund();

        vm.prank(bob);
        l.refund();
        assertEq(bob.balance, 0.03 ether);
        assertEq(address(l).balance, 0, "no BNB left after everyone refunds");
    }

    function test_refund_nonBuyer() public {
        _buy(l, alice, 1);
        vm.warp(l.deadline());
        l.fail();
        vm.prank(stranger);
        vm.expectRevert(ICoinLauncher.NothingToRefund.selector);
        l.refund();
    }

    function test_refund_duringSale() public {
        _buy(l, alice, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Sale));
        l.refund();
    }

    function test_refund_toContractThatRefusesBnb_doesNotBlock() public {
        RefusesBnb r = new RefusesBnb();
        uint256 price = 0.01 ether;
        r.buy{value: price}(l);
        vm.warp(l.deadline());
        l.fail();
        r.refund(l);
        assertEq(address(r).balance, price);
    }

    // ---------------------------------------------------------------- cancel()

    function test_cancel_byCreator_thenRefund() public {
        _buy(l, alice, 20);
        vm.expectEmit(true, false, false, false, address(l));
        emit ICoinLauncher.SaleCancelled(creator);
        vm.prank(creator);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Cancelled));
        assertEq(l.accountInfo(alice).refundable, 0.2 ether);
        vm.prank(alice);
        l.refund();
        assertEq(alice.balance, 0.2 ether);
        assertEq(address(l).balance, 0);
    }

    function test_cancel_byGuardian() public {
        vm.prank(FLAP_GUARDIAN);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Cancelled));
    }

    function test_cancel_byStranger() public {
        vm.prank(stranger);
        vm.expectRevert(ICoinLauncher.NotAuthorized.selector);
        l.cancel();
        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.NotAuthorized.selector);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
    }

    function test_cancel_onlyInSale() public {
        vm.warp(l.deadline());
        l.fail();
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Failed));
        l.cancel();
    }

    function test_cancel_soldOutCreatorRefused() public {
        _sellOut(l);
        vm.prank(creator);
        vm.expectRevert(ICoinLauncher.SoldOut.selector);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
    }

    function test_cancel_oneLotShortCreatorStillAllowed() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        l.buyLot{value: 0.01 ether}();
        vm.prank(creator);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Cancelled));
    }

    function test_cancel_soldOutGuardianStillAllowed() public {
        _sellOut(l);
        vm.prank(FLAP_GUARDIAN);
        l.cancel();
        assertEq(uint8(l.state()), uint8(LauncherState.Cancelled));
        vm.prank(alice);
        l.refund();
        assertEq(alice.balance, 5 ether);
    }

    function test_cancel_twice() public {
        vm.prank(creator);
        l.cancel();
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Cancelled));
        l.cancel();
    }

    // ---------------------------------------------------------------- rescue

    function test_rescue_guardianOnly() public {
        vm.deal(address(l), 1 ether);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(LauncherBase.NotGuardian.selector, creator));
        l.rescue(address(0), creator, 1);
    }

    function test_rescue_neverBelowOwedBnb() public {
        _buy(l, alice, 10); // 0.1 BNB owed
        vm.deal(address(l), address(l).balance + 0.5 ether); // 0.5 BNB stray (forced in)
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncher.RescueOwed.selector);
        l.rescue(address(0), stranger, 0.5 ether + 1);
        vm.prank(FLAP_GUARDIAN);
        l.rescue(address(0), stranger, 0.5 ether);
        assertEq(stranger.balance, 0.5 ether);
        assertEq(address(l).balance, 0.1 ether);
        // after a cancel the buyer still gets the BNB back in full
        vm.prank(creator);
        l.cancel();
        vm.prank(alice);
        l.refund();
        assertEq(alice.balance, 0.1 ether);
        assertEq(address(l).balance, 0);
    }

    function test_rescue_strayToken() public {
        MockERC20 t = new MockERC20("X", "X", 18);
        t.mint(address(l), 100e18);
        vm.prank(FLAP_GUARDIAN);
        l.rescue(address(t), stranger, 100e18);
        assertEq(t.balanceOf(stranger), 100e18);
    }

    function test_rescue_zeroRecipient() public {
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncher.ZeroAddress.selector);
        l.rescue(address(0), address(0), 0);
    }

    // ---------------------------------------------------------------- setup and Flap surface

    function test_initialize_onlyOnce() public {
        CoinConfig memory c = _cfg();
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        l.initialize{value: LOCK_FEE}(creator, c);
    }

    function test_initialize_implementationIsLocked() public {
        CoinConfig memory c = _cfg();
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        impl.initialize{value: LOCK_FEE}(creator, c);
    }

    function test_launchTerms_onlyInsideLaunch() public {
        vm.expectRevert(ICoinLauncher.NotLaunching.selector);
        l.launchTerms();
    }

    function test_config_view() public view {
        CoinConfig memory c = l.config();
        assertEq(c.name, "MORE");
        assertEq(c.symbol, "MORE");
        assertEq(c.totalSupply, 1_000_000_000e18);
        assertEq(c.salt, SALT0);
        assertEq(c.rewardDuration, 4 * 365 days);
    }

    function test_description_json() public view {
        string memory d = l.description();
        assertTrue(LibString.startsWith(d, '{"v":1,"name":"MORE","symbol":"MORE","quoteToken":"0x00'));
        assertTrue(bytes(d).length < 4096);
        assertTrue(LibString.contains(d, '"targetRaise":"12500000000000000000"'));
        assertTrue(LibString.contains(d, '"titleEn":"MORE platform coin sale"'));
        assertFalse(LibString.contains(d, "\\"));
    }

    function test_description_shortEnoughForThePortal() public {
        CoinConfig memory c = _cfg();
        c.name = "12345678901234567890123456789012";
        c.symbol = "ABCDEFGHIJKLMNO0";
        c.salt = SALT1;
        vm.prank(creator);
        l.cancel();
        CoinLauncher big = _create(c);
        assertTrue(bytes(big.description()).length < 4096);
    }
}

/// @dev A contract that cannot receive BNB through `receive`: a refund to it must still go through.
contract RefusesBnb {
    function buy(CoinLauncher l) external payable {
        l.buyLot{value: msg.value}();
    }

    function refund(CoinLauncher l) external {
        l.refund();
    }
}
