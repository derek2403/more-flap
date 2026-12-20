// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Recipient whose receive always reverts.
contract RevertingReceiver {
    receive() external payable {
        revert("NO");
    }
}

/// @notice Recipient that burns all the gas it is given.
contract GasBurner {
    uint256 internal sink;

    receive() external payable {
        for (uint256 i; i < type(uint256).max; ++i) {
            sink = i;
        }
    }
}

/// @notice Recipient that records what it received, and can be told to accept.
contract RecordingReceiver {
    uint256 public total;

    receive() external payable {
        total += msg.value;
    }
}
