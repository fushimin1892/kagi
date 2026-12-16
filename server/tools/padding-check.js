'use strict';

// 通信量の偽装: API の応答の大きさが段にそろうこと、読み捨てのやり取りが月の転送量に数えられないこと
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { startTestServer } = require('./test-server');
const { padTarget } = require('../lib/util');

test('padTarget rounds sizes up to steps', () => {
  assert.equal(padTarget(10), 1024);
  assert.equal(padTarget(1025), 2048);
  assert.equal(padTarget(65536), 65536);
  assert.equal(padTarget(65537), 131072);
});

test('API responses are padded and cover traffic is not metered', async () => {
  const srv = await startTestServer();
  try {
    const sizes = new Set();
    for (const route of ['/api/health', '/api/auth/params']) {
      const res = await fetch(srv.base + route, {
        method: route === '/api/health' ? 'GET' : 'POST',
        body: route === '/api/health' ? undefined : JSON.stringify({ email: 'nobody@example.com' }),
      });
      const text = await res.text();
      const size = Buffer.byteLength(text, 'utf8');
      assert.equal(size, padTarget(size), `${route} は段の大きさ（${size}）`);
      const json = JSON.parse(text);
      assert.equal(typeof json._p, 'string', `${route} に読み捨ての _p がある`);
      sizes.add(size);
    }

    const cfg = JSON.parse(fs.readFileSync(path.join(path.dirname(srv.dataDir), 'config.json')));
    const headers = { 'x-admin-token': cfg.adminToken };
    const traffic = async () => {
      const res = await fetch(`${srv.base}/api/admin/overview`, { headers });
      assert.equal(res.status, 200);
      return (await res.json()).traffic.bytes;
    };
    const before = await traffic();
    let received = 0;
    for (let i = 0; i < 20; i++) {
      const res = await fetch(`${srv.base}/api/cover`, { method: 'POST', body: Buffer.alloc(4096) });
      assert.equal(res.status, 200);
      received += (await res.arrayBuffer()).byteLength;
    }
    const after = await traffic();
    assert.ok(received >= 20 * 512, '読み捨ての応答が返る');
    // 増えたのは、1 回目の overview の応答（偽装の分を除いた中身）だけ
    assert.ok(after - before < 8 * 1024, `月の転送量は偽装の分を数えない（増えた分 ${after - before}）`);
  } finally {
    srv.stop();
  }
});
