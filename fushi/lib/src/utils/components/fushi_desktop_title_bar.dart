import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/underlay_composition.dart'
    show underlayCompositionActive;
import 'package:fushi/src/platform/desktop/macos_traffic_lights.dart';
import 'package:fushi/src/platform/macos_fullscreen_state.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme, isGlassDesign;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_status_bar_color_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/opaque_window_content_claim.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';
import 'package:window_manager/window_manager.dart';

/// App-themed desktop frame used after the native caption is hidden.
///
/// Windows and macOS both run it: `main()` hides the platform caption
/// ([TitleBarStyle.hidden]; on macOS that also hides the three traffic-light
/// buttons) and this widget draws the MD3 replacement — one title bar, one look,
/// on both hosts.
///
/// The frame keeps dragging, maximize/restore and the existing intercepted
/// close lifecycle, while avoiding Win32 caption chrome / AppKit titlebar
/// chrome. Resize is where the two hosts differ: Windows needs the app to
/// forward edge drags (`DragToResizeArea` → `startResizing`, which
/// `window_manager` only implements on Windows/Linux), while AppKit keeps
/// owning the window's own resize border under a full-size content view — so
/// macOS mounts no resize edges at all (see [_resizeEdges]).
class FushiDesktopTitleBar extends StatefulWidget {
  const FushiDesktopTitleBar({
    required this.title,
    required this.child,
    this.leadingInset = 0,
    super.key,
  });

  /// Keep the app frame as compact as the native caption it replaces.
  /// This is intentionally outside [FushiAppUiScale], so the window controls do
  /// not grow with content zoom.
  static const double height = 32;

  /// 关闭按钮的 key（测试按它判断顶栏是否挂着窗口按钮）。
  @visibleForTesting
  static const Key closeButtonKey = ValueKey<String>('fushi_title_bar_close');

  static bool _isEnabled = false;

  /// 宿主窗口的原生平台——本组件里**只**用来回答「宿主 window 插件 / 系统画什么」：
  /// macOS 用系统红绿灯、AppKit 自己拥有四边 resize（`window_manager` 的 macOS
  /// 插件没有 `startResizing`）、原生全屏信号来自 [MacosFullscreenState]；只有
  /// Windows runner 认 HTMAXBUTTON 贴靠命中区。这些都是宿主进程的事实，不随
  /// [ThemeData.platform] / 设计系统变，所以读真实宿主而不是主题平台。
  ///
  /// widget 测试跑在哪台机器上就是哪个宿主，必须显式钉住被测宿主（否则同一用例在
  /// Windows / Linux 与 macOS 开发机上走不同分支）；测试改完要还原成
  /// [_realHostPlatform]。
  @visibleForTesting
  static TargetPlatform Function() debugHostPlatform = _realHostPlatform;

  static TargetPlatform _realHostPlatform() {
    if (Platform.isMacOS) return TargetPlatform.macOS;
    if (Platform.isWindows) return TargetPlatform.windows;
    if (Platform.isLinux) return TargetPlatform.linux;
    if (Platform.isIOS) return TargetPlatform.iOS;
    if (Platform.isAndroid) return TargetPlatform.android;
    return TargetPlatform.fuchsia;
  }

  static bool get _hostIsMacOS => debugHostPlatform() == TargetPlatform.macOS;

  static bool get _hostIsWindows =>
      debugHostPlatform() == TargetPlatform.windows;

  /// True once the app shell has installed its own desktop frame
  /// ([TitleBarStyle.hidden] + this widget). Widgets below the app frame read
  /// it to avoid rendering a second, redundant page header, and `HomePage`
  /// reads it to decide whether the settings tab still needs its own
  /// full-screen shell with a back arrow.
  ///
  /// Deliberately a startup latch and **not** a
  /// `Platform.isWindows || Platform.isMacOS` expression: widget tests never run
  /// `main()`, so a platform-derived value would make the Windows/macOS dev host
  /// and the Linux CI host take different layout branches for the very same
  /// test.
  static bool get isEnabled => _isEnabled;

  /// Latched exactly once from `main()` after the hidden title bar is applied.
  /// One-way on purpose — nothing turns the app frame back off at runtime.
  static void markEnabled() => _isEnabled = true;

  /// Lets tests exercise both shells; production code must use [markEnabled].
  @visibleForTesting
  static set debugIsEnabled(bool value) => _isEnabled = value;

  /// Fullscreen surfaces that do not flow through `window_manager` (notably
  /// media_kit on Windows) acquire an owner here while they directly manipulate
  /// the HWND. Owner semantics prevent one surface from restoring the frame
  /// while another fullscreen surface is still active.
  static final Set<Object> _contentFullscreenOwners = <Object>{};
  static final Object _windowManagerFullscreenOwner = Object();
  static final ValueNotifier<bool> _contentFullscreen = ValueNotifier<bool>(
    false,
  );

