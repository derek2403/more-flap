# MORE · deployed testnet core rehearsal

23 December 2026 · core revision 8b9f542 · chain 97 · fork block 150076073

The public checklist started at block 150075884. Both factory flags were false at 10,000 bps. The launcher and coin were zero, market count zero and the Portal salt lock fee 0.005 tBNB. These were read-only checks. Treat the existing administrator as compromised. Redeploy with fresh roles before requesting approvals.

## Test output

- [19 fork test results](fork-results.txt) covering 15 sale and market scenarios plus four faucet, profile and permission checks.
- [Searchable earlier QA report](MORE-test-results.html) covering 2,344 automated checks. Download the HTML and open it locally to search. Its count includes the four core checks. The 15 sale scenarios ran separately.
- [Original test output](results/) and [public deployment record](../97-v2-core.json).

## Reproduce

Use Foundry with an RPC that serves chain 97 at block 150076073. From the repo root run

```bash
git submodule update --init --recursive
cd contracts
forge test --threads 2 --match-contract '^(CoreSmoke97Test|DeployedSale97Test)$' -vv
```

Expect 19 passed, zero failed and zero skipped. Leave `SKIP_FORK` unset. If historical state is unavailable, set `BSC_TESTNET_RPC_URL` to an archive-capable testnet provider.

The suite uses the checked-in code and the addresses from deployments/97-v2-core.json. It needs no key. Foundry snapshots do not change the public chain. The initial configuration check restores the disabled state and expects FactoryNotEnabled. The other scenarios simulate Flap approval. They use funded test accounts, time travel, refreshed mock prices and simulated governance. The tests deploy downstream contracts only on the fork.

## Results

All 15 sale and market scenarios passed. At a 100% multiplier the required pool quote was 12.5 tBNB. 800 and 450 lots paid 8 and 4.5 tBNB, with 64M and 36M MORE claimed. The one-lot-missing sale returned 12.49 tBNB after expiry. Adding a simulated 10% multiplier to both factories allowed a separate 1.25 tBNB test at 0.001 per lot. This requires changed approval and sale settings. No public sale was created.

The custom market case executed the governance batch after one simulated day. On a 100 mNVDAB mint, the creator earned 0.03, the eligible trader got 0.005 rebate, 0.038 went to buyback, 0.01425 to reserve and 0.00475 accrued for each founder with a temporary budget. Stock conversion initially failed. The direct mNVDAB/WBNB pair was absent on public testnet. A fork-only pool seeded with 100 mock stock and 10 simulated tBNB enabled conversion and a burn of about 29,291.39 MORE. This quantity depends on artificial liquidity and is not a forecast.

At the snapshot the price was 1,620 seconds old against a 120-second maximum. Opening reverted with StalePrice and left the creator bond intact. After a simulated authorized price refresh, the same opening succeeded. A working price updater and a liquid conversion route are needed to exercise these flows on chain.
