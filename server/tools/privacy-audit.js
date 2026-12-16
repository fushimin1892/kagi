'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { startTestServer } = require('./test-server');
const { Store } = require('../lib/store');

const subtle = globalThis.crypto.subtle;
const te = new TextEncoder();
let passed = 0;
let failed = 0;
const notes = [];
const ok = (name, extra) => { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}${extra ? ` \x1b[90m${extra}\x1b[0m` : ''}`); };
const ng = (name, detail) => { failed++; console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`); };
const check = (cond, name, detail) => (cond ? ok(name, typeof detail === 'string' && cond ? detail : undefined) : ng(name, detail));
const info = (text) => { notes.push(text); console.log(`  \x1b[33m・\x1b[0m ${text}`); };
const section = (t) => console.log(`\n\x1b[1m${t}\x1b[0m`);

const b64 = (b) => Buffer.from(b).toString('base64');
const unb64 = (s) => new Uint8Array(Buffer.from(String(s), 'base64'));
function rand(n) {
  const out = new Uint8Array(n);
  for (let o = 0; o < n; o += 65536) globalThis.crypto.getRandomValues(out.subarray(o, Math.min(o + 65536, n)));
  return out;
}
async function pbkdf2(pw, salt, iterations) {
  const base = await subtle.importKey('raw', pw, 'PBKDF2', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations }, base, 256));
}
async function hkdf(ikm, salt, infoText) {
  const base = await subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info: te.encode(infoText) }, base, 256));
}
const aes = (raw, u) => subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, u);
async function seal(key, plain) {
  const iv = rand(12);
  return { iv: b64(iv), ct: b64(new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv }, await aes(key, ['encrypt']), plain))) };
}
async function unseal(key, s) {
  return new Uint8Array(await subtle.decrypt({ name: 'AES-GCM', iv: unb64(s.iv) }, await aes(key, ['decrypt']), unb64(s.ct)));
}
const sealJson = (k, o) => seal(k, te.encode(JSON.stringify(o)));
async function accountKeys(email, password, iterations) {
  const salt = new Uint8Array(await subtle.digest('SHA-256', te.encode('kagi|v1|' + email.toLowerCase())));
  const prk = await pbkdf2(te.encode(password), salt, iterations);
  return { salt, authKey: b64(await hkdf(prk, salt, 'kagi-auth')), masterKey: await hkdf(prk, salt, 'kagi-master') };
}
async function recoveryKeys(email, code) {
  const salt = new Uint8Array(await subtle.digest('SHA-256', te.encode('kagi-recovery|v1|' + email.toLowerCase())));
  const prk = await pbkdf2(te.encode(code), salt, 120000);
  return { authKey: b64(await hkdf(prk, salt, 'kagi-recovery-auth')), wrapKey: await hkdf(prk, salt, 'kagi-recovery-wrap') };
}
function chunkNonce(fileNonce, i) {
  const n = new Uint8Array(12);
  n.set(fileNonce, 0);
  new DataView(n.buffer).setUint32(8, i, false);
  return n;
}

function walk(dir, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const name of fs.readdirSync(dir)) {
    const p = path.join(dir, name);
    const st = fs.statSync(p);
    if (st.isDirectory()) walk(p, out); else out.push(p);
  }
  return out;
}

function findMarker(buf, marker) {
  const raw = Buffer.from(marker, 'utf8');
  if (buf.includes(raw)) return 'そのまま';
  const text = buf.toString('latin1');
  for (let shift = 0; shift < 3; shift++) {
    const padded = Buffer.concat([Buffer.alloc(shift), raw]);
    const enc = padded.toString('base64');
    const start = shift === 0 ? 0 : Math.ceil((shift * 4) / 3) + 1;
    const core = enc.slice(start, enc.length - 4);
    if (core.length >= 8 && text.includes(core)) return 'base64';
  }
  if (text.includes(raw.toString('hex'))) return '16進';
  return null;
}

function entropy(buf) {
  const counts = new Array(256).fill(0);
  for (const b of buf) counts[b]++;
  let h = 0;
  for (const c of counts) if (c) { const p = c / buf.length; h -= p * Math.log2(p); }
  return h;
}

