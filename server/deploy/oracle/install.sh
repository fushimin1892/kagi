#!/usr/bin/env bash
# Kagi サーバーを Oracle Cloud（Ubuntu）の仮想マシンに入れる・更新する。
#
#   sudo bash install.sh kagi-bundle.tar.gz          初回（プログラムとデータを入れる）/ 更新（プログラムだけ）
#   sudo bash install.sh kagi-bundle.tar.gz --replace-data
#                                                    すでにデータがあっても、束の中のデータで置き換える
#                                                    （置き換える前のデータは /var/lib/kagi-backup-日時 に残す）
#
# 束（tar.gz）はパソコンの deploy-to-cloud.ps1 が作る。中身:
#   server/            プログラム（node_modules は含まない。実行時の依存パッケージは無い）
#   home/config.json   設定（初回だけ）
#   home/data/         データ（初回だけ）
#   home/signing/app-sign.pub.json   署名の公開鍵（秘密鍵は決して入れない）
set -euo pipefail

BUNDLE="${1:-}"
REPLACE_DATA="${2:-}"
SERVER_DIR=/opt/kagi/server
KAGI_HOME=/var/lib/kagi
NODE_MAJOR=24
NODE_DIR=/opt/node

say() { printf '\n== %s\n' "$*"; }
die() { printf '\nエラー: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die 'sudo をつけて実行してください（例: sudo bash install.sh kagi-bundle.tar.gz）'
[ -n "$BUNDLE" ] && [ -f "$BUNDLE" ] || die '束のファイル（kagi-bundle.tar.gz）を指定してください'
[ -z "$REPLACE_DATA" ] || [ "$REPLACE_DATA" = '--replace-data' ] || die "知らない指定です: $REPLACE_DATA"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

say '束を展開しています'
tar -xzf "$BUNDLE" -C "$WORK"
[ -f "$WORK/server/index.js" ] || die '束の中に server/index.js がありません'
# 署名の秘密鍵がクラウドに来てはいけない（公開鍵だけを使う）
if find "$WORK" -name 'app-sign.key' -o -name '*.key' | grep -q .; then
  die '束の中に秘密鍵（*.key）が入っています。パソコン側の束の作り方を確認してください'
fi

say '必要なものを入れています（curl・tar など）'
export DEBIAN_FRONTEND=noninteractive
# 外部の取得元が 1 つ使えなくなっても（例: Caddy の取得元が 402 を返した）入れ替えは止めない。
# 必要なものがすでに入っていれば、取得し直さずに進む
apt-get update -qq || say '注意: パッケージ一覧の一部を取り直せませんでした（入っているものでそのまま続けます）'
if ! command -v curl >/dev/null 2>&1 || ! command -v xz >/dev/null 2>&1; then
  apt-get install -y -qq ca-certificates curl xz-utils tar >/dev/null
fi

node_ok() {
  command -v node >/dev/null 2>&1 || return 1
  local major
  major="$(node -p 'process.versions.node.split(".")[0]')"
  [ "$major" -ge 20 ]
}

if ! node_ok; then
  say "Node.js ${NODE_MAJOR} を入れています（nodejs.org の公式版。ハッシュを確かめてから入れる）"
  case "$(uname -m)" in
    aarch64|arm64) ARCH=arm64 ;;
    x86_64|amd64) ARCH=x64 ;;
    *) die "この CPU（$(uname -m)）には対応していません" ;;
  esac
  BASE="https://nodejs.org/dist/latest-v${NODE_MAJOR}.x"
  curl -fsSL "$BASE/SHASUMS256.txt" -o "$WORK/SHASUMS256.txt"
  FILE="$(grep -oE "node-v[0-9.]+-linux-${ARCH}\.tar\.xz" "$WORK/SHASUMS256.txt" | head -n1)"
  [ -n "$FILE" ] || die 'Node.js の配布ファイルが見つかりません'
  curl -fsSL "$BASE/$FILE" -o "$WORK/$FILE"
  (cd "$WORK" && grep " ${FILE}\$" SHASUMS256.txt | sha256sum -c -) || die 'Node.js のハッシュが一致しません'
  rm -rf "$NODE_DIR"
  mkdir -p "$NODE_DIR"
  tar -xJf "$WORK/$FILE" -C "$NODE_DIR" --strip-components=1
  ln -sf "$NODE_DIR/bin/node" /usr/local/bin/node
