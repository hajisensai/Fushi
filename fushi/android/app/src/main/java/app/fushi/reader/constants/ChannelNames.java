// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

package app.fushi.reader.constants;

/** Android 实现的平台通道名（唯一源：通道清单）。 */
public final class ChannelNames {
    private ChannelNames() {}

    /**
     * 启动屏收起时机。
     */
    public static final String SPLASH = "app.fushi.reader/splash";

    /**
     * 冷启动原生段计时（进程创建到 Dart main() 之前），get 取一次。Windows runner
     * startup_trace.cpp、Android StartupTrace.java、iOS FushiStartupTrace。
     */
    public static final String STARTUP_TRACE = "app.fushi.reader/startup_trace";

    /**
     * AnkiDroid 制卡。副引擎（app 外查词 / 第二块屏 / 无界面写入）上同样要有（BUG-865）。
     */
    public static final String ANKI = "app.fushi.reader/anki";

    /**
     * :popup 查词弹窗的宿主命令（取初始选区、关窗等），只在 popup 引擎上。
     */
    public static final String POPUP = "app.fushi.reader/popup";

    /**
     * 系统 TTS 与本地音频库查询。副引擎上同样要有：缺了它 app 外查词的本地发音
     * 查询抛 MissingPluginException（BUG-3663）。
     */
    public static final String TTS = "app.fushi.reader/tts";

    /**
     * 自更新安装（Android 装 APK / iOS 跳商店）。
     */
    public static final String UPDATE = "app.fushi.reader/update";

    /**
     * 音量键翻页拦截开关。
     */
    public static final String VOLUME_KEYS = "app.fushi.reader/volume_keys";

    /**
     * 悬浮歌词窗。
     */
    public static final String FLOATING_LYRIC = "app.fushi.reader/floating_lyric";

    /**
     * Android 悬浮词典服务。
     */
    public static final String FLOATING_DICT = "app.fushi.reader/floating_dict";

    /**
     * 查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做
     * 不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典
     * 那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。
     */
    public static final String LOOKUP_IME = "app.fushi.reader/lookup_ime";

    /**
     * Activity 生命周期辅助（移到后台等）。
     */
    public static final String LIFECYCLE = "app.fushi.reader/lifecycle";

    /**
     * 系统字体列表。
     */
    public static final String FONTS = "app.fushi.reader/fonts";

    /**
     * Android SAF 目录 / 文件选择；iOS 目录导入（FushiDirectoryImport.swift）。
     */
    public static final String SAF = "app.fushi.reader/saf";

    /**
     * 自动备份的用户文件夹（SAF 树 + 持久授权，原生 BackupFolderChannel.java；Dart 门面
     * sync/auto_backup/backup_folder_platform.dart）。iOS 的用户文件夹走安全书签，不经本通道。
     */
    public static final String BACKUP_FOLDER = "app.fushi.reader/backup_folder";

    /**
     * 当前默认网络是否不计流量（自动备份的云端副本只在不计流量的网络上传）。Android
     * NetworkStatusChannel.java（isActiveNetworkMetered），iOS FushiNetworkStatus
     * （NWPath 的 isExpensive / isConstrained）。
     */
    public static final String NETWORK_STATUS = "app.fushi.reader/network_status";

    /**
     * Hibiki→Fushi 跨包名迁移（探测/拉起新包、卸载引导、注销系统入口）。
     */
    public static final String MIGRATION = "app.fushi.reader/migration";

    /**
     * 下载保活（Android dataSync 前台服务 + 进度通知 / iOS beginBackgroundTask）。原生侧
     * DownloadKeepAliveService.java / FushiBackgroundDownload.swift，Dart 门面
     * android_download_keep_alive.dart。
     */
    public static final String DOWNLOAD_KEEP_ALIVE = "app.fushi.reader/download_keep_alive";

