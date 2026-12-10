// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {WAD, BPS} from "../core/MoreTypes.sol";
import {IPancakeRouter02} from "../interfaces/IPancakeRouter02.sol";
import {ISmartRouter} from "../interfaces/ISmartRouter.sol";

/// @title PoolSwapLib
/// @notice The pool's DEX swap (SPEC-CORE §3.8). Linked library: runs in the pool's context through
///         DELEGATECALL, so approvals and balances are the pool's.
library PoolSwapLib {
    error DexOutputLow();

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
