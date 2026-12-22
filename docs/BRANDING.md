# Market branding

Contract: `contracts/src/periphery/MarketBranding.sol`, interface `contracts/src/periphery/interfaces/IMarketBranding.sol`,
tests `contracts/test/unit/periphery/MarketBranding.t.sol` and `contracts/test/unit/periphery/MarketBrandingReview.t.sol`. This is the on-chain part of item C ("custom market names and
branding") in `TO DO.md`. The Mini App part is separate work.

Status: written and tested. Not deployed, no address yet, and not yet listed in the Mini App manifest.

## What it is

A market's creator may publish an optional presentation for its market: a display name, a logo, a banner, a description,
a strategy explanation, up to four links and a self-declared risk level. **Everything stored here is a claim made by the
creator.** None of it changes how the market works, what its tokens are called on-chain, or what the protocol reports
about it. The contract holds no funds. Its only outside call is a read of `MarketFactory.marketInfo(pool)`.

One deployment per chain, tied to one `MarketFactory` (fixed at deployment). Only markets opened through that factory can
have branding. A new factory needs a new branding contract; markets of the old factory keep their records here.

## What is stored

One record per pool address.

| Field | Content | Rule (checked by `setBranding` and by `validate`) |
| --- | --- | --- |
| `name` | Display name, UTF-8 text | Empty, or up to 48 bytes of well-formed UTF-8 with none of the characters listed under "Name rules". Error `BadName`. |
| `logo`, `banner` | Bare IPFS CID of an image | Empty, or 32 to 100 bytes of `A-Z a-z 0-9` only (no `ipfs://`, no path). Error `BadCid`. |
| `description`, `strategy` | Bare IPFS CID of a plain-text file | Same as above. |
| `links` | Absolute web links | At most 4 (`TooManyLinks`). Each 9 to 128 bytes, starts with lower-case `https://`, every byte from 0x21 to 0x7E, and none of `"` `'` `<` `>` `\` and backtick (`BadLink`). |
| `risk` | Creator-declared risk level | 0 means "not declared", 1 is lowest, 5 is highest. Above 5 is `BadRisk`. |

Rules are checked in this order: name, logo, banner, description, strategy, number of links, each link, risk. The first
failure reverts with its error. The constants are public: `MAX_NAME_BYTES` 48, `MAX_CID_BYTES` 100, `MAX_LINKS` 4,
`MAX_LINK_BYTES` 128, `MAX_RISK` 5. The minimums (32 bytes for a CID, 9 bytes for a link) are fixed in the contract and
are not exposed as functions.

`validate(branding)` is a free read that reverts with exactly the error `setBranding` would give. The Mini App should run
the same rules locally for instant feedback, and may call `validate` before asking the wallet to sign.

### Name rules

The name is decoded as UTF-8. It is rejected when:

- it is longer than 48 bytes (bytes, not characters: 16 Chinese characters fill it);
- it is not well-formed UTF-8: a stray continuation byte, a missing continuation byte, an overlong encoding (lead bytes
  0xC0 and 0xC1, or a longer form than needed), a surrogate (U+D800 to U+DFFF), or a code point above U+10FFFF. This
  stops a forbidden character from being hidden inside an encoding that a lenient decoder would still turn into it;
- it contains any of these code points:

| Code points | What they are |
| --- | --- |
| U+0000 to U+001F, U+007F to U+009F | Control characters (C0, DEL, C1), including line breaks and tabs |
| U+00AD | Soft hyphen |
| U+034F | Combining grapheme joiner |
| U+061C | Arabic letter mark (a direction mark) |
| U+115F, U+1160, U+3164, U+FFA0 | Hangul fillers (render as blank) |
| U+180E | Mongolian vowel separator |
| U+200B to U+200F | Zero-width space, non-joiner and joiner; left-to-right and right-to-left marks |
| U+2028 to U+202E | Line and paragraph separators; direction embeddings, pops and overrides |
| U+2060 to U+206F | Word joiner, invisible operators, direction isolates, deprecated format characters |
| U+FEFF | Byte order mark / zero-width no-break space |
| U+FFF9 to U+FFFB | Interlinear annotation characters |
| U+E0000 to U+E007F | Tag characters (invisible) |

Ordinary spaces, accented letters, Chinese, Japanese, Korean and single-code-point emoji are allowed. Emoji built with
the zero-width joiner (U+200D, for example some family and profession emoji) are rejected because the joiner is on the
list.

This list is a superset of the lead's brief (which named bytes below 0x20, 0x7F, U+200B to U+200F, U+202A to U+202E,
U+2060 to U+2069 and U+FEFF). The extra entries are other characters that are invisible or change line or text direction.
Look-alike letters from other scripts (homoglyphs) are not and cannot be blocked here; that is one reason the interface
must always show the facts listed below next to any name.

## The record you read

`brandingOf(pool)` returns a `Record`; `brandingsOf(pools)` returns one per pool, in the same order (duplicates and
unknown pools allowed). Neither reverts for an unknown pool: it gets an empty record.

| Field | Meaning |
| --- | --- |
| `branding` | The content. Empty when nothing was published or it was cleared. |
| `author` | Who made the last change (a publication or a clear). Zero if never written. |
| `updatedAt` | Time of the last change. |
| `version` | Starts at 0 (never written) and increases by one on every publication and every clear. |
| `current` | Computed at read time: `author` is non-zero and equals the factory's creator of the pool right now. |
| `hidden` | A moderator or an admin has hidden the record. |

**A user interface shows branding only when `current` is true and `hidden` is false.** Otherwise it falls back to the
generated label and shows nothing from the record.

## Who may write

| Action | Who | When |
| --- | --- | --- |
| `setBranding(pool, b)` | The pool's current factory creator (`marketInfo(pool).creator`) | Live or closing. Not after settlement (`MarketSettled`). |
| `clearBranding(pool)` | The pool's current factory creator | Any state, including after settlement. Reverts `NothingToClear` when the stored content is already empty. |
| `setHidden(pool, true, reason)` | Moderator, pauser (MORE multisig), timelock or Guardian | Any state, even before anything is published. |
| `setHidden(pool, false, reason)` | Moderator, or the timelock while the Guardian still holds its veto | Any state. |
| `setModerator(account)` | Timelock (while the Guardian still holds its veto) | Zero removes the moderator. |

The moderator starts unset, and while it is unset nobody acts as moderator. Hiding is a tightening, so the pauser and
the Guardian can always do it. Unhiding is a loosening, so only the moderator or the 24-hour timelock can do it.

Errors: `UnknownMarket` (the factory does not know the pool), `NotMarketCreator`, `MarketSettled`, the validation errors
above, `NothingToClear`, and `NotAuthorized` / `GuardianVetoRemoved` from `MoreAuth`.

`setBranding` replaces every field, links included: a shorter link list removes the extra old links. It does not change
the hidden flag.

### Takeover

The right to publish follows the factory's creator, read live on every call. When a market is taken over:

- the old creator can no longer publish or clear;
- the old record stays stored and readable, but `current` becomes false at once, so interfaces stop showing it;
- the new creator may publish (the record becomes theirs and `current` again) or clear the old record.

If the old creator later takes the market back, its old record becomes `current` again.

### Settlement

After settlement nobody can publish. The factory keeps the creator of a settled market, so the last record stays
`current` and an interface may keep showing it next to the settled status. The creator can still clear it.

### Binding to chain and pool

A record is stored under the pool address in the one branding contract of a chain, and authorization comes from that
chain's factory, so a record cannot be applied to another pool. Every `BrandingSet` event carries `block.chainid`, the pool
and the author, so an off-chain copy of an event cannot be passed off as belonging to another chain or pool.

## Events

- `BrandingSet(chainId, pool, author, version, branding)`: the full content of each publication.
- `BrandingCleared(pool, by, version)`.
- `BrandingHidden(pool, hidden, reason, by)`: `reason` is a free 32-byte code chosen by whoever hides or unhides (for
  example a short ASCII word or the hash of a written decision). Setting the flag to the value it already has is allowed
  and emits again, for example to record a new reason.
- `ModeratorSet(moderator)`.

## What the interface must always show, independently of branding

Branding is presentation only. Next to any branded market the Mini App must always show, from protocol data and never
from the record:

- the generated token symbols (xSTOCK and sUSD) and the market's generated label;
- the underlying stock;
- the full pool address with a copy control;
- the real leverage settings (tier or range, buy and sell gaps, strength and target where they apply);
- the fee breakdown (platform, creator and staker shares);
- the market's state (live, closing with its reason, settled) and any protocol risk information.

Branding must be labelled "provided by the creator" and kept visually apart from these facts. The declared risk level is
the creator's own opinion and must never be presented as a protocol rating.

Rendering: the name as plain text inside a direction-isolated element (for example `<bdi>` or `dir="auto"` with
`unicode-bidi: isolate`), because right-to-left letters are allowed and could otherwise reorder the protocol facts
shown next to the name; description and strategy fetched by CID and shown as plain text (never as HTML or
Markdown that can run or load anything); logo and banner as images through the Flap SDK's IPFS image component; links
through the SDK's external-link component, never as raw anchors, with the link's host shown (the contract accepts
`@`, so `https://trusted.example@other.example` is a valid link that leads to `other.example`). Missing, slow or failing media fall back
to the generated label and a neutral placeholder.

## Moderation, and what cannot be taken down

- Moderation only **hides**. It never edits or deletes. Hidden content is still on-chain (in the stored record until the
  creator replaces or clears it, and forever in the `BrandingSet` event logs) and the files stay on IPFS.
- **IPFS content cannot be taken down by MORE.** A CID keeps working on any gateway that has the file. Hiding only stops
  MORE's own interface (and any interface that follows the `hidden` flag) from showing it. Other sites and indexers may
  still display it.
- The hidden flag belongs to the **pool**, not to the author. Republishing, clearing or a takeover does not lift it. This
  stops a creator from escaping a hide by publishing again, or by closing the market and taking it over from a second
  wallet. The cost is that a genuine new creator after a takeover starts hidden if the market was hidden, until the
  moderator or the timelock reviews and unhides it.
- A creator may keep publishing while hidden (for example to fix the problem). Nothing is shown until it is unhidden.
- Until the timelock appoints a moderator, hiding is in the hands of the MORE multisig and the Guardian, and only a
  24-hour timelock operation can unhide.

## Cost

Measured in the Foundry tests (warm factory read included):

| Operation | Gas |
| --- | --- |
| First publication: name, 4 CIDs (two of 59 bytes, two of 46), 2 links, risk | about 566,000 |
| Republication of the same content with a new name | about 196,000 |
| Clear | about 132,000 |
| Largest possible publication (48-byte name, four 100-byte CIDs, four 128-byte links) | about 1,463,000 |

About half of a republication is the byte-by-byte validation (roughly 300 gas per byte checked). Runtime size of the
contract is 9,614 bytes (limit 24,576).

## Outstanding dependencies

- **Flap media review.** Uploads go through Flap's SDK (`uploadImage`, `uploadText`). What Flap accepts, the file types
  and sizes it allows, whether it scans or reviews uploads, and whether it can refuse to serve a CID in its own components
  must be confirmed with Flap before launch. The contract checks only the shape of a CID, not what it points to.
- **Moderator.** No moderator is appointed. The timelock must decide who moderates (and under what written policy)
  before branding is turned on in the interface.
- **Deployment.** Not deployed. `contracts/script/DeployRevenue.s.sol` deploys it (BSC testnet, dry run by
  default) once the `MarketFactory` exists, with the Treasury's timelock, Guardian and pauser and no moderator.
  It then needs an entry in the Mini App manifest (`walletContracts`) and in the ABI generator lists.
- **Mini App.** The editor (with a preview step), the display on cards, details and creator profiles, and the client-side
  checks that mirror `validate` are separate work.
- **Indexers.** Optional: an indexer that wants branding history reads the `BrandingSet`, `BrandingCleared` and
  `BrandingHidden` events.
