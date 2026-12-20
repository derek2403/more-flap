// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {LauncherFactoryBase} from "../../../src/flap/LauncherFactoryBase.sol";
import {LauncherDataSchema} from "../../../src/flap/IVaultSchemas.sol";
import {MockERC20} from "../../utils/MockERC20.sol";

/// @dev The launcher data built from `launcherDataSchema()` field types (tier uint16, window uint256).
struct SchemaConfig {
    address stock;
    uint16 tier;
    string name;
    string symbol;
    string meta;
    bytes32 salt;
    address quoteToken;
    uint256 quoteBudget;
    uint256 backingStock;
    uint256 feeStock;
    uint256 capacityUsd;
    uint256 initialNav;
    uint16 taxBps;
    uint256 window;
}

/// @notice MarketLauncherFactory (TEST-PLAN U-LF01..U-LF13).
contract LauncherFactoryTest is LaunchFixture {
    function _try(LaunchConfig memory c, bytes memory err) internal {
        return _tryData(abi.encode(c), _value(c), err);
    }

    function _tryData(bytes memory data, uint256 value, bytes memory err) internal {
        LaunchConfig memory c = _cfg();
        stock.mint(creator, c.backingStock + c.feeStock + 10e18);
        vm.deal(creator, value);
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        vm.expectRevert(err);
        portal.newLauncher{value: value}(address(lf), data);
        vm.stopPrank();
    }

    function test_ULF01_versionAndImmutables() public view {
        assertEq(lf.factorySpecVersion(), "lf-v1");
        assertEq(lf.supplyMultiple(), 4);
        assertTrue(lf.commissionOn());
        assertEq(lf.upgradeDelay(), 0);
        assertEq(lf.taxDuration(), type(uint32).max);
        assertEq(lf.hub(), HUB);
        assertEq(vf.launcherFactory(), address(lf));
        assertEq(vf.router(), address(router));
    }

    function test_ULF02_onlyHub() public {
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotHub.selector, address(this)));
        lf.newLauncher(creator, abi.encode(_cfg()));
    }

    function test_ULF03_badData() public {
        LaunchConfig memory c = _cfg();
        _tryData(
            abi.encodePacked(abi.encode(c), bytes1(0)),
            _value(c),
            abi.encodeWithSelector(MarketLauncherFactory.InvalidData.selector)
        );
        c = _cfg();
        c.stock = address(usd);
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.StockNotAllowed.selector, address(usd)));
        c = _cfg();
        c.name = "";
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadString.selector));
        c.name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456"; // 33 bytes
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadString.selector));
        c = _cfg();
        c.meta = "";
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadString.selector));
        c = _cfg();
        c.symbol = "nvda2x";
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSymbol.selector));
        c.symbol = "NVDA-2X";
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSymbol.selector));
        c.symbol = "ABCDEFGHIJKLMNOPQ"; // 17
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSymbol.selector));
        c = _cfg();
        c.salt = bytes32(0);
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSalt.selector));
        c.salt = bytes32(uint256(1)); // token address does not end in 7777
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSalt.selector));
        c = _cfg();
        c.quoteToken = address(weth);
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.QuoteNotAllowed.selector, address(weth)));
        c = _cfg();
        c.taxBps = 99;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadTax.selector, uint16(99)));
        c.taxBps = 301;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadTax.selector, uint16(301)));
        c = _cfg();
        c.window = 4 hours - 1;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadWindow.selector));
        c.window = 14 days + 1;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadWindow.selector));
        c = _cfg();
        c.initialNav = 1e16 - 1;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadCapacity.selector));
        c = _cfg();
        c.capacityUsd = 999e18;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadCapacity.selector));
        c.capacityUsd = CAP + 1;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadCapacity.selector));
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        _try(_cfg(), abi.encodeWithSelector(MarketLauncherFactory.MintsPaused.selector));
    }

    function test_ULF03_noRoute() public {
        MockERC20 usd2 = new MockERC20("USD2", "USD2", 18);
        portal.setQuote(address(usd2), true, 1e18);
        vm.prank(address(timelock));
        fc.setQuote(address(usd2), address(0), 7200, 3600);
        LaunchConfig memory c = _cfg();
        c.quoteToken = address(usd2);
        c.quoteBudget = 20_000e18;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.NoRoute.selector));
    }

    function test_ULF04_creationMinimums() public {
        LaunchConfig memory c = _cfg();
        c.backingStock = 126.92e18;
        _try(
            c,
            abi.encodeWithSelector(
                MarketLauncherFactory.BackingTooSmall.selector, 126.92e18, 126_923_076_923_076_923_077
            )
        );
        c = _cfg();
        c.quoteBudget = 36.66e18;
        _try(
            c,
            abi.encodeWithSelector(
                MarketLauncherFactory.QuoteBudgetShort.selector, 36.66e18, 36_666_666_666_666_666_667
            )
        );
        c = _cfg();
        c.feeStock = 7_692_307_692_307_692_307;
        _try(
            c,
            abi.encodeWithSelector(MarketLauncherFactory.FeeBudgetShort.selector, c.feeStock, 7_692_307_692_307_692_308)
        );
        c = _cfg();
        c.capacityUsd = 35_000e18;
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.CapacityTooSmall.selector));
        // the exact minimums pass
        c = _cfg();
        c.backingStock = 126.93e18;
        c.quoteBudget = 36.67e18;
        c.feeStock = 7_692_307_692_307_692_308;
        MarketLauncher l = _create(c);
        assertEq(l.backingStock(), 126.93e18);
        (uint256 b, uint256 q, uint256 f, uint256 supply) = lf.minimums(address(stock), 1, 100_000e18, 1e18, address(0));
        assertEq(b, 126_923_076_923_076_923_077, "U-LF12 backing");
        assertEq(q, 36_666_666_666_666_666_667, "U-LF12 quote");
        assertEq(f, 7_692_307_692_307_692_308, "U-LF12 fee");
        assertEq(supply, 400_000e18, "U-LF12 supply");
    }

    function test_ULF04_minPoolShare() public {
        _deployFlap(true, 500, 5000, 0);
        LaunchConfig memory c = _cfg();
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.PoolShareOutOfRange.selector, 15_000e18, 400_000e18));
    }

    function test_ULF05_value() public {
        LaunchConfig memory c = _cfg();
        uint256 v = _value(c);
        _tryData(abi.encode(c), v + 1, abi.encodeWithSelector(MarketLauncherFactory.BadValue.selector, v + 1, v));
        c = _cfgUsd();
        usd.mint(creator, c.quoteBudget);
        vm.prank(creator);
        usd.approve(address(lf), type(uint256).max);
        _tryData(
            abi.encode(c),
            0.005 ether + 1,
            abi.encodeWithSelector(MarketLauncherFactory.BadValue.selector, 0.005 ether + 1, 0.005 ether)
        );
        MarketLauncher l = _create(c);
        assertEq(usd.balanceOf(address(l)), 20_000e18, "ERC-20 quote budget pulled exactly");
        assertEq(stock.balanceOf(address(l)), 154e18 + 7.7e18, "bStock budgets pulled exactly");
        assertEq(address(l).balance, 0, "lock fee spent");
    }

    function test_ULF06_addresses() public {
        LaunchConfig memory c = _cfg();
        address predicted = lf.predictLauncher(creator, c.salt);
        MarketLauncher l = _create(c);
        assertEq(address(l), predicted, "deterministic launcher");
        assertTrue(lf.predictLauncher(alice, c.salt) != predicted, "creator mixed into the address");
        (address locker,,) = portal.getSaltLock(c.salt);
        assertEq(locker, address(l), "salt locked by the launcher");
        assertEq(lf.launcherOfSalt(c.salt), address(l));
        vm.prank(address(lf));
        vm.expectRevert();
        l.initialize(HUB, creator, c, 100, 0, 0);
        _try(c, abi.encodeWithSelector(MarketLauncherFactory.BadSalt.selector)); // salt already used
    }

    function test_ULF07_whitelist() public {
        assertTrue(lf.isWhitelisted(address(stock)));
        assertEq(lf.stockCount(), 1);
        assertEq(lf.stockAt(0), address(stock));
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotGuardian.selector, address(this)));
        lf.removeStock(address(stock));
        vm.prank(multisig);
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotGuardian.selector, multisig));
        lf.addStock(address(stock));
        vm.startPrank(guardian);
        lf.removeStock(address(stock));
        assertFalse(lf.isWhitelisted(address(stock)));
        vm.expectRevert(abi.encodeWithSelector(MarketLauncherFactory.StockNotAllowed.selector, address(usd)));
        lf.addStock(address(usd)); // not listed in RiskConfig
        lf.addStock(address(stock));
        vm.stopPrank();
        assertTrue(lf.isWhitelisted(address(stock)));
    }

    function test_ULF08_creatorAuthority_recordOpen() public {
        MarketLauncher l = _openF2X();
        assertTrue(lf.isMarketCreator(address(l)));
        assertFalse(lf.isMarketCreator(alice));
        assertTrue(registry.isMarketCreator(address(l)));
        vm.expectRevert(abi.encodeWithSelector(MarketLauncherFactory.NotLauncher.selector, address(this)));
        lf.recordOpen(address(1));
        vm.prank(address(l));
        vm.expectRevert(MarketLauncherFactory.AlreadyRecorded.selector);
        lf.recordOpen(address(2));
    }

    function test_ULF09_passThrough() public {
        vm.expectRevert(abi.encodeWithSelector(MarketLauncherFactory.NotLauncher.selector, alice));
        lf.escrow(alice, 0, 1e18);
        MarketLauncher l = _create(_cfg());
        stock.mint(alice, 1e18);
        vm.startPrank(alice);
        stock.approve(address(lf), 1e18);
        vm.expectRevert(MarketLauncher.NotCreator.selector);
        lf.topUp(address(l), BUDGET_BACKING, 1e18);
        vm.stopPrank();
        assertEq(stock.balanceOf(address(lf)), 0, "factory never holds funds");
    }

    function test_ULF10_resolvers() public {
        MarketLauncher l = _create(_cfg());
        assertEq(lf.launcherCount(), 1);
        assertEq(lf.launcherAt(0), address(l));
        assertEq(lf.tokenAt(0), address(0));
        assertEq(lf.vaultAt(0), address(0));
        assertEq(lf.poolAt(0), address(0));
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _open(l);
        assertEq(lf.tokenAt(0), address(nvda));
        assertEq(lf.vaultAt(0), address(mv));
        assertEq(lf.poolAt(0), address(pool));
        assertEq(lf.launcherOfToken(address(nvda)), address(l));
        assertEq(lf.tokenOfLauncher(address(l)), address(nvda));
    }

    function test_ULF11_upgrade() public {
        MarketLauncher l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        address impl2 = address(new MarketLauncher());
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotGuardian.selector, address(this)));
        lf.upgradeVaultImplementation(impl2);
        vm.prank(guardian);
        lf.upgradeVaultImplementation(impl2);
        assertEq(lf.beaconImplementation(), impl2);
        assertEq(l.leverageTotal(), 200e18, "state survives");
        assertEq(l.dollarOf(carol), 240e18, "state survives");

        _deployFlap(true, 0, 5000, 48 hours);
        address impl3 = address(new MarketLauncher());
        vm.prank(guardian);
        lf.upgradeVaultImplementation(impl3);
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(MarketLauncherFactory.UpgradeNotReady.selector, block.timestamp + 48 hours)
        );
        lf.applyUpgrade();
        vm.warp(block.timestamp + 48 hours);
        vm.prank(guardian);
        lf.applyUpgrade();
        assertEq(lf.beaconImplementation(), impl3);
    }

    function test_ULF13_schemaRoundTrip() public {
        LauncherDataSchema memory s = lf.launcherDataSchema();
        assertEq(s.fields.length, 15);
        for (uint256 i; i < s.fields.length; ++i) {
            bytes32 t = keccak256(bytes(s.fields[i].fieldType));
            assertTrue(
                t == keccak256("string") || t == keccak256("address") || t == keccak256("uint16")
                    || t == keccak256("uint256") || t == keccak256("uint128") || t == keccak256("bool")
                    || t == keccak256("bytes") || t == keccak256("bytes32") || t == keccak256("time")
                    || t == keccak256("msg.value"),
                "Flap field type"
            );
        }
        assertEq(s.fields[1].fieldType, "uint16", "tier");
        assertEq(s.fields[13].fieldType, "uint256", "window");
        assertEq(s.fields[14].fieldType, "msg.value", "value row");
        LaunchConfig memory c = _cfg();
        SchemaConfig memory sc = SchemaConfig({
            stock: c.stock,
            tier: 1,
            name: c.name,
            symbol: c.symbol,
            meta: c.meta,
            salt: c.salt,
            quoteToken: c.quoteToken,
            quoteBudget: c.quoteBudget,
            backingStock: c.backingStock,
            feeStock: c.feeStock,
            capacityUsd: c.capacityUsd,
            initialNav: c.initialNav,
            taxBps: c.taxBps,
            window: c.window
        });
        assertEq(keccak256(abi.encode(sc)), keccak256(abi.encode(c)), "same bytes");
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, _value(c));
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        address l = portal.newLauncher{value: _value(c)}(address(lf), abi.encode(sc));
        vm.stopPrank();
        assertEq(MarketLauncher(payable(l)).tierBps(), 20_000, "decoded");
    }
}
