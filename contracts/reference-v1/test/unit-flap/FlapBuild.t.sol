// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

/// @notice Flap's base contracts are byte-identical to `flap-sh/FlapPoolLaunchVaultExample@29334f6` (TEST-PLAN
///         U-X01), and every Flap-side runtime stays under 24,000 bytes (U-X03).
contract FlapBuildTest is Test {
    function _check(string memory f, bytes32 h) internal view {
        assertEq(keccak256(vm.readFileBinary(string.concat("src/flap/", f))), h, f);
    }

    function test_UX01_flapBasesUnmodified() public view {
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

    function test_UX03_sizes() public view {
        string[12] memory names = [
            "FlapConfig.sol:FlapConfig",
            "LaunchMath.sol:LaunchMath",
            "LauncherInfo.sol:LauncherInfo",
            "LauncherOpen.sol:LauncherOpen",
            "MarketLauncherFactory.sol:MarketLauncherFactory",
            "MarketLauncher.sol:MarketLauncher",
            "MarketVaultFactory.sol:MarketVaultFactory",
            "MarketVault.sol:MarketVault",
            "VaultCycleLib.sol:VaultCycleLib",
            "MarketVaultInfo.sol:MarketVaultInfo",
            "MarketRouter.sol:MarketRouter",
            "MockSwapRouter.sol:MockSwapRouter"
        ];
        for (uint256 i; i < names.length; ++i) {
            uint256 n = vm.getDeployedCode(names[i]).length;
            assertGt(n, 0, names[i]);
            assertLt(n, 24_000, names[i]);
        }
    }
}
