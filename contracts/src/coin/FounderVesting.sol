// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

/// @notice Two fixed grants. Anyone can release a vested tranche only to its original beneficiary.
/// @dev Twelve equal time intervals per 365-day year. Rounding dust is released at month 48.
contract FounderVesting {
    address public immutable token;
    uint256 public immutable start;
    uint256 public immutable grant;
    address[2] public beneficiary;
    uint256[2] public released;
    event Released(uint256 indexed slot, address indexed recipient, uint256 amount);
    error NothingDue();
    error InvalidGrant();

    constructor(address coin, address first, address second, uint256 each) {
        if (coin == address(0) || first == address(0) || second == address(0) || each == 0) revert InvalidGrant();
        token = coin;
        beneficiary = [first, second];
        grant = each;
        start = block.timestamp;
    }

    function vested() public view returns (uint256) {
        uint256 elapsed = block.timestamp - start;
        if (elapsed < 365 days) return 0;
        if (elapsed >= 1460 days) return grant;
        return grant * (elapsed * 12 / 365 days) / 48;
    }

    function release(uint256 slot) external returns (uint256 due) {
        uint256 amount = vested();
        due = amount - released[slot];
        if (due == 0) revert NothingDue();
        released[slot] = amount;
        address recipient = beneficiary[slot];
        SafeTransferLib.safeTransfer(token, recipient, due);
        emit Released(slot, recipient, due);
    }
}
