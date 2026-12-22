// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {DeployTestnetV2} from "../../../script/DeployTestnetV2.s.sol";

/// @notice Exposes the deploy script's role reader.
contract DeployTestnetV2Harness is DeployTestnetV2 {
    function role(string memory name, address fallback_, bool broadcast) external view returns (address) {
        return _role(name, fallback_, broadcast);
    }
}

/// @notice Review fix R8: a broadcast never falls back to the deployer for the multisig or the fee recipient.
contract DeployRolesTest is Test {
    DeployTestnetV2Harness internal h;
    address internal constant DEPLOYER = address(0xD3);
    address internal constant SAFE = address(0x5AFE);

    function setUp() public {
        h = new DeployTestnetV2Harness();
    }

    function test_R8_roles() public {
        string[2] memory names = ["MORE_MULTISIG", "MORE_FEE_RECIPIENT"];
        for (uint256 i; i < 2; ++i) {
            string memory name = names[i];
            vm.setEnv(name, "");
            vm.expectRevert(bytes(string.concat(name, " must be set explicitly to broadcast")));
            h.role(name, DEPLOYER, true);
            assertEq(h.role(name, DEPLOYER, false), DEPLOYER, "a dry run may default");

            vm.setEnv(name, vm.toString(SAFE));
            assertEq(h.role(name, DEPLOYER, true), SAFE);
            assertEq(h.role(name, DEPLOYER, false), SAFE);

            vm.setEnv(name, vm.toString(address(0)));
            vm.expectRevert(bytes(string.concat(name, " is the zero address")));
            h.role(name, DEPLOYER, true);
            vm.expectRevert(bytes(string.concat(name, " is the zero address")));
            h.role(name, DEPLOYER, false);
            vm.setEnv(name, "");
        }
    }
}
