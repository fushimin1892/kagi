'use strict';

const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { URL } = require('node:url');
const crypto = require('node:crypto');
const { randomInt } = crypto;
const zlib = require('node:zlib');

const U = require('./lib/util');
const { Store } = require('./lib/store');
const { Mailer } = require('./lib/mail');
const A = require('./lib/auth');
const { pruneSessions } = A;
const { defaultLimiter, EXPENSIVE_AUTH } = require('./lib/ratelimit');
const CF = require('./lib/config-file');
const pow = require('./lib/pow');
const F = require('./lib/files');
const { TrafficMeter, dailyReport, storageUsed, trafficWarningMail, storageWarningMail } = require('./lib/limits');

const ROOT = __dirname;

const HOME = require('./lib/home');
const CONFIG_FILE = process.env.KAGI_CONFIG
  ? path.resolve(process.env.KAGI_CONFIG)
  : HOME.CONFIG_FILE;
const DATA_DIR = process.env.KAGI_DATA_DIR
  ? path.resolve(process.env.KAGI_DATA_DIR)
  : HOME.DATA_DIR;
const PUBLIC_DIR = process.env.KAGI_PUBLIC_DIR ? path.resolve(process.env.KAGI_PUBLIC_DIR) : path.join(ROOT, 'public');

const config = Object.assign({
  port: 8787,
  host: '0.0.0.0',
  publicBaseUrl: '',
  // 動画データ（暗号化済み）だけを取りに行く速い入り口。例: https://videoplz.duckdns.org
  mediaBaseUrl: '',
  sessionDays: 30,
  shortSessionHours: 12,
  maxVideoBytes: 2 * 1024 * 1024 * 1024,
  maxUploadChunkBytes: 8 * 1024 * 1024,
  maxUserBytes: 0,
  maxTotalBytes: 0,
  monthlyTrafficBytes: 0,
  storageWarnBytes: 0,
  trafficWarnBytes: 0,
  dailyReport: true,
  dailyReportTime: '23:59',
  requireEmailVerification: true,
  registrationOpen: true,
  trustProxy: false,
  integrityRequired: true,
  rateLimit: {},
  // 作業量の証明の重さ（先頭の 0 のビット数）。18 で、スマホは 1 秒弱・ブラウザは 1〜3 秒ほど。0 で使わない
  powBits: 18,
  mail: { mode: 'dev' },
}, readConfig());

if (process.env.KAGI_PORT) config.port = Number(process.env.KAGI_PORT);

// 秘密の項目は暗号化して置いてある（lib/config-file.js）。鍵が無い・合わないときは起動しない
function readConfig() {
  try {
    return CF.readConfigFile(CONFIG_FILE);
  } catch (err) {
    if (err.code === 'ENOENT') return {};
    throw new Error(`設定ファイル（${CONFIG_FILE}）を読めないため起動を停止しました: ${err.message}`);
  }
}

fs.mkdirSync(DATA_DIR, { recursive: true });
fs.mkdirSync(path.join(DATA_DIR, 'videos'), { recursive: true });

const store = new Store(DATA_DIR);
if (!Store.exists(DATA_DIR) && fs.readdirSync(path.join(DATA_DIR, 'videos')).length > 0) {
  throw new Error('動画があるのにデータベースがありません。自動削除を避けるため起動を停止します。');
}
store.load();

// 利用者を特定できる情報を持たない。メールアドレスは戻せない印にし、時刻は最小限にする。
// 印に使う秘密はこのサーバーだけが持つ（初回に作って設定ファイルへ）
function saveConfigKeyOnDisk(key, value) {
  CF.updateConfigFile(CONFIG_FILE, (c) => { c[key] = value; });
}
// \u9375\u304C\u3042\u308B\u306E\u306B\u3001\u79D8\u5BC6\u306E\u9805\u76EE\u304C\u6697\u53F7\u5316\u3055\u308C\u3066\u3044\u306A\u3051\u308C\u3070\u3001\u3044\u307E\u6697\u53F7\u5316\u3057\u3066\u66F8\u304D\u76F4\u3059
if (store.key && CF.hasPlainSecrets(CONFIG_FILE)) {
  CF.updateConfigFile(CONFIG_FILE, () => {});
}
if (typeof config.emailPepper !== 'string' || Buffer.from(config.emailPepper, 'base64').length < 16) {
  config.emailPepper = require('node:crypto').randomBytes(32).toString('base64');
  saveConfigKeyOnDisk('emailPepper', config.emailPepper);
}
A.setEmailPepper(config.emailPepper);

