// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Vm.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {LauncherFixture} from "./LauncherFixture.sol";
import {CoinLauncher} from "../../../src/coin/CoinLauncher.sol";
import {ICoinLauncher} from "../../../src/coin/interfaces/ICoinLauncher.sol";
import {CloneAddress} from "../../../src/coin/CloneAddress.sol";
import {CoinConfig, LauncherState, AccountInfo, SaleInfo, LAUNCH_GRACE} from "../../../src/coin/CoinTypes.sol";
import {LauncherBase} from "../../../src/flap/LauncherBase.sol";
import {StubPortal, StubTaxToken, StubTaxProcessor} from "../../utils/StubPortal.sol";
import {LauncherMockVault} from "./mocks/LauncherMocks.sol";

/// @notice SPEC-V2 §4.3 and §6: sold out then `launch()` through the stub Portal, the three post-launch checks,
///         claim once and `claimFor`, a floor that passes at creation but fails at launch, and the BNB and coin
///         left in the launcher after everyone claims or refunds.
contract LauncherLaunchTest is LauncherFixture {
    CoinLauncher internal l;
    ERC20 internal coin;

    uint256 internal constant SUPPLY = 1_000_000_000e18;
    uint256 internal constant POOL = 100_000_000e18;
    uint256 internal constant PRESALE = 100_000_000e18;
    uint256 internal constant RESERVE = 800_000_000e18;
    uint256 internal constant PER_LOT = 80_000e18;

    function setUp() public override {
        super.setUp();
        l = _createDefault();
        coin = ERC20(l.expectedToken());
    }

    function _vault() internal view returns (address) {
        return vaultFactory.predictVault(l.expectedToken());
    }

    // ---------------------------------------------------------------- the happy path

    function test_launch_happyPath() public {
        _sellOut(l);
        assertTrue(l.saleInfo().launchable);
        address token = l.expectedToken();
        address flapPool = address(uint160(uint256(keccak256(abi.encode(token, "pool")))));

        vm.recordLogs();
        vm.expectEmit(true, true, true, true, address(l));
        emit ICoinLauncher.Launched(token, flapPool, _vault(), 12.5 ether);
        vm.prank(keeper);
        l.launch();

        // state and views
        assertEq(uint8(l.state()), uint8(LauncherState.Launched));
        assertEq(l.coin(), token);
        assertEq(l.vault(), _vault());
        assertEq(factory.coin(), token);
        assertEq(factory.vault(), _vault());
        SaleInfo memory s = l.saleInfo();
        assertEq(s.coin, token);
        assertFalse(s.launchable);

        // BNB: the raise went to the Portal as the pool quote, nothing stays here
        assertEq(address(l).balance, 0);
        assertEq(address(portal).balance, LOCK_FEE + 12.5 ether);
        (address locker,, bool used) = portal.getSaltLock(SALT0);
        assertEq(locker, address(l));
        assertTrue(used);
        assertEq(portal.getLaunchAllocation(token).poolQuote, 12.5 ether);

        // coin: pool, vault reserve, launcher presale; nothing else exists
        assertEq(coin.totalSupply(), SUPPLY);
        assertEq(coin.balanceOf(flapPool), POOL);
        assertEq(coin.balanceOf(_vault()), RESERVE);
        assertEq(coin.balanceOf(address(l)), PRESALE);
        assertEq(coin.balanceOf(address(portal)), 0);
        assertEq(portal.getLaunchAllocation(token).poolToken, POOL);
        assertEq(portal.getLaunchAllocation(token).totalSupply, SUPPLY);
        (address v, address vf) = portal.getLaunchVault(token);
        assertEq(v, _vault());
        assertEq(vf, address(vaultFactory));
        assertEq(LauncherMockVault(v).presaleTokens(), PRESALE);
        assertEq(LauncherMockVault(v).reserveTokens(), RESERVE);

        _assertPortalParams(token);
        _assertLaunchedLog(vm.getRecordedLogs(), token);
    }

    /// @dev The parameters the launcher gave the Portal, read back from the coin and its processor.
    function _assertPortalParams(address token) internal view {
        assertEq(coin.name(), "MORE");
        assertEq(coin.symbol(), "MORE");
        StubTaxProcessor proc = StubTaxProcessor(payable(StubTaxToken(token).taxProcessor()));
        assertEq(proc.vault(), _vault());
        assertEq(proc.quote(), address(0));
        assertEq(proc.commissionReceiver(), feeTo);
        assertEq(proc.commissionBps(), 200); // 60,000 / 300 bps
        assertEq(StubTaxToken(token).taxExpirationTime(), block.timestamp + type(uint32).max);
    }

    /// @dev The creator extension names the real creator and the launcher is the launching address.
    function _assertLaunchedLog(Vm.Log[] memory logs, address token) internal view {
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == HUB && logs[i].topics[0] == StubPortal.FlapDirectLaunched.selector) {
                (address t, uint8 kind, address by, bytes32 salt, bytes memory data) =
                    abi.decode(logs[i].data, (address, uint8, address, bytes32, bytes));
                assertEq(t, token);
                assertEq(kind, 0);
                assertEq(by, address(l));
                assertEq(salt, SALT0);
                assertEq(data, abi.encode(creator));
                found = true;
            }
        }
        assertTrue(found);
    }

    function test_launch_afterDeadlineWithinGrace() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE - 1);
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Launched));
    }

    function test_launch_notSoldOut() public {
        _buy(l, alice, 1249);
        vm.expectRevert(ICoinLauncher.NotSoldOut.selector);
        l.launch();
    }

    function test_launch_twice() public {
        _sellOut(l);
        l.launch();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Launched));
        l.launch();
    }

    function test_launch_afterFailOrCancel() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE);
        l.fail();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Failed));
        l.launch();
    }

    function test_launch_oneSecondBeforeTheWindowEndsWorks() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE - 1);
        assertTrue(l.saleInfo().launchable);
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Launched));
    }

    function test_launch_atAndAfterTheWindowEndReverts() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE);
        assertFalse(l.saleInfo().launchable);
        vm.expectRevert(ICoinLauncher.LaunchWindowOver.selector);
        l.launch();
        vm.warp(l.deadline() + LAUNCH_GRACE + 1 days);
        vm.expectRevert(ICoinLauncher.LaunchWindowOver.selector);
        l.launch();
        // fail() opens at the same instant, so exactly one of the two is ever valid
        l.fail();
        assertEq(uint8(l.state()), uint8(LauncherState.Failed));
    }

    function test_launch_afterCancel() public {
        _sellOut(l);
        vm.prank(FLAP_GUARDIAN);
        l.cancel();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Cancelled));
        l.launch();
    }

    function test_afterLaunch_saleActionsClosed() public {
        _sellOut(l);
        l.launch();
        vm.deal(alice, 1 ether);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Launched));
        l.buyLot{value: 0.01 ether}();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Launched));
        l.refund();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Launched));
        l.fail();
        vm.stopPrank();
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Launched));
        l.cancel();
    }

    // ---------------------------------------------------------------- the three checks after launchTaxTokenV2

    function test_check_tokenAddress() public {
        _sellOut(l);
        // The Portal now deploys tokens from another implementation: the coin lands at an unexpected address.
        address other = makeAddr("otherImpl");
        vm.etch(other, address(new StubTaxToken()).code);
        portal.setTokenImpl(other);
        vaultFactory.setKnobs(true, false, 0);
        address got = CloneAddress.predict(other, SALT0, HUB);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.TokenMismatch.selector, got, l.expectedToken()));
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
        assertEq(address(l).balance, 12.5 ether);
    }

    function test_check_vaultAddress() public {
        _sellOut(l);
        vaultFactory.setKnobs(false, true, 0);
        address token = l.expectedToken();
        address got = vm.computeCreate2Address(
            ~bytes32(uint256(uint160(token))), keccak256(type(LauncherMockVault).creationCode), address(vaultFactory)
        );
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.VaultMismatch.selector, got, _vault()));
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
        assertEq(address(l).balance, 12.5 ether);
    }

    function test_check_presaleBalance_short() public {
        _sellOut(l);
        vaultFactory.setKnobs(false, false, -1);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.PresaleBalanceMismatch.selector, PRESALE - 1, PRESALE));
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
    }

    function test_check_presaleBalance_long() public {
        _sellOut(l);
        vaultFactory.setKnobs(false, false, 1);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.PresaleBalanceMismatch.selector, PRESALE + 1, PRESALE));
        l.launch();
    }

    function test_check_failedLaunchLeavesSaleIntact_thenRetry() public {
        _sellOut(l);
        vaultFactory.setKnobs(false, false, -1);
        vm.expectRevert();
        l.launch();
        vaultFactory.setKnobs(false, false, 0);
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Launched));
    }

    function test_launch_portalRevertsAtEachStep_stateAndBnbIntact() public {
        _sellOut(l);
        for (uint256 step = 1; step <= 4; ++step) {
            portal.setFailAt(step);
            vm.expectRevert(abi.encodeWithSelector(StubPortal.InjectedFailure.selector, step));
            l.launch();
            assertEq(uint8(l.state()), uint8(LauncherState.Sale));
            assertEq(address(l).balance, 12.5 ether);
            assertEq(l.lotsSold(), 1250);
        }
        portal.setFailAt(0);
        l.launch();
        assertEq(uint8(l.state()), uint8(LauncherState.Launched));
    }

    // ---------------------------------------------------------------- floor at launch

    /// @dev A raise of 10 BNB: passes at m = 0.1 (needs 1.25 BNB) at creation, fails at m = 1 (needs 12.5 BNB).
    function _tenBnbLauncher() internal returns (CoinLauncher t) {
        vm.prank(creator);
        l.cancel();
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        c.lotCount = 1000;
        t = _create(c);
        assertEq(t.saleInfo().raise, 10 ether);
        _sellOut(t);
    }

    function test_floor_passedAtCreation_failsAtLaunch_thenFailAndRefund() public {
        CoinLauncher t = _tenBnbLauncher();
        assertTrue(t.saleInfo().launchable);
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        assertFalse(t.saleInfo().launchable);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.FloorNotMet.selector, 6000e18, 7500e18));
        t.launch();
        assertEq(uint8(t.state()), uint8(LauncherState.Sale));
        assertEq(address(t).balance, 10 ether);

        // nobody can fix it, so after the grace period anyone fails the sale and every buyer is refunded
        vm.expectRevert(ICoinLauncher.GracePending.selector);
        t.fail();
        vm.warp(t.deadline() + LAUNCH_GRACE - 1);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.FloorNotMet.selector, 6000e18, 7500e18));
        t.launch();
        vm.warp(t.deadline() + LAUNCH_GRACE);
        vm.expectRevert(ICoinLauncher.LaunchWindowOver.selector);
        t.launch();
        t.fail();
        assertEq(uint8(t.state()), uint8(LauncherState.Failed));

        assertEq(t.accountInfo(alice).refundable, 4 ether);
        vm.prank(alice);
        t.refund();
        vm.prank(bob);
        t.refund();
        vm.prank(carol);
        t.refund();
        assertEq(alice.balance, 4 ether); // 40% of 1,000 lots
        assertEq(bob.balance, 3.2 ether);
        assertEq(carol.balance, 2.8 ether);
        assertEq(address(t).balance, 0);
    }

    function test_floor_failsAtLaunch_butPassesAgainWhenFlapRestoresIt() public {
        CoinLauncher t = _tenBnbLauncher();
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.FloorNotMet.selector, 6000e18, 7500e18));
        t.launch();
        portal.setLauncherFactoryMultiplier(address(factory), MULT_TENTH, true);
        t.launch();
        assertEq(uint8(t.state()), uint8(LauncherState.Launched));
    }

    function test_floor_failsAtLaunch_whenPortalPriceDrops() public {
        CoinLauncher t = _tenBnbLauncher();
        portal.setQuote(address(0), true, 60e18); // $60: 10 BNB is $600, the floor needs $750
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.FloorNotMet.selector, 600e18, 750e18));
        t.launch();
        assertFalse(t.saleInfo().launchable);
    }

    function test_floor_failsAtLaunch_whenQuoteDisabled() public {
        CoinLauncher t = _tenBnbLauncher();
        portal.setQuote(address(0), false, BNB_PRICE);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.FloorNotMet.selector, 0, 750e18));
        t.launch();
    }

    // ---------------------------------------------------------------- claim

    function test_claim_exactAmounts_once() public {
        _sellOut(l);
        l.launch();
        assertEq(l.accountInfo(alice).claimable, 500 * PER_LOT);
        vm.expectEmit(true, true, false, true, address(l));
        emit ICoinLauncher.Claimed(alice, alice, 500, 500 * PER_LOT);
        vm.prank(alice);
        l.claim();
        assertEq(coin.balanceOf(alice), 40_000_000e18);
        assertEq(coin.balanceOf(address(l)), PRESALE - 500 * PER_LOT);
        AccountInfo memory a = l.accountInfo(alice);
        assertTrue(a.claimed);
        assertEq(a.claimable, 0);
        assertEq(a.lots, 500);

        vm.prank(alice);
        vm.expectRevert(ICoinLauncher.NothingToClaim.selector);
        l.claim();
        // claimFor cannot pay a second time either
        vm.expectRevert(ICoinLauncher.NothingToClaim.selector);
        l.claimFor(alice);
        assertEq(coin.balanceOf(alice), 40_000_000e18);
    }

    function test_claimFor_paysTheBuyerNotTheCaller() public {
        _sellOut(l);
        l.launch();
        vm.expectEmit(true, true, false, true, address(l));
        emit ICoinLauncher.Claimed(bob, bob, 400, 400 * PER_LOT);
        vm.prank(keeper);
        l.claimFor(bob);
        assertEq(coin.balanceOf(bob), 32_000_000e18);
        assertEq(coin.balanceOf(keeper), 0);
        // the buyer cannot claim again
        vm.prank(bob);
        vm.expectRevert(ICoinLauncher.NothingToClaim.selector);
        l.claim();
    }

    function test_claim_nonBuyer() public {
        _sellOut(l);
        l.launch();
        vm.prank(stranger);
        vm.expectRevert(ICoinLauncher.NothingToClaim.selector);
        l.claim();
        vm.expectRevert(ICoinLauncher.NothingToClaim.selector);
        l.claimFor(stranger);
    }

    function test_claim_beforeLaunch() public {
        _sellOut(l);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Sale));
        l.claim();
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Sale));
        l.claimFor(alice);
    }

    function test_claim_afterFail() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE);
        l.fail();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncher.WrongState.selector, LauncherState.Failed));
        l.claim();
    }

    function test_claimAll_leavesNothingInTheLauncher() public {
        _sellOut(l);
        l.launch();
        vm.prank(alice);
        l.claim();
        l.claimFor(bob);
        vm.prank(carol);
        l.claim();
        assertEq(coin.balanceOf(alice) + coin.balanceOf(bob) + coin.balanceOf(carol), PRESALE);
        assertEq(coin.balanceOf(carol), 350 * PER_LOT);
        assertEq(coin.balanceOf(address(l)), 0);
        assertEq(address(l).balance, 0);
        assertEq(coin.balanceOf(_vault()), RESERVE);
    }

    function test_claim_manyWallets_noRoundingLoss() public {
        // 1,250 lots over 25 wallets of 50 lots: every lot pays exactly tokensPerLot
        vm.prank(creator);
        l.cancel();
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        CoinLauncher t = _create(c);
        address[] memory w = new address[](25);
        for (uint256 i; i < 25; ++i) {
            w[i] = address(uint160(0x1000 + i));
            _buy(t, w[i], 50);
        }
        t.launch();
        ERC20 tc = ERC20(t.expectedToken());
        uint256 total;
        for (uint256 i; i < 25; ++i) {
            t.claimFor(w[i]);
            assertEq(tc.balanceOf(w[i]), 50 * PER_LOT);
            total += tc.balanceOf(w[i]);
        }
        assertEq(total, PRESALE);
        assertEq(tc.balanceOf(address(t)), 0);
    }

    // ---------------------------------------------------------------- rescue after launch

    function test_rescue_afterLaunch_neverTakesCoinOwedToBuyers() public {
        _sellOut(l);
        l.launch();
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncher.RescueOwed.selector);
        l.rescue(address(coin), stranger, 1);

        vm.prank(alice);
        l.claim();
        // owed is now bob's and carol's lots; the claimed part is gone, nothing extra to rescue
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncher.RescueOwed.selector);
        l.rescue(address(coin), stranger, 1);

        // coin sent in by mistake can be rescued, never the owed part
        vm.prank(_vault());
        coin.transfer(address(l), 5e18);
        vm.prank(FLAP_GUARDIAN);
        l.rescue(address(coin), stranger, 5e18);
        assertEq(coin.balanceOf(stranger), 5e18);
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncher.RescueOwed.selector);
        l.rescue(address(coin), stranger, 1);
    }

    function test_rescue_afterLaunch_bnbAllowedBecauseNothingIsOwed() public {
        _sellOut(l);
        l.launch();
        vm.deal(address(l), 1 ether); // forced in, e.g. by selfdestruct
        vm.prank(FLAP_GUARDIAN);
        l.rescue(address(0), stranger, 1 ether);
        assertEq(stranger.balance, 1 ether);
    }

    // ---------------------------------------------------------------- end to end, both ways

    function test_endToEnd_launchThenClaimEverything() public {
        _sellOut(l);
        l.launch();
        l.claimFor(alice);
        l.claimFor(bob);
        l.claimFor(carol);
        assertEq(address(l).balance, 0);
        assertEq(coin.balanceOf(address(l)), 0);
        assertEq(address(portal).balance, LOCK_FEE + 12.5 ether);
    }

    function test_endToEnd_failThenRefundEverything() public {
        _sellOut(l);
        vm.warp(l.deadline() + LAUNCH_GRACE);
        l.fail();
        vm.prank(alice);
        l.refund();
        vm.prank(bob);
        l.refund();
        vm.prank(carol);
        l.refund();
        assertEq(alice.balance + bob.balance + carol.balance, 12.5 ether);
        assertEq(address(l).balance, 0);
        // only Flap's salt-lock fee is lost
        assertEq(address(portal).balance, LOCK_FEE);
    }
}
