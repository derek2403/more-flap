// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Arguments of the Portal's graduation-floor views (docs/research/flap-pool-launch.md §3.1).
struct GraduationFloorParams {
    address quoteToken;
    uint256 quotePriceUsd;
    uint256 poolQuote;
    uint256 poolToken;
    uint256 totalSupply;
    address vaultFactory;
}

/// @notice Result of the Portal's graduation-floor views.
struct GraduationFloorResultV2 {
    bool meetsFloor;
    uint256 floorUsdWad;
    uint256 quoteUsdWad;
    uint16 multiplierBps;
    bool meetsCreateFloor;
    uint256 createFloorUsdWad;
}

/// @notice Launch allocation recorded by the Portal.
struct LaunchAllocationView {
    uint256 totalSupply;
    uint256 poolToken;
    uint256 poolQuote;
}

/// @title IPortalReads
/// @notice Portal views the example's `IPortal` omits; they exist on BNB Chain and BSC testnet (Portal v1.3.0).
interface IPortalReads {
    /// @notice Whether `(kind, quoteToken)` may be used and Flap's static USD price for it (WAD).
    function launchQuoteConfig(uint8 kind, address quoteToken)
        external
        view
        returns (bool enabled, uint256 quotePriceUsd);

    /// @notice Floors for a launch without a launcher (the vault factory's multiplier if enabled).
    function graduationFloorV2(GraduationFloorParams calldata p) external view returns (GraduationFloorResultV2 memory);

    /// @notice Floors for a launch by `launcher` (vault factory's multiplier, else the launcher factory's, else 1x).
    function graduationFloorV2ForLauncher(GraduationFloorParams calldata p, address launcher)
        external
        view
        returns (GraduationFloorResultV2 memory);

    /// @notice Who locked `salt`, for which launch kind, and whether it was used.
    function getSaltLock(bytes32 salt) external view returns (address locker, uint8 launchKind, bool isUsed);

    /// @notice Supply, pool token and pool quote recorded for `token`.
    function getLaunchAllocation(address token) external view returns (LaunchAllocationView memory);

    /// @notice Whether a launcher factory is enabled and its floor multiplier.
    function launcherFactoryMultiplier(address factory) external view returns (bool enabled, uint16 multiplierBps);

    /// @notice Whether a vault factory is enabled and its floor multiplier (checked on both chains, 2026-12-10).
    function vaultFactoryMultiplier(address factory) external view returns (bool enabled, uint16 multiplierBps);

    /// @notice Portal release, e.g. "v1.3.0".
    function version() external view returns (string memory);
}
