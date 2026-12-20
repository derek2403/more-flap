// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {MoreAuth} from "../core/MoreAuth.sol";

/// @notice Only the reserve balance may be drawn for a governance-approved incident.
abstract contract ProtocolReserve is MoreAuth, ReentrancyGuard {
    mapping(address stock => uint256) public reserve;
    event ReserveDrawn(address indexed stock, address indexed recipient, uint256 amount, bytes32 indexed incident);
    error InvalidDraw();

    function drawReserve(address stock, address recipient, uint256 amount, bytes32 incident)
        external
        onlyTimelock
        nonReentrant
    {
        if (
            recipient == address(0) || recipient == address(this) || incident == 0 || amount == 0
                || amount > reserve[stock]
        ) {
            revert InvalidDraw();
        }
        reserve[stock] -= amount;
        SafeTransferLib.safeTransfer(stock, recipient, amount);
        emit ReserveDrawn(stock, recipient, amount, incident);
    }
}
