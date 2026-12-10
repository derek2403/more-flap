// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Packed fee configuration of a Flap tax processor (docs/research/flap-pool-launch.md §4.1).
struct PackedFeeConfigV2 {
    uint16 marketBps;
    uint16 deflationBps;
    uint16 lpBps;
    uint16 dividendBps;
    uint16 feeRate;
    bool isWeth;
    uint16 commissionBps;
    address dividendToken;
}

/// @notice The subset of Flap's tax processor that MORE calls or reads.
interface ITaxProcessor {
    /// @notice Pays the protocol fee, the commission and the fee slots (permissionless).
    function dispatch() external;

    /// @notice Fee configuration.
    function feeConfigV2() external view returns (PackedFeeConfigV2 memory);

    /// @notice Commission in bps of the post-fee remainder.
    function commissionBps() external view returns (uint16);

    /// @notice Commission receiver.
    function commissionReceiver() external view returns (address);
}
