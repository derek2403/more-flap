# MORE keeper

Primary and backup run the same loop on independent hosts with separate gas wallets and RPCs.
Any third party may still submit the public operations. No special role is needed. Never grant
a keeper treasury, guardian or pauser authority. Monitor both logs and gas balances.

1. Build the matching contracts with `cd contracts && forge build` from the repo root.
   The keeper loads those local ABI artifacts on startup.
2. In this directory run `npm ci --ignore-scripts` and `npm test` using Node 22 or later.
3. Export `KEEPER_RPC`, `KEEPER_CHAIN_ID` (97 or 56), `KEEPER_REGISTRY`, `KEEPER_LENS` and
   `KEEPER_VAULT` (CoinVault proxy). Run `node run.mjs --once` for read-only simulations.
4. For live operation only, verify the chain and contracts, set a dedicated low-balance
   `KEEPER_KEY` via your secret manager, set `KEEPER_MAX_GAS_WEI` (per-gas ceiling) and
   `KEEPER_LIVE=yes`. Start `npm start` under a process supervisor. On the backup host also set
   `KEEPER_ROLE=backup`. Omit KEEPER_LIVE to return to simulation. Never commit keys or RPC tokens.

Every pass scans registered markets and simulates eligible out-of-range rebalances. It ignores
settled and closing markets. A backup waits for 60 seconds of observed eligibility. The on-chain
price guard, reserves, chunk size, slippage and cooldown remain authoritative. The keeper will
not force a trade if no route exists. A partially filled trade can stop inside the range.
The vault is checked for hourly emission drips and tax cycles when booked or unbooked BNB
reaches 0.001 BNB. A cycle does not sweep amounts still held by an external tax processor
until dispatch. Buybacks and conversions are excluded. Receipts are awaited sequentially.
A race can still waste gas. Automatic retries use the next pass and a fresh simulation.
The loop waits 20 seconds after each scan. Monitor scan duration, missed passes, blocked routes,
failed receipts and clock drift. A supervisor should alert on error logs and missing heartbeats.
