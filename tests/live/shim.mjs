// Server giả lập tối thiểu API Supabase (auth / rest rpc / storage signed URL) trên Postgres local.
// Chỉ dùng để test. Chạy: node tests/local/shim.mjs <assetsDir>
import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import pg from 'pg';

const PORT = 54321;
const SECRET = 'local-test-secret';
const ASSETS = path.resolve(process.argv[2] || 'exam-content/assets');
const pool = new pg.Pool({ host: '/tmp', port: 54329, user: 'postgres', database: 'bach', max: 20 });

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
function sign(payload) {
  const h = b64({ alg: 'HS256', typ: 'JWT' });
  const p = b64(payload);
  const s = crypto.createHmac('sha256', SECRET).update(`${h}.${p}`).digest('base64url');
  return `${h}.${p}.${s}`;
}
function verify(tok) {
  try {
    const [h, p, s] = tok.split('.');
    const ok = crypto.createHmac('sha256', SECRET).update(`${h}.${p}`).digest('base64url') === s;
    if (!ok) return null;
    const pl = JSON.parse(Buffer.from(p, 'base64url'));
    if (pl.exp && pl.exp * 1000 < Date.now()) return null;
    return pl;
  } catch { return null; }
}
export const ANON_KEY = sign({ role: 'anon', iss: 'local', exp: 4102444800 });

const refreshTokens = new Map();
function sessionFor(u) {
  const exp = Math.floor(Date.now() / 1000) + 3600;
  const user = {
    id: u.id, aud: 'authenticated', role: 'authenticated', email: u.email || '', is_anonymous: !!u.is_anonymous,
    app_metadata: { provider: u.is_anonymous ? 'anonymous' : 'email' }, user_metadata: {}, created_at: u.created_at,
  };
  const access_token = sign({ sub: u.id, role: 'authenticated', aud: 'authenticated', exp, email: u.email || '', is_anonymous: !!u.is_anonymous });
  const refresh_token = crypto.randomBytes(16).toString('hex');
  refreshTokens.set(refresh_token, u.id);
  return { access_token, token_type: 'bearer', expires_in: 3600, expires_at: exp, refresh_token, user };
}

const send = (res, code, body) => {
  res.writeHead(code, { 'content-type': 'application/json' });
  res.end(body === undefined ? '' : JSON.stringify(body));
};
const readBody = (req) => new Promise((r) => { let d = ''; req.on('data', (c) => (d += c)); req.on('end', () => { try { r(d ? JSON.parse(d) : {}); } catch { r({}); } }); });
function claimsOf(req) {
  const tok = (req.headers.authorization || '').replace(/^Bearer /, '');
  return verify(tok) || { role: 'anon' };
}

async function asRole(claims, fn) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    await c.query(`set local role ${claims.role === 'authenticated' ? 'authenticated' : 'anon'}`);
    await c.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
    const r = await fn(c);
    await c.query('commit');
    return r;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally { c.release(); }
}

// Mô phỏng mất mạng: POST /__offline {on:true}
let offline = false;

