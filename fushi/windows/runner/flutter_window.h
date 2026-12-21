#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include "caption_snap_button.h"
#include "fushi_channel_names.h"
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

#include "attached_text_surface_window.h"
#include "floating_ball_window.h"
#include "floating_lyric_window.h"
#include "global_lookup_window.h"
#include "game_stream_host_mute.h"
#include "game_stream_input.h"
#include "hdr_display_info.h"
#include "ime_association_guard.h"
#include "ime_language_switch.h"
#include "screen_ocr_overlay.h"
#include "system_ocr_channel_host.h"
#include "tray_icon.h"
#include "win32_window.h"
#include "window_capture_reply_queue.h"

// A window that does nothing but host a Flutter view.
//
// 主引擎上登记了方法级契约的 app 通道（window / windows_ime_guard / lookup_ime）由
// 本类实现生成的分发接口（fushi_channel_names.h）：清单加了方法而这里没实现就编译不过。
class FlutterWindow : public Win32Window,
                      public fushi_channels::WindowMethodHandler,
                      public fushi_channels::WindowsImeGuardMethodHandler,
                      public fushi_channels::LookupImeMethodHandler {
 public:
  // 三个接口的 Call / Result 是同一对类型。
  using Call = fushi_channels::WindowMethodHandler::Call;
  using Result = fushi_channels::WindowMethodHandler::Result;

  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  void OnDisplayRecovered() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // fushi_channels::WindowMethodHandler（app.fushi/window）。
  void WindowSetCaptionColors(const Call& call, Result result) override;
  void WindowSetSystemBackdrop(const Call& call, Result result) override;
  void WindowBeginStartupWindowPreparation(const Call& call, Result result) override;
  void WindowEndStartupWindowPreparation(const Call& call, Result result) override;
  void WindowShowStartupWindow(const Call& call, Result result) override;
  void WindowSetCaptionMaxButtonRect(const Call& call, Result result) override;
  void WindowClearTaskbarFlash(const Call& call, Result result) override;
  void WindowSetFullscreen(const Call& call, Result result) override;
  void WindowIsFullscreen(const Call& call, Result result) override;
  void WindowSetContentOpaque(const Call& call, Result result) override;
  void WindowFullscreenTrace(const Call& call, Result result) override;
  void WindowDartHeartbeat(const Call& call, Result result) override;
  void WindowReportRasterizedFrameSize(const Call& call, Result result) override;
  void WindowSetWindowIcon(const Call& call, Result result) override;
  void WindowSetShortcutIcon(const Call& call, Result result) override;

  // fushi_channels::WindowsImeGuardMethodHandler。
  void WindowsImeGuardSetImeEnabled(const Call& call, Result result) override;

  // fushi_channels::LookupImeMethodHandler。
  void LookupImeSetLanguage(const Call& call, Result result) override;
  void LookupImeProbe(const Call& call, Result result) override;
  // 输入语言请求的目标窗口：Flutter view 子窗口，拆窗期间回退到顶层框架。
  HWND LookupImeTargetWindow();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Receives title-bar colors pushed from Dart (app.fushi/window channel).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      caption_channel_;

  // Windows 11 Snap Layouts on the app-drawn maximize button: HTMAXBUTTON hit
  // testing over the rect Dart reports (setCaptionMaxButtonRect), hover /
  // press / click relayed back as onCaptionMaxButton.
  CaptionSnapButton caption_snap_button_;

  // Copies decoded reader images to the Windows clipboard as CF_DIB.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      clipboard_image_channel_;

  // TODO-904 P0 回归：单实例守卫下，第二实例用 WM_COPYDATA 把「用 Fushi 打开视频」
  // 的路径转交给首实例。首实例在 MessageHandler 收到 WM_COPYDATA 后经此 channel 把
  // UTF-8 路径推给 Dart（app.fushi/external_video → _openExternalVideo），复用既有
  // external-video 打开链路，不另造第二套。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      external_video_channel_;

  // TODO-1092: 系统强调色/主题色实时变更通知出口。runner 收到 Windows 的
  // WM_DWMCOLORIZATIONCOLORCHANGED / WM_SETTINGCHANGE("ImmersiveColorSet") /
  // WM_THEMECHANGED 后经此 channel 把 onSystemColorChanged 推给 Dart，触发
  // 动态取色实时刷新（不再等 app 生命周期 resumed）。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      system_theme_channel_;

  // BUG-1450: Dart tells us whether anything editable holds focus; while
  // nothing does we detach the window's IME context so a CJK IME stops eating
  // every shortcut key. See ime_association_guard.h.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      windows_ime_guard_channel_;
  ImeAssociationGuard ime_association_guard_;

  // Wires the ime_guard MethodChannel to ime_association_guard_.
  void RegisterImeGuardChannel();

  // 查词输入框的输入法语言：Dart 说「现在期望日语」，我们在已安装的键盘布局里找
  // 日语那个并切过去，离开查词时切回用户原来的。见 ime_language_switch.h。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      lookup_ime_channel_;
  ImeLanguageSwitcher ime_language_switcher_;
  // Dart 最后一次表达的期望语言。窗口失活时我们会还原用户原来的输入法，重新激活
  // 时按这个值再切回去——否则用户 Alt-Tab 出去一趟回来，查词页面还开着但输入法
  // 已经不是他选的那个了。
  std::wstring desired_lookup_ime_tag_;

  void RegisterLookupImeChannel();

  // Drives the standalone always-on-top desktop lyric strip (the Windows
  // counterpart of Android's FloatingLyricService). See floating_lyric_window.h.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      floating_lyric_channel_;
  std::unique_ptr<FloatingLyricWindow> floating_lyric_window_;

  // Wires the floating_lyric MethodChannel to floating_lyric_window_.
  void RegisterFloatingLyricChannel();

  // 桌面应用外悬浮球（app.fushi.reader/floating_ball，与 Android / iOS 同名通道）。
  // 原生只画球、拖动、吸附、展开动画，并把点了哪颗 / 球在哪报回 Dart；动作全在
  // Dart 执行。契约见 docs/specs/2026-09-30-desktop-system-floating-ball.md。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      floating_ball_channel_;
  std::unique_ptr<FloatingBallWindow> floating_ball_window_;
  void RegisterFloatingBallChannel();
  // 应用外球「截屏识字」的冻结层（spec「截屏识字」）。回调经 floating_ball_channel_。
  std::unique_ptr<ScreenOcrOverlay> screen_ocr_overlay_;
  // startScreenOcrCapture：藏球 → 截球所在显示器 → 显示冻结层 → 回 {png, screen}。
  flutter::EncodableValue StartScreenOcrCapture(const flutter::EncodableMap* args);
  // 关冻结层（不回调）并恢复球。
  void StopScreenOcr();

  // app.fushi.reader/system_ocr 的宿主（实现与工作线程都在
  // system_ocr_channel_host.cpp；这里只持有并转发它的计时器消息）。
  std::unique_ptr<fushi::SystemOcrChannelHost> system_ocr_host_;
  void RegisterSystemOcrChannel();

  // Dedicated galgame Hook text box: a SECOND FloatingLyricWindow instance in
  // rich text-only mode, independent of the audiobook lyric strip.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      gal_hook_text_channel_;
  std::unique_ptr<FloatingLyricWindow> gal_hook_text_window_;
  // Transparent DirectWrite cluster surface attached to the selected game
  // client. This is an independent HWND, not the movable hook text strip.
  std::unique_ptr<AttachedTextSurfaceWindow> attached_text_surface_window_;
  void RegisterGalHookTextChannel();
  // hook 台词浮窗的槽表（hook / OCR 游戏模式）、文案与 OCR 暂停态（show / setToolbarMode）。
  void ApplyGalHookToolbarMode(const flutter::EncodableMap* args);

  // TODO-617: drives the global lookup overlay (bare WebView2 window). The main
  // Dart engine pushes popupJson over this channel; image:// + JS messages route
  // back. See global_lookup_window.h.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      global_lookup_channel_;
  std::unique_ptr<GlobalLookupWindow> global_lookup_window_;
  void RegisterGlobalLookupChannel();
  // 两个 GlobalLookupWindow 实例共用的 image:// / dictmedia:// / 词条取回解析器：
  // 反向调 Dart 的 getMedia，回包里字节与 Content-Type 一起拿（类型只由 Dart 定）。
  GlobalLookupWindow::MediaResolver MakeGlobalLookupMediaResolver();

  // v14 游戏内查词：**第二个** GlobalLookupWindow 实例，专门给 KiriKiri 游戏内那张卡片
  // 出像素。为什么不复用 global_lookup_window_：它是会真的显示在屏幕上的浮窗，借它
  // 取帧等于把它的显隐状态和游戏内卡片的生命周期绑死；且 SendMouseInput 只有
  // composition 实例才有——游戏内卡片的交互全靠它。
  // 本实例**永远离屏**（只 PrewarmWebView，从不 ShowAt），只当渲染器用。
  std::unique_ptr<GlobalLookupWindow> gal_lookup_card_window_;
  // 懒建：只有用户真开启游戏内查词才付 WebView2 的启动代价。
  GlobalLookupWindow* EnsureGalLookupCardWindow();
  // popup 资源目录由 Dart 在 global_lookup 的 "prepare" 里给。游戏内卡片要用同一份
  // popup.html，但它的建立时机（用户开启游戏内查词）晚于 prepare，故在此留存一份。
  std::wstring popup_assets_dir_;

  // TODO-1030 M0: Windows UIA foreground-selection context capture channel.
  // Dart calls captureContext; the UIA work runs on a worker thread and the
  // result is marshalled back via WM_FGSEL_CAPTURE_DONE (see flutter_window.cpp).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      foreground_selection_channel_;
  void RegisterForegroundSelectionChannel();

  // TODO-1162 M0: window_capture channel (Windows-only external-window mining).
  // listWindows enumerates top-level windows; captureWindow grabs a single WGC
  // frame (PNG) off a worker thread. See window_capture.cpp / .h.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_capture_channel_;
  std::unique_ptr<fushi::WindowCaptureReplyQueue> window_capture_replies_;
  void RegisterWindowCaptureChannel();

  // Windows HDR output (docs/specs/2026-10-06-hdr-in-flutter-compositor.md):
  // Dart asks for the monitor's colour space (displayInfo) and switches the
  // compositor HDR output (compositorHdrSupported / setCompositorHdrOutput);
  // WM_DISPLAYCHANGE is pushed back as onDisplayChanged.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      hdr_output_channel_;
  void RegisterHdrOutputChannel();
  // Whether the last SetCompositorHdrOutput turned the HDR output on.
  bool compositor_hdr_output_on_ = false;

  // HDR inside Flutter's own swap chain: the patched engine's
  // FlutterDesktopViewSetHdrOutput, or null on a stock engine.
  using ViewSetHdrOutputFn = bool (*)(FlutterDesktopViewRef, bool, float);
  static ViewSetHdrOutputFn ResolveViewSetHdrOutput();
  // Returns whether the view's HDR output is on afterwards.
  bool SetCompositorHdrOutput(bool enabled, float sdr_white_nits);

  // Underlay composition (same channel: underlayCompositionSupported /
  // setUnderlayComposition): the patched engine's
  // FlutterDesktopViewSetUnderlayComposition, or null on a stock engine.
  using ViewSetUnderlayCompositionFn = void (*)(FlutterDesktopViewRef, bool);
  static ViewSetUnderlayCompositionFn ResolveViewSetUnderlayComposition();
  // Returns false when the engine cannot do it (the request is then a no-op).
  bool SetUnderlayComposition(bool enabled);

  // Magpie 缩放状态监听（仅 Windows）：Magpie 通过
  // RegisterWindowMessage(L"MagpieScalingChanged") 向所有顶层窗口广播缩放状态。
  // runner 收到后经此 channel 把 onScalingChanged 单向推给 Dart（见
  // lib/src/mining/magpie_scaling_channel.dart）。纯 native -> Dart，不注册
  // MethodCallHandler。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      magpie_channel_;
  void RegisterMagpieChannel();

  // Delivers game-stream input only to the explicitly bound foreground HWND.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      game_stream_input_channel_;
  std::unique_ptr<fushi::GameStreamInput> game_stream_input_;
  // 串流「静音主机」：压低被串游戏进程树的音频会话（串流音频照常）。随 unbind 还原。
  fushi::GameStreamHostMute game_stream_host_mute_;
  void RegisterGameStreamInputChannel();

  // RegisterWindowMessageW(L"MagpieScalingChanged") 拿到的运行时消息号。
  // 0 = 尚未注册 / 注册失败，MessageHandler 据此永不误匹配。
  UINT magpie_scaling_message_ = 0;

  // 把一条 MagpieScalingChanged 广播翻译成 Dart 事件推出去。channel 未建好时
  // 静默 no-op。
  void NotifyMagpieScalingChanged(WPARAM wparam, LPARAM lparam);

  // galgame 一键制卡 A 阶段（docs/specs/galgame-mining，仅 Windows）：WASAPI loopback
  // 采集系统混音进环形缓冲。start/stop 管采集，grabRecent 拉最近 N 毫秒 PCM。
  // 见 audio_loopback_capture.cpp / .h。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      audio_loopback_channel_;
  void RegisterAudioLoopbackChannel();

  // galgame 一键制卡 C 阶段（docs/specs/galgame-mining，仅 Windows）：引擎级 voice hook
  // 读侧。open 按游戏 PID 打开隔离组件建好的共享内存，status 轮询 hook 是否就绪，
  // grabRecent 拉最近 N 毫秒干净语音 PCM，close 解除映射。见 voice_hook_reader.cpp / .h。
  // 注入/挂钩代码不在本体，只读共享内存（读不是注入、不被杀软标记）。
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      voice_hook_channel_;
  void RegisterVoiceHookChannel();

  // Applies DWM caption/text colors to the top-level window. Persists across
  // focus changes, so the unfocused title bar keeps following the app theme.
  void ApplyCaptionColors(uint32_t caption_argb, uint32_t text_argb);

  // Glass material: turns the Windows 11 Mica system backdrop on / off behind
  // the (translucent) Flutter view. Returns whether Mica is actually active,
  // so Dart only makes its shell background translucent when DWM really draws
  // something behind it (Windows 10 / older Windows 11 builds return false).
  bool ApplySystemBackdrop(bool mica, bool dark);

  // BUG-2964: the single writer of the main window's DWM frame margins
  // (DwmExtendFrameIntoClientArea), derived from a MainSurfaceState (see
  // main_surface_composition.h).
  void ApplyMainSurfaceComposition();

  // TODO-1092: notify Dart (system_theme_channel_) that the OS accent/theme
  // color changed so ThemeNotifier.refreshSystemPalette() re-reads it live.
  // Safe to call before the channel exists (null-guarded no-op).
  void NotifySystemColorChanged();

  // Loads an image file via WIC, builds big/small HICONs and applies them to
  // the top-level window (WM_SETICON). Returns true if at least one icon was
  // applied. The previous HICONs are destroyed on replacement and in OnDestroy.
  bool ApplyWindowIcon(const std::wstring& path);

  // Owned window icons set via ApplyWindowIcon. nullptr until first applied.
  HICON icon_big_ = nullptr;
  HICON icon_small_ = nullptr;

  // System tray icon + menu (app.fushi/tray). Created when Dart first
  // configures it; menu labels / entries / close-to-tray come from Dart.
  void RegisterTrayChannel();
  // Hides the main window into the tray (close button / Alt+F4 while
  // close-to-tray is on) and tells Dart. Returns false when the tray icon is
  // not showing (then the close goes on as a normal close).
  bool HideToTray();
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      tray_channel_;
  std::unique_ptr<fushi::TrayIcon> tray_;
  bool close_to_tray_ = false;
  bool ask_before_close_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
