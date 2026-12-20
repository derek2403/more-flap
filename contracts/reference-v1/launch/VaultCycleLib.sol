// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {WAD, BPS, PoolState} from "../core/MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {ISmartRouter} from "../interfaces/ISmartRouter.sol";

import {MIN_CHUNK_USD, NO_ROUTE_FALLBACK} from "./LaunchTypes.sol";
import {VaultBook} from "./VaultBook.sol";
import {IFlapConfig, QuotePrice, SwapRoute} from "./interfaces/IFlapConfig.sol";
import {IWETH} from "./interfaces/IWETH.sol";
import {VaultInit, VaultState} from "./interfaces/IMarketVault.sol";

/// @notice PancakeSwap V2 router swaps used for tax conversion.
interface IV2SwapRouter {
    /// @notice Swaps exact native along `path`.
    function swapExactETHForTokens(uint256 amountOutMin, address[] calldata path, address to, uint256 deadline)
        external
        payable
        returns (uint256[] memory amounts);

    /// @notice Swaps an exact ERC-20 input along `path`.
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}

/// @title VaultCycleLib
/// @notice The steps of `MarketVault.cycle()` after booking and splitting (SPEC-FLAP §7.6) and `cover()` (§7.7):
///         pay MORE, convert one chunk of quote into bStock (V2 or V3), the 7-day staker fallback, compound the
///         cushion, staker rewards, cushion stake. External linked library run by delegatecall from the vault;
///         each step runs inside a vault self-call so a failing step reverts alone.
library VaultCycleLib {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    event MorePaid(address indexed to, uint256 amount);
    event Converted(uint256 quoteIn, uint256 stockOut, uint256 minOut, uint256 quoteUsd, uint256 price);
    event StakerQuotePaid(uint256 amount);
    event StakerRewardAdded(uint256 stockIn, uint256 sUsd);
    event CushionStaked(uint256 stockIn, uint256 sUsd);
    event CushionCompounded(uint256 stockGain, uint256 rewardRestaked, uint256 extraGain);
    event Covered(uint256 stockDonated, uint256 sUsdRetired, uint256 backingBefore);

    error StalePrice();

    /// @dev One conversion chunk; `amountIn == 0` means skip.
    struct Chunk {
        uint256 amountIn;
        uint256 minOut;
        uint256 qUsd;
        uint256 price;
    }
    error OutputLow(uint256 out, uint256 minOut);

    /// @notice Step 4: MORE's share, in the quote, to the Treasury fee recipient (0 under the default model).
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return amount Quote paid.
    function payMore(VaultInit storage v, VaultState storage s) external returns (uint256 amount) {
        amount = s.pendingMoreQuote;
        if (amount == 0) return 0;
        s.pendingMoreQuote = 0;
        address to = ITreasury(v.treasury).feeRecipient();
        if (v.quoteToken == address(0)) SafeTransferLib.forceSafeTransferETH(to, amount);
        else v.quoteToken.safeTransfer(to, amount);
        VaultBook.spend(s, amount);
        s.totalToMore += amount;
        emit MorePaid(to, amount);
    }

    /// @notice Step 5: converts one chunk of the stakers' and cushion's quote into bStock at an oracle-bounded
    ///         minimum. Returns (0, 0) without converting on cooldown, a stale price or a chunk under $1.
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return amountIn Quote sold.
    /// @return out bStock received.
    function convert(VaultInit storage v, VaultState storage s) external returns (uint256 amountIn, uint256 out) {
        uint256 total = s.pendingStakerQuote + s.pendingCushionQuote;
        if (total == 0) return (0, 0);
        address q = v.quoteToken;
        if (q == v.stock) {
            // The quote is the bStock: no swap, the buckets just change name (the baseline already counts it).
            s.pendingStakerStock += s.pendingStakerQuote;
            s.pendingCushionStock += s.pendingCushionQuote;
            s.pendingStakerQuote = 0;
            s.pendingCushionQuote = 0;
            return (total, total);
        }
        (Chunk memory c, SwapRoute memory r) = _chunk(v, s, total);
        if (c.amountIn == 0) return (0, 0);
        amountIn = c.amountIn;
        uint256 before = v.stock.balanceOf(address(this));
        _swap(v, r, amountIn, c.minOut);
        out = v.stock.balanceOf(address(this)) - before;
        if (out < c.minOut) revert OutputLow(out, c.minOut);

        uint256 stakerIn = amountIn.fullMulDiv(s.pendingStakerQuote, total);
        uint256 stakerOut = out.fullMulDiv(stakerIn, amountIn);
        s.pendingStakerQuote -= stakerIn;
        s.pendingCushionQuote -= amountIn - stakerIn;
        s.pendingStakerStock += stakerOut;
        s.pendingCushionStock += out - stakerOut;
        VaultBook.spend(s, amountIn);
        s.lastConvertTime = uint64(block.timestamp);
        s.lastConvertSuccess = uint64(block.timestamp);
        emit Converted(amountIn, out, c.minOut, c.qUsd, c.price);
    }

    /// @notice Step 5 fallback: after NO_ROUTE_FALLBACK without a successful conversion, pays the stakers' quote
    ///         share to stakers in the quote (`addExtraReward`; native is wrapped). The cushion's quote stays.
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return amount Quote paid to stakers.
    function fallbackPay(VaultInit storage v, VaultState storage s) external returns (uint256 amount) {
        amount = s.pendingStakerQuote;
        if (amount == 0 || block.timestamp <= uint256(s.lastConvertSuccess) + NO_ROUTE_FALLBACK) return 0;
        address q = v.quoteToken;
        if (q == v.stock) return 0;
        if (IStabilityPool(v.stabilityPool).totalDeposits() == 0) return 0;
        address t = q;
        if (q == address(0)) {
            t = v.wbnb;
            IWETH(t).deposit{value: amount}();
        }
        s.pendingStakerQuote = 0;
        t.safeApprove(v.stabilityPool, amount);
        IStabilityPool(v.stabilityPool).addExtraReward(amount);
        VaultBook.spend(s, amount);
        s.totalStakerQuote += amount;
        emit StakerQuotePaid(amount);
    }

    /// @notice Step 6: claims the cushion position's gains, restakes its sUSD rewards, and adds its bStock and
    ///         quote gains to the cushion's pending buckets.
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return st bStock gain.
    /// @return rw sUSD reward restaked.
    /// @return ex Extra-token (quote) gain.
    function compound(VaultInit storage v, VaultState storage s) external returns (uint256 st, uint256 rw, uint256 ex) {
        IStabilityPool sp = IStabilityPool(v.stabilityPool);
        (uint256 pStock, uint256 pReward, uint256 pExtra) = sp.pendingOf(address(this));
        if (pStock == 0 && pReward == 0 && pExtra == 0) return (0, 0, 0);
        (st, rw, ex) = sp.claim(address(this));
        if (rw > 0) {
            v.dollarToken.safeApprove(address(sp), rw);
            sp.deposit(rw);
        }
        address q = v.quoteToken;
        if (st > 0) {
            s.pendingCushionStock += st;
            if (q == v.stock) VaultBook.noteInflow(s, st);
        }
        if (ex > 0) {
            // The extra token is WBNB for a native quote (unwrapped; `receive` ignores WBNB) or the ERC-20 quote.
            if (q == address(0)) IWETH(v.wbnb).withdraw(ex);
            VaultBook.noteInflow(s, ex);
            s.pendingCushionQuote += ex;
        }
        emit CushionCompounded(st, rw, ex);
    }

    /// @notice Step 7: mints sUSD with the stakers' bStock and streams it to stakers (`addReward`).
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return sOut sUSD added as rewards.
    function stakerRewards(VaultInit storage v, VaultState storage s) external returns (uint256 sOut) {
        uint256 amount = s.pendingStakerStock;
        if (amount == 0 || IStabilityPool(v.stabilityPool).totalDeposits() == 0) return 0;
        v.stock.safeApprove(v.pool, amount);
        sOut = ILeveragePool(v.pool).mintDollar(amount, 1, address(this));
        s.pendingStakerStock = 0;
        if (v.quoteToken == v.stock) VaultBook.spend(s, amount);
        v.dollarToken.safeApprove(v.stabilityPool, sOut);
        IStabilityPool(v.stabilityPool).addReward(sOut);
        s.totalStakerSusd += sOut;
        emit StakerRewardAdded(amount, sOut);
    }

    /// @notice Step 8: mints and stakes sUSD for the vault with the cushion's bStock (protocol-owned stake).
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return sOut sUSD staked.
    function cushionStake(VaultInit storage v, VaultState storage s) external returns (uint256 sOut) {
        uint256 amount = s.pendingCushionStock;
        if (amount == 0) return 0;
        v.stock.safeApprove(v.pool, amount);
        sOut = ILeveragePool(v.pool).mintDollarAndStake(amount, 1, address(this));
        s.pendingCushionStock = 0;
        if (v.quoteToken == v.stock) VaultBook.spend(s, amount);
        s.totalCushionSusd += sOut;
        emit CushionStaked(amount, sOut);
    }

    /// @notice Cover (SPEC-FLAP §7.7): while backing is under 100%, donates pending cushion bStock first, then
    ///         retires staked cushion sUSD. Moves the cushion's value to the market and nowhere else.
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return donated bStock donated to the pool.
    /// @return retired sUSD retired.
    function cover(VaultInit storage v, VaultState storage s) external returns (uint256 donated, uint256 retired) {
        ILeveragePool pool = ILeveragePool(v.pool);
        PoolState memory st = pool.state();
        if (!st.mintPriceFresh) revert StalePrice();
        if (st.backing >= WAD) return (0, 0);
        uint256 need = st.dollarSupply - st.valueUsd + 1;
        uint256 value;
        donated = s.pendingCushionStock;
        uint256 q = need.fullMulDivUp(WAD, st.price);
        if (q < donated) donated = q;
        if (donated > 0) {
            v.stock.safeApprove(address(pool), donated);
            pool.donateCollateral(donated);
            s.pendingCushionStock -= donated;
            if (v.quoteToken == v.stock) VaultBook.spend(s, donated);
            value = donated.fullMulDiv(st.price, WAD);
            need = need > value ? need - value : 0;
        }
        IStabilityPool sp = IStabilityPool(v.stabilityPool);
        uint256 amt = sp.depositOf(address(this));
        if (need < amt) amt = need;
        if (amt > 0) {
            retired = sp.withdraw(amt, address(this));
            pool.retireDollar(retired);
            value += retired;
        }
        s.totalCovered += value;
        emit Covered(donated, retired, st.backing);
    }

    /// @dev Sizes one chunk: cooldown, fresh prices (quote by `convertMaxAge`, bStock by `mintMaxAge` with no
    ///      pending jump), the USD cap and the oracle-bounded minimum.
    function _chunk(VaultInit storage v, VaultState storage s, uint256 total)
        private
        view
        returns (Chunk memory c, SwapRoute memory r)
    {
        address q = v.quoteToken;
        IFlapConfig fc = IFlapConfig(v.flapConfig);
        r = fc.route(q, v.stock);
        if (r.router == address(0) || block.timestamp < uint256(s.lastConvertTime) + r.cooldown) return (c, r);
        QuotePrice memory qp = fc.quotePrice(q);
        uint256 qAt;
        (c.qUsd, qAt) = fc.quoteUsd(q, v.stock);
        if (qAt > block.timestamp || block.timestamp - qAt > qp.convertMaxAge) return (c, r);
        PoolState memory st = ILeveragePool(v.pool).state();
        if (!st.mintPriceFresh || st.price == 0) return (c, r);
        c.price = st.price;
        uint256 unit = 10 ** (q == address(0) ? 18 : qp.quoteDecimals);
        uint256 amountIn = uint256(r.maxChunkUsd).fullMulDiv(unit, c.qUsd);
        if (amountIn > total) amountIn = total;
        uint256 usdIn = amountIn.fullMulDiv(c.qUsd, unit);
        if (usdIn < MIN_CHUNK_USD) return (c, r);
        c.amountIn = amountIn;
        c.minOut = usdIn.fullMulDivUp(WAD * (BPS - r.maxSlippageBps), c.price * BPS);
    }

    /// @dev One swap along the route; approvals are exact and reset to 0.
    function _swap(VaultInit storage v, SwapRoute memory r, uint256 amountIn, uint256 minOut) private {
        bool native = v.quoteToken == address(0);
        if (r.kind == 0) {
            if (native) {
                IV2SwapRouter(r.router).swapExactETHForTokens{value: amountIn}(
                    minOut, r.tokens, address(this), block.timestamp
                );
            } else {
                v.quoteToken.safeApprove(r.router, amountIn);
                IV2SwapRouter(r.router)
                    .swapExactTokensForTokens(amountIn, minOut, r.tokens, address(this), block.timestamp);
                v.quoteToken.safeApprove(r.router, 0);
            }
            return;
        }
        address tokenIn = v.quoteToken;
        if (native) {
            tokenIn = v.wbnb;
            IWETH(tokenIn).deposit{value: amountIn}();
        }
        bytes memory path = abi.encodePacked(r.tokens[0]);
        for (uint256 i; i < r.fees.length; ++i) {
            path = abi.encodePacked(path, r.fees[i], r.tokens[i + 1]);
        }
        tokenIn.safeApprove(r.router, amountIn);
        ISmartRouter(r.router)
            .exactInput(
                ISmartRouter.ExactInputParams({
                    path: path, recipient: address(this), amountIn: amountIn, amountOutMinimum: minOut
                })
            );
        tokenIn.safeApprove(r.router, 0);
    }
}
