// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LaunchConfig, OpeningTerms} from "../LaunchTypes.sol";

/// @notice MarketLauncher surface used by the factories.
interface IMarketLauncher {
    /// @notice One-time setup by the factory (locks the Flap salt with part of `msg.value`).
    function initialize(
        address hub,
        address creator,
        LaunchConfig calldata c,
        uint16 launchFeeBps,
        uint256 priceAtCreation,
        uint256 poolTokenRatio
    ) external payable;

    /// @notice Credits escrow the factory has just moved in. Factory only.
    function depositFrom(address account, uint8 side, uint256 amount) external;

    /// @notice Credits a creator budget the factory has just moved in. Factory only.
    function addBudgetFrom(address account, uint8 kind, uint256 amount) external payable;

    /// @notice The opening terms; reverts unless the launcher is inside `open()`.
    function openingTerms() external view returns (OpeningTerms memory);

    /// @notice Market token after open, else 0.
    function token() external view returns (address);

    /// @notice MarketVault after open, else 0.
    function vault() external view returns (address);

    /// @notice LeveragePool after open, else 0.
    function pool() external view returns (address);

    /// @notice The wallet that created the launch.
    function creator() external view returns (address);

    /// @notice The pool quote (address(0) = native).
    function quoteToken() external view returns (address);

    /// @notice The escrowed bStock.
    function stock() external view returns (address);
}
