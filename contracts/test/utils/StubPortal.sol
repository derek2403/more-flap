// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "solady/tokens/ERC20.sol";
import {CloneAddress} from "../../src/launch/CloneAddress.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IPortalTypes} from "../../src/flap/IPortal.sol";
import {Distribution, DistributionTarget} from "../../src/flap/Distribution.sol";
import {LauncherRecord, ILauncherFactory, ILauncherDescription} from "../../src/flap/ILauncher.sol";
import {IDirectLaunchVaultFactory} from "../../src/flap/ILaunchVaultSpec.sol";
import {IStrategy} from "../../src/flap/IStrategy.sol";
import {
    GraduationFloorParams,
    GraduationFloorResultV2,
    LaunchAllocationView
} from "../../src/launch/interfaces/IPortalReads.sol";
import {PackedFeeConfigV2} from "../../src/launch/interfaces/ITaxProcessor.sol";

/// @notice Plain ERC-20 the stub Portal clones at the predicted token address (no tax).
contract StubTaxToken is ERC20 {
    string internal _n;
    string internal _s;
    address public taxProcessor;
    address public mainPool;
    bool internal _init;

    function init(string calldata n, string calldata s, uint256 supply, address to, address proc, address pool_)
        external
    {
        require(!_init, "init");
        _init = true;
        _n = n;
        _s = s;
        taxProcessor = proc;
        mainPool = pool_;
        taxExpirationTime = block.timestamp + type(uint32).max;
        _mint(to, supply);
    }

    /// @dev Flap: launch time + taxDuration (the factory passes type(uint32).max).
    uint256 public taxExpirationTime;

    function name() public view override returns (string memory) {
        return _n;
    }

    function symbol() public view override returns (string memory) {
        return _s;
    }

    function _givePermit2InfiniteAllowance() internal pure override returns (bool) {
        return false;
    }
}

/// @notice Tax processor stand-in: `dispatch` pays its whole quote balance to the vault (ERC-20: transfer + ping).
contract StubTaxProcessor {
    address public vault;
    address public quote;
    uint16 public commissionBps;
    address public commissionReceiver;

    constructor(address vault_, address quote_, uint16 commissionBps_, address receiver_) {
        vault = vault_;
        quote = quote_;
        commissionBps = commissionBps_;
        commissionReceiver = receiver_;
    }

    function dispatch() external {
        if (quote == address(0)) {
            uint256 bal = address(this).balance;
            if (bal > 0) SafeTransferLib.safeTransferETH(vault, bal);
        } else {
            uint256 bal = SafeTransferLib.balanceOf(quote, address(this));
            if (bal > 0) SafeTransferLib.safeTransfer(quote, vault, bal);
            (bool ok,) = vault.call("");
            ok;
        }
    }

    function feeConfigV2() external view returns (PackedFeeConfigV2 memory c) {
        c.marketBps = 10_000;
        c.feeRate = 1000;
        c.commissionBps = commissionBps;
    }

    receive() external payable {}
}

/// @notice Token Dock router stand-in (etched at the TokenDockRouter address).
contract StubDock {
    mapping(address => mapping(address => uint256)) internal _bal;

    function deposit(address token, uint256 amount) external {
        SafeTransferLib.safeTransferFrom(token, msg.sender, address(this), amount);
        _bal[token][msg.sender] += amount;
    }

    function withdraw(address token, uint256 amount, address to) external {
        _bal[token][msg.sender] -= amount;
        SafeTransferLib.safeTransfer(token, to, amount);
    }

    function balanceOf(address token, address owner) external view returns (uint256) {
        return _bal[token][owner];
    }
}

/// @notice WETH9-style wrapped native token.
contract MockWETH is ERC20 {
    function name() public pure override returns (string memory) {
        return "Wrapped BNB";
    }

    function symbol() public pure override returns (string memory) {
        return "WBNB";
    }

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        SafeTransferLib.safeTransferETH(msg.sender, amount);
    }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }
}

