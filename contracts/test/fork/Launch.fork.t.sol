// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./LaunchForkBase.sol";
import {ITokenDock} from "../../src/flap/ILaunchVaultSpec.sol";
import {ILauncherDescription} from "../../src/flap/ILauncher.sol";
import {IPortalReads, LaunchAllocationView} from "../../src/launch/interfaces/IPortalReads.sol";
import {IFlapTaxToken} from "../../src/launch/interfaces/IFlapTaxToken.sol";
import {ITaxProcessor} from "../../src/launch/interfaces/ITaxProcessor.sol";
import {CycleReport} from "../../src/launch/interfaces/IMarketVault.sol";

interface IV2Pair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

interface IV2RouterLike {
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface ITaxBalances {
    function feeQuoteBalance() external view returns (uint256);
    function marketQuoteBalance() external view returns (uint256);
    function commissionQuoteBalance() external view returns (uint256);
}

/// @notice Fork scenarios against the live Flap Portal (TEST-PLAN FT-01, FT-05, FT-07, FT-09, FT-10, FT-11, FT-18,
///         FT-25); the remaining scenarios are in `LaunchMore.fork.t.sol`.
abstract contract LaunchForkTest is LaunchForkBase {
    bytes32 internal constant LAUNCHER_CREATED = keccak256("FlapNewLauncherCreated(address,address,address,string)");
    bytes32 internal constant LAUNCHED = keccak256("FlapDirectLaunched(address,uint8,address,bytes32,bytes)");
    bytes32 internal constant SPLIT = keccak256("RevenueSplit(uint256,uint256,uint256,uint256)");

    MarketLauncher internal launcher;
    MarketVault internal vault;
    LeveragePool internal pool;
    StabilityPool internal sp;
    address internal token;

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _cfg(bytes32 salt) internal view returns (LaunchConfig memory c) {
        c = LaunchConfig({
            stock: address(stock),
            tier: Tier.X2,
            name: "NVIDIA 2x",
            symbol: "NVDA2X",
            meta: "bafkreimorenvda2x",
            salt: salt,
            quoteToken: address(0),
            quoteBudget: 45e18,
            backingStock: 154e18,
            feeStock: 7.7e18,
            capacityUsd: 100_000e18,
            initialNav: 1e18,
            taxBps: 100,
            window: 3 days
        });
    }

    function _createLaunch(LaunchConfig memory c) internal returns (MarketLauncher l, Vm.Log[] memory logs) {
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, fee + c.quoteBudget + 1 ether);
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        vm.recordLogs();
        l = MarketLauncher(payable(IPortal(PORTAL).newLauncher{value: fee + c.quoteBudget}(address(lf), abi.encode(c))));
        logs = vm.getRecordedLogs();
        vm.stopPrank();
    }

    function _escrow(MarketLauncher l, address who, uint8 side, uint256 amount) internal {
        stock.mint(who, amount);
        vm.startPrank(who);
        stock.approve(address(lf), amount);
        lf.escrow(address(l), side, amount);
        vm.stopPrank();
    }

    function _escrowF2X(MarketLauncher l) internal {
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _escrow(l, carol, SIDE_DOLLAR, 240e18);
        _escrow(l, dave, SIDE_DOLLAR, 160e18);
    }

    function _openF2X() internal returns (Vm.Log[] memory openLogs) {
        (launcher,) = _createLaunch(_cfg(_mineSalt()));
        _escrowF2X(launcher);
        _warp(launcher.deadline() + 1);
        assertEq(launcher.openBlocker(), 0, "open blocker");
        vm.recordLogs();
        vm.prank(keeper);
        launcher.open();
        openLogs = vm.getRecordedLogs();
        (address p, address s,,, address v) = launcher.market();
        pool = LeveragePool(p);
        sp = StabilityPool(s);
        vault = MarketVault(payable(v));
        token = launcher.token();
    }

