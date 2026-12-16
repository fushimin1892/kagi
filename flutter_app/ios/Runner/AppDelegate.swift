import AVFoundation
import Flutter
import IPtProxy
import LocalAuthentication
import MachO
import Network
import Security
import Tor
import UIKit
import UniformTypeIdentifiers

// Android 版（MainActivity.kt）と同じ働きを、iPhone 側で用意する。
// 指紋・顔認証 / Tor / 脱獄の痕跡 / 動画のサムネイル / 画面の撮影よけ

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let biometric = KagiBiometric()
  private let tor = KagiTorRunner()
  private let shield = KagiScreenShield()
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
  private let pathMonitor: NWPathMonitor = {
    let m = NWPathMonitor()
    m.start(queue: DispatchQueue(label: "kagi.path"))
    return m
  }()

  private func beginBackgroundWork() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "kagi.transfer") {
      [weak self] in self?.endBackgroundWork()
    }
  }

  private func endBackgroundWork() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    shield.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KagiNative") else {
      return
    }
    let messenger = registrar.messenger()

    FlutterMethodChannel(name: "kagi/biometric", binaryMessenger: messenger)
      .setMethodCallHandler { [biometric] call, result in biometric.handle(call, result) }

    FlutterMethodChannel(name: "kagi/tor", binaryMessenger: messenger)
      .setMethodCallHandler { [tor] call, result in
        switch call.method {
        case "start": tor.start(result)
        // Tor を遮断している回線向け: Snowflake を通すよう切り替える（Tor は止めずに設定を変える）
        case "useBridges": tor.useBridges(result)
        default: result(FlutterMethodNotImplemented)
        }
      }

    // 動画の送信・取得の間は、裏に回しても OS に許される間だけ続ける（iPhone は数十秒〜数分まで）
    FlutterMethodChannel(name: "kagi/background", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return result(false) }
        switch call.method {
        case "begin":
          self.beginBackgroundWork()
          result(true)
        case "end":
          self.endBackgroundWork()
          result(true)
        // 通信量の偽装を控えめにするか（低電力モード・モバイル回線やテザリングなど通信量を気にする回線）
        case "saver":
          result([
            "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "metered": self.pathMonitor.currentPath.isExpensive
              || self.pathMonitor.currentPath.isConstrained,
          ])
        default:
          result(FlutterMethodNotImplemented)
        }
      }

    // 回復キーや招待コードなどのコピー。OS の機能で 90 秒後に消え、Mac などほかの機器にも渡さない
    FlutterMethodChannel(name: "kagi/clipboard", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "copySecret",
          let args = call.arguments as? [String: Any],
          let text = args["text"] as? String
        else { return result(FlutterMethodNotImplemented) }
        let seconds = args["seconds"] as? Int ?? 90
        UIPasteboard.general.setItems(
          [[UTType.plainText.identifier: text]],
          options: [
            .expirationDate: Date().addingTimeInterval(TimeInterval(seconds)),
            .localOnly: true,
          ])
        result(nil)
      }

    FlutterMethodChannel(name: "kagi/security", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "rootIndicators" else { return result(FlutterMethodNotImplemented) }
        let signals = KagiJailbreak.signals()
        result(["suspected": !signals.isEmpty, "signals": signals])
      }

    FlutterMethodChannel(name: "kagi/thumbnail", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "frame",
          let args = call.arguments as? [String: Any],
          let source = args["source"] as? String
        else { return result(FlutterMethodNotImplemented) }
        let maxSize = args["maxSize"] as? Int ?? 320
        DispatchQueue.global(qos: .userInitiated).async {
          let bytes = KagiThumbnail.frame(source: source, maxSize: maxSize)
          DispatchQueue.main.async {
            result(bytes.map { FlutterStandardTypedData(bytes: $0) })
          }
        }
      }
  }
}

// MARK: - 画面の撮影よけ

