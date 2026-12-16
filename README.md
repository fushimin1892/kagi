# Kagi

メモ・カレンダー・動画を扱うアプリです。利用方法と運用手順は [説明書](説明書.md) を参照してください。

公開先: https://videoplz.duckdns.org/

## 開発・運用の入り口

- 利用方法、サーバーの設定、更新手順: [説明書](説明書.md)
- アプリのソースとテスト: `flutter_app/`
- サーバーのソースと実行コマンド: `server/` と `server/package.json`
- `backups/` は過去の保存版です。現在の修正対象と区別してください。

## リポジトリの構成

- `flutter_app/` — Flutter アプリ
- `kagi-ios-new/` — iOS 向けの未署名 IPA
- `server/` — サーバー
- `backups/` — 過去のバックアップ
- `説明書.md` — 利用者・管理者向けの説明と更新記録
