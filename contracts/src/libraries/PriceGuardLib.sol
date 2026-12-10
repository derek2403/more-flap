// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StockConfig, BPS} from "../core/MoreTypes.sol";
import {OracleLib} from "./OracleLib.sol";

/// @title PriceGuardLib
/// @notice The pool's price-jump guard (SPEC-CORE §2). Linked library operating on the pool's storage, so
///         the pool's bytecode stays under the EIP-170 limit. Events are emitted from the pool's address.
library PriceGuardLib {
    /// @notice Guard state kept in each pool's storage.
    struct Guard {
        uint256 lastGoodPrice; // last price accepted by a guarded read
        uint256 lastGoodAt; // feed timestamp of that price (BUILD-NOTES)
        uint256 lastMultiplier; // stock.uiMultiplier() at that read, 0 if none
        uint256 jumpPrice; // a price outside the step limit
        uint256 jumpSeenAt; // when it was first observed, 0 if none pending
    }

    /// @notice The settings the guard needs, copied from the stock's RiskConfig entry.
    struct Params {
        address feed;
        uint8 feedDecimals;
        bool uiScaled;
        uint256 maxStepBps;
        uint256 stepWindow;
        uint256 confirmDelay;
    }

    event PriceJumpSeen(uint256 lastGoodPrice, uint256 jumpPrice, uint256 lastMultiplier, uint256 multiplier);
    event PriceAccepted(uint256 price, uint256 multiplier);

    error PriceJump();

    /// @notice Fresh price (age <= `maxAge`) that also passes the guard; records it as the last good price.
    /// @return price The price, WAD.
    /// @return age Seconds since the feed's `updatedAt`.
    function guardedPrice(Guard storage g, Params memory cfg, address stock, uint256 maxAge)
        public
        returns (uint256 price, uint256 age)
    {
        uint256 at;
        bool ok;
        (ok, price, at) = OracleLib.tryReadFeed(cfg.feed, cfg.feedDecimals, cfg.uiScaled, stock);
        if (!ok) revert OracleLib.BadPrice();
        if (block.timestamp - at > maxAge) revert OracleLib.StalePrice(block.timestamp - at, maxAge);
        uint256 mult = OracleLib.tryUiMultiplier(stock);
        if (!_passes(g, cfg, price, at, mult)) revert PriceJump();
        _accept(g, price, at, mult);
        age = block.timestamp - at;
    }

    /// @notice Price observation (`pokePrice`, `accrue`): records a jump or accepts the price; never reverts.
    function observe(Guard storage g, Params memory cfg, address stock) public {
        if (g.lastGoodPrice == 0) return; // nothing to guard before the seed
        (bool ok, uint256 price, uint256 at) = OracleLib.tryReadFeed(cfg.feed, cfg.feedDecimals, cfg.uiScaled, stock);
        if (!ok) return;
        uint256 mult = OracleLib.tryUiMultiplier(stock);
        if (_passes(g, cfg, price, at, mult)) {
            _accept(g, price, at, mult);
            return;
        }
        if (g.jumpSeenAt == 0 || !_within(price, g.jumpPrice, cfg.maxStepBps)) {
            g.jumpPrice = price;
            g.jumpSeenAt = block.timestamp;
            emit PriceJumpSeen(g.lastGoodPrice, price, g.lastMultiplier, mult);
        }
    }

    /// @notice Latest price of any age, without reverting; and whether a guarded read would accept it.
    function peek(Guard storage g, Params memory cfg, address stock)
        public
        view
        returns (bool ok, uint256 price, uint256 updatedAt, bool guardOk)
    {
        (ok, price, updatedAt) = OracleLib.tryReadFeed(cfg.feed, cfg.feedDecimals, cfg.uiScaled, stock);
        if (ok) guardOk = _passes(g, cfg, price, updatedAt, OracleLib.tryUiMultiplier(stock));
    }

    /// @notice Latest price of any age, without reverting (wraps `OracleLib.tryReadFeed`).
    function tryRead(address feed, uint8 feedDecimals, bool uiScaled, address stock)
        public
        view
        returns (bool ok, uint256 price, uint256 updatedAt)
    {
        return OracleLib.tryReadFeed(feed, feedDecimals, uiScaled, stock);
    }

    /// @notice Copies the guard's settings out of a stock config.
    function paramsOf(StockConfig memory c) internal pure returns (Params memory) {
        return Params(c.feed, c.feedDecimals, c.uiScaled, c.maxStepBps, c.stepWindow, c.confirmDelay);
    }

    function _passes(Guard storage g, Params memory cfg, uint256 price, uint256 at, uint256 mult)
        private
        view
        returns (bool)
    {
        uint256 last = g.lastGoodPrice;
        if (last == 0) return true; // first read, at seed
        bool jump =
            mult != g.lastMultiplier || (at <= g.lastGoodAt + cfg.stepWindow && !_within(price, last, cfg.maxStepBps));
        if (!jump) return true;
        uint256 seen = g.jumpSeenAt;
        return seen != 0 && block.timestamp >= seen + cfg.confirmDelay && _within(price, g.jumpPrice, cfg.maxStepBps);
    }

    function _accept(Guard storage g, uint256 price, uint256 at, uint256 mult) private {
        if (price != g.lastGoodPrice || mult != g.lastMultiplier) emit PriceAccepted(price, mult);
        g.lastGoodPrice = price;
        if (at > g.lastGoodAt) g.lastGoodAt = at;
        g.lastMultiplier = mult;
        if (g.jumpSeenAt != 0) {
            g.jumpSeenAt = 0;
            g.jumpPrice = 0;
        }
    }

    /// @dev |a - ref| * BPS <= bps * ref.
    function _within(uint256 a, uint256 ref, uint256 bps) private pure returns (bool) {
        uint256 diff = a > ref ? a - ref : ref - a;
        return diff * BPS <= bps * ref;
    }
}
