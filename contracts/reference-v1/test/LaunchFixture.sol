// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoreFixture} from "./CoreFixture.sol";
import {StubPortal, StubTaxToken, StubDock, MockWETH} from "./StubPortal.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {MockSwapRouter} from "../../src/mocks/MockSwapRouter.sol";

import "../../src/core/MoreTypes.sol";
import "../../src/launch/LaunchTypes.sol";
import {FlapConfig} from "../../src/launch/FlapConfig.sol";
import {SwapRoute} from "../../src/launch/interfaces/IFlapConfig.sol";
import {MarketLauncherFactory} from "../../src/launch/MarketLauncherFactory.sol";
import {MarketLauncher} from "../../src/launch/MarketLauncher.sol";
import {MarketVaultFactory} from "../../src/launch/MarketVaultFactory.sol";
import {MarketVault} from "../../src/launch/MarketVault.sol";
import {MarketRouter} from "../../src/launch/MarketRouter.sol";
import {LeveragePool} from "../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../src/core/StabilityPool.sol";
import {DollarToken} from "../../src/core/DollarToken.sol";
import {LeverageToken} from "../../src/core/LeverageToken.sol";

/// @notice Core + Flap side on chain id 97 with the stub Portal etched at the real Portal address, a stub token
///         implementation at the real `FlapDirectTaxToken` address, a stub Token Dock at the real router address
///         and the testnet Flap Guardian (TEST-PLAN §2 fixtures: P = $130, BNB $450, Flap BNB $600, NAV0 = $1).
abstract contract LaunchFixture is CoreFixture {
    address internal constant HUB = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant DOCK = 0x000048E888aBf09f690a952E1b386b2D031a0000;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    uint256 internal constant P130 = 130e18;

    /// @dev Salts whose token address (EIP-1167 clone of TOKEN_IMPL from HUB) ends in 0x7777; mined with `cast create2`.
    bytes32[8] internal SALTS = [
        bytes32(0xc5cfdca4491d54d0d16e530273666818dd3e2c851492dd55b812c338e4b12689),
        bytes32(0xe5d4ba6a55aea8e9aa01f22a7eb75f55b4ebf8cd53efb367c6bcb6c9a0a9e518),
        bytes32(0xa45a0130f8cc41704fb363f3e85d9d04243045708b537271925425add0e1b97b),
        bytes32(0x28017596becf9f7f7dabc9efdf2a505164b36a8b32ccc578319c28d2b56733ea),
        bytes32(0xbba1983ea0e0c52622b2263ad3ea460745494c27d329f8c7bfd9e787654d184e),
        bytes32(0x0ff1c57c57cc4d6f3906dfbdeb860a612bff0e13c99220a0f32960c65c0bb742),
        bytes32(0x48d0ebad9f8bf20ee0ddbbd8a09cf70f71afbdc2dc50e6d6da28b3af8c3be985),
        bytes32(0x1ff70874052302587fc45a833fff21bcd4000f1746cb392bb6d55d6940f4c8ee)
    ];

    StubPortal internal portal;
    MockWETH internal weth;
    MockFeed internal bnbFeed;
    MockSwapRouter internal swap;
    FlapConfig internal fc;
    MarketVaultFactory internal vf;
    MarketLauncherFactory internal lf;
    MarketRouter internal router;

    // opened market (after _openF2X and friends)
    MarketLauncher internal launcher;
    MarketVault internal mv;
    StubTaxToken internal nvda;

    function setUp() public virtual override {
        vm.chainId(97);
        vm.warp(T0);
        guardian = FLAP_GUARDIAN;
        _deployCore();
        feed.pushPrice(int256(P130));
        _deployFlap(true, 0, 5000, 0);
    }

    function _deployFlap(bool dock, uint16 minShareBps, uint16 maxShareBps, uint32 upgradeDelay) internal {
        vm.etch(HUB, address(new StubPortal()).code);
        vm.etch(TOKEN_IMPL, address(new StubTaxToken()).code);
        vm.etch(DOCK, address(new StubDock()).code);
        portal = StubPortal(payable(HUB));
        portal.setTokenImpl(TOKEN_IMPL);
        portal.setQuote(address(0), true, 600e18);
        portal.setQuote(address(usd), true, 1e18);

        weth = new MockWETH();
        bnbFeed = new MockFeed(8, "BNB / USD", 450e8, address(this));
        swap = new MockSwapRouter(address(weth), address(bnbFeed), address(this));
        swap.setStock(address(stock), address(feed), 0);
        stock.mint(address(swap), 1_000_000e18);

        address[] memory routers = new address[](1);
        routers[0] = address(swap);
        fc = new FlapConfig(address(timelock), guardian, multisig, address(risk), address(weth), routers);
        vm.startPrank(address(timelock));
        fc.setQuote(address(0), address(bnbFeed), 7200, 3600);
        fc.setQuote(address(usd), address(0), 7200, 3600);
        fc.setRoute(address(0), address(stock), _route(address(weth), 0));
        fc.setRoute(address(usd), address(stock), _route(address(usd), 0));
        vm.stopPrank();

        address launcherImpl = address(new MarketLauncher());
        address vaultImpl = address(new MarketVault());
        uint256 n = vm.getNonce(address(this));
        address lfAddr = vm.computeCreateAddress(address(this), n + 1);
        address routerAddr = vm.computeCreateAddress(address(this), n + 2);
        vf = new MarketVaultFactory(lfAddr, vaultImpl, address(fc), routerAddr, address(weth), dock, upgradeDelay);
        address[] memory stocks = new address[](1);
        stocks[0] = address(stock);
        lf = new MarketLauncherFactory(
            MarketLauncherFactory.FactoryInit({
                hub: HUB,
                guardian: guardian,
                registry: address(registry),
                riskConfig: address(risk),
                treasury: address(treasury),
                flapConfig: address(fc),
                vaultFactory: address(vf),
                launcherImpl: launcherImpl,
                tokenImpl: TOKEN_IMPL,
                taxDuration: type(uint32).max,
                maxTaxBps: 300,
                minPoolShareBps: minShareBps,
                maxPoolShareBps: maxShareBps,
                supplyMultiple: 4,
                commissionOn: true,
                upgradeDelay: upgradeDelay,
                initialStocks: stocks
            })
        );
        router = new MarketRouter(address(vf));
        require(address(lf) == lfAddr && address(router) == routerAddr, "predicted addresses");
        portal.setLauncherFactoryMultiplier(address(lf), 10_000, true);
        portal.setVaultFactoryMultiplier(address(vf), 10_000, true);
        vm.prank(address(timelock));
        registry.setCreatorAuthority(address(lf), true);
    }

    function _route(address first, uint8 kind) internal view returns (SwapRoute memory r) {
        r.kind = kind;
        r.router = address(swap);
        r.maxSlippageBps = 100;
        r.cooldown = 300;
        r.maxChunkUsd = 1000e18;
        r.tokens = new address[](2);
        r.tokens[0] = first;
        r.tokens[1] = address(stock);
        if (kind == 1) {
            r.fees = new uint24[](1);
            r.fees[0] = 2500;
        }
    }

    // ------------------------------------------------------------------
    // Launch helpers
    // ------------------------------------------------------------------

    /// @dev F2X: 2x, native BNB, capacity $100,000, NAV0 $1, backing 154, fee 7.7, quote 45 BNB, tax 1%, 3 days.
    function _cfg() internal view returns (LaunchConfig memory c) {
        c = LaunchConfig({
            stock: address(stock),
            tier: Tier.X2,
            name: "NVIDIA 2x",
            symbol: "NVDA2X",
            meta: "bafkreimorenvda2x",
            salt: SALTS[0],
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

    function _cfgUsd() internal view returns (LaunchConfig memory c) {
        c = _cfg();
        c.quoteToken = address(usd);
        c.quoteBudget = 20_000e18;
    }

    function _value(LaunchConfig memory c) internal pure returns (uint256) {
        return 0.005 ether + (c.quoteToken == address(0) ? c.quoteBudget : 0);
    }

    /// @dev Funds `creator` and creates the launch through the stub Portal.
    function _create(LaunchConfig memory c) internal returns (MarketLauncher l) {
        stock.mint(creator, c.backingStock + c.feeStock);
        vm.deal(creator, _value(c));
        vm.startPrank(creator);
        stock.approve(address(lf), type(uint256).max);
        if (c.quoteToken != address(0)) {
            usd.mint(creator, c.quoteBudget);
            usd.approve(address(lf), type(uint256).max);
        }
        l = MarketLauncher(payable(portal.newLauncher{value: _value(c)}(address(lf), abi.encode(c))));
        vm.stopPrank();
    }

    function _escrow(MarketLauncher l, address who, uint8 side, uint256 amount) internal {
        stock.mint(who, amount);
        vm.startPrank(who);
        stock.approve(address(lf), amount);
        lf.escrow(address(l), side, amount);
        vm.stopPrank();
    }

    /// @dev F2X escrow: leverage Alice 120 + Bob 80; dollar Carol `c` + Dave `d`.
    function _escrowF2X(MarketLauncher l, uint256 c, uint256 d) internal {
        _escrow(l, alice, SIDE_LEVERAGE, 120e18);
        _escrow(l, bob, SIDE_LEVERAGE, 80e18);
        _escrow(l, carol, SIDE_DOLLAR, c);
        _escrow(l, dave, SIDE_DOLLAR, d);
    }

    /// @dev Warps past the deadline and refreshes both feeds.
    function _toDeadline(MarketLauncher l) internal {
        vm.warp(l.deadline() + 1);
        _refresh();
    }

    function _refresh() internal {
        (, int256 a,,,) = feed.latestRoundData();
        feed.pushPrice(a);
        (, int256 b,,,) = bnbFeed.latestRoundData();
        bnbFeed.pushPrice(b);
    }

    function _open(MarketLauncher l) internal {
        vm.prank(keeper);
        l.open();
        launcher = l;
        (address p, address s, address d, address x, address v) = l.market();
        pool = LeveragePool(p);
        sp = StabilityPool(s);
        sUSD = DollarToken(d);
        xT = LeverageToken(x);
        mv = MarketVault(payable(v));
        nvda = StubTaxToken(l.token());
    }

    /// @dev Full F2X: create, escrow, open.
    function _openF2X() internal returns (MarketLauncher l) {
        l = _create(_cfg());
        _escrowF2X(l, 240e18, 160e18);
        _toDeadline(l);
        _open(l);
    }

    function _settleAll() internal {
        address[] memory a = new address[](4);
        (a[0], a[1], a[2], a[3]) = (alice, bob, carol, dave);
        launcher.settleMany(a);
    }

    function _approx(uint256 a, uint256 b, uint256 tol, string memory err) internal pure {
        uint256 d = a > b ? a - b : b - a;
        require(d <= tol, err);
    }
}
