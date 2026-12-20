// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "../../../utils/MockERC20.sol";

/// @notice Coin with the two Flap tax views the vault reads, and a processor that pays its BNB on `dispatch()`.
contract MockTaxCoin is MockERC20 {
    MockTaxProcessor public immutable processor = new MockTaxProcessor();

    constructor() MockERC20("MORE", "MORE", 18) {}

    function taxProcessor() external view returns (address) {
        return address(processor);
    }

    function taxRate() external pure returns (uint256) {
        return 300;
    }

    function taxExpirationTime() external pure returns (uint256) {
        return type(uint256).max;
    }
}

/// @notice Sends all of its BNB to `msg.sender`'s chosen target: the vault set by the test.
contract MockTaxProcessor {
    address payable public target;

    receive() external payable {}

    function setTarget(address payable t) external {
        target = t;
    }

    function dispatch() external {
        uint256 b = address(this).balance;
        if (b != 0 && target != address(0)) target.transfer(b);
    }
}
