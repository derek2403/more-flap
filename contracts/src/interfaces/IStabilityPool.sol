// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Per-market StabilityPool (SPEC-CORE §4).
interface IStabilityPool {
    event CampaignStarted(address indexed sponsor, uint256 budget, uint64 start, uint64 end);
    event UnusedClaimed(address indexed sponsor, uint256 amount);
    error InvalidCampaign();
    function startCampaign(uint256 amount, uint64 duration) external;
    function campaign()
        external
        view
        returns (address sponsor, uint256 budget, uint64 start, uint64 end, uint256 released);
    function unusedCampaign(address sponsor) external view returns (uint256);
    function claimUnusedCampaign() external;
    event Deposited(address indexed payer, address indexed account, uint256 amount, uint256 newDeposit);
    event Withdrawn(address indexed account, address indexed to, uint256 amount, uint256 newDeposit);
    event Claimed(address indexed account, address indexed to, uint256 stock, uint256 reward, uint256 extra);
    event StreamAdded(uint8 indexed asset, address indexed from, uint256 amount, uint256 rate, uint256 periodFinish);
    event RewardDistributed(uint8 indexed asset, uint256 amount);
    event Offset(uint256 debtBurned, uint256 stockAdded, uint256 newP, uint128 scale);
    event DepositMoved(address indexed from, address indexed to, uint256 amount);
    event WithdrawRequested(address indexed account, uint256 amount, uint256 readyAt);

    error NotRegistry();
    error NotPool();
    error NotOperator();
    error ZeroAmount();
    error ZeroAddress();
    error NoDeposits();
    error OffsetTooLarge(uint256 requested, uint256 available);
    error AlreadyInitialized();
    error NoExtraToken();
    error WithdrawNotReady(uint256 readyAt);
    error TransferAmountMismatch();

    /// @notice One-time setup by the registry.
    function initialize(address pool_, address dollarToken_, address stock_, address extraToken_) external;

    /// @notice Stakes `amount` sUSD of the caller.
    function deposit(uint256 amount) external;

    /// @notice Stakes `amount` sUSD pulled from the caller for `account`.
    function depositFor(address account, uint256 amount) external;

    /// @notice Credits `amount` sUSD the pool already minted to this contract. Pool only.
    function creditDeposit(address account, uint256 amount) external;

    /// @notice Moves part of the caller's position (and the same fraction of its pending gains) to `to`.
    function moveDeposit(address to, uint256 amount) external;

    /// @notice Requests a delayed withdrawal (used only when the withdrawal delay is non-zero).
    function requestWithdraw(uint256 amount) external;

    /// @notice Operator version of `requestWithdraw` for `account` (the pool's operator, e.g. the MarketVault).
    function requestWithdrawFor(address account, uint256 amount) external;

    /// @notice Withdraws up to `amount` of the caller's deposit to `to`.
    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn);

    /// @notice Withdraws for `account` and pays `account`. Pool operator only.
    function withdrawFor(address account, uint256 amount) external returns (uint256 withdrawn);

    /// @notice Pays the caller's pending gains to `to`.
    function claim(address to) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut);

    /// @notice Pays `account`'s pending gains to `account`. Pool operator only.
    function claimFor(address account) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut);

    /// @notice Adds a streamed sUSD reward pulled from the caller.
    function addReward(uint256 amount) external;

    /// @notice Adds a streamed extra-token reward pulled from the caller.
    function addExtraReward(uint256 amount) external;

    /// @notice Distributes funding the pool minted to this contract. Pool only.
    function notifyReward(uint256 amount) external;

    /// @notice Streams a bStock fee the pool sent to this contract. Pool only.
    function notifyStockFee(uint256 amount) external;

    /// @notice Burns-to-be `debtToBurn` of staked sUSD against `stockAdded` bStock received. Pool only.
    function offset(uint256 debtToBurn, uint256 stockAdded) external;

    /// @notice Compounded deposit of `account`.
    function depositOf(address account) external view returns (uint256);

    /// @notice Settled plus unsettled gains of `account`, including released stream amounts.
    function pendingOf(address account) external view returns (uint256 stock, uint256 reward, uint256 extra);

    /// @notice sUSD that an offset may burn now.
    function availableForOffset() external view returns (uint256);

    /// @notice Sum of compounded deposits.
    function totalDeposits() external view returns (uint256);

    /// @notice The market's LeveragePool.
    function pool() external view returns (address);
}
