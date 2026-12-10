// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LaunchForkTestnetTest} from "./TestnetScenarios.fork.t.sol";

/// @notice The launch fork scenarios on BSC testnet (chain 97), FT-01 to FT-31 (the testnet-only ones are in
///         `TestnetScenarios.fork.t.sol`). RPC: `BSC_TESTNET_RPC_URL`, default the public node.
contract LaunchBSCTestForkTest is LaunchForkTestnetTest {
    function _usdQuote() internal pure override returns (address) {
        return 0x190C989D5665a0e404B444b53CAE9AbCfb600157; // testnet "USD", enabled at the Portal at $1
    }

    function _chain()
        internal
        pure
        override
        returns (string memory, string memory, uint256, address, address, address, address)
    {
        return (
            "BSC_TESTNET_RPC_URL",
            "https://bsc-testnet-rpc.publicnode.com",
            97,
            0x00004d58290854c5E9880F4b5B1993c6Ad8b0000, // Flap Guardian (no code on testnet)
            0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd, // WBNB
            0xc9D63ddCB9549578057EAB6A83a543DdFEE2b8c3, // PancakeSwap V2 router used by the tax token
            0x2514895c72f50D8bd4B4F9b1110F0D6bD2c97526 // Chainlink BNB/USD
        );
    }
}
