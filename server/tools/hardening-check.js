'use strict';

// 見つかった弱点が再発していないかを、使い捨ての検証用サーバーで確かめる。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { startTestServer } = require('./test-server');
const { defaultLimiter } = require('../lib/ratelimit');

function get(port, target) {
  return new Promise((resolve) => {
    const req = http.request({ host: '127.0.0.1', port, path: target }, (res) => {
      res.resume();
      res.on('end', () => resolve({ status: res.statusCode, onion: res.headers['onion-location'] }));
    });
    req.setTimeout(3000, () => { req.destroy(); resolve({ status: 0 }); });
    req.on('error', () => resolve({ status: 0 }));
    req.end();
  });
}

const post = (base, p, body) => fetch(`${base}${p}`, { method: 'POST', body: JSON.stringify(body) });
const sealed = { iv: 'aaaaaaaaaaaa', ct: 'bbbbbbbbbbbb' };
const account = { authKey: 'y'.repeat(44), wrappedDek: sealed };

test('全角文字の入った URL でも応答が返る（Onion-Location で止まらない）', async () => {
  const s = await startTestServer();
  try {
    fs.writeFileSync(path.join(path.dirname(s.dataDir), 'onion-host.txt'), `${'a'.repeat(56)}.onion\n`);
    const r = await get(s.port, '/s/%E3%81%82');
    assert.equal(r.status, 200);
    assert.equal(r.onion, `http://${'a'.repeat(56)}.onion/s/%E3%81%82`);
    assert.doesNotMatch(s.log(), /\[fatal\]/);
  } finally { s.stop(); }
});

test('登録済みのアドレスでも、新規登録の返事は新規と同じ', async () => {
  const s = await startTestServer();
  try {
    const email = 'owner@example.com';
    const first = await (await post(s.base, '/api/auth/register', { email, ...account })).json();
    const link = new URL(first.devVerifyLink);
    await fetch(`${s.base}${link.pathname}${link.search}`);

    const before = await post(s.base, '/api/auth/login', { email, authKey: account.authKey });
    assert.equal(before.status, 200);
    const fresh = await post(s.base, '/api/auth/register', { email: 'fresh@example.com', ...account });
    const again = await post(s.base, '/api/auth/register', { email, ...account, authKey: 'z'.repeat(44) });
    assert.equal(fresh.status, 201);
    assert.equal(again.status, 201);
    const keys = (o) => Object.keys(o).filter((k) => !['_p', 'devVerifyLink'].includes(k)).sort();
    assert.deepEqual(keys(await again.json()), keys(await fresh.json()));

    const twice = await post(s.base, '/api/auth/register', { email, ...account });
    const freshTwice = await post(s.base, '/api/auth/register', { email: 'fresh@example.com', ...account });
    assert.equal(twice.status, 429);
    assert.equal(freshTwice.status, 429);

    const after = await post(s.base, '/api/auth/login', { email, authKey: account.authKey });
    assert.equal(after.status, 200, '前のパスワードのまま入れる（乗っ取られない）');
  } finally { s.stop(); }
});

test('登録の無いアドレスのログインでも、同じ計算をする', () => {
  const A = require('../lib/auth');
  const stored = A.hashAuthKey('right-key');
  assert.equal(A.verifyKnownUser('right-key', stored), true);
  assert.equal(A.verifyKnownUser('wrong-key', stored), false);
  assert.equal(A.verifyKnownUser('right-key', null), false);
  assert.equal(A.verifyKnownUser(undefined, stored), false);
  const realCost = time(() => A.verifyKnownUser('x', stored));
  const dummyCost = time(() => A.verifyKnownUser('x', null));
  assert.ok(dummyCost > realCost / 3, `計算の時間が近いこと（あり ${realCost}ms / なし ${dummyCost}ms）`);
});

function time(fn) {
  const t = performance.now();
  for (let i = 0; i < 3; i++) fn();
  return performance.now() - t;
}