fi
say "Node.js $(node -v)"

if ! id kagi >/dev/null 2>&1; then
  say 'サーバー専用のユーザー（kagi）を作っています'
  useradd --system --home "$KAGI_HOME" --shell /usr/sbin/nologin kagi
fi

say 'プログラムを置いています'
mkdir -p /opt/kagi
rm -rf "$SERVER_DIR.new"
cp -a "$WORK/server" "$SERVER_DIR.new"
# パソコン用のファイルは使わない（kagi-home.txt は Windows の場所を指しているので消す）
rm -f "$SERVER_DIR.new/kagi-home.txt"
chown -R root:root "$SERVER_DIR.new"
chmod -R u=rwX,go=rX "$SERVER_DIR.new"
if [ -d "$SERVER_DIR" ]; then
  rm -rf "$SERVER_DIR.old"
  mv "$SERVER_DIR" "$SERVER_DIR.old"
fi
mv "$SERVER_DIR.new" "$SERVER_DIR"

if [ -d "$WORK/home" ]; then
  if [ -f "$KAGI_HOME/config.json" ] && [ "$REPLACE_DATA" != '--replace-data' ]; then
    say 'データはすでにあるので、そのままにします（置き換えるときは --replace-data）'
  else
    if [ -d "$KAGI_HOME" ] && [ -n "$(ls -A "$KAGI_HOME" 2>/dev/null)" ]; then
      BACKUP="/var/lib/kagi-backup-$(date +%Y%m%d-%H%M%S)"
      say "今のデータを $BACKUP に残します"
      systemctl stop kagi 2>/dev/null || true
      cp -a "$KAGI_HOME" "$BACKUP"
    fi
    say 'データと設定を置いています'
    mkdir -p "$KAGI_HOME"
    cp -a "$WORK/home/." "$KAGI_HOME/"
    # 仮想マシンでは Tailscale（Funnel）だけが外とつなぐ。サーバーは自分の中（localhost）でだけ待ち受ける
    node -e '
      const fs = require("fs");
      const f = process.argv[1];
      const c = JSON.parse(fs.readFileSync(f, "utf8").replace(/^﻿/, ""));
      c.host = "127.0.0.1";
      fs.writeFileSync(f, JSON.stringify(c, null, 2));
    ' "$KAGI_HOME/config.json"
  fi
fi
[ -f "$KAGI_HOME/config.json" ] || die 'データがまだありません（引っ越しは 2026-10-02 に済んでいます。仮想マシンを作り直したときは、空の config.json から始めてください）'
node -e '
  const fs = require("fs");
  const f = process.argv[1];
  const c = JSON.parse(fs.readFileSync(f, "utf8").replace(/^﻿/, ""));
  let changed = false;
  if (c.maxTotalBytes === undefined) { c.maxTotalBytes = 100 * 1024 ** 3; changed = true; }
  if (c.monthlyTrafficBytes === undefined) { c.monthlyTrafficBytes = 5 * 1024 ** 4; changed = true; }
  if (c.storageWarnBytes === undefined) { c.storageWarnBytes = 95 * 1024 ** 3; changed = true; }
  if (c.trafficWarnBytes === undefined) { c.trafficWarnBytes = 4.5 * 1024 ** 4; changed = true; }
  if (changed) fs.writeFileSync(f, JSON.stringify(c, null, 2));
