'use strict';

// 管理画面のパスキー（2 段階認証）を、実際のブラウザ（Chrome）で通しで確かめる。
// 指紋や顔の代わりに、Chrome の仮想の認証器を使う。使い捨てのサーバーで動くので本番には触れない。
//   node tools/passkey-check.js
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startTestServer, killTree } = require('./test-server');

const PORT = 9341;
const CHROME = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const ADMIN_PW = 'Kagi-Passkey-Check-2026!';

let passed = 0;
let failed = 0;
function assert(cond, name, detail) {
  if (cond) { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}`); return; }
  failed++;
  console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`);
  throw new Error(`中断: ${name}`);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let seq = 0;
const pending = new Map();
function send(ws, method, params) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params: params || {} }));
    setTimeout(() => { if (pending.has(id)) { pending.delete(id); reject(new Error(`${method} がタイムアウト`)); } }, 60000);
  });
}
async function ev(ws, expression) {
  const r = await send(ws, 'Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true, userGesture: true });
  if (r.exceptionDetails) throw new Error(`評価エラー: ${r.exceptionDetails.exception?.description || r.exceptionDetails.text}`);
  return r.result.value;
}
async function waitFor(ws, expression, label, timeoutMs = 15000) {
  const until = Date.now() + timeoutMs;
  let last;
  while (Date.now() < until) {
    last = await ev(ws, expression).catch((e) => e.message);
    if (last === true) return;
    await sleep(200);
  }
  throw new Error(`${label} が来ません（${last}）`);
}
const visible = (id) => `!document.getElementById('${id}').classList.contains('hidden')`;
const msg = `document.getElementById('msg').textContent`;
const click = (ws, id) => ev(ws, `document.getElementById('${id}').click()`);
const fill = (ws, id, v) => ev(ws, `(() => { const e = document.getElementById('${id}'); e.value = ${JSON.stringify(v)}; e.dispatchEvent(new Event('input', { bubbles: true })); })()`);
const submit = (ws, id) => ev(ws, `document.getElementById('${id}').requestSubmit()`);

async function main(srv) {
  // WebAuthn は IP アドレスでは使えないので localhost で開く
  const base = srv.base.replace('127.0.0.1', 'localhost');
  console.log(`\n\x1b[1m管理画面のパスキー（実際のブラウザ）\x1b[0m  →  ${base}/admin`);
  const token = JSON.parse(fs.readFileSync(path.join(path.dirname(srv.dataDir), 'config.json'), 'utf8')).adminToken;
  const setup = await fetch(`${base}/api/admin/setup`, {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ token, password: ADMIN_PW }),
  });
  assert(setup.status === 200, '管理者を登録した');

  const profile = path.join(os.tmpdir(), `kagi-passkey-${Date.now()}`);
  fs.mkdirSync(profile, { recursive: true });
  const chrome = spawn(CHROME, ['--headless=new', '--disable-gpu', '--no-first-run', `--remote-debugging-port=${PORT}`,
    `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
  try {
    let target;
    for (let i = 0; i < 40 && !target; i++) {
      try { target = (await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json()).find((t) => t.type === 'page'); } catch {}
      if (!target) await sleep(250);
    }
    assert(!!target, 'Chrome を起動した');
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = () => reject(new Error('CDP に接続できません')); });
    ws.onmessage = (e) => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.error ? p.reject(new Error(m.error.message)) : p.resolve(m.result); }
    };
    await send(ws, 'Runtime.enable');
    await send(ws, 'WebAuthn.enable');
    const { authenticatorId } = await send(ws, 'WebAuthn.addVirtualAuthenticator', { options: {
      protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true,
      isUserVerified: true, automaticPresenceSimulation: true,
    } });

    await send(ws, 'Page.navigate', { url: `${base}/admin` });
    await waitFor(ws, visible('gate'), 'ログイン画面');
    await fill(ws, 'password', ADMIN_PW);
    await submit(ws, 'gateForm');
    await waitFor(ws, visible('main'), '管理画面');
    assert(true, 'パスワードで入れた（パスキーはまだ無い）');

    // あまり使わない設定のカード（上限・メモの合言葉）だけ閉じたり開いたりでき、最初は閉じている。開き直しても覚えている
    const toggle = `document.querySelector('#limitsCard > h2 > .card-toggle')`;
    const bodyShown = `getComputedStyle(document.querySelector('#limitsCard > .card-body')).display !== 'none'`;
    assert(await ev(ws, `!(${bodyShown}) && ${toggle}.getAttribute('aria-expanded') === 'false'`), 'あまり使わないカード（上限）は、最初は閉じている');
    await ev(ws, `${toggle}.click(); true`);
    assert(await ev(ws, bodyShown), '見出しを押すと開く');
    await send(ws, 'Page.reload', {});
    await waitFor(ws, visible('main'), '開き直した管理画面');
    assert(await ev(ws, bodyShown), '開き直しても、開いたカードは開いたまま');
    await ev(ws, `${toggle}.click(); true`);
    assert(await ev(ws, `!(${bodyShown})`), 'もう一度押すと閉じる');
    assert(await ev(ws, `document.querySelectorAll('.card-toggle').length === 2`),
      '閉じられるのは、あまり使わない 2 枚だけ（ほかは 1 行ずつの一覧）');
    // 行の右の小さなボタンで、その下の入力欄が開く
    assert(await ev(ws, `document.getElementById('pkPanel').classList.contains('hidden')`), 'パスキーの入力欄は、最初は閉じている');
    await ev(ws, `document.querySelector('[data-open="pkPanel"]').click(); true`);
    assert(await ev(ws, `!document.getElementById('pkPanel').classList.contains('hidden')`), '「追加」を押すと、パスキーの入力欄が開く');

    // 管理者の PIN: 間違えても、知らせは説明の場所に出て、キーの位置は動かない
    await ev(ws, `document.getElementById('pinSet').click(); true`);
    await fill(ws, 'newPin', '246813');
    await fill(ws, 'newPin2', '246813');
    await submit(ws, 'pinFormEl');
    await waitFor(ws, `${msg}.includes('PIN')`, 'PIN の設定');
    await click(ws, 'logout');
    await waitFor(ws, visible('pinGate'), 'PIN の画面');
    const keyRect = `JSON.stringify(document.querySelector('#keypad button[data-key="1"]').getBoundingClientRect())`;
    const before = await ev(ws, keyRect);
    const okKey = `document.querySelector('#keypad button[data-key="ok"]')`;
    assert(await ev(ws, `${okKey}.disabled && getComputedStyle(${okKey}).opacity === '0.5'`), '管理画面: 「入る」は 4 桁打つまで薄く、押せない');
    for (const k of ['9', '9', '9']) await ev(ws, `document.querySelector('#keypad button[data-key="${k}"]').click(); true`);
    assert(await ev(ws, `${okKey}.disabled`), '管理画面: 3 桁ではまだ押せない');
    await ev(ws, `document.querySelector('#keypad button[data-key="9"]').click(); true`);
    assert(await ev(ws, `!${okKey}.disabled`), '管理画面: 4 桁で「入る」が押せるようになる');
    await ev(ws, `${okKey}.click(); true`);
    await waitFor(ws, `document.getElementById('pinNote').classList.contains('error')`, '間違えたときの知らせ');
    const after = await ev(ws, keyRect);
    assert(before === after, '管理画面: PIN を間違えても、キーの位置がずれない', `${before} → ${after}`);
    assert(await ev(ws, `/違います/.test(document.getElementById('pinNote').textContent) && !document.getElementById('msg').classList.contains('show')`),
      '管理画面: 間違えたときの知らせは、画面の上ではなく説明の場所に出る');
    assert(await ev(ws, `getComputedStyle(document.querySelector('#keypad button[data-key="1"]')).fontFamily.includes('KagiPin') && !!document.querySelector('#keypad button[data-key="del"] svg')`),
      '管理画面: 利用者のアプリと同じ字体（KagiPin）と、同じ形の ⌫ のアイコンを使う');
    await click(ws, 'usePassword');
    await waitFor(ws, visible('gate'), 'パスワードの画面');
    await fill(ws, 'password', ADMIN_PW);
    await submit(ws, 'gateForm');
    await waitFor(ws, visible('main'), 'PIN の確認の後の管理画面');
    // このあとの確かめはパスワードの画面から始めるので、この端末の PIN を外しておく
    await ev(ws, `window.confirm = () => true; document.getElementById('pinRemove').click(); true`);
    await waitFor(ws, `${msg}.includes('PIN をやめました')`, 'PIN を外す');

    await waitFor(ws, visible('passkeyCard'), 'パスキーの欄');
    await fill(ws, 'pkName', 'テスト端末');
    await fill(ws, 'pkPw', ADMIN_PW);
    await submit(ws, 'passkeyForm');
    await waitFor(ws, visible('pkCreate'), '「パスキーを作る」ボタン');
    await click(ws, 'pkCreate');
    await waitFor(ws, `${msg}.includes('パスキーを登録しました')`, '登録の知らせ');
    await waitFor(ws, `document.getElementById('passkeys').textContent.includes('テスト端末')`, '一覧の表示', 8000);
    assert(true, '管理画面からパスキーを登録でき、一覧に出る');
    const creds = await send(ws, 'WebAuthn.getCredentials', { authenticatorId });
    assert(creds.credentials.length === 1, '端末（仮想の認証器）にパスキーが 1 つできた', JSON.stringify(creds).slice(0, 200));

    await click(ws, 'logout');
    await waitFor(ws, visible('gate'), 'ログアウト後のログイン画面');
    await fill(ws, 'password', ADMIN_PW);
    await submit(ws, 'gateForm');
    await waitFor(ws, visible('passkeyGate'), 'パスキーの画面');
    assert(await ev(ws, `document.getElementById('main').classList.contains('hidden')`), 'パスワードの後、パスキーで確かめるまでは管理画面が出ない');
    await click(ws, 'passkeyGo');
    await waitFor(ws, visible('main'), 'パスキーの後の管理画面');
    assert(true, 'パスキーで確かめると管理画面に入れる');

    // 回復コード: 管理画面で作り、パスキーの代わりに使って入る
    await ev(ws, `window.confirm = () => true; true`);
    await ev(ws, `document.getElementById('rcPanel').classList.contains('hidden') && document.getElementById('rcOpen').click(); true`);
    await fill(ws, 'rcPw', ADMIN_PW);
    await submit(ws, 'rcForm');
    await waitFor(ws, visible('rcShow'), '回復コードの表示');
    const codes = await ev(ws, `[...document.querySelectorAll('#rcList li')].map((li) => li.textContent)`);
    assert(codes.length === 10, '管理画面で回復コードを 10 個作れて、その場で表示される', JSON.stringify(codes));
    await click(ws, 'rcDone');
    assert(await ev(ws, `document.getElementById('rcList').children.length === 0 && document.getElementById('rcShow').classList.contains('hidden')`), '「紙に控えました」で表示を消す');
    await click(ws, 'logout');
    await waitFor(ws, visible('gate'), 'ログイン画面（回復コード）');
    await fill(ws, 'password', ADMIN_PW);
    await submit(ws, 'gateForm');
    await waitFor(ws, visible('passkeyGate'), 'パスキーの画面（回復コード）');
    await waitFor(ws, visible('useRecovery'), '「パスキーが使えないとき」');
    await click(ws, 'useRecovery');
    await fill(ws, 'rcCode', codes[3]);
    await submit(ws, 'recoveryForm');
    await waitFor(ws, visible('main'), '回復コードの後の管理画面');
    assert(/残り 9 個/.test(await ev(ws, msg)), 'パスキーを使わずに、回復コードで入れる（残りの数が出る）', await ev(ws, msg));

    // 本人の確認ができない（指紋が合わない）ときは入れない
    await send(ws, 'WebAuthn.setUserVerified', { authenticatorId, isUserVerified: false });
    await click(ws, 'logout');
    await waitFor(ws, visible('gate'), 'ログイン画面（2 回目）');
    await fill(ws, 'password', ADMIN_PW);
    await submit(ws, 'gateForm');
    await waitFor(ws, visible('passkeyGate'), 'パスキーの画面（2 回目）');
    await click(ws, 'passkeyGo');
    await waitFor(ws, `${msg}.length > 0`, 'エラーの表示', 20000);
    assert(await ev(ws, `document.getElementById('main').classList.contains('hidden')`), '本人の確認ができないと入れない', await ev(ws, msg));
  } finally {
    killTree(chrome);
    await sleep(500);
    try { fs.rmSync(profile, { recursive: true, force: true }); } catch {}
  }
}

(async () => {
  const srv = await startTestServer();
  try {
    await main(srv);
  } catch (err) {
    if (!String(err.message).startsWith('中断')) { failed++; console.log(`\n\x1b[31m${err.message}\x1b[0m`); }
  } finally {
    srv.stop();
  }
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = failed ? 1 : 0;
})();
