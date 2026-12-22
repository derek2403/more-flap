// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {IMarketFactory} from "../periphery/interfaces/IMarketFactory.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {WAD} from "./MoreTypes.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";

/// @title StabilityPool
/// @notice Staked sUSD of one market (SPEC-CORE §4). Stakers earn funding, streamed sUSD rewards, streamed
///         bStock fees, streamed extra-token rewards, and bStock from sell-zone offsets, pro rata to their
///         compounded deposit. Product-sum accounting (no loop over depositors). Non-upgradeable clone.
contract StabilityPool is IStabilityPool, ReentrancyGuardTransient {
    using FixedPointMathLib for uint256;

    uint256 public constant P_PRECISION = 1e36;
    uint256 public constant SCALE_FACTOR = 1e9;
    uint256 public constant MIN_TOTAL = 1e18;
    uint256 public constant MAX_SCALE_SPAN = 4;
    uint256 public constant REWARD_PERIOD = 3 days;
    /// @inheritdoc IStabilityPool
    /// @dev Below this total the pool counts as having no stakers (review fix: fees #1). Each compounded deposit
    ///      is rounded down, so once all real stakers have left `totalDeposits` can keep "phantom" wei that no
    ///      account owns; rewards credited to it would be lost. Worst case: phantom grows by under 1 wei each
    ///      time an account settles after P changed (one floor in `_gains`), and by under 1 + t / 1e27 wei per
    ///      offset (P is at least 1e27 before every offset and the new P is floored once; t is the staked
    ///      total in wei). Both need one transaction each, so reaching 1e12 wei takes about 1e12 offsets or
    ///      settles below 1e9 sUSD staked (1e9 offsets even at 1e12 sUSD), far beyond any market's life. A real
    ///      stake below it is at most 1e-6 sUSD, so treating it as empty costs a staker nothing meaningful.
    ///      While real stakers exist the phantom wei still take their pro-rata share of each distribution, which
    ///      stays in the pool: at most phantom / DUST_DEPOSITS of it (a few parts in 1e12 near the threshold).
    uint256 public constant DUST_DEPOSITS = 1e12;

    /// @dev Asset ids for sums, streams and pending gains.
    uint8 internal constant REWARD = 0; // sUSD
    uint8 internal constant STOCK = 1; // bStock
    uint8 internal constant EXTRA = 2; // extra token

    struct Deposit {
        uint256 amount; // deposit at the last snapshot
        uint256 P; // snapshot of P
        uint128 scale; // snapshot of currentScale
        uint256[3] sumSnap; // snapshots of the sums at `scale` (reward, stock, extra)
        uint256[3] pending; // settled gains not yet claimed (reward, stock, extra)
    }

    struct Stream {
        uint256 rate; // WAD-scaled amount per second
        uint64 periodFinish;
        uint64 lastUpdate;
        uint256 remaining; // added but not yet released
        uint256 queued; // released while nobody was staked; re-streamed when deposits exist
    }

    struct Request {
        uint256 amount;
        uint256 readyAt;
    }

    /// @inheritdoc IStabilityPool
    address public pool;
    /// @notice The market sUSD.
    address public dollarToken;
    /// @notice The bStock.
    address public stock;
    /// @notice Fallback reward token (WBNB or the ERC-20 quote), or 0.
    address public extraToken;
    /// @notice The registry that initialized this StabilityPool.
    address public registry;
    bool internal _initialized;

    /// @inheritdoc IStabilityPool
    uint256 public totalDeposits;
    /// @notice Running product.
    uint256 public P;
    /// @notice Incremented each time P is rescaled by SCALE_FACTOR.
    uint128 public currentScale;

    mapping(uint8 asset => mapping(uint128 scale => uint256)) internal _sums;
    uint256[3] internal _errors;
    Stream[3] internal _streams;

    struct Campaign {
        address sponsor;
        uint256 budget;
        uint64 start;
        uint64 end;
        uint256 released;
    }
    Campaign public campaign;
    mapping(address => uint256) private _unused;
    mapping(address => Deposit) internal _deposits;
    /// @notice Pending delayed withdrawal per account (used only when spWithdrawDelay > 0).
    mapping(address => Request) public withdrawRequests;

    modifier onlyPool() {
        if (msg.sender != pool) revert NotPool();
        _;
    }

    constructor() {
        _initialized = true; // the implementation can never be initialized
    }

    /// @inheritdoc IStabilityPool
    /// @dev The clone is created and initialized by the registry in one transaction.
    function initialize(address pool_, address dollarToken_, address stock_, address extraToken_) external {
        if (_initialized) revert AlreadyInitialized();
        if (pool_ == address(0) || dollarToken_ == address(0) || stock_ == address(0)) revert ZeroAddress();
        _initialized = true;
        registry = msg.sender;
        pool = pool_;
        dollarToken = dollarToken_;
        stock = stock_;
        extraToken = extraToken_;
        P = P_PRECISION;
    }

    // =====================================================================
    // Deposits
    // =====================================================================

    /// @inheritdoc IStabilityPool
    function deposit(uint256 amount) external {
        _poolAccrue();
        _deposit(msg.sender, amount);
    }

    /// @inheritdoc IStabilityPool
    function depositFor(address account, uint256 amount) external {
        _poolAccrue();
        _deposit(account, amount);
    }

    /// @inheritdoc IStabilityPool
    /// @dev Not `nonReentrant`: called by the (itself reentrancy-guarded) pool, which has just accrued.
    function creditDeposit(address account, uint256 amount) external onlyPool {
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _release();
        _settle(account);
        _credit(msg.sender, account, amount);
    }

    /// @inheritdoc IStabilityPool
    function moveDeposit(address to, uint256 amount) external {
        _poolAccrue();
        _move(msg.sender, to, amount);
    }

    /// @inheritdoc IStabilityPool
    function requestWithdraw(uint256 amount) external {
        _poolAccrue();
        _request(msg.sender, amount);
    }

    /// @inheritdoc IStabilityPool
    /// @dev Review fix: lets the MarketVault queue a delayed withdrawal for its user, so `unstake` and the
    ///      vault's pair exit stay usable when the timelock sets a withdrawal delay.
    function requestWithdrawFor(address account, uint256 amount) external {
        _poolAccrue();
        if (!ILeveragePool(pool).isOperatorFor(msg.sender, account)) revert NotOperator();
        _request(account, amount);
    }

    /// @inheritdoc IStabilityPool
    function withdraw(uint256 amount, address to) external returns (uint256 withdrawn) {
        _poolAccrue();
        withdrawn = _withdraw(msg.sender, to, amount);
    }

    /// @inheritdoc IStabilityPool
    function withdrawFor(address account, uint256 amount) external returns (uint256 withdrawn) {
        _poolAccrue();
        if (!ILeveragePool(pool).isOperatorFor(msg.sender, account)) revert NotOperator();
        withdrawn = _withdraw(account, account, amount);
    }

    /// @inheritdoc IStabilityPool
    function claim(address to) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut) {
        _poolAccrue();
        return _claim(msg.sender, to);
    }

    /// @inheritdoc IStabilityPool
    function claimFor(address account) external returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut) {
        _poolAccrue();
        if (!ILeveragePool(pool).isOperatorFor(msg.sender, account)) revert NotOperator();
        return _claim(account, account);
    }

    // =====================================================================
    // Rewards and offsets
    // =====================================================================

    /// @inheritdoc IStabilityPool
    function addReward(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _pull(dollarToken, amount);
        _addStream(REWARD, amount);
    }

    /// @inheritdoc IStabilityPool
    function addExtraReward(uint256 amount) external nonReentrant {
        if (extraToken == address(0)) revert NoExtraToken();
        if (amount == 0) revert ZeroAmount();
        _pull(extraToken, amount);
        _addStream(EXTRA, amount);
    }

    /// @inheritdoc IStabilityPool
    /// @dev Funding is distributed at once, not streamed: the pool accrues it before every deposit change,
    ///      so each interval's funding already reaches only the stakers of that interval (BUILD-NOTES).
    ///      With no stakers above `DUST_DEPOSITS` it is queued and streamed to the next stakers.
    function notifyReward(uint256 amount) external onlyPool {
        if (amount == 0) return;
        _release();
        if (!_staked()) {
            _streams[REWARD].queued += amount;
        } else {
            _distribute(REWARD, amount);
        }
        emit RewardDistributed(REWARD, amount);
    }

    /// @inheritdoc IStabilityPool
    function notifyStockFee(uint256 amount) external onlyPool {
        if (amount == 0) return;
        _addStream(STOCK, amount);
    }

    /// @inheritdoc IStabilityPool
    function offset(uint256 debtToBurn, uint256 stockAdded) external onlyPool {
        _release();
        uint256 t = totalDeposits;
        if (t == 0) revert NoDeposits();
        uint256 avail = availableForOffset();
        if (debtToBurn == 0) revert ZeroAmount();
        if (debtToBurn > avail) revert OffsetTooLarge(debtToBurn, avail);
        // bStock gain per unit, recorded with the P that applied before the offset.
        _distribute(STOCK, stockAdded);
        uint256 newP = P.fullMulDiv(t - debtToBurn, t);
        uint128 scale = currentScale;
        // Bounded: newP >= P * MIN_TOTAL / t > 0, so at most a few rescales.
        while (newP < P_PRECISION / SCALE_FACTOR) {
            newP *= SCALE_FACTOR;
            ++scale;
        }
        P = newP;
        currentScale = scale;
        totalDeposits = t - debtToBurn;
        emit Offset(debtToBurn, stockAdded, newP, scale);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc IStabilityPool
    function availableForOffset() public view returns (uint256) {
        uint256 t = totalDeposits;
        return t > MIN_TOTAL ? t - MIN_TOTAL : 0;
    }

    /// @inheritdoc IStabilityPool
    function depositOf(address account) external view returns (uint256 compounded) {
        uint256[3] memory none;
        (compounded,) = _gains(_deposits[account], none);
    }

    /// @inheritdoc IStabilityPool
    function pendingOf(address account) external view returns (uint256 stock_, uint256 reward, uint256 extra) {
        uint256[3] memory add;
        uint256 t = totalDeposits;
        if (_staked()) {
            for (uint8 a; a < 3; ++a) {
                uint256 r = _releasable(_streams[a]);
                if (a == EXTRA) r += _campaignDue();
                if (r > 0) add[a] = (r * P + _errors[a]) / t;
            }
        }
        Deposit storage d = _deposits[account];
        (, uint256[3] memory g) = _gains(d, add);
        reward = d.pending[REWARD] + g[REWARD];
        stock_ = d.pending[STOCK] + g[STOCK];
        extra = d.pending[EXTRA] + g[EXTRA];
    }

    /// @notice Cumulative bStock gain per unit at `scale`.
    function stockSum(uint128 scale) external view returns (uint256) {
        return _sums[STOCK][scale];
    }

    /// @notice Cumulative sUSD reward per unit at `scale`.
    function rewardSum(uint128 scale) external view returns (uint256) {
        return _sums[REWARD][scale];
    }

    /// @notice Cumulative extra-token reward per unit at `scale`.
    function extraSum(uint128 scale) external view returns (uint256) {
        return _sums[EXTRA][scale];
    }

    /// @notice Stream state of `asset` (0 sUSD, 1 bStock fee, 2 extra token).
    function streamOf(uint8 asset) external view returns (Stream memory) {
        return _streams[asset];
    }

    /// @notice Raw deposit record of `account`.
    function depositInfo(address account) external view returns (Deposit memory) {
        return _deposits[account];
    }

    /// @notice Withdrawal delay currently set for this market's stock.
    function withdrawDelay() public view returns (uint256) {
        return IRiskConfig(ILeveragePool(pool).riskConfig()).config(stock).spWithdrawDelay;
    }

    // =====================================================================
    // Internals: account actions
    // =====================================================================

    /// @dev Accrues the pool's funding before any deposit change, so each interval's funding goes only
    ///      to those staked during it. Runs before this contract's reentrancy guard is taken.
    ///      Skipped when the pool already accrued in this block (funding for a zero interval is zero), which keeps
    ///      batched launcher settlement cheap (review fix: FT-24 `settleMany` gas).
    function _poolAccrue() internal {
        ILeveragePool p = ILeveragePool(pool);
        if (p.lastAccrual() < block.timestamp) p.accrue();
    }

    function _deposit(address account, uint256 amount) internal nonReentrant {
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _release();
        _settle(account);
        _pull(dollarToken, amount);
        _credit(msg.sender, account, amount);
    }

    function _credit(address payer, address account, uint256 amount) internal {
        Deposit storage d = _deposits[account];
        d.amount += amount;
        totalDeposits += amount;
        emit Deposited(payer, account, amount, d.amount);
    }

    function _move(address from, address to, uint256 amount) internal nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _release();
        _settle(from);
        _settle(to);
        Deposit storage f = _deposits[from];
        uint256 have = f.amount;
        uint256 m = amount < have ? amount : have;
        if (m == 0) revert ZeroAmount();
        uint256[3] memory part;
        for (uint256 a; a < 3; ++a) {
            // The same fraction of each pending gain; the last move takes all.
            part[a] = m == have ? f.pending[a] : f.pending[a].fullMulDiv(m, have);
            f.pending[a] -= part[a];
        }
        f.amount = have - m;
        Deposit storage t = _deposits[to];
        t.amount += m;
        for (uint256 a; a < 3; ++a) {
            t.pending[a] += part[a];
        }
        emit DepositMoved(from, to, m);
    }

    function _request(address account, uint256 amount) internal nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 readyAt = block.timestamp + withdrawDelay();
        withdrawRequests[account] = Request({amount: amount, readyAt: readyAt});
        emit WithdrawRequested(account, amount, readyAt);
    }

    function _withdraw(address account, address to, uint256 amount) internal nonReentrant returns (uint256 w) {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _release();
        _settle(account);
        Deposit storage d = _deposits[account];
        w = amount < d.amount ? amount : d.amount;
        if (w > totalDeposits) w = totalDeposits;
        // Optional delay; the pool's operator (the MarketVault's cushion) is never delayed.
        if (withdrawDelay() > 0 && account != ILeveragePool(pool).operator()) {
            Request storage r = withdrawRequests[account];
            if (r.amount == 0 || block.timestamp < r.readyAt) revert WithdrawNotReady(r.readyAt);
            if (w > r.amount) w = r.amount;
            r.amount -= w;
        }
        d.amount -= w;
        totalDeposits -= w;
        if (w > 0) SafeTransferLib.safeTransfer(dollarToken, to, w);
        emit Withdrawn(account, to, w, d.amount);
    }

    function _claim(address account, address to)
        internal
        nonReentrant
        returns (uint256 stockOut, uint256 rewardOut, uint256 extraOut)
    {
        if (to == address(0)) revert ZeroAddress();
        _release();
        _settle(account);
        Deposit storage d = _deposits[account];
        rewardOut = d.pending[REWARD];
        stockOut = d.pending[STOCK];
        extraOut = d.pending[EXTRA];
        d.pending[REWARD] = 0;
        d.pending[STOCK] = 0;
        d.pending[EXTRA] = 0;
        if (stockOut > 0) SafeTransferLib.safeTransfer(stock, to, stockOut);
        if (rewardOut > 0) SafeTransferLib.safeTransfer(dollarToken, to, rewardOut);
        if (extraOut > 0) SafeTransferLib.safeTransfer(extraToken, to, extraOut);
        emit Claimed(account, to, stockOut, rewardOut, extraOut);
    }

    /// @dev Pulls exactly `amount` of `token` from the caller (balance-delta check).
    function _pull(address token, uint256 amount) internal {
        uint256 before = SafeTransferLib.balanceOf(token, address(this));
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), amount);
        if (SafeTransferLib.balanceOf(token, address(this)) - before != amount) revert TransferAmountMismatch();
    }

    // =====================================================================
    // Internals: streams and product-sum maths (SPEC-CORE §4.4)
    // =====================================================================

    /// @inheritdoc IStabilityPool
    /// @dev A dedicated schedule keeps vault top-ups independent of the sponsor's end date.
    ///      Review fix (fees #2): a running campaign may be replaced by one that is at least as good for stakers
    ///      from now on: it ends no earlier and pays at least the old remaining rate (budget left / time left).
    ///      Stakers therefore receive at least the old schedule at every later instant. The old campaign is
    ///      released up to now first; its unvested remainder becomes refundable to the old sponsor.
    function startCampaign(uint256 amount, uint64 duration) external nonReentrant {
        if (amount < WAD || amount > type(uint128).max || duration < 1 days || duration > 90 days) {
            revert InvalidCampaign();
        }
        address sponsor = _campaignSponsor();
        _release();
        Campaign storage c = campaign;
        uint64 start = uint64(block.timestamp);
        uint64 end = start + duration;
        if (start < c.end) {
            // After `_release`, `released` is the vested amount; `left` > 0 because the old one has not ended.
            uint256 left = c.budget - c.released;
            if (end < c.end || amount * (c.end - start) < left * duration) revert InvalidCampaign();
            address old = c.sponsor;
            _unused[old] += left;
            emit CampaignReplaced(old, left);
        }
        campaign = Campaign(sponsor, amount, start, end, 0);
        _pull(extraToken, amount);
        emit CampaignStarted(sponsor, amount, start, end);
    }

    /// @dev The live creator of this market, when the caller is that creator or its factory; otherwise reverts
    ///      `InvalidCampaign`, also when the registry creator of the pool is not a MarketFactory (review fix C3).
    function _campaignSponsor() private view returns (address) {
        address coin = extraToken;
        if (coin == address(0)) revert InvalidCampaign();
        ILeveragePool market = ILeveragePool(pool);
        address factory = IMarketRegistry(market.registry()).marketAt(market.marketIndex()).creator;
        // `Market` is ten static words (320 bytes); `coin()` is one. Only the words used are read and compared as
        // raw words (word 0 `creator`, word 1 `state`), so junk return data reverts `InvalidCampaign` instead of
        // failing inside `abi.decode` with an empty revert (review: a creator returning 320 bytes of junk).
        bytes memory raw = _factoryView(factory, abi.encodeCall(IMarketFactory.marketInfo, (pool)), 320);
        uint256 creatorWord = _word(raw, 0);
        uint256 stateWord = _word(raw, 1);
        raw = _factoryView(factory, abi.encodeCall(IMarketFactory.coin, ()), 32);
        address sponsor = address(uint160(creatorWord));
        if (
            stateWord != uint256(IMarketFactory.State.Live) || creatorWord >> 160 != 0
                || (sponsor != msg.sender && factory != msg.sender) || _word(raw, 0) != uint256(uint160(coin))
        ) {
            revert InvalidCampaign();
        }
        return sponsor;
    }

    /// @dev The `i`-th 32-byte word of `raw` (the caller has checked the length).
    function _word(bytes memory raw, uint256 i) private pure returns (uint256 w) {
        assembly ("memory-safe") {
            w := mload(add(raw, shl(5, add(i, 1))))
        }
    }

    /// @dev Static call to the registry creator, reverting `InvalidCampaign` if it fails or returns under
    ///      `minLength` bytes (an account without code, or a contract that is not a MarketFactory).
    function _factoryView(address factory, bytes memory data, uint256 minLength)
        private
        view
        returns (bytes memory ret)
    {
        bool ok;
        (ok, ret) = factory.staticcall(data);
        if (!ok || ret.length < minLength) revert InvalidCampaign();
    }

    function _campaignDue() private view returns (uint256) {
        Campaign storage c = campaign;
        if (c.released == c.budget) return 0;
        uint256 vested =
            block.timestamp >= c.end ? c.budget : c.budget * (block.timestamp - c.start) / (c.end - c.start);
        return vested - c.released;
    }

    /// @inheritdoc IStabilityPool
    /// @dev Uses the same "no stakers" test as `_release` (`_staked`), so the view always matches the claim.
    function unusedCampaign(address sponsor) public view returns (uint256) {
        return _unused[sponsor] + (!_staked() && sponsor == campaign.sponsor ? _campaignDue() : 0);
    }

    /// @dev True when real stakers exist: `totalDeposits` at or above `DUST_DEPOSITS`, not just phantom wei.
    function _staked() private view returns (bool) {
        return totalDeposits >= DUST_DEPOSITS;
    }

    /// @inheritdoc IStabilityPool
    function claimUnusedCampaign() external nonReentrant {
        _release();
        uint256 amount = _unused[msg.sender];
        if (amount == 0) revert ZeroAmount();
        delete _unused[msg.sender];
        SafeTransferLib.safeTransfer(extraToken, msg.sender, amount);
        emit UnusedClaimed(msg.sender, amount);
    }

    /// @dev Releases every stream up to now. Runs before any settle, deposit change or offset.
    ///      With no stakers above `DUST_DEPOSITS` (review fix: fees #1), campaign time is refundable to the sponsor
    ///      and stream amounts are queued, instead of being credited to phantom wei that no account owns.
    function _release() internal {
        bool staked = _staked();
        uint256 due = _campaignDue();
        if (due != 0) {
            campaign.released += due;
            if (staked) _distribute(EXTRA, due);
            else _unused[campaign.sponsor] += due;
        }
        for (uint8 a; a < 3; ++a) {
            Stream storage st = _streams[a];
            if (st.lastUpdate < block.timestamp) {
                uint256 r = _releasable(st);
                st.remaining -= r;
                st.lastUpdate = uint64(block.timestamp);
                if (r > 0) {
                    if (staked) _distribute(a, r);
                    else st.queued += r;
                }
            }
            // Amounts released while nobody was staked are streamed again once deposits exist.
            if (staked && st.queued > 0) _restart(a, st, 0);
        }
    }

    /// @dev Amount a stream would release now.
    function _releasable(Stream storage st) internal view returns (uint256 r) {
        uint256 rem = st.remaining;
        if (rem == 0 || st.lastUpdate >= block.timestamp) return 0;
        if (block.timestamp >= st.periodFinish) return rem;
        r = (st.rate * (block.timestamp - st.lastUpdate)) / WAD;
        if (r > rem) r = rem;
    }

    /// @dev Adds `amount` to stream `a`. While a period is running, the finish moves to the amount-weighted
    ///      average of the current finish and `now + REWARD_PERIOD`, so a dust top-up barely moves it and cannot
    ///      keep restarting the stream (review fix); the new amount still streams over about REWARD_PERIOD.
    function _addStream(uint8 a, uint256 amount) internal {
        _release();
        Stream storage st = _streams[a];
        uint256 rem = st.remaining;
        uint256 finish = st.periodFinish;
        if (rem == 0 || finish <= block.timestamp || st.queued > 0) {
            _restart(a, st, amount);
            return;
        }
        uint256 total = rem + amount;
        uint256 left = (rem * (finish - block.timestamp) + amount * REWARD_PERIOD) / total;
        if (left == 0) left = 1;
        st.remaining = total;
        st.rate = total.fullMulDiv(WAD, left);
        st.periodFinish = uint64(block.timestamp + left);
        st.lastUpdate = uint64(block.timestamp);
        emit StreamAdded(a, msg.sender, amount, st.rate, st.periodFinish);
    }

    /// @dev Restarts a stream over REWARD_PERIOD with `amount` plus everything unreleased and queued.
    function _restart(uint8 a, Stream storage st, uint256 amount) internal {
        uint256 total = amount + st.remaining + st.queued;
        st.queued = 0;
        st.remaining = total;
        st.rate = total.fullMulDiv(WAD, REWARD_PERIOD);
        st.periodFinish = uint64(block.timestamp + REWARD_PERIOD);
        st.lastUpdate = uint64(block.timestamp);
        emit StreamAdded(a, msg.sender, amount, st.rate, st.periodFinish);
    }

    /// @dev Adds `r` of asset `a` to its per-unit sum at the current scale, carrying the remainder.
    function _distribute(uint8 a, uint256 r) internal {
        uint256 t = totalDeposits;
        uint256 num = r * P + _errors[a];
        uint256 delta = num / t;
        _errors[a] = num - delta * t;
        _sums[a][currentScale] += delta;
    }

    /// @dev Moves an account's unsettled gains into `pending` and snapshots it at the current P and scale.
    function _settle(address account) internal {
        Deposit storage d = _deposits[account];
        if (d.amount != 0) {
            uint256[3] memory none;
            (uint256 compounded, uint256[3] memory g) = _gains(d, none);
            for (uint256 a; a < 3; ++a) {
                d.pending[a] += g[a];
            }
            d.amount = compounded;
        }
        uint128 scale = currentScale;
        d.P = P;
        d.scale = scale;
        for (uint8 a; a < 3; ++a) {
            d.sumSnap[a] = _sums[a][scale];
        }
    }

    /// @dev Compounded deposit and unsettled gains of `d`; `add` is added to the current-scale sums (views).
    function _gains(Deposit storage d, uint256[3] memory add)
        internal
        view
        returns (uint256 compounded, uint256[3] memory g)
    {
        uint256 amount = d.amount;
        if (amount == 0) return (0, g);
        uint128 s0 = d.scale;
        uint256 dP = d.P;
        uint128 cur = currentScale;
        uint256 span = cur - s0;
        compounded = span > MAX_SCALE_SPAN ? 0 : amount.fullMulDiv(P, dP) / SCALE_FACTOR ** span;
        uint128 kMax = span > MAX_SCALE_SPAN ? s0 + uint128(MAX_SCALE_SPAN) : cur;
        for (uint8 a; a < 3; ++a) {
            uint256 gain;
            for (uint128 k = s0; k <= kMax; ++k) {
                uint256 sum = _sums[a][k] + (k == cur ? add[a] : 0) - (k == s0 ? d.sumSnap[a] : 0);
                gain += amount.fullMulDiv(sum, dP * SCALE_FACTOR ** (k - s0));
            }
            g[a] = gain;
        }
    }
}
