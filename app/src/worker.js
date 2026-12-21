import os from 'node:os';
import { client } from './metrics.js';
import { db, redis, init, STREAM, GROUP } from './store.js';

const me = os.hostname();
const CLAIM_AFTER_MS = 10_000;
let running = true;
process.on('SIGTERM', () => { running = false; });

const saved = new client.Histogram({
  name: 'order_save_delay_seconds',
  help: 'Time from accepting an order to saving it',
  buckets: [0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.5, 1, 2, 5, 10, 20, 30, 60, 120],
});
const recovered = new client.Counter({
  name: 'orders_recovered_total',
  help: 'Orders taken over from a worker that stopped responding',
});

// Safe to run twice for the same order: the second insert changes nothing.
async function save(id) {
  const c = await db.connect();
  try {
    await c.query('BEGIN');
    const added = await c.query(
      `INSERT INTO orders (id, status) VALUES ($1, 'confirmed') ON CONFLICT DO NOTHING`, [id]);
    if (added.rowCount) {
      const taken = await c.query('UPDATE product SET stock = stock - 1 WHERE id = 1 AND stock > 0');
      if (!taken.rowCount) await c.query(`UPDATE orders SET status = 'rejected' WHERE id = $1`, [id]);
    }
    await c.query('COMMIT');
    c.release();
  } catch (e) {
    c.release(e); // Drop the connection, which also rolls back.
    throw e;
  }
}

async function nextBatch() {
  // First pick up orders that a crashed worker read but never finished.
  const stale = await redis.xAutoClaim(STREAM, GROUP, me, CLAIM_AFTER_MS, '0-0', { COUNT: 10 });
  recovered.inc(stale.messages.length);
  if (stale.messages.length) return stale.messages;
  const fresh = await redis.xReadGroup(GROUP, me, { key: STREAM, id: '>' }, { COUNT: 10, BLOCK: 2000 });
  return fresh?.[0].messages ?? [];
}

await init();
console.log('worker', me, 'ready');
// Any error ends the process. The restart is clean because unfinished orders stay in the stream.
while (running) {
  for (const { id: entry, message } of await nextBatch()) {
    await save(message.id);
    await redis.multi().xAck(STREAM, GROUP, entry).xDel(STREAM, entry).exec();
    saved.observe((Date.now() - Number(entry.split('-')[0])) / 1000); // Entry IDs start with a timestamp.
  }
}
process.exit(0);
