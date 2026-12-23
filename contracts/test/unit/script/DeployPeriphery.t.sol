// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {DeployTestnetV2} from "../../../script/DeployTestnetV2.s.sol";
import {DeployMarketFactory} from "../../../script/DeployMarketFactory.s.sol";
import {DeployRevenue} from "../../../script/DeployRevenue.s.sol";
import {RevenueBase} from "../periphery/RevenueBase.sol";
import {CreatorDirectory} from "../../../src/periphery/CreatorDirectory.sol";
import {MarketBranding} from "../../../src/periphery/MarketBranding.sol";
import {RevenueDistributor} from "../../../src/revenue/RevenueDistributor.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {Treasury} from "../../../src/core/Treasury.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";

/// @notice Exposes DeployTestnetV2's core step.
contract DeployTestnetV2Harness is DeployTestnetV2 {
    function core(address deployer, address multisig, address feeTo) external returns (Core memory) {
        return _core(deployer, multisig, feeTo);
    }
}

/// @notice Exposes DeployRevenue's deploy step.
contract DeployRevenueHarness is DeployRevenue {
    function deploy(Treasury t, MarketFactory f, CoinVault v) external returns (RevenueDistributor, MarketBranding) {
        return _deploy(t, f, v);
    }
}

/// @notice Integration: the deploy scripts create CreatorDirectory (DeployTestnetV2) and MarketBranding
///         (DeployRevenue, which runs once the MarketFactory exists) with the MORE roles and no appointed role.
contract DeployPeripheryTest is RevenueBase {
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
    address internal constant SAFE = address(0x5AFE);

    /// @dev The core step deploys a CreatorDirectory with the deployment's timelock, the Flap Guardian and the
    ///      multisig as pauser, and no verifier, moderator or reporter.
    function test_coreDeploysTheCreatorDirectory() public {
        DeployTestnetV2Harness s = new DeployTestnetV2Harness();
        DeployTestnetV2.Core memory c = s.core(address(s), SAFE, SAFE);
        CreatorDirectory dir = c.directory;
        assertGt(address(dir).code.length, 0, "directory deployed");
        assertEq(dir.timelock(), address(c.timelock));
        assertEq(dir.timelock(), c.treasury.timelock());
        assertEq(dir.guardian(), FLAP_GUARDIAN);
        assertEq(dir.guardian(), c.treasury.guardian());
        assertEq(dir.pauser(), SAFE);
        assertEq(dir.verifier(), address(0));
        assertEq(dir.moderator(), address(0));
        assertEq(dir.reporter(), address(0));
    }

    function test_deployRevenueDeploysMarketBranding() public {
        DeployRevenueHarness s = new DeployRevenueHarness();
        (RevenueDistributor d, MarketBranding b) = s.deploy(treasury, factory, cv);
        assertEq(address(d.treasury()), address(treasury));
        assertEq(b.factory(), address(factory));
        assertEq(b.timelock(), treasury.timelock());
        assertEq(b.guardian(), treasury.guardian());
        assertEq(b.pauser(), treasury.pauser());
        assertEq(b.moderator(), address(0));
    }

    function test_factoryScriptChecksChainAndCoinAndWiresRoles() public {
        DeployMarketFactory script = new DeployMarketFactory();
        vm.chainId(56);
        vm.expectRevert("BSC testnet only");
        script.run();
        vm.chainId(97);
        vm.setEnv("MORE_REGISTRY", vm.toString(address(registry)));
        vm.setEnv("MORE_COIN_VAULT", vm.toString(address(cv)));
        vm.setEnv("MORE_GATEWAY", vm.toString(address(gateway)));
        vm.setEnv("MORE_SETTLEMENT_VAULT", vm.toString(address(sv)));
        vm.setEnv("MORE_LENS", vm.toString(address(lens)));
        vm.setEnv("MORE_COIN", vm.toString(address(0)));
        vm.expectRevert("wrong coin");
        script.run();
        vm.setEnv("MORE_COIN", vm.toString(address(stakeCoin)));
        MarketFactory deployed = script.run();
        assertEq(deployed.coin(), address(stakeCoin));
        assertEq(deployed.registry(), address(registry));
        assertEq(deployed.gateway(), address(gateway));
        assertEq(deployed.settlementVault(), address(sv));
        assertEq(deployed.lens(), address(lens));
        assertEq(deployed.riskConfig(), address(risk));
        assertEq(deployed.timelock(), address(timelock));
        assertEq(deployed.guardian(), guardian);
        assertEq(deployed.pauser(), multisig);
    }
}