// 以前の形（メールアドレス・時刻入り）で保存されたものを、印と日付だけの形に置き換える（一度だけ実行される）
(function forgetIdentifyingData() {
  let changed = 0;
  for (const u of Object.values(store.data.users)) {
    if (typeof u.emailLower === 'string' || typeof u.email === 'string') {
      const lower = U.normEmail(u.emailLower || u.email);
      if (!u.emailHash) u.emailHash = A.emailKey(lower);
      delete u.email;
      delete u.emailLower;
      changed++;
    }
    if (typeof u.createdAt === 'string' && u.createdAt.length > 10) { u.createdAt = u.createdAt.slice(0, 10); changed++; }
    if (typeof u.createdAt === 'number') { u.createdAt = new Date(u.createdAt).toISOString().slice(0, 10); changed++; }
    for (const k of ['verifiedAt', 'recoverySetAt']) if (k in u) { delete u[k]; changed++; }
    if (u.emailVerified && 'verifySentAt' in u) { delete u.verifySentAt; changed++; }
  }
  for (const s of Object.values(store.data.sessions)) {
    if (s && 'createdAt' in s) { delete s.createdAt; changed++; }
  }
  for (const s of Object.values(store.data.shares)) {
    if (s && 'lastViewedAt' in s) { delete s.lastViewedAt; changed++; }
  }
  if (changed) {
    store.touch();
    store.flushSync();
    console.log('[privacy] 利用者を特定できる情報を、戻せない形に置き換えました');
  }
})();
const mailer = new Mailer(config.mail, path.join(DATA_DIR, 'outbox'));
// Gmail の「送信済み」に、利用者へ送ったメールを残さない（起動の 1 分後と 6 時間ごとに片付ける）
mailer.startSentSweeper();

const routes = [];

function addRoute(method, pattern, handler) {
  const names = [];
  const regexSource = pattern
    .replace(/[.+*?^${}()|[\]\\]/g, '\\$&')
    .replace(/:([A-Za-z_][A-Za-z0-9_]*)/g, (_, name) => {
      names.push(name);
      return '([^/]+)';
    });
  routes.push({ method, regex: new RegExp(`^${regexSource}$`), names, handler });
}

const { IntegrityGuard } = require('./lib/integrity');
const { adminAddress } = require('./routes/support');
const integrity = new IntegrityGuard({ publicDir: PUBLIC_DIR, dataDir: DATA_DIR,
  required: config.integrityRequired !== false, onLock: notifyIntegrityLock });
const guard = integrity.state;

const app = {
  store,
  config,
  mailer,
  dataDir: DATA_DIR,
  configFile: CONFIG_FILE,
  home: path.dirname(CONFIG_FILE),
  get: (p, h) => addRoute('GET', p, h),
  post: (p, h) => addRoute('POST', p, h),
  put: (p, h) => addRoute('PUT', p, h),
  delete: (p, h) => addRoute('DELETE', p, h),
  baseUrl,
  renderTemplate,
  sendHtml,
  purgeUser,
  guard,
};

const traffic = new TrafficMeter(app, notifyTrafficWarning);
app.traffic = traffic;

function baseUrl(req) {
  if (config.publicBaseUrl) return String(config.publicBaseUrl).replace(/\/+$/, '');
  const forwardedProto = config.trustProxy ? String(req.headers['x-forwarded-proto'] || '').split(',')[0].trim() : '';
  const proto = forwardedProto === 'https' ? 'https' : (req.socket.encrypted ? 'https' : 'http');
  const forwardedHost = config.trustProxy ? req.headers['x-forwarded-host'] : '';
  const host = String(forwardedHost || req.headers.host || `localhost:${config.port}`).split(',')[0].trim();
  if (!/^(?:[a-z0-9.-]+|\[[a-f0-9:]+\])(?::[0-9]{1,5})?$/i.test(host)) {
    U.fail(400, 'bad_host', '接続先の形式が不正です');
  }
  return `${proto}://${host}`;
}

const templateCache = new Map();

function renderTemplate(name, vars) {
  let tpl = templateCache.get(name);
  if (tpl === undefined) {
    tpl = fs.readFileSync(path.join(PUBLIC_DIR, name), 'utf8')
      .replace(/\{\{>\s*([\w-]+\.(?:css|html))\s*\}\}/g, (m, part) => (
        fs.readFileSync(path.join(PUBLIC_DIR, 'partials', part), 'utf8').trimEnd()
      ));
    if (process.env.NODE_ENV === 'production') templateCache.set(name, tpl);
  }
  return tpl.replace(/\{\{(\w+)\}\}/g, (m, key) => (
    Object.prototype.hasOwnProperty.call(vars, key) ? String(vars[key]) : m
  ));
}

// 途中で止まった送信を片付けるまでの時間。iPhone は裏に回すと送信を止めるので、戻ってきて続きを送れるよう 24 時間待つ
const STALE_UPLOAD_MS = 24 * 60 * 60 * 1000;

function sweepStaleUploads(maxAgeMs = STALE_UPLOAD_MS) {
  const cutoff = Date.now() - maxAgeMs;
  let removed = 0;
  let bytes = 0;
  for (const [id, v] of Object.entries(store.data.videos)) {
    if (v.status !== 'uploading') continue;
    if ((v.updatedAt || v.createdAt || 0) > cutoff) continue;
    const file = F.videoPath(DATA_DIR, v.userId, v.id);
    bytes += F.sizeOf(file);
    F.removeFile(file);
    delete store.data.videos[id];
    removed += 1;
  }
  if (removed) {
    store.touch();
    console.log(`[cleanup] 途中で止まったアップロード ${removed} 件を削除しました (${Math.round(bytes / 1024 / 1024)}MB)`);
  }
  return removed + sweepOrphanFiles();
}

