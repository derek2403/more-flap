// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";

import {IMoreGateway} from "./interfaces/IMoreGateway.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";

/// @dev The RiskConfig reads the gateway passes through (`riskConfig` is an immutable of the registry).
interface IRiskStocks {
    function stockCount() external view returns (uint256);

    function stocks(uint256 i) external view returns (address);

    function isListed(address stock) external view returns (bool);
}

interface IRegistryRisk {
    function riskConfig() external view returns (address);
}

/// @title MoreGateway
/// @notice Stateless, immutable operator of every v2 market and the one fixed approval spender the Mini App uses
///         (SPEC-V2 §3.1). It pulls only from `msg.sender`, delivers only to `msg.sender` and ends every call with
///         no stock, sUSD or xSTOCK of its own: anything left over is sent to the caller. A user who called
///         `setOperatorBlocked(true)` on a pool cannot use the operator functions and uses the pool directly.
/// @dev The registry lists a market's four contracts; only an exact pool address passes `_known`.
contract MoreGateway is IMoreGateway, ReentrancyGuardTransient {
    using SafeTransferLib for address;

    /// @inheritdoc IMoreGateway
    address public immutable registry;

    /// @param registry_ The MarketRegistry whose markets this gateway serves.
    constructor(IMarketRegistry registry_) {
        if (address(registry_) == address(0)) revert ZeroAddress();
        registry = address(registry_);
    }

    /// @inheritdoc IMoreGateway
    function depositLeverage(address pool, uint256 stockIn, uint256 minXOut)
        external
        nonReentrant
        returns (uint256 xOut)
    {
        ILeveragePool p = _known(pool);
        if (stockIn == 0) revert ZeroAmount();
        address stock = p.stock();
        _pull(stock, stockIn);
        stock.safeApprove(pool, stockIn);
        xOut = p.mintLeverage(stockIn, minXOut, msg.sender);
        _sweep(stock);
    }

    /// @inheritdoc IMoreGateway
    function depositDollar(address pool, uint256 stockIn, uint256 minSOut)
        external
        nonReentrant
        returns (uint256 sOut)
    {
        ILeveragePool p = _known(pool);
        if (stockIn == 0) revert ZeroAmount();
        address stock = p.stock();
        _pull(stock, stockIn);
        stock.safeApprove(pool, stockIn);
        sOut = p.mintDollarAndStake(stockIn, minSOut, msg.sender);
        _sweep(stock);
    }

    /// @inheritdoc IMoreGateway
    function redeemLeverage(address pool, uint256 xIn, uint256 minStockOut)
        external
        nonReentrant
        returns (uint256 stockOut)
    {
        ILeveragePool p = _known(pool);
        if (xIn == 0) revert ZeroAmount();
        address x = p.leverageToken();
        _pull(x, xIn);
        (stockOut,) = p.redeemLeverage(xIn, minStockOut, msg.sender);
        _sweep(x);
    }

    /// @inheritdoc IMoreGateway
    function unstake(address pool, uint256 amount) external nonReentrant returns (uint256 withdrawn) {
        ILeveragePool p = _known(pool);
        if (amount == 0) revert ZeroAmount();
        withdrawn = IStabilityPool(p.stabilityPool()).withdrawFor(msg.sender, amount);
    }

    /// @inheritdoc IMoreGateway
    function requestUnstake(address pool, uint256 amount) external nonReentrant {
        ILeveragePool p = _known(pool);
        if (amount == 0) revert ZeroAmount();
        IStabilityPool(p.stabilityPool()).requestWithdrawFor(msg.sender, amount);
    }

    /// @inheritdoc IMoreGateway
    function stake(address pool, uint256 amount) external nonReentrant {
        ILeveragePool p = _known(pool);
        if (amount == 0) revert ZeroAmount();
        address s = p.dollarToken();
        address sp = p.stabilityPool();
        _pull(s, amount);
        s.safeApprove(sp, amount);
        IStabilityPool(sp).depositFor(msg.sender, amount);
        _sweep(s);
    }

    /// @inheritdoc IMoreGateway
    function unstakeAndRedeem(address pool, uint256 amount, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        ILeveragePool p = _known(pool);
        if (amount == 0) revert ZeroAmount();
        uint256 withdrawn = IStabilityPool(p.stabilityPool()).withdrawFor(msg.sender, amount);
        (stockOut, reserveOut) = p.redeemDollarFor(msg.sender, withdrawn, minStockOut, minReserveOut);
    }

    /// @inheritdoc IMoreGateway
    function redeemDollar(address pool, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        ILeveragePool p = _known(pool);
        if (sIn == 0) revert ZeroAmount();
        (stockOut, reserveOut) = p.redeemDollarFor(msg.sender, sIn, minStockOut, minReserveOut);
    }

    /// @inheritdoc IMoreGateway
    function claim(address pool) external nonReentrant returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut) {
        ILeveragePool p = _known(pool);
        return IStabilityPool(p.stabilityPool()).claimFor(msg.sender);
    }

    /// @inheritdoc IMoreGateway
    /// @dev The pool is accrued first, so the sUSD supply used to size the exit already holds the funding the pool
    ///      would mint during the redeem; sizing before that left the wallet short by the new funding for a caller
    ///      whose sUSD was all staked. The sUSD needed is `ceil(xIn x S / X)`, the pool's own formula. The caller's stake is withdrawn first
    ///      (as operator, to the caller's wallet), up to that amount; the pool then burns the sUSD from the caller's
    ///      wallet as operator, so the shortfall, if any, comes from the wallet and a caller short of sUSD reverts.
    function pairExit(address pool, uint256 xIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        ILeveragePool p = _known(pool);
        if (xIn == 0) revert ZeroAmount();
        address x = p.leverageToken();
        p.accrue();
        uint256 xSupply = _supply(x);
        if (xSupply != 0) {
            uint256 needed = FixedPointMathLib.fullMulDivUp(xIn, _supply(p.dollarToken()), xSupply);
            IStabilityPool sp = IStabilityPool(p.stabilityPool());
            uint256 staked = sp.depositOf(msg.sender);
            uint256 fromStake = needed < staked ? needed : staked;
            if (fromStake != 0) sp.withdrawFor(msg.sender, fromStake);
        }
        _pull(x, xIn);
        (sBurned, stockOut, reserveOut) = p.redeemPair(xIn, msg.sender, minStockOut, minReserveOut, msg.sender);
        _sweep(x);
    }

    /// @inheritdoc IMoreGateway
    function stockOf(address pool) external view returns (address) {
        return _known(pool).stock();
    }

    /// @inheritdoc IMoreGateway
    function leverageTokenOf(address pool) external view returns (address) {
        return _known(pool).leverageToken();
    }

    /// @inheritdoc IMoreGateway
    function dollarTokenOf(address pool) external view returns (address) {
        return _known(pool).dollarToken();
    }

    /// @inheritdoc IMoreGateway
    function stockCount() external view returns (uint256) {
        return _risk().stockCount();
    }

    /// @inheritdoc IMoreGateway
    function stockAt(uint256 i) external view returns (address) {
        return _risk().stocks(i);
    }

    /// @inheritdoc IMoreGateway
    function stockListed(address stock) external view returns (bool) {
        return _risk().isListed(stock);
    }

    function _risk() internal view returns (IRiskStocks) {
        return IRiskStocks(IRegistryRisk(registry).riskConfig());
    }

    /// @dev Reverts `UnknownMarket` unless `pool` is a pool the registry lists (not one of its other contracts).
    function _known(address pool) internal view returns (ILeveragePool) {
        if (IMarketRegistry(registry).poolOf(pool) != pool || pool == address(0)) revert UnknownMarket(pool);
        return ILeveragePool(pool);
    }

    /// @dev Pulls exactly `amount` of `token` from the caller or reverts.
    function _pull(address token, uint256 amount) internal {
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
    }

    /// @dev Sends any balance of `token` left in the gateway to the caller.
    function _sweep(address token) internal {
        uint256 left = token.balanceOf(address(this));
        if (left != 0) token.safeTransfer(msg.sender, left);
    }

    function _supply(address token) internal view returns (uint256) {
        return IERC20Supply(token).totalSupply();
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }
}

interface IERC20Supply {
    function totalSupply() external view returns (uint256);
}
