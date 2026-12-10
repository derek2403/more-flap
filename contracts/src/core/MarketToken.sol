// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";
import {IMarketToken} from "../interfaces/IMarketToken.sol";

/// @title MarketToken
/// @notice Shared base of sUSD and xSTOCK (SPEC-CORE §5): Solady ERC-20 with EIP-2612 permit,
///         storage-based name and symbol, minted and burned only by the market's pool.
///         Deployed as a non-upgradeable minimal clone; the implementation locks itself.
abstract contract MarketToken is ERC20, IMarketToken {
    /// @inheritdoc IMarketToken
    address public pool;
    /// @inheritdoc IMarketToken
    address public registry;
    bool internal _initialized;
    string internal _name;
    string internal _symbol;

    constructor() {
        _initialized = true; // the implementation can never be initialized
    }

    /// @inheritdoc IMarketToken
    /// @dev The clone is created and initialized by the registry in one transaction, so the first
    ///      caller is the registry; it is recorded as `registry`.
    function initialize(address pool_, string calldata name_, string calldata symbol_) external {
        if (_initialized) revert AlreadyInitialized();
        if (pool_ == address(0)) revert ZeroAddress();
        _initialized = true;
        registry = msg.sender;
        pool = pool_;
        _name = name_;
        _symbol = symbol_;
    }

    /// @inheritdoc IMarketToken
    function mint(address to, uint256 amount) external {
        if (msg.sender != pool) revert NotPool();
        _mint(to, amount);
    }

    /// @inheritdoc IMarketToken
    function burn(address from, uint256 amount) external {
        if (msg.sender != pool) revert NotPool();
        _burn(from, amount);
    }

    /// @notice Token name.
    function name() public view override returns (string memory) {
        return _name;
    }

    /// @notice Token symbol.
    function symbol() public view override returns (string memory) {
        return _symbol;
    }

    /// @inheritdoc IMarketToken
    function totalSupply() public view override(ERC20, IMarketToken) returns (uint256) {
        return super.totalSupply();
    }

    /// @inheritdoc IMarketToken
    function balanceOf(address account) public view override(ERC20, IMarketToken) returns (uint256) {
        return super.balanceOf(account);
    }

    /// @dev No implicit infinite Permit2 allowance (BUILD-NOTES).
    function _givePermit2InfiniteAllowance() internal pure override returns (bool) {
        return false;
    }
}
