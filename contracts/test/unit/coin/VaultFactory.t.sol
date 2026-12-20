// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {IPortalTypes} from "../../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../../src/flap/Distribution.sol";
import {VaultDataSchema, FactoryPolicy} from "../../../src/flap/IVaultSchemas.sol";
import {CoinVault} from "../../../src/coin/CoinVault.sol";
import {CoinVaultFactory} from "../../../src/coin/CoinVaultFactory.sol";
import {CoinVaultInit, LaunchTerms} from "../../../src/coin/CoinTypes.sol";
import {ICoinVault} from "../../../src/coin/interfaces/ICoinVault.sol";
import {ICoinVaultFactory} from "../../../src/coin/interfaces/ICoinVaultFactory.sol";
import {MockERC20} from "../../utils/MockERC20.sol";

/// @dev The Portal's `getLauncher`, as seen by the vault factory.
contract VaultMockPortal {
    mapping(address => address) public factoryOf;

    function set(address launcher, address launcherFactory) external {
        factoryOf[launcher] = launcherFactory;
    }

    function getLauncher(address launcher) external view returns (address) {
        return factoryOf[launcher];
    }
}

/// @dev What the vault factory reads of the CoinLauncherFactory.
contract VaultMockLauncherFactory {
    address public launcher;
    address public treasury;
    mapping(address => bool) public isLauncher;

    constructor(address treasury_) {
        treasury = treasury_;
    }

    function setLauncher(address l, bool recorded, bool current) external {
        isLauncher[l] = recorded;
        launcher = current ? l : address(0);
    }
}

contract VaultMockTreasury {
    address public feeRecipient;

    constructor(address r) {
        feeRecipient = r;
    }
}

/// @dev The launcher's `launchTerms()`, which reverts outside `launch()`.
contract VaultMockLauncher {
    error NotLaunching();

    LaunchTerms internal _t;
    bool public inside = true;

    function set(LaunchTerms memory t) external {
        _t = t;
    }

    function setInside(bool v) external {
        inside = v;
    }

    function launchTerms() external view returns (LaunchTerms memory) {
        if (!inside) revert NotLaunching();
        return _t;
    }
}

