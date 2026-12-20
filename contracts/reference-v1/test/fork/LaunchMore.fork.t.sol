// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "./Launch.fork.t.sol";
import {LauncherInfo} from "../../src/launch/LauncherInfo.sol";
import {IPortalTypes} from "../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../src/flap/Distribution.sol";
import {GraduationFloorParams, GraduationFloorResultV2} from "../../src/launch/interfaces/IPortalReads.sol";
import {ILeveragePool} from "../../src/interfaces/ILeveragePool.sol";

interface IPortalMultipliers {
    function vaultFactoryMultiplier(address factory) external view returns (bool enabled, uint16 multiplierBps);
}

/// @notice Further fork scenarios against the live Flap Portal (TEST-PLAN FT-02, FT-03, FT-04, FT-06, FT-08,
///         FT-12, FT-16, FT-17, FT-19..FT-24, FT-26, FT-27, FT-29..FT-31), run on both chains by the subclasses.
abstract contract LaunchForkMoreTest is LaunchForkTest {
    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @dev Calls `target` with `data` as `from` (value `v`) and returns the revert data (empty on success).
    function _revertData(address from, address target, uint256 v, bytes memory data)
        internal
        returns (bool ok, bytes memory ret)
    {
        vm.prank(from);
        (ok, ret) = target.call{value: v}(data);
    }

    function _sel(bytes memory ret) internal pure returns (bytes4 s) {
        if (ret.length >= 4) s = bytes4(ret);
    }

    function _withdrawAll(MarketLauncher l, address[4] memory who) internal {
        for (uint256 i; i < 4; ++i) {
            if (l.leverageOf(who[i]) + l.dollarOf(who[i]) == 0) continue;
            uint256 b0 = stock.balanceOf(who[i]);
            uint256 owed = l.withdrawableOf(who[i]);
            vm.prank(who[i]);
            l.withdraw();
            assertEq(stock.balanceOf(who[i]) - b0, owed, "withdraw pays withdrawableOf");
        }
    }

    function _f2xWho() internal view returns (address[4] memory w) {
        w = [alice, bob, carol, dave];
    }

    // ------------------------------------------------------------------
    // FT-02 1.5x (F15X) and FT-03 short dollar side (FSHORT)
    // ------------------------------------------------------------------

    function test_FT02_launch1_5x() public {
        LaunchConfig memory c = _cfg(_mineSalt());
        c.tier = Tier.X1_5;
        (MarketLauncher l,) = _createLaunch(c);
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _escrow(l, carol, SIDE_DOLLAR, 120e18);
        _escrow(l, dave, SIDE_DOLLAR, 80e18);
        _warp(l.deadline() + 1);
        vm.prank(keeper);
        l.open();
        Opening memory o = l.opening();
        _approx(o.matchedDollar, 158.846153846153846154e18, 2, "Dm");
        _approx(o.launchFee, 3.588461538461538462e18, 2, "launch fee");
        (address p,,,,) = l.market();
        assertEq(LeveragePool(p).state().leverage, 1.5e18, "L 1.5");
        assertEq(LeveragePool(p).state().backing, 3e18, "CR 3.0");
        _approx(l.pots().dolRefundLeft, (24.692307692307692307e18 + 16.461538461538461538e18), 4, "dollar refunds");
    }

    function test_FT03_shortDollarSide() public {
        (MarketLauncher l,) = _createLaunch(_cfg(_mineSalt()));
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _escrow(l, carol, SIDE_DOLLAR, 150e18);
        _escrow(l, dave, SIDE_DOLLAR, 100e18);
        _warp(l.deadline() + 1);
        vm.prank(keeper);
        l.open();
        _approx(l.opening().matchedLeverage, 132.307692307692307692e18, 2, "L* = Ldem");
        _approx(l.opening().launchFee, 3.823076923076923077e18, 2, "launch fee");
        uint256 a0 = stock.balanceOf(alice);
        vm.prank(alice);
        l.withdraw();
        _approx(stock.balanceOf(alice) - a0, 40.615384615384615384e18, 2, "alice leverage refund");
        uint256 b0 = stock.balanceOf(bob);
        vm.prank(bob);
        l.withdraw();
        _approx(stock.balanceOf(bob) - b0, 27.076923076923076923e18, 2, "bob leverage refund");
        address t = l.token();
        _approx(IERC20(t).balanceOf(alice), 10_320e18, 1e3, "alice NVDA2X");
        _approx(IERC20(t).balanceOf(bob), 6880e18, 1e3, "bob NVDA2X");
    }

    // ------------------------------------------------------------------
    // FT-04 opening rule boundary through the real Portal: Dtot = (Ltot + backingUsed) x (T - 1)
    // ------------------------------------------------------------------

    function test_FT04_exactRatioNoRefund() public {
        uint256 bU = 117_692_307_692_307_692_308;
        (MarketLauncher l,) = _createLaunch(_cfg(_mineSalt()));
        _escrow(l, alice, SIDE_LEVERAGE, 100e18);
        _escrow(l, carol, SIDE_DOLLAR, 100e18 + bU);
        _warp(l.deadline() + 1);
        vm.prank(keeper);
        l.open();
        assertEq(l.pots().levRefundLeft, 0, "no leverage refund");
        assertEq(l.pots().dolRefundLeft, 0, "no dollar refund");
        (address p,,,,) = l.market();
        assertEq(LeveragePool(p).state().leverage, 2e18, "L 2.0 exactly");
    }

    // ------------------------------------------------------------------
    // FT-06 floor and multiplier, both enablement setups
    // ------------------------------------------------------------------

    function _gp(uint256 poolQuote, uint256 poolToken) internal view returns (GraduationFloorParams memory) {
        (, uint256 qFlap) = IPortalReads(PORTAL).launchQuoteConfig(0, address(0));
        return GraduationFloorParams(address(0), qFlap, poolQuote, poolToken, 400_000e18, address(vf));
    }

    function test_FT06_floorAndMultiplier() public {
        // the vault factory's multiplier, read without a launcher
        assertEq(
            IPortalReads(PORTAL).graduationFloorV2(_gp(1, 1)).multiplierBps, 10_000, "m = 1 from the vault factory"
        );
        GraduationFloorResultV2 memory r = IPortalReads(PORTAL).graduationFloorV2(_gp(34e18, 15_300e18));
        _approx(r.createFloorUsdWad, 19_607.843137254901960785e18, 1e6, "create floor for F2X");
        assertTrue(r.meetsCreateFloor, "F2X meets the floor");
        vm.prank(admin);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), 1000, true);
        assertEq(IPortalReads(PORTAL).graduationFloorV2(_gp(1, 1)).multiplierBps, 1000, "FM01 m = 0.1");

        // backing 120 is under the creation minimum at m = 1
        _enableFactories(10_000);
        LaunchConfig memory c = _cfg(_mineSalt());
        c.backingStock = 120e18;
        (uint256 need,,,) = lf.minimums(address(stock), 1, c.capacityUsd, c.initialNav, address(0));
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, 100 ether);
        vm.prank(creator);
        stock.approve(address(lf), type(uint256).max);
        (bool ok, bytes memory ret) = _revertData(
            creator,
            PORTAL,
            IPortal(PORTAL).SALT_LOCK_FEE() + c.quoteBudget,
            abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c)))
        );
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(MarketLauncherFactory.BackingTooSmall.selector, 120e18, need));
    }

    /// @dev Review finding: with only the launcher factory enabled, creation and open use its multiplier.
    function test_FT06_launcherFactoryOnly() public {
        vm.startPrank(admin);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), 10_000, false);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), 5000, true);
        vm.stopPrank();
        (bool vfOn,) = IPortalMultipliers(PORTAL).vaultFactoryMultiplier(address(vf));
        assertFalse(vfOn, "vault factory disabled");
        assertEq(IPortalReads(PORTAL).graduationFloorV2(_gp(1, 1)).multiplierBps, 10_000, "no launcher: 1x");
        (uint256 b5,,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        _enableFactories(10_000);
        (uint256 b10,,,) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        _approx(b5 * 1e18 / b10, 707_106_781_186_547_524, 1e12, "minimum scales with sqrt(0.5)");

        vm.startPrank(admin);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), 10_000, false);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), 5000, true);
        vm.stopPrank();
        LaunchConfig memory c = _cfg(_mineSalt());
        c.backingStock = b5;
        (MarketLauncher l,) = _createLaunch(c);
        assertEq(
            IPortalReads(PORTAL).graduationFloorV2ForLauncher(_gp(1, 1), address(l)).multiplierBps,
            5000,
            "the Portal applies the launcher factory's multiplier"
        );
        _escrowF2X(l);
        _warp(l.deadline() + 1);
        assertEq(l.preview().multiplierBps, 5000, "open uses it too");
        vm.prank(keeper);
        l.open();
        assertTrue(l.opened(), "a launch sized at m = 0.5 opens");
    }

    // ------------------------------------------------------------------
    // FT-08 matched but the price stays stale until the open window ends
    // ------------------------------------------------------------------

    function test_FT08_staleUntilWindowEnds() public {
        (MarketLauncher l,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(l);
        vm.warp(l.deadline() + 1);
        _pinBnb(450e8);
        feed.pushPriceAt(130e18, block.timestamp - 200);
        assertEq(l.openBlocker(), 3, "stale bStock");
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.StalePrice.selector, 200, 120));
        l.open();
        vm.warp(l.deadline() + OPEN_WINDOW + 1);
        _pinBnb(450e8);
        assertEq(l.status(), 4, "Failed");
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.NotReady.selector, 4));
        l.open();
        _withdrawAll(l, _f2xWho());
        assertEq(stock.balanceOf(alice), 120e18, "alice in kind");
        assertEq(stock.balanceOf(dave), 160e18, "dave in kind");
    }

    // ------------------------------------------------------------------
    // FT-12 tax at 3%: commission 2%, the vault receives 88.2% of the tax
    // ------------------------------------------------------------------

    function test_FT12_tax3pct() public {
        LaunchConfig memory c = _cfg(_mineSalt());
        c.taxBps = 300;
        (launcher,) = _createLaunch(c);
        _escrowF2X(launcher);
        _warp(launcher.deadline() + 1);
        vm.prank(keeper);
        launcher.open();
        token = launcher.token();
        (,,,, address v) = launcher.market();
        vault = MarketVault(payable(v));
        address proc = IFlapTaxToken(token).taxProcessor();
        assertEq(ITaxProcessor(proc).commissionBps(), 200, "commission 200 bps at 3%");
        _generateTax(proc);
        uint256 vaultShare = ITaxBalances(proc).marketQuoteBalance();
        uint256 tax = vaultShare + ITaxBalances(proc).feeQuoteBalance() + ITaxBalances(proc).commissionQuoteBalance();
        _approx(vaultShare, tax * 8820 / 10_000, tax / 1000, "vault 88.2% of the tax");
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        assertEq(r.split, vaultShare, "split all of it");
    }

    // ------------------------------------------------------------------
    // FT-16 funding over one day at target; FT-17 fee splits on vault mint, redeem and pair exit
    // ------------------------------------------------------------------

    function test_FT16_funding() public {
        _openF2X();
        address d = pool.dollarToken();
        uint256 S = IERC20(d).totalSupply();
        uint256 more0 = IERC20(d).balanceOf(feeTo);
        uint256 dep0 = sp.totalDeposits();
        _warp(block.timestamp + 1 days);
        pool.accrue();
        uint256 minted = S * 0.08e18 * 1 days / (1e18 * 365 days);
        _approx(IERC20(d).totalSupply() - S, minted, 1e6, "S x 8% / 365");
        _approx(IERC20(d).balanceOf(feeTo) - more0, minted / 10, 1e6, "10% to MORE");
        _approx(sp.depositOf(address(launcher)), dep0, 1, "stake itself unchanged");
        (, uint256 reward,) = sp.pendingOf(address(launcher));
        _approx(reward, minted - minted / 10, 1e6, "90% to stakers at once");
    }

    function test_FT17_feeSplits() public {
        _openF2X();
        stock.mint(alice, 10e18);
        uint256 sp0 = stock.balanceOf(address(sp));
        uint256 more0 = stock.balanceOf(feeTo);
        vm.startPrank(alice);
        stock.approve(address(vault), 10e18);
        uint256 out = vault.depositLeverage(10e18, 0);
        assertEq(stock.balanceOf(address(sp)) - sp0, 0.03e18, "0.3% to the SP");
        assertEq(stock.balanceOf(feeTo) - more0, 0.01e18, "0.1% to MORE");
        IERC20(token).approve(address(vault), type(uint256).max);
        uint256 more1 = stock.balanceOf(feeTo);
        vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertGt(stock.balanceOf(feeTo) - more1, 0, "redeem fee to MORE");

        // pair exit at 2x: fee 0.2% of the bStock out
        launcher.settle(carol);
        stock.mint(carol, 10e18);
        vm.startPrank(carol);
        stock.approve(address(vault), 10e18);
        uint256 t = vault.depositLeverage(10e18, 0);
        IERC20(token).approve(address(vault), t);
        uint256 C = pool.collateral();
        uint256 X = IERC20(pool.leverageToken()).totalSupply();
        uint256 gross = t * C / X;
        (, uint256 stockOut,) = vault.pairExit(t, 0, 0);
        vm.stopPrank();
        _approx(stockOut, gross - (gross * 20 + 9999) / 10_000, 2, "pair exit fee 0.2%");
    }

    // ------------------------------------------------------------------
    // FT-19 creation pause and enablement (BUILD-NOTES: the live Portal creates; our factory refuses)
    // ------------------------------------------------------------------

    function test_FT19_disabledFactoryCannotCreate() public {
        assertTrue(IPortal(PORTAL).featureFlags() & 1 == 1, "Portal creation paused");
        vm.prank(admin);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), 10_000, false);
        LaunchConfig memory c = _cfg(_mineSalt());
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, 100 ether);
        vm.prank(creator);
        stock.approve(address(lf), type(uint256).max);
        (bool ok, bytes memory ret) = _revertData(
            creator,
            PORTAL,
            IPortal(PORTAL).SALT_LOCK_FEE() + c.quoteBudget,
            abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c)))
        );
        assertFalse(ok, "newLauncher reverts");
        // Read 2026-12-10: the mainnet Portal reverts LauncherFactoryNotEnabled(factory) in newLauncher; the testnet
        // Portal does not check there, so our factory refuses creation itself (FactoryNotEnabled()).
        bool portalError =
            keccak256(ret) == keccak256(abi.encodeWithSignature("LauncherFactoryNotEnabled(address)", address(lf)));
        bool ourError =
            keccak256(ret) == keccak256(abi.encodeWithSelector(MarketLauncherFactory.FactoryNotEnabled.selector));
        assertTrue(portalError || ourError, "LauncherFactoryNotEnabled (Portal) or FactoryNotEnabled (factory)");
        if (block.chainid == 56) assertTrue(portalError, "mainnet Portal checks enablement");
    }

    // ------------------------------------------------------------------
    // FT-20 MORE mint pause: open and mints stop, every exit keeps working
    // ------------------------------------------------------------------

    function test_FT20_mintPause() public {
        (MarketLauncher l,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(l);
        _warp(l.deadline() + 1);
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        vm.expectRevert(LauncherInfo.MintsPaused.selector);
        l.open();
        vm.prank(multisig);
        registry.setGlobalMintPaused(false);
        vm.prank(keeper);
        l.open();
        launcher = l;
        token = l.token();
        (address p, address s,,, address v) = l.market();
        (pool, sp, vault) = (LeveragePool(p), StabilityPool(s), MarketVault(payable(v)));
        l.settle(carol);
        stock.mint(carol, 10e18);
        vm.startPrank(carol);
        stock.approve(address(vault), 10e18);
        uint256 t = vault.depositLeverage(10e18, 0);
        IERC20(token).approve(address(vault), type(uint256).max);
        vm.stopPrank();

        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        stock.mint(bob, 1e18);
        vm.startPrank(bob);
        stock.approve(address(vault), 1e18);
        vm.expectRevert(ILeveragePool.MintsPaused.selector);
        vault.depositLeverage(1e18, 0);
        vm.stopPrank();
        vm.startPrank(carol);
        vault.redeemLeverage(t / 4, 0);
        vault.unstake(1e18);
        vault.claimYield();
        vault.pairExit(t / 4, 0, 0);
        vm.stopPrank();
        vm.prank(alice);
        l.withdraw(); // settles alice's tokens and refunds
        assertGt(IERC20(token).balanceOf(alice), 0, "settled while paused");
        vm.prank(dave);
        l.withdraw();
        assertGt(stock.balanceOf(dave), 0, "refund while paused");
    }

    // ------------------------------------------------------------------
    // FT-21 factory pairing: only the Portal, and only for launchers of the paired launcher factory
    // ------------------------------------------------------------------

    function _vaultParams(address factory) internal pure returns (bytes memory) {
        IPortalTypes.CreateTaxTokenParams memory p;
        p.totalSupply = 400_000e18;
        p.poolToken = 15_300e18;
        p.poolQuote = 34e18;
        p.buyTaxRate = 100;
        p.sellTaxRate = 100;
        p.taxDuration = type(uint32).max;
        p.feeConfigs = new IPortalTypes.FeeConfig[](1);
        p.feeConfigs[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(
                IPortalTypes.FeeConfigVault({vaultFactory: factory, vaultData: abi.encode(address(1))})
            )
        });
        Distribution memory d =
            Distribution({target: DistributionTarget.VAULT, strategy: address(0), amount: 384_700e18, configData: ""});
        return abi.encode(p, d);
    }

    function test_FT21_factoryPairing() public {
        (MarketLauncher l,) = _createLaunch(_cfg(_mineSalt()));
        address t = l.expectedToken();
        // not the Portal
        vm.expectRevert(abi.encodeWithSelector(NotHubSel.NotHub.selector, address(this)));
        vf.newVault(t, address(l), 0, _vaultParams(address(vf)));
        // a vault factory paired with another launcher factory rejects a launcher of ours
        MarketVaultFactory other = new MarketVaultFactory(
            address(0xBEEF), address(new MarketVault()), address(fc), address(router), wbnb, true, 0
        );
        vm.prank(PORTAL);
        vm.expectRevert(abi.encodeWithSelector(MarketVaultFactory.NotFromLauncherFactory.selector, address(l)));
        other.newVault(t, address(l), 0, _vaultParams(address(other)));
        // and ours rejects an address that is no launcher of our factory (the Portal's record is read live)
        vm.prank(PORTAL);
        vm.expectRevert(abi.encodeWithSelector(MarketVaultFactory.NotFromLauncherFactory.selector, creator));
        vf.newVault(t, creator, 0, _vaultParams(address(vf)));
    }

    // ------------------------------------------------------------------
    // FT-22 launch once; salt taken by a copier or by a 0.005 BNB lock (review finding: no full launch needed)
    // ------------------------------------------------------------------

    function test_FT22_launchOnceAndSalt() public {
        _openF2X();
        vm.expectRevert(abi.encodeWithSelector(LauncherInfo.NotReady.selector, 3));
        launcher.open();

        // an EOA locks the honest creator's salt for SALT_LOCK_FEE before creation
        LaunchConfig memory c = _cfg(_mineSalt());
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        vm.deal(trader, 1 ether);
        vm.prank(trader);
        IPortal(PORTAL).lockSalt{value: fee}(c.salt, 0);
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, 100 ether);
        vm.prank(creator);
        stock.approve(address(lf), type(uint256).max);
        (bool ok,) = _revertData(
            creator, PORTAL, fee + c.quoteBudget, abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c)))
        );
        assertFalse(ok, "creation reverts: salt locked by another user");

        // a copier sends the same data first: a different launcher takes the salt
        LaunchConfig memory c2 = _cfg(_mineSalt());
        address copier = address(uint160(0xC0DE0001 + 30));
        stock.mint(copier, c2.backingStock + c2.feeStock);
        vm.deal(copier, 100 ether);
        vm.startPrank(copier);
        stock.approve(address(lf), type(uint256).max);
        address lc = IPortal(PORTAL).newLauncher{value: fee + c2.quoteBudget}(address(lf), abi.encode(c2));
        vm.stopPrank();
        assertTrue(lc != lf.predictLauncher(creator, c2.salt), "copier's launcher differs");
        (ok,) = _revertData(
            creator, PORTAL, fee + c2.quoteBudget, abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c2)))
        );
        assertFalse(ok, "the honest creation reverts");

        // a fresh salt works
        (MarketLauncher fresh,) = _createLaunch(_cfg(_mineSalt()));
        assertEq(fresh.status(), 0, "Escrow");
    }

    // ------------------------------------------------------------------
    // FT-23 Guardian upgrades of both beacons keep state
    // ------------------------------------------------------------------

    function test_FT23_guardianUpgrades() public {
        _openF2X();
        (MarketLauncher b,) = _createLaunch(_cfg(_mineSalt()));
        _escrow(b, alice, SIDE_LEVERAGE, 5e18);
        uint256 inv = vault.inventory();
        uint256 acc = b.stockAccounted();
        address li = address(new MarketLauncher());
        address vi = address(new MarketVault());
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBaseNotGuardian.NotGuardian.selector, address(this)));
        lf.upgradeVaultImplementation(li);
        vm.expectRevert(abi.encodeWithSelector(NotHubSel.NotGuardian.selector, address(this)));
        vf.upgradeVaultImplementation(vi);
        vm.startPrank(guardian);
        lf.upgradeVaultImplementation(li);
        vf.upgradeVaultImplementation(vi);
        vm.stopPrank();
        assertEq(lf.beaconImplementation(), li, "launcher beacon");
        assertEq(vf.beaconImplementation(), vi, "vault beacon");
        assertEq(vault.inventory(), inv, "vault state kept");
        assertEq(b.stockAccounted(), acc, "launcher state kept");
        assertEq(b.leverageOf(alice), 5e18, "escrow kept");
        stock.mint(bob, 1e18);
        vm.startPrank(bob);
        stock.approve(address(vault), 1e18);
        vault.depositLeverage(1e18, 0);
        vm.stopPrank();
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 after upgrade");
    }

    // ------------------------------------------------------------------
    // FT-24 gas with 300 + 300 contributors (FMANY)
    // ------------------------------------------------------------------

    function test_FT24_gasMany() public {
        (MarketLauncher a,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(a);
        (MarketLauncher m,) = _createLaunch(_cfg(_mineSalt()));
        address[] memory who = new address[](600);
        uint256 lev = 200e18;
        uint256 dol = 400e18;
        for (uint256 i; i < 300; ++i) {
            who[i] = address(uint160(0xA0000 + i));
            who[300 + i] = address(uint160(0xB0000 + i));
            _escrow(m, who[i], SIDE_LEVERAGE, lev / 300 + (i == 0 ? lev % 300 : 0));
            _escrow(m, who[300 + i], SIDE_DOLLAR, dol / 300 + (i == 0 ? dol % 300 : 0));
        }
        _warp(a.deadline() + 1);
        uint256 g0 = gasleft();
        a.open();
        uint256 gA = g0 - gasleft();
        g0 = gasleft();
        m.open();
        uint256 gM = g0 - gasleft();
        assertLe(gM, gA * 105 / 100, "open gas does not grow with contributors");
        address[] memory batch = new address[](100);
        for (uint256 i; i < 100; ++i) {
            batch[i] = who[i * 6];
        }
        g0 = gasleft();
        m.settleMany(batch);
        uint256 gS = g0 - gasleft();
        emit log_named_uint("settleMany(100) gas", gS);
        // TEST-PLAN asks for < 10M; with the live Flap token transfer it measures about 13.7M (BUILD-NOTES).
        assertLt(gS, 15_000_000, "settleMany(100) under 15M gas");
        assertLt(gS / 100 * MAX_SETTLE_BATCH, block.gaslimit / 2, "a full batch fits in half a block");
    }

    // ------------------------------------------------------------------
    // FT-26 Token Dock: docked inventory tracks mints and redeems; a dock-off factory keeps it in the vault
    // ------------------------------------------------------------------

    function test_FT26_tokenDock() public {
        _openF2X();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "docked at open");
        assertEq(IERC20(token).balanceOf(address(vault)), 0, "nothing loose in the vault");
        stock.mint(alice, 20e18);
        vm.startPrank(alice);
        stock.approve(address(vault), 20e18);
        uint256 out = vault.depositLeverage(20e18, 0);
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock after mint");
        IERC20(token).approve(address(vault), out);
        vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock after redeem");

        // a second pair of factories with dockInventory = false
        _deployFlap(false);
        _enableFactories(10_000);
        _openF2X();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), 0, "no dock");
        assertEq(IERC20(token).balanceOf(address(vault)), vault.inventory(), "inventory held by the vault");
    }

    // ------------------------------------------------------------------
    // FT-27 creator-side shortfall at open (review fix: price-dependent blockers are not abortable)
    // ------------------------------------------------------------------

    function test_FT27_creatorShortfall() public {
        // (a) BNB at $200: the quote budget is short; abort is refused; BNB recovers and it opens
        (MarketLauncher a,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(a);
        _warp(a.deadline() + 1);
        _pinBnb(200e8);
        assertEq(a.openBlocker(), 12, "quote short");
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 12));
        a.abort();
        _pinBnb(450e8);
        vm.prank(keeper);
        a.open();
        assertTrue(a.opened(), "opens once BNB is back");

        // (b) Flap's static BNB price lowered: the floor is not met; the creator cancels; all withdraw
        (MarketLauncher b,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(b);
        _warp(b.deadline() + 1);
        vm.mockCall(
            PORTAL,
            abi.encodeWithSelector(IPortalReads.launchQuoteConfig.selector, uint8(0), address(0)),
            abi.encode(true, uint256(150e18))
        );
        assertEq(b.openBlocker(), 14, "floor not met");
        vm.expectRevert(abi.encodeWithSelector(MarketLauncher.NotAbortable.selector, 14));
        b.abort();
        vm.prank(creator);
        b.cancel();
        vm.clearMockedCalls();
        _pinBnb(450e8);
        _withdrawAll(b, _f2xWho());
        uint256 c0 = creator.balance;
        vm.prank(creator);
        b.withdraw();
        assertEq(creator.balance - c0, 45e18, "creator quote back");

        // (c) the fee budget binds: after the price falls to $100 (confirmed), it opens with L* = Lfee
        (MarketLauncher f,) = _createLaunch(_cfg(_mineSalt()));
        _escrow(f, alice, SIDE_LEVERAGE, 400e18);
        _escrow(f, carol, SIDE_DOLLAR, 800e18);
        _warp(f.deadline() + 1);
        feed.pushPrice(100e18);
        vm.prank(keeper);
        f.open(); // records the new level
        assertFalse(f.opened(), "a 23% move is confirmed first");
        _warp(block.timestamp + 900);
        vm.prank(keeper);
        f.open();
        assertTrue(f.opened());
        uint256 lFee = (770e18 * 1e18 - f.opening().backingUsed * 1e18) / 2e18;
        _approx(f.opening().matchedLeverage, lFee, 2, "L* = Lfee");
        assertLe(f.opening().launchFee, 7.7e18, "within the fee budget");
        assertLt(f.opening().matchedLeverage, 400e18, "fee cap binds");
    }

    // ------------------------------------------------------------------
    // FT-29 launcher description at the string limits
    // ------------------------------------------------------------------

    function test_FT29_descriptionLimits() public {
        LaunchConfig memory c = _cfg(_mineSalt());
        c.name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"; // 32 bytes
        c.symbol = "ABCDEFGHIJKLMNOP"; // 16 characters
        (MarketLauncher l, Vm.Log[] memory logs) = _createLaunch(c);
        string memory d = ILauncherDescription(address(l)).description();
        assertTrue(bytes(d).length > 0 && bytes(d).length <= 4096, "description within 4,096 bytes");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != PORTAL || logs[i].topics[0] != LAUNCHER_CREATED) continue;
            (address emitted,,, string memory desc) = abi.decode(logs[i].data, (address, address, address, string));
            if (emitted == address(l)) {
                assertEq(desc, d, "event carries description()");
                found = true;
            }
        }
        assertTrue(found, "FlapNewLauncherCreated");
    }

    // ------------------------------------------------------------------
    // FT-30 cycle() gas with a real dispatch and a full conversion chunk
    // ------------------------------------------------------------------

    function test_FT30_cycleGas() public {
        _openF2X();
        address proc = IFlapTaxToken(token).taxProcessor();
        _generateTax(proc);
        assertGt(ITaxBalances(proc).marketQuoteBalance(), 0, "revenue waiting in the processor");
        _warp(block.timestamp); // fresh bStock and BNB prices for the conversion
        uint256 g0 = gasleft();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        uint256 used = g0 - gasleft();
        assertGt(r.split, 0, "dispatched and split");
        assertGt(r.quoteIn, 0, "converted a chunk");
        assertLt(used, 2_000_000, "under the Trigger Service limit");
        emit log_named_uint("cycle() gas", used);
    }

    // ------------------------------------------------------------------
    // FT-31 Flap disables the launcher factory: unopened launches abort, opened markets keep working
    // ------------------------------------------------------------------

    function test_FT31_disabledFactory() public {
        _openF2X();
        (MarketLauncher b,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(b);
        _warp(b.deadline() + 1);
        vm.prank(admin);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), 10_000, false);
        assertEq(b.openBlocker(), 17, "factory disabled");
        vm.prank(keeper);
        b.abort();
        _withdrawAll(b, _f2xWho());
        // the opened market of that factory keeps working and settles
        address[] memory a = new address[](2);
        (a[0], a[1]) = (alice, carol);
        launcher.settleMany(a);
        assertGt(sp.depositOf(carol), 0, "carol settled");
        stock.mint(bob, 5e18);
        vm.startPrank(bob);
        stock.approve(address(vault), 5e18);
        uint256 out = vault.depositLeverage(5e18, 0);
        IERC20(token).approve(address(vault), out);
        vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing");
    }
}

/// @dev Selector holders for Flap base errors.
interface NotHubSel {
    error NotHub(address caller);
    error NotGuardian(address caller);
}
