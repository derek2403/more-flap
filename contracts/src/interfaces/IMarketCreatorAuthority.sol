// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice A contract that tells the registry which accounts may create markets (SPEC-CORE §6.4).
interface IMarketCreatorAuthority {
    /// @notice True when `account` may call `MarketRegistry.createMarket`.
    function isMarketCreator(address account) external view returns (bool);
}
