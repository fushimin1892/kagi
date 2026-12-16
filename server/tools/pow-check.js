'use strict';

// 作業量の証明: 解かないと新規登録・受け箱づくりができないこと、解けば通ること、同じ答えは二度使えないこと。
// 回数の制限が IP アドレスを覚えないこと
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const { startTestServer } = require('./test-server');
const { leadingZeroBits } = require('../lib/pow');

function solve(challenge, bits) {
  for (let n = 0; ; n++) {
    const h = crypto.createHash('sha256').update(`${challenge}~${n}`).digest();
    if (leadingZeroBits(h) >= bits) return `${challenge}~${n}`;
  }
}

test('relay boxes need proof of work, once per challenge', async () => {
  const srv = await startTestServer({ powBits: 12 });
  try {
    const box = () => ({ id: crypto.randomBytes(16).toString('base64url'), keyHash: crypto.randomBytes(32).toString('hex') });
    const post = (headers, body) => fetch(`${srv.base}/api/relay/boxes`, {
      method: 'POST', headers: Object.assign({ 'content-type': 'application/json' }, headers), body: JSON.stringify(body),
    });
    assert.equal((await post({}, box())).status, 428, '解かないと作れない');
    const q = await (await fetch(`${srv.base}/api/pow?for=relay`)).json();
    assert.equal(q.bits, 12);
    const answer = solve(q.challenge, q.bits);
    const ok = await post({ 'x-kagi-pow': answer }, box());
    assert.notEqual(ok.status, 428, '解けば通る');
    assert.equal((await post({ 'x-kagi-pow': answer }, box())).status, 428, '同じ答えは二度使えない');
    const reg = await (await fetch(`${srv.base}/api/pow?for=register`)).json();
    const wrongUse = await post({ 'x-kagi-pow': solve(reg.challenge, reg.bits) }, box());
    assert.equal(wrongUse.status, 428, 'ほかの用途の答えは使えない');
    const bad = await post({ 'x-kagi-pow': `${q.challenge}~not-solved` }, box());
    assert.equal(bad.status, 428, 'でたらめな答えは通らない');
  } finally {
    srv.stop();
  }
});

test('rate limiting keeps no client addresses', () => {
  const src = fs.readFileSync(require.resolve('../lib/ratelimit'), 'utf8');
  assert.ok(!/check\(ip/.test(src), '回数の制限に IP アドレスを渡さない');
  const index = fs.readFileSync(require.resolve('../index.js'), 'utf8');
  // 渡すのは道の名前と、ログイン中かどうかなどの印だけ（接続元は渡さない）
  assert.ok(/limiter\.check\(pathname(?:, \{ skipAll \})?\)/.test(index));
});

test('difficulty rises automatically when many are solved, then is capped', async () => {
  const srv = await startTestServer({ powBits: 8 });
  try {
    const bitsNow = async () => (await (await fetch(`${srv.base}/api/pow?for=support`)).json()).bits;
    assert.equal(await bitsNow(), 8, 'ふだんの重さ');
    // 削除の申請の目安（10 分に 20 回）を超えるまで解く
    for (let i = 0; i < 45; i++) {
      const q = await (await fetch(`${srv.base}/api/pow?for=support`)).json();
      const res = await fetch(`${srv.base}/api/support/delete-request`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', 'x-kagi-pow': solve(q.challenge, q.bits) },
        body: JSON.stringify({ email: `nobody${i}@example.com` }),
      });
      assert.notEqual(res.status, 428);
    }
    const raised = await bitsNow();
    assert.ok(raised > 8 && raised <= 12, `攻撃のときは重くなる（${raised} ビット）`);
    assert.equal((await (await fetch(`${srv.base}/api/pow?for=relay`)).json()).bits, 8, 'ほかの用途は変わらない');
  } finally {
    srv.stop();
  }
});
