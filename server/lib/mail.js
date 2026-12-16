'use strict';

const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');
const tls = require('node:tls');
const crypto = require('node:crypto');
const { Imap, purgeSent, purgeInboxReplies } = require('./imap');

// Kagi が送ったメールの目印（Message-ID の @ より後ろ）。送信済みから Kagi のメールだけを選んで消すのに使う
const MSGID_DOMAIN = 'kagi';
const FORGET_DELAYS_MS = [8000, 60000, 300000];
const SWEEP_EVERY_MS = 6 * 60 * 60 * 1000;

function maskAddress(to) {
  const m = /^(.)[^@]*(@.*)$/.exec(String(to));
  return m ? `${m[1]}***${m[2]}` : '***';
}

class Mailer {
  constructor(config, outboxDir) {
    this.config = config || { mode: 'dev' };
    this.outboxDir = outboxDir;
    if (this.config.mode !== 'smtp') fs.mkdirSync(this.outboxDir, { recursive: true });
  }

  async send({ to, subject, text, attachments = [] }) {
    const from = this.config.from || 'Kagi <no-reply@kagi.local>';
    if (this.config.mode !== 'smtp') return this._sendDev({ from, to, subject, text, attachments });
    const messageId = `${crypto.randomBytes(12).toString('hex')}@${MSGID_DOMAIN}`;
    try {
      await this._sendSmtp({ from, to, subject, text, attachments, messageId });
      // 利用者あてのメールは、Gmail の「送信済み」に残さない（管理者のメールボックスに利用者の一覧をためない）
      if (!this._isSelf(to)) this._forgetSent(messageId);
      return { mode: 'smtp', ok: true };
    } catch (err) {
      console.error(`[mail] SMTP 送信に失敗しました (${err.message})。控えは残しません。`);
      return { mode: 'smtp', ok: false };
    }
  }

  _sendDev({ from, to, subject, text, attachments = [], error = '' }) {
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const safeTo = String(to).replace(/[^a-zA-Z0-9._@-]/g, '_');
    const file = path.join(this.outboxDir, `${stamp}_${safeTo}.txt`);
    const body = [
      `From: ${from}`,
      `To: ${to}`,
      `Subject: ${subject}`,
      `Date: ${new Date().toString()}`,
      error ? `X-Send-Error: ${error}` : null,
      '',
      text,
    ].filter((l) => l !== null).join('\n');
    fs.writeFileSync(file, body, 'utf8');
    for (const [i, a] of (attachments || []).entries()) {
      const safeName = String(a.filename || 'file').replace(/[^a-zA-Z0-9._-]/g, '_');
      fs.writeFileSync(file.replace(/\.txt$/, `_${i}_${safeName}`), a.content);
    }

    const link = (text.match(/https?:\/\/\S+/) || [])[0];
    console.log('\n' + '='.repeat(72));
    console.log(`[mail:dev] 宛先 ${maskAddress(to)} — ${subject}`);
    if (link) console.log(`[mail:dev] 確認リンク: ${link}`);
    console.log(`[mail:dev] 全文: ${file}`);
    console.log('='.repeat(72) + '\n');
    return { mode: 'dev', ok: true, file, link };
  }

  // 送信済みを消すための IMAP の接続先。Gmail は SMTP で送ったメールを自動で「送信済み」に保存する。
  // config.mail.imap に { host, port, secure } を書けば、それを使う。false なら消さない
  _imapConfig() {
    const cfg = this.config || {};
    const smtp = cfg.smtp || {};
    if (cfg.imap === false || !smtp.user || !smtp.pass) return null;
    if (cfg.imap && typeof cfg.imap === 'object') {
      return { host: cfg.imap.host, port: cfg.imap.port || 993, secure: cfg.imap.secure !== false, user: smtp.user, pass: smtp.pass };
    }
    if (/(^|\.)gmail\.com$/i.test(String(smtp.host || ''))) {
      return { host: 'imap.gmail.com', port: 993, secure: true, user: smtp.user, pass: smtp.pass };
    }
    return null;
  }

