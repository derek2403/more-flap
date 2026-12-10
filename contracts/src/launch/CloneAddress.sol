// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title CloneAddress
/// @notice CREATE2 address of an EIP-1167 minimal proxy, which is how Flap's Portal deploys each market token
///         (OpenZeppelin `Clones.cloneDeterministic(tokenImpl, salt)`). Solady's `LibClone.clone` uses a different
///         proxy bytecode, so its prediction does not match the Portal's.
library CloneAddress {
    /// @notice keccak256 of the EIP-1167 creation code for `impl`.
    /// @param impl Implementation.
    /// @return The init code hash.
    function initCodeHash(address impl) internal pure returns (bytes32) {
        return keccak256(
            abi.encodePacked(hex"3d602d80600a3d3981f3363d3d373d3d3d363d73", impl, hex"5af43d82803e903d91602b57fd5bf3")
        );
    }

    /// @notice Address `deployer` gets for an EIP-1167 clone of `impl` with `salt`.
    /// @param impl Implementation.
    /// @param salt CREATE2 salt.
    /// @param deployer The deploying contract (the Portal).
    /// @return The predicted address.
    function predict(address impl, bytes32 salt, address deployer) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), deployer, salt, initCodeHash(impl))))));
    }
}