/// @notice The vault factory: Hub-only `newVault`, the launcher and shape checks, the beacon with a Guardian-only
///         upgrade, and the vault it creates running its intake (SPEC-V2 §4.4).
contract VaultFactoryTest is Test {
    address internal constant HUB = 0x000042108465206185A077Edc3F3fd2b49060000;
    address internal constant FLAP_GUARDIAN = 0x00004d58290854c5E9880F4b5B1993c6Ad8b0000;

    uint8 internal constant KIND = 0; // LaunchKind.DIRECT_V2_POOL_TAX
    uint256 internal constant SUPPLY = 1_000_000_000e18;
    uint256 internal constant POOL = 100_000_000e18;
    uint256 internal constant PRESALE = 100_000_000e18;
    uint256 internal constant RESERVE = SUPPLY - POOL - PRESALE;
    uint256 internal constant DURATION = 4 * 365 days;

    address internal feeTo = makeAddr("feeTo");
    address internal stranger = makeAddr("stranger");

    VaultMockLauncherFactory internal lf;
    VaultMockLauncher internal launcher;
    VaultMockTreasury internal treasury;
    CoinVault internal impl;
    CoinVaultFactory internal factory;
    MockERC20 internal token;

    function setUp() public {
        vm.chainId(97);
        vm.etch(HUB, address(new VaultMockPortal()).code);
        treasury = new VaultMockTreasury(feeTo);
        lf = new VaultMockLauncherFactory(address(treasury));
        launcher = new VaultMockLauncher();
        impl = new CoinVault(makeAddr("registry"), address(treasury), makeAddr("router"), address(0xF001), address(0xF002));
        factory = new CoinVaultFactory(address(lf), address(impl));
        token = new MockERC20("MORE", "MORE", 18);
        VaultMockPortal(HUB).set(address(launcher), address(lf));
        lf.setLauncher(address(launcher), true, true);
        launcher.set(_terms());
    }

    function _terms() internal view returns (LaunchTerms memory t) {
        t = LaunchTerms({
            token: address(token),
            vault: factory.predictVault(address(token)),
            totalSupply: SUPPLY,
            poolToken: POOL,
            presaleTokens: PRESALE,
            reserveTokens: RESERVE,
            rewardDuration: DURATION,
            taxBps: 300
        });
    }

    function _params(bytes memory vaultData)
        internal
        view
        returns (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d)
    {
        IPortalTypes.FeeConfig[] memory fees = new IPortalTypes.FeeConfig[](1);
        fees[0] = IPortalTypes.FeeConfig({
            feeType: IPortalTypes.FeeSlotType.VAULT,
            bps: 10_000,
            configData: abi.encode(IPortalTypes.FeeConfigVault(address(factory), vaultData))
        });
        p.name = "MORE";
        p.symbol = "MORE";
        p.totalSupply = SUPPLY;
        p.quoteToken = address(0);
        p.poolQuote = 12.5 ether;
        p.poolToken = POOL;
        p.buyTaxRate = 300;
        p.sellTaxRate = 300;
        p.taxDuration = type(uint32).max;
        p.feeConfigs = fees;
        p.commissionReceiver = feeTo;
        d = Distribution({
            target: DistributionTarget.VAULT, strategy: address(0), amount: uint128(SUPPLY - POOL), configData: ""
        });
    }

    function _create(IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) internal returns (address) {
        vm.prank(HUB);
        return factory.newVault(address(token), address(launcher), KIND, abi.encode(p, d));
    }

    function _createDefault() internal returns (address) {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        return _create(p, d);
    }

    // ------------------------------------------------------------------
    // Creation
    // ------------------------------------------------------------------

    function test_NewVault_CreatesTheVaultAtThePredictedAddress() public {
        address predicted = factory.predictVault(address(token));
        vm.expectEmit(address(factory));
        emit ICoinVaultFactory.VaultCreated(address(token), predicted, address(launcher));
        address v = _createDefault();
        assertEq(v, predicted);
        assertEq(factory.vaultOf(address(token)), v);
        assertGt(v.code.length, 0);
        CoinVault cv = CoinVault(payable(v));
        assertEq(cv.factory(), address(factory));
        assertEq(cv.token(), address(token));
        assertEq(cv.launcher(), address(launcher));
        assertEq(cv.presaleTokens(), PRESALE);
        CoinVaultInit memory c = cv.config();
        assertEq(c.reserveTokens, RESERVE);
        assertEq(c.rewardDuration, DURATION);
        assertEq(cv.moreBps(), 5000);
    }

    function test_NewVault_AcceptsVaultDataNamingTheLauncher() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params(abi.encode(address(launcher)));
        assertEq(_create(p, d), factory.predictVault(address(token)));
    }

    function test_NewVault_VaultDataNamingAnotherAddressReverts() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params(abi.encode(stranger));
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVaultFactory.VaultDataLauncherMismatch.selector, address(launcher), stranger)
        );
        _create(p, d);
        (p, d) = _params(hex"01");
        vm.expectRevert(abi.encodeWithSignature("InvalidVaultData()"));
        _create(p, d);
    }

    function test_NewVault_VaultThenTakesTheHubsDistribution() public {
        address v = _createDefault();
        token.mint(HUB, SUPPLY - POOL);
        vm.startPrank(HUB);
        token.approve(v, SUPPLY - POOL);
        CoinVault(payable(v)).initializeDistribution(address(token), SUPPLY - POOL, "", bytes32(0));
        vm.stopPrank();
        assertEq(token.balanceOf(address(launcher)), PRESALE);
        assertEq(token.balanceOf(v), RESERVE - SUPPLY / 10);
        assertEq(CoinVault(payable(v)).reserve(), RESERVE - SUPPLY / 10);
    }

    function test_NewVault_OnlyOncePerToken() public {
        _createDefault();
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.prank(HUB);
        vm.expectRevert();
        factory.newVault(address(token), address(launcher), KIND, abi.encode(p, d));
    }

    // ------------------------------------------------------------------
    // Who may call and for whom
    // ------------------------------------------------------------------

    function test_NewVault_OnlyTheHub() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("NotHub(address)", stranger));
        factory.newVault(address(token), address(launcher), KIND, abi.encode(p, d));
    }

    function test_NewVault_LauncherMustBeFromThePairedFactory() public {
        VaultMockPortal(HUB).set(address(launcher), makeAddr("otherFactory"));
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.NotLauncherOfFactory.selector, address(launcher)));
        _create(p, d);
    }

    function test_NewVault_LauncherMustBeRecordedByTheLauncherFactory() public {
        lf.setLauncher(address(launcher), false, true);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.NotLauncherOfFactory.selector, address(launcher)));
        _create(p, d);
    }

    function test_NewVault_LauncherMustBeTheCurrentOne() public {
        lf.setLauncher(address(launcher), true, false);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.NotLauncherOfFactory.selector, address(launcher)));
        _create(p, d);
    }

    function test_NewVault_LauncherMustBeInsideLaunch() public {
        launcher.setInside(false);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(VaultMockLauncher.NotLaunching.selector);
        _create(p, d);
    }

    function test_NewVault_MissingVaultSlotReverts() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        p.feeConfigs[0].configData = abi.encode(IPortalTypes.FeeConfigVault(stranger, ""));
        vm.expectRevert(abi.encodeWithSignature("MissingVaultSlot(address)", address(factory)));
        _create(p, d);
    }

    // ------------------------------------------------------------------
    // Launch shape
    // ------------------------------------------------------------------

    function test_Shape_SlotMustTakeAllOfTheRemainder() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        p.feeConfigs[0].bps = 9999;
        vm.expectRevert(ICoinVaultFactory.VaultSlotBpsMismatch.selector);
        _create(p, d);
        // Two slots, even with the vault one at 10,000 bps, are not the launch shape.
        (p, d) = _params("");
        IPortalTypes.FeeConfig[] memory two = new IPortalTypes.FeeConfig[](2);
        two[0] = p.feeConfigs[0];
        two[1] = IPortalTypes.FeeConfig(IPortalTypes.FeeSlotType.MARKETING, 1, "");
        p.feeConfigs = two;
        vm.expectRevert(ICoinVaultFactory.VaultSlotBpsMismatch.selector);
        _create(p, d);
    }

    function test_Shape_DistributionTargetAndAmount() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        d.target = DistributionTarget.EXPLICIT;
        vm.expectRevert(ICoinVaultFactory.WrongDistributionTarget.selector);
        _create(p, d);
        (p, d) = _params("");
        d.amount += 1;
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVaultFactory.WrongReserveAmount.selector, SUPPLY - POOL + 1, SUPPLY - POOL)
        );
        _create(p, d);
    }

    function test_Shape_SupplyMustMatchTheLauncher() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        p.totalSupply = SUPPLY + 1;
        vm.expectRevert(ICoinVaultFactory.SupplyMismatch.selector);
        _create(p, d);
        (p, d) = _params("");
        p.poolToken = POOL + 1;
        vm.expectRevert(ICoinVaultFactory.SupplyMismatch.selector);
        _create(p, d);
    }

    function test_Shape_LauncherSplitMustAddUpToTheDistribution() public {
        LaunchTerms memory t = _terms();
        t.presaleTokens += 1;
        launcher.set(t);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVaultFactory.WrongReserveAmount.selector, SUPPLY - POOL, SUPPLY - POOL)
        );
        _create(p, d);
    }

    function test_Shape_TokenMustBeTheLaunchersToken() public {
        LaunchTerms memory t = _terms();
        t.token = stranger;
        launcher.set(t);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.TokenMismatch.selector, stranger, address(token)));
        _create(p, d);
    }

    function test_Shape_VaultAddressMustBeThePredictedOne() public {
        LaunchTerms memory t = _terms();
        t.vault = stranger;
        launcher.set(t);
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.expectRevert(
            abi.encodeWithSelector(
                ICoinVaultFactory.VaultAddressMismatch.selector, stranger, factory.predictVault(address(token))
            )
        );
        _create(p, d);
    }

    function test_Shape_LaunchSettings() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        p.quoteToken = makeAddr("usdt");
        // The base rejects an unsupported quote before the shape is read.
        vm.expectRevert(abi.encodeWithSignature("UnsupportedQuoteToken(address)", p.quoteToken));
        _create(p, d);

        (p, d) = _params("");
        p.sellTaxRate = 301;
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("taxRate")));
        _create(p, d);

        (p, d) = _params("");
        p.buyTaxRate = 400;
        p.sellTaxRate = 400;
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("taxRate")));
        _create(p, d);

        (p, d) = _params("");
        p.taxDuration = 365 days;
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("taxDuration")));
        _create(p, d);

        (p, d) = _params("");
        p.antiFarmerDuration = 1;
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("antiFarmerDuration"))
        );
        _create(p, d);

        (p, d) = _params("");
        p.creatorBuyQuote = 1;
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("creatorBuyQuote")));
        _create(p, d);

        (p, d) = _params("");
        p.exemptAddrs = new address[](1);
        vm.expectRevert(abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("exemptAddrs")));
        _create(p, d);

        (p, d) = _params("");
        p.commissionReceiver = stranger;
        vm.expectRevert(
            abi.encodeWithSelector(ICoinVaultFactory.BadLaunchParams.selector, bytes32("commissionReceiver"))
        );
        _create(p, d);
    }

    function test_Shape_OnlyTheDirectV2PoolLaunchKind() public {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d) = _params("");
        vm.prank(HUB);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedLaunchKind(uint8)", uint8(1)));
        factory.newVault(address(token), address(launcher), 1, abi.encode(p, d));
    }

    // ------------------------------------------------------------------
    // Flap surface and the beacon
    // ------------------------------------------------------------------

    function test_Surface_VersionQuotesAndSchema() public view {
        assertEq(factory.factorySpecVersion(), "pl-v1");
        assertTrue(factory.isQuoteTokenSupported(address(0)));
        assertFalse(factory.isQuoteTokenSupported(address(token)));
        VaultDataSchema memory s = factory.vaultDataSchema();
        assertEq(s.fields.length, 0);
        assertGt(bytes(s.description).length, 0);
        FactoryPolicy[] memory pol = factory.tokenCreationPolicies();
        assertEq(pol.length, 5);
        assertEq(pol[4].target, "creator");
        assertEq(abi.decode(pol[4].value, (address)), address(lf));
        assertEq(factory.launcherFactory(), address(lf));
        assertEq(factory.beaconImplementation(), address(impl));
    }

    function test_Upgrade_OnlyTheFlapGuardianMovesTheBeacon() public {
        address v = _createDefault();
        CoinVault newImpl = new CoinVault(makeAddr("registry2"), address(treasury), makeAddr("router2"), address(0xF001), address(0xF002));

        address[3] memory nope = [stranger, address(this), feeTo];
        for (uint256 i; i < nope.length; ++i) {
            vm.prank(nope[i]);
            vm.expectRevert(abi.encodeWithSignature("NotGuardian(address)", nope[i]));
            factory.upgradeVaultImplementation(address(newImpl));
        }
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        factory.upgradeVaultImplementation(address(0));

        vm.prank(FLAP_GUARDIAN);
        vm.expectEmit(address(factory));
        emit ICoinVaultFactory.VaultImplementationUpgraded(address(newImpl));
        factory.upgradeVaultImplementation(address(newImpl));
        assertEq(factory.beaconImplementation(), address(newImpl));
        assertEq(CoinVault(payable(v)).registry(), makeAddr("registry2"), "the live vault runs the new code");
        assertEq(CoinVault(payable(v)).token(), address(token), "its state is kept");
    }

    function test_Constructor_RejectsZeroAddresses() public {
        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        new CoinVaultFactory(address(0), address(impl));
        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        new CoinVaultFactory(address(lf), address(0));
    }
}
