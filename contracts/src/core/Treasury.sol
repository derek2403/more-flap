// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TradingFees} from "../libraries/TradingFees.sol";

import {MoreAuth} from "./MoreAuth.sol";
import {FeeSchedule, FundingCurve, BPS} from "./MoreTypes.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";

/// @title Treasury
/// @notice Fee schedule for every market, its fixed maxima, and MORE's fee recipient (SPEC-CORE §8).
///         Holds no funds: fees are sent straight to `feeRecipient`.
contract Treasury is MoreAuth, ITreasury {
    uint16 public constant MAX_MINT_STAKER_BPS = 30;
    uint16 public constant MAX_MINT_TREASURY_BPS = 15;
    uint16 public constant MAX_REDEEM_STAKER_BPS = 30;
    uint16 public constant MAX_REDEEM_TREASURY_BPS = 15;
    /// @notice Hard maximum of the sUSD mint fee (1%), fixed in code; the timelock sets the fee within it.
    uint16 public constant MAX_DOLLAR_MINT_FEE_BPS = 100;
    uint16 public constant MAX_DOLLAR_REDEEM_FEE_BPS = 50;
    uint16 public constant MAX_FUNDING_TREASURY_BPS = 2000;
    uint16 public constant MAX_LAUNCH_FEE_BPS = 200;
    uint16 public constant MAX_TAX_MORE_BPS = 600;
    uint64 public constant MAX_FUNDING_AT_BUY = 0.3e18;

    FeeSchedule internal _fees;
    /// @notice Receiver of MORE's fees (the MORE multisig).
    address public feeRecipient;
    address public revenueDistributor;

    /// @notice Zero disables revenue sharing. Funding and coin tax always use feeRecipient.
    function setRevenueDistributor(address distributor) external onlyTimelock {
        if (distributor != address(0) && IRevenueSource(distributor).treasury() != address(this)) {
            revert InvalidDistributor();
        }
        revenueDistributor = distributor;
        emit DistributorSet(distributor);
    }

    constructor(
        address timelock_,
        address guardian_,
        address pauser_,
        address feeRecipient_,
        FeeSchedule memory initial
    ) MoreAuth(timelock_, guardian_, pauser_) {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        _validate(initial);
        _fees = initial;
        feeRecipient = feeRecipient_;
        emit FeesSet(initial);
        emit FeeRecipientSet(feeRecipient_);
    }

    /// @notice The default schedule: 0.3% + 0.1% each way, 0.1% sUSD mint, 0.1% sUSD redeem, 10% of funding,
    ///         1% launch fee, tax 0 / 80 / 20, funding 15% / 8% / 2%.
    function defaultFees() public pure returns (FeeSchedule memory f) {
        f = FeeSchedule({
            mintStakerBps: 30,
            mintTreasuryBps: 10,
            redeemStakerBps: 30,
            redeemTreasuryBps: 10,
            dollarMintFeeBps: 10,
            dollarRedeemFeeBps: 10,
            fundingTreasuryBps: 1000,
            launchFeeBps: 100,
            taxMoreBps: 0,
            taxStakerBps: 8000,
            taxCushionBps: 2000,
            fundingAtBuy: 0.15e18,
            fundingAtTarget: 0.08e18,
            fundingAtSell: 0.02e18
        });
    }

    /// @inheritdoc ITreasury
    function setFees(FeeSchedule calldata f) external onlyTimelock {
        _validate(f);
        _fees = f;
        emit FeesSet(f);
    }

    /// @inheritdoc ITreasury
    function setFeeRecipient(address r) external onlyTimelock {
        if (r == address(0)) revert ZeroAddress();
        feeRecipient = r;
        emit FeeRecipientSet(r);
    }

    /// @inheritdoc ITreasury
    function fees() external view returns (FeeSchedule memory) {
        return _fees;
    }

    /// @inheritdoc ITreasury
    function mintFee() external view returns (uint16 stakerBps, uint16 treasuryBps) {
        return (_fees.mintStakerBps, _fees.mintTreasuryBps);
    }

    /// @inheritdoc ITreasury
    function redeemFee() external view returns (uint16 stakerBps, uint16 treasuryBps) {
        return (_fees.redeemStakerBps, _fees.redeemTreasuryBps);
    }

    /// @inheritdoc ITreasury
    function fundingCurve() external view returns (FundingCurve memory) {
        return FundingCurve(_fees.fundingAtBuy, _fees.fundingAtTarget, _fees.fundingAtSell);
    }

    function _validate(FeeSchedule memory f) internal pure {
        if (f.mintStakerBps > MAX_MINT_STAKER_BPS) revert FeeTooHigh("mintStakerBps");
        if (f.mintTreasuryBps > MAX_MINT_TREASURY_BPS) revert FeeTooHigh("mintTreasuryBps");
        if (f.redeemStakerBps > MAX_REDEEM_STAKER_BPS) revert FeeTooHigh("redeemStakerBps");
        if (f.redeemTreasuryBps > MAX_REDEEM_TREASURY_BPS) revert FeeTooHigh("redeemTreasuryBps");
        if (
            !TradingFees.valid(f.mintStakerBps, 0, f.mintTreasuryBps)
                || !TradingFees.valid(f.redeemStakerBps, 0, f.redeemTreasuryBps)
        ) revert BadSplit();
        if (f.dollarMintFeeBps > MAX_DOLLAR_MINT_FEE_BPS) revert FeeTooHigh("dollarMintFeeBps");
        if (f.dollarRedeemFeeBps > MAX_DOLLAR_REDEEM_FEE_BPS) revert FeeTooHigh("dollarRedeemFeeBps");
        if (f.fundingTreasuryBps > MAX_FUNDING_TREASURY_BPS) revert FeeTooHigh("fundingTreasuryBps");
        if (f.launchFeeBps > MAX_LAUNCH_FEE_BPS) revert FeeTooHigh("launchFeeBps");
        if (f.taxMoreBps > MAX_TAX_MORE_BPS) revert FeeTooHigh("taxMoreBps");
        if (f.fundingAtBuy > MAX_FUNDING_AT_BUY) revert FeeTooHigh("fundingAtBuy");
        if (uint256(f.taxMoreBps) + f.taxStakerBps + f.taxCushionBps != BPS) revert BadSplit();
        if (f.fundingAtBuy < f.fundingAtTarget || f.fundingAtTarget < f.fundingAtSell) revert BadCurve();
    }
}

interface IRevenueSource {
    function treasury() external view returns (address);
}
