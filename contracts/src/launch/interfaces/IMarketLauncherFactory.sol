// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LauncherSettings} from "../LaunchTypes.sol";

/// @notice MORE's Flap launcher factory as launchers, vault factories and vaults see it.
interface IMarketLauncherFactory {
    /// @notice True when `stock` may be launched.
    function isWhitelisted(address stock) external view returns (bool);

    /// @notice True when `account` is a launcher this factory deployed.
    function isLauncher(address account) external view returns (bool);

    /// @notice Indexes the calling launcher's market token. A launcher of this factory, once.
    function recordOpen(address token) external;

    /// @notice The factory settings every launcher copies.
    function launcherSettings() external view returns (LauncherSettings memory);

    /// @notice Core MarketRegistry.
    function registry() external view returns (address);

    /// @notice Core RiskConfig.
    function riskConfig() external view returns (address);

    /// @notice Core Treasury.
    function treasury() external view returns (address);
}
