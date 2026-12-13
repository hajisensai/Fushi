/// 平台通道契约的唯一源（架构重构 Q3，审计发现 platform-channel-no-contract）。
///
/// 每条 app 自有的平台通道（MethodChannel / EventChannel）与平台视图类型在这里声明
/// 一次：名字、种类、哪些平台有原生实现、Android 上注册到哪些引擎、（已声明时）方法名。
/// `dart tool/gen_platform_channels.dart` 据此生成：
///
/// - Dart `packages/fushi_platform/lib/src/channels/channel_constants.dart`（`FushiChannels` / `FushiPlatformViews`
///   与已声明方法的 `Fushi<X>Methods`）；
/// - Java `constants/ChannelNames.java`（只含 Android 实现的通道）与
///   `constants/FushiEngineChannels.java`（每种引擎一个绑定接口：引擎上该有的通道缺实现
///   就编译不过）；
/// - Swift `apple/FushiChannelNames.swift`（只在 iOS / 只在 macOS 的通道包 `#if os(...)`）；
/// - C++ `windows/runner/fushi_channel_names.h`、`linux/runner/fushi_channel_names.h`
///   （只含该平台实现的通道）。
///
/// 原生与 Dart 一律引用生成的常量，不写通道名字面量（守卫
/// `test/platform/platform_channel_manifest_guard_test.dart`）。新增通道 / 方法：改这里，
/// 跑生成器，再实现生成出来的接口。
///
/// 本文件只依赖 `dart:core`：生成器用 `dart` 直接跑，守卫测试也直接 import。
library;

/// 有原生实现的平台。
enum ChannelPlatform { android, ios, macos, windows, linux }

/// Android 上起 Flutter 引擎的地方。每种引擎在 `FushiEngineChannels` 里生成一个绑定接口
/// 和一个入口，原生入口只调这一处；Dart 侧的入口函数也在这里声明一次：生成的
/// `start<Engine>Engine` 用它执行 Dart 入口，守卫据此查 Dart 入口第一句声明了引擎。
enum AndroidEngine {
  /// `MainActivity.configureFlutterEngine`（FlutterActivity 自己执行 `main`，生成的是
  /// `bindMainEngine`）。
  main('main', 'lib/main.dart', hostRunsEntrypoint: true),

  /// `:popup` 进程 app 外查词引擎（`PopupEngineHolder`）。
  popup('popupMain', 'lib/popup_main.dart'),

  /// 第二块屏面板引擎（`SecondScreenActivity.provideFlutterEngine`）。
  secondScreen('secondScreenMain', 'lib/second_screen_main.dart'),

  /// 主界面不在时替辅助进程执行复习写入的无界面引擎（`SrsWriteRelay.startHeadless`）。
  srsWriteHost('srsWriteHostMain', 'lib/srs_write_host_main.dart');

  const AndroidEngine(
    this.dartEntrypoint,
    this.dartLibrary, {
    this.hostRunsEntrypoint = false,
  });

  /// 引擎执行的 Dart 顶层函数（`@pragma('vm:entry-point')`，第一句声明引擎）。
  final String dartEntrypoint;

  /// [dartEntrypoint] 的定义所在（相对 `fushi/`）。
  final String dartLibrary;

  /// 宿主（FlutterActivity）自己执行 Dart 入口：只生成 `bind<Engine>Engine`。否则生成
  /// `start<Engine>Engine`，装通道与执行 [dartEntrypoint] 一步完成，两者配不错。
  final bool hostRunsEntrypoint;
}

enum ChannelKind {
  method,
  event,

  /// 平台视图的 viewType（不是通道，但同样是跨语言的字符串契约）。
  platformView,
}

/// 一条通道的声明。
final class ChannelSpec {
  const ChannelSpec(
    this.id,
    this.name, {
    required this.doc,
    required this.platforms,
    this.kind = ChannelKind.method,
    this.androidEngines = const <AndroidEngine>[],
    this.methods = const <ChannelMethod>[],
    this.testOnly = false,
  });

  /// Dart 标识符（lowerCamelCase）。Java 常量是它的 UPPER_SNAKE，Swift / C++ 同名派生。
  final String id;

