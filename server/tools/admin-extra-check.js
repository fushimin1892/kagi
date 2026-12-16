'use strict';

// 管理画面の緊急停止と、ログインの知らせの切り替え
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { startTestServer } = require('./test-server');

test('emergency stop blocks everything except admin, logs users out, and resumes', async () => {
  const srv = await startTestServer({ requireEmailVerification: false });
  try {
    const cfgFile = path.join(path.dirname(srv.dataDir), 'config.json');
    const admin = { 'x-admin-token': JSON.parse(fs.readFileSync(cfgFile, 'utf8')).adminToken, 'content-type': 'application/json' };
    const post = (p, body, headers = { 'content-type': 'application/json' }) =>
      fetch(srv.base + p, { method: 'POST', headers, body: JSON.stringify(body) });

    // 利用者を 1 人作ってログインしておく
    const sealed = { iv: Buffer.alloc(12).toString('base64'), ct: Buffer.alloc(32).toString('base64') };
    const reg = await post('/api/auth/register', { email: 'em@example.com', authKey: 'k'.repeat(44), wrappedDek: sealed });
    assert.equal(reg.status, 201);
    const login = await (await post('/api/auth/login', { email: 'em@example.com', authKey: 'k'.repeat(44) })).json();
    assert.ok(login.token);

    const on = await post('/api/admin/emergency', { on: true }, admin);
    assert.equal(on.status, 200);
    assert.equal((await fetch(`${srv.base}/api/health`)).status, 503, 'API は止まる');
    assert.equal((await fetch(`${srv.base}/app/`)).status, 503, 'アプリの配信も止まる');
    assert.equal((await fetch(`${srv.base}/admin`)).status, 200, '管理画面は使える');
    const ov = await (await fetch(`${srv.base}/api/admin/overview`, { headers: admin })).json();
    assert.ok(ov.emergency && ov.emergency.since, '管理画面に停止中と出る');
    assert.equal(ov.sessions, 0, '利用者のログインは切れている');

    const off = await post('/api/admin/emergency', { on: false }, admin);
    assert.equal(off.status, 200);
    assert.equal((await fetch(`${srv.base}/api/health`)).status, 200, '再開できる');
    const me = await fetch(`${srv.base}/api/auth/me`, { headers: { authorization: `Bearer ${login.token}` } });
    assert.equal(me.status, 401, '止める前のログインは使えない（入り直し）');
  } finally {
    srv.stop();
  }
});

test('login notification mail can be turned off and on', async () => {
  const srv = await startTestServer();
  try {
    const cfgFile = path.join(path.dirname(srv.dataDir), 'config.json');
    const admin = { 'x-admin-token': JSON.parse(fs.readFileSync(cfgFile, 'utf8')).adminToken, 'content-type': 'application/json' };
    const set = (on) => fetch(`${srv.base}/api/admin/login-mail`, { method: 'POST', headers: admin, body: JSON.stringify({ on }) });
    const state = async () => (await (await fetch(`${srv.base}/api/admin/overview`, { headers: admin })).json()).loginMail;
    assert.equal(await state(), true, '最初は知らせる');
    assert.equal((await set(false)).status, 200);
    assert.equal(await state(), false);
    assert.equal(JSON.parse(fs.readFileSync(cfgFile, 'utf8')).adminLoginMail, false, '設定に残る');
    assert.equal((await set(true)).status, 200);
    assert.equal(await state(), true);
  } finally {
    srv.stop();
  }
});