    /**
     * 切换 app 图标。
     */
    public static final String ICON_SWITCH = "app.fushi.reader/icon_switch";

    /**
     * 长按 app 图标的系统快捷方式（Android launcher shortcuts / iOS quick actions）。
     * Dart 门面 lib/src/platform/app_shortcuts.dart。
     */
    public static final String APP_SHORTCUTS = "app.fushi.reader/app_shortcuts";

    /**
     * 主屏小组件快照：Dart 推快照 JSON（Android widgets/WidgetChannel.kt、Apple
     * FushiHomeWidgets.swift）。Dart 门面 lib/src/platform/widget_snapshot.dart。
     */
    public static final String WIDGETS = "app.fushi.reader/widgets";

    /**
     * 反馈回复后台检查（反馈 yjn-3h8B-7）：主引擎上排 / 撤 Android 纯原生的
     * FeedbackReplyWorker（feedback/FeedbackReplyWorkChannel.kt）。
     */
    public static final String FEEDBACK_REPLY_WORK = "app.fushi.reader/feedback_reply_work";

    /**
     * Android 文件分享（BUG-4740）。share_plus 在 Android 主线程上整份拷贝待分享文件，
     * 大文件直接 ANR；FushiShare.shareFiles 在 Android 上先异步落快照再走这条。
     */
    public static final String SHARE = "app.fushi.reader/share";

    /**
     * 复制图片到系统剪贴板（视频截图 / 阅读器内联图）。
     */
    public static final String CLIPBOARD_IMAGE = "app.fushi.reader/clipboard_image";

    /**
     * 「用其他应用打开」/ 分享进来的书 / 漫画文件（拍板台 oeJzVRQ9p1）。原生侧
     * OpenWithChannel.java 把 content:// 复制进缓存。
     */
    public static final String OPEN_WITH = "app.fushi.reader/open_with";

    /**
     * Android 系统代理（Wi-Fi 手动 / PAC / 全局 HTTP 代理）。副引擎的查词发音 / 网络
     * 词典同样要走代理，所以每种引擎都注册。
     */
    public static final String SYSTEM_PROXY = "app.fushi.reader/system_proxy";

    /**
     * 上次进程退出原因（getHistoricalProcessExitReasons）与 onTrimMemory 记录。
     * Dart 门面 lib/src/diagnostics/previous_exit_log.dart。
     */
    public static final String PROCESS_EXIT = "app.fushi.reader/process_exit";

    /**
     * 系统默认网络变了：互联 P2P 隧道据此通知 iroh 重新探测路径。
     */
    public static final String NETWORK_CHANGE = "app.fushi.reader/network_change";

    /**
     * 阅读器屏幕亮度。
     */
    public static final String SCREEN_BRIGHTNESS = "app.fushi.reader/screen_brightness";

    /**
     * 选区动作（网页搜索等）。主引擎与 :popup 引擎共用同一接缝。
     */
    public static final String SELECTION_ACTIONS = "app.fushi.reader/selection_actions";

    /**
     * 系统画中画（PiP）：把视频页缩成系统小窗（PictureInPictureChannelHandler.java）。
     */
    public static final String PICTURE_IN_PICTURE = "app.fushi.reader/picture_in_picture";

    /**
     * 墨水屏全刷的厂商 EPD 通道（Onyx / 瑞芯微 / NTX，反射探测）。
     */
    public static final String EINK_REFRESH = "app.fushi.reader/eink_refresh";

    /**
     * 第二块屏宿主（双屏掌机下屏 / 外接显示器上的面板）。主进程 SecondScreenDisplay
     * 与面板进程 SecondScreenActivity 各自在自己的引擎上注册同名通道。
     */
    public static final String SECOND_SCREEN = "app.fushi.reader/second_screen";

    /**
     * 通知渠道显示名跟界面语言（拍板台 left3621）：主引擎启动时把「渠道 id → 名字」
     * 整表推给原生 NotificationChannelNames.java。
     */
    public static final String NOTIFICATION_CHANNELS = "app.fushi.reader/notification_channels";

