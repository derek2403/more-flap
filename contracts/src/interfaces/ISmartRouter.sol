// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The subset of the PancakeSwap V3 SmartRouter used by the pool.
interface ISmartRouter {
    struct ExactInputParams {
        bytes path;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
    }

    /// @notice Swaps an exact input along a packed V3 path.
    function exactInput(ExactInputParams calldata params) external payable returns (uint256 amountOut);
}
