// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultBase} from "./VaultBase.t.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";

/// @notice A StabilityPool with only dust staked (below `StabilityPool.DUST_DEPOSITS`, so it counts as having no
///         stakers and would only queue the reward) is skipped like an empty one: its share stays in the reserve.
contract VaultDustTest is VaultBase {
    uint256 internal constant DUST = 1e12;

    function test_DustOnlyMarketIsSkipped() public {
        assertEq(spB.DUST_DEPOSITS(), DUST);
        _intake();
        _stakeAll(carol, susdA, spA);
        // Dave stakes just under the dust line in market B.
        vm.startPrank(dave);
        susdB.approve(address(spB), DUST - 1);
        spB.deposit(DUST - 1);
        vm.stopPrank();
        assertEq(spB.totalDeposits(), DUST - 1);
        _setBoth(6000, 4000);

        vm.warp(block.timestamp + 1 days);
        uint256 due = RATE * 1 days;
        vm.expectEmit(address(cv));
        emit ICoinVault.MarketSkipped(address(poolB), due * 4000 / 10_000);
        (, uint256 distributed) = cv.drip();
        assertEq(distributed, due * 6000 / 10_000, "only A is paid");
        assertEq(mcoin.balanceOf(address(spB)), 0, "nothing queued in the dust-only market");
        _assertConserved();
    }

    function test_MarketAtTheDustLineIsPaid() public {
        _intake();
        _stakeAll(carol, susdA, spA);
        vm.startPrank(dave);
        susdB.approve(address(spB), DUST);
        spB.deposit(DUST);
        vm.stopPrank();
        _setBoth(6000, 4000);
        vm.warp(block.timestamp + 1 days);
        (uint256 released, uint256 distributed) = cv.drip();
        assertEq(distributed, released, "both markets paid");
        assertEq(mcoin.balanceOf(address(spB)), RATE * 1 days * 4000 / 10_000);
        _assertConserved();
    }
}