  static void setContentFullscreen({
    required Object owner,
    required bool enabled,
  }) {
    final bool changed = enabled
        ? _contentFullscreenOwners.add(owner)
        : _contentFullscreenOwners.remove(owner);
    if (!changed) return;
    // 声明式入口（[FushiTitleBarContentFullscreenScope]）在 build 里上报，而
    // 顶栏是页面的祖先：构建期改 notifier 会在构建中标脏祖先，推到帧尾（与
    // [setCaptionPassthrough] / [setCaptionRevealed] 同一做法）。命令式调用方
    // （视频全屏回调、小窗）不在构建期，照旧同步生效。
    void publish() {
      _contentFullscreen.value = _contentFullscreenOwners.isNotEmpty;
      reassertMacTrafficLights();
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => publish());
    } else {
      publish();
    }
  }

  /// 内容全屏此刻是否收起了自绘顶栏（测试读）。
  static ValueListenable<bool> get contentFullscreen => _contentFullscreen;

  /// 沉浸页的标题行此刻是否隐去（悬停才浮出，见 [_ImmersiveCaptionReveal]）。
  /// macOS 的系统红绿灯不在 Flutter 树里、跟不上标题行的淡出，按它同步显隐。
  static bool _immersiveCaptionConcealed = false;

  static void _setImmersiveCaptionConcealed(bool concealed) {
    if (_immersiveCaptionConcealed == concealed) return;
    _immersiveCaptionConcealed = concealed;
    reassertMacTrafficLights();
  }

  /// macOS 原生红绿灯的显隐真值：顶栏在时显示（任何设计系统都用系统红绿灯，
  /// 用户 2026-10-04），内容全屏收起顶栏时隐藏（否则三个圆点浮在视频 / 阅读
  /// 内容左上角，BUG-973），沉浸页标题行隐去时也隐藏（悬停浮出时一起回来）。
  /// AppKit 进出原生全屏会重建标题栏视图、复位 `isHidden`，所以退出全屏后
  /// 调用方要再断言一次。非 macOS no-op。
  ///
  /// macOS **原生全屏**例外：红绿灯在系统自动隐去的全屏标题栏里，指针移到屏幕
  /// 顶边才随菜单栏滑出、不会常驻内容上；这时把它们设成 hidden，滑出来的标题栏
  /// 就是空的（用户 2026-10-31「全屏状态看不到交通灯」）。
  static void reassertMacTrafficLights() {
    final bool nativeFullscreen =
        MacosFullscreenState.instance.isFullscreen.value;
    unawaited(
      // 两个隐藏理由在原生全屏下都不成立：沉浸页标题行在原生全屏时随自绘顶栏
      // 一起卸掉（hideFrame），它的「隐去」真值只在卸载帧末才被 dispose 清零；
      // 这里直接排除，不依赖那一帧的先后。
      setMacOSTrafficLightsHidden(
        (_contentFullscreen.value && !nativeFullscreen) ||
            (_immersiveCaptionConcealed && !nativeFullscreen),
      ),
    );
  }

  /// Keep the app frame in sync with the fullscreen state owned by
  /// `window_manager`.
  ///
  /// On Windows, window_manager only emits `leave-full-screen` when WM_SIZE is
  /// `SIZE_RESTORED`. Exiting fullscreen back to a previously maximized window
  /// remains `SIZE_MAXIMIZED`, so that event never arrives. Callers which set or
  /// read native fullscreen therefore update this stable owner directly.
  static void setWindowManagerFullscreen(bool enabled) {
    setContentFullscreen(
      owner: _windowManagerFullscreenOwner,
      enabled: enabled,
    );
  }

  static bool get isWindowManagerFullscreen =>
      _contentFullscreenOwners.contains(_windowManagerFullscreenOwner);

  /// 页面自带底色时（阅读器预设纸色等），顶栏跟它走而不是根主题的
  /// `colorScheme.surface`——顶栏挂在 Navigator 外，`Theme.of` 只读得到根主题，
  /// 页面不上报就会在页面顶上切出一条异色带。
  ///
  /// 与全屏同一套 owner 语义：多个 owner 同时在场时取最近一次**首次**上报的
  /// 那个（插入序最后一个，同一 owner 改色不改位次）；全部撤回即回落到根主题。
  /// 页面一般不直接调，而是用 [FushiTitleBarColorScope]（它负责「被别的整页
  /// 盖住时撤回」与 dispose）。
  static final Map<Object, FushiTitleBarColors> _pageColorOwners =
      <Object, FushiTitleBarColors>{};
  static final ValueNotifier<FushiTitleBarColors?> _pageColors =
      ValueNotifier<FushiTitleBarColors?>(null);

  /// 当前生效的页面配色；null = 用根主题。
  static ValueListenable<FushiTitleBarColors?> get pageColors => _pageColors;

  /// 页面把自己的控件（浏览器的横向标签栏）画进标题行时登记的 owner。有 owner
  /// 时标题行左侧不再是整条拖动区：除窗口按钮组（及 macOS 红绿灯留位）外整行
  /// 不吃指针，命中落到下面页面画在同一高度的控件上；拖动由页面自己在空白处
  /// 挂 `DragToMoveArea` 负责（Chrome / Edge 标签栏空白处拖窗）。与配色同一套
  /// owner 语义，页面一般用 [FushiTitleBarPassthroughScope]。
  static final Set<Object> _captionPassthroughOwners = <Object>{};
  static final ValueNotifier<bool> _captionPassthrough = ValueNotifier<bool>(
    false,
  );

  /// 是否有页面接管了标题行（测试与页面布局读）。
  static ValueListenable<bool> get captionPassthrough => _captionPassthrough;

  static void setCaptionPassthrough({
    required Object owner,
    required bool enabled,
  }) {
    final bool changed = enabled
        ? _captionPassthroughOwners.add(owner)
        : _captionPassthroughOwners.remove(owner);
    if (!changed) return;
    void publish() =>
        _captionPassthrough.value = _captionPassthroughOwners.isNotEmpty;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => publish());
    } else {
      publish();
    }
  }

  /// 沉浸页自己的 chrome 正显示时登记的 owner（视频播放页控制条浮出时）。有 owner
  /// 时沉浸标题行跟着浮出（[_ImmersiveCaptionReveal]），不必先在窗口顶边停留：
  /// 播放器的控制条一出来，窗口按钮与拖动区就在（mpv / PotPlayer 同款），否则
  /// 播放中想拖窗口只能摸到顶边那 8 像素再等一下，用户读作「播放器里窗口拖不动」
  /// （反馈 BEX2_5K1zV，BUG-3929）。与配色同一套 owner 语义，页面一般用
  /// [FushiTitleBarRevealScope]。
  static final Set<Object> _captionRevealOwners = <Object>{};
  static final ValueNotifier<bool> _captionRevealRequested =
      ValueNotifier<bool>(false);

  /// 是否有沉浸页要求标题行此刻浮出（测试读）。
  static ValueListenable<bool> get captionRevealRequested =>
      _captionRevealRequested;

  static void setCaptionRevealed({
    required Object owner,
    required bool revealed,
  }) {
    final bool changed = revealed
        ? _captionRevealOwners.add(owner)
        : _captionRevealOwners.remove(owner);
    if (!changed) return;
    void publish() =>
        _captionRevealRequested.value = _captionRevealOwners.isNotEmpty;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => publish());
    } else {
      publish();
    }
  }

  /// 顶栏常驻、版面把标题行那一条让给背景的沉浸页（音乐歌词页、有声书歌词模式、
  /// 游戏串流）登记的 owner。有 owner 时沉浸标题行变成「隐形拖动条」：拖动区
  /// 始终可命中（按住拖动整个窗口、双击最大化，与普通页同一份 `DragToMoveArea`），
  /// 窗口按钮仍隐去，指针进入这一条短暂停留后才淡入、离开淡出——不再靠窗口
  /// 最顶边 8px + 400ms 停留（那 8px 在 Windows 窗口化时压着顶边 resize 把手，
  /// BUG-4115）。用户 2026-11-04 否决了「按钮常显」。页面一般用
  /// [FushiTitleBarDragBandScope]。
  static final Set<Object> _captionDragBandOwners = <Object>{};
  static final ValueNotifier<bool> _captionDragBand = ValueNotifier<bool>(
    false,
  );

  /// 是否有沉浸页要求隐形拖动条（测试读）。
  static ValueListenable<bool> get captionDragBand => _captionDragBand;

  static void setCaptionDragBand({
    required Object owner,
    required bool enabled,
  }) {
    final bool changed = enabled
        ? _captionDragBandOwners.add(owner)
        : _captionDragBandOwners.remove(owner);
    if (!changed) return;
    void publish() =>
        _captionDragBand.value = _captionDragBandOwners.isNotEmpty;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => publish());
    } else {
      publish();
    }
  }

  /// 此刻能否由 app 发起「拖动整个窗口」（[FushiWindowDragArea] 读）：装了自绘
  /// 顶栏且不在内容全屏（全屏下窗口不能拖）。
  static bool get windowDragAvailable =>
      _isEnabled && !_contentFullscreen.value;

  /// 标题行拖动区上的**单击**（没拖、也不是双击）的订阅者，参数是全局坐标。
  ///
  /// 标题行叠在整个 Navigator 之上：页面里的全屏层（查词弹窗的 dismiss
  /// barrier）在这一条里命中不到——拖动区先吃掉了指针。沉浸页的隐形拖动条
  /// （[setCaptionDragBand]）更是常驻可命中，点窗口最顶部关不掉查词弹窗
  /// （BUG-4475）。单击转发给订阅者，由页面按「点在弹窗外」处理；拖动 / 双击
  /// 最大化照旧归窗口。
  static final Set<ValueChanged<Offset>> _captionTapListeners =
      <ValueChanged<Offset>>{};

  static void addCaptionTapListener(ValueChanged<Offset> listener) =>
      _captionTapListeners.add(listener);

  static void removeCaptionTapListener(ValueChanged<Offset> listener) =>
      _captionTapListeners.remove(listener);

  static void _notifyCaptionTap(Offset globalPosition) {
    for (final ValueChanged<Offset> listener in List<ValueChanged<Offset>>.of(
      _captionTapListeners,
    )) {
      listener(globalPosition);
    }
  }

  /// 接管标题行的页面必须让开的左右宽度：macOS 左侧系统红绿灯留位；
  /// Windows / Linux 右侧 MD3 窗口按钮组 + 组右侧页边。未装自绘顶栏时为零。
  static EdgeInsets captionReservedInsets(BuildContext context) {
    if (!_isEnabled) return EdgeInsets.zero;
    if (_hostIsMacOS) {
      return const EdgeInsets.only(left: _kTrafficLightsReserve);
    }
    return EdgeInsets.only(
      right: _kCaptionGroupWidth + FushiDesignTokens.of(context).spacing.page,
    );
  }

  /// 沉浸页顶部 padding 里属于自绘顶栏的那一段（悬停浮出的窗口按钮让位，不是
  /// 系统安全区）：页面的悬浮胶囊按 padding 排在它下面，正文 / 画面要多吃这一条
  /// 显示面积时从自己的顶部预留里扣掉它（用户 2026-10-30「目的只是为了更多显示
  /// 面积」）。未装自绘顶栏 / 内容全屏时为 0。
  static double get immersiveCaptionInset =>
      _isEnabled && !_contentFullscreen.value ? height : 0;

  static void setPageColors({
    required Object owner,
    required FushiTitleBarColors? colors,
  }) {
    if (colors == null) {
      if (_pageColorOwners.remove(owner) == null) return;
    } else {
      if (_pageColorOwners[owner] == colors) return;
      _pageColorOwners[owner] = colors;
    }
    // 上报方通常在自己的 build 里调用，而顶栏是它的祖先：build 阶段直接改
    // notifier 会在构建中把祖先标脏（断言失败）。挪到本帧收尾再发布，下一帧
    // 顶栏重画。其余阶段（dispose、动画状态回调）立即发布。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _publishPageColors(),
      );
    } else {
      _publishPageColors();
    }
  }

  static void _publishPageColors() {
    _pageColors.value = _pageColorOwners.isEmpty
        ? null
        : _pageColorOwners.values.last;
  }

  final Widget title;
  final Widget child;
  final double leadingInset;

  @override
  State<FushiDesktopTitleBar> createState() => _FushiDesktopTitleBarState();
}

