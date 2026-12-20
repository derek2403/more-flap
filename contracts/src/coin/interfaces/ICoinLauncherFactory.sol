// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoinConfig} from "../CoinTypes.sol";

/// @title ICoinLauncherFactory
/// @notice Flap launcher factory of the platform coin (spec version `lf-v1`). Immutable; launchers are beacon proxies
///         whose beacon only the Flap Guardian can upgrade. `newLauncher`, `launcherDataSchema`,
///         `factorySpecVersion` and `upgradeVaultImplementation` come from Flap's `ILauncherFactory`
///         (`upgradeLauncherImplementation` below is the Guardian-only upgrade of the beacon).
interface ICoinLauncherFactory {
    event LauncherCreated(
        address indexed launcher, address indexed creator, address indexed token, bytes32 salt, uint256 raise
    );
    event LauncherImplementationUpgraded(address indexed implementation);

    error NotCreator(address account);
    error LaunchActive(address launcher);
    error AlreadyLaunched(address coin);
    error InvalidData();
    error FactoryNotEnabled();
    error BadValue(uint256 sent, uint256 expected);
    error BadString();
    error BadSymbol();
    error BadSupply();
    error BadPoolBps();
    error BadPresaleBps();
    error BadLots();
    error BadLotPrice();
    error BadWalletLimit();
    error BadWindow();
    error BadTax();
    error BadRewardDuration();
    error BadSalt();
    error IndivisibleLots(uint256 presaleTokens, uint256 lotCount);
    error FloorNotMet(uint256 quoteUsd, uint256 requiredUsd);
    error ZeroAddress();
    error BadSetting();
    error NotLauncher(address account);

    /// @notice Guardian only: points the beacon at a new launcher implementation.
    /// @param newImplementation The implementation.
    function upgradeLauncherImplementation(address newImplementation) external;

    /// @notice The latest launcher, zero before the first `newLauncher`.
    function launcher() external view returns (address);

    /// @notice The coin once the launcher has launched it, else zero.
    function coin() external view returns (address);

    /// @notice The coin's vault once launched, else zero.
    function vault() external view returns (address);

    /// @notice True for every launcher this factory has deployed.
    /// @param account Address to test.
    function isLauncher(address account) external view returns (bool);

    /// @notice The coin address Flap's Portal deploys for `salt`.
    /// @param salt The salt.
    function predictTokenAddress(bytes32 salt) external view returns (address);

    /// @notice Whether `salt` yields a 0x7777 address, was never given to a launcher and is not locked at the Portal.
    /// @param salt The salt.
    function isSaltAvailable(bytes32 salt) external view returns (bool);

    /// @notice BNB the Portal's `newLauncher` must be sent: Flap's `SALT_LOCK_FEE()`.
    function creationFee() external view returns (uint256);

    /// @notice The BNB of pool quote the floor needs now for `c`, and whether `c.lotCount x c.lotPrice` passes it.
    /// @param c The configuration.
    /// @return requiredBnb Least raise that satisfies Flap's creation floor.
    /// @return passes True when the raise is at least `requiredBnb`.
    function floorFor(CoinConfig calldata c) external view returns (uint256 requiredBnb, bool passes);

    /// @notice The vault factory the launcher pairs with.
    function vaultFactory() external view returns (address);

    /// @notice The Treasury whose `feeRecipient()` is the launch's commission receiver.
    function treasury() external view returns (address);

    /// @notice The only address allowed to create the launch.
    function creator() external view returns (address);

    /// @notice The beacon of the launchers.
    function beacon() external view returns (address);

    /// @notice Flap's Portal.
    function hub() external view returns (address);

    /// @notice Flap's Guardian.
    function guardian() external view returns (address);
}