  /// 通道全名（wire 上的名字，冻结，不改）。
  final String name;

  final String doc;

  /// 有原生实现的平台。为空表示哪里都没有原生侧（Dart 调用恒为不支持）。
  final List<ChannelPlatform> platforms;

  final ChannelKind kind;

  /// Android 上该注册到哪些引擎；[platforms] 含 android 时必须非空，否则必须为空。
  final List<AndroidEngine> androidEngines;

  /// 已登记的方法。为空表示还没迁到方法级契约（见守卫里的棘轮）。
  final List<ChannelMethod> methods;

  /// 只给集成测试用的通道（原生侧只在测试构建里装）。
  final bool testOnly;
}

/// 通道上的一个方法。
final class ChannelMethod {
  const ChannelMethod(this.name, {this.platforms, this.fromNative = false});

  /// wire 上的方法名。
  final String name;

  /// 哪些平台的原生侧实现了它（[fromNative] 时是「哪些平台的原生侧会发它」）；null =
  /// 与通道的 `platforms` 相同。生成的 Dart `FushiChannelMethod.isSupported` 据此回答，
  /// 调用方不再先发调用再 catch `MissingPluginException`。
  final List<ChannelPlatform>? platforms;

  /// 原生发给 Dart 的回调（Dart 侧 `setMethodCallHandler` 处理）。
  final bool fromNative;
}

const List<ChannelPlatform> _all = ChannelPlatform.values;
const List<ChannelPlatform> _android = <ChannelPlatform>[
  ChannelPlatform.android,
];
const List<ChannelPlatform> _apple = <ChannelPlatform>[
  ChannelPlatform.ios,
  ChannelPlatform.macos,
];
const List<ChannelPlatform> _windows = <ChannelPlatform>[
  ChannelPlatform.windows,
];

/// 真的能切系统输入法的平台（lookup_ime 的 setLanguage / probe）。
const List<ChannelPlatform> _desktopAndIos = <ChannelPlatform>[
  ChannelPlatform.ios,
  ChannelPlatform.macos,
  ChannelPlatform.windows,
];
const List<AndroidEngine> _mainEngine = <AndroidEngine>[AndroidEngine.main];

/// `:popup` / 第二块屏 / 无界面写入引擎共用的那组通道也要在主引擎上。
const List<AndroidEngine> _everyEngine = AndroidEngine.values;

