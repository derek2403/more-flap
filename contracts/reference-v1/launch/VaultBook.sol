// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {BPS} from "../core/MoreTypes.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {VaultInit, VaultState} from "./interfaces/IMarketVault.sol";

/// @title VaultBook
/// @notice Quote revenue bookkeeping of a MarketVault (SPEC-FLAP §7.3, §7.6): balance-delta booking, the outflow
///         baseline and the frozen split. Internal library shared by the vault and VaultCycleLib.
library VaultBook {
    event RevenueBooked(uint256 amount, uint256 accountedQuote);
    event RevenueSplit(uint256 amount, uint256 toMore, uint256 toStakers, uint256 toCushion);

    /// @dev Quote balance of this vault (native or ERC-20).
    function quoteBalance(VaultInit storage v) internal view returns (uint256) {
        address q = v.quoteToken;
        return q == address(0) ? address(this).balance : SafeTransferLib.balanceOf(q, address(this));
    }

    /// @dev Books any quote balance above the baseline as revenue. One balance read, no other call, no revert.
    function sync(VaultInit storage v, VaultState storage s) internal returns (uint256 booked) {
        uint256 bal = quoteBalance(v);
        uint256 acc = s.accountedQuote;
        if (bal <= acc) return 0;
        booked = bal - acc;
        s.unsplitQuote += booked;
        s.totalRevenue += booked;
        s.accountedQuote = bal;
        emit RevenueBooked(booked, bal);
    }

    /// @dev Lowers the baseline after an outflow of the quote token.
    function spend(VaultState storage s, uint256 amount) internal {
        uint256 acc = s.accountedQuote;
        s.accountedQuote = acc > amount ? acc - amount : 0;
    }

    /// @dev Raises the baseline for a non-revenue inflow of the quote token.
    function noteInflow(VaultState storage s, uint256 amount) internal {
        s.accountedQuote += amount;
    }

    /// @dev MORE's effective share: the frozen share, lowered by any later Treasury cut (never raised).
    function moreBps(VaultInit storage v) internal view returns (uint256) {
        uint256 live = ITreasury(v.treasury).fees().taxMoreBps;
        uint256 frozen = v.taxMoreBps;
        return live < frozen ? live : frozen;
    }

    /// @dev Splits the unsplit revenue with the frozen split; the cut from MORE goes to stakers.
    function split(VaultInit storage v, VaultState storage s) internal returns (uint256 u) {
        u = s.unsplitQuote;
        if (u == 0) return 0;
        uint256 more = (u * moreBps(v)) / BPS;
        uint256 cushion = (u * v.taxCushionBps) / BPS;
        uint256 staker = u - more - cushion;
        s.unsplitQuote = 0;
        s.pendingMoreQuote += more;
        s.pendingCushionQuote += cushion;
        s.pendingStakerQuote += staker;
        emit RevenueSplit(u, more, staker, cushion);
    }
}
