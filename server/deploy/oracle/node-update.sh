#!/bin/sh
# Node.js を公式の配布（nodejs.org）から、同じ大きな版（24）の最新へ新しくする。kagi-node-update.timer から週に 1 回。
# - 新しい版が出ていなければ何もしない
# - 公式のチェックサム（SHA-256）で確かめてから置き換える
# - 置き換えたあとサーバーが動かなければ、前の版に戻す
set -eu

MAJOR=24
DIR=/opt/node
BASE="https://nodejs.org/dist/latest-v${MAJOR}.x"

case "$(uname -m)" in
  aarch64|arm64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=x64 ;;
  *) echo "node-update: 対応していない CPU です"; exit 0 ;;
esac

# install.sh が入れた形（/usr/local/bin/node → /opt/node/bin/node）でなければ触らない
[ "$(readlink -f /usr/local/bin/node)" = "$DIR/bin/node" ] || { echo "node-update: 入れ方が違うので何もしません"; exit 0; }

tmp=$(mktemp -d)
new=$(mktemp -d /opt/node.new.XXXXXX)
trap 'rm -rf "$tmp" "$new"' EXIT

curl -fsSL --max-time 60 -o "$tmp/sums" "$BASE/SHASUMS256.txt"
file=$(grep -oE "node-v[0-9.]+-linux-${ARCH}\.tar\.xz" "$tmp/sums" | head -n 1)
[ -n "$file" ] || { echo "node-update: 配布ファイルが見つかりません"; exit 1; }
latest=$(printf '%s' "$file" | sed -E 's/^node-v([0-9.]+)-.*/\1/')
current=$(/usr/local/bin/node -p 'process.versions.node')
[ "$latest" = "$current" ] && exit 0

curl -fsSL --max-time 600 -o "$tmp/$file" "$BASE/$file"
(cd "$tmp" && grep " ${file}\$" sums | sha256sum -c - >/dev/null) || { echo "node-update: チェックサムが合いません"; exit 1; }
tar -xJf "$tmp/$file" -C "$new" --strip-components=1
[ "$("$new/bin/node" -p 'process.versions.node')" = "$latest" ] || { echo "node-update: 新しい版を起動できません"; exit 1; }
chown -R root:root "$new"
chmod 755 "$new"

healthy() {
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    curl -fsS --max-time 5 -o /dev/null http://127.0.0.1:8787/api/health && return 0
    sleep 1
  done
  return 1
}

rm -rf "$DIR.prev"
mv "$DIR" "$DIR.prev"
mv "$new" "$DIR"
systemctl restart kagi
if ! healthy; then
  rm -rf "$DIR"
  mv "$DIR.prev" "$DIR"
  systemctl restart kagi
  echo "node-update: v$latest では動かなかったので、v$current に戻しました"
  exit 1
fi
rm -rf "$DIR.prev"
echo "node-update: v$current → v$latest"
