import { setTimeout as wait } from 'node:timers/promises'

// Retries a provider call with exponential backoff. The final error is rethrown unchanged for the caller to name.
export async function withRetry(fn, { attempts = 4, baseMs = 250, sleep = wait } = {}) {
  let last
  for (let i = 0; i < attempts; i++) {
    try { return await fn() } catch (error) {
      last = error
      if (i + 1 < attempts) await sleep(baseMs * 2 ** i)
    }
  }
  throw last
}

// Runs `fn` over `items` with at most `limit` calls in flight; results keep the input order.
export async function mapLimit(items, limit, fn) {
  const out = new Array(items.length)
  let next = 0
  const worker = async () => { while (next < items.length) { const i = next++; out[i] = await fn(items[i], i) } }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
  return out
}

// Provider exceptions can carry the RPC URL (with an API key), request bodies or signed transactions. Only a decoded
// contract error name or a plain error class name is ever printed: never a message.
export function safeErrorName(error) {
  const ok = s => typeof s === 'string' && /^[A-Za-z][A-Za-z0-9_]{0,63}$/.test(s)
  for (let e = error, depth = 0; e && depth < 8; e = e.cause, depth++) {
    if (ok(e.data?.errorName)) return e.data.errorName
  }
  return ok(error?.name) ? error.name : 'Error'
}

export const lower = a => a.toLowerCase()