const SIGNATURES = [
  ['MP4/MOV', (b) => b.indexOf(Buffer.from('ftyp')) >= 0 && b.indexOf(Buffer.from('ftyp')) < 64],
  ['WebM/MKV', (b) => b[0] === 0x1a && b[1] === 0x45 && b[2] === 0xdf && b[3] === 0xa3],
  ['JPEG', (b) => b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff],
  ['PNG', (b) => b.slice(0, 4).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47]))],
];
const sniff = (b) => (SIGNATURES.find(([, t]) => t(b)) || [null])[0];

async function partA() {
  section('A. 目印入りのデータを預けて、サーバーの持ち物を丸ごと調べる（使い捨てサーバー）');
  const srv = await startTestServer();
  const base = srv.base;
  const call = async (method, p, body, token, headers = {}) => {
    const h = Object.assign({}, headers);
    if (token) h.authorization = `Bearer ${token}`;
    let payload = body;
    if (body !== undefined && !(body instanceof Uint8Array)) { h['content-type'] = 'application/json'; payload = JSON.stringify(body); }
    const res = await fetch(base + p, { method, headers: h, body: payload });
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch {}
    return { status: res.status, json, text };
  };

  const M = {
    note: 'AUDIT-NOTE-病院の予約メモ',
    event: 'AUDIT-EVENT-面談の予定',
    file: 'AUDIT-FILENAME-家族旅行',
    video: 'AUDIT-VIDEO-CONTENT-MARKER',
    thumb: 'AUDIT-THUMB-MARKER',
    label: 'AUDIT-SHARE-MEMO',
    sharePw: 'AUDIT-share-pw-5531',
  };
  const email = `audit${Date.now()}@example.com`;
  const password = 'Audit-Pass-2026!x';

  try {
    const params = (await call('POST', '/api/auth/params', { email })).json;
    const keys = await accountKeys(email, password, params.iterations);
    const dek = rand(32);
    const recoveryCode = Array.from(rand(32), (b) => 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'[b & 31]).join('');
    const recovery = await recoveryKeys(email, recoveryCode);
    const reg = await call('POST', '/api/auth/register', {
      email, authKey: keys.authKey, wrappedDek: await seal(keys.masterKey, dek),
      recoveryAuthKey: recovery.authKey, recoveryWrappedDek: await seal(recovery.wrapKey, dek),
      recoveryKdf: { version: 1, iterations: 120000 },
    });
    await fetch(reg.json.devVerifyLink);
    const token = (await call('POST', '/api/auth/login', { email, authKey: keys.authKey, device: 'audit' })).json.token;

    await call('PUT', '/api/records/auditnote0001', Object.assign({ type: 'note' }, await sealJson(dek, { title: M.note, body: M.note + ' 本文' })), token);
    await call('PUT', '/api/records/auditevent001', Object.assign({ type: 'event' }, await sealJson(dek, { title: M.event, date: '2026-10-01' })), token);

    const CHUNK = 1048576;
    const header = Buffer.concat([Buffer.from([0, 0, 0, 0x20]), Buffer.from('ftypisom'), Buffer.alloc(20)]);
    const body = Buffer.alloc(2.5 * CHUNK);
    for (let o = 0; o < body.length; o += 4096) body.write(M.video, o);
    const plain = Buffer.concat([header, body]);
    const fileKey = rand(32);
    const fileNonce = rand(8);
    const init = (await call('POST', '/api/videos/init', { chunkSize: CHUNK, totalSize: plain.length, nonce: b64(fileNonce) }, token)).json;
    const fk = await aes(fileKey, ['encrypt']);
    for (let i = 0; i * CHUNK < plain.length; i++) {
      const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv: chunkNonce(fileNonce, i) }, fk, plain.subarray(i * CHUNK, (i + 1) * CHUNK)));
      await call('PUT', `/api/videos/${init.videoId}/chunk`, ct, token, { 'x-chunk-index': String(i), 'content-type': 'application/octet-stream' });
    }
    const jpeg = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.from(M.thumb), rand(3000)]);
    const fin = await call('POST', `/api/videos/${init.videoId}/finish`, {
      meta: await sealJson(dek, { name: `${M.file}.mp4`, mime: 'video/mp4', size: plain.length }),
      wrappedKey: await seal(dek, fileKey),
      thumb: await seal(dek, jpeg),
    }, token);
    check(fin.status === 200, '目印入りのメモ・予定・動画・サムネイルを、アプリと同じ手順で暗号化して預けた');

    const secret = b64(rand(16));
    const shareSalt = rand(16);
    const shareKey = await pbkdf2(te.encode(M.sharePw + '\0' + secret), shareSalt, 150000);
    const share = await call('POST', '/api/shares', {
      items: [{ videoId: init.videoId, wrappedKey: await seal(shareKey, fileKey), nameCt: await sealJson(shareKey, { name: `${M.file}.mp4` }) }],
      kdf: { salt: b64(shareSalt), iterations: 150000 },
      label: M.label,
      labelCt: await sealJson(dek, { label: M.label }),
    }, token);
    check(share.status === 201, '共有リンク（パスワード・メモ付き）を作った');

    await call('POST', '/api/support/delete-request', { email });
    await new Promise((r) => setTimeout(r, 400));

    const root = path.dirname(srv.dataDir);
    const files = walk(root);
    const everything = files.map((f) => ({ f: path.relative(root, f), buf: fs.readFileSync(f) }));
    everything.push({ f: '(サーバーのログ)', buf: Buffer.from(srv.log(), 'utf8') });
    console.log(`  調べたもの: ${everything.length} 個（DB・動画ファイル・設定・送信メール・ログ）`);

    const leaks = (marker) => everything
      .map(({ f, buf }) => ({ f, how: findMarker(buf, marker) }))
      .filter((x) => x.how);
    for (const [key, label] of [['note', 'メモの中身'], ['event', '予定の中身'], ['file', '動画のファイル名'], ['video', '動画の中身'], ['thumb', 'サムネイル画像'], ['label', '共有リンクのメモ'], ['sharePw', '共有リンクのパスワード']]) {
      const hit = leaks(M[key]);
      check(hit.length === 0, `${label}のテスト用目印が保存物・ログに無い（平文・base64・16進）`, hit.map((h) => `${h.f}（${h.how}）`).join(', '));
    }
    check(leaks(secret).length === 0 && leaks(secret.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')).length === 0,
      '共有リンクの「#」以降の秘密がテスト用サーバーの保存物・ログに無い');
    check(leaks(password).length === 0, 'ログインのパスワードがテスト用サーバーの保存物・ログに無い');
    check(leaks(recoveryCode).length === 0, '回復コードがテスト用サーバーの保存物・ログに無い');
    const privateKeys = [keys.masterKey, dek, fileKey, recovery.wrapKey];
    check(privateKeys.every((key) => everything.every(({ buf }) =>
      !buf.includes(Buffer.from(key)) && !buf.includes(Buffer.from(b64(key))) && !buf.includes(Buffer.from(Buffer.from(key).toString('hex'))))),
    'マスター鍵・データ鍵・動画鍵・回復用ラップ鍵の生値が保存物・ログに無い');

    const videoFiles = everything.filter(({ f }) => f.includes(`videos${path.sep}`));
    const bin = videoFiles.find(({ f }) => f.includes(init.videoId));
    check(bin && !sniff(bin.buf), '保存された動画ファイルは MP4 などの形をしていない（先頭を見ても形式が分からない）');
    const h = bin ? entropy(bin.buf) : 0;
    check(h > 7.99, 'テスト動画の暗号文は高いバイト分布エントロピーを持つ（安全性の証明ではない）', `エントロピー ${h.toFixed(4)} / 8`);
    check(bin && bin.buf.length === plain.length + Math.ceil(plain.length / CHUNK) * 16,
      '動画暗号文のサイズは平文 + 16 バイト × チャンク数に一致する');

    section('A-2. サーバーにあるものだけで鍵を開けられるか');
    const db = Store.readAll(srv.dataDir);
    // 点検用のアカウントは 1 つだけ（サーバーはメールアドレスを持たないので、それでは探せない）
    const user = Object.values(db.users)[0];
    const video = db.videos[init.videoId];
    const storedKeys = Object.keys(user).filter((k) => /key|hash|dek|wrap/i.test(k));
    info(`サーバーが持つ鍵まわりの項目: ${storedKeys.join(', ')}（どれも「包まれた鍵」か「照合用のハッシュ」）`);
    const tries = [];
    for (const k of storedKeys) {
      const v = user[k];
      if (typeof v === 'string') tries.push(unb64(v.split('$').pop()).subarray(0, 32));
    }
    tries.push(new Uint8Array(32), unb64(video.nonce).subarray(0, 8));
    let opened = false;
    for (const cand of tries) {
      if (cand.length !== 32) continue;
      try { await unseal(cand, user.wrappedDek); opened = true; } catch {}
    }
    check(!opened, 'サーバーに保存された値（照合用ハッシュなど）をそのまま鍵にしても開かない');
    let authOpened = false;
    try { await unseal(unb64(keys.authKey), user.wrappedDek); authOpened = true; } catch {}
    check(!authOpened, 'ログイン時にサーバーへ送る認証キーはデータ鍵を復号できない');
    let recoveryAuthOpened = false;
    try { await unseal(unb64(recovery.authKey), user.recoveryWrappedDek); recoveryAuthOpened = true; } catch {}
    check(!recoveryAuthOpened, '回復時にサーバーへ送る認証キーはデータ鍵を復号できない');
    const recovered = await unseal(recovery.wrapKey, user.recoveryWrappedDek);
    check(Buffer.from(recovered).equals(Buffer.from(dek)), '回復コード由来のラップ鍵で同じデータ鍵を復元できる');

    const guesses = ['password', '12345678', 'qwerty123', 'Password1!', email.split('@')[0], 'kagi2026', 'iloveyou', 'Audit-Pass-2026'];
    const t0 = Date.now();
    let cracked = false;
    for (const g of guesses) {
      const k = await accountKeys(email, g, params.iterations);
      try { await unseal(k.masterKey, user.wrappedDek); cracked = true; } catch {}
    }
    const perGuess = (Date.now() - t0) / guesses.length;
    check(!cracked, `用意した不正解パスワード ${guesses.length} 件では復号されない（総当たり耐性の証明ではない）`);
    const real = await accountKeys(email, password, params.iterations);
    const dekBack = await unseal(real.masterKey, user.wrappedDek);
    const note = db.records.auditnote0001;
    const noteBack = JSON.parse(new TextDecoder().decode(await unseal(dekBack, note)));
    check(noteBack.title === M.note, '正しいパスワードからデータ鍵と元のテストメモを復元できる');
    info(`この PC での試行時間は平均 ${perGuess.toFixed(0)} ms（PBKDF2 ${params.iterations} 回）。GPU 等への外挿はしません。` +
      '弱いパスワードは保存された暗号文からオフラインで推測され得ます。');
    info('本点検はテスト入力・保存物と暗号の相互運用を検証します。配信コード改ざん、解除済み端末、全ての漏えい経路を証明するものではありません。');

    section('A-3. 管理者アプリ（/admin）から見えるもの');
    const cfg = JSON.parse(fs.readFileSync(path.join(root, 'config.json'), 'utf8'));
    const H = { 'x-admin-token': cfg.adminToken };
    const [ov, us, sh] = await Promise.all(['overview', 'users', 'shares']
      .map((p) => call('GET', `/api/admin/${p}`, undefined, undefined, H)));
    const adminText = [ov.text, us.text, sh.text].join('\n');
    const adminLeak = Object.entries(M).filter(([, m]) => adminText.includes(m)).map(([k]) => k);
    check(adminLeak.length === 0, '管理者アプリの応答に、メモ・予定・動画・ファイル名・共有メモは出ない', adminLeak.join(', '));
    const u = us.json.items[0];
    info(`管理者に見えるアカウント情報: ${Object.keys(u).join(', ')}`);
    info(`管理者に見える共有リンク情報: ${Object.keys(sh.json.items[0] || {}).join(', ')}`);
    const shareTokens = Object.keys(db.shares || {});
    check(shareTokens.length > 0 && !shareTokens.some((t) => adminText.includes(t)),
      '管理者アプリの応答に、共有リンクそのもの（URL の一部）は出ない（戻せない印だけ）');
    check(!adminText.includes(email), '管理者アプリの応答に、メールアドレスは出ない');
  } finally {
    srv.stop();
  }
}

