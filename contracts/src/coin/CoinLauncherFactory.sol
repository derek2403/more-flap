// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {LibClone} from "solady/utils/LibClone.sol";
import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";
import {ReentrancyGuardTransient} from "solady/utils/ReentrancyGuardTransient.sol";

import {LauncherFactoryBase} from "../flap/LauncherFactoryBase.sol";
import {IPortal, IPortalTypes} from "../flap/IPortal.sol";
import {LauncherDataSchema, FieldDescriptor} from "../flap/IVaultSchemas.sol";
import {LaunchVaultAddresses} from "../flap/LaunchVaultAddresses.sol";

import {CloneAddress} from "./CloneAddress.sol";
import {IPortalReads, GraduationFloorParams} from "./interfaces/IPortalReads.sol";
import {ICoinLauncher} from "./interfaces/ICoinLauncher.sol";
import {ICoinLauncherFactory} from "./interfaces/ICoinLauncherFactory.sol";
import {ICoinVaultFactory} from "./interfaces/ICoinVaultFactory.sol";
import "./CoinTypes.sol";

/// @title CoinLauncherFactory
/// @notice The Flap launcher factory of the MORE platform coin (SPEC-V2 §4.2, spec version `lf-v1`). Immutable: no
///         owner, no pause, no fee withdrawal. Only `creator` (the MORE multisig) can create the launch, one launch
///         at a time and only until the coin exists. Launchers are beacon proxies whose beacon only the Flap
///         Guardian can upgrade.
contract CoinLauncherFactory is LauncherFactoryBase, ReentrancyGuardTransient, ICoinLauncherFactory {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant BPS = 10_000;
    /// @dev Flap's launch kind of a plain tax token in a V2 pool: the only one.
    uint8 internal constant LAUNCH_KIND = uint8(IPortalTypes.LaunchKind.DIRECT_V2_POOL_TAX);

    address public immutable hub;
    address public immutable guardian;
    address public immutable vaultFactory;
    address public immutable treasury;
    address public immutable creator;
    address public immutable tokenImpl;
    address public immutable beacon;

    /// @inheritdoc ICoinLauncherFactory
    address public launcher;
    /// @inheritdoc ICoinLauncherFactory
    mapping(address => bool) public isLauncher;
    /// @dev Salts handed to a launcher of this factory (the Portal never unlocks a lock).
    mapping(bytes32 => bool) internal _saltUsed;

    /// @param hub_ Flap's Portal; must be the chain's Portal.
    /// @param guardian_ Flap's Guardian; must be the chain's Guardian.
    /// @param vaultFactory_ The paired CoinVaultFactory; it must already name this factory (predicted address).
    /// @param treasury_ The Treasury whose `feeRecipient()` receives Flap's commission.
    /// @param creator_ The only wallet allowed to create the launch.
    /// @param tokenImpl_ Flap's tax token implementation, for the address prediction.
    /// @param launcherImpl_ The CoinLauncher implementation behind the beacon.
    constructor(
        address hub_,
        address guardian_,
        address vaultFactory_,
        address treasury_,
        address creator_,
        address tokenImpl_,
        address launcherImpl_
    ) {
        if (
            hub_ == address(0) || guardian_ == address(0) || vaultFactory_ == address(0) || treasury_ == address(0)
                || creator_ == address(0) || tokenImpl_ == address(0) || launcherImpl_ == address(0)
        ) revert ZeroAddress();
        if (hub_ != LaunchVaultAddresses.hub() || guardian_ != LaunchVaultAddresses.guardian()) revert BadSetting();
        if (ICoinVaultFactory(vaultFactory_).launcherFactory() != address(this)) revert BadSetting();
        hub = hub_;
        guardian = guardian_;
        vaultFactory = vaultFactory_;
        treasury = treasury_;
        creator = creator_;
        tokenImpl = tokenImpl_;
        beacon = address(new UpgradeableBeacon(address(this), launcherImpl_));
    }

    // =====================================================================
    // Flap (LauncherFactoryBase)
    // =====================================================================

    /// @inheritdoc LauncherFactoryBase
    function launcherDataSchema() external pure override returns (LauncherDataSchema memory s) {
        s.description = "MORE platform coin launch. A fixed-price lot sale in BNB; when every lot is sold the coin is "
            "created and all the BNB raised becomes the pool's quote. Only the MORE multisig can create it. Send the "
            "Flap salt lock fee as the value, and use a salt whose token address ends in 7777.";
        FieldDescriptor[] memory f = new FieldDescriptor[](14);
        f[0] = FieldDescriptor("name", "string", "coin name, 1-32 bytes", 0);
        f[1] = FieldDescriptor("symbol", "string", "1-16 characters A-Z 0-9", 0);
        f[2] = FieldDescriptor("meta", "string", "metadata CID, up to 128 bytes", 0);
        f[3] = FieldDescriptor("totalSupply", "uint256", "total supply, 1e6 to 1e15 coins", 18);
        f[4] = FieldDescriptor("poolBps", "uint16", "share of supply paired in the pool (500-4499)", 0);
        f[5] = FieldDescriptor("presaleBps", "uint16", "share of supply sold in lots; equals poolBps", 0);
        f[6] = FieldDescriptor("lotCount", "uint256", "number of lots (10-100000)", 0);
        f[7] = FieldDescriptor("lotPrice", "uint256", "BNB per lot", 18);
        f[8] = FieldDescriptor("maxLotsPerWallet", "uint256", "lots one wallet may buy, 0 = no limit", 0);
        f[9] = FieldDescriptor("saleDuration", "uint256", "sale length in seconds (3600-1209600)", 0);
        f[10] = FieldDescriptor("taxBps", "uint16", "buy and sell tax in bps (100-500)", 0);
        f[11] = FieldDescriptor("rewardDuration", "uint256", "seconds the reward reserve is paid out over", 0);
        f[12] = FieldDescriptor("salt", "bytes32", "vanity salt (coin address ends 7777)", 0);
        f[13] = FieldDescriptor("value", "msg.value", "Flap salt lock fee (BNB); not ABI-encoded", 18);
        s.fields = f;
    }

    /// @inheritdoc LauncherFactoryBase
    /// @dev Guardian only: the only upgrade path of the launchers.
    function upgradeVaultImplementation(address newImplementation) external override onlyGuardian {
        _upgrade(newImplementation);
    }

    /// @inheritdoc ICoinLauncherFactory
    function upgradeLauncherImplementation(address newImplementation) external onlyGuardian {
        _upgrade(newImplementation);
    }

    function _upgrade(address newImplementation) internal {
        if (newImplementation == address(0)) revert ZeroAddress();
        UpgradeableBeacon(beacon).upgradeTo(newImplementation);
        emit LauncherImplementationUpgraded(newImplementation);
    }

    /// @dev Reached only through `Portal.newLauncher`. Checks everything before deploying.
    function _newLauncher(address caller, bytes calldata data) internal override nonReentrant returns (address l) {
        if (caller != creator) revert NotCreator(caller);
        address last = launcher;
        if (last != address(0)) {
            LauncherState st = ICoinLauncher(last).state();
            if (st == LauncherState.Launched) revert AlreadyLaunched(ICoinLauncher(last).coin());
            if (st == LauncherState.Sale) revert LaunchActive(last);
        }
        CoinConfig memory c = abi.decode(data, (CoinConfig));
        if (keccak256(abi.encode(c)) != keccak256(data)) revert InvalidData();
        _checkConfig(c);
        uint256 fee = IPortal(hub).SALT_LOCK_FEE();
        if (msg.value != fee) revert BadValue(msg.value, fee);

        l = LibClone.deployDeterministicERC1967BeaconProxy(beacon, keccak256(abi.encode(caller, c.salt)));
        launcher = l;
        isLauncher[l] = true;
        _saltUsed[c.salt] = true;
        ICoinLauncher(l).initialize{value: msg.value}(caller, c);
        emit LauncherCreated(l, caller, predictTokenAddress(c.salt), c.salt, c.lotCount * c.lotPrice);
    }

    /// @dev SPEC-V2 §4.1: every bound, the exact divisions, the salt, the enablement and the floor.
    function _checkConfig(CoinConfig memory c) internal view {
        uint256 nameLen = bytes(c.name).length;
        if (nameLen == 0 || nameLen > MAX_NAME_LENGTH || bytes(c.meta).length > MAX_META_LENGTH) revert BadString();
        _checkSymbol(c.symbol);
        if (c.totalSupply < MIN_COIN_SUPPLY || c.totalSupply > MAX_COIN_SUPPLY) revert BadSupply();
        if (c.poolBps < MIN_POOL_BPS || c.poolBps > MAX_POOL_BPS) revert BadPoolBps();
        if (c.presaleBps != c.poolBps) revert BadPresaleBps();
        if (c.lotCount < MIN_LOT_COUNT || c.lotCount > MAX_LOT_COUNT) revert BadLots();
        if (c.lotPrice == 0) revert BadLotPrice();
        if (c.saleDuration < MIN_SALE_DURATION || c.saleDuration > MAX_SALE_DURATION) revert BadWindow();
        if (c.taxBps < MIN_COIN_TAX_BPS || c.taxBps > MAX_COIN_TAX_BPS) revert BadTax();
        if (c.rewardDuration < MIN_REWARD_DURATION || c.rewardDuration > MAX_REWARD_DURATION) {
            revert BadRewardDuration();
        }
        uint256 presale = c.totalSupply * c.presaleBps / BPS;
        if (presale % c.lotCount != 0) revert IndivisibleLots(presale, c.lotCount);

        if (c.salt == bytes32(0) || uint16(uint160(predictTokenAddress(c.salt))) != TOKEN_SUFFIX) revert BadSalt();
        if (_saltUsed[c.salt]) revert BadSalt();
        (address locker,,) = IPortalReads(hub).getSaltLock(c.salt);
        if (locker != address(0)) revert BadSalt();

        // The live Portal lets a disabled launcher factory create launchers, but such a launch could never pass
        // its floor at the multiplier Flap set, so it is refused here.
        (bool enabled,) = IPortalReads(hub).launcherFactoryMultiplier(address(this));
        if (!enabled) revert FactoryNotEnabled();
        (uint256 quoteUsd, uint256 requiredUsd,) = _floorUsd(c);
        if (quoteUsd < requiredUsd) revert FloorNotMet(quoteUsd, requiredUsd);
    }

    function _checkSymbol(string memory symbol) internal pure {
        bytes memory b = bytes(symbol);
        if (b.length == 0 || b.length > MAX_SYMBOL_LENGTH) revert BadSymbol();
        for (uint256 i; i < b.length; ++i) {
            bytes1 ch = b[i];
            if (!((ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9"))) revert BadSymbol();
        }
    }

    /// @dev The raise in USD at Flap's static quote price, Flap's creation floor in USD, and the price used.
    ///      The multiplier is Flap's: the vault factory's when enabled, else this launcher factory's, else 1x.
    function _floorUsd(CoinConfig memory c)
        internal
        view
        returns (uint256 quoteUsd, uint256 requiredUsd, uint256 price)
    {
        IPortalReads portal = IPortalReads(hub);
        bool enabled;
        (enabled, price) = portal.launchQuoteConfig(LAUNCH_KIND, address(0));
        if (!enabled) price = 0;
        uint256 poolToken = c.totalSupply * c.poolBps / BPS;
        uint256 raise = c.lotCount * c.lotPrice;
        (bool vfOn,) = portal.vaultFactoryMultiplier(vaultFactory);
        uint256 mult;
        if (vfOn) {
            mult =
            portal.graduationFloorV2(
                GraduationFloorParams({
                    quoteToken: address(0),
                    quotePriceUsd: price,
                    poolQuote: raise,
                    poolToken: poolToken,
                    totalSupply: c.totalSupply,
                    vaultFactory: vaultFactory
                })
            )
            .multiplierBps;
        } else {
            bool lfOn;
            uint16 lfMult;
            (lfOn, lfMult) = portal.launcherFactoryMultiplier(address(this));
            mult = lfOn ? lfMult : BPS;
        }
        uint256 num = FLOOR_USD * mult * c.totalSupply;
        uint256 den = BPS * poolToken;
        requiredUsd = (num + den - 1) / den;
        quoteUsd = raise * price / WAD;
    }

    function _getHub() internal view override returns (address) {
        return hub;
    }

    function _getGuardian() internal view override returns (address) {
        return guardian;
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc ICoinLauncherFactory
    function coin() external view returns (address) {
        address l = launcher;
        return l == address(0) ? address(0) : ICoinLauncher(l).coin();
    }

    /// @inheritdoc ICoinLauncherFactory
    function vault() external view returns (address) {
        address l = launcher;
        return l == address(0) ? address(0) : ICoinLauncher(l).vault();
    }

    /// @inheritdoc ICoinLauncherFactory
    function predictTokenAddress(bytes32 salt) public view returns (address) {
        return CloneAddress.predict(tokenImpl, salt, hub);
    }

    /// @inheritdoc ICoinLauncherFactory
    function isSaltAvailable(bytes32 salt) external view returns (bool) {
        if (salt == bytes32(0) || uint16(uint160(predictTokenAddress(salt))) != TOKEN_SUFFIX) return false;
        if (_saltUsed[salt]) return false;
        (address locker,,) = IPortalReads(hub).getSaltLock(salt);
        return locker == address(0);
    }

    /// @inheritdoc ICoinLauncherFactory
    function creationFee() external view returns (uint256) {
        return IPortal(hub).SALT_LOCK_FEE();
    }

    /// @inheritdoc ICoinLauncherFactory
    /// @dev Reads Flap's price and multiplier now. A disabled quote needs an unreachable raise.
    function floorFor(CoinConfig calldata c) external view returns (uint256 requiredBnb, bool passes) {
        if (c.totalSupply == 0 || c.poolBps == 0) return (type(uint256).max, false);
        (uint256 quoteUsd, uint256 requiredUsd, uint256 price) = _floorUsd(c);
        requiredBnb = price == 0 ? type(uint256).max : (requiredUsd * WAD + price - 1) / price;
        passes = quoteUsd >= requiredUsd;
    }
}
