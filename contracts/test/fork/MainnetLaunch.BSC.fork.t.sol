// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./MainnetLaunchBase.sol";
import {ITokenDock} from "../../src/flap/ILaunchVaultSpec.sol";
import {ILauncherDescription} from "../../src/flap/ILauncher.sol";
import {IPortalTypes} from "../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../src/flap/Distribution.sol";
import {
    IPortalReads,
    LaunchAllocationView,
    GraduationFloorParams,
    GraduationFloorResultV2
} from "../../src/launch/interfaces/IPortalReads.sol";
import {IFlapTaxToken} from "../../src/launch/interfaces/IFlapTaxToken.sol";
import {ITaxProcessor} from "../../src/launch/interfaces/ITaxProcessor.sol";
import {CycleReport} from "../../src/launch/interfaces/IMarketVault.sol";

/// @notice The mainnet runs of the FT scenarios marked "both" in TEST-PLAN §6.2 (FT-01, 05, 06, 09, 10, 11, 25,
///         26, 29, 30) and FM-01, with the real NVDAB, the real Atlas feed (pinned to $130) and the V3 routes.
///         FM-02 is in `MainnetRoutes.BSC.fork.t.sol`.
contract MainnetLaunchBSCForkTest is MainnetLaunchBase {
    // ------------------------------------------------------------------
    // FT-01 full two-sided launch, 2x, native BNB (F2X) with the real NVDAB
    // ------------------------------------------------------------------

    function test_FT01_fullLaunch2x() public {
        bytes32 salt = _mineSalt();
        LaunchConfig memory c = _cfg(salt);
        (MarketLauncher l, Vm.Log[] memory createLogs) = _createLaunch(c);
        launcher = l;
        _checkCreation(l, createLogs);
        (address locker,,) = IPortalReads(PORTAL).getSaltLock(salt);
        assertEq(locker, address(l), "salt locked by the launcher");
        assertEq(address(l).balance, c.quoteBudget, "quote budget held; lock fee spent");
        assertEq(stock.balanceOf(address(l)), c.backingStock + c.feeStock, "real NVDAB budgets pulled");

        _escrowF2X(l);
        _warp(l.deadline() + 1);
        assertEq(l.status(), 2, "Ready");
        address expected = l.expectedToken();
        vm.recordLogs();
        vm.prank(keeper);
        l.open();
        uint256 launchTime = block.timestamp;
        Vm.Log[] memory openLogs = vm.getRecordedLogs();
        (address p, address s,,, address v) = l.market();
        (pool, sp, vault, token) = (LeveragePool(p), StabilityPool(s), MarketVault(payable(v)), l.token());
        assertEq(token, expected, "token = expectedToken");
        assertEq(uint256(uint160(token)) & 0xffff, 0x7777, "vanity 7777");
        assertEq(IFlapTaxToken(token).taxExpirationTime(), launchTime + type(uint32).max, "tax permanent");
        (address gv, address gvf) = IPortal(PORTAL).getLaunchVault(token);
        assertEq(gv, address(vault), "launch vault");
        assertEq(gvf, address(vf), "launch vault factory");
        LaunchAllocationView memory al = IPortalReads(PORTAL).getLaunchAllocation(token);
        assertEq(al.totalSupply, 400_000e18, "alloc supply");
        assertEq(al.poolToken, 15_300e18, "alloc poolToken");
        assertEq(al.poolQuote, 34e18, "alloc poolQuote 34 BNB");
        address shown;
        for (uint256 i; i < openLogs.length; ++i) {
            if (openLogs[i].emitter != PORTAL || openLogs[i].topics[0] != LAUNCHED) continue;
            (address t,, address cr,,) = abi.decode(openLogs[i].data, (address, uint8, address, bytes32, bytes));
            if (t == token) shown = cr;
        }
        assertEq(shown, creator, "FlapDirectLaunched creator");
        _checkF2XNumbers(l);
        _settleF2X(l);
    }

    function _checkCreation(MarketLauncher l, Vm.Log[] memory logs) internal view {
        assertEq(IPortal(PORTAL).getLauncher(address(l)).launcherFactory, address(lf), "recorded factory");
        string memory d = ILauncherDescription(address(l)).description();
        assertTrue(bytes(d).length > 0 && bytes(d).length <= 4096, "description size");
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

    function _checkF2XNumbers(MarketLauncher l) internal view {
        Opening memory o = l.opening();
        assertEq(o.backingUsed, 117_692_307_692_307_692_308, "backingUsed");
        assertEq(o.matchedLeverage, 200e18, "L*");
        _approx(o.matchedDollar, 317.692307692307692308e18, 1, "Dm");
        _approx(o.launchFee, 5.176923076923076923e18, 2, "launch fee");
        _approx(vault.inventory(), 358_700e18, 1e3, "inventory");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing");
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "inventory docked");
        assertEq(pool.state().leverage, 2e18, "L = 2.0");
        assertEq(pool.state().backing, 2e18, "CR = 2.0");
        _approx(pool.collateral(), 635.384615384615384615e18, 1e3, "C 635.38 NVDAB");
        assertEq(stock.balanceOf(address(pool)), pool.collateral(), "real NVDAB in the pool");
        assertEq(l.pots().creatorQuoteRefund, 11e18, "11 BNB back");
    }

    function _settleF2X(MarketLauncher l) internal {
        address[] memory a = new address[](4);
        (a[0], a[1], a[2], a[3]) = (alice, bob, carol, dave);
        vm.prank(keeper);
        l.settleMany(a);
        _approx(IERC20(token).balanceOf(alice), 15_600e18, 1e3, "alice NVDA2X");
        _approx(IERC20(token).balanceOf(bob), 10_400e18, 1e3, "bob NVDA2X");
        _approx(sp.depositOf(carol), 24_780e18, 1e6, "carol stake");
        _approx(sp.depositOf(dave), 16_520e18, 1e6, "dave stake");
        uint256 before = creator.balance;
        vm.prank(creator);
        l.withdraw();
        assertEq(creator.balance - before, 11e18, "creator BNB refund");
        vm.prank(carol);
        l.withdraw();
        _approx(stock.balanceOf(carol), 49.384615384615384615e18, 2, "carol NVDAB dollar refund");
    }

    // ------------------------------------------------------------------
    // FT-05 pool price parity at open
    // ------------------------------------------------------------------

    function test_FT05_poolPriceAtNav() public {
        _openF2X();
        address pair = IFlapTaxToken(token).mainPool();
        (uint112 r0, uint112 r1,) = IMainnetV2Pair(pair).getReserves();
        (uint256 rToken, uint256 rQuote) = IMainnetV2Pair(pair).token0() == token ? (r0, r1) : (r1, r0);
        uint256 nav = pool.state().nav;
        assertEq(nav, 1e18, "NAV0 $1");
        _approx(rQuote * 450e18 / rToken, nav, nav / 1e12, "pool price = NAV within 1e-12");
        assertEq(rToken, 15_300e18, "pool tokens");
        assertEq(rQuote, 34e18, "pool BNB");
    }

    // ------------------------------------------------------------------
    // FT-06 floor and multiplier on the mainnet Portal
    // ------------------------------------------------------------------

    function _gp(uint256 poolQuote, uint256 poolToken) internal view returns (GraduationFloorParams memory) {
        (, uint256 qFlap) = IPortalReads(PORTAL).launchQuoteConfig(0, address(0));
        return GraduationFloorParams(address(0), qFlap, poolQuote, poolToken, 400_000e18, address(vf));
    }

    function test_FT06_floorAndMultiplier() public {
        (bool en, uint256 qFlap) = IPortalReads(PORTAL).launchQuoteConfig(0, address(0));
        assertTrue(en, "native quote enabled");
        emit log_named_uint("Flap static BNB price (WAD)", qFlap);
        assertEq(IPortalReads(PORTAL).graduationFloorV2(_gp(1, 1)).multiplierBps, 10_000, "m = 1");
        GraduationFloorResultV2 memory r = IPortalReads(PORTAL).graduationFloorV2(_gp(34e18, 15_300e18));
        _approx(r.createFloorUsdWad, 19_607.843137254901960785e18, 1e6, "create floor for F2X (Flap BNB $600)");
        assertTrue(r.meetsCreateFloor, "F2X meets the floor");
        vm.prank(admin);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), 1000, true);
        assertEq(IPortalReads(PORTAL).graduationFloorV2(_gp(1, 1)).multiplierBps, 1000, "FM01 m = 0.1");

        _enableFactories(10_000);
        LaunchConfig memory c = _cfg(_mineSalt());
        c.backingStock = 120e18;
        (uint256 need,,,) = lf.minimums(NVDAB, 1, c.capacityUsd, c.initialNav, address(0));
        _give(creator, c.backingStock + c.feeStock);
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

    // ------------------------------------------------------------------
    // FT-09 / FT-10 real NVDAB vault mint and redeem keep 1:1 backing; vault transfers untaxed, pool trades taxed
    // ------------------------------------------------------------------

    function test_FT09_FT10_vaultDepositRedeem() public {
        _openF2X();
        address[] memory a = new address[](2);
        (a[0], a[1]) = (alice, bob);
        launcher.settleMany(a);

        _give(alice, 10e18);
        vm.startPrank(alice);
        stock.approve(address(vault), 10e18);
        uint256 bal0 = IERC20(token).balanceOf(alice);
        uint256 out = vault.depositLeverage(10e18, 0);
        vm.stopPrank();
        _approx(out, 1294.8e18, 1e6, "10 NVDAB -> 1,294.80 NVDA2X");
        assertEq(IERC20(token).balanceOf(alice) - bal0, out, "vault transfer untaxed");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 after mint");

        // a pool buy loses exactly 1% to tax (FT-10)
        _warp(block.timestamp + 601);
        address pair = IFlapTaxToken(token).mainPool();
        (uint112 r0, uint112 r1,) = IMainnetV2Pair(pair).getReserves();
        (uint256 rT, uint256 rQ) = IMainnetV2Pair(pair).token0() == token ? (r0, r1) : (r1, r0);
        uint256 inFee = 1 ether * 9975;
        uint256 gross = inFee * rT / (rQ * 10_000 + inFee);
        vm.deal(trader, 1 ether);
        vm.prank(trader);
        _buy(1 ether);
        _approx(IERC20(token).balanceOf(trader), gross - gross / 100, gross / 1e9, "buy taxed 1%");

        // 20 alternating mints and redeems keep the inventory + xSTOCK = supply invariant
        for (uint256 i; i < 20; ++i) {
            address who = i % 2 == 0 ? alice : bob;
            uint256 amt = (i + 1) * 0.2e18;
            _give(who, amt);
            vm.startPrank(who);
            stock.approve(address(vault), amt);
            uint256 got = vault.depositLeverage(amt, 0);
            IERC20(token).approve(address(vault), got);
            vault.redeemLeverage(got / 2, 0);
            vm.stopPrank();
            assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 every step");
            assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock = inventory");
        }

        vm.startPrank(alice);
        IERC20(token).approve(address(vault), out);
        uint256 s0 = stock.balanceOf(alice);
        uint256 back = vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertEq(stock.balanceOf(alice) - s0, back, "real NVDAB paid");
        assertGt(back, 9.9e18, "fees about 0.8% round trip");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 after redeem");
    }

    // ------------------------------------------------------------------
    // FT-11 tax split (1%): Flap fee, commission to MORE, vault share split 0 / 80 / 20
    // ------------------------------------------------------------------

    function test_FT11_taxSplit() public {
        _openF2X();
        address proc = IFlapTaxToken(token).taxProcessor();
        assertEq(ITaxProcessor(proc).commissionReceiver(), feeTo, "commission to MORE");
        assertEq(ITaxProcessor(proc).commissionBps(), 600, "commission 600 bps at 1% tax");
        _generateTax(proc);
        uint256 vaultShare = IMainnetTaxBalances(proc).marketQuoteBalance();
        uint256 feeShare = IMainnetTaxBalances(proc).feeQuoteBalance();
        uint256 commShare = IMainnetTaxBalances(proc).commissionQuoteBalance();
        assertGt(vaultShare, 0, "vault share accrued");
        uint256 tax = vaultShare + feeShare + commShare;
        _approx(feeShare, tax / 10, tax / 1000, "Flap fee 10% of tax");
        _approx(commShare, (tax - feeShare) * 600 / 10_000, tax / 1000, "commission 6% of remainder");
        uint256 more0 = feeTo.balance;
        vm.recordLogs();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(r.split, vaultShare, "vault received its slot share");
        bool seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(vault) || logs[i].topics[0] != SPLIT) continue;
            (uint256 u, uint256 more, uint256 st, uint256 cu) =
                abi.decode(logs[i].data, (uint256, uint256, uint256, uint256));
            assertEq(u, vaultShare, "split amount");
            assertEq(more, 0, "MORE 0");
            assertEq(cu, vaultShare * 2000 / 10_000, "cushion 20%");
            assertEq(st, vaultShare - cu, "stakers 80%");
            seen = true;
        }
        assertTrue(seen, "RevenueSplit emitted");
        assertEq(vault.accounting().totalRevenue, vaultShare, "revenue booked once");
        assertEq(feeTo.balance - more0, commShare, "commission paid to MORE on dispatch");
        vm.prank(keeper);
        CycleReport memory r2 = vault.cycle();
        assertEq(r2.booked + r2.split, 0, "no double booking");
    }

    // ------------------------------------------------------------------
    // FT-25 USDT quote launch (F2X-USD): value = lock fee only, exact allowance, ERC-20 revenue booked once
    // ------------------------------------------------------------------

    function test_FT25_usdtQuoteLaunch() public {
        (bool en, uint256 px) = IPortalReads(PORTAL).launchQuoteConfig(0, USDT);
        assertTrue(en, "USDT enabled at the Portal");
        assertEq(px, 1e18, "valued at $1");
        LaunchConfig memory c = _cfg(_mineSalt());
        c.quoteToken = USDT;
        c.quoteBudget = 20_000e18;
        (MarketLauncher l,) = _createLaunch(c);
        assertEq(creator.balance, 1 ether, "msg.value = SALT_LOCK_FEE only");
        assertEq(IERC20(USDT).balanceOf(address(l)), 20_000e18, "quote budget pulled");
        _escrowF2X(l);
        _warp(l.deadline() + 1);
        assertEq(l.openBlocker(), 0, "opens");
        vm.prank(keeper);
        l.open();
        token = l.token();
        (address p,,,, address v) = l.market();
        pool = LeveragePool(p);
        vault = MarketVault(payable(v));
        assertEq(IERC20(USDT).allowance(address(l), PORTAL), 0, "Portal allowance consumed and reset");
        LaunchAllocationView memory al = IPortalReads(PORTAL).getLaunchAllocation(token);
        _approx(al.poolToken, 17_666.918237202548393979e18, 1e9, "poolToken");
        assertEq(al.poolQuote, al.poolToken, "pool at $1 NAV");
        emit log_named_uint("F2X-USD backingUsed", l.opening().backingUsed);
        emit log_named_uint("F2X-USD launchFee", l.opening().launchFee);
        _approx(l.opening().backingUsed, 135.899371055404218416e18, 1e9, "backingUsed 135.899371...");
        _approx(l.opening().launchFee, (400e18 + l.opening().backingUsed) / 100, 2, "launch fee 1% of (L*T + bU)");
        assertEq(IERC20(USDT).balanceOf(address(l)), 20_000e18 - al.poolQuote, "quote refund held");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing");
        uint256 before = IERC20(USDT).balanceOf(creator);
        vm.prank(creator);
        l.withdraw();
        assertEq(IERC20(USDT).balanceOf(creator) - before, 20_000e18 - al.poolQuote, "creator USDT refund");
        // ERC-20 revenue: a transfer plus zero-value pings, booked once
        deal(USDT, address(this), 50e18);
        IERC20(USDT).transfer(address(vault), 50e18);
        (bool ok,) = address(vault).call("");
        assertTrue(ok);
        (ok,) = address(vault).call("");
        assertTrue(ok);
        assertEq(vault.accounting().unsplitQuote, 50e18, "booked once");
    }

    // ------------------------------------------------------------------
    // FT-26 Token Dock on mainnet: docked inventory tracks mints and redeems; dock-off keeps it in the vault
    // ------------------------------------------------------------------

    function test_FT26_tokenDock() public {
        _openF2X();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "docked at open");
        assertEq(IERC20(token).balanceOf(address(vault)), 0, "nothing loose in the vault");
        _give(alice, 20e18);
        vm.startPrank(alice);
        stock.approve(address(vault), 20e18);
        uint256 out = vault.depositLeverage(20e18, 0);
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock after mint");
        IERC20(token).approve(address(vault), out);
        vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock after redeem");

        _deployFlap(false);
        _enableFactories(10_000);
        _openF2X();
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), 0, "no dock");
        assertEq(IERC20(token).balanceOf(address(vault)), vault.inventory(), "inventory held by the vault");
    }

    // ------------------------------------------------------------------
    // FT-29 launcher description at the string limits
    // ------------------------------------------------------------------

    function test_FT29_descriptionLimits() public {
        LaunchConfig memory c = _cfg(_mineSalt());
        c.name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345"; // 32 bytes
        c.symbol = "ABCDEFGHIJKLMNOP"; // 16 characters
        (MarketLauncher l, Vm.Log[] memory logs) = _createLaunch(c);
        _checkCreation(l, logs);
    }

    // ------------------------------------------------------------------
    // FT-30 cycle() gas with a real dispatch and a full V3 conversion chunk ([WBNB, USDT, NVDAB])
    // ------------------------------------------------------------------

    function test_FT30_cycleGas() public {
        _openF2X();
        address proc = IFlapTaxToken(token).taxProcessor();
        _generateTax(proc);
        assertGt(IMainnetTaxBalances(proc).marketQuoteBalance(), 0, "revenue waiting in the processor");
        // the conversion's oracle minimum must match the market: pin both feeds to their live answers
        _pinLive();
        uint256 g0 = gasleft();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        uint256 used = g0 - gasleft();
        emit log_named_uint("cycle() gas", used);
        emit log_named_uint("skippedMask", r.skippedMask);
        assertGt(r.split, 0, "dispatched and split");
        assertGt(r.quoteIn, 0, "converted a chunk through the SmartRouter");
        assertGt(r.stockOut, 0, "real NVDAB received");
        assertLt(used, 2_000_000, "under the Trigger Service limit");
    }

    // ------------------------------------------------------------------
    // FM-01 a bStock is not an enabled Portal quote
    // ------------------------------------------------------------------

    function test_FM01_bStockQuoteNotEnabled() public {
        (bool en,) = IPortalReads(PORTAL).launchQuoteConfig(0, NVDAB);
        assertFalse(en, "NVDAB is not an enabled Portal quote");
        assertFalse(fc.isQuoteSupported(NVDAB), "nor a FlapConfig quote");
        // our factory rejects it
        LaunchConfig memory c = _cfg(_mineSalt());
        c.quoteToken = NVDAB;
        c.quoteBudget = 300e18;
        _give(creator, c.backingStock + c.feeStock + c.quoteBudget);
        vm.deal(creator, 1 ether);
        vm.prank(creator);
        stock.approve(address(lf), type(uint256).max);
        (bool ok, bytes memory ret) = _revertData(
            creator,
            PORTAL,
            IPortal(PORTAL).SALT_LOCK_FEE(),
            abi.encodeCall(IPortal.newLauncher, (address(lf), abi.encode(c)))
        );
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(MarketLauncherFactory.QuoteNotAllowed.selector, NVDAB));

        // a direct Portal launch with NVDAB as the quote (creation unpaused) reverts LaunchQuotePairNotEnabled
        vm.prank(admin);
        IPortal(PORTAL).setCreationPaused(false);
        (ok, ret) = _revertData(creator, PORTAL, 0, _directLaunchWithQuote(NVDAB, _mineSalt()));
        assertFalse(ok, "direct launch reverts");
        assertEq(ret, abi.encodeWithSignature("LaunchQuotePairNotEnabled(uint8,address)", uint8(0), NVDAB));
    }

    function _directLaunchWithQuote(address quote, bytes32 salt) internal view returns (bytes memory) {
        IPortalTypes.CreateTaxTokenParams memory p;
        p.name = "Direct NVDAB quote";
        p.symbol = "DNQ";
        p.meta = "bafkreimorenvda2x";
        p.totalSupply = 1_000_000_000e18;
        p.salt = salt;
        p.quoteToken = quote;
        p.poolQuote = 10e18;
        p.poolToken = 1_000_000_000e18;
        p.buyTaxRate = 100;
        p.sellTaxRate = 100;
        p.taxDuration = type(uint32).max;
        p.feeConfigs = new IPortalTypes.FeeConfig[](1);
        p.feeConfigs[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.MARKETING,
            bps: 10_000,
            configData: abi.encode(IPortalTypes.FeeConfigMarket({marketingAddress: creator}))
        });
        Distribution memory d =
            Distribution({target: DistributionTarget.NONE, strategy: address(0), amount: 0, configData: ""});
        IPortalTypes.CreatorBuyParams memory b;
        return abi.encodeCall(IPortal.launchTaxTokenV2, (p, d, b));
    }
}
