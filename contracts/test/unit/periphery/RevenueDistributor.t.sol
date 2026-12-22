// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Tier, Band, FeeSchedule} from "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import {MockV2EthRouter} from "../coin/mocks/MockV2EthRouter.sol";
import {MockERC20} from "../../utils/MockERC20.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {CoinVaultInit} from "../../../src/coin/CoinTypes.sol";
import {RevenueDistributor} from "../../../src/revenue/RevenueDistributor.sol";
import {ProtocolReserve} from "../../../src/revenue/ProtocolReserve.sol";
import {CreatorRewards} from "../../../src/revenue/CreatorRewards.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

contract RevenueRouter is MockV2EthRouter {
    constructor(MockERC20 token) MockV2EthRouter(token, address(123)) {}

    function swapExactTokensForETH(uint256 amount, uint256, address[] calldata path, address to, uint256)
        external
        returns (uint256[] memory amounts)
    {
        require(path[path.length - 1] == weth);
        lastPath = path;
        SafeTransferLib.safeTransferFrom(path[0], msg.sender, address(this), amount);
        SafeTransferLib.safeTransferETH(to, amount);
        amounts = new uint256[](path.length);
    }
}

contract RevenueDistributorTest is MarketFactoryBase {
    RevenueDistributor internal dist;
    CoinVault internal cv;
    RevenueRouter internal router;
    address internal p;
    address internal asset;
    uint256 constant PART = 0.003 ether;

    function setUp() public override {
        vm.chainId(97);
        super.setUp();
        asset = address(stock);
        router = new RevenueRouter(stakeCoin);
        vm.deal(address(router), 5 ether);
        CoinVault impl =
            new CoinVault(address(registry), address(treasury), address(router), address(0xF001), address(0xF002));
        cv = CoinVault(payable(LibClone.clone(address(impl))));
        cv.initialize(CoinVaultInit(address(stakeCoin), alice, 100e18, 500e18, 365 days));
        dist = new RevenueDistributor(treasury, factory, cv);
        _asTimelock();
        treasury.setRevenueDistributor(address(dist));
        p = _open(alice);
        _approveHolder(alice);
        _approveHolder(bob);
    }

    function _trade() internal returns (uint256 x) {
        vm.prank(bob);
        x = gateway.depositLeverage(p, 10e18, 0);
    }

    function _balanced() internal view {
        assertEq(
            stock.balanceOf(address(dist)),
            dist.outstanding(asset) + dist.founderDue(asset, 0) + dist.founderDue(asset, 1) + dist.pendingBuyback(asset)
                + dist.reserve(asset)
        );
        assertEq(stock.allowance(p, address(dist)), 0);
        assertEq(stock.allowance(address(dist), address(router)), 0);
    }

    function _custom(uint8 fee) internal {
        vm.prank(alice);
        p = factory.createConfiguredMarket(asset, Tier.X1_5, 100e18, 25e18, 0, 8, 6, fee);
        _use(p);
        _approveHolder(bob);
    }

    function test_membershipMaturityFloorsAndWithdrawal() public {
        _custom(5);
        vm.startPrank(bob);
        stakeCoin.approve(address(dist), type(uint256).max);
        dist.stakeMore(1_000_000 ether);
        vm.stopPrank();
        assertEq(dist.discountPercent(bob), 0);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        assertEq(dist.rebateRate(bob, p, true), 300);
        uint256 x = _trade();
        assertEq(dist.claimable(bob, asset), 0.003 ether);
        assertEq(dist.claimable(alice, asset), 0.005 ether);
        _balanced();
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertGt(dist.claimable(bob, asset), 0.003 ether);
        vm.prank(bob);
        dist.claim(asset);
        _balanced();
        _asTimelock();
        registry.setPlatformFee(p, 5);
        assertEq(dist.rebateRate(bob, p, false), 0);
        vm.startPrank(bob);
        dist.unstakeMore(500_000 ether);
        assertEq(dist.discountPercent(bob), 20);
        dist.stakeMore(1);
        assertEq(dist.discountPercent(bob), 0);
        dist.unstakeMore(500_000 ether + 1);
        vm.stopPrank();
        assertEq(dist.totalMembership(), 0);
    }

    function test_membershipStandardAndCombinedFloor() public {
        stakeCoin.mint(bob, 5_000_000 ether);
        vm.startPrank(bob);
        stakeCoin.approve(address(dist), type(uint256).max);
        dist.stakeMore(5_000_000 ether);
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _trade();
        assertEq(dist.claimable(alice, asset), PART);
        assertEq(dist.claimable(bob, asset), 0.004 ether);
        _balanced();
        vm.prank(alice);
        address other = factory.createRange(asset, 100e18, 50e18, 0, 160, 190, 1, 10, 50, 0);
        assertEq(dist.rebateRate(bob, other, true), 100);
    }

    function test_variableRatesAndPlatformRevenue() public {
        vm.prank(alice);
        p = factory.createWithFees(asset, Tier.X1_5, 100e18, 25e18, 0, 8, 6, 5, 20);
        _use(p);
        _approveHolder(bob);
        _stake(alice, sUSD.balanceOf(alice));
        vm.expectRevert();
        registry.setPlatformFee(p, 15);
        _asTimelock();
        registry.setPlatformFee(p, 15);
        uint256 before = stock.balanceOf(address(sp));
        _trade();
        assertEq(stock.balanceOf(address(sp)) - before, 0.02 ether);
        assertEq(dist.claimable(alice, asset), 0.005 ether);
        assertEq(dist.pendingBuyback(asset), 0.006 ether);
        _balanced();
        _asTimelock();
        registry.setPlatformFee(p, 5);
        (uint16 staker, uint16 other) = registry.tradeFee(p, false);
        assertEq(staker, 20);
        assertEq(other, 10);
    }

    function test_standardFeeBounds() public {
        FeeSchedule memory f = treasury.fees();
        f.mintStakerBps = 9;
        _asTimelock();
        vm.expectRevert();
        treasury.setFees(f);
        f.mintStakerBps = 30;
        f.redeemTreasuryBps = 11;
        _asTimelock();
        vm.expectRevert();
        treasury.setFees(f);
    }

    function testFuzz_combinedLimits(uint8 s, uint8 c, uint8 platform) public {
        _custom(5);
        uint8 b = uint8(bound(platform, 4, 16));
        _asTimelock();
        if (b < 5 || b > 15) vm.expectRevert();
        registry.setPlatformFee(p, b);
        if (b < 5 || b > 15) return;
        s = uint8(bound(s, 9, 31));
        c = uint8(bound(c, 0, 16));
        bool valid = s >= 10 && s <= 30 && c <= 15 && s + c + b >= 20 && s + c + b <= 40;
        vm.prank(alice);
        if (!valid) vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.changeFees(p, c, s);
        if (!valid) return;
        (, uint64 at) = factory.feeNotice(p);
        if (at != 0) {
            vm.warp(at);
            factory.applyFee(p);
        }
        (uint16 actual, uint16 rest) = registry.tradeFee(p, true);
        assertEq(actual, s);
        assertEq(rest, c + b);
    }

    function test_stakerCutDelayedAndPendingRevalidated() public {
        _custom(5);
        vm.prank(alice);
        factory.changeFees(p, 2, 10);
        assertEq(factory.pendingStaker(p), 10);
        vm.expectRevert();
        factory.applyFee(p);
        _asTimelock();
        registry.setPlatformFee(p, 5);
        vm.warp(block.timestamp + 7 days);
        vm.expectRevert();
        factory.applyFee(p);
        vm.prank(alice);
        factory.changeFees(p, 3, 17);
        assertEq(factory.pendingStaker(p), 0);
        (uint16 s,) = registry.tradeFee(p, true);
        assertEq(s, 17);
    }

    function test_factoryCampaignPreservesBondsAndSponsor() public {
        uint256 before = stakeCoin.balanceOf(address(factory));
        vm.prank(bob);
        vm.expectRevert();
        factory.fundCampaign(p, 100 ether, 1 days);
        vm.prank(alice);
        factory.fundCampaign(p, 100 ether, 1 days);
        assertEq(stakeCoin.balanceOf(address(factory)), before);
        assertEq(stakeCoin.balanceOf(address(sp)), 100 ether);
        assertEq(stakeCoin.allowance(address(factory), address(sp)), 0);
        vm.warp(block.timestamp + 1 days);
        assertEq(sp.unusedCampaign(alice), 100 ether);
    }

    function _campaign() internal {
        vm.startPrank(alice);
        stakeCoin.approve(address(sp), 300_000 ether);
        sp.startCampaign(300_000 ether, 30 days);
        vm.stopPrank();
    }

    function test_lensIncludesCampaignAlongsideVaultOnlyWhileActive() public {
        _campaign();
        assertEq(lens.marketView(p).extraRewardRate, 0);
        _stake(alice, 1000 ether);
        uint256 rate = uint256(300_000 ether) * 1e18 / 30 days;
        assertEq(lens.marketView(p).extraRewardRate, rate);
        vm.startPrank(alice);
        stakeCoin.approve(address(sp), 100 ether);
        sp.addExtraReward(100 ether);
        vm.stopPrank();
        assertGt(lens.marketView(p).extraRewardRate, rate);
        vm.warp(block.timestamp + 30 days);
        _price(100e18);
        assertEq(lens.marketView(p).extraRewardRate, 0);
        (,, uint256 earned) = sp.pendingOf(alice);
        assertEq(earned, 300_100 ether);
    }

    function test_campaignNoRetroactiveRewardsAndConservation() public {
        _campaign();
        vm.warp(block.timestamp + 10 days);
        assertEq(sp.unusedCampaign(alice), 100_000 ether);
        _price(100e18);
        _stake(alice, 1000 ether);
        vm.warp(block.timestamp + 10 days);
        _price(100e18);
        vm.prank(alice);
        sUSD.transfer(bob, 1000 ether);
        _stake(bob, 1000 ether);
        vm.warp(block.timestamp + 10 days);
        _price(100e18);
        (,, uint256 a) = sp.pendingOf(alice);
        (,, uint256 b) = sp.pendingOf(bob);
        assertEq(a, 150_000 ether);
        assertEq(b, 50_000 ether);
        vm.prank(bob);
        vm.expectRevert();
        sp.claimUnusedCampaign();
        vm.prank(alice);
        sp.claimUnusedCampaign();
        vm.prank(alice);
        (,, uint256 gotA) = sp.claim(alice);
        vm.prank(bob);
        (,, uint256 gotB) = sp.claim(bob);
        assertEq(gotA + gotB, 200_000 ether);
        assertEq(stakeCoin.balanceOf(address(sp)), 0);
        assertEq(sp.unusedCampaign(alice), 0);
        _campaign();
    }

    function test_campaignBoundsOwnershipAndOverlap() public {
        vm.startPrank(bob);
        stakeCoin.approve(address(sp), type(uint256).max);
        vm.expectRevert();
        sp.startCampaign(1 ether, 1 days);
        vm.stopPrank();
        vm.startPrank(alice);
        stakeCoin.approve(address(sp), type(uint256).max);
        vm.expectRevert();
        sp.startCampaign(1 ether - 1, 1 days);
        vm.expectRevert();
        sp.startCampaign(1 ether, 1 days - 1);
        vm.expectRevert();
        sp.startCampaign(1 ether, 90 days + 1);
        sp.startCampaign(1 ether, 1 days);
        // A running campaign can only be replaced by one at least as good (C2); half the rate is not.
        vm.expectRevert();
        sp.startCampaign(1 ether, 2 days);
        factory.requestClose(p);
        vm.stopPrank();
        vm.warp(block.timestamp + 1 days);
        vm.prank(alice);
        vm.expectRevert();
        sp.startCampaign(1 ether, 1 days);
        vm.prank(bob);
        factory.takeOver(p);
        assertEq(sp.unusedCampaign(alice), 1 ether);
        assertEq(sp.unusedCampaign(bob), 0);
    }

    function test_customSellTriggerMovesBackToTarget() public {
        vm.prank(alice);
        p = factory.createConfiguredMarket(asset, Tier.X1_5, 100e18, 50e18, 0, 5, 5, 0);
        _use(p);
        _stake(alice, sUSD.balanceOf(alice));
        _price(93e18);
        (uint256 beforeLev, uint256 afterLev) = pool.rebalance();
        assertGt(beforeLev, 1.55e18);
        assertLt(beforeLev, 1.6e18);
        assertApproxEqAbs(afterLev, 1.5e18, 1e10);
    }

    function test_configuredBandAndRevenue() public {
        _custom(5);
        Band memory b = pool.effectiveBand();
        assertEq(b.buy, 1.42e18);
        assertEq(b.sell, 1.56e18);
        assertEq(b.target, 1.5e18);
        assertEq(pool.state().leverage, 1.25e18);
        _stake(alice, sUSD.balanceOf(alice));
        uint256 before = stock.balanceOf(address(sp));
        _asTimelock();
        dist.setBudget(asset, 1 ether, block.timestamp + 30 days);
        uint256 x = _trade();
        assertEq(dist.claimable(alice, asset), 0.005 ether);
        assertEq(dist.pendingBuyback(asset), 0.004 ether);
        assertEq(dist.reserve(asset), 0.0015 ether);
        assertEq(dist.founderDue(asset, 0), 0.0005 ether);
        assertEq(stock.balanceOf(feeTo), 0.0035 ether);
        assertEq(stock.balanceOf(address(sp)) - before, 0.015 ether);
        (uint256 expected,,,,) = lens.quoteRedeemLeverage(p, x);
        vm.prank(bob);
        assertEq(gateway.redeemLeverage(p, x, 0), expected);
        assertGt(dist.claimable(alice, asset), 0.005 ether);
        _balanced();
    }

    function testFuzz_configuredMintMatchesLens(uint8 rate) public {
        rate = uint8(bound(rate, 0, 15));
        _custom(rate);
        (uint256 quote, uint256 fee,,) = lens.quoteMintLeverage(p, 10e18);
        assertEq(fee, uint256(25 + rate) * 1e15);
        assertEq(_trade(), quote);
        assertEq(dist.claimable(alice, asset), uint256(rate) * 1e15);
        assertEq(dist.pendingBuyback(asset), 0.004 ether);
        _balanced();
    }

    function test_boundariesAndMinimum() public {
        vm.startPrank(alice);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.createConfiguredMarket(asset, Tier.X1_5, 10e18, 0, 0, 16, 10, 1);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.createConfiguredMarket(asset, Tier.X1_5, 10e18, 0, 0, 5, 11, 1);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.createConfiguredMarket(asset, Tier.X1_5, 10e18, 0, 0, 5, 5, 16);
        vm.expectRevert(MarketFactory.OpeningTooSmall.selector);
        factory.createConfiguredMarket(asset, Tier.X1_5, 9e18, 0, 0, 5, 5, 0);
        vm.expectRevert(MarketFactory.OpeningTooSmall.selector);
        factory.createMarket(asset, Tier.X1_5, 9e18, 0, 0);
        address a = factory.createConfiguredMarket(asset, Tier.X1_5, 10e18, 0, 0, 5, 5, 0);
        vm.stopPrank();
        _use(a);
        assertEq(pool.state().leverage, 1e18);
        assertEq(pool.effectiveBand().buy, 1.45e18);
    }

    function test_feeChangeNoticeAndSuccessor() public {
        _custom(5);
        vm.prank(bob);
        vm.expectRevert();
        factory.changeFee(p, 1);
        vm.prank(alice);
        factory.changeFee(p, 3);
        (, uint8 fee) = registry.creatorFee(p);
        assertEq(fee, 3);
        vm.prank(alice);
        factory.changeFee(p, 8);
        vm.expectRevert(MarketFactory.InvalidTerms.selector);
        factory.applyFee(p);
        vm.warp(block.timestamp + 7 days);
        factory.applyFee(p);
        (, fee) = registry.creatorFee(p);
        assertEq(fee, 8);
        vm.startPrank(alice);
        factory.changeFee(p, 15);
        factory.requestClose(p);
        vm.stopPrank();
        vm.prank(bob);
        factory.takeOver(p);
        (, uint64 at) = factory.feeNotice(p);
        assertEq(at, 0);
        (, fee) = registry.creatorFee(p);
        assertEq(fee, 8);
    }

    function test_noStakers_extraGoesDirectToTreasury() public {
        _trade();
        assertEq(stock.balanceOf(feeTo), 0.033 ether);
        assertEq(dist.claimable(alice, asset), PART);
        assertEq(dist.pendingBuyback(asset), PART);
        assertEq(dist.reserve(asset), 0.001 ether);
        _balanced();
    }

    function testFuzz_conservationWithStakers(uint256 amount) public {
        _stake(alice, sUSD.balanceOf(alice));
        amount = bound(amount, 1e16, 20e18);
        uint256 before = stock.balanceOf(address(sp));
        vm.prank(bob);
        gateway.depositLeverage(p, amount, 0);
        uint256 fee = (amount * 40 + 9999) / 10_000;
        assertEq(stock.balanceOf(address(sp)) - before, fee * 30 / 40);
        assertEq(dist.claimable(alice, asset), (fee / 4) * 3 / 10);
        assertEq(stock.balanceOf(feeTo) + stock.balanceOf(address(dist)), fee - fee * 30 / 40);
        _balanced();
    }

    function test_takeover_closing_and_claim_after_settlement() public {
        uint256 x = _trade();
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        // Closing at the creator's own request: the creator is still credited (review fix R2).
        uint256 earned = dist.claimable(alice, asset);
        assertGt(earned, PART);
        vm.prank(bob);
        factory.takeOver(p);
        x = _trade();
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertGt(dist.claimable(bob, asset), PART);
        assertEq(dist.claimable(alice, asset), earned);
        vm.prank(bob);
        factory.requestClose(p);
        vm.warp(_info(p).settleAfter);
        _fresh();
        factory.settle(p);
        uint256 before = stock.balanceOf(alice);
        vm.prank(alice);
        dist.claim(asset);
        assertEq(stock.balanceOf(alice), before + earned);
        vm.prank(alice);
        vm.expectRevert(CreatorRewards.NothingToClaim.selector);
        dist.claim(asset);
        _balanced();
    }

    function test_pair_exit_and_funding_excluded() public {
        _stake(alice, sUSD.balanceOf(alice) / 2);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        pool.accrue();
        assertGt(sUSD.balanceOf(feeTo), 0);
        uint256 x = xT.balanceOf(alice) / 10;
        vm.prank(alice);
        gateway.pairExit(p, x, 0, 0);
        assertGt(stock.balanceOf(feeTo), 0);
        assertEq(stock.balanceOf(address(dist)), 0);
    }

    function test_distribution_failure_preserves_exit_and_clears_approval() public {
        uint256 x = _trade();
        vm.mockCallRevert(address(dist), abi.encodeWithSelector(dist.collect.selector), "unavailable");
        uint256 before = stock.balanceOf(feeTo);
        vm.prank(bob);
        gateway.redeemLeverage(p, x, 0);
        assertGt(stock.balanceOf(feeTo), before);
        assertEq(dist.claimable(alice, asset), PART);
        _balanced();
    }

    function test_platform_and_disabled() public {
        _asTimelock();
        dist.setPlatformCreator(alice, true);
        _trade();
        assertEq(stock.balanceOf(feeTo), 0.036 ether);
        assertEq(dist.claimable(alice, asset), 0);
        _asTimelock();
        treasury.setRevenueDistributor(address(0));
        _trade();
        assertEq(stock.balanceOf(feeTo), 0.076 ether);
        _balanced();
    }

    function test_access_and_split_limits() public {
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.collect(1, bob, 15, 10);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.setSplit(1, 2, 3);
        _asTimelock();
        vm.expectRevert(RevenueDistributor.InvalidConfig.selector);
        dist.setSplit(4000, 5000, 1);
        _asTimelock();
        dist.setSplit(1000, 2000, 3000);
        _trade();
        assertEq(dist.claimable(alice, asset), 0.001 ether);
        assertEq(dist.pendingBuyback(asset), 0.002 ether);
        assertEq(dist.reserve(asset), PART);
        _balanced();
    }

    function test_reserve_cannot_spend_other_balances() public {
        _trade();
        vm.prank(multisig);
        registry.setMarketMintPaused(p, true);
        bytes32 mark = dist.markPaused(p);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.drawReserve(asset, p, 1, "incident", mark);
        _asTimelock();
        vm.expectRevert(ProtocolReserve.InvalidDraw.selector);
        dist.drawReserve(asset, p, PART, "incident", mark);
        uint256 collateral = pool.collateral();
        _asTimelock();
        dist.drawReserve(asset, p, 0.001 ether, "incident", mark);
        assertEq(pool.collateral(), collateral + 0.001 ether);
        _balanced();
    }

    function test_conversion_and_buyback_no_double_split() public {
        _trade();
        _asTimelock();
        dist.setIntermediate(asset, address(777));
        vm.prank(multisig);
        dist.convert(asset, PART, PART, block.timestamp);
        assertEq(router.lastPath(1), address(777));
        assertEq(cv.marketBuybackBnb(), PART);
        assertEq(cv.unbookedBnb(), 0);
        vm.deal(address(cv), PART + 1 ether);
        uint256 before = feeTo.balance;
        cv.cycle();
        assertEq(feeTo.balance, before + 0.5 ether);
        assertEq(cv.taxInfo().buybackBudget, 0.5 ether);
        assertEq(cv.taxInfo().bnbReceived, 1 ether);
        vm.prank(multisig);
        cv.buybackMarket(PART, 1);
        assertEq(cv.marketBudget(), 0);
        assertEq(cv.retired(), PART * 1000);
        assertEq(stakeCoin.balanceOf(cv.DEAD()), PART * 1000);
        assertEq(cv.reserve(), 0);
        assertEq(cv.taxInfo().buybackBudget, 0.5 ether);
        vm.warp(block.timestamp + 10 minutes);
        vm.prank(multisig);
        cv.buyback(PART, 1);
        assertEq(cv.reserve(), PART * 1000);
        _balanced();
    }

    function test_compensationCapAndExpiry() public {
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.setBudget(asset, 1, block.timestamp + 1);
        _asTimelock();
        vm.expectRevert();
        dist.setBudget(asset, 1, block.timestamp + 91 days);
        _asTimelock();
        dist.setBudget(asset, 0.0006 ether, block.timestamp + 1 days);
        _trade();
        assertEq(dist.founderDue(asset, 0), 0.0005 ether);
        assertEq(stock.balanceOf(feeTo), 0.032 ether);
        _trade();
        assertEq(dist.founderDue(asset, 1), 0.0006 ether);
        _balanced();
        _asTimelock();
        dist.setBudget(asset, 1 ether, block.timestamp + 1 days);
        vm.warp(block.timestamp + 1 days);
        _fresh();
        _trade();
        assertEq(dist.founderDue(asset, 1), 0.0006 ether);
        dist.payFounders(asset);
        assertEq(stock.balanceOf(dist.founders(0)), 0.0006 ether);
        assertEq(stock.balanceOf(dist.founders(1)), 0.0006 ether);
        vm.expectRevert();
        dist.payFounders(asset);
        _balanced();
    }

    function test_bad_swap_reverts_and_preserves_claims() public {
        _trade();
        vm.expectRevert(ICoinVault.ZeroAmount.selector);
        cv.fundBuyback();
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dist.convert(asset, PART, 1, block.timestamp);
        vm.startPrank(guardian);
        vm.expectRevert(RevenueDistributor.BadSwap.selector);
        dist.convert(asset, PART, 0, block.timestamp);
        vm.expectRevert(RevenueDistributor.BadSwap.selector);
        dist.convert(asset, PART, PART + 1, block.timestamp);
        vm.expectRevert(RevenueDistributor.BadSwap.selector);
        dist.convert(asset, PART + 1, 1, block.timestamp);
        vm.stopPrank();
        assertEq(dist.pendingBuyback(asset), PART);
        _balanced();
    }
}
