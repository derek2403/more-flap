// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";
import {EnumerableSetLib} from "solady/utils/EnumerableSetLib.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {LauncherFactoryBase} from "../flap/LauncherFactoryBase.sol";
import {IPortal} from "../flap/IPortal.sol";
import {LauncherDataSchema, FieldDescriptor} from "../flap/IVaultSchemas.sol";
import {LaunchVaultAddresses} from "../flap/LaunchVaultAddresses.sol";

import {Tier, WAD, BPS, StockConfig} from "../core/MoreTypes.sol";
import {OracleLib} from "../libraries/OracleLib.sol";
import {IRiskConfig} from "../interfaces/IRiskConfig.sol";
import {IMarketRegistry} from "../interfaces/IMarketRegistry.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {IMarketCreatorAuthority} from "../interfaces/IMarketCreatorAuthority.sol";
import {IAggregatorV3} from "../interfaces/IAggregatorV3.sol";

import "./LaunchTypes.sol";
import {LaunchMath} from "./LaunchMath.sol";
import {CloneAddress} from "./CloneAddress.sol";
import {IFlapConfig, QuotePrice} from "./interfaces/IFlapConfig.sol";
import {IPortalReads, GraduationFloorParams} from "./interfaces/IPortalReads.sol";
import {IMarketLauncher} from "./interfaces/IMarketLauncher.sol";
import {IMarketVaultFactory} from "./interfaces/IMarketVaultFactory.sol";
import {IMarketLauncherFactory} from "./interfaces/IMarketLauncherFactory.sol";

