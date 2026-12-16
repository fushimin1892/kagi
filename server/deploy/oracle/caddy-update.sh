#!/bin/sh
# Caddy を公式の配布（GitHub の Releases）から新しくする。kagi-caddy-update.timer から週に 1 回動く。
# 以前の取得元（Cloudsmith の apt）は有料化で使えなくなったため。
# - 新しい版が出ていなければ何もしない
# - 公式のチェックサム（SHA-512）で確かめてから置き換える
# - 今の設定（Caddyfile）が新しい版で通るか先に確かめる
# - 置き換えたあとサイトにつながらなければ、前の版に戻す
set -eu

case "$(uname -m)" in
  aarch64|arm64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=amd64 ;;
  *) echo "caddy-update: 対応していない CPU です"; exit 0 ;;
esac

latest=$(curl -fsSL --max-time 60 https://api.github.com/repos/caddyserver/caddy/releases/latest \
  | sed -n 's/.*"tag_name": *"v\([^"]*\)".*/\1/p' | head -1)
current=$(/usr/bin/caddy version 2>/dev/null | sed -n 's/^v\([^ ]*\).*/\1/p')
[ -n "$latest" ] || { echo "caddy-update: 最新の版を確かめられませんでした"; exit 0; }
[ "$latest" = "$current" ] && exit 0
case "$latest" in *-*) exit 0 ;; esac   # 試験版は入れない

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base="https://github.com/caddyserver/caddy/releases/download/v$latest"
file="caddy_${latest}_linux_${ARCH}.tar.gz"
curl -fsSL --max-time 300 -o "$tmp/$file" "$base/$file"
curl -fsSL --max-time 60 -o "$tmp/sums" "$base/caddy_${latest}_checksums.txt"
(cd "$tmp" && grep "  $file\$" sums | sha512sum -c - >/dev/null) || { echo "caddy-update: チェックサムが合いません"; exit 1; }
tar -xzf "$tmp/$file" -C "$tmp" caddy
"$tmp/caddy" validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 \
  || { echo "caddy-update: 新しい版で今の設定が通らないので、入れ替えません"; exit 1; }

site=$(node -e 'try{process.stdout.write(String(require("/var/lib/kagi/config.json").publicBaseUrl||""))}catch{}' 2>/dev/null || true)
healthy() {
  [ -z "$site" ] && return 0
  curl -fsS --max-time 20 -o /dev/null "${site%/}/api/health"
}

cp /usr/bin/caddy /usr/bin/caddy.prev
install -m 755 "$tmp/caddy" /usr/bin/caddy
systemctl restart caddy
sleep 5
if ! systemctl is-active --quiet caddy || ! healthy; then
  install -m 755 /usr/bin/caddy.prev /usr/bin/caddy
  systemctl restart caddy
  echo "caddy-update: v$latest ではつながらなかったので、v$current に戻しました"
  exit 1
fi
echo "caddy-update: v$current → v$latest"
