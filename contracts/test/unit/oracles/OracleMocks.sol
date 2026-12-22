// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPythLike} from "../../../src/oracles/PythFeedAdapter.sol";

/// @dev An honest feed that needs about 100,000 gas for each answer, like a proxy over a costly aggregator.
contract HeavyFeed {
    int256 public answer;

    constructor(int256 answer_) {
        answer = answer_;
    }

    function set(int256 answer_) external {
        answer = answer_;
    }

    function decimals() external pure returns (uint8) {
        return 8;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        // Underflows (and fails) when called with less than 100,000 gas.
        uint256 stop = gasleft() - 100_000;
        while (gasleft() > stop) {}
        return (1, answer, block.timestamp, block.timestamp, 1);
    }
}

/// @dev A feed that answers correctly in its first 160 bytes and then pads the answer to `SIZE` bytes.
contract HugeReturnFeed {
    uint256 internal constant SIZE = 280_000;

    function decimals() external pure returns (uint8) {
        return 8;
    }

    fallback() external {
        assembly {
            mstore(0x00, 1)
            mstore(0x20, 10000000000) // 100e8
            mstore(0x40, timestamp())
            mstore(0x60, timestamp())
            mstore(0x80, 1)
            return(0x00, SIZE)
        }
    }
}

/// @dev A feed whose decimals can change (a proxy upgrade) or start to revert.
contract DecimalsFeed {
    uint8 public dec = 8;
    bool public broken;

    function setDecimals(uint8 d) external {
        dec = d;
    }

    function breakDecimals() external {
        broken = true;
    }

    function decimals() external view returns (uint8) {
        require(!broken, "no decimals");
        return dec;
    }

    /// @dev Always $100, in the current decimals.
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, int256(100 * 10 ** uint256(dec)), block.timestamp, block.timestamp, 1);
    }
}

/// @dev Stands in for Pyth with its real storage rule: a signed update is stored only when its publish time is
///      newer than the stored one. Update data is `abi.encode(price, conf, expo, publishTime)`, standing in for a
///      signed message.
contract MonotonicPyth {
    IPythLike.Price internal _p;
    uint256 public fee = 1;

    function getPriceUnsafe(bytes32) external view returns (IPythLike.Price memory) {
        return _p;
    }

    function getUpdateFee(bytes[] calldata data) external view returns (uint256) {
        return fee * data.length;
    }

    function updatePriceFeeds(bytes[] calldata data) external payable {
        require(msg.value == fee * data.length, "fee");
        for (uint256 i; i < data.length; ++i) {
            (int64 price, uint64 conf, int32 expo, uint256 t) = abi.decode(data[i], (int64, uint64, int32, uint256));
            if (t > _p.publishTime) _p = IPythLike.Price(price, conf, expo, t);
        }
    }
}

/// @dev Calls the Pyth adapter's `update` and refuses any BNB sent back.
contract NoRefundCaller {
    function call(address adapter, bytes[] calldata data) external payable {
        (bool ok, bytes memory ret) = adapter.call{value: msg.value}(abi.encodeWithSignature("update(bytes[])", data));
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
    }
}

/// @dev Reads a feed the way OracleLib does: all gas forwarded, a failure is "no price". Reports the gas left
///      after the read.
contract TryReadProbe {
    function probe(address feed) external view returns (bool ok, uint256 left) {
        (ok,) = feed.staticcall(abi.encodeWithSignature("latestRoundData()"));
        left = gasleft();
    }
}