' "$KAGI_HOME/config.json"
say "上限（未設定なら入れる最初の値）: 保存容量 100GB（95GB で知らせる）・月の転送量 5TB（4.5TB で知らせる）。変えるときは管理画面の「保存容量と転送量の上限」"
[ -f "$KAGI_HOME/signing/app-sign.pub.json" ] || die '署名の公開鍵（signing/app-sign.pub.json）がありません'
chown -R kagi:kagi "$KAGI_HOME"
# データは kagi だけが読み書きできるようにする（前の移行で緩い権限のファイルが入ったことがある）
chmod -R go-rwx "$KAGI_HOME"
chmod 700 "$KAGI_HOME"
chmod 600 "$KAGI_HOME/config.json"

# 保存ファイルを暗号化する鍵（AES-256）。root だけが読める場所に、初めの 1 回だけ作る。
# データの置き場所（$KAGI_HOME）には置かない。消すと保存データが読めなくなるので、決して消さない
install -d -m 700 -o root -g root /etc/kagi
if [ ! -s /etc/kagi/store.key ]; then
  say '保存ファイルを暗号化する鍵を作っています'
  ( umask 077; openssl rand -base64 32 > /etc/kagi/store.key )
fi
chown root:root /etc/kagi/store.key
chmod 400 /etc/kagi/store.key
# 以前の 1 ファイル形式の写しが残っていれば消す（暗号化されないまま残るため）
rm -f "$KAGI_HOME/data/db.json.migrated" 2>/dev/null || true

say '自動起動の設定（systemd）をしています'
install -m 644 "$SERVER_DIR/deploy/oracle/kagi.service" /etc/systemd/system/kagi.service
systemctl daemon-reload
systemctl enable kagi >/dev/null
systemctl restart kagi

# 毎日のバックアップはしない（2026-10-12 に決定。初期状態の控えはパソコンにだけ置く）。
# 前の版で入れたバックアップの仕組みと、たまったバックアップを片付ける
say '毎日のバックアップは使わないので、片付けています'
systemctl disable --now kagi-backup.timer >/dev/null 2>&1 || true
rm -f /etc/systemd/system/kagi-backup.service /etc/systemd/system/kagi-backup.timer /usr/local/sbin/kagi-backup
rm -rf /var/lib/kagi-backups
# メール送信のパスワードを、画面に出さずに入れ替える道具（sudo kagi-mail-pass）
install -m 755 "$SERVER_DIR/deploy/oracle/kagi-mail-pass.sh" /usr/local/sbin/kagi-mail-pass
# メールの送信元の Gmail アカウントごと入れ替える道具（sudo kagi-mail-account <アドレス>）
install -m 755 "$SERVER_DIR/deploy/oracle/kagi-mail-account.sh" /usr/local/sbin/kagi-mail-account
systemctl daemon-reload

say 'つながるかの見張り（5 分ごと・止まったら管理者にメール）を設定しています'
# サーバーの記録に IP アドレスを残さない。SSH は IP 抜きでは記録できないので接続の記録を止め、
# ほかの記録も 5 分ごとに空にする（記録は残さない）
say '記録を消す見張り（5 分ごと）を設定しています'
install -d -m 755 /usr/local/lib/kagi
install -m 755 "$SERVER_DIR/deploy/oracle/kagi-scrub.sh" /usr/local/lib/kagi/kagi-scrub.sh
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-scrub.service" /etc/systemd/system/kagi-scrub.service
# 以前の「1 時間ごと・1 分ごと」のタイマーは使わない（常駐して 1 秒ごとに空にする）
systemctl disable --now kagi-scrub.timer >/dev/null 2>&1 || true
rm -f /etc/systemd/system/kagi-scrub.timer
if [ -d /etc/ssh/sshd_config.d ]; then
  printf '# Kagi: SSH の接続の記録（IP アドレス入り）を残さない\nLogLevel QUIET\n' > /etc/ssh/sshd_config.d/90-kagi-nolog.conf
  if sshd -t 2>/dev/null; then
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
  else
    rm -f /etc/ssh/sshd_config.d/90-kagi-nolog.conf
    say '注意: SSH の設定を確かめられなかったので、記録の設定は変えていません'
  fi
