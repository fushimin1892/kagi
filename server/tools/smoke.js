'use strict';

const { startTestServer } = require('./test-server');

let BASE = (process.argv[2] || '').replace(/\/+$/, '');
let testServer = null;
const subtle = globalThis.crypto.subtle;
const te = new TextEncoder();

let passed = 0;
let failed = 0;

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
const b64url = (bytes) => Buffer.from(bytes).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function rand(n) {
  const out = new Uint8Array(n);
  for (let off = 0; off < n; off += 65536) {
    globalThis.crypto.getRandomValues(out.subarray(off, Math.min(off + 65536, n)));
  }
  return out;
}

async function sha256(bytes) {
  return new Uint8Array(await subtle.digest('SHA-256', bytes));
}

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

async function aesKey(raw, usages) {
  return subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, usages || ['encrypt', 'decrypt']);
}

async function seal(rawKey, plainBytes) {
  const iv = rand(12);
  const key = await aesKey(rawKey, ['encrypt']);
  const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv }, key, plainBytes));
  return { iv: b64(iv), ct: b64(ct) };
}

async function unseal(rawKey, sealed) {
  const key = await aesKey(rawKey, ['decrypt']);
  return new Uint8Array(await subtle.decrypt(
    { name: 'AES-GCM', iv: unb64(sealed.iv) }, key, unb64(sealed.ct)));
}

const sealJson = (k, obj) => seal(k, te.encode(JSON.stringify(obj)));
const unsealJson = async (k, s) => JSON.parse(new TextDecoder().decode(await unseal(k, s)));

async function deriveAccountKeys(email, password, iterations) {
  const emailSalt = await sha256(te.encode('kagi|v1|' + email.trim().toLowerCase()));
  const prk = await pbkdf2(te.encode(password), emailSalt, iterations);
  return {
    authKey: b64(await hkdf(prk, emailSalt, 'kagi-auth')),
    masterKey: await hkdf(prk, emailSalt, 'kagi-master'),
  };
}

function chunkNonce(fileNonce, index) {
  const nonce = new Uint8Array(12);
  nonce.set(fileNonce.subarray(0, 8), 0);
  new DataView(nonce.buffer).setUint32(8, index, false);
  return nonce;
}

async function api(method, path, { body, token, headers, raw } = {}) {
  const h = Object.assign({}, headers);
  if (token) h.authorization = `Bearer ${token}`;
  let payload = body;
  if (body !== undefined && !(body instanceof Uint8Array) && typeof body !== 'string') {
    h['content-type'] = 'application/json';
    payload = JSON.stringify(body);
  }
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: payload });
  if (raw) return res;
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch {}
  return { status: res.status, ok: res.ok, json, text, res };
}

