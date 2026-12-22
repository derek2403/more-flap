// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {OracleLib} from "../libraries/OracleLib.sol";
import {TradingFees} from "../libraries/TradingFees.sol";

import {LibClone} from "solady/utils/LibClone.sol";
import {MoreAuth} from "./MoreAuth.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {LeverageMath} from "../libraries/LeverageMath.sol";
import {Tier, Band, PoolInit, MarketParams, MarketAddresses, MarketInfo} from "./MoreTypes.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {IMarketCreatorAuthority} from "../interfaces/IMarketCreatorAuthority.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {IMarketToken} from "../interfaces/IMarketToken.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";

/// @title MarketRegistry
/// @notice Creates every market (four minimal clones), stores the index the UIs read, holds the mint
///         pause and decides who may create markets (SPEC-CORE §6). Not upgradeable.
contract MarketRegistry is MoreAuth, IMarketRegistry {
    uint256 public constant MAX_AUTHORITIES = 4;
    uint256 public constant AUTHORITY_GAS = 50_000;
    uint256 internal constant MIN_NAV = 1e16;
    uint256 internal constant MAX_NAV = 1e22;

    address public immutable poolImpl;
    address public immutable stabilityPoolImpl;
    address public immutable dollarTokenImpl;
    address public immutable leverageTokenImpl;
    address public immutable riskConfig;
    address public immutable treasury;

    MarketInfo[] internal _markets;
    mapping(address => uint256) public marketIndexPlusOne;
    mapping(address => address[]) internal _stockMarkets;
    // Every unsettled pool of a stock, whoever created it. Never scan historical pools on a mint.
    mapping(address => address[]) private _active;
    uint256 public constant MAX_ACTIVE = 16;
    error TooManyPools();
    mapping(address => uint8) public rebalanceStrength;
    /// @inheritdoc IMarketRegistry
    mapping(address => address) public closerOf;

    /// @inheritdoc IMarketRegistry
    function activePools(address stock) external view returns (address[] memory) {
        return _active[stock];
    }

    /// @inheritdoc IMarketRegistry
    function activeCount(address stock) external view returns (uint256) {
        return _active[stock].length;
    }

    function latestPool(address stock, Tier tier, address factory) external view returns (address) {
        address[] storage pools = _active[stock];
        uint256 best;
        address result;
        for (uint256 i; i < pools.length; ++i) {
            uint256 index = marketIndexPlusOne[pools[i]];
            MarketInfo storage m = _markets[index - 1];
            if (index > best && m.tier == tier && m.creator == factory) {
                best = index;
                result = pools[i];
            }
        }
        return result;
    }

    /// @dev The caller checks its own post-deposit value against the room left by other pools. Other pools are valued
    ///      at the stock's current feed price. A pool only enforces this cap inside a mint or a seed, after its own
    ///      guarded read of the same feed in the same block has accepted that price (`PriceGuardLib.guardedPrice`
    ///      returns the raw feed answer or reverts), so the price used here is always the one the pool uses.
    function stockRoom(address stock, address exclude) external view returns (uint256 room) {
        IRiskConfig rc = IRiskConfig(riskConfig);
        room = rc.maxMarketValueUsd(stock);
        address[] storage pools = _active[stock];
        if (pools.length == 0 || (pools.length == 1 && pools[0] == exclude)) return room;
        if (exclude == address(0) && pools.length == MAX_ACTIVE) return 0;
        (bool ok, uint256 price,) = OracleLib.tryRead(rc.config(stock), stock);
        if (!ok) return 0;
        for (uint256 i; i < pools.length; ++i) {
            if (pools[i] == exclude) continue;
            ILeveragePool other = ILeveragePool(pools[i]);
            uint256 value = other.collateral() * price / 1e18 + other.reserveBalance() * other.reserveScale();
            if (value >= room) return 0;
            room -= value;
        }
    }

    mapping(address => bool) public isCreator;
    address[] public creatorAuthorities;
    /// @inheritdoc IMarketRegistry
    bool public globalMintPaused;
    /// @inheritdoc IMarketRegistry
    mapping(address => bool) public stockMintPaused;
    /// @inheritdoc IMarketRegistry
    mapping(address => bool) public marketMintPaused;
    /// @inheritdoc IMarketRegistry
    address public closer;
    /// @inheritdoc IMarketRegistry
    mapping(address => bool) public marketClosing;

    constructor(
        address timelock_,
        address guardian_,
        address pauser_,
        address riskConfig_,
        address treasury_,
        address poolImpl_,
        address stabilityPoolImpl_,
        address dollarTokenImpl_,
        address leverageTokenImpl_
    ) MoreAuth(timelock_, guardian_, pauser_) {
        if (
            riskConfig_ == address(0) || treasury_ == address(0) || poolImpl_ == address(0)
                || stabilityPoolImpl_ == address(0) || dollarTokenImpl_ == address(0)
                || leverageTokenImpl_ == address(0)
        ) revert ZeroAddress();
        riskConfig = riskConfig_;
        treasury = treasury_;
        poolImpl = poolImpl_;
        stabilityPoolImpl = stabilityPoolImpl_;
        dollarTokenImpl = dollarTokenImpl_;
        leverageTokenImpl = leverageTokenImpl_;
    }

    // =====================================================================
    // Market creation
    // =====================================================================

    struct Rates {
        uint8 staker;
        uint8 creator;
        uint8 platform;
    }
    mapping(address => Rates) private _rates;

    function creatorFee(address pool) public view returns (bool configured, uint8 fee) {
        Rates memory r = _rates[pool];
        return (r.platform != 0, r.creator);
    }

    function platformFee(address pool) external view returns (uint8) {
        return _rates[pool].platform;
    }

    function tradeFee(address pool, bool mint) external view returns (uint16 staker, uint16 other) {
        Rates memory r = _rates[pool];
        if (r.platform != 0) return (r.staker, r.platform + r.creator);
        if (mint) return ITreasury(treasury).mintFee();
        return ITreasury(treasury).redeemFee();
    }

    function _setRates(address pool, uint8 staker, uint8 creator, uint8 platform) private {
        if (!TradingFees.valid(staker, creator, platform)) revert BadParam();
        _rates[pool] = Rates(staker, creator, platform);
        emit MarketFeesSet(pool, staker, creator, platform);
    }

    /// @inheritdoc IMarketRegistry
    /// @dev Above 40 bp in total the creator fee is cut by the excess; below 20 bp the staker share is raised by the
    ///      shortfall (it stays at or under 15 bp, so within its 30 bp limit). The staker share is never cut.
    function setPlatformFee(address pool, uint8 platform) external onlyTimelock {
        Rates memory r = _rates[pool];
        if (r.platform == 0 || marketClosing[pool] || platform < 5 || platform > 15) revert BadParam();
        uint256 total = uint256(r.staker) + r.creator + platform;
        if (total > 40) {
            if (total - 40 > r.creator) revert NoValidFees();
            r.creator -= uint8(total - 40);
        } else if (total < 20) {
            r.staker += uint8(20 - total);
        }
        _setRates(pool, r.staker, r.creator, platform);
    }

    function updateMarketFees(address pool, uint8 fee, uint8 staker) external {
        if (_rates[pool].platform == 0 || marketClosing[pool]) revert BadParam();
        if (_markets[marketIndexPlusOne[pool] - 1].creator != msg.sender) revert NotCreator();
        _setRates(pool, staker, fee, _rates[pool].platform);
    }

    function createConfigured(
        MarketParams calldata p,
        uint8 buyGap,
        uint8 sellGap,
        uint8 fee,
        uint8 staker,
        uint8 strength,
        uint8 target
    ) external returns (MarketAddresses memory m) {
        if (msg.sender != closer) revert NotCloser();
        Band memory band;
        if (p.tier == Tier.Range) {
            // In range mode these are absolute bounds in hundredths, not offsets.
            if (
                (strength != 0 && (strength < 20 || strength > 80 || target != 0)) || buyGap < 105 || sellGap < buyGap
                    || sellGap - buyGap < 10 || sellGap - buyGap > 30 || sellGap > 210 || uint16(buyGap) + sellGap > 400
            ) revert BadParam();
            band.buy = uint64(buyGap) * 1e16;
            band.sell = uint64(sellGap) * 1e16;
            if (target != 0 && (target < 110 || target > 200 || target < buyGap + 5 || target + 5 > sellGap)) {
                revert BadParam();
            }
            band.target = target == 0 ? (band.buy + band.sell) / 2 : uint64(target) * 1e16;
            if (band.sell > IRiskConfig(riskConfig).effectiveCeiling(p.stock)) revert BadParam();
        } else {
            if (strength != 0 || target != 0 || buyGap < 5 || buyGap > 15 || sellGap < 5 || sellGap > 10) {
                revert BadParam();
            }
            band = LeverageMath.bandFor(p.tier);
            band.buy = band.target - uint64(buyGap) * 1e16;
            band.sell = band.target + uint64(sellGap) * 1e16;
        }
        m = _createMarket(p, band);
        if (p.tier == Tier.Range) rebalanceStrength[m.pool] = strength;
        if (staker != 0 || fee != 0 || p.tier != Tier.Range) _setRates(m.pool, staker, fee, 10);
    }

    /// @inheritdoc IMarketRegistry
    function createMarket(MarketParams calldata p) external returns (MarketAddresses memory m) {
        return _createMarket(p, LeverageMath.bandFor(p.tier));
    }

    function _createMarket(MarketParams calldata p, Band memory band) internal returns (MarketAddresses memory m) {
        if (!isMarketCreator(msg.sender)) revert NotCreator();
        IRiskConfig rc = IRiskConfig(riskConfig);
        if (!rc.isListed(p.stock)) revert StockNotListed();
        if (p.capacityUsd == 0 || p.capacityUsd > rc.maxMarketValueUsd(p.stock)) revert BadParam();
        if (p.initialNav < MIN_NAV || p.initialNav > MAX_NAV) revert BadParam();
        _checkLabel(p.label);
        address[] storage active = _active[p.stock];
        if (active.length >= MAX_ACTIVE) revert TooManyPools();

        m.pool = LibClone.cloneDeterministic(poolImpl, _salt(msg.sender, p.salt, 0));
        m.stabilityPool = LibClone.cloneDeterministic(stabilityPoolImpl, _salt(msg.sender, p.salt, 1));
        m.dollarToken = LibClone.cloneDeterministic(dollarTokenImpl, _salt(msg.sender, p.salt, 2));
        m.leverageToken = LibClone.cloneDeterministic(leverageTokenImpl, _salt(msg.sender, p.salt, 3));

        IMarketToken(m.dollarToken)
            .initialize(m.pool, string.concat("MORE Dollar ", p.label), string.concat("sUSD-", p.label));
        IMarketToken(m.leverageToken)
            .initialize(m.pool, string.concat("MORE Leverage ", p.label), string.concat("x", p.label));
        IStabilityPool(m.stabilityPool).initialize(m.pool, m.dollarToken, p.stock, p.extraRewardToken);
        uint256 index = _markets.length;
        ILeveragePool(m.pool)
            .initialize(
                PoolInit({
                    registry: address(this),
                    riskConfig: riskConfig,
                    treasury: treasury,
                    stock: p.stock,
                    dollarToken: m.dollarToken,
                    leverageToken: m.leverageToken,
                    stabilityPool: m.stabilityPool,
                    reserveAsset: rc.config(p.stock).reserveAsset,
                    tier: p.tier,
                    initialNav: p.initialNav,
                    capacityUsd: p.capacityUsd,
                    leverageOpen: p.leverageOpen,
                    binder: msg.sender,
                    openingBand: band,
                    marketIndex: index
                })
            );

        _markets.push(
            MarketInfo({
                addrs: m,
                stock: p.stock,
                tier: p.tier,
                creator: msg.sender,
                createdAt: uint64(block.timestamp),
                label: p.label
            })
        );
        marketIndexPlusOne[m.pool] = index + 1;
        marketIndexPlusOne[m.stabilityPool] = index + 1;
        marketIndexPlusOne[m.dollarToken] = index + 1;
        marketIndexPlusOne[m.leverageToken] = index + 1;
        active.push(m.pool);
        if (msg.sender == closer) closerOf[m.pool] = msg.sender;
        _stockMarkets[p.stock].push(m.pool);
        emit MarketCreated(
            index, p.stock, msg.sender, p.tier, m.pool, m.stabilityPool, m.dollarToken, m.leverageToken, p.label
        );
    }

    /// @inheritdoc IMarketRegistry
    function predictMarket(address creator, bytes32 salt) external view returns (MarketAddresses memory m) {
        m.pool = LibClone.predictDeterministicAddress(poolImpl, _salt(creator, salt, 0), address(this));
        m.stabilityPool =
            LibClone.predictDeterministicAddress(stabilityPoolImpl, _salt(creator, salt, 1), address(this));
        m.dollarToken = LibClone.predictDeterministicAddress(dollarTokenImpl, _salt(creator, salt, 2), address(this));
        m.leverageToken =
            LibClone.predictDeterministicAddress(leverageTokenImpl, _salt(creator, salt, 3), address(this));
    }

    // =====================================================================
    // Creators
    // =====================================================================

    /// @inheritdoc IMarketRegistry
    function setCreator(address account, bool allowed) external onlyTimelock {
        if (account == address(0)) revert ZeroAddress();
        isCreator[account] = allowed;
        emit CreatorSet(account, allowed);
    }

    /// @inheritdoc IMarketRegistry
    function setCreatorAuthority(address authority, bool allowed) external onlyTimelock {
        if (authority == address(0)) revert ZeroAddress();
        uint256 n = creatorAuthorities.length;
        for (uint256 i; i < n; ++i) {
            if (creatorAuthorities[i] == authority) {
                if (!allowed) {
                    creatorAuthorities[i] = creatorAuthorities[n - 1];
                    creatorAuthorities.pop();
                    emit CreatorAuthoritySet(authority, false);
                }
                return;
            }
        }
        if (!allowed) return;
        if (n >= MAX_AUTHORITIES) revert TooManyAuthorities();
        creatorAuthorities.push(authority);
        emit CreatorAuthoritySet(authority, true);
    }

    /// @inheritdoc IMarketRegistry
    /// @dev Each authority is asked with a 50,000 gas limit; a revert or a malformed answer counts as false.
    function isMarketCreator(address account) public view returns (bool) {
        if (isCreator[account]) return true;
        uint256 n = creatorAuthorities.length;
        for (uint256 i; i < n; ++i) {
            (bool ok, bytes memory ret) = creatorAuthorities[i].staticcall{gas: AUTHORITY_GAS}(
                abi.encodeWithSelector(IMarketCreatorAuthority.isMarketCreator.selector, account)
            );
            if (ok && ret.length >= 32 && abi.decode(ret, (uint256)) == 1) return true;
        }
        return false;
    }

    /// @notice Number of creator authorities.
    function creatorAuthorityCount() external view returns (uint256) {
        return creatorAuthorities.length;
    }

    // =====================================================================
    // Mint pause (tightening: pauser, timelock or Guardian)
    // =====================================================================

    /// @inheritdoc IMarketRegistry
    function setGlobalMintPaused(bool paused) external onlyPauser {
        globalMintPaused = paused;
        emit MintPauseSet(0, address(0), paused);
    }

    /// @inheritdoc IMarketRegistry
    function setStockMintPaused(address stock, bool paused) external onlyPauser {
        stockMintPaused[stock] = paused;
        emit MintPauseSet(1, stock, paused);
    }

    /// @inheritdoc IMarketRegistry
    function setMarketMintPaused(address pool, bool paused) external onlyPauser {
        _requirePool(pool);
        marketMintPaused[pool] = paused;
        emit MintPauseSet(2, pool, paused);
    }

    /// @inheritdoc IMarketRegistry
    function mintsPaused(address pool) external view returns (bool) {
        if (globalMintPaused || marketMintPaused[pool] || marketClosing[pool]) return true;
        uint256 i = marketIndexPlusOne[pool];
        return i != 0 && stockMintPaused[_markets[i - 1].stock];
    }

    // =====================================================================
    // Closing (closer only)
    // =====================================================================

    /// @inheritdoc IMarketRegistry
    function setCloser(address closer_) external onlyTimelock {
        closer = closer_;
        emit CloserSet(closer_);
    }

    /// @inheritdoc IMarketRegistry
    function setClosing(address pool, bool closing) external {
        _requireCloser(pool);
        marketClosing[pool] = closing;
        emit MarketClosingSet(pool, closing);
    }

    /// @inheritdoc IMarketRegistry
    function settleMarket(address pool, address to, uint256 priceOverride) external {
        if (msg.sender == timelock && closerOf[pool] == address(0)) _requirePool(pool);
        else _requireCloser(pool);
        ILeveragePool(pool).settle(to, priceOverride);
        address[] storage pools = _active[ILeveragePool(pool).stock()];
        for (uint256 i; i < pools.length; ++i) {
            if (pools[i] != pool) continue;
            pools[i] = pools[pools.length - 1];
            pools.pop();
            break;
        }
    }

    // =====================================================================
    // Resolvers
    // =====================================================================

    /// @inheritdoc IMarketRegistry
    function marketCount() external view returns (uint256) {
        return _markets.length;
    }

    /// @inheritdoc IMarketRegistry
    function poolAt(uint256 i) external view returns (address) {
        return _markets[i].addrs.pool;
    }

    /// @inheritdoc IMarketRegistry
    function stabilityPoolAt(uint256 i) external view returns (address) {
        return _markets[i].addrs.stabilityPool;
    }

    /// @inheritdoc IMarketRegistry
    function dollarTokenAt(uint256 i) external view returns (address) {
        return _markets[i].addrs.dollarToken;
    }

    /// @inheritdoc IMarketRegistry
    function leverageTokenAt(uint256 i) external view returns (address) {
        return _markets[i].addrs.leverageToken;
    }

    /// @inheritdoc IMarketRegistry
    function poolOf(address marketContract) external view returns (address) {
        uint256 i = marketIndexPlusOne[marketContract];
        return i == 0 ? address(0) : _markets[i - 1].addrs.pool;
    }

    /// @inheritdoc IMarketRegistry
    function stabilityPoolOf(address marketContract) external view returns (address) {
        uint256 i = marketIndexPlusOne[marketContract];
        return i == 0 ? address(0) : _markets[i - 1].addrs.stabilityPool;
    }

    /// @inheritdoc IMarketRegistry
    function stockMarketCount(address stock) external view returns (uint256) {
        return _stockMarkets[stock].length;
    }

    /// @inheritdoc IMarketRegistry
    function stockPoolAt(address stock, uint256 i) external view returns (address) {
        return _stockMarkets[stock][i];
    }

    /// @inheritdoc IMarketRegistry
    function marketAt(uint256 i) external view returns (MarketInfo memory) {
        return _markets[i];
    }

    // =====================================================================
    // Internals
    // =====================================================================

    function _requirePool(address pool) internal view {
        uint256 i = marketIndexPlusOne[pool];
        if (i == 0 || _markets[i - 1].addrs.pool != pool) revert UnknownPool();
    }

    /// @dev The closer recorded at creation keeps its rights over its own pools after `setCloser`; a pool with no
    ///      recorded closer answers to the current one.
    function _requireCloser(address pool) internal view {
        address c = closerOf[pool];
        if (c == address(0)) c = closer;
        if (msg.sender != c || c == address(0)) revert NotCloser();
        _requirePool(pool);
    }

    function _salt(address creator, bytes32 salt, uint256 kind) internal pure returns (bytes32) {
        return keccak256(abi.encode(creator, salt, kind));
    }

    /// @dev 1 to 16 characters, `A-Z` and `0-9` only.
    function _checkLabel(string calldata label) internal pure {
        bytes calldata b = bytes(label);
        uint256 n = b.length;
        if (n == 0 || n > 16) revert BadLabel();
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "A" && c <= "Z") || (c >= "0" && c <= "9"))) revert BadLabel();
        }
    }
}
