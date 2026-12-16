'use strict';

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const subtle = globalThis.crypto.subtle;
const te = new TextEncoder();

let passed = 0;
let failed = 0;
let BASE = (process.argv[2] || '').replace(/\/+$/, '');

function ok(name, extra) {
  passed++;
  console.log(`  \x1b[32m✓\x1b[0m ${name}${extra ? ` \x1b[90m${extra}\x1b[0m` : ''}`);
}
function ng(name, detail) {
  failed++;
  console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail}`);
}
function section(t) { console.log(`\n\x1b[1m${t}\x1b[0m`); }
function assert(cond, name, detail) {
  cond ? ok(name) : ng(name, detail || '条件を満たしませんでした');
  if (!cond) throw new Error(`中断: ${name}`);
}

const b64 = (bytes) => Buffer.from(bytes).toString('base64');
const unb64 = (s) => new Uint8Array(Buffer.from(String(s).replace(/-/g, '+').replace(/_/g, '/'), 'base64'));

function rand(n) {
  const out = new Uint8Array(n);
  globalThis.crypto.getRandomValues(out);
  return out;
}

const sha256 = async (bytes) => new Uint8Array(await subtle.digest('SHA-256', bytes));

async function pbkdf2(passwordBytes, saltBytes, iterations) {
  const base = await subtle.importKey('raw', passwordBytes, 'PBKDF2', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits(
    { name: 'PBKDF2', hash: 'SHA-256', salt: saltBytes, iterations }, base, 256));
}

async function hkdf(ikm, salt, info) {
  const base = await subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits(
    { name: 'HKDF', hash: 'SHA-256', salt, info: te.encode(info) }, base, 256));
}

const aesKey = (raw, usages) =>
  subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, usages || ['encrypt', 'decrypt']);

async function seal(rawKey, plainBytes) {
  const iv = rand(12);
  const ct = new Uint8Array(await subtle.encrypt(
    { name: 'AES-GCM', iv }, await aesKey(rawKey, ['encrypt']), plainBytes));
  return { iv: b64(iv), ct: b64(ct) };
}

async function unseal(rawKey, sealed) {
  return new Uint8Array(await subtle.decrypt(
    { name: 'AES-GCM', iv: unb64(sealed.iv) }, await aesKey(rawKey, ['decrypt']), unb64(sealed.ct)));
}

async function deriveAccountKeys(email, password, iterations) {
  const salt = await sha256(te.encode('kagi|v1|' + email.trim().toLowerCase()));
  const prk = await pbkdf2(te.encode(password), salt, iterations);
  return {
    authKey: b64(await hkdf(prk, salt, 'kagi-auth')),
    masterKey: await hkdf(prk, salt, 'kagi-master'),
  };
}

const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
const FIXUPS = { 0: 'O', 1: 'I', 8: 'B', 9: 'G' };
const RECOVERY_ITERATIONS = 120000;

function base32Encode(bytes) {
  let out = '';
  let buffer = 0;
  let bits = 0;
  for (let i = 0; i < bytes.length; i++) {
    buffer = (buffer << 8) | bytes[i];
    bits += 8;
    while (bits >= 5) { out += B32[(buffer >>> (bits - 5)) & 31]; bits -= 5; }
  }
  if (bits > 0) out += B32[(buffer << (5 - bits)) & 31];
  return out;
}

const generateRecoveryCode = () => base32Encode(rand(20));

function normalizeRecoveryCode(input) {
  const upper = String(input || '').toUpperCase();
  let out = '';
  for (let i = 0; i < upper.length; i++) {
    const ch = upper[i];
    const fixed = Object.prototype.hasOwnProperty.call(FIXUPS, ch) ? FIXUPS[ch] : ch;
    if (B32.indexOf(fixed) >= 0) out += fixed;
  }
  return out;
}

const formatRecoveryCode = (code) =>
  (normalizeRecoveryCode(code).match(/.{1,4}/g) || []).join('-');

async function deriveRecoveryKeys(email, code, iterations = RECOVERY_ITERATIONS) {
  const salt = await sha256(te.encode('kagi-recovery|v1|' + email.trim().toLowerCase()));
  const prk = await pbkdf2(te.encode(normalizeRecoveryCode(code)), salt, iterations);
  return {
    authKey: b64(await hkdf(prk, salt, 'kagi-recovery-auth')),
    wrapKey: await hkdf(prk, salt, 'kagi-recovery-wrap'),
  };
}

async function api(method, p, { body, token, raw } = {}) {
  const h = {};
  if (token) h.authorization = `Bearer ${token}`;
  let payload = body;
  if (body !== undefined) { h['content-type'] = 'application/json'; payload = JSON.stringify(body); }
  const res = await fetch(`${BASE}${p}`, { method, headers: h, body: payload });
  if (raw) return res;
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch {}
  return { status: res.status, ok: res.ok, json, text };
}

async function startTestServer() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-recovery-'));
  const configFile = path.join(dir, 'config.json');
  const port = 8700 + Math.floor(Math.random() * 90);
  fs.writeFileSync(configFile, JSON.stringify({
    port,
    host: '127.0.0.1',
    mail: { mode: 'dev' },
    requireEmailVerification: true,
    registrationOpen: true,
    rateLimit: { authPerMinute: 500, registerPerHour: 1000 },
    powBits: 0,
  }, null, 2));

  const child = spawn(process.execPath, ['index.js'], {
    cwd: path.join(__dirname, '..'),
    env: Object.assign({}, process.env, {
      KAGI_CONFIG: configFile,
      KAGI_DATA_DIR: path.join(dir, 'data'),
      KAGI_PORT: String(port),
    }),
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  child.stdout.resume();
  child.stderr.on('data', (b) => process.stderr.write(`[server] ${b}`));

  BASE = `http://127.0.0.1:${port}`;
  for (let i = 0; i < 60; i++) {
    try {
      const res = await fetch(`${BASE}/api/health`);
      if (res.ok) break;
    } catch {}
    await new Promise((r) => setTimeout(r, 200));
  }
  return {
    port,
    stop() {
      try { child.kill(); } catch {}
      try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
    },
  };
}

async function main() {
  const stamp = Date.now();
  const email = `recovery${stamp}@example.com`;
  const oldPassword = 'Old-Pass-1234!';
  const newPassword = 'Brand-New-Pass-5678!';

  console.log(`\n\x1b[1mKagi 回復キーの通し確認\x1b[0m  →  ${BASE}`);

  section('1. 入力の揺れを吸収する');
  const code = generateRecoveryCode();
  assert(code.length === 32, '回復キーは 32 文字', `len=${code.length}`);
  const pretty = formatRecoveryCode(code);
  assert(pretty.split('-').length === 8, '4 文字ずつ 8 組で表示できる', pretty);
  assert(normalizeRecoveryCode(pretty.toLowerCase()) === code,
    '小文字・ハイフン入りでも同じ値に戻る');
  assert(normalizeRecoveryCode('0O 1I 8B') === 'OOIIBB',
    '0/1/8 の打ち間違いを O/I/B に寄せる');

  section('2. 登録時に回復キーを預ける');
  const params = await api('POST', '/api/auth/params', { body: { email } });
  const iterations = params.json.iterations;
  const keys = await deriveAccountKeys(email, oldPassword, iterations);
  const dek = rand(32);

  const recovery = await deriveRecoveryKeys(email, code);
  const reg = await api('POST', '/api/auth/register', {
    body: {
      email,
      authKey: keys.authKey,
      wrappedDek: await seal(keys.masterKey, dek),
      recoveryAuthKey: recovery.authKey,
      recoveryWrappedDek: await seal(recovery.wrapKey, dek),
      recoveryKdf: { version: 1, iterations: RECOVERY_ITERATIONS },
    },
  });
  assert(reg.status === 201, 'POST /api/auth/register', JSON.stringify(reg.json));

  await api('GET', reg.json.devVerifyLink.replace(BASE, ''), { raw: true });
  const login = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(login.ok, 'ログインできる');
  assert(login.json.hasRecoveryKey === true, 'ログイン応答が回復キーありと答える');
  const token = login.json.token;

  const secret = { title: '取り戻したいメモ', body: '回復キーで開けること' };
  const noteId = base32Encode(rand(10));
  const put = await api('PUT', `/api/records/${noteId}`, {
    token,
    body: Object.assign({ type: 'note' }, await seal(dek, te.encode(JSON.stringify(secret)))),
  });
  assert(put.ok, 'メモを 1 件置く', JSON.stringify(put.json));

  section('3. 回復キーを持たない相手には何も渡らない');
  const wrongCode = generateRecoveryCode();
  const wrongKeys = await deriveRecoveryKeys(email, wrongCode);
  const wrongBegin = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: wrongKeys.authKey },
  });
  assert(wrongBegin.status === 401, 'キー違いは 401', `status=${wrongBegin.status}`);
  assert(!wrongBegin.json.recoveryWrappedDek, '包まれた鍵は返らない');

  const unknown = await api('POST', '/api/auth/recovery/begin', {
    body: { email: `nobody${stamp}@example.com`, recoveryAuthKey: wrongKeys.authKey },
  });
  assert(unknown.status === 401 && unknown.json.error === wrongBegin.json.error,
    '存在しないアカウントも同じ答えになる（有無を漏らさない）',
    `${unknown.status} ${JSON.stringify(unknown.json)}`);

  section('4. 回復キーでパスワードをやり直す');
  const begin = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: recovery.authKey },
  });
  assert(begin.ok && begin.json.recoveryWrappedDek, 'POST /api/auth/recovery/begin');
  assert(begin.json.recoveryKdf.iterations === RECOVERY_ITERATIONS,
    '反復回数が記録どおり返る', JSON.stringify(begin.json.recoveryKdf));

  const recoveredDek = await unseal(recovery.wrapKey, begin.json.recoveryWrappedDek);
  assert(Buffer.compare(Buffer.from(dek), Buffer.from(recoveredDek)) === 0,
    '回復キーで DEK を取り出せる');

  const nextKeys = await deriveAccountKeys(email, newPassword, iterations);
  const nextCode = generateRecoveryCode();
  const nextRecovery = await deriveRecoveryKeys(email, nextCode);

  const brokenFinish = await api('POST', '/api/auth/recovery/finish', {
    body: {
      email,
      recoveryAuthKey: recovery.authKey,
      newAuthKey: nextKeys.authKey,
      wrappedDek: { iv: 'x', ct: 'y' },
    },
  });
  assert(brokenFinish.status === 400, '包んだ鍵が壊れた回復は 400', `status=${brokenFinish.status}`);
  const halfRecovery = await api('POST', '/api/auth/recovery/finish', {
    body: {
      email,
      recoveryAuthKey: recovery.authKey,
      newAuthKey: nextKeys.authKey,
      wrappedDek: await seal(nextKeys.masterKey, recoveredDek),
      recoveryWrappedDek: await seal(nextRecovery.wrapKey, recoveredDek),
    },
  });
  assert(halfRecovery.status === 400, '回復キーの片方だけの差し替えは 400', `status=${halfRecovery.status}`);
  const stillOld = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(stillOld.ok, '弾かれた後も元のパスワードで入れる（何も書き換わっていない）', `status=${stillOld.status}`);
  const stillDek = await unseal(keys.masterKey, stillOld.json.wrappedDek);
  assert(Buffer.compare(Buffer.from(dek), Buffer.from(stillDek)) === 0, '元のパスワードで DEK も開ける');

  const finish = await api('POST', '/api/auth/recovery/finish', {
    body: {
      email,
      recoveryAuthKey: recovery.authKey,
      newAuthKey: nextKeys.authKey,
      wrappedDek: await seal(nextKeys.masterKey, recoveredDek),
      recoveryWrappedDek: await seal(nextRecovery.wrapKey, recoveredDek),
      newRecoveryAuthKey: nextRecovery.authKey,
      recoveryKdf: { version: 1, iterations: RECOVERY_ITERATIONS },
    },
  });
  assert(finish.ok && finish.json.token, 'POST /api/auth/recovery/finish', JSON.stringify(finish.json));

  section('5. 元のパスワードと元の回復キーは通らなくなる');
  const oldLogin = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(oldLogin.status === 401, '古いパスワードでは入れない', `status=${oldLogin.status}`);

  const oldToken = await api('GET', '/api/auth/me', { token });
  assert(oldToken.status === 401, '他の端末のログインも切れている', `status=${oldToken.status}`);

  const oldRecovery = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: recovery.authKey },
  });
  assert(oldRecovery.status === 401, '使った回復キーはもう通らない', `status=${oldRecovery.status}`);

  section('6. 中身がそのまま読める');
  const newLogin = await api('POST', '/api/auth/login', {
    body: { email, authKey: nextKeys.authKey },
  });
  assert(newLogin.ok, '新しいパスワードでログインできる');
  const dekAgain = await unseal(nextKeys.masterKey, newLogin.json.wrappedDek);
  assert(Buffer.compare(Buffer.from(dek), Buffer.from(dekAgain)) === 0,
    'DEK は変わっていない');

  const records = await api('GET', '/api/records', { token: newLogin.json.token });
  const found = (records.json.items || []).find((r) => r.id === noteId);
  assert(!!found, '置いたメモが残っている', JSON.stringify(records.json).slice(0, 200));
  const readBack = JSON.parse(new TextDecoder().decode(await unseal(dekAgain, found)));
  assert(readBack.title === secret.title, '回復後も本文を復号できる', JSON.stringify(readBack));

  const brokenChange = await api('POST', '/api/auth/password', {
    token: newLogin.json.token,
    body: { currentAuthKey: nextKeys.authKey, newAuthKey: keys.authKey, wrappedDek: { iv: 'x', ct: 'y' } },
  });
  assert(brokenChange.status === 400, '包んだ鍵が壊れたパスワード変更は 400', `status=${brokenChange.status}`);
  const afterBroken = await api('POST', '/api/auth/login', { body: { email, authKey: nextKeys.authKey } });
  assert(afterBroken.ok, '弾かれた後も今のパスワードで入れる', `status=${afterBroken.status}`);

  section('7. 新しい回復キーが使える');
  const begin2 = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: nextRecovery.authKey },
  });
  assert(begin2.ok, '差し替えた回復キーで引き出せる');
  const dek3 = await unseal(nextRecovery.wrapKey, begin2.json.recoveryWrappedDek);
  assert(Buffer.compare(Buffer.from(dek), Buffer.from(dek3)) === 0,
    '同じ DEK が取り出せる');

  section('8. ログイン中に作り直す / やめる');
  const t = newLogin.json.token;
  const thirdCode = generateRecoveryCode();
  const thirdRecovery = await deriveRecoveryKeys(email, thirdCode);
  const thirdWrapped = await seal(thirdRecovery.wrapKey, dekAgain);

  const noPw = await api('POST', '/api/auth/recovery/set', {
    token: t,
    body: { recoveryAuthKey: thirdRecovery.authKey, recoveryWrappedDek: thirdWrapped },
  });
  assert(noPw.status === 401, 'パスワード無しの作り直しは 401', `status=${noPw.status}`);
  const noPwDel = await api('POST', '/api/auth/recovery/remove', { token: t, body: {} });
  assert(noPwDel.status === 401, 'パスワード無しの取り消しは 401', `status=${noPwDel.status}`);

  const set = await api('POST', '/api/auth/recovery/set', {
    token: t,
    body: {
      authKey: nextKeys.authKey,
      recoveryAuthKey: thirdRecovery.authKey,
      recoveryWrappedDek: await seal(thirdRecovery.wrapKey, dekAgain),
      recoveryKdf: { version: 1, iterations: RECOVERY_ITERATIONS },
    },
  });
  assert(set.ok, 'POST /api/auth/recovery/set', JSON.stringify(set.json));

  const status = await api('POST', '/api/auth/login', { body: { email, authKey: nextKeys.authKey } });
  assert(status.ok && status.json.hasRecoveryKey === true, 'ログイン時に回復キーありと分かる');

  const prevGone = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: nextRecovery.authKey },
  });
  assert(prevGone.status === 401, '作り直すと前のキーは無効になる', `status=${prevGone.status}`);

  const del = await api('POST', '/api/auth/recovery/remove', {
    token: t, body: { authKey: nextKeys.authKey },
  });
  assert(del.ok, 'POST /api/auth/recovery/remove', JSON.stringify(del.json));
  const status2 = await api('POST', '/api/auth/login', { body: { email, authKey: nextKeys.authKey } });
  assert(status2.json.hasRecoveryKey === false, '取り消すと未登録になる');
  const afterDelete = await api('POST', '/api/auth/recovery/begin', {
    body: { email, recoveryAuthKey: thirdRecovery.authKey },
  });
  assert(afterDelete.status === 401, '取り消した後は回復できない', `status=${afterDelete.status}`);

  section('9. 総当たりは止まる');
  let blocked = false;
  for (let i = 0; i < 8; i++) {
    const probe = await deriveRecoveryKeys(email, generateRecoveryCode(), 1000);
    const r = await api('POST', '/api/auth/recovery/begin', {
      body: { email, recoveryAuthKey: probe.authKey },
    });
    if (r.status === 429) { blocked = true; break; }
  }
  assert(blocked, '続けて外すと 429 で止められる');

  section('10. 後片付け');
  const cleanup = await api('POST', '/api/auth/delete-account', {
    token: t, body: { authKey: nextKeys.authKey },
  });
  assert(cleanup.ok, 'テスト用アカウントを削除', JSON.stringify(cleanup.json));
}

(async () => {
  let server = null;
  if (!BASE) {
    process.stdout.write('検証用サーバーを起動しています…\n');
    server = await startTestServer();
  }
  try {
    await main();
  } catch (err) {
    console.log(`\n\x1b[31m中断: ${err.message}\x1b[0m`);
  } finally {
    if (server) server.stop();
  }
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exit(failed ? 1 : 0);
})();
