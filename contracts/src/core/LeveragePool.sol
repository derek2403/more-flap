// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

import {Tier, Zone, Band, FundingCurve, PoolInit, PoolState, StockConfig, FeeSchedule, WAD, BPS} from "./MoreTypes.sol";
import {ILeveragePool} from "../interfaces/ILeveragePool.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketToken} from "../interfaces/IMarketToken.sol";
import {ISettlementVault} from "../interfaces/ISettlementVault.sol";
import {IStabilityPool} from "../interfaces/IStabilityPool.sol";
import {LeverageMath} from "../libraries/LeverageMath.sol";
import {PriceGuardLib} from "../libraries/PriceGuardLib.sol";
import {PoolSwapLib} from "../libraries/PoolSwapLib.sol";

/// @title LeveragePool
/// @notice Holds one market's bStock collateral and optional stablecoin reserve, mints and redeems sUSD and
///         xSTOCK at oracle prices, charges fees, accrues funding, enforces the band and rebalances
///         (SPEC-CORE §3). Non-upgradeable minimal clone; no owner, no admin.
contract LeveragePool is ILeveragePool, ReentrancyGuardTransient {
    using FixedPointMathLib for uint256;

    uint256 public constant LEV_TOLERANCE = 1e12;
    uint256 internal constant MIN_SEED_USD = 10e18;
    uint256 public constant DEAD_SHARES = 1000;
    address public constant DEAD = address(0xdead);
    uint256 internal constant MIN_NAV = 1e16;
    uint256 internal constant MAX_NAV = 1e22;

    // ---- set once in initialize ----
    address public registry;
    address public riskConfig;
    address public treasury;
    address public stock;
    address public dollarToken;
    address public leverageToken;
    address public stabilityPool;
    address public reserveAsset;
    uint256 public reserveScale;
    Tier public tier;
    Band internal _band;
    uint256 public initialNav;
    uint256 public capacityUsd;
    bool public leverageOpen;
    uint256 public marketIndex;
    bool internal _initialized;

    // ---- set once later ----
    address public binder;
    address public leverageMinter;
    address public operator;
    bool public bound;
    bool public seeded;
    bool public settled;

    // ---- live state ----
    uint256 public collateral;
    uint256 public reserveBalance;
    uint64 public lastAccrual;
    uint64 public fundingRate;
    uint64 public lastDexTime;
    mapping(address => bool) public operatorBlocked;
    /// @dev Treasury bStock fees whose transfer to the fee recipient failed (for example a frozen address);
    ///      held by the pool outside `collateral` and retried with the next fee payment (review fix).
    uint256[1] internal _feesOwed;

    // ---- price-jump guard (SPEC-CORE §2) ----
    PriceGuardLib.Guard internal _guard;

    /// @dev Working values of one operation.
    struct M {
        uint256 P;
        uint256 C;
        uint256 U;
        uint256 S;
        uint256 X;
    }

    constructor() {
        _initialized = true; // the implementation can never be initialized
    }

    // =====================================================================
    // Lifecycle
    // =====================================================================

    /// @inheritdoc ILeveragePool
    function initialize(PoolInit memory p) external {
        if (_initialized) revert NotRegistry();
        if (msg.sender != p.registry) revert NotRegistry();
        if (p.initialNav < MIN_NAV || p.initialNav > MAX_NAV) revert BadParam();
        if (
            p.riskConfig == address(0) || p.treasury == address(0) || p.stock == address(0)
                || p.dollarToken == address(0) || p.leverageToken == address(0) || p.stabilityPool == address(0)
                || p.binder == address(0)
        ) revert ZeroAddress();
        _initialized = true;
        registry = p.registry;
        riskConfig = p.riskConfig;
        treasury = p.treasury;
        stock = p.stock;
        dollarToken = p.dollarToken;
        leverageToken = p.leverageToken;
        stabilityPool = p.stabilityPool;
        reserveAsset = p.reserveAsset;
        uint256 scale = 1;
        if (p.reserveAsset != address(0)) {
            uint8 dec = IERC20Metadata(p.reserveAsset).decimals();
            if (dec > 18) revert BadParam();
            scale = 10 ** (18 - dec);
        }
        reserveScale = scale;
        tier = p.tier;
        // Creation band (SPEC-CORE §1.3): (target - 0.15, target, min(target + 0.10, 2.10)).
        uint64 t = p.tier == Tier.X2 ? 2e18 : 1.5e18;
        _band = Band({buy: t - 0.15e18, target: t, sell: t + 0.1e18 > 2.1e18 ? 2.1e18 : t + 0.1e18});
        initialNav = p.initialNav;
        capacityUsd = p.capacityUsd;
        leverageOpen = p.leverageOpen;
        binder = p.binder;
        marketIndex = p.marketIndex;
    }

    /// @inheritdoc ILeveragePool
    function bind(address leverageMinter_, address operator_) external nonReentrant {
        if (msg.sender != binder || binder == address(0)) revert NotBinder();
        if (bound) revert AlreadyBound();
        if (leverageOpen) {
            if (leverageMinter_ != address(0)) revert BadParam();
        } else if (leverageMinter_ == address(0)) {
            revert ZeroAddress();
        }
        leverageMinter = leverageMinter_;
        operator = operator_;
        bound = true;
        emit Bound(leverageMinter_, operator_);
    }

    /// @inheritdoc ILeveragePool
    /// @dev Returns the xSTOCK minted to `xTo` (in a `leverageOpen` market `DEAD_SHARES` go to `DEAD`).
    function seed(uint256 leverageStock, uint256 dollarStock, address xTo, address sTo)
        external
        nonReentrant
        returns (uint256 xOut, uint256 sOut)
    {
        if (msg.sender != binder || binder == address(0)) revert NotBinder();
        if (!bound) revert NotBound();
        if (seeded) revert AlreadySeeded();
        if (xTo == address(0) || sTo == address(0)) revert ZeroAddress();
        if (_paused()) revert MintsPaused();
        StockConfig memory cfg = _cfg();
        (uint256 P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        if (leverageStock == 0) revert ZeroAmount();
        if (dollarStock > (leverageStock * (_band.target - WAD)) / WAD) revert BadOpeningRatio();
        if (leverageStock.mulDiv(P, WAD) < MIN_SEED_USD) revert SeedTooSmall();
        uint256 total = leverageStock + dollarStock;
        if (total.mulDiv(P, WAD) > mintCap()) revert CapacityExceeded();

        _pull(stock, total);
        collateral = total;
        xOut = leverageStock.mulDiv(P, initialNav);
        sOut = dollarStock.mulDiv(P, WAD);
        seeded = true;
        binder = address(0);
        lastAccrual = uint64(block.timestamp);
        if (leverageOpen) {
            if (xOut <= DEAD_SHARES) revert SeedTooSmall();
            _mint(leverageToken, DEAD, DEAD_SHARES);
            xOut -= DEAD_SHARES;
        }
        _mint(leverageToken, xTo, xOut);
        if (sOut > 0) _mint(dollarToken, sTo, sOut);
        _updateRate(cfg, P);
        emit Seeded(msg.sender, leverageStock, dollarStock, P, xOut, sOut, xTo, sTo);
    }

    // =====================================================================
    // Dollar side
    // =====================================================================

    /// @inheritdoc ILeveragePool
    function mintDollar(uint256 stockIn, uint256 minOut, address to) external nonReentrant returns (uint256 sOut) {
        if (to == address(0)) revert ZeroAddress();
        uint256 P;
        StockConfig memory cfg;
        (sOut, P, cfg) = _mintDollar(stockIn, minOut);
        _mint(dollarToken, to, sOut);
        _updateRate(cfg, P);
        emit DollarMinted(msg.sender, to, stockIn, sOut, P, false);
    }

    /// @inheritdoc ILeveragePool
    function mintDollarAndStake(uint256 stockIn, uint256 minOut, address account)
        external
        nonReentrant
        returns (uint256 sOut)
    {
        if (account == address(0)) revert ZeroAddress();
        uint256 P;
        StockConfig memory cfg;
        (sOut, P, cfg) = _mintDollar(stockIn, minOut);
        _mint(dollarToken, stabilityPool, sOut);
        IStabilityPool(stabilityPool).creditDeposit(account, sOut);
        _updateRate(cfg, P);
        emit DollarMinted(msg.sender, account, stockIn, sOut, P, true);
    }

    /// @inheritdoc ILeveragePool
    function redeemDollar(uint256 sIn, uint256 minStockOut, uint256 minReserveOut, address to)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        if (to == address(0)) revert ZeroAddress();
        (stockOut, reserveOut) = _redeemDollar(msg.sender, to, sIn, minStockOut, minReserveOut);
    }

    /// @inheritdoc ILeveragePool
    function redeemDollarFor(address account, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 reserveOut)
    {
        if (!isOperatorFor(msg.sender, account)) revert NotOperator();
        (stockOut, reserveOut) = _redeemDollar(account, account, sIn, minStockOut, minReserveOut);
    }

    /// @inheritdoc ILeveragePool
    function retireDollar(uint256 sIn) external nonReentrant {
        if (sIn == 0) revert ZeroAmount();
        StockConfig memory cfg = _liveCfg();
        _accrue(cfg);
        _burn(dollarToken, msg.sender, sIn);
        _updateRateAnyAge(cfg);
        emit DollarRetired(msg.sender, sIn);
    }

    /// @inheritdoc ILeveragePool
    function donateCollateral(uint256 stockIn) external nonReentrant {
        if (stockIn == 0) revert ZeroAmount();
        if (!seeded) revert NotSeeded();
        StockConfig memory cfg = _liveCfg();
        _accrue(cfg);
        _pull(stock, stockIn);
        collateral += stockIn;
        _updateRateAnyAge(cfg);
        emit CollateralDonated(msg.sender, stockIn);
    }

    /// @dev Shared checks, sUSD mint fee and pull of `mintDollar` / `mintDollarAndStake` (SPEC-CORE §3.4).
    function _mintDollar(uint256 stockIn, uint256 minOut)
        internal
        returns (uint256 sOut, uint256 P, StockConfig memory cfg)
    {
        if (stockIn == 0) revert ZeroAmount();
        if (_paused()) revert MintsPaused();
        cfg = _liveCfg();
        (P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        if (!seeded) revert NotSeeded();
        M memory m = _load(P);
        if (m.X == 0) revert MarketClosed();
        _accrue(cfg);
        m.S = _supply(dollarToken);
        if (_vDown(m.C, m.U, P) < m.S) revert Undercollateralized();
        // sUSD mint fee (review finding 20): withheld from sOut, so the whole `stockIn` stays in `collateral`
        // and the fee accrues to xSTOCK holders (NAV).
        sOut = stockIn.mulDiv(P, WAD);
        sOut -= sOut.mulDivUp(_fees().dollarMintFeeBps, BPS);
        if (sOut == 0) revert ZeroAmount();
        _checkMin(sOut, minOut);
        uint256 c2 = m.C + stockIn;
        if (_vDown(c2, m.U, P) > mintCap()) revert CapacityExceeded();
        if (_levUp(c2, m.U, m.S + sOut, P) > _effBand().sell) revert LeverageTooHigh();
        _pull(stock, stockIn);
        collateral = c2;
    }

    /// @dev sUSD redeem for `account`, paying `to` (SPEC-CORE §3.4).
    function _redeemDollar(address account, address to, uint256 sIn, uint256 minStockOut, uint256 minReserveOut)
        internal
        returns (uint256 stockOut, uint256 reserveOut)
    {
        if (sIn == 0) revert ZeroAmount();
        StockConfig memory cfg = _liveCfg();
        (uint256 P, uint256 age) = _guardedPrice(cfg, cfg.redeemMaxAge);
        _accrue(cfg);
        (stockOut, reserveOut) = _sizeRedeemDollar(cfg, _load(P), sIn, age);
        _checkMin(stockOut, minStockOut);
        _checkMin(reserveOut, minReserveOut);

        _burn(dollarToken, account, sIn);
        reserveBalance -= reserveOut;
        collateral -= stockOut;
        _send(reserveAsset, to, reserveOut);
        _send(stock, to, stockOut);
        _updateRate(cfg, P);
        emit DollarRedeemed(account, to, sIn, stockOut, reserveOut, P);
    }

    /// @dev sUSD redeem amounts: haircut when CR < 1, redeem fee, reserve first, stale spread (SPEC-CORE §3.4).
    function _sizeRedeemDollar(StockConfig memory cfg, M memory m, uint256 sIn, uint256 age)
        internal
        view
        returns (uint256 stockOut, uint256 reserveOut)
    {
        uint256 v = _vDown(m.C, m.U, m.P);
        uint256 payUsd = v >= m.S ? sIn : sIn.mulDiv(v, m.S);
        payUsd -= payUsd.mulDivUp(_fees().dollarRedeemFeeBps, BPS);
        // Reserve first.
        uint256 u = m.U * reserveScale;
        reserveOut = (payUsd < u ? payUsd : u) / reserveScale;
        uint256 rest = payUsd - reserveOut * reserveScale;
        // Stale spread against the redeemer when the price is older than mintMaxAge.
        uint256 pEff = m.P;
        if (age > cfg.mintMaxAge) {
            uint256 spread = ((age - cfg.mintMaxAge) * cfg.staleSpreadPerHourBps) / 3600;
            if (spread > cfg.maxStaleSpreadBps) spread = cfg.maxStaleSpreadBps;
            pEff = m.P.mulDivUp(BPS + spread, BPS);
        }
        stockOut = rest.mulDiv(WAD, pEff);
        if (stockOut > m.C) revert InsufficientStock();
    }

    // =====================================================================
    // Leverage side
    // =====================================================================

    /// @inheritdoc ILeveragePool
    function mintLeverage(uint256 stockIn, uint256 minXOut, address to) external nonReentrant returns (uint256 xOut) {
        _onlyLeverageMinter();
        if (stockIn == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();
        if (_paused()) revert MintsPaused();
        StockConfig memory cfg = _liveCfg();
        (uint256 P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        if (!seeded) revert NotSeeded();
        M memory m = _load(P);
        if (m.X == 0) revert MarketClosed();
        _accrue(cfg);
        m.S = _supply(dollarToken);
        (uint16 sb, uint16 tb) = ITreasury(treasury).mintFee();
        uint256 fee;
        uint256 c2;
        (xOut, fee, c2) = _sizeMintLeverage(m, stockIn, uint256(sb) + tb);
        _checkMin(xOut, minXOut);

        _pull(stock, stockIn);
        collateral = c2;
        _payFees(fee, sb, tb);
        _mint(leverageToken, to, xOut);
        _updateRate(cfg, P);
        emit LeverageMinted(msg.sender, to, stockIn, fee, xOut, P);
    }

    /// @dev Sizes an xSTOCK mint and checks its gates (SPEC-CORE §3.4).
    function _sizeMintLeverage(M memory m, uint256 stockIn, uint256 feeBps)
        internal
        view
        returns (uint256 xOut, uint256 fee, uint256 c2)
    {
        if (_vDown(m.C, m.U, m.P) <= m.S) revert Undercollateralized();
        fee = stockIn.mulDivUp(feeBps, BPS);
        uint256 net = stockIn - fee;
        xOut = net.mulDiv(m.P, WAD).mulDiv(m.X, _vUp(m.C, m.U, m.P) - m.S);
        if (xOut == 0) revert ZeroAmount();
        c2 = m.C + net;
        if (_vDown(c2, m.U, m.P) > mintCap()) revert CapacityExceeded();
    }

    /// @dev Amounts of one xSTOCK redeem.
    struct Redeem {
        uint256 g; // gross USD value of xIn
        uint256 debt; // delever debt D
        uint256 avail; // StabilityPool availability before the call
        uint256 dSp; // debt retired through the StabilityPool
        uint256 spStock; // bStock handed to the StabilityPool
        uint256 q; // redeemer's bStock before fee
        uint256 fee;
        uint256 lLim;
        uint256 c2; // collateral after
        uint256 sb; // redeem fee, staker bps
        uint256 tb; // redeem fee, treasury bps
    }

    /// @inheritdoc ILeveragePool
    function redeemLeverage(uint256 xIn, uint256 minStockOut, address to)
        external
        nonReentrant
        returns (uint256 stockOut, uint256 deleverDebt)
    {
        _onlyLeverageMinter();
        if (xIn == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();
        StockConfig memory cfg = _liveCfg();
        (uint256 P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        _accrue(cfg);
        Redeem memory r = _sizeRedeem(cfg, _load(P), xIn);
        stockOut = r.q - r.fee;
        _checkMin(stockOut, minStockOut);

        _burn(leverageToken, msg.sender, xIn);
        collateral = r.c2;
        if (r.dSp > 0) {
            _send(stock, stabilityPool, r.spStock);
            IStabilityPool(stabilityPool).offset(r.dSp, r.spStock);
            _burn(dollarToken, stabilityPool, r.dSp);
        }
        _payFees(r.fee, r.sb, r.tb);
        _send(stock, to, stockOut);
        _updateRate(cfg, P);
        deleverDebt = r.dSp;
        emit LeverageRedeemed(msg.sender, to, xIn, r.g, r.dSp, r.spStock, stockOut, r.fee, P);
    }

    /// @dev Sizes an xSTOCK redeem: gross value, delever debt and the StabilityPool part (SPEC-CORE §3.4).
    function _sizeRedeem(StockConfig memory cfg, M memory m, uint256 xIn) internal view returns (Redeem memory r) {
        _checkExit(m.X, xIn);
        int256 eDown = int256(_vDown(m.C, m.U, m.P)) - int256(m.S);
        if (eDown <= 0) revert NoEquity();
        uint256 e = uint256(eDown);
        uint256 lBefore = _levUp(m.C, m.U, m.S, m.P);
        uint256 sell = _effBand().sell;
        r.lLim = lBefore > sell ? lBefore : sell;
        r.g = xIn.mulDiv(e, m.X);
        r.debt = LeverageMath.redeemDeleverDebt(m.C.mulDivUp(m.P, WAD), e, r.g, r.lLim);
        r.avail = _spAvailable();
        r.dSp = r.debt < r.avail ? r.debt : r.avail;
        if (r.dSp > 0) {
            r.spStock = FixedPointMathLib.fullMulDivUp(r.dSp, WAD * BPS, m.P * (BPS - cfg.spDiscountBps));
        }
        uint256 gross = (r.g + r.dSp).mulDiv(WAD, m.P);
        if (gross < r.spStock || gross > m.C) revert InsufficientStock();
        r.q = gross - r.spStock;
        (uint16 sb, uint16 tb) = ITreasury(treasury).redeemFee();
        (r.sb, r.tb) = (sb, tb);
        r.fee = r.q.mulDivUp(r.sb + r.tb, BPS);
        // Post check on the after-state (SPEC-CORE §3.4 step 9), evaluated before any transfer.
        r.c2 = m.C - gross;
        uint256 s2 = m.S - r.dSp;
        if ((m.X > xIn || s2 > 0) && _levDown(r.c2, m.U, s2, m.P) > r.lLim + LEV_TOLERANCE) {
            revert DeleverLiquidityShort(r.debt, r.avail);
        }
    }

    /// @inheritdoc ILeveragePool
    function redeemPair(uint256 xIn, address dollarFrom, uint256 minStockOut, uint256 minReserveOut, address to)
        external
        nonReentrant
        returns (uint256 sBurned, uint256 stockOut, uint256 reserveOut)
    {
        _onlyLeverageMinter();
        if (xIn == 0) revert ZeroAmount();
        if (to == address(0) || dollarFrom == address(0)) revert ZeroAddress();
        if (dollarFrom != msg.sender) {
            if (!isOperatorFor(msg.sender, dollarFrom)) revert NotOperator();
            if (to != dollarFrom) revert BadRecipient();
        }
        StockConfig memory cfg = _liveCfg();
        _checkExit(_supply(leverageToken), xIn);
        _accrue(cfg);
        Pair memory pr = _sizePair(xIn);
        stockOut = pr.stockOut - pr.fee;
        reserveOut = pr.reserveOut;
        sBurned = pr.sIn;
        _checkMin(stockOut, minStockOut);
        _checkMin(reserveOut, minReserveOut);

        _burn(leverageToken, msg.sender, xIn);
        if (sBurned > 0) _burn(dollarToken, dollarFrom, sBurned);
        collateral -= pr.stockOut;
        reserveBalance -= reserveOut;
        _payFees(pr.fee, pr.sb, pr.tb);
        _send(stock, to, stockOut);
        _send(reserveAsset, to, reserveOut);
        _updateRateAnyAge(cfg);
        emit PairRedeemed(msg.sender, dollarFrom, to, xIn, sBurned, stockOut, reserveOut, pr.fee);
    }

    /// @dev Amounts of one pair redeem.
    struct Pair {
        uint256 sIn;
        uint256 stockOut; // before fee
        uint256 reserveOut;
        uint256 fee;
        uint256 sb;
        uint256 tb;
    }

    /// @dev Pro-rata pair amounts and the price-free pair fee (SPEC-CORE §3.4).
    function _sizePair(uint256 xIn) internal view returns (Pair memory pr) {
        uint256 X = _supply(leverageToken);
        pr.sIn = xIn.mulDivUp(_supply(dollarToken), X);
        pr.stockOut = xIn.mulDiv(collateral, X);
        pr.reserveOut = xIn.mulDiv(reserveBalance, X);
        (uint16 sb, uint16 tb) = ITreasury(treasury).redeemFee();
        (pr.sb, pr.tb) = (sb, tb);
        uint256 pairFeeBps = ((pr.sb + pr.tb) * WAD) / _effBand().target;
        pr.fee = pr.stockOut.mulDivUp(pairFeeBps, BPS);
    }

    // =====================================================================
    // Keeper (permissionless)
    // =====================================================================

    /// @dev Amounts moved by one rebalance.
    struct Moves {
        uint256 spDebt;
        uint256 spStock;
        uint256 dexIn;
        uint256 dexOut;
    }

    /// @inheritdoc ILeveragePool
    function rebalance() external nonReentrant returns (uint256 levBefore, uint256 levAfter) {
        StockConfig memory cfg = _liveCfg();
        (uint256 P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        _accrue(cfg);
        M memory m = _load(P);
        if (_vDown(m.C, m.U, P) <= m.S) revert NoEquity();
        levBefore = _levDown(m.C, m.U, m.S, P);
        Band memory eb = _effBand();
        Zone zone = LeverageMath.zoneOf(levBefore, eb);
        if (zone == Zone.InBand) revert InBand();
        Moves memory mv;
        if (zone == Zone.Sell) {
            mv = _sellZone(cfg, m, eb.target);
        } else {
            mv = _buyZone(cfg, m, eb.target);
        }
        if (mv.spDebt == 0 && mv.dexIn == 0) revert NoRebalanceRoute();
        levAfter = _levDown(collateral, reserveBalance, _supply(dollarToken), P);
        _updateRate(cfg, P);
        emit Rebalanced(zone, P, mv.spDebt, mv.spStock, mv.dexIn, mv.dexOut, levBefore, levAfter);
    }

    /// @dev Sell zone: StabilityPool offset first, then at most one DEX chunk.
    function _sellZone(StockConfig memory cfg, M memory m, uint256 T) internal returns (Moves memory mv) {
        (mv.spDebt, mv.spStock) = _spOffset(cfg, m, T);
        if (
            _levDown(m.C, m.U, m.S, m.P) > T + LEV_TOLERANCE && cfg.dexRouter != address(0)
                && reserveAsset != address(0) && block.timestamp >= uint256(lastDexTime) + cfg.dexCooldown
        ) {
            (mv.dexIn, mv.dexOut) = _sellDex(cfg, m, T);
        }
    }

    /// @dev Sells bStock to the StabilityPool at the discount; updates `m` to the after-state.
    function _spOffset(StockConfig memory cfg, M memory m, uint256 T) internal returns (uint256 d, uint256 spStock) {
        uint256 disc = cfg.spDiscountBps;
        uint256 y = LeverageMath.sellSizeSp(m.C.mulDiv(m.P, WAD), _vDown(m.C, m.U, m.P) - m.S, T, disc);
        d = (y * (BPS - disc)) / BPS;
        uint256 avail = _spAvailable();
        if (d > avail) d = avail;
        if (d == 0) return (0, 0);
        spStock = FixedPointMathLib.fullMulDiv(d, WAD * BPS, m.P * (BPS - disc));
        if (spStock > m.C) revert InsufficientStock();
        m.C -= spStock;
        m.S -= d;
        collateral = m.C;
        _send(stock, stabilityPool, spStock);
        IStabilityPool(stabilityPool).offset(d, spStock);
        _burn(dollarToken, stabilityPool, d);
    }

    /// @dev Sells one chunk of bStock for the reserve on the DEX, with an oracle-bounded minimum.
    function _sellDex(StockConfig memory cfg, M memory m, uint256 T) internal returns (uint256 stockIn, uint256 out) {
        uint256 expo = m.C.mulDiv(m.P, WAD);
        uint256 te = T.mulDiv(_vDown(m.C, m.U, m.P) - m.S, WAD);
        if (expo <= te) return (0, 0);
        lastDexTime = uint64(block.timestamp);
        (stockIn, out) = PoolSwapLib.sellChunk(_route(cfg), stock, reserveAsset, expo - te, _chunk(cfg, m.P));
        // Amounts depend on the swap's output; the call is under the reentrancy guard.
        collateral = m.C - stockIn;
        reserveBalance = m.U + out;
    }

    /// @dev Buy zone: one DEX chunk from the reserve.
    function _buyZone(StockConfig memory cfg, M memory m, uint256 T) internal returns (Moves memory mv) {
        if (m.U == 0 || cfg.dexRouter == address(0) || block.timestamp < uint256(lastDexTime) + cfg.dexCooldown) {
            revert NoRebalanceRoute();
        }
        uint256 expo = m.C.mulDiv(m.P, WAD);
        uint256 te = T.mulDiv(_vDown(m.C, m.U, m.P) - m.S, WAD);
        lastDexTime = uint64(block.timestamp);
        (mv.dexIn, mv.dexOut) = PoolSwapLib.buyChunk(
            _route(cfg), reserveAsset, stock, te > expo ? te - expo : 0, m.U * reserveScale, _chunk(cfg, m.P)
        );
        if (mv.dexIn == 0) revert NoRebalanceRoute();
        reserveBalance = m.U - mv.dexIn;
        collateral = m.C + mv.dexOut;
    }

    function _chunk(StockConfig memory cfg, uint256 P) internal view returns (PoolSwapLib.Chunk memory) {
        return PoolSwapLib.Chunk({
            price: P, maxChunkUsd: cfg.maxDexChunkUsd, slipBps: cfg.maxSlippageBps, reserveScale: reserveScale
        });
    }

    /// @inheritdoc ILeveragePool
    function accrue() external nonReentrant {
        if (settled) return;
        StockConfig memory cfg = _cfg();
        _accrue(cfg);
        if (seeded) _updateRateAnyAge(cfg);
        _observe(cfg);
    }

    /// @inheritdoc ILeveragePool
    function pokePrice() external nonReentrant {
        if (settled) return;
        _observe(_cfg());
    }

    /// @notice Treasury bStock fees parked because the fee recipient rejected them; retried with every fee.
    function treasuryFeesOwed() external view returns (uint256) {
        return _feesOwed[0];
    }

    /// @inheritdoc ILeveragePool
    function setOperatorBlocked(bool blocked) external {
        operatorBlocked[msg.sender] = blocked;
        emit OperatorBlocked(msg.sender, blocked);
    }

    /// @inheritdoc ILeveragePool
    /// @dev Pays out the whole market once. Treasury fees parked in `_feesOwed` are not part of `collateral`
    ///      and stay in the pool.
    function settle(address to, uint256 priceOverride) external nonReentrant {
        if (msg.sender != registry) revert NotRegistry();
        StockConfig memory cfg = _liveCfg();
        _accrue(cfg);
        uint256 P = priceOverride;
        if (P == 0) (P,) = _guardedPrice(cfg, cfg.mintMaxAge);
        M memory m = _load(P);
        settled = true;
        collateral = 0;
        reserveBalance = 0;
        _send(stock, to, m.C);
        _send(reserveAsset, to, m.U);
        ISettlementVault(to).onSettle(stock, reserveAsset, m.C, m.U, m.S, m.X, P);
        emit Settled(to, m.C, m.U, m.S, m.X, P);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc ILeveragePool
    function state() external view returns (PoolState memory s) {
        StockConfig memory cfg = _cfg();
        (bool ok, uint256 P, uint256 at, bool guardOk) = PriceGuardLib.peek(_guard, PriceGuardLib.paramsOf(cfg), stock);
        s.priceUpdatedAt = at;
        s.collateral = collateral;
        s.reserveBalance = reserveBalance;
        s.dollarSupply = _supply(dollarToken);
        s.leverageSupply = _supply(leverageToken);
        s.fundingRate = fundingRate;
        s.effBand = _effBand();
        s.nav = s.leverageSupply == 0 ? initialNav : 0;
        if (!ok) return s;
        s.price = P;
        uint256 v = _vDown(s.collateral, s.reserveBalance, P);
        s.valueUsd = v;
        s.equityUsd = int256(v) - int256(s.dollarSupply);
        if (s.leverageSupply > 0 && s.equityUsd > 0) s.nav = uint256(s.equityUsd).mulDiv(WAD, s.leverageSupply);
        s.leverage = _levDown(s.collateral, s.reserveBalance, s.dollarSupply, P);
        s.backing = s.dollarSupply == 0 ? type(uint256).max : v.mulDiv(WAD, s.dollarSupply);
        s.zone = LeverageMath.zoneOf(s.leverage, s.effBand);
        uint256 age = block.timestamp - at;
        s.mintPriceFresh = guardOk && age <= cfg.mintMaxAge;
        s.redeemPriceFresh = guardOk && age <= cfg.redeemMaxAge;
        s.priceJumpPending = !guardOk;
    }

    /// @inheritdoc ILeveragePool
    function effectiveBand() external view returns (Band memory) {
        return _effBand();
    }

    /// @inheritdoc ILeveragePool
    function lastGoodPrice() external view returns (uint256) {
        return _guard.lastGoodPrice;
    }

    /// @inheritdoc ILeveragePool
    function lastMultiplier() external view returns (uint256) {
        return _guard.lastMultiplier;
    }

    /// @inheritdoc ILeveragePool
    function jumpPrice() external view returns (uint256) {
        return _guard.jumpPrice;
    }

    /// @inheritdoc ILeveragePool
    function jumpSeenAt() external view returns (uint256) {
        return _guard.jumpSeenAt;
    }

    /// @inheritdoc ILeveragePool
    function isOperatorFor(address op, address account) public view returns (bool) {
        return op != address(0) && op == operator && !operatorBlocked[account];
    }

    /// @inheritdoc ILeveragePool
    function mintCap() public view returns (uint256) {
        uint256 cap = IRiskConfig(riskConfig).maxMarketValueUsd(stock);
        return capacityUsd < cap ? capacityUsd : cap;
    }

    // =====================================================================
    // Internals: funding, fees, price guard
    // =====================================================================

    /// @dev Funding accrual (SPEC-CORE §3.5).
    function _accrue(StockConfig memory cfg) internal {
        uint256 dt = block.timestamp - lastAccrual;
        if (dt == 0) return;
        lastAccrual = uint64(block.timestamp);
        uint256 rate = fundingRate;
        uint256 S = _supply(dollarToken);
        if (rate == 0 || S == 0 || _spDeposits() == 0) return;
        uint256 amount = LeverageMath.fundingAmount(S, rate, dt);
        (bool ok, uint256 P) = _tryPrice(cfg);
        if (ok) {
            uint256 v = _vDown(collateral, reserveBalance, P);
            if (v <= S) {
                fundingRate = 0;
                emit FundingRateUpdated(type(uint256).max, 0);
                return;
            }
            if (amount > v - S) amount = v - S;
        }
        if (amount == 0) return;
        uint256 toTreas = (amount * _fees().fundingTreasuryBps) / BPS;
        uint256 toStake = amount - toTreas;
        if (toStake > 0) {
            _mint(dollarToken, stabilityPool, toStake);
            IStabilityPool(stabilityPool).notifyReward(toStake);
        }
        if (toTreas > 0) _mint(dollarToken, _feeRecipient(), toTreas);
        emit FundingAccrued(dt, rate, amount, toStake, toTreas);
    }

    /// @dev Sets the funding rate from the post-operation leverage at `P`.
    function _updateRate(StockConfig memory, uint256 P) internal {
        uint256 lev = _levDown(collateral, reserveBalance, _supply(dollarToken), P);
        uint256 rate = LeverageMath.fundingRate(lev, _effBand(), ITreasury(treasury).fundingCurve());
        if (rate != fundingRate) {
            fundingRate = uint64(rate);
            emit FundingRateUpdated(lev, rate);
        }
    }

    /// @dev Updates the rate at a price of any age; keeps the old rate when no price can be read.
    function _updateRateAnyAge(StockConfig memory cfg) internal {
        (bool ok, uint256 P) = _tryPrice(cfg);
        if (ok) _updateRate(cfg, P);
    }

    /// @dev xSTOCK mint and redeem fees, in bStock (SPEC-CORE §3.6).
    function _payFees(uint256 fee, uint256 stakerBps, uint256 treasuryBps) internal {
        if (fee == 0) return;
        (uint256 stakerPart, uint256 treasuryPart) =
            PoolSwapLib.payFees(_feesOwed, stock, stabilityPool, _feeRecipient(), fee, stakerBps, treasuryBps);
        emit FeesPaid(stakerPart, treasuryPart);
    }

    /// @dev Fresh price that also passes the price-jump guard (SPEC-CORE §2). Accepts and records it.
    function _guardedPrice(StockConfig memory cfg, uint256 maxAge) internal returns (uint256 P, uint256 age) {
        return PriceGuardLib.guardedPrice(_guard, PriceGuardLib.paramsOf(cfg), stock, maxAge);
    }

    // =====================================================================
    // Internals: valuation and helpers (SPEC-CORE §3.7)
    // =====================================================================

    function _observe(StockConfig memory cfg) internal {
        PriceGuardLib.observe(_guard, PriceGuardLib.paramsOf(cfg), stock);
    }

    /// @dev Latest price of any age; `ok = false` instead of reverting.
    function _tryPrice(StockConfig memory cfg) internal view returns (bool ok, uint256 P) {
        (ok, P,) = PriceGuardLib.tryRead(cfg.feed, cfg.feedDecimals, cfg.uiScaled, stock);
    }

    /// @dev Config for the state-changing functions; the one place that blocks them after settlement.
    function _liveCfg() internal view returns (StockConfig memory) {
        if (settled) revert MarketSettled();
        return _cfg();
    }

    function _cfg() internal view returns (StockConfig memory) {
        return IRiskConfig(riskConfig).config(stock);
    }

    function _effBand() internal view returns (Band memory) {
        return LeverageMath.effectiveBand(_band, IRiskConfig(riskConfig).effectiveCeiling(stock));
    }

    function _paused() internal view returns (bool) {
        return IMarketRegistry(registry).mintsPaused(address(this));
    }

    function _supply(address token) internal view returns (uint256) {
        return IMarketToken(token).totalSupply();
    }

    function _load(uint256 P) internal view returns (M memory m) {
        m = M({P: P, C: collateral, U: reserveBalance, S: _supply(dollarToken), X: _supply(leverageToken)});
    }

    /// @dev V rounded down: C * P / WAD (down) + U * reserveScale.
    function _vDown(uint256 C, uint256 U, uint256 P) internal view returns (uint256) {
        return C.mulDiv(P, WAD) + U * reserveScale;
    }

    /// @dev V rounded up.
    function _vUp(uint256 C, uint256 U, uint256 P) internal view returns (uint256) {
        return C.mulDivUp(P, WAD) + U * reserveScale;
    }

    /// @dev L(down) = exp(down) * WAD / E(up); max when E(up) <= 0.
    function _levDown(uint256 C, uint256 U, uint256 S, uint256 P) internal view returns (uint256) {
        return LeverageMath.leverage(C.mulDiv(P, WAD), int256(_vUp(C, U, P)) - int256(S), false);
    }

    /// @dev L(up) = ceil(exp(up) * WAD / E(down)); max when E(down) <= 0.
    function _levUp(uint256 C, uint256 U, uint256 S, uint256 P) internal view returns (uint256) {
        return LeverageMath.leverage(C.mulDivUp(P, WAD), int256(_vDown(C, U, P)) - int256(S), true);
    }

    function _mint(address token, address to, uint256 amount) internal {
        IMarketToken(token).mint(to, amount);
    }

    function _burn(address token, address from, uint256 amount) internal {
        IMarketToken(token).burn(from, amount);
    }

    function _fees() internal view returns (FeeSchedule memory) {
        return ITreasury(treasury).fees();
    }

    function _feeRecipient() internal view returns (address) {
        return ITreasury(treasury).feeRecipient();
    }

    function _spDeposits() internal view returns (uint256) {
        return IStabilityPool(stabilityPool).totalDeposits();
    }

    function _spAvailable() internal view returns (uint256) {
        return IStabilityPool(stabilityPool).availableForOffset();
    }

    function _route(StockConfig memory cfg) internal pure returns (PoolSwapLib.Route memory) {
        return PoolSwapLib.Route({
            kind: cfg.dexKind, router: cfg.dexRouter, mid: cfg.dexMid, fee1: cfg.dexFee1, fee2: cfg.dexFee2
        });
    }

    function _onlyLeverageMinter() internal view {
        if (!leverageOpen && msg.sender != leverageMinter) revert NotLeverageMinter();
    }

    /// @dev Exit checks shared by xSTOCK redeems: market open, amount within supply, dead shares kept.
    function _checkExit(uint256 X, uint256 xIn) internal view {
        if (X == 0) revert MarketClosed();
        if (xIn > X) revert BadParam();
        if (leverageOpen && X - xIn < DEAD_SHARES) revert BadParam();
    }

    /// @dev Sends `amount` of `token` (skips 0).
    function _send(address token, address to, uint256 amount) internal {
        if (amount > 0) SafeTransferLib.safeTransfer(token, to, amount);
    }

    function _checkMin(uint256 out, uint256 min) internal pure {
        if (out < min) revert Slippage(out, min);
    }

    /// @dev Pulls exactly `amount` of `token` from the caller (balance-delta check).
    function _pull(address token, uint256 amount) internal {
        uint256 before = SafeTransferLib.balanceOf(token, address(this));
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), amount);
        if (SafeTransferLib.balanceOf(token, address(this)) - before != amount) revert TransferAmountMismatch();
    }

    /// @dev BSC supports transient storage (Cancun), so the guard is transient on every chain.
    function _useTransientReentrancyGuardOnlyOnMainnet() internal pure override returns (bool) {
        return false;
    }
}
