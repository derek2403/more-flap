// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MoreAuth} from "../core/MoreAuth.sol";
import {ICreatorDirectory} from "./interfaces/ICreatorDirectory.sol";

/// @title CreatorDirectory
/// @notice Wallet-linked creator profiles, a revocable verified badge, and the market and creator statistics the
///         MORE indexer reports (docs/PROFILES.md). It holds no funds, makes no external calls and changes nothing
///         about how a market works.
/// @dev Roles: the timelock appoints the verifier, the moderator and the reporter. Each starts at zero, so badges,
///      moderation by a dedicated key and reports are all off until appointed. Removing a role (setting it to zero)
///      is a tightening, so the pauser and the Guardian may also do it, which stops a leaked key at once instead of
///      after the 24 h timelock delay.
///      Usernames use only a-z, 0-9 and underscore, so two different names can never look alike by case.
///      Statistics are stored exactly as reported. The contract only rejects a report that is out of order or
///      that breaks a rule that follows from the definitions (see `_checkPool` and `_checkCreator`); it never
///      checks that a figure is true. Readers must present them as reported figures with their `asOf` time.
contract CreatorDirectory is MoreAuth, ICreatorDirectory {
    /// @inheritdoc ICreatorDirectory
    uint32 public constant override STATS_VERSION = 1;
    /// @inheritdoc ICreatorDirectory
    int32 public constant override NO_RETURN = type(int32).min;
    /// @inheritdoc ICreatorDirectory
    uint32 public constant override NO_DRAWDOWN = type(uint32).max;

    /// @notice Shortest and longest username in bytes.
    uint256 public constant MIN_USERNAME = 3;
    uint256 public constant MAX_USERNAME = 20;
    /// @notice Shortest and longest non-empty CID in bytes (same rule as MarketBranding).
    uint256 public constant MIN_CID = 32;
    uint256 public constant MAX_CID = 100;
    /// @notice Most entries in one report. Measured first writes: 100 pool records about 10.6M gas, 100 creator
    ///         records about 12.7M (each also joins the list); overwrites cost far less. This stays well inside a
    ///         BNB Chain block and keeps one failing entry from wasting a very large transaction.
    uint256 public constant MAX_BATCH = 100;
    /// @notice Bounds that follow from the definitions: a value cannot fall by more than 100 %.
    int32 internal constant MIN_RETURN = -10_000;
    uint32 internal constant MAX_DRAWDOWN = 10_000;

    /// @inheritdoc ICreatorDirectory
    address public override verifier;
    /// @inheritdoc ICreatorDirectory
    address public override moderator;
    /// @inheritdoc ICreatorDirectory
    address public override reporter;

    mapping(address account => Profile) internal _profiles;
    mapping(bytes32 nameHash => address) internal _usernameOwner;
    mapping(bytes32 nameHash => bool) internal _reserved;
    mapping(address pool => PoolStats) internal _poolStats;
    mapping(address creator => CreatorStats) internal _creatorStats;
    address[] internal _creators;
    mapping(address account => bool) internal _listed;

    constructor(address timelock_, address guardian_, address pauser_) MoreAuth(timelock_, guardian_, pauser_) {}

    // --------------------------------------------------------------- roles

    /// @notice Appoints the verifier. A non-zero address needs the timelock. Zero (badges off) may also be set by
    ///         the pauser or the Guardian. Badges already granted stay until revoked one by one.
    /// @param verifier_ The new verifier, or zero to stop all new badges.
    function setVerifier(address verifier_) external override {
        _authRole(verifier_);
        verifier = verifier_;
        emit VerifierSet(verifier_);
    }

    /// @notice Appoints the moderator. A non-zero address needs the timelock; zero may also be set by the pauser or
    ///         the Guardian.
    /// @param moderator_ The new moderator, or zero.
    function setModerator(address moderator_) external override {
        _authRole(moderator_);
        moderator = moderator_;
        emit ModeratorSet(moderator_);
    }

    /// @notice Appoints the reporter. A non-zero address needs the timelock; zero (reports off) may also be set by
    ///         the pauser or the Guardian.
    /// @param reporter_ The new reporter, or zero.
    function setReporter(address reporter_) external override {
        _authRole(reporter_);
        reporter = reporter_;
        emit ReporterSet(reporter_);
    }

    // --------------------------------------------------------------- profiles

    /// @notice Creates or updates the caller's profile. A changed username frees the old one and removes the badge.
    ///         Keeping the same username keeps the badge, even if that name was reserved after it was registered.
    ///         A hidden profile stays hidden.
    /// @param username 3 to 20 bytes of a-z, 0-9 and underscore.
    /// @param avatar   Bare IPFS CID of an image, or empty.
    /// @param bio      Bare IPFS CID of a plain-text bio, or empty.
    function setProfile(string calldata username, string calldata avatar, string calldata bio) external override {
        if (!_validUsername(bytes(username))) revert BadUsername();
        if (!_validCid(bytes(avatar)) || !_validCid(bytes(bio))) revert BadCid();

        Profile storage p = _profiles[msg.sender];
        bytes32 newKey = keccak256(bytes(username));
        bytes memory old = bytes(p.username);
        if (old.length == 0 || keccak256(old) != newKey) {
            if (_reserved[newKey]) revert UsernameIsReserved();
            if (_usernameOwner[newKey] != address(0)) revert UsernameTaken();
            if (old.length != 0) delete _usernameOwner[keccak256(old)];
            _usernameOwner[newKey] = msg.sender;
            p.username = username;
            _dropBadge(p, msg.sender);
        }
        p.avatar = avatar;
        p.bio = bio;
        p.updatedAt = uint64(block.timestamp);
        _list(msg.sender);
        emit ProfileSet(msg.sender, username, avatar, bio);
    }

    /// @notice Deletes the caller's profile, frees the username and removes the badge. A hidden flag set by
    ///         moderation stays, so clearing and recreating a profile does not undo a hide. The account stays in
    ///         the creator list.
    function clearProfile() external override {
        Profile storage p = _profiles[msg.sender];
        string memory old = p.username;
        if (bytes(old).length == 0) revert NoProfile();
        delete _usernameOwner[keccak256(bytes(old))];
        _dropBadge(p, msg.sender);
        delete p.username;
        delete p.avatar;
        delete p.bio;
        p.updatedAt = uint64(block.timestamp);
        emit ProfileCleared(msg.sender, old);
    }

    /// @notice Grants or revokes the badge of `account`. Granting: the verifier only, never for itself, and only
    ///         for an account with a profile. Revoking: the verifier, the pauser, the timelock or the Guardian.
    ///         Granting an account that already has the badge keeps its original `verifiedAt`.
    /// @param account  The profile owner.
    /// @param verified True to grant, false to revoke.
    function setVerified(address account, bool verified) external override {
        Profile storage p = _profiles[account];
        if (verified) {
            if (msg.sender != verifier || msg.sender == address(0)) revert NotAuthorized();
            if (account == msg.sender) revert SelfVerification();
            if (bytes(p.username).length == 0) revert NoProfile();
            if (!p.verified) {
                p.verified = true;
                p.verifiedAt = uint64(block.timestamp);
            }
        } else {
            if (msg.sender != verifier && !_isPauser()) revert NotAuthorized();
            p.verified = false;
            p.verifiedAt = 0;
        }
        emit VerifiedSet(account, verified, msg.sender);
    }

    /// @notice Hides or shows a profile. Moderator, pauser, timelock or Guardian may hide; only the moderator or
    ///         the timelock may unhide. An account without a profile may be hidden in advance.
    /// @param account The account.
    /// @param hidden  True to hide.
    /// @param reason  Short moderation code, kept only in the event.
    function setHidden(address account, bool hidden, bytes32 reason) external override {
        if (account == address(0)) revert ZeroAddress();
        address mod = moderator;
        bool isModerator = mod != address(0) && msg.sender == mod; // an unset moderator is nobody
        if (hidden) {
            if (!isModerator && !_isPauser()) revert NotAuthorized();
        } else if (!isModerator) {
            _onlyTimelock();
        }
        _profiles[account].hidden = hidden;
        emit ProfileHidden(account, hidden, reason, msg.sender);
    }

    /// @notice Reserves or releases a username nobody may register. Timelock or pauser. A reservation does not take
    ///         a name away from its current holder (moderators hide abusive profiles instead); once the holder
    ///         changes or clears it, nobody can register it.
    /// @param username A valid username (3 to 20 bytes of a-z, 0-9 and underscore).
    /// @param reserved True to reserve, false to release.
    function setReserved(string calldata username, bool reserved) external override {
        if (msg.sender != pauser && msg.sender != timelock) revert NotAuthorized();
        if (!_validUsername(bytes(username))) revert BadUsername();
        _reserved[keccak256(bytes(username))] = reserved;
        emit UsernameReserved(username, reserved);
    }

    /// @inheritdoc ICreatorDirectory
    function profileOf(address account) external view override returns (Profile memory) {
        return _profiles[account];
    }

    /// @inheritdoc ICreatorDirectory
    function profilesOf(address[] calldata accounts) external view override returns (Profile[] memory out) {
        out = new Profile[](accounts.length);
        for (uint256 i; i < accounts.length; ++i) {
            out[i] = _profiles[accounts[i]];
        }
    }

    /// @notice The account holding `username`, zero when it is free. Names are lower case: an upper-case query
    ///         always returns zero.
    function ownerOfUsername(string calldata username) external view override returns (address) {
        return _usernameOwner[keccak256(bytes(username))];
    }

    /// @inheritdoc ICreatorDirectory
    function isReserved(string calldata username) external view override returns (bool) {
        return _reserved[keccak256(bytes(username))];
    }

    // --------------------------------------------------------------- reported statistics

    /// @notice Posts market statistics. Reporter only, at most `MAX_BATCH` entries. For each entry `asOf` must be
    ///         non-zero, not in the future and not older than the stored one, and the figures must pass
    ///         `_checkPool`. Any bad entry reverts the whole batch with `BadReport`.
    /// @param pools Pool addresses.
    /// @param stats Statistics, one per pool.
    function reportPools(address[] calldata pools, PoolStats[] calldata stats) external override {
        _checkBatch(pools.length, stats.length);
        for (uint256 i; i < pools.length; ++i) {
            address pool = pools[i];
            PoolStats calldata s = stats[i];
            if (pool == address(0)) revert BadReport();
            _checkAsOf(s.asOf, _poolStats[pool].asOf);
            _checkPool(s);
            _poolStats[pool] = s;
            emit PoolStatsReported(pool, s.asOf);
        }
    }

    /// @notice Posts creator statistics. Reporter only, same batch and `asOf` rules, figures must pass
    ///         `_checkCreator`. New creators are added to the list.
    /// @param creators Creator accounts.
    /// @param stats    Statistics, one per creator.
    function reportCreators(address[] calldata creators, CreatorStats[] calldata stats) external override {
        _checkBatch(creators.length, stats.length);
        for (uint256 i; i < creators.length; ++i) {
            address creator = creators[i];
            CreatorStats calldata s = stats[i];
            if (creator == address(0)) revert BadReport();
            _checkAsOf(s.asOf, _creatorStats[creator].asOf);
            _checkCreator(s);
            _creatorStats[creator] = s;
            _list(creator);
            emit CreatorStatsReported(creator, s.asOf);
        }
    }

    /// @inheritdoc ICreatorDirectory
    function poolStats(address pool) external view override returns (PoolStats memory) {
        return _poolStats[pool];
    }

    /// @inheritdoc ICreatorDirectory
    function poolStatsOf(address[] calldata pools) external view override returns (PoolStats[] memory out) {
        out = new PoolStats[](pools.length);
        for (uint256 i; i < pools.length; ++i) {
            out[i] = _poolStats[pools[i]];
        }
    }

    /// @inheritdoc ICreatorDirectory
    function creatorStats(address creator) external view override returns (CreatorStats memory) {
        return _creatorStats[creator];
    }

    /// @inheritdoc ICreatorDirectory
    function creatorStatsOf(address[] calldata creators) external view override returns (CreatorStats[] memory out) {
        out = new CreatorStats[](creators.length);
        for (uint256 i; i < creators.length; ++i) {
            out[i] = _creatorStats[creators[i]];
        }
    }

    /// @inheritdoc ICreatorDirectory
    function creatorCount() external view override returns (uint256) {
        return _creators.length;
    }

    /// @notice A page of accounts in first-seen order. An offset at or past the end returns an empty list; a page
    ///         that runs past the end is cut short.
    /// @param offset Index of the first entry.
    /// @param limit  Most entries to return.
    function creatorsPage(uint256 offset, uint256 limit) external view override returns (address[] memory out) {
        uint256 n = _creators.length;
        if (offset >= n) return out;
        uint256 count = n - offset;
        if (limit < count) count = limit;
        out = new address[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = _creators[offset + i];
        }
    }

    // --------------------------------------------------------------- internal

    /// @dev Appointing needs the timelock (with the Guardian veto intact); removing is a tightening.
    function _authRole(address appointee) internal view {
        if (appointee == address(0) && _isPauser()) return;
        _onlyTimelock();
    }

    function _dropBadge(Profile storage p, address account) internal {
        if (!p.verified) return;
        p.verified = false;
        p.verifiedAt = 0;
        emit VerifiedSet(account, false, msg.sender);
    }

    function _list(address account) internal {
        if (_listed[account]) return;
        _listed[account] = true;
        _creators.push(account);
    }

    function _checkBatch(uint256 a, uint256 b) internal view {
        if (msg.sender != reporter || msg.sender == address(0)) revert NotAuthorized();
        if (a != b) revert LengthMismatch();
        if (a > MAX_BATCH) revert BadReport();
    }

    function _checkAsOf(uint64 asOf, uint64 stored) internal view {
        if (asOf == 0 || asOf > block.timestamp || asOf < stored) revert BadReport();
    }

    /// @dev Rules that hold for any honest report under the version 1 definitions: times in order and not after
    ///      `asOf`, a sample time exactly when there are samples, 30-day figures within lifetime figures, and
    ///      returns and drawdowns either a sentinel or within what a non-negative value allows.
    function _checkPool(PoolStats calldata s) internal pure {
        if (
            s.originalCreator == address(0) || s.openedAt == 0 || s.openedAt > s.asOf
                || (s.settledAt != 0 && (s.settledAt < s.openedAt || s.settledAt > s.asOf))
                || (s.samples == 0) != (s.firstSampleAt == 0)
                || (s.firstSampleAt != 0 && (s.firstSampleAt < s.openedAt || s.firstSampleAt > s.asOf))
                || s.traders30d > s.traders || s.volume30dUsd > s.volumeUsd || !_okDrawdown(s.maxDrawdownBps)
                || !_okReturn(s.return7d) || !_okReturn(s.return30d) || !_okReturn(s.return90d)
                || !_okReturn(s.return365d) || !_okReturn(s.returnAll)
        ) revert BadReport();
    }

    /// @dev Survived within eligible within created within operated; live within operated.
    function _checkCreator(CreatorStats calldata s) internal pure {
        if (
            s.survived > s.survivalEligible || s.survivalEligible > s.created || s.created > s.operated
                || s.live > s.operated || s.traders30d > s.traders || s.volume30dUsd > s.volumeUsd
                || !_okDrawdown(s.maxDrawdownBps) || !_okReturn(s.return30d) || !_okReturn(s.return90d)
                || !_okReturn(s.return365d) || !_okReturn(s.returnAll)
        ) revert BadReport();
    }

    function _okReturn(int32 r) internal pure returns (bool) {
        return r == NO_RETURN || r >= MIN_RETURN;
    }

    function _okDrawdown(uint32 d) internal pure returns (bool) {
        return d == NO_DRAWDOWN || d <= MAX_DRAWDOWN;
    }

    /// @dev 3 to 20 bytes of a-z, 0-9 and underscore. Upper case is rejected, so uniqueness is case-insensitive.
    function _validUsername(bytes calldata b) internal pure returns (bool) {
        uint256 n = b.length;
        if (n < MIN_USERNAME || n > MAX_USERNAME) return false;
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "_")) return false;
        }
        return true;
    }

    /// @dev Empty, or 32 to 100 bytes of A-Z, a-z and 0-9 (a bare CIDv0 or base32/base58 CIDv1).
    function _validCid(bytes calldata b) internal pure returns (bool) {
        uint256 n = b.length;
        if (n == 0) return true;
        if (n < MIN_CID || n > MAX_CID) return false;
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9"))) return false;
        }
        return true;
    }
}
