// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {WAD, BPS} from "../core/MoreTypes.sol";
import {IPancakeRouter02} from "../interfaces/IPancakeRouter02.sol";
import {ISmartRouter} from "../interfaces/ISmartRouter.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";

import {ITreasury} from "../interfaces/ITreasury.sol";

interface ITradeDistributor {
    function collect(uint256 fee, address recipient, uint256 staker, uint256 other) external returns (uint256 pulled);
}

/// @title PoolSwapLib
/// @notice The pool's DEX swap (SPEC-CORE §3.8) and fee payout (§3.6). Linked library: runs in the pool's context through
///         DELEGATECALL, so approvals and balances are the pool's.
library PoolSwapLib {
    error DexOutputLow();
    event DistributionSkipped(address indexed distributor, uint256 eligible);

    function _share(
        address stock,
        address distributor,
        uint256 eligible,
        address recipient,
        uint256 staker,
        uint256 other
    ) private returns (uint256 pulled) {
        if (distributor == address(0) || eligible == 0) return 0;
        SafeTransferLib.safeApprove(stock, distributor, eligible);
        try ITradeDistributor(distributor).collect{gas: 450_000}(eligible, recipient, staker, other) returns (
            uint256 amount
        ) {
            pulled = amount;
        } catch {
            // Never strand exits because the distributor cannot receive this stock.
            emit DistributionSkipped(distributor, eligible);
        }
        SafeTransferLib.safeApprove(stock, distributor, 0);
    }

    /// @notice Pay the StabilityPool or retain its share for MORE when empty. Share only the current
    ///         standalone platform fee. The treasury remainder plus any parked amount goes to the fee
    ///         recipient, and when that transfer fails (a frozen or rejecting recipient) it stays parked in
    ///         `owed` instead of reverting, so fees never block a mint, redeem or pair exit (review fix). Runs in
    ///         the pool's context (DELEGATECALL), so the pool's balance pays and the pool calls the StabilityPool.
    /// @param owed The pool's parked-fee slot.
    /// @param stock The pool's bStock.
    /// @param sp The pool's StabilityPool.
    /// @param treasury The Treasury.
    /// @param recipient Standalone trade recipient, or zero for pair exits.
    /// @param fee Total fee.
    /// @param stakerBps Staker weight.
    /// @param treasuryBps Treasury weight.
    /// @return stakerPart bStock to stakers.
    /// @return treasuryPart bStock for the Treasury (paid or parked).
    function payFees(
        uint256[1] storage owed,
        address stock,
        address sp,
        address treasury,
        uint256 fee,
        uint256 stakerBps,
        uint256 treasuryBps,
        address recipient
    ) public returns (uint256 stakerPart, uint256 treasuryPart) {
        stakerPart = IStabilityPool(sp).totalDeposits() == 0 ? 0 : (fee * stakerBps) / (stakerBps + treasuryBps);
        treasuryPart = fee - stakerPart;
        if (stakerPart > 0) {
            SafeTransferLib.safeTransfer(stock, sp, stakerPart);
            IStabilityPool(sp).notifyStockFee(stakerPart);
        }
        if (recipient != address(0) && treasuryBps != 0) {
            // The unused staker share and previously parked fees always go straight to MORE.
            uint256 eligible = fee * treasuryBps / (stakerBps + treasuryBps);
            treasuryPart -= _share(
                stock, ITreasury(treasury).revenueDistributor(), eligible, recipient, stakerBps, treasuryBps
            );
        }
        _payRecipient(owed, stock, ITreasury(treasury).feeRecipient(), treasuryPart);
    }

    function _payRecipient(uint256[1] storage owed, address stock, address to, uint256 treasuryPart) private {
        uint256 total = owed[0] + treasuryPart;
        (bool ok, bytes memory ret) = stock.call(abi.encodeWithSelector(0xa9059cbb, to, total)); // transfer
        if (ok && ret.length > 0) ok = ret.length >= 32 && abi.decode(ret, (uint256)) == 1;
        owed[0] = ok ? 0 : total;
    }

    /// @notice A DEX route as configured in RiskConfig.
    struct Route {
        uint8 kind; // 0 = PancakeSwap V2 router, 1 = PancakeSwap V3 SmartRouter
        address router;
        address mid; // optional middle hop
        uint24 fee1; // V3 fee of the hop on the stock side
        uint24 fee2; // V3 fee of the hop on the reserve side (when mid != 0)
    }

    /// @notice Sizing inputs of one rebalance chunk.
    struct Chunk {
        uint256 price; // bStock price, WAD
        uint256 maxChunkUsd; // cap per swap, WAD
        uint256 slipBps; // max slippage against the oracle
        uint256 reserveScale; // 10**(18 - reserve decimals)
    }

    /// @notice Sell zone: sells `min(excessUsd, maxChunkUsd)` of bStock for the reserve, with
    ///         `minOut = ceil(stockIn * P / WAD * (BPS - slip) / BPS / reserveScale)` (SPEC-CORE §3.4).
    /// @return stockIn bStock sold (0 if nothing to sell).
    /// @return out Reserve received.
    function sellChunk(Route memory r, address stock, address reserve, uint256 excessUsd, Chunk memory c)
        public
        returns (uint256 stockIn, uint256 out)
    {
        uint256 yUsd = excessUsd < c.maxChunkUsd ? excessUsd : c.maxChunkUsd;
        stockIn = FixedPointMathLib.fullMulDiv(yUsd, WAD, c.price);
        if (stockIn == 0) return (0, 0);
        uint256 minOut = FixedPointMathLib.fullMulDivUp(
            FixedPointMathLib.fullMulDiv(stockIn, c.price, WAD), BPS - c.slipBps, BPS * c.reserveScale
        );
        out = _swap(r, stock, reserve, true, stockIn, minOut);
    }

    /// @notice Buy zone: buys bStock with `min(shortUsd, reserveUsd, maxChunkUsd)` of the reserve, with
    ///         `minOut = ceil(reserveIn * reserveScale * WAD / P * (BPS - slip) / BPS)` (SPEC-CORE §3.4).
    /// @return reserveIn Reserve sold (0 if nothing to buy).
    /// @return out bStock received.
    function buyChunk(
        Route memory r,
        address reserve,
        address stock,
        uint256 shortUsd,
        uint256 reserveUsd,
        Chunk memory c
    ) public returns (uint256 reserveIn, uint256 out) {
        uint256 yUsd = shortUsd < reserveUsd ? shortUsd : reserveUsd;
        if (yUsd > c.maxChunkUsd) yUsd = c.maxChunkUsd;
        reserveIn = yUsd / c.reserveScale;
        if (reserveIn == 0) return (0, 0);
        uint256 minOut = FixedPointMathLib.fullMulDivUp(
            FixedPointMathLib.fullMulDiv(reserveIn * c.reserveScale, WAD, c.price), BPS - c.slipBps, BPS
        );
        out = _swap(r, reserve, stock, false, reserveIn, minOut);
    }

    /// @notice Swaps exactly `amountIn` of `tokenIn` for at least `minOut` of `tokenOut`.
    /// @param r The route.
    /// @param tokenIn Token sold.
    /// @param tokenOut Token bought.
    /// @param stockIn True when `tokenIn` is the bStock (sell side); false on the buy side (fees reversed).
    /// @param amountIn Exact input.
    /// @param minOut Oracle-bounded minimum output.
    /// @return out Output measured by balance delta.
    function _swap(Route memory r, address tokenIn, address tokenOut, bool stockIn, uint256 amountIn, uint256 minOut)
        internal
        returns (uint256 out)
    {
        SafeTransferLib.safeApproveWithRetry(tokenIn, r.router, amountIn);
        uint256 balBefore = SafeTransferLib.balanceOf(tokenOut, address(this));
        if (r.kind == 0) {
            address[] memory path;
            if (r.mid == address(0)) {
                path = new address[](2);
                path[0] = tokenIn;
                path[1] = tokenOut;
            } else {
                path = new address[](3);
                path[0] = tokenIn;
                path[1] = r.mid;
                path[2] = tokenOut;
            }
            IPancakeRouter02(r.router).swapExactTokensForTokens(amountIn, minOut, path, address(this), block.timestamp);
        } else {
            bytes memory path;
            if (r.mid == address(0)) {
                path = abi.encodePacked(tokenIn, r.fee1, tokenOut);
            } else if (stockIn) {
                path = abi.encodePacked(tokenIn, r.fee1, r.mid, r.fee2, tokenOut);
            } else {
                path = abi.encodePacked(tokenIn, r.fee2, r.mid, r.fee1, tokenOut);
            }
            ISmartRouter(r.router)
                .exactInput(
                    ISmartRouter.ExactInputParams({
                        path: path, recipient: address(this), amountIn: amountIn, amountOutMinimum: minOut
                    })
                );
        }
        out = SafeTransferLib.balanceOf(tokenOut, address(this)) - balBefore;
        if (out < minOut) revert DexOutputLow();
        SafeTransferLib.safeApprove(tokenIn, r.router, 0);
    }
}
