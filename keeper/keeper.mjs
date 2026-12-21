// A backup requires continued eligibility. A return to the band resets its timer.
export function planner(role) {
  if (!['primary', 'backup'].includes(role)) throw new Error('invalid keeper role')
  const firstSeen = new Map()
  return (id, eligible, now) => {
    if (!eligible) {
      firstSeen.delete(id)
      return false
    }
    if (!firstSeen.has(id)) firstSeen.set(id, now)
    return role === 'primary' || now - firstSeen.get(id) >= 60n
  }
}

export function eligible(view, closing) {
  return !closing && !view.settled && view.rebalanceable &&
    (view.leverage < view.effBand.buy || view.leverage > view.effBand.sell)
}

export function vaultTasks(now, last, reserve, unsplit, unbooked) {
  return {
    drip: last > 0n && last + 3600n <= now && reserve > 0n,
    cycle: unsplit + unbooked >= 10n ** 15n,
  }
}

// Only no-argument calls on the registry's pool or the configured vault reach the signer.
export async function execute(client, wallet, account, call, maxPrice) {
  if (!['rebalance', 'cycle', 'drip'].includes(call.functionName)) throw new Error('unexpected operation')
  const { request, result } = await client.simulateContract({ ...call, account })
  if (call.functionName === 'rebalance') {
    const [before, after] = result
    if (before === after) return 'no progress'
  }
  if (!wallet) return 'simulated'
  const gasPrice = await client.getGasPrice()
  if (gasPrice > maxPrice) return 'gas price too high'
  const gas = await client.estimateContractGas({ ...call, account }) * 12n / 10n
  if (gas > 4000000n) return 'gas limit exceeded'
  const hash = await wallet.writeContract({ ...request, gasPrice, gas })
  const receipt = await client.waitForTransactionReceipt({ hash, timeout: 90_000 })
  if (receipt.status !== 'success') throw new Error('reverted')
  return hash
}