function partB() {
  section('B. 本番サーバーのデータ（読むだけ・中身は開かない・個人情報は表示しない）');
  const dataDir = require('../lib/home').DATA_DIR;
  const db = Store.readAll(dataDir);
  if (!db) { info('本番のデータがありません'); return; }

  const bins = walk(path.join(dataDir, 'videos'));
  let typed = 0;
  let lowEntropy = 0;
  let checkedBytes = 0;
  for (const f of bins) {
    const fd = fs.openSync(f, 'r');
    const buf = Buffer.alloc(Math.min(1024 * 1024, fs.fstatSync(fd).size));
    fs.readSync(fd, buf, 0, buf.length, 0);
    fs.closeSync(fd);
    checkedBytes += buf.length;
    if (sniff(buf)) typed++;
    if (buf.length >= 4096 && entropy(buf) < 7.99) lowEntropy++;
  }
  check(typed === 0, `保存されている動画ファイル ${bins.length} 個に、MP4・WebM・JPEG などの形をしたものは無い`, `${typed} 個が形式の分かる状態`);
  check(lowEntropy === 0, `動画ファイルは全部、乱数と見分けがつかない（先頭 1MB ずつ・計 ${(checkedBytes / 1048576).toFixed(0)}MB を調べた）`, `${lowEntropy} 個が怪しい`);

  const records = Object.values(db.records || {});
  const extra = records.filter((r) => Object.keys(r).some((k) => !['id', 'userId', 'type', 'iv', 'ct', 'updatedAt', 'createdAt', 'deleted'].includes(k)));
  check(extra.length === 0, `メモ・予定 ${records.length} 件は、暗号文（iv/ct）と日時・種類だけ`, `${extra.length} 件に余計な項目`);

  const videos = Object.values(db.videos || {});
  const vKeys = new Set(videos.flatMap((v) => Object.keys(v)));
  const sealedOk = videos.every((v) => !v.meta || (v.meta.iv && v.meta.ct));
  check(sealedOk, `動画 ${videos.length} 本のファイル名・形式は暗号文（meta）`);
  const withThumb = videos.filter((v) => v.thumb).length;
  check(videos.every((v) => !v.thumb || (v.thumb.iv && v.thumb.ct)), `サムネイル ${withThumb} 枚はすべて暗号文`);
  info(`動画ごとにサーバーが平文で持つ項目: ${[...vKeys].filter((k) => !['meta', 'wrappedKey', 'thumb'].includes(k)).join(', ')}`);

  const shares = Object.values(db.shares || {});
  const plainLabels = shares.filter((s) => typeof s.label === 'string' && s.label.length > 0).length;
  check(plainLabels === 0, `共有リンク ${shares.length} 件に、平文のメモは残っていない`, `${plainLabels} 件に平文のメモ（サーバー再起動で消えます）`);

  const users = Object.values(db.users || {});
  const sessions = Object.values(db.sessions || {});
  info(`平文で見えるもの: メールアドレス ${users.length} 件、登録日・最終ログイン日時、ログイン中の端末の種類（例 android / 機種名）${sessions.filter((s) => s.device).length} 件、動画の本数・大きさ・日時、共有リンクの閲覧回数・期限`);
  const support = walk(path.join(dataDir, 'support'));
  check(support.length === 0, '削除申請の本人確認画像は無い（削除は本人のメールのリンクで行う）', `${support.length} 枚`);

  const logs = ['server.log', 'server.log.1'].map((n) => path.join(dataDir, n)).filter((p) => fs.existsSync(p));
  const logText = logs.map((p) => fs.readFileSync(p, 'utf8')).join('\n');
  const ipLines = logText.split('\n').filter((l) => /\b\d{1,3}(\.\d{1,3}){3}\b/.test(l) && !/192\.168\.|100\.\d+\.|127\.0\.0\.1|0\.0\.0\.0|\b10\.\d+\.|172\.(1[6-9]|2\d|3[01])\.|localhost/.test(l)).length;
  check(ipLines === 0, 'サーバーのログに利用者の IP アドレスは残していない', `${ipLines} 行に IP らしきもの`);
  const mailLeak = users.filter((u) => logText.includes(u.emailLower)).length;
  check(mailLeak === 0, 'サーバーのログにメールアドレスは残していない', `${mailLeak} 人分が出ている`);
  const outbox = walk(path.join(dataDir, 'outbox'));
  check(outbox.length === 0, '送ったメールの控え（宛先・確認リンク）をサーバーに残していない', `data/outbox に ${outbox.length} 通`);
}

(async () => {
  console.log('\n\x1b[1mKagi プライバシー点検\x1b[0m');
  try {
    await partA();
  } catch (err) {
    ng('点検 A が途中で止まりました', err.stack);
  }
  if (process.argv.includes('--include-production')) {
    try {
      partB();
    } catch (err) {
      ng('点検 B が途中で止まりました', err.stack);
    }
  } else {
    info('本番データは読みません。保存物の追加点検は --include-production を明示してください。');
  }
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = failed ? 1 : 0;
})();
