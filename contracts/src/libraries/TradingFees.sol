// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @dev All inputs in basis points. Validate components before summing.
library TradingFees {
    function valid(uint256 staker, uint256 creator, uint256 platform) internal pure returns (bool) {
        if (staker < 10 || staker > 30 || creator > 15 || platform < 5 || platform > 15) return false;
        uint256 total = staker + creator + platform;
        return total >= 20 && total <= 40;
    }
}
