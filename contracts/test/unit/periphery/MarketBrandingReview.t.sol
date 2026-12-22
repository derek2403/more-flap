// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MarketFactoryBase} from "./MarketFactoryBase.sol";
import {MoreAuth} from "../../../src/core/MoreAuth.sol";
import {MarketBranding} from "../../../src/periphery/MarketBranding.sol";
import {IMarketBranding} from "../../../src/periphery/interfaces/IMarketBranding.sol";
import {IMarketFactory} from "../../../src/periphery/interfaces/IMarketFactory.sol";

/// @notice Independent review of `MarketBranding`: attempts to smuggle forbidden characters through the name filter
///         with overlong, truncated and malformed UTF-8, link-filter edge cases, authorization in every market state
///         and the unset-moderator case.
contract MarketBrandingReviewTest is MarketFactoryBase {
    MarketBranding internal brand;
    address internal p;

    function setUp() public override {
        super.setUp();
        brand = new MarketBranding(address(timelock), guardian, multisig, address(factory));
        p = _open(alice);
        _approveHolder(alice);
    }

    function _named(bytes memory name) internal pure returns (IMarketBranding.Branding memory b) {
        b.name = string(name);
    }

    function _accepts(IMarketBranding.Branding memory b) internal view returns (bool) {
        try brand.validate(b) {
            return true;
        } catch {
            return false;
        }
    }

    function _rejectsName(bytes memory name) internal view {
        // Surround the payload with ordinary text so only the payload can cause the rejection.
        bytes memory full = abi.encodePacked("ab", name, "cd");
        try brand.validate(_named(full)) {
            revert("smuggled sequence accepted");
        } catch (bytes memory err) {
            assertEq(bytes4(err), IMarketBranding.BadName.selector, "wrong error");
        }
    }

    /// @dev Every way of smuggling a control, direction or invisible character that the review tried.
    function test_review_name_smuggling_is_rejected() public view {
        // The brief's characters, directly encoded.
        _rejectsName(hex"e280ae"); // U+202E right-to-left override
        _rejectsName(hex"e280aa"); // U+202A
        _rejectsName(hex"e281a6"); // U+2066 left-to-right isolate
        _rejectsName(hex"e281a9"); // U+2069 pop directional isolate
        _rejectsName(hex"e2808b"); // U+200B zero-width space
        _rejectsName(hex"e2808f"); // U+200F right-to-left mark
        _rejectsName(hex"efbbbf"); // U+FEFF
        _rejectsName(hex"00"); // NUL
        _rejectsName(hex"0a"); // line feed
        _rejectsName(hex"7f"); // DEL
        _rejectsName(hex"c285"); // U+0085 next line (C1)
        // Overlong encodings (a lenient decoder would turn these into the forbidden character).
        _rejectsName(hex"c08a"); // overlong line feed
        _rejectsName(hex"c0ae"); // overlong '.'
        _rejectsName(hex"c1bf"); // overlong DEL
        _rejectsName(hex"e0808a"); // 3-byte overlong line feed
        _rejectsName(hex"e09fbf"); // 3-byte overlong U+07FF
        _rejectsName(hex"f08280ae"); // 4-byte overlong U+202E
        _rejectsName(hex"f080808a"); // 4-byte overlong line feed
        _rejectsName(hex"f08fbfbf"); // 4-byte overlong U+FFFF
        // Truncated sequences (missing continuation bytes, then ordinary text).
        _rejectsName(hex"e280"); // U+202E without its last byte
        _rejectsName(hex"e2"); // lone lead
        _rejectsName(hex"f09f98"); // emoji without its last byte
        _rejectsName(hex"c3"); // two-byte lead alone
        // A continuation replaced by ASCII or by another lead.
        _rejectsName(hex"e241ae");
        _rejectsName(hex"e2e280ae");
        // Stray continuation bytes.
        _rejectsName(hex"80");
        _rejectsName(hex"bf");
        _rejectsName(hex"80e280ae");
        // Surrogates (CESU-8 style) and values beyond U+10FFFF.
        _rejectsName(hex"eda080");
        _rejectsName(hex"edbfbf");
        _rejectsName(hex"eda0bdedb880"); // a surrogate pair for an emoji
        _rejectsName(hex"f4908080");
        _rejectsName(hex"f5808080");
        _rejectsName(hex"f8888080");
        _rejectsName(hex"fe");
        _rejectsName(hex"ff");
        // Tag characters (invisible) used to hide text.
        _rejectsName(hex"f3a080a1"); // U+E0021
    }

    /// @dev The decoder's boundaries accept what is well-formed and allowed.
    function test_review_name_boundaries_accept_valid_text() public view {
        assertTrue(_accepts(_named(hex"c3a9")), "U+00E9");
        assertTrue(_accepts(_named(hex"c2a0")), "U+00A0 is not on the list");
        assertTrue(_accepts(_named(hex"e0a080")), "U+0800, the shortest 3-byte form");
        assertTrue(_accepts(_named(hex"ed9fbf")), "U+D7FF, just below the surrogates");
        assertTrue(_accepts(_named(hex"ee8080")), "U+E000, just above the surrogates");
        assertTrue(_accepts(_named(hex"f0908080")), "U+10000, the shortest 4-byte form");
        assertTrue(_accepts(_named(hex"f48fbfbf")), "U+10FFFF");
        assertTrue(_accepts(_named(hex"f09f9880")), "U+1F600 emoji");
        assertTrue(_accepts(_named(hex"e2808a")), "U+200A hair space, below the brief's range");
        assertFalse(_accepts(_named(hex"e281aa")), "U+206A is rejected (superset)");
    }

    /// @dev A name exactly at the 48-byte limit whose last character is cut by the limit is malformed, not trimmed.
    function test_review_name_limit_does_not_split_a_character() public view {
        bytes memory name = new bytes(46);
        for (uint256 i; i < 46; ++i) {
            name[i] = "a";
        }
        assertTrue(_accepts(_named(abi.encodePacked(name, hex"c3a9"))), "48 bytes ending in a 2-byte character");
        assertFalse(_accepts(_named(abi.encodePacked(name, hex"e282ac"))), "49 bytes");
        assertFalse(_accepts(_named(abi.encodePacked(name, hex"e2"))), "47 bytes ending in a lone lead");
    }

    function test_review_link_filter_edges() public view {
        IMarketBranding.Branding memory b;
        b.links = new string[](1);
        string[10] memory bad = [
            "HTTPS://example.com", // scheme is case-sensitive here
            "http://example.com",
            "https:/example.com",
            " https://example.com",
            "https://exa mple.com",
            "https://example.com/\x09",
            "https://example.com/\"onload",
            "https://example.com/`x`",
            "https://example.com/\xc2\xa0",
            "javascript:alert(1)//https://"
        ];
        for (uint256 i; i < bad.length; ++i) {
            b.links[0] = bad[i];
            assertFalse(_accepts(b), bad[i]);
        }
        b.links[0] = "https://x";
        assertTrue(_accepts(b), "shortest link");
        // Accepted by design (docs/BRANDING.md tells the interface to show the host): user-info before the host.
        b.links[0] = "https://trusted.example@other.example";
        assertTrue(_accepts(b), "user-info link");
    }

    /// @dev Authorization against the live factory creator in every state, including Closing for each reason a
    ///      creator can still hold the market.
    function test_review_authorization_in_every_state() public {
        IMarketBranding.Branding memory b = _named("Steady");
        // Live.
        vm.prank(alice);
        brand.setBranding(p, b);
        // Closing by the creator.
        vm.prank(alice);
        factory.requestClose(p);
        vm.prank(alice);
        brand.setBranding(p, b);
        vm.prank(bob);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.setBranding(p, b);
        // Emergency close: still the creator's market until settlement.
        vm.prank(guardian);
        factory.emergencyClose(p);
        vm.prank(alice);
        brand.setBranding(p, b);
        // The Guardian and the pauser are never creators.
        vm.prank(guardian);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.setBranding(p, b);
        vm.prank(multisig);
        vm.expectRevert(IMarketBranding.NotMarketCreator.selector);
        brand.clearBranding(p);
    }

    /// @dev With no moderator appointed, the zero address is nobody: it can neither hide nor unhide.
    function test_review_zero_address_is_never_the_moderator() public {
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        brand.setHidden(p, true, "x");
        vm.prank(multisig);
        brand.setHidden(p, true, "x");
        vm.prank(address(0));
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        brand.setHidden(p, false, "x");
        // After the moderator is removed again, the old moderator has no rights left.
        address mod = acct(91);
        vm.startPrank(address(timelock));
        brand.setModerator(mod);
        brand.setModerator(address(0));
        vm.stopPrank();
        vm.prank(mod);
        vm.expectRevert(MoreAuth.NotAuthorized.selector);
        brand.setHidden(p, false, "x");
        assertTrue(brand.brandingOf(p).hidden);
    }

    /// @dev Republishing many times does not grow storage: the link list never exceeds four entries and the
    ///      record reads back exactly the last publication.
    function test_review_repeated_publication_does_not_grow_storage() public {
        IMarketBranding.Branding memory b;
        for (uint256 round; round < 20; ++round) {
            uint256 n = round % 5;
            b.links = new string[](n);
            for (uint256 i; i < n; ++i) {
                b.links[i] = string(abi.encodePacked("https://example.com/", vm.toString(round), "/", vm.toString(i)));
            }
            vm.prank(alice);
            brand.setBranding(p, b);
            IMarketBranding.Record memory r = brand.brandingOf(p);
            assertEq(r.branding.links.length, n);
            for (uint256 i; i < n; ++i) {
                assertEq(r.branding.links[i], b.links[i]);
            }
        }
        // The links array's length slot is the only measure of growth: it equals the last list's length.
        assertEq(brand.brandingOf(p).version, 20);
    }
}
