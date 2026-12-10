// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

/// @title MoreAuth
/// @notice Governance base for RiskConfig, Treasury and MarketRegistry (SPEC-CORE §9).
///         Loosening needs the 24 h timelock; the pauser and the Guardian can only tighten.
abstract contract MoreAuth {
    /// @notice Minimum delay required of the timelock.
    uint256 public constant MIN_TIMELOCK_DELAY = 1 days;

    /// @notice OpenZeppelin TimelockController (24 h; Guardian is proposer and canceller).
    address public immutable timelock;
    /// @notice Flap Guardian. Immutable: nothing can remove it.
    address public immutable guardian;
    /// @notice MORE multisig; may pause mints and tighten.
    address public pauser;

    event PauserSet(address pauser);

    error NotAuthorized();
    error ZeroAddress();
    error BadTimelock();

    modifier onlyTimelock() {
        if (msg.sender != timelock) revert NotAuthorized();
        _;
    }

    modifier onlyPauser() {
        if (msg.sender != pauser && msg.sender != timelock && msg.sender != guardian) revert NotAuthorized();
        _;
    }

    constructor(address timelock_, address guardian_, address pauser_) {
        if (timelock_ == address(0) || guardian_ == address(0) || pauser_ == address(0)) revert ZeroAddress();
        if (timelock_.code.length == 0) revert BadTimelock();
        TimelockController tl = TimelockController(payable(timelock_));
        if (tl.getMinDelay() < MIN_TIMELOCK_DELAY) revert BadTimelock();
        if (!tl.hasRole(tl.PROPOSER_ROLE(), guardian_) || !tl.hasRole(tl.CANCELLER_ROLE(), guardian_)) {
            revert BadTimelock();
        }
        timelock = timelock_;
        guardian = guardian_;
        pauser = pauser_;
        emit PauserSet(pauser_);
    }

    /// @notice Replaces the pauser. Timelock only.
    /// @param pauser_ The new pauser (non-zero).
    function setPauser(address pauser_) external onlyTimelock {
        if (pauser_ == address(0)) revert ZeroAddress();
        pauser = pauser_;
        emit PauserSet(pauser_);
    }

    /// @dev True when the caller may tighten (pauser, timelock or Guardian).
    function _isPauser() internal view returns (bool) {
        return msg.sender == pauser || msg.sender == timelock || msg.sender == guardian;
    }
}
