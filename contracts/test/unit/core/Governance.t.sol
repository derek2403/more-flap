// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/CoreFixture.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {IRiskConfig} from "../../../src/interfaces/IRiskConfig.sol";
import {ITreasury} from "../../../src/interfaces/ITreasury.sol";
import {IMarketRegistry} from "../../../src/interfaces/IMarketRegistry.sol";
import {LibClone} from "solady/utils/LibClone.sol";

contract GoodAuthority {
    address public allowed;

    constructor(address a) {
        allowed = a;
    }

    function isMarketCreator(address account) external view returns (bool) {
        return account == allowed;
    }
}

contract RevertingAuthority {
    function isMarketCreator(address) external pure returns (bool) {
        revert("no");
    }
}

contract GasBurnerAuthority {
    uint256 internal sink;

    /// @dev Burns all 50,000 gas it is given (runs out of gas), so the registry must treat it as false.
    function isMarketCreator(address) external view returns (bool) {
        uint256 x;
        while (true) {
            x += sink + 1;
        }
        return x > 0;
    }
}

/// @notice RiskConfig, Treasury, MoreAuth (U-C18, U-C23) and MarketRegistry (U-C19).
contract GovernanceTest is CoreFixture {
    bytes32 internal constant OOB = keccak256("OutOfBounds(bytes32)");

    function _oob(bytes32 field) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IRiskConfig.OutOfBounds.selector, field);
    }

    // ------------------------------------------------------------------
    // MoreAuth constructor checks
    // ------------------------------------------------------------------

    function test_auth_requiresDayDelayAndGuardianRoles() public {
        address[] memory props = new address[](1);
        props[0] = multisig;
        address[] memory execs = new address[](1);
        TimelockController shortTl = new TimelockController(1 days - 1, props, execs, address(0));
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new Treasury(address(shortTl), multisig, multisig, feeTo, _defaultFees());
        TimelockController noGuardian = new TimelockController(1 days, props, execs, address(0));
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new Treasury(address(noGuardian), guardian, multisig, feeTo, _defaultFees());
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new Treasury(alice, guardian, multisig, feeTo, _defaultFees());
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new Treasury(address(timelock), guardian, multisig, address(0), _defaultFees());
    }

    function test_auth_setPauser() public {
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        risk.setPauser(alice);
        vm.prank(address(timelock));
        risk.setPauser(alice);
        assertEq(risk.pauser(), alice);
        vm.prank(address(timelock));
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        risk.setPauser(address(0));
    }

    // ------------------------------------------------------------------
    // Treasury
    // ------------------------------------------------------------------

    function test_treasury_defaults_and_maxima() public {
        FeeSchedule memory f = treasury.fees();
        assertEq(f.dollarRedeemFeeBps, 10);
        (uint16 a, uint16 b) = treasury.mintFee();
        assertEq(a + b, 40);
        (a, b) = treasury.redeemFee();
        assertEq(a + b, 40);
        FundingCurve memory c = treasury.fundingCurve();
        assertEq(c.atTarget, 0.08e18);

        vm.startPrank(address(timelock));
        f.taxMoreBps = 601;
        f.taxStakerBps = 7399;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("taxMoreBps")));
        treasury.setFees(f);
        f = _defaultFees();
        f.taxStakerBps = 7999;
        vm.expectRevert(ITreasury.BadSplit.selector);
        treasury.setFees(f);
        f = _defaultFees();
        f.fundingAtSell = 0.09e18;
        vm.expectRevert(ITreasury.BadCurve.selector);
        treasury.setFees(f);
        f = _defaultFees();
        f.mintStakerBps = 101;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("mintStakerBps")));
        treasury.setFees(f);
        f = _defaultFees();
        f.dollarRedeemFeeBps = 51;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("dollarRedeemFeeBps")));
        treasury.setFees(f);
        f = _defaultFees();
        f.fundingAtBuy = 0.31e18;
        vm.expectRevert(abi.encodeWithSelector(ITreasury.FeeTooHigh.selector, bytes32("fundingAtBuy")));
        treasury.setFees(f);
        f = _defaultFees();
        f.taxMoreBps = 600;
        f.taxStakerBps = 7400;
        treasury.setFees(f);
        assertEq(treasury.fees().taxMoreBps, 600);
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        treasury.setFeeRecipient(address(0));
        treasury.setFeeRecipient(alice);
        vm.stopPrank();
        assertEq(treasury.feeRecipient(), alice);
    }

    function test_treasury_onlyTimelock() public {
        FeeSchedule memory f = _defaultFees();
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        treasury.setFees(f);
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        treasury.setFeeRecipient(alice);
    }

    // ------------------------------------------------------------------
    // RiskConfig
    // ------------------------------------------------------------------

    function test_risk_onlyTimelockRejectsGuardianAndPauser() public {
        address s = address(stock);
        address[2] memory who = [guardian, multisig];
        for (uint256 i; i < 2; ++i) {
            vm.startPrank(who[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setPriceAges(s, 120, 86_400);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setPriceGuard(s, 1500, 3600, 900);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setStaleSpread(s, 50, 500);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setSpDiscount(s, 100);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setSpWithdrawDelay(s, 0);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setDexRoute(s, 0, address(v2), address(0), 0, 0, 100, 1e18, 300);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setReserveAsset(s, address(usd));
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setFeed(s, address(feed), false);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setListed(s, true);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.setMarketValueCap(s, uint128(CAP) + 1);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            risk.addStock(address(usd), _stockCfg(address(feed)));
            vm.stopPrank();
        }
    }

    function test_risk_pauserTightens() public {
        address s = address(stock);
        vm.startPrank(multisig);
        risk.setListed(s, false);
        assertFalse(risk.isListed(s));
        risk.setMarketValueCap(s, 1e18);
        assertEq(risk.maxMarketValueUsd(s), 1e18);
        risk.disableDex(s);
        vm.stopPrank();
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        risk.disableDex(s);
        vm.prank(address(timelock));
        risk.setListed(s, true);
        assertTrue(risk.isListed(s));
    }

    function test_risk_bounds() public {
        address s = address(stock);
        vm.startPrank(address(timelock));
        vm.expectRevert(_oob("mintMaxAge"));
        risk.setPriceAges(s, 29, 86_400);
        vm.expectRevert(_oob("mintMaxAge"));
        risk.setPriceAges(s, 601, 86_400);
        vm.expectRevert(_oob("redeemMaxAge"));
        risk.setPriceAges(s, 120, 259_201);
        vm.expectRevert(_oob("redeemMaxAge"));
        risk.setPriceAges(s, 120, 119);
        vm.expectRevert(_oob("maxStepBps"));
        risk.setPriceGuard(s, 499, 3600, 900);
        vm.expectRevert(_oob("stepWindow"));
        risk.setPriceGuard(s, 1500, 86_401, 900);
        vm.expectRevert(_oob("confirmDelay"));
        risk.setPriceGuard(s, 1500, 3600, 299);
        vm.expectRevert(_oob("staleSpreadPerHourBps"));
        risk.setStaleSpread(s, 201, 500);
        vm.expectRevert(_oob("maxStaleSpreadBps"));
        risk.setStaleSpread(s, 50, 1001);
        vm.expectRevert(_oob("spDiscountBps"));
        risk.setSpDiscount(s, 49);
        vm.expectRevert(_oob("spDiscountBps"));
        risk.setSpDiscount(s, 301);
        vm.expectRevert(_oob("spWithdrawDelay"));
        risk.setSpWithdrawDelay(s, 1 days + 1);
        vm.expectRevert(_oob("maxSlippageBps"));
        risk.setDexRoute(s, 0, address(v2), address(0), 0, 0, 301, 1e18, 300);
        vm.expectRevert(_oob("dexCooldown"));
        risk.setDexRoute(s, 0, address(v2), address(0), 0, 0, 100, 1e18, 59);
        vm.expectRevert(_oob("dexFee1"));
        risk.setDexRoute(s, 1, address(v3), address(0), 3000, 0, 100, 1e18, 300);
        vm.expectRevert(_oob("dexFee2"));
        risk.setDexRoute(s, 1, address(v3), address(usd), 2500, 3000, 100, 1e18, 300);
        vm.expectRevert(_oob("dexKind"));
        risk.setDexRoute(s, 2, address(v3), address(0), 2500, 0, 100, 1e18, 300);
        vm.expectRevert(_oob("maxDexChunkUsd"));
        risk.setDexRoute(s, 0, address(v2), address(0), 0, 0, 100, 0, 300);
        // valid values pass
        risk.setPriceAges(s, 600, 259_200);
        risk.setPriceGuard(s, 5000, 600, 7200);
        risk.setSpDiscount(s, 300);
        risk.setSpWithdrawDelay(s, 1 days);
        risk.setDexRoute(s, 1, address(v3), address(usd), 100, 10_000, 10, 1e18, 86_400);
        vm.expectRevert(IRiskConfig.UnknownStock.selector);
        risk.setSpDiscount(alice, 100);
        vm.stopPrank();
    }

    /// U-C23: a router not on the allowlist reverts RouterNotAllowed.
    function test_risk_routerAllowlist() public {
        vm.prank(address(timelock));
        vm.expectRevert(IRiskConfig.RouterNotAllowed.selector);
        risk.setDexRoute(address(stock), 0, alice, address(0), 0, 0, 100, 1e18, 300);
        vm.prank(address(timelock));
        vm.expectRevert(IRiskConfig.RouterNotAllowed.selector);
        risk.setDexRoute(address(stock), 0, address(0), address(0), 0, 0, 100, 1e18, 300);
        assertTrue(risk.isRouterAllowed(address(v2)));
    }

    /// U-C23: setFeed 2.01% away reverts FeedMismatch, 1.99% passes; a uiScaled flip is checked too.
    function test_risk_feedContinuity() public {
        MockFeed far = new MockFeed(8, "far", 102.01e8, address(this));
        MockFeed near = new MockFeed(8, "near", 101.99e8, address(this));
        vm.startPrank(address(timelock));
        vm.expectRevert(IRiskConfig.FeedMismatch.selector);
        risk.setFeed(address(stock), address(far), false);
        risk.setFeed(address(stock), address(near), false);
        StockConfig memory c = risk.config(address(stock));
        assertEq(c.feed, address(near));
        assertEq(c.feedDecimals, 8);
        vm.stopPrank();
        // uiScaled flip with a multiplier 3% away is a mismatch
        stock.setUiMultiplier(1.03e18);
        vm.prank(address(timelock));
        vm.expectRevert(IRiskConfig.FeedMismatch.selector);
        risk.setFeed(address(stock), address(near), true);
        // a feed that cannot be read is rejected
        vm.prank(address(timelock));
        vm.expectRevert(IRiskConfig.BadFeed.selector);
        risk.setFeed(address(stock), alice, false);
    }

    function test_risk_addStock() public {
        MockBStock other = new MockBStock("o", "O", address(this));
        StockConfig memory c = _stockCfg(address(feed));
        vm.startPrank(address(timelock));
        risk.addStock(address(other), c);
        vm.expectRevert(IRiskConfig.AlreadyListed.selector);
        risk.addStock(address(other), c);
        MockERC20 six = new MockERC20("six", "SIX", 6);
        vm.expectRevert(_oob("stockDecimals"));
        risk.addStock(address(six), c);
        vm.stopPrank();
        assertEq(risk.stockCount(), 2);
        assertEq(risk.config(address(other)).ceilingFrom, 2.1e18);
    }

    // ------------------------------------------------------------------
    // MarketRegistry (U-C19)
    // ------------------------------------------------------------------

    function _params(bytes32 salt) internal view returns (MarketParams memory) {
        return MarketParams({
            stock: address(stock),
            tier: Tier.X2,
            initialNav: NAV0,
            capacityUsd: CAP,
            leverageOpen: false,
            label: "NVDA2X",
            salt: salt,
            extraRewardToken: address(usd)
        });
    }

    function test_registry_createAndResolve() public {
        MarketAddresses memory pred = registry.predictMarket(creator, "s1");
        MarketAddresses memory m = _create(Tier.X2, false, "s1");
        assertEq(m.pool, pred.pool);
        assertEq(m.stabilityPool, pred.stabilityPool);
        assertEq(m.dollarToken, pred.dollarToken);
        assertEq(m.leverageToken, pred.leverageToken);
        assertEq(registry.marketCount(), 1);
        assertEq(registry.poolAt(0), m.pool);
        assertEq(registry.stabilityPoolAt(0), m.stabilityPool);
        assertEq(registry.dollarTokenAt(0), m.dollarToken);
        assertEq(registry.leverageTokenAt(0), m.leverageToken);
        address[4] memory all = [m.pool, m.stabilityPool, m.dollarToken, m.leverageToken];
        for (uint256 i; i < 4; ++i) {
            assertEq(registry.poolOf(all[i]), m.pool);
            assertEq(registry.stabilityPoolOf(all[i]), m.stabilityPool);
        }
        assertEq(registry.poolOf(alice), address(0));
        assertEq(registry.stockMarketCount(address(stock)), 1);
        assertEq(registry.stockPoolAt(address(stock), 0), m.pool);
        MarketInfo memory info = registry.marketAt(0);
        assertEq(info.creator, creator);
        assertEq(info.label, "NVDA2X");
        assertEq(pool.binder(), creator);
        assertEq(pool.marketIndex(), 0);
        assertEq(sp.extraToken(), address(usd));
        assertEq(sUSD.symbol(), "sUSD-NVDA2X");
        assertEq(sUSD.name(), "MORE Dollar NVDA2X");
        assertEq(xT.symbol(), "xNVDA2X");
        assertEq(xT.name(), "MORE Leverage NVDA2X");
        // reused salt reverts in LibClone
        vm.prank(creator);
        vm.expectRevert(LibClone.DeploymentFailed.selector);
        registry.createMarket(_params("s1"));
    }

    function test_registry_createReverts() public {
        vm.prank(alice);
        vm.expectRevert(IMarketRegistry.NotCreator.selector);
        registry.createMarket(_params("x"));
        MarketParams memory p = _params("x");
        p.label = "nvda";
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadLabel.selector);
        registry.createMarket(p);
        p.label = "ABCDEFGHIJKLMNOPQ";
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadLabel.selector);
        registry.createMarket(p);
        p.label = "";
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadLabel.selector);
        registry.createMarket(p);
        p = _params("x");
        p.capacityUsd = 0;
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createMarket(p);
        p.capacityUsd = CAP + 1;
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createMarket(p);
        p = _params("x");
        p.initialNav = 1e16 - 1;
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.BadParam.selector);
        registry.createMarket(p);
        vm.prank(multisig);
        risk.setListed(address(stock), false);
        vm.prank(creator);
        vm.expectRevert(IMarketRegistry.StockNotListed.selector);
        registry.createMarket(_params("x"));
    }

    function test_registry_authorities() public {
        GoodAuthority good = new GoodAuthority(alice);
        RevertingAuthority bad = new RevertingAuthority();
        GasBurnerAuthority burner = new GasBurnerAuthority();
        vm.startPrank(address(timelock));
        registry.setCreatorAuthority(address(bad), true);
        registry.setCreatorAuthority(address(burner), true);
        registry.setCreatorAuthority(address(good), true);
        registry.setCreatorAuthority(address(good), true); // idempotent
        assertEq(registry.creatorAuthorityCount(), 3);
        vm.stopPrank();
        assertTrue(registry.isMarketCreator(alice));
        assertFalse(registry.isMarketCreator(bob));
        vm.prank(alice);
        registry.createMarket(_params("a"));
        vm.startPrank(address(timelock));
        registry.setCreatorAuthority(address(0xA1), true);
        vm.expectRevert(IMarketRegistry.TooManyAuthorities.selector);
        registry.setCreatorAuthority(address(0xA2), true);
        registry.setCreatorAuthority(address(good), false);
        vm.stopPrank();
        assertFalse(registry.isMarketCreator(alice));
        assertEq(registry.creatorAuthorityCount(), 3);
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        registry.setCreatorAuthority(address(good), true);
        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        registry.setCreator(alice, true);
    }

    function test_registry_marketPauseUnknownPool() public {
        vm.prank(multisig);
        vm.expectRevert(IMarketRegistry.UnknownPool.selector);
        registry.setMarketMintPaused(alice, true);
    }
}
