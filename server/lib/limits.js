'use strict';

const fs = require('node:fs');
const U = require('./util');


// シークレットチャットの中継が預かっている暗号文（相手が受け取るまでのメッセージ・画像の欠片と、招待）の大きさ
function relayBytes(store) {
  const r = store.data.relay;
  if (!r) return 0;
  const b64 = (x) => (x && typeof x.ct === 'string' ? Math.floor(x.ct.length * 3 / 4) : 0);
  let n = 0;
  for (const box of Object.values(r.boxes || {})) for (const m of box.msgs || []) n += b64(m);
  for (const inv of Object.values(r.invites || {})) n += b64(inv.offer) + b64(inv.reply);
  return n;
}

// 保存容量: 動画とシークレットチャットの合計（メモ・予定は小さいので数えない）
function storageUsed(store) {
  let total = relayBytes(store);
  for (const v of Object.values(store.data.videos)) total += v.encryptedSize || 0;
  return total;
}

function checkStorage(app, addBytes) {
  const limit = Number(app.config.maxTotalBytes) || 0;
  if (!limit) return;
  const used = storageUsed(app.store);
  if (used + addBytes > limit) {
    const gb = (n) => (n / 1024 / 1024 / 1024).toFixed(1);
    if (used >= limit) U.fail(507, 'server_full', `保存容量が上限（${gb(limit)}GB）に達したため、動画の保存を停止中です。`);
    U.fail(507, 'server_full', `この動画を保存すると上限（${gb(limit)}GB）を超えるため保存できません。残りは ${gb(Math.max(0, limit - used))}GB です。`);
  }
}

function monthKey(t) {
  return new Date(t).toISOString().slice(0, 7);
}

class TrafficMeter {
  constructor(app, onWarn) {
    this.app = app;
    this.onWarn = onWarn;
    this.pending = 0;
  }

  get limit() {
    return Number(this.app.config.monthlyTrafficBytes) || 0;
  }

  state() {
    const store = this.app.store;
    const month = monthKey(Date.now());
    let t = store.data.traffic;
    if (!t || typeof t !== 'object' || t.month !== month) {
      t = { month, bytes: 0, warned: false };
      store.data.traffic = t;
      store.touch();
    }
    return t;
  }

  add(n) {
    if (!n) return;
    this.pending += n;
  }

  commit() {
    if (!this.pending) return;
    const t = this.state();
    t.bytes += this.pending;
    this.pending = 0;
    this.app.store.touch();
    this.recheck();
  }

  // 知らせる値を変えたときにも呼ぶ。上げて下回ったら知らせた印を外し、下げて超えていたらその場で知らせる
  recheck() {
    const t = this.state();
    const warnAt = Number(this.app.config.trafficWarnBytes) || 0;
    if (t.warned && (!warnAt || t.bytes < warnAt)) {
      t.warned = false;
      this.app.store.touch();
    }
    if (warnAt && !t.warned && t.bytes >= warnAt) {
      t.warned = true;
      this.app.store.touch();
      if (this.onWarn) this.onWarn(t, this.limit, warnAt);
    }
  }

  blocked() {
    const limit = this.limit;
    return !!limit && this.state().bytes + this.pending >= limit;
  }

  requireOpen() {
    if (this.blocked()) {
      U.fail(503, 'traffic_limit', '今月の転送量の上限に達したため、動画の再生とダウンロードを止めています。来月 1 日（世界標準時）に自動で再開します。');
    }
  }

  meter(res) {
    const write = res.write;
    const end = res.end;
    const self = this;
    const size = (chunk, enc) => {
      if (chunk === undefined || chunk === null || typeof chunk === 'function') return 0;
      return typeof chunk === 'string' ? Buffer.byteLength(chunk, /** @type {BufferEncoding} */ (typeof enc === 'string' ? enc : 'utf8')) : chunk.length || 0;
    };
    res.write = function (chunk, enc, cb) { self.add(size(chunk, enc)); return write.call(this, chunk, enc, cb); };
    // 通信量の偽装で足した分（kagiPadBytes）は数えない
    res.end = function (chunk, enc, cb) {
      self.add(Math.max(0, size(chunk, enc) - (this.kagiPadBytes || 0)));
      return end.call(this, chunk, enc, cb);
    };
    res.once('close', () => self.commit());
  }

