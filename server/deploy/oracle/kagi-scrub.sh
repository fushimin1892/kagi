#!/bin/sh
# サーバーに記録を残さない。kagi-scrub.service が 1 秒ごとに動かす。/var/log はメモリの上（var-log.mount）。
# 記録を書く仕組みは install.sh でできるだけ止めてある（journald は Storage=none、SSH は LogLevel QUIET、
# sysstat・apport・Oracle の監視エージェントは停止、apt・dpkg の記録は /dev/null、ログインの記録は /dev/null）。
# それでも /var/log に書かれたものは、ここで中身を空にする（圧縮済み・古い世代のものは消す）
set -u

[ -d /var/log ] || exit 0

# 古い世代（.1 / .gz など）は消す
find /var/log -xdev -type f \( -name '*.gz' -o -name '*.xz' -o -name '*.[0-9]' -o -name '*.[0-9].log' -o -name '*.old' \) -delete 2>/dev/null

# 残りは中身を空にしてから、ファイルそのものも消す（「何かが動いた」という名前すら残さない）。
# 先に空にするのは、書き込み中のファイルを消しても、書いている側が持つ中身が残らないようにするため。
# フォルダ（プログラムが書き込む先として要る）と、ログインの記録の /dev/null へのリンクは残す
find /var/log -xdev -type f -size +0 -exec sh -c ': > "$1"' _ {} \; 2>/dev/null
find /var/log -xdev -type f -empty -delete 2>/dev/null

# 落ちたときの記録（アプリの異常終了の記録）も残さない
rm -rf /var/crash/* /var/lib/systemd/coredump/* 2>/dev/null

# カーネルのメッセージ（メモリの中だけにある起動の記録など）も空にする
dmesg -C 2>/dev/null
exit 0
