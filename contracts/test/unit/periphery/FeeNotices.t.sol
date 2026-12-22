// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {TradingFees} from "../../../src/libraries/TradingFees.sol";

/// @notice Platform fee changes (decision M5) and fee notice expiry and validity (decision M6).
contract FeeNoticesTest is MarketFactoryBase {
    address internal p;

    function _configured(uint8 fee, uint8 staker) internal returns (address q) {
        vm.prank(alice);
        q = factory.createWithFees(address(stock), Tier.X1_5, 100e18, 25e18, 0, 8, 6, fee, staker);
    }

    function _rates(address q) internal view returns (uint16 staker, uint8 creatorFee_, uint8 platform) {
        (staker,) = registry.tradeFee(q, true);
        (, creatorFee_) = registry.creatorFee(q);
        platform = registry.platformFee(q);
    }

    function _status(address q) internal view returns (IMarketFactory.NoticeStatus s) {
        (s,,,,) = lens.feeNoticeStatus(address(factory), q);
    }

    function _setPlatform(address q, uint8 platform) internal {
        vm.prank(address(timelock));
        registry.setPlatformFee(q, platform);
    }

    // ---------------------------------------------------------------- M5: platform fee changes

    function test_platform_raise_cuts_the_creator_fee_not_the_stakers() public {
        p = _configured(15, 15); // 15 + 15 + 10 = 40
        vm.expectEmit(true, false, false, true, address(registry));
        emit IMarketRegistry.MarketFeesSet(p, 15, 10, 15);
        _setPlatform(p, 15);
        (uint16 s, uint8 c, uint8 pl) = _rates(p);
        assertEq(s, 15);
        assertEq(c, 10);
        assertEq(pl, 15);
    }

    function test_platform_cut_raises_the_staker_share_to_the_floor() public {
        p = _configured(0, 10); // 10 + 0 + 10 = 20
        vm.expectEmit(true, false, false, true, address(registry));
        emit IMarketRegistry.MarketFeesSet(p, 15, 0, 5);
        _setPlatform(p, 5);
        (uint16 s, uint8 c, uint8 pl) = _rates(p);
        assertEq(s, 15);
        assertEq(c, 0);
        assertEq(pl, 5);
    }

    function test_creator_settings_no_longer_block_the_timelock() public {
        // The review's two blocking examples now pass.
        p = _configured(0, 10);
        _setPlatform(p, 5);
        address q = _configured(15, 15);
        _setPlatform(q, 11);
        _setPlatform(q, 15);
        (uint16 s, uint8 c,) = _rates(q);
        assertEq(s, 15);
        assertEq(c, 10);
    }

    function test_platform_fee_reverts_only_without_a_valid_combination() public {
        p = _configured(0, 30); // 30 + 0 + 10 = 40: no creator fee left to cut
        vm.startPrank(address(timelock));
        vm.expectRevert(IMarketRegistry.NoValidFees.selector);
        registry.setPlatformFee(p, 11);
        vm.expectRevert(IMarketRegistry.NoValidFees.selector);
        registry.setPlatformFee(p, 15);
        registry.setPlatformFee(p, 5);
        vm.stopPrank();
        (uint16 s, uint8 c, uint8 pl) = _rates(p);
        assertEq(s, 30, "the staker share is never cut");
        assertEq(c, 0);
        assertEq(pl, 5);
    }

    function test_platform_fee_bounds_and_states() public {
        p = _configured(5, 15);
        vm.startPrank(address(timelock));
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.setPlatformFee(p, 4);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.setPlatformFee(p, 16);
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert();
        registry.setPlatformFee(p, 10);
        // A standard market has no configured fees.
        address std = _openTier(bob, Tier.X2);
        vm.prank(address(timelock));
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.setPlatformFee(std, 10);
        // A closing market is frozen.
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(address(timelock));
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.setPlatformFee(p, 10);
    }

    function testFuzz_platform_fee_adjustment(uint8 sSeed, uint8 cSeed, uint8 pSeed) public {
        uint8 s = uint8(bound(sSeed, 10, 30));
        uint8 c = uint8(bound(cSeed, 0, 15));
        vm.assume(TradingFees.valid(s, c, 10));
        uint8 np = uint8(bound(pSeed, 5, 15));
        p = _configured(c, s);
        uint256 total = uint256(s) + c + np;
        vm.prank(address(timelock));
        if (uint256(s) + np > 40) {
            vm.expectRevert(IMarketRegistry.NoValidFees.selector);
            registry.setPlatformFee(p, np);
            return;
        }
        registry.setPlatformFee(p, np);
        (uint16 s2, uint8 c2, uint8 p2) = _rates(p);
        assertEq(p2, np);
        assertTrue(TradingFees.valid(s2, c2, p2), "result is valid");
        assertGe(s2, s, "staker share never cut");
        assertLe(c2, c, "creator fee never raised");
        assertEq(uint256(s2) - s, total < 20 ? 20 - total : 0, "staker raised by the shortfall only");
        assertEq(uint256(c) - c2, total > 40 ? total - 40 : 0, "creator cut by the excess only");
    }

    // ---------------------------------------------------------------- M6: fee notices

    function test_notice_window_boundaries() public {
        p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFee(p, 8);
        (, uint64 at) = factory.feeNotice(p);
        assertEq(at, block.timestamp + 7 days);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Pending));

        vm.warp(at - 1);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.applyFee(p);

        vm.warp(at);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Ready));
        vm.warp(uint256(at) + factory.FEE_NOTICE_WINDOW());
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Ready), "last second still applies");
        vm.prank(carol);
        factory.applyFee(p);
        (, uint8 c,) = _rates(p);
        assertEq(c, 8);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.None));
    }

    function test_notice_expires_and_can_be_filed_again() public {
        p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFees(p, 12, 13);
        (, uint64 at) = factory.feeNotice(p);
        vm.warp(uint256(at) + 7 days + 1);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Expired));
        vm.expectRevert(IMarketFactory.FeeNoticeExpired.selector);
        factory.applyFee(p);
        // 400 days later it is still void (the review's case).
        vm.warp(uint256(at) + 400 days);
        vm.expectRevert(IMarketFactory.FeeNoticeExpired.selector);
        factory.applyFee(p);
        (uint16 s, uint8 c,) = _rates(p);
        assertEq(s, 15);
        assertEq(c, 5);

        _fresh();
        vm.prank(alice);
        factory.changeFees(p, 12, 13);
        (, at) = factory.feeNotice(p);
        assertEq(at, block.timestamp + 7 days, "a new notice restarts the 7 days");
        vm.warp(at);
        factory.applyFee(p);
        (s, c,) = _rates(p);
        assertEq(s, 13);
        assertEq(c, 12);
    }

    function test_notice_invalidated_by_a_platform_change() public {
        p = _configured(5, 15); // 15 + 5 + 10
        vm.prank(alice);
        factory.changeFee(p, 15); // notice: 15 + 15 + 10 = 40
        _setPlatform(p, 15); // current 15 + 5 + 15 = 35 stays valid; the notice would be 45
        (, uint64 at) = factory.feeNotice(p);
        vm.warp(at);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Invalid));
        vm.expectRevert(IMarketFactory.FeeNoticeInvalid.selector);
        factory.applyFee(p);

        // The creator files a fitting notice.
        vm.prank(alice);
        factory.changeFee(p, 10);
        (, at) = factory.feeNotice(p);
        vm.warp(at);
        factory.applyFee(p);
        (uint16 s, uint8 c, uint8 pl) = _rates(p);
        assertEq(s + c + pl, 40);
        assertEq(c, 10);
    }

    function test_notice_still_applies_when_the_platform_change_keeps_it_valid() public {
        p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFee(p, 8); // 15 + 8 + 10 = 33
        _setPlatform(p, 12); // notice would be 35
        (, uint64 at) = factory.feeNotice(p);
        vm.warp(at);
        factory.applyFee(p);
        (, uint8 c, uint8 pl) = _rates(p);
        assertEq(c, 8);
        assertEq(pl, 12);
    }

    function test_notice_cleared_on_close_and_absent_after_takeover() public {
        p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFee(p, 9);
        vm.prank(alice);
        factory.requestClose(p);
        (, uint64 at) = factory.feeNotice(p);
        assertEq(at, 0);
        assertEq(factory.pendingStaker(p), 0);
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.None));
        vm.prank(bob);
        factory.takeOver(p);
        (, at) = factory.feeNotice(p);
        assertEq(at, 0, "the new creator starts with no notice");
        vm.warp(block.timestamp + 7 days);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.applyFee(p);
        (, uint8 c,) = _rates(p);
        assertEq(c, 5);
    }

    function test_notice_cleared_by_an_emergency_close() public {
        p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFee(p, 9);
        vm.prank(guardian);
        factory.emergencyClose(p);
        (, uint64 at) = factory.feeNotice(p);
        assertEq(at, 0);
    }

    function test_notice_status_view_reports_rates_and_window() public {
        p = _configured(5, 15);
        (IMarketFactory.NoticeStatus st, uint8 fee, uint8 staker, uint64 eff, uint64 exp) =
            lens.feeNoticeStatus(address(factory), p);
        assertEq(uint8(st), 0);
        assertEq(fee, 0);
        assertEq(eff, 0);
        vm.prank(alice);
        factory.changeFees(p, 11, 12);
        (st, fee, staker, eff, exp) = lens.feeNoticeStatus(address(factory), p);
        assertEq(uint8(st), uint8(IMarketFactory.NoticeStatus.Pending));
        assertEq(fee, 11);
        assertEq(staker, 12);
        assertEq(eff, block.timestamp + 7 days);
        assertEq(exp, eff + 7 days);
    }
}
