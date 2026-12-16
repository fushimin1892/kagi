'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { startTestServer } = require('./test-server');

const MB = 1024 * 1024;
let passed = 0;
let failed = 0;

function check(cond, name, detail) {
  if (cond) { passed++; console.log(`  \x1b[32m✓\x1b[0m ${name}`); }
  else { failed++; console.log(`  \x1b[31m✗\x1b[0m ${name}\n      ${detail || ''}`); }
}

const sealed = () => ({ iv: crypto.randomBytes(12).toString('base64'), ct: crypto.randomBytes(48).toString('base64') });

async function main() {
  const srv = await startTestServer({
    requireEmailVerification: false,
    maxTotalBytes: 3 * MB,
    monthlyTrafficBytes: Math.floor(1.5 * MB),
    trafficWarnBytes: Math.floor(1.2 * MB),
    storageWarnBytes: Math.floor(0.5 * MB),
  });
  const api = async (method, p, { body, token, headers } = {}) => {
    const h = Object.assign({}, headers);
    if (token) h.authorization = `Bearer ${token}`;
    let payload = body;
    if (body && !(body instanceof Uint8Array) && !Buffer.isBuffer(body)) { h['content-type'] = 'application/json'; payload = JSON.stringify(body); }
    const res = await fetch(srv.base + p, { method, headers: h, body: payload });
    const buf = Buffer.from(await res.arrayBuffer());
    let json = null;
    try { json = JSON.parse(buf.toString('utf8')); } catch {}
    return { status: res.status, json, buf };
  };

  try {
    console.log('\n\x1b[1m容量と転送量の上限\x1b[0m');
    const email = `limits${Date.now()}@example.com`;
    const authKey = crypto.randomBytes(32).toString('base64');
    const reg = await api('POST', '/api/auth/register', { body: { email, authKey, wrappedDek: sealed() } });
    check(reg.status === 201, '登録できる', JSON.stringify(reg.json));
    const login = await api('POST', '/api/auth/login', { body: { email, authKey } });
    const token = login.json && login.json.token;
    check(!!token, 'ログインできる', JSON.stringify(login.json));

    const init = await api('POST', '/api/videos/init', { token, body: { chunkSize: MB, totalSize: MB, nonce: 'AAAAAAAAAAA=' } });
    check(init.status === 201, '上限内の動画は受け付ける', JSON.stringify(init.json));
    const id = init.json.videoId;
    const chunk = await api('PUT', `/api/videos/${id}/chunk`, { token, body: crypto.randomBytes(MB + 16), headers: { 'x-chunk-index': '0', 'content-type': 'application/octet-stream' } });
    check(chunk.status === 200, 'チャンクを送れる', JSON.stringify(chunk.json));
    const fin = await api('POST', `/api/videos/${id}/finish`, { token, body: { meta: sealed(), wrappedKey: sealed() } });
    check(fin.status === 200, '送信を終えられる', JSON.stringify(fin.json));

    const big = await api('POST', '/api/videos/init', { token, body: { chunkSize: MB, totalSize: 3 * MB, nonce: 'AAAAAAAAAAA=' } });
    check(big.status === 507 && big.json.error === 'server_full', '全体の上限を超える動画は 507 で断る', `${big.status} ${JSON.stringify(big.json)}`);

    const usage = await api('GET', '/api/usage', { token });
    check(usage.status === 200 && usage.json.storage.limit === 3 * MB && usage.json.storage.limitKind === 'shared',
      '使用量の上限に全体の上限が出る', JSON.stringify(usage.json && usage.json.storage));
    check(usage.json.storage.used >= usage.json.storage.mine && usage.json.storage.mine > 0,
      '使用量は全アカウントの合計で、自分の分（mine）も分かる', JSON.stringify(usage.json && usage.json.storage));

    const d1 = await api('GET', `/api/videos/${id}/data`, { token });
    check(d1.status === 200 && d1.buf.length === MB + 16, '1 回目の再生はできる', `status=${d1.status}`);
    const d2 = await api('GET', `/api/videos/${id}/data`, { token });
    check(d2.status === 200, '2 回目の再生もできる（まだ上限前）', `status=${d2.status}`);
    const d3 = await api('GET', `/api/videos/${id}/data`, { token });
    check(d3.status === 503 && d3.json && d3.json.error === 'traffic_limit', '上限を超えたら再生を 503 で止める', `status=${d3.status} ${d3.buf.slice(0, 120)}`);
    const apk = await api('GET', '/kagi.apk');
    check(apk.status === 503, '上限を超えたら APK の配布も止める', `status=${apk.status}`);
    const recs = await api('GET', '/api/records', { token });
    check(recs.status === 200, 'メモ・予定は上限後も使える', `status=${recs.status}`);

    await new Promise((r) => setTimeout(r, 400));
    const meta = JSON.parse(fs.readFileSync(path.join(srv.dataDir, 'meta.json'), 'utf8'));
    const month = new Date().toISOString().slice(0, 7);
    check(meta.traffic && meta.traffic.month === month && meta.traffic.bytes >= 2 * MB, '今月の転送量が保存される', JSON.stringify(meta.traffic));
    check(meta.traffic && meta.traffic.warned === true, '知らせる値を超えたら知らせた印が付く', JSON.stringify(meta.traffic));
    const outbox = path.join(srv.dataDir, 'outbox');
    const mails = fs.existsSync(outbox) ? fs.readdirSync(outbox).map((f) => fs.readFileSync(path.join(outbox, f), 'utf8')) : [];
    const trafficMails = mails.filter((m) => m.includes('今月の転送量が') && m.includes('を超えました'));
    const storageMails = mails.filter((m) => m.includes('保存容量が') && m.includes('を超えました'));
    check(trafficMails.length === 1, '転送量が知らせる値を超えたら管理者にメールが 1 通届く', `${trafficMails.length} 通`);
    check(storageMails.length === 1, '保存容量が知らせる値を超えたら管理者にメールが 1 通届く（転送量とは別）', `${storageMails.length} 通`);
    check(!trafficMails.some((m) => m.includes('保存容量')) && !storageMails.some((m) => m.includes('転送量:')), '容量と転送量は別々のメールになる');
    const del = await api('DELETE', `/api/videos/${id}`, { token });
    const again = await api('POST', '/api/videos/init', { token, body: { chunkSize: MB, totalSize: MB, nonce: 'AAAAAAAAAAA=' } });
    check(del.status === 200 && again.status === 201, '動画を消して容量が下がったあと、また送れる', `${del.status} ${again.status}`);
    await new Promise((r) => setTimeout(r, 300));
    const storageMails2 = (fs.existsSync(outbox) ? fs.readdirSync(outbox) : []).map((f) => fs.readFileSync(path.join(outbox, f), 'utf8')).filter((m) => m.includes('保存容量が') && m.includes('を超えました'));
    check(storageMails2.length === 2, '下回ったあとにまた超えたら、もう 1 通届く（その都度）', `${storageMails2.length} 通`);
    check(storageMails.every((m) => /保存容量: \d+\.\d{2}GB \/ \d+GB/.test(m)), '容量のメールに「現在GB / 上限GB」が入る', storageMails[0]);
  } finally {
    srv.stop();
  }

  await changeLimitsCheck();

  console.log('\n\x1b[1m毎日の使用状況メール\x1b[0m');
  const jst = new Date(Date.now() + 9 * 60 * 60 * 1000);
  const hhmm = `${jst.getUTCHours()}:${String(jst.getUTCMinutes()).padStart(2, '0')}`;
  const date = jst.toISOString().slice(0, 10);
  const rep = await startTestServer({
    requireEmailVerification: false,
    maxTotalBytes: 100 * 1024 ** 3,
    monthlyTrafficBytes: 5 * 1024 ** 4,
    dailyReportTime: hhmm,
  });
  try {
    const outbox = path.join(rep.dataDir, 'outbox');
    const reports = () => (fs.existsSync(outbox) ? fs.readdirSync(outbox) : [])
      .map((f) => fs.readFileSync(path.join(outbox, f), 'utf8'))
      .filter((m) => m.includes('本日の使用状況'));
    for (let i = 0; i < 50 && !reports().length; i++) await new Promise((r) => setTimeout(r, 200));
    const mails = reports();
    check(mails.length === 1, `指定の時刻（${hhmm}）に管理者へ 1 通送る`, `${mails.length} 通`);
    const m = mails[0] || '';
    check(m.includes(`本日の使用状況（${date}）`), '件名に日付が入る', m.slice(0, 200));
    check(/保存容量: \d+\.\d{2}GB \/ 100GB/.test(m), '保存容量が「現在GB / 上限GB」で入る', m);
    check(/今月の転送量: \d+\.\d{3}TB \/ 5TB/.test(m), '転送量が「現在TB / 上限TB」で入る', m);
    await new Promise((r) => setTimeout(r, 400));
    const meta = JSON.parse(fs.readFileSync(path.join(rep.dataDir, 'meta.json'), 'utf8'));
    check(meta.dailyReport && meta.dailyReport.date === date, '送った日を記録して同じ日に二度送らない', JSON.stringify(meta.dailyReport));
  } finally {
    rep.stop();
  }
  console.log(`\n${failed ? '\x1b[31m' : '\x1b[32m'}${passed} 件 OK / ${failed} 件 NG\x1b[0m`);
  process.exitCode = failed ? 1 : 0;
}

