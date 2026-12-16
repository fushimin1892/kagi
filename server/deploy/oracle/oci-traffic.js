'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

function readConfig() {
  const c = {};
  for (const line of fs.readFileSync(path.join(os.homedir(), '.oci', 'config'), 'utf8').split(/\r?\n/)) {
    const m = /^\s*([a-z_]+)\s*=\s*(.+?)\s*$/.exec(line);
    if (m) c[m[1]] = m[2];
  }
  return { ...c, key: fs.readFileSync(c.key_file.replace(/^~/, os.homedir()), 'utf8') };
}

const cfg = readConfig();

async function call(host, method, pathAndQuery, body) {
  const date = new Date().toUTCString();
  const headers = { date, host };
  const signed = ['(request-target)', 'date', 'host'];
  let payload;
  if (body !== undefined) {
    payload = Buffer.from(JSON.stringify(body));
    headers['content-type'] = 'application/json';
    headers['content-length'] = String(payload.length);
    headers['x-content-sha256'] = crypto.createHash('sha256').update(payload).digest('base64');
    signed.push('x-content-sha256', 'content-type', 'content-length');
  }
  const target = `${method.toLowerCase()} ${pathAndQuery}`;
  const signingString = signed.map((h) => (h === '(request-target)' ? `(request-target): ${target}` : `${h}: ${headers[h]}`)).join('\n');
  const signature = crypto.createSign('RSA-SHA256').update(signingString).sign(cfg.key, 'base64');
  headers.authorization = `Signature version="1",keyId="${cfg.tenancy}/${cfg.user}/${cfg.fingerprint}",algorithm="rsa-sha256",headers="${signed.join(' ')}",signature="${signature}"`;
  const res = await fetch(`https://${host}${pathAndQuery}`, { method, headers, body: payload, signal: AbortSignal.timeout(30000) });
  const text = await res.text();
  if (!res.ok) throw new Error(`${res.status} ${text.slice(0, 300)}`);
  return text ? JSON.parse(text) : null;
}

const q = (o) => Object.entries(o).map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join('&');
const TB = 1024 ** 4;

async function monthEgress() {
  const now = new Date();
  const start = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1));
  const r = await call(`telemetry.${cfg.region}.oraclecloud.com`, 'POST', `/20180401/metrics/actions/summarizeMetricsData?${q({ compartmentId: cfg.tenancy, compartmentIdInSubtree: true })}`, {
    namespace: 'oci_vcn',
    query: 'VnicToNetworkBytes[1h].sum()',
    startTime: start.toISOString(),
    endTime: now.toISOString(),
    resolution: '1h',
  });
  let bytes = 0;
  for (const series of r || []) for (const p of series.aggregatedDatapoints || []) bytes += p.value || 0;
  return { month: start.toISOString().slice(0, 7), bytes: Math.round(bytes), vnics: (r || []).length };
}

async function main() {
  const target = (process.argv.find((a) => a.startsWith('--apply-to=')) || '').slice('--apply-to='.length);
  const { month, bytes, vnics } = await monthEgress();
  console.log(`Oracle が数えた今月（${month}、世界標準時）のアカウント全体の送信量: ${(bytes / TB).toFixed(4)}TB（${bytes} バイト・ネットワーク ${vnics} 本の合計。消した仮想マシンの分も含む）`);
  if (!target) return;
  const key = path.join(os.homedir(), '.ssh', 'kagi-oracle');
  const remote = [
    'set -e',
    'sudo systemctl stop kagi',
    `sudo node -e 'const fs=require("fs");const f="/var/lib/kagi/data/meta.json";let m={version:1};try{m=JSON.parse(fs.readFileSync(f,"utf8"))}catch{}const t=m.traffic&&m.traffic.month==="${month}"?m.traffic:{month:"${month}",bytes:0,warned:false};const before=t.bytes;t.bytes=Math.max(t.bytes,${bytes});m.traffic=t;fs.writeFileSync(f,JSON.stringify(m,null,2)+"\\n");console.log("Kagi の記録: "+before+" -> "+t.bytes+" バイト")'`,
    'sudo chown kagi:kagi /var/lib/kagi/data/meta.json',
    'sudo systemctl start kagi',
  ].join(' && ');
  process.stdout.write(execFileSync('ssh', ['-i', key, '-o', 'BatchMode=yes', target, remote], { encoding: 'utf8' }));
}

main().catch((err) => { console.error(`失敗: ${err.message}`); process.exitCode = 1; });
