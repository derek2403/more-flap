// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {MoreAuth} from "./MoreAuth.sol";
import {StockConfig, BPS} from "./MoreTypes.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {OracleLib} from "../libraries/OracleLib.sol";

/// @title RiskConfig
/// @notice Per-stock settings read live by every market (SPEC-CORE §7). Loosening needs the timelock;
///         the pauser and the Guardian can only tighten, and ceiling cuts ramp at 0.05 per day.
contract RiskConfig is MoreAuth, IRiskConfig {
    uint64 public constant CEILING_RAMP_PER_DAY = 0.05e18;
    uint64 public constant MIN_CEILING = 1.3e18;
    uint64 public constant HARD_CAP = 2.1e18;
    uint256 public constant FEED_CONTINUITY_BPS = 200;

    mapping(address => StockConfig) internal _config;
    /// @notice Every stock ever added, in order.
    address[] public stocks;
    /// @notice DEX routers allowed for `setDexRoute`; fixed in the constructor.
    mapping(address => bool) public isRouterAllowed;

    constructor(
        address timelock_,
        address guardian_,
        address pauser_,
        address[] memory allowedRouters,
        address[] memory initialStocks,
        StockConfig[] memory cfgs
    ) MoreAuth(timelock_, guardian_, pauser_) {
        for (uint256 i; i < allowedRouters.length; ++i) {
            if (allowedRouters[i] == address(0)) revert ZeroAddress();
            isRouterAllowed[allowedRouters[i]] = true;
        }
        if (initialStocks.length != cfgs.length) revert OutOfBounds("initialStocks");
        for (uint256 i; i < initialStocks.length; ++i) {
            _addStock(initialStocks[i], cfgs[i]);
        }
    }

    // ------------------------------------------------------------------
    // Listing and feed
    // ------------------------------------------------------------------

    /// @inheritdoc IRiskConfig
    function addStock(address stock, StockConfig calldata cfg) external onlyTimelock {
        _addStock(stock, cfg);
    }

    /// @inheritdoc IRiskConfig
    function setListed(address stock, bool listed) external {
        StockConfig storage c = _known(stock);
        if (listed) {
            if (msg.sender != timelock) revert NotAuthorized();
        } else if (!_isPauser()) {
            revert NotAuthorized();
        }
        emit StockConfigChanged(stock, "listed", c.listed ? 1 : 0, listed ? 1 : 0);
        c.listed = listed;
    }

    /// @inheritdoc IRiskConfig
    function setFeed(address stock, address feed, bool uiScaled) external onlyTimelock {
        StockConfig storage c = _known(stock);
        StockConfig memory oldCfg = c;
        StockConfig memory newCfg = c;
        newCfg.feed = feed;
        newCfg.feedDecimals = _checkFeed(feed);
        newCfg.uiScaled = uiScaled;
        (bool okNew, uint256 pNew,) = OracleLib.tryRead(newCfg, stock);
        if (!okNew) revert BadFeed();
        (bool okOld, uint256 pOld,) = OracleLib.tryRead(oldCfg, stock);
        // Continuity: the new price must be within 2% of the old one. Skipped only when the old feed
        // can no longer be read at all (BUILD-NOTES), so a dead feed can still be replaced.
        if (okOld) {
            uint256 diff = pNew > pOld ? pNew - pOld : pOld - pNew;
            if (diff * BPS > FEED_CONTINUITY_BPS * pOld) revert FeedMismatch();
        }
        emit AddressConfigChanged(stock, "feed", c.feed, feed);
        emit StockConfigChanged(stock, "uiScaled", c.uiScaled ? 1 : 0, uiScaled ? 1 : 0);
        c.feed = feed;
        c.feedDecimals = newCfg.feedDecimals;
        c.uiScaled = uiScaled;
    }

    // ------------------------------------------------------------------
    // Timelocked parameters
    // ------------------------------------------------------------------

    /// @inheritdoc IRiskConfig
    function setPriceAges(address stock, uint32 mintMaxAge, uint32 redeemMaxAge) external onlyTimelock {
        StockConfig storage c = _known(stock);
        _checkAges(mintMaxAge, redeemMaxAge);
        emit StockConfigChanged(stock, "mintMaxAge", c.mintMaxAge, mintMaxAge);
        emit StockConfigChanged(stock, "redeemMaxAge", c.redeemMaxAge, redeemMaxAge);
        c.mintMaxAge = mintMaxAge;
        c.redeemMaxAge = redeemMaxAge;
    }

    /// @inheritdoc IRiskConfig
    function setPriceGuard(address stock, uint16 maxStepBps, uint32 stepWindow, uint32 confirmDelay)
        external
        onlyTimelock
    {
        StockConfig storage c = _known(stock);
        _checkGuard(maxStepBps, stepWindow, confirmDelay);
        emit StockConfigChanged(stock, "maxStepBps", c.maxStepBps, maxStepBps);
        emit StockConfigChanged(stock, "stepWindow", c.stepWindow, stepWindow);
        emit StockConfigChanged(stock, "confirmDelay", c.confirmDelay, confirmDelay);
        c.maxStepBps = maxStepBps;
        c.stepWindow = stepWindow;
        c.confirmDelay = confirmDelay;
    }

    /// @inheritdoc IRiskConfig
    function setStaleSpread(address stock, uint16 perHourBps, uint16 maxBps) external onlyTimelock {
        StockConfig storage c = _known(stock);
        _checkSpread(perHourBps, maxBps);
        emit StockConfigChanged(stock, "staleSpreadPerHourBps", c.staleSpreadPerHourBps, perHourBps);
        emit StockConfigChanged(stock, "maxStaleSpreadBps", c.maxStaleSpreadBps, maxBps);
        c.staleSpreadPerHourBps = perHourBps;
        c.maxStaleSpreadBps = maxBps;
    }

    /// @inheritdoc IRiskConfig
    function setSpDiscount(address stock, uint16 bps) external onlyTimelock {
        StockConfig storage c = _known(stock);
        if (bps < 50 || bps > 300) revert OutOfBounds("spDiscountBps");
        emit StockConfigChanged(stock, "spDiscountBps", c.spDiscountBps, bps);
        c.spDiscountBps = bps;
    }

    /// @inheritdoc IRiskConfig
    function setSpWithdrawDelay(address stock, uint32 delay) external onlyTimelock {
        StockConfig storage c = _known(stock);
        if (delay > 1 days) revert OutOfBounds("spWithdrawDelay");
        emit StockConfigChanged(stock, "spWithdrawDelay", c.spWithdrawDelay, delay);
        c.spWithdrawDelay = delay;
    }

    /// @inheritdoc IRiskConfig
    function setDexRoute(
        address stock,
        uint8 kind,
        address router,
        address mid,
        uint24 fee1,
        uint24 fee2,
        uint16 maxSlippageBps,
        uint128 maxChunkUsd,
        uint32 cooldown
    ) external onlyTimelock {
        StockConfig storage c = _known(stock);
        StockConfig memory n = c;
        n.dexKind = kind;
        n.dexRouter = router;
        n.dexMid = mid;
        n.dexFee1 = fee1;
        n.dexFee2 = fee2;
        n.maxSlippageBps = maxSlippageBps;
        n.maxDexChunkUsd = maxChunkUsd;
        n.dexCooldown = cooldown;
        if (router == address(0)) revert RouterNotAllowed();
        _checkDex(n);
        emit AddressConfigChanged(stock, "dexRouter", c.dexRouter, router);
        emit AddressConfigChanged(stock, "dexMid", c.dexMid, mid);
        emit StockConfigChanged(stock, "dexKind", c.dexKind, kind);
        emit StockConfigChanged(stock, "dexFee1", c.dexFee1, fee1);
        emit StockConfigChanged(stock, "dexFee2", c.dexFee2, fee2);
        emit StockConfigChanged(stock, "maxSlippageBps", c.maxSlippageBps, maxSlippageBps);
        emit StockConfigChanged(stock, "maxDexChunkUsd", c.maxDexChunkUsd, maxChunkUsd);
        emit StockConfigChanged(stock, "dexCooldown", c.dexCooldown, cooldown);
        _config[stock] = n;
    }

    /// @inheritdoc IRiskConfig
    function setReserveAsset(address stock, address asset) external onlyTimelock {
        StockConfig storage c = _known(stock);
        _checkReserve(asset);
        emit AddressConfigChanged(stock, "reserveAsset", c.reserveAsset, asset);
        c.reserveAsset = asset;
    }

    // ------------------------------------------------------------------
    // Tightening (pauser, timelock or Guardian) and loosening (timelock)
    // ------------------------------------------------------------------

    /// @inheritdoc IRiskConfig
    function setCeiling(address stock, uint64 ceiling) external {
        StockConfig storage c = _known(stock);
        if (ceiling < MIN_CEILING || ceiling > HARD_CAP) revert OutOfBounds("ceiling");
        uint64 current = _effectiveCeiling(c);
        if (ceiling < current) {
            // Cut: ramps down from the current effective ceiling at CEILING_RAMP_PER_DAY.
            if (!_isPauser()) revert NotAuthorized();
            c.ceilingFrom = current;
            c.ceilingTarget = ceiling;
            c.ceilingSetAt = uint64(block.timestamp);
        } else {
            // Raise (or keep): timelock only, applies at once.
            if (msg.sender != timelock) revert NotAuthorized();
            c.ceilingFrom = ceiling;
            c.ceilingTarget = ceiling;
            c.ceilingSetAt = uint64(block.timestamp);
        }
        emit StockConfigChanged(stock, "ceiling", current, ceiling);
    }

    /// @inheritdoc IRiskConfig
    function setMarketValueCap(address stock, uint128 cap) external {
        StockConfig storage c = _known(stock);
        if (cap < c.maxMarketValueUsd) {
            if (!_isPauser()) revert NotAuthorized();
        } else if (msg.sender != timelock) {
            revert NotAuthorized();
        }
        emit StockConfigChanged(stock, "maxMarketValueUsd", c.maxMarketValueUsd, cap);
        c.maxMarketValueUsd = cap;
    }

    /// @inheritdoc IRiskConfig
    function disableDex(address stock) external onlyPauser {
        StockConfig storage c = _known(stock);
        emit AddressConfigChanged(stock, "dexRouter", c.dexRouter, address(0));
        c.dexRouter = address(0);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IRiskConfig
    function config(address stock) external view returns (StockConfig memory) {
        return _config[stock];
    }

    /// @inheritdoc IRiskConfig
    function effectiveCeiling(address stock) external view returns (uint64) {
        return _effectiveCeiling(_config[stock]);
    }

    /// @inheritdoc IRiskConfig
    function isListed(address stock) external view returns (bool) {
        return _config[stock].listed;
    }

    /// @inheritdoc IRiskConfig
    function maxMarketValueUsd(address stock) external view returns (uint256) {
        return _config[stock].maxMarketValueUsd;
    }

    /// @inheritdoc IRiskConfig
    function stockCount() external view returns (uint256) {
        return stocks.length;
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _effectiveCeiling(StockConfig storage c) internal view returns (uint64) {
        uint64 target = c.ceilingTarget;
        if (target == 0) return HARD_CAP; // unknown stock: never tightens
        uint256 dec = (uint256(CEILING_RAMP_PER_DAY) * (block.timestamp - c.ceilingSetAt)) / 1 days;
        uint256 from = c.ceilingFrom;
        if (dec >= from) return target;
        uint256 ramped = from - dec;
        return ramped > target ? uint64(ramped) : target;
    }

    function _known(address stock) internal view returns (StockConfig storage c) {
        c = _config[stock];
        if (c.feed == address(0)) revert UnknownStock();
    }

    function _addStock(address stock, StockConfig memory cfg) internal {
        if (stock == address(0)) revert ZeroAddress();
        if (_config[stock].feed != address(0)) revert AlreadyListed();
        if (IERC20Metadata(stock).decimals() != 18) revert OutOfBounds("stockDecimals");
        cfg.feedDecimals = _checkFeed(cfg.feed);
        (bool ok,,) = OracleLib.tryRead(cfg, stock);
        if (!ok) revert BadFeed();
        _checkAges(cfg.mintMaxAge, cfg.redeemMaxAge);
        _checkGuard(cfg.maxStepBps, cfg.stepWindow, cfg.confirmDelay);
        _checkSpread(cfg.staleSpreadPerHourBps, cfg.maxStaleSpreadBps);
        if (cfg.ceilingTarget < MIN_CEILING || cfg.ceilingTarget > HARD_CAP) revert OutOfBounds("ceiling");
        cfg.ceilingFrom = cfg.ceilingTarget;
        cfg.ceilingSetAt = uint64(block.timestamp);
        if (cfg.spDiscountBps < 50 || cfg.spDiscountBps > 300) revert OutOfBounds("spDiscountBps");
        if (cfg.spWithdrawDelay > 1 days) revert OutOfBounds("spWithdrawDelay");
        if (cfg.dexRouter != address(0)) _checkDex(cfg);
        _checkReserve(cfg.reserveAsset);
        _config[stock] = cfg;
        stocks.push(stock);
        emit StockAdded(stock, cfg);
    }

    function _checkFeed(address feed) internal view returns (uint8 dec) {
        if (feed == address(0) || feed.code.length == 0) revert BadFeed();
        try IAggregatorV3(feed).decimals() returns (uint8 d) {
            dec = d;
        } catch {
            revert BadFeed();
        }
        if (dec > 18) revert BadFeed();
        try IAggregatorV3(feed).latestRoundData() returns (uint80, int256 answer, uint256, uint256, uint80) {
            if (answer <= 0) revert BadFeed();
        } catch {
            revert BadFeed();
        }
    }

    function _checkAges(uint32 mintMaxAge, uint32 redeemMaxAge) internal pure {
        if (mintMaxAge < 30 || mintMaxAge > 600) revert OutOfBounds("mintMaxAge");
        if (redeemMaxAge < 120 || redeemMaxAge > 259_200 || redeemMaxAge < mintMaxAge) {
            revert OutOfBounds("redeemMaxAge");
        }
    }

    function _checkGuard(uint16 maxStepBps, uint32 stepWindow, uint32 confirmDelay) internal pure {
        if (maxStepBps < 500 || maxStepBps > 5000) revert OutOfBounds("maxStepBps");
        if (stepWindow < 600 || stepWindow > 86_400) revert OutOfBounds("stepWindow");
        if (confirmDelay < 300 || confirmDelay > 7200) revert OutOfBounds("confirmDelay");
    }

    function _checkSpread(uint16 perHourBps, uint16 maxBps) internal pure {
        if (perHourBps > 200) revert OutOfBounds("staleSpreadPerHourBps");
        if (maxBps > 1000) revert OutOfBounds("maxStaleSpreadBps");
    }

    function _checkDex(StockConfig memory n) internal view {
        if (!isRouterAllowed[n.dexRouter]) revert RouterNotAllowed();
        if (n.dexKind > 1) revert OutOfBounds("dexKind");
        if (n.dexKind == 1) {
            if (!_validV3Fee(n.dexFee1)) revert OutOfBounds("dexFee1");
            if (n.dexMid != address(0) && !_validV3Fee(n.dexFee2)) revert OutOfBounds("dexFee2");
        }
        if (n.maxSlippageBps < 10 || n.maxSlippageBps > 300) revert OutOfBounds("maxSlippageBps");
        if (n.dexCooldown < 60 || n.dexCooldown > 86_400) revert OutOfBounds("dexCooldown");
        if (n.maxDexChunkUsd == 0) revert OutOfBounds("maxDexChunkUsd");
    }

    function _validV3Fee(uint24 fee) internal pure returns (bool) {
        return fee == 100 || fee == 500 || fee == 2500 || fee == 10_000;
    }

    function _checkReserve(address asset) internal view {
        if (asset != address(0) && IERC20Metadata(asset).decimals() > 18) revert OutOfBounds("reserveDecimals");
    }
}
