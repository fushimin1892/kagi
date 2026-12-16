'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const { startTestServer } = require('./test-server');

const CHROME = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0;
let failed = 0;
const assert = (cond, name, detail) => {
  if (cond) { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}`); return; }
  failed++;
  console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`);
  throw new Error(`中断: ${name}`);
};

function signingKey() {
  const file = path.join(process.env.LOCALAPPDATA, 'Kagi', 'signing', 'app-sign.key');
  const ps = `$s=(Get-Content '${file}' -Raw).Trim()|ConvertTo-SecureString;$b=[Runtime.InteropServices.Marshal]::SecureStringToBSTR($s);[Runtime.InteropServices.Marshal]::PtrToStringBSTR($b)`;
  const r = spawnSync('powershell', ['-NoProfile', '-Command', ps], { encoding: 'utf8' });
  if (r.status !== 0 || !r.stdout.includes('PRIVATE KEY')) throw new Error('署名鍵を読めません（tools/sign.ps1 を一度実行してください）');
  return r.stdout.trim();
}

function sign(publicDir, key) {
  const r = spawnSync(process.execPath, [path.join(__dirname, 'sign-release.js'), 'sign'], {
    env: Object.assign({}, process.env, { KAGI_SIGN_KEY: key, KAGI_PUBLIC_DIR: publicDir }), encoding: 'utf8',
  });
  if (r.status !== 0) throw new Error('署名に失敗: ' + r.stderr);
}

let seq = 0;
const pending = new Map();
function send(ws, method, params) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params: params || {} }));
  });
}
async function ev(ws, expression) {
  const r = await send(ws, 'Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
  return r.result.value;
}
async function until(ws, expression, ms = 30000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    try { if (await ev(ws, expression)) return true; } catch {}
    await sleep(300);
  }
  return false;
}
const lockShown = "(() => { const b = document.getElementById('lock'); return !!b && !b.hidden; })()";

async function openBrowser(work) {
  const port = 9600 + Math.floor(Math.random() * 300);
  const chrome = spawn(CHROME, ['--headless=new', '--no-sandbox', '--no-first-run', '--window-size=390,844',
    '--enable-unsafe-swiftshader', '--use-gl=angle', '--use-angle=swiftshader',
    `--remote-debugging-port=${port}`, `--user-data-dir=${path.join(work, 'profile')}`, 'about:blank'], { stdio: 'ignore' });
  let page;
  for (let i = 0; i < 80 && !page; i++) {
    try { page = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).find((t) => t.type === 'page'); } catch {}
    if (!page) await sleep(250);
  }
  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener('open', r, { once: true }));
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    if (m.id && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.error ? p.reject(new Error(m.error.message)) : p.resolve(m.result); }
  });
  await send(ws, 'Page.enable');
  return { chrome, ws };
}

const pinnedExpr = "caches.open('kagi-app-v1').then((c) => c.match('/__kagi_release__')).then((r) => !!r && !!navigator.serviceWorker.controller)";

async function phoneSide(work, pub, key) {
  const srv = await startTestServer({}, { publicDir: pub });
  const { chrome, ws } = await openBrowser(work);
  const open = async () => { await send(ws, 'Page.navigate', { url: `${srv.base}/app/` }); await sleep(1500); };
  try {
    console.log(`\n\x1b[1mA. iPhone 側の見張り\x1b[0m  →  ${srv.base}`);

    console.log('\n\x1b[1m1. 本物を取り込む\x1b[0m');
    await open();
    assert(await until(ws, pinnedExpr, 60000), '署名を確かめたアプリを端末に保存した');
    await ev(ws, "localStorage.setItem('kagi-probe', 'secret-key-material'); true");

    console.log('\n\x1b[1m2. 誤って消さない\x1b[0m');
    fs.appendFileSync(path.join(pub, 'share-sw.js'), '\n');
    sign(pub, key);
    await open();
    await sleep(5000);
    assert(!(await ev(ws, lockShown)), '署名付きの正しい更新ではロックしない');
    const relFile = path.join(pub, 'app', 'release.json');
    fs.renameSync(relFile, relFile + '.away');
    fs.appendFileSync(path.join(pub, 'share-sw.js'), '\n');
    await open();
    await sleep(9000);
    assert(!(await ev(ws, lockShown)), '署名ファイルが取れない（通信障害・停止中）だけではロックしない');
    assert(await ev(ws, "localStorage.getItem('kagi-probe') === 'secret-key-material'"), 'その間も端末のデータは消さない');
    fs.renameSync(relFile + '.away', relFile);
    sign(pub, key);
    await open();
    await sleep(3000);

    console.log('\n\x1b[1m3. 署名の無い見張り役にすり替えると、消去してロック\x1b[0m');
    fs.appendFileSync(path.join(pub, 'share-sw.js'), "\nself.addEventListener('fetch', function () {});\n");
    await open();
    assert(await until(ws, lockShown, 30000), '確かめ直しても署名と違うので、ロック画面を出した');
    await sleep(6500);
    assert(await ev(ws, "localStorage.getItem('kagi-probe') === null"), '端末に保存していた鍵・データを消去した');
    assert(await ev(ws, "caches.keys().then((k) => k.length === 0)"), '端末に置いていた暗号文・アプリの控えも消去した');
    await open();
    assert(await until(ws, lockShown, 15000), '開き直してもロックされたまま');
    assert(!(await ev(ws, "!!document.querySelector('flutter-view, flt-glass-pane')")), 'ロック中はアプリが起動せず、操作できない');

    console.log('\n\x1b[1m4. 直して署名し直すと、再確認で解除できる\x1b[0m');
    sign(pub, key);
    await ev(ws, "document.getElementById('lock-recheck').click(); true");
    await sleep(3000);
    assert(await until(ws, "(() => { const b = document.getElementById('lock'); return !!b && b.hidden; })()", 20000), '安全が確かめられるとロックが解ける');

    console.log('\n\x1b[1m5. 偽の署名の更新を配ると、ロック\x1b[0m');
    await until(ws, pinnedExpr, 60000);
    const rel = JSON.parse(fs.readFileSync(relFile, 'utf8'));
    const body = JSON.parse(rel.payload);
    body.version += 1000;
    body.files['main.dart.js'] = '0'.repeat(64);
    fs.writeFileSync(relFile, JSON.stringify({ payload: JSON.stringify(body), sig: rel.sig }));
    await open();
    assert(await until(ws, lockShown, 30000), '署名の合わない更新に気づき、起動前にロックした');
    assert(!(await ev(ws, "!!document.querySelector('flutter-view, flt-glass-pane')")), '偽の更新ではアプリを起動しない');
    sign(pub, key);
  } finally {
    try { ws.close(); } catch {}
    chrome.kill();
    srv.stop();
  }
}