/// Android の FLAG_SECURE の代わり。
/// ・パスワード欄（isSecureTextEntry）の中身は、スクリーンショットや画面収録で黒く写る。その仕組みの中に画面全体を入れる
/// ・アプリの切り替え画面に中身が写らないよう、離れるときは覆いをかける
final class KagiScreenShield {
  private var protected = Set<ObjectIdentifier>()
  private var covers: [ObjectIdentifier: UIView] = [:]
  private var fields: [UITextField] = []

  func start() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] note in
      guard let scene = note.object as? UIWindowScene else { return }
      for window in scene.windows { self?.protect(window) }
      self?.uncover(scene)
    }
    center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] note in
      guard let scene = note.object as? UIWindowScene else { return }
      self?.cover(scene)
    }
  }

  private func protect(_ window: UIWindow) {
    let id = ObjectIdentifier(window)
    guard !protected.contains(id), let superlayer = window.layer.superlayer else { return }
    let field = UITextField()
    field.isSecureTextEntry = true
    field.isUserInteractionEnabled = false
    window.addSubview(field)
    superlayer.addSublayer(field.layer)
    let container: CALayer?
    if #available(iOS 17.0, *) {
      container = field.layer.sublayers?.last
    } else {
      container = field.layer.sublayers?.first
    }
    guard let secure = container else {
      field.removeFromSuperview()
      return
    }
    secure.addSublayer(window.layer)
    fields.append(field)
    protected.insert(id)
  }

  private func cover(_ scene: UIWindowScene) {
    for window in scene.windows {
      let id = ObjectIdentifier(window)
      guard covers[id] == nil else { continue }
      // 中身をぼかして、鍵の印を出す（Flutter 側の覆いと同じ見た目）
      let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
      view.frame = window.bounds
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      let lock = UIImageView(image: UIImage(systemName: "lock"))
      lock.tintColor = .secondaryLabel
      lock.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44)
      lock.translatesAutoresizingMaskIntoConstraints = false
      view.contentView.addSubview(lock)
      NSLayoutConstraint.activate([
        lock.centerXAnchor.constraint(equalTo: view.contentView.centerXAnchor),
        lock.centerYAnchor.constraint(equalTo: view.contentView.centerYAnchor),
      ])
      window.addSubview(view)
      covers[id] = view
    }
  }

  private func uncover(_ scene: UIWindowScene) {
    for window in scene.windows {
      covers.removeValue(forKey: ObjectIdentifier(window))?.removeFromSuperview()
    }
  }
}

// MARK: - 指紋・顔認証（Face ID / Touch ID）

