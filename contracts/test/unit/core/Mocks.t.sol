// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "solady/auth/Ownable.sol";
import {MockBStock} from "../../../src/mocks/MockBStock.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";

/// @notice Testnet mocks (SPEC-CORE §15).
contract MocksTest is Test {
    address internal alice = address(uint160(0xC0DE0001 + 10));

    function test_bstock_faucet_and_owner() public {
        vm.warp(1_700_000_000);
        MockBStock b = new MockBStock("Mock NVIDIA bStock", "mNVDAB", address(this));
        assertEq(b.decimals(), 18);
        assertEq(b.uiMultiplier(), 1e18);
        assertEq(b.symbol(), "mNVDAB");
        vm.prank(alice);
        b.faucet();
        assertEq(b.balanceOf(alice), 1000e18);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(MockBStock.FaucetCooldown.selector, block.timestamp + 1 hours));
        b.faucet();
        vm.warp(block.timestamp + 1 hours);
        vm.prank(alice);
        b.faucet();
        vm.prank(alice);
        vm.expectRevert(Ownable.Unauthorized.selector);
        b.mint(alice, 1);
        vm.expectRevert(MockBStock.OutOfBounds.selector);
        b.setUiMultiplier(0.49e18);
        vm.expectRevert(MockBStock.OutOfBounds.selector);
        b.setUiMultiplier(2.01e18);
        b.setUiMultiplier(2e18);
        assertEq(b.uiMultiplier(), 2e18);
    }

    function test_feed_rounds_and_pushers() public {
        vm.warp(1_700_000_000);
        MockFeed f = new MockFeed(8, "MOCK NVDAB/USD", 130e8, address(this));
        (uint80 id, int256 a, uint256 st, uint256 up, uint80 ans) = f.latestRoundData();
        assertEq(id, 1);
        assertEq(a, 130e8);
        assertEq(st, up);
        assertEq(ans, 1);
        assertEq(f.decimals(), 8);
        vm.warp(block.timestamp + 100);
        f.pushPriceAt(131e8, block.timestamp - 50);
        (id, a,, up,) = f.latestRoundData();
        assertEq(id, 2);
        assertEq(up, block.timestamp - 50);
        vm.expectRevert(MockFeed.BadTimestamp.selector);
        f.pushPriceAt(131e8, block.timestamp - 51);
        vm.expectRevert(MockFeed.BadTimestamp.selector);
        f.pushPriceAt(131e8, block.timestamp + 1);
        vm.expectRevert(MockFeed.BadAnswer.selector);
        f.pushPrice(0);
        vm.prank(alice);
        vm.expectRevert(MockFeed.NotPusher.selector);
        f.pushPrice(1);
        f.setPusher(alice, true);
        vm.prank(alice);
        f.pushPrice(1);
        vm.expectRevert(MockFeed.UnknownRound.selector);
        f.getRoundData(99);
        (, a,,,) = f.getRoundData(1);
        assertEq(a, 130e8);
    }
}