async function serverSide(pub, key, pubKeyFile) {
  sign(pub, key);
  const srv = await startTestServer({}, { publicDir: pub, signPublicKey: pubKeyFile, guardIntervalMs: 1000 });
  try {
    console.log(`\n\x1b[1mB. サーバー側の見張り\x1b[0m  →  ${srv.base}`);
    assert((await fetch(`${srv.base}/api/health`)).status === 200, '署名どおりなら普通に動いている');
    fs.appendFileSync(path.join(pub, 'app', 'manifest.json'), ' ');
    let status = 0;
    for (let i = 0; i < 20 && status !== 503; i++) { await sleep(500); status = (await fetch(`${srv.base}/api/health`)).status; }
    assert(status === 503, '署名と違うファイルが続けて見つかったので、API を止めた', `status=${status}`);
    const appPage = await fetch(`${srv.base}/app/`);
    assert(appPage.status === 503 && (await appPage.text()).includes('利用を止めています'), 'アプリの配信も止めた（利用者は使えない）');
    const adminPage = await fetch(`${srv.base}/admin`);
    assert(adminPage.status === 200, '管理画面だけは開ける');
    const adminScripts = [...(await adminPage.text()).matchAll(/<script[^>]*\bsrc="([^"]+)"/g)].map((m) => m[1]);
    const scriptStatus = await Promise.all(adminScripts.map(async (src) => `${src}=${(await fetch(`${srv.base}${src}`)).status}`));
    assert(adminScripts.length > 0 && scriptStatus.every((s) => s.endsWith('=200')),
      '止めている間も、管理画面が読み込むスクリプトは取れる（操作できる）', scriptStatus.join(', '));
    assert((await fetch(`${srv.base}/share-page.js`)).status === 503, '利用者向けのスクリプトは止めたまま');
    const cfg = JSON.parse(fs.readFileSync(path.join(path.dirname(srv.dataDir), 'config.json'), 'utf8'));
    const headers = { 'x-admin-token': cfg.adminToken };
    const ov = await (await fetch(`${srv.base}/api/admin/overview`, { headers })).json();
    assert(ov.integrity.locked && ov.integrity.problems.some((p) => p.includes('manifest.json')), '管理画面に止めた理由（違っていたファイル）が出る');
    await sleep(500);
    const outbox = path.join(srv.dataDir, 'outbox');
    const mails = fs.existsSync(outbox) ? fs.readdirSync(outbox).map((n) => fs.readFileSync(path.join(outbox, n), 'utf8')) : [];
    assert(mails.some((t) => t.includes('改ざんを検知したため')), '管理者にメールで知らせた');
    sign(pub, key);
    await sleep(2500);
    assert((await fetch(`${srv.base}/api/health`)).status === 503, '署名が戻っても、管理者が確かめるまでは止めたまま');
    const re = await (await fetch(`${srv.base}/api/admin/integrity/check`, { method: 'POST', headers })).json();
    assert(!re.locked && (await fetch(`${srv.base}/api/health`)).status === 200, '管理者が「もう一度確かめる」で再開できる');
  } finally {
    srv.stop();
  }
}

async function main() {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-guard-'));
  const pub = path.join(work, 'public');
  fs.cpSync(path.join(__dirname, '..', 'public'), pub, { recursive: true, filter: (src) => !src.endsWith('kagi.apk') });
  const key = signingKey();
  const pubKeyFile = path.join(process.env.LOCALAPPDATA, 'Kagi', 'signing', 'app-sign.pub.json');
  sign(pub, key);
  console.log('\n\x1b[1m改ざんの見張りの確認\x1b[0m');
  try {
    await phoneSide(work, pub, key);
    await serverSide(pub, key, pubKeyFile);
  } finally {
    setTimeout(() => { try { fs.rmSync(work, { recursive: true, force: true }); } catch {} }, 1500);
  }
}

main().then(() => {
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = failed ? 1 : 0;
}).catch((err) => {
  if (!String(err.message).startsWith('中断')) { failed++; console.log(`\n\x1b[31m${err.stack}\x1b[0m`); }
  console.log(`\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = 1;
});
