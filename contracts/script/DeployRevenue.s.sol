// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {RevenueDistributor} from "../src/revenue/RevenueDistributor.sol";
import {MarketFactory} from "../src/periphery/MarketFactory.sol";
import {Treasury} from "../src/core/Treasury.sol";
import {CoinVault} from "../src/coin/CoinVault.sol";
import {MarketRegistry} from "../src/core/MarketRegistry.sol";

/// @notice Testnet only, after the platform coin and MarketFactory exist. Prints the timelock payload.
contract DeployRevenue is Script {
    function run() external {
        require(block.chainid == 97, "BSC testnet only");
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) {
            require(vm.envOr("MORE_ALLOW_BROADCAST", false), "dry run only");
        }
        Treasury treasury = Treasury(vm.envAddress("MORE_TREASURY"));
        MarketFactory factory = MarketFactory(vm.envAddress("MORE_MARKET_FACTORY"));
        CoinVault vault = CoinVault(payable(vm.envAddress("MORE_COIN_VAULT")));
        require(MarketRegistry(factory.registry()).treasury() == address(treasury), "wrong treasury");
        vm.startBroadcast();
        RevenueDistributor distributor = new RevenueDistributor(treasury, factory, vault);
        vm.stopBroadcast();
        console2.log("RevenueDistributor", address(distributor));
        console2.log("Timelock target", address(treasury));
        console2.logBytes(abi.encodeCall(treasury.setRevenueDistributor, (address(distributor))));
    }
}
