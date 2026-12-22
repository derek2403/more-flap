// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FounderVesting} from "./FounderVesting.sol";
import {Initializable} from "solady/utils/Initializable.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {DirectLaunchVaultBase} from "../flap/DirectLaunchVaultBase.sol";
import {IStrategy} from "../flap/IStrategy.sol";
import {VaultUISchema} from "../flap/IVaultSchemas.sol";

import {BPS} from "../core/MoreTypes.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";

import {
    CoinVaultInit,
    RewardInfo,
    TaxInfo,
    REFILL_PERIOD,
    BUYBACK_COOLDOWN,
    MAX_MARKETS,
    MAX_MORE_BPS,
    MAX_DRIP_PERIOD,
    MIN_REWARD_DURATION,
    MAX_REWARD_DURATION
} from "./CoinTypes.sol";
import {CoinVaultInfo, VaultDisclosure} from "./CoinVaultInfo.sol";
import {CoinVaultSchema} from "./CoinVaultSchema.sol";
import {IFlapTaxToken} from "./interfaces/IFlapTaxToken.sol";
import {ITaxProcessor} from "./interfaces/ITaxProcessor.sol";
import {IMoreAuthView} from "./interfaces/IMoreAuthView.sol";
import {IPancakeV2Buyback} from "./interfaces/IPancakeV2Buyback.sol";
import {ICoinVault} from "./interfaces/ICoinVault.sol";

