// ScreeBit auth routes — drop into the existing Render Express app (my-ai-proxy).
// Plain-http version (no Express). In server.js, after the X-App-Secret check:
//   if (req.url.startsWith('/auth/')) return require('./auth')(req, res);
// Needs:  npm install firebase-admin   (Node 18+ for built-in fetch)
// Env:    APP_SECRET, BREVO_API_KEY (existing)
//         FIREBASE_SERVICE_ACCOUNT  (NEW: full service-account JSON, Spark plan is fine)
//         BREVO_SENDER_EMAIL (optional, default neurowatchai03@gmail.com)
const crypto = require('crypto');
const { initializeApp, getApps, cert } = require('firebase-admin/app');
const { getAuth } = require('firebase-admin/auth');
const { getFirestore, FieldValue } = require('firebase-admin/firestore');

let db;
function init() {
  if (db) return;
  if (!getApps().length) {
    initializeApp({ credential: cert(JSON.parse(process.env.FIREBASE_SERVICE_ACCOUNT)) });
  }
  db = getFirestore();
}
const admin = { auth: () => getAuth() };

// Minimal router shim so the handlers below stay Express-style.
const routes = [];
const router = { post: (p, h) => routes.push([new RegExp('^' + p.replace(/:(\w+)/g, '(?<$1>[^/]+)') + '$'), h]) };

const OTP_TTL_MS = 10 * 60 * 1000;
const MAX_ATTEMPTS = 5;
const RESEND_COOLDOWN_MS = 60 * 1000;
const MAX_SENDS_PER_HOUR = 5;
const PURPOSES = ['register', 'migrate', 'reset'];

// OTPs live only in server memory, hashed — never in Firestore.
const otps = new Map(); // key -> {hash, exp, attempts, sends:[ts], lastSent}
const ipHits = new Map();

const hmac = (v) => crypto.createHmac('sha256', process.env.APP_SECRET).update(v).digest('hex');
const safeEq = (a, b) => {
  const x = Buffer.from(a), y = Buffer.from(b);
  return x.length === y.length && crypto.timingSafeEqual(x, y);
};
const normEmail = (e) => String(e || '').trim().toLowerCase();
const validEmail = (e) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e) && e.length <= 254;
const validPassword = (p) =>
  typeof p === 'string' && p.length >= 8 && p.length <= 128 &&
  /[A-Za-z]/.test(p) && /\d/.test(p) && /[^A-Za-z0-9]/.test(p);

setInterval(() => {
  const now = Date.now();
  for (const [k, v] of otps) if (v.exp < now && now - v.lastSent > 3600e3) otps.delete(k);
  ipHits.clear();
}, 10 * 60 * 1000).unref();

// App-secret check + coarse per-IP rate limit
function guard(req, res) {
  const secret = req.get('X-App-Secret') || '';
  if (!process.env.APP_SECRET || !safeEq(secret, process.env.APP_SECRET)) {
    res.status(401).json({ error: 'Unauthorized' }); return false;
  }
  const n = (ipHits.get(req.ip) || 0) + 1;
  ipHits.set(req.ip, n);
  if (n > 120) { res.status(429).json({ error: 'Too many requests' }); return false; }
  return true;
}

async function sendBrevo(email, otp, purpose) {
  const titles = { register: 'Verify your email', migrate: 'Verify your account', reset: 'Reset your password' };
  const r = await fetch('https://api.brevo.com/v3/smtp/email', {
    method: 'POST',
    headers: { 'api-key': process.env.BREVO_API_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      sender: { name: 'ScreeBit', email: process.env.BREVO_SENDER_EMAIL || 'neurowatchai03@gmail.com' },
      to: [{ email }],
      subject: `ScreeBit – ${titles[purpose]}`,
      htmlContent: `<div style="font-family:Arial,sans-serif;max-width:420px;margin:auto">
        <h2>${titles[purpose]}</h2><p>Your ScreeBit code is:</p>
        <p style="font-size:32px;font-weight:bold;letter-spacing:8px">${otp}</p>
        <p>It expires in 10 minutes. If you didn't request it, ignore this email.</p></div>`,
    }),
  });
  if (!r.ok) throw new Error('brevo ' + r.status);
}

