// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {MoreAuth} from "../core/MoreAuth.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";

/// @notice Only the reserve balance may be drawn for a governance-approved incident, and only into a live market of
///         the same stock, as collateral donated to that pool (`LeveragePool.donateCollateral`). The donation raises
///         the value behind the pool's xSTOCK and sUSD holders; nobody can receive the reserve directly.
abstract contract ProtocolReserve is MoreAuth, ReentrancyGuard {
    mapping(address stock => uint256) public reserve;
    event ReserveDrawn(address indexed stock, address indexed recipient, uint256 amount, bytes32 indexed incident);
    error InvalidDraw();

    /// @dev The registry whose pools may receive a draw.
    function _reserveRegistry() internal view virtual returns (IMarketRegistry);

    /// @notice Timelock: donates `amount` of `stock`'s reserve to `pool` as collateral, for the incident `incident`.
    /// @param stock The reserve to draw from.
    /// @param pool A registry pool of `stock` that is seeded and not settled; it receives the stock as collateral.
    /// @param amount Stock to donate, at most the booked reserve.
    /// @param incident A non-zero reference to the published loss assessment.
    function drawReserve(address stock, address pool, uint256 amount, bytes32 incident)
        external
        onlyTimelock
        nonReentrant
    {
        if (
            incident == 0 || amount == 0 || amount > reserve[stock] || pool == address(0)
                || _reserveRegistry().poolOf(pool) != pool || ILeveragePool(pool).stock() != stock
                || ILeveragePool(pool).settled()
        ) {
            revert InvalidDraw();
        }
        reserve[stock] -= amount;
        uint256 held = SafeTransferLib.balanceOf(stock, address(this));
        SafeTransferLib.safeApprove(stock, pool, amount);
        ILeveragePool(pool).donateCollateral(amount);
        SafeTransferLib.safeApprove(stock, pool, 0);
        if (held - SafeTransferLib.balanceOf(stock, address(this)) != amount) revert InvalidDraw();
        emit ReserveDrawn(stock, pool, amount, incident);
    }
}