    function _contains(string memory h, string memory n) internal pure returns (bool) {
        bytes memory hb = bytes(h);
        bytes memory nb = bytes(n);
        if (nb.length == 0 || nb.length > hb.length) return false;
        for (uint256 i; i <= hb.length - nb.length; ++i) {
            bool ok = true;
            for (uint256 j; j < nb.length; ++j) {
                if (hb[i + j] != nb[j]) {
                    ok = false;
                    break;
                }
            }
            if (ok) return true;
        }
        return false;
    }

    function _approx(uint256 a, uint256 b, uint256 tol, string memory err) internal pure {
        uint256 d = a > b ? a - b : b - a;
        require(d <= tol, err);
    }

    function _xSupply() internal view returns (uint256) {
        return IERC20(pool.leverageToken()).totalSupply();
    }

    // ------------------------------------------------------------------
    // FT-01 full two-sided launch, 2x, native BNB (F2X)
    // ------------------------------------------------------------------

    function test_FT01_fullLaunch2x() public {
        bytes32 salt = _mineSalt();
        LaunchConfig memory c = _cfg(salt);
        (MarketLauncher l, Vm.Log[] memory createLogs) = _createLaunch(c);
        launcher = l;
        _ft01CheckCreation(l, createLogs, salt, c.quoteBudget);

        _escrowF2X(l);
        _warp(l.deadline() + 1);
        assertEq(l.status(), 2, "Ready");
        assertEq(l.openBlocker(), 0, "openBlocker");
        address expected = l.expectedToken();
        vm.recordLogs();
        vm.prank(keeper);
        l.open();
        uint256 launchTime = block.timestamp;
        Vm.Log[] memory openLogs = vm.getRecordedLogs();
        (address p, address s,,, address v) = l.market();
        pool = LeveragePool(p);
        sp = StabilityPool(s);
        vault = MarketVault(payable(v));
        token = l.token();
        assertEq(token, expected, "token = expectedToken");
        assertEq(
            IFlapTaxToken(token).taxExpirationTime(), launchTime + type(uint32).max, "taxExpirationTime = permanent"
        );
        _ft01CheckLaunch(openLogs);
        _ft01CheckNumbers(l);
        _ft01Settle(l);
    }

    function _ft01CheckCreation(MarketLauncher l, Vm.Log[] memory createLogs, bytes32 salt, uint256 quoteBudget)
        internal
        view
    {
        assertEq(IPortal(PORTAL).getLauncher(address(l)).launcherFactory, address(lf), "recorded factory");
        string memory d = ILauncherDescription(address(l)).description();
        assertTrue(bytes(d).length > 0 && bytes(d).length <= 4096, "description size");
        bool found;
        for (uint256 i; i < createLogs.length; ++i) {
            if (createLogs[i].emitter != PORTAL || createLogs[i].topics[0] != LAUNCHER_CREATED) continue;
            (address emitted,,, string memory desc) =
                abi.decode(createLogs[i].data, (address, address, address, string));
            if (emitted == address(l)) {
                assertEq(desc, d, "event carries description()");
                found = true;
            }
        }
        assertTrue(found, "FlapNewLauncherCreated");
        (address locker,,) = IPortalReads(PORTAL).getSaltLock(salt);
        assertEq(locker, address(l), "salt locked by the launcher");
        assertEq(address(l).balance, quoteBudget, "quote budget held; lock fee spent");
        assertEq(IPortal(PORTAL).SALT_LOCK_FEE(), 0.005 ether, "live SALT_LOCK_FEE");
    }

    function _ft01CheckLaunch(Vm.Log[] memory openLogs) internal view {
        assertEq(uint256(uint160(token)) & 0xffff, 0x7777, "vanity 7777");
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
    }

