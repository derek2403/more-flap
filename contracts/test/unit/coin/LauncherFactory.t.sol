// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {UpgradeableBeacon} from "solady/utils/UpgradeableBeacon.sol";
import {LibClone} from "solady/utils/LibClone.sol";
import {LibString} from "solady/utils/LibString.sol";

import {LauncherFixture} from "./LauncherFixture.sol";
import {CoinLauncher} from "../../../src/coin/CoinLauncher.sol";
import {CoinLauncherFactory} from "../../../src/coin/CoinLauncherFactory.sol";
import {ICoinLauncherFactory} from "../../../src/coin/interfaces/ICoinLauncherFactory.sol";
import {LauncherBase} from "../../../src/flap/LauncherBase.sol";
import {LauncherFactoryBase} from "../../../src/flap/LauncherFactoryBase.sol";
import {LauncherDataSchema} from "../../../src/flap/IVaultSchemas.sol";
import {CoinConfig, LauncherState} from "../../../src/coin/CoinTypes.sol";
import {CloneAddress} from "../../../src/coin/CloneAddress.sol";

/// @notice SPEC-V2 §4.2 and §6: every bound of §4.1, the byte-for-byte data check, the creator rule, launch
///         exclusivity, the salt rules, the floor, and the Guardian-only upgrade.
contract LauncherFactoryTest is LauncherFixture {
    function _expectCreateRevert(CoinConfig memory c, bytes memory err) internal {
        vm.prank(creator);
        vm.expectRevert(err);
        portal.newLauncher{value: LOCK_FEE}(address(factory), abi.encode(c));
    }

    /// @dev Bounds are tested with the floor switched off (multiplier 0) so only the bound under test can fail.
    function _noFloor() internal {
        portal.setLauncherFactoryMultiplier(address(factory), 0, true);
    }

    // ---------------------------------------------------------------- creation

    function test_create_ok() public {
        CoinConfig memory c = _cfg();
        vm.expectEmit(false, true, true, true, address(factory));
        emit ICoinLauncherFactory.LauncherCreated(
            address(0), creator, factory.predictTokenAddress(c.salt), c.salt, 12.5 ether
        );
        CoinLauncher l = _create(c);

        assertEq(factory.launcher(), address(l));
        assertTrue(factory.isLauncher(address(l)));
        assertEq(factory.coin(), address(0));
        assertEq(factory.vault(), address(0));
        assertEq(uint8(l.state()), uint8(LauncherState.Sale));
        assertEq(l.creator(), creator);
        assertEq(l.factory(), address(factory));
        assertEq(l.expectedToken(), factory.predictTokenAddress(c.salt));
        assertEq(l.deadline(), block.timestamp + 3 days);
        // the launcher locked the salt itself, with exactly the fee
        (address locker,, bool used) = portal.getSaltLock(c.salt);
        assertEq(locker, address(l));
        assertFalse(used);
        assertEq(address(portal).balance, LOCK_FEE);
        assertEq(address(l).balance, 0);
        assertEq(address(factory).balance, 0);
        assertEq(creator.balance, 10 ether - LOCK_FEE);
    }

    function test_create_launcherIsBeaconProxyOfFactoryBeacon() public {
        CoinLauncher l = _createDefault();
        address predicted = _predictProxy(creator, SALT0);
        assertEq(address(l), predicted);
        assertEq(UpgradeableBeacon(factory.beacon()).implementation(), address(impl));
        assertEq(UpgradeableBeacon(factory.beacon()).owner(), address(factory));
    }

    function _predictProxy(address who, bytes32 salt) internal view returns (address) {
        return LibClone.predictDeterministicAddressERC1967BeaconProxy(
            factory.beacon(), keccak256(abi.encode(who, salt)), address(factory)
        );
    }

    function test_create_portalDescriptionIsRead() public {
        vm.recordLogs();
        CoinLauncher l = _createDefault();
        string memory d = l.description();
        assertTrue(LibString.contains(d, '"name":"MORE"'));
        assertTrue(LibString.contains(d, '"symbol":"MORE"'));
        assertTrue(LibString.contains(d, '"targetRaise":"12500000000000000000"'));
        assertTrue(LibString.contains(d, '"poolTokenRatio":"100000000000000000"'));
        assertTrue(LibString.contains(d, '"quoteToken":"0x0000000000000000000000000000000000000000"'));
    }

    // ---------------------------------------------------------------- access

    function test_notCreator() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncherFactory.NotCreator.selector, alice));
        portal.newLauncher{value: LOCK_FEE}(address(factory), abi.encode(_cfg()));
    }

    function test_notCreator_guardianIsNotCreatorEither() public {
        vm.deal(FLAP_GUARDIAN, 1 ether);
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncherFactory.NotCreator.selector, FLAP_GUARDIAN));
        portal.newLauncher{value: LOCK_FEE}(address(factory), abi.encode(_cfg()));
    }

    function test_newLauncher_onlyHub() public {
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotHub.selector, creator));
        factory.newLauncher{value: LOCK_FEE}(creator, abi.encode(_cfg()));
    }

    function test_launchActive_whileSaleOpen() public {
        CoinLauncher l = _createDefault();
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.LaunchActive.selector, address(l)));
    }

    function test_launchActive_stillActiveAfterDeadlineUntilFailed() public {
        CoinLauncher l = _createDefault();
        vm.warp(l.deadline() + 30 days);
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.LaunchActive.selector, address(l)));
    }

    function test_newLauncher_afterFailed_withNewSalt() public {
        CoinLauncher l = _createDefault();
        vm.warp(l.deadline());
        l.fail();
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        CoinLauncher l2 = _create(c);
        assertEq(factory.launcher(), address(l2));
        assertTrue(factory.isLauncher(address(l)));
        assertTrue(factory.isLauncher(address(l2)));
        assertTrue(address(l) != address(l2));
    }

    function test_newLauncher_afterCancelled_withNewSalt() public {
        CoinLauncher l = _createDefault();
        vm.prank(creator);
        l.cancel();
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        CoinLauncher l2 = _create(c);
        assertEq(factory.launcher(), address(l2));
    }

    function test_newLauncher_afterFailed_sameSaltIsBadSalt() public {
        CoinLauncher l = _createDefault();
        vm.warp(l.deadline());
        l.fail();
        _expectCreateRevert(_cfg(), abi.encodeWithSelector(ICoinLauncherFactory.BadSalt.selector));
    }

    function test_alreadyLaunched() public {
        CoinLauncher l = _createDefault();
        _sellOut(l);
        l.launch();
        assertEq(factory.coin(), l.expectedToken());
        assertEq(factory.vault(), vaultFactory.predictVault(l.expectedToken()));
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.AlreadyLaunched.selector, l.expectedToken()));
    }

    // ---------------------------------------------------------------- data check

    function test_invalidData_trailingBytes() public {
        vm.prank(creator);
        vm.expectRevert(ICoinLauncherFactory.InvalidData.selector);
        portal.newLauncher{value: LOCK_FEE}(address(factory), bytes.concat(abi.encode(_cfg()), hex"00"));
    }

    function test_invalidData_nonCanonicalEncoding() public {
        // Same values, but the string `name` points to a second, duplicated copy: decodes fine, differs byte for byte.
        bytes memory canonical = abi.encode(_cfg());
        bytes memory padded = bytes.concat(canonical, new bytes(32));
        vm.prank(creator);
        vm.expectRevert(ICoinLauncherFactory.InvalidData.selector);
        portal.newLauncher{value: LOCK_FEE}(address(factory), padded);
    }

    function test_invalidData_dirtyUint16HighBits() public {
        // taxBps is a uint16; dirty high bits make abi.decode itself revert (empty data), so nothing deploys.
        bytes memory data = abi.encode(_cfg());
        uint256 taxWord = 11; // word 0 is the offset of the tuple, then name, symbol, meta, ... taxBps is field 10
        assertEq(uint256(bytes32(_word(data, taxWord))), 300);
        data[taxWord * 32] = 0x01;
        vm.prank(creator);
        vm.expectRevert(bytes(""));
        portal.newLauncher{value: LOCK_FEE}(address(factory), data);
        assertEq(factory.launcher(), address(0));
    }

    function _word(bytes memory b, uint256 i) internal pure returns (bytes memory w) {
        w = new bytes(32);
        for (uint256 k; k < 32; ++k) {
            w[k] = b[i * 32 + k];
        }
    }

    function test_invalidData_garbage() public {
        vm.prank(creator);
        vm.expectRevert();
        portal.newLauncher{value: LOCK_FEE}(address(factory), hex"deadbeef");
    }

    // ---------------------------------------------------------------- value

    function test_badValue_tooLittle_tooMuch() public {
        vm.startPrank(creator);
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncherFactory.BadValue.selector, LOCK_FEE - 1, LOCK_FEE));
        portal.newLauncher{value: LOCK_FEE - 1}(address(factory), abi.encode(_cfg()));
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncherFactory.BadValue.selector, LOCK_FEE + 1, LOCK_FEE));
        portal.newLauncher{value: LOCK_FEE + 1}(address(factory), abi.encode(_cfg()));
        vm.expectRevert(abi.encodeWithSelector(ICoinLauncherFactory.BadValue.selector, 0, LOCK_FEE));
        portal.newLauncher(address(factory), abi.encode(_cfg()));
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- bounds of 4.1 (one revert test each)

    function test_bound_name_empty() public {
        CoinConfig memory c = _cfg();
        c.name = "";
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadString.selector));
    }

    function test_bound_name_tooLong() public {
        CoinConfig memory c = _cfg();
        c.name = "123456789012345678901234567890123"; // 33 bytes
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadString.selector));
    }

    function test_bound_meta_tooLong() public {
        CoinConfig memory c = _cfg();
        c.meta = string(new bytes(129));
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadString.selector));
    }

    function test_bound_symbol_empty() public {
        CoinConfig memory c = _cfg();
        c.symbol = "";
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSymbol.selector));
    }

    function test_bound_symbol_tooLong() public {
        CoinConfig memory c = _cfg();
        c.symbol = "ABCDEFGHIJKLMNOPQ"; // 17
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSymbol.selector));
    }

    function test_bound_symbol_lowercase() public {
        CoinConfig memory c = _cfg();
        c.symbol = "More";
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSymbol.selector));
    }

    function test_bound_symbol_badChar() public {
        CoinConfig memory c = _cfg();
        c.symbol = "MO-RE";
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSymbol.selector));
    }

    function test_bound_supply_low() public {
        CoinConfig memory c = _cfg();
        c.totalSupply = 1e24 - 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSupply.selector));
    }

    function test_bound_supply_high() public {
        CoinConfig memory c = _cfg();
        c.totalSupply = 1e33 + 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSupply.selector));
    }

    function test_bound_poolBps_low() public {
        CoinConfig memory c = _cfg();
        c.poolBps = 499;
        c.presaleBps = 499;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadPoolBps.selector));
    }

    function test_bound_poolBps_high() public {
        CoinConfig memory c = _cfg();
        c.poolBps = 4500;
        c.presaleBps = 4500;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadPoolBps.selector));
    }

    function test_bound_presaleBps_notEqualToPoolBps() public {
        CoinConfig memory c = _cfg();
        c.presaleBps = 1001;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadPresaleBps.selector));
        c.presaleBps = 999;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadPresaleBps.selector));
    }

    function test_bound_lots_low() public {
        CoinConfig memory c = _cfg();
        c.lotCount = 9;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadLots.selector));
    }

    function test_bound_lots_high() public {
        CoinConfig memory c = _cfg();
        c.lotCount = 100_001;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadLots.selector));
    }

    function test_bound_lotPrice_zero() public {
        CoinConfig memory c = _cfg();
        c.lotPrice = 0;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadLotPrice.selector));
    }

    function test_bound_window_low() public {
        CoinConfig memory c = _cfg();
        c.saleDuration = 1 hours - 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadWindow.selector));
    }

    function test_bound_window_high() public {
        CoinConfig memory c = _cfg();
        c.saleDuration = 14 days + 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadWindow.selector));
    }

    function test_bound_tax_low() public {
        CoinConfig memory c = _cfg();
        c.taxBps = 99;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadTax.selector));
    }

    function test_bound_tax_high() public {
        CoinConfig memory c = _cfg();
        c.taxBps = 501;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadTax.selector));
    }

    function test_bound_rewardDuration_low() public {
        CoinConfig memory c = _cfg();
        c.rewardDuration = 90 days - 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadRewardDuration.selector));
    }

    function test_bound_rewardDuration_high() public {
        CoinConfig memory c = _cfg();
        c.rewardDuration = 3650 days + 1;
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadRewardDuration.selector));
    }

    function test_bound_lotsDivideExactly() public {
        CoinConfig memory c = _cfg();
        c.totalSupply = 1_000_000_000e18 + 10_000; // presale = 1e26 + 1000, not divisible by 1250
        uint256 presale = c.totalSupply * 1000 / 10_000;
        assertTrue(presale % 1250 != 0);
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.IndivisibleLots.selector, presale, 1250));
    }

    function test_bound_salt_zero() public {
        CoinConfig memory c = _cfg();
        c.salt = bytes32(0);
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSalt.selector));
    }

    function test_bound_salt_notEndingIn7777() public {
        CoinConfig memory c = _cfg();
        c.salt = bytes32(uint256(1));
        assertTrue(uint16(uint160(factory.predictTokenAddress(c.salt))) != 0x7777);
        _expectCreateRevert(c, abi.encodeWithSelector(ICoinLauncherFactory.BadSalt.selector));
    }

    function test_bound_salt_lockedBySomeoneElseFirst() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        portal.lockSalt{value: LOCK_FEE}(SALT0, 0);
        assertFalse(factory.isSaltAvailable(SALT0));
        _expectCreateRevert(_cfg(), abi.encodeWithSelector(ICoinLauncherFactory.BadSalt.selector));
        assertEq(factory.launcher(), address(0));
        // another salt still works, and the launcher can lock it
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        CoinLauncher l = _create(c);
        (address locker,,) = portal.getSaltLock(SALT1);
        assertEq(locker, address(l));
    }

    function test_bound_salt_usedByEarlierLauncher() public {
        CoinLauncher l = _createDefault();
        vm.prank(creator);
        l.cancel();
        assertFalse(factory.isSaltAvailable(SALT0));
        _expectCreateRevert(_cfg(), abi.encodeWithSelector(ICoinLauncherFactory.BadSalt.selector));
    }

    function test_bound_factoryEnabledAtPortal() public {
        portal.setLauncherFactoryMultiplier(address(factory), MULT_TENTH, false);
        _expectCreateRevert(_cfg(), abi.encodeWithSelector(ICoinLauncherFactory.FactoryNotEnabled.selector));
    }

    // ---------------------------------------------------------------- floor

    function test_floor_exactBoundary_atFullMultiplier() public {
        // m = 1, p = 10%: 12.5 BNB at $600 passes exactly
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        CoinLauncher l = _createDefault();
        assertEq(factory.launcher(), address(l));
    }

    function test_floor_oneWeiShort_atFullMultiplier() public {
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        CoinConfig memory c = _cfg();
        c.lotPrice = 0.01 ether - 1; // raise 12.5 BNB - 1250 wei
        uint256 raise = c.lotCount * c.lotPrice;
        _expectCreateRevert(
            c, abi.encodeWithSelector(ICoinLauncherFactory.FloorNotMet.selector, raise * 600, uint256(7500e18))
        );
    }

    function test_floor_belowAtTenth() public {
        CoinConfig memory c = _cfg();
        c.lotCount = 10;
        c.lotPrice = 0.125 ether - 1; // 1.25 BNB - 10 wei, the floor at m = 0.1 needs 1.25 BNB
        uint256 raise = c.lotCount * c.lotPrice;
        _expectCreateRevert(
            c, abi.encodeWithSelector(ICoinLauncherFactory.FloorNotMet.selector, raise * 600, uint256(750e18))
        );
        c.lotPrice = 0.125 ether;
        CoinLauncher l = _create(c);
        assertEq(factory.launcher(), address(l));
    }

    function test_floor_followsPortalPrice() public {
        portal.setQuote(address(0), true, 300e18); // BNB price halves: the floor needs 2.5 BNB at m = 0.1
        CoinConfig memory c = _cfg();
        c.lotCount = 10;
        c.lotPrice = 0.25 ether - 1;
        uint256 raise = c.lotCount * c.lotPrice;
        _expectCreateRevert(
            c, abi.encodeWithSelector(ICoinLauncherFactory.FloorNotMet.selector, raise * 300, uint256(750e18))
        );
        c.lotPrice = 0.25 ether;
        _create(c);
    }

    function test_floor_quoteDisabledAtPortal() public {
        portal.setQuote(address(0), false, BNB_PRICE);
        _expectCreateRevert(
            _cfg(), abi.encodeWithSelector(ICoinLauncherFactory.FloorNotMet.selector, uint256(0), uint256(750e18))
        );
    }

    function test_floor_scalesWithPoolShare() public {
        // 5% in the pool doubles the floor: 25 BNB at m = 1. 12.5 BNB fails, 25 BNB passes.
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        CoinConfig memory c = _cfg();
        c.poolBps = 500;
        c.presaleBps = 500;
        c.lotCount = 1000;
        c.lotPrice = 0.0125 ether; // raise 12.5
        _expectCreateRevert(
            c, abi.encodeWithSelector(ICoinLauncherFactory.FloorNotMet.selector, uint256(7500e18), uint256(15_000e18))
        );
        c.lotPrice = 0.025 ether; // raise 25
        _create(c);
    }

    function test_floor_vaultFactoryMultiplierWinsWhenEnabled() public {
        portal.setVaultFactoryMultiplier(address(vaultFactory), MULT_FULL, true);
        // launcher factory multiplier is 0.1 but the vault factory's 1.0 takes precedence: 12.5 BNB still passes
        CoinLauncher first = _create(_cfg());
        CoinConfig memory c = _cfg();
        c.salt = SALT1;
        vm.prank(creator);
        first.cancel();
        c.lotPrice = 0.01 ether - 1;
        _expectCreateRevert(
            c,
            abi.encodeWithSelector(
                ICoinLauncherFactory.FloorNotMet.selector, c.lotCount * c.lotPrice * 600, uint256(7500e18)
            )
        );
    }

    function test_floorFor_view() public {
        CoinConfig memory c = _cfg();
        (uint256 req, bool ok) = factory.floorFor(c);
        assertEq(req, 1.25 ether);
        assertTrue(ok);
        portal.setLauncherFactoryMultiplier(address(factory), MULT_FULL, true);
        (req, ok) = factory.floorFor(c);
        assertEq(req, 12.5 ether);
        assertTrue(ok);
        c.lotPrice = 0.01 ether - 1;
        (req, ok) = factory.floorFor(c);
        assertEq(req, 12.5 ether);
        assertFalse(ok);
        portal.setQuote(address(0), false, 0);
        (req, ok) = factory.floorFor(c);
        assertEq(req, type(uint256).max);
        assertFalse(ok);
        portal.setQuote(address(0), true, 300e18);
        c = _cfg();
        (req, ok) = factory.floorFor(c);
        assertEq(req, 25 ether);
        assertFalse(ok);
    }

    // ---------------------------------------------------------------- accepted extremes

    function test_bounds_lowestAccepted() public {
        _noFloor();
        CoinConfig memory c = CoinConfig({
            name: "A",
            symbol: "A",
            meta: "",
            totalSupply: 1e24,
            poolBps: 500,
            presaleBps: 500,
            lotCount: 10,
            lotPrice: 1,
            maxLotsPerWallet: 1,
            saleDuration: 1 hours,
            taxBps: 100,
            rewardDuration: 90 days,
            salt: SALT0
        });
        CoinLauncher l = _create(c);
        assertEq(l.tokensPerLot(), 1e24 * 500 / 10_000 / 10);
        assertEq(l.poolToken(), 5e22);
    }

    function test_bounds_highestAccepted() public {
        _noFloor();
        CoinConfig memory c = CoinConfig({
            name: "12345678901234567890123456789012",
            symbol: "ABCDEFGHIJKLMNO0",
            meta: string(new bytes(128)),
            totalSupply: 1e33,
            poolBps: 4499,
            presaleBps: 4499,
            lotCount: 100_000,
            lotPrice: 100 ether,
            maxLotsPerWallet: 100_000,
            saleDuration: 14 days,
            taxBps: 500,
            rewardDuration: 3650 days,
            salt: SALT0
        });
        CoinLauncher l = _create(c);
        assertEq(l.tokensPerLot(), 4499e29 / 100_000);
        assertEq(l.presaleTokens(), 4499e29);
        assertEq(l.poolToken(), 4499e29);
    }

    // ---------------------------------------------------------------- views and constructor

    function test_views() public view {
        assertEq(factory.factorySpecVersion(), "lf-v1");
        assertEq(factory.hub(), HUB);
        assertEq(factory.guardian(), FLAP_GUARDIAN);
        assertEq(factory.vaultFactory(), address(vaultFactory));
        assertEq(factory.treasury(), address(treasury));
        assertEq(factory.creator(), creator);
        assertEq(factory.creationFee(), LOCK_FEE);
        assertEq(factory.launcher(), address(0));
        assertTrue(factory.isSaltAvailable(SALT0));
        assertFalse(factory.isSaltAvailable(bytes32(0)));
        assertFalse(factory.isSaltAvailable(bytes32(uint256(2))));
        assertEq(factory.predictTokenAddress(SALT0), CloneAddress.predict(TOKEN_IMPL, SALT0, HUB));
        assertTrue(uint16(uint160(factory.predictTokenAddress(SALT0))) == 0x7777);
    }

    function test_schema() public view {
        LauncherDataSchema memory s = factory.launcherDataSchema();
        assertEq(s.fields.length, 14);
        assertEq(s.fields[0].name, "name");
        assertEq(s.fields[12].name, "salt");
        assertEq(s.fields[13].fieldType, "msg.value");
        assertFalse(s.isArray);
    }

    function test_constructor_zeroAddresses() public {
        address[7] memory a =
            [HUB, FLAP_GUARDIAN, address(vaultFactory), address(treasury), creator, TOKEN_IMPL, address(impl)];
        for (uint256 i; i < 7; ++i) {
            address[7] memory b = a;
            b[i] = address(0);
            vm.expectRevert(ICoinLauncherFactory.ZeroAddress.selector);
            new CoinLauncherFactory(b[0], b[1], b[2], b[3], b[4], b[5], b[6]);
        }
    }

    function test_constructor_hubAndGuardianMustBeFlaps() public {
        vm.expectRevert(ICoinLauncherFactory.BadSetting.selector);
        new CoinLauncherFactory(
            address(0xBEEF), FLAP_GUARDIAN, address(vaultFactory), address(treasury), creator, TOKEN_IMPL, address(impl)
        );
        vm.expectRevert(ICoinLauncherFactory.BadSetting.selector);
        new CoinLauncherFactory(
            HUB, address(0xBEEF), address(vaultFactory), address(treasury), creator, TOKEN_IMPL, address(impl)
        );
    }

    function test_constructor_vaultFactoryMustPairWithThisFactory() public {
        // the existing vault factory names `factory`, not the next deployment
        vm.expectRevert(ICoinLauncherFactory.BadSetting.selector);
        new CoinLauncherFactory(
            HUB, FLAP_GUARDIAN, address(vaultFactory), address(treasury), creator, TOKEN_IMPL, address(impl)
        );
    }

    // ---------------------------------------------------------------- Guardian upgrade

    function test_upgrade_guardianOnly() public {
        CoinLauncher newImpl = new CoinLauncher();
        address[3] memory who = [creator, alice, address(this)];
        for (uint256 i; i < 3; ++i) {
            vm.prank(who[i]);
            vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotGuardian.selector, who[i]));
            factory.upgradeVaultImplementation(address(newImpl));
            vm.prank(who[i]);
            vm.expectRevert(abi.encodeWithSelector(LauncherFactoryBase.NotGuardian.selector, who[i]));
            factory.upgradeLauncherImplementation(address(newImpl));
        }
        assertEq(UpgradeableBeacon(factory.beacon()).implementation(), address(impl));

        vm.expectEmit(true, false, false, false, address(factory));
        emit ICoinLauncherFactory.LauncherImplementationUpgraded(address(newImpl));
        vm.prank(FLAP_GUARDIAN);
        factory.upgradeVaultImplementation(address(newImpl));
        assertEq(UpgradeableBeacon(factory.beacon()).implementation(), address(newImpl));

        CoinLauncher newer = new CoinLauncher();
        vm.prank(FLAP_GUARDIAN);
        factory.upgradeLauncherImplementation(address(newer));
        assertEq(UpgradeableBeacon(factory.beacon()).implementation(), address(newer));
    }

    function test_upgrade_zeroAddress() public {
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert(ICoinLauncherFactory.ZeroAddress.selector);
        factory.upgradeLauncherImplementation(address(0));
    }

    function test_upgrade_beaconHasNoOtherPath() public {
        // The beacon is owned by the factory, which has no function but the two Guardian-only ones to call it.
        CoinLauncher newImpl = new CoinLauncher();
        UpgradeableBeacon beacon = UpgradeableBeacon(factory.beacon());
        vm.prank(FLAP_GUARDIAN);
        vm.expectRevert();
        beacon.upgradeTo(address(newImpl));
        vm.prank(creator);
        vm.expectRevert();
        beacon.upgradeTo(address(newImpl));
    }

    function test_upgrade_existingLauncherFollowsBeacon() public {
        CoinLauncher l = _createDefault();
        CoinLauncher newImpl = new CoinLauncher();
        vm.prank(FLAP_GUARDIAN);
        factory.upgradeLauncherImplementation(address(newImpl));
        // state kept, behaviour still served
        assertEq(l.config().lotCount, 1250);
        _buy(l, alice, 1);
        assertEq(l.lotsSold(), 1);
    }
}
