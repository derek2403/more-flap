// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IMoreGateway
/// @notice Stateless operator of every v2 market and the one approval spender the Mini App uses. Every function is
///         `nonReentrant`, acts only for `msg.sender`, reverts `UnknownMarket` unless the registry lists `pool`, and
///         ends with zero stock, sUSD and xSTOCK in the gateway (dust goes to the caller). A user who called
///         `setOperatorBlocked(true)` uses the pool and StabilityPool directly.
interface IMoreGateway {
    error UnknownMarket(address pool);
    error ZeroAmount();
    error ZeroAddress();
    error TransferAmountMismatch();

    /// @notice Pulls stock from the caller and mints xSTOCK to the caller.
    /// @param pool The market's pool.
    /// @param stockIn Stock to spend.
    /// @param minXOut Least xSTOCK to receive.
    /// @return xOut xSTOCK minted.
    function depositLeverage(address pool, uint256 stockIn, uint256 minXOut) external returns (uint256 xOut);

    /// @notice Pulls stock, mints sUSD and stakes it for the caller in the market's StabilityPool.
    /// @param pool The market's pool.
    /// @param stockIn Stock to spend.
    /// @param minSOut Least sUSD to receive.
    /// @return sOut sUSD minted and staked.
    function depositDollar(address pool, uint256 stockIn, uint256 minSOut) external returns (uint256 sOut);

    /// @notice Pulls xSTOCK from the caller, redeems it and pays the caller in stock.
    /// @param pool The market's pool.
    /// @param xIn xSTOCK to redeem.
    /// @param minStockOut Least stock to receive.
    /// @return stockOut Stock paid.
    function redeemLeverage(address pool, uint256 xIn, uint256 minStockOut) external returns (uint256 stockOut);

    /// @notice Withdraws stake as operator; the sUSD goes to the caller's wallet.
    /// @param pool The market's pool.
    /// @param amount sUSD to withdraw.
    /// @return withdrawn sUSD withdrawn.
    function unstake(address pool, uint256 amount) external returns (uint256 withdrawn);

    /// @notice Queues a delayed withdrawal of `amount` of the caller's stake (`StabilityPool.requestWithdrawFor`). Needed
    ///         before `unstake`, `unstakeAndRedeem` or a stake-funded `pairExit` while the timelock has set a withdrawal
    ///         delay; each of them then works once the delay has passed, up to the requested amount.
    /// @param pool The market's pool.
    /// @param amount sUSD of stake to queue.
    function requestUnstake(address pool, uint256 amount) external;

    /// @notice Moves sUSD from the caller's wallet into the caller's stake (`StabilityPool.depositFor`; the gateway pays
    ///         the sUSD it pulled from the caller, so no operator right is needed).
    /// @param pool The market's pool.
    /// @param amount sUSD to stake.
    function stake(address pool, uint256 amount) external;

    /// @notice Withdraws stake then redeems it, paying the caller.
    /// @param pool The market's pool.
    /// @param amount sUSD to withdraw and redeem.
    /// @param minStockOut Least stock to receive.
    /// @param minReserveOut Least reserve asset to receive.
    /// @return stockOut Stock paid.
    /// @return reserveOut Reserve asset paid.
    function unstakeAndRedeem(address pool, uint256 amount, uint256 minStockOut, uint256 minReserveOut)
        external
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice Redeems sUSD in the caller's wallet, paying the caller.
    /// @param pool The market's pool.
    /// @param sIn sUSD to redeem.
    /// @param minStockOut Least stock to receive.
    /// @param minReserveOut Least reserve asset to receive.
    /// @return stockOut Stock paid.
    /// @return reserveOut Reserve asset paid.
    function redeemDollar(address pool, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        external
        returns (uint256 stockOut, uint256 reserveOut);

    /// @notice Claims sUSD rewards, stock gains and extra reward (the platform coin) for the caller.
    /// @param pool The market's pool.
    /// @return stockOut Stock gains paid.
    /// @return rewardOut sUSD rewards paid.
    /// @return extraOut Platform coin paid.
    function claim(address pool) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut);

    /// @notice Redeems xSTOCK with the matching sUSD (the caller's stake first, then wallet); needs no price.
    /// @param pool The market's pool.
    /// @param xIn xSTOCK to redeem.
    /// @param minStockOut Least stock to receive.
    /// @param minReserveOut Least reserve asset to receive.
    /// @return sBurned sUSD burned.
    /// @return stockOut Stock paid.
    /// @return reserveOut Reserve asset paid.
    function pairExit(address pool, uint256 xIn, uint256 minStockOut, uint256 minReserveOut)
        external
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut);

    /// @notice The market registry.
    function registry() external view returns (address);

    /// @notice The stock token of a market. Read-only pass-through that lets a UI resolve one fixed address for a pool.
    /// @param pool The market's pool; reverts `UnknownMarket` unless the registry lists it.
    function stockOf(address pool) external view returns (address);

    /// @notice The xSTOCK token of a market. Read-only pass-through for UI resolvers.
    /// @param pool The market's pool; reverts `UnknownMarket` unless the registry lists it.
    function leverageTokenOf(address pool) external view returns (address);

    /// @notice The sUSD token of a market. Read-only pass-through for UI resolvers.
    /// @param pool The market's pool; reverts `UnknownMarket` unless the registry lists it.
    function dollarTokenOf(address pool) external view returns (address);

    /// @notice Number of stocks ever added to RiskConfig (listed or not). Read-only pass-through for UI lists.
    function stockCount() external view returns (uint256);

    /// @notice The `i`-th stock added to RiskConfig. Read-only pass-through that lets a UI resolve one fixed address
    ///         for a stock that has no market yet (the stock to approve to the MarketFactory when opening one).
    /// @param i Index below `stockCount()`.
    function stockAt(uint256 i) external view returns (address);

    /// @notice Whether RiskConfig lists `stock` for new markets. Read-only pass-through.
    function stockListed(address stock) external view returns (bool);
}