    function _ft01CheckNumbers(MarketLauncher l) internal view {
        Opening memory o = l.opening();
        assertEq(o.backingUsed, 117_692_307_692_307_692_308, "backingUsed");
        assertEq(o.matchedLeverage, 200e18, "L*");
        _approx(o.matchedDollar, 317.692307692307692308e18, 1, "Dm");
        _approx(o.userX, 26_000e18, 1e3, "userX");
        _approx(vault.inventory(), 358_700e18, 1e3, "inventory");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing");
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "inventory docked");
        assertEq(IERC20(token).totalSupply(), 400_000e18, "token supply");
        assertEq(pool.state().leverage, 2e18, "L = 2.0");
        assertEq(pool.state().backing, 2e18, "CR = 2.0");
        assertEq(l.pots().creatorQuoteRefund, 11e18, "11 BNB back");
    }

    function _ft01Settle(MarketLauncher l) internal {
        address[] memory a = new address[](4);
        (a[0], a[1], a[2], a[3]) = (alice, bob, carol, dave);
        vm.prank(keeper);
        l.settleMany(a);
        _approx(IERC20(token).balanceOf(alice), 15_600e18, 1e3, "alice NVDA2X");
        _approx(IERC20(token).balanceOf(bob), 10_400e18, 1e3, "bob NVDA2X");
        _approx(sp.depositOf(carol), 24_780e18, 1e6, "carol stake");
        _approx(sp.depositOf(dave), 16_520e18, 1e6, "dave stake");
        assertEq(sp.depositOf(address(l)), 0, "launcher position empty");
        uint256 before = creator.balance;
        vm.prank(creator);
        l.withdraw();
        assertEq(creator.balance - before, 11e18, "creator BNB refund");
        vm.prank(carol);
        l.withdraw();
        _approx(stock.balanceOf(carol), 49.384615384615384615e18, 2, "carol dollar refund");
    }

    // ------------------------------------------------------------------
    // FT-05 pool price parity at open
    // ------------------------------------------------------------------

    function test_FT05_poolPriceAtNav() public {
        _openF2X();
        address pair = IFlapTaxToken(token).mainPool();
        (uint112 r0, uint112 r1,) = IV2Pair(pair).getReserves();
        (uint256 rToken, uint256 rQuote) = IV2Pair(pair).token0() == token ? (r0, r1) : (r1, r0);
        // price in USD per market token = quote reserve x BNB price / token reserve
        uint256 priceUsd = rQuote * 450e18 / rToken;
        uint256 nav = pool.state().nav;
        assertEq(nav, 1e18, "NAV0 $1");
        _approx(priceUsd, nav, nav / 1e12, "pool price = NAV within 1e-12");
        assertEq(rToken, 15_300e18, "pool tokens");
        assertEq(rQuote, 34e18, "pool BNB");
    }

    // ------------------------------------------------------------------
    // FT-09 / FT-10 vault mint and redeem keep 1:1 backing; vault transfers are untaxed
    // ------------------------------------------------------------------

    function test_FT09_vaultDepositRedeem() public {
        _openF2X();
        address[] memory a = new address[](2);
        (a[0], a[1]) = (alice, bob);
        launcher.settleMany(a);

        stock.mint(alice, 10e18);
        vm.startPrank(alice);
        stock.approve(address(vault), 10e18);
        uint256 bal0 = IERC20(token).balanceOf(alice);
        uint256 out = vault.depositLeverage(10e18, 0);
        vm.stopPrank();
        _approx(out, 1294.8e18, 1e6, "10 bStock -> 1,294.80 NVDA2X");
        assertEq(IERC20(token).balanceOf(alice) - bal0, out, "vault transfer untaxed");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 after mint");
        assertEq(IERC20(pool.leverageToken()).balanceOf(address(vault)), _xSupply(), "vault holds all xSTOCK");

        vm.startPrank(alice);
        IERC20(token).approve(address(vault), out);
        uint256 s0 = stock.balanceOf(alice);
        uint256 got = vault.redeemLeverage(out, 0);
        vm.stopPrank();
        assertEq(stock.balanceOf(alice) - s0, got, "bStock paid");
        assertGt(got, 9.9e18, "fees about 0.8% round trip");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 after redeem");
        assertEq(ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)), vault.inventory(), "dock = inventory");
    }

    /// @dev I-01, I-02, I-03 with the real token and Token Dock.
    function _checkInvariants(string memory where) internal view {
        uint256 x = _xSupply();
        assertEq(vault.inventory() + x, 400_000e18, string.concat("I-01 1:1 backing ", where));
        assertEq(IERC20(pool.leverageToken()).balanceOf(address(vault)), x, string.concat("I-01 xSTOCK ", where));
        assertEq(IERC20(token).totalSupply(), 400_000e18, string.concat("I-02 supply ", where));
        assertGe(
            IERC20(token).balanceOf(address(vault)) + ITokenDock(DOCK_ROUTER).balanceOf(token, address(vault)),
            vault.inventory(),
            string.concat("I-03 held >= inventory ", where)
        );
    }

    /// @dev TEST-PLAN FT-09: 20 random steps of vault mints and redeems, sUSD deposits, pool buys and sells and
    ///      pair exits (deterministic seed); I-01..I-03 after every step.
    function test_FT09_randomSteps() public {
        _openF2X();
        address[] memory a = new address[](4);
        (a[0], a[1], a[2], a[3]) = (alice, bob, carol, dave);
        launcher.settleMany(a);
        address[2] memory users = [alice, carol];
        for (uint256 i; i < 2; ++i) {
            stock.mint(users[i], 500e18);
            vm.startPrank(users[i]);
            stock.approve(address(vault), type(uint256).max);
            IERC20(token).approve(address(vault), type(uint256).max);
            vm.stopPrank();
        }
        vm.deal(trader, 100 ether);
        _checkInvariants("at open");
        uint256[6] memory done;
        for (uint256 i; i < 20; ++i) {
            uint256 r = uint256(keccak256(abi.encode("FT-09", i)));
            uint256 kind = r % 6;
            uint256 amt = 1e18 + (r >> 8) % 4e18;
            _ft09Step(kind, amt, r);
            ++done[kind];
            _checkInvariants(vm.toString(i));
        }
        for (uint256 k; k < 6; ++k) {
            assertGt(done[k], 0, "every step kind ran");
        }
    }

    /// @dev bStock (at most `amt`) a mint of one side can take while L stays inside [1.9, 2.05], well within
    ///      the mint gates (buy line 1.85, sell line 2.1); 0 if none.
    function _fit(bool lev, uint256 amt) internal view returns (uint256) {
        PoolState memory s = pool.state();
        uint256 e = uint256(s.equityUsd);
        uint256 v = s.valueUsd;
        uint256 roomUsd;
        if (lev) roomUsd = v * 1e18 > 1.9e18 * e ? (v * 1e18 - 1.9e18 * e) / 0.9e18 : 0;
        else roomUsd = 2.05e18 * e > v * 1e18 ? (2.05e18 * e - v * 1e18) / 1e18 : 0;
        uint256 room = roomUsd * 1e18 / s.price;
        return amt < room ? amt : room;
    }

    /// @dev A mint on the side `lev`, or on the other side when that one has no room.
    function _ft09Mint(address who, bool lev, uint256 amt) internal returns (uint256 t) {
        uint256 a = _fit(lev, amt);
        if (a < 1e15) (lev, a) = (!lev, _fit(!lev, amt));
        vm.prank(who);
        if (lev) t = vault.depositLeverage(a, 0);
        else vault.depositDollar(a, 0);
    }

    function _ft09Step(uint256 kind, uint256 amt, uint256 r) internal {
        if (kind == 0) {
            _ft09Mint(alice, true, amt);
        } else if (kind == 1) {
            uint256 bal = IERC20(token).balanceOf(alice);
            vm.prank(alice);
            vault.redeemLeverage(bal * (10 + (r >> 16) % 30) / 100, 0);
        } else if (kind == 2) {
            _ft09Mint(carol, false, amt);
        } else if (kind == 3) {
            vm.startPrank(trader);
            _buy(amt / 4);
            vm.stopPrank();
        } else if (kind == 4) {
            uint256 tb = IERC20(token).balanceOf(trader);
            vm.startPrank(trader);
            if (tb > 0) _sell(tb * 40 / 100);
            else _buy(amt / 4);
            vm.stopPrank();
        } else {
            _ft09Mint(carol, true, amt);
            uint256 t = IERC20(token).balanceOf(carol) / 4;
            vm.prank(carol);
            if (t > 0) vault.pairExit(t, 0, 0);
        }
    }

    // ------------------------------------------------------------------
    // FT-10 vault mints deliver exactly the computed amount; a pool buy loses exactly 1% to tax
    // ------------------------------------------------------------------

    function test_FT10_vaultUntaxedPoolTaxed() public {
        _openF2X();
        launcher.settle(alice);
        PoolState memory s = pool.state();
        uint256 stockIn = 10e18;
        uint256 net = stockIn - (stockIn * 40 + 9999) / 10_000; // 0.4% mint fee, rounded up
        uint256 vUp = (pool.collateral() * s.price + 1e18 - 1) / 1e18;
        uint256 expected = (net * s.price / 1e18) * _xSupply() / (vUp - s.dollarSupply);
        stock.mint(alice, stockIn);
        vm.startPrank(alice);
        stock.approve(address(vault), stockIn);
        uint256 b0 = IERC20(token).balanceOf(alice);
        uint256 out = vault.depositLeverage(stockIn, 0);
        vm.stopPrank();
        assertEq(out, expected, "the computed amount");
        assertEq(IERC20(token).balanceOf(alice) - b0, expected, "delivered untaxed");

        address pair = IFlapTaxToken(token).mainPool();
        vm.warp(block.timestamp + 601);
        _pinBnb(450e8);
        vm.deal(trader, 10 ether);
        uint256 p0 = IERC20(token).balanceOf(pair);
        uint256 t0 = IERC20(token).balanceOf(trader);
        vm.startPrank(trader);
        _buy(1 ether);
        vm.stopPrank();
        uint256 fromPair = p0 - IERC20(token).balanceOf(pair);
        uint256 got = IERC20(token).balanceOf(trader) - t0;
        assertGt(fromPair, 0);
        _approx(fromPair - got, fromPair / 100, 1, "pool buy taxed exactly 1%");
    }

    // ------------------------------------------------------------------
    // FT-11 tax arrives at the vault and is split 0 / 80 / 20
    // ------------------------------------------------------------------

    function test_FT11_taxSplit() public {
        _openF2X();
        address proc = IFlapTaxToken(token).taxProcessor();
        assertEq(ITaxProcessor(proc).commissionReceiver(), feeTo, "commission to MORE");
        assertEq(ITaxProcessor(proc).commissionBps(), 600, "commission 600 bps at 1% tax");

        _generateTax(proc);
        uint256 vaultShare = ITaxBalances(proc).marketQuoteBalance();
        uint256 feeShare = ITaxBalances(proc).feeQuoteBalance();
        uint256 commShare = ITaxBalances(proc).commissionQuoteBalance();
        assertGt(vaultShare, 0, "vault share accrued");
        uint256 tax = vaultShare + feeShare + commShare;
        // 1% tax: Flap fee 10% of the tax, commission 6% of the remainder (5.4%), vault 84.6%.
        _approx(feeShare, tax / 10, tax / 1000, "Flap fee 10% of tax");
        _approx(commShare, (tax - feeShare) * 600 / 10_000, tax / 1000, "commission 6% of remainder");
        uint256 more0 = feeTo.balance;
        uint256 vb = address(vault).balance;
        vm.recordLogs();
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(r.split, vaultShare, "vault received its slot share (booked by receive on dispatch)");
        assertGe(address(vault).balance + r.quoteIn, vb, "no quote lost");
        _checkSplit(logs, vaultShare);
        assertEq(vault.accounting().totalRevenue, vaultShare, "revenue booked once");
        assertEq(feeTo.balance - more0, commShare, "commission paid to MORE on dispatch");
        // a second cycle books nothing new
        vm.prank(keeper);
        CycleReport memory r2 = vault.cycle();
        assertEq(r2.booked + r2.split, 0, "no double booking");
    }

    function _checkSplit(Vm.Log[] memory logs, uint256 vaultShare) internal view {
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
    }

    function _generateTax(address proc) internal {
        vm.warp(block.timestamp + 601);
        _pinBnb(450e8);
        vm.deal(trader, 1000 ether);
        vm.startPrank(trader);
        _buy(20 ether);
        for (uint256 i; i < 60; ++i) {
            if (ITaxBalances(proc).marketQuoteBalance() > 0) break;
            uint256 amt = IERC20(token).balanceOf(trader) * 30 / 100;
            if (amt == 0) break;
            uint256 b0 = trader.balance;
            _sell(amt);
            uint256 got = trader.balance - b0;
            if (got > 0) _buy(got * 90 / 100);
        }
        vm.stopPrank();
    }

    function _buy(uint256 bnb) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (wbnb, token);
        IV2RouterLike(v2Router).swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnb}(
            0, path, trader, block.timestamp + 600
        );
    }

    function _sell(uint256 amount) internal {
        IERC20(token).approve(v2Router, amount);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (token, wbnb);
        IV2RouterLike(v2Router)
            .swapExactTokensForETHSupportingFeeOnTransferTokens(amount, 0, path, trader, block.timestamp + 600);
    }

    // ------------------------------------------------------------------
    // FT-07 refunds when the window ends unmatched
    // ------------------------------------------------------------------

    function test_FT07_refundUnmatched() public {
        bytes32 salt = _mineSalt();
        LaunchConfig memory c = _cfg(salt);
        (MarketLauncher l,) = _createLaunch(c);
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _warp(l.deadline() + 1);
        assertEq(l.status(), 4, "Failed: no dollar side");
        vm.expectRevert();
        l.open();

        vm.prank(alice);
        l.withdraw();
        assertEq(stock.balanceOf(alice), 120e18, "alice in full");
        vm.prank(bob);
        l.withdraw();
        assertEq(stock.balanceOf(bob), 80e18, "bob in full");
        uint256 b0 = creator.balance;
        uint256 s0 = stock.balanceOf(creator);
        vm.prank(creator);
        l.withdraw();
        assertEq(creator.balance - b0, c.quoteBudget, "creator 45 BNB back");
        assertEq(stock.balanceOf(creator) - s0, c.backingStock + c.feeStock, "creator budgets back");
        assertEq(stock.balanceOf(address(l)), 0, "launcher empty");
        assertEq(address(l).balance, 0, "no BNB left");
        assertEq(l.expectedToken().code.length, 0, "no token for the salt");
        (address locker,, bool used) = IPortalReads(PORTAL).getSaltLock(salt);
        assertEq(locker, address(l), "salt stays locked (fee spent)");
        assertFalse(used, "salt unused");
    }

    // ------------------------------------------------------------------
    // FT-18 whitelist removal: blocks new launches and unopened ones, never the live market
    // ------------------------------------------------------------------

    function test_FT18_whitelistRemoval() public {
        _openF2X();
        address[] memory a = new address[](1);
        a[0] = alice;
        launcher.settleMany(a);
        (MarketLauncher b,) = _createLaunch(_cfg(_mineSalt()));
        _escrow(b, carol, SIDE_LEVERAGE, 100e18);
        _escrow(b, dave, SIDE_DOLLAR, 300e18);
        _warp(b.deadline() + 1);
        assertEq(b.openBlocker(), 0, "B could open");

        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBaseNotGuardian.NotGuardian.selector, address(this)));
        lf.removeStock(address(stock));
        vm.prank(guardian);
        lf.removeStock(address(stock));

        // new launches of the stock revert
        LaunchConfig memory c = _cfg(_mineSalt());
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, fee + c.quoteBudget);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(MarketLauncherFactory.StockNotAllowed.selector, address(stock)));
        IPortal(PORTAL).newLauncher{value: fee + c.quoteBudget}(address(lf), abi.encode(c));

        // B is blocked for good: abort, everyone withdraws at once
        assertEq(b.openBlocker(), 15, "blocker 15");
        vm.prank(keeper);
        b.abort();
        vm.prank(carol);
        b.withdraw();
        vm.prank(dave);
        b.withdraw();
        assertEq(stock.balanceOf(carol), 100e18, "carol back");
        assertEq(stock.balanceOf(dave), 300e18, "dave back");

        // market A keeps working: mint, redeem, pair exit, settle
        stock.mint(alice, 10e18);
        vm.startPrank(alice);
        stock.approve(address(vault), 10e18);
        uint256 out = vault.depositLeverage(10e18, 0);
        IERC20(token).approve(address(vault), type(uint256).max);
        vault.redeemLeverage(out / 2, 0);
        vm.stopPrank();
        launcher.settle(carol);
        assertGt(sp.depositOf(carol), 0, "carol settled");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing holds");
    }

    // ------------------------------------------------------------------
    // FT-25 ERC-20 quote launch (testnet "USD"): exact allowance, value = lock fee only
    // ------------------------------------------------------------------

    function test_FT25_erc20QuoteLaunch() public {
        address q = _usdQuote();
        if (q == address(0)) return;
        LaunchConfig memory c = _cfg(_mineSalt());
        c.quoteToken = q;
        c.quoteBudget = 20_000e18;
        uint256 fee = IPortal(PORTAL).SALT_LOCK_FEE();
        stock.mint(creator, c.backingStock + c.feeStock);
        deal(q, creator, c.quoteBudget);
        vm.deal(creator, fee);
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        IERC20(q).approve(address(lf), c.quoteBudget);
        MarketLauncher l = MarketLauncher(payable(IPortal(PORTAL).newLauncher{value: fee}(address(lf), abi.encode(c))));
        vm.stopPrank();
        assertEq(IERC20(q).balanceOf(address(l)), 20_000e18, "quote budget pulled");
        _escrowF2X(l);
        _warp(l.deadline() + 1);
        assertEq(l.openBlocker(), 0, "opens");
        vm.prank(keeper);
        l.open();
        token = l.token();
        (address p,,,, address v) = l.market();
        pool = LeveragePool(p);
        vault = MarketVault(payable(v));
        assertEq(IERC20(q).allowance(address(l), PORTAL), 0, "Portal allowance consumed and reset");
        LaunchAllocationView memory al = IPortalReads(PORTAL).getLaunchAllocation(token);
        _approx(al.poolToken, 17_666.918237202548393979e18, 1e9, "poolToken");
        assertEq(al.poolQuote, al.poolToken, "pool at $1 NAV");
        assertEq(IERC20(q).balanceOf(address(l)), 20_000e18 - al.poolQuote, "quote refund held");
        assertEq(vault.inventory() + _xSupply(), 400_000e18, "1:1 backing");
        uint256 before = IERC20(q).balanceOf(creator);
        vm.prank(creator);
        l.withdraw();
        assertEq(IERC20(q).balanceOf(creator) - before, 20_000e18 - al.poolQuote, "creator USD refund");
        // ERC-20 revenue: transfer plus a zero-value ping, booked once
        deal(q, address(this), 50e18);
        IERC20(q).transfer(address(vault), 50e18);
        (bool ok,) = address(vault).call("");
        assertTrue(ok);
        (ok,) = address(vault).call("");
        assertTrue(ok);
        assertEq(vault.accounting().unsplitQuote, 50e18, "booked once");
        // conversion route [USD/USDT, bStock] works
        _warp(block.timestamp);
        vm.prank(keeper);
        CycleReport memory r = vault.cycle();
        assertEq(r.split, 50e18, "split once");
        assertEq(r.quoteIn, 50e18, "converted through the ERC-20 route (under the chunk cap)");
        _approx(r.stockOut, uint256(50e18) * 1e18 / 130e18, 1e6, "at the oracle price");
        assertEq(vault.accountedQuote(), IERC20(q).balanceOf(address(vault)), "baseline follows the outflow");
    }
}

/// @dev Selector holder for the Flap base error NotGuardian(address).
interface LauncherFactoryBaseNotGuardian {
    function NotGuardian(address) external;
}
