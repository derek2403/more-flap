// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {MoreAuth} from "../core/MoreAuth.sol";

/// @notice Time-limited compensation from the operating share, denominated in the underlying stock.
/// @dev Hard limits, fixed in code: on every eligible trade each founder accrues at most 1/20 (5%) of the allocation
///      base, which is never more than MORE's eligible platform fee. In a market with a configured creator fee the
///      base is that fee less the creator commission and any membership rebate; in a standard market the commission
///      is embedded in the split, so the base is the fee less only the rebate (scaled by the split). Accrual
///      is further limited by the budget the timelock approved for that stock (`remainingEach`, in raw stock units
///      per founder) and stops at the approval's expiry, which is at most 90 days after the approval. The timelock
///      may renew an approval any number of times: there is no end date for the programme in code.
abstract contract FounderBudget is MoreAuth, ReentrancyGuard {
    struct Budget {
        uint256 remainingEach;
        uint256 expires;
    }
    mapping(address stock => Budget) public budgets;
    /// @notice Accrued, unpaid compensation per founder slot (0 = founder A, 1 = founder B).
    mapping(address stock => uint256[2]) public founderDue;
    address[2] public founders;
    event BudgetSet(address indexed stock, uint256 limitEach, uint256 expires);
    event CompensationAccrued(address indexed stock, uint256 amountEach);
    event CompensationPaid(address indexed stock, uint256 indexed slot, address indexed recipient, uint256 amount);
    error BadBudget();

    /// @notice New approval replaces the remaining cap. A zero cap stops new accrual.
    /// @param stock The stock whose platform fees fund the budget.
    /// @param limitEach Most each founder may accrue under this approval, in raw stock units.
    /// @param expires End of accrual, after now and at most 90 days from now (ignored when `limitEach` is zero).
    function setBudget(address stock, uint256 limitEach, uint256 expires) external onlyTimelock {
        if (
            stock == address(0)
                || (limitEach != 0 && (expires <= block.timestamp || expires > block.timestamp + 90 days))
        ) {
            revert BadBudget();
        }
        budgets[stock] = Budget(limitEach, expires);
        emit BudgetSet(stock, limitEach, expires);
    }

    /// @dev Accrues `min(fee / 20, remainingEach)` to each founder and returns the total pulled for both.
    function _accruePay(address stock, uint256 fee) internal returns (uint256) {
        Budget storage b = budgets[stock];
        if (block.timestamp >= b.expires || b.remainingEach == 0) return 0;
        // setSplit always leaves at least 10% for the treasury before founder compensation.
        uint256 each = fee / 20;
        if (each > b.remainingEach) each = b.remainingEach;
        if (each == 0) return 0;
        b.remainingEach -= each;
        uint256[2] storage due = founderDue[stock];
        due[0] += each;
        due[1] += each;
        emit CompensationAccrued(stock, each);
        return each * 2;
    }

    /// @notice Anyone can pay one founder's accrued compensation, to that founder's fixed address only. Each slot
    ///         is paid on its own, so a recipient the stock refuses never blocks the other founder.
    /// @param stock The stock to pay in.
    /// @param slot 0 for founder A, 1 for founder B.
    function payFounder(address stock, uint256 slot) external nonReentrant {
        if (slot > 1) revert BadBudget();
        if (!_pay(stock, slot)) revert BadBudget();
    }

    /// @notice Anyone can pay both founders' accrued compensation; a slot with nothing due is skipped. Reverts if
    ///         nothing is due, or if either transfer fails: use `payFounder` to pay one slot alone.
    /// @param stock The stock to pay in.
    function payFounders(address stock) external nonReentrant {
        bool paidA = _pay(stock, 0);
        if (!_pay(stock, 1) && !paidA) revert BadBudget();
    }

    function _pay(address stock, uint256 slot) private returns (bool) {
        uint256 amount = founderDue[stock][slot];
        if (amount == 0) return false;
        delete founderDue[stock][slot];
        address to = founders[slot];
        SafeTransferLib.safeTransfer(stock, to, amount);
        emit CompensationPaid(stock, slot, to, amount);
        return true;
    }
}
