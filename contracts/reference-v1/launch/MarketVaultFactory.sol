// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";

import {DirectLaunchVaultFactoryBase} from "../flap/DirectLaunchVaultFactoryBase.sol";
import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../flap/Distribution.sol";
import {VaultDataSchema, FieldDescriptor, FactoryPolicy} from "../flap/IVaultSchemas.sol";

import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {ILeverageToken} from "../interfaces/ILeverageToken.sol";

import {OpeningTerms, MIN_TAX_BPS} from "./LaunchTypes.sol";
import {IFlapConfig} from "./interfaces/IFlapConfig.sol";
import {IMarketLauncher} from "./interfaces/IMarketLauncher.sol";
import {IMarketVaultFactory} from "./interfaces/IMarketVaultFactory.sol";
import {IMarketLauncherFactory} from "./interfaces/IMarketLauncherFactory.sol";
import {IMarketVault, VaultInit} from "./interfaces/IMarketVault.sol";

/// @title MarketVaultFactory
/// @notice Creates the MarketVault of a MORE launch inside `Portal.launchTaxTokenV2` (SPEC-FLAP §6). Accepts only
///         launchers of the paired MarketLauncherFactory that are inside `open()`, and only the exact launch shape
///         of SPEC-FLAP §5.2; everything is checked before deploying, and the token is never called. Immutable;
///         vaults sit behind a beacon only the Flap Guardian can upgrade.
contract MarketVaultFactory is DirectLaunchVaultFactoryBase, IMarketVaultFactory {
    /// @notice The VAULT slot must take the whole post-fee remainder.
    uint16 public constant VAULT_SLOT_BPS = 10_000;

    /// @inheritdoc IMarketVaultFactory
    address public immutable launcherFactory;
    /// @notice MORE FlapConfig (quotes and conversion routes).
    address public immutable flapConfig;
    /// @inheritdoc IMarketVaultFactory
    address public immutable router;
    /// @notice Wrapped native token.
    address public immutable wbnb;
    /// @notice When true, vaults keep their inventory in Flap's Token Dock.
    bool public immutable dockInventory;
    /// @notice Delay on Guardian upgrades (0 = Flap's standard, immediate).
    uint32 public immutable upgradeDelay;
    /// @notice Beacon of every vault; owned by this factory.
    address public immutable beacon;

    /// @inheritdoc IMarketVaultFactory
    mapping(address => address) public vaultOf;
    address[] internal _vaults;
    /// @notice Queued vault implementation (only when `upgradeDelay > 0`).
    address public pendingImpl;
    /// @notice When `pendingImpl` may be applied.
    uint256 public pendingAt;

    event MarketVaultCreated(address indexed vault, address indexed token, address indexed launcher);
    event FlapVaultImplementationUpgraded(address implementation);
    event VaultUpgradeQueued(address implementation, uint256 readyAt);

    error NotFromLauncherFactory(address launcher);
    error VaultDataLauncherMismatch(address expected, address got);
    error VaultSlotBpsMismatch(uint16 got, uint16 expected);
    error WrongDistributionTarget(uint8 got);
    error WrongReserveAmount(uint256 got, uint256 expected);
    error SupplyMismatch();
    error BadTax();
    error BadTaxSplit();
    error NoRoute();
    error BadLaunchParams(bytes32 field);
    error MarketNotReady();
    error VaultAddressMismatch();
    error UpgradeNotReady(uint256 readyAt);

    /// @param launcherFactory_ The paired MarketLauncherFactory (deployed next, at a predicted address).
    /// @param vaultImpl MarketVault implementation (initializers disabled).
    /// @param flapConfig_ FlapConfig.
    /// @param router_ MarketRouter (deployed after the factories, at a predicted address).
    /// @param wbnb_ Wrapped native token.
    /// @param dockInventory_ Keep inventory in Flap's Token Dock.
    /// @param upgradeDelay_ Delay on Guardian upgrades.
    constructor(
        address launcherFactory_,
        address vaultImpl,
        address flapConfig_,
        address router_,
        address wbnb_,
        bool dockInventory_,
        uint32 upgradeDelay_
    ) {
        if (
            launcherFactory_ == address(0) || vaultImpl == address(0) || flapConfig_ == address(0)
                || router_ == address(0) || wbnb_ == address(0)
        ) revert ZeroAddress();
        launcherFactory = launcherFactory_;
        flapConfig = flapConfig_;
        router = router_;
        wbnb = wbnb_;
        dockInventory = dockInventory_;
        upgradeDelay = upgradeDelay_;
        beacon = address(new UpgradeableBeacon(address(this), vaultImpl));
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Hub only, inside the launch, before the token exists (SPEC-FLAP §6.3). `creator` is the launcher.
    function newVault(address token, address creator, uint8 launchKind, bytes calldata launchParams)
        external
        override
        onlyHub
        returns (address vault)
    {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d, bytes memory vaultData) =
            _validateLaunch(token, creator, launchKind, launchParams);
        if (IPortal(_getHub()).getLauncher(creator).launcherFactory != launcherFactory) {
            revert NotFromLauncherFactory(creator);
        }
        if (vaultData.length != 32) revert InvalidVaultData();
        address named = abi.decode(vaultData, (address));
        if (named != creator) revert VaultDataLauncherMismatch(creator, named);
        OpeningTerms memory t = IMarketLauncher(creator).openingTerms();
        _checkShape(p, d, t);
        vault = predictVault(token);
        _checkMarket(t, vault);

        address v = LibClone.deployDeterministicERC1967BeaconProxy(beacon, bytes32(uint256(uint160(token))));
        if (v != vault) revert VaultAddressMismatch();
        IMarketVault(v).initialize(_vaultInit(token, creator, t, d.amount));
        vaultOf[token] = v;
        _vaults.push(v);
        emit MarketVaultCreated(v, token, creator);
    }

    /// @dev Launch shape of SPEC-FLAP §5.2 (step 5).
    function _checkShape(IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d, OpeningTerms memory t)
        internal
        view
    {
        uint16 slot = p.feeConfigs.length == 1 ? p.feeConfigs[0].bps : 0;
        if (slot != VAULT_SLOT_BPS) revert VaultSlotBpsMismatch(slot, VAULT_SLOT_BPS);
        if (d.target != DistributionTarget.VAULT) revert WrongDistributionTarget(uint8(d.target));
        if (p.totalSupply != t.totalSupply || p.poolToken != t.poolToken || p.poolToken >= p.totalSupply) {
            revert SupplyMismatch();
        }
        if (d.amount != p.totalSupply - p.poolToken) revert WrongReserveAmount(d.amount, p.totalSupply - p.poolToken);
        if (p.quoteToken != t.quoteToken) revert BadLaunchParams("quoteToken");
        if (!IFlapConfig(flapConfig).hasRoute(p.quoteToken, t.stock)) revert NoRoute();
        if (p.buyTaxRate != p.sellTaxRate || p.buyTaxRate != t.taxBps || p.buyTaxRate < MIN_TAX_BPS) revert BadTax();
        if (p.taxDuration != t.taxDuration) revert BadLaunchParams("taxDuration");
        if (p.antiFarmerDuration != 0) revert BadLaunchParams("antiFarmerDuration");
        if (p.commissionReceiver != t.commissionReceiver) revert BadLaunchParams("commissionReceiver");
        if (p.creatorBuyQuote != 0) revert BadLaunchParams("creatorBuyQuote");
        if (p.exemptAddrs.length != 0) revert BadLaunchParams("exemptAddrs");
        uint256 cap = t.commissionReceiver != address(0) ? 0 : (t.taxBps <= 100 ? 600 : 60_000 / t.taxBps);
        if (uint256(t.taxMoreBps) + t.taxStakerBps + t.taxCushionBps != 10_000 || t.taxMoreBps > cap) {
            revert BadTaxSplit();
        }
    }

    /// @dev Market state (step 6): the pool is bound to the vault and the vault holds exactly xOut xSTOCK.
    function _checkMarket(OpeningTerms memory t, address vault) internal view {
        ILeveragePool pool = ILeveragePool(t.pool);
        if (pool.leverageMinter() != vault || pool.operator() != vault) revert MarketNotReady();
        if (ILeverageToken(t.leverageToken).balanceOf(vault) != t.xOut) revert MarketNotReady();
        if (t.xOut != t.poolToken + t.userX) revert MarketNotReady();
    }

    function _vaultInit(address token, address launcher, OpeningTerms memory t, uint256 reserve)
        internal
        view
        returns (VaultInit memory v)
    {
        IMarketLauncherFactory lf = IMarketLauncherFactory(launcherFactory);
        v.taxToken = token;
        v.launcher = launcher;
        v.stock = t.stock;
        v.quoteToken = t.quoteToken;
        v.wbnb = wbnb;
        v.pool = t.pool;
        v.stabilityPool = t.stabilityPool;
        v.dollarToken = t.dollarToken;
        v.leverageToken = t.leverageToken;
        v.registry = lf.registry();
        v.riskConfig = lf.riskConfig();
        v.treasury = lf.treasury();
        v.flapConfig = flapConfig;
        v.router = router;
        v.dockInventory = dockInventory;
        v.totalSupply = t.totalSupply;
        v.reserve = reserve;
        v.userX = t.userX;
        v.taxBps = t.taxBps;
        v.commissionReceiver = t.commissionReceiver;
        v.taxMoreBps = t.taxMoreBps;
        v.taxStakerBps = t.taxStakerBps;
        v.taxCushionBps = t.taxCushionBps;
    }

    // =====================================================================
    // Flap surface
    // =====================================================================

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Truthful for the quote alone; `newVault` also requires a conversion route for the launch's stock.
    function isQuoteTokenSupported(address quoteToken) public view override returns (bool) {
        return IFlapConfig(flapConfig).isQuoteSupported(quoteToken);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function vaultDataSchema() public pure override returns (VaultDataSchema memory s) {
        s.description = "MORE market vault: holds the market token inventory, mints and redeems it 1:1 against "
            "xSTOCK, and passes tax revenue to sUSD stakers and the market cushion. Set by the MarketLauncher, not "
            "by hand.";
        s.fields = new FieldDescriptor[](1);
        s.fields[0] = FieldDescriptor("launcher", "address", "The MarketLauncher that is opening", 0);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function factorySpecVersion() public pure override returns (string memory) {
        return "pl-v1";
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Informational; `newVault` enforces each of them.
    function tokenCreationPolicies() public view override returns (FactoryPolicy[] memory r) {
        r = new FactoryPolicy[](6);
        r[0] = FactoryPolicy(
            "distribution.target",
            "eq",
            abi.encode(uint8(DistributionTarget.VAULT)),
            "The inventory goes to this launch's vault."
        );
        r[1] = FactoryPolicy(
            "vaultSlotBps", "eq", abi.encode(uint256(VAULT_SLOT_BPS)), "The VAULT slot takes the whole remainder."
        );
        r[2] = FactoryPolicy(
            "quoteToken",
            "in",
            abi.encode(flapConfig),
            "Quotes enabled in FlapConfig (this address) with a route to the stock."
        );
        r[3] = FactoryPolicy("buyTaxRate", "gte", abi.encode(uint256(MIN_TAX_BPS)), "Tax is never 0; buy equals sell.");
        r[4] = FactoryPolicy(
            "taxDuration",
            "eq",
            abi.encode(uint256(IMarketLauncherFactory(launcherFactory).launcherSettings().taxDuration)),
            "Permanent tax by default: the launcher factory's taxDuration."
        );
        r[5] = FactoryPolicy(
            "creator",
            "eq",
            abi.encode(launcherFactory),
            "Only MarketLaunchers of the paired MarketLauncherFactory (this address)."
        );
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Guardian only. With `upgradeDelay > 0` the upgrade is queued and applied by `applyUpgrade`.
    function upgradeVaultImplementation(address newImplementation) external override onlyGuardian {
        if (newImplementation == address(0)) revert ZeroAddress();
        if (upgradeDelay == 0) {
            UpgradeableBeacon(beacon).upgradeTo(newImplementation);
            emit FlapVaultImplementationUpgraded(newImplementation);
        } else {
            pendingImpl = newImplementation;
            pendingAt = block.timestamp + upgradeDelay;
            emit VaultUpgradeQueued(newImplementation, pendingAt);
        }
    }

    /// @notice Applies a queued vault upgrade after `upgradeDelay`. Guardian only.
    function applyUpgrade() external onlyGuardian {
        address impl = pendingImpl;
        if (impl == address(0) || block.timestamp < pendingAt) revert UpgradeNotReady(pendingAt);
        pendingImpl = address(0);
        pendingAt = 0;
        UpgradeableBeacon(beacon).upgradeTo(impl);
        emit FlapVaultImplementationUpgraded(impl);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @notice Current vault implementation.
    function beaconImplementation() external view returns (address) {
        return UpgradeableBeacon(beacon).implementation();
    }

    /// @inheritdoc IMarketVaultFactory
    function predictVault(address token) public view returns (address) {
        return
            LibClone.predictDeterministicAddressERC1967BeaconProxy(
                beacon, bytes32(uint256(uint160(token))), address(this)
            );
    }

    /// @notice Number of vaults.
    function vaultCount() external view returns (uint256) {
        return _vaults.length;
    }

    /// @notice Vault `i`.
    /// @param i Index.
    function vaultAt(uint256 i) external view returns (address) {
        return _vaults[i];
    }
}
