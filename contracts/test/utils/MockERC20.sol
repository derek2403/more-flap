// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";

/// @notice Freely mintable ERC-20 with configurable decimals (reserve stablecoin, extra reward token).
contract MockERC20 is ERC20 {
    string internal _n;
    string internal _s;
    uint8 internal immutable _d;

    constructor(string memory n, string memory s, uint8 d) {
        _n = n;
        _s = s;
        _d = d;
    }

    function name() public view override returns (string memory) {
        return _n;
    }

    function symbol() public view override returns (string memory) {
        return _s;
    }

    function decimals() public view override returns (uint8) {
        return _d;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @notice ERC-20 that burns 1% of every transfer (to test balance-delta checks).
contract FeeOnTransferToken is MockERC20 {
    constructor() MockERC20("Fee Token", "FEE", 18) {}

    function uiMultiplier() external pure returns (uint256) {
        return 1e18;
    }

    function _afterTokenTransfer(address from, address to, uint256 amount) internal override {
        if (from != address(0) && to != address(0) && amount >= 100) _burn(to, amount / 100);
    }
}
