// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {IStabilityPool} from "../../src/interfaces/IStabilityPool.sol";
import {IMarketToken} from "../../src/interfaces/IMarketToken.sol";

/// @notice Test stand-in for a LeveragePool, so StabilityPool accounting can be driven exactly.
contract MockPool {
    address public riskConfig;
    address public stock;
    address public operator;
    IStabilityPool public sp;
    IMarketToken public dollar;
    uint256 public accrueCalls;
    uint64 public lastAccrual; // always 0: the StabilityPool calls accrue() every time
    mapping(address => bool) public blocked;

    constructor(address riskConfig_, address stock_, address operator_) {
        riskConfig = riskConfig_;
        stock = stock_;
        operator = operator_;
    }

    function wire(address sp_, address dollar_) external {
        sp = IStabilityPool(sp_);
        dollar = IMarketToken(dollar_);
    }

    function accrue() external {
        accrueCalls++;
    }

    function isOperatorFor(address op, address account) external view returns (bool) {
        return op != address(0) && op == operator && !blocked[account];
    }

    function setBlocked(address account, bool b) external {
        blocked[account] = b;
    }

    function mintDollar(address to, uint256 amount) external {
        dollar.mint(to, amount);
    }

    /// @dev Mirrors the pool's sell-zone offset: send bStock, offset, burn the staked sUSD.
    function doOffset(uint256 debt, uint256 stockAmount) external {
        SafeTransferLib.safeTransfer(stock, address(sp), stockAmount);
        sp.offset(debt, stockAmount);
        dollar.burn(address(sp), debt);
    }

    /// @dev Mirrors `mintDollarAndStake`.
    function mintAndStake(address account, uint256 amount) external {
        dollar.mint(address(sp), amount);
        sp.creditDeposit(account, amount);
    }

    /// @dev Mirrors funding: mint to the SP and notify.
    function fund(uint256 amount) external {
        dollar.mint(address(sp), amount);
        sp.notifyReward(amount);
    }

    /// @dev Mirrors the fee path: send bStock and notify.
    function fee(uint256 amount) external {
        SafeTransferLib.safeTransfer(stock, address(sp), amount);
        sp.notifyStockFee(amount);
    }
}
