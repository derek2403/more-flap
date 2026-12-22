# MORE keeper

Primary and backup run the same loop on independent hosts with separate gas wallets and RPCs.
Any third party may still submit the public operations. No special role is needed. Never grant
a keeper treasury, guardian or pauser authority. Monitor both logs and gas balances.

## Running

1. Build the matching contracts with `cd contracts && forge build` from the repo root.
   The keeper loads those local ABI artifacts on startup.
2. In this directory run `npm ci --ignore-scripts` and `npm test` using Node 22 or later.
3. Export `KEEPER_RPC`, `KEEPER_CHAIN_ID` (97 or 56), `KEEPER_REGISTRY`, `KEEPER_LENS` and
   `KEEPER_VAULT` (CoinVault proxy). Run `node run.mjs --once` for read-only simulations.
4. For live operation only, verify the chain and contracts, set a dedicated low-balance
   `KEEPER_KEY` (32-byte hex) via your secret manager, set `KEEPER_MAX_GAS_WEI` (per-gas price
   ceiling) and `KEEPER_LIVE=yes`. Start `npm start` under a process supervisor. On the backup host
   also set `KEEPER_ROLE=backup`. Omit KEEPER_LIVE to return to simulation. Never commit keys or
   RPC tokens. Without all three of `KEEPER_LIVE=yes`, a valid key and a gas price ceiling the
   keeper refuses to start in live mode; in simulation it never reads the key.

Optional settings (checked at startup; out-of-range values stop the keeper):

| Variable | Default | Range | Meaning |
|---|---|---|---|
| `KEEPER_GAS_LIMIT` | 4000000 | 100000 to 30000000 | Gas cap per transaction. A call whose estimate x 1.2 exceeds it is skipped and logged. |
| `KEEPER_CONCURRENCY` | 8 | 1 to 32 | Markets read and simulated at once. |
| `KEEPER_TX_TIMEOUT` | 180 | 30 to 3600 | Seconds before a sent transaction without a receipt counts as unconfirmed. |

## What one pass does

The loop waits 20 seconds after each pass. A pass first checks the chain id and that the node's
latest block is within 120 seconds of the host clock, then:

1. **Receipts.** Polls the receipt of every transaction still in flight, once, without waiting.
   A mined one is logged `confirmed` or `reverted` (error) and frees its target. One past
   `KEEPER_TX_TIMEOUT` that the node still knows is logged `unconfirmed` and holds every new send
   (later transactions from the same wallet would only queue behind it); one the node no longer
   knows is logged `dropped` and frees its target for a fresh simulation.
2. **Markets.** Reads new registry entries only (the registry list is append-only), then reads
   each market's view and closing flag, `KEEPER_CONCURRENCY` markets at a time. A market with a
   transaction in flight is not read. A settled market is read once and then never again
   (settlement is final). Closing markets are still read every pass, because closing can be
   cancelled; they are never rebalanced. Eligible out-of-range rebalances are simulated and sent.
3. **Vault.** Checks that the vault points at the configured registry, then decides the drip and
   the tax cycle (below).

Sending never waits for a receipt: a transaction is broadcast, recorded as in flight for its
target (a pool, `drip` or `cycle`), and the pass moves on. Broadcasts are serialised so the wallet's
nonces are taken in order. A backup waits for 60 seconds of observed eligibility per target; a
return to the band resets its timer. The on-chain price guard, reserves, chunk size, slippage and
cooldown remain authoritative. The keeper will not force a trade if no route exists. A partially
filled trade can stop inside the range. A rebalance whose simulation shows no change is not sent.

Every operation is simulated and its gas estimated against `KEEPER_GAS_LIMIT` before sending, in
simulation mode too, so a dry run shows the same skips. Only `rebalance()` on a registry pool and
`drip()` / `cycle()` on the configured vault, all without arguments, can reach the signer.

## Emission drip

