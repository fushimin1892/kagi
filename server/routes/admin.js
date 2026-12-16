'use strict';

const crypto = require('node:crypto');
const CF = require('../lib/config-file');
const U = require('../lib/util');
const A = require('../lib/auth');
const F = require('../lib/files');
const L = require('../lib/limits');
const W = require('../lib/webauthn');
const { shareVideoIds } = require('./share');

const LOCAL_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);

const ADMIN_SESSION_MS = 12 * 60 * 60 * 1000;
const MAX_ADMIN_FAILURES = 5;
const ADMIN_LOCK_MS = 15 * 60 * 1000;
const ADMIN_PASSWORD_MIN = 12;

const ADMIN_PIN_RE = /^[0-9]{4,8}$/;
// 新しく決める PIN は 6〜8 桁（4 桁は総当たりに弱い）。前に決めた 4〜5 桁の PIN でも入れる
const ADMIN_PIN_SET_RE = /^[0-9]{6,8}$/;
const MAX_PIN_FAILURES = 5;
const PASSKEY_TICKET_MS = 3 * 60 * 1000;
const MAX_PASSKEYS = 10;
const RECOVERY_CODE_COUNT = 10;
// 回復コードの文字（読みまちがえやすい 0/O・1/I/L は使わない）。1 文字 5 ビット × 10 文字 = 50 ビット
const RECOVERY_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

function newRecoveryCode() {
  let out = '';
  for (const b of crypto.randomBytes(32)) {
    if (b >= 248) continue; // 248 = 31 × 8（偏りを出さない）
    out += RECOVERY_ALPHABET[b % 31];
    if (out.length === 10) break;
  }
  return out.length === 10 ? `${out.slice(0, 5)}-${out.slice(5)}` : newRecoveryCode();
}
const normalizeRecoveryCode = (s) => String(s || '').toUpperCase().replace(/[^A-Z0-9]/g, '');

// 共有リンクは、管理画面ではリンクそのもの（URL の一部）ではなく、戻せない印で扱う
const shareMark = (token) => U.sha256hex(`kagi-admin-share|${token}`).slice(0, 16);

function isLocalRequest(req) {
  const remote = String((req.socket && req.socket.remoteAddress) || '');
  const loopback = remote === '127.0.0.1' || remote === '::1' || remote === '::ffff:127.0.0.1';
  const host = String(req.headers.host || '').replace(/:\d+$/, '').toLowerCase();
  const forwarded = req.headers['x-forwarded-for'] || req.headers['x-forwarded-host'] || req.headers.forwarded;
  return loopback && LOCAL_HOSTS.has(host) && !forwarded;
}

function ensureAdminToken(app) {
  if (typeof app.config.adminToken === 'string' && app.config.adminToken.length >= 32) {
    return app.config.adminToken;
  }
  const token = crypto.randomBytes(24).toString('base64url');
  app.config.adminToken = token;
  try {
    CF.updateConfigFile(app.configFile, (c) => { c.adminToken = token; });
  } catch (err) {
    console.error('[admin] 管理用トークンを config.json に保存できませんでした:', err.message);
  }
  return token;
}

// 秘密の項目は暗号化して書く（lib/config-file.js）
function saveConfigKey(app, key, value) {
  CF.updateConfigFile(app.configFile, (c) => { c[key] = value; });
  app.config[key] = value;
}

function saveConfigKeys(app, values) {
  CF.updateConfigFile(app.configFile, (c) => { Object.assign(c, values); });
  Object.assign(app.config, values);
}

const MEMO_TAG_ITERATIONS = 200000;

