// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {Test} from "forge-std/Test.sol";
import {ICreatorDirectory} from "../../src/periphery/interfaces/ICreatorDirectory.sol";
import {MockBStock} from "../../src/mocks/MockBStock.sol";

contract CoreSmoke97Test is Test {
    ICreatorDirectory dir = ICreatorDirectory(address(bytes20(hex"dbd7d0411be8f0021bc5aded1acdb9666b40ccb8")));
    MockBStock stock = MockBStock(address(bytes20(hex"a6790371a1fa8dcfc12af74fbbc8b74dd878dd33")));
    address a = address(0xAb0101);
    address b = address(0xAb0102);

    function setUp() public {
        if (vm.envOr("SKIP_FORK", false)) vm.skip(true);
        vm.createSelectFork(
            vm.envOr("BSC_TESTNET_RPC_URL", string("https://bsc-testnet-rpc.publicnode.com")), 150_076_073
        );
        assertEq(block.chainid, 97);
    }

    function test_faucetCooldownAndSecondWallet() public {
        uint256 start = block.timestamp;
        uint256 beforeA = stock.balanceOf(a);
        vm.prank(a);
        stock.faucet();
        assertEq(stock.balanceOf(a), beforeA + 1000 ether);
        vm.prank(b);
        stock.faucet();
        vm.warp(start + 3599);
        vm.expectRevert(abi.encodeWithSelector(MockBStock.FaucetCooldown.selector, start + 3600));
        vm.prank(a);
        stock.faucet();
        vm.warp(start + 3600);
        vm.prank(a);
        stock.faucet();
        assertEq(stock.balanceOf(a), beforeA + 2000 ether);
    }

    function test_profileLifecycle() public {
        string memory n = "qa97_lifecycle_731";
        vm.prank(a);
        dir.setProfile(n, "", "");
        assertEq(dir.ownerOfUsername(n), a);
        assertFalse(dir.profileOf(a).verified);
        vm.expectRevert(ICreatorDirectory.UsernameTaken.selector);
        vm.prank(b);
        dir.setProfile(n, "", "");
        vm.prank(a);
        dir.clearProfile();
        assertEq(dir.ownerOfUsername(n), address(0));
        vm.prank(b);
        dir.setProfile(n, "", "");
        assertEq(dir.ownerOfUsername(n), b);
    }

    function test_badProfile() public {
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        vm.prank(a);
        dir.setProfile("X!", "", "");
    }

    function test_unprivilegedCallsFail() public {
        vm.expectRevert();
        vm.prank(a);
        dir.setVerified(a, true);
        vm.expectRevert();
        vm.prank(a);
        stock.mint(a, 1 ether);
    }
}
