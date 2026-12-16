'use strict';

const U = require('../lib/util');
const A = require('../lib/auth');
const { adminAddress } = require('./support');

const ROOT_WARNING_COOLDOWN_MS = 24 * 60 * 60 * 1000;
const inFlight = new Set();

function register(app) {
  app.post('/api/security/device-warning', async (req, res) => {
    const { user } = A.requireUser(app.store, req);
    const body = await U.readJson(req, 2048);
    if (body.event !== 'root_suspected') {
      U.fail(400, 'bad_security_event', 'セキュリティ警告の種類が不正です');
    }

    const now = Date.now();
    const lastSent = Number(user.rootWarningEmailAt) || 0;
    if (now - lastSent < ROOT_WARNING_COOLDOWN_MS) {
      return U.json(res, 200, {
        ok: true,
        notified: false,
        alreadyNotified: true,
        mailMode: app.config.mail?.mode || 'dev',
      });
    }
    if (inFlight.has(user.id)) {
      return U.json(res, 200, { ok: true, notified: false, alreadyNotified: true });
    }

    inFlight.add(user.id);
    try {
      const result = await app.mailer.send({
        to: adminAddress(app.config),
        subject: '【Kagi】端末の安全性に関する警告',
        text: [
          'Kagi の Android アプリが、root 化を疑う端末上の指標を検知しました。',
          '',
          `アカウント ID: ${user.id}`,
          '',
          '端末上の簡易検知による警告で、root 化を断定するものではありません。',
          'プライバシー保護のため、メールアドレス・接続元 IP・端末識別子・動画 ID・検知パスはメールに含めていません'
            + '（サーバーにもメールアドレスはありません）。',
        ].join('\n'),
      });

      if (result.mode === 'smtp' && !result.ok) {
        U.fail(503, 'security_mail_failed', '管理者へのメール通知に失敗しました');
      }

      // 連続起動による通知メールの連投を防ぐため、最終通知時刻だけをアカウントに保存する。
      user.rootWarningEmailAt = now;
      app.store.touch();
      return U.json(res, 200, {
        ok: true,
        notified: result.mode === 'smtp' && result.ok === true,
        queued: result.mode === 'dev',
        alreadyNotified: false,
        mailMode: result.mode,
      });
    } finally {
      inFlight.delete(user.id);
    }
  });
}

module.exports = { register, ROOT_WARNING_COOLDOWN_MS };