A drip is due once an hour while the vault holds a reserve and the clock has started. It is
skipped, with one log line when the reason first appears, if it would move nothing: no markets
listed, every listed market settled, or no listed market with at least 0.001 sUSD staked (smaller
amounts are treated as rounding dust). A market the pass could not read counts as live, so a
failed read never withholds rewards. Once the emission period has ended a drip is sent even with
no stakers: it restarts the period, so a later staker cannot receive the whole remaining reserve
in one drip.

Effect of skipping: the contract caps the elapsed time one drip pays for at one day
(`MAX_DRIP_PERIOD`), and the StabilityPool streams what it receives over three days. When stakers
return after an idle stretch, the first drip therefore pays them at most one day of emission at
the current rate (an hourly empty drip would have kept that at one hour). The rest stays in the
reserve and is spread over the time left, exactly as a skipped share is today.

Drip gas grows with the number of listed markets. The existing tests measure at most 373,177 gas
with two markets; at the 16-market maximum the estimate is about 2.6 million (3.1 million with the
keeper's 1.2 margin), under the 4,000,000 default. This is an extrapolation, not a measurement:
if the log shows `skip drip ... over gas cap`, raise `KEEPER_GAS_LIMIT`.

## Tax cycle and the tax processor

`cycle()` is sent when the BNB the vault holds and has not split (`unsplitBnb() + unbookedBnb()`)
reaches 0.001 BNB. `cycle()` itself first asks the coin's Flap tax processor to `dispatch()`
(permissionless on Flap's side; the vault calls it best effort and ignores a failure), then books
and splits what arrived.

Tax that the processor still holds is also counted, so the keeper can trigger that dispatch:
when the vault's own BNB is below the threshold, the keeper reads the coin's `taxProcessor()` and,
on it, `marketAddress()` and `marketQuoteBalance()`. The balance counts only if `marketAddress()`
is the vault. If the two together reach 0.001 BNB, the keeper simulates `dispatch()` on the
processor (read-only, never sent) and, if that would succeed, sends `cycle()` on the vault. The
signer never calls the processor directly. If the processor's views cannot be read, the keeper
falls back to the vault's own balance and logs it once. If a dispatch-triggered cycle leaves the
processor holding as much as before, the keeper logs `tax dispatch made no progress` and waits an
hour before trying a dispatch-triggered cycle again. Tax still held as coin inside the token is
only swapped by Flap on sells into the main pool; the keeper cannot trigger that.

`marketAddress()` and `marketQuoteBalance()` come from Flap's published processor interface; the
deployed implementation is not source-verified (see `docs/research/flap-pool-launch.md` §4.1).
Check both on the live processor before relying on this path.

Buybacks and conversions are excluded: they are privileged.

## Logs and monitoring

Errors are logged as `keeper error <target> <class> [<contract error>]`, for example
`ContractFunctionExecutionError InBand` or `NoRebalanceRoute`. Only the error class, the decoded
contract error name (or its 4-byte selector) and the keeper's own fixed messages are printed,
never provider messages, which can contain the RPC URL, credentials or signed data. Configuration
errors never echo their input.

Each pass ends with `heartbeat <block> <registry markets> <live|simulation> scanned <n> settled
<n> in-flight <n> ms <pass duration>`. Alert on error logs, missing heartbeats, long passes,
`unconfirmed`, `reverted`, `sending held`, `check price or route`, gas-cap skips and the gas
wallet balance. A race with another keeper can still waste gas; the next pass retries with a fresh
simulation.

## Possible improvement

The registry now has `activePools(stock)` and `activeCount(stock)`, which list the unsettled pools
of each stock. They are in the source but not deployed, and the keeper does not use them yet. Using
them would let the keeper read only unsettled pools instead of the whole list. Until then the keeper
walks `marketCount()` / `poolAt(i)`, reading each index once and skipping settled pools from memory,
so a restart re-reads every settled pool once.