const List<ChannelSpec> kChannelSpecs = <ChannelSpec>[
  ChannelSpec(
    'splash',
    'app.fushi.reader/splash',
    doc: '启动屏收起时机。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'startupTrace',
    'app.fushi.reader/startup_trace',
    doc:
        '冷启动原生段计时（进程创建到 Dart `main()` 之前），`get` 取一次。Windows runner\n'
        '`startup_trace.cpp`、Android `StartupTrace.java`、iOS `FushiStartupTrace`。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.windows,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'anki',
    'app.fushi.reader/anki',
    doc: 'AnkiDroid 制卡。副引擎（app 外查词 / 第二块屏 / 无界面写入）上同样要有（BUG-865）。',
    platforms: _android,
    androidEngines: _everyEngine,
  ),
  ChannelSpec(
    'popup',
    'app.fushi.reader/popup',
    doc: '`:popup` 查词弹窗的宿主命令（取初始选区、关窗等），只在 popup 引擎上。',
    platforms: _android,
    androidEngines: <AndroidEngine>[AndroidEngine.popup],
  ),
  ChannelSpec(
    'tts',
    'app.fushi.reader/tts',
    doc:
        '系统 TTS 与本地音频库查询。副引擎上同样要有：缺了它 app 外查词的本地发音\n'
        '查询抛 MissingPluginException（BUG-3663）。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _everyEngine,
    methods: <ChannelMethod>[
      ChannelMethod('playUrl', platforms: _android),
      ChannelMethod('setLocalAudioDb', platforms: _android),
      ChannelMethod('listLocalAudioSources', platforms: _android),
      ChannelMethod('queryLocalAudio', platforms: _android),
      ChannelMethod('extractLocalAudio', platforms: _android),
      ChannelMethod('playFile', platforms: _android),
      ChannelMethod('extractEmbeddedCover', platforms: _android),
      ChannelMethod('getEngines', platforms: _android),
      ChannelMethod('getVoices'),
      ChannelMethod('ttsToFile'),
      ChannelMethod('stop', platforms: _android),
      ChannelMethod(
        'nativeHandlerAttached',
        platforms: _android,
        fromNative: true,
      ),
    ],
  ),
  ChannelSpec(
    'update',
    'app.fushi.reader/update',
    doc: '自更新安装（Android 装 APK / iOS 跳商店）。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'volumeKeys',
    'app.fushi.reader/volume_keys',
    doc: '音量键翻页拦截开关。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'floatingLyric',
    'app.fushi.reader/floating_lyric',
    doc: '悬浮歌词窗。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.macos,
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'floatingDict',
    'app.fushi.reader/floating_dict',
    doc: 'Android 悬浮词典服务。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'lookupIme',
    'app.fushi.reader/lookup_ime',
    doc:
        '查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做\n'
        '不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典\n'
        '那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.macos,
      ChannelPlatform.windows,
    ],
    androidEngines: _mainEngine,
    methods: <ChannelMethod>[
      ChannelMethod('setLanguage', platforms: _desktopAndIos),
      ChannelMethod('probe', platforms: _desktopAndIos),
      ChannelMethod('persistLanguage', platforms: _android),
    ],
  ),
  ChannelSpec(
    'lifecycle',
    'app.fushi.reader/lifecycle',
    doc: 'Activity 生命周期辅助（移到后台等）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'fonts',
    'app.fushi.reader/fonts',
    doc: '系统字体列表。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.macos,
      ChannelPlatform.windows,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'subtitleFontFallback',
    'app.fushi.reader/subtitle_font_fallback',
    doc:
        '字幕缺字体回退：按 libass 各平台字体提供者的 `get_fallback` 向系统查每个字符落到的\n'
        '回退字体与字重（拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux）。\n'
        '实现：Windows DirectWrite `windows/runner/subtitle_font_fallback*.cpp`；macOS CoreText\n'
        '`macos/Runner/FushiSubtitleFontFallback.swift`；Linux fontconfig\n'
        '`linux/runner/subtitle_font_fallback*.cc`。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.macos,
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
    methods: <ChannelMethod>[ChannelMethod('resolveFallbackFaces')],
  ),
  ChannelSpec(
    'saf',
    'app.fushi.reader/saf',
    doc: 'Android SAF 目录 / 文件选择；iOS 目录导入（`FushiDirectoryImport.swift`）。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'backupFolder',
    'app.fushi.reader/backup_folder',
    doc:
        '自动备份的用户文件夹（SAF 树 + 持久授权，原生 `BackupFolderChannel.java`；Dart 门面\n'
        '`sync/auto_backup/backup_folder_platform.dart`）。iOS 的用户文件夹走安全书签，不经本通道。',
    platforms: _android,
    androidEngines: _mainEngine,
    methods: <ChannelMethod>[
      ChannelMethod('pick'),
      ChannelMethod('release'),
      ChannelMethod('check'),
      ChannelMethod('list'),
      ChannelMethod('upload'),
      ChannelMethod('download'),
      ChannelMethod('delete'),
    ],
  ),
  ChannelSpec(
    'networkStatus',
    'app.fushi.reader/network_status',
    doc:
        '当前默认网络是否不计流量（自动备份的云端副本只在不计流量的网络上传）。Android\n'
        '`NetworkStatusChannel.java`（`isActiveNetworkMetered`），iOS `FushiNetworkStatus`\n'
        '（`NWPath` 的 `isExpensive` / `isConstrained`）。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
    methods: <ChannelMethod>[ChannelMethod('isUnmetered')],
  ),
  ChannelSpec(
    'migration',
    'app.fushi.reader/migration',
    doc: 'Hibiki→Fushi 跨包名迁移（探测/拉起新包、卸载引导、注销系统入口）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'downloadKeepAlive',
    'app.fushi.reader/download_keep_alive',
    doc:
        '下载保活（Android dataSync 前台服务 + 进度通知 / iOS beginBackgroundTask）。原生侧\n'
        '`DownloadKeepAliveService.java` / `FushiBackgroundDownload.swift`，Dart 门面\n'
        '`android_download_keep_alive.dart`。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'iconSwitch',
    'app.fushi.reader/icon_switch',
    doc: '切换 app 图标。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'appShortcuts',
    'app.fushi.reader/app_shortcuts',
    doc:
        '长按 app 图标的系统快捷方式（Android launcher shortcuts / iOS quick actions）。\n'
        'Dart 门面 `lib/src/platform/app_shortcuts.dart`。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'homeWidgets',
    'app.fushi.reader/home_widgets',
    doc:
        '主屏小组件 Live Activity / macOS 菜单栏播放条。Dart 门面\n'
        '`lib/src/platform/home_widgets/`，原生 `fushi/apple/HomeWidgets/FushiHomeWidgets.swift`。',
    platforms: _apple,
  ),
  ChannelSpec(
    'widgets',
    'app.fushi.reader/widgets',
    doc:
        '主屏小组件快照：Dart 推快照 JSON（Android `widgets/WidgetChannel.kt`、Apple\n'
        '`FushiHomeWidgets.swift`）。Dart 门面 `lib/src/platform/widget_snapshot.dart`。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.macos,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'feedbackReplyWork',
    'app.fushi.reader/feedback_reply_work',
    doc:
        '反馈回复后台检查（反馈 yjn-3h8B-7）：主引擎上排 / 撤 Android 纯原生的\n'
        '`FeedbackReplyWorker`（`feedback/FeedbackReplyWorkChannel.kt`）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'share',
    'app.fushi.reader/share',
    doc:
        'Android 文件分享（BUG-4740）。share_plus 在 Android 主线程上整份拷贝待分享文件，\n'
        '大文件直接 ANR；`FushiShare.shareFiles` 在 Android 上先异步落快照再走这条。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'clipboardImage',
    'app.fushi.reader/clipboard_image',
    doc: '复制图片到系统剪贴板（视频截图 / 阅读器内联图）。',
    platforms: _all,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'openWith',
    'app.fushi.reader/open_with',
    doc:
        '「用其他应用打开」/ 分享进来的书 / 漫画文件（拍板台 oeJzVRQ9p1）。原生侧\n'
        '`OpenWithChannel.java` 把 content:// 复制进缓存。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'systemProxy',
    'app.fushi.reader/system_proxy',
    doc:
        'Android 系统代理（Wi-Fi 手动 / PAC / 全局 HTTP 代理）。副引擎的查词发音 / 网络\n'
        '词典同样要走代理，所以每种引擎都注册。',
    platforms: _android,
    androidEngines: _everyEngine,
  ),
  ChannelSpec(
    'processExit',
    'app.fushi.reader/process_exit',
    doc:
        '上次进程退出原因（`getHistoricalProcessExitReasons`）与 `onTrimMemory` 记录。\n'
        'Dart 门面 `lib/src/diagnostics/previous_exit_log.dart`。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'networkChange',
    'app.fushi.reader/network_change',
    doc: '系统默认网络变了：互联 P2P 隧道据此通知 iroh 重新探测路径。',
    kind: ChannelKind.event,
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'screenBrightness',
    'app.fushi.reader/screen_brightness',
    doc: '阅读器屏幕亮度。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'selectionActions',
    'app.fushi.reader/selection_actions',
    doc: '选区动作（网页搜索等）。主引擎与 `:popup` 引擎共用同一接缝。',
    platforms: _android,
    androidEngines: <AndroidEngine>[AndroidEngine.main, AndroidEngine.popup],
  ),
  ChannelSpec(
    'cloudflareProxyBrowser',
    'app.fushi.reader/cloudflare_proxy_browser',
    doc: 'Cloudflare 质询代理浏览器（`apple/FushiChallengeBrowser.swift`）。',
    platforms: _apple,
  ),
  ChannelSpec(
    'globalLookup',
    'app.fushi.reader/global_lookup',
    doc: 'TODO-617：桌面全局查词浮层（裸 WebView2 / WKWebView / GTK 窗）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.macos,
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
  ),
  ChannelSpec(
    'galHookText',
    'app.fushi.reader/gal_hook_text',
    doc: 'Windows galgame Hook 台词浮窗：独立的 FloatingLyricWindow 实例。',
    platforms: _windows,
  ),
  ChannelSpec(
    'pictureInPicture',
    'app.fushi.reader/picture_in_picture',
    doc: '系统画中画（PiP）：把视频页缩成系统小窗（`PictureInPictureChannelHandler.java`）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'einkRefresh',
    'app.fushi.reader/eink_refresh',
    doc: '墨水屏全刷的厂商 EPD 通道（Onyx / 瑞芯微 / NTX，反射探测）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'secondScreen',
    'app.fushi.reader/second_screen',
    doc:
        '第二块屏宿主（双屏掌机下屏 / 外接显示器上的面板）。主进程 `SecondScreenDisplay`\n'
        '与面板进程 `SecondScreenActivity` 各自在自己的引擎上注册同名通道。',
    platforms: _android,
    androidEngines: <AndroidEngine>[
      AndroidEngine.main,
      AndroidEngine.secondScreen,
    ],
  ),
  ChannelSpec(
    'windowActivation',
    'app.fushi.reader/window_activation',
    doc:
        'Linux GTK runner：用 Wayland `xdg_activation_v1` token 拉起主窗口。Runner 侧\n'
        '`linux/runner/my_application.cc`。',
    platforms: <ChannelPlatform>[ChannelPlatform.linux],
  ),
  ChannelSpec(
    'notificationChannels',
    'app.fushi.reader/notification_channels',
    doc:
        '通知渠道显示名跟界面语言（拍板台 left3621）：主引擎启动时把「渠道 id → 名字」\n'
        '整表推给原生 `NotificationChannelNames.java`。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'nfcTagWriter',
    'app.fushi.reader/nfc_tag_writer',
    doc: '互联配对链接写 NFC 贴纸（`NfcTagWriterChannelHandler`）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'systemOcr',
    'app.fushi.reader/system_ocr',
    doc: '设备自带文字识别：漫画 OCR 的零下载兜底引擎。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.macos,
      ChannelPlatform.windows,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'floatingBall',
    'app.fushi.reader/floating_ball',
    doc: '全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。',
    platforms: _all,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'ankiMobile',
    'app.fushi.reader/ankimobile',
    doc: 'iOS AnkiMobile 制卡（`ankimobile_repository.dart`）。',
    platforms: <ChannelPlatform>[ChannelPlatform.ios],
  ),
  ChannelSpec(
    'appleMusic',
    'app.fushi.reader/apple_music',
    doc: 'Apple Music 原生桥（`apple/FushiAppleMusic.swift`）。',
    platforms: _apple,
  ),
  ChannelSpec(
    'appleMusicEvents',
    'app.fushi.reader/apple_music/events',
    doc: 'Apple Music 播放 / 账号状态事件流。',
    kind: ChannelKind.event,
    platforms: _apple,
  ),
  ChannelSpec(
    'appleSpeech',
    'app.fushi.reader/apple_speech',
    doc: 'Apple Speech 转写（`apple/FushiSpeechTranscriber.swift`）。',
    platforms: _apple,
  ),
  ChannelSpec(
    'audioLoopback',
    'app.fushi.reader/audio_loopback',
    doc: 'Windows 进程音频回环采集（galgame 语音）。',
    platforms: _windows,
  ),
  ChannelSpec(
    'backgroundDownload',
    'app.fushi.reader/background_download',
    doc: 'iOS 后台 URLSession 下载（`FushiBackgroundDownload.swift`）。',
    platforms: <ChannelPlatform>[ChannelPlatform.ios],
  ),
  ChannelSpec(
    'crossAppAudio',
    'app.fushi.reader/cross_app_audio',
    doc: '跨应用语音缓存（拍板 oqk37s3QFL）：主引擎接管采集服务状态；副引擎查词时取最近一段声音。',
    platforms: _android,
    androidEngines: _everyEngine,
  ),
  ChannelSpec(
    'deviceOwnerAuth',
    'app.fushi.reader/device_owner_auth',
    doc: '上锁作品解锁的系统验证（生物识别 / 设备锁屏，拍板台 qiqSbvdxrk）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.android,
      ChannelPlatform.ios,
      ChannelPlatform.macos,
    ],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'foregroundSelection',
    'app.fushi.reader/foreground_selection',
    doc: '桌面取前台应用选区（划词查词）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.macos,
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
  ),
  ChannelSpec(
    'immersionCapture',
    'app.fushi.reader/immersion_capture',
    doc: 'TODO-1000 后台 WebView2 抓 Netflix 片段音画。没有任何平台有原生侧。',
    platforms: <ChannelPlatform>[],
  ),
  ChannelSpec(
    'magpie',
    'app.fushi.reader/magpie',
    doc: 'Windows Magpie 缩放窗口协作。',
    platforms: _windows,
  ),
  ChannelSpec(
    'mihon',
    'app.fushi.reader/mihon',
    doc: 'Mihon 扩展宿主（`mihon/MihonChannelHandler.kt`）。',
    platforms: _android,
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'musicOutput',
    'app.fushi.reader/music_output',
    doc: '音乐输出设备 / 采样率。',
    platforms: <ChannelPlatform>[ChannelPlatform.android, ChannelPlatform.ios],
    androidEngines: _mainEngine,
  ),
  ChannelSpec(
    'remotePush',
    'app.fushi.reader/remote_push',
    doc: 'iOS 远程推送（反馈回复）。',
    platforms: <ChannelPlatform>[ChannelPlatform.ios],
  ),
  ChannelSpec(
    'sourceUrls',
    'app.fushi.reader/source_urls/stream',
    doc: 'macOS 打开的来源 URL 事件流。',
    kind: ChannelKind.event,
    platforms: <ChannelPlatform>[ChannelPlatform.macos],
  ),
  ChannelSpec(
    'srsWriteRelay',
    'app.fushi.reader/srs_write_relay',
    doc:
        'BUG-5542：辅助进程（:popup / :second_screen）只读打开复习库，写入经\n'
        '`SrsWriteRelayService` 转交主进程执行（拍板 D10）。客户端一侧。',
    platforms: _android,
    androidEngines: <AndroidEngine>[
      AndroidEngine.popup,
      AndroidEngine.secondScreen,
      AndroidEngine.srsWriteHost,
    ],
  ),
  ChannelSpec(
    'srsWriteRelayHost',
    'app.fushi.reader/srs_write_relay_host',
    doc: 'BUG-5542 复习写入转交的执行端：主引擎或无界面写入引擎。',
    platforms: _android,
    androidEngines: <AndroidEngine>[
      AndroidEngine.main,
      AndroidEngine.srsWriteHost,
    ],
  ),
  ChannelSpec(
    'urlEvents',
    'app.fushi.reader/url_events',
    doc: 'iOS 打开 URL 的初始值查询。',
    platforms: <ChannelPlatform>[ChannelPlatform.ios],
  ),
  ChannelSpec(
    'urlEventsStream',
    'app.fushi.reader/url_events/stream',
    doc: 'iOS 打开 URL 的事件流。',
    kind: ChannelKind.event,
    platforms: <ChannelPlatform>[ChannelPlatform.ios],
  ),
  ChannelSpec(
    'voiceHook',
    'app.fushi.reader/voice_hook',
    doc: 'Windows galgame 语音 Hook。',
    platforms: _windows,
  ),
  ChannelSpec(
    'windowCapture',
    'app.fushi.reader/window_capture',
    doc: 'Windows 窗口截图（游戏画面制卡）。',
    platforms: _windows,
  ),
  ChannelSpec(
    'dataRootAccess',
    'app.fushi/data_root_access',
    doc: 'macOS 数据根目录的安全作用域书签。',
    platforms: <ChannelPlatform>[ChannelPlatform.macos],
  ),
  ChannelSpec(
    'externalVideo',
    'app.fushi/external_video',
    doc: '桌面从 app 外打开视频（docs/agent/external-video-open.md）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
  ),
  ChannelSpec(
    'gameStreamInput',
    'app.fushi/game_stream_input',
    doc: 'Windows 游戏串流副屏的输入注入。',
    platforms: _windows,
  ),
  ChannelSpec(
    'hdrOutput',
    'app.fushi/hdr_output',
    doc: 'Windows runner 侧显示器 HDR 查询与合成器 HDR 开关。',
    platforms: _windows,
  ),
  ChannelSpec(
    'systemTheme',
    'app.fushi/system_theme',
    doc: 'TODO-1092：Windows 系统强调色 / 主题色实时变更通知。',
    platforms: _windows,
  ),
  ChannelSpec(
    'systemTransparency',
    'app.fushi/system_transparency',
    doc: '系统「降低透明度」设置。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.ios,
      ChannelPlatform.macos,
      ChannelPlatform.windows,
    ],
  ),
  ChannelSpec(
    'tray',
    'app.fushi/tray',
    doc: 'Windows 托盘图标。',
    platforms: _windows,
  ),
  ChannelSpec(
    'window',
    'app.fushi/window',
    doc: '桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。',
    platforms: <ChannelPlatform>[
      ChannelPlatform.macos,
      ChannelPlatform.windows,
      ChannelPlatform.linux,
    ],
    methods: <ChannelMethod>[
      ChannelMethod(
        'showStartupWindow',
        platforms: <ChannelPlatform>[
          ChannelPlatform.macos,
          ChannelPlatform.windows,
        ],
      ),
      ChannelMethod('beginStartupWindowPreparation', platforms: _windows),
      ChannelMethod('endStartupWindowPreparation', platforms: _windows),
      ChannelMethod('setCaptionColors', platforms: _windows),
      ChannelMethod('setSystemBackdrop', platforms: _windows),
      ChannelMethod('clearTaskbarFlash', platforms: _windows),
      ChannelMethod('setFullscreen', platforms: _windows),
      ChannelMethod('isFullscreen', platforms: _windows),
      ChannelMethod('setContentOpaque', platforms: _windows),
      ChannelMethod('fullscreenTrace', platforms: _windows),
      ChannelMethod('reportRasterizedFrameSize', platforms: _windows),
      // Windows / Linux runner 的卡顿看门狗吃这条心跳（BUG-2588 / BUG-5625）；Linux 的
      // `app.fushi/window` 只实现它一个。
      ChannelMethod(
        'dartHeartbeat',
        platforms: <ChannelPlatform>[
          ChannelPlatform.windows,
          ChannelPlatform.linux,
        ],
      ),
      ChannelMethod('setWindowIcon', platforms: _windows),
      ChannelMethod('setShortcutIcon', platforms: _windows),
      ChannelMethod('setCaptionMaxButtonRect', platforms: _windows),
      ChannelMethod(
        'onCaptionMaxButton',
        platforms: _windows,
        fromNative: true,
      ),
      ChannelMethod(
        'setBorderlessFullscreen',
        platforms: <ChannelPlatform>[ChannelPlatform.macos],
      ),
    ],
  ),
  ChannelSpec(
    'windowsImeGuard',
    'app.fushi/windows_ime_guard',
    doc: 'Windows 输入法上下文守卫。',
    platforms: _windows,
    methods: <ChannelMethod>[ChannelMethod('setImeEnabled')],
  ),
  ChannelSpec(
    'contentRuleList',
    'fushi/content_rule_list',
    doc: 'WKContentRuleList 广告过滤。原生侧在打过补丁的 flutter_inappwebview（ci/patches）里。',
    platforms: _apple,
  ),
  ChannelSpec(
    'nativeMaterial',
    'app.fushi/native_material',
    doc: '原生系统材质平台视图（`apple/FushiNativeMaterialView.swift`）。',
    kind: ChannelKind.platformView,
    platforms: _apple,
  ),
  ChannelSpec(
    'testFloatingLyric',
    'app.fushi.test/floating_lyric',
    doc: '集成测试：读悬浮歌词窗的原生状态。',
    platforms: <ChannelPlatform>[ChannelPlatform.macos, ChannelPlatform.linux],
    testOnly: true,
  ),
  ChannelSpec(
    'testInput',
    'app.fushi.test/input',
    doc: '集成测试：macOS 合成原生键鼠事件。',
    platforms: <ChannelPlatform>[ChannelPlatform.macos],
    testOnly: true,
  ),
];

