// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

/// @notice U-C21 / U-X03: every runtime under 24,000 bytes (EIP-170 limit 24,576).
contract SizesTest is Test {
    /// @dev LeveragePool carries `settle` (SPEC-V2 §9.2) and may use up to 24,500 bytes.
    uint256 internal constant POOL_LIMIT = 24_500;

    function _check(string memory artifact) internal view {
        _check(artifact, 24_000);
    }

    function _check(string memory artifact, uint256 limit) internal view {
        uint256 size = vm.getDeployedCode(artifact).length;
        assertGt(size, 0, artifact);
        assertLt(size, limit, artifact);
    }

    function test_runtimeSizes() public view {
        _check("LeveragePool.sol:LeveragePool", POOL_LIMIT);
        _check("StabilityPool.sol:StabilityPool");
        _check("DollarToken.sol:DollarToken");
        _check("LeverageToken.sol:LeverageToken");
        _check("MarketRegistry.sol:MarketRegistry");
        _check("RiskConfig.sol:RiskConfig");
        _check("Treasury.sol:Treasury");
        _check("MarketLens.sol:MarketLens");
        _check("LeverageMath.sol:LeverageMath");
        _check("PoolSwapLib.sol:PoolSwapLib");
        _check("PriceGuardLib.sol:PriceGuardLib");
        _check("MockBStock.sol:MockBStock");
        _check("MockFeed.sol:MockFeed");
    }
}
