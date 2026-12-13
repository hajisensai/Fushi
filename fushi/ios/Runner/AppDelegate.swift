import CoreText
import MetricKit
import UIKit
import UserNotifications
import Flutter
import workmanager_apple

/// 「开发者回复了你的反馈」的 APNs 远程推送（Dart 侧 lib/src/feedback/feedback_push.dart，
/// 服务端 services/leaderboard/src/feedback_push.js）。
///
/// 不引入推送插件：FlutterAppDelegate 已经把 APNs 注册回调与 UNUserNotificationCenter
/// 委托转发出来，这里只做三件事——注册拿 device token、认出自己的推送（载荷
/// `fushi.feedback` = 反馈 id）、把点击 / 前台到达交给 Dart。别的通知（本地通知等）一律
/// 原样交还 super，由 flutter_local_notifications 处理。
///
/// 没有 aps-environment entitlement（未签名侧载包、描述文件没开 Push）时系统走
/// didFailToRegister，Dart 拿到 nil 就不登记——缺能力时安全空转。
final class FushiRemotePush {
  static let shared = FushiRemotePush()
  static let channelName = FushiChannelName.remotePush

  private var channel: FlutterMethodChannel?
  /// 等 didRegister / didFail 的 Dart 调用（并发的 register 合并成一次系统注册）。
  private var pendingTokenResults: [FlutterResult] = []
  /// Dart 还没就绪时点到的反馈（冷启动由推送拉起）。
  private var launchFeedbackId: String?
  /// Dart 调过 takeLaunchFeedbackId 之后，事件直接投给 Dart。
  private var dartReady = false

