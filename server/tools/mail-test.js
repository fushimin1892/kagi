'use strict';

const fs = require('node:fs');
const path = require('node:path');
const HOME = require('../lib/home');
const { Store } = require('../lib/store');
const { Mailer, verificationMail } = require('../lib/mail');
const { adminAddress } = require('../routes/support');
const L = require('../lib/limits');

const GB = 1024 ** 3;
const TB = 1024 ** 4;
// 削除申請メールの添付を試すための 1x1 の透明 PNG
const TEST_PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64');
const ORACLE = { maxTotalBytes: 100 * GB, monthlyTrafficBytes: 5 * TB, storageWarnBytes: 95 * GB, trafficWarnBytes: 4.5 * TB };

async function main() {
  const config = require('../lib/config-file').readConfigFile(HOME.CONFIG_FILE);
  const mail = config.mail || { mode: 'dev' };
  const to = adminAddress(config);
  if (!to) throw new Error('管理者のメールアドレスが設定されていません');
  const mailer = new Mailer(mail, path.join(HOME.DATA_DIR, 'outbox'));

  const data = Store.readAll(HOME.DATA_DIR) || { users: {}, videos: {} };
  const app = { store: { data, touch() {} }, config: Object.assign({}, config, ORACLE) };
  app.traffic = new L.TrafficMeter(app);
  const jst = new Date(Date.now() + 9 * 60 * 60 * 1000).toISOString().slice(0, 10);
  const month = new Date().toISOString().slice(0, 7);
  const note = '\n\n――――\nこれはテストメールです（上限は Oracle の 100GB / 5TB で表示しています）。実際の状態とは関係ありません。';

  const signup = verificationMail(String(config.publicBaseUrl || 'https://kagi.example.com').replace(/\/+$/, ''), to, 'test-token-not-valid');
  const mails = [
    ['新規登録の確認メール（リンクはテスト用で開いても無効）', signup],
    ['root 化の疑い（Android）', {
      subject: '【Kagi】端末の安全性に関する警告',
      text: [
        'Kagi の Android アプリが、root 化を疑う端末上の指標を検知しました。',
        '',
        `アカウント: ${to}`,
        `検知時刻: ${new Date().toLocaleString('ja-JP', { timeZone: 'Asia/Tokyo' })}`,
        '',
        '端末上の簡易検知による警告で、root 化を断定するものではありません。',
      ].join('\n'),
    }],
    ['毎日 23:59 の使用状況', L.dailyReport(app, jst)],
    ['保存容量 95GB 超え', L.storageWarningMail(95.3 * GB, ORACLE.maxTotalBytes, ORACLE.storageWarnBytes)],
    ['転送量 4.5TB 超え', L.trafficWarningMail(month, 4.51 * TB, ORACLE.monthlyTrafficBytes, ORACLE.trafficWarnBytes)],
    ['改ざんを検知して停止', {
      subject: '【Kagi】改ざんを検知したため、サービスを止めました',
      text: [
        'Kagi サーバーのファイルが、署名した内容と違っていました。',
        '利用者を守るため、アプリの配信とログインを止めています（管理画面だけ使えます）。',
        '',
        '違っていたもの:',
        '  - app/main.dart.js（テスト用の例）',
      ].join('\n'),
    }],
    ['アカウント削除の申請（画像添付）', {
      subject: '【Kagi】アカウント削除の申請',
      text: [
        '受付番号: test',
        '',
        '― 用件 ―',
        'テスト用の申請です。',
        '',
        '本人確認の画像を添付しています（テスト用の 1x1 PNG）。',
      ].join('\n'),
      attachments: [{ filename: 'kagi-request-test.png', contentType: 'image/png', content: TEST_PNG }],
    }],
  ];
  console.log(`送り方: ${mail.mode === 'smtp' ? `SMTP（${mail.smtp && mail.smtp.host}）` : '開発モード（outbox に保存）'}`);
  let failed = 0;
  for (const [label, m] of mails) {
    const r = await mailer.send({ to, subject: `[テスト] ${m.subject}`, text: m.text + note, attachments: m.attachments || [] });
    const ok = !r || r.ok !== false;
    if (!ok) failed++;
    console.log(`${ok ? '送信 OK' : '送信失敗'}: ${label}  件名「[テスト] ${m.subject}」`);
  }
  process.exitCode = failed ? 1 : 0;
}

main().catch((err) => { console.error(err.message); process.exitCode = 1; });
