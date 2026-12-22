// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// iOS / macOS 实现的平台通道名与平台视图类型（唯一源：通道清单）。
/// 只在一个系统上实现的包在 `#if os(...)` 里：另一个系统引用它就编译不过。
enum FushiChannelName {
  /// 启动屏收起时机。
  #if os(iOS)
  static let splash = "app.fushi.reader/splash"
  #endif
  /// 冷启动原生段计时（进程创建到 Dart `main()` 之前），`get` 取一次。Windows runner
  /// `startup_trace.cpp`、Android `StartupTrace.java`、iOS `FushiStartupTrace`。
  #if os(iOS)
  static let startupTrace = "app.fushi.reader/startup_trace"
  #endif
  /// 系统 TTS 与本地音频库查询。副引擎上同样要有：缺了它 app 外查词的本地发音
  /// 查询抛 MissingPluginException（BUG-3663）。
  #if os(iOS)
  static let tts = "app.fushi.reader/tts"
  #endif
  /// 自更新安装（Android 装 APK / iOS 跳商店）。
  #if os(iOS)
  static let update = "app.fushi.reader/update"
  #endif
  /// 悬浮歌词窗。
  #if os(macOS)
  static let floatingLyric = "app.fushi.reader/floating_lyric"
  #endif
  /// 查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做
  /// 不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典
  /// 那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。
  static let lookupIme = "app.fushi.reader/lookup_ime"
  /// 系统字体列表。
  static let fonts = "app.fushi.reader/fonts"
  /// 字幕缺字体回退：按 libass 各平台字体提供者的 `get_fallback` 向系统查每个字符落到的
  /// 回退字体与字重（拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux）。
  /// 实现：Windows DirectWrite `windows/runner/subtitle_font_fallback*.cpp`；macOS CoreText
  /// `macos/Runner/FushiSubtitleFontFallback.swift`；Linux fontconfig
  /// `linux/runner/subtitle_font_fallback*.cc`。
  #if os(macOS)
  static let subtitleFontFallback = "app.fushi.reader/subtitle_font_fallback"
  #endif
  /// Android SAF 目录 / 文件选择；iOS 目录导入（`FushiDirectoryImport.swift`）。
  #if os(iOS)
  static let saf = "app.fushi.reader/saf"
  #endif
  /// 当前默认网络是否不计流量（自动备份的云端副本只在不计流量的网络上传）。Android
  /// `NetworkStatusChannel.java`（`isActiveNetworkMetered`），iOS `FushiNetworkStatus`
  /// （`NWPath` 的 `isExpensive` / `isConstrained`）。
  #if os(iOS)
  static let networkStatus = "app.fushi.reader/network_status"
  #endif
  /// 下载保活（Android dataSync 前台服务 + 进度通知 / iOS beginBackgroundTask）。原生侧
  /// `DownloadKeepAliveService.java` / `FushiBackgroundDownload.swift`，Dart 门面
  /// `android_download_keep_alive.dart`。
  #if os(iOS)
  static let downloadKeepAlive = "app.fushi.reader/download_keep_alive"
  #endif
  /// 长按 app 图标的系统快捷方式（Android launcher shortcuts / iOS quick actions）。
  /// Dart 门面 `lib/src/platform/app_shortcuts.dart`。
  #if os(iOS)
  static let appShortcuts = "app.fushi.reader/app_shortcuts"
  #endif
  /// 主屏小组件 Live Activity / macOS 菜单栏播放条。Dart 门面
  /// `lib/src/platform/home_widgets/`，原生 `fushi/apple/HomeWidgets/FushiHomeWidgets.swift`。
  static let homeWidgets = "app.fushi.reader/home_widgets"
  /// 主屏小组件快照：Dart 推快照 JSON（Android `widgets/WidgetChannel.kt`、Apple
  /// `FushiHomeWidgets.swift`）。Dart 门面 `lib/src/platform/widget_snapshot.dart`。
  static let widgets = "app.fushi.reader/widgets"
  /// 复制图片到系统剪贴板（视频截图 / 阅读器内联图）。
  static let clipboardImage = "app.fushi.reader/clipboard_image"
  /// 系统默认网络变了：互联 P2P 隧道据此通知 iroh 重新探测路径。
  #if os(iOS)
  static let networkChange = "app.fushi.reader/network_change"
  #endif
  /// 阅读器屏幕亮度。
  #if os(iOS)
  static let screenBrightness = "app.fushi.reader/screen_brightness"
  #endif
  /// TODO-617：桌面全局查词浮层（裸 WebView2 / WKWebView / GTK 窗）。
  #if os(macOS)
  static let globalLookup = "app.fushi.reader/global_lookup"
  #endif
  /// 设备自带文字识别：漫画 OCR 的零下载兜底引擎。
  static let systemOcr = "app.fushi.reader/system_ocr"
  /// 全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。
  static let floatingBall = "app.fushi.reader/floating_ball"
  /// iOS AnkiMobile 制卡（`ankimobile_repository.dart`）。
  #if os(iOS)
  static let ankiMobile = "app.fushi.reader/ankimobile"
  #endif
  /// Apple Music 原生桥（`apple/FushiAppleMusic.swift`）。
  static let appleMusic = "app.fushi.reader/apple_music"
  /// Apple Music 播放 / 账号状态事件流。
  static let appleMusicEvents = "app.fushi.reader/apple_music/events"
  /// Apple Speech 转写（`apple/FushiSpeechTranscriber.swift`）。
  static let appleSpeech = "app.fushi.reader/apple_speech"
  /// iOS 后台 URLSession 下载（`FushiBackgroundDownload.swift`）。
  #if os(iOS)
  static let backgroundDownload = "app.fushi.reader/background_download"
  #endif
  /// 上锁作品解锁的系统验证（生物识别 / 设备锁屏，拍板台 qiqSbvdxrk）。
  static let deviceOwnerAuth = "app.fushi.reader/device_owner_auth"
  /// 桌面取前台应用选区（划词查词）。
  #if os(macOS)
  static let foregroundSelection = "app.fushi.reader/foreground_selection"
  #endif
  /// 音乐输出设备 / 采样率。
  #if os(iOS)
  static let musicOutput = "app.fushi.reader/music_output"
  #endif
  /// iOS 远程推送（反馈回复）。
  #if os(iOS)
  static let remotePush = "app.fushi.reader/remote_push"
  #endif
  /// macOS 打开的来源 URL 事件流。
  #if os(macOS)
  static let sourceUrls = "app.fushi.reader/source_urls/stream"
  #endif
  /// iOS 打开 URL 的初始值查询。
  #if os(iOS)
  static let urlEvents = "app.fushi.reader/url_events"
  #endif
  /// iOS 打开 URL 的事件流。
  #if os(iOS)
  static let urlEventsStream = "app.fushi.reader/url_events/stream"
  #endif
  /// macOS 数据根目录的安全作用域书签。
  #if os(macOS)
  static let dataRootAccess = "app.fushi/data_root_access"
  #endif
  /// 系统「降低透明度」设置。
  static let systemTransparency = "app.fushi/system_transparency"
  /// 桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。
  #if os(macOS)
  static let window = "app.fushi/window"
  #endif
  /// WKContentRuleList 广告过滤。原生侧在打过补丁的 flutter_inappwebview（ci/patches）里。
  static let contentRuleList = "fushi/content_rule_list"
  /// 原生系统材质平台视图（`apple/FushiNativeMaterialView.swift`）。
  static let nativeMaterial = "app.fushi/native_material"
  /// 集成测试：读悬浮歌词窗的原生状态。
  #if os(macOS)
  static let testFloatingLyric = "app.fushi.test/floating_lyric"
  #endif
  /// 集成测试：macOS 合成原生键鼠事件。
  #if os(macOS)
  static let testInput = "app.fushi.test/input"
  #endif
}

