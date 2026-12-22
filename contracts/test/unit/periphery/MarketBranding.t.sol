// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import "../../../src/core/MoreTypes.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {MarketBranding} from "../../../src/periphery/MarketBranding.sol";
import {IMarketBranding} from "../../../src/periphery/interfaces/IMarketBranding.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";

/// @notice `MarketBranding` against the real MarketFactory: who may write, takeover and settlement, moderation,
///         every validation rule at its boundary (with fuzzed byte filters), the batch view and the gas of a
///         typical publication.
contract MarketBrandingTest is MarketFactoryBase {
    MarketBranding internal brand;
    address internal p;
    address internal moderator = acct(77);
    address internal stranger = acct(78);

    string internal constant CID0 = "QmYwAPJzv5CZsnA625s3Xf2nemtYgPpHdWEz79ojWnPbdG"; // CIDv0, 46 bytes
    string internal constant CID1 = "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"; // CIDv1, 59 bytes

    function setUp() public override {
        super.setUp();
        brand = new MarketBranding(address(timelock), guardian, multisig, address(factory));
        p = _open(alice);
        _approveHolder(alice);
    }

    // ---------------------------------------------------------------- helpers

    function _typical() internal pure returns (IMarketBranding.Branding memory b) {
        b.name = unicode"NVDA Steady 2x · 稳健";
        b.logo = CID1;
        b.banner = CID1;
        b.description = CID0;
        b.strategy = CID0;
        b.links = new string[](2);
        b.links[0] = "https://x.com/example";
        b.links[1] = "https://t.me/example_group";
        b.risk = 3;
    }

    function _empty() internal pure returns (IMarketBranding.Branding memory b) {}

    function _named(bytes memory name) internal pure returns (IMarketBranding.Branding memory b) {
        b.name = string(name);
    }

    function _withLink(bytes memory link) internal pure returns (IMarketBranding.Branding memory b) {
        b.links = new string[](1);
        b.links[0] = string(link);
    }

    function _repeat(bytes1 c, uint256 n) internal pure returns (bytes memory out) {
        out = new bytes(n);
        for (uint256 i; i < n; ++i) {
            out[i] = c;
        }
    }

    function _publish(address who, address pool_) internal {
        vm.prank(who);
        brand.setBranding(pool_, _typical());
    }

    function _accepts(IMarketBranding.Branding memory b) internal view returns (bool) {
        try brand.validate(b) {
            return true;
        } catch {
            return false;
        }
    }

    function _expectInvalid(IMarketBranding.Branding memory b, bytes4 err) internal {
        vm.expectRevert(err);
        brand.validate(b);
    }

    /// @dev UTF-8 encoding of one code point (test-side, written independently of the contract's decoder).
    function _utf8(uint256 cp) internal pure returns (bytes memory) {
        if (cp < 0x80) return abi.encodePacked(uint8(cp));
        if (cp < 0x800) return abi.encodePacked(uint8(0xC0 | (cp >> 6)), uint8(0x80 | (cp & 0x3F)));
        if (cp < 0x10000) {
            return
                abi.encodePacked(uint8(0xE0 | (cp >> 12)), uint8(0x80 | ((cp >> 6) & 0x3F)), uint8(0x80 | (cp & 0x3F)));
        }
        return abi.encodePacked(
            uint8(0xF0 | (cp >> 18)),
            uint8(0x80 | ((cp >> 12) & 0x3F)),
            uint8(0x80 | ((cp >> 6) & 0x3F)),
            uint8(0x80 | (cp & 0x3F))
        );
    }

    /// @dev The forbidden ranges as a plain table (the contract uses comparisons; the two must agree).
    function _forbiddenRanges() internal pure returns (uint256[2][] memory r) {
        r = new uint256[2][](16);
        r[0] = [uint256(0x00), 0x1F];
        r[1] = [uint256(0x7F), 0x9F];
        r[2] = [uint256(0xAD), 0xAD];
        r[3] = [uint256(0x34F), 0x34F];
        r[4] = [uint256(0x61C), 0x61C];
        r[5] = [uint256(0x115F), 0x1160];
        r[6] = [uint256(0x180E), 0x180E];
        r[7] = [uint256(0x200B), 0x200F];
        r[8] = [uint256(0x2028), 0x202E];
        r[9] = [uint256(0x2060), 0x206F];
        r[10] = [uint256(0x3164), 0x3164];
        r[11] = [uint256(0xFEFF), 0xFEFF];
        r[12] = [uint256(0xFFA0), 0xFFA0];
        r[13] = [uint256(0xFFF9), 0xFFFB];
        r[14] = [uint256(0xE0000), 0xE007F];
        r[15] = [uint256(0xD800), 0xDFFF]; // surrogates: not encodable in UTF-8
    }

    function _isForbidden(uint256 cp) internal pure returns (bool) {
        uint256[2][] memory r = _forbiddenRanges();
        for (uint256 i; i < r.length; ++i) {
            if (cp >= r[i][0] && cp <= r[i][1]) return true;
        }
        return false;
    }

    function _contains(bytes memory hay, bytes memory needle) internal pure returns (bool) {
        if (needle.length > hay.length) return false;
        for (uint256 i; i + needle.length <= hay.length; ++i) {
            bool eq = true;
            for (uint256 k; k < needle.length; ++k) {
                if (hay[i + k] != needle[k]) {
                    eq = false;
                    break;
                }
            }
            if (eq) return true;
        }
        return false;
    }

    function _assertSame(IMarketBranding.Branding memory a, IMarketBranding.Branding memory b) internal pure {
        assertEq(a.name, b.name, "name");
        assertEq(a.logo, b.logo, "logo");
        assertEq(a.banner, b.banner, "banner");
        assertEq(a.description, b.description, "description");
        assertEq(a.strategy, b.strategy, "strategy");
        assertEq(a.links.length, b.links.length, "links");
        for (uint256 i; i < a.links.length; ++i) {
            assertEq(a.links[i], b.links[i], "link");
        }
        assertEq(a.risk, b.risk, "risk");
    }

    function _settle(address pool_, address who) internal {
        vm.prank(who);
        factory.requestClose(pool_);
        skip(7 days);
        _fresh();
        factory.settle(pool_);
        assertEq(uint8(_info(pool_).state), uint8(IMarketFactory.State.Settled));
    }

    // ---------------------------------------------------------------- deployment

    function test_constructor_wires_roles_and_limits() public view {
        assertEq(brand.factory(), address(factory));
        assertEq(brand.timelock(), address(timelock));
        assertEq(brand.guardian(), guardian);
        assertEq(brand.pauser(), multisig);
        assertEq(brand.moderator(), address(0), "nobody moderates until appointed");
        assertEq(brand.MAX_NAME_BYTES(), 48);
        assertEq(brand.MAX_CID_BYTES(), 100);
        assertEq(brand.MAX_LINKS(), 4);
        assertEq(brand.MAX_LINK_BYTES(), 128);
        assertEq(brand.MAX_RISK(), 5);
    }

    function test_runtime_size_is_within_the_limit() public view {
        assertLt(address(brand).code.length, 24_000);
    }

    function test_constructor_rejects_a_missing_factory() public {
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new MarketBranding(address(timelock), guardian, multisig, address(0));
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new MarketBranding(address(timelock), guardian, multisig, stranger);
        vm.expectRevert(MoreAuth.ZeroAddress.selector);
        new MarketBranding(address(timelock), guardian, address(0), address(factory));
    }

    // ---------------------------------------------------------------- publishing

    function test_setBranding_stores_the_record_and_binds_chain_and_pool() public {
        vm.chainId(56);
        vm.warp(T0 + 123);
        IMarketBranding.Branding memory b = _typical();
        vm.expectEmit(true, true, true, true, address(brand));
        emit IMarketBranding.BrandingSet(56, p, alice, 1, b);
        vm.prank(alice);
        brand.setBranding(p, b);

        IMarketBranding.Record memory r = brand.brandingOf(p);
        _assertSame(r.branding, b);
        assertEq(r.author, alice);
        assertEq(r.updatedAt, T0 + 123);
        assertEq(r.version, 1);
        assertTrue(r.current);
        assertFalse(r.hidden);
    }

    function test_setBranding_replaces_every_field_and_drops_old_links() public {
        _publish(alice, p);
        IMarketBranding.Branding memory b = _named("Short");
        b.links = new string[](1);
        b.links[0] = "https://example.org";
        skip(1 hours);
        vm.prank(alice);
        brand.setBranding(p, b);

        IMarketBranding.Record memory r = brand.brandingOf(p);
        _assertSame(r.branding, b);
        assertEq(r.branding.links.length, 1, "old links removed");
        assertEq(r.version, 2);
        assertEq(r.updatedAt, block.timestamp);
    }

    /// @dev Links are rewritten in place: any sequence of list lengths and contents reads back exactly as last
    ///      published, with nothing left over from a longer earlier list (also after a clear).
    function testFuzz_republish_links_read_back_exactly(uint8[6] memory counts, uint8 clearAt) public {
        for (uint256 k; k < counts.length; ++k) {
            uint256 n = counts[k] % 5;
            IMarketBranding.Branding memory b;
            b.links = new string[](n);
            for (uint256 i; i < n; ++i) {
                b.links[i] = string(abi.encodePacked("https://", _repeat(bytes1(uint8(0x61 + k)), 1 + i * 30)));
            }
            vm.prank(alice);
            brand.setBranding(p, b);
            _assertSame(brand.brandingOf(p).branding, b);
            if (k == clearAt % 8 && n != 0) {
                vm.prank(alice);
                brand.clearBranding(p);
                assertEq(brand.brandingOf(p).branding.links.length, 0);
            }
        }
    }

    function test_setBranding_only_the_creator() public {
        address[6] memory others = [bob, stranger, moderator, guardian, multisig, address(timelock)];
        vm.prank(address(timelock));
        brand.setModerator(moderator);
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
            brand.setBranding(p, _typical());
        }
        assertEq(brand.brandingOf(p).version, 0, "nothing written");
    }

    function test_setBranding_unknown_market() public {
        address[3] memory pools = [address(0), stranger, address(factory)];
        for (uint256 i; i < pools.length; ++i) {
            vm.prank(alice);
            vm.expectRevert(IMarketBranding.UnknownMarket.selector);
            brand.setBranding(pools[i], _typical());
        }
    }

    /// @dev A registry pool that the factory did not open (made by another registered creator) is unknown here.
    function test_setBranding_registry_pool_outside_the_factory_is_unknown() public {
        address other = _registryPoolOutsideFactory();
        assertTrue(registry.marketIndexPlusOne(other) != 0, "a real registry pool");
        vm.prank(creator);
        vm.expectRevert(IMarketBranding.UnknownMarket.selector);
        brand.setBranding(other, _typical());
    }

    function _registryPoolOutsideFactory() internal returns (address other) {
        if (!registry.isCreator(creator)) {
            vm.prank(address(timelock));
            registry.setCreator(creator, true);
        }
        other = _create(Tier.X2, false, bytes32("outside the factory")).pool;
    }

    function test_setBranding_validation_errors_reach_the_writer() public {
        IMarketBranding.Branding memory b = _typical();
        b.risk = 6;
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.BadRisk.selector);
        brand.setBranding(p, b);

        b = _typical();
        b.name = string(_repeat("a", 49));
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.BadName.selector);
        brand.setBranding(p, b);

        b = _typical();
        b.logo = "not a cid";
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.BadCid.selector);
        brand.setBranding(p, b);

        b = _typical();
        b.links[1] = "http://example.com";
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.BadLink.selector);
        brand.setBranding(p, b);

        b = _typical();
        b.links = new string[](5);
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.TooManyLinks.selector);
        brand.setBranding(p, b);
        assertEq(brand.brandingOf(p).version, 0);
    }

    function test_setBranding_allowed_while_closing() public {
        vm.prank(alice);
        factory.requestClose(p);
        _publish(alice, p);
        assertTrue(brand.brandingOf(p).current);
        assertEq(brand.brandingOf(p).version, 1);
    }

    function test_setBranding_allowed_while_mints_are_paused() public {
        vm.prank(multisig);
        registry.setGlobalMintPaused(true);
        _publish(alice, p);
        assertEq(brand.brandingOf(p).version, 1);
    }

    // ---------------------------------------------------------------- settlement

    function test_settled_market_cannot_publish_but_can_clear() public {
        _publish(alice, p);
        _settle(p, alice);

        vm.prank(alice);
        vm.expectRevert(IMarketBranding.MarketSettled.selector);
        brand.setBranding(p, _typical());
        vm.prank(bob);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.setBranding(p, _typical());

        IMarketBranding.Record memory r = brand.brandingOf(p);
        assertTrue(r.current, "the factory keeps the creator after settlement");
        assertEq(r.version, 1);

        vm.prank(bob);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.clearBranding(p);
        vm.prank(alice);
        brand.clearBranding(p);
        assertEq(brand.brandingOf(p).version, 2);
        assertEq(brand.brandingOf(p).branding.name, "");
    }

    function test_settled_market_can_still_be_hidden() public {
        _publish(alice, p);
        _settle(p, alice);
        vm.prank(guardian);
        brand.setHidden(p, true, "spam");
        assertTrue(brand.brandingOf(p).hidden);
    }

    // ---------------------------------------------------------------- takeover

    function test_takeover_flips_current_and_moves_the_right_to_publish() public {
        _publish(alice, p);
        vm.prank(alice);
        factory.requestClose(p);
        assertTrue(brand.brandingOf(p).current, "still current while closing");

        vm.prank(bob);
        factory.takeOver(p);

        IMarketBranding.Record memory r = brand.brandingOf(p);
        assertFalse(r.current, "old record is not current after takeover");
        assertEq(r.author, alice, "old record stays readable");
        _assertSame(r.branding, _typical());

        vm.prank(alice);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.setBranding(p, _typical());
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.clearBranding(p);

        IMarketBranding.Branding memory b = _named("New operator");
        vm.expectEmit(true, true, true, true, address(brand));
        emit IMarketBranding.BrandingSet(block.chainid, p, bob, 2, b);
        vm.prank(bob);
        brand.setBranding(p, b);
        r = brand.brandingOf(p);
        assertTrue(r.current);
        assertEq(r.author, bob);
        assertEq(r.version, 2);
        _assertSame(r.branding, b);
    }

    function test_takeover_new_creator_may_clear_the_old_record() public {
        _publish(alice, p);
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        factory.takeOver(p);

        vm.expectEmit(true, true, false, true, address(brand));
        emit IMarketBranding.BrandingCleared(p, bob, 2);
        vm.prank(bob);
        brand.clearBranding(p);
        IMarketBranding.Record memory r = brand.brandingOf(p);
        assertEq(r.author, bob);
        assertTrue(r.current);
        assertEq(bytes(r.branding.name).length, 0);
    }

    function test_takeover_back_by_the_old_creator_makes_its_record_current_again() public {
        _publish(alice, p);
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        factory.takeOver(p);
        assertFalse(brand.brandingOf(p).current);
        vm.prank(bob);
        factory.requestClose(p);
        vm.prank(alice);
        factory.takeOver(p);
        assertTrue(brand.brandingOf(p).current, "the record is alice's and alice is the creator again");
    }

    function test_hidden_survives_republish_clear_and_takeover() public {
        _publish(alice, p);
        vm.prank(multisig);
        brand.setHidden(p, true, "impersonation");

        _publish(alice, p);
        assertTrue(brand.brandingOf(p).hidden, "republishing does not unhide");
        vm.prank(alice);
        brand.clearBranding(p);
        assertTrue(brand.brandingOf(p).hidden, "clearing does not unhide");

        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(bob);
        factory.takeOver(p);
        _publish(bob, p);
        assertTrue(brand.brandingOf(p).hidden, "a takeover does not unhide");

        vm.prank(address(timelock));
        brand.setModerator(moderator);
        vm.prank(moderator);
        brand.setHidden(p, false, "reviewed");
        assertFalse(brand.brandingOf(p).hidden);
    }

    // ---------------------------------------------------------------- clearing

    function test_clear_needs_content() public {
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.NothingToClear.selector);
        brand.clearBranding(p);

        _publish(alice, p);
        vm.prank(alice);
        brand.clearBranding(p);
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.NothingToClear.selector);
        brand.clearBranding(p);

        // An all-empty publication leaves nothing to clear either.
        vm.prank(alice);
        brand.setBranding(p, _empty());
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.NothingToClear.selector);
        brand.clearBranding(p);
    }

    function test_clear_removes_everything_and_counts_a_version() public {
        _publish(alice, p);
        skip(1 days);
        vm.expectEmit(true, true, false, true, address(brand));
        emit IMarketBranding.BrandingCleared(p, alice, 2);
        vm.prank(alice);
        brand.clearBranding(p);
        IMarketBranding.Record memory r = brand.brandingOf(p);
        _assertSame(r.branding, _empty());
        assertEq(r.version, 2);
        assertEq(r.updatedAt, block.timestamp);
        assertTrue(r.current);
    }

    function test_clear_any_single_field_counts_as_content() public {
        IMarketBranding.Branding[7] memory bs;
        bs[0].name = "a";
        bs[1].logo = CID0;
        bs[2].banner = CID0;
        bs[3].description = CID0;
        bs[4].strategy = CID0;
        bs[5].links = new string[](1);
        bs[5].links[0] = "https://a";
        bs[6].risk = 1;
        for (uint256 i; i < bs.length; ++i) {
            vm.prank(alice);
            brand.setBranding(p, bs[i]);
            vm.prank(alice);
            brand.clearBranding(p);
        }
        assertEq(brand.brandingOf(p).version, 14);
    }

    function test_clear_rights() public {
        _publish(alice, p);
        address[5] memory others = [bob, stranger, guardian, multisig, address(timelock)];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
            brand.clearBranding(p);
        }
        vm.prank(alice);
        vm.expectRevert(IMarketBranding.UnknownMarket.selector);
        brand.clearBranding(stranger);
    }

    // ---------------------------------------------------------------- moderation

    function test_setModerator_timelock_only() public {
        address[4] memory others = [alice, guardian, multisig, moderator];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            brand.setModerator(moderator);
        }
        vm.expectEmit(true, false, false, true, address(brand));
        emit IMarketBranding.ModeratorSet(moderator);
        vm.prank(address(timelock));
        brand.setModerator(moderator);
        assertEq(brand.moderator(), moderator);

        vm.prank(address(timelock));
        brand.setModerator(address(0));
        assertEq(brand.moderator(), address(0));
    }

    function test_hide_rights() public {
        _publish(alice, p);
        vm.prank(address(timelock));
        brand.setModerator(moderator);

        address[4] memory hiders = [moderator, multisig, guardian, address(timelock)];
        for (uint256 i; i < hiders.length; ++i) {
            vm.prank(hiders[i]);
            vm.expectEmit(true, true, false, true, address(brand));
            emit IMarketBranding.BrandingHidden(p, true, "reason", hiders[i]);
            brand.setHidden(p, true, "reason");
            assertTrue(brand.brandingOf(p).hidden);
            // reset through the moderator
            vm.prank(moderator);
            brand.setHidden(p, false, "");
        }

        address[3] memory others = [alice, bob, stranger];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            brand.setHidden(p, true, "");
        }
    }

    function test_unhide_rights() public {
        _publish(alice, p);
        vm.prank(address(timelock));
        brand.setModerator(moderator);
        vm.prank(guardian);
        brand.setHidden(p, true, "x");

        address[5] memory others = [alice, stranger, multisig, guardian, bob];
        for (uint256 i; i < others.length; ++i) {
            vm.prank(others[i]);
            vm.expectRevert(MoreAuth.NotAuthorized.selector);
            brand.setHidden(p, false, "");
        }
        assertTrue(brand.brandingOf(p).hidden);

        vm.prank(moderator);
        brand.setHidden(p, false, "ok");
        assertFalse(brand.brandingOf(p).hidden);

        vm.prank(guardian);
        brand.setHidden(p, true, "x");
        vm.prank(address(timelock));
        brand.setHidden(p, false, "ok");
        assertFalse(brand.brandingOf(p).hidden);
    }

    function test_without_a_moderator_only_the_timelock_unhides() public {
        vm.prank(multisig);
        brand.setHidden(p, true, "");
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        brand.setHidden(p, false, "");
        vm.prank(address(timelock));
        brand.setHidden(p, false, "");
        assertFalse(brand.brandingOf(p).hidden);
    }

    function test_removed_moderator_loses_its_rights() public {
        vm.startPrank(address(timelock));
        brand.setModerator(moderator);
        brand.setModerator(stranger);
        vm.stopPrank();
        vm.prank(moderator);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        brand.setHidden(p, true, "");
        vm.prank(stranger);
        brand.setHidden(p, true, "");
        assertTrue(brand.brandingOf(p).hidden);
    }

    /// @dev Unhiding and appointing are loosenings: they stop while the Guardian's veto is removed. Hiding never does.
    function test_guardian_veto_removed_blocks_loosening_only() public {
        vm.startPrank(address(timelock));
        timelock.revokeRole(timelock.CANCELLER_ROLE(), guardian);
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        brand.setModerator(moderator);
        brand.setHidden(p, true, "still possible");
        vm.expectRevert(MoreAuth.GuardianVetoRemoved.selector);
        brand.setHidden(p, false, "");
        vm.stopPrank();
        assertTrue(brand.brandingOf(p).hidden);
    }

    function test_hide_before_publication_and_unknown_market() public {
        vm.prank(guardian);
        brand.setHidden(p, true, "pre-emptive");
        IMarketBranding.Record memory r = brand.brandingOf(p);
        assertTrue(r.hidden);
        assertEq(r.version, 0);
        assertFalse(r.current, "never published");

        vm.prank(guardian);
        vm.expectRevert(IMarketBranding.UnknownMarket.selector);
        brand.setHidden(stranger, true, "");
    }

    function test_hide_is_idempotent_and_records_a_new_reason() public {
        vm.prank(guardian);
        brand.setHidden(p, true, "first");
        vm.expectEmit(true, true, false, true, address(brand));
        emit IMarketBranding.BrandingHidden(p, true, "second", multisig);
        vm.prank(multisig);
        brand.setHidden(p, true, "second");
        assertTrue(brand.brandingOf(p).hidden);
    }

    // ---------------------------------------------------------------- views

    function test_brandingOf_unknown_pool_is_empty() public view {
        IMarketBranding.Record memory r = brand.brandingOf(stranger);
        assertEq(r.author, address(0));
        assertEq(r.version, 0);
        assertFalse(r.current);
        assertFalse(r.hidden);
        assertEq(brand.brandingOf(p).version, 0);
        assertFalse(brand.brandingOf(p).current, "never published");
    }

    function test_brandingsOf_batch() public {
        address q = _open(bob);
        _publish(alice, p);
        vm.prank(bob);
        brand.setBranding(q, _named("Bob's market"));
        vm.prank(guardian);
        brand.setHidden(q, true, "");
        vm.prank(alice);
        factory.requestClose(p);
        stakeCoin.mint(carol, factory.takeOverStake(p)); // two pools of the stock are open: the slot's bond
        vm.startPrank(carol);
        stakeCoin.approve(address(factory), type(uint256).max);
        factory.takeOver(p);
        vm.stopPrank();

        address[] memory pools = new address[](4);
        pools[0] = q;
        pools[1] = stranger;
        pools[2] = p;
        pools[3] = q;
        IMarketBranding.Record[] memory rs = brand.brandingsOf(pools);
        assertEq(rs.length, 4);
        assertEq(rs[0].branding.name, "Bob's market");
        assertTrue(rs[0].current);
        assertTrue(rs[0].hidden);
        assertEq(rs[1].version, 0);
        assertFalse(rs[1].current);
        assertEq(rs[2].author, alice);
        assertFalse(rs[2].current, "taken over by carol");
        assertEq(rs[3].branding.name, rs[0].branding.name);

        assertEq(brand.brandingsOf(new address[](0)).length, 0);
    }

    // ---------------------------------------------------------------- gas

    function test_gas_of_a_typical_publication() public {
        IMarketBranding.Branding memory b = _typical();
        vm.prank(alice);
        uint256 g = gasleft();
        brand.setBranding(p, b);
        uint256 first = g - gasleft();

        b.name = "Renamed";
        vm.prank(alice);
        g = gasleft();
        brand.setBranding(p, b);
        uint256 update = g - gasleft();

        vm.prank(alice);
        g = gasleft();
        brand.clearBranding(p);
        uint256 clear = g - gasleft();

        emit log_named_uint("first publication (2 links, 4 CIDs)", first);
        emit log_named_uint("republish with a new name", update);
        emit log_named_uint("clear", clear);
        assertLt(first, 700_000, "first publication");
        assertLt(update, 250_000, "update"); // about half of it is the byte-by-byte validation
    }

    function test_gas_of_a_maximal_publication() public {
        IMarketBranding.Branding memory b;
        b.name = string(_repeat("N", 48));
        b.logo = string(_repeat("a", 100));
        b.banner = b.logo;
        b.description = b.logo;
        b.strategy = b.logo;
        b.links = new string[](4);
        for (uint256 i; i < 4; ++i) {
            b.links[i] = string(abi.encodePacked("https://", _repeat("z", 120)));
        }
        b.risk = 5;
        vm.prank(alice);
        uint256 g = gasleft();
        brand.setBranding(p, b);
        uint256 used = g - gasleft();
        emit log_named_uint("maximal publication", used);
        assertLt(used, 2_000_000);
        _assertSame(brand.brandingOf(p).branding, b);
    }

    // ---------------------------------------------------------------- validation: name

    function test_name_length_boundary() public {
        assertTrue(_accepts(_named("")), "empty is no name");
        assertTrue(_accepts(_named(_repeat("a", 1))));
        assertTrue(_accepts(_named(_repeat("a", 48))));
        _expectInvalid(_named(_repeat("a", 49)), IMarketBranding.BadName.selector);
        // 16 three-byte characters are 48 bytes; one more byte is too long.
        bytes memory cjk = _repeat("x", 0);
        for (uint256 i; i < 16; ++i) {
            cjk = abi.encodePacked(cjk, unicode"稳");
        }
        assertEq(cjk.length, 48);
        assertTrue(_accepts(_named(cjk)));
        _expectInvalid(_named(abi.encodePacked(cjk, "a")), IMarketBranding.BadName.selector);
    }

    function test_name_control_bytes() public {
        for (uint256 c; c < 0x20; ++c) {
            _expectInvalid(_named(abi.encodePacked("ab", uint8(c), "cd")), IMarketBranding.BadName.selector);
        }
        _expectInvalid(_named(abi.encodePacked("ab", uint8(0x7F))), IMarketBranding.BadName.selector);
        assertTrue(_accepts(_named(abi.encodePacked(uint8(0x20)))), "space");
        assertTrue(_accepts(_named(abi.encodePacked(uint8(0x7E)))), "tilde");
        assertTrue(_accepts(_named(unicode"Ünïcödé 🚀 テスト")));
    }

    function test_name_every_brief_listed_character_and_its_neighbours() public {
        uint256[2][4] memory ranges = [
            [uint256(0x200B), 0x200F], [uint256(0x202A), 0x202E], [uint256(0x2060), 0x2069], [uint256(0xFEFF), 0xFEFF]
        ];
        for (uint256 r; r < ranges.length; ++r) {
            for (uint256 cp = ranges[r][0]; cp <= ranges[r][1]; ++cp) {
                _expectInvalid(_named(abi.encodePacked("a", _utf8(cp), "b")), IMarketBranding.BadName.selector);
            }
        }
        // Their exact byte sequences, as the brief states them.
        _expectInvalid(_named(hex"e2808b"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"e2808f"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"e280aa"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"e280ae"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"e281a0"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"e281a9"), IMarketBranding.BadName.selector);
        _expectInvalid(_named(hex"efbbbf"), IMarketBranding.BadName.selector);
        // Visible neighbours stay allowed.
        uint256[7] memory ok = [uint256(0x200A), 0x2010, 0x2027, 0x202F, 0x205F, 0x2070, 0xFEFE];
        for (uint256 i; i < ok.length; ++i) {
            assertTrue(_accepts(_named(abi.encodePacked("a", _utf8(ok[i]), "b"))), "neighbour");
        }
        assertTrue(_accepts(_named(_utf8(0xFF00))));
    }

    function test_name_extra_invisible_characters() public {
        uint256[12] memory bad =
            [uint256(0x85), 0x9F, 0xAD, 0x34F, 0x61C, 0x115F, 0x180E, 0x2028, 0x3164, 0xFFA0, 0xFFF9, 0xE0041];
        for (uint256 i; i < bad.length; ++i) {
            _expectInvalid(_named(_utf8(bad[i])), IMarketBranding.BadName.selector);
        }
        uint256[8] memory good = [uint256(0xA0), 0xAC, 0xAE, 0x34E, 0x1161, 0x3165, 0xE0080, 0x10FFFD];
        for (uint256 i; i < good.length; ++i) {
            assertTrue(_accepts(_named(_utf8(good[i]))), "allowed");
        }
    }

    function test_name_malformed_utf8() public {
        bytes[13] memory bad = [
            bytes(hex"80"), // lone continuation
            hex"bf",
            hex"c3", // truncated two-byte
            hex"e282", // truncated three-byte
            hex"f09f98", // truncated four-byte
            hex"c3c3", // lead without continuation
            hex"c0af", // overlong '/'
            hex"c1bf", // overlong
            hex"e080af", // overlong three-byte
            hex"f08280ae", // overlong U+202E
            hex"eda080", // surrogate U+D800
            hex"f4908080", // above U+10FFFF
            hex"f5808080" // invalid lead
        ];
        for (uint256 i; i < bad.length; ++i) {
            _expectInvalid(_named(bad[i]), IMarketBranding.BadName.selector);
        }
        assertTrue(_accepts(_named(hex"c280")) == false, "U+0080 is a C1 control");
        assertTrue(_accepts(_named(hex"c2a0")), "U+00A0");
        assertTrue(_accepts(_named(hex"e0a080")), "U+0800, shortest three-byte");
        assertTrue(_accepts(_named(hex"ed9fbf")), "U+D7FF");
        assertTrue(_accepts(_named(hex"ee8080")), "U+E000");
        assertTrue(_accepts(_named(hex"f0908080")), "U+10000");
        assertTrue(_accepts(_named(hex"f48fbfbf")), "U+10FFFF");
    }

    /// @dev Every scalar value: accepted exactly when it is not in the forbidden table.
    function testFuzz_name_code_point(uint256 cp) public view {
        cp = bound(cp, 0, 0x10FFFF);
        if (cp >= 0xD800 && cp <= 0xDFFF) cp -= 0x800; // surrogates are not scalar values
        bool ok = _accepts(_named(abi.encodePacked("x", _utf8(cp), "y")));
        assertEq(ok, !_isForbidden(cp));
    }

    /// @dev Arbitrary bytes: whatever is accepted contains none of the brief's forbidden bytes or sequences.
    function testFuzz_name_random_bytes_never_pass_a_forbidden_sequence(bytes memory name) public view {
        if (!_accepts(_named(name))) return;
        assertLe(name.length, 48);
        for (uint256 i; i < name.length; ++i) {
            uint8 c = uint8(name[i]);
            assertTrue(c >= 0x20 && c != 0x7F, "control byte accepted");
        }
        for (uint256 cp = 0x200B; cp <= 0x200F; ++cp) {
            assertFalse(_contains(name, _utf8(cp)));
        }
        for (uint256 cp = 0x202A; cp <= 0x202E; ++cp) {
            assertFalse(_contains(name, _utf8(cp)));
        }
        for (uint256 cp = 0x2060; cp <= 0x2069; ++cp) {
            assertFalse(_contains(name, _utf8(cp)));
        }
        assertFalse(_contains(name, hex"efbbbf"));
    }

    /// @dev Names assembled from good and bad fragments: accepted exactly when every fragment is good.
    function testFuzz_name_fragments(uint8[12] memory picks, uint8 count) public view {
        bytes[12] memory frags = [
            bytes("a"),
            bytes("Z9"),
            bytes(" "),
            hex"c3a9", // é
            hex"e7a8b3", // 稳
            hex"f09f9a80", // rocket
            hex"e2808b", // bad: U+200B
            hex"e280ae", // bad: U+202E
            hex"efbbbf", // bad: U+FEFF
            hex"0a", // bad: newline
            hex"80", // bad: stray continuation
            hex"c0af" // bad: overlong
        ];
        uint256 n = bound(count, 0, 12);
        bytes memory name;
        bool good = true;
        for (uint256 i; i < n; ++i) {
            uint256 k = picks[i] % 12;
            name = abi.encodePacked(name, frags[k]);
            if (k >= 6) good = false;
        }
        bool fits = name.length <= 48;
        assertEq(_accepts(_named(name)), good && fits);
    }

    // ---------------------------------------------------------------- validation: CIDs

    function _withCid(uint256 field, bytes memory cid) internal pure returns (IMarketBranding.Branding memory b) {
        if (field == 0) b.logo = string(cid);
        else if (field == 1) b.banner = string(cid);
        else if (field == 2) b.description = string(cid);
        else b.strategy = string(cid);
    }

    function test_cid_length_boundaries_on_every_field() public {
        for (uint256 f; f < 4; ++f) {
            assertTrue(_accepts(_withCid(f, "")), "empty");
            _expectInvalid(_withCid(f, _repeat("a", 1)), IMarketBranding.BadCid.selector);
            _expectInvalid(_withCid(f, _repeat("a", 31)), IMarketBranding.BadCid.selector);
            assertTrue(_accepts(_withCid(f, _repeat("a", 32))), "32");
            assertTrue(_accepts(_withCid(f, bytes(CID0))), "v0");
            assertTrue(_accepts(_withCid(f, bytes(CID1))), "v1");
            assertTrue(_accepts(_withCid(f, _repeat("Z", 100))), "100");
            _expectInvalid(_withCid(f, _repeat("a", 101)), IMarketBranding.BadCid.selector);
            _expectInvalid(_withCid(f, abi.encodePacked("ipfs://", CID0)), IMarketBranding.BadCid.selector);
            _expectInvalid(_withCid(f, abi.encodePacked(CID0, "/a")), IMarketBranding.BadCid.selector);
        }
    }

    /// @dev One byte of a valid CID replaced: accepted exactly when the byte is [A-Za-z0-9].
    function testFuzz_cid_byte_filter(uint8 c, uint8 at, uint8 field) public view {
        bytes memory cid = bytes(CID1);
        cid[uint256(at) % cid.length] = bytes1(c);
        bool alnum = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
        assertEq(_accepts(_withCid(uint256(field) % 4, cid)), alnum);
    }

    function testFuzz_cid_length(uint8 len) public view {
        bool ok = len == 0 || (len >= 32 && len <= 100);
        assertEq(_accepts(_withCid(0, _repeat("Q", len))), ok);
    }

    // ---------------------------------------------------------------- validation: links

    function test_link_count_boundary() public {
        IMarketBranding.Branding memory b;
        b.links = new string[](4);
        for (uint256 i; i < 4; ++i) {
            b.links[i] = "https://a";
        }
        assertTrue(_accepts(b));
        b.links = new string[](5);
        for (uint256 i; i < 5; ++i) {
            b.links[i] = "https://a";
        }
        _expectInvalid(b, IMarketBranding.TooManyLinks.selector);
        b.links = new string[](0);
        assertTrue(_accepts(b));
    }

    function test_link_length_and_scheme() public {
        _expectInvalid(_withLink(""), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("https://"), IMarketBranding.BadLink.selector);
        assertTrue(_accepts(_withLink("https://a")), "9 bytes");
        bytes memory max = abi.encodePacked("https://", _repeat("b", 120));
        assertEq(max.length, 128);
        assertTrue(_accepts(_withLink(max)), "128 bytes");
        _expectInvalid(_withLink(abi.encodePacked(max, "c")), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("http://example.com"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("HTTPS://example.com"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("javascript:alert(1)"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink(" https://example.com"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("data:text/html,https://"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink("https:/example.com"), IMarketBranding.BadLink.selector);
        assertTrue(_accepts(_withLink("https://example.com/a?b=c&d=e#f")));
    }

    function test_link_forbidden_characters() public {
        bytes memory bad = "\"'<>\\`";
        for (uint256 i; i < bad.length; ++i) {
            _expectInvalid(_withLink(abi.encodePacked("https://a", bad[i], "b")), IMarketBranding.BadLink.selector);
        }
        _expectInvalid(_withLink("https://a b"), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink(abi.encodePacked("https://a", hex"7f")), IMarketBranding.BadLink.selector);
        _expectInvalid(_withLink(abi.encodePacked("https://a", hex"c3a9")), IMarketBranding.BadLink.selector);
    }

    /// @dev Every link is checked, not only the first.
    function test_link_each_is_checked() public {
        IMarketBranding.Branding memory b;
        b.links = new string[](4);
        b.links[0] = "https://a";
        b.links[1] = "https://b";
        b.links[2] = "https://c";
        b.links[3] = "https://d<";
        _expectInvalid(b, IMarketBranding.BadLink.selector);
    }

    /// @dev One byte after the scheme replaced: accepted exactly when printable ASCII and not one of six.
    function testFuzz_link_byte_filter(uint8 c, uint8 at) public view {
        bytes memory link = "https://example.com/path";
        link[8 + uint256(at) % (link.length - 8)] = bytes1(c);
        bool ok = c >= 0x21 && c <= 0x7E && c != 0x22 && c != 0x27 && c != 0x3C && c != 0x3E && c != 0x5C && c != 0x60;
        assertEq(_accepts(_withLink(link)), ok);
    }

    /// @dev A byte inside the scheme replaced: accepted only when it is unchanged.
    function testFuzz_link_scheme(uint8 c, uint8 at) public view {
        bytes memory link = "https://example.com";
        uint256 i = uint256(at) % 8;
        bool same = link[i] == bytes1(c);
        link[i] = bytes1(c);
        assertEq(_accepts(_withLink(link)), same);
    }

    function testFuzz_link_length(uint8 len) public view {
        bytes memory link = abi.encodePacked("https://", _repeat("q", len));
        bool ok = link.length >= 9 && link.length <= 128;
        assertEq(_accepts(_withLink(link)), ok);
    }

    // ---------------------------------------------------------------- validation: risk

    function test_risk_boundary() public {
        IMarketBranding.Branding memory b;
        for (uint8 r; r <= 5; ++r) {
            b.risk = r;
            assertTrue(_accepts(b));
        }
        b.risk = 6;
        _expectInvalid(b, IMarketBranding.BadRisk.selector);
        b.risk = 255;
        _expectInvalid(b, IMarketBranding.BadRisk.selector);
    }

    function testFuzz_risk(uint8 r) public view {
        IMarketBranding.Branding memory b;
        b.risk = r;
        assertEq(_accepts(b), r <= 5);
    }

    function test_typical_and_empty_are_valid() public view {
        brand.validate(_typical());
        brand.validate(_empty());
    }
}
