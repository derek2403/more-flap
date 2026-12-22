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
import {MoreGateway} from "../src/periphery/MoreGateway.sol";
import {SettlementVault} from "../src/periphery/SettlementVault.sol";
import {CreatorDirectory} from "../src/periphery/CreatorDirectory.sol";
import {CoinLauncher} from "../src/coin/CoinLauncher.sol";
import {CoinLauncherFactory} from "../src/coin/CoinLauncherFactory.sol";
import {CoinVault} from "../src/coin/CoinVault.sol";
import {CoinVaultFactory} from "../src/coin/CoinVaultFactory.sol";
import {IMarketRegistry} from "../src/interfaces/IMarketRegistry.sol";

/// @title DeployTestnetV2
/// @notice Deploys MORE v2 to BSC testnet: SPEC-V2 §5 step 1 (the core, `MoreGateway`, `SettlementVault`, the two coin factories) and
///         prints every address, the steps that follow, and the timelock batch still to schedule.
///
///         DRY RUN BY DEFAULT. Run it without `--broadcast`:
///           forge script script/DeployTestnetV2.s.sol --rpc-url bsc_testnet --sender <deployer>
///         It refuses to broadcast unless MORE_ALLOW_BROADCAST=true is set by the owner, and runs on BSC testnet
///         (chain 97) only.
///
///         Environment: MORE_FOUNDER_A and MORE_FOUNDER_B (always required); MORE_MULTISIG (pauser, timelock
///         proposer and the one address allowed to create the coin launch) and MORE_FEE_RECIPIENT. A broadcast
///         refuses to run unless MORE_MULTISIG and MORE_FEE_RECIPIENT are both set explicitly to non-zero
///         addresses; it never falls back to the deployer. A dry run without them uses the sender as the multisig
///         and the multisig as the fee recipient, and logs a warning for each.
///
///         What this script does not do, because it depends on later steps: Flap enables both coin factories
///         (`setLauncherFactoryMultiplier`, `setVaultFactoryMultiplier`); the multisig creates the launch through
///         `Portal.newLauncher`; the sale fills and anyone calls `launch()`; then `MarketFactory` is deployed with
///         the coin as its stake and reward token (it needs the coin's address, so it comes after the launch). The
///         timelock batch printed below is scheduled after that. `MarketBranding` needs the MarketFactory, so
///         `DeployRevenue.s.sol` deploys it. `CreatorDirectory` is deployed here with no verifier, moderator or
///         reporter: the timelock appoints them later.
contract DeployTestnetV2 is Script {
    address internal constant PORTAL = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant TOKEN_IMPL = 0x7777c57ff7dc441c1715b2e36fa581c48B782222;
    address internal constant GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant WBNB = 0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd;
    address internal constant BNB_USD = 0x2514895c72f50D8bd4B4F9b1110F0D6bD2c97526;
    /// @dev PancakeSwap V2 router the tax token trades on; the vault's buyback uses it.
    address internal constant V2_ROUTER = 0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3;
    uint256 internal constant TESTNET_CHAIN_ID = 97;
    uint256 internal constant TIMELOCK_DELAY = 1 days;

    struct Core {
        TimelockController timelock;
        Treasury treasury;
        MockBStock stock;
        MockFeed feed;
        MockSwapRouter swap;
        RiskConfig risk;
        MarketRegistry registry;
        MarketLens lens;
        MoreGateway gateway;
        SettlementVault settlementVault;
        CreatorDirectory directory;
    }

    struct Coin {
        CoinVault vaultImpl;
        CoinLauncher launcherImpl;
        CoinVaultFactory vaultFactory;
        CoinLauncherFactory launcherFactory;
    }

    function run() external {
        require(block.chainid == TESTNET_CHAIN_ID, "BSC testnet (97) only");
        // A resumed broadcast sends transactions too, so it is held to the same rules.
        bool broadcast =
            vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
        if (broadcast && !vm.envOr("MORE_ALLOW_BROADCAST", false)) {
            revert("dry-run only: refusing --broadcast (owner sets MORE_ALLOW_BROADCAST=true to deploy)");
        }
        address deployer = msg.sender;
        address multisig = _role("MORE_MULTISIG", deployer, broadcast);
        address feeTo = _role("MORE_FEE_RECIPIENT", multisig, broadcast);
        if (multisig == deployer || feeTo == deployer) {
            console2.log("WARNING: the deployer holds the multisig or fee recipient role");
        }

        vm.startBroadcast();
        Core memory c = _core(deployer, multisig, feeTo);
        Coin memory k = _coin(c, deployer, multisig);
        vm.stopBroadcast();

        _print(c, k, deployer, multisig, feeTo);
    }

    /// @dev An address role read from the environment variable `name`. A broadcast requires it set explicitly to a
    ///      non-zero address and never falls back; a dry run falls back to `fallback_` and logs a warning.
    function _role(string memory name, address fallback_, bool broadcast) internal view returns (address a) {
        string memory raw = vm.envOr(name, string(""));
        if (bytes(raw).length != 0) {
            a = vm.parseAddress(raw);
            if (a == address(0)) revert(string.concat(name, " is the zero address"));
            return a;
        }
        if (broadcast) revert(string.concat(name, " must be set explicitly to broadcast"));
        console2.log(string.concat("WARNING: ", name, " is not set; this dry run uses"), fallback_);
        return fallback_;
    }

    function _core(address deployer, address multisig, address feeTo) internal returns (Core memory c) {
        address[] memory props = new address[](2);
        (props[0], props[1]) = (multisig, GUARDIAN);
        address[] memory execs = new address[](1); // address(0): anyone may execute after the delay
        c.timelock = new TimelockController(TIMELOCK_DELAY, props, execs, address(0));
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
        c.gateway = new MoreGateway(IMarketRegistry(address(c.registry)));
        c.settlementVault = new SettlementVault(address(c.registry));
        // Profiles and reported statistics. No role is appointed: verifier, moderator and reporter stay zero.
        c.directory = new CreatorDirectory(address(c.timelock), GUARDIAN, multisig);
    }

    /// @dev The vault factory must name the launcher factory it is paired with, so it is deployed first with the
    ///      launcher factory's predicted address (the deployer's next CREATE address after it).
    function _coin(Core memory c, address deployer, address multisig) internal returns (Coin memory k) {
        require(
            PORTAL == LaunchVaultAddresses.hub() && GUARDIAN == LaunchVaultAddresses.guardian(),
            "Flap registry mismatch"
        );
        k.vaultImpl = new CoinVault(
            address(c.registry),
            address(c.treasury),
            V2_ROUTER,
            vm.envAddress("MORE_FOUNDER_A"),
            vm.envAddress("MORE_FOUNDER_B")
        );
        k.launcherImpl = new CoinLauncher();
        address predicted = vm.computeCreateAddress(deployer, vm.getNonce(deployer) + 1);
        k.vaultFactory = new CoinVaultFactory(predicted, address(k.vaultImpl));
        k.launcherFactory = new CoinLauncherFactory(
            PORTAL,
            GUARDIAN,
            address(k.vaultFactory),
            address(c.treasury),
            multisig,
            TOKEN_IMPL,
            address(k.launcherImpl)
        );
        require(address(k.launcherFactory) == predicted, "nonce prediction failed");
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
        s.spWithdrawDelay = 0;
        s.maxSlippageBps = 100;
        s.dexCooldown = 300;
        s.maxMarketValueUsd = 1_000_000e18;
        s.maxDexChunkUsd = 5000e18;
    }

    function _print(Core memory c, Coin memory k, address deployer, address multisig, address feeTo) internal view {
        console2.log("=== MORE v2 on Flap: BSC testnet deployment (DRY RUN unless MORE_ALLOW_BROADCAST) ===");
        console2.log("deployer             ", deployer);
        console2.log("multisig (pauser)    ", multisig);
        console2.log("fee recipient        ", feeTo);
        console2.log("--- core ---");
        console2.log("TimelockController   ", address(c.timelock));
        console2.log("Treasury             ", address(c.treasury));
        console2.log("RiskConfig           ", address(c.risk));
        console2.log("MarketRegistry       ", address(c.registry));
        console2.log("MarketLens           ", address(c.lens));
        console2.log("MoreGateway          ", address(c.gateway));
        console2.log("SettlementVault      ", address(c.settlementVault));
        console2.log("CreatorDirectory     ", address(c.directory));
        console2.log("MockBStock (mNVDAB)  ", address(c.stock));
        console2.log("MockFeed (NVDAB/USD) ", address(c.feed));
        console2.log("MockSwapRouter       ", address(c.swap));
        console2.log("--- platform coin ---");
        console2.log("CoinVault impl       ", address(k.vaultImpl));
        console2.log("CoinLauncher impl    ", address(k.launcherImpl));
        console2.log("CoinVaultFactory     ", address(k.vaultFactory));
        console2.log("CoinLauncherFactory  ", address(k.launcherFactory));
        console2.log("vault beacon         ", k.vaultFactory.beacon());
        console2.log("launcher beacon      ", k.launcherFactory.beacon());
        console2.log("--- next steps (SPEC-V2 section 5) ---");
        console2.log("1. Flap enables both factories: setLauncherFactoryMultiplier and setVaultFactoryMultiplier.");
        console2.log(
            "2. The multisig mines a salt ending 7777 and calls Portal.newLauncher(CoinLauncherFactory, config)."
        );
        console2.log("3. The sale fills; anyone calls launch(); the coin and the CoinVault exist.");
        console2.log("4. Deploy MarketFactory(registry, gateway, coin, settlementVault, riskConfig, lens, timelock,");
        console2.log("   guardian, pauser) with the coin as the stake; its address is not known before the launch.");
        console2.log("5. Run DeployRevenue.s.sol with the Treasury, MarketFactory and CoinVault proxy addresses.");
        console2.log("   It also deploys MarketBranding(timelock, guardian, pauser, MarketFactory), no moderator.");
        console2.log("   Include Treasury.setRevenueDistributor(<RevenueDistributor>) in the timelock batch.");
        console2.log("--- timelock batch still to schedule (delay 1 day; proposer: the multisig) ---");
        console2.log("target", address(c.registry));
        console2.log("  call  setCreator(<MarketFactory>, true)");
        console2.log("  call  setCloser(<MarketFactory>)");
        console2.log("target CoinVault (Portal.getLaunchVault(coin))");
        console2.log("  call  setMarkets([<pool>...], [<weightsBps summing to 10000>...])");
        console2.log("--- Flap: standard-input.json ---");
        console2.log("Libraries and addresses come from broadcast/DeployTestnetV2.s.sol/97/dry-run/run-latest.json;");
        console2.log("generate every file with:  ./script/standard-input.sh 97");
    }
}
