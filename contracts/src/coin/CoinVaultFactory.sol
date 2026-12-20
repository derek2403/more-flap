// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";

import {DirectLaunchVaultFactoryBase} from "../flap/DirectLaunchVaultFactoryBase.sol";
import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../flap/Distribution.sol";
import {VaultDataSchema, FieldDescriptor, FactoryPolicy} from "../flap/IVaultSchemas.sol";

import {ITreasury} from "../interfaces/ITreasury.sol";

import {LaunchTerms, CoinVaultInit, VAULT_SLOT_BPS} from "./CoinTypes.sol";
import {ICoinLauncher} from "./interfaces/ICoinLauncher.sol";
import {ICoinLauncherFactory} from "./interfaces/ICoinLauncherFactory.sol";
import {ICoinVault} from "./interfaces/ICoinVault.sol";
import {ICoinVaultFactory} from "./interfaces/ICoinVaultFactory.sol";

/// @title CoinVaultFactory
/// @notice Creates the CoinVault of the MORE platform coin inside `Portal.launchTaxTokenV2` (SPEC-V2 §4.4). Accepts
///         only the launcher recorded by the paired CoinLauncherFactory while it is inside `launch()`, and only the
///         exact launch shape of SPEC-V2 §4.1; everything is checked before deploying and the token is never
///         called. Immutable; the vault sits behind a beacon only the Flap Guardian can upgrade.
contract CoinVaultFactory is DirectLaunchVaultFactoryBase, ICoinVaultFactory {
    /// @inheritdoc ICoinVaultFactory
    address public immutable launcherFactory;
    /// @inheritdoc ICoinVaultFactory
    address public immutable beacon;

    /// @inheritdoc ICoinVaultFactory
    mapping(address => address) public vaultOf;

    /// @param launcherFactory_ The paired CoinLauncherFactory.
    /// @param vaultImpl CoinVault implementation (initializers disabled).
    constructor(address launcherFactory_, address vaultImpl) {
        if (launcherFactory_ == address(0) || vaultImpl == address(0)) revert ZeroAddress();
        launcherFactory = launcherFactory_;
        beacon = address(new UpgradeableBeacon(address(this), vaultImpl));
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Hub only, inside the launch, before the token exists. `creator` is the launcher. The vault data is
    ///      either empty or the launcher's address; anything else reverts.
    function newVault(address token, address creator, uint8 launchKind, bytes calldata launchParams)
        external
        override
        onlyHub
        returns (address vault)
    {
        (IPortalTypes.CreateTaxTokenParams memory p, Distribution memory d, bytes memory vaultData) =
            _validateLaunch(token, creator, launchKind, launchParams);
        ICoinLauncherFactory lf = ICoinLauncherFactory(launcherFactory);
        if (
            IPortal(_getHub()).getLauncher(creator).launcherFactory != launcherFactory || !lf.isLauncher(creator)
                || lf.launcher() != creator
        ) revert NotLauncherOfFactory(creator);
        if (vaultData.length != 0) {
            if (vaultData.length != 32) revert InvalidVaultData();
            address named = abi.decode(vaultData, (address));
            if (named != creator) revert VaultDataLauncherMismatch(creator, named);
        }
        // Reverts unless the launcher is inside launch().
        LaunchTerms memory t = ICoinLauncher(creator).launchTerms();
        _checkShape(p, d, t, token, lf);

        vault = predictVault(token);
        if (t.vault != vault) revert VaultAddressMismatch(t.vault, vault);
        address v = LibClone.deployDeterministicERC1967BeaconProxy(beacon, bytes32(uint256(uint160(token))));
        if (v != vault) revert VaultAddressMismatch(v, vault);
        ICoinVault(v)
            .initialize(
                CoinVaultInit({
                    token: token,
                    launcher: creator,
                    presaleTokens: t.presaleTokens,
                    reserveTokens: t.reserveTokens,
                    rewardDuration: t.rewardDuration
                })
            );
        vaultOf[token] = v;
        emit VaultCreated(token, v, creator);
    }

    /// @dev Launch shape of SPEC-V2 §4.1.
    function _checkShape(
        IPortalTypes.CreateTaxTokenParams memory p,
        Distribution memory d,
        LaunchTerms memory t,
        address token,
        ICoinLauncherFactory lf
    ) internal view {
        if (t.token != token) revert TokenMismatch(t.token, token);
        uint16 slot = p.feeConfigs.length == 1 ? p.feeConfigs[0].bps : 0;
        if (slot != VAULT_SLOT_BPS) revert VaultSlotBpsMismatch();
        if (d.target != DistributionTarget.VAULT) revert WrongDistributionTarget();
        if (p.totalSupply != t.totalSupply || p.poolToken != t.poolToken || p.poolToken >= p.totalSupply) {
            revert SupplyMismatch();
        }
        uint256 expected = p.totalSupply - p.poolToken;
        if (d.amount != expected || t.presaleTokens + t.reserveTokens != expected) {
            revert WrongReserveAmount(d.amount, expected);
        }
        if (p.quoteToken != address(0)) revert BadLaunchParams("quoteToken");
        if (p.buyTaxRate != p.sellTaxRate || p.buyTaxRate != t.taxBps) revert BadLaunchParams("taxRate");
        if (p.taxDuration != type(uint32).max) revert BadLaunchParams("taxDuration");
        if (p.antiFarmerDuration != 0) revert BadLaunchParams("antiFarmerDuration");
        if (p.creatorBuyQuote != 0) revert BadLaunchParams("creatorBuyQuote");
        if (p.exemptAddrs.length != 0) revert BadLaunchParams("exemptAddrs");
        if (p.commissionReceiver != ITreasury(lf.treasury()).feeRecipient()) {
            revert BadLaunchParams("commissionReceiver");
        }
    }

    // =====================================================================
    // Flap surface
    // =====================================================================

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Only native BNB: the coin's tax arrives as BNB.
    function isQuoteTokenSupported(address quoteToken) public pure override returns (bool) {
        return quoteToken == address(0);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function vaultDataSchema() public pure override returns (VaultDataSchema memory s) {
        s.description = "MORE platform coin vault: holds the reward reserve, streams it to sUSD stakers, and handles "
            "the coin's tax. No data is needed; the CoinLauncher creates the vault.";
        s.fields = new FieldDescriptor[](0);
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    function factorySpecVersion() public pure override returns (string memory) {
        return "pl-v1";
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Informational; `newVault` enforces each of them.
    function tokenCreationPolicies() public view override returns (FactoryPolicy[] memory r) {
        r = new FactoryPolicy[](5);
        r[0] = FactoryPolicy(
            "distribution.target",
            "eq",
            abi.encode(uint8(DistributionTarget.VAULT)),
            "The reserve and the presale tokens go to this launch's vault."
        );
        r[1] = FactoryPolicy(
            "vaultSlotBps", "eq", abi.encode(uint256(VAULT_SLOT_BPS)), "The VAULT slot takes the whole remainder."
        );
        r[2] = FactoryPolicy("quoteToken", "eq", abi.encode(address(0)), "Native BNB only.");
        r[3] = FactoryPolicy(
            "taxDuration", "eq", abi.encode(uint256(type(uint32).max)), "The tax is permanent, buy equals sell."
        );
        r[4] = FactoryPolicy(
            "creator",
            "eq",
            abi.encode(launcherFactory),
            "Only the CoinLauncher of the paired CoinLauncherFactory (this address), inside launch()."
        );
    }

    /// @inheritdoc DirectLaunchVaultFactoryBase
    /// @dev Guardian only.
    function upgradeVaultImplementation(address newImplementation)
        external
        override(DirectLaunchVaultFactoryBase, ICoinVaultFactory)
        onlyGuardian
    {
        if (newImplementation == address(0)) revert ZeroAddress();
        UpgradeableBeacon(beacon).upgradeTo(newImplementation);
        emit VaultImplementationUpgraded(newImplementation);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @notice Current vault implementation.
    function beaconImplementation() external view returns (address) {
        return UpgradeableBeacon(beacon).implementation();
    }

    /// @inheritdoc ICoinVaultFactory
    function predictVault(address token) public view returns (address) {
        return
            LibClone.predictDeterministicAddressERC1967BeaconProxy(
                beacon, bytes32(uint256(uint160(token))), address(this)
            );
    }
}