class _FushiDesktopTitleBarState extends State<FushiDesktopTitleBar>
    with WindowListener, StateResourceScope<FushiDesktopTitleBar> {
  bool _isMaximized = false;

  /// 窗口是否在前台。失焦时窗口按钮组整体降低强调（与系统标题栏失焦变灰
  /// 同一语义），颜色仍全部取主题。
  bool _isFocused = true;

  /// macOS 原生全屏的 chrome 所有者（与 window_manager 那个所有者并列，互不覆盖）。
  final Object _macosNativeFullscreenOwner = Object();

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    onTeardown(() => windowManager.removeListener(this));
    if (FushiDesktopTitleBar._hostIsMacOS) {
      // macOS 上 window_manager 的 [WindowListener] 收不到全屏通知：
      // macos_window_utils 持有 NSWindow.delegate 并把它的 delegate 覆盖掉。
      // [MacosFullscreenState] 挂的是 NSWindowDelegate，AppKit 在**所有**入口
      // （快捷键 / 「显示」菜单 / 系统全屏手势）上都发，是唯一能覆盖全部路径的信号。
      listenTo(
        MacosFullscreenState.instance.isFullscreen,
        _onMacosFullscreenChanged,
      );
      unawaited(MacosFullscreenState.instance.ensureRegistered());
      _onMacosFullscreenChanged();
    }
    // Windows 11 贴靠布局：最大化按钮的点击可能由原生命中区回传
    // （caption_snap_button.h），与 Flutter 侧点击走同一个处理。
    WindowCaptionChannel.onCaptionMaxButtonClick = _toggleMaximize;
    onTeardown(() {
      if (WindowCaptionChannel.onCaptionMaxButtonClick == _toggleMaximize) {
        WindowCaptionChannel.onCaptionMaxButtonClick = null;
      }
    }, slot: #captionMaxClick);
    unawaited(_readInitialWindowState());
  }

  /// macOS 原生全屏时收起自绘顶栏（全屏下窗口既不能拖也不能缩放，留着就是一条
  /// 纯浪费的横带），退出全屏再把它挂回来。
  ///
  /// 顺带重申交通灯隐藏：`toggleFullScreen` 会重建标题栏视图，可能把
  /// `standardWindowButton.isHidden` 复位——复位后三个圆点会浮在 Flutter 内容
  /// 左上角，正好压住自绘顶栏的标题（BUG-973 同一根因）。
  void _onMacosFullscreenChanged() {
    final bool fullscreen = MacosFullscreenState.instance.isFullscreen.value;
    FushiDesktopTitleBar.setContentFullscreen(
      owner: _macosNativeFullscreenOwner,
      enabled: fullscreen,
    );
    if (!fullscreen) {
      FushiDesktopTitleBar.reassertMacTrafficLights();
    }
  }

  Future<void> _readInitialWindowState() async {
    try {
      final List<bool> state = await Future.wait<bool>(<Future<bool>>[
        windowManager.isMaximized(),
        windowManager.isFullScreen(),
        windowManager.isFocused(),
      ]);
      if (!mounted) return;
      FushiDesktopTitleBar.setWindowManagerFullscreen(state[1]);
      setState(() {
        _isMaximized = state[0];
        _isFocused = state[2];
      });
    } catch (error) {
      debugPrint('[Fushi] failed to read initial window state: $error');
    }
  }

  @override
  void dispose() {
    releaseResources();
    if (FushiDesktopTitleBar._hostIsMacOS) {
      FushiDesktopTitleBar.setContentFullscreen(
        owner: _macosNativeFullscreenOwner,
        enabled: false,
      );
    }
    super.dispose();
  }

  @override
  void onWindowMaximize() {
    setState(() => _isMaximized = true);
  }

  @override
  void onWindowUnmaximize() {
    setState(() => _isMaximized = false);
  }

  @override
  void onWindowFocus() {
    if (!_isFocused) setState(() => _isFocused = true);
  }

  @override
  void onWindowBlur() {
    if (_isFocused) setState(() => _isFocused = false);
  }

  @override
  void onWindowEnterFullScreen() {
    FushiDesktopTitleBar.setWindowManagerFullscreen(true);
  }

  @override
  void onWindowLeaveFullScreen() {
    FushiDesktopTitleBar.setWindowManagerFullscreen(false);
  }

  void _minimize() {
    unawaited(windowManager.minimize());
  }

  void _toggleMaximize() {
    unawaited(_toggleMaximizeAndSync());
  }

  Future<void> _toggleMaximizeAndSync() async {
    try {
      final bool maximized = await windowManager.isMaximized();
      if (maximized) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
      final bool applied = await windowManager.isMaximized();
      if (!mounted || _isMaximized == applied) return;
      setState(() => _isMaximized = applied);
    } catch (error) {
      debugPrint('[Fushi] failed to toggle window maximize state: $error');
    }
  }

  void _close() {
    // main.dart installs setPreventClose(true), so this still runs the existing
    // bounded data flush and fast-exit path instead of destroying the engine.
    unawaited(windowManager.close());
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<bool>(
      valueListenable: FushiDesktopTitleBar._contentFullscreen,
      builder: (BuildContext context, bool contentFullscreen, Widget? child) {
        final bool hideFrame = contentFullscreen;
        // 底层合成（underlay_composition.dart）：这层 surface 底色盖着整个 Navigator，
        // 开着时必须让开，否则垫在 Flutter 下面的 WebView2 子窗口透不出来。
        final Widget frame = ValueListenableBuilder<bool>(
          valueListenable: underlayCompositionActive,
          builder: (BuildContext context, bool underlay, Widget? navigator) {
            final Color frameColor = underlay
                ? Colors.transparent
                : colors.surface;
            // BUG-5888：这层底色决定窗口内容是否整窗不透明——它盖在每个路由下面，
            // 不透明时任何页面（含首页 0.6 的外壳底色）都透不到主窗表面。告诉
            // Windows runner，主窗表面在 Mica 下也按不透明合成，全屏跳变的过渡
            // 快照才能留在视图底下，不露出纯色材质。底层合成时这里让开，但页面
            // 只在 WebView2 宿主窗上方让开（underlay_composition.dart 的契约），
            // 整窗仍被 Flutter 或 WebView2 盖满。哪天这层为了透出 Mica 改成半透明，
            // 认领随颜色自动撤掉，表面回到透底。
            return OpaqueWindowContentClaim(
              enabled: underlay || frameColor.a >= 1.0,
              child: ColoredBox(color: frameColor, child: navigator),
            );
          },
          // 叠放而不是竖排（2026-10-06「app 顶栏和主要界面没有融为一体」）：
          // 曾经是 Column[标题行, Expanded(页面)]——页面从 y = 32 才开始画，
          // 标题行是一条独立的带子，详情页的 fanart / 模糊背景在它下沿被一刀
          // 切开，左栏封面顶端也被这条线截掉。
          //
          // 现在页面占满整个窗口（从 y = 0 画起），标题行浮在它上面；页面经
          // MediaQuery 顶部 padding 拿到标题行的让位高度（与状态栏 / 刘海同一
          // 约定：Scaffold 顶栏、SafeArea、[MediaDetailLayout] 自动让开），
          // 背景与可滚动内容照常铺到标题行底下，标题行本身透明。
          //
          // 上报了页面配色的沉浸页（阅读器纸色、视频 / 串流黑底、漫画底色、
          // 歌词背景，见 [FushiTitleBarColorScope]）占满整个窗口、**不让位**
          // （用户 2026-10-30「顶栏条默认视频、小说、漫画、音乐都要占满」）：
          // 页面 MediaQuery 就是整窗（顶部 padding 仍让出标题行高度，页面的
          // 悬浮胶囊排在它下面）；标题行
          // 平时隐去，指针移到窗口顶边才浮出（[_ImmersiveCaptionReveal]），
          // 浮出时盖在页面顶端、不改页面版面；macOS 的系统红绿灯随标题行一起
          // 隐去 / 浮出（用户 2026-10-30）。普通页与沉浸页版面相同（页面整窗、
          // 顶部 padding 让出标题行），只差标题行是否常显，子树结构恒定，
          // 不会重挂 Navigator。
          child: ValueListenableBuilder<FushiTitleBarColors?>(
            valueListenable: FushiDesktopTitleBar._pageColors,
            builder: (BuildContext context, FushiTitleBarColors? page, Widget? _) {
              final double caption = hideFrame
                  ? 0
                  : FushiDesktopTitleBar.height;
              final bool immersive = page != null;
              // 标题行高度交成页面的顶部 padding：画面 / 背景从窗口顶端铺起，
              // 页面自己的悬浮胶囊（返回 / 动作组）排在标题行下面，悬停浮出
              // 的窗口按钮不会压住它们（用户 2026-10-30）。
              final double inset = caption;
              return LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  // The caption does not consume layout height: the page gets
                  // the whole window plus a top inset.
                  final MediaQueryData mediaQuery = MediaQuery.of(context);
                  return Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: MediaQuery(
                          data: mediaQuery.copyWith(
                            size: constraints.biggest,
                            padding: mediaQuery.padding.copyWith(
                              top: mediaQuery.padding.top + inset,
                            ),
                            viewPadding: mediaQuery.viewPadding.copyWith(
                              top: mediaQuery.viewPadding.top + inset,
                            ),
                          ),
                          child: widget.child,
                        ),
                      ),
                      if (!hideFrame)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: FushiDesktopTitleBar.height,
                          child: ValueListenableBuilder<bool>(
                            valueListenable:
                                FushiDesktopTitleBar._captionDragBand,
                            builder:
                                (
                                  BuildContext context,
                                  bool dragBand,
                                  Widget? _,
                                ) => _ImmersiveCaptionReveal(
                                  enabled: immersive,
                                  dragBand: dragBand,
                                  builder:
                                      (
                                        BuildContext context,
                                        bool controlsShown,
                                      ) => ValueListenableBuilder<bool>(
                                        valueListenable: FushiDesktopTitleBar
                                            ._captionPassthrough,
                                        builder:
                                            (
                                              BuildContext context,
                                              bool passthrough,
                                              Widget? _,
                                            ) => _buildCaptionRow(
                                              context,
                                              page,
                                              passthrough: passthrough,
                                              controlsShown: controlsShown,
                                            ),
                                      ),
                                ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        );
        // Keep resize ownership in the same state machine as the caption.
        // VirtualWindowFrame maintains its own event-only maximized/fullscreen
        // cache, which is vulnerable to the same missing Windows leave event.
        // Fullscreen omits resize hit targets entirely; maximized windows keep
        // them disabled until the native state is explicitly re-read above.
        //
        // The wrapper widget type is invariant on purpose: swapping between
        // `frame` and `DragToResizeArea(child: frame)` makes
        // `Widget.canUpdate` false at this slot on every fullscreen flip, which
        // deactivates and re-inflates the whole subtree below — including the
        // keyless global-shortcut Focus node and the FushiFocusRoot controller,
        // so focus is lost on each F11 / media fullscreen toggle. State is
        // expressed through `enableResizeEdges` instead; an empty list makes
        // every edge a bare `Container()` with no gesture target, which is
        // exactly the zero-hit-area semantics the removed branch had.
        return DragToResizeArea(
          enableResizeEdges: _resizeEdges(hideFrame: hideFrame),
          child: frame,
        );
      },
    );
  }

  /// 顶栏本体。底色 / 前景优先取页面上报的 [FushiTitleBarColors]（阅读器纸色），
  /// 没有上报时用根主题。
  ///
  /// [passthrough]：有页面把控件画进了标题行（[FushiDesktopTitleBar.setCaptionPassthrough]），
  /// 此时底色层与左侧拖动区都不吃指针，只有窗口按钮组仍是命中目标。
  Widget _buildCaptionRow(
    BuildContext context,
    FushiTitleBarColors? page, {
    required bool passthrough,
    required bool controlsShown,
  }) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 没有页面上报色 = 标题行浮在页面上、完全透明：页面背景（含详情页
    // fanart）从窗口顶端铺起，与下面的主界面是同一张，没有接缝。
    // 沉浸页的标题行悬停才浮出、盖在页面顶端：同样透明，只留按钮
    // 组与柔光，不在画面 / 正文上压一条实色带。
    // 窗口按钮按平台而不是按设计系统（用户 2026-10-04）：macOS 一律用系统原生
    // 红绿灯（左上角，顶栏只给它们留位），Windows / Linux 一律是 MD3 那组按钮。
    final bool trafficLights = FushiDesktopTitleBar._hostIsMacOS;
    //
    // macOS 的平台视图（阅读器 / 漫画的 WKWebView）是真 NSView：引擎只在 Flutter
    // 实际画在它上面的区域截获鼠标，全透明的标题行一点就落进 WebView、拖不动
    // 窗口。沉浸页标题行浮出时铺一层肉眼不可见（1/255）的页面底色，让这一条
    // 归 Flutter 命中；隐去时（透明度 0 不绘制）照旧把点击交给页面。
    final Color captionFill = page != null && trafficLights
        ? page.background.withAlpha(1)
        : Colors.transparent;
    // 柔光垫在页面底色上（沉浸页）或根主题表面色上（普通页）。
    final Color haloBase = page == null
        ? colors.surface
        : Color.alphaBlend(page.background, colors.surface);
    return Container(
      height: FushiDesktopTitleBar.height,
      // 底色是不透明命中层（ColoredBox），接管模式下改由不吃指针的底层画。
      color: passthrough ? null : captionFill,
      child: Stack(
        fit: StackFit.expand,
        // 窗口按钮背后的柔光可以画出标题行（向下渐隐到 0），不裁。
        clipBehavior: Clip.none,
        children: <Widget>[
          if (passthrough) IgnorePointer(child: ColoredBox(color: captionFill)),
          // 透明标题行浮在页面背景（如详情页 fanart）上时，窗口按钮背后垫一团
          // 无硬边的柔光保证可读：右上角起的径向渐变，压扁成椭圆，边缘处
          // 不透明度已降到 0。只给 Windows 那组按钮（macOS 红绿灯是系统画的）。
          //
          // M3E 按钮组自己有一枚半透明 tonal 胶囊，柔光只负责让胶囊四周的
          // 背景过渡柔和、不出硬边：峰值比旧版低、渐隐半径更大，胶囊整枚落在
          // 最浓的那一段里。墨水屏不画（降级为胶囊描边，无填色）。
          // Apple 设计系统没有胶囊，柔光直接托住扁平字形的可读性。
          if (!trafficLights && !isEinkTheme(context))
            Positioned(
              top: 0,
              right: 0,
              width: _kCaptionHaloExtent,
              height: _kCaptionHaloExtent,
              child: IgnorePointer(
                child: Transform(
                  alignment: Alignment.topRight,
                  transform: Matrix4.diagonal3Values(1, 0.26, 1),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment.topRight,
                        radius: 1,
                        colors: <Color>[
                          haloBase.withValues(alpha: 0.5),
                          haloBase.withValues(alpha: 0.36),
                          haloBase.withValues(alpha: 0.12),
                          haloBase.withValues(alpha: 0),
                        ],
                        stops: const <double>[0, 0.42, 0.74, 1],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          _buildCaptionControls(
            trafficLights,
            page,
            passthrough: passthrough,
            controlsShown: controlsShown,
          ),
        ],
      ),
    );
  }

  Widget _buildCaptionControls(
    bool trafficLights,
    FushiTitleBarColors? page, {
    required bool passthrough,
    required bool controlsShown,
  }) {
    return Row(
      children: <Widget>[
        // 系统红绿灯画在原生标题栏视图里，浮在这块留位之上。
        if (trafficLights) const SizedBox(width: _kTrafficLightsReserve),
        // 接管模式：这一段留给页面画在下面的控件（标签栏），本层不放任何命中
        // 目标；页面自己在空白处挂拖动区。
        if (passthrough)
          const Expanded(child: SizedBox.shrink())
        else
          Expanded(
            child: _CaptionTapForwarder(
              child: DragToMoveArea(
                // 拖动区必须撑满整条标题栏高度：去掉标题文字后 Row 里只剩无高度的
                // 占位（SizedBox 宽 / Spacer），Row 会塌成 0 高，命中测试永远落不进
                // DragToMoveArea，顶栏就拖不动了（2026-10-04 用户报）。
                child: SizedBox.expand(
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: trafficLights
                            ? math.max(
                                0,
                                widget.leadingInset - _kTrafficLightsReserve,
                              )
                            : widget.leadingInset,
                      ),
                      // 顶部控制条只做拖动区 + 窗口按钮，不显示页面标题（用户
                      // 2026-10-04）；页面自己的大标题 / 顶栏负责标题。[title] 仍
                      // 保留在参数里，供无障碍窗口名等后续用途。
                      const Spacer(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (!trafficLights) ...<Widget>[
          // M3E 窗口按钮组：三枚小号 standard 图标按钮收进一枚 tonal 胶囊；
          // 右缘与页面浮动页头的动作组同一条页边（[FushiSpacingTokens.page]），
          // 竖直方向在 32 高的标题行里居中。
          // 隐形拖动条模式下按钮隐去时不吃指针：看不见的关闭键不能一点就关窗。
          // 拖动区不受影响（[_ImmersiveCaptionReveal.dragBand]）。
          IgnorePointer(
            ignoring: !controlsShown,
            child: _FushiCaptionButtonGroup(
              page: page,
              active: _isFocused,
              children: <Widget>[
                _FushiCaptionButton(
                  glyph: _CaptionGlyph.minimize,
                  page: page,
                  active: _isFocused,
                  onPressed: _minimize,
                ),
                _FushiCaptionButton(
                  glyph: _CaptionGlyph.maximize,
                  maximized: _isMaximized,
                  // 只有 Windows runner 认 HTMAXBUTTON 命中区（贴靠布局）。
                  snapLayouts: FushiDesktopTitleBar._hostIsWindows,
                  page: page,
                  active: _isFocused,
                  onPressed: _toggleMaximize,
                ),
                _FushiCaptionButton(
                  key: FushiDesktopTitleBar.closeButtonKey,
                  glyph: _CaptionGlyph.close,
                  page: page,
                  active: _isFocused,
                  onPressed: _close,
                ),
              ],
            ),
          ),
          // 组右侧的页边留白仍是拖动区（右上角另有顶边 resize 把手）。
          _CaptionTapForwarder(
            child: DragToMoveArea(
              child: SizedBox(
                width: FushiDesignTokens.of(context).spacing.page,
                height: FushiDesktopTitleBar.height,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 哪些边由 app 自己转发拖拽给原生「开始改变窗口大小」。
  ///
  /// macOS 恒为空表：`window_manager` 的 macOS 插件根本没有 `startResizing`
  /// （只有 Windows/Linux 实现），挂上去点一下就是 `MissingPluginException`；
  /// 而 AppKit 在 full-size content view 下仍然自己拥有窗口四边的 resize 边框，
  /// 本来就不需要 app 代劳。Windows 侧维持原状：全屏无命中区、最大化时禁用，
  /// 其余只接管顶边三段（左右下三边由 runner 的非客户区命中测试处理）。
  List<ResizeEdge> _resizeEdges({required bool hideFrame}) {
    if (FushiDesktopTitleBar._hostIsMacOS) return const <ResizeEdge>[];
    if (hideFrame || _isMaximized) return const <ResizeEdge>[];
    return const <ResizeEdge>[
      ResizeEdge.topLeft,
      ResizeEdge.top,
      ResizeEdge.topRight,
    ];
  }
}

/// 沉浸页（[FushiTitleBarColorScope] 上报了配色的阅读 / 播放页）的标题行：平时
/// 透明且不吃指针，页面内容照常铺到窗口顶端、顶端那一截照常可点；指针在窗口
/// 最顶边（[_kImmersiveRevealEdge]）**停留** [_kImmersiveRevealDwell] 才淡入，之后
/// 在整条标题行高度的带子里都保持显示，离开带子淡出。从下面移到带子里的正文上、
/// 手滑划出窗口顶边再划回来都只是路过，不浮出——浮出的标题行会盖住顶部几行字的
/// 点击查词（用户 2026-10-31「这样小说又不能点击查词了」「手滑划出去再回来就有
/// 交通灯然后导致点不到了」）。键盘焦点走进窗口按钮（Tab 遍历）时也
/// 保持显示，看不见的按钮不能被聚焦后还看不见。触摸 / 触控笔没有悬停：在带子里
/// 按下即浮出，下一次在带子外按下才隐去（纯触屏的 Windows 用户也要够得着窗口按钮）。
///
/// [enabled] 为 false 时原样常显（普通页 / macOS）；结构恒定，开关切换不重挂
/// 标题行子树。时长走 [fushiMotionDuration]（墨水屏 / 减弱动效归零）。
///
/// [dragBand]（[FushiDesktopTitleBar.setCaptionDragBand]）：隐形拖动条。「拖动区
/// 可命中」与「按钮可见」拆成两个状态——拖动区始终可命中（不套 `IgnorePointer`），
/// 按钮由 [builder] 收到的 `controlsShown` 控制显隐与命中；指针进入整条带子
/// 停留 [FushiMotion.short] 即淡入，不要求贴着最顶边。
class _ImmersiveCaptionReveal extends StatefulWidget {
  const _ImmersiveCaptionReveal({
    required this.enabled,
    required this.dragBand,
    required this.builder,
  });

  final bool enabled;
  final bool dragBand;

  /// 构建标题行；`controlsShown` = 窗口按钮此刻可见（隐去时按钮不吃指针）。
  final Widget Function(BuildContext context, bool controlsShown) builder;

  @override
  State<_ImmersiveCaptionReveal> createState() =>
      _ImmersiveCaptionRevealState();
}

class _ImmersiveCaptionRevealState extends State<_ImmersiveCaptionReveal>
    with StateResourceScope<_ImmersiveCaptionReveal> {
  bool _hovered = false;
  bool _focused = false;
  bool _touchRevealed = false;

  /// 指针停在最顶边时的浮出倒计时；离开顶边即取消。
  Timer? _revealDwell;

  /// 指针停过 Windows 的原生最大化键（HTMAXBUTTON）：Flutter 那边只收到「移除」，
  /// [_hovered] 已清掉。指针从最大化键回到 Flutter 区时还在带子里（移向相邻的
  /// 关闭 / 最小化键），就是一直没离开带子——直接接着显示，不再要求顶边停留，
  /// 否则原生悬停一撤整条就在指针下面隐去、这一下点击落进页面。
  bool _leftForMaxButton = false;

  /// 改显隐输入（[_shown] 的各项）都走这里：重建之外，把「标题行此刻隐去」
  /// 同步给 macOS 红绿灯。平台消息在状态变化点发，不在 build 里发（build 可能
  /// 因无关原因重跑，也不该带副作用）。
  void _update(VoidCallback change) {
    setState(change);
    _syncConcealed();
  }

  /// 把 [_shown] 的当前真值推给 [FushiDesktopTitleBar] 的红绿灯显隐（值不变时
  /// 那边直接返回，不重发平台消息）。
  void _syncConcealed() {
    FushiDesktopTitleBar._setImmersiveCaptionConcealed(!_shown);
  }

  void _setHovered(bool value) {
    if (_hovered != value) _update(() => _hovered = value);
  }

  void _cancelRevealDwell() {
    _revealDwell?.cancel();
    _revealDwell = null;
  }

  /// 鼠标悬停：在最顶边停留够久才浮出；已浮出时在带子里移动保持显示，离开
  /// 带子 / 离开窗口收起。走全局指针路由而不是 MouseRegion：窗口模式下顶边
  /// 压着缩放把手（Windows）、沉浸页带子下面可能是平台视图，命中测试落不到
  /// 带子上，但全局路由收得到每一次悬停。
  void _onMouseHover(PointerEvent event) {
    if (event is PointerRemovedEvent) {
      _cancelRevealDwell();
      _setHovered(false);
      return;
    }
    if (event is! PointerHoverEvent) return;
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final double dy = box.globalToLocal(event.position).dy;
    if (dy >= box.size.height) {
      _leftForMaxButton = false;
      _cancelRevealDwell();
      _setHovered(false);
      return;
    }
    if (_leftForMaxButton) {
      _leftForMaxButton = false;
      _cancelRevealDwell();
      _setHovered(true);
      return;
    }
    if (_hovered) return;
    // 隐形拖动条：整条带子都是入口（拖动区一直在），停一小会儿就把按钮带出来；
    // 划过不算（延迟内离开带子即取消）。
    if (widget.dragBand) {
      _revealDwell ??= Timer(
        fushiMotionDuration(context, FushiMotion.short),
        () {
          _revealDwell = null;
          if (mounted) _setHovered(true);
        },
      );
      return;
    }
    // 已经因别的理由显示着（页面 chrome 带出来的、键盘焦点、触摸）：指针进了
    // 带子就是奔着窗口按钮 / 拖动区来的，接着显示，不能在它下面隐去。
    if (_shown) {
      _cancelRevealDwell();
      _setHovered(true);
      return;
    }
    if (dy > _kImmersiveRevealEdge) {
      _cancelRevealDwell();
      return;
    }
    _revealDwell ??= Timer(_kImmersiveRevealDwell, () {
      _revealDwell = null;
      if (mounted) _setHovered(true);
    });
  }

  static bool _isHoverless(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  /// 带子内的触摸按下：浮出（不吃事件，页面顶端照常收到这次按下）。
  void _onBandPointerDown(PointerDownEvent event) {
    if (!widget.enabled || !_isHoverless(event.kind)) return;
    if (!_touchRevealed) _update(() => _touchRevealed = true);
  }

  /// 全局路由看所有按下：触摸落在带子外时收起。带子内的按下由
  /// [_onBandPointerDown] 处理，这里按位置判断，与两者的分发先后无关。
  void _onGlobalPointer(PointerEvent event) {
    if (widget.enabled && event.kind == PointerDeviceKind.mouse) {
      _onMouseHover(event);
      return;
    }
    if (!_touchRevealed ||
        event is! PointerDownEvent ||
        !_isHoverless(event.kind)) {
      return;
    }
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final Offset local = box.globalToLocal(event.position);
    if (box.size.contains(local)) return;
    _update(() => _touchRevealed = false);
  }

  void _onNativeMaxButton() => _update(() {
    if (WindowCaptionChannel.captionMaxButtonHovered.value) {
      _leftForMaxButton = true;
    }
  });

  void _onPageRevealRequest() => _update(() {});

  @override
  void initState() {
    super.initState();
    // Windows 的最大化按钮命中区交给 runner（HTMAXBUTTON，贴靠布局）：指针停在
    // 它上面时 Flutter 只收到「离开」，悬停真值改由原生回传——不并进来，指针
    // 一移到最大化键整条就隐去（用户 2026-10-30 截图）。
    listenTo(WindowCaptionChannel.captionMaxButtonHovered, _onNativeMaxButton);
    listenTo(WindowCaptionChannel.captionMaxButtonPressed, _onNativeMaxButton);
    listenTo(
      FushiDesktopTitleBar._captionRevealRequested,
      _onPageRevealRequest,
    );
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onGlobalPointer);
    onTeardown(
      () => GestureBinding.instance.pointerRouter.removeGlobalRoute(
        _onGlobalPointer,
      ),
    );
    // 挂上即把初始显隐推给红绿灯（沉浸页从隐藏态开始）。
    _syncConcealed();
  }

  @override
  void dispose() {
    _cancelRevealDwell();
    FushiDesktopTitleBar._setImmersiveCaptionConcealed(false);
    releaseResources();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _ImmersiveCaptionReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换页（离开沉浸页再回来）从隐藏态开始，不沿用上一页残留的悬停；
    // 隐形拖动条开关翻转同理（换了一种浮出规则）。
    if ((!widget.enabled && oldWidget.enabled) ||
        widget.dragBand != oldWidget.dragBand) {
      _cancelRevealDwell();
      _hovered = false;
      _leftForMaxButton = false;
      _touchRevealed = false;
    }
    // enabled 翻转（普通页 ↔ 沉浸页）本身就改 [_shown]；框架随后会重建，
    // 这里只同步红绿灯。
    if (widget.enabled != oldWidget.enabled) _syncConcealed();
  }

  bool get _shown =>
      !widget.enabled ||
      _hovered ||
      _focused ||
      _touchRevealed ||
      FushiDesktopTitleBar._captionRevealRequested.value ||
      WindowCaptionChannel.captionMaxButtonHovered.value ||
      WindowCaptionChannel.captionMaxButtonPressed.value;

  /// 淡出完成后撤销最大化键的原生命中区：透明度 0 时子树不再绘制、不会重报
  /// 矩形，留着旧矩形就是一块看不见、一点就最大化的区域。等淡出结束才撤，
  /// 指针从 Flutter 区移进原生命中区那一瞬（Flutter 先报离开、原生悬停稍后
  /// 才到）不会把命中区撤掉又挂回来地闪。重新显示时绘制会再报一次矩形。
  void _onFadeEnd() {
    if (!_shown) unawaited(WindowCaptionChannel.setCaptionMaxButtonRect(null));
  }

  @override
  Widget build(BuildContext context) {
    final bool shown = _shown;
    // translucent：带子只记触摸按下，不挡下面页面的命中（隐藏时页面顶端
    // 照常可点；显示时标题行自己的命中层在上面接管）。鼠标悬停走全局路由。
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onBandPointerDown,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (bool value) {
          if (_focused != value) _update(() => _focused = value);
        },
        // 隐形拖动条：拖动区不随按钮隐去而失去命中（按钮自己按 shown 让开）。
        child: IgnorePointer(
          ignoring: !shown && !widget.dragBand,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            onEnd: _onFadeEnd,
            child: widget.builder(context, shown),
          ),
        ),
      ),
    );
  }
}

/// 沉浸页标题行的悬停触发边：指针离窗口顶端不超过这么多逻辑像素才浮出。
const double _kImmersiveRevealEdge = 8;

/// 沉浸页标题行的悬停意图时长：指针要在顶边停这么久才浮出（划过不算）。
const Duration _kImmersiveRevealDwell = Duration(milliseconds: 400);

/// 窗口按钮的字形（自绘，笔画粗细与圆角统一；最大化 / 还原之间做形变）。
enum _CaptionGlyph { minimize, maximize, close }

/// 按钮组几何（逻辑像素，与 [FushiDesktopTitleBar.height] 一样不随
/// [FushiAppUiScale] 缩放）：28 高的胶囊、24 高的按钮可视区，命中区撑满
/// 标题行的 32 高与按钮间距（桌面精确指针，小于 48 但没有命中死角）。
const double _kCaptionCapsuleHeight = 28;
const double _kCaptionButtonWidth = 36;
const double _kCaptionButtonHeight = 24;
const double _kCaptionButtonGap = 2;
const double _kCaptionGroupPadding = 2;
const double _kCaptionGlyphSize = 10;

/// 三枚窗口按钮组的总宽（组内边距 + 三个命中区），见 [_FushiCaptionButtonGroup]。
const double _kCaptionGroupWidth =
    2 * (_kCaptionGroupPadding - _kCaptionButtonGap / 2) +
    3 * (_kCaptionButtonWidth + _kCaptionButtonGap);

/// M3E 窗口按钮组：一枚半透明 tonal 胶囊（与页面浮动页头的动作组同一种
/// 「胶囊里一排 standard 图标按钮」形态，只是压成标题行的高度）。
///
/// - 无页面上报色：共享 search 面色（MD3 = surfaceContainerHigh）半透明，浮在页面背景 + 柔光上；
/// - 页面上报色（阅读器纸色等）：从页面前景色派生一层极淡的色块，不引入
///   根主题的 surface（纸色与根主题明暗可能相反）；
/// - 窗口失焦：胶囊变淡（按钮前景同步降低不透明度，见 [_FushiCaptionButton]）；
/// - 墨水屏：无填色，一圈 outline 描边。
/// - Apple 设计系统（[isGlassDesign]）：没有胶囊——macOS 标题栏的窗口按钮是
///   直接画在标题栏上的扁平字形，悬停态由每枚按钮自己的小圆角方块表达
///   （见 [_FushiCaptionButton]）。
class _FushiCaptionButtonGroup extends StatelessWidget {
  const _FushiCaptionButtonGroup({
    required this.page,
    required this.active,
    required this.children,
  });

  final FushiTitleBarColors? page;
  final bool active;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool apple = isGlassDesign(context);
    final FushiSpringSpec effects = context.fushiMotion.effectsDefault;
    final Color? pageForeground = page?.foreground;
    final Color fill;
    if (eink || apple) {
      fill = Colors.transparent;
    } else if (pageForeground != null) {
      fill = pageForeground.withValues(
        alpha: pageForeground.a * (active ? 0.08 : 0.04),
      );
    } else {
      fill = FushiDesignTokens.of(
        context,
      ).surfaces.search.withValues(alpha: active ? 0.72 : 0.48);
    }
    final BorderSide side = eink
        ? BorderSide(color: pageForeground ?? cs.outline)
        : BorderSide.none;
    const double inset =
        (FushiDesktopTitleBar.height - _kCaptionCapsuleHeight) / 2;
    return FocusTraversalGroup(
      child: SizedBox(
        height: FushiDesktopTitleBar.height,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            if (!apple)
              Positioned.fill(
                top: inset,
                bottom: inset,
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: effects.duration,
                    curve: effects.curve,
                    decoration: ShapeDecoration(
                      color: fill,
                      shape: StadiumBorder(side: side),
                    ),
                  ),
                ),
              ),
            Padding(
              // 按钮命中区各自带半个间距，组内边距补齐到 [_kCaptionGroupPadding]。
              padding: const EdgeInsets.symmetric(
                horizontal: _kCaptionGroupPadding - _kCaptionButtonGap / 2,
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ],
        ),
      ),
    );
  }
}

/// 组内的一枚 M3E 小号 standard 图标按钮。
///
/// 自绘而不是 [FushiIconButtonControl]：最大化按钮在 Windows 上把命中交给
/// 原生 HTMAXBUTTON（贴靠布局），那时 Flutter 收不到指针，悬停 / 按下态要由
/// 原生回传（[WindowCaptionChannel.captionMaxButtonHovered] / `Pressed`）
/// 注入——按钮组件不开放这一层状态。
///
/// 状态：悬停 / 键盘焦点 = 前景色状态层（[FushiStateLayer]）；按下 = 形状
/// 从全圆收到小圆角并轻微缩小（M3E 按压形变，spatial 弹簧回弹）；关闭按钮
/// 悬停 / 按下 = errorContainer / onErrorContainer（不用刺眼的纯红）。墨水屏
/// 不填色，悬停只描边；减弱动态效果 / 墨水屏下全部瞬间到位。
///
/// Apple 设计系统（[isGlassDesign]）按 macOS HIG 走另一套状态：静止是扁平
/// 字形（无底、无胶囊）；悬停 = tertiaryFill 小圆角方块，按下 = 同色加深一档
/// （secondaryFill），不缩放、不形变、无水波纹；关闭按钮悬停 = destructive
/// 底 + 白色字形，按下压暗一层。键盘焦点 = 强调色描边。
class _FushiCaptionButton extends StatefulWidget {
  const _FushiCaptionButton({
    required this.glyph,
    required this.page,
    required this.active,
    required this.onPressed,
    this.maximized = false,
    this.snapLayouts = false,
    super.key,
  });

  final _CaptionGlyph glyph;

  /// 页面上报色；null = 根主题 token。前景与状态层都从它派生。
  final FushiTitleBarColors? page;

  /// 窗口在前台。失焦时前景降不透明度。
  final bool active;
  final VoidCallback onPressed;

  /// 仅 [_CaptionGlyph.maximize]：窗口当前已最大化（字形形变为「还原」）。
  final bool maximized;

  /// 把本按钮的命中区报给 Windows runner 做 HTMAXBUTTON（贴靠布局）。
  final bool snapLayouts;

  @override
  State<_FushiCaptionButton> createState() => _FushiCaptionButtonState();
}

class _FushiCaptionButtonState extends State<_FushiCaptionButton>
    with StateResourceScope<_FushiCaptionButton> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focusHighlight = false;

  @override
  void initState() {
    super.initState();
    if (widget.snapLayouts) _listenNative();
  }

  @override
  void didUpdateWidget(_FushiCaptionButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.snapLayouts == widget.snapLayouts) return;
    if (widget.snapLayouts) {
      _listenNative();
    } else {
      _unlistenNative();
    }
  }

  void _listenNative() {
    listenTo(
      WindowCaptionChannel.captionMaxButtonHovered,
      _onNativeState,
      slot: #nativeHovered,
    );
    listenTo(
      WindowCaptionChannel.captionMaxButtonPressed,
      _onNativeState,
      slot: #nativePressed,
    );
  }

  void _unlistenNative() {
    // 同槽位再登记会先撤上一条（摘掉 listenTo 挂的监听）。
    onTeardown(() {}, slot: #nativeHovered);
    onTeardown(() {}, slot: #nativePressed);
  }

  void _onNativeState() {
    if (mounted) setState(() {});
  }

  bool get _isHovered =>
      _hovered ||
      (widget.snapLayouts &&
          WindowCaptionChannel.captionMaxButtonHovered.value);

  bool get _isPressed =>
      _pressed ||
      (widget.snapLayouts &&
          WindowCaptionChannel.captionMaxButtonPressed.value);

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  String? _semanticLabel(BuildContext context) {
    if (widget.glyph == _CaptionGlyph.close) {
      return Localizations.of<MaterialLocalizations>(
        context,
        MaterialLocalizations,
      )?.closeButtonTooltip;
    }
    // Follow the same locale as the built-in close label, including a bare
    // MaterialApp host. Reading Localizations also rebuilds names on a locale
    // change; a global `t` lookup alone would not establish that dependency.
    final Locale locale = Localizations.localeOf(context);
    final translations = AppLocaleUtils.parseLocaleParts(
      languageCode: locale.languageCode,
      scriptCode: locale.scriptCode,
      countryCode: locale.countryCode,
    ).translations;
    return widget.glyph == _CaptionGlyph.minimize
        ? translations.window_caption_minimize
        : widget.maximized
        ? translations.window_caption_restore
        : translations.window_caption_maximize;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final bool apple = isGlassDesign(context);
    final FushiMotionScheme motion = context.fushiMotion;
    final bool hovered = _isHovered;
    final bool pressed = _isPressed;
    final bool isClose = widget.glyph == _CaptionGlyph.close;
    final Color? pageForeground = widget.page?.foreground;
    final Color rest = pageForeground ?? cs.onSurfaceVariant;
    final Color emphasis = pageForeground ?? cs.onSurface;

    Color foreground = widget.active
        ? rest
        : rest.withValues(alpha: rest.a * 0.55);
    Color background = Colors.transparent;
    BorderSide side = BorderSide.none;
    if (apple) {
      final _AppleCaptionVisual visual = _appleCaptionVisual(
        apple: appleColorsOf(context),
        pageForeground: pageForeground,
        isClose: isClose,
        active: widget.active,
        hovered: hovered,
        pressed: pressed,
        focused: _focusHighlight,
      );
      foreground = visual.foreground;
      background = visual.background;
      side = visual.side;
    } else if (isClose && (hovered || pressed)) {
      if (eink) {
        foreground = cs.error;
        side = BorderSide(color: cs.error, width: 1.5);
      } else {
        foreground = cs.onErrorContainer;
        background = pressed
            ? Color.alphaBlend(
                cs.onErrorContainer.withValues(alpha: FushiStateLayer.pressed),
                cs.errorContainer,
              )
            : cs.errorContainer;
      }
    } else if (hovered || pressed || _focusHighlight) {
      foreground = emphasis;
      if (eink) {
        side = BorderSide(color: pageForeground ?? cs.outline);
      } else {
        final double layer = pressed
            ? FushiStateLayer.hover + FushiStateLayer.pressed
            : hovered
            ? FushiStateLayer.hover
            : FushiStateLayer.focus;
        background = emphasis.withValues(alpha: emphasis.a * layer);
      }
    }
    if (_focusHighlight && !eink && !apple) {
      side = BorderSide(color: cs.secondary, width: 2);
    }

    final Widget glyph = TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: foreground),
      duration: motion.effectsFast.duration,
      curve: motion.effectsFast.curve,
      builder: (BuildContext context, Color? color, Widget? _) =>
          TweenAnimationBuilder<double>(
            tween: Tween<double>(end: widget.maximized ? 1 : 0),
            duration: motion.spatialDefault.duration,
            curve: motion.spatialDefault.curve,
            builder: (BuildContext context, double restore, Widget? _) =>
                CustomPaint(
                  size: const Size.square(_kCaptionGlyphSize),
                  painter: _CaptionGlyphPainter(
                    glyph: widget.glyph,
                    restore: restore,
                    color: color ?? foreground,
                  ),
                ),
          ),
    );

    // Apple：按下只换底色深浅，不缩放（scale 恒 1，树结构与 MD3 一致）。
    final Widget visual = AnimatedScale(
      scale: pressed && !apple ? 0.9 : 1,
      duration: motion.spatialFast.duration,
      curve: motion.spatialFast.curve,
      child: AnimatedContainer(
        width: _kCaptionButtonWidth,
        height: _kCaptionButtonHeight,
        duration: motion.effectsFast.duration,
        curve: motion.effectsFast.curve,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: background,
          shape: RoundedRectangleBorder(
            // 静止全圆（24 高 → 半径 12），按下收到 6：M3E 按压形状形变。
            // Apple：恒为小圆角方块，不形变。
            borderRadius: BorderRadius.circular(
              apple
                  ? _kAppleCaptionCornerRadius
                  : pressed
                  ? 6
                  : _kCaptionButtonHeight / 2,
            ),
            side: side,
          ),
        ),
        child: glyph,
      ),
    );

    Widget target = SizedBox(
      width: _kCaptionButtonWidth + _kCaptionButtonGap,
      height: FushiDesktopTitleBar.height,
      child: Center(child: visual),
    );
    if (widget.snapLayouts) {
      target = _CaptionSnapTarget(
        devicePixelRatio: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1,
        child: target,
      );
    }

    return Semantics(
      button: true,
      label: _semanticLabel(context),
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.basic,
        onShowFocusHighlight: (bool value) {
          if (_focusHighlight != value) {
            setState(() => _focusHighlight = value);
          }
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => _setPressed(true),
            onTapUp: (_) => _setPressed(false),
            onTapCancel: () => _setPressed(false),
            onTap: widget.onPressed,
            child: target,
          ),
        ),
      ),
    );
  }
}

/// Apple 窗口按钮悬停 / 按下底块的圆角（macOS 标题栏按钮的小圆角方块）。
const double _kAppleCaptionCornerRadius = 6;

/// Apple 设计系统下一枚窗口按钮此刻的前景 / 底色 / 描边。
typedef _AppleCaptionVisual = ({
  Color foreground,
  Color background,
  BorderSide side,
});

/// 按 macOS HIG 算 Apple 窗口按钮的状态外观（纯函数）。
///
/// - 静止：扁平字形，secondaryLabel（页面上报色时用页面前景），失焦降不透明度；
/// - 悬停 / 键盘焦点：label 前景 + tertiaryFill 底（页面上报色时从页面前景
///   派生同等强度的淡底，不引入与纸色明暗可能相反的根主题色）；
/// - 按下：底色加深一档（secondaryFill / 更浓的页面前景）；
/// - 关闭按钮悬停 / 按下：destructive 底 + 白色字形，按下再压暗一层；
/// - 键盘焦点：强调色 2px 描边。
_AppleCaptionVisual _appleCaptionVisual({
  required FushiAppleColors apple,
  required Color? pageForeground,
  required bool isClose,
  required bool active,
  required bool hovered,
  required bool pressed,
  required bool focused,
}) {
  final Color rest = pageForeground ?? apple.secondaryLabel;
  final Color emphasis = pageForeground ?? apple.label;
  final BorderSide side = focused
      ? BorderSide(color: apple.accent, width: 2)
      : BorderSide.none;
  if (isClose && (hovered || pressed)) {
    return (
      foreground: const Color(0xFFFFFFFF),
      background: pressed
          ? Color.alphaBlend(const Color(0x29000000), apple.destructive)
          : apple.destructive,
      side: side,
    );
  }
  if (hovered || pressed || focused) {
    final Color background;
    if (pageForeground != null) {
      final double alpha = pressed ? 0.18 : 0.10;
      background = pageForeground.withValues(alpha: pageForeground.a * alpha);
    } else {
      background = pressed ? apple.secondaryFill : apple.tertiaryFill;
    }
    return (foreground: emphasis, background: background, side: side);
  }
  return (
    foreground: active ? rest : rest.withValues(alpha: rest.a * 0.55),
    background: const Color(0x00000000),
    side: side,
  );
}

/// 窗口按钮字形：10×10 逻辑像素、统一笔画与圆角端点。
///
/// 最大化 ↔ 还原是一次形变而不是换图标：[restore] 从 0 到 1 时，前方方块
/// 缩小并沉到左下，后方方块从同一位置滑向右上、淡入，被前方方块挡住的那段
/// 不画（与系统「还原」字形同构）。[restore] 可能因 spatial 弹簧略超出
/// 0..1，几何照用（回弹），透明度夹回 0..1。
class _CaptionGlyphPainter extends CustomPainter {
  const _CaptionGlyphPainter({
    required this.glyph,
    required this.restore,
    required this.color,
  });

  final _CaptionGlyph glyph;
  final double restore;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.shortestSide;
    const double strokeWidth = 1.25;
    const double i = strokeWidth / 2;
    Paint stroke(Color c) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = c;
    switch (glyph) {
      case _CaptionGlyph.minimize:
        canvas.drawLine(Offset(i, s / 2), Offset(s - i, s / 2), stroke(color));
      case _CaptionGlyph.close:
        // X 的对角线视觉上比横线 / 方块大，向内收 0.5。
        _paintClose(canvas, s, i + 0.5, stroke(color));
      case _CaptionGlyph.maximize:
        _paintMaximize(canvas, s, i, strokeWidth, stroke);
    }
  }

  void _paintClose(Canvas canvas, double s, double x, Paint paint) {
    canvas.drawLine(Offset(x, x), Offset(s - x, s - x), paint);
    canvas.drawLine(Offset(s - x, x), Offset(x, s - x), paint);
  }

  void _paintMaximize(
    Canvas canvas,
    double s,
    double i,
    double strokeWidth,
    Paint Function(Color) stroke,
  ) {
    final double t = restore;
    final double offset = s * 0.22 * t;
    final Radius radius = Radius.circular(
      2.6 - 0.6 * t.clamp(0.0, 1.0).toDouble(),
    );
    final Rect front = Rect.fromLTRB(i, i + offset, s - i - offset, s - i);
    final double backAlpha = t.clamp(0.0, 1.0).toDouble();
    if (backAlpha > 0) {
      final Rect back = front.shift(Offset(offset, -offset));
      canvas.save();
      canvas.clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Rect.fromLTWH(-s, -s, s * 3, s * 3))
          ..addRRect(
            RRect.fromRectAndRadius(
              front.inflate(strokeWidth),
              radius + Radius.circular(strokeWidth),
            ),
          ),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(back, radius),
        stroke(color.withValues(alpha: color.a * backAlpha)),
      );
      canvas.restore();
    }
    canvas.drawRRect(RRect.fromRectAndRadius(front, radius), stroke(color));
  }

  @override
  bool shouldRepaint(_CaptionGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph ||
      oldDelegate.restore != restore ||
      oldDelegate.color != color;
}

/// 把子树在 Flutter 视图里的矩形（物理像素）报给 Windows runner，作为
/// HTMAXBUTTON 命中区（Windows 11 贴靠布局，见 `caption_snap_button.h`）。
///
/// 每次绘制后（布局 / 窗口尺寸 / 缩放变化都会触发重绘）在帧尾取一次全局
/// 矩形，同值由 [WindowCaptionChannel.setCaptionMaxButtonRect] 去重；卸载
/// （顶栏收起、内容全屏）时撤销命中区。
class _CaptionSnapTarget extends SingleChildRenderObjectWidget {
  const _CaptionSnapTarget({
    required this.devicePixelRatio,
    required super.child,
  });

  final double devicePixelRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCaptionSnapTarget(devicePixelRatio: devicePixelRatio);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCaptionSnapTarget renderObject,
  ) {
    renderObject.devicePixelRatio = devicePixelRatio;
  }
}

class _RenderCaptionSnapTarget extends RenderProxyBox {
  _RenderCaptionSnapTarget({required double devicePixelRatio})
    : _devicePixelRatio = devicePixelRatio;

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  bool _reportScheduled = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_reportScheduled) return;
    _reportScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!attached || !hasSize) return;
      final Rect logical = MatrixUtils.transformRect(
        getTransformTo(null),
        Offset.zero & size,
      );
      final double dpr = _devicePixelRatio;
      unawaited(
        WindowCaptionChannel.setCaptionMaxButtonRect(
          Rect.fromLTRB(
            logical.left * dpr,
            logical.top * dpr,
            logical.right * dpr,
            logical.bottom * dpr,
          ),
        ),
      );
    });
  }

  @override
  void detach() {
    super.detach();
    // 撤销放到帧尾：detach 发生在构建期，此刻改原生悬停态的 notifier 会在
    // 构建中标脏别的按钮；同一帧里若又挂回来（换父节点），绘制那次的上报
    // 也在帧尾，以那次为准。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) return;
      unawaited(WindowCaptionChannel.setCaptionMaxButtonRect(null));
    });
  }
}

