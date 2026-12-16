'use strict';

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const nodeCrypto = require('node:crypto');
const { startTestServer, powHeaders, killTree } = require('./test-server');
const { Store } = require('../lib/store');

const CHROME = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const SIZE = [390, 844];
const PIN = '246813';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0;
let failed = 0;
// 途中で止まったとき、どこまで進んでいたかを出すため
let lastOk = '（まだ無し）';
const ok = (name, extra) => { passed++; lastOk = name; console.log(`  \x1b[32m✓\x1b[0m ${name}${extra ? ` \x1b[90m${extra}\x1b[0m` : ''}`); };
const ng = (name, detail) => { failed++; console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`); };
function assert(cond, name, detail) {
  cond ? ok(name, cond === true ? '' : '') : ng(name, detail);
  if (!cond) throw new Error(`中断: ${name}`);
}

const subtle = globalThis.crypto.subtle;
const te = new TextEncoder();
const b64 = (b) => Buffer.from(b).toString('base64');
const rand = (n) => new Uint8Array(nodeCrypto.randomBytes(n));

async function pbkdf2(pw, salt, iterations) {
  const base = await subtle.importKey('raw', pw, 'PBKDF2', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations }, base, 256));
}
async function hkdf(ikm, salt, info) {
  const base = await subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info: te.encode(info) }, base, 256));
}
async function seal(key, plain) {
  const iv = rand(12);
  const k = await subtle.importKey('raw', key, { name: 'AES-GCM' }, false, ['encrypt']);
  return { iv: b64(iv), ct: b64(new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv }, k, plain))) };
}

async function seedAccount(base) {
  const email = `ui${Date.now()}@example.com`;
  const password = 'Iphone-Pass-2026!';
  const post = async (p, body) => (await fetch(base + p, {
    method: 'POST',
    headers: Object.assign({ 'content-type': 'application/json' },
      p === '/api/auth/register' ? await powHeaders(base, 'register') : {}),
    body: JSON.stringify(body),
  })).json();
  const params = await post('/api/auth/params', { email });
  const salt = new Uint8Array(await subtle.digest('SHA-256', te.encode('kagi|v1|' + email)));
  const prk = await pbkdf2(te.encode(password), salt, params.iterations);
  const dek = rand(32);
  const authKey = b64(await hkdf(prk, salt, 'kagi-auth'));
  const reg = await post('/api/auth/register', {
    email,
    authKey,
    wrappedDek: await seal(await hkdf(prk, salt, 'kagi-master'), dek),
  });
  await fetch(reg.devVerifyLink);
  // 前のやり方（PBKDF2）のアカウント。アプリでログインすると Argon2id に移るので、その前に札を取っておく
  const login = await post('/api/auth/login', { email, authKey, device: 'app-check' });
  return { email, password, dek, authKey, token: login.token };
}

async function uploadWithoutThumb(base, account, bytes, name) {
  const call = async (method, p, body, headers = {}) => {
    const res = await fetch(base + p, {
      method,
      headers: Object.assign({ authorization: 'Bearer ' + account.token }, body instanceof Uint8Array ? {} : { 'content-type': 'application/json' }, headers),
      body: body === undefined ? undefined : body instanceof Uint8Array ? body : JSON.stringify(body),
    });
    return res.json();
  };
  if (!account.token) {
    const login = await (await fetch(base + '/api/auth/login', {
      method: 'POST', headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ email: account.email, authKey: account.authKey, device: 'app-check' }),
    })).json();
    account.token = login.token;
  }
  const CHUNK = 1048576;
  const fileKey = rand(32);
  const fileNonce = rand(8);
  const init = await call('POST', '/api/videos/init', { chunkSize: CHUNK, totalSize: bytes.length, nonce: b64(fileNonce) });
  const key = await subtle.importKey('raw', fileKey, { name: 'AES-GCM' }, false, ['encrypt']);
  for (let i = 0; i * CHUNK < bytes.length; i++) {
    const iv = new Uint8Array(12);
    iv.set(fileNonce, 0);
    new DataView(iv.buffer).setUint32(8, i, false);
    const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv }, key, bytes.subarray(i * CHUNK, (i + 1) * CHUNK)));
    await call('PUT', '/api/videos/' + init.videoId + '/chunk', ct, { 'x-chunk-index': String(i), 'content-type': 'application/octet-stream' });
  }
  const meta = { name, mime: 'video/webm', size: bytes.length, createdAt: Date.now() };
  const fin = await call('POST', '/api/videos/' + init.videoId + '/finish', {
    meta: await seal(account.dek, te.encode(JSON.stringify(meta))),
    wrappedKey: await seal(account.dek, fileKey),
  });
  return fin.item ? init.videoId : null;
}

let seq = 0;
const pending = new Map();
const listeners = [];
const problems = [];

function send(ws, method, params) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params: params || {} }));
    setTimeout(() => {
      if (pending.has(id)) { pending.delete(id); reject(new Error(`${method} タイムアウト`)); }
    }, 120000);
  });
}

async function ev(ws, expression) {
  const r = await send(ws, 'Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
  return r.result.value;
}

const NODES = `
  (() => Array.from(document.querySelectorAll('flt-semantics')).map((n) => {
    const r = n.getBoundingClientRect();
    return {
      label: n.getAttribute('aria-label') || '',
      role: n.getAttribute('role') || '',
      // 文字だけの項目は、直下の span に文字が入ることがある（入れ子の項目の文字は数えない）
      text: (n.childElementCount === 0 ? (n.textContent || '')
        : Array.from(n.children).filter((ch) => !/^FLT-SEMANTICS/.test(ch.tagName)).map((ch) => ch.textContent || '').join('')).trim().slice(0, 80),
      input: !!n.querySelector(':scope > input, :scope > textarea'),
      x: r.x + r.width / 2, y: r.y + r.height / 2, w: r.width, h: r.height,
    };
  }).filter((n) => (n.label || n.text || n.input || n.role === 'button') && n.w > 0))()
`;

async function find(ws, needle, { timeoutMs = 20000 } = {}) {
  const deadline = Date.now() + timeoutMs;
  const value = (n) => n.text || n.label || '';
  while (Date.now() < deadline) {
    const list = await ev(ws, NODES);
    const exact = list.find((n) => value(n) === needle);
    if (exact) return exact;
    const button = list.find((n) => n.role === 'button' && value(n).includes(needle));
    if (button) return button;
    const loose = list.find((n) => value(n).includes(needle));
    if (loose) return loose;
    await sleep(400);
  }
  const list = await ev(ws, NODES);
  throw new Error(`「${needle}」が見つかりません。今ある要素: ${
    list.map((n) => n.text || n.label || (n.input ? '[入力欄]' : n.role)).filter(Boolean).join(' / ')}`);
}

async function tapAt(ws, x, y) {
  for (const type of ['mousePressed', 'mouseReleased']) {
    await send(ws, 'Input.dispatchMouseEvent', {
      type, x, y, button: 'left', clickCount: 1, buttons: type === 'mousePressed' ? 1 : 0,
    });
    await sleep(40);
  }
  await sleep(400);
}

async function tap(ws, needle, opts) {
  const node = await find(ws, needle, opts);
  await tapAt(ws, node.x, node.y);
}

// 画面の外にある項目は、見える所まで一覧を送ってから押す（決まった量だけ送ると、画面の高さや
// 読み込みの具合で外れて、たまに失敗していた）。[down] は見つからないときに送る向き
async function tapVisible(ws, needle, { down = true } = {}) {
  const [, height] = SIZE;
  for (let i = 0; i < 16; i++) {
    let node = null;
    try { node = await find(ws, needle, { timeoutMs: 1200 }); } catch {}
    // 下のタブの帯（スマホの枠の下の方）に重なる所は押さない。帯の上に来るまで流す
    if (node && node.y > 90 && node.y < height * 0.7) {
      await tapAt(ws, node.x, node.y);
      return;
    }
    const delta = node ? Math.max(-500, Math.min(500, node.y - height / 2)) : (down ? 350 : -350);
    await send(ws, 'Input.dispatchMouseEvent', { type: 'mouseWheel', x: 200, y: 400, deltaX: 0, deltaY: delta });
    await sleep(450);
  }
  // 原因を追えるよう、そのときの画面を残す
  try { await shot(ws, path.join(os.tmpdir(), 'kagi-ui-tapvisible-fail.png')); } catch {}
  throw new Error(`「${needle}」を画面の見える所に出せませんでした`);
}

async function type(ws, index, text) {
  const inputs = (await ev(ws, NODES)).filter((n) => n.input);
  if (inputs.length <= index) throw new Error(`入力欄が足りません（${inputs.length} 個）`);
  await tapAt(ws, inputs[index].x, inputs[index].y);
  await send(ws, 'Input.insertText', { text });
  await sleep(300);
}

async function shot(ws, file) {
  const res = await send(ws, 'Page.captureScreenshot', { format: 'png' });
  fs.writeFileSync(file, Buffer.from(res.data, 'base64'));
}

async function makeVideo(ws) {
  const dataB64 = await ev(ws, `
    new Promise((resolve, reject) => {
      const canvas = document.createElement('canvas');
      canvas.width = 320; canvas.height = 240;
      const g = canvas.getContext('2d');
      const stream = canvas.captureStream(30);
      const rec = new MediaRecorder(stream, { mimeType: 'video/webm' });
      const parts = [];
      rec.ondataavailable = (e) => parts.push(e.data);
      rec.onstop = async () => {
        const buf = new Uint8Array(await new Blob(parts).arrayBuffer());
        let s = '';
        for (let i = 0; i < buf.length; i += 0x8000) s += String.fromCharCode(...buf.subarray(i, i + 0x8000));
        resolve(btoa(s));
      };
      let frame = 0;
      const timer = setInterval(() => {
        g.fillStyle = 'hsl(' + (frame * 7 % 360) + ',70%,50%)';
        g.fillRect(0, 0, 320, 240);
        g.fillStyle = '#fff'; g.font = '40px sans-serif'; g.fillText('Kagi ' + frame, 60, 130);
        frame++;
      }, 33);
      rec.start(200);
      setTimeout(() => { clearInterval(timer); rec.stop(); }, 3000);
    })
  `);
  return Buffer.from(dataB64, 'base64');
}

async function main() {
  const appIndex = path.join(__dirname, '..', 'public', 'app', 'index.html');
  if (!fs.existsSync(appIndex)) {
    throw new Error('public/app にブラウザ版がありません。先に tools/build-web.ps1 を実行してください');
  }

  // 作業量の証明も、本番と同じ流れで解かせる（軽めの 12 ビット）
  const srv = await startTestServer({ powBits: 12 });
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'kagi-app-check-'));
  const port = 9400 + Math.floor(Math.random() * 400);
  let chrome = null;
  let ws = null;

  try {
    console.log(`\n\x1b[1mブラウザ版アプリの通し確認\x1b[0m  →  ${srv.base}/app/  （${SIZE[0]}×${SIZE[1]}）`);
    const account = await seedAccount(srv.base);

    chrome = spawn(CHROME, [
      '--headless=new', '--no-sandbox', '--no-first-run',
      '--enable-unsafe-swiftshader', '--use-gl=angle', '--use-angle=swiftshader',
      '--autoplay-policy=no-user-gesture-required',
      `--window-size=${SIZE[0]},${SIZE[1]}`,
      `--remote-debugging-port=${port}`,
      `--user-data-dir=${path.join(work, 'profile')}`,
      'about:blank',
    ], { stdio: 'ignore' });

    let page = null;
    for (let i = 0; i < 80 && !page; i++) {
      try {
        const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
        page = list.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
      } catch {}
      if (!page) await sleep(250);
    }
    if (!page) throw new Error('Chrome に接続できませんでした');

    ws = new WebSocket(page.webSocketDebuggerUrl);
    await new Promise((res, rej) => {
      ws.addEventListener('open', res, { once: true });
      ws.addEventListener('error', () => rej(new Error('WebSocket 接続に失敗')), { once: true });
    });
    ws.addEventListener('message', (e) => {
      const m = JSON.parse(e.data);
      if (m.id && pending.has(m.id)) {
        const p = pending.get(m.id);
        pending.delete(m.id);
        m.error ? p.reject(new Error(m.error.message)) : p.resolve(m.result);
        return;
      }
      if (m.method === 'Runtime.exceptionThrown') {
        const d = m.params.exceptionDetails;
        problems.push(String(d.exception?.description || d.text).split('\n').slice(0, 8).join(' | '));
      }
      if (m.method === 'Log.entryAdded' && /Content Security Policy|Refused to/i.test(m.params.entry.text)) {
        problems.push(`CSP: ${m.params.entry.text.slice(0, 200)}`);
      }
      for (const fn of listeners) fn(m);
    });
    await send(ws, 'Runtime.enable');
    await send(ws, 'Page.enable');
    // KAGI_DARK=1 のときは、端末がダークモードの状態で確かめる（色の見え方の確認用）
    if (process.env.KAGI_DARK === '1') await send(ws, 'Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: 'dark' }] });
    await send(ws, 'Log.enable');

    await send(ws, 'Page.navigate', { url: `${srv.base}/` });
    await sleep(800);
    let video = Buffer.alloc(0);
    for (let i = 0; i < 4 && video.length < 1024; i++) video = await makeVideo(ws);
    assert(video.length >= 1024, '素材の動画に中身がある', `${video.length} バイト`);
    const videoFile = path.join(work, 'sports-day-2026.webm');
    fs.writeFileSync(videoFile, video);
    const secondFile = path.join(work, 'field-trip-2026.webm');
    fs.writeFileSync(secondFile, Buffer.concat([video, Buffer.from('second')]));
    ok('素材の動画を用意できた', `${(video.length / 1024).toFixed(0)} KB`);

    await send(ws, 'Page.navigate', { url: `${srv.base}/app/` });
    for (let i = 0; i < 180; i++) {
      if (await ev(ws, "document.querySelector('flt-glass-pane, flutter-view') !== null")) break;
      await sleep(500);
    }
    await sleep(2500);

    let enabled = false;
    for (let i = 0; i < 40 && !enabled; i++) {
      await ev(ws, `(() => { const p = document.querySelector('flt-semantics-placeholder');
        if (p) { p.click(); p.dispatchEvent(new Event('click', { bubbles: true })); } return true; })()`);
      await sleep(700);
      enabled = (await ev(ws, "document.querySelectorAll('flt-semantics').length")) > 1;
    }
    assert(enabled, 'アプリが起動した');
    const historyAtStart = await ev(ws, 'history.length');

    await find(ws, '新規登録はこちら', { timeoutMs: 30000 });
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-login.png'));
    ok('サーバーの URL を入力せずにログイン画面が出る');
    {
      const texts = (await ev(ws, NODES)).map((n) => n.text || n.label).join(' ');
      assert(!/接続先|https?:\/\//.test(texts), 'ログイン画面に接続先（サーバーの URL）を出さない', texts.slice(0, 200));
    }

    await tap(ws, 'アカウント削除申請');
    await find(ws, '確認のメールを送る', { timeoutMs: 20000 });
    {
      const texts = (await ev(ws, NODES)).map((n) => n.text || n.label).join(' ');
      assert(!/@gmail|admin@|https?:\/\//.test(texts), '申請画面に管理者のメールアドレスも接続先も出さない', texts.slice(0, 200));
    }
    await shot(ws, path.join(os.tmpdir(), 'kagi-delete-request.png'));
    await tap(ws, '戻る');
    await find(ws, '新規登録はこちら', { timeoutMs: 20000 });
    ok('ログイン画面から「アカウント削除申請」を開いて戻れる');

    // メールなし（ID だけ）で登録する。確認メールは無く、ID が出て、そのままログインへ進める
    await tap(ws, '新規登録はこちら');
    await tap(ws, 'メールなし（ID）');
    await find(ws, 'ID で登録する', { timeoutMs: 20000 });
    {
      const texts = (await ev(ws, NODES)).map((n) => n.text || n.label);
      const shown = texts.find((t) => /^k[a-z2-7]{8}-[a-z2-7]{9}-[a-z2-7]{9}$/.test(t || ''));
      assert(!!shown, 'メールなしの登録で、端末で作った ID が出る', texts.join(' / ').slice(0, 300));
    }
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-register-id.png'));
    await type(ws, 0, 'Anon-Kagi-Pass-2026!x');
    await type(ws, 1, 'Anon-Kagi-Pass-2026!x');
    await tap(ws, 'ID で登録する');
    await tap(ws, 'なくすとデータを取り出せなくなる', { timeoutMs: 60000 });
    await tap(ws, '控えました。次へ');
    await find(ws, 'ログインへ（ID は入力済み）', { timeoutMs: 20000 });
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-register-id-done.png'));
    ok('メールなし（ID）で登録でき、確認メール無しでログインへ進める');
    // 入力済みの ID が残らないよう、開き直してから続ける
    await send(ws, 'Page.reload', {});
    await sleep(3000);
    for (let i = 0, on = false; i < 40 && !on; i++) {
      await ev(ws, `(() => { const p = document.querySelector('flt-semantics-placeholder');
        if (p) { p.click(); p.dispatchEvent(new Event('click', { bubbles: true })); } return true; })()`);
      await sleep(700);
      on = (await ev(ws, "document.querySelectorAll('flt-semantics').length")) > 1;
    }
    await find(ws, '新規登録はこちら', { timeoutMs: 30000 });

    await type(ws, 0, account.email);
    await type(ws, 1, account.password);
    await tap(ws, 'ログイン');
    await find(ws, '次へ', { timeoutMs: 60000 });
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-pin.png'));
    for (const d of PIN) await tap(ws, d);
    await sleep(600);
    await tap(ws, '次へ');
    await find(ws, 'PIN を登録', { timeoutMs: 30000 });
    await sleep(600);
    for (const d of PIN) await tap(ws, d);
    await sleep(600);
    await tap(ws, 'PIN を登録');
    await find(ws, '動画', { timeoutMs: 60000 });
    ok('ログインして PIN を登録できた');

    await tap(ws, '動画');
    await find(ws, '動画を追加', { timeoutMs: 30000 });

    await send(ws, 'Page.setInterceptFileChooserDialog', { enabled: true });
    const chooser = new Promise((resolve) => {
      listeners.push((m) => { if (m.method === 'Page.fileChooserOpened') resolve(m.params); });
    });
    await tap(ws, '動画を追加');
    const opened = await Promise.race([chooser, sleep(15000).then(() => null)]);
    assert(!!opened, 'ファイル選択が開いた');
    await send(ws, 'DOM.setFileInputFiles', { files: [videoFile, secondFile], backendNodeId: opened.backendNodeId });

    await find(ws, '閉じる', { timeoutMs: 180000 });
    ok('2 本とも暗号化して送れた');
    await tap(ws, '閉じる');
    const saved = Object.values(Store.readAll(srv.dataDir).videos)
      .filter((v) => v.status === 'ready');
    assert(saved.length === 2, 'サーバーに 2 本とも保存された', `${saved.length} 本`);
    assert(saved.every((v) => v.thumb && v.thumb.iv && v.thumb.ct && !('data' in v.thumb)),
      'サムネイルが暗号化されて一緒に保存された', saved.map((v) => (v.thumb ? v.thumb.ct.length : 'なし')).join(', '));
    await sleep(1500);
    await shot(ws, path.join(os.tmpdir(), 'kagi-thumbs.png'));

    const db = Store.readAllText(srv.dataDir);
    assert(!db.includes('sports-day') && !db.includes('field-trip'), 'サーバーの保存データにファイル名の平文が無い');

    const countData = () => srv.log().split('\n').filter((l) => /\/api\/videos\/[^ ]+\/data /.test(l)).length;
    await sleep(1000);
    const beforeFirst = countData();
    await tap(ws, 'field-trip-2026.mp4');
    let src = null;
    for (let i = 0; i < 120 && !src; i++) {
      src = await ev(ws, "(() => { const v = (() => { const walk = (root) => { const v = root.querySelector('video'); if (v) return v; for (const el of root.querySelectorAll('*')) { if (el.shadowRoot) { const x = walk(el.shadowRoot); if (x) return x; } } return null; }; return walk(document); })(); return v && v.src ? v.src : null; })()");
      if (!src) await sleep(500);
    }
    assert(src && (src.includes('/stream/') || src.startsWith('blob:')), '再生用の動画が用意された', String(src));
    // 送った直後は、端末にある元のファイルをそのまま再生する（復号も取り寄せも要らない）
    assert(src.startsWith('blob:'), '送った直後は、端末にある元のファイルで再生する', String(src));

    const hash = await ev(ws, `
      fetch(${JSON.stringify(src)}).then((r) => r.arrayBuffer())
        .then((b) => crypto.subtle.digest('SHA-256', b))
        .then((h) => Array.from(new Uint8Array(h)).map((x) => x.toString(16).padStart(2, '0')).join(''))
    `);
    const expected = nodeCrypto.createHash('sha256').update(fs.readFileSync(secondFile)).digest('hex');
    assert(hash === expected, '再生している動画が元とバイト単位で一致する');

    let ready = 0;
    for (let i = 0; i < 40 && ready < 1; i++) {
      ready = await ev(ws, "(() => { const v = (() => { const walk = (root) => { const v = root.querySelector('video'); if (v) return v; for (const el of root.querySelectorAll('*')) { if (el.shadowRoot) { const x = walk(el.shadowRoot); if (x) return x; } } return null; }; return walk(document); })(); return v ? v.readyState : 0; })()");
      if (ready < 1) await sleep(500);
    }
    assert(ready >= 1, 'ブラウザが動画として読み込めた', `readyState=${ready}`);
    assert(countData() === beforeFirst, '送った端末では 1 回目から取り寄せずに再生できる', `${beforeFirst} → ${countData()} 回`);

    const dataRequests = () => srv.log().split('\n').filter((l) => /\/api\/videos\/[^ ]+\/data /.test(l)).length;
    await sleep(1500);
    const before = dataRequests();
    assert((await ev(ws, 'history.length')) === historyAtStart, '画面を移ってもブラウザの履歴が増えない（右スワイプで前のページが出ない）', `${historyAtStart}`);
    await tap(ws, '戻る');
    await find(ws, 'field-trip-2026.mp4', { timeoutMs: 30000 });
    await tap(ws, 'field-trip-2026.mp4');
    let src2 = null;
    for (let i = 0; i < 60 && !src2; i++) {
      src2 = await ev(ws, "(() => { const walk = (r) => { const v = r.querySelector('video'); if (v) return v; for (const el of r.querySelectorAll('*')) if (el.shadowRoot) { const x = walk(el.shadowRoot); if (x) return x; } return null; }; const v = walk(document); return v && v.src ? v.src : null; })()");
      if (!src2) await sleep(500);
    }
    const hash2 = await ev(ws, `fetch(${JSON.stringify(String(src2))}).then((r) => r.arrayBuffer())
      .then((b) => crypto.subtle.digest('SHA-256', b))
      .then((h) => Array.from(new Uint8Array(h)).map((x) => x.toString(16).padStart(2, '0')).join(''))`);
    assert(hash2 === expected, '2 回目の再生も元と一致する');
    const after = dataRequests();
    assert(after === before, '2 回目は端末に置いた暗号文から再生し、サーバーに取りに行かない', `${before} → ${after} 回`);

    {
      const p = await (await fetch(srv.base + '/api/auth/params', {
        method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ email: account.email }),
      })).json();
      assert(p.kdf && p.kdf.version === 2 && p.kdf.alg === 'argon2id',
        'ブラウザ版でログインすると、前のやり方（PBKDF2）の鍵が Argon2id に移る', JSON.stringify(p.kdf));
    }
    const oldId = await uploadWithoutThumb(srv.base, account, new Uint8Array(video), 'old-video.webm');
    assert(!!oldId, 'サムネイル無しの動画（以前の形）を預けた');
    await send(ws, 'Page.reload', {});
    await sleep(3000);
    for (let i = 0, on = false; i < 40 && !on; i++) {
      await ev(ws, `(() => { const p = document.querySelector('flt-semantics-placeholder');
        if (p) { p.click(); p.dispatchEvent(new Event('click', { bubbles: true })); } return true; })()`);
      await sleep(700);
      on = (await ev(ws, "document.querySelectorAll('flt-semantics').length")) > 1;
    }
    await find(ws, '入る', { timeoutMs: 60000 });
    await sleep(1500);
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-unlock.png'));
    await sleep(600);
    // わざと PIN を間違えても、知らせは説明の場所に出て、キーの位置は動かない
    {
      const before = await find(ws, '1');
      for (const d of '9999') await tap(ws, d);
      // 「入る」を離してから、間違いの知らせが出るまでの時間を画面の中で測る
      await ev(ws, `(() => { window.__pinMs = -1; let t0 = 0;
        window.addEventListener('pointerup', () => { if (!t0) t0 = performance.now(); }, { capture: true, once: true });
        const timer = setInterval(() => {
          const host = document.querySelector('flt-semantics-host');
          if (t0 && host && host.innerHTML.includes('PIN が違います')) { window.__pinMs = Math.round(performance.now() - t0); clearInterval(timer); }
        }, 5);
        setTimeout(() => clearInterval(timer), 10000); return true; })()`);
      await tap(ws, '入る');
      // 確かめている最中も、キーは消えずに同じ場所にある
      const during = await find(ws, '1', { timeoutMs: 1000 });
      assert(Math.abs(during.y - before.y) < 1, 'PIN を確かめている間も、キーが消えず位置も動かない', `${before.y} → ${during.y}`);
      await sleep(2500);
      const pinMs = await ev(ws, 'window.__pinMs');
      console.log(`    （PIN の間違いの知らせまで ${pinMs}ms）`);
      assert(pinMs >= 0 && pinMs < 500, 'PIN を間違えたら、すぐ（0.5 秒以内に）知らせが出る', `${pinMs}ms`);
      const after = await find(ws, '1');
      await shot(ws, path.join(os.tmpdir(), 'kagi-ui-unlock-wrong.png'));
      assert(Math.abs(after.y - before.y) < 1 && Math.abs(after.x - before.x) < 1,
        'PIN を間違えても、キーの位置がずれない', `${before.x},${before.y} → ${after.x},${after.y}`);
    }
    for (const d of PIN) await tap(ws, d);
    await sleep(400);
    await tap(ws, '入る');
    await tap(ws, '動画', { timeoutMs: 60000 });
    await find(ws, 'old-video.webm', { timeoutMs: 60000 });
    let filled = null;
    for (let i = 0; i < 90 && !filled; i++) {
      await sleep(1000);
      const v = Store.readAll(srv.dataDir).videos[oldId];
      if (v && v.thumb) filled = v.thumb;
    }
    assert(filled && filled.iv && filled.ct, 'サムネイルの無い動画にも、開いただけで自動で付いた（暗号化して保存）');
    await sleep(1500);
    await shot(ws, path.join(os.tmpdir(), 'kagi-thumbs-filled.png'));

    // 開き直した後は元のファイルを覚えていないので、見る所だけ復号する逐次再生になる
    const beforeStream = dataRequests();
    await tap(ws, 'field-trip-2026.mp4');
    let src3 = null;
    for (let i = 0; i < 120 && !src3; i++) {
      src3 = await ev(ws, "(() => { const walk = (r) => { const v = r.querySelector('video'); if (v) return v; for (const el of r.querySelectorAll('*')) if (el.shadowRoot) { const x = walk(el.shadowRoot); if (x) return x; } return null; }; const v = walk(document); return v && v.src ? v.src : null; })()");
      if (!src3) await sleep(500);
    }
    assert(src3 && src3.includes('/stream/'), '開き直した後は、全部を落とさず、見る所だけ復号する逐次再生になる', String(src3));
    const head = await ev(ws, `fetch(${JSON.stringify(String(src3))}, { headers: { range: 'bytes=0-11' } })
      .then((r) => r.arrayBuffer()).then((b) => String.fromCharCode(...new Uint8Array(b).slice(4, 8)))`);
    assert(head === 'ftyp', '逐次再生で復号した先頭が、正しい MP4（ftyp）になっている', head);
    let ready3 = 0;
    for (let i = 0; i < 40 && ready3 < 1; i++) {
      ready3 = await ev(ws, "(() => { const walk = (r) => { const v = r.querySelector('video'); if (v) return v; for (const el of r.querySelectorAll('*')) if (el.shadowRoot) { const x = walk(el.shadowRoot); if (x) return x; } return null; }; const v = walk(document); return v ? v.readyState : 0; })()");
      if (ready3 < 1) await sleep(500);
    }
    assert(ready3 >= 1, '逐次再生の動画（大きさを隠す詰め物つき）をブラウザが読み込めた', `readyState=${ready3}`);
    assert(dataRequests() === beforeStream, '逐次再生も、端末に置いた暗号文から復号し、サーバーに取りに行かない', `${beforeStream} → ${dataRequests()} 回`);
    await tap(ws, '戻る');

    // 見た目を確かめるための画面写真（メモ・カレンダー・設定）
    for (const [tab, file] of [['メモ', 'notes'], ['カレンダー', 'calendar'], ['設定', 'settings']]) {
      await tap(ws, tab);
      await sleep(1500);
      await shot(ws, path.join(os.tmpdir(), `kagi-ui-${file}.png`));
    }
    // 設定の下の「プライバシー」を開いた写真（色分けの確認）
    await tapVisible(ws, '管理者から見えるもの');
    await tapVisible(ws, 'この端末に置いてあるもの');
    await sleep(800);
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-privacy.png'));
    // ログイン中の端末（この端末が「この端末」として出る）
    await tapVisible(ws, 'ログイン中の端末', { down: false });
    await find(ws, 'ほかの端末をすべてログアウト', { timeoutMs: 15000 });
    assert(true, '「ログイン中の端末」の画面が開き、ほかの端末をログアウトできる');
    await sleep(500);
    await shot(ws, path.join(os.tmpdir(), 'kagi-ui-sessions.png'));
    await tap(ws, '戻る');
    await tap(ws, '動画');
    await sleep(800);

    await shot(ws, path.join(os.tmpdir(), 'kagi-app-check.png'));
    const csp = problems.filter((p) => p.startsWith('CSP'));
    assert(csp.length === 0, 'CSP に引っかかっていない', csp.join('\n      '));
    const errors = problems.filter((p) => !p.startsWith('CSP'));
    assert(errors.length === 0, 'JS エラーが出ていない', errors.join('\n      '));
  } catch (err) {
    try { if (ws) await shot(ws, path.join(os.tmpdir(), 'kagi-app-check-failed.png')); } catch {}
    console.log(`\n--- サーバーの記録（末尾）---\n${srv.log().split('\n').filter((l) => l.includes('/api/')).slice(-25).join('\n')}`);
    if (problems.length) console.log(`--- ブラウザ ---\n${problems.join('\n')}`);
    throw err;
  } finally {
    try { if (ws) ws.close(); } catch {}
    if (chrome) killTree(chrome);
    srv.stop();
    setTimeout(() => { try { fs.rmSync(work, { recursive: true, force: true }); } catch {} }, 1500);
  }
}

main().then(() => {
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = failed ? 1 : 0;
}).catch((err) => {
  // 確かめの失敗（中断）以外で止まったときも、失敗として数える（以前は「失敗 0」と出ていた）
  if (!String(err.message).startsWith('中断:')) {
    ng(`途中で止まりました（最後に通った確認: ${lastOk}）`, err.message);
  }
  console.log(`\n\x1b[31m${err.message}\x1b[0m`);
  console.log(`\x1b[1m結果\x1b[0m  成功 ${passed} / 失敗 ${failed}\n`);
  process.exitCode = 1;
});