fi
systemctl daemon-reload
systemctl enable kagi-scrub.service >/dev/null
systemctl restart kagi-scrub.service >/dev/null 2>&1 || true

# 記録はどんなものでも残さない（管理者の希望）。書く仕組みそのものを止め、残ったものは kagi-scrub が 5 分ごとに空にする
say '記録を残さない設定をしています'
# 記録の置き場所（/var/log）をメモリの上だけにする（ディスクには書かれない）。
# 中のフォルダ（apt・caddy など。無いと困るプログラムがある）は、起動のたびに作り直す
if [ "$(findmnt -n -o FSTYPE /var/log 2>/dev/null)" != tmpfs ]; then
  {
    echo '# Kagi: /var/log はメモリの上（var-log.mount）。中のフォルダを起動のたびに作る'
    find /var/log -mindepth 1 -maxdepth 2 -type d -printf 'd %p %m %u %g -\n'
    printf 'L+ /var/log/wtmp - - - - /dev/null\nL+ /var/log/btmp - - - - /dev/null\nL+ /var/log/lastlog - - - - /dev/null\n'
  } > /etc/tmpfiles.d/kagi-varlog.conf
  install -m 644 "$SERVER_DIR/deploy/oracle/var-log.mount" /etc/systemd/system/var-log.mount
  systemctl daemon-reload
  if systemctl enable --now var-log.mount >/dev/null 2>&1; then
    systemd-tmpfiles --create /etc/tmpfiles.d/kagi-varlog.conf >/dev/null 2>&1 || true
  else
    say '注意: /var/log をメモリの上にできませんでした（ディスクのまま、1 分ごとに空にします）'
  fi
fi
# ログインの記録（wtmp・btmp・lastlog。IP アドレスを書く作り）は、書いても消える場所へ
for f in /var/log/wtmp /var/log/btmp /var/log/lastlog; do
  ln -sfn /dev/null "$f"
done
# カーネルのメッセージは root だけが読めるように
printf 'kernel.dmesg_restrict=1\n' > /etc/sysctl.d/90-kagi-dmesg.conf
sysctl -q -p /etc/sysctl.d/90-kagi-dmesg.conf 2>/dev/null || true
# 動作の統計（sysstat）と、異常終了の報告（apport）は使わない。
# sysstat は本体を止めても、別のタイマー（sysstat-collect など）が記録を書き続けるので、それも止める
for s in sysstat apport sysstat-collect.timer sysstat-summary.timer sysstat-rotate.timer; do
  systemctl disable --now "$s" >/dev/null 2>&1 || true