/// 页面上报给桌面顶栏的配色：底色 + 标题 / 窗口按钮的前景色。
typedef FushiTitleBarColors = ({Color background, Color foreground});

/// 只有底色、没有配套前景色的页面（视频黑底、串流黑底、漫画固定底色）用它
/// 上报：窗口按钮按底色明暗取半透明白 / 黑，与 MD3 onSurfaceVariant 同一观感。
FushiTitleBarColors fushiTitleBarColorsOn(Color background) => (
  background: background,
  foreground:
      ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white70
      : Colors.black54,
);

/// 沉浸页声明「我最顶上一排像素是什么颜色」：桌面自绘顶栏
/// （[FushiDesktopTitleBar.setPageColors] 的唯一推荐入口）与移动端状态栏图标的深浅
/// （[FushiStatusBarColorScope]）都从它派生。
///
/// 在桌面上声明就等于登记成沉浸页（标题行收起、浮在页面上）。只是底色与主题不同、
/// 桌面仍要普通标题行的页面，直接用 [FushiStatusBarColorScope]。
///
/// 只在本页是「最上面那一整页」时生效：本页路由被另一个整页（PageRoute）盖住
/// 时，它的 `secondaryAnimation` 离开 dismissed——此刻撤回，顶栏回落到根主题，
/// 盖上来的页面自己决定颜色；弹窗 / 底部面板不是 PageRoute，不推动这条动画，
/// 所以打开它们顶栏不会闪色。离开树时撤回。
///
/// 没有挂自绘顶栏（移动端、Linux）时对顶栏的上报无人消费，零副作用。
///
/// [colors] 为 null = 本页此刻不表态（撤回，顶栏与状态栏回落到根主题或其它上报方）：
/// 页面顶部颜色随状态变化（MD3 顶栏滚动后换色、视频加载完才变黑）时，用它
/// 表达「这一刻页面顶部就是根主题 surface」，而不必按状态增删这一层包装。
class FushiTitleBarColorScope extends StatefulWidget {
  const FushiTitleBarColorScope({
    required this.colors,
    required this.child,
    super.key,
  });