  func install(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { [weak self] (call, result) in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "register":
        self.pendingTokenResults.append(result)
        if self.pendingTokenResults.count == 1 {
          UIApplication.shared.registerForRemoteNotifications()
        }
      case "takeLaunchFeedbackId":
        self.dartReady = true
        result(self.launchFeedbackId)
        self.launchFeedbackId = nil
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  func didRegister(deviceToken: Data) {
    finishToken(deviceToken.map { String(format: "%02x", $0) }.joined())
  }

  func didFail(error: Error) {
    NSLog("FushiRemotePush: registerForRemoteNotifications failed: %@", error.localizedDescription)
    finishToken(nil)
  }

  private func finishToken(_ token: String?) {
    let results = pendingTokenResults
    pendingTokenResults = []
    for result in results {
      result(token)
    }
  }

  /// 本 app 的反馈推送载荷 → 反馈 id；别的通知返回 nil。
  static func feedbackId(_ userInfo: [AnyHashable: Any]) -> String? {
    guard let fushi = userInfo["fushi"] as? [String: Any],
      let id = fushi["feedback"] as? String, !id.isEmpty
    else { return nil }
    return id
  }

  func tapped(_ id: String) {
    if dartReady, let channel = channel {
      channel.invokeMethod("onTap", arguments: id)
    } else {
      launchFeedbackId = id
    }
  }

  func foreground(_ id: String) {
    guard dartReady else { return }
    channel?.invokeMethod("onForegroundPush", arguments: id)
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterStreamHandler, FlutterImplicitEngineDelegate {
  private static let ankiMobilePasteboardType = "net.ankimobile.json"
  /// 查词输入法语言钩子是否装上（lookup_ime 的 probe 回报给 Dart）。
  private var lookupImeInstalled = false
  /// BUG-2150: how long to wait for the app to actually become active after an
  /// AnkiMobile x-callback return before giving up and reading anyway.
  private static let ankiMobilePasteboardActiveTimeout: TimeInterval = 5
  private var initialUrl: String?
  private var urlEventSink: FlutterEventSink?
  private var ankiMobileMediaBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var challengeBrowser: FushiChallengeBrowser?
  /// 强引用：channel handler 只弱持有它，且它自己是文档选择器的 delegate（UIKit 弱引用）。
  private var directoryImport: FushiDirectoryImport?
  /// 系统「降低透明度」订阅（`app.fushi/system_transparency`）。强引用 channel 与
  /// observer token，进程内只装一次。
  private var systemTransparencyChannel: FlutterMethodChannel?
  private var systemTransparencyObserver: NSObjectProtocol?

  // TODO-057: brightness override applied during a video session. We snapshot
  // the user's brightness the first time the player asks (getBrightness) and
  // restore it on exit (restoreBrightness) so dragging never leaves the system
  // brightness permanently changed.
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    FushiStartupTrace.mark("did-finish-launching-enter")
    // 「反馈有新回复时通知我」的后台检查（BGAppRefreshTask；Dart 侧
    // lib/src/feedback/feedback_reply_background.dart）。UIScene 生命周期下插件在
    // didFinishLaunching 返回之后才注册，系统在后台拉起 app 时要求 launch handler
    // 已经登记——所以必须在这里、在 super 之前登记。identifier 与 Info.plist 的
    // BGTaskSchedulerPermittedIdentifiers、Dart 的 kFeedbackReplyTaskName 逐字一致。
    // 后台引擎里的插件（path_provider 解数据根、flutter_local_notifications 发通知）
    // 经 GeneratedPluginRegistrant 注册。
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "app.fushi.feedback-reply-check",
      earliestBeginInSeconds: NSNumber(value: 15 * 60))
    // 通知点击 / 前台到达的委托：FlutterAppDelegate 把它转发给插件
    // （flutter_local_notifications 的本地通知），我们的远程推送在下面两个 override 里
    // 先认领。必须在 didFinishLaunching 返回前设好，冷启动的那次点击才收得到。
    UNUserNotificationCenter.current().delegate = self
    // MetricKit 崩溃诊断：系统在下次启动后交付上次的 MXCrashDiagnostic，落盘给 Dart
    // previous_exit_log.dart 摘要进错误日志（Dart 接不到的原生崩溃 / 被系统杀）。
    FushiCrashDiagnostics.shared.start()
    FushiStartupTrace.mark("pre-super-launch")
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    FushiStartupTrace.mark("did-finish-launching")
    return launched
  }

  /// 后台 URLSession 下完（app 已挂起 / 被回收）时系统把 app 唤醒到后台交付，
  /// 见 FushiBackgroundDownload.swift。
  override func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if FushiBackgroundDownload.shared.handleEvents(
      identifier: identifier, completionHandler: completionHandler)
    {
      return
    }
    super.application(
      application, handleEventsForBackgroundURLSession: identifier,
      completionHandler: completionHandler)
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    FushiRemotePush.shared.didRegister(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    FushiRemotePush.shared.didFail(error: error)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  /// 前台收到反馈推送：照常弹系统横幅（被推送覆盖的反馈不再弹应用内提示，见
  /// feedback_reply_notifier.dart），同时让 Dart 立刻刷新一次进度。
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if let id = FushiRemotePush.feedbackId(notification.request.content.userInfo) {
      FushiRemotePush.shared.foreground(id)
      completionHandler([.banner, .list, .sound])
      return
    }
    super.userNotificationCenter(
      center, willPresent: notification, withCompletionHandler: completionHandler)
  }

  /// 点了反馈推送 → Dart 打开那条反馈（冷启动先暂存，Dart 就绪后取走）。
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let id = FushiRemotePush.feedbackId(response.notification.request.content.userInfo) {
      if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
        FushiRemotePush.shared.tapped(id)
      }
      completionHandler()
      return
    }
    super.userNotificationCenter(
      center, didReceive: response, withCompletionHandler: completionHandler)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    FushiStartupTrace.mark("engine-ready")
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FushiStartupTrace.mark("plugins-registered")
    // 查词浮层的真模糊背衬：WebView 下方的 UIVisualEffectView 平台视图
    // （apple/FushiNativeMaterialView.swift，Dart 侧 fushi_native_material.dart）。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FushiNativeMaterial") {
      FushiNativeMaterial.register(with: registrar)
    }
    installChannels(binaryMessenger: engineBridge.applicationRegistrar.messenger())
    FushiStartupTrace.register(binaryMessenger: engineBridge.applicationRegistrar.messenger())
    FushiStartupTrace.mark("channels-installed")
  }

  /// 安装来源判据 = 系统写进 bundle 的 App Store 收据文件，不是猜测：
  /// - App Store 安装 → `.../receipt`
  /// - TestFlight 安装 → `.../sandboxReceipt`
  /// - 侧载 / 自签 / Xcode 直接跑 → 收据**文件不存在**（`appStoreReceiptURL` 仍给得
  ///   出路径，所以必须查文件是否真的在，只看文件名会把侧载误判成 TestFlight）。
  private static func currentInstallSource() -> String {
    guard let receiptUrl = Bundle.main.appStoreReceiptURL,
      FileManager.default.fileExists(atPath: receiptUrl.path)
    else {
      return "sideload"
    }
    return receiptUrl.lastPathComponent == "sandboxReceipt" ? "testFlight" : "appStore"
  }

  private func installChannels(binaryMessenger: FlutterBinaryMessenger) {
    // BUG-4072：本次引擎有没有界面（后台拉起跑 main() 的会话不算前台闪退）。放第一个：
    // Dart 在 main() 最早期就问。Android 半边是 packages/fushi_launch_presence 插件。
    FushiLaunchPresence.register(binaryMessenger: binaryMessenger)
    // 系统自带 OCR（Vision）。Dart 侧与 Android 侧早就在了，这半边一直空着——
    // 没注册时 Dart 收到 MissingPluginException，isAvailable() 返回 false，引擎
    // 选项就静默不出现（system_ocr_channel.dart 的注释把这条定为「当前事实」）。
    FushiSystemOcr.register(binaryMessenger: binaryMessenger)
    // 系统语音转录（iOS 26 的 SpeechAnalyzer）。老系统上原生侧应答「不支持」，
    // Dart 侧据此不把这个引擎放进下拉。
    FushiSpeechTranscriber.register(binaryMessenger: binaryMessenger)
    // 系统语音（AVSpeechSynthesizer 合成到 WAV）：朗读声音的「系统语音」与制卡发音
    // 兜底。只实现 ttsToFile / getVoices，见 FushiSystemTts.swift。
    FushiSystemTts.register(binaryMessenger: binaryMessenger)
    // 系统默认网络变化 → 互联 P2P 隧道重新探测路径（FushiNetworkChange.swift）。
    FushiNetworkChange.register(binaryMessenger: binaryMessenger)
    // 当前网络是否不计流量 → 自动备份云端副本「只在 Wi-Fi 上传」（FushiNetworkChange.swift）。
    FushiNetworkStatus.register(binaryMessenger: binaryMessenger)
    // 复制图片到剪贴板（视频截图 / 阅读器内联图）。与 macOS 同一份实现，
    // 方法名与入参逐字对齐 Windows 那份 CF_DIB 实现。
    FushiClipboardImage.register(binaryMessenger: binaryMessenger)
    // 全局悬浮球的 iOS 半边：截本 app 窗口给 OCR + App Intent 查词投递
    // （docs/specs/2026-09-28-floating-ball.md）。
    FushiFloatingBall.register(binaryMessenger: binaryMessenger)
    // 音乐输出：AVAudioSession 首选采样率（Dart 契约 music_platform_output.dart）。
    MusicOutputChannel.register(binaryMessenger: binaryMessenger)
    // Apple Music 官方集成：MusicKit 授权 / 订阅 / 整曲播放（apple/FushiAppleMusic.swift，
    // docs/specs/2026-10-31-apple-music-musickit.md）。与 macOS 同一份实现。
    FushiAppleMusic.register(binaryMessenger: binaryMessenger)
    // 上锁作品解锁的系统验证（Face ID / Touch ID / 设备密码，apple/FushiDeviceOwnerAuth.swift，
    // 拍板台 qiqSbvdxrk）。与 macOS 同一份实现。
    FushiDeviceOwnerAuth.register(binaryMessenger: binaryMessenger)
    // 词典包后台下载（系统后台 URLSession）+ 下载保活（beginBackgroundTask），BUG-3887。
    FushiBackgroundDownload.register(binaryMessenger: binaryMessenger)
    FushiDownloadKeepAlive.register(binaryMessenger: binaryMessenger)
    // 反馈回复的 APNs 远程推送（见文件顶部 FushiRemotePush）。
    FushiRemotePush.shared.install(binaryMessenger: binaryMessenger)
    // 主屏小组件快照 + Live Activity（灵动岛）+ 小组件按钮回调（FushiHomeWidgets.swift）。
    FushiHomeWidgets.shared.install(binaryMessenger: binaryMessenger)
    // 查词输入框的输入法语言。install 必须在任何输入框成为第一响应者之前完成——
    // `textInputMode` 是在 becomeFirstResponder **之前**被读的。
    lookupImeInstalled = LookupImeLanguage.install()
    let lookupImeChannel = FlutterMethodChannel(
      name: FushiChannelName.lookupIme,
      binaryMessenger: binaryMessenger)
    lookupImeChannel.setMethodCallHandler(FushiChannelMethod.LookupIme.dispatch(to: self))

    challengeBrowser = FushiChallengeBrowser(binaryMessenger: binaryMessenger) {
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .flatMap { $0.windows }
        .first { $0.isKeyWindow }?.rootViewController
    }
    // 目录导入（BUG-2786）：iOS 上沙盒外文件夹只能在安全作用域访问窗口内整卷拷进来。
    // 呈现者必须是最顶层的 VC——导入对话框本身就是 Flutter 路由，但若此刻上面还压着
    // 别的原生表单，从 root 直接 present 会被 UIKit 拒掉（静默不弹）。
    directoryImport = FushiDirectoryImport(binaryMessenger: binaryMessenger) {
      var top = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .flatMap { $0.windows }
        .first { $0.isKeyWindow }?.rootViewController
      while let presented = top?.presentedViewController {
        top = presented
      }
      return top
    }
    let splashChannel = FlutterMethodChannel(
      name: FushiChannelName.splash,
      binaryMessenger: binaryMessenger)
    splashChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "getSplashColor":
        // 0 = 没有记忆的底色：Dart 侧回落到默认主题的 surface，与 LaunchScreen 的 LaunchBackground
        // （浅色 / 深色各一张，同为默认主题 surface）一致。以前恒返回白色，深色模式下
        // 首帧前的加载 / 错误页是白底配深色主题的浅色字。
        result(0)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let ankiMobileChannel = FlutterMethodChannel(
      name: FushiChannelName.ankiMobile,
      binaryMessenger: binaryMessenger)
    ankiMobileChannel.setMethodCallHandler { [weak self] (call, result) in
      switch call.method {
      case "consumeInfoForAddingPasteboard":
        Self.consumeAnkiMobilePasteboard(result: result)
      case "beginMediaImportBackgroundTask":
        self?.beginAnkiMobileMediaBackgroundTask()
        result(nil)
      case "endMediaImportBackgroundTask":
        self?.endAnkiMobileMediaBackgroundTask()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let urlMethodChannel = FlutterMethodChannel(
      name: FushiChannelName.urlEvents,
      binaryMessenger: binaryMessenger)
    urlMethodChannel.setMethodCallHandler { [weak self] (call, result) in
      switch call.method {
      case "getInitialUrl":
        result(self?.initialUrl)
        self?.initialUrl = nil
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 长按 app 图标的 Home Screen quick actions（Dart 门面
    // lib/src/platform/app_shortcuts.dart）。点击由 SceneDelegate 换成
    // `fushi://shortcut/<id>` 走下面的 url_events，不另起投递通道。
    let appShortcutsChannel = FlutterMethodChannel(
      name: FushiChannelName.appShortcuts,
      binaryMessenger: binaryMessenger)
    appShortcutsChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "setShortcuts":
        // Dart 发 {items, disabledMessage}；后者只给 Android 置灰固定快捷方式用，
        // iOS 的 quick actions 整表替换即可，不存在「固定」的残留。
        let args = call.arguments as? [String: Any]
        let items = (args?["items"] as? [[String: String]]) ?? []
        UIApplication.shared.shortcutItems = items.compactMap { item in
          guard let id = item["id"], let title = item["title"],
            let url = item["url"]
          else { return nil }
          return UIApplicationShortcutItem(
            type: Self.appShortcutType(id),
            localizedTitle: title,
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: Self.appShortcutSymbol(id)),
            userInfo: ["url": url as NSString])
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let urlEventChannel = FlutterEventChannel(
      name: FushiChannelName.urlEventsStream,
      binaryMessenger: binaryMessenger)
    urlEventChannel.setStreamHandler(self)

    let brightnessChannel = FlutterMethodChannel(
      name: FushiChannelName.screenBrightness,
      binaryMessenger: binaryMessenger)
    brightnessChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "getBrightness":
        // UIScreen.brightness is 0...1; main-thread read.
        result(Double(UIScreen.main.brightness))
      case "setBrightness":
        guard let value = call.arguments as? NSNumber else {
          result(FlutterError(
            code: "INVALID_ARG",
            message: "setBrightness requires a number 0..1",
            details: nil))
          return
        }
        let clamped = max(0.0, min(1.0, value.doubleValue))
        UIScreen.main.brightness = CGFloat(clamped)
        result(nil)
      case "restoreBrightness":
        // The Dart side passes the snapshot it took on entry; write it back.
        // nil means "do not touch" (no snapshot available) — leave as-is.
        if let value = call.arguments as? NSNumber {
          let clamped = max(0.0, min(1.0, value.doubleValue))
          UIScreen.main.brightness = CGFloat(clamped)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 更新落地入口分流（Dart 侧 IosUpdater.resolveDownloadLanding）。iOS 有三条互不
    // 相干的分发链路 —— App Store / TestFlight / GitHub 未签名 ipa 侧载 —— 而「该去
    // 哪儿更新」只由「这份 app 是从哪儿装来的」决定。这里回答的就是这一个事实。
    let updateChannel = FlutterMethodChannel(
      name: FushiChannelName.update,
      binaryMessenger: binaryMessenger)
    updateChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "getInstallSource":
        result(Self.currentInstallSource())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 字体库「浏览系统字体」（四端同一契约，见 Windows system_font_list.cpp /
    // Android MainActivity / macOS AppDelegate）：返回 [{family, supportsJapanese?}]。
    let fontsChannel = FlutterMethodChannel(
      name: FushiChannelName.fonts,
      binaryMessenger: binaryMessenger)
    fontsChannel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "listSystemFonts":
        // UIFont 是 UIKit，族名列表在主线程取；逐族 CoreText 字符集探测放后台。
        Self.listSystemFonts(families: UIFont.familyNames, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    installSystemTransparencyChannel(binaryMessenger: binaryMessenger)
  }

  /// 系统设置「辅助功能 → 显示与文字大小 → 降低透明度」：Dart 侧 `SystemTransparency`
  /// 经 `getReduceTransparency` 读一次，之后由这里在状态变化时推
  /// `reduceTransparencyChanged`（与 Windows / macOS 同一契约）。
  private func installSystemTransparencyChannel(binaryMessenger: FlutterBinaryMessenger) {
    guard systemTransparencyChannel == nil else { return }
    let channel = FlutterMethodChannel(
      name: FushiChannelName.systemTransparency,
      binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "getReduceTransparency":
        result(UIAccessibility.isReduceTransparencyEnabled)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    systemTransparencyChannel = channel
    systemTransparencyObserver = NotificationCenter.default.addObserver(
      forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.systemTransparencyChannel?.invokeMethod(
        "reduceTransparencyChanged",
        arguments: UIAccessibility.isReduceTransparencyEnabled)
    }
  }

  /// `listSystemFonts`：过滤 `.` 开头的私有族，按族名大小写不敏感去重、排序，
  /// 后台逐族判日文覆盖，回主线程交结果。判不出覆盖的族省略 `supportsJapanese`。
  private static func listSystemFonts(
    families: [String], result: @escaping FlutterResult
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      let sorted = families
        .filter { !$0.isEmpty && !$0.hasPrefix(".") }
        .sorted { $0.caseInsensitiveCompare($1) == .orderedAscending }
      var seen = Set<String>()
      var entries: [[String: Any]] = []
      for family in sorted {
        guard seen.insert(family.lowercased()).inserted else { continue }
        var entry: [String: Any] = ["family": family]
        if let japanese = Self.fontFamilySupportsJapanese(family) {
          entry["supportsJapanese"] = japanese
        }
        entries.append(entry)
      }
      DispatchQueue.main.async { result(entries) }
    }
  }

  /// 该族的常规字形自身（不含系统回退）是否同时覆盖 U+3042「あ」与 U+6F22「漢」。
  /// 按族名描述符解析；若 CoreText 解析到的不是这个族（回退到了默认字体），返回 nil
  /// 表示「判不出」，而不是把回退字体的覆盖冒充成它的。
  private static func fontFamilySupportsJapanese(_ family: String) -> Bool? {
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [kCTFontFamilyNameAttribute as String: family] as CFDictionary)
    let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
    let resolvedFamily = CTFontCopyFamilyName(font) as String
    guard resolvedFamily.caseInsensitiveCompare(family) == .orderedSame else {
      return nil
    }
    let charset = CTFontCopyCharacterSet(font) as CharacterSet
    let kana: Unicode.Scalar = "\u{3042}"
    let kanji: Unicode.Scalar = "\u{6F22}"
    return charset.contains(kana) && charset.contains(kanji)
  }

  override func application(
    _ application: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey : Any] = [:]
  ) -> Bool {
    deliverUrl(url.absoluteString)
    let handled = super.application(application, open: url, options: options)
    return handled || url.scheme == "fushi"
  }

  private static let appShortcutTypePrefix = "app.fushi.reader.shortcut."

  private static func appShortcutType(_ id: String) -> String {
    return appShortcutTypePrefix + id
  }

  private static func appShortcutSymbol(_ id: String) -> String {
    switch id {
    case "lookup": return "magnifyingglass"
    case "books": return "book"
    case "manga": return "photo.on.rectangle"
    case "video": return "film"
    default: return "app"
    }
  }

  /// 把快捷方式点击交给 Dart。返回 false = 不是本 app 发布的快捷方式。
  @discardableResult
  func deliverShortcut(_ item: UIApplicationShortcutItem) -> Bool {
    guard item.type.hasPrefix(Self.appShortcutTypePrefix) else { return false }
    let url = (item.userInfo?["url"] as? String)
      ?? "fushi://shortcut/" + item.type.dropFirst(Self.appShortcutTypePrefix.count)
    deliverUrl(url)
    return true
  }

  func deliverUrl(_ url: String) {
    if let sink = urlEventSink {
      sink(url)
    } else {
      initialUrl = url
    }
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    urlEventSink = events
    if let url = initialUrl {
      events(url)
      initialUrl = nil
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    urlEventSink = nil
    return nil
  }

  /// 读取 AnkiMobile 经系统剪贴板回传的 `infoForAdding` JSON（BUG-2150）。
  ///
  /// 前置条件不是「URL 回调到了」，而是「app 真的 active 了」：iOS 只允许**前台活跃**
  /// 的 app 读别的 app 写进通用剪贴板的内容，iOS 16+ 还要为此弹一次系统「允许粘贴」
  /// 确认，而这个弹窗只有 active 的 app 能呈现。AnkiMobile 的
  /// `x-success=fushi://ankiFetch` 把我们拉回前台时，系统的调用顺序是
  /// `willEnterForeground` → `application(_:open:)` → `didBecomeActive`，也就是说
  /// URL 回调整个跑在 `.inactive` 阶段。旧实现就在这一刻直接读剪贴板，必然拿到 nil，
  /// 用户看到的却是「剪贴板上没有 AnkiMobile 配置」——一句与事实无关的错误。
  ///
  /// 非 active 时挂一次性 `didBecomeActiveNotification` 观察者，等真正活跃后再读；
  /// 万一始终等不到（用户又切走了），超时后**不读**、如实报 `notActive`，而不是
  /// 无限挂起让 Dart 侧的 Future 永不完成。
  ///
  /// 超时后不能"尽力读一次"：非 active 下 `data(forPasteboardType:)` 必然返回 nil，
  /// 而 `contains(pasteboardTypes:)` 仍看得见类型（只查元数据），于是三态判定会落到
  /// `denied` —— 把「app 还没回到前台」谎报成「iOS 拒绝了粘贴」，用户被指去改一个
  /// 根本没出问题的权限。这正是 BUG-2150 要消灭的那类误导诊断。
  private static func consumeAnkiMobilePasteboard(result: @escaping FlutterResult) {
    if UIApplication.shared.applicationState == .active {
      result(readAnkiMobilePasteboard())
      return
    }

    var observer: NSObjectProtocol? = nil
    var timeout: DispatchWorkItem? = nil
    var finished = false
    // FlutterResult 必须恰好回调一次：两条路径（变 active / 超时）共用这道闸门。
    // `becameActive` 决定读不读剪贴板——超时那条路径下 app 仍非 active，读出来的
    // 三态没有意义（必落 denied），只能如实报 notActive。
    let finish = { (becameActive: Bool) in
      guard !finished else { return }
      finished = true
      timeout?.cancel()
      if let observer = observer {
        NotificationCenter.default.removeObserver(observer)
      }
      guard becameActive else {
        result(["status": "notActive"])
        return
      }
      result(readAnkiMobilePasteboard())
    }

    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { _ in finish(true) }

    let work = DispatchWorkItem { finish(false) }
    timeout = work
    DispatchQueue.main.asyncAfter(
      deadline: .now() + ankiMobilePasteboardActiveTimeout,
      execute: work)
  }

  /// 三态读取（BUG-2150）。这三种情形用户的下一步动作完全不同，压成一句
  /// 「剪贴板上没有 AnkiMobile 配置」只会把人带进死路：
  /// - `ok`：读到 JSON，按官方手册取走后清空剪贴板；
  /// - `denied`：剪贴板上**确实有** AnkiMobile 写的数据，但系统不让读——用户选了
  ///   「不允许粘贴」，或此刻根本弹不出确认；
  /// - `empty`：AnkiMobile 压根没写，通常是用户没在 AnkiMobile 里同意那次请求。
  ///
  /// `contains(pasteboardTypes:)` 只查元数据、不访问内容，不会触发粘贴确认弹窗，
  /// 因此可以拿它把 `denied` 和 `empty` 分开。
  /// 「类型在但内容为空」归 `empty`：那是我们自己取走后写回的空 Data（重复消费同一次
  /// 回调时会撞上），不是被拒绝。
  private static func readAnkiMobilePasteboard() -> [String: Any] {
    let data = UIPasteboard.general.data(
      forPasteboardType: ankiMobilePasteboardType)
    if let data = data, !data.isEmpty,
      let json = String(data: data, encoding: .utf8), !json.isEmpty
    {
      // 官方手册要求取走后清空剪贴板。
      UIPasteboard.general.setData(
        Data(),
        forPasteboardType: ankiMobilePasteboardType)
      return ["status": "ok", "json": json]
    }
    if data != nil {
      return ["status": "empty"]
    }
    let hasType = UIPasteboard.general.contains(
      pasteboardTypes: [ankiMobilePasteboardType])
    return ["status": hasType ? "denied" : "empty"]
  }

  private func beginAnkiMobileMediaBackgroundTask() {
    endAnkiMobileMediaBackgroundTask()
    ankiMobileMediaBackgroundTask = UIApplication.shared.beginBackgroundTask(
      withName: "AnkiMobile media import"
    ) { [weak self] in
      self?.endAnkiMobileMediaBackgroundTask()
    }
  }

  private func endAnkiMobileMediaBackgroundTask() {
    guard ankiMobileMediaBackgroundTask != .invalid else { return }
    let task = ankiMobileMediaBackgroundTask
    ankiMobileMediaBackgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(task)
  }
}

/// MetricKit 崩溃诊断订阅（iOS 14+；本工程最低 15.1，iOS 15 起系统在下次启动后交付上次
/// 的诊断）。每条 `MXCrashDiagnostic` 的 JSON 落到 `Library/Application Support/logs/metrickit/`
/// （与 Dart `AppPaths.diagnosticsDirectory` 同一目录；Documents 是「文件」App 可见的导入收件箱，
/// 拍板台 nLXhu0d7gV，诊断不能放那里），由 Dart `previous_exit_log.dart` 摘要
/// （异常类型 / 信号 / 终止原因 / 崩溃线程前若干帧）进错误日志后删除。单条截到 256 KB，
/// 目录只留最近 10 条，不让诊断无界堆积。
final class FushiCrashDiagnostics: NSObject, MXMetricManagerSubscriber {
  static let shared = FushiCrashDiagnostics()

  private static let maxBytes = 256 * 1024
  private static let maxFiles = 10

  func start() {
    MXMetricManager.shared.add(self)
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    guard
      let support = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
      ).first
    else { return }
    let dir = support.appendingPathComponent("logs", isDirectory: true)
      .appendingPathComponent("metrickit", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        var data = crash.jsonRepresentation()
        if data.count > FushiCrashDiagnostics.maxBytes {
          // BUG-4102：超限的几乎总是「全部线程」的调用树（内存耗尽时几十条线程各一棵），而 Dart
          // 摘要（previous_exit_log.dart summarizeMetricKitCrash）只读崩溃线程那一棵。先只丢别的
          // 线程；只剩崩溃线程仍超限才退到元数据——以前一超限就整棵丢，崩溃线程与机型 / 系统 /
          // 构建号一起没了，报告只剩「app=x(null) os=null device=null」。
          if let slim = FushiCrashDiagnostics.attributedThreadOnly(data),
            slim.count <= FushiCrashDiagnostics.maxBytes
          {
            data = slim
          } else {
            let md = crash.metaData
            let meta: [String: Any] = [
              "appVersion": crash.applicationVersion,
              "appBuildVersion": md.applicationBuildVersion,
              "osVersion": md.osVersion,
              "deviceType": md.deviceType,
              "platformArchitecture": md.platformArchitecture,
              "exceptionType": crash.exceptionType?.intValue ?? -1,
              "exceptionCode": crash.exceptionCode?.intValue ?? -1,
              "signal": crash.signal?.intValue ?? -1,
              "terminationReason": crash.terminationReason ?? "",
              "virtualMemoryRegionInfo": crash.virtualMemoryRegionInfo ?? "",
              "callStackTreeDropped": data.count,
            ]
            data =
              (try? JSONSerialization.data(withJSONObject: ["diagnosticMetaData": meta]))
              ?? Data()
          }
        }
        let stamp = Int(payload.timeStampEnd.timeIntervalSince1970 * 1000)
        let name = "crash-\(stamp)-\(UUID().uuidString.prefix(8)).json"
        try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
      }
    }
    prune(dir)
  }

  /// 只留崩溃线程（`threadAttributed == true`）的调用树，其余线程丢掉，并记下丢了几条
  /// （`callStacksDropped`）；元数据原样保留。解析不了返回 nil。
  static func attributedThreadOnly(_ data: Data) -> Data? {
    guard var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      var tree = root["callStackTree"] as? [String: Any],
      let stacks = tree["callStacks"] as? [[String: Any]]
    else { return nil }
    let kept = stacks.filter { ($0["threadAttributed"] as? Bool) == true }
    tree["callStacks"] = kept
    tree["callStacksDropped"] = stacks.count - kept.count
    root["callStackTree"] = tree
    return try? JSONSerialization.data(withJSONObject: root)
  }

  private func prune(_ dir: URL) {
    guard
      let files = try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil)
    else { return }
    let sorted = files.filter { $0.pathExtension == "json" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    if sorted.count <= FushiCrashDiagnostics.maxFiles { return }
    for url in sorted.prefix(sorted.count - FushiCrashDiagnostics.maxFiles) {
      try? FileManager.default.removeItem(at: url)
    }
  }
}

/// BUG-4072：告诉 Dart 本次跑 `main()` 的引擎有没有界面。系统后台拉起（BGTask
/// `app.fushi.feedback-reply-check`、后台刷新、推送、音频）时引擎照样跑 `main()`，但收不到
/// 前台生命周期；会话标记据此记 `headless`，进程之后在后台被回收不再判成「启动即闪退」。
/// 判据偏向「有界面」：app 不在后台，或已有前台（含 foregroundInactive）场景，都算有界面——
/// 宁可把无界面误记成有界面（退回旧行为），也不把真正的启动闪退记成无界面。
/// 通道契约：packages/fushi_launch_presence/lib/fushi_launch_presence.dart。
enum FushiLaunchPresence {
  static let channelName = "app.fushi.reader/launch_presence"

  static func register(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "query" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(query())
    }
  }

  static func query() -> [String: Any] {
    let app = UIApplication.shared
    let state: String
    switch app.applicationState {
    case .active: state = "active"
    case .inactive: state = "inactive"
    case .background: state = "background"
    @unknown default: state = "unknown"
    }
    let foregroundScene = app.connectedScenes.contains {
      $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
    }
    let hasUi = app.applicationState != .background || foregroundScene
    return [
      "hasUi": hasUi,
      "detail":
        "applicationState=\(state) scenes=\(app.connectedScenes.count) foregroundScene=\(foregroundScene)",
    ]
  }
}

/// 冷启动原生段计时：进程创建到 Dart `main()` 之前，UIKit 启动 / 引擎装配各花了多久。
/// Dart 侧（lib/src/startup/startup_timeline.dart）在首页画出来之后经
/// `app.fushi.reader/startup_trace` 取一次，和它自己的阶段拼成一行写进诊断日志。
/// 时间一律是 Unix epoch 微秒（墙钟），这样才能和 Dart 的 `DateTime.now()` 对上。
enum FushiStartupTrace {
  private static let lock = NSLock()
  private static var marks: [[Any]] = []

  /// 记「`name` 这一段刚结束」。任何线程可调。
  static func mark(_ name: String) {
    let nowMicros = Int64(Date().timeIntervalSince1970 * 1_000_000)
    lock.lock()
    marks.append([name, nowMicros])
    lock.unlock()
  }

  /// 进程创建时刻（epoch 微秒），取自内核的进程表；取不到返回 0（Dart 侧按「没有原生段」处理）。
  private static func processStartMicros() -> Int64 {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
      return 0
    }
    let start = info.kp_proc.p_starttime
    return Int64(start.tv_sec) * 1_000_000 + Int64(start.tv_usec)
  }

  static func register(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: FushiChannelName.startupTrace, binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      lock.lock()
      let snapshot = marks
      lock.unlock()
      let payload: [String: Any] = [
        "processStartMicros": processStartMicros(),
        "marks": snapshot,
      ]
      result(payload)
    }
  }
}

/// `app.fushi.reader/lookup_ime` 的 iOS 实现（方法表由通道清单生成）。
extension AppDelegate: FushiLookupImeMethodHandler {
  func lookupImeSetLanguage(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let tag = call.arguments as? String
    LookupImeLanguage.desiredLanguage = (tag?.isEmpty ?? true) ? nil : tag
    result(nil)
  }

  func lookupImeProbe(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    // 探针：分辨「属性压根没被调用」和「被调用了但系统没采纳返回值」——
    // 这两种失败的修法完全不同（见 LookupImeLanguage 的类注释）。
    result([
      "installed": lookupImeInstalled,
      "desired": LookupImeLanguage.desiredLanguage ?? "",
      "resolveCount": LookupImeLanguage.resolveCount,
      "lastResolved": LookupImeLanguage.lastResolved ?? "",
      "activeInputModes": UITextInputMode.activeInputModes.compactMap {
        $0.primaryLanguage
      },
    ])
  }
}
