import ApplicationServices
import Cocoa
import CoreText
import FlutterMacOS
import macos_window_utils

@main
class AppDelegate: FlutterAppDelegate, FlutterStreamHandler {
  private var activeSecurityScopedURLs: [String: URL] = [:]
  private var pendingSourceUrls: [String] = []
  private var sourceUrlEventSink: FlutterEventSink?
  private var globalLookupOverlay: GlobalLookupOverlayController?
  private var desktopFloatingBall: DesktopFloatingBallController?
  private var floatingLyric: FloatingLyricController?
  /// Dart 最后一次表达的查词输入法语言。app 重新回到前台时按它再切回去——否则
  /// 用户 Cmd-Tab 出去一趟回来，查词页面还开着但输入法已经不是他选的那个了。
  private var desiredLookupImeTag: String?
  /// 系统「降低透明度」订阅（`app.fushi/system_transparency`）。强引用 channel 与
  /// observer token，进程内只装一次。
  private var systemTransparencyChannel: FlutterMethodChannel?
  private var systemTransparencyObserver: NSObjectProtocol?

  /// ⚠️ 这些 override 里**不许调 `super.`**：`FlutterAppDelegate` 是纯 ObjC 的
  /// `NSObject <NSApplicationDelegate, FlutterAppLifecycleProvider>`，它只实现了
  /// `applicationWillFinishLaunching:` / `application:openURLs:` /
  /// `applicationShouldTerminate:` 三个（见 FlutterAppDelegate.mm，方法表里就这 16 条）。
  /// 其余 `NSApplicationDelegate` 方法它是**协议声明**、没有实现——`super.applicationDidBecomeActive(_:)`
  /// 走 `objc_msgSendSuper2` 在父类找不到方法，就落到转发 → `-[AppDelegate
  /// applicationDidBecomeActive:]: unrecognized selector` 的 NSInvalidArgumentException。
  /// 插件生命周期事件也不需要我们转发：`FlutterAppLifecycleRegistrar` 自己就是
  /// `NSApplicationDidBecomeActiveNotification` 等通知的观察者（FlutterAppLifecycleDelegate.mm），
  /// 注册到它的插件照常收到事件。
  override func applicationDidResignActive(_ notification: Notification) {
    // 离开前台就把用户的输入法放回去：切的是系统全局输入源，留着会漏到别的 app。
    LookupImeLanguage.restore()
  }