/// 秘密を、Face ID が通ったときだけ取り出せる Keychain の項目に預ける。
/// 顔の登録が変わると（biometryCurrentSet）項目は取り出せなくなる。Android の Keystore と同じ考え方
final class KagiBiometric {
  private let service = "kagi.biometric"

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "available":
      var error: NSError?
      result(LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error))
    case "enroll":
      guard let args = call.arguments as? [String: Any],
        let secret = (args["secret"] as? String).flatMap({ Data(base64Encoded: $0) })
      else { return result(FlutterError(code: "failed", message: "secret", details: nil)) }
      enroll(secret, result)
    case "unlock":
      guard let args = call.arguments as? [String: Any],
        let sealed = args["sealed"] as? String
      else { return result(FlutterError(code: "failed", message: "sealed", details: nil)) }
      unlock(sealed, result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func enroll(_ secret: Data, _ result: @escaping FlutterResult) {
    // 預ける前に一度 Face ID を通してもらう（本人が設定したことを確かめる）
    let context = LAContext()
    context.localizedFallbackTitle = ""
    context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics, localizedReason: "Kagi のロック解除に使います"
    ) { ok, error in
      DispatchQueue.main.async {
        guard ok else { return result(Self.flutterError(error)) }
        var accessError: Unmanaged<CFError>?
        guard
          let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &accessError)
        else { return result(FlutterError(code: "failed", message: "access", details: nil)) }
        let account = UUID().uuidString
        // 前に預けたものは消しておく（1 つだけ持つ）
        SecItemDelete(
          [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
          ] as CFDictionary)
        let status = SecItemAdd(
          [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
            kSecAttrAccount as String: account,
            kSecValueData as String: secret,
            kSecAttrAccessControl as String: access,
            kSecUseAuthenticationContext as String: context,
          ] as CFDictionary, nil)
        guard status == errSecSuccess else {
          return result(FlutterError(code: "failed", message: "keychain \(status)", details: nil))
        }
        result("ios1:" + account)
      }
    }
  }

  private func unlock(_ sealed: String, _ result: @escaping FlutterResult) {
    guard sealed.hasPrefix("ios1:") else {
      return result(FlutterError(code: "invalidated", message: "other device", details: nil))
    }
    let account = String(sealed.dropFirst(5))
    let context = LAContext()
    context.localizedFallbackTitle = ""
    context.localizedReason = "Kagi のロックを解除します"
    DispatchQueue.global(qos: .userInitiated).async {
      var item: CFTypeRef?
      let status = SecItemCopyMatching(
        [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: self.service,
          kSecAttrAccount as String: account,
          kSecReturnData as String: true,
          kSecMatchLimit as String: kSecMatchLimitOne,
          kSecUseAuthenticationContext as String: context,
        ] as CFDictionary, &item)
      DispatchQueue.main.async {
        switch status {
        case errSecSuccess:
          guard let data = item as? Data else {
            return result(FlutterError(code: "failed", message: "empty", details: nil))
          }
          result(data.base64EncodedString())
        case errSecUserCanceled:
          result(FlutterError(code: "cancelled", message: "cancelled", details: nil))
        case errSecItemNotFound:
          // 顔の登録が変わると、項目は取り出せなくなる
          result(FlutterError(code: "invalidated", message: "changed", details: nil))
        default:
          result(FlutterError(code: "failed", message: "keychain \(status)", details: nil))
        }
      }
    }
  }

  private static func flutterError(_ error: Error?) -> FlutterError {
    if let la = error as? LAError {
      switch la.code {
      case .userCancel, .appCancel, .systemCancel, .userFallback:
        return FlutterError(code: "cancelled", message: la.localizedDescription, details: nil)
      default:
        return FlutterError(code: "failed", message: la.localizedDescription, details: nil)
      }
    }
    return FlutterError(code: "failed", message: error?.localizedDescription ?? "failed", details: nil)
  }
}

// MARK: - Tor

/// Tor をアプリの中で動かし、HTTP CONNECT の入り口（HTTPTunnelPort）の番号を返す。Android と同じ
final class KagiTorRunner {
  private var port: Int?
  private var waiting: [FlutterResult] = []
  private var controller: TorController?
  private var observer: Any?
  private var conf: TorConfiguration?
  private var connecting = false

  func start(_ result: @escaping FlutterResult) {
    if let port = port { return result(port) }
    waiting.append(result)
    if let conf = conf {
      // Tor はもう動いている。つなぎ直しの途中でなければ、制御口へもう一度つなぐ
      if controller == nil && !connecting { connect(conf, attempt: 0) }
      return
    }

    // Tor の準備データ（中継点の一覧など）は、iPhone が勝手に掃除しない場所に置く。
    // キャッシュの場所だと消されることがあり、そのたびに最初から準備し直して 40 秒ほどかかる。
    // iCloud などのバックアップには入れない
    let fm = FileManager.default
    var base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("tor", isDirectory: true)
    try? fm.createDirectory(
      at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var noBackup = URLResourceValues()
    noBackup.isExcludedFromBackup = true
    try? base.setResourceValues(noBackup)
    // 以前の置き場所（キャッシュ）は片付ける
    try? fm.removeItem(
      at: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("tor"))

    let conf = TorConfiguration()
    conf.ignoreMissingTorrc = true
    conf.cookieAuthentication = true
    conf.autoControlPort = true
    // 準備データを残して、次の起動を速くする
    conf.avoidDiskWrites = false
    conf.clientOnly = true
    conf.dataDirectory = base
    conf.cacheDirectory = base
    conf.options = NSMutableDictionary(dictionary: [
      "SocksPort": "0",
      "HTTPTunnelPort": "auto",
      "Log": "err stderr",
    ])
    // 前回の番号の書き置きが残っていると、古い番号につなぎに行ってしまう
    if let file = conf.controlPortFile { try? fm.removeItem(at: file) }
    self.conf = conf
    TorThread(configuration: conf).start()
    connect(conf, attempt: 0)
  }

  private func connect(_ conf: TorConfiguration, attempt: Int) {
    connecting = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      let retry = { (message: String) in
        if attempt < 240 {
          self.connect(conf, attempt: attempt + 1)
        } else {
          self.connecting = false
          self.fail(message)
        }
      }
      guard let file = conf.controlPortFile,
        FileManager.default.fileExists(atPath: file.path),
        let cookie = conf.cookie
      else { return retry("tor did not start") }
      // 作った時点で接続まで済む（済んでいるのにもう一度 connect すると「失敗」が返る）
      let controller = TorController(controlPortFile: file)
      if !controller.isConnected {
        do {
          try controller.connect()
        } catch {
          return retry(error.localizedDescription)
        }
      }
      controller.authenticate(with: cookie) { ok, error in
        DispatchQueue.main.async {
          self.connecting = false
          guard ok else { return self.fail(error?.localizedDescription ?? "auth") }
          self.controller = controller
          // 道筋ができた知らせを待つ。知らせより先にできていることもあるので、自分でも確かめる
          self.observer = controller.addObserver(forCircuitEstablished: { established in
            if established { self.readPort(controller) }
          })
          self.poll(controller)
        }
      }
    }
  }

