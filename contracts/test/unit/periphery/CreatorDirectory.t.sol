// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TimelockController} from "@openzeppelin/contracts/governance/TimelockController.sol";

import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {CreatorDirectory} from "../../../src/periphery/CreatorDirectory.sol";
import {ICreatorDirectory} from "../../../src/periphery/interfaces/ICreatorDirectory.sol";

/// @notice Shared deployment for the CreatorDirectory tests (TO DO item B, docs/PROFILES.md).
abstract contract CreatorDirectoryBase is Test {
    uint256 internal constant T0 = 1_700_000_000;
    // A well-formed CIDv0 and CIDv1 (synthetic test values).
    string internal constant CID0 = "QmYwAPJzv5CZsnA625s3Xf2nemtYgPpHdWEz79ojWnPbdG";
    string internal constant CID1 = "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi";

    TimelockController internal tl;
    CreatorDirectory internal dir;

    address internal multisig = makeAddr("multisig");
    address internal guardian = makeAddr("guardian");
    address internal verifierKey = makeAddr("verifier");
    address internal moderatorKey = makeAddr("moderator");
    address internal reporterKey = makeAddr("reporter");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal stranger = makeAddr("stranger");

    function setUp() public virtual {
        vm.warp(T0);
        address[] memory props = new address[](2);
        props[0] = multisig;
        props[1] = guardian;
        address[] memory execs = new address[](1);
        execs[0] = address(0);
        tl = new TimelockController(1 days, props, execs, address(0));
        dir = new CreatorDirectory(address(tl), guardian, multisig);
    }

    function _appointAll() internal {
        vm.startPrank(address(tl));
        dir.setVerifier(verifierKey);
        dir.setModerator(moderatorKey);
        dir.setReporter(reporterKey);
        vm.stopPrank();
    }

    function _profile(address who, string memory name) internal {
        vm.prank(who);
        dir.setProfile(name, CID0, CID1);
    }

    function _poolStats(uint64 asOf) internal pure returns (ICreatorDirectory.PoolStats memory s) {
        s.asOf = asOf;
        s.openedAt = asOf - 40 days;
        s.firstSampleAt = asOf - 40 days;
        s.settledAt = 0;
        s.originalCreator = address(0xA11CE);
        s.samples = 960;
        s.traders = 42;
        s.traders30d = 17;
        s.maxDrawdownBps = 1234;
        s.return7d = -150;
        s.return30d = 420;
        s.return90d = type(int32).min;
        s.return365d = type(int32).min;
        s.returnAll = 777;
        s.volumeUsd = 1_000_000e18;
        s.volume30dUsd = 250_000e18;
    }

    function _creatorStats(uint64 asOf) internal pure returns (ICreatorDirectory.CreatorStats memory s) {
        s.asOf = asOf;
        s.created = 5;
        s.operated = 7;
        s.live = 3;
        s.survivalEligible = 4;
        s.survived = 3;
        s.traders = 90;
        s.traders30d = 12;
        s.maxDrawdownBps = 2500;
        s.return30d = -9999;
        s.return90d = 15_000;
        s.return365d = type(int32).min;
        s.returnAll = 0;
        s.volumeUsd = 5_000_000e18;
        s.volume30dUsd = 5_000_000e18;
    }

    function _one(address a) internal pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = a;
    }

    function _reportPool(address pool, ICreatorDirectory.PoolStats memory s) internal {
        ICreatorDirectory.PoolStats[] memory arr = new ICreatorDirectory.PoolStats[](1);
        arr[0] = s;
        vm.prank(reporterKey);
        dir.reportPools(_one(pool), arr);
    }

    function _reportCreator(address c, ICreatorDirectory.CreatorStats memory s) internal {
        ICreatorDirectory.CreatorStats[] memory arr = new ICreatorDirectory.CreatorStats[](1);
        arr[0] = s;
        vm.prank(reporterKey);
        dir.reportCreators(_one(c), arr);
    }

    function _expectBadPool(address pool, ICreatorDirectory.PoolStats memory s) internal {
        ICreatorDirectory.PoolStats[] memory arr = new ICreatorDirectory.PoolStats[](1);
        arr[0] = s;
        vm.prank(reporterKey);
        vm.expectRevert(ICreatorDirectory.BadReport.selector);
        dir.reportPools(_one(pool), arr);
    }

    function _expectBadCreator(address c, ICreatorDirectory.CreatorStats memory s) internal {
        ICreatorDirectory.CreatorStats[] memory arr = new ICreatorDirectory.CreatorStats[](1);
        arr[0] = s;
        vm.prank(reporterKey);
        vm.expectRevert(ICreatorDirectory.BadReport.selector);
        dir.reportCreators(_one(c), arr);
    }

    function _usernameAllowed(bytes1 c) internal pure returns (bool) {
        return (c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "_";
    }

    function _repeat(bytes1 c, uint256 n) internal pure returns (string memory) {
        bytes memory b = new bytes(n);
        for (uint256 i; i < n; ++i) {
            b[i] = c;
        }
        return string(b);
    }
}