/// @title CoinVault
/// @notice The platform coin's vault (SPEC-V2 §4.5), one, behind a beacon only the Flap Guardian can upgrade. It holds
///         the reward reserve and streams it to the sUSD stakers of the listed MORE markets, books the coin's BNB
///         tax by balance change, pays MORE its share and buys the coin back into the reserve.
/// @dev Emission accounting. `reserve` is the only coin that is ever paid out; everything that enters it is counted in
///         `totalIn` and everything handed to a StabilityPool in `totalDistributed`, so at all times
///         `totalDistributed + reserve == totalIn`. A drip releases the fraction `(now - lastDrip) / (end - lastDrip)`
///         of the reserve, with the elapsed time capped at `MAX_DRIP_PERIOD` (all of it once that covers the time left). While no skipped share exists this equals
///         `rate x elapsed` with `rate = reserve / time left`, the rate SPEC-V2 names; a skipped share stays in the
///         reserve and is spread over the time left. Funding settles the stream first, so new coin never pays for
///         time that has already passed.
contract CoinVault is DirectLaunchVaultBase, IStrategy, Initializable, ReentrancyGuardTransient, ICoinVault {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    /// @notice Default share of tax sent to MORE.
    uint16 public constant DEFAULT_MORE_BPS = 5000;
    /// @notice Default most BNB one buyback may spend.
    uint256 public constant DEFAULT_MAX_BUYBACK = 1 ether;
    /// @notice Gas given to the transfer of MORE's share; a recipient that needs more is parked and retried.
    uint256 public constant FEE_TRANSFER_GAS = 100_000;
    /// @dev `StabilityPool.DUST_DEPOSITS`: below this staked total a StabilityPool counts as having no stakers.
    uint256 internal constant DUST_DEPOSITS = 1e12;

    /// @dev A listed market with its StabilityPool resolved at listing time.
    struct Market {
        address pool;
        address stabilityPool;
        uint16 weightBps;
    }

    /// @notice The registry of MORE markets.
    address public immutable registry;
    /// @notice MORE Treasury: fee recipient, and the governance roles (timelock, pauser).
    address public immutable treasury;
    /// @notice PancakeSwap V2 router the buyback uses.
    address public immutable router;

    CoinVaultInit internal _v;
    /// @notice The CoinVaultFactory that created this vault.
    address public factory;
    /// @notice True once `initializeDistribution` has run.
    bool public distributionInitialized;

    // ---- emission ----
    /// @notice Coin held for emission.
    uint256 public reserve;
    /// @notice Every coin that ever entered the reserve (initial, funded, bought back).
    uint256 public totalIn;
    /// @notice Every coin ever handed to a StabilityPool.
    uint256 public totalDistributed;
    /// @notice Start of the clock, zero until the first non-empty `setMarkets`.
    uint256 public rewardStart;
    /// @notice End of the current emission period.
    uint256 public rewardEnd;
    /// @notice Last time the stream was settled.
    uint256 public lastDrip;
    Market[] internal _markets;

    // ---- tax ----
    /// @notice Share of tax sent to MORE, bps.
    uint16 public moreBps;
    /// @notice Most BNB one buyback may spend.
    uint256 public maxBuybackWei;
    uint256 internal _bnbReceived;
    uint256 internal _unsplit;
    uint256 internal _parked;
    uint256 internal _buybackBudget;
    uint256 internal _sentToMore;
    uint256 internal _bnbSpent;
    uint256 internal _coinBought;
    uint256 internal _lastBuyback;
    uint256 public marketBuybackBnb;
    uint256 public marketBudget;
    uint256 public retired;
    address public constant DEAD = address(0xdead);
    address public immutable founderA;
    address public immutable founderB;
    FounderVesting public vesting;
    event VestingFunded(address indexed vesting, address indexed first, address indexed second, uint256 each);
    event MarketBuyback(uint256 bnbSpent, uint256 retiredAmount);
    error InvalidAllocation();

    /// @notice Adds BNB to the market buyback budget, which only `buybackMarket` spends (coin sent to 0xdead). Open
    ///         to any sender: the active RevenueDistributor, a retired one converting its pending stock, or a donor.
    ///         Market revenue has already been split, so this BNB is never booked or split as tax.
    function fundBuyback() external payable nonReentrant {
        if (msg.value == 0) revert ZeroAmount();
        marketBuybackBnb += msg.value;
        marketBudget += msg.value;
        emit BuybackFunded(msg.sender, msg.value);
    }

    constructor(address registry_, address treasury_, address router_, address first, address second) {
        if (first == address(0) || second == address(0) || first == DEAD || second == DEAD) revert InvalidAllocation();
        founderA = first;
        founderB = second;
        if (registry_ == address(0) || treasury_ == address(0) || router_ == address(0)) revert ZeroAddress();
        registry = registry_;
        treasury = treasury_;
        router = router_;
        _disableInitializers();
    }

    /// @inheritdoc ICoinVault
    /// @dev By the vault factory inside `newVault`, once.
    function initialize(CoinVaultInit calldata p) external initializer {
        if (p.token == address(0) || p.launcher == address(0)) revert ZeroAddress();
        if (p.reserveTokens == 0 || p.rewardDuration < MIN_REWARD_DURATION || p.rewardDuration > MAX_REWARD_DURATION) {
            revert BadInit();
        }
        factory = msg.sender;
        _v = p;
        moreBps = DEFAULT_MORE_BPS;
        maxBuybackWei = DEFAULT_MAX_BUYBACK;
    }

    // =====================================================================
    // Flap entry points
    // =====================================================================

    /// @inheritdoc IStrategy
    /// @dev Hub only, once, inside the launch: pulls exactly the reserve plus the presale tokens, sends the presale
    ///      tokens to the launcher, funds both vesting grants and keeps the net staking reserve.
    function initializeDistribution(address token_, uint256 amount, bytes calldata, bytes32)
        external
        onlyHub
        nonReentrant
    {
        CoinVaultInit memory v = _v;
        if (v.token == address(0)) revert NotInitialized();
        if (token_ != v.token) revert WrongToken(token_, v.token);
        uint256 expected = v.presaleTokens + v.reserveTokens;
        if (amount != expected) revert WrongReserveAmount(amount, expected);
        if (distributionInitialized) revert AlreadyInitialized();
        distributionInitialized = true;
        _pull(token_, msg.sender, amount);
        token_.safeTransfer(v.launcher, v.presaleTokens);
        // The launcher enforces equal pool and presale amounts. The Portal may still be seeding liquidity.
        uint256 each = (amount + v.presaleTokens) / 20;
        if (each == 0 || v.reserveTokens <= 2 * each) revert InvalidAllocation();
        vesting = new FounderVesting(token_, founderA, founderB, each);
        uint256 before = token_.balanceOf(address(vesting));
        token_.safeTransfer(address(vesting), 2 * each);
        if (token_.balanceOf(address(vesting)) - before != 2 * each) revert InvalidAllocation();
        emit VestingFunded(address(vesting), founderA, founderB, each);
        reserve = v.reserveTokens - 2 * each;
        totalIn = reserve;
        emit ReserveReceived(reserve, v.presaleTokens);
        emit FlapDistributionInitialized(token_, amount);
    }

    /// @notice Accepts BNB (tax, dispatch). Does no work and never reverts; `sync()` and `cycle()` book it.
    receive() external payable {}

    /// @inheritdoc DirectLaunchVaultBase
    function description() public view override returns (string memory) {
        uint256 end = rewardEnd;
        uint256 left = rewardStart == 0 ? _v.rewardDuration : (end > lastDrip ? end - lastDrip : 0);
        VaultDisclosure memory d;
        d.token = _v.token;
        d.feeRecipient = ITreasury(treasury).feeRecipient();
        d.reserve = reserve;
        d.ratePerSecond = left == 0 ? 0 : reserve / left;
        d.rewardStart = rewardStart;
        d.rewardEnd = end;
        d.marketCount = _markets.length;
        d.moreBps = moreBps;
        d.maxBuybackWei = maxBuybackWei;
        d.bnbReceived = _bnbReceived;
        d.sentToMore = _sentToMore;
        d.parked = _parked;
        d.buybackBudget = _buybackBudget;
        d.bnbSpent = _bnbSpent;
        d.coinBought = _coinBought;
        d.totalDistributed = totalDistributed;
        d.founderA = founderA;
        d.founderB = founderB;
        d.vesting = address(vesting);
        return CoinVaultInfo.description(d);
    }

    /// @inheritdoc DirectLaunchVaultBase
    function vaultUISchema() public pure override returns (VaultUISchema memory) {
        return CoinVaultSchema.schema();
    }

    /// @notice Vault spec revision.
    function vaultSpecVersion() public pure returns (string memory) {
        return "pl-v1";
    }

    /// @inheritdoc ICoinVault
    function version() public pure returns (string memory) {
        return "1.0.0";
    }

    // =====================================================================
    // Emission
    // =====================================================================

    /// @inheritdoc ICoinVault
    function drip() external nonReentrant returns (uint256 released, uint256 distributed) {
        return _drip();
    }

    /// @inheritdoc ICoinVault
    function fund(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (!distributionInitialized) revert NotInitialized();
        _pull(_v.token, msg.sender, amount);
        _addToReserve(amount);
        (uint256 rate, uint256 end) = _rateAndEnd();
        emit Funded(msg.sender, amount, rate, end);
    }

    /// @inheritdoc ICoinVault
    function setMarkets(address[] calldata pools, uint16[] calldata weightsBps) external nonReentrant {
        _onlyTimelockOrGuardian();
        uint256 n = pools.length;
        if (n != weightsBps.length) revert BadWeights();
        if (n > MAX_MARKETS) revert TooManyMarkets();
        _drip();
        delete _markets;
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            address pool = pools[i];
            for (uint256 j; j < i; ++j) {
                if (pools[j] == pool) revert DuplicateMarket(pool);
            }
            address sp = IMarketRegistry(registry).stabilityPoolOf(pool);
            if (sp == address(0) || IMarketRegistry(registry).poolOf(pool) != pool) revert UnknownMarket(pool);
            if (_isSettled(pool)) revert SettledMarket(pool);
            if (_extraTokenOf(sp) != _v.token) revert WrongRewardToken(pool);
            if (weightsBps[i] == 0) revert BadWeights();
            sum += weightsBps[i];
            _markets.push(Market(pool, sp, weightsBps[i]));
        }
        if (n != 0 && sum != BPS) revert BadWeights();
        if (n != 0 && rewardStart == 0) {
            rewardStart = block.timestamp;
            rewardEnd = block.timestamp + _v.rewardDuration;
            lastDrip = block.timestamp;
        }
        emit MarketsSet(pools, weightsBps);
    }

    /// @dev Settles the stream: releases the due part of the reserve and offers it to the listed markets.
    function _drip() internal returns (uint256 released, uint256 distributed) {
        if (rewardStart == 0) return (0, 0);
        uint256 r = reserve;
        released = _releasable(r);
        lastDrip = block.timestamp;
        uint256 n = _markets.length;
        if (released == 0 || n == 0) {
            _restartIfEnded(r);
            return (0, 0);
        }
        address coin = _v.token;
        for (uint256 i; i < n; ++i) {
            Market memory m = _markets[i];
            uint256 share = released * m.weightBps / BPS;
            if (share == 0) continue;
            if (!_isSettled(m.pool) && _pay(coin, m.stabilityPool, share)) {
                distributed += share;
                emit MarketFunded(m.pool, share);
            } else {
                emit MarketSkipped(m.pool, share);
            }
        }
        reserve = r - distributed;
        totalDistributed += distributed;
        emit Dripped(released, distributed, released - distributed);
        _restartIfEnded(r - distributed);
    }

    /// @dev Once the period has ended, a reserve that is still left (skipped shares, or what a capped drip held back)
    ///      starts a new `REFILL_PERIOD`, so it is spread over time and never paid as one backlog.
    function _restartIfEnded(uint256 left) internal {
        if (left == 0 || block.timestamp < rewardEnd) return;
        uint256 end = block.timestamp + REFILL_PERIOD;
        rewardEnd = end;
        emit PeriodRestarted(end);
    }

    /// @dev True if the pool reports it was settled; a pool that cannot answer counts as live.
    function _isSettled(address pool) internal view returns (bool s) {
        try ILeveragePool(pool).settled() returns (bool v) {
            return v;
        } catch {
            return false;
        }
    }

    /// @dev Streams `share` to one StabilityPool; false (and nothing moved) if the call fails or it holds no real
    ///      stake: below `DUST_DEPOSITS` the pool would only queue the coin for future stakers, so the
    ///      share stays in the reserve instead and is spread over the time left.
    function _pay(address coin, address sp, uint256 share) internal returns (bool ok) {
        try IStabilityPool(sp).totalDeposits() returns (uint256 staked) {
            if (staked < DUST_DEPOSITS) return false;
        } catch {
            return false;
        }
        coin.safeApprove(sp, share);
        try IStabilityPool(sp).addExtraReward(share) {
            return true;
        } catch {
            coin.safeApprove(sp, 0);
            return false;
        }
    }

    /// @dev Coin a drip would release now out of reserve `r`: the due fraction of the time left, counting at most
    ///      `MAX_DRIP_PERIOD` of elapsed time, so a long gap never pays out a backlog in one call.
    function _releasable(uint256 r) internal view returns (uint256) {
        if (rewardStart == 0 || r == 0) return 0;
        uint256 last = lastDrip;
        uint256 elapsed = block.timestamp - last;
        if (elapsed > MAX_DRIP_PERIOD) elapsed = MAX_DRIP_PERIOD;
        uint256 end = rewardEnd;
        uint256 span = end > last ? end - last : 0;
        if (elapsed >= span) return r;
        return r.mulDiv(elapsed, span);
    }

    /// @dev Adds coin to the reserve: settles the stream first, then starts a refill period if the last one ended.
    function _addToReserve(uint256 amount) internal {
        _drip();
        reserve += amount;
        totalIn += amount;
        if (rewardStart != 0 && block.timestamp >= rewardEnd) {
            rewardEnd = block.timestamp + REFILL_PERIOD;
            lastDrip = block.timestamp;
        }
    }

    function _rateAndEnd() internal view returns (uint256 rate, uint256 end) {
        end = rewardEnd;
        if (rewardStart == 0) return (reserve / _v.rewardDuration, 0);
        rate = end > lastDrip ? reserve / (end - lastDrip) : 0;
    }

    // =====================================================================
    // Tax
    // =====================================================================

    /// @inheritdoc ICoinVault
    function sync() external nonReentrant {
        _book();
    }

    /// @inheritdoc ICoinVault
    /// @dev Also asks the token's tax processor to dispatch, best effort.
    function cycle() external nonReentrant {
        try IFlapTaxToken(_v.token).taxProcessor() returns (address tp) {
            if (tp != address(0)) {
                try ITaxProcessor(tp).dispatch() {} catch {}
            }
        } catch {}
        _book();
        uint256 u = _unsplit;
        uint256 toMore = u * moreBps / BPS;
        uint256 toBudget = u - toMore;
        _unsplit = 0;
        _buybackBudget += toBudget;
        uint256 owed = _parked + toMore;
        _parked = 0;
        if (owed != 0) {
            address to = ITreasury(treasury).feeRecipient();
            bool ok;
            if (to != address(0)) (ok,) = to.call{value: owed, gas: FEE_TRANSFER_GAS}("");
            if (ok) {
                _sentToMore += owed;
            } else {
                _parked = owed;
                emit MoreTransferFailed(owed);
            }
        }
        emit Cycled(toMore, toBudget, _parked);
    }

    /// @inheritdoc ICoinVault
    function buyback(uint256 bnbIn, uint256 minCoinOut) external nonReentrant returns (uint256 coinOut) {
        return _purchase(bnbIn, minCoinOut, false);
    }

    /// @notice Only market fees can fund burns. The tax budget always refills rewards.
    function buybackMarket(uint256 bnbIn, uint256 minCoinOut) external nonReentrant returns (uint256) {
        return _purchase(bnbIn, minCoinOut, true);
    }

    function _purchase(uint256 bnbIn, uint256 minCoinOut, bool market) private returns (uint256 coinOut) {
        _onlyPauserOrGuardian();
        if (bnbIn == 0 || minCoinOut == 0) revert ZeroAmount();
        uint256 budget = market ? marketBudget : _buybackBudget;
        uint256 limit = budget < maxBuybackWei ? budget : maxBuybackWei;
        if (bnbIn > limit) revert BuybackTooLarge(bnbIn, limit);
        uint256 last = _lastBuyback;
        if (last != 0 && block.timestamp < last + BUYBACK_COOLDOWN) revert BuybackCooldown(last + BUYBACK_COOLDOWN);
        if (market) {
            marketBudget -= bnbIn;
        } else {
            _buybackBudget -= bnbIn;
            _bnbSpent += bnbIn;
        }
        _lastBuyback = block.timestamp;

        address coin = _v.token;
        address[] memory path = new address[](2);
        path[0] = IPancakeV2Buyback(router).WETH();
        path[1] = coin;
        uint256 before = coin.balanceOf(address(this));
        IPancakeV2Buyback(router).swapExactETHForTokensSupportingFeeOnTransferTokens{value: bnbIn}(
            minCoinOut, path, address(this), block.timestamp
        );
        coinOut = coin.balanceOf(address(this)) - before;
        if (coinOut < minCoinOut) revert BuybackOutputLow(coinOut, minCoinOut);
        if (market) {
            // Flap uses DEAD for deflation. This does not decrement ERC-20 totalSupply.
            uint256 prior = coin.balanceOf(DEAD);
            coin.safeTransfer(DEAD, coinOut);
            if (coin.balanceOf(DEAD) - prior != coinOut || coin.balanceOf(address(this)) != before) {
                revert InvalidAllocation();
            }
            retired += coinOut;
            emit MarketBuyback(bnbIn, coinOut);
            return coinOut;
        }
        _coinBought += coinOut;
        _addToReserve(coinOut);
        emit BoughtBack(bnbIn, coinOut);
    }

    /// @inheritdoc ICoinVault
    function setMoreBps(uint16 bps) external {
        _onlyTimelockOrGuardian();
        if (bps > MAX_MORE_BPS) revert BadBps();
        moreBps = bps;
        emit MoreBpsSet(bps);
    }

    /// @inheritdoc ICoinVault
    function setMaxBuybackWei(uint256 wei_) external {
        _onlyTimelockOrGuardian();
        if (wei_ == 0) revert ZeroAmount();
        maxBuybackWei = wei_;
        emit MaxBuybackSet(wei_);
    }

    /// @dev Books BNB above what is already accounted for (unsplit, parked, buyback budget). One balance read.
    function _book() internal returns (uint256 booked) {
        uint256 accounted = _unsplit + _parked + _buybackBudget + marketBudget;
        uint256 bal = address(this).balance;
        if (bal <= accounted) return 0;
        booked = bal - accounted;
        _unsplit += booked;
        _bnbReceived += booked;
        emit TaxBooked(booked);
    }

    // =====================================================================
    // Rescue
    // =====================================================================

    /// @inheritdoc ICoinVault
    /// @dev Never the coin; BNB only above the booked amounts (unsplit, parked, buyback budget).
    function rescue(address asset, address to, uint256 amount) external onlyGuardian nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (asset == _v.token) revert RescueCoin();
        if (asset == address(0)) {
            if (address(this).balance < _unsplit + _parked + _buybackBudget + marketBudget + amount) {
                revert RescueBooked();
            }
            SafeTransferLib.forceSafeTransferETH(to, amount);
        } else {
            asset.safeTransfer(to, amount);
        }
        emit Rescued(asset, to, amount);
    }

    // =====================================================================
    // Access
    // =====================================================================

    function _onlyTimelockOrGuardian() internal view {
        if (msg.sender == _getGuardian()) return;
        IMoreAuthView auth = IMoreAuthView(treasury);
        if (msg.sender != auth.timelock() || !auth.guardianVetoIntact()) revert NotAuthorized();
    }

    function _onlyPauserOrGuardian() internal view {
        if (msg.sender == _getGuardian() || msg.sender == IMoreAuthView(treasury).pauser()) return;
        revert NotAuthorized();
    }

    // =====================================================================
    // Internals
    // =====================================================================

    /// @dev Pulls exactly `amount` of `asset` from `from` (balance delta).
    function _pull(address asset, address from, uint256 amount) internal {
        uint256 before = asset.balanceOf(address(this));
        asset.safeTransferFrom(from, address(this), amount);
        uint256 received = asset.balanceOf(address(this)) - before;
        if (received != amount) revert ReceivedLessThanSent();
    }

    function _extraTokenOf(address sp) internal view returns (address) {
        (bool ok, bytes memory ret) = sp.staticcall(abi.encodeWithSignature("extraToken()"));
        if (!ok || ret.length < 32) return address(0);
        return abi.decode(ret, (address));
    }

    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc ICoinVault
    function token() external view returns (address) {
        return _v.token;
    }

    /// @notice The coin, under the name Flap's UI schema uses for approvals.
    function taxToken() external view returns (address) {
        return _v.token;
    }

    /// @inheritdoc ICoinVault
    function launcher() external view returns (address) {
        return _v.launcher;
    }

    /// @inheritdoc ICoinVault
    function presaleTokens() external view returns (uint256) {
        return _v.presaleTokens;
    }

    /// @notice The settings set at creation.
    function config() external view returns (CoinVaultInit memory) {
        return _v;
    }

    /// @notice Coin a drip would release now.
    function releasable() external view returns (uint256) {
        return _markets.length == 0 ? 0 : _releasable(reserve);
    }

    /// @inheritdoc ICoinVault
    function rewardInfo() external view returns (RewardInfo memory i) {
        uint256 n = _markets.length;
        i.reserve = reserve;
        (i.rate,) = _rateAndEnd();
        i.start = rewardStart;
        i.end = rewardEnd;
        i.lastDrip = lastDrip;
        i.markets = new address[](n);
        i.weightsBps = new uint16[](n);
        for (uint256 k; k < n; ++k) {
            i.markets[k] = _markets[k].pool;
            i.weightsBps[k] = _markets[k].weightBps;
        }
        i.releasable = n == 0 ? 0 : _releasable(i.reserve);
    }

    /// @inheritdoc ICoinVault
    function rewardSummary()
        external
        view
        returns (
            uint256 reserve_,
            uint256 rate,
            uint256 start,
            uint256 end,
            uint256 lastDrip_,
            uint256 releasable_,
            uint256 marketCount
        )
    {
        reserve_ = reserve;
        (rate,) = _rateAndEnd();
        start = rewardStart;
        end = rewardEnd;
        lastDrip_ = lastDrip;
        marketCount = _markets.length;
        releasable_ = marketCount == 0 ? 0 : _releasable(reserve_);
    }

    /// @inheritdoc ICoinVault
    function taxInfo() external view returns (TaxInfo memory t) {
        t.bnbReceived = _bnbReceived;
        t.sentToMore = _sentToMore;
        t.parked = _parked;
        t.buybackBudget = _buybackBudget;
        t.bnbSpentOnBuybacks = _bnbSpent;
        t.coinBought = _coinBought;
        t.moreBps = moreBps;
        t.maxBuybackWei = maxBuybackWei;
        t.lastBuyback = _lastBuyback;
    }

    /// @notice BNB received but not yet booked (what `sync()` would book).
    function unbookedBnb() external view returns (uint256) {
        uint256 accounted = _unsplit + _parked + _buybackBudget + marketBudget;
        uint256 bal = address(this).balance;
        return bal > accounted ? bal - accounted : 0;
    }

    /// @notice Booked BNB not yet split by `cycle()`.
    function unsplitBnb() external view returns (uint256) {
        return _unsplit;
    }
}
