# Kagi サーバー

使い方・運用・変更の履歴は、ひとつ上のフォルダの `説明書.md` にまとめています（「3. サーバーの運用」「4. 更新記録」）。

## 片付け（2026-10-02）

- Oracle Cloud 上の資源は「kagi」の仮想マシン・そのディスク（120GB）・ネットワーク（kagi-vcn / kagi-public / kagi-igw）だけ。どれも使用中（`node deploy/oracle/oci-inventory.js` で一覧、読むだけ）。
- 空き待ちの記録（ログ・状態・結果）と、管理画面の「Oracle Cloud の空き待ち」欄は削除。空き待ちの道具（oci-launch.js・oci-launch-task.ps1・oci-launch.vbs・oci-capacity.js）は、仮想マシンを作り直すときのために残している。
- バックアップは取らない（2026-10-12 に決定）。プログラムだけの初期状態バックアップをパソコンに置く。

## 守りの仕組み（2026-10-14 時点）

- 保存ファイルと設定の秘密の項目は AES-256-GCM で暗号化（`lib/store.js`・`lib/config-file.js`）。鍵は仮想マシンの `/etc/kagi/store.key`（root だけ。systemd の LoadCredential で渡す）。**この鍵は消さない**。
- ログは残さない（`/var/log` はメモリの上・1 秒ごとに空にして消す: `deploy/oracle/kagi-scrub.sh`・`var-log.mount`）。
- IP アドレスは持たない。回数の制限はサーバー全体で数え（`lib/ratelimit.js`）、大量の悪用は作業量の証明で止める（`lib/pow.js`。攻撃時は自動で重くなる）。
- API の応答は大きさを段にそろえ、`/api/cover` で読み捨てのやり取りを受ける（月の転送量に数えない）。
- .onion の https 証明書は 1 年もの・月 1 回の点検で自動更新（`deploy/oracle/kagi-onion-cert.sh`）。
