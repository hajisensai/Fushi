// GENERATED FILE - DO NOT EDIT.
// Source: tool/platform_channels/manifest.dart
// Regenerate: dart tool/gen_platform_channels.dart

import 'package:fushi_platform/src/channels/fushi_channel.dart';

export 'package:fushi_platform/src/channels/fushi_channel.dart';

/// App 自有的平台通道（唯一源：`tool/platform_channels/manifest.dart`）。
///
/// 登记了方法的通道是 [FushiContractChannel]：只收清单里的方法常量，没有
/// 裸字符串的 `invokeMethod`。
abstract final class FushiChannels {
  /// 启动屏收起时机。
  static const FushiMethodChannel splash = FushiMethodChannel(
    'app.fushi.reader/splash',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 冷启动原生段计时（进程创建到 Dart `main()` 之前），`get` 取一次。Windows runner
  /// `startup_trace.cpp`、Android `StartupTrace.java`、iOS `FushiStartupTrace`。
  static const FushiMethodChannel startupTrace = FushiMethodChannel(
    'app.fushi.reader/startup_trace',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.windows,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// AnkiDroid 制卡。副引擎（app 外查词 / 第二块屏 / 无界面写入）上同样要有（BUG-865）。
  static const FushiMethodChannel anki = FushiMethodChannel(
    'app.fushi.reader/anki',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// `:popup` 查词弹窗的宿主命令（取初始选区、关窗等），只在 popup 引擎上。
  static const FushiMethodChannel popup = FushiMethodChannel(
    'app.fushi.reader/popup',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.popup},
  );

  /// 系统 TTS 与本地音频库查询。副引擎上同样要有：缺了它 app 外查词的本地发音
  /// 查询抛 MissingPluginException（BUG-3663）。
  static const FushiContractChannel<FushiTtsMethod> tts =
      FushiContractChannel<FushiTtsMethod>(
        'app.fushi.reader/tts',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.android,
          FushiChannelPlatform.ios,
        },
        androidEngines: <FushiAndroidEngine>{
          FushiAndroidEngine.main,
          FushiAndroidEngine.popup,
          FushiAndroidEngine.secondScreen,
          FushiAndroidEngine.srsWriteHost,
        },
        methods: FushiTtsMethods.values,
      );

  /// 自更新安装（Android 装 APK / iOS 跳商店）。
  static const FushiMethodChannel update = FushiMethodChannel(
    'app.fushi.reader/update',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 音量键翻页拦截开关。
  static const FushiMethodChannel volumeKeys = FushiMethodChannel(
    'app.fushi.reader/volume_keys',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 悬浮歌词窗。
  static const FushiMethodChannel floatingLyric = FushiMethodChannel(
    'app.fushi.reader/floating_lyric',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// Android 悬浮词典服务。
  static const FushiMethodChannel floatingDict = FushiMethodChannel(
    'app.fushi.reader/floating_dict',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做
  /// 不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典
  /// 那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。
  static const FushiContractChannel<FushiLookupImeMethod> lookupIme =
      FushiContractChannel<FushiLookupImeMethod>(
        'app.fushi.reader/lookup_ime',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.android,
          FushiChannelPlatform.ios,
          FushiChannelPlatform.macos,
          FushiChannelPlatform.windows,
        },
        androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
        methods: FushiLookupImeMethods.values,
      );

  /// Activity 生命周期辅助（移到后台等）。
  static const FushiMethodChannel lifecycle = FushiMethodChannel(
    'app.fushi.reader/lifecycle',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 系统字体列表。
  static const FushiMethodChannel fonts = FushiMethodChannel(
    'app.fushi.reader/fonts',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 字幕缺字体回退：按 libass 各平台字体提供者的 `get_fallback` 向系统查每个字符落到的
  /// 回退字体与字重（拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux）。
  /// 实现：Windows DirectWrite `windows/runner/subtitle_font_fallback*.cpp`；macOS CoreText
  /// `macos/Runner/FushiSubtitleFontFallback.swift`；Linux fontconfig
  /// `linux/runner/subtitle_font_fallback*.cc`。
  static const FushiContractChannel<FushiSubtitleFontFallbackMethod>
  subtitleFontFallback = FushiContractChannel<FushiSubtitleFontFallbackMethod>(
    'app.fushi.reader/subtitle_font_fallback',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
    methods: FushiSubtitleFontFallbackMethods.values,
  );

  /// Android SAF 目录 / 文件选择；iOS 目录导入（`FushiDirectoryImport.swift`）。
  static const FushiMethodChannel saf = FushiMethodChannel(
    'app.fushi.reader/saf',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 自动备份的用户文件夹（SAF 树 + 持久授权，原生 `BackupFolderChannel.java`；Dart 门面
  /// `sync/auto_backup/backup_folder_platform.dart`）。iOS 的用户文件夹走安全书签，不经本通道。
  static const FushiContractChannel<FushiBackupFolderMethod> backupFolder =
      FushiContractChannel<FushiBackupFolderMethod>(
        'app.fushi.reader/backup_folder',
        platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
        androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
        methods: FushiBackupFolderMethods.values,
      );

  /// 当前默认网络是否不计流量（自动备份的云端副本只在不计流量的网络上传）。Android
  /// `NetworkStatusChannel.java`（`isActiveNetworkMetered`），iOS `FushiNetworkStatus`
  /// （`NWPath` 的 `isExpensive` / `isConstrained`）。
  static const FushiContractChannel<FushiNetworkStatusMethod> networkStatus =
      FushiContractChannel<FushiNetworkStatusMethod>(
        'app.fushi.reader/network_status',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.android,
          FushiChannelPlatform.ios,
        },
        androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
        methods: FushiNetworkStatusMethods.values,
      );

  /// Hibiki→Fushi 跨包名迁移（探测/拉起新包、卸载引导、注销系统入口）。
  static const FushiMethodChannel migration = FushiMethodChannel(
    'app.fushi.reader/migration',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 下载保活（Android dataSync 前台服务 + 进度通知 / iOS beginBackgroundTask）。原生侧
  /// `DownloadKeepAliveService.java` / `FushiBackgroundDownload.swift`，Dart 门面
  /// `android_download_keep_alive.dart`。
  static const FushiMethodChannel downloadKeepAlive = FushiMethodChannel(
    'app.fushi.reader/download_keep_alive',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 切换 app 图标。
  static const FushiMethodChannel iconSwitch = FushiMethodChannel(
    'app.fushi.reader/icon_switch',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 长按 app 图标的系统快捷方式（Android launcher shortcuts / iOS quick actions）。
  /// Dart 门面 `lib/src/platform/app_shortcuts.dart`。
  static const FushiMethodChannel appShortcuts = FushiMethodChannel(
    'app.fushi.reader/app_shortcuts',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 主屏小组件 Live Activity / macOS 菜单栏播放条。Dart 门面
  /// `lib/src/platform/home_widgets/`，原生 `fushi/apple/HomeWidgets/FushiHomeWidgets.swift`。
  static const FushiMethodChannel homeWidgets = FushiMethodChannel(
    'app.fushi.reader/home_widgets',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// 主屏小组件快照：Dart 推快照 JSON（Android `widgets/WidgetChannel.kt`、Apple
  /// `FushiHomeWidgets.swift`）。Dart 门面 `lib/src/platform/widget_snapshot.dart`。
  static const FushiMethodChannel widgets = FushiMethodChannel(
    'app.fushi.reader/widgets',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 反馈回复后台检查（反馈 yjn-3h8B-7）：主引擎上排 / 撤 Android 纯原生的
  /// `FeedbackReplyWorker`（`feedback/FeedbackReplyWorkChannel.kt`）。
  static const FushiMethodChannel feedbackReplyWork = FushiMethodChannel(
    'app.fushi.reader/feedback_reply_work',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// Android 文件分享（BUG-4740）。share_plus 在 Android 主线程上整份拷贝待分享文件，
  /// 大文件直接 ANR；`FushiShare.shareFiles` 在 Android 上先异步落快照再走这条。
  static const FushiMethodChannel share = FushiMethodChannel(
    'app.fushi.reader/share',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 复制图片到系统剪贴板（视频截图 / 阅读器内联图）。
  static const FushiMethodChannel clipboardImage = FushiMethodChannel(
    'app.fushi.reader/clipboard_image',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 「用其他应用打开」/ 分享进来的书 / 漫画文件（拍板台 oeJzVRQ9p1）。原生侧
  /// `OpenWithChannel.java` 把 content:// 复制进缓存。
  static const FushiMethodChannel openWith = FushiMethodChannel(
    'app.fushi.reader/open_with',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// Android 系统代理（Wi-Fi 手动 / PAC / 全局 HTTP 代理）。副引擎的查词发音 / 网络
  /// 词典同样要走代理，所以每种引擎都注册。
  static const FushiMethodChannel systemProxy = FushiMethodChannel(
    'app.fushi.reader/system_proxy',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// 上次进程退出原因（`getHistoricalProcessExitReasons`）与 `onTrimMemory` 记录。
  /// Dart 门面 `lib/src/diagnostics/previous_exit_log.dart`。
  static const FushiMethodChannel processExit = FushiMethodChannel(
    'app.fushi.reader/process_exit',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 系统默认网络变了：互联 P2P 隧道据此通知 iroh 重新探测路径。
  static const FushiEventChannel networkChange = FushiEventChannel(
    'app.fushi.reader/network_change',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 阅读器屏幕亮度。
  static const FushiMethodChannel screenBrightness = FushiMethodChannel(
    'app.fushi.reader/screen_brightness',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 选区动作（网页搜索等）。主引擎与 `:popup` 引擎共用同一接缝。
  static const FushiMethodChannel selectionActions = FushiMethodChannel(
    'app.fushi.reader/selection_actions',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
    },
  );

  /// Cloudflare 质询代理浏览器（`apple/FushiChallengeBrowser.swift`）。
  static const FushiMethodChannel cloudflareProxyBrowser = FushiMethodChannel(
    'app.fushi.reader/cloudflare_proxy_browser',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// TODO-617：桌面全局查词浮层（裸 WebView2 / WKWebView / GTK 窗）。
  static const FushiMethodChannel globalLookup = FushiMethodChannel(
    'app.fushi.reader/global_lookup',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
  );

  /// Windows galgame Hook 台词浮窗：独立的 FloatingLyricWindow 实例。
  static const FushiMethodChannel galHookText = FushiMethodChannel(
    'app.fushi.reader/gal_hook_text',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// 系统画中画（PiP）：把视频页缩成系统小窗（`PictureInPictureChannelHandler.java`）。
  static const FushiMethodChannel pictureInPicture = FushiMethodChannel(
    'app.fushi.reader/picture_in_picture',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 墨水屏全刷的厂商 EPD 通道（Onyx / 瑞芯微 / NTX，反射探测）。
  static const FushiMethodChannel einkRefresh = FushiMethodChannel(
    'app.fushi.reader/eink_refresh',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 第二块屏宿主（双屏掌机下屏 / 外接显示器上的面板）。主进程 `SecondScreenDisplay`
  /// 与面板进程 `SecondScreenActivity` 各自在自己的引擎上注册同名通道。
  static const FushiMethodChannel secondScreen = FushiMethodChannel(
    'app.fushi.reader/second_screen',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.secondScreen,
    },
  );

  /// Linux GTK runner：用 Wayland `xdg_activation_v1` token 拉起主窗口。Runner 侧
  /// `linux/runner/my_application.cc`。
  static const FushiMethodChannel windowActivation = FushiMethodChannel(
    'app.fushi.reader/window_activation',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.linux},
  );

  /// 通知渠道显示名跟界面语言（拍板台 left3621）：主引擎启动时把「渠道 id → 名字」
  /// 整表推给原生 `NotificationChannelNames.java`。
  static const FushiMethodChannel notificationChannels = FushiMethodChannel(
    'app.fushi.reader/notification_channels',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 互联配对链接写 NFC 贴纸（`NfcTagWriterChannelHandler`）。
  static const FushiMethodChannel nfcTagWriter = FushiMethodChannel(
    'app.fushi.reader/nfc_tag_writer',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 设备自带文字识别：漫画 OCR 的零下载兜底引擎。
  static const FushiMethodChannel systemOcr = FushiMethodChannel(
    'app.fushi.reader/system_ocr',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。
  static const FushiMethodChannel floatingBall = FushiMethodChannel(
    'app.fushi.reader/floating_ball',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// iOS AnkiMobile 制卡（`ankimobile_repository.dart`）。
  static const FushiMethodChannel ankiMobile = FushiMethodChannel(
    'app.fushi.reader/ankimobile',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.ios},
  );

  /// Apple Music 原生桥（`apple/FushiAppleMusic.swift`）。
  static const FushiMethodChannel appleMusic = FushiMethodChannel(
    'app.fushi.reader/apple_music',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// Apple Music 播放 / 账号状态事件流。
  static const FushiEventChannel appleMusicEvents = FushiEventChannel(
    'app.fushi.reader/apple_music/events',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// Apple Speech 转写（`apple/FushiSpeechTranscriber.swift`）。
  static const FushiMethodChannel appleSpeech = FushiMethodChannel(
    'app.fushi.reader/apple_speech',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// Windows 进程音频回环采集（galgame 语音）。
  static const FushiMethodChannel audioLoopback = FushiMethodChannel(
    'app.fushi.reader/audio_loopback',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// iOS 后台 URLSession 下载（`FushiBackgroundDownload.swift`）。
  static const FushiMethodChannel backgroundDownload = FushiMethodChannel(
    'app.fushi.reader/background_download',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.ios},
  );

  /// 跨应用语音缓存（拍板 oqk37s3QFL）：主引擎接管采集服务状态；副引擎查词时取最近一段声音。
  static const FushiMethodChannel crossAppAudio = FushiMethodChannel(
    'app.fushi.reader/cross_app_audio',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// 上锁作品解锁的系统验证（生物识别 / 设备锁屏，拍板台 qiqSbvdxrk）。
  static const FushiMethodChannel deviceOwnerAuth = FushiMethodChannel(
    'app.fushi.reader/device_owner_auth',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 桌面取前台应用选区（划词查词）。
  static const FushiMethodChannel foregroundSelection = FushiMethodChannel(
    'app.fushi.reader/foreground_selection',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
  );

  /// TODO-1000 后台 WebView2 抓 Netflix 片段音画。没有任何平台有原生侧。
  static const FushiMethodChannel immersionCapture = FushiMethodChannel(
    'app.fushi.reader/immersion_capture',
    platforms: <FushiChannelPlatform>{},
  );

  /// Windows Magpie 缩放窗口协作。
  static const FushiMethodChannel magpie = FushiMethodChannel(
    'app.fushi.reader/magpie',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// Mihon 扩展宿主（`mihon/MihonChannelHandler.kt`）。
  static const FushiMethodChannel mihon = FushiMethodChannel(
    'app.fushi.reader/mihon',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// 音乐输出设备 / 采样率。
  static const FushiMethodChannel musicOutput = FushiMethodChannel(
    'app.fushi.reader/music_output',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  /// iOS 远程推送（反馈回复）。
  static const FushiMethodChannel remotePush = FushiMethodChannel(
    'app.fushi.reader/remote_push',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.ios},
  );

  /// macOS 打开的来源 URL 事件流。
  static const FushiEventChannel sourceUrls = FushiEventChannel(
    'app.fushi.reader/source_urls/stream',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.macos},
  );

  /// BUG-5542：辅助进程（:popup / :second_screen）只读打开复习库，写入经
  /// `SrsWriteRelayService` 转交主进程执行（拍板 D10）。客户端一侧。
  static const FushiMethodChannel srsWriteRelay = FushiMethodChannel(
    'app.fushi.reader/srs_write_relay',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// BUG-5542 复习写入转交的执行端：主引擎或无界面写入引擎。
  static const FushiMethodChannel srsWriteRelayHost = FushiMethodChannel(
    'app.fushi.reader/srs_write_relay_host',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// iOS 打开 URL 的初始值查询。
  static const FushiMethodChannel urlEvents = FushiMethodChannel(
    'app.fushi.reader/url_events',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.ios},
  );

  /// iOS 打开 URL 的事件流。
  static const FushiEventChannel urlEventsStream = FushiEventChannel(
    'app.fushi.reader/url_events/stream',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.ios},
  );

  /// Windows galgame 语音 Hook。
  static const FushiMethodChannel voiceHook = FushiMethodChannel(
    'app.fushi.reader/voice_hook',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// Windows 窗口截图（游戏画面制卡）。
  static const FushiMethodChannel windowCapture = FushiMethodChannel(
    'app.fushi.reader/window_capture',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// macOS 数据根目录的安全作用域书签。
  static const FushiMethodChannel dataRootAccess = FushiMethodChannel(
    'app.fushi/data_root_access',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.macos},
  );

  /// 桌面从 app 外打开视频（docs/agent/external-video-open.md）。
  static const FushiMethodChannel externalVideo = FushiMethodChannel(
    'app.fushi/external_video',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
  );

  /// Windows 游戏串流副屏的输入注入。
  static const FushiMethodChannel gameStreamInput = FushiMethodChannel(
    'app.fushi/game_stream_input',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// Windows runner 侧显示器 HDR 查询与合成器 HDR 开关。
  static const FushiMethodChannel hdrOutput = FushiMethodChannel(
    'app.fushi/hdr_output',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// TODO-1092：Windows 系统强调色 / 主题色实时变更通知。
  static const FushiMethodChannel systemTheme = FushiMethodChannel(
    'app.fushi/system_theme',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// 系统「降低透明度」设置。
  static const FushiMethodChannel systemTransparency = FushiMethodChannel(
    'app.fushi/system_transparency',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
  );

  /// Windows 托盘图标。
  static const FushiMethodChannel tray = FushiMethodChannel(
    'app.fushi/tray',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// 桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。
  static const FushiContractChannel<FushiWindowMethod> window =
      FushiContractChannel<FushiWindowMethod>(
        'app.fushi/window',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.macos,
          FushiChannelPlatform.windows,
          FushiChannelPlatform.linux,
        },
        methods: FushiWindowMethods.values,
      );

  /// Windows 输入法上下文守卫。
  static const FushiContractChannel<FushiWindowsImeGuardMethod>
  windowsImeGuard = FushiContractChannel<FushiWindowsImeGuardMethod>(
    'app.fushi/windows_ime_guard',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
    methods: FushiWindowsImeGuardMethods.values,
  );

  /// WKContentRuleList 广告过滤。原生侧在打过补丁的 flutter_inappwebview（ci/patches）里。
  static const FushiMethodChannel contentRuleList = FushiMethodChannel(
    'fushi/content_rule_list',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
    },
  );

  /// 集成测试：读悬浮歌词窗的原生状态。
  ///
  /// 只给集成测试用。
  static const FushiMethodChannel testFloatingLyric = FushiMethodChannel(
    'app.fushi.test/floating_lyric',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.macos,
      FushiChannelPlatform.linux,
    },
  );

  /// 集成测试：macOS 合成原生键鼠事件。
  ///
  /// 只给集成测试用。
  static const FushiMethodChannel testInput = FushiMethodChannel(
    'app.fushi.test/input',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.macos},
  );
}

/// App 自有的平台视图类型（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiPlatformViews {
  /// 原生系统材质平台视图（`apple/FushiNativeMaterialView.swift`）。
  static const String nativeMaterial = 'app.fushi/native_material';
}

/// `app.fushi.reader/tts` 的一个方法：只能取 [FushiTtsMethods] 里的常量。
final class FushiTtsMethod extends FushiChannelMethod {
  const FushiTtsMethod._(
    super.name, {
    required super.platforms,
    super.androidEngines,
    super.fromNative,
  });
}

/// `app.fushi.reader/tts` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiTtsMethods {
  static const FushiTtsMethod playUrl = FushiTtsMethod._(
    'playUrl',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod setLocalAudioDb = FushiTtsMethod._(
    'setLocalAudioDb',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod listLocalAudioSources = FushiTtsMethod._(
    'listLocalAudioSources',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod queryLocalAudio = FushiTtsMethod._(
    'queryLocalAudio',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod extractLocalAudio = FushiTtsMethod._(
    'extractLocalAudio',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod playFile = FushiTtsMethod._(
    'playFile',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod extractEmbeddedCover = FushiTtsMethod._(
    'extractEmbeddedCover',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod getEngines = FushiTtsMethod._(
    'getEngines',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod getVoices = FushiTtsMethod._(
    'getVoices',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod ttsToFile = FushiTtsMethod._(
    'ttsToFile',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.android,
      FushiChannelPlatform.ios,
    },
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );
  static const FushiTtsMethod stop = FushiTtsMethod._(
    'stop',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
  );

  /// 原生发给 Dart 的回调。
  static const FushiTtsMethod nativeHandlerAttached = FushiTtsMethod._(
    'nativeHandlerAttached',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{
      FushiAndroidEngine.main,
      FushiAndroidEngine.popup,
      FushiAndroidEngine.secondScreen,
      FushiAndroidEngine.srsWriteHost,
    },
    fromNative: true,
  );

  static const List<FushiTtsMethod> values = <FushiTtsMethod>[
    playUrl,
    setLocalAudioDb,
    listLocalAudioSources,
    queryLocalAudio,
    extractLocalAudio,
    playFile,
    extractEmbeddedCover,
    getEngines,
    getVoices,
    ttsToFile,
    stop,
    nativeHandlerAttached,
  ];
}

/// `app.fushi.reader/lookup_ime` 的一个方法：只能取 [FushiLookupImeMethods] 里的常量。
final class FushiLookupImeMethod extends FushiChannelMethod {
  const FushiLookupImeMethod._(
    super.name, {
    required super.platforms,
    super.androidEngines,
  });
}

/// `app.fushi.reader/lookup_ime` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiLookupImeMethods {
  static const FushiLookupImeMethod setLanguage = FushiLookupImeMethod._(
    'setLanguage',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
  );
  static const FushiLookupImeMethod probe = FushiLookupImeMethod._(
    'probe',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.ios,
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
  );
  static const FushiLookupImeMethod persistLanguage = FushiLookupImeMethod._(
    'persistLanguage',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  static const List<FushiLookupImeMethod> values = <FushiLookupImeMethod>[
    setLanguage,
    probe,
    persistLanguage,
  ];
}

/// `app.fushi.reader/subtitle_font_fallback` 的一个方法：只能取 [FushiSubtitleFontFallbackMethods] 里的常量。
final class FushiSubtitleFontFallbackMethod extends FushiChannelMethod {
  const FushiSubtitleFontFallbackMethod._(
    super.name, {
    required super.platforms,
  });
}

/// `app.fushi.reader/subtitle_font_fallback` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiSubtitleFontFallbackMethods {
  static const FushiSubtitleFontFallbackMethod resolveFallbackFaces =
      FushiSubtitleFontFallbackMethod._(
        'resolveFallbackFaces',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.macos,
          FushiChannelPlatform.windows,
          FushiChannelPlatform.linux,
        },
      );

  static const List<FushiSubtitleFontFallbackMethod> values =
      <FushiSubtitleFontFallbackMethod>[resolveFallbackFaces];
}

/// `app.fushi.reader/backup_folder` 的一个方法：只能取 [FushiBackupFolderMethods] 里的常量。
final class FushiBackupFolderMethod extends FushiChannelMethod {
  const FushiBackupFolderMethod._(
    super.name, {
    required super.platforms,
    super.androidEngines,
  });
}

/// `app.fushi.reader/backup_folder` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiBackupFolderMethods {
  static const FushiBackupFolderMethod pick = FushiBackupFolderMethod._(
    'pick',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod release = FushiBackupFolderMethod._(
    'release',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod check = FushiBackupFolderMethod._(
    'check',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod list = FushiBackupFolderMethod._(
    'list',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod upload = FushiBackupFolderMethod._(
    'upload',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod download = FushiBackupFolderMethod._(
    'download',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );
  static const FushiBackupFolderMethod delete = FushiBackupFolderMethod._(
    'delete',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.android},
    androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
  );

  static const List<FushiBackupFolderMethod> values = <FushiBackupFolderMethod>[
    pick,
    release,
    check,
    list,
    upload,
    download,
    delete,
  ];
}

/// `app.fushi.reader/network_status` 的一个方法：只能取 [FushiNetworkStatusMethods] 里的常量。
final class FushiNetworkStatusMethod extends FushiChannelMethod {
  const FushiNetworkStatusMethod._(
    super.name, {
    required super.platforms,
    super.androidEngines,
  });
}

/// `app.fushi.reader/network_status` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiNetworkStatusMethods {
  static const FushiNetworkStatusMethod isUnmetered =
      FushiNetworkStatusMethod._(
        'isUnmetered',
        platforms: <FushiChannelPlatform>{
          FushiChannelPlatform.android,
          FushiChannelPlatform.ios,
        },
        androidEngines: <FushiAndroidEngine>{FushiAndroidEngine.main},
      );

  static const List<FushiNetworkStatusMethod> values =
      <FushiNetworkStatusMethod>[isUnmetered];
}

/// `app.fushi/window` 的一个方法：只能取 [FushiWindowMethods] 里的常量。
final class FushiWindowMethod extends FushiChannelMethod {
  const FushiWindowMethod._(
    super.name, {
    required super.platforms,
    super.fromNative,
  });
}

/// `app.fushi/window` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiWindowMethods {
  static const FushiWindowMethod showStartupWindow = FushiWindowMethod._(
    'showStartupWindow',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.macos,
      FushiChannelPlatform.windows,
    },
  );
  static const FushiWindowMethod beginStartupWindowPreparation =
      FushiWindowMethod._(
        'beginStartupWindowPreparation',
        platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
      );
  static const FushiWindowMethod endStartupWindowPreparation =
      FushiWindowMethod._(
        'endStartupWindowPreparation',
        platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
      );
  static const FushiWindowMethod setCaptionColors = FushiWindowMethod._(
    'setCaptionColors',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod setSystemBackdrop = FushiWindowMethod._(
    'setSystemBackdrop',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod clearTaskbarFlash = FushiWindowMethod._(
    'clearTaskbarFlash',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod setFullscreen = FushiWindowMethod._(
    'setFullscreen',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod isFullscreen = FushiWindowMethod._(
    'isFullscreen',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod setContentOpaque = FushiWindowMethod._(
    'setContentOpaque',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod fullscreenTrace = FushiWindowMethod._(
    'fullscreenTrace',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod reportRasterizedFrameSize =
      FushiWindowMethod._(
        'reportRasterizedFrameSize',
        platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
      );
  static const FushiWindowMethod dartHeartbeat = FushiWindowMethod._(
    'dartHeartbeat',
    platforms: <FushiChannelPlatform>{
      FushiChannelPlatform.windows,
      FushiChannelPlatform.linux,
    },
  );
  static const FushiWindowMethod setWindowIcon = FushiWindowMethod._(
    'setWindowIcon',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod setShortcutIcon = FushiWindowMethod._(
    'setShortcutIcon',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );
  static const FushiWindowMethod setCaptionMaxButtonRect = FushiWindowMethod._(
    'setCaptionMaxButtonRect',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
  );

  /// 原生发给 Dart 的回调。
  static const FushiWindowMethod onCaptionMaxButton = FushiWindowMethod._(
    'onCaptionMaxButton',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
    fromNative: true,
  );
  static const FushiWindowMethod setBorderlessFullscreen = FushiWindowMethod._(
    'setBorderlessFullscreen',
    platforms: <FushiChannelPlatform>{FushiChannelPlatform.macos},
  );

  static const List<FushiWindowMethod> values = <FushiWindowMethod>[
    showStartupWindow,
    beginStartupWindowPreparation,
    endStartupWindowPreparation,
    setCaptionColors,
    setSystemBackdrop,
    clearTaskbarFlash,
    setFullscreen,
    isFullscreen,
    setContentOpaque,
    fullscreenTrace,
    reportRasterizedFrameSize,
    dartHeartbeat,
    setWindowIcon,
    setShortcutIcon,
    setCaptionMaxButtonRect,
    onCaptionMaxButton,
    setBorderlessFullscreen,
  ];
}

/// `app.fushi/windows_ime_guard` 的一个方法：只能取 [FushiWindowsImeGuardMethods] 里的常量。
final class FushiWindowsImeGuardMethod extends FushiChannelMethod {
  const FushiWindowsImeGuardMethod._(super.name, {required super.platforms});
}

/// `app.fushi/windows_ime_guard` 的方法（唯一源：`tool/platform_channels/manifest.dart`）。
abstract final class FushiWindowsImeGuardMethods {
  static const FushiWindowsImeGuardMethod setImeEnabled =
      FushiWindowsImeGuardMethod._(
        'setImeEnabled',
        platforms: <FushiChannelPlatform>{FushiChannelPlatform.windows},
      );

  static const List<FushiWindowsImeGuardMethod> values =
      <FushiWindowsImeGuardMethod>[setImeEnabled];
}
