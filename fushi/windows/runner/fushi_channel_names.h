// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

#ifndef RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_
#define RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_

// windows runner 实现的平台通道名（唯一源：通道清单）。
namespace fushi_channels {

// 冷启动原生段计时（进程创建到 Dart `main()` 之前），`get` 取一次。Windows runner
// `startup_trace.cpp`、Android `StartupTrace.java`、iOS `FushiStartupTrace`。
constexpr char kStartupTrace[] = "app.fushi.reader/startup_trace";

// 悬浮歌词窗。
constexpr char kFloatingLyric[] = "app.fushi.reader/floating_lyric";

// 查词输入框的输入法语言。桌面 / iOS 上原生侧据此真的切换系统输入法；Android 做
// 不到切换，只把用户选的语言存下来给**原生**查词输入框（悬浮词典 / 弹窗词典
// 那两个 EditText，它们不是 Flutter TextField，吃不到 hintLocales 参数）。
constexpr char kLookupIme[] = "app.fushi.reader/lookup_ime";
namespace lookup_ime_methods {
constexpr char kSetLanguage[] = "setLanguage";
constexpr char kProbe[] = "probe";
}  // namespace lookup_ime_methods

// 系统字体列表。
constexpr char kFonts[] = "app.fushi.reader/fonts";

// 复制图片到系统剪贴板（视频截图 / 阅读器内联图）。
constexpr char kClipboardImage[] = "app.fushi.reader/clipboard_image";

// TODO-617：桌面全局查词浮层（裸 WebView2 / WKWebView / GTK 窗）。
constexpr char kGlobalLookup[] = "app.fushi.reader/global_lookup";

// Windows galgame Hook 台词浮窗：独立的 FloatingLyricWindow 实例。
constexpr char kGalHookText[] = "app.fushi.reader/gal_hook_text";

// 设备自带文字识别：漫画 OCR 的零下载兜底引擎。
constexpr char kSystemOcr[] = "app.fushi.reader/system_ocr";

// 全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。
constexpr char kFloatingBall[] = "app.fushi.reader/floating_ball";

// Windows 进程音频回环采集（galgame 语音）。
constexpr char kAudioLoopback[] = "app.fushi.reader/audio_loopback";

// 桌面取前台应用选区（划词查词）。
constexpr char kForegroundSelection[] = "app.fushi.reader/foreground_selection";

// Windows Magpie 缩放窗口协作。
constexpr char kMagpie[] = "app.fushi.reader/magpie";

// Windows galgame 语音 Hook。
constexpr char kVoiceHook[] = "app.fushi.reader/voice_hook";

// Windows 窗口截图（游戏画面制卡）。
constexpr char kWindowCapture[] = "app.fushi.reader/window_capture";

// 桌面从 app 外打开视频（docs/agent/external-video-open.md）。
constexpr char kExternalVideo[] = "app.fushi/external_video";

// Windows 游戏串流副屏的输入注入。
constexpr char kGameStreamInput[] = "app.fushi/game_stream_input";

// Windows runner 侧显示器 HDR 查询与合成器 HDR 开关。
constexpr char kHdrOutput[] = "app.fushi/hdr_output";

// TODO-1092：Windows 系统强调色 / 主题色实时变更通知。
constexpr char kSystemTheme[] = "app.fushi/system_theme";

// 系统「降低透明度」设置。
constexpr char kSystemTransparency[] = "app.fushi/system_transparency";

// Windows 托盘图标。
constexpr char kTray[] = "app.fushi/tray";

// 桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。
constexpr char kWindow[] = "app.fushi/window";

// Windows 输入法上下文守卫。
constexpr char kWindowsImeGuard[] = "app.fushi/windows_ime_guard";
namespace windows_ime_guard_methods {
constexpr char kSetImeEnabled[] = "setImeEnabled";
}  // namespace windows_ime_guard_methods

}  // namespace fushi_channels

#endif  // RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_
