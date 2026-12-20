// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

/// @notice Build checks: Flap's base files under `src/flap/` are byte-identical to the previous version's check
///         (flap-sh FlapPoolLaunchVaultExample, commit 29334f6), and every deployable contract fits the EIP-170 limit.
contract BuildTest is Test {
    /// @dev EIP-170 runtime code limit.
    uint256 internal constant MAX_RUNTIME = 24_576;
    /// @dev SPEC-V2 §9.2: the pool stays under 24,500 bytes (the limit moved from 24,000 for settlement).
    uint256 internal constant MAX_POOL_RUNTIME = 24_500;

    function _check(string memory f, bytes32 h) internal view {
        assertEq(keccak256(vm.readFileBinary(string.concat("src/flap/", f))), h, f);
    }

    function test_flapBasesUnmodified() public view {
        _check("DirectLaunchVaultBase.sol", 0xd317cf25183d218114902ad1d4de1e9601b795841b104ad1aafcc53563027ea4);
        _check("DirectLaunchVaultFactoryBase.sol", 0x5bac0b56a7508a4e77ae8203c9daa9e63939fe7da11381751b1bd71d7757846f);
        _check("Distribution.sol", 0x479e6eee24572a02299ddc0e7176c3716891c065948e1c6cfdbf0b0b50c6df07);
        _check("IDividend.sol", 0x8f5f4ff5eb8fe37fc361aed66607ab9869393f40600944196ce440c7542c2f6b);
        _check("ILaunchVaultSpec.sol", 0xfd644c4db60900d0abd2bdb3b45d7e2c0759fa0428cedb6d4045d38fa2c6c4bb);
        _check("ILauncher.sol", 0x198b9e654c7970aed9aa415bb635d5de757cfd3509acc2098db57c29ff647a53);
        _check("IPortal.sol", 0xe5f6ba948acf4469adc35cec35245970b7718639453db42daa0415cf130835c4);
        _check("IStrategy.sol", 0xaa5da444ebc8bbf0ed1fea4ea3bb0445698096bbe82f59748fe36c58703b7182);
        _check("IVaultSchemas.sol", 0xf3242a2b649f0e2e636156d00a162cfc94d2d279ea2d1487bcd5ab15a7fcbef5);
        _check("LaunchExtensionHelper.sol", 0x22fa23d0462249876f8bb842d1897445b737d383e122fa7d800ed997b431665f);
        _check("LaunchVaultAddresses.sol", 0xe378128e753633c2602eb73f1754e7d92545b562e58b16f145bbd075b6758526);
        _check("LauncherBase.sol", 0x32b7bd95204399b2e8f742c5d37c553a0c56073549f964e092c6a123a44c96bd);
        _check("LauncherFactoryBase.sol", 0x6f92a462f3cc5e92cb0aab27deca155726f1582a31275c1db822377eaed79825);
        _check("LauncherHelper.sol", 0x5389fbce6c66eca84936d09556a38ecbd632907b07c4720a5d9b66ebb3dc249d);
    }

    function test_deployableContractsFitTheSizeLimit() public view {
        string[19] memory names = [
            "LeveragePool.sol:LeveragePool",
            "StabilityPool.sol:StabilityPool",
            "DollarToken.sol:DollarToken",
            "LeverageToken.sol:LeverageToken",
            "MarketRegistry.sol:MarketRegistry",
            "MarketLens.sol:MarketLens",
            "RiskConfig.sol:RiskConfig",
            "Treasury.sol:Treasury",
            "RevenueDistributor.sol:RevenueDistributor",
            "MoreGateway.sol:MoreGateway",
            "SettlementVault.sol:SettlementVault",
            "MarketFactory.sol:MarketFactory",
            "CoinLauncher.sol:CoinLauncher",
            "CoinLauncherFactory.sol:CoinLauncherFactory",
            "CoinVault.sol:CoinVault",
            "FounderVesting.sol:FounderVesting",
            "CoinVaultFactory.sol:CoinVaultFactory",
            "CoinVaultInfo.sol:CoinVaultInfo",
            "CoinVaultSchema.sol:CoinVaultSchema"
        ];
        for (uint256 i; i < names.length; ++i) {
            uint256 n = vm.getDeployedCode(names[i]).length;
            assertGt(n, 0, names[i]);
            assertLt(n, MAX_RUNTIME + 1, names[i]);
        }
    }

    function test_poolStaysUnderSpecLimit() public view {
        assertLt(vm.getDeployedCode("LeveragePool.sol:LeveragePool").length, MAX_POOL_RUNTIME);
    }
}