const server = http.createServer(async (req, res) => {
  res.setHeader('access-control-allow-origin', '*');
  res.setHeader('access-control-allow-headers', '*');
  res.setHeader('access-control-allow-methods', 'GET,POST,PATCH,DELETE,OPTIONS');
  if (req.method === 'OPTIONS') return send(res, 204);
  const url = new URL(req.url, `http://localhost:${PORT}`);
  const p = url.pathname;
  try {
    if (p === '/__offline') { const b = await readBody(req); offline = !!b.on; return send(res, 200, { offline }); }
    if (offline && !p.startsWith('/storage/v1/object/sign/')) { req.socket.destroy(); return; }

    // ---------- AUTH
    if (p === '/auth/v1/signup' && req.method === 'POST') {
      const b = await readBody(req);
      if (b.email) return send(res, 400, { msg: 'signup disabled' });
      const { rows } = await pool.query('insert into auth.users (is_anonymous) values (true) returning *');
      return send(res, 200, sessionFor(rows[0]));
    }
    if (p === '/auth/v1/token' && req.method === 'POST') {
      const b = await readBody(req);
      const gt = url.searchParams.get('grant_type');
      if (gt === 'password') {
        const { rows } = await pool.query('select * from auth.users where email = $1 and password = $2', [b.email, b.password]);
        if (!rows[0]) return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials', msg: 'Invalid login credentials', code: 'invalid_credentials' });
        return send(res, 200, sessionFor(rows[0]));
      }
      if (gt === 'refresh_token') {
        const uid = refreshTokens.get(b.refresh_token);
        if (!uid) return send(res, 400, { error: 'invalid_grant', msg: 'Invalid Refresh Token' });
        const { rows } = await pool.query('select * from auth.users where id = $1', [uid]);
        return send(res, 200, sessionFor(rows[0]));
      }
    }
    if (p === '/auth/v1/user') {
      const c = claimsOf(req);
      if (!c.sub) return send(res, 401, { msg: 'no user' });
      const { rows } = await pool.query('select * from auth.users where id = $1', [c.sub]);
      return send(res, 200, sessionFor(rows[0]).user);
    }
    if (p === '/auth/v1/logout') return send(res, 204);

    // ---------- RPC
    const m = p.match(/^\/rest\/v1\/rpc\/([a-z_]+)$/);
    if (m && req.method === 'POST') {
      const fn = m[1];
      const body = await readBody(req);
      const keys = Object.keys(body);
      const args = keys.map((k, i) => `"${k}" => $${i + 1}`).join(', ');
      const vals = keys.map((k) => (body[k] === null ? null : typeof body[k] === 'object' ? JSON.stringify(body[k]) : String(body[k])));
      try {
        const r = await asRole(claimsOf(req), (c) => c.query(`select public."${fn}"(${args}) as r`, vals));
        return send(res, 200, r.rows[0].r);
      } catch (e) {
        return send(res, 400, { code: e.code, details: null, hint: null, message: e.message });
      }
    }
    // ---------- REST select (admin export đọc exam_blocks, answer_keys)
    const t = p.match(/^\/rest\/v1\/([a-z_]+)$/);
    if (t && req.method === 'GET') {
      const table = t[1];
      const sel = (url.searchParams.get('select') || '*').split(',').map((x) => `"${x.trim()}"`).join(',');
      const where = [];
      const vals = [];
      for (const [k, v] of url.searchParams) {
        if (['select', 'order'].includes(k)) continue;
        const mm = v.match(/^eq\.(.*)$/);
        if (mm) { vals.push(mm[1]); where.push(`"${k}"::text = $${vals.length}`); }
      }
      const order = url.searchParams.get('order');
      const sql = `select ${sel === '"*"' ? '*' : sel} from public."${table}" ${where.length ? 'where ' + where.join(' and ') : ''} ${order ? `order by "${order.split('.')[0]}"` : ''}`;
      try {
        const r = await asRole(claimsOf(req), (c) => c.query(sql, vals));
        return send(res, 200, r.rows);
      } catch (e) { return send(res, 400, { message: e.message }); }
    }

    // ---------- STORAGE
    const sm = p.match(/^\/storage\/v1\/object\/sign\/([^/]+)$/);
    if (sm && req.method === 'POST') {
      const bucket = sm[1];
      const b = await readBody(req);
      const claims = claimsOf(req);
      const out = [];
      for (const pth of b.paths || []) {
        const r = await asRole(claims, (c) => c.query('select 1 from storage.objects where bucket_id = $1 and name = $2', [bucket, pth]));
        if (r.rowCount) {
          const token = sign({ url: `${bucket}/${pth}`, exp: Math.floor(Date.now() / 1000) + (b.expiresIn || 60) });
          out.push({ error: null, path: pth, signedURL: `/object/sign/${bucket}/${pth}?token=${token}` });
        } else out.push({ error: 'Object not found', path: pth, signedURL: null });
      }
      return send(res, 200, out);
    }
    const gm = p.match(/^\/storage\/v1\/object\/sign\/([^/]+)\/(.+)$/);
    if (gm && req.method === 'GET') {
      const tok = verify(url.searchParams.get('token') || '');
      if (!tok || tok.url !== `${gm[1]}/${decodeURIComponent(gm[2])}`) return send(res, 400, { error: 'invalid signature' });
      const f = path.join(ASSETS, decodeURIComponent(gm[2]));
      if (!f.startsWith(ASSETS) || !fs.existsSync(f)) return send(res, 404, {});
      res.writeHead(200, { 'content-type': f.endsWith('.webp') ? 'image/webp' : 'image/png' });
      return fs.createReadStream(f).pipe(res);
    }
    send(res, 404, { msg: 'not found ' + p });
  } catch (e) {
    console.error(e);
    send(res, 500, { message: e.message });
  }
});
server.listen(PORT, () => console.log('shim on', PORT, '\nANON_KEY=' + ANON_KEY));
