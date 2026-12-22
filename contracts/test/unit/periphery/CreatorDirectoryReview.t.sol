// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";

import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {CreatorDirectory} from "../../../src/periphery/CreatorDirectory.sol";
import {ICreatorDirectory} from "../../../src/periphery/interfaces/ICreatorDirectory.sol";
import {CreatorDirectoryBase} from "./CreatorDirectory.t.sol";

/// @notice Independent review of `CreatorDirectory`: legitimate edge-case reports that must be accepted, the
///         Guardian and pauser removing roles, and the cost of adding an entry to the creator list.
contract CreatorDirectoryReviewTest is CreatorDirectoryBase {
    function setUp() public override {
        super.setUp();
        _appointAll();
    }

    /// @dev A market opened, sampled and settled in the very block the indexer reports at, with the extreme values an
    ///      honest indexer can produce (returns far above +327 %, exactly -100 %, counters and volume at their type
    ///      maximum, a full drawdown).
    function test_review_pool_edge_reports_are_accepted() public {
        uint64 now_ = uint64(block.timestamp);
        ICreatorDirectory.PoolStats memory s;
        s.asOf = now_;
        s.openedAt = now_;
        s.settledAt = now_;
        s.firstSampleAt = now_;
        s.originalCreator = alice;
        s.samples = 1;
        s.traders = type(uint32).max;
        s.traders30d = type(uint32).max;
        s.maxDrawdownBps = 10_000;
        s.return7d = 32_768; // +327.68 %
        s.return30d = type(int32).max; // the indexer's cap
        s.return90d = -10_000; // value went to zero
        s.return365d = type(int32).min; // NO_RETURN
        s.returnAll = -type(int32).max; // the indexer's lower clamp is never reached by an honest value
        s.volumeUsd = type(uint128).max;
        s.volume30dUsd = type(uint128).max;
        // -type(int32).max is below -100 % and so cannot come from an honest indexer: rejected.
        _expectBadPool(address(0xB00), s);
        s.returnAll = 0;
        _reportPool(address(0xB00), s);
        assertEq(dir.poolStats(address(0xB00)).return7d, 32_768);

        // A market with no samples yet, opened in the reporting block.
        ICreatorDirectory.PoolStats memory e;
        e.asOf = now_;
        e.openedAt = now_;
        e.originalCreator = alice;
        e.maxDrawdownBps = type(uint32).max;
        e.return7d = type(int32).min;
        e.return30d = type(int32).min;
        e.return90d = type(int32).min;
        e.return365d = type(int32).min;
        e.returnAll = type(int32).min;
        _reportPool(address(0xB01), e);

        // The same block reported again (a same-second correction) is accepted.
        e.traders = 1;
        _reportPool(address(0xB01), e);
        assertEq(dir.poolStats(address(0xB01)).traders, 1);
    }

    function test_review_creator_edge_reports_are_accepted() public {
        ICreatorDirectory.CreatorStats memory s;
        s.asOf = uint64(block.timestamp);
        s.maxDrawdownBps = type(uint32).max;
        s.return30d = type(int32).min;
        s.return90d = type(int32).min;
        s.return365d = type(int32).min;
        s.returnAll = type(int32).min;
        _reportCreator(bob, s); // an operator that took markets over but opened none, with no history
        s.created = type(uint32).max;
        s.operated = type(uint32).max;
        s.live = type(uint32).max;
        s.survivalEligible = type(uint32).max;
        s.survived = type(uint32).max;
        s.return30d = type(int32).max;
        s.maxDrawdownBps = 10_000;
        _reportCreator(bob, s);
        assertEq(dir.creatorStats(bob).created, type(uint32).max);
    }

    /// @dev The Guardian (and the pauser) may remove each role at once; neither may appoint.
    function test_review_guardian_and_pauser_zero_every_role_but_cannot_appoint() public {
        vm.startPrank(guardian);
        dir.setVerifier(address(0));
        dir.setModerator(address(0));
        dir.setReporter(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setReporter(guardian);
        vm.stopPrank();
        assertEq(dir.verifier(), address(0));
        assertEq(dir.moderator(), address(0));
        assertEq(dir.reporter(), address(0));

        // With every role at zero, the zero address cannot act as any of them.
        _profile(alice, "alice");
        vm.startPrank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerified(alice, true);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setHidden(alice, true, "x");
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setHidden(alice, false, "x");
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.reportPools(new address[](0), new ICreatorDirectory.PoolStats[](0));
        vm.stopPrank();

        vm.prank(multisig);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setVerifier(multisig);
    }

    /// @dev Review fix: while no moderator is appointed, a call from the zero address must not count as the moderator
    ///      when hiding (unhiding already excluded it). Before the fix `msg.sender != moderator` was false for
    ///      `address(0)`, so the hide went through. Matches MarketBranding, which treats an unset moderator as nobody.
    function test_review_unset_moderator_zero_caller_cannot_hide() public {
        vm.prank(address(tl));
        dir.setModerator(address(0));
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        dir.setHidden(alice, true, "x");
        assertFalse(dir.profileOf(alice).hidden);
        // The appointed moderator, the pauser, the timelock and the Guardian still hide.
        vm.prank(address(tl));
        dir.setModerator(moderatorKey);
        address[4] memory hiders = [moderatorKey, multisig, address(tl), guardian];
        for (uint256 i; i < 4; ++i) {
            vm.prank(hiders[i]);
            dir.setHidden(alice, true, "x");
        }
        assertTrue(dir.profileOf(alice).hidden);
    }

    /// @dev Cost of adding one account to the creator list through the cheapest profile (no media). Recorded for the
    ///      report: the list can be grown by anyone for this gas per wallet.
    function test_review_cheapest_list_entry_gas() public {
        address spammer = address(0x5A11);
        vm.prank(spammer);
        uint256 g = gasleft();
        dir.setProfile("aaa", "", "");
        uint256 used = g - gasleft();
        emit log_named_uint("gas to add one list entry (setProfile, name only)", used);
        // Clearing frees the name for the next wallet but does not remove the entry.
        vm.prank(spammer);
        dir.clearProfile();
        vm.prank(address(0x5A12));
        dir.setProfile("aaa", "", "");
        assertEq(dir.creatorCount(), 2);
    }
}

/// @notice Random profile, reservation, moderation and badge operations, tracking what the verifier saw.
contract DirectoryReviewHandler is Test {
    CreatorDirectory internal dir;
    address internal verifierKey;
    address internal pauserKey;
    address internal moderatorKey;
    address[5] internal accounts;
    string[6] internal names = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"];

    /// @dev The username each account had when its badge was last granted.
    mapping(address => bytes32) public verifiedName;
    /// @dev Set when a name that was reserved at the time was newly registered.
    bool public reservedTaken;
    /// @dev Set when the verifier managed to verify itself.
    bool public selfVerified;

    constructor(CreatorDirectory dir_, address verifier_, address pauser_, address moderator_) {
        dir = dir_;
        verifierKey = verifier_;
        pauserKey = pauser_;
        moderatorKey = moderator_;
        for (uint256 i; i < 4; ++i) {
            accounts[i] = address(uint160(0xBCC0 + i));
        }
        accounts[4] = verifier_;
    }

    function account(uint256 i) external view returns (address) {
        return accounts[i];
    }

    function nameAt(uint256 i) external view returns (string memory) {
        return names[i];
    }

    function setProfile(uint256 a, uint256 n) external {
        address who = accounts[a % 5];
        string memory name = names[n % 6];
        bool wasReserved = dir.isReserved(name);
        bool changes = keccak256(bytes(dir.profileOf(who).username)) != keccak256(bytes(name));
        vm.prank(who);
        try dir.setProfile(name, "", "") {
            if (wasReserved && changes) reservedTaken = true;
        } catch {}
    }

    function clearProfile(uint256 a) external {
        vm.prank(accounts[a % 5]);
        try dir.clearProfile() {} catch {}
    }

    function verify(uint256 a) external {
        address who = accounts[a % 5];
        vm.prank(verifierKey);
        try dir.setVerified(who, true) {
            if (who == verifierKey) selfVerified = true;
            // The invariant runs after every call, so a badge that survived a rename is caught before a re-grant.
            verifiedName[who] = keccak256(bytes(dir.profileOf(who).username));
        } catch {}
    }

    function revoke(uint256 a) external {
        vm.prank(pauserKey);
        dir.setVerified(accounts[a % 5], false);
    }

    function reserve(uint256 n, bool on) external {
        vm.prank(pauserKey);
        dir.setReserved(names[n % 6], on);
    }

    function hide(uint256 a, bool on) external {
        vm.prank(moderatorKey);
        dir.setHidden(accounts[a % 5], on, "r");
    }
}

contract CreatorDirectoryReviewInvariantTest is CreatorDirectoryBase {
    DirectoryReviewHandler internal handler;

    function setUp() public override {
        super.setUp();
        _appointAll();
        handler = new DirectoryReviewHandler(dir, verifierKey, multisig, moderatorKey);
        targetContract(address(handler));
    }

    /// @dev Usernames are unique under every sequence of set, rename, clear, reserve, hide and badge changes; a badge
    ///      is only ever held under the name it was granted for; the verifier never holds its own badge; a reserved
    ///      name is never newly registered.
    function invariant_review_uniqueness_and_badge_binding() public view {
        assertFalse(handler.reservedTaken(), "reserved name registered");
        assertFalse(handler.selfVerified(), "verifier verified itself");
        for (uint256 i; i < 5; ++i) {
            address a = handler.account(i);
            ICreatorDirectory.Profile memory p = dir.profileOf(a);
            if (bytes(p.username).length != 0) {
                assertEq(dir.ownerOfUsername(p.username), a, "owner mapping");
                for (uint256 j = i + 1; j < 5; ++j) {
                    ICreatorDirectory.Profile memory q = dir.profileOf(handler.account(j));
                    assertTrue(keccak256(bytes(p.username)) != keccak256(bytes(q.username)), "duplicate name");
                }
            }
            if (p.verified) {
                assertEq(keccak256(bytes(p.username)), handler.verifiedName(a), "badge survived a rename");
                assertTrue(bytes(p.username).length != 0, "badge without profile");
            }
        }
        for (uint256 n; n < 6; ++n) {
            address o = dir.ownerOfUsername(handler.nameAt(n));
            if (o != address(0)) assertEq(dir.profileOf(o).username, handler.nameAt(n), "stale name owner");
        }
    }
}
