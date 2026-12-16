'use strict';

// 5 分ごとに Kagi を外から見たのと同じ道（DuckDNS → Caddy → 証明書 → Kagi）で確かめ、
// つながらなくなったら管理者にメールする（直ったら「復旧」も知らせる）。証明書の期限が近いときも知らせる。
// 仮想マシンごと止まったときはここも動かないので、Oracle の監視（deploy/oracle/oci-alarm.js）が知らせる。
//   node tools/health-watch.js        （systemd の kagi-health.timer から呼ぶ）

const fs = require('node:fs');
const path = require('node:path');
const tls = require('node:tls');

const HOME = require('../lib/home');
const { Mailer } = require('../lib/mail');
const { adminAddress } = require('../routes/support');

const STATE_FILE = path.join(HOME.DATA_DIR, 'health-state.json');
const TIMEOUT_MS = 15000;
const FAILS_BEFORE_ALERT = 2; // 一時的なつまずきで知らせないよう、2 回続けて失敗したら知らせる
const CERT_WARN_DAYS = 14;
const CERT_REMIND_MS = 24 * 60 * 60 * 1000;

function readJson(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^﻿/, '')); } catch { return fallback; }
}

// 管理者の緊急停止・改ざんの見張りで、わざと止めているときの印（故障ではないので知らせない）
const LOCKED = 'locked';

async function check(url) {
  try {
    const res = await fetch(url, { signal: AbortSignal.timeout(TIMEOUT_MS), cache: 'no-store' });
    if (res.status === 503) {
      const body = await res.json().catch(() => null);
      if (body && body.error === 'locked') return LOCKED;
    }
    if (!res.ok) return `HTTP ${res.status}`;
    const body = await res.json().catch(() => null);
    return body && body.ok ? null : '応答の中身がおかしい';
  } catch (err) {
    return err && err.cause && err.cause.code ? err.cause.code : String(err && err.message ? err.message : err);
  }
}

function certDaysLeft(host) {
  return new Promise((resolve) => {
    const socket = tls.connect({ host, port: 443, servername: host, timeout: TIMEOUT_MS }, () => {
      const cert = socket.getPeerCertificate();
      socket.end();
      resolve(cert && cert.valid_to ? (new Date(cert.valid_to).getTime() - Date.now()) / 86400000 : null);
    });
    socket.on('error', () => resolve(null));
    socket.on('timeout', () => { socket.destroy(); resolve(null); });
  });
}

(async () => {
  // 送信用のメールアカウントなどは暗号化されている（鍵は systemd が渡す: LoadCredential）
  const config = require('../lib/config-file').readConfigFile(process.env.KAGI_CONFIG || HOME.CONFIG_FILE);
  const base = String(config.publicBaseUrl || '').replace(/\/+$/, '');
  const port = Number(config.port) || 8787;
  if (!/^https:\/\//.test(base)) {
    console.log('[health] publicBaseUrl が https ではないので、外からの確認はしません');
    return;
  }
  const mailer = new Mailer(config.mail, path.join(HOME.DATA_DIR, 'outbox'));
  const to = adminAddress(config);
  const state = readJson(STATE_FILE, { fails: 0, down: false, certWarnedAt: 0 });
  const now = new Date().toLocaleString('ja-JP', { timeZone: 'Asia/Tokyo' });

  const publicProblem = await check(`${base}/api/health`);
  if (publicProblem === LOCKED) {
    // 緊急停止は管理者が自分でしたこと、改ざんの見張りは別にメールが届くので、ここでは知らせない。
    // 止める前に「つながらない」と知らせていた場合も、復旧の知らせはつながるようになってから出す
    console.log('[health] わざと止めている（緊急停止・改ざんの見張り）ので、知らせません');
    state.fails = 0;
    fs.writeFileSync(STATE_FILE, JSON.stringify(state));
    return;
  }
  const localProblem = publicProblem ? await check(`http://127.0.0.1:${port}/api/health`) : null;

  if (publicProblem) {
    state.fails += 1;
    console.log(`[health] つながりません（${state.fails} 回目）: ${publicProblem}`);
    if (!state.down && state.fails >= FAILS_BEFORE_ALERT) {
      state.down = true;
      state.downSince = Date.now();
      const where = localProblem
        ? 'Kagi のサーバー本体が応えていません（自動で再起動を試みています）。'
        : 'Kagi 本体は動いていますが、外からつながりません（入り口の Caddy・証明書・DuckDNS を確かめてください）。';
      await mailer.send({
        to,
        subject: '【Kagi】サイトにつながりません',
        text: [`${now} 時点で ${base} につながりません。`, '', where, `外から: ${publicProblem}`, `中から: ${localProblem || '正常'}`].join('\n'),
      }).catch((err) => console.error('[health] メールを送れませんでした:', err.message));
    }
  } else {
    if (state.down) {
      const minutes = Math.round((Date.now() - (state.downSince || Date.now())) / 60000);
      await mailer.send({
        to,
        subject: '【Kagi】サイトが復旧しました',
        text: `${now} に ${base} へつながるようになりました（止まっていたのは約 ${minutes} 分）。`,
      }).catch((err) => console.error('[health] メールを送れませんでした:', err.message));
    }
    state.fails = 0;
    state.down = false;
    delete state.downSince;

    const days = await certDaysLeft(new URL(base).hostname);
    if (days !== null && days < CERT_WARN_DAYS && Date.now() - (state.certWarnedAt || 0) > CERT_REMIND_MS) {
      state.certWarnedAt = Date.now();
      await mailer.send({
        to,
        subject: '【Kagi】証明書の期限が近づいています',
        text: `${base} の証明書は、あと約 ${Math.floor(days)} 日で切れます。Caddy が自動で更新するはずですが、更新できていません。DuckDNS と Caddy のログを確かめてください。`,
      }).catch((err) => console.error('[health] メールを送れませんでした:', err.message));
    }
  }
  fs.writeFileSync(STATE_FILE, JSON.stringify(state));
})().catch((err) => {
  console.error('[health] 確認が途中で止まりました:', err.message);
  process.exitCode = 1;
});
