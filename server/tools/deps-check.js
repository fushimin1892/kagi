'use strict';

// 使っている部品（サーバーの npm と、アプリの Flutter / Dart）に、守りの問題が見つかっていないかを確かめる。
// 公開の脆弱性データベース OSV（https://osv.dev）に、部品の名前と版だけを問い合わせる。
// 問題が見つかったときだけ管理者にメールする（見つからなければ何も送らない）。
//   node tools/deps-check.js          （仮想マシンの kagi-deps.timer から月に 1 回）
//   node tools/deps-check.js --print  （パソコンで結果を見るだけ。メールは送らない）

const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.join(__dirname, '..');
const NPM_LOCK = path.join(ROOT, 'package-lock.json');
// アプリの部品の一覧。npm run build:web のときに C:\src\kagi\pubspec.lock から写す
const PUB_LOCK = path.join(ROOT, 'deps', 'app-pubspec.lock');
const OSV = 'https://api.osv.dev/v1/querybatch';
const NODE_INDEX = 'https://nodejs.org/dist/index.json';
// アプリに同梱している部品（npm から取ったもの）
const BUNDLED = [{ ecosystem: 'npm', name: 'hash-wasm', version: '4.12.0' }];

// Node.js 本体: 同じ大きな版の中に、守りの直しを含む新しい版が出ていれば知らせる
async function nodeCheck() {
  const res = await fetch(NODE_INDEX, { signal: AbortSignal.timeout(30000) });
  if (!res.ok) throw new Error(`Node.js の版の一覧を取れませんでした（HTTP ${res.status}）`);
  const list = await res.json();
  const cur = process.version.slice(1).split('.').map(Number);
  const newer = (v) => {
    const x = v.slice(1).split('.').map(Number);
    return x[0] === cur[0] && (x[1] > cur[1] || (x[1] === cur[1] && x[2] > cur[2]));
  };
  if (!list.some((r) => r.security && newer(r.version))) return null;
  const latest = list.find((r) => newer(r.version)).version;
  return `Node.js ${process.version} → ${latest} に上げてください（守りの直しを含む版が出ています）`;
}

function npmPackages() {
  const lock = JSON.parse(fs.readFileSync(NPM_LOCK, 'utf8'));
  const out = [];
  for (const [key, p] of Object.entries(lock.packages || {})) {
    if (!key || p.dev || !p.version) continue;
    out.push({ ecosystem: 'npm', name: key.replace(/^.*node_modules\//, ''), version: p.version });
  }
  return out;
}

function pubPackages() {
  if (!fs.existsSync(PUB_LOCK)) return [];
  const out = [];
  let name = null;
  let source = null;
  for (const line of fs.readFileSync(PUB_LOCK, 'utf8').split(/\r?\n/)) {
    let m;
    if ((m = /^ {2}([A-Za-z0-9_]+):\s*$/.exec(line))) { name = m[1]; source = null; continue; }
    if ((m = /^ {4}source:\s*(\S+)/.exec(line))) { source = m[1]; continue; }
    if ((m = /^ {4}version:\s*"([^"]+)"/.exec(line)) && name && source === 'hosted') {
      out.push({ ecosystem: 'Pub', name, version: m[1] });
    }
  }
  return out;
}

async function query(pkgs) {
  const found = [];
  for (let i = 0; i < pkgs.length; i += 500) {
    const part = pkgs.slice(i, i + 500);
    const res = await fetch(OSV, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ queries: part.map((p) => ({ package: { name: p.name, ecosystem: p.ecosystem }, version: p.version })) }),
      signal: AbortSignal.timeout(30000),
    });
    if (!res.ok) throw new Error(`OSV が応答しませんでした（HTTP ${res.status}）`);
    const body = await res.json();
    (body.results || []).forEach((r, n) => {
      const ids = (r.vulns || []).map((v) => v.id);
      if (ids.length) found.push({ ...part[n], ids });
    });
  }
  return found;
}

async function main() {
  const printOnly = process.argv.includes('--print');
  const pkgs = [...npmPackages(), ...BUNDLED, ...pubPackages()];
  const found = await query(pkgs);
  const lines = found.map((f) => `- ${f.ecosystem === 'npm' ? 'サーバー' : 'アプリ'}: ${f.name} ${f.version}（${f.ids.join(', ')}）`);
  const node = await nodeCheck();
  if (node) lines.unshift(`- ${node}`);
  console.log(`部品を確かめました: Node.js ${process.version}・部品 ${pkgs.length} 個 → 問題 ${lines.length} 件`);
  if (lines.length) console.log(lines.join('\n'));
  if (!lines.length || printOnly) return;

  const HOME = require('../lib/home');
  const { Mailer } = require('../lib/mail');
  const { adminAddress } = require('../routes/support');
  // 送信用のメールアカウントなどは暗号化されている（鍵は systemd が渡す: LoadCredential）
  const config = require('../lib/config-file').readConfigFile(process.env.KAGI_CONFIG || HOME.CONFIG_FILE);
  const mailer = new Mailer(config.mail, path.join(HOME.DATA_DIR, 'outbox'));
  await mailer.send({
    to: adminAddress(config),
    subject: `【Kagi】使っている部品に守りの問題が ${lines.length} 件見つかりました`,
    text: [
      '月に 1 回の部品の点検で、守りの問題が見つかった部品があります。',
      '',
      ...lines,
      '',
      'くわしくは https://osv.dev/vulnerability/（番号） で見られます。',
      'パソコンで部品を新しくしてから（サーバー: npm update、アプリ: flutter pub upgrade）、作り直して本番に出してください。',
    ].join('\n'),
  });
}

main().catch((err) => {
  console.error(`部品の点検に失敗しました: ${err && err.message ? err.message : err}`);
  process.exitCode = 1;
});
