// shop-app: products API on MariaDB (via ProxySQL read/write split) with Redis cache-aside
const express = require('express');
const mysql = require('mysql2/promise');
const { createClient } = require('redis');

const PORT = parseInt(process.env.PORT || '3000', 10);
const CACHE_TTL = parseInt(process.env.CACHE_TTL || '30', 10); // seconds

// All DB traffic goes to ProxySQL (6033): SELECTs -> replicas (hg 20), writes -> primary (hg 10)
const db = mysql.createPool({
  host: process.env.DB_HOST || '127.0.0.1',
  port: parseInt(process.env.DB_PORT || '6033', 10),
  user: process.env.DB_USER || 'app',
  password: process.env.DB_PASSWORD,
  database: process.env.DB_NAME || 'shop',
  connectionLimit: 5,
});

const redis = createClient({ url: process.env.REDIS_URL || 'redis://127.0.0.1:6379' });
redis.on('error', (err) => console.error('redis error:', err.message));

const app = express();
app.use(express.json());

// Cache-aside: try Redis first, on miss load from DB and store with TTL
async function cached(key, loader) {
  const hit = await redis.get(key);
  if (hit) {
    await redis.incr('stats:hits');
    return { source: 'cache', ...JSON.parse(hit) };
  }
  await redis.incr('stats:misses');
  const data = await loader();
  if (data) await redis.set(key, JSON.stringify(data), { EX: CACHE_TTL });
  return data ? { source: 'db', ...data } : null;
}

app.get('/products', async (req, res, next) => {
  try {
    const t0 = Date.now();
    const result = await cached('products:all', async () => {
      const [rows] = await db.query(
        'SELECT id, name, price, @@hostname AS served_by FROM products ORDER BY id'
      );
      return {
        served_by: rows.length ? rows[0].served_by : null,
        products: rows.map(({ served_by, ...p }) => p),
      };
    });
    res.json({ ...result, ms: Date.now() - t0 });
  } catch (err) { next(err); }
});

app.get('/products/:id', async (req, res, next) => {
  try {
    const t0 = Date.now();
    const id = parseInt(req.params.id, 10);
    const result = await cached(`product:${id}`, async () => {
      const [rows] = await db.query(
        'SELECT id, name, price, @@hostname AS served_by FROM products WHERE id = ?', [id]
      );
      if (!rows.length) return null;
      const { served_by, ...product } = rows[0];
      return { served_by, product };
    });
    if (!result) return res.status(404).json({ error: 'not found' });
    res.json({ ...result, ms: Date.now() - t0 });
  } catch (err) { next(err); }
});

// Writes go to the primary through ProxySQL, then the affected cache keys are invalidated
app.post('/products', async (req, res, next) => {
  try {
    const { name, price } = req.body || {};
    if (!name || price === undefined) return res.status(400).json({ error: 'name and price required' });
    const [r] = await db.query('INSERT INTO products (name, price) VALUES (?, ?)', [name, price]);
    await redis.del('products:all');
    res.status(201).json({ id: r.insertId, name, price, cache: 'products:all invalidated' });
  } catch (err) { next(err); }
});

app.put('/products/:id', async (req, res, next) => {
  try {
    const id = parseInt(req.params.id, 10);
    const { price } = req.body || {};
    if (price === undefined) return res.status(400).json({ error: 'price required' });
    const [r] = await db.query('UPDATE products SET price = ? WHERE id = ?', [price, id]);
    if (!r.affectedRows) return res.status(404).json({ error: 'not found' });
    await redis.del(['products:all', `product:${id}`]);
    res.json({ id, price, cache: `products:all and product:${id} invalidated` });
  } catch (err) { next(err); }
});

app.get('/stats', async (req, res, next) => {
  try {
    const [hits, misses] = (await redis.mGet(['stats:hits', 'stats:misses'])).map((v) => parseInt(v || '0', 10));
    const total = hits + misses;
    res.json({ hits, misses, hit_ratio: total ? +(hits / total).toFixed(3) : 0, cache_ttl_s: CACHE_TTL });
  } catch (err) { next(err); }
});

// Clears cached products and the counters (for demos)
app.delete('/cache', async (req, res, next) => {
  try {
    const keys = await redis.keys('product*');
    if (keys.length) await redis.del(keys);
    await redis.del(['stats:hits', 'stats:misses']);
    res.json({ cleared: keys.length + 2 });
  } catch (err) { next(err); }
});

app.get('/health', async (req, res) => {
  const status = { db: 'down', redis: 'down' };
  try { await db.query('SELECT 1'); status.db = 'ok'; } catch (e) { status.db_error = e.message; }
  try { await redis.ping(); status.redis = 'ok'; } catch (e) { status.redis_error = e.message; }
  res.status(status.db === 'ok' && status.redis === 'ok' ? 200 : 503).json(status);
});

app.use((err, req, res, next) => {
  console.error(err);
  res.status(500).json({ error: err.message });
});

(async () => {
  await redis.connect();
  app.listen(PORT, '0.0.0.0', () => console.log(`shop-app listening on :${PORT}`));
})();
