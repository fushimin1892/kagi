'use strict';

const crypto = require('node:crypto');

const U = require('../lib/util');
const A = require('../lib/auth');
const { verificationMail, alreadyRegisteredMail } = require('../lib/mail');

const KDF_ITERATIONS = 120000;
const VERIFY_TTL_MS = 24 * 60 * 60 * 1000;
const MAX_ATTEMPT_WINDOW_MS = 15 * 60 * 1000;
const MAX_ATTEMPTS = 10;

const attempts = new Map();
const MAX_TRACKED = 10000;

function pruneAttempts() {
  const now = Date.now();
  for (const [key, rec] of attempts) {
    if (now - rec.first > MAX_ATTEMPT_WINDOW_MS) attempts.delete(key);
  }
  if (attempts.size > MAX_TRACKED) {
    const excess = attempts.size - MAX_TRACKED;
    let i = 0;
    for (const key of attempts.keys()) {
      if (i++ >= excess) break;
      attempts.delete(key);
    }
  }
}

function noteAttempt(key, ok) {
  const now = Date.now();
  const rec = attempts.get(key) || { count: 0, first: now };
  if (now - rec.first > MAX_ATTEMPT_WINDOW_MS) { rec.count = 0; rec.first = now; }
  rec.count = ok ? 0 : rec.count + 1;
  attempts.set(key, rec);
  if (attempts.size > MAX_TRACKED) pruneAttempts();
  return rec;
}

const attemptTimer = setInterval(pruneAttempts, 10 * 60 * 1000);
if (attemptTimer.unref) attemptTimer.unref();

function checkThrottle(key) {
  const rec = attempts.get(key);
  if (!rec) return;
  if (Date.now() - rec.first > MAX_ATTEMPT_WINDOW_MS) return;
  if (rec.count >= MAX_ATTEMPTS) {
    const waitMin = Math.ceil((MAX_ATTEMPT_WINDOW_MS - (Date.now() - rec.first)) / 60000);
    U.fail(429, 'too_many_attempts', `試行回数が多すぎます。${waitMin} 分ほど待ってからお試しください。`);
  }
}

// パスワードから鍵を作るやり方。v1 = PBKDF2（前からのアカウント）、v2 = Argon2id（新しいアカウント・移したアカウント）。
// 鍵を作るのは利用者の端末で、サーバーは「どのやり方で作ったか」を覚えて返すだけ
const KDF_V2 = { version: 2, alg: 'argon2id', memory: 65536, iterations: 3, parallelism: 1 };

function kdfV1() {
  return { version: 1, iterations: KDF_ITERATIONS };
}

// 端末から届いたやり方を確かめる。v2 は今の強さ以上だけ受け付ける（弱いやり方へ戻させない）
function readKdf(body) {
  const k = body && body.kdf;
  if (!k) return null;
  const n = (v) => Number.isSafeInteger(v) ? v : NaN;
  if (k.version === 2 && k.alg === 'argon2id'
      && n(k.memory) >= KDF_V2.memory && k.memory <= 1048576
      && n(k.iterations) >= KDF_V2.iterations && k.iterations <= 10
      && n(k.parallelism) >= 1 && k.parallelism <= 4) {
    return { version: 2, alg: 'argon2id', memory: k.memory, iterations: k.iterations, parallelism: k.parallelism };
  }
  U.fail(400, 'bad_kdf', '鍵の作り方の指定が不正です');
}

function isAuthKey(value) {
  return typeof value === 'string' && value.length >= 40 && value.length <= 128;
}

// 新規登録は確認メールを送るので、他人のアドレスにメールを送りつける踏み台にされないよう絞る。
// 接続元（IP アドレス）は覚えず、作業量の証明と、サーバー全体の 1 時間あたりの上限で止める
const REGISTER_WINDOW_MS = 60 * 60 * 1000;
const RESEND_COOLDOWN_MS = 60 * 1000;
let registerTimes = [];
// 登録済みのアドレスへの知らせは 10 分に 1 通まで。再登録の間隔は未確認のアカウントと同じ扱いにする
const ALREADY_MAIL_COOLDOWN_MS = 10 * 60 * 1000;
const registeredTries = new Map(); // 名札 → { triedAt, mailedAt }（メモリだけ）

function sweepRegisteredTries() {
  const now = Date.now();
  for (const [k, t] of registeredTries) {
    if (now - t.triedAt > ALREADY_MAIL_COOLDOWN_MS) registeredTries.delete(k);
  }
}

