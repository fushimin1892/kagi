'use strict';

const { killTree } = require('./test-server');

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const SHARE_URL = process.argv[2];
const PASSWORD = process.argv[3];
const PORT = 9333;
const CHROME = process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';

if (!SHARE_URL || !PASSWORD) {
  console.error('使い方: node tools/browser-check.js "<shareUrl>" "<password>"');
  process.exit(2);
}

const profile = path.join(os.tmpdir(), `kagi-cdp-${Date.now()}`).replace(/\\/g, '/');
fs.mkdirSync(profile, { recursive: true });

const logs = [];
const errors = [];
let seq = 0;
const pending = new Map();

function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }

async function getTarget() {
  for (let i = 0; i < 40; i++) {
    try {
      const res = await fetch(`http://127.0.0.1:${PORT}/json/list`);
      const list = await res.json();
      const page = list.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
      if (page) return page;
    } catch {}
    await sleep(250);
  }
  throw new Error('Chrome の CDP に接続できませんでした');
}

function send(ws, method, params) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params: params || {} }));
    setTimeout(() => {
      if (pending.has(id)) { pending.delete(id); reject(new Error(`${method} がタイムアウト`)); }
    }, 120000);
  });
}

async function evaluate(ws, expression) {
  const r = await send(ws, 'Runtime.evaluate', {
    expression, awaitPromise: true, returnByValue: true,
  });
  if (r.exceptionDetails) {
    throw new Error(`評価エラー: ${r.exceptionDetails.text} ${r.exceptionDetails.exception?.description || ''}`);
  }
  return r.result.value;
}

