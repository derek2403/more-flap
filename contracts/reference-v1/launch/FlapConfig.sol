// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MoreAuth} from "../core/MoreAuth.sol";
import {WAD, BPS} from "../core/MoreTypes.sol";
import {OracleLib} from "../libraries/OracleLib.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";
import {IFlapConfig, QuotePrice, SwapRoute} from "./interfaces/IFlapConfig.sol";

/// @title FlapConfig
/// @notice Which pool quotes a launch may use, how each is valued in USD, and how a MarketVault converts
///         its tax revenue into bStock (SPEC-FLAP §2.3). Loosening goes through the 24 h timelock (the Flap
///         Guardian is proposer and canceller); the pauser and the Guardian can only disable.
contract FlapConfig is MoreAuth, IFlapConfig {
    /// @dev Largest allowed move of a replaced quote feed, in bps.
    uint256 internal constant FEED_CONTINUITY_BPS = 200;

    /// @inheritdoc IFlapConfig
    address public immutable riskConfig;
    /// @inheritdoc IFlapConfig
    address public immutable wbnb;

    /// @inheritdoc IFlapConfig
    bool public stockQuoteEnabled;
    mapping(address => QuotePrice) internal _quotes;
    mapping(address => mapping(address => SwapRoute)) internal _routes;
    mapping(address => bool) internal _allowedRouter;

    /// @param timelock_ 24 h TimelockController (Guardian is proposer and canceller).
    /// @param guardian_ Flap Guardian.
    /// @param pauser_ MORE multisig.
    /// @param riskConfig_ Core RiskConfig (bStock prices when a bStock is its own quote).
    /// @param wbnb_ Wrapped native token of the chain.
    /// @param allowedRouters Routers `setRoute` may name; fixed forever.
    constructor(
        address timelock_,
        address guardian_,
        address pauser_,
        address riskConfig_,
        address wbnb_,
        address[] memory allowedRouters
    ) MoreAuth(timelock_, guardian_, pauser_) {
        if (riskConfig_ == address(0) || wbnb_ == address(0)) revert ZeroAddress();
        riskConfig = riskConfig_;
        wbnb = wbnb_;
        for (uint256 i; i < allowedRouters.length; ++i) {
            if (allowedRouters[i] == address(0)) revert ZeroAddress();
            _allowedRouter[allowedRouters[i]] = true;
        }
    }

    // =====================================================================
    // Settings
    // =====================================================================

    /// @inheritdoc IFlapConfig
    /// @dev Reads the decimals of the feed and of the ERC-20 quote and requires one positive answer. When the
    ///      quote was set before, the new USD value must be within 2% of the old one (unless the old feed can no
    ///      longer be read at all).
    function setQuote(address quote, address usdFeed, uint32 maxAge, uint32 convertMaxAge) external onlyTimelock {
        if (maxAge < 60 || maxAge > 86_400) revert OutOfBounds("maxAge");
        if (convertMaxAge < 30 || convertMaxAge > 3600) revert OutOfBounds("convertMaxAge");
        uint8 qDec = quote == address(0) ? 18 : _decimals(quote);
        if (qDec > 18) revert OutOfBounds("quoteDecimals");
        uint8 fDec;
        uint256 newUsd = WAD;
        if (usdFeed != address(0)) {
            fDec = _decimals(usdFeed);
            bool ok;
            (ok, newUsd,) = OracleLib.tryReadFeed(usdFeed, fDec, false, address(0));
            if (!ok) revert BadFeed();
        }
        QuotePrice storage q = _quotes[quote];
        if (q.maxAge != 0) {
            if (q.quoteDecimals != qDec) revert OutOfBounds("quoteDecimals");
            (bool okOld, uint256 oldUsd) = _tryUsd(q);
            if (okOld) {
                uint256 diff = newUsd > oldUsd ? newUsd - oldUsd : oldUsd - newUsd;
                if (diff * BPS > oldUsd * FEED_CONTINUITY_BPS) revert FeedMismatch();
            }
        }
        _quotes[quote] = QuotePrice({
            enabled: true,
            usdFeed: usdFeed,
            feedDecimals: fDec,
            quoteDecimals: qDec,
            maxAge: maxAge,
            convertMaxAge: convertMaxAge
        });
        emit QuoteSet(quote, usdFeed, fDec, qDec, maxAge, convertMaxAge);
    }

    /// @inheritdoc IFlapConfig
    /// @dev Affects new launches only: `quoteUsd` keeps working so live vaults can still convert.
    function disableQuote(address quote) external onlyPauser {
        _quotes[quote].enabled = false;
        emit QuoteDisabled(quote);
    }

    /// @inheritdoc IFlapConfig
    /// @dev There is no function that removes a route or zeroes its router; a route can only be replaced.
    function setRoute(address quote, address stock, SwapRoute calldata r) external onlyTimelock {
        if (!_allowedRouter[r.router]) revert RouterNotAllowed();
        if (r.kind > 1) revert OutOfBounds("kind");
        if (r.maxSlippageBps < 10 || r.maxSlippageBps > 300) revert OutOfBounds("maxSlippageBps");
        if (r.cooldown < 60 || r.cooldown > 86_400) revert OutOfBounds("cooldown");
        if (r.maxChunkUsd < 10e18 || r.maxChunkUsd > 50_000e18) revert OutOfBounds("maxChunkUsd");
        uint256 n = r.tokens.length;
        if (quote == stock || stock == address(0) || n < 2 || n > 4) revert BadPath();
        if (r.tokens[0] != (quote == address(0) ? wbnb : quote) || r.tokens[n - 1] != stock) revert BadPath();
        if (r.kind == 0) {
            if (r.fees.length != 0) revert BadPath();
        } else {
            if (r.fees.length != n - 1) revert BadPath();
            for (uint256 i; i < r.fees.length; ++i) {
                uint24 f = r.fees[i];
                if (f != 100 && f != 500 && f != 2500 && f != 10_000) revert BadPath();
            }
        }
        _routes[quote][stock] = r;
        emit RouteSet(quote, stock, r.kind, r.router, r.tokens, r.fees, r.maxSlippageBps, r.cooldown, r.maxChunkUsd);
    }

    /// @inheritdoc IFlapConfig
    function setStockQuoteEnabled(bool enabled) external {
        if (enabled) {
            _onlyTimelock(); // loosening: needs the Guardian's veto intact (review fix, finding 15)
        } else if (!_isPauser()) {
            revert NotAuthorized();
        }
        stockQuoteEnabled = enabled;
        emit StockQuoteEnabledSet(enabled);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc IFlapConfig
    function quotePrice(address quote) external view returns (QuotePrice memory) {
        return _quotes[quote];
    }

    /// @inheritdoc IFlapConfig
    function isQuoteSupported(address quote) public view returns (bool) {
        if (_quotes[quote].enabled) return true;
        return stockQuoteEnabled && quote != address(0) && IRiskConfig(riskConfig).isListed(quote);
    }

    /// @inheritdoc IFlapConfig
    function hasRoute(address quote, address stock) external view returns (bool) {
        return quote == stock || _routes[quote][stock].router != address(0);
    }

    /// @inheritdoc IFlapConfig
    /// @dev A bStock quote is priced by its RiskConfig feed. A quote never set reverts `BadFeed`, so an
    ///      unknown token is never valued at $1.
    function quoteUsd(address quote, address stock) external view returns (uint256 usdWad, uint256 updatedAt) {
        if (quote == stock && quote != address(0)) {
            return OracleLib.read(IRiskConfig(riskConfig).config(stock), stock);
        }
        QuotePrice storage q = _quotes[quote];
        if (q.maxAge == 0) revert BadFeed();
        if (q.usdFeed == address(0)) return (WAD, block.timestamp);
        bool ok;
        (ok, usdWad, updatedAt) = OracleLib.tryReadFeed(q.usdFeed, q.feedDecimals, false, address(0));
        if (!ok) revert BadPrice();
    }

    /// @inheritdoc IFlapConfig
    function route(address quote, address stock) external view returns (SwapRoute memory) {
        return _routes[quote][stock];
    }

    /// @inheritdoc IFlapConfig
    function isRouterAllowed(address router) external view returns (bool) {
        return _allowedRouter[router];
    }

    // =====================================================================
    // Internals
    // =====================================================================

    function _tryUsd(QuotePrice storage q) internal view returns (bool ok, uint256 usd) {
        if (q.usdFeed == address(0)) return (true, WAD);
        (ok, usd,) = OracleLib.tryReadFeed(q.usdFeed, q.feedDecimals, false, address(0));
    }

    function _decimals(address token) internal view returns (uint8) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(IAggregatorV3.decimals.selector));
        if (!ok || ret.length < 32) revert BadFeed();
        uint256 d = abi.decode(ret, (uint256));
        if (d > 18) revert OutOfBounds("decimals");
        return uint8(d);
    }
}
