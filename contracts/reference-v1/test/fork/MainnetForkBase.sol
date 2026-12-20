// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, Vm} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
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

interface IMainnetProxyAdmin {
    function owner() external view returns (address);
}

interface IPortalVersion {
    function version() external view returns (string memory);
}

/// @notice BNB Chain mainnet fork setup with the real assets (TEST-PLAN §6.1, mainnet column): the live Flap
///         Portal, token implementation and Token Dock; the real NVDAB bStock with the real Atlas NVDAB/USD feed;
///         PancakeSwap V3 SmartRouter routes (SPEC-FLAP §2.3 mainnet defaults) for the tax conversion and the core
///         DEX fallback; USDT as the ERC-20 pool quote and the core reserve asset; the mainnet Flap Guardian.
///         The Atlas and Chainlink answers are read once (`liveNvdab`, `liveBnb`) and then pinned with
///         `vm.mockCall` (TEST-PLAN §1): $130 and $450 for the fixture scenarios, the live answers for the DEX
///         scenarios. NVDAB is funded with `deal`. Flap's role (pause, enable both factories) is played by
///         pranking the ProxyAdmin owner. RPC: `BSC_RPC_URL` (default the public node), optional block
///         `FORK_BLOCK_BSC`. Skips when the fork cannot be created or `SKIP_FORK=true`. Nothing is broadcast.
abstract contract MainnetForkBase is Test {
    // Flap (same addresses on both chains)
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant PROXY_ADMIN = 0x0000Ed588dfc01749C20bA69b5f8c77d706E0000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant DOCK_ROUTER = 0x000048E888aBf09f690a952E1b386b2D031a0000;
    address internal constant GUARDIAN = 0x9e27098dcD8844bcc6287a557E0b4D09C86B8a4b;
    // BNB Chain
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address internal constant V2_ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address internal constant SMART_ROUTER = 0x13f4EA83D0bd40E75C8222255bc855a974568Dd4;
    address internal constant BNB_USD = 0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE; // Chainlink, 8 decimals
    address internal constant NVDAB = 0x02Fca66C1D1aFB4E2A7884261eB00F63598a7436;
    address internal constant ATLAS_NVDAB_USD = 0xf25Af12920D408bAf6211e9e90eDa89DF3D8CCDa; // 18 decimals
    address internal constant V3_NVDAB_USDT_2500 = 0x8FB4243b553aC29BA088aCf00B9B7dA24bD6690C;
    address internal constant V2_NVDAB_USDT = 0x9540E735A8Ba603c304EdBF9632D5aF7228bacc2;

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

    address internal admin;
    uint256 internal saltNonce;
    /// @dev Live answers read once in `setUp` (Atlas WAD, Chainlink 8 decimals).
    int256 internal liveNvdab;
    int256 internal liveBnb;
    /// @dev The answers currently pinned (re-stamped on every `_warp`).
    int256 internal pinnedNvdab;
    int256 internal pinnedBnb;

    TimelockController internal timelock;
    Treasury internal treasury;
    RiskConfig internal risk;
    MarketRegistry internal registry;
    IERC20 internal stock; // the real NVDAB
    FlapConfig internal fc;
    MarketVaultFactory internal vf;
    MarketLauncherFactory internal lf;
    MarketRouter internal router;

    function setUp() public virtual {
        if (vm.envOr("SKIP_FORK", false)) {
            vm.skip(true);
            return;
        }
        string memory rpc = vm.envOr("BSC_RPC_URL", string("https://bsc-rpc.publicnode.com"));
        uint256 blk = vm.envOr("FORK_BLOCK_BSC", uint256(0));
        if (blk == 0) {
            try vm.createSelectFork(rpc) returns (uint256) {}
            catch {
                vm.skip(true);
                return;
            }
        } else {
            try vm.createSelectFork(rpc, blk) returns (uint256) {}
            catch {
                vm.skip(true);
                return;
            }
        }
        if (block.chainid != 56) {
            vm.skip(true);
            return;
        }
        assertEq(bytes(IPortalVersion(PORTAL).version())[0], bytes1("v"), "Portal version string");
        stock = IERC20(NVDAB);
        (, liveNvdab,,,) = IAggregatorV3(ATLAS_NVDAB_USD).latestRoundData();
        (, liveBnb,,,) = IAggregatorV3(BNB_USD).latestRoundData();
        assertGt(liveNvdab, 0, "Atlas answer");
        assertGt(liveBnb, 0, "Chainlink answer");
        assertEq(IAggregatorV3(ATLAS_NVDAB_USD).decimals(), 18, "Atlas 18 decimals");
        emit log_named_int("live Atlas NVDAB/USD (WAD)", liveNvdab);
        emit log_named_int("live Chainlink BNB/USD (1e8)", liveBnb);

        admin = IMainnetProxyAdmin(PROXY_ADMIN).owner();
        vm.prank(admin);
        IPortal(PORTAL).setCreationPaused(true); // mainnet is already paused (featureFlags 1); kept explicit
        _pinNvdab(130e18);
        _pinBnb(450e8);
        _deployCore();
        _deployFlap(true);
        _enableFactories(10_000);
    }

    // ------------------------------------------------------------------
    // Prices
    // ------------------------------------------------------------------

    function _pinNvdab(int256 answer) internal {
        pinnedNvdab = answer;
        vm.mockCall(
            ATLAS_NVDAB_USD,
            abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector),
            abi.encode(uint80(1), answer, block.timestamp, block.timestamp, uint80(1))
        );
    }

    function _pinBnb(int256 answer) internal {
        pinnedBnb = answer;
        vm.mockCall(
            BNB_USD,
            abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector),
            abi.encode(uint80(1), answer, block.timestamp, block.timestamp, uint80(1))
        );
    }

    /// @dev Pins both feeds to the answers read from the chain in `setUp`.
    function _pinLive() internal {
        _pinNvdab(liveNvdab);
        _pinBnb(liveBnb);
    }

    /// @dev Moves time and re-stamps both pinned answers.
    function _warp(uint256 to) internal {
        vm.warp(to);
        _pinNvdab(pinnedNvdab);
        _pinBnb(pinnedBnb);
    }

    /// @dev Adds `amount` NVDAB to `who` (forge `deal` on the real token's balance slot).
    function _give(address who, uint256 amount) internal {
        deal(NVDAB, who, stock.balanceOf(who) + amount);
    }

    // ------------------------------------------------------------------
    // Deployment (Flap's role included)
    // ------------------------------------------------------------------

    /// @dev Flap's role: enables both factories at `multBps`.
    function _enableFactories(uint16 multBps) internal {
        vm.startPrank(admin);
        IPortal(PORTAL).setLauncherFactoryMultiplier(address(lf), multBps, true);
        IPortal(PORTAL).setVaultFactoryMultiplier(address(vf), multBps, true);
        vm.stopPrank();
    }

    function _routers() internal pure returns (address[] memory r) {
        r = new address[](2);
        (r[0], r[1]) = (V2_ROUTER, SMART_ROUTER);
    }

    function _deployCore() internal {
        address[] memory props = new address[](2);
        (props[0], props[1]) = (multisig, GUARDIAN);
        address[] memory execs = new address[](1);
        timelock = new TimelockController(1 days, props, execs, address(0));
        treasury = new Treasury(address(timelock), GUARDIAN, multisig, feeTo, _fees());
        address[] memory stocks = new address[](1);
        stocks[0] = NVDAB;
        StockConfig[] memory cfgs = new StockConfig[](1);
        cfgs[0] = _stockCfg();
        risk = new RiskConfig(address(timelock), GUARDIAN, multisig, _routers(), stocks, cfgs);
        registry = new MarketRegistry(
            address(timelock),
            GUARDIAN,
            multisig,
            address(risk),
            address(treasury),
            address(new LeveragePool()),
            address(new StabilityPool()),
            address(new DollarToken()),
            address(new LeverageToken())
        );
    }

    /// @dev Deploys FlapConfig (once, SPEC-FLAP §2.3 mainnet quotes and V3 routes), MarketVaultFactory (with
    ///      `dock`), MarketLauncherFactory and MarketRouter, and authorises the launcher factory at the registry.
    function _deployFlap(bool dock) internal {
        if (address(fc) == address(0)) {
            fc = new FlapConfig(address(timelock), GUARDIAN, multisig, address(risk), WBNB, _routers());
            vm.startPrank(address(timelock));
            fc.setQuote(address(0), BNB_USD, 3600, 300);
            fc.setRoute(address(0), NVDAB, _routeNative());
            fc.setQuote(USDT, address(0), 3600, 300);
            fc.setRoute(USDT, NVDAB, _routeUsdt());
            vm.stopPrank();
        }
        address launcherImpl = address(new MarketLauncher());
        address vaultImpl = address(new MarketVault());
        uint256 n = vm.getNonce(address(this));
        address lfAddr = vm.computeCreateAddress(address(this), n + 1);
        address routerAddr = vm.computeCreateAddress(address(this), n + 2);
        vf = new MarketVaultFactory(lfAddr, vaultImpl, address(fc), routerAddr, WBNB, dock, 0);
        address[] memory stocks = new address[](1);
        stocks[0] = NVDAB;
        lf = new MarketLauncherFactory(
            MarketLauncherFactory.FactoryInit({
                hub: PORTAL,
                guardian: GUARDIAN,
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

    /// @dev SPEC-CORE §7 mainnet NVDAB: Atlas feed (raw units, `uiScaled` false), reserve USDT, V3 SmartRouter
    ///      through the NVDAB/USDT 0.25% pool, $5,000 chunks, $250,000 cap.
    function _stockCfg() internal pure returns (StockConfig memory c) {
        c.feed = ATLAS_NVDAB_USD;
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
        c.reserveAsset = USDT;
        c.dexKind = 1;
        c.dexRouter = SMART_ROUTER;
        c.dexFee1 = 2500;
        c.maxMarketValueUsd = 250_000e18;
        c.maxDexChunkUsd = 5000e18;
    }

    /// @dev Native → NVDAB: `[WBNB, USDT, NVDAB]`, fees `[100, 2500]`, slippage 100, $1,000 chunks.
    function _routeNative() internal pure returns (SwapRoute memory r) {
        r.kind = 1;
        r.router = SMART_ROUTER;
        r.maxSlippageBps = 100;
        r.cooldown = 300;
        r.maxChunkUsd = 1000e18;
        r.tokens = new address[](3);
        (r.tokens[0], r.tokens[1], r.tokens[2]) = (WBNB, USDT, NVDAB);
        r.fees = new uint24[](2);
        (r.fees[0], r.fees[1]) = (100, 2500);
    }

    /// @dev USDT → NVDAB: `[USDT, NVDAB]`, fee `[2500]`, slippage 100, $1,000 chunks.
    function _routeUsdt() internal pure returns (SwapRoute memory r) {
        r.kind = 1;
        r.router = SMART_ROUTER;
        r.maxSlippageBps = 100;
        r.cooldown = 300;
        r.maxChunkUsd = 1000e18;
        r.tokens = new address[](2);
        (r.tokens[0], r.tokens[1]) = (USDT, NVDAB);
        r.fees = new uint24[](1);
        r.fees[0] = 2500;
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