async function main() {
  const chrome = spawn(CHROME, [
    '--headless=new', '--disable-gpu', '--no-sandbox', '--no-first-run',
    '--disable-features=Translate,MediaRouter',
    `--remote-debugging-port=${PORT}`,
    `--user-data-dir=${profile}`,
    SHARE_URL,
  ], { stdio: 'ignore' });

  const target = await getTarget();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    ws.addEventListener('open', resolve, { once: true });
    ws.addEventListener('error', () => reject(new Error('WebSocket 接続失敗')), { once: true });
  });

  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id && pending.has(msg.id)) {
      const p = pending.get(msg.id);
      pending.delete(msg.id);
      msg.error ? p.reject(new Error(msg.error.message)) : p.resolve(msg.result);
      return;
    }
    if (msg.method === 'Runtime.consoleAPICalled') {
      const text = (msg.params.args || []).map((a) => a.value ?? a.description ?? a.type).join(' ');
      logs.push(`[${msg.params.type}] ${text}`);
      if (msg.params.type === 'error') errors.push(text);
    }
    if (msg.method === 'Runtime.exceptionThrown') {
      const d = msg.params.exceptionDetails;
      errors.push(d.exception?.description || d.text);
    }
  });

  await send(ws, 'Runtime.enable');
  await send(ws, 'Page.enable');
  await send(ws, 'Network.enable');
  await sleep(1200);

  await evaluate(ws, `
    (() => {
      window.__blobs = [];
      const original = URL.createObjectURL.bind(URL);
      URL.createObjectURL = function (blob) { window.__blobs.push(blob); return original(blob); };
      return true;
    })()
  `);

  const results = [];
  const check = (name, cond, detail) => {
    results.push({ name, ok: !!cond, detail });
    console.log(`  ${cond ? '\x1b[32m✓\x1b[0m' : '\x1b[31m✗\x1b[0m'} ${name}${detail ? ` \x1b[90m${detail}\x1b[0m` : ''}`);
  };

  console.log('\n\x1b[1m共有ページのブラウザ検証\x1b[0m');

  let title = '';
  for (let i = 0; i < 50 && !title; i++) {
    title = await evaluate(ws, 'document.title');
    if (!title) await new Promise((r) => setTimeout(r, 200));
  }
  check('ページが読み込まれる', title.includes('共有'), title);

  const metaShown = await evaluate(ws, `
    (async () => { for (let i=0;i<40;i++){ const n=document.querySelectorAll('#limits .chip').length; if(n) return n; await new Promise(r=>setTimeout(r,200)); } return 0; })()
  `);
  check('サイズ等のメタ情報が表示される', metaShown > 0, `chip ${metaShown} 個`);

  const gateVisible = await evaluate(ws, "!document.getElementById('gate').classList.contains('hidden')");

  const EXPECTED_BYTES = await evaluate(ws, `
    fetch('/api/s/' + encodeURIComponent(location.pathname.split('/').pop()))
      .then(r => r.json()).then(j => j.totalSize)
  `);
  check('パスワード入力欄が出ている', gateVisible === true);

  const wrongMsg = await evaluate(ws, `
    (async () => {
      const pw = document.getElementById('pw');
      pw.value = 'wrong-password';
      document.getElementById('go').click();
      for (let i=0;i<120;i++){
        const m = document.getElementById('msg');
        if (m.classList.contains('show') && m.classList.contains('error')) return m.textContent;
        await new Promise(r=>setTimeout(r,250));
      }
      return 'TIMEOUT';
    })()
  `);
  check('間違ったパスワードを弾く', wrongMsg.includes('パスワードが違います'), wrongMsg);

  await evaluate(ws, `
    (async () => { for (let i=0;i<40;i++){ if (!document.getElementById('go').disabled) return true;
      await new Promise(r=>setTimeout(r,150)); } return false; })()
  `);

  const outcome = await evaluate(ws, `
    (async () => {
      const pw = document.getElementById('pw');
      pw.value = ${JSON.stringify(PASSWORD)};
      document.getElementById('go').click();
      for (let i=0;i<200;i++){
        const player = document.getElementById('playerCard');
        if (!player.classList.contains('hidden')) {
          return { ok: true, name: document.getElementById('fileName').textContent,
                   chips: Array.from(document.querySelectorAll('#fileMeta .chip')).map(c=>c.textContent),
                   src: document.getElementById('player').getAttribute('src') || '' };
        }
        const m = document.getElementById('msg');
        if (m.classList.contains('show') && m.classList.contains('error') && !document.getElementById('gate').classList.contains('hidden')) {
          return { ok: false, error: m.textContent };
        }
        await new Promise(r=>setTimeout(r,250));
      }
      return { ok:false, error:'TIMEOUT', progress: document.getElementById('progressText').textContent };
    })()
  `);

  check('正しいパスワードで復号できる', outcome.ok, outcome.ok ? '' : JSON.stringify(outcome));
  if (outcome.ok) {
    check('ファイル名を復号して表示', outcome.name === '共有テスト.txt', outcome.name);
    check('メタ情報チップが出る', outcome.chips.length >= 2, outcome.chips.join(' / '));

    const streaming = outcome.src.startsWith('/stream/') || outcome.src.includes('/stream/');
    check('再生の道筋', true, streaming ? '逐次再生（Service Worker）' : '一括復号（従来どおり）');

    if (streaming) {
      check('開いた直後に全体を落としていない',
        (await evaluate(ws, 'window.__blobs.length')) === 0);

      const streamed = await evaluate(ws, `
        (async () => {
          const url = document.getElementById('player').getAttribute('src');
          const bytesOf = async (res) => Array.from(new Uint8Array(await res.arrayBuffer()));
          const whole = await fetch(url);
          const all = await bytesOf(whole);
          const decode = (arr) => new TextDecoder().decode(new Uint8Array(arr));

          const ranges = {};
          for (const spec of ['bytes=0-19', 'bytes=-20', 'bytes=100-140']) {
            const r = await fetch(url, { headers: { Range: spec } });
            ranges[spec] = {
              status: r.status,
              contentRange: r.headers.get('content-range'),
              bytes: await bytesOf(r),
            };
          }
          const over = await fetch(url, { headers: { Range: 'bytes=99999999-' } });
          const same = (a, b) => a.length === b.length && a.every((v, i) => v === b[i]);

          return {
            status: whole.status,
            acceptRanges: whole.headers.get('accept-ranges'),
            size: all.length,
            head: decode(all.slice(0, 60)),
            tail: decode(all.slice(-40)),
            headMatches: same(ranges['bytes=0-19'].bytes, all.slice(0, 20)),
            tailMatches: same(ranges['bytes=-20'].bytes, all.slice(-20)),
            midMatches: same(ranges['bytes=100-140'].bytes, all.slice(100, 141)),
            midLength: ranges['bytes=100-140'].bytes.length,
            ranges: {
              head: { status: ranges['bytes=0-19'].status, cr: ranges['bytes=0-19'].contentRange },
              tail: { status: ranges['bytes=-20'].status, cr: ranges['bytes=-20'].contentRange },
              mid: { status: ranges['bytes=100-140'].status, cr: ranges['bytes=100-140'].contentRange },
            },
            overStatus: over.status,
          };
        })()
      `);

      check('Service Worker が全体を返す', streamed.status === 200, `status=${streamed.status}`);
      check('全体のバイト数が合う', streamed.size === EXPECTED_BYTES,
        `${streamed.size} / ${EXPECTED_BYTES}`);
      check('Range に対応している', streamed.acceptRanges === 'bytes', streamed.acceptRanges);
      check('先頭が正しい', (streamed.head || '').includes('Kagi 共有テスト'),
        JSON.stringify((streamed.head || '').slice(0, 30)));
      check('末尾まで壊れていない', (streamed.tail || '').includes('おわり'),
        JSON.stringify((streamed.tail || '').slice(-20)));

      check('先頭 20 バイトの範囲指定が全体と一致する',
        streamed.ranges.head.status === 206 && streamed.headMatches,
        `${streamed.ranges.head.status} ${streamed.ranges.head.cr}`);
      check('末尾からの範囲指定が全体と一致する',
        streamed.ranges.tail.status === 206 && streamed.tailMatches,
        `${streamed.ranges.tail.status} ${streamed.ranges.tail.cr}`);
      check('途中の範囲指定が全体と一致する',
        streamed.ranges.mid.status === 206 && streamed.midMatches && streamed.midLength === 41,
        `${streamed.ranges.mid.status} ${streamed.ranges.mid.cr} len=${streamed.midLength}`);

      check('範囲外は 416 で断る', streamed.overStatus === 416, `status=${streamed.overStatus}`);
    } else {
      const blobInfo = await evaluate(ws, `
        (async () => {
          const blob = window.__blobs[window.__blobs.length - 1];
          if (!blob) return { ok: false };
          const head = (await blob.slice(0, 200).text());
          const tail = (await blob.slice(Math.max(0, blob.size - 200)).text());
          return { ok: true, size: blob.size, type: blob.type, head, tail };
        })()
      `);
      check('復号結果が Blob として読み込まれる', outcome.src === 'blob:', outcome.src);
      check('復号した中身の先頭が正しい',
        blobInfo.ok && blobInfo.head.includes('Kagi 共有テスト'),
        JSON.stringify((blobInfo.head || '').slice(0, 30)));
      check('復号した中身の末尾まで壊れていない',
        blobInfo.ok && blobInfo.tail.includes('おわり'),
        JSON.stringify((blobInfo.tail || '').slice(-20)));
    }

    const errorsBefore = errors.length;
    await evaluate(ws, "document.getElementById('download').click(); true");
    const saved = await evaluate(ws, `
      (async () => {
        for (let i = 0; i < 60; i++) {
          if (window.__blobs.length) {
            const blob = window.__blobs[window.__blobs.length - 1];
            return { ok: true, size: blob.size, head: await blob.slice(0, 40).text() };
          }
          await new Promise(r => setTimeout(r, 250));
        }
        return { ok: false, msg: document.getElementById('msg').textContent, progress: document.getElementById('progressText').textContent };
      })()
    `);
    check('「端末に保存」で全体を復号できる',
      saved.ok && saved.head.includes('Kagi 共有テスト'),
      saved.ok ? `${saved.size} バイト` : `作られなかった ${saved.msg || ''} ${saved.progress || ''}`);
    check('「端末に保存」は端末のファイル置き場に書いてから保存する（大きい動画でもメモリを使い切らない）',
      await evaluate(ws, `navigator.storage.getDirectory().then(async (root) => { for await (const k of root.keys()) if (k.startsWith('kagi-save-')) return true; return false; })`));
    check('「端末に保存」で CSP 違反が出ない', errors.length === errorsBefore,
      errors.slice(errorsBefore).join(' | '));
  }

  await send(ws, 'Page.navigate', { url: SHARE_URL.split('#')[0] });
  await sleep(1500);
  const noHash = await evaluate(ws, `
    (async()=>{ for(let i=0;i<20;i++){ const g=document.getElementById('gate');
      if(g.classList.contains('unusable')) return JSON.stringify({ text: document.getElementById('gateErrorText').textContent,
        disabled: document.getElementById('go').disabled, formHidden: getComputedStyle(document.getElementById('pw')).visibility === 'hidden' });
      await new Promise(r=>setTimeout(r,200)); } return '{}'; })()
  `);
  const noHashState = JSON.parse(noHash);
  check('# が無いリンクは開けない', String(noHashState.text || '').includes('不完全') && noHashState.disabled === true, noHash);
  check('開けないリンクでは入力欄を隠し、カードの中に理由を出す（画面がずれない）', noHashState.formHidden === true, noHash);

  check('JS エラーが出ていない', errors.length === 0, errors.slice(0, 3).join(' | '));

  try { ws.close(); } catch {}
  killTree(chrome);
  try { fs.rmSync(profile, { recursive: true, force: true }); } catch {}

  const failed = results.filter((r) => !r.ok);
  console.log(`\n\x1b[1m結果\x1b[0m  成功 ${results.length - failed.length} / 失敗 ${failed.length}`);
  if (logs.length) console.log(`\x1b[90mconsole: ${logs.slice(0, 5).join(' | ')}\x1b[0m`);
  process.exit(failed.length ? 1 : 0);
}

main().catch((err) => {
  console.error('\x1b[31m' + err.message + '\x1b[0m');
  if (errors.length) console.error('ページ内エラー:', errors.slice(0, 5));
  process.exit(1);
});
