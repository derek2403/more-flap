// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "solady/auth/Ownable.sol";

/// @title MockFeed
/// @notice AggregatorV3 feed whose price is pushed by allowed accounts (SPEC-CORE §15.2).
contract MockFeed is Ownable {
    struct Round {
        int256 answer;
        uint256 updatedAt;
    }

    /// @notice Answer decimals (18 by default; 8 also supported).
    uint8 public immutable decimals;
    /// @notice Feed description, e.g. "MOCK NVDAB/USD".
    string public description;
    uint256 public constant version = 1;
    /// @notice Accounts allowed to push prices.
    mapping(address => bool) public isPusher;

    uint80 public latestRound;
    mapping(uint80 => Round) internal _rounds;

    event PricePushed(uint80 indexed roundId, int256 answer, uint256 updatedAt);
    event PusherSet(address indexed account, bool allowed);

    error NotPusher();
    error BadAnswer();
    error BadTimestamp();
    error UnknownRound();

    constructor(uint8 decimals_, string memory description_, int256 initialAnswer, address owner_) {
        decimals = decimals_;
        description = description_;
        _initializeOwner(owner_);
        isPusher[owner_] = true;
        emit PusherSet(owner_, true);
        _push(initialAnswer, block.timestamp);
    }

    /// @notice Pushes a new answer stamped now. Pusher only.
    function pushPrice(int256 answer) external {
        if (!isPusher[msg.sender]) revert NotPusher();
        _push(answer, block.timestamp);
    }

    /// @notice Pushes a new answer with an explicit timestamp (previous updatedAt <= updatedAt <= now). Pusher only.
    function pushPriceAt(int256 answer, uint256 updatedAt) external {
        if (!isPusher[msg.sender]) revert NotPusher();
        if (updatedAt > block.timestamp || updatedAt < _rounds[latestRound].updatedAt) revert BadTimestamp();
        _push(answer, updatedAt);
    }

    /// @notice Allows or disallows a pusher. Owner only.
    function setPusher(address account, bool allowed) external onlyOwner {
        isPusher[account] = allowed;
        emit PusherSet(account, allowed);
    }

    /// @notice Latest round.
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return getRoundData(latestRound);
    }

    /// @notice A past round.
    function getRoundData(uint80 roundId) public view returns (uint80, int256, uint256, uint256, uint80) {
        Round memory r = _rounds[roundId];
        if (r.updatedAt == 0) revert UnknownRound();
        return (roundId, r.answer, r.updatedAt, r.updatedAt, roundId);
    }

    function _push(int256 answer, uint256 updatedAt) internal {
        if (answer <= 0) revert BadAnswer();
        if (updatedAt == 0) revert BadTimestamp();
        uint80 id = latestRound + 1;
        latestRound = id;
        _rounds[id] = Round(answer, updatedAt);
        emit PricePushed(id, answer, updatedAt);
    }
}