function sweepOrphanFiles() {
  const root = path.join(DATA_DIR, 'videos');
  let removed = 0;
  let bytes = 0;
  let users;
  try { users = fs.readdirSync(root, { withFileTypes: true }); } catch { return 0; }
  for (const u of users) {
    if (!u.isDirectory()) continue;
    const dir = path.join(root, u.name);
    let files;
    try { files = fs.readdirSync(dir); } catch { continue; }
    for (const name of files) {
      const id = name.replace(/\.bin$/, '');
      const v = store.data.videos[id];
      if (v && v.userId === u.name) continue;
      const file = path.join(dir, name);
      const size = F.sizeOf(file);
      if (F.removeFile(file)) { removed += 1; bytes += size; }
    }
    if (!store.data.users[u.name]) {
      try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
    }
  }
  if (removed) {
    console.log(`[cleanup] 持ち主のいない動画ファイル ${removed} 件を削除しました (${Math.round(bytes / 1024 / 1024)}MB)`);
  }
  return removed;
}

function purgeUser(userId) {
  for (const [k, s] of Object.entries(store.data.sessions)) if (s.userId === userId) delete store.data.sessions[k];
  for (const [k, r] of Object.entries(store.data.records)) if (r.userId === userId) delete store.data.records[k];
  for (const [k, s] of Object.entries(store.data.shares)) if (s.userId === userId) delete store.data.shares[k];
  for (const [k, v] of Object.entries(store.data.videos)) {
    if (v.userId !== userId) continue;
    F.removeFile(F.videoPath(DATA_DIR, userId, v.id));
    delete store.data.videos[k];
  }
  delete store.data.users[userId];
  try { fs.rmSync(path.join(DATA_DIR, 'videos', userId), { recursive: true, force: true }); } catch {}
  store.touch();
}

require('./routes/auth').register(app);
require('./routes/records').register(app);
require('./routes/videos').register(app);
require('./routes/share').register(app);
require('./routes/recovery').register(app);
require('./routes/support').register(app);
require('./routes/security').register(app);
require('./routes/admin').register(app);
require('./routes/relay').register(app);
require('./routes/net').register(app);

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  // OGP 画像（og-image.jpg）やアイコン（*.webp）を正しい種類で返す（種類が無いと SNS のプレビューに出ないことがある）
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.avif': 'image/avif',
  '.ico': 'image/x-icon',
  '.txt': 'text/plain; charset=utf-8',
  '.apk': 'application/vnd.android.package-archive',
  '.mjs': 'text/javascript; charset=utf-8',
  '.wasm': 'application/wasm',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
  '.woff2': 'font/woff2',
  '.bin': 'application/octet-stream',
  '.frag': 'application/octet-stream',
};

const ENCODINGS = [['br', '.br'], ['gzip', '.gz']];

// 圧縮して送る価値のある種類。前もって .br/.gz を作っていない小さなファイルは、その場で圧縮してメモリに持っておく
const COMPRESSIBLE = /^(?:text\/|application\/(?:json|javascript|manifest\+json)|image\/svg\+xml)/;
const COMPRESS_MIN_BYTES = 1024;
const COMPRESS_MAX_BYTES = 1024 * 1024;
const COMPRESS_CACHE_MAX = 64;
const compressCache = new Map();

function acceptedEncoding(req) {
  const accept = String(req.headers['accept-encoding'] || '');
  if (/\bbr\b/.test(accept)) return 'br';
  if (/\bgzip\b/.test(accept)) return 'gzip';
  return null;
}

function compressBuffer(buf, encoding) {
  return encoding === 'br'
    ? zlib.brotliCompressSync(buf, { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 5 } })
    : zlib.gzipSync(buf, { level: 6 });
}

// 動的に作る HTML（テンプレート）も圧縮して送る。暗号文や本文はここを通らない
function sendHtml(req, res, status, html, headers = {}) {
  let body = Buffer.from(html, 'utf8');
  const out = Object.assign({ 'content-type': 'text/html; charset=utf-8', vary: 'accept-encoding' }, headers);
  const encoding = body.length >= COMPRESS_MIN_BYTES ? acceptedEncoding(req) : null;
  if (encoding) {
    body = compressBuffer(body, encoding);
    out['content-encoding'] = encoding;
  }
  out['content-length'] = String(body.length);
  U.send(res, status, out, req.method === 'HEAD' ? null : body);
}

function compressedStatic(req, file, stat, type) {
  if (!COMPRESSIBLE.test(type) || stat.size < COMPRESS_MIN_BYTES || stat.size > COMPRESS_MAX_BYTES) return null;
  const encoding = acceptedEncoding(req);
  if (!encoding) return null;
  const key = `${file}|${stat.mtimeMs}|${stat.size}|${encoding}`;
  let buf = compressCache.get(key);
  if (!buf) {
    try { buf = compressBuffer(fs.readFileSync(file), encoding); } catch { return null; }
    if (compressCache.size >= COMPRESS_CACHE_MAX) compressCache.delete(compressCache.keys().next().value);
    compressCache.set(key, buf);
  }
  return { encoding, buf };
}

// 名前に版番号が入った配布物は中身が変わらないので長く持たせる。ほかは毎回（304 で）確かめる
function cacheControlFor(rel) {
  if (rel === 'app/release.json' || rel === 'share-sw.js' || rel === 'admin-sw.js') return 'no-store';
  if (rel.startsWith('app/')) return 'no-cache';
  if (/^vendor\/[^/]+-\d+\.\d+\.\d+[^/]*$/.test(rel)) return 'public, max-age=31536000, immutable';
  if (/\.(?:png|jpe?g|webp|avif|ico|svg)$/.test(rel)) return 'public, max-age=86400';
  return 'no-cache';
}

