// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FeeSchedule, FundingCurve} from "../core/MoreTypes.sol";

/// @notice Shared fee schedule and fee recipient (SPEC-CORE §8).
interface ITreasury {
    event DistributorSet(address indexed distributor);
    error InvalidDistributor();

    /// @notice Optional distributor for the platform share of standalone leverage trades.
    function revenueDistributor() external view returns (address);
    function setRevenueDistributor(address distributor) external;

    event FeesSet(FeeSchedule fees);
    event FeeRecipientSet(address recipient);

    error FeeTooHigh(bytes32 field);
    error BadSplit();
    error BadCurve();

    /// @notice Replaces the fee schedule. Timelock only.
    function setFees(FeeSchedule calldata f) external;

    /// @notice Sets the address that receives MORE's fees. Timelock only.
    function setFeeRecipient(address r) external;

    /// @notice The full fee schedule.
    function fees() external view returns (FeeSchedule memory);

    /// @notice xSTOCK mint fee split.
    function mintFee() external view returns (uint16 stakerBps, uint16 treasuryBps);

    /// @notice xSTOCK redeem fee split.
    function redeemFee() external view returns (uint16 stakerBps, uint16 treasuryBps);

    /// @notice Funding curve points.
    function fundingCurve() external view returns (FundingCurve memory);

    /// @notice Receiver of MORE's fees.
    function feeRecipient() external view returns (address);
}
