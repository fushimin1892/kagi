'use strict';

// 管理画面の「サーバーの守り」: 記録が残っていないか・保存が暗号化されているか・Tor などが動いているかを、
// サーバーの中で確かめる（Linux の仮想マシンでだけ。ほかでは「分からない」として何も出さない）。
// 管理画面は 5 秒ごとに読み直すので、結果は 1 分だけ覚えておく
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { execFile } = require('node:child_process');

const CACHE_MS = 60 * 1000;
let cached = null;
let cachedAt = 0;

/** /var/log の中の、中身のあるファイルの数（読めない所は数えない） */
function countLogFiles(dir, depth = 0) {
  if (depth > 4) return 0;
  let n = 0;
  let entries = [];
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return 0; }
  for (const e of entries) {
    const full = path.join(dir, e.name);
    if (e.isDirectory()) n += countLogFiles(full, depth + 1);
    else if (e.isFile()) {
      try { if (fs.statSync(full).size > 0) n++; } catch {}
    }
  }
  return n;
}

function servicesActive(names) {
  return new Promise((resolve) => {
    execFile('systemctl', ['is-active', ...names], { timeout: 3000 }, (_err, stdout) => {
      const lines = String(stdout || '').trim().split('\n');
      resolve(Object.fromEntries(names.map((name, i) => [name, (lines[i] || 'unknown').trim()])));
    });
  });
}

/** @param {{ store: any, home: string }} app */
async function protectionStatus(app) {
  if (process.platform !== 'linux') return null;
  if (cached && Date.now() - cachedAt < CACHE_MS) return cached;
  let logInMemory = false;
  try {
    logInMemory = fs.readFileSync('/proc/mounts', 'utf8').split('\n')
      .some((line) => { const p = line.split(' '); return p[1] === '/var/log' && p[2] === 'tmpfs'; });
  } catch {}
  let onionCertDays = null;
  try {
    const pem = fs.readFileSync(path.join(app.home, 'onion-cert.pem'), 'utf8');
    const cert = new crypto.X509Certificate(pem);
    onionCertDays = Math.floor((Date.parse(cert.validTo) - Date.now()) / 86400000);
  } catch {}
  const services = await servicesActive(['tor', 'caddy', 'kagi-scrub']);
  cached = {
    logFiles: countLogFiles('/var/log'),
    logInMemory,
    storeEncrypted: !!(app.store && app.store.key),
    onionCertDays,
    services,
  };
  cachedAt = Date.now();
  return cached;
}

module.exports = { protectionStatus };
