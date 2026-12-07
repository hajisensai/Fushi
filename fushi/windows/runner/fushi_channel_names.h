// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

#ifndef RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_
#define RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_

#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_result.h>

#include <memory>
#include <string>
#include <utility>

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

// 字幕缺字体回退：按 libass 各平台字体提供者的 `get_fallback` 向系统查每个字符落到的
// 回退字体与字重（拍板台 design-ass-missing-font-fallback / design-ass-font-fallback-mac-linux）。
// 实现：Windows DirectWrite `windows/runner/subtitle_font_fallback*.cpp`；macOS CoreText
// `macos/Runner/FushiSubtitleFontFallback.swift`；Linux fontconfig
// `linux/runner/subtitle_font_fallback*.cc`。
constexpr char kSubtitleFontFallback[] = "app.fushi.reader/subtitle_font_fallback";
namespace subtitle_font_fallback_methods {
constexpr char kResolveFallbackFaces[] = "resolveFallbackFaces";
}  // namespace subtitle_font_fallback_methods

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
namespace window_methods {
constexpr char kShowStartupWindow[] = "showStartupWindow";
constexpr char kBeginStartupWindowPreparation[] = "beginStartupWindowPreparation";
constexpr char kEndStartupWindowPreparation[] = "endStartupWindowPreparation";
constexpr char kSetCaptionColors[] = "setCaptionColors";
constexpr char kSetSystemBackdrop[] = "setSystemBackdrop";
constexpr char kClearTaskbarFlash[] = "clearTaskbarFlash";
constexpr char kSetFullscreen[] = "setFullscreen";
constexpr char kIsFullscreen[] = "isFullscreen";
constexpr char kSetContentOpaque[] = "setContentOpaque";
constexpr char kFullscreenTrace[] = "fullscreenTrace";
constexpr char kReportRasterizedFrameSize[] = "reportRasterizedFrameSize";
constexpr char kDartHeartbeat[] = "dartHeartbeat";
constexpr char kSetWindowIcon[] = "setWindowIcon";
constexpr char kSetShortcutIcon[] = "setShortcutIcon";
constexpr char kSetCaptionMaxButtonRect[] = "setCaptionMaxButtonRect";
constexpr char kOnCaptionMaxButton[] = "onCaptionMaxButton";
}  // namespace window_methods

// Windows 输入法上下文守卫。
constexpr char kWindowsImeGuard[] = "app.fushi/windows_ime_guard";
namespace windows_ime_guard_methods {
constexpr char kSetImeEnabled[] = "setImeEnabled";
}  // namespace windows_ime_guard_methods

// app.fushi.reader/lookup_ime 在 windows 上的方法实现：清单登记的每个方法一个纯虚函数。
class LookupImeMethodHandler {
 public:
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  virtual ~LookupImeMethodHandler() = default;
  virtual void LookupImeSetLanguage(const Call& call, Result result) = 0;
  virtual void LookupImeProbe(const Call& call, Result result) = 0;
};

// 按清单分发 app.fushi.reader/lookup_ime；清单外的方法一律 NotImplemented。
inline void DispatchLookupIme(LookupImeMethodHandler& handler,
                     const LookupImeMethodHandler::Call& call,
                     LookupImeMethodHandler::Result result) {
  const std::string& method = call.method_name();
  if (method == lookup_ime_methods::kSetLanguage) {
    handler.LookupImeSetLanguage(call, std::move(result));
    return;
  }
  if (method == lookup_ime_methods::kProbe) {
    handler.LookupImeProbe(call, std::move(result));
    return;
  }
  result->NotImplemented();
}

// app.fushi.reader/subtitle_font_fallback 在 windows 上的方法实现：清单登记的每个方法一个纯虚函数。
class SubtitleFontFallbackMethodHandler {
 public:
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  virtual ~SubtitleFontFallbackMethodHandler() = default;
  virtual void SubtitleFontFallbackResolveFallbackFaces(const Call& call, Result result) = 0;
};

// 按清单分发 app.fushi.reader/subtitle_font_fallback；清单外的方法一律 NotImplemented。
inline void DispatchSubtitleFontFallback(SubtitleFontFallbackMethodHandler& handler,
                     const SubtitleFontFallbackMethodHandler::Call& call,
                     SubtitleFontFallbackMethodHandler::Result result) {
  const std::string& method = call.method_name();
  if (method == subtitle_font_fallback_methods::kResolveFallbackFaces) {
    handler.SubtitleFontFallbackResolveFallbackFaces(call, std::move(result));
    return;
  }
  result->NotImplemented();
}