  // 自分（送り主のアカウント）あてか。自分あてのメールは受信トレイと送信済みが同じ 1 通なので消さない
  _isSelf(to) {
    const me = String((this.config.smtp || {}).user || '').toLowerCase();
    return !!me && String(to).trim().toLowerCase() === me;
  }

  // 送ったばかりの 1 通を、送信済みとゴミ箱から消す。Gmail に現れるまで少しかかるので、間をおいて何度か試す
  _forgetSent(messageId) {
    const imap = this._imapConfig();
    if (!imap) return;
    const criteria = `HEADER Message-ID ${Imap.quote(`<${messageId}>`)}`;
    let n = 0;
    const tryOnce = () => {
      const t = setTimeout(async () => {
        try {
          if (await purgeSent(imap, criteria)) return;
        } catch (err) {
          if (n >= FORGET_DELAYS_MS.length) console.error(`[mail] 送信済みからの削除に失敗 (${err.message})`);
        }
        if (n < FORGET_DELAYS_MS.length) tryOnce();
      }, FORGET_DELAYS_MS[n++]);
      if (t.unref) t.unref();
    };
    tryOnce();
  }

  // 取りこぼし（削除に失敗した・前の版で送った）も含め、Kagi が利用者へ送ったメールを送信済みからまとめて消す
  async sweepSent() {
    const imap = this._imapConfig();
    if (!imap) return 0;
    const me = String(imap.user).toLowerCase();
    const ours = new RegExp(`@${MSGID_DOMAIN}>\\s*$`, 'i');
    return purgeSent(imap, (m) => ours.test(m.messageId) && !String(m.to).toLowerCase().includes(me));
  }

  // 受信トレイに届いた、Kagi のメールへの返信と配信エラー（利用者のアドレスが入っている）を消す
  async sweepInbox() {
    const imap = this._imapConfig();
    if (!imap) return 0;
    return purgeInboxReplies(imap, { domain: MSGID_DOMAIN });
  }

  startSentSweeper() {
    if (this.config.mode !== 'smtp' || !this._imapConfig() || this.sweeper) return;
    const run = async () => {
      await this.sweepSent().catch((err) => console.error(`[mail] 送信済みの片付けに失敗 (${err.message})`));
      await this.sweepInbox().catch((err) => console.error(`[mail] 受信トレイの片付けに失敗 (${err.message})`));
    };
    const first = setTimeout(run, 60 * 1000);
    if (first.unref) first.unref();
    this.sweeper = setInterval(run, SWEEP_EVERY_MS);
    if (this.sweeper.unref) this.sweeper.unref();
  }

