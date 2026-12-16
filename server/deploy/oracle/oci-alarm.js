'use strict';

// 仮想マシンが止まった・固まったときに、Oracle の監視（無料枠）から管理者へメールを送る設定を作る。
// どれも Oracle が外側から測る値なので、仮想マシンの中のエージェントは要らない（止めたままでよい）。
//   kagi-vm-down    止まった（稼働状態が異常、または報告が途切れた）
//   kagi-vm-frozen  動いているのに、ネットワークの呼びかけ（ARP）に応えない
//   kagi-vm-disk    ディスクの異常（読み取り専用になったなど）
//   kagi-vm-silent  外への通信がほとんど無い（中のプログラムが固まった）
// 何度実行しても同じものは作り直さない。仮想マシンを作り直したら、もう一度実行すると見張る相手が新しくなる。
//   KAGI_ALERT_EMAIL=you@example.com node deploy/oracle/oci-alarm.js
// 初回は Oracle から「購読の確認」メールが届くので、その中のリンクを押すと有効になる。

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const TOPIC = 'kagi-alerts';
// 正常なら、接続の見張りなどで 15 分に 70KB 以上は必ず送っている（2026-12 の 3 週間の実測の最小が 71KB）
const SILENT_BYTES = 30000;
const EMAIL = process.env.KAGI_ALERT_EMAIL || '';
const INSTANCE_NAME = process.env.KAGI_INSTANCE || 'kagi';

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

const q = (o) => new URLSearchParams(o).toString();

(async () => {
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(EMAIL)) throw new Error('KAGI_ALERT_EMAIL に知らせ先のメールアドレスを入れてください');
  const compartmentId = cfg.tenancy;
  const core = `iaas.${cfg.region}.oraclecloud.com`;
  const ons = `notification.${cfg.region}.oci.oraclecloud.com`;
  const telemetry = `telemetry.${cfg.region}.oraclecloud.com`;

  const instance = (await call(core, 'GET', `/20160918/instances?${q({ compartmentId })}`))
    .find((i) => i.displayName === INSTANCE_NAME && i.lifecycleState !== 'TERMINATED');
  if (!instance) throw new Error(`仮想マシン ${INSTANCE_NAME} が見つかりません`);

  const attachment = (await call(core, 'GET', `/20160918/vnicAttachments?${q({ compartmentId, instanceId: instance.id })}`))
    .find((v) => v.lifecycleState === 'ATTACHED');
  if (!attachment) throw new Error('仮想マシンのネットワークが見つかりません');

  const onVm = `{resourceId = "${instance.id}"}`;
  const sent = `VnicToNetworkBytes[15m]{resourceId = "${attachment.vnicId}"}.sum()`;
  const help = 'Oracle Cloud のコンソールで状態を確かめ、必要なら再起動してください。';
  const watches = [
    {
      name: 'kagi-vm-down',
      namespace: 'oci_compute_infrastructure_health',
      probe: `instance_status[5m]${onVm}.max()`,
      query: `instance_status[5m]${onVm}.max() > 0 || instance_status[5m]${onVm}.absent(3d)`,
      body: `Kagi の仮想マシンが止まっている可能性があります（稼働状態の異常、または報告の途切れ）。${help}`,
    },
    {
      name: 'kagi-vm-frozen',
      namespace: 'oci_compute_instance_health',
      probe: `InstanceAccessibilityStatus[5m]${onVm}.max()`,
      query: `InstanceAccessibilityStatus[5m]${onVm}.max() > 0`,
      body: `Kagi の仮想マシンが、ネットワークの呼びかけに応えません。固まっている可能性があります。${help}`,
    },
    {
      name: 'kagi-vm-disk',
      namespace: 'oci_compute_instance_health',
      probe: `InstanceFileSystemStatus[5m]${onVm}.max()`,
      query: `InstanceFileSystemStatus[5m]${onVm}.max() > 0`,
      body: `Kagi の仮想マシンのディスクに異常があります（読み取り専用になったなど）。${help}`,
    },
    {
      name: 'kagi-vm-silent',
      namespace: 'oci_vcn',
      probe: sent,
      query: `${sent} < ${SILENT_BYTES}`,
      body: `Kagi の仮想マシンから外への通信がほとんどありません。中のプログラムが固まっている可能性があります。${help}`,
    },
  ];

  // 値が来ているか（来ていなければ、見張っても分からない）
  const end = new Date();
  const start = new Date(end.getTime() - 60 * 60 * 1000);
  for (const w of watches) {
    const metrics = await call(telemetry, 'POST', `/20180401/metrics/actions/summarizeMetricsData?${q({ compartmentId })}`, {
      namespace: w.namespace,
      query: w.probe,
      startTime: start.toISOString(),
      endTime: end.toISOString(),
    });
    if (!metrics.some((m) => m.aggregatedDatapoints.length)) {
      throw new Error(`${w.name} の値が来ていません（作った直後なら、20 分ほど待ってからもう一度実行してください）`);
    }
  }
  console.log('見張りに使う値: すべて届いています');

  let topic = (await call(ons, 'GET', `/20181201/topics?${q({ compartmentId, name: TOPIC })}`))[0];
  if (!topic) {
    topic = await call(ons, 'POST', '/20181201/topics', { name: TOPIC, compartmentId, description: 'Kagi の停止の知らせ' });
    console.log('知らせの宛先グループを作りました');
  }

  const subs = await call(ons, 'GET', `/20181201/subscriptions?${q({ compartmentId, topicId: topic.topicId })}`);
  const mine = subs.find((s) => s.protocol === 'EMAIL' && String(s.endpoint).toLowerCase() === EMAIL.toLowerCase());
  if (!mine) {
    await call(ons, 'POST', '/20181201/subscriptions', { topicId: topic.topicId, compartmentId, protocol: 'EMAIL', endpoint: EMAIL });
    console.log('メールの購読を登録しました（届いた確認メールのリンクを押すと有効になります）');
  } else {
    console.log(`メールの購読: ${mine.lifecycleState === 'ACTIVE' ? '有効' : '確認メールのリンク待ち'}`);
  }

  for (const w of watches) {
    const want = {
      displayName: w.name,
      compartmentId,
      metricCompartmentId: compartmentId,
      namespace: w.namespace,
      query: w.query,
      severity: 'CRITICAL',
      body: w.body,
      pendingDuration: 'PT5M',
      repeatNotificationDuration: 'PT4H',
      destinations: [topic.topicId],
      isEnabled: true,
    };
    const found = (await call(telemetry, 'GET', `/20180401/alarms?${q({ compartmentId, displayName: w.name })}`))[0];
    if (!found) {
      await call(telemetry, 'POST', '/20180401/alarms', want);
      console.log(`${w.name}: 作りました`);
      continue;
    }
    const now = await call(telemetry, 'GET', `/20180401/alarms/${found.id}`);
    if (Object.keys(want).every((k) => JSON.stringify(now[k]) === JSON.stringify(want[k]))) {
      console.log(`${w.name}: 設定済みです`);
    } else {
      await call(telemetry, 'PUT', `/20180401/alarms/${now.id}`, want);
      console.log(`${w.name}: 今の仮想マシンに合わせて直しました`);
    }
  }
})().catch((err) => {
  console.error('止まりました:', err.message);
  process.exitCode = 1;
});
