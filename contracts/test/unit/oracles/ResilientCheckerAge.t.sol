// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ResilientFeed} from "../../../src/oracles/ResilientFeed.sol";
import {MockFeed} from "../../../src/mocks/MockFeed.sol";

/// @notice How old the source that checks the returned price may be in ResilientFeed's live tier, where
///         `updatedAt` is only the returned source's own time.
contract ResilientCheckerAgeTest is Test {
    uint256 internal constant T0 = 1_700_000_000;

    /// @dev The fork test's setup (main 1 day, pivot 2 h, fallback 4 days, bounds 5%). The pivot is 3 h old, so
    ///      it is out of the live tier. Rule 3 then accepts a main 4.9% above a fallback price that is 3.5 days
    ///      old, and the answer carries main's fresh time: a pool would mint at it. The pivot is capped at
    ///      `MAX_PIVOT_AGE` (1 day) when it checks main; the fallback, which checks main in rule 3, is not.
    function test_liveRule3_fallbackDaysOldChecksMain_answerLooksFresh() public {
        vm.warp(T0);
        MockFeed main = new MockFeed(8, "MAIN", 100e8, address(this));
        MockFeed pivot = new MockFeed(8, "PIVOT", 100e8, address(this));
        MockFeed fb = new MockFeed(8, "FALLBACK", 100e8, address(this));
        ResilientFeed r = new ResilientFeed(
            "R", address(main), address(pivot), address(fb), [uint256(1 days), 2 hours, 4 days], 0.95e18, 1.05e18
        );
        vm.warp(T0 + 3.5 days - 3 hours);
        pivot.pushPrice(104.9e8);
        vm.warp(T0 + 3.5 days);
        main.pushPrice(104.9e8);
        (uint256 price, uint256 at, ResilientFeed.Choice c, bool live) = r.read();
        assertEq(uint256(c), uint256(ResilientFeed.Choice.MainCheckedByFallback));
        assertTrue(live);
        assertEq(price, 104.9e18);
        assertEq(at, block.timestamp, "main's time, although the check used a 3.5-day-old price");
        assertGt(r.fallbackMaxAge(), r.MAX_PIVOT_AGE(), "the fallback's max age is not capped");
    }
}
