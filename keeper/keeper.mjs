import { isAddressEqual, parseAbi, zeroAddress } from 'viem'

/// The only operations that may reach the signer: no-argument calls on a registry pool or the configured vault.
export const OPERATIONS = ['rebalance', 'cycle', 'drip']
/// Least time between two drips.
export const DRIP_INTERVAL = 3600n
/// Least BNB (wei) worth a tax cycle.
export const CYCLE_MIN_WEI = 10n ** 15n
/// sUSD (wei) below which a StabilityPool counts as having no stakers. Well above the rounding dust an offset
/// can leave behind (a few wei up to about 1e12) and far below any real stake (0.001 sUSD).
export const STAKE_DUST = 10n ** 15n
/// Pause before a tax-processor cycle is tried again after one that moved nothing.
export const DISPATCH_BACKOFF = 3600n

/// Flap token and tax processor reads. `dispatch()` is permissionless; the keeper only simulates it and reaches
/// it through `CoinVault.cycle()`, which calls it best effort.
export const taxAbi = parseAbi([
  'function taxProcessor() view returns (address)',
  'function marketAddress() view returns (address)',
  'function marketQuoteBalance() view returns (uint256)',
  'function dispatch()',
])

/// Errors raised by this package. Their messages are fixed text, so they may be logged.
export class KeeperError extends Error {
  constructor(message) {
    super(message)
    this.name = 'KeeperError'
  }
}