function pickEncoded(req, file, stat) {
  const accept = String(req.headers['accept-encoding'] || '');
  for (const [name, ext] of ENCODINGS) {
    if (!new RegExp(`\\b${name}\\b`).test(accept)) continue;
    try {
      const s = fs.statSync(file + ext);
      if (s.isFile() && s.mtimeMs >= stat.mtimeMs) return { encoding: name, file: file + ext, stat: s };
    } catch {}
  }
  return null;
}

function serveStatic(req, res, pathname) {
  const rel = pathname.replace(/^\/+/, '');
  if (!rel || rel.includes('..')) return false;
  if (/^(?:admin|index|share|verified|delete-account)\.html$|^partials\//.test(rel)) return false;
  const file = path.resolve(PUBLIC_DIR, rel);
  if (!file.startsWith(path.resolve(PUBLIC_DIR) + path.sep)) return false;
  if (/\.(?:br|gz|symbols|map)$/.test(rel) || path.basename(file).startsWith('.')) return false;
  let stat;
  try { stat = fs.statSync(file); } catch { return false; }
  if (!stat.isFile()) return false;

  const type = MIME[path.extname(file).toLowerCase()] || 'application/octet-stream';
  const encoded = pickEncoded(req, file, stat);
  const inline = encoded ? null : compressedStatic(req, file, stat, type);
  const encoding = encoded ? encoded.encoding : inline && inline.encoding;
  const body = encoded || { file, stat };
  const etag = `W/"${stat.size.toString(36)}-${Math.floor(stat.mtimeMs).toString(36)}${encoding ? `-${encoding}` : ''}"`;
  const headers = {
    'content-type': type,
    etag,
    'last-modified': stat.mtime.toUTCString(),
    vary: 'accept-encoding',
    'cache-control': cacheControlFor(rel),
  };
  if (encoding) headers['content-encoding'] = encoding;

  const inm = String(req.headers['if-none-match'] || '');
  if (inm && inm.split(',').some((t) => t.trim() === etag)) {
    res.writeHead(304, Object.assign({}, U.CORS_HEADERS, headers));
    res.end();
    return true;
  }

  if (inline) {
    headers['content-length'] = String(inline.buf.length);
    res.writeHead(200, Object.assign({}, U.CORS_HEADERS, headers));
    res.end(req.method === 'HEAD' ? undefined : inline.buf);
    return true;
  }

  headers['content-length'] = String(body.stat.size);
  res.writeHead(200, Object.assign({}, U.CORS_HEADERS, headers));
  if (req.method === 'HEAD') { res.end(); return true; }
  const stream = fs.createReadStream(body.file);
  stream.on('error', () => { try { res.destroy(); } catch {} });
  res.once('close', () => stream.destroy());
  stream.pipe(res);
  return true;
}

app.get('/', async (req, res) => {
  const html = renderTemplate('index.html', { BASE: U.escapeHtml(baseUrl(req)) });
  sendHtml(req, res, 200, html);
});

app.get('/app', async (req, res) => {
  if (!serveStatic(req, res, '/app/index.html')) {
    U.send(res, 404, { 'content-type': 'text/plain; charset=utf-8' },
      Buffer.from('ブラウザ版がまだ置かれていません。server\\tools\\build-web.ps1 を実行してください。', 'utf8'));
  }
});

const RETIRE_WORKER = [
  "self.addEventListener('install', function () { self.skipWaiting(); });",
  "self.addEventListener('activate', function (e) {",
  '  e.waitUntil(self.registration.unregister()',
  '    .then(function () { return self.clients.matchAll(); })',
  '    .then(function (cs) { cs.forEach(function (c) { c.navigate(c.url); }); }));',
  '});',
  '',
].join('\n');

app.get('/app/flutter_service_worker.js', async (req, res) => {
  U.send(res, 200, { 'content-type': 'text/javascript; charset=utf-8', 'cache-control': 'no-store' }, Buffer.from(RETIRE_WORKER, 'utf8'));
});

app.post('/api/client-log', async (req, res) => {
  const body = await U.readJson(req, 8192);
  const kind = ['error', 'unhandledrejection', 'boot', 'tamper', 'timeout'].includes(body.kind) ? body.kind : 'other';
  console.log(`[client] ${kind}`);
  U.json(res, 200, { ok: true });
});

// 通信量の偽装: アプリが開いている間、間をあけずに読み捨てのやり取りを混ぜる（本当の操作の時刻と量を埋もれさせる）。
// 中身は乱数で、保存も記録もしない。月の転送量にも数えない
app.post('/api/cover', async (req, res) => {
  await U.readBody(req, 64 * 1024);
  const body = crypto.randomBytes(512 + crypto.randomInt(0, 16 * 1024));
  /** @type {any} */ (res).kagiPadBytes = body.length;
  U.send(res, 200, {
    'content-type': 'application/octet-stream',
    'content-length': String(body.length),
    'cache-control': 'no-store',
  }, body);
});

// 作業量の証明の問題を出す（新規登録・シークレットチャットの受け箱づくり・削除の申請の前に解いてもらう）
app.get('/api/pow', async (req, res, { query }) => {
  const purpose = String(query.get('for') || '');
  // ログインはふだん問題を出さない（0 ビット）。混んでいるときだけ出す
  const bits = purpose === 'login' && !loginBusy() ? 0 : Number(config.powBits) || 0;
  U.json(res, 200, pow.issue(purpose, bits));
});

// ログイン前の重い計算の入り口が混んでいるか、サーバー全体の上限が埋まっているか
function loginBusy() {
  return limiter.busy('auth-expensive') || limiter.busy('all');
}

// 有効なログインの印を持っているか（ハッシュで引くだけで、重い計算はしない）
function hasLiveSession(req) {
  const m = /^Bearer\s+(\S+)$/i.exec(String(req.headers.authorization || '').trim());
  if (!m) return false;
  const s = store.data.sessions[U.sha256hex(m[1])];
  return !!s && s.expiresAt >= Date.now();
}

app.get('/favicon.ico', async (req, res) => {
  if (!serveStatic(req, res, '/app/favicon.png')) U.send(res, 204, {}, null);
});

app.get('/robots.txt', async (req, res) => {
  const body = [
    'User-agent: *',
    'Allow: /$',
    'Allow: /s/',
    'Allow: /og-image.jpg',
    'Allow: /brand-icon-',
    'Disallow: /',
    '',
    `Sitemap: ${baseUrl(req)}/sitemap.xml`,
    '',
  ].join('\n');
  U.send(res, 200, { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'public, max-age=86400' }, Buffer.from(body, 'utf8'));
});

app.get('/sitemap.xml', async (req, res) => {
  const top = U.escapeHtml(`${baseUrl(req)}/`);
  const body = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    `  <url><loc>${top}</loc><changefreq>monthly</changefreq><priority>1.0</priority></url>`,
    '</urlset>',
    '',
  ].join('\n');
  U.send(res, 200, { 'content-type': 'application/xml; charset=utf-8', 'cache-control': 'public, max-age=86400' }, Buffer.from(body, 'utf8'));
});

