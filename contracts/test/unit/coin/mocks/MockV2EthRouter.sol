// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MockERC20} from "../../../utils/MockERC20.sol";

/// @notice PancakeSwap V2 router stand-in for the CoinVault buyback: pays `coin` at a fixed rate for BNB, can burn a
///         share of the output (a taxed token), ignore the minimum, or revert.
contract MockV2EthRouter {
    MockERC20 public immutable coin;
    address public immutable weth;
    /// @dev Coin (wei) per 1 BNB.
    uint256 public coinPerBnb = 1000e18;
    /// @dev Share of the bought coin that never arrives, bps.
    uint256 public outputTaxBps;
    bool public ignoreMin;
    bool public failSwap;

    uint256 public lastValue;
    uint256 public lastMinOut;
    address public lastTo;
    uint256 public lastDeadline;
    address[] public lastPath;
    uint256 public calls;

    constructor(MockERC20 coin_, address weth_) {
        coin = coin_;
        weth = weth_;
    }

    function setRate(uint256 r) external {
        coinPerBnb = r;
    }

    function setOutputTax(uint256 bps) external {
        outputTaxBps = bps;
    }

    function setIgnoreMin(bool v) external {
        ignoreMin = v;
    }

    function setFail(bool v) external {
        failSwap = v;
    }

    function WETH() external view returns (address) {
        return weth;
    }

    function lastPathLength() external view returns (uint256) {
        return lastPath.length;
    }

    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable {
        require(!failSwap, "SWAP_FAILED");
        require(deadline >= block.timestamp, "EXPIRED");
        require(path.length == 2 && path[0] == weth && path[1] == address(coin), "BAD_PATH");
        uint256 out = msg.value * coinPerBnb / 1e18;
        uint256 arrives = out - out * outputTaxBps / 10_000;
        require(ignoreMin || arrives >= amountOutMin, "INSUFFICIENT_OUTPUT_AMOUNT");
        lastValue = msg.value;
        lastMinOut = amountOutMin;
        lastTo = to;
        lastDeadline = deadline;
        delete lastPath;
        for (uint256 i; i < path.length; ++i) {
            lastPath.push(path[i]);
        }
        ++calls;
        coin.mint(to, arrives);
    }
}
