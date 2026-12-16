'use strict';

const fs = require('node:fs');
const path = require('node:path');
const U = require('../lib/util');
const A = require('../lib/auth');
const pow = require('../lib/pow');

// アカウント削除は、登録したメールアドレスに届くリンクを本人が開いて決める。
// 管理者は申請の中身も、誰が申請したかも見ない（本人確認の画像も受け取らない）。
// リンクの控えはメモリにだけ置き、ディスクには何も残さない（再起動するとリンクは無効になる）
const LINK_TTL_MS = 60 * 60 * 1000;
// 削除の申請は、作業量の証明と、サーバー全体の 1 時間あたりの上限でしぼる（接続元は覚えない）
const PER_HOUR_TOTAL = 60;
const EMAIL_COOLDOWN_MS = 10 * 60 * 1000;
const MAX_LINKS = 1000;

function adminAddress(config) {
  const mail = config.mail || {};
  return mail.adminTo || (mail.smtp && mail.smtp.user) || 'admin@kagi.local';
}

function deleteMail(baseUrl, email, token) {
  const link = `${baseUrl}/delete-account?token=${encodeURIComponent(token)}`;
  return {
    to: email,
    subject: '【Kagi】アカウント削除の確認',
    text: [
      'Kagi のアカウント削除の申請を受け付けました。',
      '',
      '削除してよければ、以下のリンクを開き、表示されたページの「削除する」を押してください。',
      'メモ・予定・動画・共有リンクはすべて消え、元に戻せません。',
      '',
      link,
      '',
      'このリンクは 1 時間で失効します。',
      '心当たりがない場合は、このメールを破棄してください（何も起きません）。',
    ].join('\n'),
  };
}

// 前の版の「本人確認の画像つき申請」が残っていたら消す（画像と、申請者を指す印）
function forgetOldRequests(store, dataDir) {
  const dir = path.join(dataDir, 'support');
  try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
  // 消すだけだと support.json が前の中身のまま残るので、空にして書き直させる
  if (store.data.supportRequests && Object.keys(store.data.supportRequests).length) {
    store.data.supportRequests = {};
    store.touch();
  }
}

function register(app) {
  const { store, dataDir, mailer } = app;
  forgetOldRequests(store, dataDir);

  const links = new Map(); // sha256(token) → { userId, until }
  let recentTimes = [];
  const byEmail = new Map(); // メールアドレスの印 → 送った時刻（メモリだけ）

  function sweep() {
    const now = Date.now();
    for (const [k, l] of links) if (l.until < now) links.delete(k);
    for (const [k, t] of byEmail) if (now - t > EMAIL_COOLDOWN_MS) byEmail.delete(k);
    recentTimes = recentTimes.filter((t) => now - t < 60 * 60 * 1000);
  }
  const timer = setInterval(sweep, 10 * 60 * 1000);
  if (timer.unref) timer.unref();

  function findLink(token) {
    if (typeof token !== 'string' || token.length < 32 || token.length > 128) return null;
    const key = U.sha256hex(token);
    const l = links.get(key);
    if (!l || l.until < Date.now()) { links.delete(key); return null; }
    if (!store.data.users[l.userId]) { links.delete(key); return null; }
    return { key, ...l };
  }

  app.post('/api/support/delete-request', async (req, res) => {
    sweep();
    const now = Date.now();
    pow.require(req, 'support', Number(app.config.powBits) || 0);
    if (recentTimes.length >= PER_HOUR_TOTAL) {
      U.fail(429, 'too_many_requests', '申請が続いています。しばらくしてからもう一度お試しください。');
    }
    const body = await U.readJson(req, 4096);
    const email = U.normEmail(body.email);
    if (!U.isEmail(email)) U.fail(400, 'bad_email', 'メールアドレスを正しく入力してください');
    recentTimes.push(now);

    // 登録があってもなくても同じ返事にする（申請からは、登録の有無が分からない）
    const generic = { ok: true, message: '登録があれば、確認のメールを送りました。メールのリンクから削除してください。' };
    const mark = A.emailKey(email);
    if (byEmail.has(mark)) return U.json(res, 200, generic);
    const user = A.findUserByEmail(store, email);
    if (!user) return U.json(res, 200, generic);
    byEmail.set(mark, now);

    if (links.size >= MAX_LINKS) sweep();
    for (const [k, l] of links) if (l.userId === user.id) links.delete(k);
    const token = U.randomToken(32);
    links.set(U.sha256hex(token), { userId: user.id, until: now + LINK_TTL_MS });
    const result = await mailer.send(deleteMail(app.baseUrl(req), email, token));
    U.json(res, 200, Object.assign({}, generic, {
      devDeleteLink: result.mode === 'dev' ? result.link : undefined,
    }));
  });

  const page = (req, res, status, vars) => {
    app.sendHtml(req, res, status, app.renderTemplate('delete-account.html', Object.assign({
      STATE: 'error', ICON: '!', FORM: 'hidden', TOKEN: '',
    }, vars)), { 'cache-control': 'no-store' });
  };
  const invalid = (req, res) => page(req, res, 400, {
    TITLE: 'リンクが無効です',
    MESSAGE: 'リンクが正しくないか、期限（1 時間）が切れたか、すでに使われています。アプリの「アカウント削除申請」からやり直してください。',
  });

  // メールのリンクを開いただけでは消さない（メールの安全確認がリンクを先読みすることがあるため）。
  // ページの「削除する」を押したときだけ消す
  app.get('/delete-account', async (req, res, ctx) => {
    const link = findLink(ctx.query.get('token') || '');
    if (!link) return invalid(req, res);
    page(req, res, 200, {
      STATE: 'warn',
      ICON: '!',
      TITLE: 'アカウントを削除しますか？',
      MESSAGE: 'メモ・予定・動画・共有リンクがすべて消え、元に戻せません。削除したあとは、同じメールアドレスで登録し直せます。',
      FORM: '',
      TOKEN: U.escapeHtml(ctx.query.get('token') || ''),
    });
  });

  app.post('/delete-account', async (req, res) => {
    const raw = (await U.readBody(req, 4096)).toString('utf8');
    const token = new URLSearchParams(raw).get('token') || '';
    const link = findLink(token);
    if (!link) return invalid(req, res);
    links.delete(link.key);
    app.purgeUser(link.userId);
    page(req, res, 200, {
      STATE: 'ok',
      ICON: '✓',
      TITLE: 'アカウントを削除しました',
      MESSAGE: 'データはすべて消えました。また使うときは、アプリから登録し直してください。',
    });
  });
}

module.exports = { register, adminAddress };
