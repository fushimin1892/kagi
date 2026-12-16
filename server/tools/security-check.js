'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const { Store } = require('../lib/store');
const { startTestServer } = require('./test-server');

test('DB破損・不正構造で原本を変更せず停止する', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-store-check-'));
  const file = path.join(dir, 'db.json');
  try {
    for (const raw of ['{broken', 'null', '{"version":1,"users":null}', '{"version":99}']) {
      fs.writeFileSync(file, raw);
      assert.throws(() => new Store(dir).load(), /起動を停止/);
      assert.equal(fs.readFileSync(file, 'utf8'), raw);
      assert.deepEqual(fs.readdirSync(dir), ['db.json']);
    }
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('分けた保存ファイルが壊れていたら原本を変更せず停止する', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-split-broken-'));
  try {
    for (const raw of ['{broken', 'null', '[]']) {
      fs.writeFileSync(path.join(dir, 'notes.json'), raw);
      assert.throws(() => new Store(dir).load(), /起動を停止/);
      assert.equal(fs.readFileSync(path.join(dir, 'notes.json'), 'utf8'), raw);
      assert.deepEqual(fs.readdirSync(dir), ['notes.json']);
    }
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('新規DBの空コレクションは別インスタンスと共有しない', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-empty-check-'));
  try {
    const a = new Store(path.join(root, 'a')).load();
    const b = new Store(path.join(root, 'b')).load();
    a.users.example = {};
    assert.deepEqual(b.users, {});
  } finally { fs.rmSync(root, { recursive: true, force: true }); }
});

test('メモ・予定・端末を別々のファイルに保存し、読み戻すと元どおり', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-split-check-'));
  try {
    const store = new Store(dir);
    const data = store.load();
    data.users.u1 = { id: 'u1' };
    data.records.n1 = { id: 'n1', userId: 'u1', type: 'note', iv: 'a', ct: 'b' };
    data.records.e1 = { id: 'e1', userId: 'u1', type: 'event', iv: 'c', ct: 'd' };
    data.sessions.s1 = { userId: 'u1' };
    store.flushSync();
    const read = (name) => JSON.parse(fs.readFileSync(path.join(dir, name), 'utf8'));
    assert.deepEqual(Object.keys(read('notes.json')), ['n1']);
    assert.deepEqual(Object.keys(read('events.json')), ['e1']);
    assert.deepEqual(Object.keys(read('devices.json')), ['s1']);
    assert.deepEqual(Object.keys(read('users.json')), ['u1']);
    assert.equal(fs.existsSync(path.join(dir, 'db.json')), false);
    assert.deepEqual(new Store(dir).load(), JSON.parse(JSON.stringify(data)));
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('以前の db.json は中身を分けたファイルへ移し、原本は db.json.migrated に残す', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-migrate-check-'));
  try {
    const legacy = {
      version: 1, users: { u1: { id: 'u1' } }, sessions: { s1: { userId: 'u1' } },
      records: { n1: { id: 'n1', type: 'note' }, e1: { id: 'e1', type: 'event' } },
      videos: {}, shares: {}, adminPins: { p1: { hash: 'x' } },
    };
    fs.writeFileSync(path.join(dir, 'db.json'), JSON.stringify(legacy));
    assert.deepEqual(new Store(dir).load(), legacy);
    assert.equal(fs.existsSync(path.join(dir, 'db.json')), false);
    assert.ok(fs.existsSync(path.join(dir, 'db.json.migrated')));
    assert.deepEqual(new Store(dir).load(), legacy);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('不正JSONは400、未信頼転送ヘッダーからリンクを生成しない', async () => {
  const srv = await startTestServer();
  try {
    for (const body of ['null', '[]', '1', '"value"']) {
      const res = await fetch(`${srv.base}/api/auth/register`, { method: 'POST', body });
      assert.equal(res.status, 400);
    }
    const health = await fetch(`${srv.base}/api/health`, {
      headers: { 'x-forwarded-host': 'attacker.invalid', 'x-forwarded-proto': 'https' },
    });
    assert.equal((await health.json()).baseUrl, srv.base);
    const privatePage = await fetch(`${srv.base}/app/`);
    assert.equal(privatePage.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(privatePage.headers.get('x-frame-options'), 'DENY');
    assert.equal(privatePage.headers.get('referrer-policy'), 'no-referrer');
    assert.equal((await fetch(`${srv.base}/app/main.dart.js.br`)).status, 404);
  } finally { srv.stop(); }
});

test('必須公開鍵が無ければ起動時からロックし、停止記録を残す', async () => {
  const srv = await startTestServer({ integrityRequired: true }, { allowLocked: true });
  try {
    assert.equal((await fetch(`${srv.base}/api/health`)).status, 503);
    assert.equal((await fetch(`${srv.base}/admin`)).status, 200);
    assert.ok(fs.existsSync(path.join(srv.dataDir, 'integrity-lock.json')));
    const cfg = JSON.parse(fs.readFileSync(path.join(path.dirname(srv.dataDir), 'config.json')));
    const headers = { 'x-admin-token': cfg.adminToken };
    const recheck = await fetch(`${srv.base}/api/admin/integrity/check`, { method: 'POST', headers });
    assert.equal((await recheck.json()).locked, true);
    assert.equal((await fetch(`${srv.base}/api/health`)).status, 503);
  } finally { srv.stop(); }
});

test('動画の完了再送は既存鍵を維持し、共有期限は再生券にも適用する', async () => {
  const srv = await startTestServer({ requireEmailVerification: false });
  const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(32).toString('base64') };
  let token;
  const call = (method, route, body) => fetch(srv.base + route, {
    method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  try {
    const authKey = Buffer.alloc(32, 1).toString('base64');
    await call('POST', '/api/auth/register', { email: 'regression@example.com', authKey, wrappedDek: sealed });
    token = (await (await call('POST', '/api/auth/login', { email: 'regression@example.com', authKey })).json()).token;
    const init = await (await call('POST', '/api/videos/init', {
      totalSize: 4, chunkSize: 262144, nonce: Buffer.alloc(8).toString('base64'),
    })).json();
    const chunk = await fetch(`${srv.base}/api/videos/${init.videoId}/chunk`, {
      method: 'PUT', headers: { authorization: `Bearer ${token}`, 'x-chunk-index': '0', 'content-type': 'application/octet-stream' },
      body: Buffer.alloc(20),
    });
    assert.equal(chunk.status, 200);
    const first = await call('POST', `/api/videos/${init.videoId}/finish`, { meta: sealed, wrappedKey: sealed });
    assert.equal(first.status, 200);
    const retry = await call('POST', `/api/videos/${init.videoId}/finish`, {});
    assert.equal(retry.status, 200);
    assert.deepEqual((await retry.json()).item.wrappedKey, sealed);
    const created = await (await call('POST', `/api/videos/${init.videoId}/share`, {
      wrappedKey: sealed, kdf: { iterations: 150000, salt: Buffer.alloc(16).toString('base64') },
      expiresInHours: 0.0001,
    })).json();
    const shareToken = created.share.token;
    const hit = await (await call('POST', `/api/s/${shareToken}/hit`, {})).json();
    await new Promise((resolve) => setTimeout(resolve, 500));
    assert.equal((await call('GET', `/api/s/${shareToken}/data?t=${hit.ticket}`)).status, 410);
  } finally { srv.stop(); }
});

test('新規登録は接続元ごとに 1 時間の回数を絞る（確認メールの踏み台にさせない）', async () => {
  const srv = await startTestServer({ rateLimit: { authPerMinute: 1000, registerPerHour: 2 } });
  try {
    const wrappedDek = { iv: 'AAAAAAAAAAAAAAAA', ct: 'QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo=' };
    const send = (n) => fetch(`${srv.base}/api/auth/register`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ email: `limit${n}-${Date.now()}@example.com`, authKey: 'x'.repeat(44), wrappedDek }),
    });
    assert.equal((await send(1)).status, 201);
    assert.equal((await send(2)).status, 201);
    const third = await send(3);
    assert.equal(third.status, 429);
    assert.equal((await third.json()).error, 'too_many_registrations');
  } finally { srv.stop(); }
});

test('既定のアクセス上限: ログインと管理画面は別枠で、サーバー全体で数える（接続元は覚えない）', () => {
  const { defaultLimiter } = require('../lib/ratelimit');
  const limiter = defaultLimiter({});
  for (let i = 0; i < 600; i++) limiter.check('/api/admin/overview');
  assert.throws(() => limiter.check('/api/admin/overview'), /アクセスが多すぎます/);
  for (let i = 0; i < 6000; i++) limiter.check('/api/auth/me');
  assert.throws(() => limiter.check('/api/auth/me'), /アクセスが多すぎます/);
  // ログイン前の重い入り口は止めず、混んでいる印だけ立てる（作業量の証明を求める）
  for (let i = 0; i < 241; i++) limiter.check('/api/auth/login');
  assert.equal(limiter.busy('auth-expensive'), true);
  // 数えるのは決まりの名前だけ（IP アドレスや、その印は持たない）
  assert.deepEqual([...limiter.buckets.keys()].sort(), ['admin', 'all', 'auth', 'auth-expensive']);
});

test('接続元は、手前のプロキシが付け足した最後の値を使う（先頭の偽の値で上限をすり抜けさせない）', () => {
  const { clientIp } = require('../lib/ratelimit');
  const req = (xff) => ({ headers: { 'x-forwarded-for': xff }, socket: { remoteAddress: '127.0.0.1' } });
  assert.equal(clientIp(req('198.51.100.61, 203.0.113.9'), true), '203.0.113.9');
  assert.equal(clientIp(req('198.51.100.23, 192.0.2.44, 203.0.113.9'), true), '203.0.113.9');
  assert.equal(clientIp(req('203.0.113.9'), true), '203.0.113.9');
  assert.equal(clientIp(req('198.51.100.61, 203.0.113.9'), false), '127.0.0.1');
});

test('パスワードの鍵の作り方: 新規は Argon2id、前のアカウントはログイン後に移せる、弱い指定は断る', async () => {
  const srv = await startTestServer({ requireEmailVerification: false });
  const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(48).toString('base64') };
  const v2 = { version: 2, alg: 'argon2id', memory: 65536, iterations: 3, parallelism: 1 };
  let token;
  const call = async (route, body) => {
    const r = await fetch(srv.base + route, {
      method: 'POST', body: JSON.stringify(body),
      headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    });
    return { status: r.status, json: await r.json() };
  };
  try {
    const nobody = await call('/api/auth/params', { email: 'nobody@example.com' });
    // 登録の無いアドレスには、アドレスごとに決まった形で新しいやり方か前のやり方を返す（登録の有無を隠す）
    const v1 = { version: 1, iterations: 120000 };
    assert.ok([v1, v2].some((k) => require('node:util').isDeepStrictEqual(k, nobody.json.kdf)), '登録の無いアドレスにも決まった形のどちらかを返す');
    assert.equal(nobody.json.iterations, 120000, '前の版のアプリのために iterations も残す');

    const weak = await call('/api/auth/register', { email: 'weak@example.com', authKey: 'w'.repeat(44), wrappedDek: sealed, kdf: { ...v2, memory: 1024 } });
    assert.equal(weak.status, 400, '弱い Argon2id の指定は断る');

    assert.equal((await call('/api/auth/register', { email: 'new@example.com', authKey: 'n'.repeat(44), wrappedDek: sealed, kdf: v2 })).status, 201);
    assert.deepEqual((await call('/api/auth/params', { email: 'new@example.com' })).json.kdf, v2, '新しいアカウントは Argon2id');

    // 前の版のアプリ（kdf を送らない）で作ったアカウントは PBKDF2 のまま。ログイン後に移す
    assert.equal((await call('/api/auth/register', { email: 'old@example.com', authKey: 'o'.repeat(44), wrappedDek: sealed })).status, 201);
    assert.equal((await call('/api/auth/params', { email: 'old@example.com' })).json.kdf.version, 1);
    token = (await call('/api/auth/login', { email: 'old@example.com', authKey: 'o'.repeat(44) })).json.token;
    const badCur = await call('/api/auth/upgrade-kdf', { currentAuthKey: 'x'.repeat(44), newAuthKey: 'u'.repeat(44), wrappedDek: sealed, kdf: v2 });
    assert.equal(badCur.status, 401, '今のパスワードの鍵が違えば移さない');
    const noKdf = await call('/api/auth/upgrade-kdf', { currentAuthKey: 'o'.repeat(44), newAuthKey: 'u'.repeat(44), wrappedDek: sealed });
    assert.equal(noKdf.status, 400, '移す先のやり方が無ければ断る');
    const up = await call('/api/auth/upgrade-kdf', { currentAuthKey: 'o'.repeat(44), newAuthKey: 'u'.repeat(44), wrappedDek: sealed, kdf: v2 });
    assert.equal(up.status, 200);
    assert.deepEqual((await call('/api/auth/params', { email: 'old@example.com' })).json.kdf, v2, '移した後は Argon2id');
    token = undefined;
    assert.equal((await call('/api/auth/login', { email: 'old@example.com', authKey: 'o'.repeat(44) })).status, 401, '古い鍵ではもう入れない');
    assert.equal((await call('/api/auth/login', { email: 'old@example.com', authKey: 'u'.repeat(44) })).status, 200, '新しい鍵で入れる');
  } finally { srv.stop(); }
});

test('ログイン中の端末: 自分の分だけ見え、ほかの端末を遠隔でログアウトできる（種類は Android / ブラウザだけ）', async () => {
  const srv = await startTestServer({ requireEmailVerification: false });
  const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(32).toString('base64') };
  const call = (method, route, body, token) => fetch(srv.base + route, {
    method, headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  try {
    const authKey = Buffer.alloc(32, 2).toString('base64');
    await call('POST', '/api/auth/register', { email: 'devices@example.com', authKey, wrappedDek: sealed });
    const login = async (device) => (await (await call('POST', '/api/auth/login', { email: 'devices@example.com', authKey, device })).json()).token;
    const phone = await login('android');
    const browser = await login('web');
    const odd = await login('Pixel 8 / 機種名');
    const other = Buffer.alloc(32, 3).toString('base64');
    await call('POST', '/api/auth/register', { email: 'someone@example.com', authKey: other, wrappedDek: sealed });
    const stranger = (await (await call('POST', '/api/auth/login', { email: 'someone@example.com', authKey: other })).json()).token;

    const list = (await (await call('GET', '/api/auth/sessions', undefined, phone)).json()).items;
    assert.equal(list.length, 3, '自分の 3 台だけが見える');
    assert.equal(list[0].current, true, 'いまの端末が先頭');
    assert.equal(list[0].device, 'android');
    assert.deepEqual(list.map((x) => x.device).sort(), ['android', 'web', null].sort(), '機種名などは受け取らない');
    for (const x of list) assert.deepEqual(Object.keys(x).sort(), ['current', 'device', 'expiresOn', 'id', 'remember']);

    const target = list.find((x) => x.device === 'web');
    const one = await (await call('POST', '/api/auth/sessions/logout', { id: target.id }, phone)).json();
    assert.equal(one.count, 1);
    assert.equal((await call('GET', '/api/auth/me', undefined, browser)).status, 401, '切った端末は入れない');
    assert.equal((await call('GET', '/api/auth/me', undefined, odd)).status, 200, 'ほかの端末はそのまま');

    const mine = (await (await call('GET', '/api/auth/sessions', undefined, phone)).json()).items.find((x) => x.current);
    assert.equal((await (await call('POST', '/api/auth/sessions/logout', { id: mine.id }, phone)).json()).count, 0, 'いまの端末はここでは切らない');
    const strangerId = (await (await call('GET', '/api/auth/sessions', undefined, stranger)).json()).items[0].id;
    assert.equal((await (await call('POST', '/api/auth/sessions/logout', { id: strangerId }, phone)).json()).count, 0, 'ほかの人の端末は切れない');

    assert.equal((await (await call('POST', '/api/auth/sessions/logout', { others: true }, phone)).json()).count, 1);
    assert.equal((await call('GET', '/api/auth/me', undefined, odd)).status, 401);
    assert.equal((await call('GET', '/api/auth/me', undefined, phone)).status, 200, 'いまの端末は残る');
    assert.equal((await call('GET', '/api/auth/me', undefined, stranger)).status, 200, 'ほかの人は影響を受けない');
  } finally { srv.stop(); }
});

test('管理画面に入ると管理者のメールに知らせる（日時と入り方だけ。IP は入れない）', async () => {
  const srv = await startTestServer();
  try {
    const fsMod = require('node:fs');
    const pathMod = require('node:path');
    const token = JSON.parse(fsMod.readFileSync(pathMod.join(pathMod.dirname(srv.dataDir), 'config.json'), 'utf8')).adminToken;
    const post = (route, body) => fetch(srv.base + route, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
    const pw = 'Kagi-Notify-Admin-2026!';
    await post('/api/admin/setup', { token, password: pw });
    assert.ok(!/管理画面にログインがありました/.test(srv.log()), '最初の登録では送らない');
    assert.equal((await post('/api/admin/login', { password: 'wrong-password-123' })).status, 401);
    assert.ok(!/管理画面にログインがありました/.test(srv.log()), '失敗では送らない');
    assert.equal((await post('/api/admin/login', { password: pw })).status, 200);
    await new Promise((r) => setTimeout(r, 300));
    assert.match(srv.log(), /管理画面にログインがありました/);
  } finally { srv.stop(); }
});

test('シークレットチャットの受け箱: 受け取られていない分の合計に上限がある（画像を送り付けて埋めさせない）', async () => {
  const srv = await startTestServer({ requireEmailVerification: false });
  const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(32).toString('base64') };
  let token;
  const call = (route, body) => fetch(srv.base + route, {
    method: 'POST', headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify(body),
  });
  try {
    const authKey = Buffer.alloc(32, 4).toString('base64');
    await call('/api/auth/register', { email: 'relay@example.com', authKey, wrappedDek: sealed });
    token = (await (await call('/api/auth/login', { email: 'relay@example.com', authKey })).json()).token;
    const box = 'b'.repeat(22);
    assert.equal((await call('/api/relay/boxes', { id: box, key: 'k'.repeat(32) })).status, 201);
    const big = { iv: Buffer.alloc(12).toString('base64'), ct: 'A'.repeat(60000) };
    let status = 200;
    let sent = 0;
    while (status === 200 && sent < 400) {
      status = (await call(`/api/relay/boxes/${box}/send`, big)).status;
      if (status === 200) sent++;
    }
    assert.equal(status, 429, '上限で止まる');
    assert.ok(sent >= 250 && sent < 300, `16MB の手前で止まる（${sent} 通）`);
  } finally { srv.stop(); }
});

test('シークレットチャットの中継はログインの印無しで使え、受け箱・招待を作る回数は接続元ごとにしぼる', async () => {
  const srv = await startTestServer({ rateLimit: { relayCreatePerHour: 3, authPerMinute: 1000 } });
  const post = (route, body, headers = {}) => fetch(srv.base + route, {
    method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(body),
  });
  try {
    const id = (n) => `box${n}`.padEnd(22, 'x');
    assert.equal((await post('/api/relay/boxes', { id: id(1), key: 'k'.repeat(32) })).status, 201, 'ログイン無しで作れる');
    const msg = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(64).toString('base64') };
    assert.equal((await post(`/api/relay/boxes/${id(1)}/send`, msg)).status, 200, 'ログイン無しで送れる');
    const got = await (await post(`/api/relay/boxes/${id(1)}/fetch`, { key: 'k'.repeat(32) })).json();
    assert.equal(got.items.length, 1, '鍵を持つ人は受け取れる');
    assert.equal((await post(`/api/relay/boxes/${id(1)}/fetch`, { key: 'z'.repeat(32) })).status, 404, '鍵が違えば受け取れない');
    assert.equal((await post('/api/relay/boxes', { id: id(2), key: 'k'.repeat(32) })).status, 201);
    assert.equal((await post('/api/relay/boxes', { id: id(3), key: 'k'.repeat(32) })).status, 201);
    assert.equal((await post('/api/relay/boxes', { id: id(4), key: 'k'.repeat(32) })).status, 429, '作る回数の上限');
    assert.equal((await post(`/api/relay/boxes/${id(1)}/fetch`, { key: 'k'.repeat(32) })).status, 200, '受け取りは上限に数えない');
  } finally { srv.stop(); }
});

test('管理画面: シークレットチャットは使っている大きさだけが見え、受け箱や中身は出さない', async () => {
  const srv = await startTestServer();
  try {
    const fsMod = require('node:fs');
    const pathMod = require('node:path');
    const token = JSON.parse(fsMod.readFileSync(pathMod.join(pathMod.dirname(srv.dataDir), 'config.json'), 'utf8')).adminToken;
    const post = (route, body, headers = {}) => fetch(srv.base + route, { method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(body) });
    const session = (await (await post('/api/admin/setup', { token, password: 'Kagi-Secret-Usage-2026!' })).json()).session;
    const box = 'usagebox'.padEnd(22, 'q');
    await post('/api/relay/boxes', { id: box, key: 'k'.repeat(32) });
    await post(`/api/relay/boxes/${box}/send`, { iv: Buffer.alloc(12).toString('base64'), ct: 'A'.repeat(40000) });
    const res = await fetch(`${srv.base}/api/admin/overview`, { headers: { authorization: `Admin ${session}` } });
    const text = await res.text();
    const o = JSON.parse(text);
    assert.equal(o.secretBytes, 30000, '暗号文の大きさの合計');
    assert.ok(!text.includes(box) && !text.includes('AAAA'), '受け箱の ID や暗号文は出さない');
  } finally { srv.stop(); }
});

test('保存容量は動画とシークレットチャットの合計で、上限を超えるとチャットも預からない', async () => {
  const srv = await startTestServer({ maxTotalBytes: 80000 });
  try {
    const fsMod = require('node:fs');
    const pathMod = require('node:path');
    const token = JSON.parse(fsMod.readFileSync(pathMod.join(pathMod.dirname(srv.dataDir), 'config.json'), 'utf8')).adminToken;
    const post = (route, body) => fetch(srv.base + route, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
    const session = (await (await post('/api/admin/setup', { token, password: 'Kagi-Storage-Total-2026!' })).json()).session;
    const box = 'storagebox'.padEnd(22, 'w');
    await post('/api/relay/boxes', { id: box, key: 'k'.repeat(32) });
    const part = { iv: Buffer.alloc(12).toString('base64'), ct: 'A'.repeat(60000) };
    assert.equal((await post(`/api/relay/boxes/${box}/send`, part)).status, 200);
    const o = await (await fetch(`${srv.base}/api/admin/overview`, { headers: { authorization: `Admin ${session}` } })).json();
    assert.equal(o.storage.used, 45000, '保存容量にチャットの分が入る');
    assert.equal(o.secretBytes, 45000);
    const over = await post(`/api/relay/boxes/${box}/send`, part);
    assert.equal(over.status, 507, '上限（80000）を超えるなら預からない');
    assert.equal((await over.json()).error, 'server_full');
  } finally { srv.stop(); }
});

test('通信の守り: HSTS は 2 年・下の住所も含む・preload 可。アプリの CSP はインライン許可と eval を使わず、起動ページのスクリプトだけハッシュで許す', async () => {
  const srv = await startTestServer({ publicBaseUrl: 'https://kagi.example.com' });
  try {
    const res = await fetch(`${srv.base}/app/`);
    assert.equal(res.headers.get('strict-transport-security'), 'max-age=63072000; includeSubDomains; preload');
    const csp = res.headers.get('content-security-policy');
    const script = csp.split('; ').find((x) => x.startsWith('script-src'));
    assert.ok(!script.includes("'unsafe-inline'") && !script.includes("'unsafe-eval'"), script);
    const html = await res.text();
    const inline = [...html.matchAll(/<script(\s[^>]*)?>([\s\S]*?)<\/script>/gi)].filter((m) => !/\ssrc\s*=/i.test(m[1] || '') && m[2]);
    const crypto = require('node:crypto');
    for (const m of inline) {
      const h = crypto.createHash('sha256').update(m[2], 'utf8').digest('base64');
      assert.ok(script.includes(`'sha256-${h}'`), '起動ページのスクリプトはハッシュで許されている');
    }
    assert.ok(inline.length > 0);
  } finally { srv.stop(); }
});

test('メールなしの匿名アカウント: ID だけで登録してすぐログインでき、メールは送らず、ID も保存しない', async () => {
  const srv = await startTestServer();
  const post = (route, body) => fetch(srv.base + route, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  try {
    const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(32).toString('base64') };
    const id = 'k' + 'abcdefghijklmnopqrstuvwxyz'.slice(0, 26);
    const authKey = Buffer.alloc(32, 7).toString('base64');
    const reg = await post('/api/auth/register', { email: id, authKey, wrappedDek: sealed });
    assert.equal(reg.status, 201);
    const body = await reg.json();
    assert.equal(body.anonymous, true);
    assert.ok(!/\[mail:dev\].*kabcdefgh/.test(srv.log()) && !/確認リンク/.test(srv.log().split('\n').slice(-5).join('\n')), 'メールは送らない');
    const login = await post('/api/auth/login', { email: id, authKey });
    assert.equal(login.status, 200, '確認なしですぐログインできる');
    assert.equal((await post('/api/auth/register', { email: id, authKey, wrappedDek: sealed })).status, 409, '同じ ID は使えない');
    assert.equal((await post('/api/auth/register', { email: 'kshort', authKey, wrappedDek: sealed })).status, 400, '形の違う ID は断る');
    assert.equal((await post('/api/support/delete-request', { email: id })).status, 400, 'ID にはメールでの削除申請は無い');
    const users = JSON.parse(require('node:fs').readFileSync(require('node:path').join(srv.dataDir, 'users.json'), 'utf8'));
    assert.ok(!JSON.stringify(users).includes(id), 'ID そのものは保存しない（戻せない印だけ）');
  } finally { srv.stop(); }
});

test('Tor の入り口を自動で知らせる: .onion の住所があれば、Tor ブラウザ向けに Onion-Location を付ける', async () => {
  const srv = await startTestServer();
  try {
    const fsMod = require('node:fs');
    const pathMod = require('node:path');
    const onion = 'a'.repeat(56) + '.onion';
    fsMod.writeFileSync(pathMod.join(pathMod.dirname(srv.dataDir), 'onion-host.txt'), onion + '\n');
    const res = await fetch(`${srv.base}/app/`);
    assert.equal(res.headers.get('onion-location'), `http://${onion}/app`);
    const api = await fetch(`${srv.base}/api/health`);
    assert.equal(api.headers.get('onion-location'), null, 'API には付けない');
  } finally { srv.stop(); }
});
