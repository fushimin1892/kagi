'use strict';

const U = require('../lib/util');
const A = require('../lib/auth');
const { isAuthKey, readKdf, KDF_ITERATIONS } = require('./auth');

const DEFAULT_RECOVERY_ITERATIONS = 120000;

function readRecoveryKdf(body) {
  const raw = body && body.recoveryKdf;
  const iterations = Number(raw && raw.iterations);
  if (!Number.isFinite(iterations) || iterations < 10000 || iterations > 2000000) {
    return { version: 1, iterations: DEFAULT_RECOVERY_ITERATIONS };
  }
  return { version: 1, iterations: Math.floor(iterations) };
}

const MAX_ATTEMPT_WINDOW_MS = 15 * 60 * 1000;
const MAX_ATTEMPTS = 5;

const attempts = new Map();

function noteAttempt(key, ok) {
  const now = Date.now();
  const rec = attempts.get(key) || { count: 0, first: now };
  if (now - rec.first > MAX_ATTEMPT_WINDOW_MS) { rec.count = 0; rec.first = now; }
  rec.count = ok ? 0 : rec.count + 1;
  attempts.set(key, rec);
  if (attempts.size > 10000) pruneAttempts();
  return rec;
}

function pruneAttempts() {
  const now = Date.now();
  for (const [key, rec] of attempts) {
    if (now - rec.first > MAX_ATTEMPT_WINDOW_MS) attempts.delete(key);
  }
}

function checkThrottle(key) {
  const rec = attempts.get(key);
  if (!rec || Date.now() - rec.first > MAX_ATTEMPT_WINDOW_MS) return;
  if (rec.count >= MAX_ATTEMPTS) {
    const waitMin = Math.ceil((MAX_ATTEMPT_WINDOW_MS - (Date.now() - rec.first)) / 60000);
    U.fail(429, 'too_many_attempts', `回復キーの試行が多すぎます。${waitMin} 分ほど待ってからお試しください。`);
  }
}

const timer = setInterval(pruneAttempts, 10 * 60 * 1000);
if (timer.unref) timer.unref();

function register(app) {
  const { store, config } = app;

  function requirePassword(user, body) {
    const key = `pw|${user.id}`;
    checkThrottle(key);
    const ok = A.verifyAuthKey(String((body && body.authKey) || ''), user.authHash);
    noteAttempt(key, ok);
    if (!ok) U.fail(401, 'bad_credentials', 'パスワードが違います');
  }

  app.post('/api/auth/recovery/set', async (req, res) => {
    const { user } = A.requireUser(store, req);
    const body = await U.readJson(req, 16 * 1024);
    requirePassword(user, body);

    if (!isAuthKey(body.recoveryAuthKey)) U.fail(400, 'bad_recovery_key', '回復キーの形式が不正です');
    const wrapped = U.checkSealed(body.recoveryWrappedDek, 'recoveryWrappedDek', 1024);

    user.recoveryAuthHash = A.hashAuthKey(body.recoveryAuthKey);
    user.recoveryWrappedDek = wrapped;
    user.recoveryKdf = readRecoveryKdf(body);
    store.touch();

    U.json(res, 200, { ok: true });
  });

  app.post('/api/auth/recovery/remove', removeRecovery);
  app.delete('/api/auth/recovery', removeRecovery);

  async function removeRecovery(req, res) {
    const { user } = A.requireUser(store, req);
    requirePassword(user, await U.readJson(req, 8192));
    delete user.recoveryAuthHash;
    delete user.recoveryWrappedDek;
    delete user.recoveryKdf;
    delete user.recoverySetAt;
    store.touch();
    U.json(res, 200, { ok: true });
  }

  app.post('/api/auth/recovery/begin', async (req, res) => {
    const body = await U.readJson(req, 8192);
    const email = U.normEmail(body.email);
    const throttleKey = U.memoryKey(email);
    checkThrottle(throttleKey);

    const user = A.findUserByEmail(store, email);
    const ok = A.verifyKnownUser(body.recoveryAuthKey, user && user.recoveryAuthHash);
    noteAttempt(throttleKey, ok);

    if (!ok) {
      U.fail(401, 'bad_recovery_key', 'メールアドレスまたは回復キーが違います');
    }

    U.json(res, 200, {
      recoveryWrappedDek: user.recoveryWrappedDek,
      recoveryKdf: user.recoveryKdf || { version: 1, iterations: DEFAULT_RECOVERY_ITERATIONS },
      kdf: user.kdf,
      // サーバーにはアドレスが無いので、入力されたものをそのまま返す
      email,
    });
  });

  app.post('/api/auth/recovery/finish', async (req, res) => {
    const body = await U.readJson(req, 32 * 1024);
    const email = U.normEmail(body.email);
    const throttleKey = U.memoryKey(email);
    checkThrottle(throttleKey);

    const user = A.findUserByEmail(store, email);
    const ok = A.verifyKnownUser(body.recoveryAuthKey, user && user.recoveryAuthHash);
    noteAttempt(throttleKey, ok);

    if (!ok) U.fail(401, 'bad_recovery_key', 'メールアドレスまたは回復キーが違います');

    if (!isAuthKey(body.newAuthKey)) U.fail(400, 'bad_auth_key', '新しい認証キーが不正です');
    const wrappedDek = U.checkSealed(body.wrappedDek, 'wrappedDek', 1024);

    let newRecovery = null;
    if (body.recoveryWrappedDek || body.newRecoveryAuthKey) {
      if (!isAuthKey(body.newRecoveryAuthKey)) U.fail(400, 'bad_recovery_key', '新しい回復キーが不正です');
      newRecovery = {
        wrapped: U.checkSealed(body.recoveryWrappedDek, 'recoveryWrappedDek', 1024),
        authHash: A.hashAuthKey(body.newRecoveryAuthKey),
      };
    }

    user.authHash = A.hashAuthKey(body.newAuthKey);
    user.wrappedDek = wrappedDek;
    user.kdf = readKdf(body) || { version: 1, iterations: KDF_ITERATIONS };
    if (newRecovery) {
      user.recoveryWrappedDek = newRecovery.wrapped;
      user.recoveryAuthHash = newRecovery.authHash;
      user.recoveryKdf = readRecoveryKdf(body);
      } else {
      delete user.recoveryAuthHash;
      delete user.recoveryWrappedDek;
      delete user.recoveryKdf;
      delete user.recoverySetAt;
    }

    A.destroyAllSessions(store, user.id);
    store.touch();

    const { token, expiresAt } = A.createSession(store, user.id, {
      remember: false,
      sessionDays: config.sessionDays,
      shortHours: config.shortSessionHours,
    });

    U.json(res, 200, {
      ok: true,
      token,
      expiresAt,
      user: A.publicUser(user),
      recoveryKeyCleared: !newRecovery,
    });
  });
}

module.exports = { register };
