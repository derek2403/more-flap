// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {RevenueBase, FakePool} from "./RevenueBase.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {RevenueDistributor} from "../../../src/revenue/RevenueDistributor.sol";
import {FounderBudget} from "../../../src/revenue/FounderBudget.sol";
import {ProtocolReserve} from "../../../src/revenue/ProtocolReserve.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {Tier} from "../../../src/core/MoreTypes.sol";
import {Vm} from "forge-std/Vm.sol";

/// @notice Review fixes R1-R6 of the revenue contracts (DECISIONS.md, section REVENUE).
contract RevenueFixesTest is RevenueBase {
    // ------------------------------------------------------------------
    // R1: a retired distributor can still turn its pending stock into the buyback budget
    // ------------------------------------------------------------------

    function test_R1_retiredDistributorStillConverts() public {
        _trade();
        assertEq(dist.pendingBuyback(asset), PART);
        RevenueDistributor next = new RevenueDistributor(treasury, factory, cv);
        _asTimelock();
        treasury.setRevenueDistributor(address(next));
        vm.prank(multisig);
        uint256 got = dist.convert(asset, PART, PART, block.timestamp);
        assertEq(got, PART);
        assertEq(dist.pendingBuyback(asset), 0);
        assertEq(cv.marketBudget(), PART);
        assertEq(cv.marketBuybackBnb(), PART);
        assertEq(cv.unbookedBnb(), 0, "never booked as tax");
        _balanced();
    }

    function test_R1_disabledDistributorStillConverts() public {
        _trade();
        _asTimelock();
        treasury.setRevenueDistributor(address(0));
        vm.prank(guardian);
        dist.convert(asset, PART, 1, block.timestamp);
        assertEq(cv.marketBudget(), PART);
        _balanced();
    }

    /// @dev A donation lands in the market budget only: not booked as tax, never split with MORE, not rescuable.
    function test_R1_anyoneMayFundTheMarketBudget() public {
        address donor = makeAddr("donor");
        vm.deal(donor, 2 ether);
        vm.prank(donor);
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.fundBuyback();
        vm.expectEmit(address(cv));
        emit ICoinVault.BuybackFunded(donor, 1 ether);
        vm.prank(donor);
        cv.fundBuyback{value: 1 ether}();
        assertEq(cv.marketBudget(), 1 ether);
        assertEq(cv.unbookedBnb(), 0);
        uint256 before = feeTo.balance;
        cv.cycle();
        assertEq(feeTo.balance, before, "nothing split to MORE");
        assertEq(cv.taxInfo().bnbReceived, 0);
        address flapGuardian = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;
        vm.prank(flapGuardian);
        vm.expectRevert(ICoinVault.RescueBooked.selector);
        cv.rescue(address(0), donor, 1);
        vm.prank(multisig);
        cv.buybackMarket(1 ether, 1);
        assertEq(cv.marketBudget(), 0);
    }

    // ------------------------------------------------------------------
    // R2: the creator fee while a market is closing
    // ------------------------------------------------------------------

    function test_R2_creatorCloseKeepsCreditingTheCreator() public {
        uint256 x = _trade();
        vm.prank(alice);
        factory.requestClose(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Creator));
        uint256 credit = dist.claimable(alice, asset);
        uint256 risk = dist.reserve(asset);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        uint256 creditGain = dist.claimable(alice, asset) - credit;
        assertGt(creditGain, 0, "creator credited while closing at its own request");
        // Standard split: creator 30% and reserve 10% of the same eligible fee.
        assertApproxEqAbs(creditGain, 3 * (dist.reserve(asset) - risk), 3);
        _balanced();
    }

    function test_R2_closeForCauseSendsCreatorPartToReserve() public {
        uint256 x = _trade();
        vm.prank(guardian);
        factory.emergencyClose(p);
        assertEq(uint8(_info(p).reason), uint8(IMarketFactory.CloseReason.Emergency));
        uint256 credit = dist.claimable(alice, asset);
        uint256 risk = dist.reserve(asset);
        uint256 buy = dist.pendingBuyback(asset);
        uint256 toMore = stock.balanceOf(feeTo);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertEq(dist.claimable(alice, asset), credit, "no credit while closing for cause");
        uint256 riskGain = dist.reserve(asset) - risk;
        uint256 buyGain = dist.pendingBuyback(asset) - buy;
        // Reserve gets its own 10% plus the creator's 30%; the buyback keeps its 30%.
        assertApproxEqAbs(riskGain * 3, buyGain * 4, 4);
        // MORE's retained part is what it would keep with a credited creator: not the creator's slice.
        uint256 moreGain = stock.balanceOf(feeTo) - toMore;
        assertGt(moreGain, 0);
        _balanced();
    }

    function test_R2_configuredMarketCloseForCause() public {
        _custom(10);
        uint256 x = _trade();
        uint256 credit = dist.claimable(alice, asset);
        assertEq(credit, 0.01 ether);
        _asTimelock();
        factory.emergencyClose(p);
        uint256 risk = dist.reserve(asset);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertEq(dist.claimable(alice, asset), credit);
        assertGt(dist.reserve(asset) - risk, 0.009 ether, "creator part (about 0.0099) went to the reserve");
        _balanced();
    }

    function test_R2_takeoverAfterCreatorCloseCreditsSuccessor() public {
        uint256 x = _trade();
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        factory.takeOver(p);
        uint256 a = dist.claimable(alice, asset);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertEq(dist.claimable(alice, asset), a, "old creator keeps only past credits");
        assertGt(dist.claimable(bob, asset), 0);
        _balanced();
    }

    // ------------------------------------------------------------------
    // R3: one blocked founder does not block the other
    // ------------------------------------------------------------------

    function test_R3_blockedFounderDoesNotBlockTheOther() public {
        _asTimelock();
        dist.setBudget(asset, 1 ether, block.timestamp + 30 days);
        _trade();
        assertEq(dist.founderDue(asset, 0), 0.0005 ether);
        assertEq(dist.founderDue(asset, 1), 0.0005 ether);
        vm.mockCallRevert(asset, abi.encodeWithSignature("transfer(address,uint256)", FOUNDER_B), "blocked");
        vm.expectRevert();
        dist.payFounders(asset);
        vm.expectEmit(address(dist));
        emit FounderBudget.CompensationPaid(asset, 0, FOUNDER_A, 0.0005 ether);
        dist.payFounder(asset, 0);
        assertEq(stock.balanceOf(FOUNDER_A), 0.0005 ether);
        assertEq(dist.founderDue(asset, 0), 0);
        assertEq(dist.founderDue(asset, 1), 0.0005 ether);
        vm.expectRevert(FounderBudget.BadBudget.selector);
        dist.payFounder(asset, 0);
        _balanced();
        _trade();
        vm.clearMockedCalls();
        dist.payFounder(asset, 1);
        assertEq(stock.balanceOf(FOUNDER_B), 0.001 ether);
        assertEq(dist.founderDue(asset, 0), 0.0005 ether);
        dist.payFounders(asset);
        assertEq(stock.balanceOf(FOUNDER_A), 0.001 ether);
        vm.expectRevert(FounderBudget.BadBudget.selector);
        dist.payFounders(asset);
        vm.expectRevert(FounderBudget.BadBudget.selector);
        dist.payFounder(asset, 2);
        _balanced();
    }

    // ------------------------------------------------------------------
    // R5: the reserve can only go into a live pool of the same stock, as donated collateral
    // ------------------------------------------------------------------

    function test_R5_drawReserveOnlyIntoAPoolOfTheStock() public {
        _trade();
        uint256 r = dist.reserve(asset);
        assertEq(r, 0.001 ether);
        bytes32 mark = _markedPause(p);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.drawReserve(asset, p, r, "incident", mark);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, carol, r, "incident", mark);
        address fake = address(new FakePool(asset));
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, fake, r, "incident", mark);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(address(stakeCoin), p, r, "incident", mark);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, p, r + 1, "incident", mark);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, p, r, bytes32(0), mark);
        uint256 collateral = pool.collateral();
        _asTimelock();
        vm.expectEmit(address(dist));
        emit ProtocolReserve.ReserveDrawn(asset, p, r, "incident");
        dist.drawReserve(asset, p, r, "incident", mark);
        assertEq(pool.collateral(), collateral + r, "the stock backs the pool's holders");
        assertEq(dist.reserve(asset), 0);
        _balanced();
    }

    function test_R5_settledPoolCannotReceive() public {
        _trade();
        vm.prank(alice);
        factory.requestClose(p);
        vm.warp(_info(p).settleAfter);
        _fresh();
        factory.settle(p);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, p, 1, "incident", bytes32(0));
    }

    // ------------------------------------------------------------------
    // R6: stray MORE can be swept; staked MORE cannot
    // ------------------------------------------------------------------

    function test_R6_sweepOnlyTakesCoinAboveTheStake() public {
        vm.startPrank(bob);
        stakeCoin.approve(address(dist), type(uint256).max);
        dist.stakeMore(1_000_000 ether);
        vm.stopPrank();
        _asTimelock();
        vm.expectRevert(RevenueDistributor.NothingToSweep.selector);
        dist.sweepCoin();
        stakeCoin.mint(address(dist), 5 ether);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.sweepCoin();
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.sweepCoin();
        uint256 before = stakeCoin.balanceOf(feeTo);
        _asTimelock();
        vm.expectEmit(address(dist));
        emit RevenueDistributor.CoinSwept(feeTo, 5 ether);
        assertEq(dist.sweepCoin(), 5 ether);
        assertEq(stakeCoin.balanceOf(feeTo), before + 5 ether);
        assertEq(stakeCoin.balanceOf(address(dist)), 1_000_000 ether);
        assertEq(dist.totalMembership(), 1_000_000 ether);
        _asTimelock();
        vm.expectRevert(RevenueDistributor.NothingToSweep.selector);
        dist.sweepCoin();
        vm.prank(bob);
        dist.unstakeMore(1_000_000 ether);
        assertEq(stakeCoin.balanceOf(address(dist)), 0);
    }

    /// @dev The sweep works even after the distributor is retired, and never touches a member's stake.
    function testFuzz_R6_sweepNeverTouchesStake(uint96 staked, uint96 stray) public {
        staked = uint96(bound(staked, 1, 2_000_000 ether));
        vm.startPrank(bob);
        stakeCoin.approve(address(dist), type(uint256).max);
        dist.stakeMore(staked);
        vm.stopPrank();
        stakeCoin.mint(address(dist), stray);
        _asTimelock();
        treasury.setRevenueDistributor(address(0));
        _asTimelock();
        if (stray == 0) vm.expectRevert(RevenueDistributor.NothingToSweep.selector);
        dist.sweepCoin();
        assertEq(stakeCoin.balanceOf(address(dist)), staked);
        uint256 before = stakeCoin.balanceOf(bob);
        vm.prank(bob);
        dist.unstakeMore(staked);
        assertEq(stakeCoin.balanceOf(bob), before + staked);
    }

    // ------------------------------------------------------------------
    // R10: rebates never break a fee floor, and collect never fails, for any fee setting, tier and size
    // ------------------------------------------------------------------

    function testFuzz_R10_rebateFloorsAndPull(uint8 fee, uint8 staker, uint8 platform, uint256 stake, uint256 amount)
        public
    {
        fee = uint8(bound(fee, 0, 15));
        staker = uint8(bound(staker, 10, 30));
        vm.prank(alice);
        try factory.createWithFees(asset, Tier.X1_5, 100e18, 25e18, 0, 8, 6, fee, staker) returns (address q) {
            p = q;
        } catch {
            return;
        }
        _use(p);
        _asTimelock();
        try registry.setPlatformFee(p, uint8(bound(platform, 5, 15))) {} catch {}
        stake = bound(stake, 0, 6_000_000 ether);
        if (stake != 0) {
            stakeCoin.mint(carol, stake);
            vm.startPrank(carol);
            stakeCoin.approve(address(dist), stake);
            dist.stakeMore(uint192(stake));
            vm.stopPrank();
        }
        vm.warp(block.timestamp + 1 days);
        _fresh();
        amount = bound(amount, 1e12, 50e18);
        stock.mint(bob, amount);
        vm.prank(bob);
        stock.approve(p, amount);
        (uint16 s, uint16 other) = registry.tradeFee(p, true);
        (, uint8 creatorRate) = registry.creatorFee(p);
        uint256 held = stock.balanceOf(address(dist));
        vm.recordLogs();
        vm.prank(bob);
        pool.mintLeverage(amount, 0, carol);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 pulled = stock.balanceOf(address(dist)) - held;
        uint256 rebate;
        uint256 eligible;
        bool allocated;
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != keccak256("DistributionSkipped(address,uint256)"), "collect failed");
            if (logs[i].emitter != address(dist)) continue;
            if (logs[i].topics[0] == keccak256("RebateCredited(address,address,uint256)")) {
                rebate = abi.decode(logs[i].data, (uint256));
            } else if (
                logs[i].topics[0] == keccak256("Allocated(address,address,address,uint256,uint256,uint256,uint256)")
            ) {
                (,, uint256 retained,) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256));
                eligible = retained + pulled;
                allocated = true;
            }
        }
        if (!allocated) {
            assertEq(pulled, 0);
            return;
        }
        assertLe(pulled, eligible);
        uint256 plat = other - creatorRate;
        if (plat <= 5 || uint256(s) + other <= 20) {
            assertEq(rebate, 0);
        } else {
            assertLe(rebate * other, eligible * (plat - 5), "platform keeps 5 bp");
            assertLe(rebate * other, eligible * (uint256(s) + other - 20), "total stays at 20 bp");
            if (dist.discountPercent(carol) != 0 && eligible >= 1e15) assertGt(rebate, 0, "rebate paid");
        }
        _balanced();
    }
}
