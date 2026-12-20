// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LaunchVaultAddresses} from "../src/flap/LaunchVaultAddresses.sol";
import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import "../src/core/MoreTypes.sol";
import {Treasury} from "../src/core/Treasury.sol";
import {RiskConfig} from "../src/core/RiskConfig.sol";
import {MarketRegistry} from "../src/core/MarketRegistry.sol";
import {MarketLens} from "../src/core/MarketLens.sol";
import {LeveragePool} from "../src/core/LeveragePool.sol";
import {StabilityPool} from "../src/core/StabilityPool.sol";
import {DollarToken} from "../src/core/DollarToken.sol";
import {LeverageToken} from "../src/core/LeverageToken.sol";
import {MockBStock} from "../src/mocks/MockBStock.sol";
import {MockFeed} from "../src/mocks/MockFeed.sol";
import {MockSwapRouter} from "../src/mocks/MockSwapRouter.sol";
import {FlapConfig} from "../src/launch/FlapConfig.sol";
import {SwapRoute} from "../src/launch/interfaces/IFlapConfig.sol";
import {MarketLauncherFactory} from "../src/launch/MarketLauncherFactory.sol";
import {MarketLauncher} from "../src/launch/MarketLauncher.sol";
import {MarketVaultFactory} from "../src/launch/MarketVaultFactory.sol";
import {MarketVault} from "../src/launch/MarketVault.sol";
import {MarketRouter} from "../src/launch/MarketRouter.sol";

