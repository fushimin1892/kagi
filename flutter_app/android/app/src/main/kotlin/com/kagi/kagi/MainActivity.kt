package com.kagi.kagi

import android.graphics.Bitmap
import android.net.Uri
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Build
import android.view.WindowManager
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.os.IBinder
import androidx.localbroadcastmanager.content.LocalBroadcastManager
import org.torproject.jni.TorService
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.UUID

class MainActivity : FlutterFragmentActivity() {
    private companion object {
        const val SECRET_CLIP_LABEL = "kagi-secret"
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val mediaWorker = Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // Prevent Android screenshots, screen recording, secure-display mirroring, and
        // the recent-apps preview from exposing decrypted content.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
        clearAbandonedSanitizedVideos()
    }

    // 送受信中の通知を出してよいか、最初の 1 回だけ聞く（断られても送受信は続く）
    private fun askNotificationOnce() {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED) return
        val prefs = getSharedPreferences("kagi.native", Context.MODE_PRIVATE)
        if (prefs.getBoolean("askedNotification", false)) return
        prefs.edit().putBoolean("askedNotification", true).apply()
        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 41)
    }

    // ---- 機密のコピー ----
    private val clipHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var clipClearAt = 0L

    private fun copySecret(text: String, seconds: Int) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        val clip = android.content.ClipData.newPlainText(SECRET_CLIP_LABEL, text)
        if (Build.VERSION.SDK_INT >= 33) {
            // 貼り付けの案内（画面下に出るプレビュー）に中身を出さない
            clip.description.extras = android.os.PersistableBundle().apply {
                putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        cm.setPrimaryClip(clip)
        clipClearAt = System.currentTimeMillis() + seconds * 1000L
        clipHandler.removeCallbacksAndMessages(null)
        clipHandler.postDelayed({ clearSecretClipIfDue() }, seconds * 1000L)
    }

    // まだ Kagi がコピーした機密が残っていれば消す（ほかのアプリで新しくコピーした物は消さない）。
    // 裏に回っている間は Android がクリップボードを読ませないので、戻ってきたときにもう一度試す
    private fun clearSecretClipIfDue() {
        if (clipClearAt == 0L || System.currentTimeMillis() < clipClearAt) return
        try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
            val desc = cm.primaryClipDescription ?: return
            if (desc.label == SECRET_CLIP_LABEL) {
                if (Build.VERSION.SDK_INT >= 28) cm.clearPrimaryClip()
                else cm.setPrimaryClip(android.content.ClipData.newPlainText("", ""))
            }
            clipClearAt = 0L
        } catch (_: Exception) {}
    }

    override fun onResume() {
        super.onResume()
        clearSecretClipIfDue()
    }

    // ---- 組み込みの Tor ----
    // アプリを開いている間、Tor を動かし、Flutter 側の通信をすべてその「HTTP CONNECT」の入り口に通す
    private var torService: TorService? = null
    private var torOn = false
    private var torBound = false
    private val torWaiters = mutableListOf<MethodChannel.Result>()
    private var torReceiver: BroadcastReceiver? = null
    private val torConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            torService = (binder as? TorService.LocalBinder)?.service
            flushTor()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            torService = null
            torOn = false
        }
    }

    private fun torPort(): Int {
        val service = torService ?: return ownTunnelPort
        val port = try { service.httpTunnelPort } catch (e: Exception) { 0 }
        return if (port > 0) port else ownTunnelPort
    }

    // tor-android は、起動の直後に Tor の制御口へつなぎ損ねることがある（作られた瞬間につなぎに行って断られる）。
    // そうなると「つながった」の知らせが来ないので、自分で制御口につないで確かめる
    private var ownControl: net.freehaven.tor.control.TorControlConnection? = null
    private var ownTunnelPort = 0

    private fun control(): net.freehaven.tor.control.TorControlConnection? {
        torService?.torControlConnection?.let { return it }
        ownControl?.let { return it }
        return try {
            val path = File(getDir("TorService", Context.MODE_PRIVATE), "data/ControlSocket").absolutePath
            val socket = android.net.LocalSocket()
            socket.connect(android.net.LocalSocketAddress(path, android.net.LocalSocketAddress.Namespace.FILESYSTEM))
            val c = net.freehaven.tor.control.TorControlConnection(socket.inputStream, socket.outputStream)
            c.launchThread(true)
            c.authenticate(ByteArray(0))
            ownControl = c
            c
        } catch (e: Exception) {
            null
        }
    }

    private fun watchTor() {
        // 他の処理（指紋認証など）を待たせないよう、専用の糸で見張る
        Thread {
            var waited = 0
            while (!torOn && torBound && waited < 240_000) {
                Thread.sleep(1000)
                waited += 1000
                // 知らせが来ていて、TorService の制御口があれば、そちらに任せる
                if (waited < 8000 || torService?.torControlConnection != null) continue
                val c = control() ?: continue
                try {
                    if (c.getInfo("status/circuit-established").trim() != "1") continue
                    val raw = c.getInfo("net/listeners/httptunnel").replace("\"", "").trim()
                    val port = raw.substringAfterLast(':').toIntOrNull() ?: continue
                    ownTunnelPort = port
                    torOn = true
                    flushTor()
                } catch (e: Exception) {
                    ownControl = null
                }
            }
        }.start()
    }

    private fun flushTor() {
        val port = torPort()
        if (!torOn || port <= 0) return
        val waiting = torWaiters.toList()
        torWaiters.clear()
        runOnUiThread { waiting.forEach { it.success(port) } }
    }

    private fun useBridges(result: MethodChannel.Result) {
        Thread {
            try {
                // Tor の制御口ができるまで待つ（起動の直後に呼ばれることがある）
                var control = torService?.torControlConnection
                var waited = 0
                while (control == null && waited < 30000) {
                    Thread.sleep(250)
                    waited += 250
                    control = torService?.torControlConnection ?: if (waited >= 8000) control() else null
                }
                if (control == null) throw IllegalStateException("tor is not running")
                control.setConf(KagiBridges.torConf(applicationContext))
                diag("Snowflake を使う設定にした")
                runOnUiThread { result.success(true) }
            } catch (e: Exception) {
                runOnUiThread { result.error("bridges", e.message, null) }
            }
        }.start()
    }

    // ---- Tor の診断（つながらなかったときに画面に出す。IP アドレスなどは入れない） ----
    private val torLog = java.util.ArrayDeque<String>()
    private var torStartedAt = 0L

    @Synchronized
    private fun diag(line: String) {
        val sec = if (torStartedAt > 0) (System.currentTimeMillis() - torStartedAt) / 1000 else 0
        torLog.addLast("${sec}秒: $line")
        while (torLog.size > 20) torLog.removeFirst()
    }

    private fun torDiagnostics(): String {
        val lines = mutableListOf<String>()
        lines.add("サービス: ${if (torService != null) "つながっている" else "つながっていない"}・制御口: ${
            when {
                torService?.torControlConnection != null -> "あり"
                ownControl != null -> "あり（予備）"
                else -> "なし"
            }
        }・入口: ${if (torPort() > 0) "あり" else "なし"}")
        // 起動の進み具合（どこで止まっているか: 中継点につなげない・一覧を取れない など）
        try {
            control()?.getInfo("status/bootstrap-phase")?.let { lines.add("進み具合: ${it.trim()}") }
        } catch (e: Exception) {
            lines.add("進み具合: 読めない（${e.javaClass.simpleName}）")
        }
        lines.add("端末: Android ${Build.VERSION.RELEASE}（${Build.SUPPORTED_ABIS.firstOrNull() ?: "?"}）")
        synchronized(this) { lines.addAll(torLog) }
        return lines.joinToString("\n")
    }

    private fun startTor(result: MethodChannel.Result) {
        if (torOn && torPort() > 0) {
            result.success(torPort())
            return
        }
        torWaiters.add(result)
        if (torBound) return
        torBound = true
        torStartedAt = System.currentTimeMillis()
        diag("起動を始めた")
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == TorService.ACTION_ERROR) {
                    diag("エラー: ${intent.getStringExtra(Intent.EXTRA_TEXT) ?: "（内容なし）"}")
                    return
                }
                val status = intent.getStringExtra(TorService.EXTRA_STATUS)
                diag("状態: $status")
                if (status == TorService.STATUS_ON) {
                    torOn = true
                    flushTor()
                }
            }
        }
        torReceiver = receiver
        LocalBroadcastManager.getInstance(this).registerReceiver(
            receiver,
            IntentFilter(TorService.ACTION_STATUS).apply { addAction(TorService.ACTION_ERROR) },
        )
        bindService(Intent(this, TorService::class.java), torConnection, Context.BIND_AUTO_CREATE)
        watchTor()
    }

    override fun onDestroy() {
        TransferService.stop(this)
        torReceiver?.let { LocalBroadcastManager.getInstance(this).unregisterReceiver(it) }
        if (torBound) {
            try { unbindService(torConnection) } catch (e: Exception) {}
        }
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/tor")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Tor が使えるようになったら、その入り口（HTTP CONNECT）の番号を返す
                    "start" -> startTor(result)
                    // Tor を遮断している回線向け: Snowflake を通すよう切り替える（Tor は止めずに設定を変える）
                    "useBridges" -> useBridges(result)
                    "diagnostics" -> Thread {
                        val text = try { torDiagnostics() } catch (e: Exception) { "読めませんでした: ${e.message}" }
                        runOnUiThread { result.success(text) }
                    }.start()
                    else -> result.notImplemented()
                }
            }
        // 回復キーや招待コードなどのコピー（機密の印を付け、90 秒後に消す）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/clipboard")
            .setMethodCallHandler { call, result ->
                if (call.method != "copySecret") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val text = call.argument<String>("text") ?: ""
                val seconds = call.argument<Int>("seconds") ?: 90
                try {
                    copySecret(text, seconds)
                    result.success(null)
                } catch (e: Exception) {
                    result.error("clipboard", e.message, null)
                }
            }
        // 動画の送信・取得の間だけ、前面サービスで続ける（裏に回しても止まらない）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/background")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "begin" -> {
                        askNotificationOnce()
                        try {
                            TransferService.start(this)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "end" -> {
                        TransferService.stop(this)
                        result.success(true)
                    }
                    // 通信量の偽装を控えめにするか（省電力モード・従量制の回線）
                    "saver" -> {
                        val power = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
                        val net = getSystemService(Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
                        result.success(mapOf(
                            "lowPower" to power.isPowerSaveMode,
                            "metered" to net.isActiveNetworkMetered,
                        ))
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/thumbnail")
            .setMethodCallHandler { call, result ->
                if (call.method != "frame") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val source = call.argument<String>("source") ?: ""
                val maxSize = call.argument<Int>("maxSize") ?: 320
                worker.execute {
                    val bytes = try {
                        frame(source, maxSize)
                    } catch (e: Exception) {
                        null
                    }
                    runOnUiThread { result.success(bytes) }
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/security")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "rootIndicators" -> result.success(rootIndicators())
                    // 設定の「更新を確認」：新しい APK をブラウザでダウンロードしてもらう（自分のサーバーの https だけ）
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        if (!url.startsWith("https://")) {
                            result.error("bad_url", "https の URL だけ開けます", null)
                        } else {
                            try {
                                startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, Uri.parse(url)))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("open_failed", e.message, null)
                            }
                        }
                    }
                    // 配布情報（kagi-apk.json）の署名を、アプリに埋め込んだ公開鍵で確かめる
                    "verifyRelease" -> {
                        val payload = call.argument<String>("payload") ?: ""
                        val sig = call.argument<String>("sig") ?: ""
                        result.success(try { verifyRelease(payload, sig) } catch (e: Exception) { false })
                    }
                    // 新しい APK をアプリの中でダウンロードし、署名つきの配布情報の SHA-256 と合うときだけ入れる画面を開く
                    "installApk" -> {
                        val url = call.argument<String>("url") ?: ""
                        val sha = (call.argument<String>("sha256") ?: "").lowercase()
                        val size = (call.argument<Number>("size") ?: 0).toLong()
                        val tunnel = (call.argument<Number>("torPort") ?: 0).toInt()
                        if (!url.startsWith("https://") || !Regex("^[0-9a-f]{64}$").matches(sha) || size <= 0 || size > 300L * 1024 * 1024) {
                            result.error("bad_args", "更新の情報が不正です", null)
                        } else {
                            mediaWorker.execute {
                                val outcome = try {
                                    val file = downloadVerified(url, sha, size, tunnel)
                                    runOnUiThread { result.success(openInstaller(file)) }
                                    null
                                } catch (e: Exception) {
                                    e.message ?: "failed"
                                }
                                if (outcome != null) runOnUiThread { result.error("install_failed", outcome, null) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // 指紋・顔認証でのロック解除。秘密（32 バイト）を、認証が通ったときだけ使える Keystore の鍵で包む・開く
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/biometric")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(
                        BiometricManager.from(this).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                            BiometricManager.BIOMETRIC_SUCCESS
                    )
                    "enroll" -> {
                        val secret = Base64.decode(call.argument<String>("secret") ?: "", Base64.NO_WRAP)
                        try {
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.ENCRYPT_MODE, bioKey(create = true))
                            askBiometric(cipher, result) { c ->
                                val sealed = c.iv + c.doFinal(secret)
                                Base64.encodeToString(sealed, Base64.NO_WRAP)
                            }
                        } catch (e: Exception) {
                            result.error("failed", e.message, null)
                        }
                    }
                    "unlock" -> {
                        val sealed = Base64.decode(call.argument<String>("sealed") ?: "", Base64.NO_WRAP)
                        try {
                            if (sealed.size <= 12) error("記録が壊れています")
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.DECRYPT_MODE, bioKey(create = false), GCMParameterSpec(128, sealed, 0, 12))
                            askBiometric(cipher, result) { c ->
                                Base64.encodeToString(c.doFinal(sealed, 12, sealed.size - 12), Base64.NO_WRAP)
                            }
                        } catch (e: KeyPermanentlyInvalidatedException) {
                            result.error("invalidated", e.message, null)
                        } catch (e: Exception) {
                            result.error("failed", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kagi/video-sanitizer")
            .setMethodCallHandler { call, result ->
                if (call.method != "stripMetadata") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val source = call.argument<String>("source") ?: ""
                mediaWorker.execute {
                    try {
                        val sanitized = sanitizeToMp4(source)
                        runOnUiThread { result.success(sanitized) }
                    } catch (error: Exception) {
                        runOnUiThread {
                            result.error(
                                "video_sanitize_failed",
                                error.message ?: "動画のメタデータを除去できませんでした",
                                null,
                            )
                        }
                    }
                }
            }
    }

    private val bioAlias = "kagi-biometric"

    // 指紋・顔認証が通ったときだけ使える AES 鍵。指紋・顔の登録が変わると使えなくなる（作り直しが要る）
    private fun bioKey(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!create) {
            return store.getKey(bioAlias, null) as? SecretKey ?: error("指紋・顔認証の鍵がありません")
        }
        if (store.containsAlias(bioAlias)) store.deleteEntry(bioAlias)
        val spec = KeyGenParameterSpec.Builder(bioAlias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= 30) {
            spec.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        } else {
            @Suppress("DEPRECATION")
            spec.setUserAuthenticationValidityDurationSeconds(-1)
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(spec.build())
        return generator.generateKey()
    }

    private fun askBiometric(cipher: Cipher, result: MethodChannel.Result, onOk: (Cipher) -> String) {
        var answered = false
        val prompt = BiometricPrompt(this, ContextCompat.getMainExecutor(this), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                if (answered) return
                answered = true
                val c = r.cryptoObject?.cipher
                if (c == null) {
                    result.error("failed", "鍵を使えませんでした", null)
                    return
                }
                try {
                    result.success(onOk(c))
                } catch (e: Exception) {
                    result.error("failed", e.message, null)
                }
            }

            override fun onAuthenticationError(code: Int, msg: CharSequence) {
                if (answered) return
                answered = true
                val cancelled = code == BiometricPrompt.ERROR_USER_CANCELED ||
                    code == BiometricPrompt.ERROR_NEGATIVE_BUTTON || code == BiometricPrompt.ERROR_CANCELED
                result.error(if (cancelled) "cancelled" else "failed", msg.toString(), null)
            }
        })
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Kagi のロック解除")
            .setSubtitle("指紋・顔認証で確かめます")
            .setNegativeButtonText("やめる（PIN を使う）")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .build()
        prompt.authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }

    // 配布情報に署名する鍵（P-256）の公開鍵。サーバーが乗っ取られても、この鍵の持ち主（開発者の PC）でなければ
    // 偽の更新を「正しい更新」に見せかけられない
    private val releaseKeyX = "APvQf8rliu_hDkVztqTStuAlKzRT1JWpzsu0K0w5Ggg"
    private val releaseKeyY = "snXlOL5qKyNhHkoIfs-YF1536tiGQyp3D7SsDvSWfF0"

    private fun verifyRelease(payload: String, sigB64: String): Boolean {
        val raw = Base64.decode(sigB64, Base64.DEFAULT)
        if (raw.size != 64) return false
        val flags = Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP
        val x = java.math.BigInteger(1, Base64.decode(releaseKeyX, flags))
        val y = java.math.BigInteger(1, Base64.decode(releaseKeyY, flags))
        val params = java.security.AlgorithmParameters.getInstance("EC").apply {
            init(java.security.spec.ECGenParameterSpec("secp256r1"))
        }.getParameterSpec(java.security.spec.ECParameterSpec::class.java)
        val key = java.security.KeyFactory.getInstance("EC")
            .generatePublic(java.security.spec.ECPublicKeySpec(java.security.spec.ECPoint(x, y), params))
        val verifier = java.security.Signature.getInstance("SHA256withECDSA")
        verifier.initVerify(key)
        verifier.update(payload.toByteArray(Charsets.UTF_8))
        return verifier.verify(rawToDer(raw))
    }

    // 署名の形を r||s（64 バイト）から、Java が読む DER に直す
    private fun rawToDer(raw: ByteArray): ByteArray {
        fun int(part: ByteArray): ByteArray {
            var i = 0
            while (i < part.size - 1 && part[i] == 0.toByte()) i++
            val trimmed = part.copyOfRange(i, part.size)
            val body = if (trimmed[0].toInt() and 0x80 != 0) byteArrayOf(0) + trimmed else trimmed
            return byteArrayOf(0x02, body.size.toByte()) + body
        }
        val seq = int(raw.copyOfRange(0, 32)) + int(raw.copyOfRange(32, 64))
        return byteArrayOf(0x30, seq.size.toByte()) + seq
    }

    private fun sha256Hex(file: File): String {
        val md = java.security.MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(1 shl 16)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun downloadVerified(url: String, sha: String, size: Long, torPort: Int = 0): File {
        val dir = File(cacheDir, "update").apply { mkdirs() }
        val file = File(dir, "kagi-update.apk")
        // 前にダウンロードした同じ版が残っていれば、そのまま使う
        if (file.exists() && file.length() == size && sha256Hex(file) == sha) return file
        dir.listFiles()?.forEach { it.delete() }
        // Tor を使っているときは、ダウンロードも Tor の入り口（HTTP CONNECT）を通す
        val conn = (if (torPort > 0) {
            java.net.URL(url).openConnection(
                java.net.Proxy(java.net.Proxy.Type.HTTP, java.net.InetSocketAddress("127.0.0.1", torPort)),
            )
        } else {
            java.net.URL(url).openConnection()
        }) as javax.net.ssl.HttpsURLConnection
        conn.connectTimeout = 20000
        conn.readTimeout = 60000
        try {
            if (conn.responseCode != 200) throw IllegalStateException("ダウンロードできませんでした（${conn.responseCode}）")
            var total = 0L
            conn.inputStream.use { input ->
                file.outputStream().use { out ->
                    val buf = ByteArray(1 shl 16)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > size) throw IllegalStateException("配布情報より大きいファイルです")
                        out.write(buf, 0, n)
                    }
                }
            }
        } finally {
            conn.disconnect()
        }
        if (file.length() != size || sha256Hex(file) != sha) {
            file.delete()
            throw IllegalStateException("ダウンロードした APK が配布情報と一致しません（改ざんの疑い）。入れずに消しました")
        }
        return file
    }

    private fun openInstaller(file: File): String {
        // Android 8 以降は、このアプリからの更新を利用者が一度だけ許可する
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            startActivity(
                android.content.Intent(
                    android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"),
                ),
            )
            return "need_permission"
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", file)
        val intent = android.content.Intent(android.content.Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(intent)
        return "installer"
    }

    private fun rootIndicators(): Map<String, Any> {
        val signals = mutableListOf<String>()
        if (Build.TAGS?.contains("test-keys") == true) signals.add("test-keys")
        val paths = listOf(
            "/system/bin/su",
            "/system/xbin/su",
            "/sbin/su",
            "/su/bin/su",
            "/system/app/Superuser.apk",
            "/system/bin/.ext/.su",
            "/system_ext/bin/su",
            "/data/adb/magisk",
            "/data/adb/ksu",
            "/sbin/.magisk",
        )
        for (path in paths) {
            if (File(path).exists()) signals.add("root-file")
        }
        return mapOf("suspected" to signals.isNotEmpty(), "signals" to signals.distinct())
    }

    private fun clearAbandonedSanitizedVideos() {
        cacheDir.listFiles()
            ?.filter { it.name.startsWith("kagi-sanitized-") }
            ?.forEach { try { it.delete() } catch (_: Exception) {} }
    }

    // どの形式の動画も MP4 にして保存する。H.264 / H.265 と AAC ならそのまま MP4 の入れ物に入れ直し、
    // それ以外（WebM・AVI・MKV など）や入れ直せなかったものは H.264 / AAC に作り直してから入れ直す。
    // 作り直した結果も入れ直しを通すので、撮影場所などのメタデータはどちらの道でも残らない
    private fun sanitizeToMp4(source: String): Map<String, Any> {
        val input = File(source)
        if (!input.isFile || input.length() <= 0L) error("選んだ動画を読み取れませんでした")
        if (mp4Friendly(input)) {
            try {
                return stripContainerMetadata(source)
            } catch (_: Exception) {}
        }
        val converted = File(cacheDir, "kagi-sanitized-${UUID.randomUUID()}-convert.mp4")
        try {
            transcodeToMp4(input, converted)
            return stripContainerMetadata(converted.absolutePath)
        } finally {
            try { converted.delete() } catch (_: Exception) {}
        }
    }

    // iPhone・Android・PC のどれでも再生できる組み合わせ（映像 H.264 / H.265、音声 AAC）か
    private fun mp4Friendly(input: File): Boolean {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(input.absolutePath)
            var video = false
            for (i in 0 until extractor.trackCount) {
                val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
                when {
                    mime == MediaFormat.MIMETYPE_VIDEO_AVC || mime == MediaFormat.MIMETYPE_VIDEO_HEVC -> video = true
                    mime.startsWith("video/") -> return false
                    mime.startsWith("audio/") && mime != MediaFormat.MIMETYPE_AUDIO_AAC -> return false
                }
            }
            video
        } catch (_: Exception) {
            false
        } finally {
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    @OptIn(UnstableApi::class)
    private fun transcodeToMp4(input: File, output: File) {
        val done = CountDownLatch(1)
        var failure: Exception? = null
        var transformer: Transformer? = null
        // Transformer は Looper のあるスレッドで動かす。終わるまでこの作業用スレッドで待つ
        runOnUiThread {
            try {
                val t = Transformer.Builder(this)
                    .setVideoMimeType(MimeTypes.VIDEO_H264)
                    .setAudioMimeType(MimeTypes.AUDIO_AAC)
                    .addListener(object : Transformer.Listener {
                        override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                            done.countDown()
                        }

                        override fun onError(
                            composition: Composition,
                            exportResult: ExportResult,
                            exportException: ExportException,
                        ) {
                            failure = exportException
                            done.countDown()
                        }
                    })
                    .build()
                transformer = t
                t.start(MediaItem.fromUri(Uri.fromFile(input)), output.absolutePath)
            } catch (error: Exception) {
                failure = error
                done.countDown()
            }
        }
        if (!done.await(4, TimeUnit.HOURS)) {
            runOnUiThread { try { transformer?.cancel() } catch (_: Exception) {} }
            error("動画を MP4 に変換するのに時間がかかりすぎました")
        }
        if (failure != null || !output.isFile || output.length() <= 0L) {
            error("この動画を MP4 に変換できませんでした")
        }
    }

    private fun stripContainerMetadata(source: String): Map<String, Any> {
        val input = File(source)
        if (!input.isFile || input.length() <= 0L) error("選んだ動画を読み取れませんでした")

        val output = File(cacheDir, "kagi-sanitized-${UUID.randomUUID()}.mp4")
        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        try {
            extractor.setDataSource(input.absolutePath)
            muxer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

            val trackMap = mutableMapOf<Int, Int>()
            val maxSampleBytes = mutableListOf<Int>()
            var videoTracks = 0
            for (i in 0 until extractor.trackCount) {
                val original = extractor.getTrackFormat(i)
                val mime = original.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("video/")) videoTracks++
                if (!mime.startsWith("video/") && !mime.startsWith("audio/")) continue
                val clean = cleanTrackFormat(original, mime)
                trackMap[i] = muxer.addTrack(clean)
                extractor.selectTrack(i)
                maxSampleBytes.add(try { original.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) } catch (_: Exception) { 0 })
            }
            if (videoTracks == 0 || trackMap.keys.none { track ->
                    (extractor.getTrackFormat(track).getString(MediaFormat.KEY_MIME) ?: "").startsWith("video/")
                }) {
                error("対応している動画トラックがありません")
            }

            val rotation = try {
                val retriever = MediaMetadataRetriever()
                try {
                    retriever.setDataSource(input.absolutePath)
                    retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                        ?.toIntOrNull() ?: 0
                } finally {
                    retriever.release()
                }
            } catch (_: Exception) { 0 }
            if (rotation in listOf(90, 180, 270)) muxer.setOrientationHint(rotation)

            muxer.start()
            val wanted = maxSampleBytes.maxOrNull() ?: 0
            val capacity = maxOf(4 * 1024 * 1024, wanted).coerceAtMost(64 * 1024 * 1024)
            val buffer = ByteBuffer.allocateDirect(capacity)
            val info = MediaCodec.BufferInfo()
            while (true) {
                buffer.clear()
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val sourceTrack = extractor.sampleTrackIndex
                val targetTrack = trackMap[sourceTrack]
                if (targetTrack != null) {
                    info.set(0, size, extractor.sampleTime, extractor.sampleFlags)
                    muxer.writeSampleData(targetTrack, buffer, info)
                }
                if (!extractor.advance()) break
            }
            muxer.stop()
            muxer.release()
            muxer = null
            if (output.length() <= 0L) error("動画を安全に変換できませんでした")
            return mapOf("path" to output.absolutePath, "size" to output.length())
        } catch (error: Exception) {
            try { output.delete() } catch (_: Exception) {}
            throw error
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    private fun cleanTrackFormat(original: MediaFormat, mime: String): MediaFormat {
        val cleaned = if (mime.startsWith("video/")) {
            MediaFormat.createVideoFormat(
                mime,
                original.getInteger(MediaFormat.KEY_WIDTH),
                original.getInteger(MediaFormat.KEY_HEIGHT),
            )
        } else {
            MediaFormat.createAudioFormat(
                mime,
                original.getInteger(MediaFormat.KEY_SAMPLE_RATE),
                original.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
            )
        }
        val allowed = if (mime.startsWith("video/")) {
            listOf(
                MediaFormat.KEY_MAX_INPUT_SIZE,
                MediaFormat.KEY_FRAME_RATE,
                MediaFormat.KEY_BIT_RATE,
                MediaFormat.KEY_COLOR_STANDARD,
                MediaFormat.KEY_COLOR_TRANSFER,
                MediaFormat.KEY_COLOR_RANGE,
                MediaFormat.KEY_PROFILE,
                MediaFormat.KEY_LEVEL,
            )
        } else {
            listOf(
                MediaFormat.KEY_MAX_INPUT_SIZE,
                MediaFormat.KEY_BIT_RATE,
                MediaFormat.KEY_AAC_PROFILE,
                MediaFormat.KEY_PROFILE,
                MediaFormat.KEY_LEVEL,
            )
        }
        for (key in allowed) {
            try { cleaned.setInteger(key, original.getInteger(key)) } catch (_: Exception) {}
        }
        for (key in listOf("csd-0", "csd-1", "csd-2")) {
            try {
                val buffer = original.getByteBuffer(key)
                if (buffer != null) cleaned.setByteBuffer(key, buffer.duplicate())
            } catch (_: Exception) {}
        }
        return cleaned
    }

    private fun frame(source: String, maxSize: Int): ByteArray? {
        val retriever = MediaMetadataRetriever()
        try {
            if (source.startsWith("http://127.0.0.1") || source.startsWith("http://localhost")) {
                retriever.setDataSource(source, HashMap<String, String>())
            } else {
                retriever.setDataSource(source)
            }
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            val atMs = if (durationMs in 1..2999) durationMs / 3 else 1000L
            val bitmap = retriever.getFrameAtTime(
                atMs * 1000, MediaMetadataRetriever.OPTION_CLOSEST_SYNC
            ) ?: retriever.frameAtTime ?: return null
            val scale = minOf(1f, maxSize.toFloat() / maxOf(bitmap.width, bitmap.height))
            val scaled = if (scale < 1f) {
                Bitmap.createScaledBitmap(
                    bitmap,
                    (bitmap.width * scale).toInt().coerceAtLeast(1),
                    (bitmap.height * scale).toInt().coerceAtLeast(1),
                    true
                )
            } else bitmap
            val out = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.JPEG, 72, out)
            if (scaled !== bitmap) scaled.recycle()
            bitmap.recycle()
            return out.toByteArray()
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
    }
}