async function main() {
  const stamp = Date.now();
  const email = `smoke${stamp}@example.com`;
  const password = 'Test-Pass-9182!';
  const sharePassword = 'share-pw-4821';

  console.log(`\n\x1b[1mKagi 通し確認\x1b[0m  →  ${BASE}\n宛先メール: ${email}`);

  section('1. サーバー疎通');
  const health = await api('GET', '/api/health');
  assert(health.ok && health.json.ok, 'GET /api/health', JSON.stringify(health.json));
  ok('メールモード', health.json.mailMode);

  const params = await api('POST', '/api/auth/params', { body: { email } });
  assert(params.ok && params.json.iterations >= 50000, 'POST /api/auth/params');
  const iterations = params.json.iterations;
  ok('PBKDF2 反復回数', String(iterations));

  section('2. 新規登録 → 確認メール');
  const keys = await deriveAccountKeys(email, password, iterations);
  const dek = rand(32);
  const wrappedDek = await seal(keys.masterKey, dek);
  const reg = await api('POST', '/api/auth/register', {
    body: { email, authKey: keys.authKey, wrappedDek },
  });
  assert(reg.status === 201, 'POST /api/auth/register', JSON.stringify(reg.json));
  assert(!!reg.json.devVerifyLink, '開発モードで確認リンクが返る');
  const regAgain = await api('POST', '/api/auth/register', {
    body: { email, authKey: keys.authKey, wrappedDek },
  });
  assert(regAgain.status === 429 && regAgain.json.error === 'too_soon',
    '確認メールを送った直後に同じアドレスで登録し直しても、メールは連続で送らない', JSON.stringify(regAgain.json));

  const dup = await api('POST', '/api/auth/register', {
    body: { email: 'not-an-email', authKey: keys.authKey, wrappedDek },
  });
  assert(dup.status === 400, '不正なメールは 400 で弾く', `status=${dup.status}`);

  section('3. 確認前のログインは拒否される');
  const early = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(early.status === 403 && early.json.error === 'email_unverified',
    'メール未確認だとログインできない', `status=${early.status} ${JSON.stringify(early.json)}`);

  section('4. 確認リンクを開く');
  const verify = await api('GET', reg.json.devVerifyLink.replace(BASE, ''), { raw: true });
  assert(verify.status === 200, 'GET /verify?token=…', `status=${verify.status}`);
  const verifyHtml = await verify.text();
  assert(verifyHtml.includes('確認しました'), '確認完了ページが表示される');
  const reuse = await api('GET', reg.json.devVerifyLink.replace(BASE, ''), { raw: true });
  assert(reuse.status === 400, '使用済みリンクは無効', `status=${reuse.status}`);

  section('5. ログイン');
  const badPw = await deriveAccountKeys(email, password + 'x', iterations);
  const bad = await api('POST', '/api/auth/login', { body: { email, authKey: badPw.authKey } });
  assert(bad.status === 401, 'パスワード違いは 401', `status=${bad.status}`);

  const login = await api('POST', '/api/auth/login', {
    body: { email, authKey: keys.authKey, remember: true, device: 'smoke-test' },
  });
  assert(login.ok && login.json.token, 'POST /api/auth/login', JSON.stringify(login.json));
  const token = login.json.token;

  const dek2 = await unseal(keys.masterKey, login.json.wrappedDek);
  assert(Buffer.compare(Buffer.from(dek), Buffer.from(dek2)) === 0,
    'サーバーから戻った wrappedDek を自分の鍵で開ける');

  const me = await api('GET', '/api/auth/me', { token });
  assert(me.ok && me.json.user.id && me.json.user.email === '', 'GET /api/auth/me（サーバーはメールアドレスを返さない・持たない）');
  const noAuth = await api('GET', '/api/auth/me');
  assert(noAuth.status === 401, 'トークン無しは 401');

  section('6. メモ / 予定（暗号文のまま保存）');
  const noteId = b64url(rand(12));
  const notePlain = { title: '秘密のメモ', body: '本文はサーバーからは読めない\n改行も保持', tags: ['個人'] };
  const noteSealed = await sealJson(dek2, notePlain);
  const putNote = await api('PUT', `/api/records/${noteId}`, {
    token, body: Object.assign({ type: 'note' }, noteSealed),
  });
  assert(putNote.ok, 'PUT /api/records/:id (メモ)', JSON.stringify(putNote.json));

  const eventId = b64url(rand(12));
  const eventPlain = { title: '通院', date: '2026-10-03', startMin: 600, endMin: 660, memo: '紹介状を持参' };
  const putEvent = await api('PUT', `/api/records/${eventId}`, {
    token, body: Object.assign({ type: 'event' }, await sealJson(dek2, eventPlain)),
  });
  assert(putEvent.ok, 'PUT /api/records/:id (予定)');

  const list = await api('GET', '/api/records', { token });
  assert(list.ok && list.json.items.length === 2, 'GET /api/records で 2 件返る');
  const gotNote = list.json.items.find((i) => i.id === noteId);
  const roundTrip = await unsealJson(dek2, gotNote);
  assert(roundTrip.body === notePlain.body, 'メモ本文が往復して一致する');
  assert(!list.text.includes('秘密のメモ'), 'レスポンス本文に平文が混じっていない');

  const del = await api('DELETE', `/api/records/${eventId}`, { token });
  assert(del.ok && del.json.item.deleted === true && del.json.item.ct === '',
    'DELETE で暗号文が消える');
  const afterDel = await api('GET', '/api/records', { token });
  assert(afterDel.ok && !afterDel.json.items.some((i) => i.id === eventId),
    'DELETE したレコードは墓標も残らず一覧から消える');

  section('7. 動画アップロード（端末側で暗号化）');
  const CHUNK = 1048576;
  const plainVideo = rand(CHUNK * 2 + 12345);
  const fileKeyRaw = rand(32);
  const fileKey = await aesKey(fileKeyRaw, ['encrypt']);
  const fileNonce = rand(8);
  const chunks = Math.ceil(plainVideo.length / CHUNK);

  const init = await api('POST', '/api/videos/init', {
    token, body: { chunkSize: CHUNK, totalSize: plainVideo.length, nonce: b64(fileNonce) },
  });
  assert(init.status === 201 && init.json.chunks === chunks,
    'POST /api/videos/init', JSON.stringify(init.json));
  const videoId = init.json.videoId;

  for (let i = 0; i < chunks; i++) {
    const slice = plainVideo.subarray(i * CHUNK, Math.min((i + 1) * CHUNK, plainVideo.length));
    const ct = new Uint8Array(await subtle.encrypt(
      { name: 'AES-GCM', iv: chunkNonce(fileNonce, i) }, fileKey, slice));
    const up = await api('PUT', `/api/videos/${videoId}/chunk`, {
      token,
      headers: { 'x-chunk-index': String(i), 'content-type': 'text/plain' },
      body: Buffer.from(ct).toString('base64'),
    });
    if (!up.ok) { ng(`チャンク ${i} のアップロード`, JSON.stringify(up.json)); throw new Error('中断'); }
  }
  ok(`${chunks} チャンクをアップロード`, `${(plainVideo.length / 1024 / 1024).toFixed(2)} MB`);

  const badChunk = await api('PUT', `/api/videos/${videoId}/chunk`, {
    token, headers: { 'x-chunk-index': '0', 'content-type': 'text/plain' },
    body: Buffer.from('short').toString('base64'),
  });
  assert(badChunk.status === 400, '長さの違うチャンクは 400 で弾く', `status=${badChunk.status}`);

  const thumbPlain = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff]), Buffer.from('THUMB-PLAIN-MARKER'), rand(2000)]);
  const videoMeta = { name: '家族旅行.mp4', mime: 'video/mp4', size: plainVideo.length, createdAt: Date.now() };
  const finish = await api('POST', `/api/videos/${videoId}/finish`, {
    token,
    body: {
      meta: await sealJson(dek2, videoMeta),
      wrappedKey: await seal(dek2, fileKeyRaw),
      thumb: await seal(dek2, thumbPlain),
    },
  });
  assert(finish.ok, 'POST /api/videos/:id/finish', JSON.stringify(finish.json));

  const videos = await api('GET', '/api/videos', { token });
  assert(videos.ok && videos.json.items.length === 1, 'GET /api/videos');
  assert(!videos.text.includes('家族旅行'), 'ファイル名が平文で出ていない');
  const restoredMeta = await unsealJson(dek2, videos.json.items[0].meta);
  assert(restoredMeta.name === videoMeta.name, 'ファイル名を復号できる');
  const thumbCt = videos.json.items[0].thumb;
  assert(thumbCt && !videos.text.includes('THUMB-PLAIN-MARKER'), 'サムネイルは暗号文で届く');
  assert(Buffer.from(await unseal(dek2, thumbCt)).equals(thumbPlain), 'サムネイルを DEK で復号できる');
  const plainThumb = await api('PUT', `/api/videos/${videoId}/thumb`, {
    token, body: { thumb: thumbPlain.toString('base64') },
  });
  assert(plainThumb.status === 400, '暗号化していないサムネイルは受け付けない', String(plainThumb.status));
  const otherThumb = await api('PUT', `/api/videos/${videoId}/thumb`, {
    body: { thumb: await seal(dek2, thumbPlain) },
  });
  assert(otherThumb.status === 401, 'ログインなしではサムネイルを付けられない', String(otherThumb.status));
  if (testServer) {
    await new Promise((r) => setTimeout(r, 300));
    const { Store } = require('../lib/store');
    // 保存ファイルは暗号化されていることがあるので、中身の確認は読み戻した形で、平文の確認は生のファイルで行う
    const dbText = JSON.stringify(Store.readAll(testServer.dataDir));
    const rawText = Store.readAllText(testServer.dataDir);
    assert(dbText.includes(thumbCt.ct || '') && !dbText.includes('THUMB-PLAIN-MARKER') && !rawText.includes('THUMB-PLAIN-MARKER'),
      'サーバーの保存データにもサムネイルの平文が無い');
  }

  section('8. 動画のダウンロードと復号');
  const dataRes = await api('GET', `/api/videos/${videoId}/data`, { token, raw: true });
  assert(dataRes.status === 200, 'GET /api/videos/:id/data');
  const encrypted = new Uint8Array(await dataRes.arrayBuffer());
  assert(encrypted.length === plainVideo.length + chunks * 16,
    '暗号文のサイズ = 平文 + 16 × チャンク数', `${encrypted.length}`);

  const decKey = await aesKey(await unseal(dek2, videos.json.items[0].wrappedKey), ['decrypt']);
  const restored = Buffer.concat(await Promise.all(Array.from({ length: chunks }, async (_, i) => {
    const start = i * (CHUNK + 16);
    const len = (i === chunks - 1 ? plainVideo.length - i * CHUNK : CHUNK) + 16;
    const plain = await subtle.decrypt(
      { name: 'AES-GCM', iv: chunkNonce(fileNonce, i) }, decKey, encrypted.subarray(start, start + len));
    return Buffer.from(plain);
  })));
  assert(Buffer.compare(restored, Buffer.from(plainVideo)) === 0,
    '復号した動画が元のバイト列と完全一致');

  const rangeRes = await api('GET', `/api/videos/${videoId}/data`, {
    token, raw: true, headers: { Range: `bytes=0-${CHUNK + 15}` },
  });
  assert(rangeRes.status === 206, 'Range リクエストが 206 を返す', `status=${rangeRes.status}`);
  assert((await rangeRes.arrayBuffer()).byteLength === CHUNK + 16, 'Range の長さが正しい');

  section('9. 共有リンク（パスワード + URL の # 以降）');
  const shareSecret = b64url(rand(16));
  const shareSalt = rand(16);
  const SHARE_ITER = 150000;
  const shareKeyRaw = await pbkdf2(
    te.encode(sharePassword + String.fromCharCode(0) + shareSecret), shareSalt, SHARE_ITER);

  const share = await api('POST', `/api/videos/${videoId}/share`, {
    token,
    body: {
      wrappedKey: await seal(shareKeyRaw, await unseal(dek2, videos.json.items[0].wrappedKey)),
      nameCt: await sealJson(shareKeyRaw, { name: videoMeta.name, mime: videoMeta.mime, createdAt: videoMeta.createdAt }),
      kdf: { salt: b64(shareSalt), iterations: SHARE_ITER },
      label: 'テスト共有',
      maxViews: 3,
    },
  });
  assert(share.status === 201 && share.json.urlBase, 'POST /api/videos/:id/share', JSON.stringify(share.json));
  const shareToken = share.json.share.token;
  const shareUrl = `${share.json.urlBase}#${shareSecret}`;
  ok('共有 URL', shareUrl.replace(BASE, ''));

  const page = await api('GET', `/s/${shareToken}`, { raw: true });
  assert(page.status === 200, 'GET /s/:token でページが返る');
  const pageHtml = await page.text();
  assert(pageHtml.includes(shareToken), 'ページに token が埋め込まれている');

  const pub = await api('GET', `/api/s/${shareToken}`);
  assert(pub.ok, 'GET /api/s/:token （ログイン不要）', JSON.stringify(pub.json));
  assert(pub.json.viewsLeft === 3, '残り閲覧回数が返る');
  assert(!pub.text.includes('家族旅行'), '公開メタにファイル名の平文が無い');

  const wrongKey = await pbkdf2(te.encode('まちがい' + String.fromCharCode(0) + shareSecret), unb64(pub.json.kdf.salt), pub.json.kdf.iterations);
  let wrongFailed = false;
  try { await unseal(wrongKey, pub.json.wrappedKey); } catch { wrongFailed = true; }
  assert(wrongFailed, 'パスワードが違うと復号できない');

  const noSecretKey = await pbkdf2(te.encode(sharePassword + String.fromCharCode(0) + b64url(rand(16))), unb64(pub.json.kdf.salt), pub.json.kdf.iterations);
  let noSecretFailed = false;
  try { await unseal(noSecretKey, pub.json.wrappedKey); } catch { noSecretFailed = true; }
  assert(noSecretFailed, 'URL の # 以降が違うと復号できない（サーバーだけでは開けない）');

  const viewerKeyRaw = await pbkdf2(
    te.encode(sharePassword + String.fromCharCode(0) + shareSecret), unb64(pub.json.kdf.salt), pub.json.kdf.iterations);
  const viewerFileKey = await aesKey(await unseal(viewerKeyRaw, pub.json.wrappedKey), ['decrypt']);
  const viewerName = await unsealJson(viewerKeyRaw, pub.json.nameCt);
  assert(viewerName.name === videoMeta.name, '閲覧者がファイル名を復号できる');

  const noTicket = await api('GET', `/api/s/${shareToken}/data`, { raw: true });
  assert(noTicket.status === 403, 'チケット無しでは本体を落とせない', `status=${noTicket.status}`);
  const fakeTicket = await api('GET', `/api/s/${shareToken}/data?t=${b64url(rand(24))}`, { raw: true });
  assert(fakeTicket.status === 403, 'でたらめなチケットでも落とせない', `status=${fakeTicket.status}`);

  const first = await api('POST', `/api/s/${shareToken}/hit`, {});
  assert(first.ok && first.json.ticket && first.json.viewsLeft === 2,
    '閲覧を始めると 1 回数えてチケットが出る', JSON.stringify(first.json));
  const ticket = first.json.ticket;

  const pubNonce = unb64(pub.json.nonce);
  const viewerParts = [];
  for (let i = 0; i < pub.json.chunks; i++) {
    const start = i * (pub.json.chunkSize + 16);
    const len = (i === pub.json.chunks - 1
      ? pub.json.totalSize - i * pub.json.chunkSize : pub.json.chunkSize) + 16;
    const r = await api('GET', `/api/s/${shareToken}/data?t=${ticket}`, {
      raw: true, headers: { Range: `bytes=${start}-${start + len - 1}` },
    });
    if (r.status !== 206) { ng(`共有チャンク ${i}`, `status=${r.status}`); throw new Error('中断'); }
    viewerParts.push(Buffer.from(await subtle.decrypt(
      { name: 'AES-GCM', iv: chunkNonce(pubNonce, i) }, viewerFileKey, await r.arrayBuffer())));
  }
  assert(Buffer.compare(Buffer.concat(viewerParts), Buffer.from(plainVideo)) === 0,
    '閲覧者が動画を完全に復元できる');

  await api('POST', `/api/s/${shareToken}/hit`, {});
  const third = await api('POST', `/api/s/${shareToken}/hit`, {});
  assert(third.ok && third.json.viewsLeft === 0, '閲覧回数が数えられる');
  const overLimit = await api('GET', `/api/s/${shareToken}`);
  assert(overLimit.status === 410 && overLimit.json.error === 'view_limit',
    '上限を超えたリンクは 410 になる', `status=${overLimit.status}`);
  const fourth = await api('POST', `/api/s/${shareToken}/hit`, {});
  assert(fourth.status === 410, '上限を超えるとチケットも出ない', `status=${fourth.status}`);
  const stillWatching = await api('GET', `/api/s/${shareToken}/data?t=${third.json.ticket}`, {
    raw: true, headers: { Range: 'bytes=0-15' },
  });
  assert(stillWatching.status === 206, '数え終わった 1 回ぶんは上限後も最後まで見られる',
    `status=${stillWatching.status}`);

  section('9b. まとめて共有（1 つのリンクに複数の動画）');
  const small = rand(4321);
  const smallKeyRaw = rand(32);
  const smallNonce = rand(8);
  const smallInit = await api('POST', '/api/videos/init', {
    token, body: { chunkSize: CHUNK, totalSize: small.length, nonce: b64(smallNonce) },
  });
  const smallCt = new Uint8Array(await subtle.encrypt(
    { name: 'AES-GCM', iv: chunkNonce(smallNonce, 0) }, await aesKey(smallKeyRaw, ['encrypt']), small));
  await api('PUT', `/api/videos/${smallInit.json.videoId}/chunk`, {
    token, headers: { 'x-chunk-index': '0', 'content-type': 'application/octet-stream' }, body: smallCt,
  });
  const smallMeta = { name: '運動会.mp4', mime: 'video/mp4', size: small.length, createdAt: Date.now() };
  const smallFinish = await api('POST', `/api/videos/${smallInit.json.videoId}/finish`, {
    token, body: { meta: await sealJson(dek2, smallMeta), wrappedKey: await seal(dek2, smallKeyRaw) },
  });
  assert(smallFinish.ok, 'バイナリのチャンクでも送れる（2 本目）', JSON.stringify(smallFinish.json));
  const smallId = smallInit.json.videoId;
  const lateThumb = await api('PUT', `/api/videos/${smallId}/thumb`, {
    token, body: { thumb: await seal(dek2, thumbPlain) },
  });
  assert(lateThumb.ok, 'サムネイルをあとから付けられる', JSON.stringify(lateThumb.json));
  const afterThumb = await api('GET', '/api/videos', { token });
  assert(afterThumb.json.items.find((v) => v.id === smallId)?.thumb, 'あとから付けたサムネイルが一覧に出る');

  const multiSecret = b64url(rand(16));
  const multiSalt = rand(16);
  const multiKey = await pbkdf2(
    te.encode(sharePassword + String.fromCharCode(0) + multiSecret), multiSalt, 150000);
  const multi = await api('POST', '/api/shares', {
    token,
    body: {
      items: [
        { videoId, wrappedKey: await seal(multiKey, fileKeyRaw), nameCt: await sealJson(multiKey, { name: videoMeta.name }) },
        { videoId: smallId, wrappedKey: await seal(multiKey, smallKeyRaw), nameCt: await sealJson(multiKey, { name: smallMeta.name }) },
      ],
      kdf: { salt: b64(multiSalt), iterations: 150000 },
      expiresInHours: 24,
      secretCt: await sealJson(dek2, { secret: multiSecret }),
    },
  });
  assert(multi.status === 201, 'POST /api/shares でまとめたリンクを作れる', JSON.stringify(multi.json));
  const multiToken = multi.json.share.token;

  const multiPub = await api('GET', `/api/s/${multiToken}`);
  assert(multiPub.ok && multiPub.json.items.length === 2, '受け取った人には 2 本の一覧が返る', JSON.stringify(multiPub.json).slice(0, 200));
  assert(!multiPub.text.includes('運動会'), 'まとめたリンクでもファイル名は平文で出ない');
  const secondName = await unsealJson(multiKey, multiPub.json.items[1].nameCt);
  assert(secondName.name === smallMeta.name, '2 本目のファイル名を復号できる', JSON.stringify(secondName));

  const multiHit = await api('POST', `/api/s/${multiToken}/hit`, {});
  const secondKey = await aesKey(await unseal(multiKey, multiPub.json.items[1].wrappedKey), ['decrypt']);
  const second = await api('GET', `/api/s/${multiToken}/data?t=${multiHit.json.ticket}&i=1`, { raw: true });
  const secondPlain = new Uint8Array(await subtle.decrypt(
    { name: 'AES-GCM', iv: chunkNonce(unb64(multiPub.json.items[1].nonce), 0) }, secondKey, await second.arrayBuffer()));
  assert(Buffer.compare(Buffer.from(secondPlain), Buffer.from(small)) === 0, '2 本目（i=1）を取り寄せて完全に復号できる');
  const outOfRange = await api('GET', `/api/s/${multiToken}/data?t=${multiHit.json.ticket}&i=2`, { raw: true });
  assert(outOfRange.status === 404, '存在しない番号は 404', `status=${outOfRange.status}`);

  const listed = await api('GET', '/api/shares', { token });
  const mine = listed.json.items.find((x) => x.token === multiToken);
  assert(mine && mine.videoIds.length === 2, '共有の一覧で、まとめた動画がわかる', JSON.stringify(mine));
  const backSecret = mine && mine.secretCt ? await unsealJson(dek2, mine.secretCt) : null;
  assert(backSecret && backSecret.secret === multiSecret, '共有リンクの秘密は暗号化して預けられ、持ち主の鍵で戻せる（別の端末でもリンクを出せる）');
  assert(!JSON.stringify(mine).includes(multiSecret), '預けた秘密は平文では返らない');

  await api('DELETE', `/api/videos/${smallId}`, { token });
  const afterOne = await api('GET', `/api/s/${multiToken}`);
  assert(afterOne.ok && afterOne.json.items.length === 2, '動画を消しても、リンクを消すまではリンクから見られる', JSON.stringify(afterOne.json).slice(0, 120));
  const keptHit = await api('POST', `/api/s/${multiToken}/hit`, {});
  const kept = await api('GET', `/api/s/${multiToken}/data?t=${keptHit.json.ticket}&i=1`, { raw: true });
  assert(kept.ok, '消した動画の中身もリンクから取れる', `status=${kept.status}`);
  const ownList = await api('GET', '/api/videos', { token });
  assert(!ownList.json.items.some((v) => v.id === smallId), '消した動画は持ち主の一覧には出ない');
  const ownData = await api('GET', `/api/videos/${smallId}/data`, { token, raw: true });
  assert(ownData.status === 404, '消した動画は持ち主からは取れない', `status=${ownData.status}`);
  const reshare = await api('POST', `/api/videos/${smallId}/share`, {
    token, body: { wrappedKey: await seal(multiKey, smallKeyRaw), kdf: { salt: b64(multiSalt), iterations: 150000 } },
  });
  assert(reshare.status === 404, '消した動画で新しいリンクは作れない', `status=${reshare.status}`);
  await api('DELETE', `/api/shares/${multiToken}`, { token });
  const sharesNow = await api('GET', '/api/shares', { token });
  const stillUsed = sharesNow.json.items.some((x) => x.videoIds.includes(smallId));
  if (!stillUsed) {
    const usage = await api('GET', '/api/usage', { token });
    assert(usage.ok, 'リンクを消したあとも使用量を取れる');
  }
  const afterRevoke = await api('GET', `/api/s/${multiToken}`);
  assert(afterRevoke.status === 404, 'リンクを消すと見られなくなる', `status=${afterRevoke.status}`);

  section('10. 権限まわり');
  const otherEmail = `smoke${stamp}b@example.com`;
  const otherKeys = await deriveAccountKeys(otherEmail, 'Another-Pass-3!', iterations);
  const otherReg = await api('POST', '/api/auth/register', {
    body: { email: otherEmail, authKey: otherKeys.authKey, wrappedDek: await seal(otherKeys.masterKey, rand(32)) },
  });
  await api('GET', otherReg.json.devVerifyLink.replace(BASE, ''), { raw: true });
  const otherLogin = await api('POST', '/api/auth/login', { body: { email: otherEmail, authKey: otherKeys.authKey } });
  const otherToken = otherLogin.json.token;

  const steal = await api('GET', `/api/videos/${videoId}/data`, { token: otherToken, raw: true });
  assert(steal.status === 404, '他人の動画は取得できない', `status=${steal.status}`);
  const stealRecord = await api('DELETE', `/api/records/${noteId}`, { token: otherToken });
  assert(stealRecord.status === 404, '他人のメモは削除できない', `status=${stealRecord.status}`);
  const stealShare = await api('DELETE', `/api/shares/${shareToken}`, { token: otherToken });
  assert(stealShare.status === 404, '他人の共有リンクは削除できない', `status=${stealShare.status}`);

  section('11. 途中で止まった送信の片付け');
  const usage = await api('GET', '/api/usage', { token });
  assert(usage.ok && usage.json.videos.count === 1, 'GET /api/usage');
  assert(usage.json.pending && usage.json.pending.count === 0, '途中の送信は 0 件', JSON.stringify(usage.json));
  const st = usage.json.storage;
  assert(st && st.used >= usage.json.videos.bytes && st.limit > st.used && st.limitKind === 'shared' && st.used >= st.mine,
    '容量は全アカウント合計の「使用量 / 上限」で返る', JSON.stringify(st));

  const stuck = await api('POST', '/api/videos/init', {
    token, body: { chunkSize: CHUNK, totalSize: CHUNK * 3, nonce: b64(rand(8)) },
  });
  const stuckCt = new Uint8Array(await subtle.encrypt(
    { name: 'AES-GCM', iv: chunkNonce(fileNonce, 0) }, fileKey, plainVideo.subarray(0, CHUNK)));
  await api('PUT', `/api/videos/${stuck.json.videoId}/chunk`, {
    token, headers: { 'x-chunk-index': '0', 'content-type': 'text/plain' },
    body: Buffer.from(stuckCt).toString('base64'),
  });
  const withStuck = await api('GET', '/api/usage', { token });
  assert(withStuck.json.pending.count === 1 && withStuck.json.pending.bytes === CHUNK + 16,
    '止まった送信は、実際にディスクにある分だけ別枠で数える', JSON.stringify(withStuck.json));
  assert(withStuck.json.videos.bytes === usage.json.videos.bytes,
    '一覧の動画の容量に途中の送信を混ぜない', JSON.stringify(withStuck.json));
  const listWithStuck = await api('GET', '/api/videos', { token });
  assert(listWithStuck.json.items.length === 1, '止まった送信は一覧に出ない');

  const cleared = await api('DELETE', '/api/videos/pending', { token });
  assert(cleared.ok && cleared.json.count === 1, 'DELETE /api/videos/pending で片付けられる', JSON.stringify(cleared.json));
  const afterClear = await api('GET', '/api/usage', { token });
  assert(afterClear.json.pending.count === 0 && afterClear.json.videos.count === 1,
    '片付けても、送り終えた動画は残る', JSON.stringify(afterClear.json));
  if (testServer) {
    const fs = require('node:fs');
    const path = require('node:path');
    const root = path.join(testServer.dataDir, 'videos');
    const bins = fs.readdirSync(root).flatMap((u) => fs.readdirSync(path.join(root, u)));
    assert(bins.length === 1, '止まった送信のファイルもディスクから消えた', bins.join(', '));
  }

  section('12. ログアウトと後始末');

  const logout = await api('POST', '/api/auth/logout', { token });
  assert(logout.ok, 'POST /api/auth/logout');
  const afterLogout = await api('GET', '/api/auth/me', { token });
  assert(afterLogout.status === 401, 'ログアウト後はトークンが無効');

  const relogin = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  const delAcc = await api('POST', '/api/auth/delete-account', {
    token: relogin.json.token, body: { authKey: keys.authKey },
  });
  assert(delAcc.ok, 'アカウント削除');
  const gone = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(gone.status === 401, '削除後はログインできない');
  // アプリはこの 401 の error（bad_token など）を見て、端末の鍵と PIN を消してログイン画面へ戻る
  const staleMe = await api('GET', '/api/auth/me', { token: relogin.json.token });
  assert(staleMe.status === 401 && ['bad_token', 'no_user'].includes(staleMe.json.error),
    '削除されたアカウントのトークンは 401（アプリがログイン画面へ戻れる）', JSON.stringify(staleMe.json));
  const staleRecords = await api('GET', '/api/records', { token: relogin.json.token });
  assert(staleRecords.status === 401, '削除後は古いトークンでメモも取れない', `status=${staleRecords.status}`);
  const again = await api('POST', '/api/auth/register', {
    body: { email, authKey: keys.authKey, wrappedDek: await seal(keys.masterKey, rand(32)) },
  });
  assert(again.status === 201, '同じメールアドレスで登録し直せる', JSON.stringify(again.json));
  await api('GET', again.json.devVerifyLink.replace(BASE, ''), { raw: true });
  const fresh = await api('POST', '/api/auth/login', { body: { email, authKey: keys.authKey } });
  assert(fresh.ok && fresh.json.user.id !== relogin.json.user.id,
    '作り直したアカウントは別の ID になる（端末の PIN が結び付かない）', JSON.stringify(fresh.json && fresh.json.user));
  const freshRecords = await api('GET', '/api/records', { token: fresh.json.token });
  assert(freshRecords.ok && freshRecords.json.items.length === 0, '作り直したアカウントには前のメモが無い');
  await api('POST', '/api/auth/delete-account', { token: fresh.json.token, body: { authKey: keys.authKey } });

  const otherDel = await api('POST', '/api/auth/delete-account', {
    token: otherToken, body: { authKey: otherKeys.authKey },
  });
  assert(otherDel.ok, 'テスト用アカウントを片付け');
}

async function run() {
  if (!BASE) {
    testServer = await startTestServer();
    BASE = testServer.base;
  } else {
    const health = await fetch(`${BASE}/api/health`).then((r) => r.json()).catch(() => null);
    if (health && health.mailMode === 'smtp') {
      throw new Error('このサーバーは実メール送信モードです。引数なしで実行すると検証用サーバーを自動で立てます');
    }
  }
  try { await main(); } finally { if (testServer) testServer.stop(); }
}

run().then(() => {
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exit(failed ? 1 : 0);
}).catch((err) => {
  if (!String(err.message).startsWith('中断')) failed++;
  console.log(`\n\x1b[31m中断: ${err.message}\x1b[0m`);
  console.log(`\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exit(1);
});
