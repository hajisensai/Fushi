// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

#ifndef RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_
#define RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_

#include <flutter_linux/flutter_linux.h>

#include <cstring>

// linux runner 实现的平台通道名（唯一源：通道清单）。
namespace fushi_channels {

// 悬浮歌词窗。
constexpr char kFloatingLyric[] = "app.fushi.reader/floating_lyric";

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

// Linux GTK runner：用 Wayland `xdg_activation_v1` token 拉起主窗口。Runner 侧
// `linux/runner/my_application.cc`。
constexpr char kWindowActivation[] = "app.fushi.reader/window_activation";

// 全局悬浮球（系统常驻球 + 截屏 OCR）。契约见 docs/specs/2026-09-28-floating-ball.md。
constexpr char kFloatingBall[] = "app.fushi.reader/floating_ball";

// 桌面取前台应用选区（划词查词）。
constexpr char kForegroundSelection[] = "app.fushi.reader/foreground_selection";

// 桌面从 app 外打开视频（docs/agent/external-video-open.md）。
constexpr char kExternalVideo[] = "app.fushi/external_video";

// 桌面窗口命令（标题栏配色、背景材质、启动显示、心跳等）。
constexpr char kWindow[] = "app.fushi/window";
namespace window_methods {
constexpr char kDartHeartbeat[] = "dartHeartbeat";
}  // namespace window_methods

// 集成测试：读悬浮歌词窗的原生状态。
constexpr char kTestFloatingLyric[] = "app.fushi.test/floating_lyric";

// app.fushi.reader/subtitle_font_fallback 在 linux 上的方法实现：清单登记的每个方法一个纯虚函数。
class SubtitleFontFallbackMethodHandler {
 public:
  virtual ~SubtitleFontFallbackMethodHandler() = default;
  virtual void SubtitleFontFallbackResolveFallbackFaces(FlMethodCall* call) = 0;
};

// 按清单分发 app.fushi.reader/subtitle_font_fallback；清单外的方法一律 NotImplemented。
inline void DispatchSubtitleFontFallback(SubtitleFontFallbackMethodHandler& handler, FlMethodCall* call) {
  const gchar* method = fl_method_call_get_name(call);
  if (std::strcmp(method, subtitle_font_fallback_methods::kResolveFallbackFaces) == 0) {
    handler.SubtitleFontFallbackResolveFallbackFaces(call);
    return;
  }
  fl_method_call_respond_not_implemented(call, nullptr);
}

// app.fushi/window 在 linux 上的方法实现：清单登记的每个方法一个纯虚函数。
class WindowMethodHandler {
 public:
  virtual ~WindowMethodHandler() = default;
  virtual void WindowDartHeartbeat(FlMethodCall* call) = 0;
};

// 按清单分发 app.fushi/window；清单外的方法一律 NotImplemented。
inline void DispatchWindow(WindowMethodHandler& handler, FlMethodCall* call) {
  const gchar* method = fl_method_call_get_name(call);
  if (std::strcmp(method, window_methods::kDartHeartbeat) == 0) {
    handler.WindowDartHeartbeat(call);
    return;
  }
  fl_method_call_respond_not_implemented(call, nullptr);
}

}  // namespace fushi_channels

#endif  // RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_