app.get('/api/health', async (req, res) => {
  U.json(res, 200, {
    ok: true,
    name: 'kagi-server',
    time: U.nowIso(),
    mailMode: config.mail.mode || 'dev',
    baseUrl: baseUrl(req),
  });
});

const limiter = defaultLimiter(config);

const ADMIN_PAGE_FILES = new Set([
  '/admin-page.js',
  '/admin-theme.js',
  '/admin-sw.js',
  '/motion.js',
  '/vendor/gsap-3.15.0.min.js',
  '/vendor/lenis-1.3.26.min.js',
]);

// アプリの起動ページに書いてあるスクリプト（<script> の中身）のハッシュ。CSP で、これだけを許す。
// アプリを作り直すとハッシュも変わるので、ファイルが変わったら計算し直す
let appHashCache = { mtime: -1, value: '' };
function appInlineScriptHashes() {
  const file = path.join(PUBLIC_DIR, 'app', 'index.html');
  let stat;
  try { stat = fs.statSync(file); } catch { return ''; }
  if (stat.mtimeMs === appHashCache.mtime) return appHashCache.value;
  const html = fs.readFileSync(file, 'utf8');
  const hashes = [];
  for (const m of html.matchAll(/<script(\s[^>]*)?>([\s\S]*?)<\/script>/gi)) {
    if (/\ssrc\s*=/i.test(m[1] || '') || !m[2]) continue;
    hashes.push(`'sha256-${require('node:crypto').createHash('sha256').update(m[2], 'utf8').digest('base64')}'`);
  }
  appHashCache = { mtime: stat.mtimeMs, value: hashes.join(' ') };
  return appHashCache.value;
}

// この Kagi の .onion の住所（install.sh が置く）。Tor ブラウザで https の住所を開いた人に、
// 「.onion で開き直せます」と自動で知らせる（Onion-Location）。無ければ何もしない
// 入れる手順の中で、この住所のファイルは Kagi を起動した後に置かれるので、起動時ではなく使うときに読む（1 分ごとに読み直す）
let onionCache = { at: 0, host: '' };
function onionHost() {
  if (onionCache.host && Date.now() - onionCache.at < 60 * 1000) return onionCache.host;
  let host = '';
  try {
    const h = fs.readFileSync(path.join(path.dirname(CONFIG_FILE), 'onion-host.txt'), 'utf8').trim();
    if (/^[a-z2-7]{56}\.onion$/.test(h)) host = h;
  } catch {}
  onionCache = { at: Date.now(), host };
  return host;
}