  // 2 秒ごとに「道筋ができたか」を聞く（できていれば入り口の番号を読む）
  private func poll(_ controller: TorController) {
    guard port == nil else { return }
    controller.getInfoForKeys(["status/circuit-established"]) { values in
      DispatchQueue.main.async {
        if values.first?.trimmingCharacters(in: .whitespaces) == "1" {
          self.readPort(controller)
        } else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.poll(controller) }
        }
      }
    }
  }

  private func readPort(_ controller: TorController) {
    guard port == nil else { return }
    controller.getInfoForKeys(["net/listeners/httptunnel"]) { values in
      // 例: "127.0.0.1:43211"（引用符つきのこともある）
      let raw = values.first?.replacingOccurrences(of: "\"", with: "") ?? ""
      let port = raw.split(separator: " ").first
        .flatMap { $0.split(separator: ":").last }
        .flatMap { Int($0) }
      DispatchQueue.main.async {
        guard self.port == nil else { return }
        guard let port = port, port > 0 else { return self.fail("no tunnel port") }
        self.port = port
        controller.removeObserver(self.observer)
        self.waiting.forEach { $0(port) }
        self.waiting.removeAll()
      }
    }
  }

  // Snowflake（Tor Browser の組み込みブリッジと同じ。tor-browser-build の pt_config.json）
  private static let broker = "https://1098762253.rsc.cdn77.org/"
  private static let fronts = "app.datapacket.com,www.datapacket.com"
  private static let ice =
    "stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,"
    + "stun:stun.mixvoip.com:3478,stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478,"
    + "stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478"
  private static let bridges = [
    ("192.0.2.3:80", "2B280B23E1107BB62ABFC40DDCC8824814F80A72"),
    ("192.0.2.4:80", "8838024498816A039FCBBAB14E6F40A0843051FA"),
  ].map { addr, fp in
    "snowflake \(addr) \(fp) fingerprint=\(fp) url=\(KagiTorRunner.broker) fronts=\(KagiTorRunner.fronts) ice=\(KagiTorRunner.ice) utls-imitate=hellorandomizedalpn"
  }
  private var pt: IPtProxyController?

  func useBridges(_ result: @escaping FlutterResult, attempt: Int = 0) {
    // Tor の制御口につながるまで待つ（起動の直後に呼ばれることがある）
    guard let controller = controller else {
      if attempt < 120 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
          self.useBridges(result, attempt: attempt + 1)
        }
      } else {
        result(FlutterError(code: "bridges", message: "tor is not running", details: nil))
      }
      return
    }
    do {
      if pt == nil {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
          .appendingPathComponent("pt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 記録は残さない（ログを書かない）
        guard let c = IPtProxyNewController(dir.path, false, false, "ERROR", nil) else {
          return result(FlutterError(code: "bridges", message: "snowflake", details: nil))
        }
        c.snowflakeBrokerUrl = Self.broker
        c.snowflakeFrontDomains = Self.fronts
        c.snowflakeIceServers = Self.ice
        c.snowflakeMaxPeers = 1
        try c.start(IPtProxySnowflake, proxy: "")
        pt = c
      }
      let port = pt?.port(IPtProxySnowflake) ?? 0
      guard port > 0 else { return result(FlutterError(code: "bridges", message: "port", details: nil)) }
      var confs: [[String: String]] = [
        ["key": "UseBridges", "value": "1"],
        ["key": "ClientTransportPlugin", "value": "\"snowflake socks5 127.0.0.1:\(port)\""],
      ]
      confs += Self.bridges.map { ["key": "Bridge", "value": "\"\($0)\""] }
      controller.setConfs(confs) { ok, error in
        DispatchQueue.main.async {
          if ok {
            result(true)
          } else {
            result(FlutterError(code: "bridges", message: error?.localizedDescription ?? "setconf", details: nil))
          }
        }
      }
    } catch {
      result(FlutterError(code: "bridges", message: error.localizedDescription, details: nil))
    }
  }

  private func fail(_ message: String) {
    DispatchQueue.main.async {
      self.waiting.forEach { $0(FlutterError(code: "tor", message: message, details: nil)) }
      self.waiting.removeAll()
    }
  }
}

