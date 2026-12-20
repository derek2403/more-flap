// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ICoinVaultFactory
/// @notice Flap vault factory of the platform coin (spec version `pl-v1`). Immutable. `newVault` is reachable only from
///         the Portal, and only for a launcher recorded by the `CoinLauncherFactory` that is inside `launch()`.
///         `newVault`, `isQuoteTokenSupported`, `vaultDataSchema`, `tokenCreationPolicies`, `factorySpecVersion` and
///         `upgradeVaultImplementation` come from Flap's base. The vault learns its launcher, `presaleTokens` and
///         reward length from `ICoinVault.initialize(CoinVaultInit)`.
interface ICoinVaultFactory {
    event VaultCreated(address indexed token, address indexed vault, address indexed launcher);
    event VaultImplementationUpgraded(address indexed implementation);

    error NotLauncherOfFactory(address account);
    error VaultSlotBpsMismatch();
    error WrongDistributionTarget();
    error SupplyMismatch();
    error WrongReserveAmount(uint256 got, uint256 expected);
    error BadLaunchParams(bytes32 field);
    error VaultAddressMismatch(address got, address expected);
    error TokenMismatch(address got, address expected);
    error BadSetting();
    error VaultDataLauncherMismatch(address expected, address got);

    /// @notice The paired CoinLauncherFactory.
    function launcherFactory() external view returns (address);

    /// @notice The address the vault of `token` is (or will be) deployed at.
    /// @param token The coin (predicted or real).
    function predictVault(address token) external view returns (address);

    /// @notice Vault of `token`, zero if none.
    /// @param token The coin.
    function vaultOf(address token) external view returns (address);

    /// @notice The beacon of the vaults.
    function beacon() external view returns (address);

    /// @notice Guardian only: points the beacon at a new vault implementation.
    function upgradeVaultImplementation(address newImplementation) external;
}
