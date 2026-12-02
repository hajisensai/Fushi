// GENERATED FILE - DO NOT EDIT.
// Source: fushi/tool/platform_channels/manifest.dart
// Regenerate: (in fushi/) dart tool/gen_platform_channels.dart

#ifndef RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_
#define RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_

// linux runner 实现的平台通道名（唯一源：通道清单）。
namespace fushi_channels {

// 悬浮歌词窗。
constexpr char kFloatingLyric[] = "app.fushi.reader/floating_lyric";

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

// 集成测试：读悬浮歌词窗的原生状态。
constexpr char kTestFloatingLyric[] = "app.fushi.test/floating_lyric";

}  // namespace fushi_channels

#endif  // RUNNER_FUSHI_CHANNEL_NAMES_LINUX_H_