/// @notice Pool Launch Portal stand-in for unit tests (TEST-PLAN §4), etched at the real Portal address so the
///         Flap base contracts resolve it. Same rules as the live Portal where MORE depends on them: salt lock by
///         the launcher, launch once, exact native value or exact ERC-20 allowance, the creation floor with the
///         vault-then-launcher-factory multiplier, `newVault` before the token exists, the token cloned at the
///         predicted address, and `initializeDistribution` with an exact allowance. `failAt` injects a revert.
contract StubPortal {
    uint256 public constant SALT_LOCK_FEE = 0.005 ether;

    struct Lock {
        address locker;
        uint8 kind;
        bool used;
    }

    struct FactoryCfg {
        bool enabled;
        uint16 mult;
    }

    mapping(bytes32 => Lock) internal _locks;
    mapping(address => address) public launcherFactoryOf;
    mapping(address => bool) public launched;
    mapping(address => bool) public quoteEnabled;
    mapping(address => uint256) public quotePrice;
    mapping(address => FactoryCfg) internal _lf;
    mapping(address => FactoryCfg) internal _vf;
    mapping(address => address) internal _vaultOf;
    mapping(address => address) internal _vfOf;
    mapping(address => LaunchAllocationView) internal _alloc;
    address public tokenImpl;
    uint256 public failAt;
    bool public creationPaused;

    event FlapNewLauncherCreated(address launcher, address factory, address creator, string description);
    event FlapDirectLaunched(address token, uint8 kind, address creator, bytes32 salt, bytes data);

    error LauncherFactoryNotEnabled();
    error FlapSaltLockedByAnotherUser();
    error LauncherAlreadyLaunched();
    error LaunchQuotePairNotEnabled(uint8 kind, address quote);
    error IncorrectNativeValue();
    error LaunchLiquidityTooLow(uint256 quoteUsdWad, uint256 requiredUsdWad);
    error AllowanceNotFullyConsumed();
    error ExcessiveRemainder();
    error InjectedFailure(uint256 step);
    error BadLockFee();

    // ---- test setters ----
    function setTokenImpl(address impl) external {
        tokenImpl = impl;
    }

    function setQuote(address q, bool enabled, uint256 priceUsd) external {
        quoteEnabled[q] = enabled;
        quotePrice[q] = priceUsd;
    }

    function setLauncherFactoryMultiplier(address f, uint16 m, bool enabled) external {
        _lf[f] = FactoryCfg(enabled, m);
    }

    function setVaultFactoryMultiplier(address f, uint16 m, bool enabled) external {
        _vf[f] = FactoryCfg(enabled, m);
    }

    function setFailAt(uint256 step) external {
        failAt = step;
    }

    function setCreationPaused(bool p) external {
        creationPaused = p;
    }

    /// @dev Registers any contract as a launcher of `factory` (for vault-factory shape tests).
    function registerLauncher(address launcher, address factory) external {
        launcherFactoryOf[launcher] = factory;
    }

    // ---- Portal surface ----
    function version() external pure returns (string memory) {
        return "v1.3.0";
    }

    function featureFlags() external view returns (uint256) {
        return creationPaused ? 1 : 0;
    }

    /// @dev Like the live Portal (fork FT-19, 2026-12-10): no enablement check here; the launch itself checks.
    function newLauncher(address factory, bytes calldata data) external payable returns (address launcher) {
        launcher = ILauncherFactory(factory).newLauncher{value: msg.value}(msg.sender, data);
        launcherFactoryOf[launcher] = factory;
        string memory d;
        try ILauncherDescription(launcher).description{gas: 200_000}() returns (string memory s) {
            if (bytes(s).length <= 4096) d = s;
        } catch {}
        emit FlapNewLauncherCreated(launcher, factory, msg.sender, d);
    }

    function lockSalt(bytes32 salt, uint8 kind) external payable {
        if (msg.value != SALT_LOCK_FEE) revert BadLockFee();
        if (_locks[salt].locker != address(0)) revert FlapSaltLockedByAnotherUser();
        _locks[salt] = Lock(msg.sender, kind, false);
    }

    function getSaltLock(bytes32 salt) external view returns (address, uint8, bool) {
        Lock memory l = _locks[salt];
        return (l.locker, l.kind, l.used);
    }

    function getLauncher(address launcher) external view returns (LauncherRecord memory) {
        return LauncherRecord(launcherFactoryOf[launcher]);
    }

    function launchQuoteConfig(uint8, address q) external view returns (bool, uint256) {
        return (quoteEnabled[q], quotePrice[q]);
    }

    function launcherFactoryMultiplier(address f) external view returns (bool, uint16) {
        return (_lf[f].enabled, _lf[f].mult);
    }

    function vaultFactoryMultiplier(address f) external view returns (bool, uint16) {
        return (_vf[f].enabled, _vf[f].enabled ? _vf[f].mult : 10_000);
    }

    function getLaunchVault(address token) external view returns (address, address) {
        return (_vaultOf[token], _vfOf[token]);
    }

    function getLaunchAllocation(address token) external view returns (LaunchAllocationView memory) {
        return _alloc[token];
    }

    function graduationFloorV2(GraduationFloorParams calldata p) public view returns (GraduationFloorResultV2 memory) {
        uint16 m = _vf[p.vaultFactory].enabled ? _vf[p.vaultFactory].mult : 10_000;
        return _floor(p, m);
    }

    function graduationFloorV2ForLauncher(GraduationFloorParams calldata p, address launcher)
        public
        view
        returns (GraduationFloorResultV2 memory)
    {
        address lf = launcherFactoryOf[launcher];
        uint16 m = _vf[p.vaultFactory].enabled ? _vf[p.vaultFactory].mult : (_lf[lf].enabled ? _lf[lf].mult : 10_000);
        return _floor(p, m);
    }

    function _floor(GraduationFloorParams calldata p, uint16 m)
        internal
        pure
        returns (GraduationFloorResultV2 memory r)
    {
        r.multiplierBps = m;
        r.quoteUsdWad = (p.poolQuote * p.quotePriceUsd) / 1e18;
        uint256 num = 750e18 * uint256(m) * p.totalSupply;
        uint256 den = 10_000 * p.poolToken;
        r.createFloorUsdWad = (num + den - 1) / den;
        r.floorUsdWad = (2 * num + den - 1) / den;
        r.meetsCreateFloor = r.quoteUsdWad >= r.createFloorUsdWad;
        r.meetsFloor = r.quoteUsdWad >= r.floorUsdWad;
    }

    function launchTaxTokenV2(
        IPortalTypes.CreateTaxTokenParams calldata p,
        Distribution calldata d,
        IPortalTypes.CreatorBuyParams calldata
    ) external payable returns (address token, address pool) {
        _maybeFail(1);
        address f = launcherFactoryOf[msg.sender];
        if (creationPaused && (f == address(0) || !_lf[f].enabled)) revert LauncherFactoryNotEnabled();
        if (launched[msg.sender]) revert LauncherAlreadyLaunched();
        launched[msg.sender] = true;
        Lock storage l = _locks[p.salt];
        if (l.locker != address(0) && l.locker != msg.sender) revert FlapSaltLockedByAnotherUser();
        l.used = true;
        if (!quoteEnabled[p.quoteToken]) revert LaunchQuotePairNotEnabled(0, p.quoteToken);
        _takeQuote(p);
        _checkFloor(p, msg.sender);

        token = CloneAddress.predict(tokenImpl, p.salt, address(this));
        (address vault, address vf) = _newVault(p, d, token);
        _maybeFail(3);
        require(_clone1167(tokenImpl, p.salt) == token, "predict");
        pool = address(uint160(uint256(keccak256(abi.encode(token, "pool")))));
        address proc = address(new StubTaxProcessor(vault, p.quoteToken, _commission(p), p.commissionReceiver));
        StubTaxToken(token).init(p.name, p.symbol, p.totalSupply, address(this), proc, pool);
        SafeTransferLib.safeTransfer(token, pool, p.poolToken);
        if (d.target == DistributionTarget.VAULT) {
            SafeTransferLib.safeApprove(token, vault, d.amount);
            IStrategy(vault).initializeDistribution(token, d.amount, d.configData, p.salt);
            if (ERC20(token).allowance(address(this), vault) != 0) revert AllowanceNotFullyConsumed();
        }
        if (p.totalSupply - p.poolToken - d.amount > 1e18) revert ExcessiveRemainder();
        _vaultOf[token] = vault;
        _vfOf[token] = vf;
        _alloc[token] = LaunchAllocationView(p.totalSupply, p.poolToken, p.poolQuote);
        _maybeFail(4);
        emit FlapDirectLaunched(token, 0, msg.sender, p.salt, p.extensionData);
    }

    function _takeQuote(IPortalTypes.CreateTaxTokenParams calldata p) internal {
        if (p.quoteToken == address(0)) {
            if (msg.value != p.poolQuote) revert IncorrectNativeValue();
        } else {
            if (msg.value != 0) revert IncorrectNativeValue();
            if (ERC20(p.quoteToken).allowance(msg.sender, address(this)) != p.poolQuote) {
                revert AllowanceNotFullyConsumed();
            }
            SafeTransferLib.safeTransferFrom(p.quoteToken, msg.sender, address(this), p.poolQuote);
        }
    }

    function _checkFloor(IPortalTypes.CreateTaxTokenParams calldata p, address launcher) internal view {
        address vf;
        for (uint256 i; i < p.feeConfigs.length; ++i) {
            if (p.feeConfigs[i].feeType == IPortalTypes.FeeSlotType.VAULT) {
                vf = abi.decode(p.feeConfigs[i].configData, (IPortalTypes.FeeConfigVault)).vaultFactory;
            }
        }
        GraduationFloorResultV2 memory r = this.graduationFloorV2ForLauncher(
            GraduationFloorParams(p.quoteToken, quotePrice[p.quoteToken], p.poolQuote, p.poolToken, p.totalSupply, vf),
            launcher
        );
        if (!r.meetsCreateFloor) revert LaunchLiquidityTooLow(r.quoteUsdWad, r.createFloorUsdWad);
    }

    function _newVault(IPortalTypes.CreateTaxTokenParams calldata p, Distribution calldata d, address token)
        internal
        returns (address vault, address vf)
    {
        _maybeFail(2);
        for (uint256 i; i < p.feeConfigs.length; ++i) {
            if (p.feeConfigs[i].feeType != IPortalTypes.FeeSlotType.VAULT) continue;
            vf = abi.decode(p.feeConfigs[i].configData, (IPortalTypes.FeeConfigVault)).vaultFactory;
            vault = IDirectLaunchVaultFactory(vf).newVault(token, msg.sender, 0, abi.encode(p, d));
        }
    }

    function _commission(IPortalTypes.CreateTaxTokenParams calldata p) internal pure returns (uint16) {
        if (p.commissionReceiver == address(0)) return 0;
        uint256 t = p.buyTaxRate > p.sellTaxRate ? p.buyTaxRate : p.sellTaxRate;
        return uint16(t <= 100 ? 600 : 60_000 / t);
    }

    /// @dev OpenZeppelin-style EIP-1167 clone, as the live Portal deploys tokens.
    function _clone1167(address impl, bytes32 salt) internal returns (address a) {
        bytes memory code =
            abi.encodePacked(hex"3d602d80600a3d3981f3363d3d373d3d3d363d73", impl, hex"5af43d82803e903d91602b57fd5bf3");
        assembly ("memory-safe") {
            a := create2(0, add(code, 0x20), mload(code), salt)
        }
        require(a != address(0), "clone");
    }

    function _maybeFail(uint256 step) internal view {
        if (failAt == step) revert InjectedFailure(step);
    }

    receive() external payable {}
}
