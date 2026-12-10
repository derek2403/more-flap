// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice bStock tokens expose a UI multiplier (WAD) that scales raw units to displayed units.
interface IUiMultiplier {
    /// @notice The current UI multiplier, WAD.
    function uiMultiplier() external view returns (uint256);
}
