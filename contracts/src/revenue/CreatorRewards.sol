// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";

/// @notice Credits are fixed at trade time. A change of creator cannot move old claims.
abstract contract CreatorRewards is ReentrancyGuard {
    mapping(address creator => mapping(address stock => uint256)) public claimable;
    mapping(address stock => uint256) public outstanding;
    event CommissionClaimed(address indexed creator, address indexed stock, uint256 amount);
    error NothingToClaim();

    function _credit(address creator, address stock, uint256 amount) internal {
        claimable[creator][stock] += amount;
        outstanding[stock] += amount;
    }

    function claim(address stock) external nonReentrant returns (uint256 amount) {
        amount = claimable[msg.sender][stock];
        if (amount == 0) revert NothingToClaim();
        delete claimable[msg.sender][stock];
        outstanding[stock] -= amount;
        SafeTransferLib.safeTransfer(stock, msg.sender, amount);
        emit CommissionClaimed(msg.sender, stock, amount);
    }
}
