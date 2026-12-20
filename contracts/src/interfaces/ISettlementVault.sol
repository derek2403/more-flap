// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ISettlementVault
/// @notice Receiver of a settled market: it is sent all the stock and reserve asset and is told the numbers that
///         fix the final split.
interface ISettlementVault {
    /// @notice A market's settlement inputs were recorded.
    event MarketSettled(
        address indexed pool,
        address indexed stock,
        address reserveAsset,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    );

    /// @notice Called by a settling pool after it has transferred `collateral` of `stock` and `reserve` of
    ///         `reserveAsset` to this contract. `msg.sender` is the pool.
    /// @param stock bStock of the market.
    /// @param reserveAsset Reserve token (zero if none).
    /// @param collateral Collateral C at settlement, in stock units.
    /// @param reserve Reserve U at settlement, in reserve-asset units.
    /// @param dollarSupply sUSD supply S.
    /// @param leverageSupply xSTOCK supply X.
    /// @param price Settlement price (WAD).
    function onSettle(
        address stock,
        address reserveAsset,
        uint256 collateral,
        uint256 reserve,
        uint256 dollarSupply,
        uint256 leverageSupply,
        uint256 price
    ) external;
}
