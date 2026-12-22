# Creator profiles and leaderboard (on-chain part)

Contract: `contracts/src/periphery/CreatorDirectory.sol`, implementing
`contracts/src/periphery/interfaces/ICreatorDirectory.sol`. Tests:
`contracts/test/unit/periphery/CreatorDirectory.t.sol` and `contracts/test/unit/periphery/CreatorDirectoryReview.t.sol`.

The directory stores three things:

1. **Profiles** that a wallet writes for itself: a username, an avatar and a bio.
2. **A verified badge** that only an appointed verifier can grant.
3. **Statistics** for markets and creators. The MORE indexer computes them off-chain and a reporter account posts
   them.

The directory holds no funds, makes no calls to other contracts and changes nothing about how a market works.
Opening, trading, staking, closing, takeover, settlement and pausing never read it. If the directory is empty,
unconfigured or wrong, every market still works exactly the same.

## Profiles

- A profile belongs to the wallet that wrote it. Only that wallet can create, change or clear it, so a username
  always proves which wallet chose it. User interfaces must always show the full wallet address next to a username.
- **Username:** 3 to 20 bytes of `a-z`, `0-9` and `_`. Upper case is rejected rather than lower-cased, so two
  names can never differ only by case, and uniqueness ignores case by construction. A username is unique.
  `setProfile` requires a username; to delete a profile, call `clearProfile`.
- **Avatar and bio:** each is a bare IPFS CID, or empty. A CID is 32 to 100 bytes of `A-Z`, `a-z` and `0-9`, the
  same rule `MarketBranding` uses. The bio is a plain-text file and must be displayed as plain text.
- **Changing the username** frees the old name at once (anyone may then take it) and removes the badge.
  Changing only the avatar or bio keeps the name and the badge.
- **Clearing** deletes the username, avatar and bio, frees the name and removes the badge. The account stays in
  the creator list. A hide set by moderation stays after a clear, so clearing and re-creating a profile does not
  undo moderation.
- **Reserved names:** the timelock or the pauser can reserve a name (`setReserved`), and nobody can then register
  it. A reservation does not take a name from its current holder. The holder keeps it, badge included, and can
  still update the avatar and bio. Once the holder changes or clears the name, nobody can register it, including
  the former holder. To deal with an abusive name that is already held, a moderator hides the profile.
  The timelock or the pauser can release a reservation.
- Names are first come, first served. A pending `setProfile` can be front-run by someone who takes the name
  first, and the second transaction then reverts with `UsernameTaken`. Reserve the protocol's own names
  (for example `more`, `more_team`, `official`, `support`, `admin`) right after deployment. The pauser can do this
  at once, without the timelock delay.
- `ownerOfUsername` and `isReserved` compare exact bytes. Lower-case the input before calling them. An upper-case
  query always returns "free" and "not reserved", because such a name can never be registered.

## Verified badge: who may verify

- **Nobody can verify until the timelock appoints a verifier.** The verifier starts at zero, and while it is zero
  no account, not even the timelock, can grant a badge.
- **Granting:** only the verifier, only to an account that has a profile, and never to its own account
  (`SelfVerification`). No account can verify itself, and a user interface must never offer it.
  Granting again keeps the original `verifiedAt`.
- **Revoking:** the verifier, the pauser (MORE multisig), the timelock or the Guardian.
- **What a badge means:** the verifier has checked that this wallet belongs to the person or project the
  username names. It says nothing about the avatar or bio, which the wallet can change without losing the badge,
  and nothing about the quality, safety or returns of the creator's markets.
- **A leaked or rogue verifier key:** the pauser or the Guardian can set the verifier to zero at once (removing a
  role is a tightening and needs no timelock delay). Then they revoke the badges it granted, one call each. Every
  grant emits `VerifiedSet`, so the list is known. Appointing a new verifier needs the timelock, with the
  Guardian's veto intact.
- Badges are shown only when `verified` is true and `hidden` is false.

## Moderation

- The moderator, the pauser, the timelock or the Guardian can hide a profile. Only the moderator or the timelock
  can unhide one. The timelock path also requires the Guardian's veto to be intact.
- While no moderator is appointed (or after it is set back to zero), nobody acts as moderator: a call from the zero
  address is refused for hiding and unhiding alike.
- An account can be hidden before it has a profile.
- A user interface must not show a hidden profile's username, avatar, bio or badge. It still shows the wallet
  address and the protocol's own facts about that wallet's markets.
