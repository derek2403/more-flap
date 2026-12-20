// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The governance views of `MoreAuth` (Treasury, RiskConfig, MarketRegistry all expose them).
interface IMoreAuthView {
    /// @notice The 24 h TimelockController.
    function timelock() external view returns (address);

    /// @notice MORE multisig; may tighten and run keeper actions.
    function pauser() external view returns (address);

    /// @notice True while the Guardian still holds proposer and canceller on the timelock.
    function guardianVetoIntact() external view returns (bool);
}
