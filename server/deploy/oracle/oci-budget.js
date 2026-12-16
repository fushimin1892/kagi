'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const NAME = 'kagi-free-guard';
const AMOUNT = 100;
const EMAIL = process.env.KAGI_BUDGET_EMAIL || '';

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
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch {}
  if (!res.ok) throw new Error(`${res.status} ${(json && `${json.code}: ${json.message}`) || text.slice(0, 200)}`);
  return json;
}

async function homeRegion() {
  const subs = await call(`identity.${cfg.region}.oraclecloud.com`, 'GET', `/20160918/tenancies/${cfg.tenancy}/regionSubscriptions`);
  const home = subs.find((s) => s.isHomeRegion);
  return home ? home.regionName : cfg.region;
}

async function currency(region) {
  const end = new Date();
  end.setUTCHours(0, 0, 0, 0);
  end.setUTCDate(1);
  const start = new Date(end);
  start.setUTCMonth(start.getUTCMonth() - 1);
  try {
    const r = await call(`usageapi.${region}.oci.oraclecloud.com`, 'POST', '/20200107/usage', {
      tenantId: cfg.tenancy, granularity: 'MONTHLY', queryType: 'COST',
      timeUsageStarted: start.toISOString(), timeUsageEnded: end.toISOString(),
    });
    const item = (r.items || []).find((i) => i.currency);
    return item ? item.currency : null;
  } catch (err) {
    return `不明（${err.message}）`;
  }
}

async function main() {
  const region = await homeRegion();
  const host = `usage.${region}.oci.oraclecloud.com`;
  console.log(`ホームリージョン: ${region}`);
  console.log(`通貨: ${await currency(region)}`);
  const list = await call(host, 'GET', `/20190111/budgets?compartmentId=${encodeURIComponent(cfg.tenancy)}&targetType=ALL`);
  for (const b of list) console.log(`既存の予算: ${b.displayName}（${b.amount}・${b.resetPeriod}）`);
  if (process.argv.includes('--check')) return;
  if (!EMAIL) throw new Error('KAGI_BUDGET_EMAIL を指定してください');

  let budget = list.find((b) => b.displayName === NAME);
  if (!budget) {
    budget = await call(host, 'POST', '/20190111/budgets', {
      compartmentId: cfg.tenancy, displayName: NAME,
      description: 'Kagi: 無料枠を超える請求が出そうになったら知らせる',
      amount: AMOUNT, resetPeriod: 'MONTHLY', targetType: 'COMPARTMENT', targets: [cfg.tenancy],
    });
    console.log(`予算を作りました: ${budget.displayName}（月 ${budget.amount}）`);
  } else {
    console.log(`予算はすでにあります: ${budget.displayName}`);
  }
  const rules = await call(host, 'GET', `/20190111/budgets/${budget.id}/alertRules`);
  const want = [
    { displayName: 'kagi-actual-1pct', type: 'ACTUAL', threshold: 1, message: 'Oracle Cloud で実際の請求が発生しました（Kagi の無料枠の見張り）。すぐにコンソールの「コスト分析」を確認してください。' },
    { displayName: 'kagi-forecast-100pct', type: 'FORECAST', threshold: 100, message: '今月の Oracle Cloud の請求見込みが予算を超えそうです（Kagi の無料枠の見張り）。コンソールの「コスト分析」を確認してください。' },
  ];
  for (const w of want) {
    if (rules.some((r) => r.displayName === w.displayName)) { console.log(`通知はすでにあります: ${w.displayName}`); continue; }
    await call(host, 'POST', `/20190111/budgets/${budget.id}/alertRules`, {
      displayName: w.displayName, type: w.type, thresholdType: 'PERCENTAGE', threshold: w.threshold,
      recipients: EMAIL, message: w.message,
    });
    console.log(`通知を作りました: ${w.displayName}`);
  }
}

main().catch((err) => { console.error(`失敗: ${err.message}`); process.exitCode = 1; });
