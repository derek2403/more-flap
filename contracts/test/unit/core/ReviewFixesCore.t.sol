// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {IStabilityPool} from "../../../src/interfaces/IStabilityPool.sol";
import {MockPool} from "../../utils/MockPool.sol";

/// @notice Regression tests for the 2026-12-10 review findings on the core (BUILD-NOTES "Review fixes").
contract ReviewFixesCoreTest is CoreFixture {
    MockPool internal mp;
    StabilityPool internal s;
    DollarToken internal d;

    function setUp() public override {
        super.setUp();
        mp = new MockPool(address(risk), address(stock), vault);
        d = DollarToken(LibClone.clone(address(new DollarToken())));
        d.initialize(address(mp), "MORE Dollar T", "sUSD-T");
        s = StabilityPool(LibClone.clone(address(new StabilityPool())));
        s.initialize(address(mp), address(d), address(stock), address(usd));
        mp.wire(address(s), address(d));
    }

    function _give(address who, uint256 amount) internal {
        mp.mintDollar(who, amount);
        vm.prank(who);
        d.approve(address(s), type(uint256).max);
    }

    // ------------------------------------------------------------------
    // R-04: 1-wei top-ups must not keep restarting a reward stream
    // ------------------------------------------------------------------

    function test_R04_dustTopUpsCannotStallStream() public {
        _give(alice, 1000e18);
        vm.prank(alice);
        s.deposit(1000e18);
        _give(keeper, 300e18);
        vm.prank(keeper);
        s.addReward(300e18);
        uint256 finish0 = s.streamOf(0).periodFinish;

        _give(bob, 100);
        for (uint256 h; h < 71; ++h) {
            vm.warp(block.timestamp + 1 hours);
            vm.prank(bob);
            s.addReward(1);
        }
        assertLe(s.streamOf(0).periodFinish, finish0 + 1, "finish barely moves");
        vm.warp(finish0 + 1);
        vm.prank(alice);
        s.claim(alice); // releases
        StabilityPool.Stream memory st = s.streamOf(0);
        assertEq(st.remaining, 0, "everything released by the original finish");
        assertApproxEqAbs(d.balanceOf(alice), 300e18 + 71, 1e6, "alice got the whole reward");
    }

    function test_R04_largeTopUpStillStreamsOverAboutAPeriod() public {
        _give(alice, 1000e18);
        vm.prank(alice);
        s.deposit(1000e18);
        _give(keeper, 600e18);
        vm.prank(keeper);
        s.addReward(300e18);
        vm.warp(block.timestamp + 3 days - 1 hours);
        vm.prank(keeper);
        s.addReward(300e18);
        uint256 left = s.streamOf(0).periodFinish - block.timestamp;
        assertGt(left, 2.9 days, "a new large reward is not released at once");
        assertLe(left, 3 days);
    }

    // ------------------------------------------------------------------
    // R-13: the timelock may have no outside admin, and loosening stops if the Guardian's veto is removed
    // ------------------------------------------------------------------

    function test_R13_timelockWithOutsideAdminRejected() public {
        address[] memory props = new address[](2);
        (props[0], props[1]) = (multisig, guardian);
        address[] memory execs = new address[](1);
        TimelockController tl = new TimelockController(1 days, props, execs, address(this));
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new Treasury(address(tl), guardian, multisig, feeTo, _defaultFees());
        TimelockController tl2 = new TimelockController(1 days, props, execs, multisig);
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new Treasury(address(tl2), guardian, multisig, feeTo, _defaultFees());
    }

    function test_R13_guardianVetoRemovedStopsLoosening() public {
        assertTrue(risk.guardianVetoIntact());
        vm.startPrank(address(timelock));
        risk.setSpWithdrawDelay(address(stock), 60); // works while the veto is intact
        timelock.revokeRole(timelock.CANCELLER_ROLE(), guardian);
        assertFalse(risk.guardianVetoIntact());
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        risk.setSpWithdrawDelay(address(stock), 0);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        treasury.setFeeRecipient(alice);
        timelock.grantRole(timelock.CANCELLER_ROLE(), guardian);
        risk.setSpWithdrawDelay(address(stock), 0);
        vm.stopPrank();
        // tightening by the pauser never depends on it
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        assertTrue(registry.globalMintPaused());
    }

    /// @dev The two-way setters loosen with a raw timelock check; they too must stop while the veto is removed.
    function test_R13_twoWayLooseningNeedsGuardianVeto() public {
        // Tighten first (pauser), so each setter has something to loosen back.
        vm.startPrank(multisig);
        risk.setListed(address(stock), false);
        risk.setCeiling(address(stock), 1.5e18);
        risk.setMarketValueCap(address(stock), uint128(CAP / 2));
        vm.stopPrank();

        vm.startPrank(address(timelock));
        timelock.revokeRole(timelock.PROPOSER_ROLE(), guardian);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        risk.setListed(address(stock), true);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        risk.setCeiling(address(stock), 2.1e18);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        risk.setMarketValueCap(address(stock), uint128(CAP));
        // Tightening by the timelock still works without the veto.
        risk.setMarketValueCap(address(stock), uint128(CAP / 4));

        timelock.grantRole(timelock.PROPOSER_ROLE(), guardian);
        risk.setListed(address(stock), true);
        risk.setCeiling(address(stock), 2.1e18);
        risk.setMarketValueCap(address(stock), uint128(CAP));
        vm.stopPrank();
        assertTrue(risk.config(address(stock)).listed);
        assertEq(risk.maxMarketValueUsd(address(stock)), CAP);
        // non-timelock callers still get NotAuthorized
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        risk.setListed(address(stock), true);
    }
}