// 合言葉の強さ（総当たりにかかる手間をビットで見積もる）。64 ビット以上 = 1 秒に 1 兆回試しても数か月以上
function memoPhraseBits(phrase) {
  const chars = [...phrase];
  let size = 0;
  if (/[a-z]/.test(phrase)) size += 26;
  if (/[A-Z]/.test(phrase)) size += 26;
  if (/[0-9]/.test(phrase)) size += 10;
  if (/[!-/:-@[-`{-~]/.test(phrase)) size += 32;
  if (/[\u3040-\u30ff]/.test(phrase)) size += 90;
  if (/[\u4e00-\u9fff]/.test(phrase)) size += 2000;
  if (/[^\x00-\x7e\u3040-\u30ff\u4e00-\u9fff]/.test(phrase)) size += 100;
  return chars.length * Math.log2(Math.max(size, 2));
}

function memoPhraseProblem(phrase) {
  const chars = [...phrase];
  if (chars.length < 12) return '合言葉は 12 文字以上にしてください（「ランダムに作る」がおすすめです）';
  if (chars.length > 100) return '合言葉は 100 文字までにしてください';
  if (new Set(chars).size < 8) return '同じ文字のくり返しが多すぎます。いろいろな文字を混ぜてください';
  if (/(.)\1\1/u.test(phrase)) return '同じ文字を 3 つ以上続けないでください';
  if (/(.{3,}).*\1/u.test(phrase)) return '同じ並びを 2 回使わないでください';
  if (/password|passwd|qwerty|asdf|zxcv|1234|abcd|admin|kagi|secret|himitsu|ひみつ|秘密|あいうえ/i.test(phrase)) {
    return 'よく使われる言葉や並びが入っています。「ランダムに作る」がおすすめです';
  }
  if (memoPhraseBits(phrase) < 64) return '合言葉が推測されやすい形です。英大文字・英小文字・数字・記号を混ぜて長くしてください（「ランダムに作る」がおすすめです）';
  return null;
}
const GIB = 1024 ** 3;
const TIB = 1024 ** 4;

function limitsOf(config) {
  return {
    maxTotalBytes: Number(config.maxTotalBytes) || 0,
    storageWarnBytes: Number(config.storageWarnBytes) || 0,
    monthlyTrafficBytes: Number(config.monthlyTrafficBytes) || 0,
    trafficWarnBytes: Number(config.trafficWarnBytes) || 0,
  };
}

// 管理画面から受け取る上限（保存容量は GB、転送量は TB。0 は上限なし／知らせない）
function parseLimits(body, used, free) {
  const read = (key, unit, label, max) => {
    const v = body[key];
    if (v === '' || v === null || v === undefined) U.fail(400, 'bad_limit', `${label}を入れてください（上限なしは 0）`);
    const n = Number(v);
    if (!Number.isFinite(n) || n < 0 || n > max) U.fail(400, 'bad_limit', `${label}は 0〜${max} の数で入れてください`);
    return Math.round(n * unit);
  };
  const out = {
    maxTotalBytes: read('maxTotalGB', GIB, '保存容量の上限', 1000000),
    storageWarnBytes: read('storageWarnGB', GIB, '保存容量の知らせる値', 1000000),
    monthlyTrafficBytes: read('monthlyTrafficTB', TIB, '月の転送量の上限', 10000),
    trafficWarnBytes: read('trafficWarnTB', TIB, '転送量の知らせる値', 10000),
  };
  if (out.maxTotalBytes && out.storageWarnBytes > out.maxTotalBytes) {
    U.fail(400, 'bad_limit', '保存容量の知らせる値は、上限以下にしてください');
  }
  if (out.monthlyTrafficBytes && out.trafficWarnBytes > out.monthlyTrafficBytes) {
    U.fail(400, 'bad_limit', '転送量の知らせる値は、上限以下にしてください');
  }
  // ディスクに入りきらない上限にすると、上限より先にディスクがいっぱいになって止まる
  if (out.maxTotalBytes && free !== null && out.maxTotalBytes > used + free) {
    U.fail(400, 'over_disk', `保存容量の上限は、ディスクに入る ${((used + free) / GIB).toFixed(1)}GB 以下にしてください`);
  }
  return out;
}

const diskFree = L.diskFree;

function register(app) {
  const { store, dataDir } = app;
  ensureAdminToken(app);

  const sessions = new Map();
  // 失敗が続いたら 15 分止める。外（スマホ）とこのパソコンは別々に数え、
  // 外からわざと失敗を重ねて、パソコンの管理者まで締め出されることがないようにする
  function makeLock() {
    let failures = [];
    let lockedUntil = 0;
    return {
      check() {
        const now = Date.now();
        if (lockedUntil > now) {
          const min = Math.ceil((lockedUntil - now) / 60000);
          U.fail(429, 'admin_locked', `失敗が続いたため、管理者ログインを止めています。${min} 分ほど待ってください。`);
        }
      },
      fail() {
        const now = Date.now();
        failures = failures.filter((t) => now - t < ADMIN_LOCK_MS);
        failures.push(now);
        if (failures.length >= MAX_ADMIN_FAILURES) {
          lockedUntil = now + ADMIN_LOCK_MS;
          failures = [];
        }
      },
      ok() { failures = []; },
      clear() { failures = []; lockedUntil = 0; },
    };
  }
  const remoteLock = makeLock();
  const localLock = makeLock();
  // localhost からの失敗は別に数える。外からわざと失敗を重ねられても、サーバーのパソコンからは入れる
  const lockFor = (req) => (isLocalRequest(req) ? localLock : remoteLock);

  if (!store.data.adminPins) store.data.adminPins = {};
  const pins = () => store.data.adminPins;
  const pinSecret = (device, pin) => `${device}:${pin}`;
  function clearPins() {
    store.data.adminPins = {};
    store.touch();
  }

  // パスキー（2 段階目）。1 つでも登録してあれば、パスワードや PIN の後にパスキーを求める
  if (!store.data.adminPasskeys) store.data.adminPasskeys = {};
  const passkeys = () => store.data.adminPasskeys;
  const hasPasskeys = () => Object.keys(passkeys()).length > 0;
  function clearPasskeys() {
    store.data.adminPasskeys = {};
    clearRecoveryCodes();
    store.touch();
  }

  // 回復コード: パスキーを無くしたときに、2 段階目で 1 回だけ代わりに使える。元に戻せない印だけを保存する
  if (!store.data.adminRecovery) store.data.adminRecovery = {};
  const recoveryHashes = () => (Array.isArray(store.data.adminRecovery.codes) ? store.data.adminRecovery.codes : []);
  const recoveryLeft = () => recoveryHashes().length;
  function clearRecoveryCodes() {
    store.data.adminRecovery = {};
    store.touch();
  }
  // パスワード（または PIN）が通った後の、パスキー待ちの札。メモリにだけ置く
  const tickets = new Map();
  function newTicket(kind, rp, extra) {
    const now = Date.now();
    for (const [k, t] of tickets) if (t.until < now) tickets.delete(k);
    const ticket = U.randomToken(32);
    const challenge = W.newChallenge();
    tickets.set(U.sha256hex(ticket), Object.assign({ kind, challenge, rpId: rp.rpId, origin: rp.origin, until: now + PASSKEY_TICKET_MS }, extra));
    return { ticket, challenge };
  }
  function takeTicket(ticket, kind) {
    const key = U.sha256hex(String(ticket || ''));
    const t = tickets.get(key);
    tickets.delete(key);
    if (!t || t.kind !== kind || t.until < Date.now()) {
      U.fail(401, 'passkey_expired', '時間がたったため、最初からやり直してください');
    }
    return t;
  }

  // 管理画面に入れたら、管理者のメールに知らせる（自分以外が入ったときにすぐ気づけるように）。
  // 知らせるのは日時と入り方だけ。IP アドレスや端末の情報は入れず、サーバーにも何も残さない
  function notifyLogin(how) {
    // 管理者が「ログインの知らせ」を切ったときは送らない（Gmail に管理者の入った時刻を残さない）
    if (app.config.adminLoginMail === false) return;
    const { adminAddress } = require('./support');
    const when = new Date().toLocaleString('ja-JP', { timeZone: 'Asia/Tokyo', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
    Promise.resolve()
      .then(() => app.mailer.send({
        to: adminAddress(app.config),
        subject: '【Kagi】管理画面にログインがありました',
        text: [
          '管理画面にログインがありました。',
          '',
          `日時: ${when}（日本時間）`,
          `入り方: ${how}`,
          '',
          '心当たりが無ければ、すぐに管理者パスワードを変えて、管理者アカウントの初期化をしてください。',
          'このメールには、接続元の IP アドレスや端末の情報は入れていません（サーバーにも残していません）。',
        ].join('\n'),
      }))
      .catch(() => {});
  }

  // パスワードか PIN が通った後に呼ぶ。パスキーが無ければそのまま入れ、あればパスキーを求める
  function afterFirstFactor(req, res, how) {
    if (!hasPasskeys()) return issueSession(req, res, how);
    let rp;
    try { rp = W.relyingParty(req); } catch { U.fail(400, 'bad_host', 'このアドレスからはパスキーを使えません'); }
    const allow = Object.values(passkeys()).filter((p) => p.rpId === rp.rpId);
    if (!allow.length && !recoveryLeft()) {
      U.fail(403, 'passkey_other_host', 'このアドレス用のパスキーがありません。パスキーを登録したアドレスから入ってください。');
    }
    lockFor(req).ok();
    const { ticket, challenge } = newTicket('login', rp, { how });
    U.json(res, 200, {
      needPasskey: true,
      ticket,
      // このアドレス用のパスキーが無ければ、回復コードでだけ入れる
      codeOnly: !allow.length,
      recoveryCodes: recoveryLeft(),
      options: {
        challenge,
        rpId: rp.rpId,
        allowCredentials: allow.map((p) => ({ type: 'public-key', id: p.id })),
        userVerification: 'required',
        timeout: 120000,
      },
    });
  }

  function remoteEnabled() {
    return typeof app.config.adminPasswordHash === 'string' && app.config.adminPasswordHash.startsWith('scrypt$');
  }

  function tokenMatches(given) {
    return typeof given === 'string' && given.length > 0 && U.safeEqual(given, app.config.adminToken);
  }

  function adminSession(req) {
    const m = /^Admin\s+(\S+)$/.exec(String(req.headers.authorization || '').trim());
    if (!m) return null;
    const key = U.sha256hex(m[1]);
    const s = sessions.get(key);
    if (!s) return null;
    if (s.until < Date.now()) { sessions.delete(key); return null; }
    return { key };
  }

  // 管理画面は公開 URL でもこのパソコンでも同じ。ログインしたセッションで操作する。
  // x-admin-token ヘッダーは、サーバーのパソコンで動かす確認用スクリプトのためだけに残す
  function requireAdmin(req) {
    const s = adminSession(req);
    if (s) return { kind: 'session', key: s.key };
    if (isLocalRequest(req) && tokenMatches(String(req.headers['x-admin-token'] || ''))) return { kind: 'tool' };
    U.fail(401, 'admin_login_required', '管理者としてログインしてください');
  }

  // 危ない操作は、ログイン中でももう一度パスワードを確かめる（セッションを盗まれても実行させない）
  function confirmPassword(req, auth, given) {
    if (auth.kind !== 'session') return;
    const lock = lockFor(req);
    lock.check();
    if (!given) U.fail(400, 'current_password_required', '確認のため、管理者パスワードを入れてください');
    if (!A.verifyAuthKey(String(given), app.config.adminPasswordHash)) {
      lock.fail();
      U.fail(403, 'bad_current_password', '管理者パスワードが違います。忘れた場合は、ログイン画面の「パスワードを忘れたとき」から管理者アカウント初期化をしてください。');
    }
  }

  // 自分以外のセッションを切る（パスワードを変えた端末はそのまま使える）
  function clearOtherSessions(auth) {
    for (const k of [...sessions.keys()]) if (!(auth.kind === 'session' && k === auth.key)) sessions.delete(k);
  }

  function newAdminToken() {
    const token = crypto.randomBytes(24).toString('base64url');
    saveConfigKey(app, 'adminToken', token);
    return token;
  }

  app.get('/admin', async (req, res) => {
    app.sendHtml(req, res, 200, app.renderTemplate('admin.html', {}), { 'cache-control': 'no-store' });
  });

  app.get('/api/admin/mode', async (req, res) => {
    U.json(res, 200, { remoteEnabled: remoteEnabled() });
  });

  function checkPasswordLength(password) {
    if (password.length < ADMIN_PASSWORD_MIN) {
      U.fail(400, 'weak_password', `管理者パスワードは ${ADMIN_PASSWORD_MIN} 文字以上にしてください`);
    }
  }

  // 最初の 1 回: 先に管理用トークンを確かめ、そのあとで管理者パスワードを決める。
  // トークンは config.json にしか無いので、サーバーのパソコンを触れる人だけが登録できる
  function checkSetupToken(req, body) {
    if (remoteEnabled()) U.fail(409, 'admin_already_setup', '管理者は登録済みです。管理者パスワードでログインしてください。');
    if (!tokenMatches(body.token)) {
      lockFor(req).fail();
      U.fail(401, 'bad_admin_token', '管理用トークンが違います');
    }
  }

  // 手順 1: トークンが合っているかだけを確かめる（ここではまだ何も変えない）
  app.post('/api/admin/setup/token', async (req, res) => {
    lockFor(req).check();
    checkSetupToken(req, await U.readJson(req, 4096));
    U.json(res, 200, { ok: true });
  });

  // 手順 2: もう一度トークンを確かめてから、管理者パスワードを登録する
  app.post('/api/admin/setup', async (req, res) => {
    lockFor(req).check();
    const body = await U.readJson(req, 4096);
    checkSetupToken(req, body);
    const password = String(body.password || '');
    checkPasswordLength(password);
    saveConfigKey(app, 'adminPasswordHash', A.hashAuthKey(password));
    sessions.clear();
    clearPins();
    clearPasskeys();
    issueSession(req, res);
  });

  // ログイン: パソコンでもスマホでも、管理者パスワードだけで入る（端末の登録は無い）
  app.post('/api/admin/login', async (req, res) => {
    const lock = lockFor(req);
    lock.check();
    if (!remoteEnabled()) {
      U.fail(403, 'admin_remote_disabled', '管理者がまだ登録されていません。管理用トークンと管理者パスワードを登録してください。');
    }
    const body = await U.readJson(req, 4096);
    if (!A.verifyAuthKey(String(body.password || ''), app.config.adminPasswordHash)) {
      lock.fail();
      U.fail(401, 'bad_admin_login', '管理者パスワードが違います');
    }
    afterFirstFactor(req, res, '管理者パスワード');
  });

  // 2 段階目: パスキー。失敗はパスワードの失敗と同じく数え、続いたら止める
  app.post('/api/admin/login/passkey', async (req, res) => {
    const lock = lockFor(req);
    lock.check();
    const body = await U.readJson(req, 64 * 1024);
    const t = takeTicket(body.ticket, 'login');
    const cred = body.credential || {};
    const stored = passkeys()[String(cred.id || '')];
    try {
      if (!stored || stored.rpId !== t.rpId) throw new Error('登録されていないパスキーです');
      const { signCount } = W.verifyAssertion(cred, stored, t);
      stored.signCount = signCount;
      store.touch();
    } catch (err) {
      lock.fail();
      U.fail(401, 'bad_passkey', `パスキーを確かめられませんでした（${err.message}）`);
    }
    issueSession(req, res, `${t.how || '管理者パスワード'} ＋ パスキー`);
  });

  // 2 段階目の代わり: 回復コード。1 つにつき 1 回だけ使える。失敗はパスワードの失敗と同じく数える
  app.post('/api/admin/login/recovery', async (req, res) => {
    const lock = lockFor(req);
    lock.check();
    const body = await U.readJson(req, 4096);
    const t = takeTicket(body.ticket, 'login');
    const code = normalizeRecoveryCode(body.code);
    const hashes = recoveryHashes();
    const hit = code.length === 10 ? hashes.findIndex((h) => A.verifyAuthKey(code, h)) : -1;
    if (hit < 0) {
      lock.fail();
      U.fail(401, 'bad_recovery_code', '回復コードが違うか、すでに使われています。最初からやり直してください。');
    }
    hashes.splice(hit, 1);
    store.data.adminRecovery.codes = hashes;
    store.touch();
    const now = Date.now();
    lockFor(req).ok();
    const session = U.randomToken(32);
    sessions.set(U.sha256hex(session), { until: now + ADMIN_SESSION_MS });
    notifyLogin(`${t.how || '管理者パスワード'} ＋ 回復コード（残り ${hashes.length} 個）`);
    U.json(res, 200, { session, expiresAt: now + ADMIN_SESSION_MS, recoveryCodesLeft: hashes.length });
  });

  app.post('/api/admin/recovery-codes', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    const codes = Array.from({ length: RECOVERY_CODE_COUNT }, newRecoveryCode);
    store.data.adminRecovery = { codes: codes.map((c) => A.hashAuthKey(normalizeRecoveryCode(c))), createdAt: U.nowIso().slice(0, 10) };
    store.touch();
    // コードはこのときだけ返す（サーバーには残らない）
    U.json(res, 200, { codes });
  });

  // パスキーの登録・一覧・削除。登録と削除はパスワードを確かめる
  app.get('/api/admin/passkeys', async (req, res) => {
    requireAdmin(req);
    let rpId = '';
    try { rpId = W.relyingParty(req).rpId; } catch {}
    U.json(res, 200, {
      rpId,
      items: Object.values(passkeys()).map((p) => ({ id: p.id, name: p.name, rpId: p.rpId, createdAt: p.createdAt })),
      recoveryCodes: recoveryLeft(),
      recoveryCreatedAt: store.data.adminRecovery.createdAt || null,
    });
  });

  app.post('/api/admin/passkeys/options', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    if (Object.keys(passkeys()).length >= MAX_PASSKEYS) U.fail(409, 'too_many_passkeys', `パスキーは ${MAX_PASSKEYS} 個までです`);
    let rp;
    try { rp = W.relyingParty(req); } catch { U.fail(400, 'bad_host', 'このアドレスからはパスキーを登録できません'); }
    const name = String(body.name || '').trim().slice(0, 40) || 'パスキー';
    const { ticket, challenge } = newTicket('register', rp, { name });
    U.json(res, 200, {
      ticket,
      options: {
        challenge,
        rp: { id: rp.rpId, name: 'Kagi 管理' },
        user: { id: W.b64u(Buffer.from('kagi-admin')), name: 'kagi-admin', displayName: 'Kagi 管理者' },
        pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -8 }, { type: 'public-key', alg: -257 }],
        excludeCredentials: Object.values(passkeys()).filter((p) => p.rpId === rp.rpId).map((p) => ({ type: 'public-key', id: p.id })),
        authenticatorSelection: { userVerification: 'required', residentKey: 'preferred' },
        attestation: 'none',
        timeout: 120000,
      },
    });
  });

  app.post('/api/admin/passkeys', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 64 * 1024);
    const t = takeTicket(body.ticket, 'register');
    let saved;
    try {
      saved = W.verifyRegistration(body.credential, t);
    } catch (err) {
      U.fail(400, 'bad_passkey', `パスキーを登録できませんでした（${err.message}）`);
    }
    if (passkeys()[saved.id]) U.fail(409, 'passkey_exists', 'このパスキーは登録済みです');
    passkeys()[saved.id] = Object.assign(saved, { name: t.name, createdAt: U.nowIso().slice(0, 10) });
    store.touch();
    // ほかの端末のログインは切る（パスキー無しで入ったままの端末を残さない）
    clearOtherSessions(auth);
    U.json(res, 200, { ok: true });
  });

  app.post('/api/admin/passkeys/remove', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    if (!passkeys()[String(body.id || '')]) U.fail(404, 'not_found', 'パスキーが見つかりません');
    delete passkeys()[String(body.id)];
    store.touch();
    U.json(res, 200, { ok: true, remaining: Object.keys(passkeys()).length });
  });


  function issueSession(req, res, how) {
    const now = Date.now();
    if (how) notifyLogin(how);
    lockFor(req).ok();
    const session = U.randomToken(32);
    sessions.set(U.sha256hex(session), { until: now + ADMIN_SESSION_MS });
    for (const [k, s] of sessions) if (s.until < now) sessions.delete(k);
    U.json(res, 200, { session, expiresAt: now + ADMIN_SESSION_MS });
  }

  app.post('/api/admin/pin', async (req, res) => {
    requireAdmin(req);
    if (!remoteEnabled()) {
      U.fail(400, 'admin_remote_disabled', '先に管理者パスワードを登録してください');
    }
    const body = await U.readJson(req, 1024);
    const pin = String(body.pin || '');
    if (!ADMIN_PIN_SET_RE.test(pin)) U.fail(400, 'bad_pin', 'PIN は 6〜8 桁の数字にしてください');
    let device = typeof body.device === 'string' ? body.device : '';
    if (device) delete pins()[U.sha256hex(device)];
    if (!device || device.length < 32 || device.length > 128) device = U.randomToken(32);
    pins()[U.sha256hex(device)] = { hash: A.hashAuthKey(pinSecret(device, pin)), fails: 0, createdAt: Date.now() };
    store.touch();
    U.json(res, 200, { ok: true, device });
  });

  app.post('/api/admin/pin/remove', async (req, res) => {
    requireAdmin(req);
    const body = await U.readJson(req, 1024);
    if (typeof body.device === 'string') delete pins()[U.sha256hex(body.device)];
    store.touch();
    U.json(res, 200, { ok: true });
  });

  app.post('/api/admin/pin-login', async (req, res) => {
    const lock = lockFor(req);
    lock.check();
    if (!remoteEnabled()) {
      U.fail(403, 'admin_remote_disabled', '管理者がまだ登録されていません。');
    }
    const body = await U.readJson(req, 2048);
    const device = typeof body.device === 'string' ? body.device : '';
    const entry = device ? pins()[U.sha256hex(device)] : null;
    if (!entry) U.fail(401, 'pin_reset', 'この端末の PIN は使えなくなりました。管理者パスワードで入り直してください。');
    const pinOk = A.verifyAuthKey(pinSecret(device, String(body.pin || '')), entry.hash);
    if (!pinOk) {
      lock.fail();
      entry.fails = (entry.fails || 0) + 1;
      if (entry.fails >= MAX_PIN_FAILURES) {
        delete pins()[U.sha256hex(device)];
        store.touch();
        U.fail(401, 'pin_reset', 'PIN を続けてまちがえたため、この端末の PIN を消しました。管理者パスワードで入り直してください。');
      }
      store.touch();
      U.fail(401, 'bad_pin', `PIN が違います（あと ${MAX_PIN_FAILURES - entry.fails} 回）`);
    }
    entry.fails = 0;
    store.touch();
    afterFirstFactor(req, res, 'PIN');
  });

  app.post('/api/admin/integrity/check', async (req, res) => {
    requireAdmin(req);
    const g = app.checkIntegrity({ acknowledge: true });
    U.json(res, 200, { enabled: g.enabled, locked: g.locked, problems: g.problems });
  });

  app.post('/api/admin/logout', async (req, res) => {
    const s = adminSession(req);
    if (s) sessions.delete(s.key);
    U.json(res, 200, { ok: true });
  });

  // 管理者パスワード変更。今のパスワードを確かめる。忘れたときは管理者アカウント初期化で登録し直す
  app.post('/api/admin/password', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    const password = String(body.password || '');
    if (remoteEnabled()) {
      const lock = lockFor(req);
      lock.check();
      if (!body.currentPassword) {
        U.fail(400, 'current_password_required', '今の管理者パスワードを入れてください');
      }
      if (!A.verifyAuthKey(String(body.currentPassword), app.config.adminPasswordHash)) {
        lock.fail();
        U.fail(403, 'bad_current_password', '今の管理者パスワードが違います。忘れた場合は、ログイン画面の「パスワードを忘れたとき」から管理者アカウント初期化をしてください。');
      }
    }
    checkPasswordLength(password);
    saveConfigKey(app, 'adminPasswordHash', A.hashAuthKey(password));
    clearOtherSessions(auth);
    clearPins();
    U.json(res, 200, { ok: true, remoteEnabled: true });
  });


  // 管理者アカウント初期化。管理用トークンを作り直し、管理者パスワードも消して最初の状態に戻す。
  // ログイン中なら管理者パスワードで、パスワードを忘れたときは config.json のトークンで行える
  app.post('/api/admin/reset', async (req, res) => {
    const body = await U.readJson(req, 4096);
    const s = adminSession(req);
    if (s) {
      confirmPassword(req, { kind: 'session', key: s.key }, body.password);
    } else {
      const lock = lockFor(req);
      lock.check();
      const localTool = isLocalRequest(req) && tokenMatches(String(req.headers['x-admin-token'] || ''));
      if (!localTool && !tokenMatches(body.token)) {
        lock.fail();
        U.fail(401, 'bad_admin_token', '管理用トークンが違います');
      }
    }
    newAdminToken();
    saveConfigKey(app, 'adminPasswordHash', null);
    sessions.clear();
    clearPins();
    clearPasskeys();
    tickets.clear();
    remoteLock.clear();
    localLock.clear();
    U.json(res, 200, { ok: true, remoteEnabled: false });
  });

  app.get('/api/admin/overview', async (req, res) => {
    requireAdmin(req);
    const users = Object.values(store.data.users);
    const videos = Object.values(store.data.videos);
    const ready = videos.filter((v) => v.status === 'ready');
    const pending = videos.filter((v) => v.status === 'uploading');
    const pendingBytes = pending.reduce((n, v) => n + F.sizeOf(F.videoPath(dataDir, v.userId, v.id)), 0);
    const records = Object.values(store.data.records).filter((r) => !r.deleted);
    U.json(res, 200, {
      time: Date.now(),
      users: users.length,
      unverified: users.filter((u) => !u.emailVerified).length,
      videos: { count: ready.length, bytes: ready.reduce((n, v) => n + (v.encryptedSize || 0), 0) },
      pending: { count: pending.length, bytes: pendingBytes },
      notes: records.filter((r) => r.type === 'note').length,
      events: records.filter((r) => r.type === 'event').length,
      shares: Object.keys(store.data.shares).length,
      sessions: Object.keys(store.data.sessions).length,
      diskFree: diskFree(dataDir),
      // シークレットチャットの中継が預かっている暗号文の合計（大きさだけ。会話の数・相手・中身は出さない）
      secretBytes: L.relayBytes(store),
      storage: { used: L.storageUsed(store), limit: Number(app.config.maxTotalBytes) || null },
      limits: limitsOf(app.config),
      traffic: app.traffic ? app.traffic.summary() : null,
      // 作業量の証明: 直近 10 分に解かれた回数と、ふだんより重くしている分（誰が解いたかは持たない）
      pow: { bits: Number(app.config.powBits) || 0, ...require('../lib/pow').status() },
      registrationOpen: app.config.registrationOpen !== false,
      registrationAutoClosed: L.registrationBlock(app),
      passkeys: Object.keys(passkeys()).length,
      recoveryCodes: recoveryLeft(),
      memoTag: !!app.config.memoTag,
      remoteEnabled: remoteEnabled(),
      adminSessions: [...sessions.values()].filter((s) => s.until > Date.now()).length,
      integrity: {
        enabled: app.guard.enabled,
        locked: app.guard.locked,
        since: app.guard.since || null,
        checkedAt: app.guard.checkedAt || null,
        problems: app.guard.problems,
      },
      publicBaseUrl: app.config.publicBaseUrl || '',
      mailMode: (app.config.mail && app.config.mail.mode) || 'dev',
      loginMail: app.config.adminLoginMail !== false,
      emergency: app.config.emergencyStop || null,
      // サーバーの守り（記録・暗号化・Tor など。仮想マシンでだけ分かる）
      protection: await require('../lib/protection').protectionStatus(app),
    });
  });

  // 緊急停止: 利用者全員のログインを切り、管理画面以外（アプリ・API・共有ページ・チャットの中継・APK）を止める。
  // 再開も管理者パスワードで行う。止めている間も、利用者のデータはそのまま
  app.post('/api/admin/emergency', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    if (body.on) {
      const since = new Date().toISOString().slice(0, 16).replace('T', ' ');
      saveConfigKey(app, 'emergencyStop', { since });
      store.data.sessions = {};
      store.touch();
    } else {
      saveConfigKey(app, 'emergencyStop', null);
    }
    U.json(res, 200, { emergency: app.config.emergencyStop || null });
  });

  // 管理画面に入ったときのメールの知らせを、使う・使わない（切るときは乗っ取り対策でパスワードを確かめる）
  app.post('/api/admin/login-mail', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    saveConfigKey(app, 'adminLoginMail', !!body.on);
    U.json(res, 200, { loginMail: !!body.on });
  });

  app.get('/api/admin/users', async (req, res) => {
    requireAdmin(req);
    const items = Object.values(store.data.users).map((u) => {
      const vids = Object.values(store.data.videos).filter((v) => v.userId === u.id && v.status === 'ready');
      const recs = Object.values(store.data.records).filter((r) => r.userId === u.id && !r.deleted);
      const sessions = Object.values(store.data.sessions).filter((s) => s.userId === u.id);
      return {
        id: u.id,
        email: '',
        emailVerified: !!u.emailVerified,
        anonymous: !!u.anonymous,
        createdAt: u.createdAt,
        hasRecoveryKey: !!u.recoveryWrappedDek,
        videos: vids.length,
        videoBytes: vids.reduce((n, v) => n + (v.encryptedSize || 0), 0),
        notes: recs.filter((r) => r.type === 'note').length,
        events: recs.filter((r) => r.type === 'event').length,
        shares: Object.values(store.data.shares).filter((s) => s.userId === u.id).length,
        sessions: sessions.length,
      };
    }).sort((a, b) => String(a.createdAt).localeCompare(String(b.createdAt)));
    U.json(res, 200, { items });
  });

  app.get('/api/admin/shares', async (req, res) => {
    requireAdmin(req);
    const items = Object.values(store.data.shares).map((s) => {
      const owner = store.data.users[s.userId];
      return {
        id: shareMark(s.token),
        owner: owner ? `アカウント ID ${owner.id.slice(0, 8)}` : '(削除済み)',
        videos: shareVideoIds(s).length,
        views: s.views,
        maxViews: s.maxViews,
        expiresAt: s.expiresAt,
        createdAt: s.createdAt,
      };
    }).sort((a, b) => b.createdAt - a.createdAt);
    U.json(res, 200, { items });
  });

  app.post('/api/admin/registration', async (req, res) => {
    requireAdmin(req);
    const body = await U.readJson(req, 1024);
    saveConfigKey(app, 'registrationOpen', !!body.open);
    U.json(res, 200, { ok: true, registrationOpen: app.config.registrationOpen });
  });

  // 保存容量と転送量の上限・知らせる値。費用に関わるのでパスワードを確かめ、再起動なしでその場から効かせる
  app.post('/api/admin/limits', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    const used = L.storageUsed(store);
    const values = parseLimits(body, used, diskFree(dataDir));
    saveConfigKeys(app, values);
    if (app.onStorageChanged) app.onStorageChanged();
    if (app.traffic) app.traffic.recheck();
    U.json(res, 200, { ok: true, limits: limitsOf(app.config) });
  });

  // シークレットチャットへ入る合言葉（新しいメモの本文と色の組み合わせ）。全員で同じものを使う。
  // 合言葉そのものはどこにも残さない（設定ファイルにも記録にも）。置くのは PBKDF2 で作った照合用の印だけで、
  // 総当たりで戻せないよう、十分に長く予測できない合言葉だけを受け付ける。いつ決めたかも残さない
  app.post('/api/admin/memo-tag', async (req, res) => {
    const auth = requireAdmin(req);
    const body = await U.readJson(req, 4096);
    confirmPassword(req, auth, body.password);
    if (body.clear) {
      saveConfigKey(app, 'memoTag', null);
      return U.json(res, 200, { ok: true, memoTag: false });
    }
    const phrase = String(body.phrase || '').trim();
    const color = Number(body.color);
    const weak = memoPhraseProblem(phrase);
    if (weak) U.fail(400, 'weak_phrase', weak);
    if (!Number.isInteger(color) || color < 0 || color > 5) U.fail(400, 'bad_color', '色を選んでください');
    const salt = crypto.randomBytes(16);
    const mark = crypto.pbkdf2Sync(Buffer.from(`kagi-memo-tag|v1|${color}|${phrase}`, 'utf8'), salt, MEMO_TAG_ITERATIONS, 32, 'sha256');
    saveConfigKey(app, 'memoTag', { salt: salt.toString('base64'), iterations: MEMO_TAG_ITERATIONS, mark: mark.toString('base64') });
    U.json(res, 200, { ok: true, memoTag: true });
  });

  app.post('/api/admin/sweep-pending', async (req, res) => {
    requireAdmin(req);
    let count = 0;
    let bytes = 0;
    for (const [id, v] of Object.entries(store.data.videos)) {
      if (v.status !== 'uploading') continue;
      const file = F.videoPath(dataDir, v.userId, v.id);
      bytes += F.sizeOf(file);
      F.removeFile(file);
      delete store.data.videos[id];
      count += 1;
    }
    if (count) store.touch();
    U.json(res, 200, { ok: true, count, bytes });
  });

  app.delete('/api/admin/shares/:id', async (req, res, ctx) => {
    requireAdmin(req);
    const token = Object.keys(store.data.shares).find((t) => shareMark(t) === ctx.params.id);
    if (!token) U.fail(404, 'not_found', '共有リンクが見つかりません');
    delete store.data.shares[token];
    require('./share').dropUnsharedVideos(app);
    store.touch();
    U.json(res, 200, { ok: true });
  });

  app.post('/api/admin/users/:id/logout', async (req, res, ctx) => {
    requireAdmin(req);
    let n = 0;
    for (const [k, s] of Object.entries(store.data.sessions)) {
      if (s.userId === ctx.params.id) { delete store.data.sessions[k]; n += 1; }
    }
    if (n) store.touch();
    U.json(res, 200, { ok: true, sessions: n });
  });

  app.post('/api/admin/users/:id/delete', async (req, res, ctx) => {
    requireAdmin(req);
    const user = store.data.users[ctx.params.id];
    if (!user) U.fail(404, 'not_found', 'アカウントが見つかりません');
    const body = await U.readJson(req, 4096);
    // サーバーにはメールアドレスが無いので、アカウント ID の先頭 8 文字で確かめる
    if (String(body.confirmId || '').trim() !== user.id.slice(0, 8)) {
      U.fail(400, 'confirm_mismatch', '確認のアカウント ID が一致しません');
    }
    app.purgeUser(user.id);
    U.json(res, 200, { ok: true });
  });
}

module.exports = { register, isLocalRequest };
