'use strict';

// 保存ファイルの暗号化（AES-256-GCM）: 平文が残らないこと・鍵が無いと読めないこと・書き換えに気づくこと・
// 以前の平文のファイルを起動時に暗号化し直すこと
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { Store } = require('../lib/store');

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-crypt-'));
const sample = () => ({
  version: 1,
  users: { u1: { id: 'u1', emailHash: 'MARK-u1-secret', createdAt: '2026-10-14' } },
  sessions: { s1: { userId: 'u1' } },
  records: { n1: { id: 'n1', type: 'note', ownerId: 'u1', data: { iv: 'x', ct: 'NOTE-CIPHER' } } },
  videos: {},
  shares: {},
});

test('files are AES-256-GCM encrypted and read back', () => {
  const dir = tmp();
  const key = crypto.randomBytes(32);
  const s = new Store(dir, key);
  s.load();
  Object.assign(s.data, sample());
  s.flushSync();
  const text = Store.readAllText(dir);
  assert.ok(!text.includes('MARK-u1-secret') && !text.includes('NOTE-CIPHER') && !text.includes('"u1"'), '平文が残っていない');
  assert.ok(text.includes('kagi-enc-v1'));
  const back = new Store(dir, key).load();
  assert.equal(back.users.u1.emailHash, 'MARK-u1-secret');
  assert.equal(back.records.n1.data.ct, 'NOTE-CIPHER');
});

test('without the key the server refuses to start', () => {
  const dir = tmp();
  const s = new Store(dir, crypto.randomBytes(32));
  s.load();
  Object.assign(s.data, sample());
  s.flushSync();
  assert.throws(() => new Store(dir, null).load(), /起動を停止/);
  assert.throws(() => new Store(dir, crypto.randomBytes(32)).load(), /起動を停止/);
});

test('swapping or editing a file is detected', () => {
  const dir = tmp();
  const key = crypto.randomBytes(32);
  const s = new Store(dir, key);
  s.load();
  Object.assign(s.data, sample());
  s.flushSync();
  // 別のファイルの中身と入れ替える（ファイル名も確かめるので気づく）
  fs.copyFileSync(path.join(dir, 'notes.json'), path.join(dir, 'users.json'));
  assert.throws(() => new Store(dir, key).load(), /起動を停止/);
});

test('plaintext files from before are encrypted at startup', () => {
  const dir = tmp();
  const plain = new Store(dir, null);
  plain.load();
  Object.assign(plain.data, sample());
  plain.flushSync();
  assert.ok(Store.readAllText(dir).includes('MARK-u1-secret'));
  const key = crypto.randomBytes(32);
  const s = new Store(dir, key);
  assert.equal(s.load().users.u1.emailHash, 'MARK-u1-secret');
  assert.ok(!Store.readAllText(dir).includes('MARK-u1-secret'), '起動時に暗号化し直した');
  assert.equal(new Store(dir, key).load().users.u1.emailHash, 'MARK-u1-secret');
});

test('secret settings in config.json are encrypted, others stay readable', () => {
  const { readConfigFile, writeConfigFile, updateConfigFile, hasPlainSecrets } = require('../lib/config-file');
  const dir = tmp();
  const file = path.join(dir, 'config.json');
  const key = crypto.randomBytes(32);
  fs.writeFileSync(file, JSON.stringify({
    port: 8787,
    adminToken: 'TOKEN-SECRET-123456789012345678901234',
    emailPepper: 'PEPPER-SECRET',
    memoTag: { salt: 'SALT-SECRET', iterations: 200000, mark: 'MARK-SECRET' },
    mail: { mode: 'smtp', from: 'FROM@example.com', smtp: { host: 'smtp.gmail.com', user: 'USER@example.com', pass: 'PASS-SECRET' } },
  }));
  assert.ok(hasPlainSecrets(file));
  updateConfigFile(file, () => {}, key);
  const raw = fs.readFileSync(file, 'utf8');
  for (const word of ['TOKEN-SECRET', 'PEPPER-SECRET', 'SALT-SECRET', 'MARK-SECRET', 'FROM@example.com', 'USER@example.com', 'PASS-SECRET']) {
    assert.ok(!raw.includes(word), `${word} が平文で残っていない`);
  }
  assert.ok(raw.includes('"port": 8787') && raw.includes('smtp.gmail.com'), '秘密でない項目は読めるまま');
  assert.ok(!hasPlainSecrets(file));
  const back = readConfigFile(file, key);
  assert.equal(back.adminToken, 'TOKEN-SECRET-123456789012345678901234');
  assert.equal(back.memoTag.mark, 'MARK-SECRET');
  assert.equal(back.mail.smtp.pass, 'PASS-SECRET');
  assert.throws(() => readConfigFile(file, null), /鍵/);
  // 書き換えても、秘密の項目は暗号化されたまま
  updateConfigFile(file, (c) => { c.registrationOpen = false; c.adminPasswordHash = 'HASH-SECRET'; }, key);
  const raw2 = fs.readFileSync(file, 'utf8');
  assert.ok(!raw2.includes('HASH-SECRET') && !raw2.includes('PASS-SECRET'));
  assert.equal(readConfigFile(file, key).adminPasswordHash, 'HASH-SECRET');
  writeConfigFile(file, { port: 1 }, null);
  assert.equal(readConfigFile(file, null).port, 1);
});

test('a failed save is retried without waiting for the next change', async (t) => {
  const dir = tmp();
  const s = new Store(dir, null);
  s.load();
  s.flushSync();
  t.mock.method(console, 'error', () => {});
  const rename = t.mock.method(fs, 'renameSync');
  rename.mock.mockImplementationOnce(() => { throw new Error('EPERM'); });
  s.data.adminPins = { d: 'RETRY-MARK' };
  s.touch();
  await new Promise((r) => setTimeout(r, 400));
  assert.ok(!Store.readAllText(dir).includes('RETRY-MARK'), '1 回目の保存は失敗している');
  await new Promise((r) => setTimeout(r, 1200));
  assert.ok(Store.readAllText(dir).includes('RETRY-MARK'), '自動で保存し直した');
});