function setSecurityHeaders(res, pathname) {
  res.setHeader('x-content-type-options', 'nosniff');
  res.setHeader('referrer-policy', 'no-referrer');
  res.setHeader('x-frame-options', 'DENY');
  // interest-cohort は廃止された機能で、ブラウザのコンソールに警告が出るため外した
  res.setHeader('permissions-policy', 'camera=(), microphone=(), geolocation=()');
  // 別のサイトから window.opener 経由で触らせない
  res.setHeader('cross-origin-opener-policy', 'same-origin');
  const onion = onionHost();
  if (onion && /^\/(app\/?|admin|s\/.*)?$/.test(String(pathname))) {
    // pathname は復号済み。全角文字のままヘッダーに入れると例外になり、応答が返らなくなるので符号化し直す
    res.setHeader('onion-location', `http://${onion}${encodeURI(pathname)}`);
  }
  if (/^https:/i.test(String(config.publicBaseUrl || ''))) {
    // 2 年間、この住所（と下の住所）には https でしかつながせない。ブラウザに最初から組み込む一覧（preload）にも申し込める形
    res.setHeader('strict-transport-security', 'max-age=63072000; includeSubDomains; preload');
  }
  const isApp = pathname === '/app' || String(pathname).startsWith('/app/');
  // アプリはほかのサイトから切り離す（cross-origin isolation）。WebAssembly 版の描画が複数のスレッドで動けて速くなり、
  // SharedArrayBuffer の警告も出なくなる。アプリが読むものは全部このサーバーのものなので影響しない
  if (isApp) res.setHeader('cross-origin-embedder-policy', 'require-corp');
  res.setHeader('content-security-policy', [
    "default-src 'self'",
    // アプリ（Flutter）以外のページは、スクリプトを外部ファイルに分けたのでインラインを禁じる（XSS 対策）
    // アプリは、起動ページ（index.html）の中に書いたスクリプトだけを、中身のハッシュで許す（ほかのインラインや eval は禁止）
    isApp ? `script-src 'self' 'wasm-unsafe-eval' ${appInlineScriptHashes()}` : "script-src 'self'",
    "object-src 'none'",
    "style-src 'self' 'unsafe-inline'",
    isApp ? "img-src 'self' data: blob:" : "img-src 'self' data:",
    "media-src 'self' blob:",
    (isApp ? "connect-src 'self' blob:" : "connect-src 'self'") + (MEDIA_ORIGIN ? ` ${MEDIA_ORIGIN}` : ''),
    isApp ? "font-src 'self' data:" : "font-src 'self'",
    "worker-src 'self' blob:",
    "frame-ancestors 'none'",
    "base-uri 'self'",
    // アカウント削除の確認ページだけは、「削除する」のフォームを同じサーバーへ送る
    pathname === '/delete-account' ? "form-action 'self'" : "form-action 'none'",
  ].join('; '));
}

// 動画データ用の速い入り口（mediaBaseUrl）。CSP の connect-src に足す
function httpsOrigin(u) {
  try {
    const x = new URL(String(u || ''));
    return x.protocol === 'https:' ? x.origin : '';
  } catch {
    return '';
  }
}
const MEDIA_ORIGIN = httpsOrigin(config.mediaBaseUrl);
const MEDIA_PATH = /^\/api\/videos\/[A-Za-z0-9_-]{1,64}\/(data|chunk)$/;

// API の応答を 20〜80ms のランダムな分だけ遅らせ、処理時間の差から中身や利用者を推し量られにくくする。
// 動画データ（チャンク）は数が多く遅れが積み重なるので対象外
function jitter() {
  return new Promise((resolve) => setTimeout(resolve, randomInt(20, 81)));
}

const server = http.createServer(async (req, res) => {
  const started = Date.now();

  let url;
  let pathname;
  try {
    url = new URL(req.url, 'http://placeholder');
    pathname = decodeURIComponent(url.pathname).replace(/\/+$/, '') || '/';
  } catch {
    setSecurityHeaders(res, '/');
    return U.json(res, 400, { error: 'bad_url', message: 'URL が不正です' });
  }
  setSecurityHeaders(res, pathname);
  traffic.meter(res);
  // API の応答は大きさを段にそろえる（動画データは元から大きさがそろっているので除く）
  if (pathname.startsWith('/api/') && !MEDIA_PATH.test(pathname)) /** @type {any} */ (res).kagiPad = true;

  // 速い入り口（Caddy が X-Kagi-Media を付ける）では動画データの送受信しか受けない
  if (req.headers['x-kagi-media'] && !MEDIA_PATH.test(pathname)) {
    return U.json(res, 404, { error: 'not_found', message: '該当するエンドポイントがありません' });
  }

  if (req.method === 'OPTIONS') {
    U.send(res, 204, {}, null);
    if (req.headers['x-kagi-media']) logLine(req, res, pathname, started);
    return;
  }

  // 止めている間も、管理画面とその動作に要るファイルだけは出す（admin-page.js が無いと管理画面を操作できない）
  // 改ざんの見張りが止めたとき・管理者が緊急停止したときは、管理画面だけを出す
  if ((guard.locked || config.emergencyStop) && !/^\/(admin|api\/admin|admin-icons|admin-manifest\.json)(\/|$)/.test(pathname)
      && !ADMIN_PAGE_FILES.has(pathname) && !pathname.startsWith('/admin-fonts/')) {
    logLine(req, res, pathname, started);
    if (pathname.startsWith('/api/')) {
      return U.json(res, 503, { error: 'locked', message: '安全のため、サービスを止めています。管理者の対応をお待ちください。' });
    }
    return U.send(res, 503, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' },
      Buffer.from(LOCK_PAGE, 'utf8'));
  }

  try {
    // 回数の制限はサーバー全体で数える（接続元の IP アドレスは、メモリにも置かない）
    // 接続元を覚えないので、押し寄せた通信でサーバー全体の上限（all）が埋まることがある。
    // そのときも、ログイン中の人・作業量の証明を解いてログインする人・新規登録（いつも証明を求める）は止めない
    const expensive = req.method === 'POST' && EXPENSIVE_AUTH.test(pathname);
    const skipAll = expensive || pathname === '/api/pow' || pathname === '/api/auth/register' || hasLiveSession(req);
    limiter.check(pathname, { skipAll });
    if (expensive && loginBusy()) pow.require(req, 'login', Number(config.powBits) || 0);
    // 管理者の PIN は押したらすぐ結果を出したいので、遅らせない（照合の計算の時間は合っても違っても同じ）
    if (pathname.startsWith('/api/') && !MEDIA_PATH.test(pathname) && pathname !== '/api/admin/pin-login') await jitter();

    for (const route of routes) {
      if (route.method !== req.method && !(route.method === 'GET' && req.method === 'HEAD')) continue;
      const m = route.regex.exec(pathname);
      if (!m) continue;
      const params = {};
      route.names.forEach((name, i) => { params[name] = m[i + 1]; });
      await route.handler(req, res, { params, query: url.searchParams, url });
      logLine(req, res, pathname, started);
      return;
    }
    if (/.apk$/i.test(pathname)) traffic.requireOpen();
    if ((req.method === 'GET' || req.method === 'HEAD') && serveStatic(req, res, pathname)) {
      logLine(req, res, pathname, started);
      return;
    }
    U.json(res, 404, { error: 'not_found', message: '該当するエンドポイントがありません' });
  } catch (err) {
    if (err instanceof U.HttpError) {
      U.json(res, err.status, { error: err.code, message: err.message });
    } else {
      console.error(`[error] ${req.method} ${pathname}:`, err);
      U.json(res, 500, { error: 'internal', message: 'サーバー内部エラー' });
    }
    logLine(req, res, pathname, started);
  }
});

