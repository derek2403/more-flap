// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {WAD} from "../core/MoreTypes.sol";
import {ISettlementVault} from "../interfaces/ISettlementVault.sol";
import {ISettlementVaultViews} from "./interfaces/ISettlementVaultViews.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";

/// @title SettlementVault
/// @notice Holds the collateral of every settled market and pays it out to the holders of the market's sUSD and
///         xSTOCK (SPEC-V2 §9.3). No owner, no upgrade, no rescue. A pool listed in the registry may settle into it
///         once; the split is fixed at that moment and every claim reads only that book, never a price or the other
///         side. Books are per pool and arrivals are checked against the total the vault already holds of that token,
///         so two settled markets that share a stock token cannot be confused.
contract SettlementVault is ISettlementVaultViews, ReentrancyGuardTransient {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    /// @inheritdoc ISettlementVaultViews
    address public immutable registry;

    /// @inheritdoc ISettlementVaultViews
    mapping(address token => uint256 amount) public held;

    mapping(address pool => Settlement) internal _books;

    /// @param registry_ The MarketRegistry whose pools may settle here.
    constructor(address registry_) {
        if (registry_ == address(0)) revert BadAsset();
        registry = registry_;
    }

    // =====================================================================
    // Settlement (called by the pool)
    // =====================================================================

    /// @inheritdoc ISettlementVault
    function onSettle(
        address stock,
        address reserveAsset,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    ) external nonReentrant {
        address pool = msg.sender;
        if (IMarketRegistry(registry).poolOf(pool) != pool) revert NotRegistryPool();
        Settlement storage b = _books[pool];
        if (b.settled) revert AlreadySettled();
        if (price == 0) revert BadPrice();
        ILeveragePool p = ILeveragePool(pool);
        if (p.stock() != stock || p.reserveAsset() != reserveAsset) revert BadAsset();
        if (reserveAsset == address(0) && reserve != 0) revert BadAsset();

        _receive(stock, collateral);
        if (reserve != 0) _receive(reserveAsset, reserve);

        b.settled = true;
        b.stock = stock;
        b.reserveAsset = reserveAsset;
        b.dollarToken = p.dollarToken();
        b.leverageToken = p.leverageToken();
        b.reserveScale = p.reserveScale();
        b.price = price;
        b.collateral = collateral;
        b.reserve = reserve;
        b.dollarSupply = dollarSupply;
        b.leverageSupply = leverageSupply;
        _split(b);

        emit MarketSettled(pool, stock, reserveAsset, collateral, reserve, dollarSupply, leverageSupply, price);
    }

    // =====================================================================
    // Claims
    // =====================================================================

    /// @inheritdoc ISettlementVaultViews
    function claim(address pool, uint256 sAmount, uint256 xAmount)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        Settlement storage b = _books[pool];
        if (!b.settled) revert NotSettled();
        if (sAmount == 0 && xAmount == 0) revert ZeroClaim();
        if (b.dollarClaimed + sAmount > b.dollarSupply || b.leverageClaimed + xAmount > b.leverageSupply) {
            revert ClaimExceedsSupply();
        }
        (uint256 dStock, uint256 dReserve, uint256 lStock, uint256 lReserve) = _shares(b, sAmount, xAmount);
        stockOut = dStock + lStock;
        reserveOut = dReserve + lReserve;

        b.dollarClaimed += sAmount;
        b.leverageClaimed += xAmount;
        b.dollarStockPaid += dStock;
        b.dollarReservePaid += dReserve;
        b.leverageStockPaid += lStock;
        b.leverageReservePaid += lReserve;
        held[b.stock] -= stockOut;
        if (reserveOut != 0) held[b.reserveAsset] -= reserveOut;

        if (sAmount != 0) _pull(b.dollarToken, sAmount);
        if (xAmount != 0) _pull(b.leverageToken, xAmount);
        if (stockOut != 0) b.stock.safeTransfer(msg.sender, stockOut);
        if (reserveOut != 0) b.reserveAsset.safeTransfer(msg.sender, reserveOut);

        emit Claimed(pool, msg.sender, sAmount, xAmount, stockOut, reserveOut);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc ISettlementVaultViews
    function quoteClaim(address pool, uint256 sAmount, uint256 xAmount)
        external
        view
        returns (uint256 stockOut, uint256 reserveOut)
    {
        Settlement storage b = _books[pool];
        if (!b.settled) revert NotSettled();
        if (b.dollarClaimed + sAmount > b.dollarSupply || b.leverageClaimed + xAmount > b.leverageSupply) {
            revert ClaimExceedsSupply();
        }
        (uint256 dStock, uint256 dReserve, uint256 lStock, uint256 lReserve) = _shares(b, sAmount, xAmount);
        return (dStock + lStock, dReserve + lReserve);
    }

    /// @inheritdoc ISettlementVaultViews
    function settlementOf(address pool) external view returns (Settlement memory) {
        return _books[pool];
    }

    /// @inheritdoc ISettlementVaultViews
    function remaining(address pool) external view returns (uint256 stockLeft, uint256 reserveLeft) {
        Settlement storage b = _books[pool];
        stockLeft = b.collateral - b.dollarStockPaid - b.leverageStockPaid;
        reserveLeft = b.reserve - b.dollarReservePaid - b.leverageReservePaid;
    }

    // =====================================================================
    // Internals
    // =====================================================================

    /// @dev Fixes the split (SPEC-V2 §9.3). Backed (`C x price + U x scale >= S`): the dollar side is owed S dollars,
    ///      paid from the reserve asset first (whole units, rounded down) and the rest in stock at `price` (rounded
    ///      up; if the stock cannot cover it, one more reserve unit); the leverage side gets the rest. Otherwise the dollar side gets everything. With
    ///      no xSTOCK left to claim it, the dollar side also gets everything.
    function _split(Settlement storage b) internal {
        uint256 C = b.collateral;
        uint256 U = b.reserve;
        uint256 S = b.dollarSupply;
        uint256 scale = b.reserveScale;
        bool backed = C.mulDiv(b.price, WAD) + U * scale >= S;
        if (!backed || b.leverageSupply == 0) {
            b.dollarStock = C;
            b.dollarReserve = U;
            return;
        }
        uint256 dReserve = S / scale;
        if (dReserve > U) dReserve = U;
        uint256 restUsd = S - dReserve * scale;
        uint256 dStock = restUsd == 0 ? 0 : restUsd.mulDivUp(WAD, b.price);
        if (dStock > C) {
            // The stock cannot cover the sub-unit remainder of the reserve division: pay one more reserve unit
            // instead (the market is backed, so the reserve has it).
            dStock = 0;
            ++dReserve;
        }
        b.dollarStock = dStock;
        b.dollarReserve = dReserve;
        b.leverageStock = C - dStock;
        b.leverageReserve = U - dReserve;
    }

    function _shares(Settlement storage b, uint256 sAmount, uint256 xAmount)
        internal
        view
        returns (uint256 dStock, uint256 dReserve, uint256 lStock, uint256 lReserve)
    {
        if (sAmount != 0) {
            dStock = sAmount.mulDiv(b.dollarStock, b.dollarSupply);
            dReserve = sAmount.mulDiv(b.dollarReserve, b.dollarSupply);
        }
        if (xAmount != 0) {
            lStock = xAmount.mulDiv(b.leverageStock, b.leverageSupply);
            lReserve = xAmount.mulDiv(b.leverageReserve, b.leverageSupply);
        }
    }

    /// @dev Books `amount` of `token` as held after checking that at least that much arrived beyond what was held.
    function _receive(address token, uint256 amount) internal {
        uint256 bal = token.balanceOf(address(this));
        uint256 h = held[token];
        uint256 arrived = bal > h ? bal - h : 0;
        if (arrived < amount) revert ShortArrival(token, amount, arrived);
        held[token] = h + amount;
    }

    /// @dev Pulls an exact amount from the caller and keeps it.
    function _pull(address token, uint256 amount) internal {
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        if (token.balanceOf(address(this)) - before != amount) revert TransferAmountMismatch();
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }
}
