// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {MarketRegistry} from "../src/core/MarketRegistry.sol";
import {MoreGateway} from "../src/periphery/MoreGateway.sol";
import {SettlementVault} from "../src/periphery/SettlementVault.sol";
import {MarketFactory} from "../src/periphery/MarketFactory.sol";
import {CoinVault} from "../src/coin/CoinVault.sol";

/// @notice Chain 97 only. Run after the MORE sale launches, before DeployRevenue.
/// Use the launched CoinVault proxy and the addresses printed by DeployTestnetV2.
contract DeployMarketFactory is Script {
    function run() external returns (MarketFactory factory) {
        require(block.chainid == 97, "BSC testnet only");
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume)) {
            require(vm.envOr("MORE_ALLOW_BROADCAST", false), "dry run only");
        }
        MarketRegistry registry = MarketRegistry(vm.envAddress("MORE_REGISTRY"));
        CoinVault vault = CoinVault(payable(vm.envAddress("MORE_COIN_VAULT")));
        address gateway = vm.envAddress("MORE_GATEWAY");
        address settlement = vm.envAddress("MORE_SETTLEMENT_VAULT");
        address lens = vm.envAddress("MORE_LENS");
        require(vault.registry() == address(registry) && vault.treasury() == registry.treasury(), "wrong vault");
        require(vault.token().code.length > 0 && vault.token() == vm.envAddress("MORE_COIN"), "wrong coin");
        require(MoreGateway(gateway).registry() == address(registry), "wrong gateway");
        require(SettlementVault(settlement).registry() == address(registry), "wrong settlement");
        require(lens.code.length > 0, "missing lens");
        vm.startBroadcast();
        factory = new MarketFactory(
            address(registry),
            gateway,
            vault.token(),
            settlement,
            registry.riskConfig(),
            lens,
            registry.timelock(),
            registry.guardian(),
            registry.pauser()
        );
        vm.stopBroadcast();
        console2.log("MORE_MARKET_FACTORY", address(factory));
        console2.log("Registry timelock calls", address(registry));
        console2.logBytes(abi.encodeCall(registry.setCreator, (address(factory), true)));
        console2.logBytes(abi.encodeCall(registry.setCloser, (address(factory))));
    }
}
