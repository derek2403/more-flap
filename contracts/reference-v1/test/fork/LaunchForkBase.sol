// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import "../../src/core/MoreTypes.sol";
import "../../src/launch/LaunchTypes.sol";
import {Treasury} from "../../src/core/Treasury.sol";
import {RiskConfig} from "../../src/core/RiskConfig.sol";
import {MarketRegistry} from "../../src/core/MarketRegistry.sol";
import {LeveragePool} from "../../src/core/LeveragePool.sol";
import {StabilityPool} from "../../src/core/StabilityPool.sol";
import {DollarToken} from "../../src/core/DollarToken.sol";
import {LeverageToken} from "../../src/core/LeverageToken.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";
import {MockFeed} from "../../src/mocks/MockFeed.sol";
import {MockSwapRouter} from "../../src/mocks/MockSwapRouter.sol";
import {IAggregatorV3} from "../../src/interfaces/IAggregatorV3.sol";
import {IPortal} from "../../src/flap/IPortal.sol";
import {FlapConfig} from "../../src/launch/FlapConfig.sol";
import {SwapRoute} from "../../src/launch/interfaces/IFlapConfig.sol";
import {CloneAddress} from "../../src/launch/CloneAddress.sol";
import {MarketLauncherFactory} from "../../src/launch/MarketLauncherFactory.sol";
import {MarketLauncher} from "../../src/launch/MarketLauncher.sol";
import {MarketVaultFactory} from "../../src/launch/MarketVaultFactory.sol";
import {MarketVault} from "../../src/launch/MarketVault.sol";
import {MarketRouter} from "../../src/launch/MarketRouter.sol";

interface IProxyAdminLike {
    function owner() external view returns (address);
}

