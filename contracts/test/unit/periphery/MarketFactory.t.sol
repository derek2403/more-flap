// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase, BlockableCoin} from "./MarketFactoryBase.sol";
import {FeeOnTransferToken, MockERC20} from "../../utils/MockERC20.sol";
import "../../../src/core/MoreTypes.sol";
import {MarketFactory} from "../../../src/periphery/MarketFactory.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../../../src/interfaces/ILeveragePool.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";

/// @notice `MarketFactory` opening and settings (SPEC-V2 §8).
contract MarketFactoryTest is MarketFactoryBase {
    function test_fixedTargetPresetsAndNoInsideTrade() public {
        vm.startPrank(alice);
        vm.expectRevert();
        factory.createRange(address(stock), 100e18, 50e18, 0, 160, 190, 0, 0, 0, 189);
        vm.expectRevert();
        factory.createRange(address(stock), 100e18, 50e18, 0, 160, 190, 0, 0, 80, 185);
        address low = factory.createRange(address(stock), 100e18, 65e18, 0, 160, 190, 0, 0, 0, 165);
        address mid = factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 0, 0, 0, 0);
        address high = factory.createRange(address(stock), 100e18, 85e18, 0, 160, 190, 0, 0, 0, 185);
        vm.stopPrank();
        assertEq(lens.marketView(low).buyTarget, 1.65e18);
        assertEq(lens.marketView(mid).sellTarget, 1.75e18);
        assertEq(lens.marketView(high).buyTarget, 1.85e18);
        assertEq(lens.marketView(high).sellTarget, 1.85e18);
        _use(high);
        _stake(alice, sUSD.balanceOf(alice));
        vm.expectRevert(ILeveragePool.InBand.selector);
        pool.rebalance();
        _price(92e18);
        (, uint256 afterLev) = pool.rebalance();
        assertApproxEqAbs(afterLev, 1.85e18, 1e10);
    }

    function test_rangeBuyWithReserveRestoresExposure() public {
        _asTimelock();
        risk.setReserveAsset(address(stock), address(usd));
        vm.prank(alice);
        address a = factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 3, 15, 50, 0);
        _use(a);
        usd.mint(address(v2), 1_000_000e18);
        stock.mint(address(v2), 1_000_000e18);
        _asTimelock();
        risk.setDexRoute(address(stock), 0, address(v2), address(0), 0, 0, 100, 5000e18, 300);
        _jumpTo(80e18);
        v2.setRate(address(stock), address(usd), 80e18);
        pool.rebalance();
        uint256 reserve = pool.reserveBalance();
        assertGt(reserve, 0);
        _jumpTo(95e18);
        v2.setRate(address(usd), address(stock), 0.010526315789473684e18);
        assertTrue(lens.marketView(a).rebalanceable);
        (uint256 beforeLev, uint256 afterLev) = pool.rebalance();
        assertLt(beforeLev, 1.6e18);
        assertGt(afterLev, beforeLev);
        assertLt(pool.reserveBalance(), reserve);
        assertApproxEqAbs(afterLev, 1.75e18, 1e10);
    }

    function test_strengthControlsBothDestinations() public {
        vm.startPrank(alice);
        vm.expectRevert();
        factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 3, 15, 81, 0);
        vm.expectRevert();
        factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 3, 15, 19, 0);
        address a = factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 3, 15, 80, 0);
        vm.stopPrank();
        _use(a);
        _stake(alice, sUSD.balanceOf(alice));
        assertEq(lens.marketView(a).buyTarget, 1.84e18);
        assertEq(lens.marketView(a).sellTarget, 1.66e18);
        _price(89e18);
        (, uint256 afterLev) = pool.rebalance();
        assertApproxEqAbs(afterLev, 1.66e18, 1e10);
    }

    function test_rangeNoActionInsideSellBackToMidpoint() public {
        vm.prank(alice);
        address a = factory.createRange(address(stock), 100e18, 75e18, 0, 160, 190, 3, 15, 50, 0);
        _use(a);
        _stake(alice, sUSD.balanceOf(alice));
        vm.expectRevert(ILeveragePool.InBand.selector);
        pool.rebalance();
        _price(89e18);
        (uint256 beforeLev, uint256 afterLev) = pool.rebalance();
        assertGt(beforeLev, 1.9e18);
        assertApproxEqAbs(afterLev, 1.75e18, 1e10);
        vm.expectRevert(ILeveragePool.InBand.selector);
        pool.rebalance();
    }

    function test_rangesShareStockCap() public {
        vm.prank(alice);
        address a = factory.createRange(address(stock), 100e18, 70e18, 0, 160, 180, 3, 15, 50, 0);
        _use(a);
        Band memory band = pool.effectiveBand();
        assertEq(band.target, 1.7e18);
        assertEq(band.buy, 1.6e18);
        assertEq(band.sell, 1.8e18);
        vm.prank(bob);
        address b = factory.createRange(address(stock), 100e18, 70e18, 0, 160, 180, 3, 15, 50, 0);
        assertTrue(a != b);
        assertEq(pool.mintCap(), CAP - 17_000e18);
        _asTimelock();
        risk.setMarketValueCap(address(stock), 34_000e18);
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.CapacityExceeded.selector);
        factory.createRange(address(stock), 100e18, 0, 0, 160, 180, 3, 15, 50, 0);
    }

    function testFuzz_strengthTargetsInsideRange(uint8 raw, uint8 widthSeed, uint8 startSeed) public {
        uint8 strength = uint8(bound(raw, 20, 80));
        uint8 width = uint8(bound(widthSeed, 10, 30));
        uint8 maxLow = uint8((400 - uint256(width)) / 2);
        if (maxLow + width > 210) maxLow = 210 - width;
        uint8 lo = uint8(bound(startSeed, 105, maxLow));
        vm.prank(alice);
        address a = factory.createRange(address(stock), 100e18, 0, 0, lo, lo + width, 0, 0, strength, 0);
        uint256 buy = lens.marketView(a).buyTarget;
        uint256 sell = lens.marketView(a).sellTarget;
        assertGt(buy, uint256(lo) * 1e16);
        assertGt(sell, uint256(lo) * 1e16);
        assertLt(buy, uint256(lo + width) * 1e16);
        assertLt(sell, uint256(lo + width) * 1e16);
        assertLe(buy, 2e18);
        assertGe(sell, 1.1e18);
    }

    function testFuzz_rangeLimits(uint8 lo, uint8 hi) public {
        bool valid = lo >= 105 && hi >= uint16(lo) + 10 && hi <= uint16(lo) + 30 && hi <= 210 && uint16(lo) + hi <= 400;
        vm.prank(alice);
        if (!valid) vm.expectRevert();
        address a = factory.createRange(address(stock), 100e18, 0, 0, lo, hi, 0, 0, 50, 0);
        if (valid) {
            _use(a);
            assertEq(pool.effectiveBand().target, (uint256(lo) + hi) * 5e15);
        }
    }

    function test_constants_and_defaults() public view {
        assertEq(factory.registry(), address(registry));
        assertEq(factory.gateway(), address(gateway));
        assertEq(factory.coin(), address(stakeCoin));
        assertEq(factory.settlementVault(), address(sv));
        assertEq(factory.riskConfig(), address(risk));
        assertEq(factory.lens(), address(lens));
        assertEq(factory.launchStake(), 1_000_000e18);
        assertEq(factory.closeNotice(), 7 days);
        assertEq(factory.brokenNotice(), 1 days);
        assertEq(factory.inactiveValueUsd(), 1000e18);
        assertEq(factory.inactivePeriod(), 14 days);
        assertEq(factory.staleFeedPeriod(), 14 days);
        assertEq(factory.underbackedPeriod(), 1 days);
    }

    function test_constructor_rejects_zero_addresses() public {
        address[6] memory a =
            [address(registry), address(gateway), address(stakeCoin), address(sv), address(risk), address(lens)];
        for (uint256 i; i < 6; ++i) {
            address[6] memory b = a;
            b[i] = address(0);
            vm.expectRevert(MoreAuth.ZeroAddress.selector);
            new MarketFactory(b[0], b[1], b[2], b[3], b[4], b[5], address(timelock), guardian, multisig);
        }
    }

    // ---------------------------------------------------------------- createMarket

    function test_createMarket_pulls_stake_stock_and_seeds() public {
        uint256 coinBefore = stakeCoin.balanceOf(alice);
        uint256 stockBefore = stock.balanceOf(alice);
        address p = _open(alice);

        assertEq(stakeCoin.balanceOf(alice), coinBefore - STAKE, "alice coin");
        assertEq(stakeCoin.balanceOf(address(factory)), STAKE, "factory coin");
        assertEq(stock.balanceOf(alice), stockBefore - LEV - DOL, "alice stock");
        assertEq(stock.balanceOf(address(factory)), 0, "factory stock");
        assertEq(stock.balanceOf(p), LEV + DOL, "pool stock");
        assertEq(factory.totalStaked(), STAKE);
        assertEq(factory.marketOf(address(stock), Tier.X2), p);
        assertEq(registry.isMarketCreator(address(factory)), true);

        // xSTOCK at the opening NAV of $1 for the full leverage stock, less the dead shares; sUSD at $100.
        uint256 xTotal = LEV * P0 / 1e18;
        assertEq(xT.balanceOf(alice) + xT.balanceOf(pool.DEAD()), xTotal, "x supply");
        assertEq(sUSD.balanceOf(alice), DOL * P0 / 1e18, "sUSD");
        assertEq(pool.initialNav(), 1e18, "opening value");
        assertTrue(pool.leverageOpen());
        assertEq(pool.operator(), address(gateway));
        assertEq(pool.leverageMinter(), address(0));
        _assertStakeBooks();
    }

    function test_createMarket_records_market() public {
        address p = _open(alice);
        IMarketFactory.Market memory m = _info(p);
        assertEq(m.creator, alice);
        assertEq(m.stake, STAKE);
        assertEq(uint8(m.state), uint8(IMarketFactory.State.Live));
        assertEq(uint8(m.reason), uint8(IMarketFactory.CloseReason.None));
        assertEq(m.stock, address(stock));
        assertEq(uint8(m.tier), uint8(Tier.X2));
        assertEq(m.closingAt, 0);
        assertEq(m.settleAfter, 0);
        assertEq(m.inactiveSince, 0);
        assertEq(m.underbackedSince, 0);
    }

    function test_createMarket_emits() public {
        (, address predicted) = factory.predictNext();
        vm.expectEmit(true, true, true, true, address(factory));
        emit IMarketFactory.MarketCreated(
            predicted, address(stock), Tier.X2, alice, STAKE, LEV, DOL, LEV * P0 / 1e18 - 1000, DOL * P0 / 1e18
        );
        vm.prank(alice);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
    }

    function test_createMarket_label_capacity_salt_and_registry_wiring() public {
        (bytes32 salt, address predicted) = factory.predictNext();
        assertEq(salt, keccak256(abi.encode(address(factory), uint256(0))), "salt derivation");
        assertEq(factory.nonce(), 0);

        address p = _open(alice);
        assertEq(p, predicted, "predicted pool");
        assertEq(factory.nonce(), 1);
        assertEq(registry.predictMarket(address(factory), salt).pool, p);

        assertEq(registry.marketAt(0).label, "MNVDAB2X", "label 2x");
        assertEq(registry.marketAt(0).creator, address(factory));
        assertEq(sUSD.symbol(), "sUSD-MNVDAB2X");
        assertEq(pool.capacityUsd(), CAP, "capacity is the stock's value cap");
        assertEq(pool.initialNav(), 1e18);
        assertEq(sp.extraToken(), address(stakeCoin), "extra reward token");

        // Capacity follows the stock's cap in RiskConfig at creation time.
        vm.prank(address(timelock));
        risk.setMarketValueCap(address(stock), uint128(CAP / 2));
        address p2 = _openTier(bob, Tier.X1_5);
        assertEq(registry.marketAt(1).label, "MNVDAB15X", "label 1.5x");
        assertEq(pool.capacityUsd(), CAP / 2);
        (bytes32 salt2,) = factory.predictNext();
        assertEq(salt2, keccak256(abi.encode(address(factory), uint256(2))));
        assertTrue(p2 != p);
    }

    function test_createMarket_competingPools() public {
        address p = _open(alice);
        vm.prank(bob);
        address other = factory.createMarket(address(stock), Tier.X2, LEV, 0, 0);
        assertTrue(other != p);
        assertEq(factory.lastCreated(alice), p);

        // The other tier of the same stock is its own slot.
        address p2 = _openTier(bob, Tier.X1_5);
        assertEq(factory.marketOf(address(stock), Tier.X1_5), p2);
        assertEq(factory.marketOf(address(stock), Tier.X2), other);
        // Each further open pool of the stock locks one more 25% slot step (M1).
        assertEq(factory.totalStaked(), STAKE + STAKE * 5 / 4 + STAKE * 3 / 2);
        _assertStakeBooks();
    }

    function test_createMarket_leverage_only_opens_at_one() public {
        vm.prank(alice);
        address p = factory.createMarket(address(stock), Tier.X2, LEV, 0, 0);
        _use(p);
        assertEq(sUSD.totalSupply(), 0);
        assertEq(pool.state().leverage, 1e18);
    }

    function test_createMarket_minXOut() public {
        uint256 xOut = LEV * P0 / 1e18 - 1000;
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IMarketFactory.Slippage.selector, xOut, xOut + 1));
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, xOut + 1);
        // The failed attempt took nothing.
        assertEq(factory.totalStaked(), 0);
        assertEq(factory.marketOf(address(stock), Tier.X2), address(0));
        vm.prank(alice);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, xOut);
    }

    function test_createMarket_reverts_on_bad_inputs() public {
        // Unlisted stock: the registry refuses.
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        vm.prank(alice);
        vm.expectRevert(IMarketRegistry.StockNotListed.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.prank(address(timelock));
        risk.setListed(address(stock), true);

        // Dollar side above the target ratio.
        vm.prank(alice);
        vm.expectRevert(ILeveragePool.BadOpeningRatio.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, LEV + 1, 0);

        // No stake approved.
        address nobody = acct(40);
        stock.mint(nobody, 1000e18);
        vm.startPrank(nobody);
        stock.approve(address(factory), type(uint256).max);
        vm.expectRevert();
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.stopPrank();

        // Stock not approved.
        address poor = acct(41);
        stakeCoin.mint(poor, STAKE);
        vm.startPrank(poor);
        stakeCoin.approve(address(factory), type(uint256).max);
        vm.expectRevert();
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
        vm.stopPrank();
        assertEq(factory.totalStaked(), 0);
    }

    function test_createMarket_requires_creator_role_at_registry() public {
        vm.prank(address(timelock));
        registry.setCreator(address(factory), false);
        vm.prank(alice);
        vm.expectRevert(IMarketRegistry.NotCreator.selector);
        factory.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
    }

    function test_createMarket_takes_the_stake_at_the_current_setting() public {
        vm.prank(address(timelock));
        factory.setLaunchStake(500_000e18);
        uint256 before = stakeCoin.balanceOf(alice);
        address p = _open(alice);
        assertEq(before - stakeCoin.balanceOf(alice), 500_000e18);
        assertEq(_info(p).stake, 500_000e18);
        assertEq(factory.totalStaked(), 500_000e18);
    }

    function test_createMarket_rejects_a_taxed_stake_token() public {
        FeeOnTransferToken fee = new FeeOnTransferToken();
        MarketFactory f = _deployFactory(address(fee));
        _fundCreatorWith(alice, address(fee), address(f));
        vm.prank(alice);
        vm.expectRevert(IMarketFactory.TransferAmountMismatch.selector);
        f.createMarket(address(stock), Tier.X2, LEV, DOL, 0);
    }

    function test_createMarket_leaves_nothing_but_the_stake() public {
        _open(alice);
        assertEq(stock.balanceOf(address(factory)), 0);
        assertEq(stock.allowance(address(factory), address(pool)), 0, "no approval left");
        assertEq(address(factory).balance, 0);
        assertEq(sUSD.balanceOf(address(factory)), 0);
        assertEq(xT.balanceOf(address(factory)), 0);
    }

    // ---------------------------------------------------------------- settings

    function test_settings_apply_and_emit() public {
        vm.startPrank(address(timelock));
        vm.expectEmit(true, false, false, true, address(factory));
        emit IMarketFactory.SettingChanged("launchStake", STAKE, 200_000e18);
        factory.setLaunchStake(200_000e18);
        factory.setCloseNotice(3 days);
        factory.setBrokenNotice(2 hours);
        factory.setInactiveValueUsd(5e18);
        factory.setInactivePeriod(2 days);
        factory.setStaleFeedPeriod(4 days);
        factory.setUnderbackedPeriod(3 hours);
        vm.stopPrank();
        assertEq(factory.launchStake(), 200_000e18);
        assertEq(factory.closeNotice(), 3 days);
        assertEq(factory.brokenNotice(), 2 hours);
        assertEq(factory.inactiveValueUsd(), 5e18);
        assertEq(factory.inactivePeriod(), 2 days);
        assertEq(factory.staleFeedPeriod(), 4 days);
        assertEq(factory.underbackedPeriod(), 3 hours);
    }

    function test_settings_accept_both_bounds() public {
        vm.startPrank(address(timelock));
        factory.setLaunchStake(100_000e18);
        factory.setLaunchStake(1e27);
        factory.setCloseNotice(1 days);
        factory.setCloseNotice(30 days);
        factory.setBrokenNotice(1 hours);
        factory.setBrokenNotice(7 days);
        factory.setInactiveValueUsd(0);
        factory.setInactiveValueUsd(1_000_000e18);
        factory.setInactivePeriod(1 days);
        factory.setInactivePeriod(90 days);
        factory.setStaleFeedPeriod(3 days);
        factory.setStaleFeedPeriod(90 days);
        factory.setUnderbackedPeriod(1 hours);
        factory.setUnderbackedPeriod(30 days);
        vm.stopPrank();
        assertEq(factory.underbackedPeriod(), 30 days);
    }

    function test_settings_reject_values_outside_bounds() public {
        vm.startPrank(address(timelock));
        _bad(abi.encodeCall(factory.setLaunchStake, (100_000e18 - 1)), "launchStake");
        _bad(abi.encodeCall(factory.setLaunchStake, (1e27 + 1)), "launchStake");
        _bad(abi.encodeCall(factory.setCloseNotice, (1 days - 1)), "closeNotice");
        _bad(abi.encodeCall(factory.setCloseNotice, (30 days + 1)), "closeNotice");
        _bad(abi.encodeCall(factory.setBrokenNotice, (1 hours - 1)), "brokenNotice");
        _bad(abi.encodeCall(factory.setBrokenNotice, (7 days + 1)), "brokenNotice");
        _bad(abi.encodeCall(factory.setInactiveValueUsd, (1_000_000e18 + 1)), "inactiveValueUsd");
        _bad(abi.encodeCall(factory.setInactivePeriod, (1 days - 1)), "inactivePeriod");
        _bad(abi.encodeCall(factory.setInactivePeriod, (90 days + 1)), "inactivePeriod");
        _bad(abi.encodeCall(factory.setStaleFeedPeriod, (3 days - 1)), "staleFeedPeriod");
        _bad(abi.encodeCall(factory.setStaleFeedPeriod, (90 days + 1)), "staleFeedPeriod");
        _bad(abi.encodeCall(factory.setUnderbackedPeriod, (1 hours - 1)), "underbackedPeriod");
        _bad(abi.encodeCall(factory.setUnderbackedPeriod, (30 days + 1)), "underbackedPeriod");
        vm.stopPrank();
    }

    function _bad(bytes memory data, bytes32 field) internal {
        (bool ok, bytes memory ret) = address(factory).call(data);
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSelector(IMarketFactory.OutOfBounds.selector, field));
    }

    function test_settings_only_timelock() public {
        address[3] memory callers = [guardian, multisig, alice];
        for (uint256 i; i < 3; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setLaunchStake(2e18);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setCloseNotice(2 days);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setBrokenNotice(2 hours);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setInactiveValueUsd(1);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setInactivePeriod(2 days);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setStaleFeedPeriod(4 days);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            factory.setUnderbackedPeriod(2 hours);
            vm.stopPrank();
        }
    }

    function test_pushStake_is_internal_only() public {
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        factory.pushStake(alice, 1);
    }

    // ---------------------------------------------------------------- views

    function test_views_for_unknown_pool() public {
        IMarketFactory.Market memory m = factory.marketInfo(address(0xBEEF));
        assertEq(uint8(m.state), uint8(IMarketFactory.State.None));
        IMarketFactory.CloseStatus memory s = factory.closeStatus(address(0xBEEF));
        assertEq(uint8(s.state), uint8(IMarketFactory.State.None));
        assertFalse(s.canRequestClose);
        assertFalse(s.canSettle);
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.requestClose(address(0xBEEF));
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.settle(address(0xBEEF));
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.flag(address(0xBEEF));
        vm.expectRevert(IMarketFactory.UnknownMarket.selector);
        factory.takeOver(address(0xBEEF));
    }

    function test_closeStatus_of_a_live_market() public {
        address p = _open(alice);
        IMarketFactory.CloseStatus memory s = factory.closeStatus(p);
        assertEq(uint8(s.state), uint8(IMarketFactory.State.Live));
        assertTrue(s.canRequestClose);
        assertFalse(s.inactiveNow);
        assertFalse(s.inactiveReady);
        assertFalse(s.delisted);
        assertFalse(s.stale);
        assertFalse(s.underbackedNow);
        assertFalse(s.brokenReady);
        assertFalse(s.canTakeOver);
        assertFalse(s.canSettle);
        assertEq(s.valueUsd, (LEV + DOL) * P0 / 1e18);
        assertEq(s.dollarSupply, DOL * P0 / 1e18);
        assertEq(s.priceAge, 0);
    }
}