- Avatar and bio files live on IPFS, and hiding a profile does not delete them. Anyone with the CID can still fetch
  them. Hiding only stops MORE's user interfaces from displaying them.

## Roles

| Role | Starts at | Appointed by | Can be removed (set to zero) by |
| --- | --- | --- | --- |
| verifier | zero (badges off) | timelock | timelock, pauser, Guardian |
| moderator | zero | timelock | timelock, pauser, Guardian |
| reporter | zero (no reports) | timelock | timelock, pauser, Guardian |

Appointing a non-zero address goes through the 24 h timelock and requires the Guardian's veto to be intact. A
role holder cannot hand its role on.

| Function | Allowed callers |
| --- | --- |
| `setProfile`, `clearProfile` | the wallet itself |
| `setVerified(account, true)` | verifier only; not its own account; account must have a profile |
| `setVerified(account, false)` | verifier, pauser, timelock, Guardian |
| `setHidden(account, true, reason)` | moderator, pauser, timelock, Guardian |
| `setHidden(account, false, reason)` | moderator, timelock |
| `setReserved` | timelock, pauser |
| `reportPools`, `reportCreators` | reporter only |

## Reported statistics

### Trust statement

The figures are **reported, not proven on-chain.** The MORE indexer computes them from chain events and value
samples under the definitions below, and one reporter key posts them. The contract checks only that a report
is in order and internally consistent (see "What the contract rejects"). It cannot check that a figure is true.
User interfaces must:

- label every figure "reported by the MORE indexer" and show its `asOf` time;
- show "unavailable" when `asOf` is 0 (never reported), when a return is `NO_RETURN`, when a drawdown is
  `NO_DRAWDOWN`, and when a report is stale;
- never fill a missing figure with a guess, and never present sample or test figures as real.

Anyone can recompute the figures from public chain data under these definitions and compare.

### Storage and the `asOf` rule

- `PoolStats` per pool and `CreatorStats` per creator are stored exactly as reported. Every report replaces the
  whole record, and nothing is computed on-chain.
- `asOf` is the timestamp of the last block the indexer had processed. It must be non-zero, not in the future and
  not older than the stored `asOf` for that key. An equal `asOf` is allowed, so a correction for the same block
  can be posted. Otherwise the call reverts with `BadReport`.
- One call takes at most `MAX_BATCH` = 100 entries, with arrays of equal length (`LengthMismatch` otherwise).
  If any entry fails, the whole batch reverts. Measured gas for a first write of 100 entries: about 10.6M for
  pools and 12.7M for creators. Overwrites cost much less.
- `STATS_VERSION` = 1. Sentinels: `NO_RETURN` = `type(int32).min`, `NO_DRAWDOWN` = `type(uint32).max`.

### What the contract rejects

Every honest report under the version 1 definitions passes these checks. A report that breaks one reverts the
whole batch with `BadReport`.

Pool records:
- `pool` is not zero, `originalCreator` is not zero, and `openedAt` is non-zero and at most `asOf`.
- `settledAt` is 0, or it lies between `openedAt` and `asOf`.
- `samples` is 0 exactly when `firstSampleAt` is 0. A non-zero `firstSampleAt` lies between `openedAt` and
  `asOf`.
- `traders30d` <= `traders` and `volume30dUsd` <= `volumeUsd`.
- Every return is `NO_RETURN` or at least -10,000 bp, because a value cannot fall by more than 100 %. The
  drawdown is `NO_DRAWDOWN` or at most 10,000 bp.

Creator records:
- `creator` is not zero.
- `survived` <= `survivalEligible` <= `created` <= `operated`, and `live` <= `operated`.
- `traders30d` <= `traders` and `volume30dUsd` <= `volumeUsd`.
- The same bounds as pool records for returns and drawdown.

### Statistics definitions, version 1 (shared by the directory contract, the indexer and the Mini App)

- Value sample: the xSTOCK net asset value in USD of one token, read from the chain at a block, hourly by default.
- Window return (7, 30, 90, 365 days, and "all"): value now divided by the value at the start of the window, minus
  one, in basis points. If the first sample is later than the start of the window the return is unavailable
  (`NO_RETURN`). "All" runs from the first sample.
- Maximum drawdown: largest peak-to-trough fall of the value over all samples, in basis points.
- Volume: USD notional of leverage mints and redemptions, dollar mints and redemptions and pair redemptions, valued
  at the time of the event. The opening deposit, rebalances and staking are not volume.
- Trader identity: the end account, never the gateway. For a gateway call, the account the gateway acted for.
  The market's operator at the time of the trade is not counted as a trader.
