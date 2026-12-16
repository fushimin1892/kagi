'use strict';

const crypto = require('node:crypto');
const { fail, b64url, randomToken, sha256hex, safeEqual } = require('./util');

const SCRYPT = { N: 16384, r: 8, p: 1, keylen: 32 };

function hashAuthKey(authKeyB64) {
  const salt = crypto.randomBytes(16);
  const hash = crypto.scryptSync(String(authKeyB64), salt, SCRYPT.keylen, {
    N: SCRYPT.N, r: SCRYPT.r, p: SCRYPT.p, maxmem: 64 * 1024 * 1024,
  });
  return `scrypt$${SCRYPT.N}$${SCRYPT.r}$${SCRYPT.p}$${salt.toString('base64')}$${hash.toString('base64')}`;
}

function verifyAuthKey(authKeyB64, stored) {
  try {
    const [algo, N, r, p, saltB64, hashB64] = String(stored).split('$');
    if (algo !== 'scrypt') return false;
    const salt = Buffer.from(saltB64, 'base64');
    const expected = Buffer.from(hashB64, 'base64');
    const actual = crypto.scryptSync(String(authKeyB64), salt, expected.length, {
      N: Number(N), r: Number(r), p: Number(p), maxmem: 64 * 1024 * 1024,
    });
    return crypto.timingSafeEqual(expected, actual);
  } catch {
    return false;
  }
}

// 登録が無いときも同じ計算をする。応答時間の差から登録の有無を知られないようにするため
const DUMMY_HASH = hashAuthKey(crypto.randomBytes(32).toString('base64'));

function verifyKnownUser(authKey, stored) {
  const ok = verifyAuthKey(typeof authKey === 'string' ? authKey : '', stored || DUMMY_HASH);
  return !!stored && ok;
}

// メールアドレスはそのまま持たず、戻せない印にして照合する。印はサーバーだけの秘密（emailPepper）と
// scrypt で作るので、印の一覧が漏れても、ありそうなアドレスを片端から試すのに時間がかかる
let emailPepper = null;

function setEmailPepper(b64) {
  const pepper = Buffer.from(String(b64 || ''), 'base64');
  if (pepper.length < 16) throw new Error('emailPepper が短すぎます');
  emailPepper = pepper;
}

function emailKey(emailLower) {
  if (!emailPepper) throw new Error('emailPepper が設定されていません');
  return crypto.scryptSync(`kagi-email|v1|${String(emailLower)}`, emailPepper, 32, {
    N: SCRYPT.N, r: SCRYPT.r, p: SCRYPT.p, maxmem: 64 * 1024 * 1024,
  }).toString('base64');
}

// 利用者に見せる「ログイン中の端末」の種類。機種名などは受け取らない
const DEVICE_KINDS = ['android', 'ios', 'web'];

// 利用者に見せる、ログインの見分け用の印（トークンの印をもう一度ハッシュしたもの。戻してもトークンにはならない）
function sessionHandle(key) {
  return sha256hex(`kagi-session|${key}`).slice(0, 16);
}

function createSession(store, userId, opts) {
  const token = randomToken(32);
  const days = opts && opts.remember ? (opts.sessionDays || 30) : ((opts && opts.shortHours) || 12) / 24;
  const expiresAt = Date.now() + days * 24 * 60 * 60 * 1000;
  // いつログインしたかは残さない（期限だけ持つ）。端末は「Android / ブラウザ」の大まかな種類だけ
  const device = opts && DEVICE_KINDS.includes(opts.device) ? opts.device : undefined;
  store.data.sessions[sha256hex(token)] = {
    userId,
    expiresAt,
    remember: !!(opts && opts.remember),
    ...(device ? { device } : {}),
  };
  store.touch();
  return { token, expiresAt };
}

function destroySession(store, token) {
  const key = sha256hex(token);
  if (store.data.sessions[key]) {
    delete store.data.sessions[key];
    store.touch();
    return true;
  }
  return false;
}

function destroyAllSessions(store, userId) {
  let n = 0;
  for (const [key, s] of Object.entries(store.data.sessions)) {
    if (s.userId === userId) { delete store.data.sessions[key]; n++; }
  }
  if (n) store.touch();
  return n;
}

function pruneSessions(store) {
  const now = Date.now();
  let n = 0;
  for (const [key, s] of Object.entries(store.data.sessions)) {
    if (!s || s.expiresAt < now) { delete store.data.sessions[key]; n++; }
  }
  if (n) store.touch();
  return n;
}

function requireUser(store, req) {
  const header = req.headers.authorization || '';
  const m = /^Bearer\s+(.+)$/i.exec(header.trim());
  if (!m) fail(401, 'no_token', 'ログインが必要です');
  const token = m[1].trim();
  const session = store.data.sessions[sha256hex(token)];
  if (!session) fail(401, 'bad_token', 'セッションが無効です');
  if (session.expiresAt < Date.now()) {
    delete store.data.sessions[sha256hex(token)];
    store.touch();
    fail(401, 'expired', 'セッションの有効期限が切れました');
  }
  const user = store.data.users[session.userId];
  if (!user) fail(401, 'no_user', 'アカウントが見つかりません');
  return { user, session, token };
}

function findUserByEmail(store, emailLower) {
  const key = emailKey(emailLower);
  for (const u of Object.values(store.data.users)) {
    if (typeof u.emailHash === 'string' && safeEqual(u.emailHash, key)) return u;
  }
  return null;
}

function publicUser(user) {
  return {
    id: user.id,
    // メールアドレスはサーバーに無い（アプリは自分の端末に覚えている）
    email: '',
    emailVerified: !!user.emailVerified,
    createdAt: user.createdAt,
  };
}

module.exports = {
  hashAuthKey, verifyAuthKey, verifyKnownUser, createSession, destroySession, destroyAllSessions, sessionHandle, DEVICE_KINDS,
  pruneSessions, requireUser, findUserByEmail, publicUser, safeEqual, b64url,
  setEmailPepper, emailKey,
};