contract CreatorDirectoryTest is CreatorDirectoryBase {
    // ------------------------------------------------------------------ deployment

    function test_constantsAndInitialRoles() public view {
        assertEq(dir.STATS_VERSION(), 1);
        assertEq(dir.NO_RETURN(), type(int32).min);
        assertEq(dir.NO_DRAWDOWN(), type(uint32).max);
        assertEq(dir.verifier(), address(0));
        assertEq(dir.moderator(), address(0));
        assertEq(dir.reporter(), address(0));
        assertEq(dir.timelock(), address(tl));
        assertEq(dir.guardian(), guardian);
        assertEq(dir.pauser(), multisig);
        assertEq(dir.creatorCount(), 0);
        assertEq(dir.creatorsPage(0, 50).length, 0);
    }

    function test_constructorRejectsZeroAndBadTimelock() public {
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new CreatorDirectory(address(0), guardian, multisig);
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new CreatorDirectory(address(tl), address(0), multisig);
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new CreatorDirectory(address(tl), guardian, address(0));
        vm.expectRevert(MoreAuth.BadTimelock.selector);
        new CreatorDirectory(address(tl), stranger, multisig); // stranger is not a proposer
    }

    function test_runtimeSize() public view {
        uint256 size = vm.getDeployedCode("CreatorDirectory.sol:CreatorDirectory").length;
        assertGt(size, 0);
        assertLe(size, 24_576);
    }

    // ------------------------------------------------------------------ roles

    function test_roles_appointOnlyTimelock() public {
        address[3] memory others = [multisig, guardian, stranger];
        for (uint256 i; i < 3; ++i) {
            vm.startPrank(others[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setVerifier(verifierKey);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setModerator(moderatorKey);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setReporter(reporterKey);
            vm.stopPrank();
        }
        vm.startPrank(address(tl));
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.VerifierSet(verifierKey);
        dir.setVerifier(verifierKey);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.ModeratorSet(moderatorKey);
        dir.setModerator(moderatorKey);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.ReporterSet(reporterKey);
        dir.setReporter(reporterKey);
        vm.stopPrank();
        assertEq(dir.verifier(), verifierKey);
        assertEq(dir.moderator(), moderatorKey);
        assertEq(dir.reporter(), reporterKey);
    }

    /// @dev A role holder itself cannot re-appoint or hand the role on.
    function test_roles_holderCannotReappoint() public {
        _appointAll();
        vm.prank(verifierKey);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerifier(stranger);
        vm.prank(reporterKey);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setReporter(stranger);
        vm.prank(moderatorKey);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setModerator(stranger);
    }

    /// @dev Removing a role is a tightening: pauser, Guardian or timelock, never a stranger or the holder.
    function test_roles_removalByTighteningRoles() public {
        address[3] memory removers = [multisig, guardian, address(tl)];
        for (uint256 i; i < 3; ++i) {
            _appointAll();
            vm.startPrank(removers[i]);
            dir.setVerifier(address(0));
            dir.setModerator(address(0));
            dir.setReporter(address(0));
            vm.stopPrank();
            assertEq(dir.verifier(), address(0));
            assertEq(dir.moderator(), address(0));
            assertEq(dir.reporter(), address(0));
        }
        _appointAll();
        address[4] memory denied = [stranger, verifierKey, moderatorKey, reporterKey];
        for (uint256 i; i < 4; ++i) {
            vm.startPrank(denied[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setVerifier(address(0));
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setModerator(address(0));
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setReporter(address(0));
            vm.stopPrank();
        }
    }

    /// @dev Appointing is a loosening and needs the Guardian's veto on the timelock to be intact.
    function test_roles_appointNeedsGuardianVeto() public {
        vm.startPrank(address(tl));
        tl.revokeRole(tl.CANCELLER_ROLE(), guardian);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        dir.setVerifier(verifierKey);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        dir.setModerator(moderatorKey);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        dir.setReporter(reporterKey);
        // Removal still works.
        dir.setVerifier(address(0));
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ profiles

    function test_setProfile_storesAndLists() public {
        vm.warp(T0 + 5);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.ProfileSet(alice, "alice_01", CID0, CID1);
        _profile(alice, "alice_01");

        ICreatorDirectory.Profile memory p = dir.profileOf(alice);
        assertEq(p.username, "alice_01");
        assertEq(p.avatar, CID0);
        assertEq(p.bio, CID1);
        assertEq(p.updatedAt, T0 + 5);
        assertEq(p.verifiedAt, 0);
        assertFalse(p.verified);
        assertFalse(p.hidden);
        assertEq(dir.ownerOfUsername("alice_01"), alice);
        assertEq(dir.creatorCount(), 1);
        assertEq(dir.creatorsPage(0, 10)[0], alice);

        // Updating again keeps a single list entry.
        vm.prank(alice);
        dir.setProfile("alice_01", "", "");
        assertEq(dir.creatorCount(), 1);
        p = dir.profileOf(alice);
        assertEq(p.avatar, "");
        assertEq(p.bio, "");
    }

    function test_username_unique() public {
        _profile(alice, "same_name");
        vm.prank(bob);
        vm.expectRevert(ICreatorDirectory.UsernameTaken.selector);
        dir.setProfile("same_name", "", "");
        // Upper case is not a different name, it is an invalid one.
        vm.prank(bob);
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile("Same_Name", "", "");
        assertEq(dir.ownerOfUsername("same_name"), alice);
        assertEq(dir.ownerOfUsername("Same_Name"), address(0));
    }

    function test_username_boundaries() public {
        vm.startPrank(alice);
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile("", "", "");
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile("ab", "", "");
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile(_repeat("a", 21), "", "");
        dir.setProfile("abc", "", "");
        dir.setProfile(_repeat("z", 20), "", "");
        dir.setProfile("___", "", "");
        dir.setProfile("0123456789", "", "");
        // Characters just outside the allowed ranges.
        string[8] memory bad = ["ab`", "ab{", "ab/", "ab:", "ab@", "ab[", "ab^", "ab-"];
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(ICreatorDirectory.BadUsername.selector);
            dir.setProfile(bad[i], "", "");
        }
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile("ab c", "", "");
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile(unicode"abé", "", "");
        vm.stopPrank();
    }

    function testFuzz_usernameFilter(bytes memory raw) public {
        bool ok = raw.length >= 3 && raw.length <= 20;
        for (uint256 i; ok && i < raw.length; ++i) {
            ok = _usernameAllowed(raw[i]);
        }
        vm.prank(alice);
        if (!ok) vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile(string(raw), "", "");
        if (ok) assertEq(dir.ownerOfUsername(string(raw)), alice);
    }

    /// @dev Same as above, but always 3 to 20 bytes so the character filter is what decides.
    function testFuzz_usernameCharacters(uint256 seed, uint8 lenSeed, uint8 badPos, uint8 badChar) public {
        uint256 len = 3 + (lenSeed % 18);
        bytes memory b = new bytes(len);
        bytes memory alphabet = "abcdefghijklmnopqrstuvwxyz0123456789_";
        for (uint256 i; i < len; ++i) {
            b[i] = alphabet[uint256(keccak256(abi.encode(seed, i))) % alphabet.length];
        }
        // Valid name is accepted.
        vm.prank(alice);
        dir.setProfile(string(b), "", "");
        assertEq(dir.ownerOfUsername(string(b)), alice);
        vm.prank(alice);
        dir.clearProfile(); // so bob's name can never collide with alice's
        // One byte replaced by an arbitrary byte: accepted iff that byte is allowed.
        b[badPos % len] = bytes1(badChar);
        bool ok = _usernameAllowed(bytes1(badChar));
        vm.prank(bob);
        if (!ok) vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setProfile(string(b), "", "");
    }

    function test_cid_boundaries() public {
        vm.startPrank(alice);
        dir.setProfile("alice", _repeat("a", 32), _repeat("Z", 100));
        vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", _repeat("a", 31), "");
        vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", "", _repeat("a", 101));
        vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", string.concat(_repeat("a", 40), "/"), "");
        vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", "", string.concat("ipfs://", CID0));
        vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", string.concat(_repeat("a", 40), "_"), "");
        vm.stopPrank();
    }

    function testFuzz_cidFilter(bytes memory raw) public {
        bool ok = raw.length == 0 || (raw.length >= 32 && raw.length <= 100);
        for (uint256 i; ok && i < raw.length; ++i) {
            bytes1 c = raw[i];
            ok = (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9");
        }
        vm.prank(alice);
        if (!ok) vm.expectRevert(ICreatorDirectory.BadCid.selector);
        dir.setProfile("alice", string(raw), "");
    }

    function test_rename_freesOldName_andRemovesBadge() public {
        _appointAll();
        _profile(alice, "first_name");
        vm.warp(T0 + 100);
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        assertTrue(dir.profileOf(alice).verified);
        assertEq(dir.profileOf(alice).verifiedAt, T0 + 100);

        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.VerifiedSet(alice, false, alice);
        dir.setProfile("second_name", "", "");

        ICreatorDirectory.Profile memory p = dir.profileOf(alice);
        assertEq(p.username, "second_name");
        assertFalse(p.verified);
        assertEq(p.verifiedAt, 0);
        assertEq(dir.ownerOfUsername("first_name"), address(0));
        assertEq(dir.ownerOfUsername("second_name"), alice);

        // The freed name can be taken by someone else; alice cannot get it back.
        _profile(bob, "first_name");
        assertEq(dir.ownerOfUsername("first_name"), bob);
        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.UsernameTaken.selector);
        dir.setProfile("first_name", "", "");
        assertEq(dir.creatorCount(), 2);
    }

    function test_sameName_keepsBadge() public {
        _appointAll();
        _profile(alice, "alice");
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        vm.warp(T0 + 1 days);
        vm.prank(alice);
        dir.setProfile("alice", CID1, "");
        ICreatorDirectory.Profile memory p = dir.profileOf(alice);
        assertTrue(p.verified);
        assertEq(p.verifiedAt, T0);
        assertEq(p.updatedAt, T0 + 1 days);
        assertEq(p.avatar, CID1);
    }

    function test_clearProfile() public {
        _appointAll();
        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.NoProfile.selector);
        dir.clearProfile();

        _profile(alice, "alice");
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        vm.prank(moderatorKey);
        dir.setHidden(alice, true, "spam");

        vm.warp(T0 + 7);
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.ProfileCleared(alice, "alice");
        dir.clearProfile();

        ICreatorDirectory.Profile memory p = dir.profileOf(alice);
        assertEq(p.username, "");
        assertEq(p.avatar, "");
        assertEq(p.bio, "");
        assertFalse(p.verified);
        assertEq(p.verifiedAt, 0);
        assertEq(p.updatedAt, T0 + 7);
        assertTrue(p.hidden, "clearing must not undo a hide");
        assertEq(dir.ownerOfUsername("alice"), address(0));
        assertEq(dir.creatorCount(), 1, "stays listed");

        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.NoProfile.selector);
        dir.clearProfile();

        // The name is free again, and a recreated profile is still hidden and unverified.
        _profile(bob, "alice");
        _profile(alice, "alice_new");
        assertTrue(dir.profileOf(alice).hidden);
        assertFalse(dir.profileOf(alice).verified);
        assertEq(dir.creatorCount(), 2);
    }

    // ------------------------------------------------------------------ reserved names

    function test_reserved_rights() public {
        vm.prank(stranger);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setReserved("binance", true);
        vm.prank(guardian);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setReserved("binance", true);
        _appointAll();
        address[3] memory roles = [verifierKey, moderatorKey, reporterKey];
        for (uint256 i; i < 3; ++i) {
            vm.prank(roles[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setReserved("binance", true);
        }

        vm.prank(multisig);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.UsernameReserved("binance", true);
        dir.setReserved("binance", true);
        assertTrue(dir.isReserved("binance"));

        vm.prank(address(tl));
        dir.setReserved("more_team", true);
        assertTrue(dir.isReserved("more_team"));

        vm.prank(address(tl));
        dir.setReserved("binance", false);
        assertFalse(dir.isReserved("binance"));

        vm.prank(multisig);
        vm.expectRevert(ICreatorDirectory.BadUsername.selector);
        dir.setReserved("Binance", true);
    }

    function test_reserved_cannotRegister() public {
        vm.prank(multisig);
        dir.setReserved("official", true);
        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.UsernameIsReserved.selector);
        dir.setProfile("official", "", "");

        // Renaming to a reserved name is blocked as well, and leaves the profile unchanged.
        _profile(alice, "alice");
        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.UsernameIsReserved.selector);
        dir.setProfile("official", "", "");
        assertEq(dir.profileOf(alice).username, "alice");

        vm.prank(multisig);
        dir.setReserved("official", false);
        vm.prank(alice);
        dir.setProfile("official", "", "");
        assertEq(dir.ownerOfUsername("official"), alice);
    }

    function test_reserved_holderKeepsName_untilChanged() public {
        _appointAll();
        _profile(alice, "support");
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        vm.prank(multisig);
        dir.setReserved("support", true);

        // The holder may still update the rest of its profile, keeping name and badge.
        vm.prank(alice);
        dir.setProfile("support", CID1, "");
        assertEq(dir.ownerOfUsername("support"), alice);
        assertTrue(dir.profileOf(alice).verified);

        // Once changed, nobody can take it, including the former holder.
        vm.prank(alice);
        dir.setProfile("alice", "", "");
        assertEq(dir.ownerOfUsername("support"), address(0));
        vm.prank(bob);
        vm.expectRevert(ICreatorDirectory.UsernameIsReserved.selector);
        dir.setProfile("support", "", "");
        vm.prank(alice);
        vm.expectRevert(ICreatorDirectory.UsernameIsReserved.selector);
        dir.setProfile("support", "", "");
    }

    // ------------------------------------------------------------------ badge

    function test_badge_disabledWhileNoVerifier() public {
        _profile(alice, "alice");
        address[5] memory callers = [address(tl), guardian, multisig, stranger, alice];
        for (uint256 i; i < callers.length; ++i) {
            vm.prank(callers[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setVerified(alice, true);
        }
        // Even a zero sender cannot pass the "verifier is zero" check.
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerified(alice, true);
        assertFalse(dir.profileOf(alice).verified);
    }

    function test_badge_grantRules() public {
        _appointAll();
        _profile(alice, "alice");
        _profile(verifierKey, "the_verifier");

        vm.prank(verifierKey);
        vm.expectRevert(ICreatorDirectory.SelfVerification.selector);
        dir.setVerified(verifierKey, true);

        vm.prank(verifierKey);
        vm.expectRevert(ICreatorDirectory.NoProfile.selector);
        dir.setVerified(bob, true);

        address[5] memory notVerifier = [address(tl), guardian, multisig, moderatorKey, reporterKey];
        for (uint256 i; i < notVerifier.length; ++i) {
            vm.prank(notVerifier[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setVerified(alice, true);
        }
        vm.prank(alice);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerified(alice, true);

        vm.warp(T0 + 9);
        vm.prank(verifierKey);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.VerifiedSet(alice, true, verifierKey);
        dir.setVerified(alice, true);
        assertTrue(dir.profileOf(alice).verified);
        assertEq(dir.profileOf(alice).verifiedAt, T0 + 9);

        // Granting again keeps the original time.
        vm.warp(T0 + 99);
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        assertEq(dir.profileOf(alice).verifiedAt, T0 + 9);

        // A new verifier can verify the old one; the old one can no longer grant.
        vm.prank(address(tl));
        dir.setVerifier(carol);
        vm.prank(carol);
        dir.setVerified(verifierKey, true);
        assertTrue(dir.profileOf(verifierKey).verified);
        _profile(bob, "bob");
        vm.prank(verifierKey);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerified(bob, true);
    }

    function test_badge_revokeRights() public {
        _appointAll();
        _profile(alice, "alice");
        address[4] memory revokers = [verifierKey, multisig, address(tl), guardian];
        for (uint256 i; i < revokers.length; ++i) {
            vm.prank(verifierKey);
            dir.setVerified(alice, true);
            vm.prank(revokers[i]);
            vm.expectEmit(true, true, true, true, address(dir));
            emit ICreatorDirectory.VerifiedSet(alice, false, revokers[i]);
            dir.setVerified(alice, false);
            assertFalse(dir.profileOf(alice).verified);
            assertEq(dir.profileOf(alice).verifiedAt, 0);
        }
        vm.prank(verifierKey);
        dir.setVerified(alice, true);
        address[4] memory denied = [moderatorKey, reporterKey, stranger, alice];
        for (uint256 i; i < denied.length; ++i) {
            vm.prank(denied[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setVerified(alice, false);
        }
        assertTrue(dir.profileOf(alice).verified);
    }

    /// @dev A leaked verifier key: the pauser removes the verifier at once, then revokes the badges it granted.
    function test_badge_leakedVerifierStoppedByPauser() public {
        _appointAll();
        _profile(alice, "scam_one");
        vm.prank(verifierKey);
        dir.setVerified(alice, true);

        vm.prank(multisig);
        dir.setVerifier(address(0));
        _profile(bob, "scam_two");
        vm.prank(verifierKey);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerified(bob, true);

        vm.prank(multisig);
        dir.setVerified(alice, false);
        assertFalse(dir.profileOf(alice).verified);
    }

    // ------------------------------------------------------------------ moderation

    function test_hidden_rights() public {
        _appointAll();
        _profile(alice, "alice");
        address[4] memory hiders = [moderatorKey, multisig, address(tl), guardian];
        for (uint256 i; i < hiders.length; ++i) {
            vm.prank(hiders[i]);
            vm.expectEmit(true, true, true, true, address(dir));
            emit ICreatorDirectory.ProfileHidden(alice, true, "impersonation", hiders[i]);
            dir.setHidden(alice, true, "impersonation");
            assertTrue(dir.profileOf(alice).hidden);
            vm.prank(moderatorKey);
            dir.setHidden(alice, false, "");
            assertFalse(dir.profileOf(alice).hidden);
        }
        address[4] memory cannotHide = [verifierKey, reporterKey, stranger, alice];
        for (uint256 i; i < cannotHide.length; ++i) {
            vm.prank(cannotHide[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setHidden(alice, true, "");
        }

        vm.prank(guardian);
        dir.setHidden(alice, true, "x");
        address[5] memory cannotUnhide = [multisig, guardian, verifierKey, stranger, alice];
        for (uint256 i; i < cannotUnhide.length; ++i) {
            vm.prank(cannotUnhide[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.setHidden(alice, false, "");
        }
        vm.prank(address(tl));
        dir.setHidden(alice, false, "appeal");
        assertFalse(dir.profileOf(alice).hidden);

        vm.prank(moderatorKey);
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        dir.setHidden(address(0), true, "");
    }

    function test_hidden_unhideWithoutModerator_timelockOnly() public {
        vm.prank(multisig);
        dir.setHidden(alice, true, "pre-emptive");
        assertTrue(dir.profileOf(alice).hidden);
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setHidden(alice, false, "");
        vm.prank(address(tl));
        dir.setHidden(alice, false, "");
        assertFalse(dir.profileOf(alice).hidden);
    }

    function test_hidden_unhideByTimelockNeedsGuardianVeto() public {
        vm.prank(multisig);
        dir.setHidden(alice, true, "");
        vm.startPrank(address(tl));
        tl.revokeRole(tl.PROPOSER_ROLE(), guardian);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        dir.setHidden(alice, false, "");
        vm.stopPrank();
    }

    function test_hidden_survivesRename() public {
        _appointAll();
        _profile(alice, "alice");
        vm.prank(moderatorKey);
        dir.setHidden(alice, true, "");
        vm.prank(alice);
        dir.setProfile("alice_two", "", "");
        assertTrue(dir.profileOf(alice).hidden);
    }

    // ------------------------------------------------------------------ reports

    function test_report_reporterOnly() public {
        ICreatorDirectory.PoolStats[] memory ps = new ICreatorDirectory.PoolStats[](1);
        ps[0] = _poolStats(uint64(T0));
        ICreatorDirectory.CreatorStats[] memory cs = new ICreatorDirectory.CreatorStats[](1);
        cs[0] = _creatorStats(uint64(T0));

        // Nobody can report while the reporter is zero.
        address[4] memory callers = [address(tl), guardian, multisig, address(0)];
        for (uint256 i; i < callers.length; ++i) {
            vm.startPrank(callers[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.reportPools(_one(address(0xB0011)), ps);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.reportCreators(_one(alice), cs);
            vm.stopPrank();
        }
        _appointAll();
        address[6] memory denied = [address(tl), guardian, multisig, verifierKey, moderatorKey, stranger];
        for (uint256 i; i < denied.length; ++i) {
            vm.startPrank(denied[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.reportPools(_one(address(0xB0011)), ps);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            dir.reportCreators(_one(alice), cs);
            vm.stopPrank();
        }
        vm.startPrank(reporterKey);
        dir.reportPools(_one(address(0xB0011)), ps);
        dir.reportCreators(_one(alice), cs);
        vm.stopPrank();
    }

    function test_report_storedExactly() public {
        _appointAll();
        ICreatorDirectory.PoolStats memory s = _poolStats(uint64(T0 - 1));
        s.settledAt = uint64(T0 - 2);
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.PoolStatsReported(address(0xB0011), uint64(T0 - 1));
        _reportPool(address(0xB0011), s);
        assertEq(abi.encode(dir.poolStats(address(0xB0011))), abi.encode(s));

        ICreatorDirectory.CreatorStats memory c = _creatorStats(uint64(T0));
        vm.expectEmit(true, true, true, true, address(dir));
        emit ICreatorDirectory.CreatorStatsReported(alice, uint64(T0));
        _reportCreator(alice, c);
        assertEq(abi.encode(dir.creatorStats(alice)), abi.encode(c));

        // Unreported entries read as all zero (asOf 0 = never reported).
        assertEq(dir.poolStats(address(0xDEAD)).asOf, 0);
        assertEq(dir.creatorStats(bob).asOf, 0);
    }

    function test_report_extremeValuesStored() public {
        _appointAll();
        ICreatorDirectory.PoolStats memory s;
        s.asOf = uint64(T0);
        s.openedAt = uint64(T0);
        s.originalCreator = alice;
        s.maxDrawdownBps = type(uint32).max;
        s.return7d = type(int32).min;
        s.return30d = type(int32).max;
        s.return90d = -10_000;
        s.return365d = type(int32).min;
        s.returnAll = type(int32).min;
        s.traders = type(uint32).max;
        s.traders30d = type(uint32).max;
        s.volumeUsd = type(uint128).max;
        s.volume30dUsd = type(uint128).max;
        _reportPool(address(0xB0011), s);
        assertEq(abi.encode(dir.poolStats(address(0xB0011))), abi.encode(s));

        ICreatorDirectory.CreatorStats memory c;
        c.asOf = uint64(T0);
        c.maxDrawdownBps = 10_000;
        c.return30d = type(int32).min;
        c.return90d = type(int32).min;
        c.return365d = type(int32).min;
        c.returnAll = type(int32).min;
        _reportCreator(alice, c);
        assertEq(abi.encode(dir.creatorStats(alice)), abi.encode(c));
    }

    function test_report_asOfRules() public {
        _appointAll();
        address pool = address(0xB0011);
        ICreatorDirectory.PoolStats memory s = _poolStats(uint64(T0));

        s.asOf = 0;
        s.openedAt = 0;
        s.firstSampleAt = 0;
        s.samples = 0;
        _expectBadPool(pool, s);

        _expectBadPool(pool, _poolStats(uint64(T0 + 1))); // in the future
        _reportPool(pool, _poolStats(uint64(T0 - 100)));
        _expectBadPool(pool, _poolStats(uint64(T0 - 101))); // older than stored
        _reportPool(pool, _poolStats(uint64(T0 - 100))); // equal is allowed
        _reportPool(pool, _poolStats(uint64(T0)));
        assertEq(dir.poolStats(pool).asOf, T0);

        // Same rules for creators.
        ICreatorDirectory.CreatorStats memory c = _creatorStats(0);
        _expectBadCreator(alice, c);
        _expectBadCreator(alice, _creatorStats(uint64(T0 + 1)));
        _reportCreator(alice, _creatorStats(uint64(T0 - 100)));
        _expectBadCreator(alice, _creatorStats(uint64(T0 - 101)));
        _reportCreator(alice, _creatorStats(uint64(T0 - 100)));
        _reportCreator(alice, _creatorStats(uint64(T0)));
        assertEq(dir.creatorStats(alice).asOf, T0);
    }

    function testFuzz_report_monotonic(uint64 first, uint64 second, uint32 wait) public {
        _appointAll();
        first = uint64(bound(first, 41 days, T0));
        vm.warp(uint256(T0) + wait);
        second = uint64(bound(second, 41 days, uint256(T0) + wait + 10));
        _reportPool(address(0xB0011), _poolStats(first));
        _reportCreator(alice, _creatorStats(first));
        bool ok = second >= first && second <= block.timestamp;
        if (ok) {
            _reportPool(address(0xB0011), _poolStats(second));
            _reportCreator(alice, _creatorStats(second));
            assertEq(dir.poolStats(address(0xB0011)).asOf, second);
            assertEq(dir.creatorStats(alice).asOf, second);
        } else {
            _expectBadPool(address(0xB0011), _poolStats(second));
            _expectBadCreator(alice, _creatorStats(second));
            assertEq(dir.poolStats(address(0xB0011)).asOf, first);
            assertEq(dir.creatorStats(alice).asOf, first);
        }
    }

    function test_report_lengthAndBatchBounds() public {
        _appointAll();
        vm.startPrank(reporterKey);
        address[] memory two = new address[](2);
        two[0] = address(0xB001);
        two[1] = address(0xB002);
        ICreatorDirectory.PoolStats[] memory ps = new ICreatorDirectory.PoolStats[](1);
        ps[0] = _poolStats(uint64(T0));
        vm.expectRevert(ICreatorDirectory.LengthMismatch.selector);
        dir.reportPools(two, ps);
        ICreatorDirectory.CreatorStats[] memory cs = new ICreatorDirectory.CreatorStats[](1);
        cs[0] = _creatorStats(uint64(T0));
        vm.expectRevert(ICreatorDirectory.LengthMismatch.selector);
        dir.reportCreators(two, cs);

        // Empty batches are a no-op.
        dir.reportPools(new address[](0), new ICreatorDirectory.PoolStats[](0));
        dir.reportCreators(new address[](0), new ICreatorDirectory.CreatorStats[](0));

        uint256 max = dir.MAX_BATCH();
        address[] memory many = new address[](max + 1);
        ICreatorDirectory.PoolStats[] memory manyPs = new ICreatorDirectory.PoolStats[](max + 1);
        ICreatorDirectory.CreatorStats[] memory manyCs = new ICreatorDirectory.CreatorStats[](max + 1);
        for (uint256 i; i < max + 1; ++i) {
            many[i] = address(uint160(0x10000 + i));
            manyPs[i] = _poolStats(uint64(T0));
            manyCs[i] = _creatorStats(uint64(T0));
        }
        vm.expectRevert(ICreatorDirectory.BadReport.selector);
        dir.reportPools(many, manyPs);
        vm.expectRevert(ICreatorDirectory.BadReport.selector);
        dir.reportCreators(many, manyCs);

        assembly {
            mstore(many, max)
            mstore(manyPs, max)
            mstore(manyCs, max)
        }
        uint256 g = gasleft();
        dir.reportPools(many, manyPs);
        uint256 poolGas = g - gasleft();
        g = gasleft();
        dir.reportCreators(many, manyCs);
        uint256 creatorGas = g - gasleft();
        vm.stopPrank();
        emit log_named_uint("reportPools gas, 100 new entries", poolGas);
        emit log_named_uint("reportCreators gas, 100 new entries", creatorGas);
        assertLt(poolGas, 12_000_000);
        assertLt(creatorGas, 15_000_000);
        assertEq(dir.creatorCount(), max);
    }

    function test_report_zeroKeyRejected() public {
        _appointAll();
        _expectBadPool(address(0), _poolStats(uint64(T0)));
        _expectBadCreator(address(0), _creatorStats(uint64(T0)));
    }

    /// @dev One bad entry reverts the whole batch: nothing is stored and nobody is listed.
    function test_report_batchIsAtomic() public {
        _appointAll();
        address[] memory cs = new address[](3);
        cs[0] = alice;
        cs[1] = bob;
        cs[2] = carol;
        ICreatorDirectory.CreatorStats[] memory st = new ICreatorDirectory.CreatorStats[](3);
        st[0] = _creatorStats(uint64(T0));
        st[1] = _creatorStats(uint64(T0));
        st[2] = _creatorStats(uint64(T0 + 1));
        vm.prank(reporterKey);
        vm.expectRevert(ICreatorDirectory.BadReport.selector);
        dir.reportCreators(cs, st);
        assertEq(dir.creatorCount(), 0);
        assertEq(dir.creatorStats(alice).asOf, 0);
    }

    function test_report_poolConsistencyRules() public {
        _appointAll();
        address pool = address(0xB0011);
        ICreatorDirectory.PoolStats memory s;

        s = _poolStats(uint64(T0));
        s.originalCreator = address(0);
        _expectBadPool(pool, s);

        s = _poolStats(uint64(T0));
        s.openedAt = 0;
        s.firstSampleAt = 0;
        s.samples = 0;
        _expectBadPool(pool, s);

        s = _poolStats(uint64(T0 - 10));
        s.openedAt = uint64(T0 - 9); // opened after asOf
        s.firstSampleAt = 0;
        s.samples = 0;
        _expectBadPool(pool, s);

        s = _poolStats(uint64(T0));
        s.settledAt = s.openedAt - 1;
        _expectBadPool(pool, s);
        s.settledAt = s.asOf + 0; // equal to asOf is fine
        _reportPool(pool, s);
        s = _poolStats(uint64(T0 - 5));
        s.asOf = uint64(T0);
        s.settledAt = uint64(T0) + 0;
        _reportPool(pool, s);

        address pool2 = address(0xB002);
        s = _poolStats(uint64(T0 - 10));
        s.settledAt = uint64(T0 - 9); // after asOf
        _expectBadPool(pool2, s);

        s = _poolStats(uint64(T0));
        s.samples = 0; // samples without a first sample time
        _expectBadPool(pool2, s);
        s = _poolStats(uint64(T0));
        s.firstSampleAt = 0; // first sample time without samples
        _expectBadPool(pool2, s);
        s = _poolStats(uint64(T0));
        s.firstSampleAt = s.openedAt - 1;
        _expectBadPool(pool2, s);
        s = _poolStats(uint64(T0 - 10));
        s.firstSampleAt = uint64(T0 - 9);
        _expectBadPool(pool2, s);

        s = _poolStats(uint64(T0));
        s.traders30d = s.traders + 1;
        _expectBadPool(pool2, s);
        s = _poolStats(uint64(T0));
        s.volume30dUsd = s.volumeUsd + 1;
        _expectBadPool(pool2, s);

        s = _poolStats(uint64(T0));
        s.maxDrawdownBps = 10_001;
        _expectBadPool(pool2, s);
        s.maxDrawdownBps = type(uint32).max - 1;
        _expectBadPool(pool2, s);
        s.maxDrawdownBps = 10_000;
        _reportPool(pool2, s);

        for (uint256 k; k < 5; ++k) {
            s = _poolStats(uint64(T0));
            if (k == 0) s.return7d = -10_001;
            if (k == 1) s.return30d = -10_001;
            if (k == 2) s.return90d = -10_001;
            if (k == 3) s.return365d = type(int32).min + 1;
            if (k == 4) s.returnAll = -10_001;
            _expectBadPool(pool2, s);
        }

        // Empty history with sentinels is accepted.
        s = _poolStats(uint64(T0));
        s.samples = 0;
        s.firstSampleAt = 0;
        s.maxDrawdownBps = type(uint32).max;
        s.return7d = s.return30d = s.return90d = s.return365d = s.returnAll = type(int32).min;
        s.traders = s.traders30d = 0;
        s.volumeUsd = s.volume30dUsd = 0;
        _reportPool(address(0xB003), s);
    }

    function test_report_creatorConsistencyRules() public {
        _appointAll();
        ICreatorDirectory.CreatorStats memory c;

        c = _creatorStats(uint64(T0));
        c.survived = c.survivalEligible + 1;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.survivalEligible = c.created + 1;
        c.survived = 0;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.created = c.operated + 1;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.live = c.operated + 1;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.traders30d = c.traders + 1;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.volume30dUsd = c.volumeUsd + 1;
        _expectBadCreator(alice, c);
        c = _creatorStats(uint64(T0));
        c.maxDrawdownBps = 10_001;
        _expectBadCreator(alice, c);
        for (uint256 k; k < 4; ++k) {
            c = _creatorStats(uint64(T0));
            if (k == 0) c.return30d = -10_001;
            if (k == 1) c.return90d = -10_001;
            if (k == 2) c.return365d = -10_001;
            if (k == 3) c.returnAll = -10_001;
            _expectBadCreator(alice, c);
        }
        assertEq(dir.creatorCount(), 0);

        // A taken-over operator that opened nothing: created 0, operated 1, live 1.
        c = _creatorStats(uint64(T0));
        c.created = 0;
        c.survivalEligible = 0;
        c.survived = 0;
        c.operated = 1;
        c.live = 1;
        _reportCreator(bob, c);
        assertEq(dir.creatorStats(bob).operated, 1);
    }

    function test_reportPools_doesNotListCreators() public {
        _appointAll();
        _reportPool(address(0xB0011), _poolStats(uint64(T0)));
        assertEq(dir.creatorCount(), 0);
    }

    // ------------------------------------------------------------------ list and paging

    function test_list_noDuplicates_profileThenReport() public {
        _appointAll();
        _profile(alice, "alice");
        _reportCreator(alice, _creatorStats(uint64(T0)));
        _reportCreator(bob, _creatorStats(uint64(T0)));
        _profile(bob, "bob");
        _reportCreator(alice, _creatorStats(uint64(T0)));
        vm.prank(alice);
        dir.clearProfile();
        _profile(alice, "alice2");
        assertEq(dir.creatorCount(), 2);
        address[] memory page = dir.creatorsPage(0, 10);
        assertEq(page.length, 2);
        assertEq(page[0], alice);
        assertEq(page[1], bob);
    }

    function test_paging_beyond50() public {
        _appointAll();
        uint256 n = 123;
        for (uint256 i; i < n; ++i) {
            address a = address(uint160(0x5000 + i));
            if (i % 2 == 0) {
                vm.prank(a);
                dir.setProfile(string.concat("user_", vm.toString(i)), "", "");
            } else {
                _reportCreator(a, _creatorStats(uint64(T0)));
            }
        }
        assertEq(dir.creatorCount(), n);

        uint256 seen;
        for (uint256 offset; offset < n; offset += 50) {
            address[] memory page = dir.creatorsPage(offset, 50);
            assertEq(page.length, offset + 50 <= n ? 50 : n - offset);
            for (uint256 j; j < page.length; ++j) {
                assertEq(page[j], address(uint160(0x5000 + offset + j)), "first-seen order");
                ++seen;
            }
        }
        assertEq(seen, n);
        assertEq(dir.creatorsPage(n, 50).length, 0);
        assertEq(dir.creatorsPage(n + 1, 50).length, 0);
        assertEq(dir.creatorsPage(type(uint256).max, 50).length, 0);
        assertEq(dir.creatorsPage(0, 0).length, 0);
        assertEq(dir.creatorsPage(100, type(uint256).max).length, n - 100);
        assertEq(dir.creatorsPage(0, type(uint256).max).length, n);
    }

    function testFuzz_paging(uint8 count, uint256 offset, uint256 limit) public {
        _appointAll();
        for (uint256 i; i < count; ++i) {
            _reportCreator(address(uint160(0x9000 + i)), _creatorStats(uint64(T0)));
        }
        address[] memory page = dir.creatorsPage(offset, limit);
        uint256 expected = offset >= count ? 0 : (limit < count - offset ? limit : count - offset);
        assertEq(page.length, expected);
        for (uint256 j; j < page.length; ++j) {
            assertEq(page[j], address(uint160(0x9000 + offset + j)));
        }
    }

    // ------------------------------------------------------------------ batch views

    function test_batchViews() public {
        _appointAll();
        _profile(alice, "alice");
        _profile(bob, "bob");
        vm.prank(verifierKey);
        dir.setVerified(bob, true);
        address[] memory who = new address[](3);
        who[0] = alice;
        who[1] = carol;
        who[2] = bob;
        ICreatorDirectory.Profile[] memory ps = dir.profilesOf(who);
        assertEq(ps.length, 3);
        assertEq(ps[0].username, "alice");
        assertEq(ps[1].username, "");
        assertEq(ps[2].username, "bob");
        assertTrue(ps[2].verified);

        _reportPool(address(0xB001), _poolStats(uint64(T0)));
        address[] memory pools = new address[](2);
        pools[0] = address(0xB001);
        pools[1] = address(0xB002);
        ICreatorDirectory.PoolStats[] memory st = dir.poolStatsOf(pools);
        assertEq(st.length, 2);
        assertEq(abi.encode(st[0]), abi.encode(_poolStats(uint64(T0))));
        assertEq(st[1].asOf, 0);

        _reportCreator(carol, _creatorStats(uint64(T0)));
        ICreatorDirectory.CreatorStats[] memory cst = dir.creatorStatsOf(who);
        assertEq(cst.length, 3);
        assertEq(cst[0].asOf, 0);
        assertEq(abi.encode(cst[1]), abi.encode(_creatorStats(uint64(T0))));

        assertEq(dir.profilesOf(new address[](0)).length, 0);
    }

    // ------------------------------------------------------------------ gas

    function test_gas_typicalProfile() public {
        vm.prank(alice);
        uint256 g = gasleft();
        dir.setProfile("alice_trader", CID0, CID1);
        uint256 used = g - gasleft();
        emit log_named_uint("setProfile gas, new profile with avatar and bio", used);
        assertLt(used, 400_000);
    }
}

/// @notice Random profile operations by a few accounts over a small set of names.
contract DirectoryHandler is Test {
    CreatorDirectory internal dir;
    address internal verifierKey;
    address[4] internal accounts;
    string[5] internal names = ["alpha", "bravo", "charlie", "delta", "echo"];

    constructor(CreatorDirectory dir_, address verifier_) {
        dir = dir_;
        verifierKey = verifier_;
        for (uint256 i; i < 4; ++i) {
            accounts[i] = address(uint160(0xACC0 + i));
        }
    }

    function nameCount() external view returns (uint256) {
        return names.length;
    }

    function nameAt(uint256 i) external view returns (string memory) {
        return names[i];
    }

    function account(uint256 i) external view returns (address) {
        return accounts[i];
    }

    function setProfile(uint256 a, uint256 n) external {
        vm.prank(accounts[a % 4]);
        try dir.setProfile(names[n % 5], "", "") {} catch {}
    }

    function clearProfile(uint256 a) external {
        vm.prank(accounts[a % 4]);
        try dir.clearProfile() {} catch {}
    }

    function verify(uint256 a) external {
        vm.prank(verifierKey);
        try dir.setVerified(accounts[a % 4], true) {} catch {}
    }
}

contract CreatorDirectoryInvariantTest is CreatorDirectoryBase {
    DirectoryHandler internal handler;

    function setUp() public override {
        super.setUp();
        _appointAll();
        handler = new DirectoryHandler(dir, verifierKey);
        targetContract(address(handler));
    }

    /// @dev Name ownership and profiles always agree, and a badge only exists on an account with a profile.
    function invariant_namesAndProfilesAgree() public view {
        for (uint256 n; n < handler.nameCount(); ++n) {
            string memory name = handler.nameAt(n);
            address owner = dir.ownerOfUsername(name);
            if (owner != address(0)) assertEq(dir.profileOf(owner).username, name);
        }
        for (uint256 i; i < 4; ++i) {
            ICreatorDirectory.Profile memory p = dir.profileOf(handler.account(i));
            if (bytes(p.username).length != 0) {
                assertEq(dir.ownerOfUsername(p.username), handler.account(i));
            } else {
                assertFalse(p.verified);
            }
            assertEq(p.verified, p.verifiedAt != 0);
        }
        assertLe(dir.creatorCount(), 4);
    }
}