/// @title DeployTestnet
/// @notice Deploys the MORE core and the Flap side to BSC testnet (SPEC-CORE §14, SPEC-FLAP §15.3) and prints every
///         address plus the commands that produce the `standard-input.json` files Flap asks for at its step 5.
///
///         DRY RUN ONLY. Run it without `--broadcast`:
///           forge script script/DeployTestnet.s.sol --rpc-url bsc_testnet --sender <deployer>
///         It refuses to broadcast unless MORE_ALLOW_BROADCAST=true is set by the owner.
///
///         Environment (all optional): MORE_MULTISIG (pauser and timelock proposer; default: the sender),
///         MORE_FEE_RECIPIENT (default: the multisig).
///
///         Settings that loosen (FlapConfig quotes and routes, the registry creator authority) go through the 24 h
///         timelock: when the multisig is the sender the script schedules them as one batch; otherwise it prints the
///         batch for the multisig. Flap then enables both factories (`setLauncherFactoryMultiplier`,
///         `setVaultFactoryMultiplier`) after its audit.
contract DeployTestnet is Script {
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant WBNB = 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd;
    address internal constant BNB_USD = 0x2514895c72f50D8bd4B4F9b1110F0D6bD2c97526;
    address internal constant TEST_USD = 0x190C989D5665a0e404B444b53CAE9AbCfb600157;
    bytes32 internal constant BATCH_SALT = keccak256("MORE testnet setup v1");

    struct Core {
        TimelockController timelock;
        Treasury treasury;
        MockBStock stock;
        MockFeed feed;
        MockSwapRouter swap;
        RiskConfig risk;
        MarketRegistry registry;
        MarketLens lens;
    }

    struct Flap {
        FlapConfig fc;
        address launcherImpl;
        address vaultImpl;
        MarketVaultFactory vf;
        MarketLauncherFactory lf;
        MarketRouter router;
    }

    function run() external {
        require(block.chainid == 97, "BSC testnet (97) only");
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) && !vm.envOr("MORE_ALLOW_BROADCAST", false)) {
            revert("dry-run only: refusing --broadcast (owner sets MORE_ALLOW_BROADCAST=true to deploy)");
        }
        address deployer = msg.sender;
        address multisig = vm.envOr("MORE_MULTISIG", deployer);
        address feeTo = vm.envOr("MORE_FEE_RECIPIENT", multisig);

        vm.startBroadcast();
        Core memory c = _core(deployer, multisig, feeTo);
        Flap memory f = _flap(c, deployer, multisig);
        (address[] memory targets, bytes[] memory data) = _setupBatch(c, f);
        if (multisig == deployer) {
            c.timelock.scheduleBatch(targets, new uint256[](targets.length), data, bytes32(0), BATCH_SALT, 1 days);
        }
        vm.stopBroadcast();

        _print(c, f, deployer, multisig, feeTo, targets, data);
    }

    function _core(address deployer, address multisig, address feeTo) internal returns (Core memory c) {
        address[] memory props = new address[](2);
        (props[0], props[1]) = (multisig, GUARDIAN);
        address[] memory execs = new address[](1); // address(0): anyone may execute after the delay
        c.timelock = new TimelockController(1 days, props, execs, address(0));
        c.treasury = new Treasury(address(c.timelock), GUARDIAN, multisig, feeTo, _defaultFees());
        c.stock = new MockBStock("Mock NVIDIA bStock", "mNVDAB", deployer);
        c.feed = new MockFeed(18, "MOCK NVDAB/USD", 130e18, deployer);
        c.swap = new MockSwapRouter(WBNB, BNB_USD, deployer);
        c.swap.setStock(address(c.stock), address(c.feed), 0);
        c.stock.mint(address(c.swap), 1_000_000e18);

        address[] memory routers = new address[](1);
        routers[0] = address(c.swap);
        address[] memory stocks = new address[](1);
        stocks[0] = address(c.stock);
        StockConfig[] memory cfgs = new StockConfig[](1);
        cfgs[0] = _stockCfg(address(c.feed));
        c.risk = new RiskConfig(address(c.timelock), GUARDIAN, multisig, routers, stocks, cfgs);
        c.registry = new MarketRegistry(
            address(c.timelock),
            GUARDIAN,
            multisig,
            address(c.risk),
            address(c.treasury),
            address(new LeveragePool()),
            address(new StabilityPool()),
            address(new DollarToken()),
            address(new LeverageToken())
        );
        c.lens = new MarketLens();
    }

    /// @dev SPEC-FLAP §15.3: vault factory at nonce n, launcher factory at n + 1, router at n + 2.
    function _flap(Core memory c, address deployer, address multisig) internal returns (Flap memory f) {
        // The launcher factory takes hub and Guardian as arguments; they must equal Flap's chain registry, which
        // the vault factory and vaults use (the factory constructor checks this too).
        require(
            PORTAL == LaunchVaultAddresses.hub() && GUARDIAN == LaunchVaultAddresses.guardian(), "Flap registry mismatch"
        );
        address[] memory routers = new address[](1);
        routers[0] = address(c.swap);
        f.fc = new FlapConfig(address(c.timelock), GUARDIAN, multisig, address(c.risk), WBNB, routers);
        f.launcherImpl = address(new MarketLauncher());
        f.vaultImpl = address(new MarketVault());
        uint256 n = vm.getNonce(deployer);
        address lfAddr = vm.computeCreateAddress(deployer, n + 1);
        address routerAddr = vm.computeCreateAddress(deployer, n + 2);
        f.vf = new MarketVaultFactory(lfAddr, f.vaultImpl, address(f.fc), routerAddr, WBNB, true, 0);
        address[] memory stocks = new address[](1);
        stocks[0] = address(c.stock);
        f.lf = new MarketLauncherFactory(
            MarketLauncherFactory.FactoryInit({
                hub: PORTAL,
                guardian: GUARDIAN,
                registry: address(c.registry),
                riskConfig: address(c.risk),
                treasury: address(c.treasury),
                flapConfig: address(f.fc),
                vaultFactory: address(f.vf),
                launcherImpl: f.launcherImpl,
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
        f.router = new MarketRouter(address(f.vf));
        require(address(f.lf) == lfAddr && address(f.router) == routerAddr, "nonce prediction failed");
    }

    /// @dev Timelocked loosening steps: quotes, routes (MockSwapRouter, kind 0) and the creator authority.
    function _setupBatch(Core memory c, Flap memory f)
        internal
        pure
        returns (address[] memory targets, bytes[] memory data)
    {
        targets = new address[](5);
        data = new bytes[](5);
        (targets[0], targets[1], targets[2], targets[3]) = (address(f.fc), address(f.fc), address(f.fc), address(f.fc));
        targets[4] = address(c.registry);
        data[0] = abi.encodeCall(FlapConfig.setQuote, (address(0), BNB_USD, 7200, 3600));
        data[1] = abi.encodeCall(FlapConfig.setQuote, (TEST_USD, address(0), 7200, 3600));
        data[2] = abi.encodeCall(FlapConfig.setRoute, (address(0), address(c.stock), _route(c, WBNB)));
        data[3] = abi.encodeCall(FlapConfig.setRoute, (TEST_USD, address(c.stock), _route(c, TEST_USD)));
        data[4] = abi.encodeCall(MarketRegistry.setCreatorAuthority, (address(f.lf), true));
    }

    function _route(Core memory c, address first) internal pure returns (SwapRoute memory r) {
        r.kind = 0;
        r.router = address(c.swap);
        r.maxSlippageBps = 100;
        r.cooldown = 300;
        r.maxChunkUsd = 1000e18;
        r.tokens = new address[](2);
        (r.tokens[0], r.tokens[1]) = (first, address(c.stock));
    }

    function _defaultFees() internal pure returns (FeeSchedule memory f) {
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

    function _stockCfg(address feed) internal pure returns (StockConfig memory s) {
        s.feed = feed;
        s.listed = true;
        s.mintMaxAge = 120;
        s.redeemMaxAge = 86_400;
        s.maxStepBps = 1500;
        s.stepWindow = 3600;
        s.confirmDelay = 900;
        s.staleSpreadPerHourBps = 50;
        s.maxStaleSpreadBps = 500;
        s.ceilingTarget = 2.1e18;
        s.spDiscountBps = 100;
        s.maxSlippageBps = 100;
        s.dexCooldown = 300;
        s.maxMarketValueUsd = 1_000_000e18;
        s.maxDexChunkUsd = 5000e18;
    }

    function _print(
        Core memory c,
        Flap memory f,
        address deployer,
        address multisig,
        address feeTo,
        address[] memory targets,
        bytes[] memory data
    ) internal view {
        console2.log("=== MORE on Flap: BSC testnet deployment (DRY RUN) ===");
        console2.log("deployer            ", deployer);
        console2.log("multisig (pauser)   ", multisig);
        console2.log("fee recipient       ", feeTo);
        console2.log("--- core ---");
        console2.log("TimelockController  ", address(c.timelock));
        console2.log("Treasury            ", address(c.treasury));
        console2.log("RiskConfig          ", address(c.risk));
        console2.log("MarketRegistry      ", address(c.registry));
        console2.log("MarketLens          ", address(c.lens));
        console2.log("MockBStock (mNVDAB) ", address(c.stock));
        console2.log("MockFeed (NVDAB/USD)", address(c.feed));
        console2.log("MockSwapRouter      ", address(c.swap));
        console2.log("--- Flap side ---");
        console2.log("FlapConfig          ", address(f.fc));
        console2.log("MarketLauncher impl ", f.launcherImpl);
        console2.log("MarketVault impl    ", f.vaultImpl);
        console2.log("MarketVaultFactory  ", address(f.vf));
        console2.log("MarketLauncherFactory", address(f.lf));
        console2.log("MarketRouter        ", address(f.router));
        console2.log("launcher beacon     ", f.lf.beacon());
        console2.log("vault beacon        ", f.vf.beacon());
        console2.log("--- timelock batch (salt keccak256('MORE testnet setup v1'), delay 1 day) ---");
        for (uint256 i; i < targets.length; ++i) {
            console2.log("target", targets[i]);
            console2.logBytes(data[i]);
        }
        console2.log("--- Flap step 5: standard-input.json ---");
        console2.log("Libraries and addresses come from broadcast/DeployTestnet.s.sol/97/dry-run/run-latest.json;");
        console2.log("generate every file with:  ./script/standard-input.sh 97");
        console2.log("(per contract it runs: forge verify-contract --show-standard-json-input");
        console2.log(
            "  --libraries <path>:<Lib>:<addr> ... <address> <path>:<Contract> > standard-input/<Contract>.json)"
        );
    }
}
