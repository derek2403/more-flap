// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice The subset of Flap's `FlapDirectTaxToken` that MORE reads.
interface IFlapTaxToken {
    /// @notice The token's tax processor.
    function taxProcessor() external view returns (address);

    /// @notice The token's main V2 pool.
    function mainPool() external view returns (address);

    /// @notice Pool quote (WBNB for a native launch).
    function quoteToken() external view returns (address);

    /// @notice max(buyTaxRate, sellTaxRate), bps.
    function taxRate() external view returns (uint256);

    /// @notice When the tax ends (launch time + taxDuration).
    function taxExpirationTime() external view returns (uint256);
}