test('高い計算の入り口は混むと印が立ち、通信量の偽装には全体の上限がある', () => {
  const limiter = defaultLimiter({});
  assert.equal(limiter.busy('auth-expensive'), false);
  for (let i = 0; i < 241; i++) limiter.check('/api/auth/login');
  assert.doesNotThrow(() => limiter.check('/api/auth/params'), '全員を止めない');
  assert.equal(limiter.busy('auth-expensive'), true);
  assert.doesNotThrow(() => limiter.check('/api/records'), 'ログイン後の操作は止めない');
  for (let i = 0; i < 1200; i++) limiter.check('/api/cover');
  assert.throws(() => limiter.check('/api/cover'), /アクセスが多すぎます/);
});

test('混んでいるときは、作業量の証明を解いた人だけがログインに進める', async () => {
  const { powHeaders } = require('./test-server');
  const s = await startTestServer({ powBits: 8, rateLimit: { authExpensivePerMinute: 3, globalPerMinute: 25, registerPerHour: 100 } });
  try {
    const calm = await (await fetch(`${s.base}/api/pow?for=login`)).json();
    assert.equal(calm.bits, 0, 'ふだんはログインに問題を出さない');
    const id = 'k' + 'c'.repeat(26);
    const reg = await fetch(`${s.base}/api/auth/register`, { method: 'POST',
      headers: await powHeaders(s.base, 'register'), body: JSON.stringify({ email: id, ...account }) });
    assert.equal(reg.status, 201);
    const login = (h = {}) => fetch(`${s.base}/api/auth/login`, { method: 'POST', headers: h,
      body: JSON.stringify({ email: id, authKey: account.authKey }) });
    const first = await login();
    assert.equal(first.status, 200);
    const { token } = await first.json();
    for (let i = 0; i < 3; i++) await login();
    assert.equal((await login()).status, 428, '混んでいるときは、解かずに来た分を重い計算の前に断る');
    const busy = await (await fetch(`${s.base}/api/pow?for=login`)).json();
    assert.ok(busy.bits > 0);
    assert.equal((await login(await powHeaders(s.base, 'login'))).status, 200, '解いた人は入れる');

    // 押し寄せた通信でサーバー全体の上限が埋まっても、ログイン中の人は使える
    for (let i = 0; i < 40; i++) await fetch(`${s.base}/robots.txt`);
    assert.equal((await fetch(`${s.base}/robots.txt`)).status, 429);
    const mine = await fetch(`${s.base}/api/records`, { headers: { authorization: `Bearer ${token}` } });
    assert.equal(mine.status, 200);
  } finally { s.stop(); }
});

test('前のやり方（PBKDF2）の返事だけでは、登録の有無が分からない', async () => {
  const s = await startTestServer();
  try {
    const versions = async (email) => (await (await post(s.base, '/api/auth/params', { email })).json()).kdf.version;
    const seen = new Set();
    for (let i = 0; i < 16; i++) {
      const email = `nobody${i}@example.com`;
      const v = await versions(email);
      assert.equal(await versions(email), v, '同じアドレスには同じ返事');
      seen.add(v);
    }
    assert.deepEqual([...seen].sort(), [1, 2], '登録の無いアドレスにも両方の返事が混ざる');
  } finally { s.stop(); }
});

test('中継の ID で共通のオブジェクトに書き込めない', async () => {
  const s = await startTestServer();
  try {
    const name = '__defineGetter__';
    const reply = await post(s.base, `/api/relay/invites/${name}/reply`, { reply: sealed });
    assert.equal(reply.status, 404);
    assert.equal(({}).__defineGetter__.reply, undefined);
    assert.equal((await post(s.base, `/api/relay/invites/${name}/open`, {})).status, 404);
    assert.equal((await post(s.base, `/api/relay/boxes/${name}/send`, sealed)).status, 404);
  } finally { s.stop(); }
});
