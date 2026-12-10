// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "../../utils/LaunchFixture.sol";
import {IPortalTypes} from "../../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../../src/flap/Distribution.sol";
import {DirectLaunchVaultFactoryBase} from "../../../src/flap/DirectLaunchVaultFactoryBase.sol";
import {FactoryPolicy} from "../../../src/flap/IVaultSchemas.sol";
import {MockERC20} from "../../utils/MockERC20.sol";

/// @dev A launcher stand-in that reports chosen opening terms.
contract MockLauncher {
    OpeningTerms internal _t;
    bool public launching;

    function set(OpeningTerms memory t, bool l) external {
        _t = t;
        launching = l;
    }

    function openingTerms() external view returns (OpeningTerms memory) {
        if (!launching) revert MarketLauncher.NotLaunching();
        return _t;
    }
}

/// @notice MarketVaultFactory (TEST-PLAN U-VF01..U-VF10).
contract VaultFactoryTest is LaunchFixture {
    MockLauncher internal ml;
    address internal constant TOKEN = address(0x1234567777);

    function setUp() public override {
        super.setUp();
        ml = new MockLauncher();
        portal.registerLauncher(address(ml), address(lf));
        ml.set(_terms(), true);
    }

    function _terms() internal view returns (OpeningTerms memory t) {
        t.stock = address(stock);
        t.quoteToken = address(0);
        t.totalSupply = 400_000e18;
        t.poolToken = 15_300e18;
        t.xOut = 41_300e18;
        t.userX = 26_000e18;
        t.taxBps = 100;
        t.taxDuration = type(uint32).max;
        t.commissionReceiver = feeTo;
        t.taxStakerBps = 8000;
        t.taxCushionBps = 2000;
    }

    function _params() internal view returns (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) {
        p.totalSupply = 400_000e18;
        p.poolToken = 15_300e18;
        p.poolQuote = 34e18;
        p.buyTaxRate = 100;
        p.sellTaxRate = 100;
        p.taxDuration = type(uint32).max;
        p.commissionReceiver = feeTo;
        p.feeConfigs = new IPortalTypes.FeeConfig[](1);
        p.feeConfigs[0] = _slot(address(vf), 10_000, abi.encode(address(ml)));
        d = Distribution(DistributionTarget.VAULT, address(0), uint128(400_000e18 - 15_300e18), "");
    }

    function _slot(address f, uint16 bps, bytes memory vaultData)
        internal
        pure
        returns (IPortalTypes.FeeConfig memory)
    {
        return IPortalTypes.FeeConfig(
            IPortalTypes.FeeSlotType.VAULT, bps, abi.encode(IPortalTypes.FeeConfigVault(f, vaultData))
        );
    }

    function _call(IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d, bytes memory err) internal {
        vm.prank(HUB);
        vm.expectRevert(err);
        vf.newVault(TOKEN, address(ml), 0, abi.encode(p, d));
    }

    function test_UVF01_versionAndQuotes() public view {
        assertEq(vf.factorySpecVersion(), "pl-v1");
        assertTrue(vf.isQuoteTokenSupported(address(0)));
        assertTrue(vf.isQuoteTokenSupported(address(usd)));
        assertFalse(vf.isQuoteTokenSupported(address(weth)));
        FactoryPolicy[] memory pol = vf.tokenCreationPolicies();
        assertEq(pol.length, 6);
        assertEq(vf.vaultDataSchema().fields.length, 1);
        assertEq(vf.vaultDataSchema().fields[0].name, "launcher");
    }

    function test_UVF02_onlyHub() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params();
        vm.expectRevert(abi.encodeWithSelector(DirectLaunchVaultFactoryBase.NotHub.selector, address(this)));
        vf.newVault(TOKEN, address(ml), 0, abi.encode(p, d));
    }

    function test_UVF03_pairingAndLaunching() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params();
        MockLauncher other = new MockLauncher();
        p.feeConfigs[0] = _slot(address(vf), 10_000, abi.encode(address(other)));
        vm.prank(HUB);
        vm.expectRevert(abi.encodeWithSelector(MarketVaultFactory.NotFromLauncherFactory.selector, address(other)));
        vf.newVault(TOKEN, address(other), 0, abi.encode(p, d));
        (p, d) = _params();
        ml.set(_terms(), false);
        _call(p, d, abi.encodeWithSelector(MarketLauncher.NotLaunching.selector));
    }

    function test_UVF04_slotsKindAndVaultData() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params();
        p.feeConfigs[0].feeType = IPortalTypes.FeeSlotType.MARKETING;
        _call(p, d, abi.encodeWithSelector(DirectLaunchVaultFactoryBase.MissingVaultSlot.selector, address(vf)));
        (p, d) = _params();
        IPortalTypes.FeeConfig[] memory two = new IPortalTypes.FeeConfig[](2);
        two[0] = _slot(address(vf), 5000, abi.encode(address(ml)));
        two[1] = _slot(address(vf), 5000, abi.encode(address(ml)));
        p.feeConfigs = two;
        _call(p, d, abi.encodeWithSelector(DirectLaunchVaultFactoryBase.DuplicateVaultSlot.selector, address(vf)));
        (p, d) = _params();
        p.feeConfigs[0].bps = 0;
        _call(p, d, abi.encodeWithSelector(DirectLaunchVaultFactoryBase.ZeroVaultSlotBps.selector));
        (p, d) = _params();
        vm.prank(HUB);
        vm.expectRevert(abi.encodeWithSelector(DirectLaunchVaultFactoryBase.UnsupportedLaunchKind.selector, 1));
        vf.newVault(TOKEN, address(ml), 1, abi.encode(p, d));
        p.feeConfigs[0] = _slot(address(vf), 10_000, abi.encode(address(ml), uint256(1)));
        _call(p, d, abi.encodeWithSelector(DirectLaunchVaultFactoryBase.InvalidVaultData.selector));
        p.feeConfigs[0] = _slot(address(vf), 10_000, abi.encode(alice));
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.VaultDataLauncherMismatch.selector, address(ml), alice));
        (p, d) = _params();
        p.quoteToken = address(weth);
        _call(p, d, abi.encodeWithSelector(DirectLaunchVaultFactoryBase.UnsupportedQuoteToken.selector, address(weth)));
    }

    function test_UVF05_launchShape() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params();
        p.feeConfigs[0].bps = 9000;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.VaultSlotBpsMismatch.selector, 9000, 10_000));
        (p, d) = _params();
        d.target = DistributionTarget.EXPLICIT;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.WrongDistributionTarget.selector, 1));
        (p, d) = _params();
        d.amount -= 1;
        _call(
            p, d, abi.encodeWithSelector(MarketVaultFactory.WrongReserveAmount.selector, uint256(d.amount), 384_700e18)
        );
        (p, d) = _params();
        p.totalSupply += 1;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.SupplyMismatch.selector));
        (p, d) = _params();
        p.quoteToken = address(usd);
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("quoteToken")));
        (p, d) = _params();
        p.sellTaxRate = 200;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadTax.selector));
        (p, d) = _params();
        p.taxDuration = 1;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("taxDuration")));
        (p, d) = _params();
        p.commissionReceiver = alice;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("commissionReceiver")));
        (p, d) = _params();
        p.creatorBuyQuote = 1;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("creatorBuyQuote")));
        (p, d) = _params();
        p.exemptAddrs = new address[](1);
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("exemptAddrs")));
        (p, d) = _params();
        p.antiFarmerDuration = 60;
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadLaunchParams.selector, bytes32("antiFarmerDuration")));
        // a market that is not bound to the predicted vault
        (p, d) = _params();
        _create(Tier.X2, false, bytes32("unbound"));
        OpeningTerms memory t = _terms();
        (t.pool, t.leverageToken) = (address(pool), address(xT));
        ml.set(t, true);
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.MarketNotReady.selector));
    }

    function test_UVF10_routeAndSplit() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params();
        MockERC20 usd2 = new MockERC20("USD2", "USD2", 18);
        vm.prank(address(timelock));
        fc.setQuote(address(usd2), address(0), 7200, 3600);
        OpeningTerms memory t = _terms();
        t.quoteToken = address(usd2);
        ml.set(t, true);
        p.quoteToken = address(usd2);
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.NoRoute.selector));
        t = _terms();
        t.taxCushionBps = 1000;
        ml.set(t, true);
        (p, d) = _params();
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadTaxSplit.selector));
        t = _terms();
        (t.taxMoreBps, t.taxStakerBps) = (100, 7900); // MORE share with the commission on
        ml.set(t, true);
        _call(p, d, abi.encodeWithSelector(MarketVaultFactory.BadTaxSplit.selector));
    }

    function test_UVF06_vaultAddress_UVF09_resolvers() public {
        address predicted = vf.predictVault(_cfgToken());
        _openF2X();
        assertEq(address(mv), predicted, "vault at predictVault(token)");
        assertEq(pool.leverageMinter(), address(mv), "seed minted to the same address");
        assertEq(vf.vaultOf(address(nvda)), address(mv));
        assertEq(vf.vaultCount(), 1);
        assertEq(vf.vaultAt(0), address(mv));
        assertEq(mv.factory(), address(vf));
        assertEq(mv.vaultSpecVersion(), "pl-v1");
    }

    function test_UVF08_upgrade() public {
        _openF2X();
        uint256 inv = mv.inventory();
        address impl2 = address(new MarketVault());
        vm.expectRevert(abi.encodeWithSelector(DirectLaunchVaultFactoryBase.NotGuardian.selector, address(this)));
        vf.upgradeVaultImplementation(impl2);
        vm.prank(guardian);
        vf.upgradeVaultImplementation(impl2);
        assertEq(vf.beaconImplementation(), impl2);
        assertEq(mv.inventory(), inv, "state survives");
        assertEq(mv.taxToken(), address(nvda), "state survives");
        _deployFlap(true, 0, 5000, 2 days);
        vm.prank(guardian);
        vf.upgradeVaultImplementation(impl2);
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(MarketVaultFactory.UpgradeNotReady.selector, block.timestamp + 2 days));
        vf.applyUpgrade();
        vm.warp(block.timestamp + 2 days);
        vm.prank(guardian);
        vf.applyUpgrade();
        assertEq(vf.beaconImplementation(), impl2);
    }

    function _cfgToken() internal view returns (address) {
        return lf.predictToken(SALTS[0]);
    }
}
