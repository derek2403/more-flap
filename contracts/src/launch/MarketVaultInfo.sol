// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibString} from "solady/utils/LibString.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {VaultUISchema, VaultMethodSchema, FieldDescriptor, ApproveAction} from "../flap/IVaultSchemas.sol";

import {WAD, PoolState, Band, FeeSchedule, Tier} from "../core/MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";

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
/// @notice A MarketVault's `description()`, `vaultUISchema()`, `marketInfo()` and `accountInfo()` (SPEC-FLAP
///         §7.8-§7.10). External linked library; read-only.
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
            "Tax ", _pct(v.taxBps), " buy and sell, permanent. ", _flapFees(v), " This vault receives the rest: "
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

    /// @notice The Vault UI schema (SPEC-FLAP §7.10).
    /// @return u The schema.
    function schema() external pure returns (VaultUISchema memory u) {
        u.vaultType = "MoreMarketVault";
        u.description = "MORE market vault: mint and redeem the market token 1:1 against xSTOCK, stake sUSD, "
            "claim yield, pair exit, and keeper actions. Approve the bStock to this vault for deposits.";
        VaultMethodSchema[] memory m = new VaultMethodSchema[](13);
        m[0] = _w("depositLeverage", "Mint market tokens with bStock (0.4% fee)", _f2("stockIn", "minOut"), "");
        m[1] = _w("redeemLeverage", "Redeem market tokens for bStock", _f2("tokenIn", "minStockOut"), "tokenIn");
        m[2] = _w("depositDollar", "Mint sUSD with bStock and stake it", _f2("stockIn", "minSOut"), "");
        m[3] = _w("unstake", "Withdraw staked sUSD", _f1("amount"), "");
        m[4] = _w("redeemDollar", "Redeem sUSD for bStock", _f3("sIn", "minStockOut", "minReserveOut"), "");
        m[5] = _w("unstakeAndRedeem", "Unstake and redeem sUSD", _f3("amount", "minStockOut", "minReserveOut"), "");
        m[6] = _w("claimYield", "Claim bStock gains, sUSD and quote rewards", new FieldDescriptor[](0), "");
        m[7] = _w(
            "pairExit",
            "Exit market tokens with the matching sUSD, no price needed",
            _f3("tokenIn", "minStockOut", "minReserveOut"),
            "tokenIn"
        );
        m[8] = _w("cycle", "Keeper: dispatch, split and convert tax revenue", new FieldDescriptor[](0), "");
        m[9] = _w("cover", "Keeper: use the cushion while backing is under 100%", new FieldDescriptor[](0), "");
        m[10] = _w("sync", "Keeper: book quote revenue", new FieldDescriptor[](0), "");
        m[11] = _r("marketInfo", "Market overview", new FieldDescriptor[](0));
        m[12] = _r("accountInfo", "Account position", _fa("account"));
        u.methods = m;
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
        i.mintOpen = st.mintPriceFresh && s.inventory > 0 && st.leverage >= st.effBand.buy
            && !IMarketRegistry(v.registry).mintsPaused(v.pool);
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

    function _fees(VaultInit storage v) private view returns (string memory) {
        FeeSchedule memory f = ITreasury(v.treasury).fees();
        return string.concat(
            "Mint and redeem fee ",
            _pct(f.mintStakerBps + f.mintTreasuryBps),
            " each way: ",
            _pct(f.mintStakerBps),
            " to stakers, ",
            _pct(f.mintTreasuryBps),
            " to MORE. sUSD redeem fee ",
            _pct(f.dollarRedeemFeeBps),
            ". Funding: ",
            _pct(f.fundingTreasuryBps),
            " of funding to MORE, the rest to stakers. "
        );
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

    // =====================================================================
    // Schema helpers
    // =====================================================================

    function _w(string memory n, string memory d, FieldDescriptor[] memory inputs, string memory approveField)
        private
        pure
        returns (VaultMethodSchema memory m)
    {
        m.name = n;
        m.description = d;
        m.inputs = inputs;
        m.isWriteMethod = true;
        if (bytes(approveField).length > 0) {
            m.approvals = new ApproveAction[](1);
            m.approvals[0] = ApproveAction("taxToken", approveField);
        }
    }

    function _r(string memory n, string memory d, FieldDescriptor[] memory inputs)
        private
        pure
        returns (VaultMethodSchema memory m)
    {
        m.name = n;
        m.description = d;
        m.inputs = inputs;
    }

    function _f1(string memory a) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](1);
        f[0] = FieldDescriptor(a, "uint256", a, 18);
    }

    function _f2(string memory a, string memory b) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](2);
        f[0] = FieldDescriptor(a, "uint256", a, 18);
        f[1] = FieldDescriptor(b, "uint256", b, 18);
    }

    function _f3(string memory a, string memory b, string memory c) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](3);
        f[0] = FieldDescriptor(a, "uint256", a, 18);
        f[1] = FieldDescriptor(b, "uint256", b, 18);
        f[2] = FieldDescriptor(c, "uint256", c, 18);
    }

    function _fa(string memory a) private pure returns (FieldDescriptor[] memory f) {
        f = new FieldDescriptor[](1);
        f[0] = FieldDescriptor(a, "address", a, 0);
    }
}
