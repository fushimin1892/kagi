'use strict';
// Oracle Cloud の無料枠の仮想マシンが「満席（Out of capacity）」で作れないとき、
// 空き状況（Compute Capacity Report）を短い間隔で見張り、空きが出た形だけをすぐ作る。
// 作れたら止まってパブリック IP を記録し、画面に「接続完了」を知らせる。
//
//   node deploy/oracle/oci-launch.js            作成を試し続ける（取れたら止まる）
//   node deploy/oracle/oci-launch.js --check    つながるかと、ネットワーク・OS イメージの確認だけ（何も作らない）
//
// 設定: ~/.oci/config（API キー）。新しいライブラリは使わない（Node の標準機能だけで Oracle の署名方式に従う）。
// 守り:
//   * 無料枠（Always Free）の形だけを試す: Ampere A1（2 OCPU / 12GB → 1 OCPU / 6GB）→ AMD Micro
//   * すでに「kagi」という仮想マシンがあれば、二重に作らない
//   * 作れたらすぐ止まる。結果は oci-launch-result.json に残す

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const NAME = 'kagi';
const BOOT_GB = 120;
// 常時監視: 作成の依頼は回数制限が厳しい（満席の形に出すと 429 で断られ、待ちが増える）。
// そこで、別の仕組みの「空き状況の問い合わせ」を短い間隔で繰り返し、空いた形にだけ作成を依頼する
const CHECK_EVERY_MS = 5 * 1000;         // 空き状況を見る間隔
const RECHECK_INSTANCE_EVERY = 20;        // 何回に 1 回、すでに作られていないかを確かめるか
const RATE_WAIT_MIN_MS = 30 * 1000;
const RATE_WAIT_MAX_MS = 60 * 1000;   // 待ちすぎて空きを逃さないよう、上限は 1 分
let rateWait = 0;
let full = 0;
let limited = 0;
const RETRY_AFTER_ERROR_MS = 30 * 1000;   // 通信の一時的な失敗のあと、やり直すまでの待ち
const RESULT_FILE = path.join(__dirname, 'oci-launch-result.json');
const LOG_FILE = path.join(__dirname, 'oci-launch.log');
const LOCK_FILE = path.join(__dirname, 'oci-launch.lock');
const LOG_MAX_BYTES = 5 * 1024 * 1024;
// 今の様子（試すたびに上書きするので膨らまない）
const STATUS_FILE = path.join(__dirname, 'oci-launch-status.json');
const startedAt = Date.now();
function status(round, shape, result) {
  const minutes = (Date.now() - startedAt) / 60000;
  try {
    fs.writeFileSync(STATUS_FILE, JSON.stringify({
      updated: new Date().toISOString(), round, shape, result,
      tries: full + limited, full, limited,
      triesPerMinute: minutes > 0 ? Math.round(((full + limited) / minutes) * 10) / 10 : 0,
    }, null, 2));
  } catch {}
}
// パソコンを再起動しても続けるための、スタートアップの起動ファイル（作成できたら自分で消す）
const STARTUP_FILE = path.join(process.env.APPDATA || '', 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup', 'kagi-oracle-launcher.vbs');
const TASK_NAME = 'Kagi Oracle Launcher';
const LOCK_PIPE = '\\\\.\\pipe\\kagi-oci-launch';
// 大きい順に試す。Kagi のサーバーは普段 100〜200MB ほどしか使わないので、2GB でも十分動く。
// 小さいほど空きに入り込みやすい。どれも無料枠（Always Free）の範囲
const SHAPES = [
  { shape: 'VM.Standard.A1.Flex', config: { ocpus: 2, memoryInGBs: 12 }, arch: 'aarch64' },
  { shape: 'VM.Standard.A1.Flex', config: { ocpus: 1, memoryInGBs: 6 }, arch: 'aarch64' },
  { shape: 'VM.Standard.A1.Flex', config: { ocpus: 1, memoryInGBs: 4 }, arch: 'aarch64' },
  { shape: 'VM.Standard.A1.Flex', config: { ocpus: 1, memoryInGBs: 2 }, arch: 'aarch64' },
  { shape: 'VM.Standard.E2.1.Micro', config: null, arch: 'x86_64' },
];

// 記録の時刻は日本時間（例: 2026/09/30 12:20:05）
const jst = new Intl.DateTimeFormat('ja-JP', {
  timeZone: 'Asia/Tokyo', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false,
});
const log = (msg) => {
  const line = `${jst.format(new Date())} ${msg}`;
  console.log(line);
  try {
    // 5MB を超えたら古い記録を .old に移す（ファイルが膨らみ続けないように）
    if (fs.existsSync(LOG_FILE) && fs.statSync(LOG_FILE).size > LOG_MAX_BYTES) fs.renameSync(LOG_FILE, LOG_FILE + '.old');
    fs.appendFileSync(LOG_FILE, line + '\n');
  } catch {}
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function readConfig() {
  const file = path.join(os.homedir(), '.oci', 'config');
  const c = {};
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    const m = /^\s*([a-z_]+)\s*=\s*(.+?)\s*$/.exec(line);
    if (m) c[m[1]] = m[2];
  }
  for (const k of ['user', 'fingerprint', 'tenancy', 'region', 'key_file']) if (!c[k]) throw new Error(`~/.oci/config に ${k} がありません`);
  const keyPath = c.key_file.replace(/^~/, os.homedir());
  return { ...c, key: fs.readFileSync(keyPath, 'utf8') };
}

const cfg = readConfig();
const HOSTS = {
  core: `iaas.${cfg.region}.oraclecloud.com`,
  identity: `identity.${cfg.region}.oraclecloud.com`,
};

// Oracle の API 署名（HTTP Signatures, rsa-sha256）
async function call(service, method, pathAndQuery, body) {
  const host = HOSTS[service];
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
  // 1 回の問い合わせは 30 秒まで。通信が途中で切れたまま止まり続けないようにする
  const res = await fetch(`https://${host}${pathAndQuery}`, { method, headers, body: payload, signal: AbortSignal.timeout(30 * 1000) });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch {}
  if (!res.ok) {
    const err = new Error(`${res.status} ${(json && (json.code + ': ' + json.message)) || text.slice(0, 200)}`);
    err.status = res.status;
    err.code = json && json.code;
    err.text = (json && json.message) || text;
    throw err;
  }
  return json;
}

const q = (o) => Object.entries(o).map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join('&');
const compartment = cfg.tenancy;

async function availabilityDomain() {
  const ads = await call('identity', 'GET', `/20160918/availabilityDomains?${q({ compartmentId: compartment })}`);
  if (!ads.length) throw new Error('利用できる場所（availability domain）がありません');
  return ads[0].name;
}

// 公開用のサブネットを探す。無ければ、仮想ネットワーク・インターネットへの出口・公開サブネットを作る（すべて無料）
async function publicSubnet(check) {
  const subnets = await call('core', 'GET', `/20160918/subnets?${q({ compartmentId: compartment, lifecycleState: 'AVAILABLE' })}`);
  for (const s of subnets) {
    if (s.prohibitPublicIpOnVnic) continue;
    const rt = await call('core', 'GET', `/20160918/routeTables/${s.routeTableId}`);
    const toInternet = (rt.routeRules || []).some((r) => r.destination === '0.0.0.0/0' && /internetgateway/.test(r.networkEntityId));
    if (toInternet) return s.id;
  }
  if (check) return null;
  log('公開用のサブネットが無いので作ります');
  const vcns = await call('core', 'GET', `/20160918/vcns?${q({ compartmentId: compartment, lifecycleState: 'AVAILABLE' })}`);
  let vcn = vcns.find((v) => v.displayName === 'kagi-vcn') || vcns[0];
  if (!vcn) {
    vcn = await call('core', 'POST', '/20160918/vcns', { compartmentId: compartment, cidrBlocks: ['10.0.0.0/16'], displayName: 'kagi-vcn', dnsLabel: 'kagi' });
    for (let i = 0; i < 30 && vcn.lifecycleState !== 'AVAILABLE'; i++) { await sleep(2000); vcn = await call('core', 'GET', `/20160918/vcns/${vcn.id}`); }
  }
  const igws = await call('core', 'GET', `/20160918/internetGateways?${q({ compartmentId: compartment, vcnId: vcn.id })}`);
  let igw = igws.find((g) => g.lifecycleState === 'AVAILABLE');
  if (!igw) {
    igw = await call('core', 'POST', '/20160918/internetGateways', { compartmentId: compartment, vcnId: vcn.id, isEnabled: true, displayName: 'kagi-igw' });
    for (let i = 0; i < 30 && igw.lifecycleState !== 'AVAILABLE'; i++) { await sleep(2000); igw = await call('core', 'GET', `/20160918/internetGateways/${igw.id}`); }
  }
  const rt = await call('core', 'GET', `/20160918/routeTables/${vcn.defaultRouteTableId}`);
  if (!(rt.routeRules || []).some((r) => r.destination === '0.0.0.0/0')) {
    await call('core', 'PUT', `/20160918/routeTables/${rt.id}`, {
      routeRules: [...(rt.routeRules || []), { destination: '0.0.0.0/0', destinationType: 'CIDR_BLOCK', networkEntityId: igw.id }],
    });
  }
  let subnet = await call('core', 'POST', '/20160918/subnets', {
    compartmentId: compartment, vcnId: vcn.id, cidrBlock: '10.0.1.0/24', displayName: 'kagi-public', dnsLabel: 'pub',
    routeTableId: vcn.defaultRouteTableId, securityListIds: [vcn.defaultSecurityListId], prohibitPublicIpOnVnic: false,
  });
  for (let i = 0; i < 30 && subnet.lifecycleState !== 'AVAILABLE'; i++) { await sleep(2000); subnet = await call('core', 'GET', `/20160918/subnets/${subnet.id}`); }
  log(`公開用のサブネットを作りました（${subnet.id}）`);
  return subnet.id;
}

async function ubuntuImage(shape) {
  const images = await call('core', 'GET', `/20160918/images?${q({
    compartmentId: compartment, operatingSystem: 'Canonical Ubuntu', operatingSystemVersion: '24.04', shape, sortBy: 'TIMECREATED', sortOrder: 'DESC',
  })}`);
  const img = images.find((i) => !/Minimal/i.test(i.displayName));
  if (!img) throw new Error(`${shape} 用の Ubuntu 24.04 が見つかりません`);
  return img;
}

async function existingInstance() {
  const list = await call('core', 'GET', `/20160918/instances?${q({ compartmentId: compartment, displayName: NAME })}`);
  return list.find((i) => !['TERMINATED', 'TERMINATING'].includes(i.lifecycleState));
}

async function publicIpOf(instanceId) {
  const atts = await call('core', 'GET', `/20160918/vnicAttachments?${q({ compartmentId: compartment, instanceId })}`);
  for (const a of atts) {
    if (!a.vnicId) continue;
    const vnic = await call('core', 'GET', `/20160918/vnics/${a.vnicId}`);
    if (vnic.publicIp) return vnic.publicIp;
  }
  return null;
}

// 取れたことを知らせる: Windows の通知（右下）と、見落とさないための小さな確認ウィンドウ。
// どちらも Windows に最初から入っている仕組みだけを使う
function notify(title, body) {
  if (process.platform !== 'win32') return;
  const { spawn } = require('node:child_process');
  const esc = (s) => String(s).replace(/'/g, "''");
  const toast = [
    '[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null',
    '$t = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)',
    `$t.GetElementsByTagName('text').Item(0).AppendChild($t.CreateTextNode('${esc(title)}')) > $null`,
    `$t.GetElementsByTagName('text').Item(1).AppendChild($t.CreateTextNode('${esc(body)}')) > $null`,
    "$id = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe'",
    '[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($id).Show([Windows.UI.Notifications.ToastNotification]::new($t))',
  ].join('; ');
  const popup = `(New-Object -ComObject WScript.Shell).Popup('${esc(body)}', 0, '${esc(title)}', 64) > $null`;
  for (const script of [toast, popup]) {
    try {
      spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-Command', script], { detached: true, stdio: 'ignore' }).unref();
    } catch {}
  }
}

async function finish(instance) {
  log(`仮想マシンができました: ${instance.shape}（${instance.id}）。起動を待っています`);
  let inst = instance;
  for (let i = 0; i < 90 && inst.lifecycleState !== 'RUNNING'; i++) { await sleep(10000); inst = await call('core', 'GET', `/20160918/instances/${inst.id}`); }
  const ip = await publicIpOf(inst.id);
  const result = { id: inst.id, shape: inst.shape, shapeConfig: inst.shapeConfig, state: inst.lifecycleState, publicIp: ip, at: new Date().toISOString() };
  fs.writeFileSync(RESULT_FILE, JSON.stringify(result, null, 2));
  // 作れたので、ログイン時の自動再開はもう要らない
  try { fs.unlinkSync(STARTUP_FILE); } catch {}
  try {
    require('node:child_process').execFileSync('schtasks.exe', ['/Delete', '/TN', TASK_NAME, '/F'], { stdio: 'ignore' });
    log('自動再開（タスク「' + TASK_NAME + '」）を外しました');
  } catch {}
  log(`完了: 状態 ${inst.lifecycleState}・パブリック IP ${ip || '（まだ無い）'}。結果を ${RESULT_FILE} に保存しました`);
  const spec = inst.shapeConfig ? `${inst.shapeConfig.ocpus} OCPU・${inst.shapeConfig.memoryInGBs}GB` : inst.shape;
  const message = `Oracle Cloud の仮想マシンが取れました（${spec}・IP ${ip || '確認中'}）。Claude に「取れた」と伝えてください。`;
  notify('Kagi: 接続完了', message);
  await mailAdmin('Kagi: 接続完了（Oracle Cloud の仮想マシンが取れました）', message);
}

// スマホでも気づけるよう、Kagi のメール設定（config.json）で管理者にメールを送る
async function mailAdmin(subject, text) {
  try {
    const { Mailer } = require('../../lib/mail');
    const home = require('../../lib/home');
    const config = JSON.parse(fs.readFileSync(home.CONFIG_FILE, 'utf8').replace(/^﻿/, ''));
    const mail = config.mail || {};
    const to = mail.adminTo || (mail.smtp && mail.smtp.user);
    if (!to) { log('メールの送り先が設定されていないので、メールは送りません'); return; }
    const r = await new Mailer(mail, path.join(home.DATA_DIR, 'outbox')).send({ to, subject, text });
    log(r.ok === false ? 'メールを送れませんでした（パソコンの通知は出ています）' : '管理者にメールを送りました');
  } catch (err) {
    log(`メールを送れませんでした: ${err.message}`);
  }
}

async function main() {
  const check = process.argv.includes('--check');
  const ad = await availabilityDomain();
  log(`接続 OK。場所: ${ad}`);
  const already = await existingInstance();
  if (already) {
    log(`すでに「${NAME}」があります（${already.shape}・${already.lifecycleState}）。新しくは作りません`);
    if (!check) await finish(already);
    return;
  }
  const subnetId = await publicSubnet(check);
  log(subnetId ? `公開用のサブネット: ${subnetId}` : '公開用のサブネット: まだ無い（作成を試すときに作ります）');
  const images = {};
  for (const s of SHAPES) if (!images[s.shape]) images[s.shape] = await ubuntuImage(s.shape);
  for (const [shape, img] of Object.entries(images)) log(`OS イメージ（${shape}）: ${img.displayName}`);
  if (check) { log('確認だけなので、ここで終わります（何も作っていません）'); return; }

  const sshKey = fs.readFileSync(path.join(os.homedir(), '.ssh', 'kagi-oracle.pub'), 'utf8').trim();
  const labelOf = (s) => `${s.shape}${s.config ? ` ${s.config.ocpus}OCPU/${s.config.memoryInGBs}GB` : ''}`;
  for (let round = 1; ; round++) {
    // ほかの手段で作られていたら（画面から作った・前回の応答が途中で切れた など）二重に作らない
    if (round % RECHECK_INSTANCE_EVERY === 1) {
      const made = await existingInstance();
      if (made) { await finish(made); return; }
    }

    // 1) 空き状況をまとめて問い合わせる（作成の回数制限は使わない）
    let report;
    try {
      report = await call('core', 'POST', '/20160918/computeCapacityReports', {
        compartmentId: compartment, availabilityDomain: ad,
        shapeAvailabilities: SHAPES.map((x) => ({ instanceShape: x.shape, ...(x.config ? { instanceShapeConfig: x.config } : {}) })),
      });
      rateWait = 0;
    } catch (err) {
      if (err.status !== 429) throw err;
      rateWait = Math.min(rateWait ? rateWait * 2 : RATE_WAIT_MIN_MS, RATE_WAIT_MAX_MS);
      limited += 1;
      status(round, '空き状況の確認', `混雑のため ${rateWait / 1000} 秒待ち`);
      log(`${round} 回目 空き状況の確認: 混雑のため ${rateWait / 1000} 秒待ってもう一度`);
      await sleep(rateWait);
      continue;
    }
    const states = (report.shapeAvailabilities || []).map((a) => a.availabilityStatus);
    const open = SHAPES.filter((_, i) => states[i] === 'AVAILABLE');
    if (!open.length) {
      full += 1;
      status(round, '空き状況の確認', 'すべて満席');
      log(`${round} 回目 空き状況: すべて満席`);
      await sleep(CHECK_EVERY_MS);
      continue;
    }

    // 2) 空きが出た形だけ、大きい順にすぐ作成を依頼する
    log(`${round} 回目 空きあり: ${open.map(labelOf).join(' / ')}。すぐ作成します`);
    for (const x of open) {
      const label = labelOf(x);
      for (let attempt = 1; attempt <= 3; attempt++) {
        try {
          const inst = await call('core', 'POST', '/20160918/instances', {
            compartmentId: compartment, availabilityDomain: ad, displayName: NAME, shape: x.shape,
            ...(x.config ? { shapeConfig: x.config } : {}),
            sourceDetails: { sourceType: 'image', imageId: images[x.shape].id, bootVolumeSizeInGBs: BOOT_GB },
            createVnicDetails: { subnetId, assignPublicIp: true },
            metadata: { ssh_authorized_keys: sshKey },
          });
          await finish(inst);
          return;
        } catch (err) {
          // 空きの取り合いに負けた（満席に戻った）ら次の形へ。混雑なら少しだけ待って同じ形をもう一度
          if (err.status === 429) { log(`  ${label}: 混雑。5 秒後にもう一度`); await sleep(5000); continue; }
          if (/capacity/i.test(err.text || '') || err.status === 500) { log(`  ${label}: 取り合いに負けました（満席に戻った）`); break; }
          throw err;
        }
      }
    }
    await sleep(2000);
  }
}

// 同時に 2 つ動かさない（ログイン時の自動起動と手動の起動が重なっても 1 つだけ）
function takeLock() {
  return new Promise((resolve) => {
    const server = require('node:net').createServer((c) => c.end());
    server.once('error', () => resolve(false));
    server.listen(LOCK_PIPE, () => {
      server.unref();
      try { fs.writeFileSync(LOCK_FILE, String(process.pid)); } catch {}
      process.on('exit', () => { try { if (Number(fs.readFileSync(LOCK_FILE, 'utf8')) === process.pid) fs.unlinkSync(LOCK_FILE); } catch {} });
      resolve(true);
    });
  });
}

// 設定の誤り（認証・権限・見つからない）以外では止まらず、少し待ってやり直す
async function supervise() {
  if (process.argv.includes('--check')) return main();
  if (process.argv.includes('--notify-test')) { notify('Kagi: 接続完了（テスト）', 'これは通知のテストです。取れたときは、このように知らせます。'); return; }
  if (process.argv.includes('--mail-test')) { await mailAdmin('Kagi: 接続完了（テスト）', 'これはテストのメールです。Oracle Cloud の仮想マシンが取れたときは、このように知らせます。'); return; }
  if (!(await takeLock())) { console.log('すでに動いています'); return; }
  if (fs.existsSync(RESULT_FILE)) { log('作成済み（oci-launch-result.json がある）なので終わります'); return; }
  for (;;) {
    try { await main(); return; } catch (err) {
      if ([401, 403, 404].includes(err.status)) { log(`止まりました（設定を確認してください）: ${err.message}`); process.exitCode = 1; return; }
      log(`一時的な失敗: ${err.message}。${RETRY_AFTER_ERROR_MS / 1000} 秒後にやり直します`);
      await sleep(RETRY_AFTER_ERROR_MS);
    }
  }
}

supervise();
