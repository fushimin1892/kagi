'use strict';
// Oracle Cloud の無料枠の形に「今、空きがあるか」を問い合わせるだけ（何も作らない）。
//   node deploy/oracle/oci-capacity.js
// Compute Capacity Report（空き状況の報告）を使う。設定は ~/.oci/config。

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const SHAPES = [
  { instanceShape: 'VM.Standard.A1.Flex', instanceShapeConfig: { ocpus: 2, memoryInGBs: 12 } },
  { instanceShape: 'VM.Standard.A1.Flex', instanceShapeConfig: { ocpus: 1, memoryInGBs: 6 } },
  { instanceShape: 'VM.Standard.A1.Flex', instanceShapeConfig: { ocpus: 1, memoryInGBs: 4 } },
  { instanceShape: 'VM.Standard.A1.Flex', instanceShapeConfig: { ocpus: 1, memoryInGBs: 2 } },
  { instanceShape: 'VM.Standard.E2.1.Micro' },
];

const c = {};
for (const line of fs.readFileSync(path.join(os.homedir(), '.oci', 'config'), 'utf8').split(/\r?\n/)) {
  const m = /^\s*([a-z_]+)\s*=\s*(.+?)\s*$/.exec(line);
  if (m) c[m[1]] = m[2];
}
const key = fs.readFileSync(c.key_file.replace(/^~/, os.homedir()), 'utf8');

async function call(host, method, p, body) {
  const headers = { date: new Date().toUTCString(), host };
  const signed = ['(request-target)', 'date', 'host'];
  let payload;
  if (body !== undefined) {
    payload = Buffer.from(JSON.stringify(body));
    Object.assign(headers, {
      'content-type': 'application/json', 'content-length': String(payload.length),
      'x-content-sha256': crypto.createHash('sha256').update(payload).digest('base64'),
    });
    signed.push('x-content-sha256', 'content-type', 'content-length');
  }
  const str = signed.map((h) => (h === '(request-target)' ? `(request-target): ${method.toLowerCase()} ${p}` : `${h}: ${headers[h]}`)).join('\n');
  const sig = crypto.createSign('RSA-SHA256').update(str).sign(key, 'base64');
  headers.authorization = `Signature version="1",keyId="${c.tenancy}/${c.user}/${c.fingerprint}",algorithm="rsa-sha256",headers="${signed.join(' ')}",signature="${sig}"`;
  const res = await fetch(`https://${host}${p}`, { method, headers, body: payload });
  const json = await res.json().catch(() => null);
  if (!res.ok) throw new Error(`${res.status} ${json && json.message}`);
  return json;
}

(async () => {
  const ads = await call(`identity.${c.region}.oraclecloud.com`, 'GET', `/20160918/availabilityDomains?compartmentId=${encodeURIComponent(c.tenancy)}`);
  const report = await call(`iaas.${c.region}.oraclecloud.com`, 'POST', '/20160918/computeCapacityReports', {
    compartmentId: c.tenancy, availabilityDomain: ads[0].name, shapeAvailabilities: SHAPES,
  });
  const now = new Intl.DateTimeFormat('ja-JP', { timeZone: 'Asia/Tokyo', dateStyle: 'short', timeStyle: 'medium' }).format(new Date());
  console.log(`${now} 時点の空き状況（${ads[0].name}）`);
  for (const s of report.shapeAvailabilities || []) {
    const conf = s.instanceShapeConfig ? ` ${s.instanceShapeConfig.ocpus} OCPU / ${s.instanceShapeConfig.memoryInGBs}GB` : '';
    const label = { AVAILABLE: '空きあり', OUT_OF_HOST_CAPACITY: '満席', HARDWARE_NOT_SUPPORTED: '非対応', ALLOCATION_LIMIT_REACHED: '上限に達している' }[s.availabilityStatus] || s.availabilityStatus;
    console.log(`  ${s.instanceShape}${conf}: ${label}${s.availableCount != null ? `（${s.availableCount} 台分）` : ''}`);
  }
})().catch((err) => { console.error(`問い合わせに失敗: ${err.message}`); process.exitCode = 1; });