/// 已登记方法名的通道（唯一源：通道清单）。
enum FushiChannelMethod {
  /// 系统 TTS 与本地音频库查询。副引擎上同样要有：缺了它 app 外查词的本地发音
  /// 查询抛 MissingPluginException（BUG-3663）。
  #if os(iOS)
  enum Tts {
    #if os(iOS)
    static let getVoices = "getVoices"
    #endif
    #if os(iOS)
    static let ttsToFile = "ttsToFile"
    #endif
  }
  #endif
  /// 查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做
  /// 不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典
  /// 那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。
  enum LookupIme {
    static let setLanguage = "setLanguage"
    static let probe = "probe"
  }
  /// 字幕缺字体回退：按 libass 各平台字体提供者的 `get_fallback` 向系统查每个字符落到的
  /// 回退字体与字重（拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux）。
  /// 实现：Windows DirectWrite `windows/runner/subtitle_font_fallback*.cpp`；macOS CoreText
  /// `macos/Runner/FushiSubtitleFontFallback.swift`；Linux fontconfig
  /// `linux/runner/subtitle_font_fallback*.cc`。
  #if os(macOS)
  enum SubtitleFontFallback {
    #if os(macOS)
    static let resolveFallbackFaces = "resolveFallbackFaces"
    #endif
  }
  #endif
  /// 当前默认网络是否不计流量（自动备份的云端副本只在不计流量的网络上传）。Android
  /// `NetworkStatusChannel.java`（`isActiveNetworkMetered`），iOS `FushiNetworkStatus`
  /// （`NWPath` 的 `isExpensive` / `isConstrained`）。
  #if os(iOS)
  enum NetworkStatus {
    #if os(iOS)
    static let isUnmetered = "isUnmetered"
    #endif
  }
  #endif
  /// 桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。
  #if os(macOS)
  enum Window {
    #if os(macOS)
    static let showStartupWindow = "showStartupWindow"
    #endif
    #if os(macOS)
    static let setBorderlessFullscreen = "setBorderlessFullscreen"
    #endif
    #if os(macOS)
    static let isSystemSessionEnding = "isSystemSessionEnding"
    #endif
  }
  #endif
}

