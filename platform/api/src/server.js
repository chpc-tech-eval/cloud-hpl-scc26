import express from 'express';
import cookieParser from 'cookie-parser';
import bcrypt from 'bcryptjs';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const pool = new pg.Pool({ connectionString: process.env.DATABASE_URL });
const startedAt = Date.now();
let requests = 0;

const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
const wrap = (fn) => (req, res, next) => fn(req, res, next).catch(next);

async function initDb() {
  await pool.query(`
    CREATE TABLE IF NOT EXISTS teams (
      id SERIAL PRIMARY KEY,
      name TEXT NOT NULL,
      project_slug TEXT UNIQUE NOT NULL
    );
    CREATE TABLE IF NOT EXISTS users (
      id SERIAL PRIMARY KEY,
      username TEXT UNIQUE NOT NULL,
      display_name TEXT NOT NULL,
      password_hash TEXT NOT NULL,
      team_id INT REFERENCES teams(id),
      created_at TIMESTAMPTZ DEFAULT now()
    );
    ALTER TABLE users ADD COLUMN IF NOT EXISTS principal_uuid UUID NOT NULL DEFAULT gen_random_uuid();
    CREATE TABLE IF NOT EXISTS sessions (
      token_hash TEXT PRIMARY KEY,
      user_id INT REFERENCES users(id) ON DELETE CASCADE,
      expires_at TIMESTAMPTZ NOT NULL
    );`);
  await pool.query(
    `INSERT INTO teams (name, project_slug) VALUES ($1, $2)
     ON CONFLICT (project_slug) DO UPDATE SET name = EXCLUDED.name`,
    [process.env.TEAM_NAME || 'My Team', process.env.TEAM_SLUG || 'my-team']
  );
}

const app = express();
app.set('trust proxy', 1); // behind Traefik
app.use(express.json({ limit: '10kb' }));
app.use(cookieParser());
app.use((req, res, next) => { requests++; next(); });

// ---- health / telemetry (no auth, no secrets) ----
app.get('/health', (req, res) => res.json({ status: 'ok' }));
app.get('/ready', wrap(async (req, res) => {
  await pool.query('SELECT 1');
  res.json({ status: 'ready' });
}));
app.get('/metrics', (req, res) => {
  res.type('text/plain').send(
    `# TYPE student_platform_requests_total counter\nstudent_platform_requests_total ${requests}\n` +
    `# TYPE student_platform_uptime_seconds gauge\nstudent_platform_uptime_seconds ${Math.floor((Date.now() - startedAt) / 1000)}\n`
  );
});

// ---- auth ----
async function currentUser(req) {
  const t = req.cookies.sid;
  if (!t) return null;
  const { rows } = await pool.query(
    `SELECT u.id, u.username, u.display_name, u.principal_uuid, t.name AS team_name, t.project_slug
       FROM sessions s JOIN users u ON u.id = s.user_id
       LEFT JOIN teams t ON t.id = u.team_id
      WHERE s.token_hash = $1 AND s.expires_at > now()`, [sha(t)]);
  return rows[0] || null;
}
const requireAuth = wrap(async (req, res, next) => {
  const u = await currentUser(req);
  if (!u) return res.status(401).json({ error: 'not authenticated' });
  req.user = u; next();
});

app.post('/api/register', wrap(async (req, res) => {
  const { username, displayName, password, code } = req.body || {};
  if (!process.env.REGISTRATION_CODE || code !== process.env.REGISTRATION_CODE)
    return res.status(403).json({ error: 'invalid registration code' });
  if (!/^[a-zA-Z0-9_.@-]{3,64}$/.test(username || '') || !displayName || (password || '').length < 12)
    return res.status(400).json({ error: 'username 3-64 chars, display name required, password >= 12 chars' });
  const hash = await bcrypt.hash(password, 12);
  try {
    const { rows } = await pool.query(
      `INSERT INTO users (username, display_name, password_hash, team_id)
       VALUES ($1, $2, $3, (SELECT id FROM teams WHERE project_slug = $4))
       RETURNING id`,
      [username, displayName, hash, process.env.TEAM_SLUG || 'my-team']);
    res.status(201).json({ id: rows[0].id });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'username taken' });
    throw e;
  }
}));

app.post('/api/login', wrap(async (req, res) => {
  const { username, password } = req.body || {};
  const { rows } = await pool.query('SELECT id, password_hash FROM users WHERE username = $1', [username || '']);
  const ok = rows[0] && await bcrypt.compare(password || '', rows[0].password_hash);
  if (!ok) return res.status(401).json({ error: 'invalid credentials' });
  const token = crypto.randomBytes(32).toString('hex');
  await pool.query(
    `INSERT INTO sessions (token_hash, user_id, expires_at) VALUES ($1, $2, now() + interval '8 hours')`,
    [sha(token), rows[0].id]);
  res.cookie('sid', token, { httpOnly: true, secure: true, sameSite: 'lax', maxAge: 8 * 3600 * 1000, path: '/' });
  res.json({ ok: true });
}));

app.post('/api/logout', wrap(async (req, res) => {
  if (req.cookies.sid) await pool.query('DELETE FROM sessions WHERE token_hash = $1', [sha(req.cookies.sid)]);
  res.clearCookie('sid', { path: '/' });
  res.json({ ok: true });
}));