done
[ -f /etc/default/sysstat ] && sed -i 's/^ENABLED=.*/ENABLED="false"/' /etc/default/sysstat
# SSH でログインしたときの案内（landscape）が /var/log に書くので、その案内は出さない
[ -f /etc/update-motd.d/50-landscape-sysinfo ] && chmod -x /etc/update-motd.d/50-landscape-sysinfo
rm -rf /var/log/sysstat /var/crash/* 2>/dev/null || true
# 異常終了したときのメモリの写しも作らない
printf 'kernel.core_pattern=|/bin/false\nfs.suid_dumpable=0\n' > /etc/sysctl.d/90-kagi-nocore.conf
sysctl -q -p /etc/sysctl.d/90-kagi-nocore.conf 2>/dev/null || true
# 更新の記録（apt・dpkg）
printf 'Dir::Log::Terminal "/dev/null";\nDir::Log::History "/dev/null";\n' > /etc/apt/apt.conf.d/90-kagi-nolog
printf 'log /dev/null\n' > /etc/dpkg/dpkg.cfg.d/90-kagi-nolog
# コマンドの履歴（管理者が SSH で入ったときのもの）
printf '# Kagi: コマンドの履歴を残さない\nunset HISTFILE\nexport HISTSIZE=0 HISTFILESIZE=0\n' > /etc/profile.d/90-kagi-nohistory.sh
rm -f /root/.bash_history /home/*/.bash_history /root/.lesshst /home/*/.lesshst 2>/dev/null || true
# Oracle の管理用エージェント（自分の記録を書き、監視の数値を Oracle に送る。Kagi には不要）
if command -v snap >/dev/null 2>&1 && snap list oracle-cloud-agent >/dev/null 2>&1; then
  snap stop --disable oracle-cloud-agent >/dev/null 2>&1 || true
fi
systemctl disable --now unified-monitoring-agent >/dev/null 2>&1 || true
rm -rf /var/log/oracle-cloud-agent /var/log/unified-monitoring-agent 2>/dev/null || true
# 古い設定の写し（以前のパスワードなどが残る）と作業の残り
rm -f "$KAGI_HOME"/config.json.bak-* /tmp/Caddyfile.new 2>/dev/null || true
# 今ある記録もすぐ空にする
sh /usr/local/lib/kagi/kagi-scrub.sh || true

# 使っていない入り口を閉じる: rpcbind（ポート 111。NFS 用で Kagi では使わない）
if systemctl list-unit-files rpcbind.service >/dev/null 2>&1; then
  say '使っていない入り口（rpcbind・ポート 111）を閉じています'
  systemctl disable --now rpcbind.socket rpcbind.service >/dev/null 2>&1 || true
  systemctl mask rpcbind.socket rpcbind.service >/dev/null 2>&1 || true
fi

# Caddy の更新は公式の配布（GitHub）から週に 1 回（以前の apt の取得元は有料化して使えない）。
# apt からは触らせない（止まった取得元を見に行かないよう、その設定も消す）
if command -v caddy >/dev/null 2>&1; then
  say 'Caddy の自動更新を設定しています'
  install -m 755 "$SERVER_DIR/deploy/oracle/caddy-update.sh" /usr/local/lib/kagi/caddy-update.sh
  install -m 644 "$SERVER_DIR/deploy/oracle/kagi-caddy-update.service" /etc/systemd/system/kagi-caddy-update.service
  install -m 644 "$SERVER_DIR/deploy/oracle/kagi-caddy-update.timer" /etc/systemd/system/kagi-caddy-update.timer
  rm -f /etc/apt/sources.list.d/caddy-stable.list
  apt-mark hold caddy >/dev/null 2>&1 || true
  systemctl daemon-reload
  systemctl enable --now kagi-caddy-update.timer >/dev/null
fi

# サーバーの記録（journal）は一切残さない（メモリにも置かない）。
# 文字の記録ファイル（syslog など）を書く rsyslog も止める。
# 代わりに、止まったときの原因は記録からは追えない（見張りのメールと、その場の状態で確かめる）
say '記録を残さない設定をしています'
install -d -m 755 /etc/systemd/journald.conf.d
printf '# Kagi: 記録は一切残さない\n[Journal]\nStorage=none\nForwardToSyslog=no\nForwardToKMsg=no\nForwardToConsole=no\nForwardToWall=no\n' \
  > /etc/systemd/journald.conf.d/90-kagi.conf
systemctl restart systemd-journald
if systemctl list-unit-files rsyslog.service >/dev/null 2>&1; then
  systemctl disable --now rsyslog >/dev/null 2>&1 || true
fi

# Tor の入り口（.onion）。通信会社や Oracle にも、誰がつないだか分からないようにする。
# Tor からの接続は Caddy の専用の口（127.0.0.1:8790）を通し、「中継された接続」として扱わせる
say 'Tor の入り口を用意しています'
if ! command -v tor >/dev/null 2>&1; then
  apt-get install -y -qq tor >/dev/null || say '注意: Tor を入れられませんでした'
fi
if [ -f /etc/tor/torrc ]; then
  if ! grep -q 'HiddenServiceDir /var/lib/tor/kagi/' /etc/tor/torrc; then
    printf '\n# Kagi の入り口（.onion）\nHiddenServiceDir /var/lib/tor/kagi/\nHiddenServicePort 80 127.0.0.1:8790\n' >> /etc/tor/torrc
  fi
  systemctl enable tor >/dev/null 2>&1 || true
  systemctl restart tor || say '注意: Tor を起動できませんでした'
  # .onion の住所を Kagi に教える（Tor ブラウザで開いた人に、.onion で開き直せると自動で知らせる: Onion-Location）
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s /var/lib/tor/kagi/hostname ] && break; sleep 1; done
  if [ -s /var/lib/tor/kagi/hostname ]; then
    install -o kagi -g kagi -m 600 /var/lib/tor/kagi/hostname "$KAGI_HOME/onion-host.txt"
  fi
  # Android 版は .onion へ直接（Tor の出口を通らずに）つなぐ。アプリが中継に使う Tor の入り口は https しか通さないので、
  # .onion でも https を受ける。証明書は自分で作った 10 年もの（アプリにこの証明書だけを信用させる）
  ONION=$(cat /var/lib/tor/kagi/hostname 2>/dev/null || true)
  if [ -n "$ONION" ] && command -v caddy >/dev/null 2>&1; then
    CERTDIR=/etc/caddy/kagi-onion
    # 証明書は 397 日もの。鍵は変えずに、月に 1 回の点検で期限が近ければ作り直す（kagi-onion-cert.timer）
    install -m 755 "$SERVER_DIR/deploy/oracle/kagi-onion-cert.sh" /usr/local/lib/kagi/kagi-onion-cert.sh
    install -m 644 "$SERVER_DIR/deploy/oracle/kagi-onion-cert.service" /etc/systemd/system/kagi-onion-cert.service
    install -m 644 "$SERVER_DIR/deploy/oracle/kagi-onion-cert.timer" /etc/systemd/system/kagi-onion-cert.timer
    KAGI_HOME="$KAGI_HOME" sh /usr/local/lib/kagi/kagi-onion-cert.sh >/dev/null 2>&1 || say '注意: .onion 用の証明書を作れませんでした'
    systemctl daemon-reload
    systemctl enable --now kagi-onion-cert.timer >/dev/null
    printf 'https://%s:8791 {\n\tbind 127.0.0.1\n\ttls %s/cert.pem %s/key.pem\n\treverse_proxy 127.0.0.1:8787\n}\n' "$ONION" "$CERTDIR" "$CERTDIR" > /etc/caddy/kagi-onion.caddy
    if ! grep -q 'import /etc/caddy/kagi-onion.caddy' /etc/caddy/Caddyfile; then
      cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.before-onion
      printf '\n# Android 版が .onion へ https でつなぐ口（install.sh が作る）\nimport /etc/caddy/kagi-onion.caddy\n' >> /etc/caddy/Caddyfile
    fi
    if caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1; then
      systemctl reload caddy || true
    else
      say '注意: .onion の https を設定できませんでした（元に戻します）'
      [ -f /etc/caddy/Caddyfile.before-onion ] && cp /etc/caddy/Caddyfile.before-onion /etc/caddy/Caddyfile
    fi
    if ! grep -q 'HiddenServicePort 443 127.0.0.1:8791' /etc/tor/torrc; then
      sed -i 's#^HiddenServicePort 80 127.0.0.1:8790$#HiddenServicePort 80 127.0.0.1:8790\nHiddenServicePort 443 127.0.0.1:8791#' /etc/tor/torrc
      systemctl restart tor || true
    fi
    install -o kagi -g kagi -m 644 "$CERTDIR/cert.pem" "$KAGI_HOME/onion-cert.pem"
  fi
fi

install -m 644 "$SERVER_DIR/deploy/oracle/kagi-health.service" /etc/systemd/system/kagi-health.service
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-health.timer" /etc/systemd/system/kagi-health.timer
systemctl daemon-reload
systemctl enable --now kagi-health.timer >/dev/null

# 使っている部品（サーバーとアプリ）に守りの問題が見つかっていないか、月に 1 回確かめる（見つかったときだけメール）
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-deps.service" /etc/systemd/system/kagi-deps.service
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-deps.timer" /etc/systemd/system/kagi-deps.timer
systemctl daemon-reload
systemctl enable --now kagi-deps.timer >/dev/null

# Node.js は週に 1 回、公式の配布から同じ大きな版の最新へ（日本時間の日曜 4 時ごろ。動かなければ前の版に戻す）
say 'Node.js の自動更新を設定しています'
install -m 755 "$SERVER_DIR/deploy/oracle/node-update.sh" /usr/local/lib/kagi/node-update.sh
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-node-update.service" /etc/systemd/system/kagi-node-update.service
install -m 644 "$SERVER_DIR/deploy/oracle/kagi-node-update.timer" /etc/systemd/system/kagi-node-update.timer
systemctl daemon-reload
systemctl enable --now kagi-node-update.timer >/dev/null
sh /usr/local/lib/kagi/node-update.sh || say '注意: Node.js を新しくできませんでした（今の版のまま続けます）'

# OS の部品は、セキュリティ以外の修正も毎日自動で入れる。再起動が要るものは日本時間の 4 時半に再起動する
say 'OS の自動更新を設定しています'
cat > /etc/apt/apt.conf.d/52-kagi-auto-upgrades <<'KAGI_APT'
// Kagi: 修正の版も自動で入れ、必要なら夜中に再起動する（時計は UTC。19:30 は日本時間の 4:30）
Unattended-Upgrade::Allowed-Origins { "${distro_id}:${distro_codename}-updates"; };
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-WithUsers "true";
Unattended-Upgrade::Automatic-Reboot-Time "19:30";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
KAGI_APT

say '起動を確かめています'
for _ in $(seq 1 20); do
  if curl -fsS http://127.0.0.1:8787/api/health >/dev/null 2>&1; then break; fi
  sleep 1
done
if curl -fsS http://127.0.0.1:8787/api/health >/dev/null 2>&1; then
  echo 'Kagi サーバーが動いています（http://127.0.0.1:8787）'
  rm -rf "$SERVER_DIR.old"
else
  journalctl -u kagi -n 40 --no-pager || true
  if [ -d "$SERVER_DIR.old" ]; then
    say '起動できなかったので、前のプログラムに戻します'
    rm -rf "$SERVER_DIR"
    mv "$SERVER_DIR.old" "$SERVER_DIR"
    systemctl restart kagi || true
  fi
  die 'Kagi サーバーが起動しませんでした（上のログを確認してください）'
fi

# Tailscale（前の入り口）は使わない。入っていれば止めて外す（つながる口を減らす）
if command -v tailscale >/dev/null 2>&1 || systemctl list-unit-files tailscaled.service >/dev/null 2>&1; then
  say 'Tailscale を外しています（使っていないため）'
  tailscale funnel reset >/dev/null 2>&1 || true
  tailscale logout >/dev/null 2>&1 || true
  systemctl disable --now tailscaled >/dev/null 2>&1 || true
  apt-get purge -y -qq tailscale tailscale-archive-keyring >/dev/null 2>&1 || true
  rm -f /etc/apt/sources.list.d/tailscale.list /usr/share/keyrings/tailscale-archive-keyring.gpg
  rm -rf /var/lib/tailscale
fi

say '入れ終わりました（公開中）。状態: sudo systemctl status kagi'
