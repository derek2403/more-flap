// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Wrapped native token (WBNB).
interface IWETH {
    /// @notice Wraps `msg.value`.
    function deposit() external payable;

    /// @notice Unwraps `amount` to the caller.
    function withdraw(uint256 amount) external;
}