/// @notice Live-Portal fork setup (TEST-PLAN §6.1): fork BSC testnet, start from a paused Portal, deploy the core
///         and the Flap side, enable both factories as Flap would, pin the BNB/USD feed. Skips cleanly when no RPC
///         is reachable (or `SKIP_FORK=true`). Nothing is broadcast.
abstract contract LaunchForkBase is Test {
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant PROXY_ADMIN = 0x0000Ed588dfc01749C20bA69b5f8c77d706E0000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant DOCK_ROUTER = 0x000048E888aBf09f690a952E1b386b2D031a0000;

    // Plain test accounts (no code on either chain).
    address internal multisig = address(uint160(0xC0DE0001 + 1));
    address internal creator = address(uint160(0xC0DE0001 + 3));
    address internal feeTo = address(uint160(0xC0DE0001 + 5));
    address internal alice = address(uint160(0xC0DE0001 + 10));
    address internal bob = address(uint160(0xC0DE0001 + 11));
    address internal carol = address(uint160(0xC0DE0001 + 12));
    address internal dave = address(uint160(0xC0DE0001 + 13));
    address internal keeper = address(uint160(0xC0DE0001 + 14));
    address internal trader = address(uint160(0xC0DE0001 + 15));

    bool internal forked;
    address internal admin;
    address internal guardian;
    address internal wbnb;
    address internal v2Router;
    address internal bnbUsd;
    uint256 internal saltNonce;

    TimelockController internal timelock;
    Treasury internal treasury;
    RiskConfig internal risk;
    MarketRegistry internal registry;
    MockBStock internal stock;
    MockFeed internal feed;
    MockSwapRouter internal swap;
    FlapConfig internal fc;
    MarketVaultFactory internal vf;
    MarketLauncherFactory internal lf;
    MarketRouter internal router;

    /// @dev An ERC-20 launch quote enabled at the Portal, valued at $1 (testnet "USD"); 0 = none.
    function _usdQuote() internal pure virtual returns (address) {
        return address(0);
    }

    /// @dev Chain settings of the subclass.
    function _chain()
        internal
        pure
        virtual
        returns (
            string memory rpcEnv,
            string memory defaultRpc,
            uint256 chainId,
            address guardian_,
            address wbnb_,
            address v2Router_,
            address bnbUsd_
        );

    function setUp() public virtual {
        if (vm.envOr("SKIP_FORK", false)) {
            vm.skip(true);
            return;
        }
        (string memory env, string memory def, uint256 id, address g, address w, address r2, address bu) = _chain();
        string memory rpc = vm.envOr(env, def);
        try vm.createSelectFork(rpc) returns (uint256) {}
        catch {
            vm.skip(true);
            return;
        }
        if (block.chainid != id) {
            vm.skip(true);
            return;
        }
        forked = true;
        (guardian, wbnb, v2Router, bnbUsd) = (g, w, r2, bu);
        admin = IProxyAdminLike(PROXY_ADMIN).owner();
        vm.prank(admin);
        IPortal(PORTAL).setCreationPaused(true);
        _pinBnb(450e8);
        _deployCore();
        _deployFlap(true);
        _enableFactories(10_000);
    }

    /// @dev Flap's role: enables both factories at `multBps`.
    function _enableFactories(uint16 multBps) internal {
        vm.startPrank(admin);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), multBps, true);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), multBps, true);
        vm.stopPrank();
    }

    function _deployCore() internal {
        address[] memory props = new address[](2);
        (props[0], props[1]) = (multisig, guardian);
        address[] memory execs = new address[](1);
        timelock = new TimelockController(1 days, props, execs, address(0));
        treasury = new Treasury(address(timelock), guardian, multisig, feeTo, _fees());
        stock = new MockBStock("Mock NVIDIA bStock", "mNVDAB", address(this));
        feed = new MockFeed(18, "MOCK NVDAB/USD", 130e18, address(this));
        address[] memory routers = new address[](1);
        routers[0] = address(0xdead);
        address[] memory stocks = new address[](1);
        stocks[0] = address(stock);
        StockConfig[] memory cfgs = new StockConfig[](1);
        cfgs[0] = _stockCfg(address(feed));
        risk = new RiskConfig(address(timelock), guardian, multisig, routers, stocks, cfgs);
        registry = new MarketRegistry(
            address(timelock),
            guardian,
            multisig,
            address(risk),
            address(treasury),
            address(new LeveragePool()),
            address(new StabilityPool()),
            address(new DollarToken()),
            address(new LeverageToken())
        );
    }

    /// @dev Deploys FlapConfig (once), MarketVaultFactory (with `dock`), MarketLauncherFactory and MarketRouter.
    function _deployFlap(bool dock) internal {
        if (address(fc) == address(0)) {
            swap = new MockSwapRouter(wbnb, bnbUsd, address(this));
            swap.setStock(address(stock), address(feed), 0);
            stock.mint(address(swap), 1_000_000e18);
            address[] memory routers = new address[](1);
            routers[0] = address(swap);
            fc = new FlapConfig(address(timelock), guardian, multisig, address(risk), wbnb, routers);
            vm.startPrank(address(timelock));
            fc.setQuote(address(0), bnbUsd, 7200, 3600);
            fc.setRoute(address(0), address(stock), _route(wbnb));
            if (_usdQuote() != address(0)) {
                fc.setQuote(_usdQuote(), address(0), 7200, 3600);
                fc.setRoute(_usdQuote(), address(stock), _route(_usdQuote()));
            }
            vm.stopPrank();
        }

        address launcherImpl = address(new MarketLauncher());
        address vaultImpl = address(new MarketVault());
        uint256 n = vm.getNonce(address(this));
        address lfAddr = vm.computeCreateAddress(address(this), n + 1);
        address routerAddr = vm.computeCreateAddress(address(this), n + 2);
        vf = new MarketVaultFactory(lfAddr, vaultImpl, address(fc), routerAddr, wbnb, dock, 0);
        address[] memory stocks = new address[](1);
        stocks[0] = address(stock);
        lf = new MarketLauncherFactory(
            MarketLauncherFactory.FactoryInit({
                hub: PORTAL,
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
                minPoolShareBps: 0,
                maxPoolShareBps: 5000,
                supplyMultiple: 4,
                commissionOn: true,
                upgradeDelay: 0,
                initialStocks: stocks
            })
        );
        router = new MarketRouter(address(vf));
        require(address(lf) == lfAddr && address(router) == routerAddr, "predicted addresses");
        vm.prank(address(timelock));
        registry.setCreatorAuthority(address(lf), true);
    }

    function _fees() internal pure returns (FeeSchedule memory f) {
        f = FeeSchedule({
            mintStakerBps: 30,
            mintTreasuryBps: 10,
            redeemStakerBps: 30,
            redeemTreasuryBps: 10,
            dollarMintFeeBps: 10,
            dollarRedeemFeeBps: 10,
            fundingTreasuryBps: 1000,
            launchFeeBps: 100,
            taxMoreBps: 0,
            taxStakerBps: 8000,
            taxCushionBps: 2000,
            fundingAtBuy: 0.15e18,
            fundingAtTarget: 0.08e18,
            fundingAtSell: 0.02e18
        });
    }

    function _stockCfg(address feed_) internal pure returns (StockConfig memory c) {
        c.feed = feed_;
        c.listed = true;
        c.mintMaxAge = 120;
        c.redeemMaxAge = 86_400;
        c.maxStepBps = 1500;
        c.stepWindow = 3600;
        c.confirmDelay = 900;
        c.staleSpreadPerHourBps = 50;
        c.maxStaleSpreadBps = 500;
        c.ceilingTarget = 2.1e18;
        c.spDiscountBps = 100;
        c.maxSlippageBps = 100;
        c.dexCooldown = 300;
        c.maxMarketValueUsd = 1_000_000e18;
        c.maxDexChunkUsd = 5000e18;
    }

    function _route(address first) internal view returns (SwapRoute memory r) {
        r.kind = 0;
        r.router = address(swap);
        r.maxSlippageBps = 100;
        r.cooldown = 300;
        r.maxChunkUsd = 1000e18;
        r.tokens = new address[](2);
        (r.tokens[0], r.tokens[1]) = (first, address(stock));
    }

    /// @dev Pins the live Chainlink BNB/USD feed to `answer` (8 decimals) stamped now.
    function _pinBnb(int256 answer) internal {
        vm.mockCall(
            bnbUsd,
            abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector),
            abi.encode(uint80(1), answer, block.timestamp, block.timestamp, uint80(1))
        );
    }

    /// @dev Moves time and refreshes both prices (bStock at its last answer, BNB pinned at $450).
    function _warp(uint256 to) internal {
        vm.warp(to);
        (, int256 a,,,) = feed.latestRoundData();
        feed.pushPrice(a);
        _pinBnb(450e8);
    }

    /// @dev A salt whose EIP-1167 token address from the Portal ends in 0x7777 (scratch-space loop).
    function _mineSalt() internal returns (bytes32 salt) {
        bytes32 h = CloneAddress.initCodeHash(TOKEN_IMPL);
        uint256 start = uint256(keccak256(abi.encode(block.timestamp, block.number, ++saltNonce, address(this))));
        address portal = PORTAL;
        for (uint256 i = start;; ++i) {
            address a;
            assembly ("memory-safe") {
                mstore(0x00, i)
                salt := keccak256(0x00, 0x20)
                let p := mload(0x40)
                mstore8(p, 0xff)
                mstore(add(p, 0x01), shl(96, portal))
                mstore(add(p, 0x15), salt)
                mstore(add(p, 0x35), h)
                a := and(keccak256(p, 0x55), 0xffffffffffffffffffffffffffffffffffffffff)
            }
            if (uint16(uint160(a)) == 0x7777) return salt;
        }
    }
}