// A backup requires continued eligibility. A return to the band resets its timer.
export function planner(role) {
  if (!['primary', 'backup'].includes(role)) throw new KeeperError('invalid keeper role')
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

/// Whether a drip would move coin. `markets` has one entry per listed pool: `{settled, staked}` from this pass,
/// or `{}` when unknown (counted as live, so a failed read never withholds rewards). Once the emission period has
/// ended a drip is due even with no stakers: it restarts the period, so a later staker cannot receive the whole
/// remaining reserve in one drip.
export function dripTask({ now, lastDrip, reserve, end, markets }) {
  if (lastDrip === 0n || reserve === 0n || lastDrip + DRIP_INTERVAL > now) return { due: false }
  if (now >= end) return { due: true }
  if (markets.length === 0) return { due: false, skip: 'no markets listed' }
  const live = markets.filter(m => !m.settled)
  if (live.length === 0) return { due: false, skip: 'every listed market is settled' }
  if (live.some(m => m.staked === undefined || m.staked >= STAKE_DUST)) return { due: true }
  return { due: false, skip: 'no stakers in any listed market' }
}

/// Whether a tax cycle is worth sending. `pending` is what the tax processor holds for the vault; it only counts
/// when it is what lifts the total over the threshold (`dispatch` is then true, and must be checked first).
export function cycleTask({ unsplit, unbooked, pending = 0n }) {
  const booked = unsplit + unbooked
  if (booked >= CYCLE_MIN_WEI) return { due: true, dispatch: false }
  if (pending > 0n && booked + pending >= CYCLE_MIN_WEI) return { due: true, dispatch: true }
  return { due: false, dispatch: false }
}

/// Stops repeated cycles when the processor keeps holding the same amount after one (its dispatch failed inside
/// `cycle()`, which swallows the failure). `observe` takes the first evaluation after that cycle was mined or
/// dropped (`pending` undefined when the processor was not read), and every later one.
export function dispatchGuard() {
  let sentWith = null
  let blockedUntil = 0n
  return {
    observe(now, pending) {
      const stalled = sentWith !== null && pending !== undefined && pending >= sentWith
      if (stalled) blockedUntil = now + DISPATCH_BACKOFF
      sentWith = null
      return { allowed: now >= blockedUntil, stalled }
    },
    sent(pending) {
      sentWith = pending
    },
  }
}

/// Runs `fn` over `items` with at most `limit` calls open at once. `fn` must not throw.
export async function mapLimit(items, limit, fn) {
  const out = new Array(items.length)
  let next = 0
  const worker = async () => {
    while (next < items.length) {
      const i = next++
      out[i] = await fn(items[i], i)
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
  return out
}

const IDENT = /^[A-Za-z_$][\w$]{0,63}$/

/// A log-safe description of an error: its class name, the decoded contract error name (or 4-byte selector) if
/// the call reverted, and the fixed message of a KeeperError. Never a provider message, which can carry the RPC
/// URL, credentials or signed transaction data.
export function describeError(error) {
  const parts = [typeof error?.name === 'string' && IDENT.test(error.name) ? error.name : 'Error']
  const reverted = typeof error?.walk === 'function'
    ? error.walk(e => e?.name === 'ContractFunctionRevertedError')
    : null
  const name = reverted?.data?.errorName
  if (typeof name === 'string' && IDENT.test(name)) parts.push(name)
  else if (typeof reverted?.signature === 'string' && /^0x[0-9a-fA-F]{8}$/.test(reverted.signature)) {
    parts.push(reverted.signature)
  }
  if (error instanceof KeeperError) parts.push(error.message)
  return parts.join(' ')
}

/// Simulates `call`, estimates its gas and, with a wallet, sends it. Never waits for the receipt.
/// Outcomes: 'no progress', 'over gas cap', 'simulated', 'gas price too high', 'sent' (with `hash`).
export async function execute(client, wallet, account, call, { maxPrice, gasCap }) {
  if (!OPERATIONS.includes(call.functionName) || call.args?.length) throw new KeeperError('unexpected operation')
  const { request, result } = await client.simulateContract({ ...call, account })
  if (call.functionName === 'rebalance') {
    const [before, after] = result
    if (before === after) return { outcome: 'no progress' }
  }
  const gas = await client.estimateContractGas({ ...call, account }) * 12n / 10n
  if (gas > gasCap) return { outcome: 'over gas cap', gas }
  if (!wallet) return { outcome: 'simulated', gas }
  const gasPrice = await client.getGasPrice()
  if (gasPrice > maxPrice) return { outcome: 'gas price too high', gas }
  const hash = await wallet.writeContract({ ...request, gasPrice, gas })
  return { outcome: 'sent', hash, gas }
}

/// Transactions sent and not yet mined, one per target (a pool address, 'drip' or 'cycle').
export function txTracker(timeout) {
  const txs = new Map()
  return {
    busy: key => txs.has(key),
    add: (key, hash, now) => txs.set(key, { hash, sentAt: now, stuck: false }),
    size: () => txs.size,
    /// True while a transaction is past the timeout and still known to the node. Later transactions from the
    /// same wallet would only queue behind it, so new sends are held.
    stuck: () => [...txs.values()].some(t => t.stuck),
    /// Polls every receipt once, without waiting. Reports through `log` and `onError`.
    async poll(client, now, log, onError) {
      await Promise.all([...txs].map(async ([key, t]) => {
        try {
          const receipt = await client.getTransactionReceipt({ hash: t.hash })
          txs.delete(key)
          if (receipt.status === 'success') log.info('confirmed', key, t.hash, String(receipt.blockNumber))
          else log.error('reverted', key, t.hash, String(receipt.blockNumber))
          return
        } catch (error) {
          if (error?.name !== 'TransactionReceiptNotFoundError') return onError(key, error)
        }
        const age = now - t.sentAt
        if (age < timeout) return
        try {
          await client.getTransaction({ hash: t.hash })
          t.stuck = true
          log.warn('unconfirmed', key, t.hash, 'after', String(age), 's; new sends held')
        } catch (error) {
          if (error?.name !== 'TransactionNotFoundError') return onError(key, error)
          txs.delete(key)
          log.warn('dropped', key, t.hash, 'after', String(age), 's')
        }
      }))
    },
  }
}

/// The scan engine. `wallet` null means simulation. `clock` returns milliseconds (Date.now by default).
export function createKeeper({
  client, wallet, account, chainId, registry, lens, vault, poolAbi, role, maxPrice, gasCap, concurrency,
  txTimeout, log = console, clock = Date.now, onError = () => {},
}) {
  const plan = planner(role)
  const tracker = txTracker(txTimeout)
  const guard = dispatchGuard()
  const pools = [] // registry entries, append-only, so each index is read once
  const settled = new Set() // settlement is final: never read again
  const notes = new Map()
  let token = null
  let sending = Promise.resolve()

  const read = (c, functionName, ...args) => client.readContract({ ...c, functionName, args })
  const key = a => a.toLowerCase()
  const report = (id, error) => {
    log.error('keeper error', id, describeError(error))
    onError(id, error)
  }
  // Logs a condition when it appears or changes, not on every pass.
  const note = (id, message, level = 'info') => {
    if (notes.get(id) === message) return
    notes.set(id, message)
    if (message) log[level](message)
  }
  // Broadcasts one at a time, so nonces are taken in order. Only the broadcast is serialised, not the receipt.
  const serial = fn => {
    const run = sending.then(fn, fn)
    sending = run.catch(() => {})
    return run
  }
  const sender = wallet && { writeContract: request => serial(() => wallet.writeContract(request)) }

  async function submit(target, contract, functionName, now) {
    if (sender && tracker.stuck()) {
      note('held', 'sending held: an earlier transaction is unconfirmed', 'warn')
      return { outcome: 'held' }
    }
    const r = await execute(client, sender, account, { ...contract, functionName }, { maxPrice, gasCap })
    if (r.hash) tracker.add(target, r.hash, now)
    if (r.outcome === 'over gas cap') {
      log.warn('skip', functionName, contract.address, 'over gas cap', String(r.gas), '>', String(gasCap))
    } else {
      log.info(functionName, contract.address, r.outcome, ...(r.hash ? [r.hash] : []))
    }
    return r
  }

  async function extendRegistry() {
    const count = await read(registry, 'marketCount')
    const from = pools.length
    const indexes = []
    for (let i = BigInt(from); i < count; i++) indexes.push(i)
    const found = await mapLimit(indexes, concurrency, i => read(registry, 'poolAt', i).catch(error => {
      report('poolAt ' + i, error)
      return null
    }))
    // Keep the list contiguous: an unread index is retried on the next pass.
    for (const a of found) {
      if (!a) break
      pools.push(a)
    }
    return count
  }

  async function market(address, now, states) {
    const id = key(address)
    if (settled.has(id) || tracker.busy(id)) return
    try {
      const [view, closing] = await Promise.all([read(lens, 'marketView', address), read(registry, 'marketClosing', address)])
      if (view.settled) {
        settled.add(id)
        plan(id, false, now)
        return
      }
      states.set(id, { settled: false, staked: view.totalStaked })
      if (plan(id, eligible(view, closing), now)) {
        const r = await submit(id, { address, abi: poolAbi }, 'rebalance', now)
        if (r.outcome !== 'held') plan(id, false, now)
      } else if (!closing && (!view.price || (view.zone && !view.rebalanceable))) {
        log.warn('check price or route', address)
      }
    } catch (error) {
      report(address, error)
    }
  }

  // What the token's tax processor holds for this vault, or undefined if that cannot be read.
  async function taxPending() {
    try {
      token ??= await read(vault, 'token')
      const processor = await client.readContract({ address: token, abi: taxAbi, functionName: 'taxProcessor' })
      if (isAddressEqual(processor, zeroAddress)) return {}
      const [payee, pending] = await Promise.all(['marketAddress', 'marketQuoteBalance'].map(functionName =>
        client.readContract({ address: processor, abi: taxAbi, functionName })))
      if (!isAddressEqual(payee, vault.address)) {
        note('tax', 'tax processor pays another address; its balance is not counted', 'warn')
        return {}
      }
      note('tax', null)
      return { processor, pending }
    } catch (error) {
      note('tax', 'tax processor balance unreadable: ' + describeError(error), 'warn')
      return {}
    }
  }

  async function vaultTasks(now, states) {
    if (!isAddressEqual(await read(vault, 'registry'), registry.address)) throw new KeeperError('vault registry mismatch')
    const [info, unsplit, unbooked] = await Promise.all(['rewardInfo', 'unsplitBnb', 'unbookedBnb'].map(fn => read(vault, fn)))

    if (!tracker.busy('drip')) {
      try {
        const markets = info.markets.map(a => (settled.has(key(a)) ? { settled: true } : states.get(key(a)) ?? {}))
        const task = dripTask({ now, lastDrip: info.lastDrip, reserve: info.reserve, end: info.end, markets })
        note('drip', task.skip && 'skip drip: ' + task.skip)
        if (plan('drip', task.due, now)) {
          const r = await submit('drip', vault, 'drip', now)
          if (r.outcome !== 'held') plan('drip', false, now)
        }
      } catch (error) {
        report('drip', error)
      }
    }

    if (!tracker.busy('cycle')) {
      try {
        let task = cycleTask({ unsplit, unbooked })
        let tax = {}
        if (!task.due) {
          tax = await taxPending()
          task = cycleTask({ unsplit, unbooked, pending: tax.pending })
        }
        const { allowed, stalled } = guard.observe(now, tax.pending)
        if (stalled) log.warn('tax dispatch made no progress; retry in', String(DISPATCH_BACKOFF), 's')
        let due = task.due && (!task.dispatch || allowed)
        if (!task.dispatch) note('cycle', null)
        if (due && task.dispatch) {
          try {
            await client.simulateContract({ address: tax.processor, abi: taxAbi, functionName: 'dispatch', account })
            note('cycle', null)
          } catch (error) {
            note('cycle', 'skip cycle: tax dispatch would fail ' + describeError(error))
            due = false
          }
        }
        if (plan('cycle', due, now)) {
          const r = await submit('cycle', vault, 'cycle', now)
          if (r.outcome !== 'held') plan('cycle', false, now)
          if (r.hash && task.dispatch) guard.sent(tax.pending)
        }
      } catch (error) {
        report('cycle', error)
      }
    }
  }

  async function scan() {
    const started = clock()
    if (await client.getChainId() !== chainId) throw new KeeperError('chain mismatch')
    const block = await client.getBlock()
    const now = block.timestamp
    if (Math.abs(Number(now) - clock() / 1000) > 120) throw new KeeperError('stale RPC')
    await tracker.poll(client, now, log, report)
    if (!tracker.stuck()) note('held', null)
    const count = await extendRegistry()
    const states = new Map()
    await mapLimit(pools, concurrency, address => market(address, now, states))
    await vaultTasks(now, states)
    log.info('heartbeat', String(block.number), String(count), sender ? 'live' : 'simulation',
      'scanned', states.size, 'settled', settled.size, 'in-flight', tracker.size(), 'ms', clock() - started)
  }

  return { scan }
}
