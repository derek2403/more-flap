// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {MarketLens} from "../../../src/core/MarketLens.sol";
import {MarketRegistry} from "../../../src/core/MarketRegistry.sol";

/// @notice Second review of the markets fixes: a takeover cannot shrink a slot's growing bond, the lens campaign rate
///         uses the StabilityPool's dust threshold, and the fee notice status matches what `applyFee` does.
contract MarketsReviewTest is MarketFactoryBase {
    uint256 internal constant BPS_ = 10_000;

    /// @dev Funds `who` with exactly `bond` coin and the opening stock, then opens a 2x market.
    function _openFunded(address who) internal returns (address p, uint256 bond) {
        bond = factory.stakeFor(address(stock));
        stakeCoin.mint(who, bond);
        stock.mint(who, LEV + DOL);
        vm.startPrank(who);
        stakeCoin.approve(address(factory), bond);
        stock.approve(address(factory), LEV + DOL);
        p = factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.stopPrank();
    }

    /// @dev `who` takes over `p`, approving and holding exactly the takeover bond.
    function _takeOverFunded(address who, address p) internal returns (uint256 bond) {
        bond = factory.takeOverStake(p);
        stakeCoin.mint(who, bond);
        vm.startPrank(who);
        stakeCoin.approve(address(factory), bond);
        factory.takeOver(p);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ takeover and the growing bond

    /// PoC: before the fix a takeover locked the plain `launchStake`, so a squatter could open each pool at the
    /// growing bond, close it and take it over at once from a second wallet, and hold all 16 slots of a stock for
    /// 16 x launchStake instead of the 46 x launchStake the growing bond asks for.
    function test_takeover_cannot_shrink_the_growing_bond() public {
        address squatter = acct(500);
        address second = acct(501);
        uint256 expected;
        for (uint256 i; i < 16; ++i) {
            (address p, uint256 bond) = _openFunded(squatter);
            assertEq(bond, STAKE * (BPS_ + 2500 * i) / BPS_);
            vm.prank(squatter);
            factory.requestClose(p);
            uint256 again = _takeOverFunded(second, p);
            assertEq(again, bond, "a takeover locks what opening this slot costs now");
            assertEq(_info(p).stake, again);
            expected += bond;
        }
        assertEq(registry.activeCount(address(stock)), 16);
        // 16 plain stakes plus 25% x (0 + 1 + ... + 15).
        assertEq(expected, STAKE * 16 + STAKE / 4 * 120);
        assertEq(factory.totalStaked(), expected, "16 slots still cost the summed growing bond");
        assertEq(stakeCoin.balanceOf(squatter), expected, "the opener got back exactly its bonds");
        _assertStakeBooks();
    }

    function test_takeover_bond_follows_the_slot_count_now() public {
        (address p1, uint256 b1) = _openFunded(acct(100)); // 1x
        _openFunded(acct(101)); // 1.25x
        _openFunded(acct(102)); // 1.5x
        assertEq(b1, STAKE);
        // p1 was opened first, but its slot is now one of three: taking it over costs what the third pool cost.
        assertEq(factory.takeOverStake(p1), STAKE * 3 / 2);
        vm.prank(acct(100));
        factory.requestClose(p1);
        // The step and the stake change before the takeover: the new bond uses the new settings and the old
        // creator still gets back exactly what it locked.
        vm.startPrank(address(timelock));
        factory.setSlotStepBps(10_000);
        factory.setLaunchStake(2 * STAKE);
        vm.stopPrank();
        assertEq(factory.takeOverStake(p1), 2 * STAKE * 3);
        uint256 bond = _takeOverFunded(carol, p1);
        assertEq(bond, 6 * STAKE);
        assertEq(_info(p1).stake, bond);
        assertEq(stakeCoin.balanceOf(acct(100)), b1, "old creator refunded its own bond");
        _assertStakeBooks();

        // The new creator gets back exactly the takeover bond at settlement.
        vm.prank(guardian);
        factory.emergencyClose(p1);
        _fresh();
        factory.settle(p1);
        assertEq(stakeCoin.balanceOf(carol), bond);
        _assertStakeBooks();
    }

    function test_takeover_bond_of_a_lone_pool_is_the_plain_stake() public {
        (address p,) = _openFunded(acct(100));
        assertEq(factory.takeOverStake(p), STAKE);
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.takeOverStake(address(0xBEEF));
    }

    // ------------------------------------------------------------------ slots held by other registry creators

    /// Residual (governance-gated, documented): a registry creator other than the factory pays no bond and needs no
    /// seed, so it can fill all 16 slots of a stock at the cost of gas. The factory then cannot open that stock.
    /// Every such pool stays removable: the timelock settles it into the real SettlementVault, even unseeded.
    function test_other_creator_fills_slots_for_free_and_the_timelock_clears_them() public {
        address[] memory made = new address[](16);
        for (uint256 i; i < 16; ++i) {
            made[i] = _create(Tier.X2, true, bytes32(i + 1)).pool;
            assertEq(registry.closerOf(made[i]), address(0));
        }
        assertEq(registry.activeCount(address(stock)), 16);
        stakeCoin.mint(dave, 10 * STAKE);
        stock.mint(dave, LEV + DOL);
        vm.startPrank(dave);
        stakeCoin.approve(address(factory), type(uint256).max);
        stock.approve(address(factory), LEV + DOL);
        vm.expectRevert(MarketRegistry.TooManyPools.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.stopPrank();

        // The factory, as the current closer, has no record of them; the timelock removes one directly.
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.settle(made[0]);
        vm.prank(address(timelock));
        registry.settleMarket(made[0], address(sv), 0);
        assertEq(registry.activeCount(address(stock)), 15);
        vm.prank(dave);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        assertEq(registry.activeCount(address(stock)), 16);
    }

    // ------------------------------------------------------------------ lens: campaign rate and dust

    /// Integration: the StabilityPool refunds campaign time to the sponsor while deposits are below
    /// `DUST_DEPOSITS`, so the lens must not advertise the campaign rate to such a pool.
    function test_lens_campaign_rate_ignores_dust_deposits() public {
        address p = _open(alice);
        _approveHolder(alice);
        vm.prank(alice);
        stakeCoin.approve(address(factory), type(uint256).max);
        uint256 dust = sp.DUST_DEPOSITS();
        _stake(alice, dust - 1);
        vm.prank(alice);
        factory.fundCampaign(p, 1000e18, 10 days);

        MarketLens.MarketView memory m = lens.marketView(p);
        assertEq(m.totalStaked, dust - 1);
        assertEq(m.extraRewardRate, 0, "dust stakers earn no campaign");

        _stake(alice, 1);
        m = lens.marketView(p);
        assertEq(m.extraRewardRate, uint256(1000e18) * 1e18 / 10 days, "real stakers see the campaign rate");
    }

    // ------------------------------------------------------------------ lens: fee notice status

    function _configured(uint8 fee, uint8 staker) internal returns (address q) {
        vm.prank(alice);
        q = factory.createWithFees(address(stock), Tier.X1_5, 100e18, 25e18, 0, 8, 6, fee, staker);
    }

    function _status(address q) internal view returns (IMarketFactory.NoticeStatus s) {
        (s,,,,) = lens.feeNoticeStatus(address(factory), q);
    }

    /// A platform fee change that voids a notice is shown at once, so the creator can file again without first
    /// waiting out the 7 days for a notice that can never apply.
    function test_notice_status_shows_invalid_while_pending() public {
        address p = _configured(5, 15);
        vm.prank(alice);
        factory.changeFee(p, 15); // notice: 15 + 15 + 10 = 40
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Pending));
        vm.prank(address(timelock));
        registry.setPlatformFee(p, 15); // the notice would now total 45
        assertEq(uint8(_status(p)), uint8(IMarketFactory.NoticeStatus.Invalid));
    }

    /// The lens says `Ready` exactly when `applyFee` succeeds, at any time and after any platform fee.
    function testFuzz_notice_status_matches_applyFee(uint8 feeSeed, uint8 stakerSeed, uint8 platformSeed, uint32 dt)
        public
    {
        address p = _configured(5, 15);
        uint8 fee = uint8(bound(feeSeed, 0, 15));
        uint8 staker = uint8(bound(stakerSeed, 10, 30));
        uint256 total = uint256(fee) + staker + 10;
        vm.assume(total >= 20 && total <= 40);
        vm.prank(alice);
        factory.changeFees(p, fee, staker);
        (, uint64 at) = factory.feeNotice(p);
        if (at == 0) return; // an immediate change
        vm.prank(address(timelock));
        try registry.setPlatformFee(p, uint8(bound(platformSeed, 5, 15))) {} catch {}
        vm.warp(block.timestamp + bound(dt, 0, 20 days));
        IMarketFactory.NoticeStatus st = _status(p);
        (bool ok,) = address(factory).call(abi.encodeCall(factory.applyFee, (p)));
        assertEq(ok, st == IMarketFactory.NoticeStatus.Ready, "Ready iff applyFee passes");
        if (st == IMarketFactory.NoticeStatus.Pending) assertLt(block.timestamp, at);
        if (st == IMarketFactory.NoticeStatus.Expired) assertGt(block.timestamp, uint256(at) + 7 days);
    }
}
