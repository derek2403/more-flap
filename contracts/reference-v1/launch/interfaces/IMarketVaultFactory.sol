// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice MORE's Flap vault factory as other MORE contracts see it.
interface IMarketVaultFactory {
    /// @notice The paired MarketLauncherFactory.
    function launcherFactory() external view returns (address);

    /// @notice The MarketRouter allowed to call `pairExitFor`.
    function router() external view returns (address);

    /// @notice Address the vault of `token` is (or will be) deployed at.
    function predictVault(address token) external view returns (address);

    /// @notice Vault of `token`, 0 if none.
    function vaultOf(address token) external view returns (address);
}
