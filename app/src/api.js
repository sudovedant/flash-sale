import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { db, redis, init, STOCK, ACCEPTED, STREAM } from './store.js';

const page = await readFile(new URL('../public/index.html', import.meta.url));

// Runs atomically in Redis: a retry succeeds without taking a second item.
const RESERVE = `
  if redis.call('SISMEMBER', KEYS[2], ARGV[1]) == 1 then return 1 end
  if tonumber(redis.call('GET', KEYS[1]) or '0') <= 0 then return 0 end
  redis.call('DECR', KEYS[1])
  redis.call('SADD', KEYS[2], ARGV[1])
  redis.call('XADD', KEYS[3], '*', 'id', ARGV[1])
  return 1`;

async function placeOrder(id) {
  const ok = await redis.eval(RESERVE, { keys: [STOCK, ACCEPTED, STREAM], arguments: [id] });
  return ok ? [202, { id, status: 'pending' }] : [409, { id, status: 'sold_out' }];
}

async function getOrder(id) {
  const { rows } = await db.query('SELECT id, status FROM orders WHERE id = $1', [id]);
  if (rows[0]) return [200, rows[0]];
  if (await redis.sIsMember(ACCEPTED, id)) return [200, { id, status: 'pending' }];
  return [404, { error: 'order not found' }];
}

async function stats() {
  const { rows } = await db.query(`SELECT total, stock,
    (SELECT count(*)::int FROM orders WHERE status = 'confirmed') AS confirmed,
    (SELECT count(*)::int FROM orders WHERE status = 'rejected') AS rejected
    FROM product WHERE id = 1`);
  const [available, queued] = await Promise.all([redis.get(STOCK), redis.xLen(STREAM)]);
  return [200, { ...rows[0], available: Number(available), queued }];
}

async function route(method, path) {
  const id = path.match(/^\/api\/orders\/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$/)?.[1];
  if (id && method === 'PUT') return placeOrder(id);
  if (id && method === 'GET') return getOrder(id);
  if (method === 'GET' && path === '/api/stats') return stats();
  if (method === 'GET' && path === '/healthz') return [200, { ok: true }];
  if (method === 'GET' && path === '/readyz') return [200, { redis: await redis.ping() }];
  return [404, { error: 'not found' }];
}

let draining = false;
const server = http.createServer(async (req, res) => {
  if (draining) res.setHeader('connection', 'close');
  const path = req.url.split('?')[0];
  if (req.method === 'GET' && path === '/') {
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }).end(page);
    return;
  }
  let status, body;
  try {
    [status, body] = await route(req.method, path);
  } catch (e) {
    console.error(req.method, path, e.message);
    [status, body] = [503, { error: 'temporarily unavailable' }];
  }
  res.writeHead(status, { 'content-type': 'application/json' }).end(JSON.stringify(body));
});

await init();
server.listen(8080, () => console.log('api listening on 8080'));
// On shutdown, first ask clients to reconnect elsewhere, then stop. Closing at once would
// cut off requests already on their way over open connections.
process.on('SIGTERM', () => {
  draining = true;
  setTimeout(() => server.close(() => process.exit(0)), 5000);
});
