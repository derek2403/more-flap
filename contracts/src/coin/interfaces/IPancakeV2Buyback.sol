// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The two PancakeSwap V2 router functions the CoinVault's buyback uses.
interface IPancakeV2Buyback {
    /// @notice Wrapped native token of the router.
    function WETH() external view returns (address);

    /// @notice Buys `path[last]` with native BNB; works with tokens that tax transfers.
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;
}
