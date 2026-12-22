// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ICreatorDirectory
/// @notice Wallet-linked creator profiles, a revocable verified badge, and the market and creator statistics that
///         the MORE indexer reports. Nothing here holds funds or changes how a market works.
/// @dev Profiles are written by the wallet itself, so a username is always proven by that wallet. Statistics are
///      NOT computed on-chain: a reporter account posts them, and every reader must present them as reported
///      figures with their `asOf` time. A zero `asOf` means "never reported" and must be shown as unavailable.
interface ICreatorDirectory {
    /// @param username   3 to 20 characters from a-z, 0-9 and underscore. Unique. Empty means "no profile".
    /// @param avatar     Bare IPFS CID of an image, or empty.
    /// @param bio        Bare IPFS CID of a plain-text bio, or empty.
    /// @param updatedAt  Time of the last change by the wallet.
    /// @param verifiedAt Time the badge was granted, 0 when not verified.
    /// @param verified   Badge state. Only the verifier grants it. Changing the username removes it.
    /// @param hidden     True while a moderator has hidden the profile.
    struct Profile {
        string username;
        string avatar;
        string bio;
        uint64 updatedAt;
        uint64 verifiedAt;
        bool verified;
        bool hidden;
    }

    /// @notice Reported statistics of one market. Returns are the change of the xSTOCK net asset value in basis
    ///         points over the window; `NO_RETURN` marks a window without enough history. `maxDrawdownBps` is the
    ///         largest peak-to-trough fall of that value over the market's life; `NO_DRAWDOWN` marks no history.
    /// @param asOf            Timestamp of the last block the indexer had processed.
    /// @param firstSampleAt   Time of the first value sample, 0 when there is none.
    /// @param openedAt        Time the market was created.
    /// @param settledAt       Time the market was settled, 0 while it is not.
    /// @param originalCreator The account that opened the market (never changes on takeover).
    /// @param samples         Number of value samples behind the returns and the drawdown.
    /// @param traders         Distinct trading accounts over the market's life, excluding the operator.
    /// @param traders30d      The same over the last 30 days.
    /// @param volumeUsd       Mint and redemption notional over the market's life, in USD with 18 decimals.
    /// @param volume30dUsd    The same over the last 30 days.
    struct PoolStats {
        uint64 asOf;
        uint64 firstSampleAt;
        uint64 openedAt;
        uint64 settledAt;
        address originalCreator;
        uint32 samples;
        uint32 traders;
        uint32 traders30d;
        uint32 maxDrawdownBps;
        int32 return7d;
        int32 return30d;
        int32 return90d;
        int32 return365d;
        int32 returnAll;
        uint128 volumeUsd;
        uint128 volume30dUsd;
    }

    /// @notice Reported statistics of one creator, attributed by tenure: a market counts for a creator only for
    ///         the time that creator operated it.
    /// @param asOf             Timestamp of the last block the indexer had processed.
    /// @param created          Markets this account opened.
    /// @param operated         Markets this account has operated at any time, including markets taken over.
    /// @param live             Markets this account operates now.
    /// @param survivalEligible Markets this account opened that count in the survival rate.
    /// @param survived         The eligible markets that count as survived.
    /// @param traders          Distinct trading accounts during this account's tenures.
    /// @param traders30d       The same over the last 30 days.
    /// @param maxDrawdownBps   Worst market drawdown during this account's tenures, `NO_DRAWDOWN` without history.
    /// @param return30d        Tenure-attributed, value-weighted return over the window, `NO_RETURN` without history.
    /// @param volumeUsd        Mint and redemption notional during this account's tenures, USD with 18 decimals.
    struct CreatorStats {
        uint64 asOf;
        uint32 created;
        uint32 operated;
        uint32 live;
        uint32 survivalEligible;
        uint32 survived;
        uint32 traders;
        uint32 traders30d;
        uint32 maxDrawdownBps;
        int32 return30d;
        int32 return90d;
        int32 return365d;
        int32 returnAll;
        uint128 volumeUsd;
        uint128 volume30dUsd;
    }