  final FushiTitleBarColors? colors;
  final Widget child;

  @override
  State<FushiTitleBarColorScope> createState() =>
      _FushiTitleBarColorScopeState();
}

class _FushiTitleBarColorScopeState extends State<FushiTitleBarColorScope>
    with StateResourceScope<FushiTitleBarColorScope> {
  Animation<double>? _coverAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Animation<double>? next = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(next, _coverAnimation)) return;
    _coverAnimation = next;
    if (next != null) {
      next.addStatusListener(_onCoverStatus);
      onTeardown(
        () => next.removeStatusListener(_onCoverStatus),
        slot: #coverStatus,
      );
    } else {
      onTeardown(() {}, slot: #coverStatus);
    }
  }

  void _onCoverStatus(AnimationStatus _) => _publish();

  bool get _covered =>
      (_coverAnimation?.status ?? AnimationStatus.dismissed) !=
      AnimationStatus.dismissed;

  void _publish() {
    FushiDesktopTitleBar.setPageColors(
      owner: this,
      colors: _covered ? null : widget.colors,
    );
  }

  @override
  void dispose() {
    FushiDesktopTitleBar.setPageColors(owner: this, colors: null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _publish();
    return FushiStatusBarColorScope(
      background: widget.colors?.background,
      child: widget.child,
    );
  }
}