    /**
     * 互联配对链接写 NFC 贴纸（NfcTagWriterChannelHandler）。
     */
    public static final String NFC_TAG_WRITER = "app.fushi.reader/nfc_tag_writer";

    /**
     * 设备自带文字识别：漫画 OCR 的零下载兜底引擎。
     */
    public static final String SYSTEM_OCR = "app.fushi.reader/system_ocr";

    /**
     * 全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。
     */
    public static final String FLOATING_BALL = "app.fushi.reader/floating_ball";

    /**
     * 跨应用语音缓存（拍板 oqk37s3QFL）：主引擎接管采集服务状态；副引擎查词时取最近一段声音。
     */
    public static final String CROSS_APP_AUDIO = "app.fushi.reader/cross_app_audio";

    /**
     * 上锁作品解锁的系统验证（生物识别 / 设备锁屏，拍板台 qiqSbvdxrk）。
     */
    public static final String DEVICE_OWNER_AUTH = "app.fushi.reader/device_owner_auth";

    /**
     * Mihon 扩展宿主（mihon/MihonChannelHandler.kt）。
     */
    public static final String MIHON = "app.fushi.reader/mihon";

    /**
     * 音乐输出设备 / 采样率。
     */
    public static final String MUSIC_OUTPUT = "app.fushi.reader/music_output";

    /**
     * BUG-5542：辅助进程（:popup / :second_screen）只读打开复习库，写入经
     * SrsWriteRelayService 转交主进程执行（拍板 D10）。客户端一侧。
     */
    public static final String SRS_WRITE_RELAY = "app.fushi.reader/srs_write_relay";

    /**
     * BUG-5542 复习写入转交的执行端：主引擎或无界面写入引擎。
     */
    public static final String SRS_WRITE_RELAY_HOST = "app.fushi.reader/srs_write_relay_host";

    /** {@code app.fushi.reader/tts} 在 Android 上的方法名。 */
    public static final class TtsMethods {
        private TtsMethods() {}
        public static final String PLAY_URL = "playUrl";
        public static final String SET_LOCAL_AUDIO_DB = "setLocalAudioDb";
        public static final String LIST_LOCAL_AUDIO_SOURCES = "listLocalAudioSources";
        public static final String QUERY_LOCAL_AUDIO = "queryLocalAudio";
        public static final String EXTRACT_LOCAL_AUDIO = "extractLocalAudio";
        public static final String PLAY_FILE = "playFile";
        public static final String EXTRACT_EMBEDDED_COVER = "extractEmbeddedCover";
        public static final String GET_ENGINES = "getEngines";
        public static final String GET_VOICES = "getVoices";
        public static final String TTS_TO_FILE = "ttsToFile";
        public static final String STOP = "stop";
        public static final String NATIVE_HANDLER_ATTACHED = "nativeHandlerAttached";
    }

    /** {@code app.fushi.reader/lookup_ime} 在 Android 上的方法名。 */
    public static final class LookupImeMethods {
        private LookupImeMethods() {}
        public static final String PERSIST_LANGUAGE = "persistLanguage";
    }

    /** {@code app.fushi.reader/backup_folder} 在 Android 上的方法名。 */
    public static final class BackupFolderMethods {
        private BackupFolderMethods() {}
        public static final String PICK = "pick";
        public static final String RELEASE = "release";
        public static final String CHECK = "check";
        public static final String LIST = "list";
        public static final String UPLOAD = "upload";
        public static final String DOWNLOAD = "download";
        public static final String DELETE = "delete";
    }

    /** {@code app.fushi.reader/network_status} 在 Android 上的方法名。 */
    public static final class NetworkStatusMethods {
        private NetworkStatusMethods() {}
        public static final String IS_UNMETERED = "isUnmetered";
    }
}