  override func applicationDidBecomeActive(_ notification: Notification) {
    // 上面那条 super 抛异常时这一行永远执行不到（异常在 super 就抛了），所以
    // 「切回前台恢复查词输入法」此前从来没生效过——BUG-3856 的连带症状。
    if let tag = desiredLookupImeTag {
      LookupImeLanguage.setLanguage(tag)
    }
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    (mainFlutterWindow as? MainFlutterWindow)?.hideForStartupPresentation()
    if let windowController =
        mainFlutterWindow?.contentViewController as? MacOSWindowUtilsViewController {
      let controller = windowController.flutterViewController
      // 系统自带 OCR（Vision）。与 iOS 侧同一份实现（apple/FushiSystemOcr.swift）。
      FushiSystemOcr.register(binaryMessenger: controller.engine.binaryMessenger)
      // 系统语音转录（macOS 26 的 SpeechAnalyzer）；与 iOS 同一份实现。
      FushiSpeechTranscriber.register(
        binaryMessenger: controller.engine.binaryMessenger)
      // 复制图片到剪贴板（视频截图 / 阅读器内联图）。与 iOS 同一份实现，
      // 方法名与入参逐字对齐 Windows 那份 CF_DIB 实现。
      FushiClipboardImage.register(
        binaryMessenger: controller.engine.binaryMessenger)
      // ASS 缺字体回退查询（CoreText 版 libass get_fallback，见
      // FushiSubtitleFontFallback.swift；与 Windows / Linux 同一契约）。
      FushiSubtitleFontFallback.register(
        binaryMessenger: controller.engine.binaryMessenger)
      // Apple Music 官方集成（MusicKit，macOS 14+ 才能整曲播放）。与 iOS 同一份实现。
      FushiAppleMusic.register(
        binaryMessenger: controller.engine.binaryMessenger)
      // 上锁作品解锁的系统验证（Touch ID / 登录密码）。与 iOS 同一份实现。
      FushiDeviceOwnerAuth.register(
        binaryMessenger: controller.engine.binaryMessenger)
      // 桌面 / 通知中心小组件快照 + 菜单栏播放条（Live Activity 的 macOS 对应物）。
      // 与 iOS 同一份实现（apple/HomeWidgets/FushiHomeWidgets.swift）。
      FushiHomeWidgets.shared.install(
        binaryMessenger: controller.engine.binaryMessenger)
      // 查词浮层的真模糊背衬：WebView 下方的 NSVisualEffectView 平台视图
      // （apple/FushiNativeMaterialView.swift，Dart 侧 fushi_native_material.dart）。
      FushiNativeMaterial.register(
        with: controller.registrar(forPlugin: "FushiNativeMaterial"))
      let startupWindowChannel = FlutterMethodChannel(
        name: FushiChannelName.window,
        binaryMessenger: controller.engine.binaryMessenger)
      // 方法表由通道清单生成（FushiChannelNames.swift）：清单外的方法一律
      // FlutterMethodNotImplemented，清单里的方法缺实现编译不过。
      startupWindowChannel.setMethodCallHandler(
        FushiChannelMethod.Window.dispatch(to: self))

      let sourceUrlChannel = FlutterEventChannel(
        name: FushiChannelName.sourceUrls,
        binaryMessenger: controller.engine.binaryMessenger)
      sourceUrlChannel.setStreamHandler(self)
      let channel = FlutterMethodChannel(
        name: FushiChannelName.dataRootAccess,
        binaryMessenger: controller.engine.binaryMessenger)
      channel.setMethodCallHandler { [weak self] call, result in
        self?.handleDataRootAccess(call, result: result)
      }

      // TODO-1030 M1 -- macOS Accessibility (AX) foreground-selection context
      // capture channel. Symmetric to the Windows UIA channel of the same name
      // (windows/runner/flutter_window.cpp RegisterForegroundSelectionChannel):
      // Dart (selection_capture_ffi.dart) calls `captureContext` when the global
      // lookup pref opts into context capture, and reuses the shared pure-Dart
      // sentence trimmer. A failure returns null so Dart falls back to the
      // clipboard capture (never break the existing lookup path).
      let foregroundSelectionChannel = FlutterMethodChannel(
        name: FushiChannelName.foregroundSelection,
        binaryMessenger: controller.engine.binaryMessenger)
      foregroundSelectionChannel.setMethodCallHandler { call, result in
        AppDelegate.handleForegroundSelection(call, result: result)
      }

      // BUG-2508 真机取证钩子（只在 FUSHI_TEST_INPUT 环境变量存在时注册，生产
      // 启动零暴露）：把真实 NSEvent（mouseMoved / flagsChanged / 点击）送进本窗口，
      // 供 integration_test/macos_reader_shift_hover_itest.dart 驱动。ssh 起的进程
      // 没有辅助功能授权、CGEvent 投不进 WindowServer；进程内合成的 mouseMoved 经
      // NSApp.postEvent / sendEvent 也到不了 tracking area owner（AppKit 只给
      // WindowServer 产生的事件派 tracking area），故 hover 用 "flutter" 模式直接交
      // FlutterViewController——从那往下（修饰键同步、Flutter hover、MouseRegion、JS
      // selectText、真弹窗）全是真路径。点击与 flagsChanged 走 postEvent 即可到达。
      if ProcessInfo.processInfo.environment["FUSHI_TEST_INPUT"] != nil {
        let testInputChannel = FlutterMethodChannel(
          name: FushiChannelName.testInput,
          binaryMessenger: controller.engine.binaryMessenger)
        testInputChannel.setMethodCallHandler { [weak self] call, result in
          self?.handleTestInput(call, result: result)
        }
      }
      // App-external global lookup overlay (macOS counterpart of the Windows
      // GlobalLookupWindow + RegisterGlobalLookupChannel): same
      // `app.fushi.reader/global_lookup` MethodChannel contract, hosted by a
      // non-activating NSPanel + WKWebView. See GlobalLookupOverlay.swift.
      globalLookupOverlay = GlobalLookupOverlayController(
        binaryMessenger: controller.engine.binaryMessenger
      ) { [weak self] in self?.mainFlutterWindow }

      // 应用外悬浮球（与 Android / iOS 同名通道 app.fushi.reader/floating_ball）：
      // 原生只画球与按钮列、报点击与位置，动作全在 Dart 执行。见
      // FushiDesktopFloatingBall.swift 与 docs/specs/2026-09-30-desktop-system-floating-ball.md。
      desktopFloatingBall = DesktopFloatingBallController(
        binaryMessenger: controller.engine.binaryMessenger)

      // 有声书悬浮字幕 / 音乐桌面歌词（与 Android FloatingLyricService、Windows
      // floating_lyric_window.cpp 同名通道 app.fushi.reader/floating_lyric）：置顶、
      // 不抢前台的 NSPanel。见 FushiFloatingLyric.swift。
      floatingLyric = FloatingLyricController(
        binaryMessenger: controller.engine.binaryMessenger)

      // 查词输入框的输入法语言。macOS 的输入源是系统全局状态，所以除了「切过去」
      // 还必须「切回来」——页面走掉时 Dart 发 null，app 失去前台时我们自己还原
      // （见 applicationDidResignActive）。
      let lookupImeChannel = FlutterMethodChannel(
        name: FushiChannelName.lookupIme,
        binaryMessenger: controller.engine.binaryMessenger)
      lookupImeChannel.setMethodCallHandler(
        FushiChannelMethod.LookupIme.dispatch(to: self))

      // 字体库「浏览系统字体」（四端同一契约，见 Windows system_font_list.cpp /
      // Android MainActivity / iOS AppDelegate）：返回 [{family, supportsJapanese?}]。
      let fontsChannel = FlutterMethodChannel(
        name: FushiChannelName.fonts,
        binaryMessenger: controller.engine.binaryMessenger)
      fontsChannel.setMethodCallHandler { call, result in
        switch call.method {
        case "listSystemFonts":
          // NSFontManager 是 AppKit，族名列表在主线程取；逐族 CoreText 探测放后台。
          AppDelegate.listSystemFonts(
            families: NSFontManager.shared.availableFontFamilies, result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }

      installSystemTransparencyChannel(binaryMessenger: controller.engine.binaryMessenger)
    } else {
      NSLog("[Fushi] macOS Flutter controller unavailable; custom channels were not registered")
    }
    // 不调 super：FlutterAppDelegate 没实现 applicationDidFinishLaunching:（见本类
    // applicationDidBecomeActive 上的说明）。
  }

  /// 系统设置「辅助功能 → 显示 → 降低透明度」：Dart 侧 `SystemTransparency`
  /// 经 `getReduceTransparency` 读一次，之后由这里在辅助显示选项变化时推
  /// `reduceTransparencyChanged`（与 Windows / iOS 同一契约）。
  private func installSystemTransparencyChannel(binaryMessenger: FlutterBinaryMessenger) {
    guard systemTransparencyChannel == nil else { return }
    let channel = FlutterMethodChannel(
      name: FushiChannelName.systemTransparency,
      binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getReduceTransparency":
        result(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    systemTransparencyChannel = channel
    var lastValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    systemTransparencyObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      // 该通知覆盖对比度 / 减少动态效果等全部辅助显示选项，按值去重只推透明度变化。
      let value = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      guard value != lastValue else { return }
      lastValue = value
      self?.systemTransparencyChannel?.invokeMethod("reduceTransparencyChanged", arguments: value)
    }
  }

  // BUG-2508 真机取证钩子（FUSHI_TEST_INPUT 门控）。坐标口径：Flutter 逻辑坐标
  // （窗口内容视图左上角为原点，y 向下），这里翻成 AppKit 的 locationInWindow
  // （左下角原点）。事件带真实 windowNumber。
  private func handleTestInput(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let window = mainFlutterWindow else {
      result(FlutterError(code: "no_window", message: "main window unavailable", details: nil))
      return
    }
    let args = call.arguments as? [String: Any] ?? [:]
    let shift = (args["shift"] as? Bool) ?? false
    // 真实 HID 事件的 Shift 同时带通用位 0x20000 与左 Shift 设备位 0x2；Flutter 嵌入层
    // 在每个鼠标事件上按设备位同步修饰键，鼠标事件少了 0x2 会被判成「左 Shift 抬起」。
    let flags = NSEvent.ModifierFlags(rawValue: shift ? 0x20002 : 0)
    let now = ProcessInfo.processInfo.systemUptime
    switch call.method {
    case "resize":
      let w = (args["w"] as? Double) ?? 600
      let h = (args["h"] as? Double) ?? 800
      var frame = window.frame
      frame.size = NSSize(width: w, height: h)
      window.setFrame(frame, display: true)
      result(["w": window.contentView?.bounds.width ?? 0])
    case "imeMarked", "imeCommit", "imeUnmark":
      // 模拟 IMK 输入法对「当前输入上下文的 client」的调用（输入法只认第一响应者
      // 的 inputContext）。first responder 不是文本 client 时如实回报。
      let responder = window.firstResponder
      guard let client = (responder as? NSView)?.inputContext?.client else {
        result(["ok": false, "firstResponder": AppDelegate.responderName(responder)])
        return
      }
      let text = (args["text"] as? String) ?? ""
      switch call.method {
      case "imeMarked":
        let len = (text as NSString).length
        client.setMarkedText(text, selectedRange: NSRange(location: len, length: 0),
          replacementRange: NSRange(location: NSNotFound, length: 0))
      case "imeCommit":
        client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
      default:
        client.unmarkText()
      }
      result(["ok": true, "firstResponder": AppDelegate.responderName(responder),
              "markedRange": NSStringFromRange(client.markedRange())])
    case "activate":
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      window.acceptsMouseMovedEvents = true
      let content = window.contentView?.bounds ?? .zero
      result([
        "isKey": window.isKeyWindow,
        "isMain": window.isMainWindow,
        "isActive": NSApp.isActive,
        "windowNumber": window.windowNumber,
        "contentWidth": content.width,
        "contentHeight": content.height,
        "firstResponder": AppDelegate.responderName(window.firstResponder),
      ])
    case "mouseMove":
      let x = (args["x"] as? Double) ?? 0
      let y = (args["y"] as? Double) ?? 0
      let contentHeight = window.contentView?.bounds.height ?? 0
      let location = NSPoint(x: x, y: contentHeight - y)
      guard let event = NSEvent.mouseEvent(
        with: .mouseMoved, location: location, modifierFlags: flags, timestamp: now,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
        pressure: 0)
      else {
        result(FlutterError(code: "event", message: "mouseMoved construction failed", details: nil))
        return
      }
      deliverTestEvent(event, mode: (args["mode"] as? String) ?? "post")
      // AppKit 的 hitTest 与 WebKit WKMouseTrackingObserver 用的是同一条命中链：
      // 回报该点命中的 NSView 及其祖先链，作「这一点 WKWebView 是不是最顶视图」的直接证据。
      var chain: [String] = []
      if let content = window.contentView,
         let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location) {
        var v: NSView? = hit
        while let cur = v { chain.append(String(describing: type(of: cur))); v = cur.superview }
      }
      result(["hit": chain.first ?? "nil", "chain": chain.joined(separator: " < ")])
    case "click":
      // 真 NSEvent 左键按下/抬起（同 mouseMove 的坐标口径），判「点击这条路
      // 到不到 WKWebView」——DropTarget 盖顶时 mouseDown 的去向就是 AppKit 的真实去向。
      let x = (args["x"] as? Double) ?? 0
      let y = (args["y"] as? Double) ?? 0
      let contentHeight = window.contentView?.bounds.height ?? 0
      let location = NSPoint(x: x, y: contentHeight - y)
      guard let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: location, modifierFlags: flags, timestamp: now,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: 1),
        let up = NSEvent.mouseEvent(
        with: .leftMouseUp, location: location, modifierFlags: flags, timestamp: now + 0.05,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: 0)
      else {
        result(FlutterError(code: "event", message: "click construction failed", details: nil))
        return
      }
      let mode = (args["mode"] as? String) ?? "post"
      deliverTestEvent(down, mode: mode)
      deliverTestEvent(up, mode: mode)
      result(["firstResponder": AppDelegate.responderName(window.firstResponder)])
    case "dumpViews":
      // FlutterView 的子视图（z 序自底向上）及 frame，判平台视图 / DropTarget 层序。
      var lines: [String] = []
      func walk(_ v: NSView, _ depth: Int) {
        let f = v.frame
        lines.append(String(repeating: "  ", count: depth)
          + "\(type(of: v)) frame=(\(Int(f.origin.x)),\(Int(f.origin.y)) \(Int(f.width))x\(Int(f.height)))"
          + (v.isHidden ? " hidden" : ""))
        if depth < 9 { for c in v.subviews { walk(c, depth + 1) } }
      }
      if let content = window.contentView { walk(content, 0) }
      result(["views": lines.joined(separator: "\n")])
    case "flagsChanged":
      // Flutter macOS 嵌入层按**设备相关位**分左右 Shift（左 Shift = 0x2，与通用
      // NSEventModifierFlagShift 0x20000 并存，真实 HID 事件两位都带）；只给 0x20000
      // 引擎会判成「左 Shift 抬起」。CGEvent 构造不可用：NSEvent.characters 对
      // CGEvent 来源的 flagsChanged 会抛，卡死 FlutterKeyboardManager 的事件队列。
      guard let event = NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: now,
        windowNumber: window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)
      else {
        result(FlutterError(code: "event", message: "flagsChanged construction failed", details: nil))
        return
      }
      deliverTestEvent(event, mode: (args["mode"] as? String) ?? "post")
      result([
        "firstResponder": AppDelegate.responderName(window.firstResponder),
        "flags": event.modifierFlags.rawValue,
        "keyCode": event.keyCode,
      ])
    case "key":
      // 真 NSEvent 键盘按下/抬起（经 NSApp.postEvent，走 sendEvent → key equivalent /
      // 菜单 → first responder 的真实派发链），供快捷键在 macOS 上的可达性取证。
      // flags 带设备位（同 flagsChanged 的口径）：cmd 0x100008 / shift 0x20002 /
      // alt 0x80020 / ctrl 0x40001。
      let keyCode = UInt16((args["keyCode"] as? Int) ?? 0)
      let chars = (args["chars"] as? String) ?? ""
      let ignoring = (args["ignoring"] as? String) ?? chars
      var raw: UInt = 0
      if (args["cmd"] as? Bool) ?? false { raw |= 0x100008 }
      if shift { raw |= 0x20002 }
      if (args["alt"] as? Bool) ?? false { raw |= 0x80020 }
      if (args["ctrl"] as? Bool) ?? false { raw |= 0x40001 }
      let keyFlags = NSEvent.ModifierFlags(rawValue: raw)
      guard let down = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: keyFlags, timestamp: now,
        windowNumber: window.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode),
        let up = NSEvent.keyEvent(
        with: .keyUp, location: .zero, modifierFlags: keyFlags, timestamp: now + 0.03,
        windowNumber: window.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode)
      else {
        result(FlutterError(code: "event", message: "key construction failed", details: nil))
        return
      }
      let mode = (args["mode"] as? String) ?? "post"
      let before = AppDelegate.responderName(window.firstResponder)
      deliverTestEvent(down, mode: mode)
      deliverTestEvent(up, mode: mode)
      result([
        "firstResponderBefore": before,
        "firstResponder": AppDelegate.responderName(window.firstResponder),
      ])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func responderName(_ r: NSResponder?) -> String {
    guard let r = r else { return "nil" }
    return String(describing: type(of: r))
  }

  /// "post" = 进 NSApp 事件队列（经 run loop 的 nextEvent → sendEvent）；
  /// "send" = 直接 NSApp.sendEvent；"window" = window.sendEvent。
  /// "flutter" = 直接交给 FlutterViewController（AppKit 只把 WindowServer 产生的
  /// mouseMoved 派给 tracking area owner，进程内合成的到不了那一跳；从 VC 往下——
  /// 修饰键同步、Flutter hover、MouseRegion、JS selectText、真弹窗——全是真路径）。
  private func deliverTestEvent(_ event: NSEvent, mode: String) {
    switch mode {
    case "send": NSApp.sendEvent(event)
    case "window": event.window?.sendEvent(event)
    case "flutter":
      guard let vc = (mainFlutterWindow?.contentViewController
        as? MacOSWindowUtilsViewController)?.flutterViewController else { return }
      switch event.type {
      case .mouseMoved: vc.mouseMoved(with: event)
      case .flagsChanged: vc.flagsChanged(with: event)
      case .leftMouseDown: vc.mouseDown(with: event)
      case .leftMouseUp: vc.mouseUp(with: event)
      case .keyDown: vc.keyDown(with: event)
      case .keyUp: vc.keyUp(with: event)
      default: NSApp.sendEvent(event)
      }
    default: NSApp.postEvent(event, atStart: false)
    }
  }

  /// 交给 Dart（`source_urls` 事件流 → `handleIncomingUrl`）的 `fushi://` host：卡片出处
  /// 回跳、互联配对链接（扫码 / NFC / 系统相机）、快捷方式、主屏小组件 / 菜单栏播放条、排行榜分享页的「在 Fushi 中打开」、官网年度总结页、浏览器扩展「在 Fushi 中生成字幕」、查词。
  /// 必须等于 Dart `SourceUrlChannel.routedHosts`（由 `FushiIncomingLinkKind` 派生，
  /// source_url_native_contract_test 钉死）；漏一个，那类链接在 macOS 上就被 super 吞掉、
  /// 到不了 Dart（`pair` 曾经漏过）。OAuth / AnkiMobile 回调不在此列，照旧交给各自的插件（super）。
  static let fushiRoutedUrlHosts: Set<String> = [
    "source", "pair", "shortcut", "widget", "leaderboard", "wrapped", "subtitles",
    "lookup",
  ]

  override func application(_ application: NSApplication, open urls: [URL]) {
    // Launch Services may deliver before the engine/channel exists. Keep routed
    // links until Dart subscribes; other schemes/hosts still reach plugins.
    var remainingUrls: [URL] = []
    for url in urls {
      guard url.scheme?.lowercased() == "fushi",
        let host = url.host?.lowercased(),
        Self.fushiRoutedUrlHosts.contains(host) else {
        remainingUrls.append(url)
        continue
      }
      deliverUrl(url.absoluteString)
    }
    if !remainingUrls.isEmpty {
      super.application(application, open: remainingUrls)
    }
  }

  /// 把一条 Fushi 链接交给 Dart（小组件按钮 / 菜单栏条目也走这里）。
  func deliverUrl(_ url: String) {
    if let sink = sourceUrlEventSink {
      sink(url)
    } else {
      pendingSourceUrls.append(url)
    }
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    sourceUrlEventSink = events
    let pending = pendingSourceUrls
    pendingSourceUrls.removeAll()
    for url in pending {
      events(url)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sourceUrlEventSink = nil
    return nil
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  /// 最近一次退出请求来自系统关机 / 重启 / 注销，而不是用户退出 Fushi。
  private(set) var systemSessionEnding = false

  /// 系统结束会话时给每个 app 发的 quit Apple event 带着原因（`kAEQuitReason`），⌘Q /
  /// 菜单 / Dock 退出没有。只有此刻处在事件处理里才读得到，所以先记下再交给引擎。
  override func applicationShouldTerminate(_ sender: NSApplication)
    -> NSApplication.TerminateReply
  {
    // 'why?'
    let quitReasonKeyword = AEKeyword(0x7768_793F)
    systemSessionEnding =
      NSAppleEventManager.shared().currentAppleEvent?
      .attributeDescriptor(forKeyword: quitReasonKeyword) != nil
    return super.applicationShouldTerminate(sender)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    for url in activeSecurityScopedURLs.values {
      url.stopAccessingSecurityScopedResource()
    }
    activeSecurityScopedURLs.removeAll()
    // 应用外悬浮球的面板随进程收掉。
    desktopFloatingBall?.destroy()
    desktopFloatingBall = nil
    floatingLyric?.destroy()
    floatingLyric = nil
    // 不调 super：FlutterAppDelegate 没实现 applicationWillTerminate:（见
    // applicationDidBecomeActive 上的说明）。
  }

  private func handleDataRootAccess(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let args = call.arguments as? [String: Any] else {
      result(FlutterError(
        code: "bad_args",
        message: "Missing data root access arguments",
        details: nil))
      return
    }

    switch call.method {
    case "createBookmark":
      guard let path = args["path"] as? String, !path.isEmpty else {
        result(FlutterError(code: "bad_path", message: "Missing path", details: nil))
        return
      }
      do {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
          if didStart {
            url.stopAccessingSecurityScopedResource()
          }
        }
        let data = try url.bookmarkData(
          options: [.withSecurityScope],
          includingResourceValuesForKeys: nil,
          relativeTo: nil)
        result(data.base64EncodedString())
      } catch {
        result(FlutterError(
          code: "bookmark_failed",
          message: "Failed to create data root bookmark",
          details: error.localizedDescription))
      }

    case "startAccessingBookmark":
      guard let encoded = args["bookmark"] as? String,
            let data = Data(base64Encoded: encoded) else {
        result(FlutterError(code: "bad_bookmark", message: "Invalid bookmark", details: nil))
        return
      }
      do {
        var stale = false
        let url = try URL(
          resolvingBookmarkData: data,
          options: [.withSecurityScope],
          relativeTo: nil,
          bookmarkDataIsStale: &stale)
        let key = url.path
        if activeSecurityScopedURLs[key] == nil {
          let ok = url.startAccessingSecurityScopedResource()
          guard ok else {
            result(FlutterError(
              code: "access_denied",
              message: "Failed to access security-scoped data root",
              details: key))
            return
          }
          activeSecurityScopedURLs[key] = url
        }
        result(["path": key, "stale": stale])
      } catch {
        result(FlutterError(
          code: "resolve_failed",
          message: "Failed to resolve data root bookmark",
          details: error.localizedDescription))
      }

    default:
      result(FlutterMethodNotImplemented)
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
        if let japanese = AppDelegate.fontFamilySupportsJapanese(family) {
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

  // TODO-1030 M1 -- macOS AX foreground-selection context capture handler.
  // The cross-process Accessibility read can block, so it runs off the main
  // thread and the FlutterResult is completed back on the main (platform)
  // thread. On any miss it replies nil so Dart falls back to the clipboard
  // capture. Static so the channel closure never retains the AppDelegate.
  private static func handleForegroundSelection(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard call.method == "captureContext" else {
      // captureSelection / isAccessibilityTrusted / requestAccessibilityTrust
      // (the clipboard-style fallback + the settings-page permission action)
      // live in SelectionCaptureMac.swift on this same channel.
      if MacSelectionCapture.handle(call, result: result) {
        return
      }
      result(FlutterMethodNotImplemented)
      return
    }
    let args = call.arguments as? [String: Any]
    let maxExpand = (args?["maxExpand"] as? Int) ?? ForegroundSelectionCapture.defaultExpand
    DispatchQueue.global(qos: .userInitiated).async {
      let start = DispatchTime.now()
      let capture = ForegroundSelectionCapture.capture(maxExpand: maxExpand)
      let elapsedMs = Int(
        (DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds) / 1_000_000)
      DispatchQueue.main.async {
        guard let capture = capture else {
          // No AX text / no permission / non-text focus: Dart falls back.
          result(nil)
          return
        }
        // Privacy: never carry body text into logs here; only the map crosses
        // the channel. Offsets are UTF-16 code units (NSString), matching Dart
        // String indexing and the Windows UIA path.
        result([
          "contextText": capture.contextText,
          "selStart": capture.selStart,
          "selLen": capture.selLen,
          "elapsedMs": elapsedMs,
        ])
      }
    }
  }
}

// TODO-1030 M1 -- Accessibility (AX) foreground-selection context capture, the
// macOS counterpart to windows/runner/foreground_selection.cpp. Reads the
// SYSTEM-WIDE focused UI element, its selected text, and the selection range,
// then expands +/- maxExpand characters via the parameterized
// kAXStringForRange attribute to grab the surrounding neighbourhood. The pure
// sentence trimming stays in Dart (sentence_extraction.dart), shared with the
// reader and the Windows path.
//
// FAIL-OPEN CONTRACT: every failure path returns nil (never throws, never
// prompts). Without Accessibility trust (AXIsProcessTrusted() == false) we
// cannot read other apps, so we bail immediately -- no permission dialog from
// this context-only probe, no crash; the caller can use the shared selection
// capture path. Offsets are UTF-16 code units (NSString length), the unit
// Dart String indexing uses.
//
// SANDBOX NOTE (updated 2026-09-14): the app is NOT sandboxed any more (both
// Runner/*.entitlements dropped com.apple.security.app-sandbox for the
// all-platform auto-update, docs/specs/2026-06-04-all-platform-auto-update-
// design.md §5), so cross-process AX reads work as soon as the user grants
// Accessibility trust in System Settings > Privacy & Security. The settings
// page offers that grant via `requestAccessibilityTrust` (SelectionCaptureMac
// .swift); this context-only probe itself still never prompts.
enum ForegroundSelectionCapture {
  // Mirrors kForegroundContextExpand in foreground_selection.h (Windows): the
  // max characters to grab PAST the selection on EACH side. Bounded for privacy
  // (never scrape a whole document) and latency.
  static let defaultExpand: Int = 600

  struct Result {
    let contextText: String
    let selStart: Int
    let selLen: Int
  }

  static func capture(maxExpand: Int) -> Result? {
    // Fail-open gate: no Accessibility trust -> cannot read other apps text.
    // Do NOT prompt here (AXIsProcessTrusted, not the prompting *WithOptions
    // variant) so a hotkey never spawns a permission dialog.
    guard AXIsProcessTrusted() else { return nil }

    let systemWide = AXUIElementCreateSystemWide()
    var focusedRef: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
      let focusedValue = focusedRef,
      CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
    else {
      return nil
    }
    let focused = focusedValue as! AXUIElement

    // The selected text itself (the lookup query). Empty/absent -> nothing to
    // look up, bail so the clipboard fallback can try instead.
    var selTextRef: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        focused, kAXSelectedTextAttribute as CFString, &selTextRef) == .success,
      let selText = selTextRef as? String, !selText.isEmpty
    else {
      return nil
    }
    let selTextLen = (selText as NSString).length

    // The selection range {location, length} inside the focused element text.
    // Without a usable range we still return the bare selection as the whole
    // context (sentence extraction treats it as one sentence).
    var selRangeRef: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        focused, kAXSelectedTextRangeAttribute as CFString, &selRangeRef) == .success,
      let selRangeValue = selRangeRef,
      CFGetTypeID(selRangeValue) == AXValueGetTypeID()
    else {
      return Result(contextText: selText, selStart: 0, selLen: selTextLen)
    }
    var selRange = CFRange()
    guard AXValueGetValue(selRangeValue as! AXValue, .cfRange, &selRange) else {
      return Result(contextText: selText, selStart: 0, selLen: selTextLen)
    }

    // Total character count, to clamp the expansion window to the buffer.
    var total = selRange.location + selRange.length
    var totalRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(
      focused, kAXNumberOfCharactersAttribute as CFString, &totalRef) == .success,
      let n = totalRef as? Int
    {
      total = n
    }

    let clampedExpand = max(0, maxExpand)
    let ctxStart = max(0, selRange.location - clampedExpand)
    let ctxEnd = min(total, selRange.location + selRange.length + clampedExpand)
    let ctxLength = max(0, ctxEnd - ctxStart)

    // kAXStringForRange (parameterized) -> the expanded context window. When the
    // element does not support ranged text, fall back to the bare selection.
    var ctxRange = CFRange(location: ctxStart, length: ctxLength)
    guard let ctxRangeValue = AXValueCreate(.cfRange, &ctxRange) else {
      return Result(contextText: selText, selStart: 0, selLen: selTextLen)
    }
    var ctxTextRef: CFTypeRef?
    guard
      AXUIElementCopyParameterizedAttributeValue(
        focused, kAXStringForRangeParameterizedAttribute as CFString, ctxRangeValue,
        &ctxTextRef) == .success,
      let ctxText = ctxTextRef as? String, !ctxText.isEmpty
    else {
      return Result(contextText: selText, selStart: 0, selLen: selTextLen)
    }

    // Re-base the selection into the returned context window and clamp
    // defensively (odd AX offsets never crash the Dart consumer -- worst case
    // the whole buffer is treated as one sentence).
    let ctxTextLen = (ctxText as NSString).length
    var reSelStart = selRange.location - ctxStart
    if reSelStart < 0 { reSelStart = 0 }
    if reSelStart > ctxTextLen { reSelStart = ctxTextLen }
    var reSelLen = selRange.length
    if reSelStart + reSelLen > ctxTextLen { reSelLen = ctxTextLen - reSelStart }
    if reSelLen < 0 { reSelLen = 0 }

    return Result(contextText: ctxText, selStart: reSelStart, selLen: reSelLen)
  }
}

/// `app.fushi/window` 的 macOS 实现（方法表由通道清单生成）。
extension AppDelegate: FushiWindowMethodHandler {
  /// 首帧就绪后的启动显窗（Dart `WindowCaptionChannel.showStartupWindow`）。
  func windowShowStartupWindow(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let window = mainFlutterWindow else {
      result(FlutterError(code: "window_unavailable", message: nil, details: nil))
      return
    }
    if !fushiHiddenTestMode() {
      window.orderOut(nil)
      window.alphaValue = 1
      window.animationBehavior = .documentWindow
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
    result(nil)
  }

  /// App-owned borderless fullscreen (disc sessions); see
  /// MainFlutterWindow.setBorderlessFullscreen.
  func windowSetBorderlessFullscreen(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard let window = mainFlutterWindow as? MainFlutterWindow else {
      result(FlutterError(code: "window_unavailable", message: nil, details: nil))
      return
    }
    let args = call.arguments as? [String: Any]
    let enabled = args?["fullscreen"] as? Bool ?? false
    result(window.setBorderlessFullscreen(enabled))
  }

  func windowIsSystemSessionEnding(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    result(systemSessionEnding)
  }
}

/// `app.fushi.reader/lookup_ime` 的 macOS 实现（方法表由通道清单生成）。macOS 的输入源
/// 是系统全局状态：记下期望语言，失去前台时还原、回到前台再切回（见
/// applicationDidResignActive / applicationDidBecomeActive）。
extension AppDelegate: FushiLookupImeMethodHandler {
  func lookupImeSetLanguage(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let tag = call.arguments as? String
    desiredLookupImeTag = (tag?.isEmpty ?? true) ? nil : tag
    result(LookupImeLanguage.setLanguage(tag))
  }

  func lookupImeProbe(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    result(LookupImeLanguage.probeInfo())
  }
}