/// 页面声明「我把控件画进了标题行」：[enabled] 为真且本页没被别的整页盖住时
/// 登记 [FushiDesktopTitleBar.setCaptionPassthrough]，被盖住 / dispose 时撤回
/// （与 [FushiTitleBarColorScope] 同一套撤回语义，盖在上面的页面拿回整条拖动区）。
class FushiTitleBarPassthroughScope extends StatefulWidget {
  const FushiTitleBarPassthroughScope({
    required this.enabled,
    required this.child,
    super.key,
  });

  final bool enabled;
  final Widget child;

  @override
  State<FushiTitleBarPassthroughScope> createState() =>
      _FushiTitleBarPassthroughScopeState();
}

class _FushiTitleBarPassthroughScopeState
    extends State<FushiTitleBarPassthroughScope>
    with StateResourceScope<FushiTitleBarPassthroughScope> {
  Animation<double>? _coverAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Animation<double>? next = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(next, _coverAnimation)) return;
    _coverAnimation = next;
    if (next != null) {
      next.addStatusListener(_onCoverStatus);
      onTeardown(
        () => next.removeStatusListener(_onCoverStatus),
        slot: #coverStatus,
      );
    } else {
      onTeardown(() {}, slot: #coverStatus);
    }
  }

  void _onCoverStatus(AnimationStatus _) => _publish();

  void _publish() {
    final bool covered =
        (_coverAnimation?.status ?? AnimationStatus.dismissed) !=
        AnimationStatus.dismissed;
    FushiDesktopTitleBar.setCaptionPassthrough(
      owner: this,
      enabled: widget.enabled && !covered,
    );
  }

  @override
  void dispose() {
    FushiDesktopTitleBar.setCaptionPassthrough(owner: this, enabled: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _publish();
    return widget.child;
  }
}

