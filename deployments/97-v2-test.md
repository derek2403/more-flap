# MORE V2 testing guide for Derek and Jing Yuan

BSC testnet, chain 97 · 23 December 2026 · core only

25 successful transactions across blocks 150072443–150072550. Gas used 52,002,721. Cost 0.0052002721 tBNB. See the [complete public address and transaction record](97-v2-core.json).

**Disposable test environment.** Treat administrator access as compromised. Treat the state as untrusted. Do not use real assets or grant production permissions. Replace privileged accounts and redeploy before relying on results.

[Replay the presale, refunds and market flows locally](qa-2026-12-23/README.md) or use the public read-only checks below.

## Try this first

Install [Foundry](https://getfoundry.sh/) for `cast`. From an existing checkout on `main`, run the following.

```bash
git pull --ff-only
bash deployments/check-v2-testnet.sh
```

For a first checkout, use `git clone https://github.com/derek2403/more-flap.git` and `cd more-flap` first.
You can also download [the script](check-v2-testnet.sh) by itself and run `bash check-v2-testnet.sh` from its folder.

The script needs a working BSC testnet RPC. Set `BSC_TESTNET_RPC_URL` to override the public default. It only reads chain 97 and simulates two calls. No wallet, key or gas is required. Both simulated writes normally return 0x. No tokens or profiles persist.

| Check | At deployment |
| --- | --- |
| [Mock stock](https://testnet.bscscan.com/address/0xa6790371a1fa8dcfc12af74fbbc8b74dd878dd33) | mNVDAB, listed. The faucet issues 1,000 mock units once an hour per address. |
| [Creator directory](https://testnet.bscscan.com/address/0xdbd7d0411be8f0021bc5aded1acdb9666b40ccb8) | A test profile accepts a unique lowercase username, 3–20 letters, digits or underscores. Empty avatar and bio are valid. |
| [Registry](https://testnet.bscscan.com/address/0xc253d3206d587692a8e4a48b24e8424d9e5a6907) | Zero markets. The governance delay is 86,400 seconds. |
| [Launcher factory](https://testnet.bscscan.com/address/0x3c0afd1549a023cececa58baa30816907aa558f7) | Disabled on Flap. Launcher and coin addresses are zero. |
| [Vault factory](https://testnet.bscscan.com/address/0xc091cca65f6d7eb842b1610167693f1027f6fe1d) | Disabled on Flap. Both factories point to each other. |

The coin launcher and vault implementation addresses in the record are templates. There is no live MORE token, presale, trading, staking or revenue distribution. The stock, price feed and router are mocks. No explorer source verification or independent audit is implied by the receipt checks.

Once control is secured, obtain both Flap approvals for the trusted deployment, launch and fill the sale, deploy MarketFactory and revenue contracts, complete the timelock setup and connect the UI and services.


## Compare results

On 23 December the check started at block 150073979. Both approvals returned `false` with a multiplier of
10,000 basis points. The coin address was zero and the market count was 0. These values describe launch
progress and can change. The script prints them for comparison. It checks the symbol, stock listing, delay
and both simulation results automatically.

- **Pass** — the last line says `Both simulations completed.` The empty return value `0x` is expected.
- **Unexpected result** — share the block number, command, expected value and actual output. Redact RPC credentials.
- **RPC error** — check the network and retry using a chain 97 provider. A timeout alone says nothing about contract correctness.

| Tester | Starting block | Stock and delay | Faucet simulation | Profile simulation | Notes |
| --- | --- | --- | --- | --- | --- |
| Derek | | | | | |
| Jing Yuan | | | | | |

For deeper local testing, initialize dependencies with `git submodule update --init --recursive`, then run
`cd contracts` and `forge test --no-match-path 'test/fork/*'`. The 23 December run passed 1,006 tests.
The separate `forge test --match-path test/fork/PlatformCoin.fork.t.sol` suite exercises seven scenarios on a
local fork with simulated Flap privileges. It cannot enable the public factories.