app.get('/api/me', requireAuth, (req, res) => {
  const { principal_uuid, ...pub } = req.user;
  res.json({ ...pub, acp_admin: isAcpAdmin(req.user) });
});

// Safe status view: no cluster credentials, only what the backend itself knows.
app.get('/api/status', requireAuth, wrap(async (req, res) => {
  const t0 = Date.now();
  const { rows } = await pool.query('SELECT count(*)::int AS users FROM users');
  res.json({
    backend: 'ok',
    database: 'ok',
    db_latency_ms: Date.now() - t0,
    registered_users: rows[0].users,
    uptime_seconds: Math.floor((Date.now() - startedAt) / 1000),
    agent_control_plane: acpEnabled() ? 'configured' : 'not configured',
    image_revision: process.env.GIT_SHA || 'unknown',
    server_time_utc: new Date().toISOString()
  });
}));


// ---- Agent Control Plane (Week 4) -------------------------------------------
// The browser never talks to ACP and never sees the signing key. This backend
// checks the session + role, then signs a 60-second EdDSA assertion per request.
const ACP_URL = (process.env.ACP_URL || '').replace(/\/$/, '');
const ACP_TENANT = process.env.ACP_TENANT || '';
const ACP_ADMINS = new Set((process.env.ACP_ADMIN_USERNAMES || '').split(',').map(x => x.trim()).filter(Boolean));
let acpKey = null;
try {
  if (process.env.ACP_SIGNING_KEY_FILE)
    acpKey = crypto.createPrivateKey(fs.readFileSync(process.env.ACP_SIGNING_KEY_FILE));
} catch (e) { console.error('ACP signing key unavailable:', e.message); }
const acpEnabled = () => Boolean(ACP_URL && ACP_TENANT && acpKey);
function isAcpAdmin(user) { return Boolean(user && ACP_ADMINS.has(user.username)); }

const b64url = (b) => Buffer.from(b).toString('base64url');
function acpAssertion(user) {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url(JSON.stringify({ alg: 'EdDSA', typ: 'JWT' }));
  const claims = b64url(JSON.stringify({
    iss: 'quantum-platform', aud: 'agent-control-plane',
    sub: 'urn:quantum-platform:user:' + user.principal_uuid,
    tenant: ACP_TENANT, scope: 'admin:diagnostics',
    iat: now, nbf: now, exp: now + 60, jti: crypto.randomUUID(),
  }));
  const sig = crypto.sign(null, Buffer.from(header + '.' + claims), acpKey);
  return header + '.' + claims + '.' + b64url(sig);
}
async function acpCall(user, method, pathname, extraHeaders = {}, body) {
  const r = await fetch(ACP_URL + pathname, {
    method,
    headers: { Authorization: 'Bearer ' + acpAssertion(user), Accept: 'application/json',
               ...(body ? { 'Content-Type': 'application/json' } : {}), ...extraHeaders },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(10000),
  });
  const data = await r.json().catch(() => ({}));
  return { status: r.status, data };
}
const requireAcpAdmin = (req, res, next) => {
  if (!acpEnabled()) return res.status(503).json({ error: 'agent control plane not configured' });
  if (!isAcpAdmin(req.user)) return res.status(403).json({ error: 'not authorised for diagnostics' });
  next();
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const acpFail = (res, e) => {
  console.error('ACP call failed:', e.name, e.message);
  res.status(502).json({ error: 'agent control plane unreachable' });
};

app.post('/api/acp/diagnostics', requireAuth, requireAcpAdmin, wrap(async (req, res) => {
  // Browser supplies an idempotency key so a double click cannot queue two runs.
  const key = UUID_RE.test(req.get('Idempotency-Key') || '') ? req.get('Idempotency-Key') : crypto.randomUUID();
  try {
    const r = await acpCall(req.user, 'POST', '/v1/admin/tasks', { 'Idempotency-Key': key },
                            { diagnostic: 'quantum-platform-pod-readiness' });
    res.status(r.status).json(r.data);
  } catch (e) { acpFail(res, e); }
}));
app.get('/api/acp/tasks', requireAuth, requireAcpAdmin, wrap(async (req, res) => {
  try { const r = await acpCall(req.user, 'GET', '/v1/admin/tasks'); res.status(r.status).json(r.data); }
  catch (e) { acpFail(res, e); }
}));
app.get('/api/acp/tasks/:id', requireAuth, requireAcpAdmin, wrap(async (req, res) => {
  if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid task id' });
  try { const r = await acpCall(req.user, 'GET', '/v1/admin/tasks/' + req.params.id); res.status(r.status).json(r.data); }
  catch (e) { acpFail(res, e); }
}));

// ---- static Astro frontend ----
app.use(express.static(path.join(__dirname, '..', 'public')));

app.use((err, req, res, next) => {
  console.error(err);
  res.status(500).json({ error: 'internal error' });
});

// retry DB connection at start so the pod survives Postgres starting later
for (let i = 0; i < 30; i++) {
  try { await initDb(); break; }
  catch (e) { console.error('DB not ready, retrying...', e.message); await new Promise(r => setTimeout(r, 2000)); }
}
app.listen(8080, () => console.log('listening on 8080'));