/// 沉浸页声明「我的 chrome 此刻浮出，标题行跟着浮出」：[revealed] 为真且本页
/// 没被别的整页盖住时登记 [FushiDesktopTitleBar.setCaptionRevealed]，被盖住 /
/// dispose 时撤回（与 [FushiTitleBarColorScope] / [FushiTitleBarPassthroughScope]
/// 同一套撤回语义、同样在 build 里上报）。普通页的标题行本就常显，登记无副作用；
/// 未挂自绘顶栏时无人消费。
///
/// 每个沉浸页都要表态（BUG-3929 视频页、BUG-4115 阅读器 / 漫画），否则标题行隐去
/// 时只剩「窗口最顶边 8px 停留」一个入口，而 Windows 窗口化时那 8px 正压着顶边
/// resize 把手，等于拖不动窗口。chrome 会自动收起的页传 chrome 的真实可见态；
/// 顶栏常驻、标题行那一条下面只有背景的页改用 [FushiTitleBarDragBandScope]。
class FushiTitleBarRevealScope extends StatefulWidget {
  const FushiTitleBarRevealScope({
    required this.revealed,
    required this.child,
    super.key,
  });

  final bool revealed;
  final Widget child;

  @override
  State<FushiTitleBarRevealScope> createState() =>
      _FushiTitleBarRevealScopeState();
}