/// @title MarketLauncherFactory
/// @notice The only contract the Flap Portal calls to start a MORE launch (SPEC-FLAP §3). One factory for every
///         whitelisted bStock. Immutable: no owner, no pause, no fee withdrawal. Its only privileged functions
///         are the bStock whitelist and the launcher beacon upgrade, both Flap Guardian only.
contract MarketLauncherFactory is
    LauncherFactoryBase,
    ReentrancyGuardTransient,
    IMarketCreatorAuthority,
    IMarketLauncherFactory
{
    using EnumerableSetLib for EnumerableSetLib.AddressSet;
    using FixedPointMathLib for uint256;

    /// @notice Constructor arguments (SPEC-FLAP §3.2).
    struct FactoryInit {
        address hub;
        address guardian;
        address registry;
        address riskConfig;
        address treasury;
        address flapConfig;
        address vaultFactory;
        address launcherImpl;
        address tokenImpl;
        uint32 taxDuration;
        uint16 maxTaxBps;
        uint16 minPoolShareBps;
        uint16 maxPoolShareBps;
        uint8 supplyMultiple;
        bool commissionOn;
        uint32 upgradeDelay;
        address[] initialStocks;
    }

    /// @dev Creation figures at today's prices (SPEC-FLAP §3.4 step 10).
    struct Mins {
        uint256 price;
        uint256 supply;
        uint256 usdMin0;
        uint256 backing;
        uint256 quote;
        uint256 fee;
        uint256 qMkt;
        uint256 qFlap;
        uint8 qDec;
    }

    address public immutable hub;
    address public immutable guardian;
    address public immutable registry;
    address public immutable riskConfig;
    address public immutable treasury;
    address public immutable flapConfig;
    address public immutable vaultFactory;
    address public immutable tokenImpl;
    address public immutable beacon;
    uint32 public immutable taxDuration;
    uint16 public immutable maxTaxBps;
    uint16 public immutable minPoolShareBps;
    uint16 public immutable maxPoolShareBps;
    uint8 public immutable supplyMultiple;
    bool public immutable commissionOn;
    uint32 public immutable upgradeDelay;

    EnumerableSetLib.AddressSet internal _whitelist;
    address[] internal _launchers;
    /// @inheritdoc IMarketLauncherFactory
    mapping(address => bool) public isLauncher;
    /// @notice Launcher that opened `token`.
    mapping(address => address) public launcherOfToken;
    /// @notice Market token of `launcher`, 0 before open.
    mapping(address => address) public tokenOfLauncher;
    /// @notice Launcher that used the Flap `salt`.
    mapping(bytes32 => address) public launcherOfSalt;
    /// @notice Queued launcher implementation (only when `upgradeDelay > 0`).
    address public pendingImpl;
    /// @notice When `pendingImpl` may be applied.
    uint256 public pendingAt;

    event LauncherCreated(
        address indexed launcher,
        address indexed creator,
        address indexed stock,
        Tier tier,
        bytes32 salt,
        address quoteToken,
        uint256 capacityUsd,
        uint256 initialNav,
        uint16 taxBps
    );
    event StockWhitelisted(address indexed stock, bool allowed);
    event FlapLauncherImplementationUpgraded(address implementation);
    event LauncherUpgradeQueued(address implementation, uint256 readyAt);
    event LaunchOpenedRecorded(address indexed launcher, address indexed token);

    error InvalidData();
    error StockNotAllowed(address stock);
    error MintsPaused();
    error BadString();
    error BadSymbol();
    error BadSalt();
    error QuoteNotAllowed(address quote);
    error NoRoute();
    error BadTax(uint16 bps);
    error BadWindow();
    error BadCapacity();
    error CapacityTooSmall();
    error BackingTooSmall(uint256 have, uint256 need);
    error QuoteBudgetShort(uint256 have, uint256 need);
    error FeeBudgetShort(uint256 have, uint256 need);
    error PoolShareOutOfRange(uint256 poolToken, uint256 totalSupply);
    error StalePrice(uint256 age, uint256 maxAge);
    error ZeroAmount();
    error ZeroAddress();
    error BadValue(uint256 got, uint256 expected);
    error NotLauncher(address account);
    error AlreadyRecorded();
    error VaultFactoryMismatch();
    error UpgradeNotReady(uint256 readyAt);
    error BadSetting();
    error FactoryNotEnabled();

    /// @param i Factory settings; `i.vaultFactory` must already name this factory as its `launcherFactory`.
    constructor(FactoryInit memory i) {
        if (
            i.hub == address(0) || i.guardian == address(0) || i.registry == address(0) || i.riskConfig == address(0)
                || i.treasury == address(0) || i.flapConfig == address(0) || i.vaultFactory == address(0)
                || i.launcherImpl == address(0) || i.tokenImpl == address(0)
        ) revert ZeroAddress();
        if (IMarketVaultFactory(i.vaultFactory).launcherFactory() != address(this)) revert VaultFactoryMismatch();
        // Review fix: the launcher side must use the same Portal and Guardian as Flap's chain registry, which the
        // vault factory and the vaults use, so control can never split between two Guardians.
        if (i.hub != LaunchVaultAddresses.hub() || i.guardian != LaunchVaultAddresses.guardian()) revert BadSetting();
        if (i.taxDuration == 0 || i.maxTaxBps < MIN_TAX_BPS || i.maxTaxBps > 1000) revert BadSetting();
        if (i.minPoolShareBps > i.maxPoolShareBps || i.maxPoolShareBps > 9000) revert BadSetting();
        if (i.supplyMultiple < 2 || i.supplyMultiple > 10) revert BadSetting();
        hub = i.hub;
        guardian = i.guardian;
        registry = i.registry;
        riskConfig = i.riskConfig;
        treasury = i.treasury;
        flapConfig = i.flapConfig;
        vaultFactory = i.vaultFactory;
        tokenImpl = i.tokenImpl;
        taxDuration = i.taxDuration;
        maxTaxBps = i.maxTaxBps;
        minPoolShareBps = i.minPoolShareBps;
        maxPoolShareBps = i.maxPoolShareBps;
        supplyMultiple = i.supplyMultiple;
        commissionOn = i.commissionOn;
        upgradeDelay = i.upgradeDelay;
        beacon = address(new UpgradeableBeacon(address(this), i.launcherImpl));
        for (uint256 k; k < i.initialStocks.length; ++k) {
            _addStock(i.initialStocks[k], i.riskConfig);
        }
    }

    // =====================================================================
    // Flap (LauncherFactoryBase)
    // =====================================================================

    /// @inheritdoc LauncherFactoryBase
    function launcherDataSchema() external pure override returns (LauncherDataSchema memory s) {
        s.description = "MORE market launch. Pick a whitelisted bStock and a tier (0 = 1.5x, 1 = 2x). Leverage side "
            "and dollar side escrow the bStock; at open the leverage side receives the market token and the dollar "
            "side receives staked sUSD. The creator pays the Flap lock fee, the pool quote, the bStock backing of the "
            "pool's market tokens and a 1% launch fee; unused amounts are returned. Creation needs a bStock approval "
            "to this factory, so use the MORE Mini App to create.";
        FieldDescriptor[] memory f = new FieldDescriptor[](15);
        f[0] = FieldDescriptor("stock", "address", "whitelisted bStock", 0);
        f[1] = FieldDescriptor("tier", "uint16", "0 = 1.5x, 1 = 2x", 0);
        f[2] = FieldDescriptor("name", "string", "token name, 1-32 bytes", 0);
        f[3] = FieldDescriptor("symbol", "string", "1-16 characters A-Z 0-9", 0);
        f[4] = FieldDescriptor("meta", "string", "metadata CID", 0);
        f[5] = FieldDescriptor("salt", "bytes32", "vanity salt (token address ends 7777)", 0);
        f[6] = FieldDescriptor("quoteToken", "address", "pool quote, 0x0 = BNB", 0);
        f[7] = FieldDescriptor("quoteBudget", "uint256", "most pool quote the creator pays", 18);
        f[8] = FieldDescriptor("backingStock", "uint256", "bStock backing budget", 18);
        f[9] = FieldDescriptor("feeStock", "uint256", "bStock launch-fee budget", 18);
        f[10] = FieldDescriptor("capacityUsd", "uint256", "market value cap in USD", 18);
        f[11] = FieldDescriptor("initialNav", "uint256", "opening NAV in USD", 18);
        f[12] = FieldDescriptor("taxBps", "uint16", "buy and sell tax in bps (100-300)", 0);
        f[13] = FieldDescriptor("window", "uint256", "escrow window in seconds (14400-1209600)", 0);
        f[14] = FieldDescriptor("value", "msg.value", "lock fee + quote budget (BNB); not ABI-encoded", 18);
        s.fields = f;
    }

    /// @inheritdoc LauncherFactoryBase
    /// @dev Guardian only. With `upgradeDelay > 0` the upgrade is queued and applied by `applyUpgrade`.
    function upgradeVaultImplementation(address newImplementation) external override onlyGuardian {
        if (newImplementation == address(0)) revert ZeroAddress();
        if (upgradeDelay == 0) {
            UpgradeableBeacon(beacon).upgradeTo(newImplementation);
            emit FlapLauncherImplementationUpgraded(newImplementation);
        } else {
            pendingImpl = newImplementation;
            pendingAt = block.timestamp + upgradeDelay;
            emit LauncherUpgradeQueued(newImplementation, pendingAt);
        }
    }

    /// @notice Applies a queued launcher upgrade after `upgradeDelay`. Guardian only.
    function applyUpgrade() external onlyGuardian {
        address impl = pendingImpl;
        if (impl == address(0) || block.timestamp < pendingAt) revert UpgradeNotReady(pendingAt);
        pendingImpl = address(0);
        pendingAt = 0;
        UpgradeableBeacon(beacon).upgradeTo(impl);
        emit FlapLauncherImplementationUpgraded(impl);
    }

    /// @dev Called by `newLauncher` (Portal only). Checks everything before deploying (SPEC-FLAP §3.4).
    function _newLauncher(address creator, bytes calldata data) internal override nonReentrant returns (address l) {
        LaunchConfig memory c = abi.decode(data, (LaunchConfig));
        if (keccak256(abi.encode(c)) != keccak256(data)) revert InvalidData();
        uint16 feeBps = ITreasury(treasury).fees().launchFeeBps;
        Mins memory m = _checkConfig(c, feeBps);
        uint256 expected = IPortal(hub).SALT_LOCK_FEE() + (c.quoteToken == address(0) ? c.quoteBudget : 0);
        if (msg.value != expected) revert BadValue(msg.value, expected);

        l = LibClone.deployDeterministicERC1967BeaconProxy(beacon, keccak256(abi.encode(creator, c.salt)));
        isLauncher[l] = true;
        launcherOfSalt[c.salt] = l;
        _launchers.push(l);

        // Creator deposits go straight into the launcher, which checks the balances in `initialize`.
        uint256 stockAmt = c.backingStock + c.feeStock;
        if (c.quoteToken == c.stock) {
            stockAmt += c.quoteBudget;
        } else if (c.quoteToken != address(0) && c.quoteBudget > 0) {
            SafeTransferLib.safeTransferFrom(c.quoteToken, creator, l, c.quoteBudget);
        }
        SafeTransferLib.safeTransferFrom(c.stock, creator, l, stockAmt);
        uint256 ratio =
            m.usdMin0.fullMulDiv(WAD * (BPS + OPEN_FLOOR_HEADROOM_BPS), c.initialNav * BPS).fullMulDiv(WAD, m.supply);
        IMarketLauncher(l).initialize{value: msg.value}(hub, creator, c, feeBps, m.price, ratio);
        emit LauncherCreated(l, creator, c.stock, c.tier, c.salt, c.quoteToken, c.capacityUsd, c.initialNav, c.taxBps);
    }

    /// @dev SPEC-FLAP §3.4 steps 2-10.
    function _checkConfig(LaunchConfig memory c, uint16 feeBps) internal view returns (Mins memory m) {
        if (!_whitelist.contains(c.stock) || !IRiskConfig(riskConfig).isListed(c.stock)) {
            revert StockNotAllowed(c.stock);
        }
        IMarketRegistry reg = IMarketRegistry(registry);
        if (reg.globalMintPaused() || reg.stockMintPaused(c.stock)) revert MintsPaused();
        // The live Portal lets a disabled launcher factory create launchers (fork FT-19); such a launch could
        // never open (blocker 17), so it is refused here (BUILD-NOTES).
        (bool enabled,) = IPortalReads(hub).launcherFactoryMultiplier(address(this));
        if (!enabled) revert FactoryNotEnabled();
        uint256 nl = bytes(c.name).length;
        uint256 ml = bytes(c.meta).length;
        if (nl == 0 || nl > 32 || ml == 0 || ml > 128) revert BadString();
        _checkSymbol(c.symbol);
        if (c.salt == bytes32(0) || uint16(uint160(predictToken(c.salt))) != 0x7777) revert BadSalt();
        if (launcherOfSalt[c.salt] != address(0)) revert BadSalt();
        _checkQuote(c.quoteToken, c.stock);
        if (c.taxBps < MIN_TAX_BPS || c.taxBps > maxTaxBps) revert BadTax(c.taxBps);
        if (c.window < MIN_WINDOW || c.window > MAX_WINDOW) revert BadWindow();
        if (c.initialNav < NAV_MIN || c.initialNav > NAV_MAX) revert BadCapacity();
        if (c.capacityUsd < MIN_CAPACITY_USD || c.capacityUsd > IRiskConfig(riskConfig).maxMarketValueUsd(c.stock)) {
            revert BadCapacity();
        }
        m = _mins(c.stock, c.capacityUsd, c.initialNav, c.quoteToken, feeBps, true);
        if (c.backingStock < m.backing) revert BackingTooSmall(c.backingStock, m.backing);
        if (c.quoteBudget < m.quote) revert QuoteBudgetShort(c.quoteBudget, m.quote);
        if (c.feeStock < m.fee) revert FeeBudgetShort(c.feeStock, m.fee);
        uint256 t = c.tier == Tier.X2 ? 2e18 : 1.5e18;
        // At least half of the capacity stays for contributors.
        if (m.usdMin0.fullMulDiv(t, WAD) > c.capacityUsd / 2) revert CapacityTooSmall();
        uint256 poolTok0 = m.usdMin0.fullMulDiv(WAD, c.initialNav);
        if (poolTok0 * BPS < m.supply * minPoolShareBps || poolTok0 * BPS > m.supply * maxPoolShareBps) {
            revert PoolShareOutOfRange(poolTok0, m.supply);
        }
    }

    /// @dev Quote enabled here and at the Portal, a bStock quote only for its own market, and a route.
    function _checkQuote(address q, address stock) internal view {
        IFlapConfig fc = IFlapConfig(flapConfig);
        if (!fc.isQuoteSupported(q)) revert QuoteNotAllowed(q);
        if (!fc.quotePrice(q).enabled && q != stock) revert QuoteNotAllowed(q);
        (bool en, uint256 qFlap) = IPortalReads(hub).launchQuoteConfig(0, q);
        if (!en || qFlap == 0) revert QuoteNotAllowed(q);
        if (!fc.hasRoute(q, stock)) revert NoRoute();
    }

    /// @dev Creation minimums; with `fresh`, both prices must be fresh.
    function _mins(address stock, uint256 capacityUsd, uint256 nav, address q, uint16 feeBps, bool fresh)
        internal
        view
        returns (Mins memory m)
    {
        if (nav < NAV_MIN || nav > NAV_MAX) revert BadCapacity();
        m.supply = uint256(supplyMultiple).fullMulDiv(capacityUsd * WAD, nav);
        if (m.supply < MIN_SUPPLY || m.supply > MAX_SUPPLY) revert BadCapacity();
        _prices(m, stock, q, fresh);
        (, m.qFlap) = IPortalReads(hub).launchQuoteConfig(0, q);
        if (m.qFlap == 0) revert QuoteNotAllowed(q);
        GraduationFloorParams memory gp = GraduationFloorParams({
            quoteToken: q,
            quotePriceUsd: m.qFlap,
            poolQuote: 1,
            poolToken: 1,
            totalSupply: m.supply,
            vaultFactory: vaultFactory
        });
        uint16 mult = _multiplier(gp);
        m.usdMin0 = LaunchMath.poolUsdMin(m.supply, nav, m.qMkt, m.qFlap, mult);
        (m.backing, m.quote, m.fee) =
            LaunchMath.creationMinimums(m.usdMin0, m.price, m.qMkt, m.qDec, capacityUsd, feeBps);
    }

    /// @dev Flap's floor multiplier as the Portal applies it to this factory's launches: the vault factory's when
    ///      Flap enabled it, else this launcher factory's when enabled, else 1x (review fix: `graduationFloorV2`
    ///      alone has no launcher and returns 1x when only the launcher factory is enabled).
    function _multiplier(GraduationFloorParams memory gp) internal view returns (uint16) {
        IPortalReads portal = IPortalReads(hub);
        (bool vfOn,) = portal.vaultFactoryMultiplier(vaultFactory);
        if (vfOn) return portal.graduationFloorV2(gp).multiplierBps;
        (bool lfOn, uint16 lfMult) = portal.launcherFactoryMultiplier(address(this));
        return lfOn ? lfMult : uint16(BPS);
    }

    /// @dev bStock and quote prices (and the quote's decimals); with `fresh`, ages are checked.
    function _prices(Mins memory m, address stock, address q, bool fresh) internal view {
        StockConfig memory cfg = IRiskConfig(riskConfig).config(stock);
        uint256 at;
        (m.price, at) = OracleLib.read(cfg, stock);
        if (fresh && block.timestamp - at > cfg.mintMaxAge) revert StalePrice(block.timestamp - at, cfg.mintMaxAge);
        IFlapConfig fc = IFlapConfig(flapConfig);
        (m.qMkt, at) = fc.quoteUsd(q, stock);
        uint256 qMax = cfg.mintMaxAge;
        m.qDec = 18;
        if (q != stock) {
            QuotePrice memory qp = fc.quotePrice(q);
            qMax = qp.maxAge;
            m.qDec = qp.quoteDecimals;
        }
        if (fresh && block.timestamp - at > qMax) revert StalePrice(block.timestamp - at, qMax);
    }

    function _checkSymbol(string memory symbol) internal pure {
        bytes memory b = bytes(symbol);
        if (b.length == 0 || b.length > 16) revert BadSymbol();
        for (uint256 i; i < b.length; ++i) {
            bytes1 ch = b[i];
            if (!((ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9"))) revert BadSymbol();
        }
    }

    function _getHub() internal view override returns (address) {
        return hub;
    }

    function _getGuardian() internal view override returns (address) {
        return guardian;
    }

    // =====================================================================
    // Whitelist (Guardian only after deployment)
    // =====================================================================

    /// @notice Allows launches of `stock`. Guardian only; the stock must be listed in RiskConfig with 18 decimals.
    /// @param stock The bStock.
    function addStock(address stock) external onlyGuardian {
        _addStock(stock, riskConfig);
    }

    /// @notice Stops new launches of `stock` and blocks `open()` of its launches that have not opened (they can
    ///         then be aborted). Never touches an opened market. Guardian only.
    /// @param stock The bStock.
    function removeStock(address stock) external onlyGuardian {
        if (_whitelist.remove(stock)) emit StockWhitelisted(stock, false);
    }

    /// @inheritdoc IMarketLauncherFactory
    function isWhitelisted(address stock) external view returns (bool) {
        return _whitelist.contains(stock);
    }

    /// @notice Number of whitelisted stocks.
    function stockCount() external view returns (uint256) {
        return _whitelist.length();
    }

    /// @notice Whitelisted stock `i`.
    /// @param i Index.
    function stockAt(uint256 i) external view returns (address) {
        return _whitelist.at(i);
    }

    function _addStock(address stock, address rc) internal {
        if (stock == address(0) || !IRiskConfig(rc).isListed(stock)) revert StockNotAllowed(stock);
        (bool ok, bytes memory ret) = stock.staticcall(abi.encodeWithSelector(IAggregatorV3.decimals.selector));
        if (!ok || ret.length < 32 || abi.decode(ret, (uint256)) != 18) revert StockNotAllowed(stock);
        if (_whitelist.add(stock)) emit StockWhitelisted(stock, true);
    }

    // =====================================================================
    // Mini App pass-through (fixed approval spender; the factory never holds funds)
    // =====================================================================

    /// @notice Escrows `amount` bStock of the caller on `side` of `launcher`.
    /// @param launcher A launcher of this factory.
    /// @param side 0 = leverage, 1 = dollar.
    /// @param amount bStock amount.
    function escrow(address launcher, uint8 side, uint256 amount) external nonReentrant {
        if (!isLauncher[launcher]) revert NotLauncher(launcher);
        SafeTransferLib.safeTransferFrom(IMarketLauncher(launcher).stock(), msg.sender, launcher, amount);
        IMarketLauncher(launcher).depositFrom(msg.sender, side, amount);
    }

    /// @notice Creator top-up of a budget of `launcher` (0 backing, 1 fee, 2 quote). The launcher requires the
    ///         caller to be its creator and the launch to be before its deadline.
    /// @param launcher A launcher of this factory.
    /// @param kind Budget kind.
    /// @param amount Amount (for a native quote, `msg.value` must equal it).
    function topUp(address launcher, uint8 kind, uint256 amount) external payable nonReentrant {
        if (!isLauncher[launcher]) revert NotLauncher(launcher);
        IMarketLauncher l = IMarketLauncher(launcher);
        address token = kind == BUDGET_QUOTE ? l.quoteToken() : l.stock();
        if (token != address(0)) {
            if (msg.value != 0) revert BadValue(msg.value, 0);
            SafeTransferLib.safeTransferFrom(token, msg.sender, launcher, amount);
        }
        l.addBudgetFrom{value: msg.value}(msg.sender, kind, amount);
    }

    // =====================================================================
    // MarketRegistry creator authority and index
    // =====================================================================

    /// @inheritdoc IMarketCreatorAuthority
    function isMarketCreator(address account) external view returns (bool) {
        return isLauncher[account];
    }

    /// @inheritdoc IMarketLauncherFactory
    /// @dev By Design (SPEC-FLAP §7.13): only a launcher of this factory, once; it indexes its own token.
    function recordOpen(address token) external {
        if (!isLauncher[msg.sender]) revert NotLauncher(msg.sender);
        if (token == address(0)) revert ZeroAddress();
        if (tokenOfLauncher[msg.sender] != address(0) || launcherOfToken[token] != address(0)) {
            revert AlreadyRecorded();
        }
        tokenOfLauncher[msg.sender] = token;
        launcherOfToken[token] = msg.sender;
        emit LaunchOpenedRecorded(msg.sender, token);
    }

    /// @notice Number of launchers.
    function launcherCount() external view returns (uint256) {
        return _launchers.length;
    }

    /// @notice Launcher `i`.
    /// @param i Index.
    function launcherAt(uint256 i) external view returns (address) {
        return _launchers[i];
    }

    /// @notice Market token of launcher `i`, 0 before open.
    /// @param i Index.
    function tokenAt(uint256 i) external view returns (address) {
        return IMarketLauncher(_launchers[i]).token();
    }

    /// @notice MarketVault of launcher `i`, 0 before open.
    /// @param i Index.
    function vaultAt(uint256 i) external view returns (address) {
        return IMarketLauncher(_launchers[i]).vault();
    }

    /// @notice LeveragePool of launcher `i`, 0 before open.
    /// @param i Index.
    function poolAt(uint256 i) external view returns (address) {
        return IMarketLauncher(_launchers[i]).pool();
    }

    /// @notice Market token address the Portal will deploy for `salt`.
    /// @param salt Flap salt.
    function predictToken(bytes32 salt) public view returns (address) {
        return CloneAddress.predict(tokenImpl, salt, hub);
    }

    /// @notice Launcher address for `creator` and `salt`.
    /// @param creator The wallet calling the Portal.
    /// @param salt Flap salt.
    function predictLauncher(address creator, bytes32 salt) external view returns (address) {
        return LibClone.predictDeterministicAddressERC1967BeaconProxy(
            beacon, keccak256(abi.encode(creator, salt)), address(this)
        );
    }

    /// @notice Current launcher implementation.
    function beaconImplementation() external view returns (address) {
        return UpgradeableBeacon(beacon).implementation();
    }

    /// @inheritdoc IMarketLauncherFactory
    function launcherSettings() external view returns (LauncherSettings memory) {
        return LauncherSettings({
            registry: registry,
            riskConfig: riskConfig,
            treasury: treasury,
            flapConfig: flapConfig,
            vaultFactory: vaultFactory,
            tokenImpl: tokenImpl,
            guardian: guardian,
            taxDuration: taxDuration,
            minPoolShareBps: minPoolShareBps,
            maxPoolShareBps: maxPoolShareBps,
            supplyMultiple: supplyMultiple,
            commissionOn: commissionOn
        });
    }

    /// @notice Mini App form helper: creation minimums at the latest prices (no age check).
    /// @param stock The bStock.
    /// @param tier 0 = 1.5x, 1 = 2x.
    /// @param capacityUsd Market capacity (WAD).
    /// @param initialNav Opening NAV (WAD).
    /// @param quoteToken Pool quote.
    /// @return backing Smallest backing budget.
    /// @return quote Smallest quote budget.
    /// @return fee Smallest fee budget.
    /// @return totalSupply Market token supply.
    function minimums(address stock, uint8 tier, uint256 capacityUsd, uint256 initialNav, address quoteToken)
        external
        view
        returns (uint256 backing, uint256 quote, uint256 fee, uint256 totalSupply)
    {
        if (tier > 1) revert BadCapacity();
        Mins memory m =
            _mins(stock, capacityUsd, initialNav, quoteToken, ITreasury(treasury).fees().launchFeeBps, false);
        return (m.backing, m.quote, m.fee, m.supply);
    }
}