#if os(iOS)
/// `app.fushi.reader/tts` 在本系统上的方法实现（清单登记的每个方法一个）。
protocol FushiTtsMethodHandler: AnyObject {
  #if os(iOS)
  func ttsGetVoices(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
  #if os(iOS)
  func ttsTtsToFile(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
}

extension FushiChannelMethod.Tts {
  /// 按清单分发 `app.fushi.reader/tts`；清单外的方法一律 FlutterMethodNotImplemented。
  static func dispatch(to handler: FushiTtsMethodHandler) -> FlutterMethodCallHandler {
    return { call, result in
      switch call.method {
      #if os(iOS)
      case FushiChannelMethod.Tts.getVoices:
        handler.ttsGetVoices(call, result: result)
      #endif
      #if os(iOS)
      case FushiChannelMethod.Tts.ttsToFile:
        handler.ttsTtsToFile(call, result: result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
#endif

/// `app.fushi.reader/lookup_ime` 在本系统上的方法实现（清单登记的每个方法一个）。
protocol FushiLookupImeMethodHandler: AnyObject {
  func lookupImeSetLanguage(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  func lookupImeProbe(_ call: FlutterMethodCall, result: @escaping FlutterResult)
}

extension FushiChannelMethod.LookupIme {
  /// 按清单分发 `app.fushi.reader/lookup_ime`；清单外的方法一律 FlutterMethodNotImplemented。
  static func dispatch(to handler: FushiLookupImeMethodHandler) -> FlutterMethodCallHandler {
    return { call, result in
      switch call.method {
      case FushiChannelMethod.LookupIme.setLanguage:
        handler.lookupImeSetLanguage(call, result: result)
      case FushiChannelMethod.LookupIme.probe:
        handler.lookupImeProbe(call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

#if os(macOS)
/// `app.fushi.reader/subtitle_font_fallback` 在本系统上的方法实现（清单登记的每个方法一个）。
protocol FushiSubtitleFontFallbackMethodHandler: AnyObject {
  #if os(macOS)
  func subtitleFontFallbackResolveFallbackFaces(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
}

extension FushiChannelMethod.SubtitleFontFallback {
  /// 按清单分发 `app.fushi.reader/subtitle_font_fallback`；清单外的方法一律 FlutterMethodNotImplemented。
  static func dispatch(to handler: FushiSubtitleFontFallbackMethodHandler) -> FlutterMethodCallHandler {
    return { call, result in
      switch call.method {
      #if os(macOS)
      case FushiChannelMethod.SubtitleFontFallback.resolveFallbackFaces:
        handler.subtitleFontFallbackResolveFallbackFaces(call, result: result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
#endif

#if os(iOS)
/// `app.fushi.reader/network_status` 在本系统上的方法实现（清单登记的每个方法一个）。
protocol FushiNetworkStatusMethodHandler: AnyObject {
  #if os(iOS)
  func networkStatusIsUnmetered(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
}

extension FushiChannelMethod.NetworkStatus {
  /// 按清单分发 `app.fushi.reader/network_status`；清单外的方法一律 FlutterMethodNotImplemented。
  static func dispatch(to handler: FushiNetworkStatusMethodHandler) -> FlutterMethodCallHandler {
    return { call, result in
      switch call.method {
      #if os(iOS)
      case FushiChannelMethod.NetworkStatus.isUnmetered:
        handler.networkStatusIsUnmetered(call, result: result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
#endif

#if os(macOS)
/// `app.fushi/window` 在本系统上的方法实现（清单登记的每个方法一个）。
protocol FushiWindowMethodHandler: AnyObject {
  #if os(macOS)
  func windowShowStartupWindow(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
  #if os(macOS)
  func windowSetBorderlessFullscreen(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
  #if os(macOS)
  func windowIsSystemSessionEnding(_ call: FlutterMethodCall, result: @escaping FlutterResult)
  #endif
}

extension FushiChannelMethod.Window {
  /// 按清单分发 `app.fushi/window`；清单外的方法一律 FlutterMethodNotImplemented。
  static func dispatch(to handler: FushiWindowMethodHandler) -> FlutterMethodCallHandler {
    return { call, result in
      switch call.method {
      #if os(macOS)
      case FushiChannelMethod.Window.showStartupWindow:
        handler.windowShowStartupWindow(call, result: result)
      #endif
      #if os(macOS)
      case FushiChannelMethod.Window.setBorderlessFullscreen:
        handler.windowSetBorderlessFullscreen(call, result: result)
      #endif
      #if os(macOS)
      case FushiChannelMethod.Window.isSystemSessionEnding:
        handler.windowIsSystemSessionEnding(call, result: result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
#endif
