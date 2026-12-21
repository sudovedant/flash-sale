import { setTimeout as sleep } from 'node:timers/promises';
import pg from 'pg';
import { createClient } from 'redis';

export const STOCK = 'sale:stock';
export const ACCEPTED = 'sale:accepted';
export const STREAM = 'sale:orders';
export const GROUP = 'workers';

// Small pool: at full scale all pods together must fit the database connection limit.
export const db = new pg.Pool({ connectionString: process.env.DATABASE_URL, max: 3 });
db.on('error', (e) => console.error('postgres:', e.message));

// Fail fast while Redis is down instead of queueing commands in memory.
export const redis = createClient({ url: process.env.REDIS_URL, disableOfflineQueue: true });
redis.on('error', (e) => console.error('redis:', e.message));

export async function init() {
  const total = Number(process.env.SALE_STOCK ?? 100);
  // PostgreSQL may still be starting. Waiting is faster than crashing into restart delays.
  for (let left = 30; ; left--) {
    try {
      await db.query('SELECT 1');
      break;
    } catch (e) {
      if (!left) throw e;
      await sleep(1000);
    }
  }
  const c = await db.connect();
  try {
    await c.query('BEGIN');
    // Several pods can start together; only one may create the schema at a time.
    await c.query('SELECT pg_advisory_xact_lock(1)');
    await c.query(`CREATE TABLE IF NOT EXISTS product (
      id int PRIMARY KEY, total int NOT NULL, stock int NOT NULL CHECK (stock >= 0))`);
    await c.query(`CREATE TABLE IF NOT EXISTS orders (
      id uuid PRIMARY KEY, status text NOT NULL, created_at timestamptz NOT NULL DEFAULT now())`);
    await c.query('INSERT INTO product VALUES (1, $1, $1) ON CONFLICT DO NOTHING', [total]);
    await c.query('COMMIT');
  } finally {
    c.release();
  }

  await redis.connect();
  const { rows } = await db.query('SELECT stock FROM product WHERE id = 1');
  await redis.set(STOCK, String(rows[0].stock), { NX: true });
  await redis.xGroupCreate(STREAM, GROUP, '0', { MKSTREAM: true }).catch((e) => {
    if (!e.message.includes('BUSYGROUP')) throw e;
  });
}
