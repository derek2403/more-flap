// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ISettlementVault} from "../../interfaces/ISettlementVault.sol";

/// @title ISettlementVaultViews
/// @notice The claim and view surface of the SettlementVault (SPEC-V2 §9.3), on top of the pool-facing `onSettle`.
interface ISettlementVaultViews is ISettlementVault {
    /// @notice One settled market's fixed books. The `*Paid` and `*Claimed` fields are the only ones that change.
    struct Settlement {
        bool settled;
        address stock;
        address reserveAsset;
        address dollarToken;
        address leverageToken;
        uint256 reserveScale;
        uint256 price;
        uint256 collateral; // C, stock units that arrived
        uint256 reserve; // U, reserve-asset units that arrived
        uint256 dollarSupply; // S
        uint256 leverageSupply; // X
        uint256 dollarStock; // the dollar side's share of the stock
        uint256 dollarReserve; // the dollar side's share of the reserve asset
        uint256 leverageStock;
        uint256 leverageReserve;
        uint256 dollarClaimed; // sUSD pulled in claims
        uint256 leverageClaimed; // xSTOCK pulled in claims
        uint256 dollarStockPaid;
        uint256 dollarReservePaid;
        uint256 leverageStockPaid;
        uint256 leverageReservePaid;
    }

    event Claimed(
        address indexed pool,
        address indexed account,
        uint256 sAmount,
        uint256 xAmount,
        uint256 stockOut,
        uint256 reserveOut
    );

    error NotRegistryPool();
    error AlreadySettled();
    error NotSettled();
    error BadPrice();
    error BadAsset();
    error ShortArrival(address token, uint256 expected, uint256 arrived);
    error ZeroClaim();
    error ClaimExceedsSupply();
    error TransferAmountMismatch();

    /// @notice Pulls `sAmount` of the market's sUSD and `xAmount` of its xSTOCK from the caller (they stay here) and
    ///         pays the caller `sAmount / S` of the dollar side and `xAmount / X` of the leverage side, rounded down.
    /// @return stockOut Stock paid.
    /// @return reserveOut Reserve asset paid.
    function claim(address pool, uint256 sAmount, uint256 xAmount)
        external
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice What `claim(pool, sAmount, xAmount)` would pay.
    function quoteClaim(address pool, uint256 sAmount, uint256 xAmount)
        external
        view
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice The fixed amounts of a settled market and what has been paid out so far.
    function settlementOf(address pool) external view returns (Settlement memory);

    /// @notice Stock and reserve asset of `pool` not yet paid out (both sides together).
    function remaining(address pool) external view returns (uint256 stockLeft, uint256 reserveLeft);

    /// @notice Stock or reserve asset of `token` the vault owes across all settled markets.
    function held(address token) external view returns (uint256);

    function registry() external view returns (address);
}