function logLine(req, res, pathname, started) {
  // Root 状態の通知内容は管理者メールだけに送り、アプリのアクセスログにイベントを残さない。
  if (pathname === '/api/security/device-warning') return;
  // 秘密のチャットの中継は、いつ誰が使ったか分からないよう記録しない
  if (pathname.startsWith('/api/relay/')) return;
  // 「いつ何をしたか」は残さない。サーバーの不具合（500 番台）だけ、原因を追えるよう書く
  if (res.statusCode < 500) return;
  const shown = pathname.replace(/\/(s|api\/s)\/[^/]+/, '/$1/***');
  // fast = 速い入り口（Caddy）を通った
  const via = req.headers['x-kagi-media'] ? ' fast' : '';
  console.log(`${new Date().toISOString().slice(11, 19)} ${req.method} ${shown} ${res.statusCode} ${Date.now() - started}ms${via}`);
}

// 待っている接続を閉じるまでの時間は、アプリ側（Dart の HttpClient は 15 秒まで使い回す）より長くする。
// サーバーが先に閉じると、アプリが閉じたばかりの接続を使ってしまい「接続できません」になることがある
server.keepAliveTimeout = 30000;
server.headersTimeout = 120000;
server.requestTimeout = 0;

server.listen(config.port, config.host, () => {
  console.log('');
  console.log('  Kagi サーバー起動');
  console.log('  ------------------------------------------');
  console.log(`  待受        : ${config.host}:${config.port}`);
  console.log(`  メール      : ${config.mail.mode === 'smtp' ? `SMTP 実送信 (${config.mail.smtp.host})` : '開発モード (data/outbox に保存)'}`);
  console.log(`  1件上限     : ${Math.floor(config.maxVideoBytes / 1024 / 1024)} MB`);
  console.log(`  1人上限     : ${config.maxUserBytes > 0 ? `${(config.maxUserBytes / 1024 / 1024 / 1024).toFixed(1)} GB` : '無制限'}`);
  console.log(`  全体の容量  : ${config.maxTotalBytes > 0 ? `${(config.maxTotalBytes / 1024 / 1024 / 1024).toFixed(1)} GB` : '無制限'}`);
  console.log(`  月の転送量  : ${config.monthlyTrafficBytes > 0 ? `${(config.monthlyTrafficBytes / 1024 / 1024 / 1024 / 1024).toFixed(1)} TB` : '無制限'}`);
  console.log(`  メール確認  : ${config.requireEmailVerification === false ? '不要' : '必須'}`);
  console.log(`  新規登録    : ${config.registrationOpen === false ? '停止中' : '受付中'}`);

  if (config.publicBaseUrl) {
    console.log(`  プロキシ    : ${config.trustProxy ? 'X-Forwarded-For を信頼' : '直接受け（trustProxy=false）'}`);
    console.log('  公開 URL    :');
    console.log(`  ${String(config.publicBaseUrl).replace(/\/+$/, '')}`);
    if (!/^https:/i.test(config.publicBaseUrl)) {
      console.log('');
      console.log('  ⚠ publicBaseUrl が https ではありません。');
      console.log('    配布ビルドのアプリは http に接続できず、共有ページの復号も動きません。');
    }
    if (!config.trustProxy) {
      console.log('');
      console.log('  ⚠ リバースプロキシの後ろに置くなら trustProxy を true にしてください。');
      console.log('    false のままだと、回数制限がプロキシの IP だけを見てしまいます。');
    }
  } else {
    console.log('  アクセス先  :');
    localAddresses().forEach((ip) => console.log(`  http://${ip}:${config.port}`));
    console.log('');
    console.log('  ↑ スマホのアプリには「http://<LANのIP>:' + config.port + '」を設定してください');
  }
  console.log('');
  if (!guard.locked) { pruneSessions(store); sweepStaleUploads(); }
});

function localAddresses() {
  const out = ['localhost'];
  let interfaces = {};
  try { interfaces = os.networkInterfaces(); } catch {}
  for (const list of Object.values(interfaces)) {
    for (const ni of list || []) {
      if (ni.family === 'IPv4' && !ni.internal) out.push(ni.address);
    }
  }
  return out;
}

