#!/usr/bin/env bash
# メール送信（Gmail のアプリパスワード）を入れ替える。入力は画面に出さず、どこにも記録しない。
#   sudo kagi-mail-pass
set -euo pipefail
CONFIG=/var/lib/kagi/config.json
[ "$(id -u)" = 0 ] || { echo 'sudo を付けて実行してください'; exit 1; }

printf '新しいアプリパスワード（16 文字・空白はあってもなくても可）: '
IFS= read -rs PASS
echo
PASS="${PASS// /}"
if ! [[ "$PASS" =~ ^[a-zA-Z]{16}$ ]]; then
  echo 'アプリパスワードは英字 16 文字です。変えずに終わります'
  exit 1
fi

# 設定ファイルの秘密の項目は暗号化して置く（鍵は /etc/kagi/store.key。root で動かすので読める）
KAGI_NEW_PASS="$PASS" node -e '
  const { updateConfigFile } = require("/opt/kagi/server/lib/config-file");
  updateConfigFile(process.argv[1], (c) => {
    c.mail = c.mail || {};
    c.mail.smtp = c.mail.smtp || {};
    c.mail.smtp.pass = process.env.KAGI_NEW_PASS;
  });
' "$CONFIG"
unset PASS
chown kagi:kagi "$CONFIG"
chmod 600 "$CONFIG"
systemctl restart kagi
echo '入れ替えました。届くかどうかは、次の確認メールや管理者あての知らせで確かめてください'