// app.fushi/window 在 windows 上的方法实现：清单登记的每个方法一个纯虚函数。
class WindowMethodHandler {
 public:
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  virtual ~WindowMethodHandler() = default;
  virtual void WindowShowStartupWindow(const Call& call, Result result) = 0;
  virtual void WindowBeginStartupWindowPreparation(const Call& call, Result result) = 0;
  virtual void WindowEndStartupWindowPreparation(const Call& call, Result result) = 0;
  virtual void WindowSetCaptionColors(const Call& call, Result result) = 0;
  virtual void WindowSetSystemBackdrop(const Call& call, Result result) = 0;
  virtual void WindowClearTaskbarFlash(const Call& call, Result result) = 0;
  virtual void WindowSetFullscreen(const Call& call, Result result) = 0;
  virtual void WindowIsFullscreen(const Call& call, Result result) = 0;
  virtual void WindowSetContentOpaque(const Call& call, Result result) = 0;
  virtual void WindowFullscreenTrace(const Call& call, Result result) = 0;
  virtual void WindowReportRasterizedFrameSize(const Call& call, Result result) = 0;
  virtual void WindowDartHeartbeat(const Call& call, Result result) = 0;
  virtual void WindowSetWindowIcon(const Call& call, Result result) = 0;
  virtual void WindowSetShortcutIcon(const Call& call, Result result) = 0;
  virtual void WindowSetCaptionMaxButtonRect(const Call& call, Result result) = 0;
};

// 按清单分发 app.fushi/window；清单外的方法一律 NotImplemented。
inline void DispatchWindow(WindowMethodHandler& handler,
                     const WindowMethodHandler::Call& call,
                     WindowMethodHandler::Result result) {
  const std::string& method = call.method_name();
  if (method == window_methods::kShowStartupWindow) {
    handler.WindowShowStartupWindow(call, std::move(result));
    return;
  }
  if (method == window_methods::kBeginStartupWindowPreparation) {
    handler.WindowBeginStartupWindowPreparation(call, std::move(result));
    return;
  }
  if (method == window_methods::kEndStartupWindowPreparation) {
    handler.WindowEndStartupWindowPreparation(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetCaptionColors) {
    handler.WindowSetCaptionColors(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetSystemBackdrop) {
    handler.WindowSetSystemBackdrop(call, std::move(result));
    return;
  }
  if (method == window_methods::kClearTaskbarFlash) {
    handler.WindowClearTaskbarFlash(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetFullscreen) {
    handler.WindowSetFullscreen(call, std::move(result));
    return;
  }
  if (method == window_methods::kIsFullscreen) {
    handler.WindowIsFullscreen(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetContentOpaque) {
    handler.WindowSetContentOpaque(call, std::move(result));
    return;
  }
  if (method == window_methods::kFullscreenTrace) {
    handler.WindowFullscreenTrace(call, std::move(result));
    return;
  }
  if (method == window_methods::kReportRasterizedFrameSize) {
    handler.WindowReportRasterizedFrameSize(call, std::move(result));
    return;
  }
  if (method == window_methods::kDartHeartbeat) {
    handler.WindowDartHeartbeat(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetWindowIcon) {
    handler.WindowSetWindowIcon(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetShortcutIcon) {
    handler.WindowSetShortcutIcon(call, std::move(result));
    return;
  }
  if (method == window_methods::kSetCaptionMaxButtonRect) {
    handler.WindowSetCaptionMaxButtonRect(call, std::move(result));
    return;
  }
  result->NotImplemented();
}

// app.fushi/windows_ime_guard 在 windows 上的方法实现：清单登记的每个方法一个纯虚函数。
class WindowsImeGuardMethodHandler {
 public:
  using Call = flutter::MethodCall<flutter::EncodableValue>;
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  virtual ~WindowsImeGuardMethodHandler() = default;
  virtual void WindowsImeGuardSetImeEnabled(const Call& call, Result result) = 0;
};

// 按清单分发 app.fushi/windows_ime_guard；清单外的方法一律 NotImplemented。
inline void DispatchWindowsImeGuard(WindowsImeGuardMethodHandler& handler,
                     const WindowsImeGuardMethodHandler::Call& call,
                     WindowsImeGuardMethodHandler::Result result) {
  const std::string& method = call.method_name();
  if (method == windows_ime_guard_methods::kSetImeEnabled) {
    handler.WindowsImeGuardSetImeEnabled(call, std::move(result));
    return;
  }
  result->NotImplemented();
}

}  // namespace fushi_channels

#endif  // RUNNER_FUSHI_CHANNEL_NAMES_WINDOWS_H_
