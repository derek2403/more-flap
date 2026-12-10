// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ISmartRouter} from "../../src/interfaces/ISmartRouter.sol";

/// @notice Shared pricing of the mock routers: out = amountIn * rate[tokenIn][tokenOut] / 1e18.
abstract contract MockRouterBase {
    mapping(address => mapping(address => uint256)) public rate;
    bool public ignoreMin; // when true, pays even below the minimum (to test the pool's own check)
    uint256 public calls;
    uint256 public lastAmountIn;

    function setRate(address tokenIn, address tokenOut, uint256 r) external {
        rate[tokenIn][tokenOut] = r;
    }

    function setIgnoreMin(bool v) external {
        ignoreMin = v;
    }

    function _fill(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address to)
        internal
        returns (uint256 out)
    {
        SafeTransferLib.safeTransferFrom(tokenIn, msg.sender, address(this), amountIn);
        out = (amountIn * rate[tokenIn][tokenOut]) / 1e18;
        if (!ignoreMin && out < minOut) revert("MockRouter: INSUFFICIENT_OUTPUT");
        SafeTransferLib.safeTransfer(tokenOut, to, out);
        calls++;
        lastAmountIn = amountIn;
    }
}

/// @notice PancakeSwap V2 router stand-in.
contract MockV2Router is MockRouterBase {
    address[] public lastPath;

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256
    ) external returns (uint256[] memory amounts) {
        lastPath = path;
        uint256 out = _fill(path[0], path[path.length - 1], amountIn, amountOutMin, to);
        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = out;
    }

    function lastPathLength() external view returns (uint256) {
        return lastPath.length;
    }
}

/// @notice PancakeSwap V3 SmartRouter stand-in.
contract MockV3Router is MockRouterBase {
    bytes public lastPath;

    function exactInput(ISmartRouter.ExactInputParams calldata p) external payable returns (uint256 out) {
        lastPath = p.path;
        bytes calldata path = p.path;
        address tokenIn = address(bytes20(path[0:20]));
        address tokenOut = address(bytes20(path[path.length - 20:path.length]));
        out = _fill(tokenIn, tokenOut, p.amountIn, p.amountOutMinimum, p.recipient);
    }
}