    event ProfileSet(address indexed account, string username, string avatar, string bio);
    event ProfileCleared(address indexed account, string username);
    event VerifiedSet(address indexed account, bool verified, address indexed by);
    event ProfileHidden(address indexed account, bool hidden, bytes32 reason, address indexed by);
    event UsernameReserved(string username, bool reserved);
    event VerifierSet(address indexed verifier);
    event ModeratorSet(address indexed moderator);
    event ReporterSet(address indexed reporter);
    event PoolStatsReported(address indexed pool, uint64 asOf);
    event CreatorStatsReported(address indexed creator, uint64 asOf);

    error BadUsername();
    error UsernameTaken();
    error UsernameIsReserved();
    error BadCid();
    error NoProfile();
    error SelfVerification();
    error BadReport();
    error LengthMismatch();

    /// @notice Version of the statistics definitions the reporter follows (docs/PROFILES.md).
    function STATS_VERSION() external view returns (uint32);
    /// @notice Sentinel for a return that is not available.
    function NO_RETURN() external view returns (int32);
    /// @notice Sentinel for a drawdown that is not available.
    function NO_DRAWDOWN() external view returns (uint32);

    // --------------------------------------------------------------- roles (all appointed by the timelock)

    /// @notice Grants and revokes badges. Zero until appointed: badges are disabled until then.
    function verifier() external view returns (address);
    /// @notice Hides and unhides profiles.
    function moderator() external view returns (address);
    /// @notice Posts statistics.
    function reporter() external view returns (address);

    function setVerifier(address verifier_) external;
    function setModerator(address moderator_) external;
    function setReporter(address reporter_) external;

    // --------------------------------------------------------------- profiles

    /// @notice Creates or updates the caller's profile. A changed username frees the old one and removes the badge.
    function setProfile(string calldata username, string calldata avatar, string calldata bio) external;

    /// @notice Deletes the caller's profile, frees the username and removes the badge.
    function clearProfile() external;

    /// @notice Grants or revokes the badge of `account`. Granting: the verifier only, never for itself, and only
    ///         for an account with a profile. Revoking: the verifier, the pauser, the timelock or the Guardian.
    function setVerified(address account, bool verified) external;

    /// @notice Hides or shows a profile. Moderator, pauser, timelock or Guardian may hide; only the moderator or
    ///         the timelock may unhide.
    function setHidden(address account, bool hidden, bytes32 reason) external;

    /// @notice Reserves or releases a username nobody may register. Timelock or pauser.
    function setReserved(string calldata username, bool reserved) external;

    function profileOf(address account) external view returns (Profile memory);
    function profilesOf(address[] calldata accounts) external view returns (Profile[] memory);
    /// @notice The account holding `username`, zero when it is free.
    function ownerOfUsername(string calldata username) external view returns (address);
    function isReserved(string calldata username) external view returns (bool);

    // --------------------------------------------------------------- reported statistics

    /// @notice Posts market statistics. Reporter only. `asOf` must not be in the future nor older than the stored one.
    function reportPools(address[] calldata pools, PoolStats[] calldata stats) external;

    /// @notice Posts creator statistics. Reporter only. Same `asOf` rule. New creators are added to the list.
    function reportCreators(address[] calldata creators, CreatorStats[] calldata stats) external;

    function poolStats(address pool) external view returns (PoolStats memory);
    function poolStatsOf(address[] calldata pools) external view returns (PoolStats[] memory);
    function creatorStats(address creator) external view returns (CreatorStats memory);
    function creatorStatsOf(address[] calldata creators) external view returns (CreatorStats[] memory);

    /// @notice Number of accounts that have a profile or reported statistics.
    function creatorCount() external view returns (uint256);
    /// @notice A page of those accounts in first-seen order.
    function creatorsPage(uint256 offset, uint256 limit) external view returns (address[] memory);
}
