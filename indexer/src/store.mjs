// Durable state of the indexer in one SQLite file (Node's built-in `node:sqlite`, no native dependency).
// Every chunk of blocks is written in one transaction together with the cursor, so a crash resumes cleanly.
import { DatabaseSync } from 'node:sqlite'

// Event arguments hold bigints; JSON keeps them as {"$n":"<decimal>"} so they round-trip exactly.
export const encode = value => JSON.stringify(value, (_, v) => typeof v === 'bigint' ? { $n: v.toString() } : v)
export const decode = text => JSON.parse(text, (_, v) => v && typeof v === 'object' && typeof v.$n === 'string' ? BigInt(v.$n) : v)

const SCHEMA = `
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS blocks (number INTEGER PRIMARY KEY, hash TEXT NOT NULL, ts INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS logs (
  chain_id INTEGER NOT NULL, block_hash TEXT NOT NULL, log_index INTEGER NOT NULL,
  block_number INTEGER NOT NULL, ts INTEGER NOT NULL, tx_hash TEXT, address TEXT NOT NULL,
  kind TEXT NOT NULL, args TEXT NOT NULL, price TEXT,
  PRIMARY KEY (chain_id, block_hash, log_index));
CREATE INDEX IF NOT EXISTS logs_by_block ON logs (block_number, log_index);
CREATE TABLE IF NOT EXISTS samples (
  pool TEXT NOT NULL, block_number INTEGER NOT NULL, ts INTEGER NOT NULL, kind TEXT NOT NULL,
  nav TEXT NOT NULL, value TEXT NOT NULL, price TEXT NOT NULL,
  PRIMARY KEY (pool, block_number));
CREATE TABLE IF NOT EXISTS gaps (
  pool TEXT NOT NULL, block_number INTEGER NOT NULL, ts INTEGER NOT NULL, reason TEXT NOT NULL,
  PRIMARY KEY (pool, block_number));
CREATE TABLE IF NOT EXISTS pool_meta (pool TEXT PRIMARY KEY, reserve_scale TEXT NOT NULL);
`

export function openStore(path = ':memory:') {
  const db = new DatabaseSync(path)
  db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL;')
  db.exec(SCHEMA)
  const q = {
    getMeta: db.prepare('SELECT value FROM meta WHERE key = ?'),
    setMeta: db.prepare('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value'),
    getBlock: db.prepare('SELECT number, hash, ts FROM blocks WHERE number = ?'),
    putBlock: db.prepare('INSERT INTO blocks (number, hash, ts) VALUES (?, ?, ?) ON CONFLICT(number) DO UPDATE SET hash = excluded.hash, ts = excluded.ts'),
    blocksDesc: db.prepare('SELECT number, hash FROM blocks WHERE number <= ? AND number >= ? ORDER BY number DESC'),
    putLog: db.prepare(`INSERT OR IGNORE INTO logs (chain_id, block_hash, log_index, block_number, ts, tx_hash, address, kind, args, price)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`),
    allLogs: db.prepare('SELECT block_number, log_index, ts, tx_hash, address, kind, args, price FROM logs ORDER BY block_number, log_index'),
    putSample: db.prepare(`INSERT INTO samples (pool, block_number, ts, kind, nav, value, price) VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(pool, block_number) DO NOTHING`),
    allSamples: db.prepare('SELECT pool, block_number, ts, kind, nav, value, price FROM samples ORDER BY pool, ts, block_number'),
    putGap: db.prepare('INSERT OR IGNORE INTO gaps (pool, block_number, ts, reason) VALUES (?, ?, ?, ?)'),
    gapCount: db.prepare('SELECT pool, COUNT(*) AS n FROM gaps GROUP BY pool'),
    getScale: db.prepare('SELECT reserve_scale FROM pool_meta WHERE pool = ?'),
    putScale: db.prepare('INSERT OR IGNORE INTO pool_meta (pool, reserve_scale) VALUES (?, ?)'),
  }
  const store = {
    db,
    meta(key) { return q.getMeta.get(key)?.value },
    setMeta(key, value) { q.setMeta.run(key, String(value)) },
    cursor() { const v = store.meta('cursor'); return v === undefined ? undefined : BigInt(v) },
    block(number) {
      const row = q.getBlock.get(Number(number))
      return row && { number: BigInt(row.number), hash: row.hash, ts: BigInt(row.ts) }
    },
    putBlock(b) { q.putBlock.run(Number(b.number), b.hash, Number(b.ts)) },
    // Stored headers from `top` down to `bottom`, newest first (for finding the common ancestor after a reorg).
    blocksDesc(top, bottom) { return q.blocksDesc.all(Number(top), Number(bottom)).map(r => ({ number: BigInt(r.number), hash: r.hash })) },
    putLog(chainId, log) {
      return q.putLog.run(chainId, log.blockHash, log.logIndex, Number(log.blockNumber), Number(log.ts), log.txHash ?? null,
        log.address, log.kind, encode(log.args), log.price === undefined || log.price === null ? null : log.price.toString()).changes
    },
    logs() {
      return q.allLogs.all().map(r => ({ block: BigInt(r.block_number), index: r.log_index, ts: BigInt(r.ts), txHash: r.tx_hash,
        address: r.address, kind: r.kind, args: decode(r.args), price: r.price === null ? null : BigInt(r.price) }))
    },
    putSample(s) { q.putSample.run(s.pool, Number(s.block), Number(s.ts), s.kind, s.nav.toString(), s.value.toString(), s.price.toString()) },
    samples() {
      return q.allSamples.all().map(r => ({ pool: r.pool, block: BigInt(r.block_number), ts: BigInt(r.ts), kind: r.kind,
        nav: BigInt(r.nav), value: BigInt(r.value), price: BigInt(r.price) }))
    },
    putGap(g) { q.putGap.run(g.pool, Number(g.block), Number(g.ts), g.reason) },
    gapCounts() { return Object.fromEntries(q.gapCount.all().map(r => [r.pool, r.n])) },
    reserveScale(pool) { const r = q.getScale.get(pool); return r && BigInt(r.reserve_scale) },
    putReserveScale(pool, scale) { q.putScale.run(pool, scale.toString()) },
    reserveScales() { return Object.fromEntries(db.prepare('SELECT pool, reserve_scale FROM pool_meta').all().map(r => [r.pool, BigInt(r.reserve_scale)])) },
    // Atomic unit of work: everything a chunk writes, including the cursor, commits or rolls back together.
    transaction(fn) {
      db.exec('BEGIN IMMEDIATE')
      try { const r = fn(); db.exec('COMMIT'); return r } catch (e) { db.exec('ROLLBACK'); throw e }
    },
    // Forgets everything above `number` (a reorg). Headers at or below it stay.
    rollbackTo(number) {
      const n = Number(number)
      store.transaction(() => {
        for (const t of ['logs', 'samples', 'gaps']) db.prepare(`DELETE FROM ${t} WHERE block_number > ?`).run(n)
        db.prepare('DELETE FROM blocks WHERE number > ?').run(n)
        store.setMeta('cursor', n)
      })
    },
    close() { db.close() },
  }
  return store
}
