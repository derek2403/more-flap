// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibString} from "solady/utils/LibString.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {WAD, PoolState, Band, FeeSchedule, Tier, StockConfig} from "../core/MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";

import {VaultBook} from "./VaultBook.sol";
import {IFlapTaxToken} from "./interfaces/IFlapTaxToken.sol";
import {ITaxProcessor, PackedFeeConfigV2} from "./interfaces/ITaxProcessor.sol";
import {VaultInit, VaultState, VaultMarketInfo, VaultAccountInfo} from "./interfaces/IMarketVault.sol";

/// @notice The pool's creation band (a LeveragePool view outside ILeveragePool).
interface IPoolBand {
    /// @notice Creation band of the market.
    function band() external view returns (Band memory);
}

/// @title MarketVaultInfo
/// @notice A MarketVault's `description()`, `marketInfo()` and `accountInfo()` (SPEC-FLAP §7.8, §7.9).
///         External linked library; read-only. The UI schema is in `MarketVaultSchema`.
library MarketVaultInfo {
    using LibString for uint256;
    using FixedPointMathLib for uint256;

    /// @notice Live text naming every fee and every recipient (SPEC-FLAP §7.9).
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return The description.
    function description(VaultInit storage v, VaultState storage s) external view returns (string memory) {
        string memory sym = _symbol(v.taxToken);
        string memory a = string.concat(
            "Circulating ",
            _amt(v.totalSupply - s.inventory),
            " ",
            sym,
            " (= xSTOCK held by this vault). Inventory ",
            _amt(s.inventory),
            " reserved for 1:1 mints, not owned by anyone",
            v.dockInventory ? " (Flap Token Dock)" : "",
            ". MORE market vault for ",
            sym,
            " on bStock ",
            LibString.toHexString(v.stock),
            ILeveragePool(v.pool).tier() == Tier.X2 ? ", 2x. " : ", 1.5x. "
        );
        string memory b = string.concat(
            "Tax ",
            _pct(v.taxBps),
            " buy and sell, ",
            _taxTerm(v.taxToken),
            ". ",
            _flapFees(v),
            " This vault receives the rest: "
        );
        string memory c = string.concat(
            _pct(VaultBook.moreBps(v)),
            " to MORE, ",
            _pct(_stakerBps(v)),
            " to sUSD stakers as rewards, ",
            _pct(v.taxCushionBps),
            " to the market cushion (staked sUSD owned by the market). Split frozen at open; MORE's share can only fall. "
        );
        return string.concat(a, b, c, _fees(v), _totals(v, s));
    }

    /// @notice Market overview for the Vault UI (SPEC-FLAP §7.8).
    /// @param v Vault settings.
    /// @param s Vault accounting.
    /// @return i The overview.
    function marketInfo(VaultInit storage v, VaultState storage s) external view returns (VaultMarketInfo memory i) {
        ILeveragePool pool = ILeveragePool(v.pool);
        PoolState memory st = pool.state();
        i.state = st;
        i.band = IPoolBand(v.pool).band();
        i.fees = ITreasury(v.treasury).fees();
        i.taxMoreBps = uint16(VaultBook.moreBps(v));
        i.taxStakerBps = uint16(_stakerBps(v));
        i.taxCushionBps = v.taxCushionBps;
        i.inventory = s.inventory;
        i.circulating = v.totalSupply - s.inventory;
        i.navAtExhaustion = pool.mintCap().fullMulDiv(WAD, i.band.target).fullMulDiv(WAD, v.totalSupply);
        i.cushionStaked = IStabilityPool(v.stabilityPool).depositOf(address(this));
        i.cushionPendingStock = s.pendingCushionStock;
        i.priceAge = st.priceUpdatedAt == 0 ? type(uint256).max : block.timestamp - st.priceUpdatedAt;
        i.redeemOpen = st.mintPriceFresh;
        i.mintsPaused = IMarketRegistry(v.registry).mintsPaused(v.pool);
        i.mintOpen = st.mintPriceFresh && s.inventory > 0 && st.leverage >= st.effBand.buy && !i.mintsPaused;
    }

    /// @notice One account's position (SPEC-FLAP §7.8).
    /// @param v Vault settings.
    /// @param account The account.
    /// @return a The position.
    function accountInfo(VaultInit storage v, address account) external view returns (VaultAccountInfo memory a) {
        IStabilityPool sp = IStabilityPool(v.stabilityPool);
        PoolState memory st = ILeveragePool(v.pool).state();
        a.tokenBalance = SafeTransferLib.balanceOf(v.taxToken, account);
        a.staked = sp.depositOf(account);
        a.liquidDollar = SafeTransferLib.balanceOf(v.dollarToken, account);
        (a.pendingStock, a.pendingReward, a.pendingExtra) = sp.pendingOf(account);
        a.operatorBlocked = ILeveragePool(v.pool).operatorBlocked(account);
        a.valueUsd = a.tokenBalance.fullMulDiv(st.nav, WAD) + a.staked + a.liquidDollar + a.pendingReward
            + a.pendingStock.fullMulDiv(st.price, WAD);
    }

    // =====================================================================
    // Text helpers
    // =====================================================================

    function _flapFees(VaultInit storage v) private view returns (string memory) {
        address tp;
        try IFlapTaxToken(v.taxToken).taxProcessor() returns (address p) {
            tp = p;
        } catch {}
        if (tp == address(0)) return "Flap protocol fee and commission: see Flap tax info.";
        string memory fee = "see Flap tax info";
        string memory comm = "see Flap tax info";
        try ITaxProcessor(tp).feeConfigV2() returns (PackedFeeConfigV2 memory c) {
            fee = string.concat(_pct(c.feeRate), " of the tax");
        } catch {}
        try ITaxProcessor(tp).commissionBps() returns (uint16 bps) {
            comm = string.concat(_pct(bps), " of the remainder");
        } catch {}
        return string.concat(
            "Flap protocol fee: ",
            fee,
            ". Flap commission to MORE (",
            LibString.toHexString(v.commissionReceiver),
            "): ",
            v.commissionReceiver == address(0) ? "none" : comm,
            "."
        );
    }

    /// @dev Every fee a vault method charges, with the live figures and the MORE fee recipient (review fix).
    function _fees(VaultInit storage v) private view returns (string memory) {
        ITreasury tr = ITreasury(v.treasury);
        FeeSchedule memory f = tr.fees();
        string memory more = string.concat(" to MORE (", LibString.toHexString(tr.feeRecipient()), ")");
        string memory a = string.concat(
            "Mint fee ",
            _pct(f.mintStakerBps + f.mintTreasuryBps),
            ": ",
            _pct(f.mintStakerBps),
            " to stakers, ",
            _pct(f.mintTreasuryBps),
            more,
            ". Redeem fee ",
            _pct(f.redeemStakerBps + f.redeemTreasuryBps),
            ": ",
            _pct(f.redeemStakerBps),
            " to stakers, ",
            _pct(f.redeemTreasuryBps),
            more,
            ". Pair exit fee ",
            _pct(_pairFeeBps(v, f)),
            " of the bStock out (redeem fee / target leverage), split the same way. Staker parts go to MORE while nobody is staked. "
        );
        StockConfig memory c = IRiskConfig(v.riskConfig).config(v.stock);
        string memory b = string.concat(
            "sUSD mint fee ",
            _pct(f.dollarMintFeeBps),
            ", kept in the market (to NVDA2X holders); staking and unstaking sUSD are free. sUSD redeem fee ",
            _pct(f.dollarRedeemFeeBps),
            ", kept in the market; when the price is older than ",
            uint256(c.mintMaxAge).toString(),
            " s, a stale spread of ",
            _pct(c.staleSpreadPerHourBps),
            " per hour (at most ",
            _pct(c.maxStaleSpreadBps),
            ") is added against the redeemer and kept in the market. Funding: ",
            _pct(f.fundingTreasuryBps),
            " of funding",
            more,
            ", the rest to stakers. "
        );
        return string.concat(a, b);
    }

    /// @dev The pool's price-free pair-exit fee at the live target (LeveragePool `_sizePair`).
    function _pairFeeBps(VaultInit storage v, FeeSchedule memory f) private view returns (uint256) {
        uint256 t = ILeveragePool(v.pool).effectiveBand().target;
        return t == 0 ? 0 : (uint256(f.redeemStakerBps + f.redeemTreasuryBps) * WAD) / t;
    }

    /// @dev "permanent", or the tax end time read from the token.
    function _taxTerm(address token) private view returns (string memory) {
        try IFlapTaxToken(token).taxExpirationTime() returns (uint256 end) {
            if (end >= block.timestamp + 100 * 365 days) return "permanent";
            return string.concat("until unix time ", end.toString());
        } catch {
            return "duration: see Flap tax info";
        }
    }

    function _totals(VaultInit storage v, VaultState storage s) private view returns (string memory) {
        return string.concat(
            "Cushion ",
            _amt(IStabilityPool(v.stabilityPool).depositOf(address(this))),
            " sUSD + ",
            _amt(s.pendingCushionStock),
            " bStock; covered so far $",
            _amt(s.totalCovered),
            ". Revenue so far ",
            _amt(s.totalRevenue),
            "; paid to MORE ",
            _amt(s.totalToMore),
            ". Upgrades: Flap Guardian only. MORE settings: 24 h timelock, which the Flap Guardian can cancel."
        );
    }

    function _stakerBps(VaultInit storage v) private view returns (uint256) {
        return uint256(v.taxStakerBps) + v.taxMoreBps - VaultBook.moreBps(v);
    }

    function _symbol(address token) private view returns (string memory) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSignature("symbol()"));
        if (!ok || ret.length < 64) return "market token";
        return abi.decode(ret, (string));
    }

    /// @dev 18-decimal amount with two decimals, rounded down.
    function _amt(uint256 x) private pure returns (string memory) {
        uint256 cents = x / 1e16;
        uint256 frac = cents % 100;
        return string.concat((cents / 100).toString(), frac < 10 ? ".0" : ".", frac.toString());
    }

    /// @dev Bps as a percentage, e.g. 30 -> "0.3%", 8000 -> "80%".
    function _pct(uint256 bps) private pure returns (string memory) {
        uint256 frac = bps % 100;
        if (frac == 0) return string.concat((bps / 100).toString(), "%");
        string memory f = frac % 10 == 0
            ? (frac / 10).toString()
            : (frac < 10 ? string.concat("0", frac.toString()) : frac.toString());
        return string.concat((bps / 100).toString(), ".", f, "%");
    }
}
