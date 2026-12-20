// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {LauncherInfo} from "../../../src/launch/LauncherInfo.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {LibString} from "solady/utils/LibString.sol";
import {VaultUISchema} from "../../../src/flap/IVaultSchemas.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {VaultInit} from "../../../src/launch/interfaces/IMarketVault.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice Regression tests for the 2026-12-10 review findings on the Flap side (BUILD-NOTES "Review fixes").
///         Each test fails on the code before the fix and passes after it.
contract ReviewFixesLaunchTest is LaunchFixture {
    // ------------------------------------------------------------------
    // R-01: open() must not seed the market at a single unconfirmed print
    // ------------------------------------------------------------------

    function test_R01_singleBadPrintCannotSeed() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        (uint256 ref,) = l.priceReference();
        assertEq(ref, P130, "reference recorded at creation and escrow");
        _toDeadline(l);
        _price(169e18); // one fresh bad print, +30%
        assertEq(l.openBlocker(), 5, "unconfirmed price blocks open");
        assertFalse(l.canOpen());
        vm.prank(keeper);
        l.open(); // records the print, does not open
        assertFalse(l.opened(), "not opened at the bad print");
        assertEq(l.status(), 2, "still Ready");

        _price(P130); // the feed corrects a minute later
        assertEq(l.openBlocker(), 5, "the correction must hold too");
        vm.prank(keeper);
        l.open();
        assertFalse(l.opened());
        (uint256 ref2, uint256 readyAt) = l.priceReference();
        assertEq(ref2, P130, "reference back at $130");
        vm.warp(readyAt);
        _refresh();
        assertEq(l.openBlocker(), 0, "confirmed");
        _open(l);
        assertTrue(l.opened());
        assertEq(l.opening().openPrice, P130, "seeded at the true price");
        assertEq(pool.state().nav, 1e18, "NAV0 intact");
        assertEq(pool.state().leverage, 2e18, "L = 2.0");
    }

    function test_R01_confirmedMoveOpensAtNewLevel() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _price(150e18); // a real +15.4% move that then holds
        vm.prank(keeper);
        l.open();
        assertFalse(l.opened());
        vm.warp(block.timestamp + 899);
        _refresh();
        assertEq(l.openBlocker(), 5, "not before confirmDelay");
        l.open();
        assertFalse(l.opened(), "open() before confirmDelay only observes");
        vm.warp(block.timestamp + 1);
        _refresh();
        _open(l);
        assertEq(l.opening().openPrice, 150e18, "opens at the confirmed level");
    }

    function test_R01_withinStepOpensAtOnce() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _price(140e18); // +7.7%, inside the 15% step of the reference seen days ago
        assertEq(l.openBlocker(), 0);
        _open(l);
        assertEq(l.opening().openPrice, 140e18);
    }

    // ------------------------------------------------------------------
    // R-02: abort() only for blockers no price move can fix
    // ------------------------------------------------------------------

    function test_R02_unguardedStockPrintCannotAbort() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _price(94.9e18); // one -27% print
        assertEq(l.openBlocker(), 5, "unconfirmed, not 14");
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 5));
        l.abort();
        _price(P130);
        _open(l);
        assertTrue(l.opened());
    }

    function test_R02_bnbDipCannotAbort() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        bnbFeed.pushPrice(200e8);
        assertEq(l.openBlocker(), 12);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 12));
        l.abort();
        bnbFeed.pushPrice(450e8);
        _open(l);
        assertTrue(l.opened());
    }

    /// @dev Found by fork FT-19: the live Portal lets a disabled launcher factory create launchers.
    function test_R19_disabledFactoryCannotCreate() public {
        portal.setLauncherFactoryMultiplier(address(lf), 10_000, false);
        LaunchConfig memory c = _cfg();
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, _value(c));
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        vm.expectRevert(MarketLauncherFactory.FactoryNotEnabled.selector);
        portal.newLauncher{value: _value(c)}(address(lf), abi.encode(c));
        vm.stopPrank();
    }

    function test_R02_disabledFactoryStillAborts() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        portal.setLauncherFactoryMultiplier(address(lf), 10_000, false);
        assertEq(l.openBlocker(), 17);
        vm.prank(keeper);
        l.abort();
        assertEq(l.status(), 4, "aborted");
    }

    // ------------------------------------------------------------------
    // R-08: creation minimums use the multiplier the Portal will apply (vault factory, else launcher factory)
    // ------------------------------------------------------------------

    function test_R08_minimumsFollowLauncherFactoryMultiplier() public {
        (uint256 b1, uint256 q1,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        portal.setVaultFactoryMultiplier(address(vf), 10_000, false);
        portal.setLauncherFactoryMultiplier(address(lf), 2500, true);
        (uint256 b2, uint256 q2,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        _approx(b2 * 2, b1, 4, "backing minimum halves at m = 0.25 (sqrt)");
        _approx(q2 * 2, q1, 4, "quote minimum halves at m = 0.25");

        // a launch sized at the launcher factory's multiplier is accepted and opens
        LaunchConfig memory c = _cfg();
        c.backingStock = b2;
        c.quoteBudget = q2;
        MarketLauncher l = _create(c);
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        assertEq(l.preview().multiplierBps, 2500, "open uses the same multiplier");
        _open(l);
        assertTrue(l.opened());
    }

    function test_R08_vaultFactoryMultiplierTakesPrecedence() public {
        portal.setVaultFactoryMultiplier(address(vf), 1000, true);
        portal.setLauncherFactoryMultiplier(address(lf), 5000, true);
        (uint256 b1,,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        portal.setVaultFactoryMultiplier(address(vf), 10_000, false);
        (uint256 b2,,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        assertLt(b1, b2, "m = 0.1 (vault factory) beats m = 0.5 (launcher factory)");
    }

    // ------------------------------------------------------------------
    // R-11 (By Design, docs only): a 0.005 BNB salt lock blocks one creation attempt; nothing of the creator's
    // is lost and a new salt works. Pins the behaviour SPEC-FLAP §3.4 step 12 now describes.
    // ------------------------------------------------------------------

    function test_R11_saltLockFrontRunOnlyDelays() public {
        LaunchConfig memory c = _cfg();
        address griefer = address(0xF00D);
        vm.deal(griefer, 0.005 ether);
        vm.prank(griefer);
        portal.lockSalt{value: 0.005 ether}(c.salt, 0);

        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, _value(c));
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        vm.expectRevert(StubPortal.FlapSaltLockedByAnotherUser.selector);
        portal.newLauncher{value: _value(c)}(address(lf), abi.encode(c));
        vm.stopPrank();
        assertEq(stock.balanceOf(creator), c.backingStock + c.feeStock, "creator bStock untouched");
        assertEq(creator.balance, _value(c), "creator BNB untouched");

        c.salt = SALTS[1]; // the Mini App re-mines and retries
        vm.prank(creator);
        MarketLauncher l = MarketLauncher(payable(portal.newLauncher{value: _value(c)}(address(lf), abi.encode(c))));
        assertTrue(lf.isLauncher(address(l)), "retry with a new salt succeeds");
    }

    // ------------------------------------------------------------------
    // Finding 23 (launch side): a bStock freeze of the fee recipient must not block open(); the launch fee is
    // held, accounted, and paid later by anyone through payLaunchFee().
    // ------------------------------------------------------------------

    function test_R23_frozenFeeRecipientDoesNotBlockOpen() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        address recv = treasury.feeRecipient();
        vm.mockCallRevert(address(stock), abi.encodeWithSelector(stock.transfer.selector, recv), "frozen");
        uint256 r0 = stock.balanceOf(recv);
        _open(l);
        assertTrue(l.opened(), "open() succeeds with the fee recipient frozen");
        uint256 fee = l.opening().launchFee;
        assertGt(fee, 0);
        assertEq(l.launchFeeOwed(), fee, "fee held");
        assertEq(stock.balanceOf(recv), r0, "nothing reached the recipient");
        assertGe(stock.balanceOf(address(l)), l.stockAccounted(), "held fee is covered");

        // the held fee is accounted: the Guardian cannot rescue it as excess
        uint256 excess = stock.balanceOf(address(l)) - l.stockAccounted();
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(MarketLauncher.ExceedsExcess.selector);
        l.rescue(address(stock), FLAP_GUARDIAN, excess + 1);

        // contributors and the creator still withdraw in full
        _settleAll();
        vm.prank(carol);
        l.withdraw();
        vm.prank(creator);
        l.withdraw();
        assertEq(l.launchFeeOwed(), fee, "withdrawals leave the held fee");

        // still frozen: the retry reverts and keeps the fee
        vm.expectRevert();
        l.payLaunchFee();
        assertEq(l.launchFeeOwed(), fee);

        vm.clearMockedCalls();
        uint256 acc = l.stockAccounted();
        vm.prank(keeper);
        l.payLaunchFee();
        assertEq(stock.balanceOf(recv) - r0, fee, "paid once unfrozen");
        assertEq(l.launchFeeOwed(), 0);
        assertEq(l.stockAccounted(), acc - fee);
        vm.expectRevert(MarketLauncher.NothingToWithdraw.selector);
        l.payLaunchFee();
    }

    function test_R23_launchFeePaidAtOpenWhenNotFrozen() public {
        address recv = treasury.feeRecipient();
        uint256 r0 = stock.balanceOf(recv);
        MarketLauncher l = _openF2X();
        assertEq(stock.balanceOf(recv) - r0, l.opening().launchFee, "fee paid at open");
        assertEq(l.launchFeeOwed(), 0);
        vm.expectRevert(MarketLauncher.NothingToWithdraw.selector);
        l.payLaunchFee();
    }

    // ------------------------------------------------------------------
    // Finding 15 (launch side): turning bStock-as-quote on is a loosening, so it needs the Guardian's veto intact.
    // ------------------------------------------------------------------

    function test_R13_stockQuoteNeedsGuardianVeto() public {
        vm.startPrank(address(timelock));
        timelock.revokeRole(timelock.CANCELLER_ROLE(), guardian);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        fc.setStockQuoteEnabled(true);
        timelock.grantRole(timelock.CANCELLER_ROLE(), guardian);
        fc.setStockQuoteEnabled(true);
        assertTrue(fc.stockQuoteEnabled());
        vm.stopPrank();
        // turning it off (tightening) works for the pauser even without the veto
        bytes32 canceller = timelock.CANCELLER_ROLE();
        vm.prank(address(timelock));
        timelock.revokeRole(canceller, guardian);
        assertFalse(fc.guardianVetoIntact());
        vm.prank(multisig);
        fc.setStockQuoteEnabled(false);
        assertFalse(fc.stockQuoteEnabled());
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        fc.setStockQuoteEnabled(true);
    }
}

/// @notice Vault-side regression tests (review findings R-05, R-06, R-09, R-10, R-15).
contract ReviewFixesVaultTest is LaunchFixture {
    function setUp() public override {
        super.setUp();
        _openF2X();
        _settleAll();
    }

    function _has(string memory h, string memory n) internal pure returns (bool) {
        bytes memory hb = bytes(h);
        bytes memory nb = bytes(n);
        if (nb.length > hb.length) return false;
        for (uint256 i; i <= hb.length - nb.length; ++i) {
            bool ok = true;
            for (uint256 j; j < nb.length && ok; ++j) {
                if (hb[i + j] != nb[j]) ok = false;
            }
            if (ok) return true;
        }
        return false;
    }

    // ------------------------------------------------------------------
    // R-05: with a StabilityPool withdrawal delay, vault users can queue a withdrawal through the vault
    // ------------------------------------------------------------------

    function test_R05_requestUnstakeThroughVault() public {
        _fund(carol, 10e18, address(mv));
        vm.prank(carol);
        uint256 tokens = mv.depositLeverage(10e18, 0);
        vm.prank(address(timelock));
        risk.setSpWithdrawDelay(address(stock), 1 days);

        vm.startPrank(carol);
        nvda.approve(address(mv), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, 0));
        mv.unstake(1e18);
        vm.expectRevert(abi.encodeWithSelector(IStabilityPool.WithdrawNotReady.selector, 0));
        mv.pairExit(tokens, 0, 0);
        mv.requestUnstake(sp.depositOf(carol));
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert(); // only for the caller's own position
        sp.requestWithdrawFor(carol, 1);

        vm.warp(block.timestamp + 1 days);
        _refresh();
        vm.startPrank(carol);
        mv.unstake(1e18);
        (, uint256 stockOut,) = mv.pairExit(tokens, 0, 0);
        vm.stopPrank();
        assertGt(stockOut, 0, "pair exit works after the request");
    }

    // ------------------------------------------------------------------
    // R-06: a fee recipient the bStock refuses must not block leverage-side exits
    // ------------------------------------------------------------------

    function test_R06_frozenFeeRecipientDoesNotBlockExits() public {
        address recv = treasury.feeRecipient();
        vm.mockCallRevert(address(stock), abi.encodeWithSelector(stock.transfer.selector, recv), "frozen");
        uint256 t = nvda.balanceOf(alice) / 10;
        vm.startPrank(alice);
        nvda.approve(address(mv), t);
        uint256 out = mv.redeemLeverage(t, 0);
        vm.stopPrank();
        assertGt(out, 0, "redeem works");
        uint256 owed = pool.treasuryFeesOwed();
        assertGt(owed, 0, "treasury part parked");
        assertEq(stock.balanceOf(address(pool)), pool.collateral() + owed, "parked outside collateral");

        vm.clearMockedCalls();
        uint256 r0 = stock.balanceOf(recv);
        _fund(alice, 10e18, address(mv));
        vm.prank(alice);
        mv.depositLeverage(10e18, 0);
        assertEq(pool.treasuryFeesOwed(), 0, "paid with the next fee");
        assertEq(stock.balanceOf(recv) - r0, owed + 0.01e18, "parked + this fee");
    }

    // ------------------------------------------------------------------
    // R-09: description names every fee, its figure and its recipient
    // ------------------------------------------------------------------

    function test_R09_descriptionDisclosesEveryFee() public view {
        string memory d = mv.description();
        assertTrue(_has(d, "Pair exit fee 0.2%"), "pair exit fee at 2x");
        assertTrue(_has(d, "stale spread of 0.5% per hour (at most 5%)"), "stale spread rule");
        assertTrue(
            _has(d, string.concat("to MORE (", LibString.toHexString(treasury.feeRecipient()), ")")), "recipient"
        );
        assertTrue(_has(d, "Tax 1% buy and sell, permanent."), "tax term from the token");
        assertTrue(_has(d, "sUSD mint fee 0.1%, kept in the market"), "sUSD mint fee");
        assertTrue(_has(d, "staking and unstaking sUSD are free"), "staking free");
    }

    /// @dev Finding 20: the vault's `marketInfo()` and `description()` report the live sUSD mint fee.
    function test_F20_vaultReportsSusdMintFee() public {
        assertEq(mv.marketInfo().fees.dollarMintFeeBps, 10, "marketInfo: default 10 bps");
        _setDollarMintFee(25);
        assertEq(mv.marketInfo().fees.dollarMintFeeBps, 25, "marketInfo follows the Treasury");
        assertTrue(_has(mv.description(), "sUSD mint fee 0.25%, kept in the market"), "description follows");
    }

    // ------------------------------------------------------------------
    // R-15: schema outputs and labels; initialize re-checks its inputs
    // ------------------------------------------------------------------

    function test_R15_schemaOutputsAndLabels() public {
        VaultUISchema memory u = mv.vaultUISchema();
        assertEq(u.methods[11].outputs.length, 48, "marketInfo outputs");
        assertEq(u.methods[12].outputs.length, 8, "accountInfo outputs");
        (bool ok, bytes memory ret) = address(mv).staticcall(abi.encodeWithSignature("marketInfo()"));
        assertTrue(ok);
        assertEq(ret.length, 48 * 32, "static tuple: one word per output");
        (ok, ret) = address(mv).staticcall(abi.encodeWithSignature("accountInfo(address)", alice));
        assertEq(ret.length, 8 * 32, "accountInfo: one word per output");
        for (uint256 i; i < u.methods.length; ++i) {
            for (uint256 j; j < u.methods[i].inputs.length; ++j) {
                assertTrue(
                    keccak256(bytes(u.methods[i].inputs[j].name))
                        != keccak256(bytes(u.methods[i].inputs[j].description)),
                    "label is not just the name"
                );
            }
        }
    }

    function test_R15_initializeRechecks() public {
        MarketVault v = MarketVault(payable(LibClone.clone(address(new MarketVault()))));
        VaultInit memory c = mv.config();
        c.taxCushionBps += 1;
        vm.expectRevert(MarketVault.BadInit.selector);
        v.initialize(c);
        c = mv.config();
        c.userX = c.reserve + 1;
        vm.expectRevert(MarketVault.BadInit.selector);
        v.initialize(c);
        c = mv.config();
        c.pool = address(0);
        vm.expectRevert(MarketVault.ZeroAddress.selector);
        v.initialize(c);
        v.initialize(mv.config());
    }

    // ------------------------------------------------------------------
    // R-12 (By Design, natspec + SPEC-FLAP §7.13): cycleStep is self-call only, the Guardian included; the
    // Guardian (like anyone) runs the steps through cycle().
    // ------------------------------------------------------------------

    function test_R12_cycleStepSelfOnlyGuardianUsesCycle() public {
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(MarketVault.NotSelf.selector);
        mv.cycleStep(4);
        vm.prank(alice);
        vm.expectRevert(MarketVault.NotSelf.selector);
        mv.cycleStep(9);
        vm.prank(FLAP_GUARDIAN);
        mv.cycle();
    }

    // ------------------------------------------------------------------
    // R-10: the launcher factory's hub and Guardian must match Flap's registry
    // ------------------------------------------------------------------

    function test_R10_factoryGuardianMustMatchRegistry() public {
        address[] memory stocks = new address[](0);
        MarketLauncherFactory.FactoryInit memory i = MarketLauncherFactory.FactoryInit({
            hub: HUB,
            guardian: address(0xBAD),
            registry: address(registry),
            riskConfig: address(risk),
            treasury: address(treasury),
            flapConfig: address(fc),
            vaultFactory: address(0),
            launcherImpl: address(1),
            tokenImpl: TOKEN_IMPL,
            taxDuration: type(uint32).max,
            maxTaxBps: 300,
            minPoolShareBps: 0,
            maxPoolShareBps: 5000,
            supplyMultiple: 4,
            commissionOn: true,
            upgradeDelay: 0,
            initialStocks: stocks
        });
        address launcherImpl = address(new MarketLauncher());
        address vaultImpl = address(new MarketVault());
        uint256 n = vm.getNonce(address(this));
        address lfAddr = vm.computeCreateAddress(address(this), n + 1);
        MarketVaultFactory vf2 =
            new MarketVaultFactory(lfAddr, vaultImpl, address(fc), address(router), address(weth), true, 0);
        i.vaultFactory = address(vf2);
        i.launcherImpl = launcherImpl;
        vm.expectRevert(MarketLauncherFactory.BadSetting.selector);
        new MarketLauncherFactory(i);
    }
}