  summary() {
    const t = this.state();
    return { month: t.month, bytes: t.bytes + this.pending, limit: this.limit || null, blocked: this.blocked() };
  }
}

const GB = 1024 ** 3;
const TB = 1024 ** 4;

function ratio(used, limit) {
  return limit ? `（${((used / limit) * 100).toFixed(1)}%）` : '';
}

function dailyReport(app, date) {
  const used = storageUsed(app.store);
  const limit = Number(app.config.maxTotalBytes) || 0;
  const t = app.traffic.summary();
  const storageLine = `保存容量: ${(used / GB).toFixed(2)}GB / ${limit ? `${(limit / GB).toFixed(0)}GB` : '上限なし'}${ratio(used, limit)}`;
  const trafficLine = `今月の転送量: ${(t.bytes / TB).toFixed(3)}TB / ${t.limit ? `${(t.limit / TB).toFixed(0)}TB` : '上限なし'}${ratio(t.bytes, t.limit)}`;
  const users = Object.keys(app.store.data.users).length;
  const videos = Object.values(app.store.data.videos).filter((v) => v.status === 'ready').length;
  return {
    subject: `【Kagi】本日の使用状況（${date}）`,
    text: [
      `${date} 23:59 時点の Kagi の使用状況です。`,
      '',
      storageLine,
      trafficLine,
      '',
      `利用者 ${users} 人・動画 ${videos} 本`,
      t.blocked ? '※ 今月の転送量が上限に達したため、動画の再生と APK の配布を止めています。' : '',
      `転送量は毎月 1 日（世界標準時）に数え直します（集計中の月: ${t.month}）。`,
    ].filter((l, i, a) => l !== '' || a[i - 1] !== '').join('\n'),
  };
}

function trafficWarningMail(month, bytes, limit, warnAt) {
  const tb = (n) => (n / TB).toFixed(2);
  return {
    subject: `【Kagi】今月の転送量が ${tb(warnAt)}TB を超えました`,
    text: [
      `今月（${month}）の転送量: ${tb(bytes)}TB / ${limit ? `${tb(limit)}TB` : '上限なし'}`,
      '',
      '上限に達すると、その月の残りは動画の再生とアプリのダウンロードを止めます（メモ・予定は使えます）。',
      '翌月 1 日（世界標準時）に自動で再開します。',
    ].join('\n'),
  };
}

function storageWarningMail(used, limit, warnAt) {
  return {
    subject: `【Kagi】保存容量が ${(warnAt / GB).toFixed(0)}GB を超えました`,
    text: [
      `保存容量: ${(used / GB).toFixed(2)}GB / ${limit ? `${(limit / GB).toFixed(0)}GB` : '上限なし'}`,
      '',
      '上限に達すると、動画の保存を停止します（今ある動画の再生やメモ・予定は使えます）。',
      '不要な動画を消すか、上限を見直してください。容量が知らせる値を下回ると、次に超えたときにまた知らせます。',
    ].join('\n'),
  };
}

// 新規登録を自動で止める理由（無ければ null）。保存容量・転送量が上限の 90% を超えたか、
// ディスクの空きが 5GB を切ったとき。管理者には「止まっていること」と理由だけを見せる
const AUTO_CLOSE_RATIO = 0.9;
const MIN_DISK_FREE = 5 * 1024 ** 3;

function diskFree(dir) {
  try {
    const st = fs.statfsSync(dir);
    return Number(st.bavail) * Number(st.bsize);
  } catch {
    return null;
  }
}

function registrationBlock(app) {
  const free = diskFree(app.dataDir);
  const max = Number(app.config.maxTotalBytes) || 0;
  if (max && storageUsed(app.store) >= max * AUTO_CLOSE_RATIO) return '保存容量が上限の 90% を超えました';
  if (app.traffic) {
    const t = app.traffic.summary();
    if (t.blocked || (t.limit && t.bytes >= t.limit * AUTO_CLOSE_RATIO)) return '今月の転送量が上限の 90% を超えました';
  }
  if (free !== null && free < MIN_DISK_FREE) return 'ディスクの空きが 5GB を切りました';
  return null;
}

module.exports = { storageUsed, relayBytes, checkStorage, registrationBlock, diskFree, TrafficMeter, dailyReport, trafficWarningMail, storageWarningMail };
