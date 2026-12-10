# MORE

MORE is a set of smart contracts and web front ends built on [Flap](https://flap.sh), the token launchpad on BNB Smart Chain. It uses Flap's vault framework: a token launched through MORE is paired with a MORE vault contract, and users reach that vault through a Launcher UI, a Vault UI and a Flap Mini App.

Status: in development. Nothing in this repository is deployed or audited.

## Folder map

| Path | Contents |
| --- | --- |
| `contracts/` | Foundry project (Solidity 0.8.26). |
| `contracts/src/core/` | MORE core contracts. |
| `contracts/src/launch/` | Contracts that launch a token with its vault. |
| `contracts/src/flap/` | Flap base contracts and interfaces, copied from Flap's official example. |
| `contracts/test/unit/` | Unit tests. |
| `contracts/test/fork/` | Fork tests against BSC testnet and mainnet. |
| `contracts/script/` | Foundry deployment scripts. |
| `contracts/lib/` | Dependencies as git submodules: forge-std, OpenZeppelin Contracts, Solady. |
| `flap-ui/miniapp/` | Flap Mini App. |
| `flap-ui/launcher/` | Launcher UI. |
| `flap-ui/vault/` | Vault UI. |
| `flap-ui/scripts/` | Build and helper scripts for the UIs. |
| `docs/` | Design notes and research. See `docs/README.md`. |

## Getting started

```sh
git clone --recurse-submodules https://github.com/derek2403/more-flap.git
cd more-flap/contracts
forge build
```

If you cloned without `--recurse-submodules`, run `git submodule update --init --recursive` first.

Copy `.env.example` to `.env` and fill in the values you need. Never commit `.env`.

## License

MIT. See `LICENSE`.