// 削除は即時に完全消去するようになったので、以前の方式で残った墓標はすべて片付ける
function pruneTombstones() {
  let n = 0;
  for (const [id, r] of Object.entries(store.data.records)) {
    if (r.deleted) { delete store.data.records[id]; n++; }
  }
  if (n) store.touch();
  return n;
}
pruneTombstones();
for (const s of Object.values(store.data.sessions)) delete s.device;

const LOCK_PAGE = '<!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Kagi</title>'
  + '<style>body{margin:0;background:#0e1116;color:#e8ecf3;font:16px/1.7 -apple-system,"Hiragino Sans","Noto Sans JP",sans-serif;display:grid;place-items:center;min-height:100vh;padding:24px;box-sizing:border-box;text-align:center}</style></head>'
  + '<body><main><h1>ただいま利用を止めています</h1><p>安全のため、サービスを一時的に止めています。<br>管理者の対応が終わるまでお待ちください。</p></main></body></html>';

const GUARD_INTERVAL_MS = Number(process.env.KAGI_GUARD_INTERVAL_MS) || 60 * 1000;
function notifyIntegrityLock() {
    console.error(`[guard] 署名と違うファイルを見つけたため、サービスを止めました: ${guard.problems.join(', ')}`);
    mailer.send({
      to: adminAddress(config),
      subject: '【Kagi】改ざんを検知したため、サービスを止めました',
      text: [
        'Kagi サーバーのファイルが、署名した内容と違っていました。',
        '利用者を守るため、アプリの配信とログインを止めています（管理画面だけ使えます）。',
        '',
        '違っていたもの:',
        ...guard.problems.map((p) => `  - ${p}`),
        '',
        '心当たりが無ければ、サーバーの PC が不正に操作された可能性があります。',
        '正しいリリースへ戻した後、管理画面で「安全を再確認」してください。署名の正常化だけでは自動再開しません。',
      ].join('\n'),
    }).catch(() => {});
}
function notifyTrafficWarning(t, limit, warnAt) {
  console.log(`[traffic] 今月の転送量が知らせる値を超えました（${t.month}）`);
  mailer.send({ to: adminAddress(config), ...trafficWarningMail(t.month, t.bytes, limit, warnAt) }).catch(() => {});
}

function checkStorageWarning() {
  const warnAt = Number(config.storageWarnBytes) || 0;
  if (!warnAt) return;
  const used = storageUsed(store);
  const state = store.data.storageWarn || {};
  if (used < warnAt) {
    if (state.sent) { store.data.storageWarn = { sent: false }; store.touch(); }
    return;
  }
  if (state.sent) return;
  store.data.storageWarn = { sent: true, at: Date.now() };
  store.touch();
  console.log('[storage] 保存容量が知らせる値を超えました');
  mailer.send({ to: adminAddress(config), ...storageWarningMail(used, Number(config.maxTotalBytes) || 0, warnAt) }).catch(() => {});
}
app.onStorageChanged = checkStorageWarning;

let dailyReportSending = false;
async function maybeSendDailyReport(now = Date.now()) {
  if (config.dailyReport === false || dailyReportSending) return;
  const m = /^(\d{1,2}):(\d{2})$/.exec(String(config.dailyReportTime || '23:59'));
  if (!m) return;
  const jst = new Date(now + 9 * 60 * 60 * 1000);
  const date = jst.toISOString().slice(0, 10);
  const minute = jst.getUTCHours() * 60 + jst.getUTCMinutes();
  const at = Number(m[1]) * 60 + Number(m[2]);
  if (minute < at || minute > at + 4) return;
  const last = store.data.dailyReport && store.data.dailyReport.date;
  if (last === date) return;
  dailyReportSending = true;
  try {
    traffic.commit();
    const r = dailyReport(app, date);
    const result = await mailer.send({ to: adminAddress(config), subject: r.subject, text: r.text });
    if (result && result.ok === false) throw new Error(result.error || 'send failed');
    store.data.dailyReport = { date, sentAt: now };
    store.touch();
    console.log(`[report] ${date} の使用状況を管理者に送りました`);
  } catch (err) {
    console.error('[report] 使用状況のメールを送れませんでした:', err.message);
  } finally {
    dailyReportSending = false;
  }
}
const reportTimer = setInterval(() => { maybeSendDailyReport(); }, 20 * 1000);
if (reportTimer.unref) reportTimer.unref();
setTimeout(() => { maybeSendDailyReport(); }, 2000).unref();

const checkIntegrity = (options) => integrity.check(options);
checkIntegrity();
const guardTimer = setInterval(checkIntegrity, GUARD_INTERVAL_MS);
if (guardTimer.unref) guardTimer.unref();
app.checkIntegrity = checkIntegrity;

const pruneTimer = setInterval(() => {
  if (guard.locked) return;
  pruneSessions(store);
  sweepStaleUploads();
  pruneTombstones();
  traffic.commit();
  checkStorageWarning();
}, 5 * 60 * 1000);
if (pruneTimer.unref) pruneTimer.unref();

for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => {
    console.log('\n  保存して終了します…');
    traffic.commit();
    store.flushSync();
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 1500).unref();
  });
}

process.on('uncaughtException', (err) => {
  console.error('[fatal]', err);
  store.flushSync();
});

process.on('unhandledRejection', (err) => {
  console.error('[fatal] 処理されなかった Promise の失敗:', err);
});