/// 随仓 vendored 的第三方插件包（`packages/<目录>`）：协议归上游插件，守卫不扫。
/// `packages/` 下其余目录一律当第一方包扫描（新包默认在扫描面里）；这里的条目必须
/// 真实存在、不许是 `fushi_*` 第一方包。
const Map<String, String> kVendoredThirdPartyPackages = <String, String>{
  'flutter_inappwebview_linux':
      'flutter_inappwebview 的 Linux 实现（WPE WebKit，回移到 platform_interface 1.3.0）',
  'flutter_inappwebview_windows':
      'flutter_inappwebview 的 Windows 实现 fork（平台视图通道 custom_platform_view_<id>）',
  'gamepads_android_stub': 'gamepads 联合插件的 Android 空实现（手柄走引擎原生按键事件）',
  'gamepads_ios': 'gamepads_ios 0.1.3+3 的 fork（Joy-Con / 扳机键修正）',
  'gamepads_windows': 'gamepads 的 Windows 实现 fork（通道 xyz.luan/gamepads）',
};

/// 插件自建的 Flutter 引擎执行的 Dart 根入口（`@pragma('vm:entry-point')`）：这些引擎
/// 不装任何 app 通道，入口不声明 Android 引擎，清单派生的 `isSupported` 在其上对 Android
/// app 通道一律答「不支持」。守卫枚举 `lib` 下全部顶层根入口，不是 [AndroidEngine] 的入口
/// 就必须在这里写明是哪个插件起的引擎。
const Map<String, String> kPluginEngineEntrypoints = <String, String>{
  'feedbackReplyBackgroundDispatcher':
      'workmanager 插件自建的后台引擎（lib/src/feedback/feedback_reply_background.dart）：'
      '只跑反馈回复检查，用插件通道（path_provider 等），不用 app 通道',
};

