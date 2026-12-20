// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {MoreAuth} from "../core/MoreAuth.sol";

/// @notice Time-limited compensation from the operating share, denominated in the underlying stock.
abstract contract FounderBudget is MoreAuth, ReentrancyGuard {
    struct Budget {
        uint256 remainingEach;
        uint256 expires;
    }
    mapping(address stock => Budget) public budgets;
    mapping(address stock => uint256) public dueEach;
    address[2] public founders;
    event BudgetSet(address indexed stock, uint256 limitEach, uint256 expires);
    event CompensationAccrued(address indexed stock, uint256 amountEach);
    event CompensationPaid(address indexed stock, uint256 amountEach);
    error BadBudget();

    /// @notice New approval replaces the remaining cap. A zero cap stops new accrual.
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

    function _accruePay(address stock, uint256 fee) internal returns (uint256) {
        Budget storage b = budgets[stock];
        if (block.timestamp >= b.expires || b.remainingEach == 0) return 0;
        // setSplit always leaves at least 10% for the treasury before founder compensation.
        uint256 each = fee / 20;
        if (each > b.remainingEach) each = b.remainingEach;
        if (each == 0) return 0;
        b.remainingEach -= each;
        dueEach[stock] += each;
        emit CompensationAccrued(stock, each);
        return each * 2;
    }

    /// @notice Anyone can settle accrued compensation to the configured recipients only.
    function payFounders(address stock) external nonReentrant {
        uint256 amount = dueEach[stock];
        if (amount == 0) revert BadBudget();
        delete dueEach[stock];
        SafeTransferLib.safeTransfer(stock, founders[0], amount);
        SafeTransferLib.safeTransfer(stock, founders[1], amount);
        emit CompensationPaid(stock, amount);
    }
}