async function issueOtp(purpose, email) {
  const key = `${purpose}:${email}`;
  const now = Date.now();
  const rec = otps.get(key) || { sends: [], lastSent: 0 };
  if (now - rec.lastSent < RESEND_COOLDOWN_MS)
    return { status: 429, error: `Wait ${Math.ceil((RESEND_COOLDOWN_MS - (now - rec.lastSent)) / 1000)}s before requesting another code`, retryAfter: Math.ceil((RESEND_COOLDOWN_MS - (now - rec.lastSent)) / 1000) };
  rec.sends = rec.sends.filter((t) => now - t < 3600e3);
  if (rec.sends.length >= MAX_SENDS_PER_HOUR) return { status: 429, error: 'Too many codes requested. Try again later.' };
  const otp = String(crypto.randomInt(100000, 1000000));
  await sendBrevo(email, otp, purpose);
  rec.hash = hmac(`${key}:${otp}`);
  rec.exp = now + OTP_TTL_MS;
  rec.attempts = 0;
  rec.lastSent = now;
  rec.sends.push(now);
  otps.set(key, rec);
  return { status: 200 };
}

function checkOtp(purpose, email, otp) {
  const key = `${purpose}:${email}`;
  const rec = otps.get(key);
  if (!rec || !rec.hash) return { error: 'No active code. Request a new one.' };
  if (Date.now() > rec.exp) { otps.delete(key); return { error: 'OTP expired. Request a new one.', code: 'expired' }; }
  if (rec.attempts >= MAX_ATTEMPTS) { otps.delete(key); return { error: 'Too many attempts. Request a new code.', code: 'locked' }; }
  rec.attempts++;
  if (!safeEq(rec.hash, hmac(`${key}:${String(otp)}`))) return { error: 'Invalid OTP. Please try again.', code: 'invalid' };
  otps.delete(key); // single use
  return { ok: true };
}

const authUser = (email) => admin.auth().getUserByEmail(email).catch((e) => (e.code === 'auth/user-not-found' ? null : Promise.reject(e)));
const userDoc = (email) => db.collection('users').doc(email);

// Tells the app which flow a login should use.
router.post('/status', async (req, res) => {
  try {
    const email = normEmail(req.body.email);
    if (!validEmail(email)) return res.status(400).json({ error: 'Invalid email' });
    const [u, d] = await Promise.all([authUser(email), userDoc(email).get()]);
    res.json({ authExists: !!u, profileExists: d.exists, needsMigration: !u && d.exists && d.data().verified === true });
  } catch (e) { console.error('status', e.code || e.message); res.status(500).json({ error: 'Server error' }); }
});

// start: purpose = register | migrate | reset  (path param)
router.post('/:purpose/start', async (req, res) => {
  try {
    const { purpose } = req.params;
    if (!PURPOSES.includes(purpose)) return res.status(404).json({ error: 'Not found' });
    const email = normEmail(req.body.email);
    if (!validEmail(email)) return res.status(400).json({ error: 'Invalid email' });
    const [u, d] = await Promise.all([authUser(email), userDoc(email).get()]);

    if (purpose === 'register') {
      if (!validPassword(req.body.password) || !String(req.body.name || '').trim())
        return res.status(400).json({ error: 'Invalid name or password' });
      if (u) return res.status(409).json({ error: 'An account with this email already exists' });
      if (d.exists && d.data().verified === true)
        return res.status(409).json({ error: 'An account with this email already exists. Log in to upgrade it.', code: 'needs_migration' });
    } else if (purpose === 'migrate') {
      if (u) return res.status(409).json({ error: 'Account already upgraded. Please log in.', code: 'already_migrated' });
      if (!d.exists) return res.status(404).json({ error: 'No account found for this email' });
    } else if (purpose === 'reset') {
      // Don't reveal whether the account exists
      if (!u && !d.exists) return res.json({ ok: true });
    }

    const r = await issueOtp(purpose, email);
    if (r.status !== 200) return res.status(r.status).json({ error: r.error, retryAfter: r.retryAfter });
    res.json({ ok: true, expiresInSeconds: OTP_TTL_MS / 1000, resendAfterSeconds: RESEND_COOLDOWN_MS / 1000 });
  } catch (e) { console.error('start', e.code || e.message); res.status(500).json({ error: 'Could not send email. Try again.' }); }
});

