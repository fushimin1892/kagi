# リリースビルドでコードを圧縮するときの除外設定。
# 消してはいけないものだけをここに書く。

# Flutter の埋め込み部分
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# 動画再生（ExoPlayer / Media3）は実行時に名前で解決する箇所がある
-keep class androidx.media3.** { *; }
-dontwarn androidx.media3.**

# 端末の鍵保管（Keystore まわり）
-keep class androidx.security.crypto.** { *; }
-dontwarn androidx.security.crypto.**

# Google Play の「分割配信」まわり。
# ストア経由でしか使われない仕組みで、このアプリは直接配布なので実行時に呼ばれない。
# ただし Flutter の埋め込みコードが参照しているため、無いと圧縮時に止まる。
-dontwarn com.google.android.play.core.**
-keep class io.flutter.embedding.engine.deferredcomponents.** { *; }
-keep class io.flutter.embedding.android.FlutterPlayStoreSplitApplication { *; }

# 圧縮時に出がちな無害な警告を黙らせる
-dontwarn javax.annotation.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**

# 組み込みの Tor（tor-android）。ネイティブ（JNI）から名前で探すので、縮小・名前の付け替えをしない
-keep class org.torproject.jni.** { *; }
-keep class net.freehaven.tor.control.** { *; }
-dontwarn org.torproject.jni.**
-dontwarn net.freehaven.tor.control.**
# Snowflake（IPtProxy、Go）。名前を変えると、ネイティブ側から呼べなくなる
-keep class IPtProxy.** { *; }
-keep class go.** { *; }
