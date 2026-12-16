#!/usr/bin/env bash
# メールの送信元（Gmail アカウント）を入れ替える。実際に送れたときだけ設定を書き換える。
#   sudo kagi-mail-account <新しい Gmail アドレス>
set -euo pipefail
CONFIG="${KAGI_CONFIG:-/var/lib/kagi/config.json}"
[ "$(id -u)" = 0 ] || { echo 'sudo を付けて実行してください'; exit 1; }
ADDR="${1:-}"
[[ "$ADDR" =~ ^[^[:space:]@\<\>]+@[^[:space:]@\<\>]+\.[^[:space:]@\<\>]+$ ]] || { echo 'メールアドレスを指定してください'; exit 1; }

printf '%s のアプリパスワード（16 文字・画面には出ません）: ' "$ADDR"
IFS= read -rs PASS
echo
PASS="${PASS// /}"
if ! [[ "$PASS" =~ ^[a-zA-Z]{16}$ ]]; then
  echo 'アプリパスワードは英字 16 文字です。変えずに終わります'
  exit 1
fi

if ! KAGI_NEW_PASS="$PASS" node -e '
  const { readConfigFile, updateConfigFile } = require("/opt/kagi/server/lib/config-file");
  const { Mailer } = require("/opt/kagi/server/lib/mail");
  const [file, addr] = process.argv.slice(1);
  const change = (c) => {
    c.mail.from = `Kagi <${addr}>`;
    c.mail.smtp.user = addr;
    c.mail.smtp.pass = process.env.KAGI_NEW_PASS;
    delete c.mail.adminTo;
  };
  (async () => {
    const c = readConfigFile(file);
    change(c);
    if (c.mail.mode !== "smtp") throw new Error("SMTP モードではありません");
    const r = await new Mailer(c.mail, "/nonexistent").send({
      to: addr,
      subject: "【Kagi】送信元の変更テスト",
      text: "Kagi の送信元がこのアドレスに変わりました。このメールが届いていれば正常です。",
    });
    if (!r.ok) process.exit(2);
    updateConfigFile(file, change);
  })().catch((e) => { console.error(e.message); process.exit(1); });
' "$CONFIG" "$ADDR"; then
  echo '送信できなかったので、設定は変えていません'
  exit 1
fi
unset PASS
chown kagi:kagi "$CONFIG"
chmod 600 "$CONFIG"
if [ "$CONFIG" = /var/lib/kagi/config.json ]; then systemctl restart kagi; fi
echo "送信元を $ADDR に変えました。テストメールが届いているか確かめてください"