class _FushiTitleBarRevealScopeState
    extends _CoverAwareTitleBarScopeState<FushiTitleBarRevealScope> {
  @override
  void publish({required bool covered}) =>
      FushiDesktopTitleBar.setCaptionRevealed(
        owner: this,
        revealed: widget.revealed && !covered,
      );

  @override
  Widget get child => widget.child;
}

/// 沉浸页声明「我的标题行是隐形拖动条」（[FushiDesktopTitleBar.setCaptionDragBand]）：
/// 窗口最上面一条始终可拖动 / 双击最大化，窗口按钮指针进入才淡入。给顶栏常驻、
/// 版面经 SafeArea 把标题行那一条让给背景的页（音乐歌词页、有声书歌词模式、
/// 游戏串流）。被别的整页盖住 / dispose 时撤回，语义同 [FushiTitleBarRevealScope]。
class FushiTitleBarDragBandScope extends StatefulWidget {
  const FushiTitleBarDragBandScope({required this.child, super.key});

  final Widget child;

  @override
  State<FushiTitleBarDragBandScope> createState() =>
      _FushiTitleBarDragBandScopeState();
}

class _FushiTitleBarDragBandScopeState
    extends _CoverAwareTitleBarScopeState<FushiTitleBarDragBandScope> {
  @override
  void publish({required bool covered}) =>
      FushiDesktopTitleBar.setCaptionDragBand(owner: this, enabled: !covered);

  @override
  Widget get child => widget.child;
}

/// 页内全屏声明「此刻整窗归内容，收起自绘顶栏」：[enabled] 为真且本页没被别的
/// 整页盖住时登记 [FushiDesktopTitleBar.setContentFullscreen]，被盖住 / dispose
/// 时撤回（同 [FushiTitleBarRevealScope] 的撤回语义）。
///
/// 给不经窗口全屏、只在页面里铺满的全屏用（内置浏览器的网页全屏：站点全屏键被
/// 截成页内伪全屏）。不登记的话页面收起了自己的 chrome，窗口按钮组却还常驻在
/// 画面右上角（反馈 WtYMwfPjpe）。未挂自绘顶栏（移动端、Linux）时无人消费。
class FushiTitleBarContentFullscreenScope extends StatefulWidget {
  const FushiTitleBarContentFullscreenScope({
    required this.enabled,
    required this.child,
    super.key,
  });

  final bool enabled;
  final Widget child;

  @override
  State<FushiTitleBarContentFullscreenScope> createState() =>
      _FushiTitleBarContentFullscreenScopeState();
}

class _FushiTitleBarContentFullscreenScopeState
    extends _CoverAwareTitleBarScopeState<FushiTitleBarContentFullscreenScope> {
  @override
  void publish({required bool covered}) =>
      FushiDesktopTitleBar.setContentFullscreen(
        owner: this,
        enabled: widget.enabled && !covered,
      );

  @override
  Widget get child => widget.child;
}

/// 浮出 / 拖动条两个 scope 共用的「被别的整页盖住就撤回」骨架：盯本页路由的
/// `secondaryAnimation`（PopupRoute 不推动它，弹窗不撤回），build 里上报，
/// dispose 撤回（[publish] 传 `covered: true`）。
abstract class _CoverAwareTitleBarScopeState<T extends StatefulWidget>
    extends State<T>
    with StateResourceScope<T> {
  Animation<double>? _coverAnimation;

  /// 把本页此刻的表态推给 [FushiDesktopTitleBar]（值不变时那边直接返回）。
  void publish({required bool covered});

  Widget get child;

  bool get _covered =>
      (_coverAnimation?.status ?? AnimationStatus.dismissed) !=
      AnimationStatus.dismissed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Animation<double>? next = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(next, _coverAnimation)) return;
    _coverAnimation = next;
    if (next != null) {
      next.addStatusListener(_onCoverStatus);
      onTeardown(
        () => next.removeStatusListener(_onCoverStatus),
        slot: #coverStatus,
      );
    } else {
      onTeardown(() {}, slot: #coverStatus);
    }
  }

  void _onCoverStatus(AnimationStatus _) => publish(covered: _covered);

  @override
  void dispose() {
    publish(covered: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    publish(covered: _covered);
    return child;
  }
}

/// 沉浸页空白背景「按住拖动 = 拖动整个窗口」（PotPlayer / 音乐播放器同款），
/// 给顶栏常驻的页（音乐歌词页、有声书歌词模式）的**非交互背景**用：包在背景
/// 那一层外面，上面的按钮 / 进度条 / 歌词 WebView 照常先命中。
///
/// 只认鼠标、只认 pan：单击照常交给背景自己的点击回调（拖动手势要越过 pan 阈值
/// 才胜出，原地点击仍是点击）；没有双击回调，不会让背景的单击等双击超时。
/// 发起拖动走与标题行 `DragToMoveArea` 同一个原生入口 `windowManager.startDragging`；
/// 未装自绘顶栏 / 内容全屏时不挂识别器。
class FushiWindowDragArea extends StatelessWidget {
  const FushiWindowDragArea({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: FushiDesktopTitleBar._contentFullscreen,
    builder: (BuildContext context, bool _, Widget? child) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      supportedDevices: const <PointerDeviceKind>{PointerDeviceKind.mouse},
      onPanStart: FushiDesktopTitleBar.windowDragAvailable
          ? (DragStartDetails _) => unawaited(windowManager.startDragging())
          : null,
      child: child,
    ),
    child: child,
  );
}

/// 包在标题行拖动区（`DragToMoveArea`）外面，把**单击**转发给
/// [FushiDesktopTitleBar.addCaptionTapListener] 的订阅者（BUG-4475）。拖动 /
/// 双击最大化仍由里面的 `DragToMoveArea` 赢下手势竞技场；单击要等双击判定
/// 超时（[kDoubleTapTimeout]）才落到这里，与系统标题栏同一手感。
class _CaptionTapForwarder extends StatelessWidget {
  const _CaptionTapForwarder({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    onTapUp: (TapUpDetails details) =>
        FushiDesktopTitleBar._notifyCaptionTap(details.globalPosition),
    child: child,
  );
}

/// 透明标题行上窗口按钮背后柔光的半径（压扁前；见 [_buildCaptionRow]）。
const double _kCaptionHaloExtent = 280;

/// macOS 系统红绿灯占位宽度（三枚按钮 + 左右边距，与 AppKit 标准标题栏一致）。
const double _kTrafficLightsReserve = 78;
