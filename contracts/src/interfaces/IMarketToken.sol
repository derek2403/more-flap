// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Common surface of sUSD (`DollarToken`) and xSTOCK (`LeverageToken`) (SPEC-CORE §5).
interface IMarketToken {
    error NotPool();
    error NotRegistry();
    error AlreadyInitialized();
    error ZeroAddress();

    /// @notice One-time setup by the registry that cloned the token.
    function initialize(address pool_, string calldata name_, string calldata symbol_) external;

    /// @notice The market's LeveragePool, the only minter and burner.
    function pool() external view returns (address);

    /// @notice The registry that initialized this token.
    function registry() external view returns (address);

    /// @notice Mints `amount` to `to`. Pool only.
    function mint(address to, uint256 amount) external;

    /// @notice Burns `amount` from `from` without an allowance. Pool only.
    function burn(address from, uint256 amount) external;

    /// @notice ERC-20 total supply.
    function totalSupply() external view returns (uint256);

    /// @notice ERC-20 balance.
    function balanceOf(address account) external view returns (uint256);
}