- Tenure: from creation or takeover until the next takeover or settlement. A creator's figures use only the time
  inside its tenures. Creator window return: average of its markets' returns over the overlap of window and tenure,
  weighted by each market's time-averaged value during that overlap. Creator drawdown: the worst among them.
- Creator window return availability (7, 30, 90, 365 days): available only if at least one of the creator's
  tenures was already running at the start of the window (it began at or before the start and had not ended) and
  that market's value at the start is known, exactly like the market rule above. Otherwise it is unavailable
  (`NO_RETURN`), so a creator whose markets are 4 days old has no 7-, 30-, 90- or 365-day return. When it is
  available, a market whose tenure began inside the window counts from that start. "All" has no such condition:
  it is the return since the creator's first sample in each market. This rule was fixed before any deployment,
  so `STATS_VERSION` stays 1.
- Original creator and current operator are kept separately and never merged.
- Survival: eligible = markets the account opened that are at least 30 days old or already settled. Survived =
  eligible markets that are still live (under any operator), or that were settled after at least 90 days without
  being closed for cause (inactive, broken or emergency). Rate = survived / eligible; unavailable when eligible is 0.
- Current value locked (computed live in the UI, not reported): pool collateral at the current price plus the
  pool's cash reserve. Staked sUSD is a claim on the same collateral and is never added again.
- Closed markets stay in every lifetime figure.

### Edge cases (clarifications, not changes to version 1)

- The xSTOCK value is never negative: the pool reports zero when the stock value does not cover the sUSD debt.
  This is why -10,000 bp is the floor for returns. If the value at the start of a window is zero, the ratio is
  undefined, so report `NO_RETURN`.
- `MarketLens` also returns zero while no price can be read. Such a block is not a value sample. Skip it, and do
  not record a zero.
- A value read that fails (a provider error, not a missing price) is a gap, never an estimate. The indexer reads it
  again on later passes, a bounded number of times, and a filled gap gives the same figures as a read that
  succeeded the first time. A gap that is never filled can make a return unavailable.
- A return above `type(int32).max` bp cannot be stored. The reporter caps it at `type(int32).max`, and user
  interfaces show it as "more than" that figure.
- The creator record has no 7-day return field. Pool records carry 7-, 30-, 90-, 365-day and lifetime returns.
  Creator records carry 30-, 90-, 365-day and lifetime returns.
- An unreported key reads as all zeros. Only `asOf` tells "never reported" (0) apart from a real zero figure.

## Creator list

- An account joins the list the first time it sets a profile or receives creator statistics through
  `reportCreators`. Pool reports do not add anyone. An account is listed at most once and never removed.
  Clearing a profile does not remove it.
- `creatorCount()` returns the list length. `creatorsPage(offset, limit)` returns accounts in first-seen order.
  An offset at or past the end returns an empty page, and a page that runs past the end is cut short. Any `limit`
  is safe, including `type(uint256).max`.
- The leaderboard must also include current operators found in the registry. An operator that has neither a
  profile nor reported statistics is not in this list.
- Anyone can add entries: each new wallet that sets a profile adds one, and clearing frees the name for the next
  wallet without removing the entry. The cheapest entry (a username with no avatar or bio) costs about 175,000 gas
  of execution (measured in `CreatorDirectoryReview.t.sol`), so a large number of empty entries is cheap to create.
  An interface that loads the list with an upper bound must not let such entries push real creators out: rank the
  accounts that have reported statistics (`asOf` non-zero) and the registry's operators first.

## Outstanding dependencies

- **Indexer hosting:** the indexer (`indexer/`) computes the figures, and it needs a host, a start block per
  deployment and monitoring. Until it runs, every figure shows as unavailable.
- **Reporter key:** a dedicated key with no other role, kept by the operator of the indexer. The timelock
  appoints it. If it leaks, the pauser or the Guardian sets the reporter to zero.
- **Verification authority:** who verifies, how they check identity, and how users appeal. Until the timelock
  appoints a verifier, no badges exist, and user interfaces should not advertise them.
- **Moderator:** who moderates and under what written policy. Until one is appointed, only the pauser, the
  timelock and the Guardian can hide, and only the timelock can unhide.
- **Reserved names:** the initial list, to be reserved at deployment.
- **Deployment:** `contracts/script/DeployTestnetV2.s.sol` deploys the directory (BSC testnet, dry run by
  default) with no verifier, moderator or reporter. It is not deployed yet, and its address is a placeholder
  in the user interfaces.
