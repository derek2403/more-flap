// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CoinVaultInit, RewardInfo, TaxInfo} from "../CoinTypes.sol";

/// @title ICoinVault
/// @notice The platform coin's vault: holds the reward reserve, streams it to sUSD stakers, and handles the coin's tax.
///         Also implements Flap's `IStrategy.initializeDistribution(token, amount, configData, salt)` (Portal only,
///         once, exact amount: sends `presaleTokens` to the launcher, keeps the rest as reserve) and
///         `description()` / `vaultUISchema()` through `DirectLaunchVaultBase`.
interface ICoinVault {
    event ReserveReceived(uint256 reserve, uint256 presaleSent);
    event Dripped(uint256 released, uint256 distributed, uint256 kept);
    event PeriodRestarted(uint256 end);
    event MarketFunded(address indexed pool, uint256 amount);
    event MarketSkipped(address indexed pool, uint256 share);
    event Funded(address indexed from, uint256 amount, uint256 rate, uint256 end);
    event MarketsSet(address[] pools, uint16[] weightsBps);
    event BuybackFunded(address indexed source, uint256 amount);
    /// @dev No longer raised: `fundBuyback` is open to any sender. Kept so clients can decode earlier implementations.
    error UnauthorizedDistributor();
    /// @notice BNB received through `fundBuyback` (converted market fees and any donation), excluding token tax.
    function marketBuybackBnb() external view returns (uint256);
    /// @notice Adds `msg.value` to the market buyback budget. Any sender; reverts on zero.
    function fundBuyback() external payable;
    function marketBudget() external view returns (uint256);
    function retired() external view returns (uint256);
    function buybackMarket(uint256 bnbIn, uint256 minCoinOut) external returns (uint256);

    event TaxBooked(uint256 amount);
    event Cycled(uint256 toMore, uint256 toBudget, uint256 parked);
    event MoreTransferFailed(uint256 amount);
    event BoughtBack(uint256 bnbIn, uint256 coinOut);
    event MoreBpsSet(uint16 bps);
    event MaxBuybackSet(uint256 wei_);
    event Rescued(address indexed asset, address indexed to, uint256 amount);

    error NotAuthorized();
    error AlreadyInitialized();
    error NotInitialized();
    error ZeroAddress();
    error ZeroAmount();
    error WrongToken(address got, address expected);
    error WrongReserveAmount(uint256 got, uint256 expected);
    error ReceivedLessThanSent();
    error BadWeights();
    error TooManyMarkets();
    error UnknownMarket(address pool);
    error WrongRewardToken(address pool);
    error BadBps();
    error BuybackTooLarge(uint256 bnbIn, uint256 limit);
    error BuybackCooldown(uint256 readyAt);
    error BuybackOutputLow(uint256 got, uint256 min);
    error RescueBooked();
    error RescueCoin();
    error DuplicateMarket(address pool);
    error SettledMarket(address pool);
    error NotFactory();
    error BadInit();
    error TransferAmountMismatch();

    // ---- setup ----
    /// @notice One-time setup by the vault factory, in the call that deploys the proxy.
    function initialize(CoinVaultInit calldata p) external;

    // ---- emission ----
    /// @notice Anyone: releases `rate x (now - lastDrip)` (never more than the reserve, and
    ///         at most `MAX_DRIP_PERIOD` of emission per call; the rest stays in the reserve and is spread over the time
    ///         left) and splits it over the listed
    ///         markets by weight through `StabilityPool.addExtraReward`. A market whose call fails or whose pool holds
    ///         no stake, or that was settled, is skipped; its share stays in the reserve.
    /// @return released Coin released from the clock.
    /// @return distributed Coin handed to markets.
    function drip() external returns (uint256 released, uint256 distributed);

    /// @notice Anyone: adds coin to the reserve. While the clock runs the rate becomes `reserve / time left`; after
    ///         it ended a new period of `REFILL_PERIOD` starts.
    /// @param amount Coin to pull from the caller.
    function fund(uint256 amount) external;

    /// @notice Timelock or Guardian: sets the markets that share the emission. Calls `drip()` first.
    /// @param pools Registry markets whose StabilityPool pays the coin as extra reward; at most `MAX_MARKETS`.
    /// @param weightsBps Weights summing to 10,000 (or both lists empty).
    function setMarkets(address[] calldata pools, uint16[] calldata weightsBps) external;

    // ---- tax ----
    /// @notice Books BNB that arrived since the last booking.
    function sync() external;

    /// @notice Anyone: books new BNB, sends `moreBps` of it to `Treasury.feeRecipient()` (parking it if the transfer
    ///         fails, to retry on the next call) and adds the rest to the buyback budget.
    function cycle() external;

    /// @notice Pauser or Guardian: buys the coin on PancakeSwap V2 with `bnbIn` of the budget and adds it to the reserve.
    /// @param bnbIn BNB to spend; at most the budget and `maxBuybackWei`.
    /// @param minCoinOut Least coin that must arrive.
    /// @return coinOut Coin that arrived.
    function buyback(uint256 bnbIn, uint256 minCoinOut) external returns (uint256 coinOut);

    /// @notice Timelock: sets the share of tax sent to MORE (at most `MAX_MORE_BPS`).
    /// @param bps Share in basis points.
    function setMoreBps(uint16 bps) external;

    /// @notice Timelock: sets the most BNB one buyback may spend.
    /// @param wei_ Amount in wei.
    function setMaxBuybackWei(uint256 wei_) external;

    /// @notice Guardian only: rescues tokens other than the coin, and BNB above the booked balance.
    /// @param asset Token, or address(0) for BNB.
    /// @param to Recipient.
    /// @param amount Amount.
    function rescue(address asset, address to, uint256 amount) external;

    // ---- views ----
    /// @notice The coin.
    function token() external view returns (address);

    /// @notice The launcher that created the coin.
    function launcher() external view returns (address);

    /// @notice Coin sent to the launcher for lot buyers.
    function presaleTokens() external view returns (uint256);

    /// @notice Emission snapshot.
    function rewardInfo() external view returns (RewardInfo memory);

    /// @notice Tax snapshot.
    function taxInfo() external view returns (TaxInfo memory);

    /// @notice Static emission snapshot (the fields of `rewardInfo()` without the lists), for UI schemas.
    function rewardSummary()
        external
        view
        returns (
            uint256 reserve_,
            uint256 rate,
            uint256 start,
            uint256 end,
            uint256 lastDrip_,
            uint256 releasable,
            uint256 marketCount
        );

    /// @notice Release version, bumped per upgrade.
    function version() external view returns (string memory);
}