// MARK: - 脱獄の痕跡

enum KagiJailbreak {
  static func signals() -> [String] {
    #if targetEnvironment(simulator)
      return []
    #else
      var signals: [String] = []
      let paths = [
        "/Applications/Cydia.app", "/Applications/Sileo.app", "/Applications/Zebra.app",
        "/Library/MobileSubstrate/MobileSubstrate.dylib", "/usr/sbin/sshd", "/bin/bash",
        "/etc/apt", "/private/var/lib/apt", "/var/jb", "/private/preboot/jb",
        "/usr/lib/TweakInject", "/var/binpack",
      ]
      if paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
        signals.append("jailbreak-file")
      }
      // ふつうはアプリの外に書き込めない
      let probe = "/private/kagi-probe-\(UUID().uuidString)"
      if (try? "x".write(toFile: probe, atomically: false, encoding: .utf8)) != nil {
        try? FileManager.default.removeItem(atPath: probe)
        signals.append("sandbox-write")
      }
      let hooks = [
        "mobilesubstrate", "substitute", "libhooker", "tweakinject", "frida", "cynject", "ellekit",
      ]
      for i in 0..<_dyld_image_count() {
        guard let name = _dyld_get_image_name(i) else { continue }
        let lower = String(cString: name).lowercased()
        if hooks.contains(where: { lower.contains($0) }) {
          signals.append("hook-library")
          break
        }
      }
      if getenv("DYLD_INSERT_LIBRARIES") != nil { signals.append("dyld-insert") }
      return signals
    #endif
  }
}

// MARK: - 動画のサムネイル

enum KagiThumbnail {
  static func frame(source: String, maxSize: Int) -> Data? {
    let url: URL?
    if source.hasPrefix("http://127.0.0.1") || source.hasPrefix("http://localhost")
      || source.hasPrefix("file://")
    {
      url = URL(string: source)
    } else {
      url = URL(fileURLWithPath: source)
    }
    guard let url = url else { return nil }
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxSize, height: maxSize)
    generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
    let seconds = CMTimeGetSeconds(asset.duration)
    let at = (seconds > 0 && seconds < 3) ? seconds / 3 : 1.0
    var image = try? generator.copyCGImage(
      at: CMTime(seconds: at, preferredTimescale: 600), actualTime: nil)
    if image == nil {
      image = try? generator.copyCGImage(at: .zero, actualTime: nil)
    }
    guard let cg = image else { return nil }
    return UIImage(cgImage: cg).jpegData(compressionQuality: 0.72)
  }
}
