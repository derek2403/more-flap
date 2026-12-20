// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";

import {IMarketVault} from "./interfaces/IMarketVault.sol";
import {IMarketVaultFactory} from "./interfaces/IMarketVaultFactory.sol";

/// @title MarketRouter
/// @notice Fixed approval spender for the Mini App (SPEC-FLAP §8). Stateless and immutable: no admin, no balance
///         between calls. Pulls only from `msg.sender` and delivers only to `msg.sender`, through vaults the
///         MarketVaultFactory created.
contract MarketRouter is ReentrancyGuardTransient {
    using SafeTransferLib for address;

    /// @notice The MarketVaultFactory whose vaults this router serves.
    address public immutable vaultFactory;

    error UnknownVault();
    error ZeroAddress();
    error TransferAmountMismatch();

    /// @param vaultFactory_ The MarketVaultFactory.
    constructor(address vaultFactory_) {
        if (vaultFactory_ == address(0)) revert ZeroAddress();
        vaultFactory = vaultFactory_;
    }

    /// @notice Mints market tokens with the caller's bStock and sends them to the caller.
    /// @param vault A vault of the factory.
    /// @param stockIn bStock in.
    /// @param minOut Smallest market tokens out.
    /// @return tokenOut Market tokens delivered.
    function depositLeverage(address vault, uint256 stockIn, uint256 minOut)
        external
        nonReentrant
        returns (uint256 tokenOut)
    {
        IMarketVault v = _known(vault);
        address stock = v.stock();
        _pull(stock, stockIn);
        stock.safeApprove(vault, stockIn);
        tokenOut = v.depositLeverage(stockIn, minOut);
        v.taxToken().safeTransfer(msg.sender, tokenOut);
    }

    /// @notice Mints sUSD with the caller's bStock and stakes it for the caller.
    /// @param vault A vault of the factory.
    /// @param stockIn bStock in.
    /// @param minSOut Smallest sUSD out.
    /// @return sOut sUSD staked for the caller.
    function depositDollar(address vault, uint256 stockIn, uint256 minSOut)
        external
        nonReentrant
        returns (uint256 sOut)
    {
        IMarketVault v = _known(vault);
        address stock = v.stock();
        _pull(stock, stockIn);
        stock.safeApprove(vault, stockIn);
        sOut = v.depositDollarFor(msg.sender, stockIn, minSOut);
    }

    /// @notice Redeems the caller's market tokens and sends the bStock to the caller.
    /// @param vault A vault of the factory.
    /// @param tokenIn Market tokens in.
    /// @param minStockOut Smallest bStock out.
    /// @return stockOut bStock delivered.
    function redeemLeverage(address vault, uint256 tokenIn, uint256 minStockOut)
        external
        nonReentrant
        returns (uint256 stockOut)
    {
        IMarketVault v = _known(vault);
        address t = v.taxToken();
        address stock = v.stock();
        _pull(t, tokenIn);
        t.safeApprove(vault, tokenIn);
        uint256 before = stock.balanceOf(address(this));
        v.redeemLeverage(tokenIn, minStockOut);
        stockOut = stock.balanceOf(address(this)) - before;
        stock.safeTransfer(msg.sender, stockOut);
    }

    /// @notice Pair exit of the caller's market tokens with the caller's sUSD; the vault pays the caller.
    /// @param vault A vault of the factory.
    /// @param tokenIn Market tokens in.
    /// @param minStockOut Smallest bStock out.
    /// @param minReserveOut Smallest reserve out.
    function pairExit(address vault, uint256 tokenIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        IMarketVault v = _known(vault);
        address t = v.taxToken();
        _pull(t, tokenIn);
        t.safeApprove(vault, tokenIn);
        return v.pairExitFor(msg.sender, tokenIn, minStockOut, minReserveOut);
    }

    function _known(address vault) internal view returns (IMarketVault v) {
        v = IMarketVault(vault);
        if (vault.code.length == 0 || IMarketVaultFactory(vaultFactory).vaultOf(v.taxToken()) != vault) {
            revert UnknownVault();
        }
    }

    function _pull(address token, uint256 amount) internal {
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }
}
