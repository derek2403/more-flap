// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The subset of the PancakeSwap V2 router used by the pool.
interface IPancakeRouter02 {
    /// @notice Swaps an exact input along `path`.
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}