/// 归别的包所有、不进本清单的 app 前缀通道（插件包自带契约）。守卫据此放行。
const Map<String, String> kPluginOwnedChannels = <String, String>{
  'app.fushi.reader/launch_presence':
      'packages/fushi_launch_presence 插件包自带的通道（Dart 常量 kLaunchPresenceChannelName）',
};

/// app 代码里直接开、但协议归第三方插件所有的通道（名字由插件定，不是 app 通道）。
/// 守卫逐个看通道构造调用的名字实参（字面量、常量、标识符都追到底），必须解析成清单的
/// 生成常量，或在 [kPluginOwnedChannels] / 这里逐条登记——不按前缀放行，新直连一条第三方
/// 通道就得在这里写明是谁的、为什么绕过插件 API。
const Map<String, String> kThirdPartyChannels = <String, String>{
  'desktop_drop':
      '随仓 vendored 的 desktop_drop 插件通道：Windows 上原生表面销毁后查询 / 重新注册拖放'
      '（status / reinitialize 是 fork 加的方法），插件 Dart API 不暴露'
      '（lib/src/media/drag_drop/desktop_drop_reinitializer.dart）',
  'com.pichillilorenzo/flutter_inappwebview_manager':
      'flutter_inappwebview 的管理通道：Windows 退出前主动 disposeAll 释放共享合成资源，'
      '插件 Dart API 不暴露这个调用（lib/src/platform/desktop/windows_native_pre_exit.dart）',
  'xyz.luan/gamepads':
      '随仓 vendored 的 gamepads_windows 插件通道：只为查 gameInputAvailable（GameInput.dll '
      '缺失时提示安装），插件抽象层不暴露（lib/src/shortcuts/gamepad_service.dart，TODO-1223）',
};

/// 第三方插件「一个实例一条」的动态通道：名字是这里登记的前缀 + 运行期后缀（如平台视图 id）。
/// 守卫只放行「前缀常量 + 插值 / 拼接」的写法，且前缀必须逐条登记在这里并写明理由。
const Map<String, String> kThirdPartyChannelPrefixes = <String, String>{
  'com.pichillilorenzo/custom_platform_view_':
      '随仓 vendored 的 flutter_inappwebview_windows fork 每个平台视图一条（后缀是视图 id）：'
      '网页播放器的 setShaders / setWindowedInputEnabled / setWindowedInputExclusions，'
      '插件 Dart API 不暴露；只有 Windows fork 实现，Dart 侧唯一的开通道处与平台判据在 '
      'lib/src/media/video/web_video_shaders.dart（webVideoPlatformViewChannel*）',
};
