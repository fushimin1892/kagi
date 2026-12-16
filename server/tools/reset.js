'use strict';

const fs = require('node:fs');
const path = require('node:path');

const { DATA_DIR, CONFIG_FILE } = require('../lib/home');
const { Store } = require('../lib/store');
const args = process.argv.slice(2);

const TEST_EMAIL = /^(smoke|fixture|ui|shots|media|recovery|darttest)\d+b?@example\.com$/;

function loadDb() {
  try { return Store.readAll(DATA_DIR); } catch { return null; }
}

function countAll(db) {
  return {
    users: Object.keys(db.users || {}).length,
    records: Object.keys(db.records || {}).length,
    videos: Object.keys(db.videos || {}).length,
    shares: Object.keys(db.shares || {}).length,
  };
}

async function runningPort() {
  let port = 8787;
  try {
    port = JSON.parse(fs.readFileSync(CONFIG_FILE, 'utf8')).port || port;
  } catch {}
  try {
    const res = await fetch(`http://127.0.0.1:${port}/api/health`, { signal: AbortSignal.timeout(1500) });
    return res.ok ? port : 0;
  } catch {
    return 0;
  }
}

function removeTests() {
  if (!Store.exists(DATA_DIR)) { console.log('保存データがありません。消すものはありません。'); return; }
  const store = new Store(DATA_DIR);
  const db = store.load();

  const doomed = Object.values(db.users || {})
    .filter((u) => TEST_EMAIL.test(String(u.emailLower || '')))
    .map((u) => u.id);
  if (!doomed.length) { console.log('確認用アカウントは残っていません。'); return; }

  for (const id of doomed) {
    for (const [k, s] of Object.entries(db.sessions || {})) if (s.userId === id) delete db.sessions[k];
    for (const [k, r] of Object.entries(db.records || {})) if (r.userId === id) delete db.records[k];
    for (const [k, s] of Object.entries(db.shares || {})) if (s.userId === id) delete db.shares[k];
    for (const [k, v] of Object.entries(db.videos || {})) if (v.userId === id) delete db.videos[k];
    delete db.users[id];
    try { fs.rmSync(path.join(DATA_DIR, 'videos', id), { recursive: true, force: true }); } catch {}
  }
  store.flushSync();
  console.log(`確認用アカウント ${doomed.length} 件を削除しました。`);
  console.log('残り:', JSON.stringify(countAll(db)));
}

function removeAll() {
  const db = loadDb();
  if (db) {
    console.log('現在の中身:', JSON.stringify(countAll(db)));
    if (!args.includes('--yes')) {
      console.log('\nすべて削除するには  node tools/reset.js --yes');
      console.log('確認用アカウントだけなら  node tools/reset.js --tests');
      return;
    }
  }
  const dbFiles = Store.fileNames().flatMap((name) => [path.join(DATA_DIR, name), path.join(DATA_DIR, `${name}.tmp`)]);
  for (const target of [...dbFiles, path.join(DATA_DIR, 'videos'), path.join(DATA_DIR, 'outbox')]) {
    try { fs.rmSync(target, { recursive: true, force: true }); } catch {}
  }
  fs.mkdirSync(path.join(DATA_DIR, 'videos'), { recursive: true });
  console.log('サーバーのデータをすべて削除しました。');
}

async function main() {
  const port = await runningPort();
  if (port) {
    console.log(`サーバーが動いています（ポート ${port}）。先に止めてから実行してください。`);
    console.log('動いたままだと、サーバーが次に保存したときに削除が元に戻ります。');
    process.exitCode = 1;
    return;
  }
  if (args.includes('--tests')) removeTests();
  else removeAll();
}

main();