  _sendSmtp({ from, to, subject, text, attachments = [], messageId }) {
    const cfg = this.config.smtp || {};
    return new Promise((resolve, reject) => {
      const opts = { host: cfg.host, port: cfg.port, servername: cfg.host };
      const socket = cfg.secure === false ? net.connect(opts) : tls.connect(opts);
      socket.setEncoding('utf8');
      socket.setTimeout(20000);

      let buffer = '';
      let step = 0;
      const mailFrom = (from.match(/<([^>]+)>/) || [null, from])[1];
      const headers = [
        `From: ${from}`,
        `To: ${to}`,
        `Subject: =?UTF-8?B?${Buffer.from(subject, 'utf8').toString('base64')}?=`,
        'MIME-Version: 1.0',
        `Date: ${new Date().toUTCString()}`,
        `Message-ID: <${messageId || `${crypto.randomBytes(12).toString('hex')}@${MSGID_DOMAIN}`}>`,
      ];
      const wrap = (buf) => buf.toString('base64').replace(/(.{76})/g, '$1\r\n');
      let b64Body;
      if (attachments && attachments.length) {
        const boundary = `kagi-${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;
        headers.push(`Content-Type: multipart/mixed; boundary="${boundary}"`);
        const parts = [
          `--${boundary}`,
          'Content-Type: text/plain; charset=UTF-8',
          'Content-Transfer-Encoding: base64',
          '',
          wrap(Buffer.from(text, 'utf8')),
        ];
        for (const a of attachments) {
          const name = String(a.filename || 'file').replace(/[^a-zA-Z0-9._-]/g, '_');
          parts.push(
            `--${boundary}`,
            `Content-Type: ${a.contentType || 'application/octet-stream'}; name="${name}"`,
            'Content-Transfer-Encoding: base64',
            `Content-Disposition: attachment; filename="${name}"`,
            '',
            wrap(a.content),
          );
        }
        parts.push(`--${boundary}--`);
        b64Body = parts.join('\r\n');
      } else {
        headers.push('Content-Type: text/plain; charset=UTF-8', 'Content-Transfer-Encoding: base64');
        b64Body = wrap(Buffer.from(text, 'utf8'));
      }

      const script = [
        { expect: 220, cmd: `EHLO kagi.local` },
        { expect: 250, cmd: 'AUTH LOGIN' },
        { expect: 334, cmd: Buffer.from(cfg.user || '', 'utf8').toString('base64') },
        { expect: 334, cmd: Buffer.from(cfg.pass || '', 'utf8').toString('base64') },
        { expect: 235, cmd: `MAIL FROM:<${mailFrom}>` },
        { expect: 250, cmd: `RCPT TO:<${to}>` },
        { expect: 250, cmd: 'DATA' },
        { expect: 354, cmd: `${headers.join('\r\n')}\r\n\r\n${b64Body}\r\n.` },
        { expect: 250, cmd: 'QUIT' },
      ];

      const done = (err) => {
        socket.removeAllListeners();
        try { socket.destroy(); } catch {}
        err ? reject(err) : resolve();
      };

      socket.on('timeout', () => done(new Error('SMTP タイムアウト')));
      socket.on('error', done);
      socket.on('data', (chunk) => {
        buffer += chunk;
        const lines = buffer.split('\r\n').filter(Boolean);
        const last = lines[lines.length - 1];
        if (!last || !/^\d{3}[ -]/.test(last) || last[3] === '-') return;
        buffer = '';
        const code = Number(last.slice(0, 3));
        const stage = script[step];
        if (!stage) return done();
        if (code !== stage.expect) return done(new Error(`SMTP ${code}: ${last}`));
        step += 1;
        if (step >= script.length) return done();
        socket.write(script[step - 1].cmd + '\r\n');
        if (script[step - 1].cmd === 'QUIT') done();
      });
    });
  }
}

function verificationMail(baseUrl, email, token) {
  const link = `${baseUrl}/verify?token=${encodeURIComponent(token)}`;
  return {
    to: email,
    subject: '【Kagi】メールアドレスの確認',
    text: [
      'Kagi へのご登録ありがとうございます。',
      '',
      '以下のリンクを開いてメールアドレスを確認してください。',
      '',
      link,
      '',
      'このリンクは 24 時間で失効します。',
      '心当たりがない場合はこのメールを破棄してください。',
    ].join('\n'),
  };
}

// すでに登録のあるアドレスで新規登録されたときに、持ち主へ知らせる（画面の返事は新規と同じにする）
function alreadyRegisteredMail(email) {
  return {
    to: email,
    subject: '【Kagi】メールアドレスの確認',
    text: [
      'このメールアドレスで Kagi の新規登録がありましたが、すでに登録されています。',
      '',
      'ご自身の操作であれば、今のパスワードでログインしてください。',
      '心当たりがない場合はこのメールを破棄してください（何も変わっていません）。',
    ].join('\n'),
  };
}

module.exports = { Mailer, verificationMail, alreadyRegisteredMail };
