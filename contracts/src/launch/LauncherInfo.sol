// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {LauncherDescription, LauncherHelper} from "../flap/LauncherHelper.sol";

import {WAD, BPS, StockConfig} from "../core/MoreTypes.sol";
import {OracleLib} from "../libraries/OracleLib.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";

import "./LaunchTypes.sol";
import {LaunchMath} from "./LaunchMath.sol";
import {IFlapConfig, QuotePrice} from "./interfaces/IFlapConfig.sol";
import {IPortalReads, GraduationFloorParams, GraduationFloorResultV2} from "./interfaces/IPortalReads.sol";
import {IMarketLauncherFactory} from "./interfaces/IMarketLauncherFactory.sol";

/// @title LauncherInfo
/// @notice A MarketLauncher's opening plan, `openBlocker()` body, preview and description (SPEC-FLAP §4.6,
///         §4.9, §4.11). External linked library; it reads the launcher's storage through the pointers it is given.
library LauncherInfo {
    using FixedPointMathLib for uint256;

    error NotReady(uint8 status);
    error StockNotAllowed();
    error QuoteNotAllowed();
    error NoRoute();
    error FactoryNotEnabled();
    error MintsPaused();
    error StalePrice(uint256 age, uint256 maxAge);
    error NotMatched();
    error BadCapacity();
    error PoolShareOutOfRange(uint256 poolToken, uint256 totalSupply);
    error QuoteBudgetShort(uint256 needed, uint256 have);
    error FeeBudgetShort(uint256 needed, uint256 have);
    error FloorNotMet(uint256 quoteUsdWad, uint256 floorUsdWad);
    error PriceUnconfirmed(uint256 readyAt);

    /// @notice A fresh bStock price outside `maxStepBps` of the reference became the new reference (review fix).
    event PriceObserved(uint256 price, uint256 readyAt);

    /// @notice Everything `open()` would do now, with the first failing check as `blocker` (0 = none).
    /// @param c Launch configuration.
    /// @param b Escrow book.
    /// @return p The plan.
    function plan(LaunchCfg storage c, Book storage b) public view returns (Plan memory p) {
        p.status = launchStatus(c, b);
        _prices(c, b, p);
        _amounts(c, b, p);
        p.blocker = _blocker(c, b, p);
    }

    /// @notice `plan`, reverting with the named error of the first blocker (SPEC-FLAP §4.6 table).
    /// @param c Launch configuration.
    /// @param b Escrow book.
    /// @return p The plan (blocker 0).
    function requireOpenable(LaunchCfg storage c, Book storage b) external view returns (Plan memory p) {
        p = plan(c, b);
        uint256 k = p.blocker;
        if (k == 0) return p;
        if (k == 1) revert NotReady(p.status);
        if (k == BLOCKER_PRICE_UNCONFIRMED) revert PriceUnconfirmed(p.confirmedAt);
        if (k == 15) revert StockNotAllowed();
        if (k == 16) {
            if (!IFlapConfig(c.s.flapConfig).hasRoute(c.quoteToken, c.stock)) revert NoRoute();
            revert QuoteNotAllowed();
        }
        if (k == 17) revert FactoryNotEnabled();
        if (k == 2) revert MintsPaused();
        if (k == 3) revert StalePrice(p.priceAge, p.maxAge);
        if (k == 4) revert StalePrice(p.quoteAge, p.quoteMaxAge);
        if (k == 10) revert NotMatched();
        if (k == 18) revert BadCapacity();
        if (k == 11) revert PoolShareOutOfRange(p.poolToken, p.supply);
        if (k == 12) revert QuoteBudgetShort(p.poolQuote, b.quoteBudget);
        if (k == 13) revert FeeBudgetShort(p.launchFee, b.feeBudget);
        revert FloorNotMet(p.quoteUsdWad, p.floorUsdWad);
    }

    /// @notice The Mini App's view of `open()` at the latest prices.
    /// @param c Launch configuration.
    /// @param b Escrow book.
    /// @return v The preview.
    function preview(LaunchCfg storage c, Book storage b) external view returns (OpenPreview memory v) {
        Plan memory p = plan(c, b);
        v.blocker = p.blocker;
        v.priceFresh = p.priceFresh;
        v.price = p.price;
        v.matchedLeverage = p.matchedLeverage;
        v.matchedDollar = p.matchedDollar;
        v.backingUsed = p.backingUsed;
        v.poolToken = p.poolToken;
        v.totalSupply = p.supply;
        v.poolQuote = p.poolQuote;
        v.launchFee = p.launchFee;
        v.meetsFloor = p.meetsFloor;
        v.quoteUsdWad = p.quoteUsdWad;
        v.floorUsdWad = p.floorUsdWad;
        v.multiplierBps = p.multiplierBps;
    }

    /// @notice The v1 JSON the Portal reads at creation (SPEC-FLAP §4.11). Reads storage only.
    /// @param c Launch configuration.
    /// @return The JSON.
    function descriptionJson(LaunchCfg storage c) external view returns (string memory) {
        uint256 p0 = c.priceAtCreation;
        return LauncherHelper.toJson(
            LauncherDescription({
                name: c.name,
                symbol: c.symbol,
                quoteToken: c.stock,
                targetRaise: p0 == 0 ? 0 : c.capacityUsd.fullMulDiv(WAD, p0),
                poolTokenRatio: c.poolTokenRatio,
                titleZh: unicode"杠杆市场发射",
                titleEn: "Leveraged market launch",
                summaryZh: unicode"杠杆方与稳定方托管同一股票代币。配平后开盘：杠杆方得到市场代币，稳定方得到已质押的 sUSD。未配平可原样退回。",
                summaryEn: "Both sides escrow the same stock token. When matched the market opens: the leverage side gets the market token, the dollar side gets staked sUSD. Unmatched escrow is returned in kind."
            })
        );
    }

    /// @notice Records a fresh bStock price as the launch's reference price when there is none yet or when it is
    ///         more than `maxStepBps` away from the current reference (SPEC-CORE §2 guard settings). `open()` then
    ///         needs a price within `maxStepBps` of a reference seen at least `confirmDelay` ago, so a single bad
    ///         print cannot seed the market (review fix, BUILD-NOTES). Never reverts; does nothing after open,
    ///         after a failure, or when the price is unreadable or older than `mintMaxAge`.
    /// @param c Launch configuration.
    /// @param b Escrow book (reference price written here).
    function observe(LaunchCfg storage c, Book storage b) public {
        uint8 st = launchStatus(c, b);
        if (st > uint8(LaunchStatus.Ready)) return;
        address stock = c.stock;
        StockConfig memory cfg = IRiskConfig(c.s.riskConfig).config(stock);
        (bool ok, uint256 price, uint256 at) = OracleLib.tryRead(cfg, stock);
        if (!ok || at > block.timestamp || block.timestamp - at > cfg.mintMaxAge) return;
        uint256 ref = b.refPrice;
        if (ref != 0 && _within(price, ref, cfg.maxStepBps)) return;
        b.refPrice = price;
        b.refAt = uint64(block.timestamp);
        emit PriceObserved(price, block.timestamp + cfg.confirmDelay);
    }

    // =====================================================================
    // Internals
    // =====================================================================

    /// @dev |a - ref| * BPS <= bps * ref (the pool guard's step test).
    function _within(uint256 a, uint256 ref, uint256 bps) private pure returns (bool) {
        uint256 diff = a > ref ? a - ref : ref - a;
        return diff * BPS <= bps * ref;
    }

    /// @dev bStock price (and whether it is confirmed against the reference), quote price, Flap's static quote
    ///      price, capacity and supply.
    function _prices(LaunchCfg storage c, Book storage b, Plan memory p) private view {
        address stock = c.stock;
        address q = c.quoteToken;
        IRiskConfig rc = IRiskConfig(c.s.riskConfig);
        StockConfig memory cfg = rc.config(stock);
        uint256 at;
        (p.priceOk, p.price, at) = OracleLib.tryRead(cfg, stock);
        p.maxAge = cfg.mintMaxAge;
        p.priceAge = p.priceOk ? block.timestamp - at : type(uint256).max;
        p.priceFresh = p.priceOk && p.priceAge <= p.maxAge;
        uint256 ref = b.refPrice;
        p.confirmedAt = uint256(b.refAt) + cfg.confirmDelay;
        p.priceConfirmed =
            ref != 0 && _within(p.price, ref, cfg.maxStepBps) && block.timestamp >= p.confirmedAt;

        IFlapConfig fc = IFlapConfig(c.s.flapConfig);
        p.quoteMaxAge = cfg.mintMaxAge;
        if (q != stock) p.quoteMaxAge = fc.quotePrice(q).maxAge;
        p.quoteAge = type(uint256).max;
        try fc.quoteUsd(q, stock) returns (uint256 usd, uint256 qAt) {
            if (usd > 0 && qAt <= block.timestamp) {
                p.qMkt = usd;
                p.quoteAge = block.timestamp - qAt;
            }
        } catch {}
        (, p.qFlap) = IPortalReads(c.hub).launchQuoteConfig(0, q);

        uint256 cap = rc.maxMarketValueUsd(stock);
        p.capEff = c.capacityUsd < cap ? c.capacityUsd : cap;
        p.supply = uint256(c.s.supplyMultiple).fullMulDiv(p.capEff * WAD, c.initialNav);
    }

    /// @dev Pool slice and matching; only when every price is readable.
    function _amounts(LaunchCfg storage c, Book storage b, Plan memory p) private view {
        if (!p.priceOk || p.qMkt == 0 || p.qFlap == 0 || p.supply == 0) return;
        GraduationFloorParams memory gp = GraduationFloorParams({
            quoteToken: c.quoteToken,
            quotePriceUsd: p.qFlap,
            poolQuote: 1,
            poolToken: 1,
            totalSupply: p.supply,
            vaultFactory: c.s.vaultFactory
        });
        p.multiplierBps = uint16(BPS);
        try IPortalReads(c.hub).graduationFloorV2ForLauncher(gp, address(this)) returns (
            GraduationFloorResultV2 memory r
        ) {
            p.multiplierBps = r.multiplierBps;
        } catch {}
        LaunchMath.SliceOut memory s = LaunchMath.slice(
            LaunchMath.SliceIn({
                supply: p.supply,
                nav: c.initialNav,
                price: p.price,
                qMkt: p.qMkt,
                qFlap: p.qFlap,
                qDec: c.quoteDecimals,
                multBps: p.multiplierBps,
                minShareBps: c.s.minPoolShareBps,
                backing: b.backingStock
            })
        );
        p.poolTokenMin = s.poolTokenMin;
        p.poolToken = s.poolToken;
        p.backingUsed = s.backingUsed;
        p.poolQuote = s.poolQuote;
        LaunchMath.MatchOut memory m = LaunchMath.matchSides(
            LaunchMath.MatchIn({
                lTot: b.leverageTotal,
                dTot: b.dollarTotal,
                backingUsed: s.backingUsed,
                capEff: p.capEff,
                price: p.price,
                target: tierTarget(c.tier),
                feeBudget: b.feeBudget,
                feeBps: c.launchFeeBps,
                nav: c.initialNav
            })
        );
        p.matchedLeverage = m.matchedLeverage;
        p.lev = m.lev;
        p.matchedDollar = m.matchedDollar;
        p.launchFee = m.launchFee;
        p.xOut = m.xOut;
        p.userX = m.xOut > s.poolToken ? m.xOut - s.poolToken : 0;
        if (p.poolToken == 0) return;
        gp.poolQuote = p.poolQuote;
        gp.poolToken = p.poolToken;
        try IPortalReads(c.hub).graduationFloorV2ForLauncher(gp, address(this)) returns (
            GraduationFloorResultV2 memory r
        ) {
            p.meetsFloor = r.meetsCreateFloor;
            p.quoteUsdWad = r.quoteUsdWad;
            p.floorUsdWad = r.createFloorUsdWad;
        } catch {}
    }

    /// @dev First failing check, in the order of SPEC-FLAP §4.6.
    function _blocker(LaunchCfg storage c, Book storage b, Plan memory p) private view returns (uint256) {
        if (p.status != uint8(LaunchStatus.Ready)) return 1;
        address stock = c.stock;
        address q = c.quoteToken;
        if (!IMarketLauncherFactory(c.factory).isWhitelisted(stock) || !IRiskConfig(c.s.riskConfig).isListed(stock)) {
            return 15;
        }
        IFlapConfig fc = IFlapConfig(c.s.flapConfig);
        if (!fc.isQuoteSupported(q) || p.qFlap == 0 || !fc.hasRoute(q, stock)) return 16;
        (bool en,) = IPortalReads(c.hub).launcherFactoryMultiplier(c.factory);
        if (!en) return 17;
        IMarketRegistry reg = IMarketRegistry(c.s.registry);
        if (reg.globalMintPaused() || reg.stockMintPaused(stock)) return 2;
        if (!p.priceFresh) return 3;
        if (p.qMkt == 0 || p.quoteAge > p.quoteMaxAge) return 4;
        if (!p.priceConfirmed) return BLOCKER_PRICE_UNCONFIRMED;
        if (p.matchedLeverage == 0 || p.userX == 0 || p.lev.fullMulDiv(p.price, WAD) < MIN_SEED_USD) return 10;
        if (p.supply < MIN_SUPPLY || p.supply > MAX_SUPPLY || p.poolToken >= p.supply) return 18;
        if (p.supply - p.poolToken > type(uint128).max) return 18;
        if (p.poolToken * BPS < p.supply * c.s.minPoolShareBps || p.poolToken * BPS > p.supply * c.s.maxPoolShareBps) {
            return 11;
        }
        if (p.poolQuote > b.quoteBudget) return 12;
        if (p.launchFee > b.feeBudget) return 13;
        uint256 fromBacking = b.backingStock.fullMulDiv(p.price, c.initialNav);
        if (fromBacking < p.poolTokenMin || p.backingUsed > b.backingStock || !p.meetsFloor) return 14;
        return 0;
    }
}