function checkRegisterTotal(perHour) {
  const now = Date.now();
  registerTimes = registerTimes.filter((t) => now - t < REGISTER_WINDOW_MS);
  if (registerTimes.length >= perHour) {
    U.fail(429, 'too_many_registrations', '新規登録が続いています。しばらくしてからもう一度お試しください。');
  }
  registerTimes.push(now);
}

// Tor の入り口（.onion）から来たか。Caddy が Host をそのまま渡す
function viaOnion(req) {
  return /\.onion(:\d+)?$/i.test(String(req.headers.host || ''));
}

// メモの合言葉の照合用の印。決めていないときも、同じ形のおとり（毎回同じ値）を返し、
// 合言葉があるかどうか（シークレットチャットがあること）を利用者に分からないようにする
function memoTagOf(config) {
  const m = config.memoTag;
  if (m && typeof m.salt === 'string' && typeof m.mark === 'string') {
    return { salt: m.salt, iterations: Number(m.iterations) || 200000, mark: m.mark };
  }
  const seed = String(config.adminToken || config.publicBaseUrl || 'kagi');
  const pick = (label, n) => crypto.createHmac('sha256', seed).update(`memo-tag-decoy|${label}`).digest().subarray(0, n).toString('base64');
  return { salt: pick('salt', 16), iterations: 200000, mark: pick('mark', 32) };
}
function register(app) {
  const { store, config, mailer, baseUrl } = app;
  const pow = require('../lib/pow');

  // そのアカウントの鍵の作り方を返す。登録の無いアドレスには新しいやり方を返す。
  // iterations は、前の版のアプリ（kdf を読まない）のために残す
  app.post('/api/auth/params', async (req, res) => {
    const body = await U.readJson(req, 4096);
    const email = U.normEmail(body.email);
    const known = U.isEmail(email);
    const user = known ? A.findUserByEmail(store, email) : null;
    // 登録の無いアドレスにも、アドレスごとに決まった形で前のやり方を返す。
    // 前のやり方のアカウントの返事を見ても、登録があるとは言い切れないようにするため（鍵を作るやり方は登録時に端末が決める）
    const decoyV1 = known && !user && U.sha256hex(A.emailKey(email)).charCodeAt(0) % 2 === 0;
    const kdf = user ? (user.kdf || kdfV1()) : (decoyV1 ? kdfV1() : KDF_V2);
    U.json(res, 200, { version: 1, iterations: KDF_ITERATIONS, saltPrefix: 'kagi|v1|', kdf });
  });

  app.post('/api/auth/register', async (req, res) => {
    if (config.registrationOpen === false) U.fail(403, 'closed', '新規登録は受け付けていません');
    // 容量・転送量・ディスクの空きが足りなくなりそうなら、管理者を待たずに止める
    if (require('../lib/limits').registrationBlock(app)) U.fail(403, 'closed', '新規登録は受け付けていません');
    const body = await U.readJson(req, 64 * 1024);
    const email = U.normEmail(body.email);
    // メールアドレスの代わりに、端末で作った ID だけで登録することもできる（確認メールは送らない）
    const anonymous = U.isAnonId(email);
    if (!anonymous && !U.isEmail(email)) U.fail(400, 'bad_email', 'メールアドレスの形式が正しくありません');
    if (typeof body.authKey !== 'string' || body.authKey.length < 40 || body.authKey.length > 128) {
      U.fail(400, 'bad_auth_key', '認証キーが不正です');
    }
    const wrappedDek = U.checkSealed(body.wrappedDek, 'wrappedDek', 1024);
    const kdf = readKdf(body) || kdfV1();
    // 重い計算（アドレスの印づくり）の前に、作業量の証明を確かめる。後にすると、解かずに送るだけで計算させられる
    pow.require(req, 'register', Number(config.powBits) || 0);

    const pending = A.findUserByEmail(store, email);
    const taken = !!pending && !anonymous && !!pending.emailVerified;
    const triedKey = U.memoryKey(email);
    const tried = taken ? registeredTries.get(triedKey) : null;
    if ((tried && Date.now() - tried.triedAt < RESEND_COOLDOWN_MS)
        || (pending && !pending.emailVerified && pending.verifySentAt
          && Date.now() - pending.verifySentAt < RESEND_COOLDOWN_MS)) {
      U.fail(429, 'too_soon', '確認メールを送ったばかりです。1 分ほど待ってからもう一度お試しください。');
    }
    const rl = config.rateLimit || {};
    checkRegisterTotal(rl.registerPerHour || 300);

    let recovery = null;
    if (body.recoveryAuthKey || body.recoveryWrappedDek) {
      if (typeof body.recoveryAuthKey !== 'string'
          || body.recoveryAuthKey.length < 40 || body.recoveryAuthKey.length > 128) {
        U.fail(400, 'bad_recovery_key', '回復キーが不正です');
      }
      recovery = {
        recoveryAuthHash: A.hashAuthKey(body.recoveryAuthKey),
        recoveryWrappedDek: U.checkSealed(body.recoveryWrappedDek, 'recoveryWrappedDek', 1024),
        recoveryKdf: {
          version: 1,
          iterations: Math.min(2000000, Math.max(10000,
            Math.floor(Number(body.recoveryKdf && body.recoveryKdf.iterations) || KDF_ITERATIONS))),
        },
      };
    }

    const existing = A.findUserByEmail(store, email);
    if (existing && anonymous) U.fail(409, 'id_taken', 'この ID はすでに使われています。別の ID で登録してください');
    if (existing && existing.emailVerified) {
      // 登録の有無を画面の返事から知られないよう、新規と同じ返事にする。持ち主にはメールで知らせる
      A.hashAuthKey(body.authKey);
      sweepRegisteredTries();
      const now = Date.now();
      const last = registeredTries.get(triedKey);
      const mailedAt = last ? last.mailedAt : 0;
      const sendMail = now - mailedAt >= ALREADY_MAIL_COOLDOWN_MS;
      registeredTries.set(triedKey, { triedAt: now, mailedAt: sendMail ? now : mailedAt });
      const result = sendMail ? await mailer.send(alreadyRegisteredMail(email)) : { mode: config.mail && config.mail.mode };
      return U.json(res, 201, {
        ok: true,
        email,
        mailMode: result.mode,
        message: '確認メールを送信しました。メール内のリンクを開いてください。',
      });
    }
    if (existing) {
      A.destroyAllSessions(store, existing.id);
      delete store.data.users[existing.id];
    }

    const id = U.randomToken(16);
    if (anonymous) {
      // ID のアカウント: 確かめるメールは無いので、すぐ使える。サーバーには ID も戻せない印だけを置く
      store.data.users[id] = {
        id,
        emailHash: A.emailKey(email),
        authHash: A.hashAuthKey(body.authKey),
        kdf,
        wrappedDek,
        emailVerified: true,
        anonymous: true,
        createdAt: U.nowIso().slice(0, 10),
      };
      if (recovery) Object.assign(store.data.users[id], recovery);
      store.touch();
      return U.json(res, 201, { ok: true, anonymous: true, message: '登録しました。ID とパスワードでログインしてください。' });
    }
    const verifyToken = U.randomToken(32);
    // メールアドレスは確認メールを送るためにこの場で使うだけで、保存するのは戻せない印だけ。
    // 登録日も日付だけにする（時刻は残さない）
    store.data.users[id] = {
      id,
      emailHash: A.emailKey(email),
      authHash: A.hashAuthKey(body.authKey),
      kdf,
      wrappedDek,
      emailVerified: false,
      verifyTokenHash: U.sha256hex(verifyToken),
      verifyExpiresAt: Date.now() + VERIFY_TTL_MS,
      verifySentAt: Date.now(),
      createdAt: U.nowIso().slice(0, 10),
    };
    if (recovery) Object.assign(store.data.users[id], recovery);
    store.touch();

    const mail = verificationMail(baseUrl(req), email, verifyToken);
    const result = await mailer.send(mail);

    U.json(res, 201, {
      ok: true,
      email,
      mailMode: result.mode,
      devVerifyLink: result.mode === 'dev' ? result.link : undefined,
      message: '確認メールを送信しました。メール内のリンクを開いてください。',
    });
  });

  app.post('/api/auth/resend', async (req, res) => {
    const body = await U.readJson(req, 4096);
    const email = U.normEmail(body.email);
    const user = A.findUserByEmail(store, email);
    const generic = { ok: true, message: '未確認のアカウントがあれば確認メールを再送しました。' };
    if (!user || user.emailVerified) return U.json(res, 200, generic);
    if (user.verifySentAt && Date.now() - user.verifySentAt < 60 * 1000) {
      return U.json(res, 200, Object.assign({}, generic, { throttled: true }));
    }
    const verifyToken = U.randomToken(32);
    user.verifyTokenHash = U.sha256hex(verifyToken);
    user.verifyExpiresAt = Date.now() + VERIFY_TTL_MS;
    user.verifySentAt = Date.now();
    store.touch();
    const result = await mailer.send(verificationMail(baseUrl(req), email, verifyToken));
    U.json(res, 200, Object.assign({}, generic, {
      devVerifyLink: result.mode === 'dev' ? result.link : undefined,
    }));
  });

  app.get('/verify', async (req, res, ctx) => {
    const token = ctx.query.get('token') || '';
    const hash = U.sha256hex(token);
    const user = Object.values(store.data.users).find((u) => u.verifyTokenHash === hash);
    const page = (ok, title, message) => {
      // 以前はアイコンと題名をページ内のスクリプトで入れていた。CSP でインラインスクリプトを禁じるため、ここで埋める
      const html = app.renderTemplate('verified.html', {
        STATE: ok ? 'ok' : 'error',
        ICON: ok ? '✓' : '!',
        TITLE: U.escapeHtml(title),
        MESSAGE: U.escapeHtml(message),
      });
      app.sendHtml(req, res, ok ? 200 : 400, html, { 'cache-control': 'no-store' });
    };
    if (!token || !user) return page(false, 'リンクが無効です', 'リンクが正しくないか、既に使用済みです。アプリから確認メールを再送してください。');
    if (user.verifyExpiresAt < Date.now()) return page(false, 'リンクの有効期限切れ', '24 時間を過ぎました。アプリの「確認メールを再送」からやり直してください。');
    user.emailVerified = true;
    // 確認した日時・送った日時は残さない
    delete user.verifyTokenHash;
    delete user.verifyExpiresAt;
    delete user.verifySentAt;
    store.touch();
    return page(true, 'メールアドレスを確認しました', 'アプリに戻ってログインしてください。');
  });

  app.post('/api/auth/login', async (req, res) => {
    const body = await U.readJson(req, 8192);
    const email = U.normEmail(body.email);
    const throttleKey = U.memoryKey(email);
    checkThrottle(throttleKey);
    const user = A.findUserByEmail(store, email);
    const ok = A.verifyKnownUser(body.authKey, user && user.authHash);
    noteAttempt(throttleKey, ok);
    if (!ok) {
      U.fail(401, 'bad_credentials', 'メールアドレスまたはパスワードが違います');
    }
    if (config.requireEmailVerification !== false && !user.emailVerified) {
      U.fail(403, 'email_unverified', 'メールアドレスの確認が済んでいません');
    }
    const { token, expiresAt } = A.createSession(store, user.id, {
      remember: !!body.remember,
      sessionDays: config.sessionDays,
      shortHours: config.shortSessionHours,
      device: body.device,
    });
    U.json(res, 200, {
      token,
      expiresAt,
      remember: !!body.remember,
      wrappedDek: user.wrappedDek,
      kdf: user.kdf,
      hasRecoveryKey: !!user.recoveryWrappedDek,
      user: A.publicUser(user),
    });
  });

  app.post('/api/auth/logout', async (req, res) => {
    const header = req.headers.authorization || '';
    const m = /^Bearer\s+(.+)$/i.exec(header.trim());
    if (m) A.destroySession(store, m[1].trim());
    U.json(res, 200, { ok: true });
  });

  // ログイン中の端末の一覧（自分の分だけ）。無くした端末をここから切れる。
  // 見せるのは大まかな種類・ログインを保つか・期限の日付だけ（いつ・どこから入ったかは持っていない）
  app.get('/api/auth/sessions', async (req, res) => {
    const { user, token } = A.requireUser(store, req);
    const mine = U.sha256hex(token);
    const now = Date.now();
    const items = Object.entries(store.data.sessions)
      .filter(([, s]) => s.userId === user.id && s.expiresAt >= now)
      .map(([key, s]) => ({
        id: A.sessionHandle(key),
        device: s.device || null,
        remember: !!s.remember,
        expiresOn: new Date(s.expiresAt).toISOString().slice(0, 10),
        current: key === mine,
      }))
      .sort((a, b) => Number(b.current) - Number(a.current));
    U.json(res, 200, { items });
  });

  // 端末を 1 つ、またはこの端末以外をすべてログアウトさせる
  app.post('/api/auth/sessions/logout', async (req, res) => {
    const { user, token } = A.requireUser(store, req);
    const body = await U.readJson(req, 1024);
    const mine = U.sha256hex(token);
    let n = 0;
    for (const [key, s] of Object.entries(store.data.sessions)) {
      if (s.userId !== user.id || key === mine) continue;
      if (body.others === true || A.sessionHandle(key) === String(body.id || '')) {
        delete store.data.sessions[key];
        n++;
      }
    }
    if (n) store.touch();
    U.json(res, 200, { ok: true, count: n });
  });

  app.get('/api/auth/me', async (req, res) => {
    const { user, session } = A.requireUser(store, req);
    U.json(res, 200, {
      user: A.publicUser(user),
      wrappedDek: user.wrappedDek,
      kdf: user.kdf,
      hasRecoveryKey: !!user.recoveryWrappedDek,
      session: { expiresAt: session.expiresAt, remember: session.remember },
      // 動画データの送受信に使う速い入り口（無ければ null）
      // Tor（.onion）から来たときは、ふつうのインターネット側の入り口へ動画を取りに行かせない
      mediaUrl: !viaOnion(req) && /^https:\/\/[^/]+$/.test(app.config.mediaBaseUrl || '') ? app.config.mediaBaseUrl : null,
      // メモの合言葉の印（管理者が決める。合言葉そのものはサーバーにも無い）。ふだんの問い合わせに混ぜ、使ったかどうかを分からなくする
      memoTag: memoTagOf(app.config),
    });
  });

  app.post('/api/auth/password', async (req, res) => {
    const { user, session: current } = A.requireUser(store, req);
    const body = await U.readJson(req, 64 * 1024);
    const throttleKey = `pw|${user.id}`;
    checkThrottle(throttleKey);
    const ok = A.verifyAuthKey(String(body.currentAuthKey || ''), user.authHash);
    noteAttempt(throttleKey, ok);
    if (!ok) U.fail(401, 'bad_credentials', '現在のパスワードが違います');
    if (!isAuthKey(body.newAuthKey)) U.fail(400, 'bad_auth_key', '新しい認証キーが不正です');
    const wrappedDek = U.checkSealed(body.wrappedDek, 'wrappedDek', 1024);
    const kdf = readKdf(body) || kdfV1();

    user.authHash = A.hashAuthKey(body.newAuthKey);
    user.wrappedDek = wrappedDek;
    user.kdf = kdf;
    store.touch();
    A.destroyAllSessions(store, user.id);
    const { token, expiresAt } = A.createSession(store, user.id, {
      remember: false, sessionDays: config.sessionDays, shortHours: config.shortSessionHours, device: current.device,
    });
    U.json(res, 200, { ok: true, token, expiresAt });
  });

  // 同じパスワードのまま、鍵の作り方を新しいもの（Argon2id）へ移す。ログインは切らない
  app.post('/api/auth/upgrade-kdf', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const body = await U.readJson(req, 64 * 1024);
    const throttleKey = `pw|${user.id}`;
    checkThrottle(throttleKey);
    const ok = A.verifyAuthKey(String(body.currentAuthKey || ''), user.authHash);
    noteAttempt(throttleKey, ok);
    if (!ok) U.fail(401, 'bad_credentials', 'パスワードが違います');
    const kdf = readKdf(body);
    if (!kdf) U.fail(400, 'bad_kdf', '鍵の作り方の指定が不正です');
    if (!isAuthKey(body.newAuthKey)) U.fail(400, 'bad_auth_key', '新しい認証キーが不正です');
    user.wrappedDek = U.checkSealed(body.wrappedDek, 'wrappedDek', 1024);
    user.authHash = A.hashAuthKey(body.newAuthKey);
    user.kdf = kdf;
    store.touch();
    U.json(res, 200, { ok: true, kdf });
  });

  app.post('/api/auth/delete-account', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const body = await U.readJson(req, 8192);
    const throttleKey = `pw|${user.id}`;
    checkThrottle(throttleKey);
    const ok = A.verifyAuthKey(String(body.authKey || ''), user.authHash);
    noteAttempt(throttleKey, ok);
    if (!ok) U.fail(401, 'bad_credentials', 'パスワードが違います');
    app.purgeUser(user.id);
    U.json(res, 200, { ok: true });
  });
}

module.exports = { register, KDF_ITERATIONS, KDF_V2, readKdf, isAuthKey };
