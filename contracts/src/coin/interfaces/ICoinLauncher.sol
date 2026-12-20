// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoinConfig, LauncherState, SaleInfo, AccountInfo, LaunchTerms} from "../CoinTypes.sol";

/// @title ICoinLauncher
/// @notice One launch of the platform coin: a fixed-price lot sale in BNB, then `Portal.launchTaxTokenV2`.
///         Implements Flap's launcher description (`description()`) through its base contracts.
interface ICoinLauncher {
    event LotsBought(address indexed buyer, uint256 lots, uint256 paid, uint256 lotsSold);
    event Launched(address indexed coin, address indexed pool, address indexed vault, uint256 raise);
    event Claimed(address indexed buyer, address indexed to, uint256 lots, uint256 amount);
    event Refunded(address indexed buyer, uint256 amount);
    event SaleFailed(uint256 lotsSold);
    event SaleCancelled(address indexed by);
    event Rescued(address indexed asset, address indexed to, uint256 amount);

    error NotFactory();
    error NotAuthorized();
    error AlreadyInitialized();
    error WrongState(LauncherState state);
    error SaleEnded();
    error SaleNotEnded();
    error BadValue(uint256 sent, uint256 expected);
    error ZeroLots();
    error NoLotsLeft(uint256 asked, uint256 left);
    error WalletLimit(uint256 total, uint256 limit);
    error NotSoldOut();
    error GracePending();
    error LaunchWindowOver();
    error SoldOut();
    error NotFailable();
    error FloorNotMet(uint256 quoteUsd, uint256 requiredUsd);
    error TokenMismatch(address got, address expected);
    error VaultMismatch(address got, address expected);
    error PresaleBalanceMismatch(uint256 got, uint256 expected);
    error NothingToClaim();
    error NothingToRefund();
    error NotLaunching();
    error RescueOwed();
    error ZeroAddress();

    // ---- one-time setup ----
    /// @notice One-time setup by the factory. Sends exactly `SALT_LOCK_FEE()` and locks the salt from the launcher.
    /// @param creator_ The wallet that called `Portal.newLauncher`.
    /// @param c The validated configuration.
    function initialize(address creator_, CoinConfig calldata c) external payable;

    // ---- sale ----
    /// @notice Buys `n` lots; `msg.value` must be exactly `n x lotPrice`.
    function buyLots(uint32 n) external payable;

    /// @notice Buys one lot; exists because Flap's launcher UI actions take no arguments.
    function buyLot() external payable;

    /// @notice Anyone, once every lot is sold and the sale has not failed: creates the coin with the raise as pool quote.
    function launch() external;

    /// @notice Sends the caller's `lots x tokensPerLot` of the coin, once. Never paused.
    function claim() external;

    /// @notice As `claim()`, paid to `buyer`; lets a keeper finish distribution.
    /// @param buyer The lot holder.
    function claimFor(address buyer) external;

    /// @notice Returns the caller's BNB, once, when the sale is `Failed` or `Cancelled`. Never paused.
    function refund() external;

    /// @notice Anyone: marks the sale `Failed` after the deadline with lots unsold, or when it is sold out and
    ///         `launch()` has not run within `LAUNCH_GRACE` of the deadline.
    function fail() external;

    /// @notice Creator or Guardian, only while `Sale`.
    function cancel() external;

    /// @notice Guardian only: moves any asset out except BNB and coin owed to buyers.
    /// @param asset The token, or address(0) for BNB.
    /// @param to Recipient.
    /// @param amount Amount.
    function rescue(address asset, address to, uint256 amount) external;

    // ---- views ----
    /// @notice The launcher state.
    function state() external view returns (LauncherState);

    /// @notice Sale snapshot.
    function saleInfo() external view returns (SaleInfo memory);

    /// @notice Per-account snapshot.
    /// @param account The buyer.
    function accountInfo(address account) external view returns (AccountInfo memory);

    /// @notice The configuration the launcher was created with.
    function config() external view returns (CoinConfig memory);

    /// @notice The launcher factory that created this launcher.
    function factory() external view returns (address);

    /// @notice The wallet that created the launch.
    function creator() external view returns (address);

    /// @notice The coin address Flap's Portal will deploy (or deployed); known from creation.
    function expectedToken() external view returns (address);

    /// @notice The coin once launched, else zero.
    function coin() external view returns (address);

    /// @notice The vault once launched, else zero.
    function vault() external view returns (address);

    /// @notice Lots sold so far.
    function lotsSold() external view returns (uint256);

    /// @notice Coin per lot.
    function tokensPerLot() external view returns (uint256);

    /// @notice Coin sold in lots in total.
    function presaleTokens() external view returns (uint256);

    /// @notice Coin paired in the pool in total.
    function poolToken() external view returns (uint256);

    /// @notice Sale deadline (timestamp).
    function deadline() external view returns (uint256);

    /// @notice The terms the vault factory checks the launch against. Reverts `NotLaunching` unless the launcher is
    ///         inside `launch()`.
    function launchTerms() external view returns (LaunchTerms memory);
}
