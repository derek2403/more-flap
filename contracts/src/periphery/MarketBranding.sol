// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MoreAuth} from "../core/MoreAuth.sol";
import {IMarketBranding} from "./interfaces/IMarketBranding.sol";
import {IMarketFactory} from "./interfaces/IMarketFactory.sol";

/// @title MarketBranding
/// @notice Stores the optional presentation a market's creator publishes: a display name, IPFS CIDs of a logo, a
///         banner, a description and a strategy explanation, up to four `https://` links and a self-declared risk
///         level. Everything here is a creator claim. It never changes how a market works, what its tokens are
///         called on-chain, or what the protocol reports about it. Holds no funds and calls no market contract
///         except to read `MarketFactory.marketInfo`.
/// @dev Authorization is read live from the factory, so a takeover moves the right to publish to the new creator
///      at once, and the old creator's record stops being `current` without any write here. Records are keyed by
///      pool address on this chain and every `BrandingSet` carries `block.chainid`, which binds a record to one
///      pool on one chain. Moderation only hides; it never edits or deletes. A hidden flag belongs to the pool, not
///      to the author: republishing, clearing or a takeover does not lift it, so a creator cannot escape a hide by
///      publishing again or by taking the market over from a second wallet. Only the moderator or the timelock
///      can unhide.
contract MarketBranding is IMarketBranding, MoreAuth {
    /// @inheritdoc IMarketBranding
    uint256 public constant MAX_NAME_BYTES = 48;
    /// @inheritdoc IMarketBranding
    uint256 public constant MAX_CID_BYTES = 100;
    /// @inheritdoc IMarketBranding
    uint256 public constant MAX_LINKS = 4;
    /// @inheritdoc IMarketBranding
    uint256 public constant MAX_LINK_BYTES = 128;
    /// @inheritdoc IMarketBranding
    uint8 public constant MAX_RISK = 5;

    /// @dev Shortest accepted non-empty CID (a CIDv0 is 46 bytes, a base32 CIDv1 59).
    uint256 internal constant MIN_CID_BYTES = 32;
    /// @dev Shortest accepted link: `https://` plus one byte.
    uint256 internal constant MIN_LINK_BYTES = 9;

    /// @inheritdoc IMarketBranding
    address public immutable factory;

    /// @inheritdoc IMarketBranding
    address public moderator;

    /// @dev What is stored per pool. `current` is not stored: it is computed from the factory on every read.
    struct Stored {
        Branding branding;
        address author;
        uint64 updatedAt;
        uint32 version;
        bool hidden;
    }

    mapping(address pool => Stored) internal _records;

    /// @param timelock_ The 24 h TimelockController (appoints the moderator, may unhide).
    /// @param guardian_ The Flap Guardian (may hide).
    /// @param pauser_ The MORE multisig (may hide).
    /// @param factory_ The MarketFactory whose `marketInfo(pool).creator` authorizes publications.
    constructor(address timelock_, address guardian_, address pauser_, address factory_)
        MoreAuth(timelock_, guardian_, pauser_)
    {
        if (factory_.code.length == 0) revert ZeroAddress(); // zero or not a contract
        factory = factory_;
    }

    // =====================================================================
    // Creator
    // =====================================================================

    /// @inheritdoc IMarketBranding
    /// @dev Reverts `UnknownMarket` for a pool the factory does not know, `NotMarketCreator` for anyone but the
    ///      pool's current factory creator, `MarketSettled` once the market is settled, and the specific validation
    ///      error otherwise (see `validate`). Allowed while the market is live or closing. Replaces every field,
    ///      including the links, and keeps the pool's hidden flag as it is.
    function setBranding(address pool, Branding calldata branding) external {
        IMarketFactory.State state = _requireCreator(pool);
        if (state == IMarketFactory.State.Settled) revert MarketSettled();
        _validate(branding);

        Stored storage s = _records[pool];
        Branding storage b = s.branding;
        b.name = branding.name;
        b.logo = branding.logo;
        b.banner = branding.banner;
        b.description = branding.description;
        b.strategy = branding.strategy;
        // Overwrite links in place, then drop any left over from a longer earlier list.
        string[] storage links = b.links;
        uint256 old = links.length;
        uint256 n = branding.links.length;
        for (uint256 i; i < n; ++i) {
            if (i < old) links[i] = branding.links[i];
            else links.push(branding.links[i]);
        }
        for (uint256 i = old; i > n; --i) {
            links.pop();
        }
        b.risk = branding.risk;

        uint32 version = s.version + 1;
        s.author = msg.sender;
        s.updatedAt = uint64(block.timestamp);
        s.version = version;
        emit BrandingSet(block.chainid, pool, msg.sender, version, branding);
    }

    /// @inheritdoc IMarketBranding
    /// @dev Allowed in every state, including after settlement, so a creator can always withdraw its claims.
    ///      After a takeover the new creator may clear the old creator's record. Reverts `NothingToClear` when the
    ///      stored content is already empty. The record keeps its version history: `version` increases, `author`
    ///      becomes the caller and the hidden flag is unchanged.
    function clearBranding(address pool) external {
        _requireCreator(pool);
        Stored storage s = _records[pool];
        if (_isEmpty(s.branding)) revert NothingToClear();
        delete s.branding;
        uint32 version = s.version + 1;
        s.author = msg.sender;
        s.updatedAt = uint64(block.timestamp);
        s.version = version;
        emit BrandingCleared(pool, msg.sender, version);
    }

    // =====================================================================
    // Moderation
    // =====================================================================

    /// @inheritdoc IMarketBranding
    /// @dev Only factory markets can be hidden (`UnknownMarket` otherwise); a market may be hidden before anything
    ///      is published. Hiding is a tightening: the pauser, the timelock or the Guardian may always do it, and the
    ///      moderator once appointed. Unhiding is a loosening: the moderator, or the timelock while the Guardian
    ///      still holds its veto on it. Setting the flag to its current value is allowed and emits again (for
    ///      example to record a new reason).
    function setHidden(address pool, bool hidden, bytes32 reason) external {
        if (IMarketFactory(factory).marketInfo(pool).state == IMarketFactory.State.None) revert UnknownMarket();
        address mod = moderator;
        bool isModerator = mod != address(0) && msg.sender == mod; // an unset moderator is nobody
        if (hidden) {
            if (!isModerator && !_isPauser()) revert NotAuthorized();
        } else if (!isModerator) {
            _onlyTimelock();
        }
        _records[pool].hidden = hidden;
        emit BrandingHidden(pool, hidden, reason, msg.sender);
    }

    /// @inheritdoc IMarketBranding
    /// @dev Zero removes the moderator; hiding then stays with the pauser, the timelock and the Guardian.
    function setModerator(address moderator_) external onlyTimelock {
        moderator = moderator_;
        emit ModeratorSet(moderator_);
    }

    // =====================================================================
    // Validation
    // =====================================================================

    /// @inheritdoc IMarketBranding
    /// @dev The rules, checked in this order:
    ///      - `name` (`BadName`): at most 48 bytes of well-formed UTF-8 (shortest form, no surrogates, nothing above
    ///        U+10FFFF) without any code point listed in `_forbidden`. Empty is allowed.
    ///      - `logo`, `banner`, `description`, `strategy` (`BadCid`): empty, or 32 to 100 bytes of [A-Za-z0-9].
    ///      - `links`: at most 4 (`TooManyLinks`); each (`BadLink`) 9 to 128 bytes, starting with the lower-case
    ///        `https://`, every byte in 0x21..0x7E and none of `"` `'` `<` `>` `\` and backtick.
    ///      - `risk` (`BadRisk`): 0 to 5.
    function validate(Branding calldata branding) external pure {
        _validate(branding);
    }

    // =====================================================================
    // Views
    // =====================================================================

    /// @inheritdoc IMarketBranding
    /// @dev Never reverts for an unknown pool: it returns an empty record with `current` false.
    function brandingOf(address pool) public view returns (Record memory r) {
        Stored storage s = _records[pool];
        r.branding = s.branding;
        r.author = s.author;
        r.updatedAt = s.updatedAt;
        r.version = s.version;
        r.hidden = s.hidden;
        r.current = s.author != address(0) && s.author == IMarketFactory(factory).marketInfo(pool).creator;
    }

    /// @inheritdoc IMarketBranding
    /// @dev One record per pool, in the same order. Unbounded: callers size the batch to their gas budget.
    function brandingsOf(address[] calldata pools) external view returns (Record[] memory records) {
        uint256 n = pools.length;
        records = new Record[](n);
        for (uint256 i; i < n; ++i) {
            records[i] = brandingOf(pools[i]);
        }
    }

    // =====================================================================
    // Internal
    // =====================================================================

    /// @dev Reverts unless the caller is the pool's current factory creator. Returns the market's state.
    function _requireCreator(address pool) internal view returns (IMarketFactory.State) {
        IMarketFactory.Market memory m = IMarketFactory(factory).marketInfo(pool);
        if (m.state == IMarketFactory.State.None) revert UnknownMarket();
        if (m.creator != msg.sender) revert NotMarketCreator();
        return m.state;
    }

    function _isEmpty(Branding storage b) internal view returns (bool) {
        return bytes(b.name).length == 0 && bytes(b.logo).length == 0 && bytes(b.banner).length == 0
            && bytes(b.description).length == 0 && bytes(b.strategy).length == 0 && b.links.length == 0 && b.risk == 0;
    }

    function _validate(Branding calldata b) internal pure {
        _checkName(bytes(b.name));
        _checkCid(bytes(b.logo));
        _checkCid(bytes(b.banner));
        _checkCid(bytes(b.description));
        _checkCid(bytes(b.strategy));
        uint256 n = b.links.length;
        if (n > MAX_LINKS) revert TooManyLinks();
        for (uint256 i; i < n; ++i) {
            _checkLink(bytes(b.links[i]));
        }
        if (b.risk > MAX_RISK) revert BadRisk();
    }

    /// @dev Decodes the name as UTF-8 and checks every code point. Rejects malformed input (stray or missing
    ///      continuation bytes, overlong forms, surrogates, code points above U+10FFFF), so a forbidden character
    ///      cannot be smuggled in an encoding that a lenient decoder would still accept.
    function _checkName(bytes calldata s) internal pure {
        uint256 n = s.length;
        if (n > MAX_NAME_BYTES) revert BadName();
        uint256 i;
        while (i < n) {
            uint256 cp = uint8(s[i]);
            uint256 len;
            if (cp < 0x80) {
                len = 1;
            } else if (cp >= 0xC2 && cp <= 0xDF) {
                cp &= 0x1F;
                len = 2;
            } else if (cp >= 0xE0 && cp <= 0xEF) {
                cp &= 0x0F;
                len = 3;
            } else if (cp >= 0xF0 && cp <= 0xF4) {
                cp &= 0x07;
                len = 4;
            } else {
                revert BadName(); // a continuation byte, an overlong lead (C0, C1) or a lead above U+10FFFF
            }
            if (n - i < len) revert BadName();
            for (uint256 k = 1; k < len; ++k) {
                uint256 c = uint8(s[i + k]);
                if (c & 0xC0 != 0x80) revert BadName();
                cp = (cp << 6) | (c & 0x3F);
            }
            if (len == 3 && (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF))) revert BadName();
            if (len == 4 && (cp < 0x10000 || cp > 0x10FFFF)) revert BadName();
            if (_forbidden(cp)) revert BadName();
            i += len;
        }
    }

    /// @dev Code points a display name may not contain: control characters, direction controls and characters
    ///      that render as nothing (used to spoof or hide text). Superset of the brief's list.
    ///      U+0000..U+001F and U+007F..U+009F (C0, DEL, C1 controls), U+00AD soft hyphen, U+034F combining grapheme
    ///      joiner, U+061C Arabic letter mark, U+115F/U+1160 Hangul fillers, U+180E Mongolian vowel separator,
    ///      U+200B..U+200F zero-width and direction marks, U+2028..U+202E line/paragraph separators and direction
    ///      embeddings and overrides, U+2060..U+206F word joiner, invisible operators, direction isolates and
    ///      deprecated format characters, U+3164 Hangul filler, U+FEFF byte order mark, U+FFA0 halfwidth Hangul
    ///      filler, U+FFF9..U+FFFB interlinear annotation, U+E0000..U+E007F tag characters.
    function _forbidden(uint256 cp) internal pure returns (bool) {
        if (cp < 0x20 || (cp >= 0x7F && cp <= 0x9F)) return true;
        if (cp < 0xAD) return false;
        if (cp == 0xAD || cp == 0x34F || cp == 0x61C || cp == 0x115F || cp == 0x1160 || cp == 0x180E) return true;
        if (cp >= 0x200B && cp <= 0x200F) return true;
        if (cp >= 0x2028 && cp <= 0x202E) return true;
        if (cp >= 0x2060 && cp <= 0x206F) return true;
        if (cp == 0x3164 || cp == 0xFEFF || cp == 0xFFA0) return true;
        if (cp >= 0xFFF9 && cp <= 0xFFFB) return true;
        return cp >= 0xE0000 && cp <= 0xE007F;
    }

    function _checkCid(bytes calldata s) internal pure {
        uint256 n = s.length;
        if (n == 0) return;
        if (n < MIN_CID_BYTES || n > MAX_CID_BYTES) revert BadCid();
        for (uint256 i; i < n; ++i) {
            uint8 c = uint8(s[i]);
            bool ok = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
            if (!ok) revert BadCid();
        }
    }

    function _checkLink(bytes calldata s) internal pure {
        uint256 n = s.length;
        if (n < MIN_LINK_BYTES || n > MAX_LINK_BYTES) revert BadLink();
        if (bytes8(s[:8]) != bytes8("https://")) revert BadLink();
        for (uint256 i = 8; i < n; ++i) {
            uint8 c = uint8(s[i]);
            if (c < 0x21 || c > 0x7E) revert BadLink();
            if (c == 0x22 || c == 0x27 || c == 0x3C || c == 0x3E || c == 0x5C || c == 0x60) revert BadLink();
        }
    }
}