// 管理画面から上限を変えると、再起動なしでその場から効く
async function changeLimitsCheck() {
  console.log('\n\x1b[1m管理画面から上限を変える\x1b[0m');
  const GIB = 1024 ** 3;
  const TIB = 1024 ** 4;
  const srv = await startTestServer({
    requireEmailVerification: false,
    maxTotalBytes: 100 * GIB,
    storageWarnBytes: 95 * GIB,
    monthlyTrafficBytes: 5 * TIB,
    trafficWarnBytes: 4.5 * TIB,
  });
  const configFile = path.join(path.dirname(srv.dataDir), 'config.json');
  const outbox = path.join(srv.dataDir, 'outbox');
  const mails = (word) => (fs.existsSync(outbox) ? fs.readdirSync(outbox) : [])
    .map((f) => fs.readFileSync(path.join(outbox, f), 'utf8')).filter((m) => m.includes(word));
  const api = async (method, p, { body, token, headers } = {}) => {
    const h = Object.assign({}, headers);
    if (token) h.authorization = `Bearer ${token}`;
    let payload = body;
    if (body && !Buffer.isBuffer(body)) { h['content-type'] = 'application/json'; payload = JSON.stringify(body); }
    const res = await fetch(srv.base + p, { method, headers: h, body: payload });
    const buf = Buffer.from(await res.arrayBuffer());
    let json = null;
    try { json = JSON.parse(buf.toString('utf8')); } catch {}
    return { status: res.status, json, buf };
  };
  try {
    const adminToken = JSON.parse(fs.readFileSync(configFile, 'utf8')).adminToken;
    const adminPw = 'Kagi-Limits-Pass-2026!';
    const setup = await api('POST', '/api/admin/setup', { body: { token: adminToken, password: adminPw } });
    const admin = { authorization: `Admin ${setup.json && setup.json.session}` };
    check(setup.status === 200, '管理者でログインできる', JSON.stringify(setup.json));
    const set = (v, password = adminPw) => api('POST', '/api/admin/limits', {
      headers: admin, body: Object.assign({ maxTotalGB: 100, storageWarnGB: 95, monthlyTrafficTB: 5, trafficWarnTB: 4.5, password }, v),
    });

    const ov = await api('GET', '/api/admin/overview', { headers: admin });
    check(ov.json && ov.json.limits && ov.json.limits.maxTotalBytes === 100 * GIB && ov.json.limits.trafficWarnBytes === 4.5 * TIB,
      '管理画面に今の上限が出る', JSON.stringify(ov.json && ov.json.limits));
    const noAuth = await api('POST', '/api/admin/limits', { body: { maxTotalGB: 1, storageWarnGB: 0, monthlyTrafficTB: 0, trafficWarnTB: 0 } });
    check(noAuth.status === 401, 'ログインしていないと変えられない', `status=${noAuth.status}`);
    const noPw = await set({ maxTotalGB: 1 }, '');
    check(noPw.status === 400 && noPw.json.error === 'current_password_required', 'パスワードが無いと変えられない', JSON.stringify(noPw.json));
    const badPw = await set({ maxTotalGB: 1 }, 'wrong-password-123');
    check(badPw.status === 403, 'パスワードが違うと変えられない', `status=${badPw.status}`);
    const warnOver = await set({ maxTotalGB: 10, storageWarnGB: 20 });
    check(warnOver.status === 400, '知らせる値が上限より大きいと断る', JSON.stringify(warnOver.json));
    const neg = await set({ monthlyTrafficTB: -1 });
    check(neg.status === 400, 'マイナスは断る', JSON.stringify(neg.json));
    const blank = await set({ maxTotalGB: '' });
    check(blank.status === 400, '空欄は断る（上限なしは 0）', JSON.stringify(blank.json));
    const overDisk = await set({ maxTotalGB: 999999, storageWarnGB: 0 });
    check(overDisk.status === 400 && overDisk.json.error === 'over_disk', 'ディスクに入りきらない上限は断る', JSON.stringify(overDisk.json));
    const unchanged = JSON.parse(fs.readFileSync(configFile, 'utf8'));
    check(unchanged.maxTotalBytes === 100 * GIB, '断ったときは config.json を変えない', String(unchanged.maxTotalBytes));

    const email = `limits2${Date.now()}@example.com`;
    const authKey = crypto.randomBytes(32).toString('base64');
    await api('POST', '/api/auth/register', { body: { email, authKey, wrappedDek: sealed() } });
    const token = (await api('POST', '/api/auth/login', { body: { email, authKey } })).json.token;
    const upload = async () => {
      const init = await api('POST', '/api/videos/init', { token, body: { chunkSize: MB, totalSize: MB, nonce: 'AAAAAAAAAAA=' } });
      if (init.status !== 201) return init;
      const vid = init.json.videoId;
      await api('PUT', `/api/videos/${vid}/chunk`, { token, body: crypto.randomBytes(MB + 16), headers: { 'x-chunk-index': '0', 'content-type': 'application/octet-stream' } });
      const fin = await api('POST', `/api/videos/${vid}/finish`, { token, body: { meta: sealed(), wrappedKey: sealed() } });
      return Object.assign(fin, { videoId: vid });
    };
    const first = await upload();
    check(first.status === 200, '100GB のうちは動画を追加できる', `status=${first.status}`);

    // 1.5MB にすると、1MB の動画がもう 1 本は入らない
    const small = await set({ maxTotalGB: 1.5 * MB / GIB, storageWarnGB: 0.5 * MB / GIB });
    check(small.status === 200, '上限を小さくできる', JSON.stringify(small.json));
    const saved = JSON.parse(fs.readFileSync(configFile, 'utf8'));
    check(saved.maxTotalBytes === Math.round(1.5 * MB) && saved.adminToken === adminToken,
      'config.json に保存され、ほかの設定は消えない', JSON.stringify({ max: saved.maxTotalBytes }));
    const refused = await upload();
    check(refused.status === 507 && refused.json.error === 'server_full', '再起動なしで、上限を超える動画の追加を止める', `${refused.status} ${JSON.stringify(refused.json)}`);
    await new Promise((r) => setTimeout(r, 300));
    check(mails('保存容量が').length === 1, '知らせる値を今の使用量より下げたら、その場で管理者にメール', `${mails('保存容量が').length} 通`);
    const notes = await api('GET', '/api/records', { token });
    check(notes.status === 200, '容量の上限でもメモ・予定は使える', `status=${notes.status}`);

    const raised = await set({ maxTotalGB: 100, storageWarnGB: 95 });
    check(raised.status === 200, '上限を戻せる', JSON.stringify(raised.json));
    const second = await upload();
    check(second.status === 200, '上限を上げると、また動画を追加できる', `status=${second.status}`);

    // 転送量: 今月の量より低い上限にすると再生を止め、0（上限なし）で戻る
    const play = () => api('GET', `/api/videos/${first.videoId}/data`, { token });
    check((await play()).status === 200, '転送量の上限前は再生できる');
    await new Promise((r) => setTimeout(r, 300));
    const tight = await set({ monthlyTrafficTB: 1 * MB / TIB, trafficWarnTB: 0.5 * MB / TIB });
    check(tight.status === 200, '転送量の上限を小さくできる', JSON.stringify(tight.json));
    await new Promise((r) => setTimeout(r, 300));
    check(mails('今月の転送量が').length === 1, '転送量の知らせる値を下げたら、その場で管理者にメール', `${mails('今月の転送量が').length} 通`);
    const stopped = await play();
    check(stopped.status === 503 && stopped.json && stopped.json.error === 'traffic_limit', '再起動なしで、動画の再生を止める', `status=${stopped.status}`);
    const free = await set({ monthlyTrafficTB: 0, trafficWarnTB: 0 });
    check(free.status === 200 && free.json.limits.monthlyTrafficBytes === 0, '0 で上限なしにできる', JSON.stringify(free.json));
    check((await play()).status === 200, '上限なしにすると、また再生できる');
    await set({ monthlyTrafficTB: 5, trafficWarnTB: 4.5 });
    await new Promise((r) => setTimeout(r, 300));
    const meta = JSON.parse(fs.readFileSync(path.join(srv.dataDir, 'meta.json'), 'utf8'));
    check(meta.traffic && meta.traffic.warned === false, '知らせる値を上げて下回ったら、また知らせられる状態に戻る', JSON.stringify(meta.traffic));
  } finally {
    srv.stop();
  }
}

main().catch((err) => { console.error(err); process.exitCode = 1; });