router.post('/:purpose/verify', async (req, res) => {
  try {
    const { purpose } = req.params;
    if (!PURPOSES.includes(purpose)) return res.status(404).json({ error: 'Not found' });
    const email = normEmail(req.body.email);
    const { otp, password } = req.body;
    if (!validEmail(email) || !/^\d{6}$/.test(String(otp || ''))) return res.status(400).json({ error: 'Invalid request' });
    if (!validPassword(password)) return res.status(400).json({ error: 'Password must be 8+ characters with letters, numbers & special characters' });

    const c = checkOtp(purpose, email, otp);
    if (!c.ok) return res.status(400).json({ error: c.error, code: c.code });

    const u = await authUser(email);
    const ref = userDoc(email);
    const FV = FieldValue;

    if (purpose === 'register') {
      const name = String(req.body.name || '').trim().slice(0, 100);
      if (!name || u) return res.status(400).json({ error: 'Invalid request' });
      const existing = await ref.get();
      if (existing.exists && existing.data().verified === true) return res.status(409).json({ error: 'Account exists' });
      await admin.auth().createUser({ email, password, displayName: name, emailVerified: true });
      await ref.set({ name, email, verified: true, migrated: true, registeredAt: new Date().toISOString() }, { merge: true });
    } else if (purpose === 'migrate') {
      const d = await ref.get();
      if (u || !d.exists) return res.status(400).json({ error: 'Invalid request' });
      await admin.auth().createUser({ email, password, displayName: d.data().name || email, emailVerified: true });
      // Keep all profile/report data; only drop legacy secrets.
      await ref.update({ verified: true, migrated: true, migratedAt: new Date().toISOString(),
        password: FV.delete(), otp: FV.delete(), otpCreatedAt: FV.delete() });
    } else { // reset
      if (!u) return res.status(400).json({ error: 'Invalid request' });
      await admin.auth().updateUser(u.uid, { password, emailVerified: true });
      await admin.auth().revokeRefreshTokens(u.uid);
    }
    res.json({ ok: true });
  } catch (e) { console.error('verify', e.code || e.message); res.status(500).json({ error: 'Server error' }); }
});

// Share-invite email. Caller must be signed in (Firebase ID token); sender identity comes from the token.
const inviteHits = new Map();
router.post('/invite', async (req, res) => {
  try {
    const m = /^Bearer (.+)$/.exec(req.get('Authorization') || '');
    if (!m) return res.status(401).json({ error: 'Unauthorized' });
    const tok = await admin.auth().verifyIdToken(m[1]).catch(() => null);
    if (!tok || !tok.email) return res.status(401).json({ error: 'Unauthorized' });
    const to = normEmail(req.body.toEmail);
    if (!validEmail(to)) return res.status(400).json({ error: 'Invalid email' });
    const now = Date.now();
    const hits = (inviteHits.get(tok.uid) || []).filter((t) => now - t < 3600e3);
    if (hits.length >= 20) return res.status(429).json({ error: 'Too many invites' });
    hits.push(now); inviteHits.set(tok.uid, hits);
    const esc = (v) => String(v).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const sharer = esc(String(req.body.sharerName || tok.email).slice(0, 80));
    const r = await fetch('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': process.env.BREVO_API_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        sender: { name: 'ScreeBit', email: process.env.BREVO_SENDER_EMAIL || 'neurowatchai03@gmail.com' },
        to: [{ email: to }],
        subject: `${sharer} shared their ScreeBit report with you`,
        htmlContent: `<div style="font-family:Arial,sans-serif;max-width:480px;margin:auto"><h2>${sharer} invited you to ScreeBit</h2>
          <p>${sharer} (${esc(tok.email)}) wants to share their screen-time report with you. Install ScreeBit and sign up with <b>${esc(to)}</b> to view it.</p></div>`,
      }),
    });
    if (!r.ok) throw new Error('brevo ' + r.status);
    res.json({ ok: true });
  } catch (e) { console.error('invite', e.message); res.status(500).json({ error: 'Could not send invite' }); }
});

// Entry point used by server.js
module.exports = (nodeReq, nodeRes) => {
  let code = 200;
  const res = {
    status(c) { code = c; return res; },
    json(o) { nodeRes.writeHead(code, { 'Content-Type': 'application/json' }); nodeRes.end(JSON.stringify(o)); },
  };
  let raw = '';
  let tooBig = false;
  nodeReq.on('data', (c) => { raw += c; if (raw.length > 10240) { tooBig = true; nodeReq.destroy(); } });
  nodeReq.on('end', async () => {
    if (tooBig) return;
    try {
      try { init(); } catch (e) { console.error('firebase init failed:', e.message); return res.status(500).json({ error: 'Server not configured' }); }
      const path = nodeReq.url.split('?')[0].replace(/^\/auth/, '');
      const req = {
        ip: String(nodeReq.headers['x-forwarded-for'] || nodeReq.socket.remoteAddress || '').split(',')[0].trim(),
        get: (h) => nodeReq.headers[h.toLowerCase()],
        params: {},
        body: {},
      };
      if (nodeReq.method !== 'POST') return res.status(404).json({ error: 'Not found' });
      if (!guard(req, res)) return;
      try { req.body = raw ? JSON.parse(raw) : {}; } catch { return res.status(400).json({ error: 'Bad JSON' }); }
      for (const [re, h] of routes) {
        const m = re.exec(path);
        if (m) { req.params = m.groups || {}; return await h(req, res); }
      }
      res.status(404).json({ error: 'Not found' });
    } catch (e) { console.error('auth', e.message); res.status(500).json({ error: 'Server error' }); }
  });
};
