// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IMarketBranding
/// @notice Optional presentation a market's creator publishes for a factory market: a name, images, texts, links
///         and a self-declared risk level. Everything here is a creator claim. It never changes how a market
///         works, what its tokens are called on-chain, or what the protocol reports about it.
/// @dev One deployment per chain. A record is keyed by the pool address on this chain, so it cannot be replayed
///      for another pool or another chain. Images and texts are bare IPFS CIDs produced by Flap's upload SDK.
interface IMarketBranding {
    /// @param name        Display name, 1 to 48 bytes of UTF-8 without control or direction-override characters.
    ///                    Empty means "no name".
    /// @param logo        Bare IPFS CID of an image, or empty.
    /// @param banner      Bare IPFS CID of an image, or empty.
    /// @param description Bare IPFS CID of a plain-text description, or empty.
    /// @param strategy    Bare IPFS CID of a plain-text strategy explanation, or empty.
    /// @param links       Up to `MAX_LINKS` absolute `https://` URLs, each at most `MAX_LINK_BYTES` long.
    /// @param risk        Creator-declared risk level: 0 not declared, 1 (lowest) to 5 (highest).
    struct Branding {
        string name;
        string logo;
        string banner;
        string description;
        string strategy;
        string[] links;
        uint8 risk;
    }

    /// @param branding  The published content (empty when nothing was published or it was cleared).
    /// @param author    The creator who published it.
    /// @param updatedAt Time of the last publication.
    /// @param version   Increases by one on every publication or clear. 0 means never published.
    /// @param current   True while `author` is still the factory creator of the pool. After a takeover the old
    ///                  record stays readable but is not current, and user interfaces must not show it.
    /// @param hidden    True while a moderator has hidden the record.
    struct Record {
        Branding branding;
        address author;
        uint64 updatedAt;
        uint32 version;
        bool current;
        bool hidden;
    }

    event BrandingSet(
        uint256 indexed chainId, address indexed pool, address indexed author, uint32 version, Branding branding
    );
    event BrandingCleared(address indexed pool, address indexed by, uint32 version);
    event BrandingHidden(address indexed pool, bool hidden, bytes32 reason, address indexed by);
    event ModeratorSet(address indexed moderator);

    error UnknownMarket();
    error NotMarketCreator();
    error MarketSettled();
    error BadName();
    error BadCid();
    error BadLink();
    error TooManyLinks();
    error BadRisk();
    error NothingToClear();

    function MAX_NAME_BYTES() external view returns (uint256);
    function MAX_CID_BYTES() external view returns (uint256);
    function MAX_LINKS() external view returns (uint256);
    function MAX_LINK_BYTES() external view returns (uint256);
    function MAX_RISK() external view returns (uint8);

    /// @notice The MarketFactory whose `marketInfo(pool).creator` authorizes publications.
    function factory() external view returns (address);

    /// @notice Account that may hide and unhide records. Zero until the timelock appoints one.
    function moderator() external view returns (address);

    /// @notice Publishes or replaces the branding of `pool`. Only the pool's current factory creator, and only
    ///         while the market is not settled.
    function setBranding(address pool, Branding calldata branding) external;

    /// @notice Removes the branding of `pool`. Only the pool's current factory creator.
    function clearBranding(address pool) external;

    /// @notice Hides or shows a record. Moderator, pauser, timelock or Guardian may hide; only the moderator or
    ///         the timelock may unhide.
    function setHidden(address pool, bool hidden, bytes32 reason) external;

    /// @notice Appoints the moderator. Timelock only.
    function setModerator(address moderator_) external;

    /// @notice Reverts with the specific error when `branding` would be rejected by `setBranding`.
    function validate(Branding calldata branding) external pure;

    function brandingOf(address pool) external view returns (Record memory);

    function brandingsOf(address[] calldata pools) external view returns (Record[] memory);
}
