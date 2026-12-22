// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {RevenueDistributor} from "../src/revenue/RevenueDistributor.sol";
import {MarketFactory} from "../src/periphery/MarketFactory.sol";
import {MarketBranding} from "../src/periphery/MarketBranding.sol";
import {Treasury} from "../src/core/Treasury.sol";
import {CoinVault} from "../src/coin/CoinVault.sol";
import {MarketRegistry} from "../src/core/MarketRegistry.sol";

/// @notice Testnet only, after the platform coin and MarketFactory exist. Deploys the RevenueDistributor and
///         MarketBranding (it reads market creators from the MarketFactory; no moderator is appointed), and prints the
///         timelock payload.
contract DeployRevenue is Script {
    function run() external {
        require(block.chainid == 97, "BSC testnet only");
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume)) {
            require(vm.envOr("MORE_ALLOW_BROADCAST", false), "dry run only");
        }
        Treasury treasury = Treasury(vm.envAddress("MORE_TREASURY"));
        MarketFactory factory = MarketFactory(vm.envAddress("MORE_MARKET_FACTORY"));
        CoinVault vault = CoinVault(payable(vm.envAddress("MORE_COIN_VAULT")));
        vm.startBroadcast();
        (RevenueDistributor distributor, MarketBranding branding) = _deploy(treasury, factory, vault);
        vm.stopBroadcast();
        console2.log("RevenueDistributor", address(distributor));
        console2.log("MarketBranding", address(branding));
        console2.log("Timelock target", address(treasury));
        console2.logBytes(abi.encodeCall(treasury.setRevenueDistributor, (address(distributor))));
    }

    /// @dev The contracts this script deploys, with the Treasury's roles (timelock, guardian, pauser = multisig).
    function _deploy(Treasury treasury, MarketFactory factory, CoinVault vault)
        internal
        returns (RevenueDistributor distributor, MarketBranding branding)
    {
        require(MarketRegistry(factory.registry()).treasury() == address(treasury), "wrong treasury");
        distributor = new RevenueDistributor(treasury, factory, vault);
        branding = new MarketBranding(treasury.timelock(), treasury.guardian(), treasury.pauser(), address(factory));
    }
}
