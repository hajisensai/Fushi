import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:macos_window_utils/macos_window_utils.dart'
    show NSVisualEffectViewMaterial, WindowManipulator;

/// 桌面 runner 的窗口命令（`app.fushi/window`，方法级契约见通道清单）。
///
/// 每个方法只在清单登记了它的平台发调用（[FushiChannelMethod.isSupported]），
/// 其它平台直接 no-op / 返回默认值；runner 侧的分发由清单生成，不会出现「旧 runner
/// 没这个方法」，所以这里不再兜 `MissingPluginException`。
class WindowCaptionChannel {
  WindowCaptionChannel._();

  static const FushiContractChannel<FushiWindowMethod> _channel =
      FushiChannels.window;

  static int? _lastCaption;
  static int? _lastText;

  /// 首帧就绪后的启动显窗点。macOS：启动时先隐藏 nib 自动显示的主窗口，这里再显示。
  /// Windows（BUG-5521）：撤掉主窗从建窗起挂着的 DWM 隐身（恢复最大化的
  /// SC_MAXIMIZE 会把隐藏主窗提前显出来，隐身让它在首帧前什么也不呈现），并显示 +
  /// 前置主窗——一次往返代替 `windowManager.show()`。
  static Future<void> showStartupWindow() async {
    if (!FushiWindowMethods.showStartupWindow.isSupported) return;
    await _channel.invoke<void>(FushiWindowMethods.showStartupWindow);
  }

  /// Windows 启动时暂缓向 Flutter 子窗口交付中间尺寸。
  /// 调用方必须在 finally 中结束准备，最终尺寸仍经过原生 resize gate。
  static Future<void> beginStartupWindowPreparation() async {
    if (!FushiWindowMethods.beginStartupWindowPreparation.isSupported) return;
    await _channel.invoke<void>(
      FushiWindowMethods.beginStartupWindowPreparation,
    );
  }

  static Future<void> endStartupWindowPreparation() async {
    if (!FushiWindowMethods.endStartupWindowPreparation.isSupported) return;
    await _channel.invoke<void>(FushiWindowMethods.endStartupWindowPreparation);
  }

  /// 设置标题栏背景色与文字色（Windows DWM caption / text color）。显式设置后
  /// Windows 在窗口失焦时也不再把标题栏灰化，失焦态同样跟随主题色。同值不重复下发，
  /// 避免每次 rebuild 都刷 channel。旧 Windows（< Win11 build 22000）不支持
  /// DWMWA_CAPTION_COLOR 时 runner 静默不生效，标题栏维持系统默认绘制。
  static Future<void> setCaptionColors({
    required Color caption,
    required Color text,
  }) async {
    if (!FushiWindowMethods.setCaptionColors.isSupported) {
      return;
    }
    final int captionArgb = caption.toARGB32();
    final int textArgb = text.toARGB32();
    if (captionArgb == _lastCaption && textArgb == _lastText) {
      return;
    }
    _lastCaption = captionArgb;
    _lastText = textArgb;
    await _channel.invoke<void>(
      FushiWindowMethods.setCaptionColors,
      <String, int>{'caption': captionArgb, 'text': textArgb},
    );
  }

  /// 系统窗口材质（Windows 11 Mica / macOS NSVisualEffectView vibrancy）是否
  /// 已在窗口上生效。只有它为 true 时，首页外壳才把 scaffold 底色调成半透明让
  /// 系统材质透出来；Win10 / 旧 runner / 其它平台恒 false，外壳保持实心。
  static final ValueNotifier<bool> systemBackdropActive = ValueNotifier<bool>(
    false,
  );

  static bool? _lastMica;
  static bool? _lastDark;

  /// 玻璃材质开启时请求系统窗口材质（[mica]），[dark] 决定材质的明暗。
  /// Windows 走 runner 的 DWM Mica；macOS 走 macos_window_utils 的
  /// NSVisualEffectView（`underWindowBackground` 是 Apple 给整窗背景的
  /// vibrancy 材质，关闭时回到不透明的 `windowBackground`）。
  /// 同值不重复下发；结果写进 [systemBackdropActive]。
  static Future<void> setSystemBackdrop({
    required bool mica,
    required bool dark,
  }) async {
    // macOS 走第三方插件 macos_window_utils（不是 app 通道）；Windows 走 runner 的
    // setSystemBackdrop。
    if (!Platform.isMacOS &&
        !FushiWindowMethods.setSystemBackdrop.isSupported) {
      return;
    }
    if (mica == _lastMica && dark == _lastDark) {
      return;
    }
    _lastMica = mica;
    _lastDark = dark;
    if (Platform.isMacOS) {
      systemBackdropActive.value = await _setMacOSBackdrop(
        vibrancy: mica,
        dark: dark,
      );
      return;
    }
    systemBackdropActive.value =
        await _channel.invoke<bool>(
          FushiWindowMethods.setSystemBackdrop,
          <String, bool>{'mica': mica, 'dark': dark},
        ) ??
        false;
  }

  static Future<bool> _setMacOSBackdrop({
    required bool vibrancy,
    required bool dark,
  }) async {
    try {
      // vibrancy 材质跟随窗口外观而不是 app 主题；app 钉了深 / 浅色时把窗口
      // 外观对齐，否则深色 app 底下会透出浅色材质。
      await WindowManipulator.overrideMacOSBrightness(dark: dark);
      await WindowManipulator.setMaterial(
        vibrancy
            ? NSVisualEffectViewMaterial.underWindowBackground
            : NSVisualEffectViewMaterial.windowBackground,
      );
      return vibrancy;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// TODO-615：主动熄灭 Windows 任务栏的「请求注意」高亮（FlashWindowEx +
  /// FLASHW_STOP）。
  ///
  /// `SetForegroundWindow`（`window_manager` 的 `show()`/`focus()`/
  /// `setAlwaysOnTop()` 在前台锁定下会退化触发）会把 Fushi 的任务栏按钮设为闪烁
  /// 请求注意态，用户得点一下才能消掉（TODO-341 / TODO-615）。判前台守卫在前台
  /// 判据抖动时仍可能漏判而留下残留高亮，所以唤前台路径无论如何在尾部主动 clear
  /// 一次：FLASHW_STOP 对一个本就没有 flash 的窗口是 no-op，纯幂等清除。
  ///
  /// 只在清单登记了它的平台（Windows）发，其它平台 no-op。
  static Future<void> clearTaskbarFlash() async {
    if (!FushiWindowMethods.clearTaskbarFlash.isSupported) {
      return;
    }
    await _channel.invoke<void>(FushiWindowMethods.clearTaskbarFlash);
  }

  /// BUG-1933：Windows 全屏切换（runner 自有实现，替代 window_manager /
  /// media_kit 的去边框实现）。
  ///
  /// window_manager 的 `setFullScreen` 和 media_kit 的 `EnterNativeFullscreen`
  /// 都靠剥掉 `WS_CAPTION|WS_THICKFRAME` 实现全屏——风格变更让 DWM 重建窗口
  /// visual，至少一帧合成里 Flutter 子窗图层缺席，露出主窗重定向表面
  /// （主题 surface 色；浅色主题下就是用户看到的「全屏/取消全屏闪一帧白色」）。
  /// runner 侧改为保留边框、把窗口放大到客户区恰好盖满显示器（边框悬屏外）+
  /// TOPMOST 盖任务栏，与最大化同路径，实测不露表面；过渡瞬间还会把当前画面
  /// 快照垫进表面兜底。仅 Windows 生效，其它平台 no-op（macOS 走
  /// WindowManipulator、Linux 仍走 window_manager）。
  static Future<void> setFullscreen(bool fullscreen) async {
    if (!FushiWindowMethods.setFullscreen.isSupported) {
      return;
    }
    await _channel.invoke<void>(
      FushiWindowMethods.setFullscreen,
      <String, bool>{'fullscreen': fullscreen},
    );
  }

  /// BUG-5888：当前是否有画面声明「整个窗口客户区都是不透明像素」（引用计数，
  /// 见 [OpaqueWindowContentClaim]）。0→1 / 1→0 时才下发 runner。
  static int _opaqueContentClaims = 0;

  @visibleForTesting
  static int get debugOpaqueContentClaims => _opaqueContentClaims;

  /// BUG-5888：一块画面开始 / 停止把整个客户区盖成不透明（本地视频页路由落定后）。
  ///
  /// runner 据此把主窗表面在 Mica 下也按不透明合成（`main_surface_composition.h`）：
  /// 内容不透明时本来就看不到材质，而不透明表面能让全屏跳变的过渡快照留在视图底下
  /// ——透底表面只能在视图新尺寸首帧光栅化后把快照撤回材质，DWM 真正合成那一帧
  /// 还要晚 1–3 帧（runner 观测不到），中间露出整窗纯色材质。
  ///
  /// 只能在画面确实盖满、且不在缩放过程中时切换（[OpaqueWindowContentClaim] 只在
  /// 路由入场动画完成后认领、退场动画开始时放手），runner 侧的重绘因此不可见。
  /// 清单没登记它的平台（非 Windows）不记账、不发。
  static void acquireOpaqueContent() {
    if (!FushiWindowMethods.setContentOpaque.isSupported) return;
    _opaqueContentClaims++;
    if (_opaqueContentClaims == 1) unawaited(_sendContentOpaque(true));
  }

  static void releaseOpaqueContent() {
    if (!FushiWindowMethods.setContentOpaque.isSupported ||
        _opaqueContentClaims == 0) {
      return;
    }
    _opaqueContentClaims--;
    if (_opaqueContentClaims == 0) unawaited(_sendContentOpaque(false));
  }

  static Future<void> _sendContentOpaque(bool opaque) => _channel.invoke<void>(
    FushiWindowMethods.setContentOpaque,
    <String, bool>{'opaque': opaque},
  );

  /// BUG-5888：runner 记录的最近一次全屏切换时间线（`fullscreen_trace.h`），供
  /// `integration_test/win_fullscreen_geometry_itest.dart` 断言几何序列。清单没登记
  /// 它的平台（非 Windows）为空表。
  static Future<List<Map<Object?, Object?>>> fullscreenTrace() async {
    if (!FushiWindowMethods.fullscreenTrace.isSupported) {
      return const <Map<Object?, Object?>>[];
    }
    final List<Object?>? raw = await _channel.invoke<List<Object?>>(
      FushiWindowMethods.fullscreenTrace,
    );
    return <Map<Object?, Object?>>[
      for (final Object? e in raw ?? const <Object?>[])
        if (e is Map<Object?, Object?>) e,
    ];
  }

  /// macOS 应用自有的无边框全屏（原盘会话）：窗口去掉标题栏与边框、铺满当前屏幕、
  /// 菜单栏与 Dock 自动隐藏，退出时还原进入前的 styleMask / frame / 层级。不走
  /// AppKit 的 `toggleFullScreen`——那会进独立 Space、Esc 归系统，原盘会话的 Esc
  /// （呼出控制栏 / 退出原盘）到不了 Flutter。实现见
  /// `macos/Runner/MainFlutterWindow.swift` 的 `setBorderlessFullscreen`。
  ///
  /// 返回 runner 是否照做（已处在系统原生全屏、或没有屏幕可铺时为 false）。清单
  /// 没登记它的平台（非 macOS）恒 false。平台侧的真实错误照常抛出。
  static Future<bool> setBorderlessFullscreen(bool fullscreen) async {
    if (!FushiWindowMethods.setBorderlessFullscreen.isSupported) return false;
    return await _channel.invoke<bool>(
          FushiWindowMethods.setBorderlessFullscreen,
          <String, bool>{'fullscreen': fullscreen},
        ) ??
        false;
  }

  /// 正在处理的退出请求是不是 macOS 关机 / 重启 / 注销发起的。那时弹框等用户会把
  /// 系统的关机拦下来。清单没登记它的平台（非 macOS）恒 false。
  static Future<bool> isSystemSessionEnding() async {
    if (!FushiWindowMethods.isSystemSessionEnding.isSupported) return false;
    return await _channel.invoke<bool>(
          FushiWindowMethods.isSystemSessionEnding,
        ) ??
        false;
  }

  /// BUG-2462：告诉 runner「引擎刚光栅化了一帧、视图物理尺寸是这个」。
  ///
  /// runner 的子窗 resize 闸门（`child_resize_gate.h`）以此确认它交付的尺寸已被
  /// 引擎 surface 采用；发送方是 `rasterized_frame_size_reporter.dart`，只在尺寸
  /// 变化时调。清单没登记它的平台不发。
  static Future<void> reportRasterizedFrameSize({
    required int width,
    required int height,
  }) async {
    if (!FushiWindowMethods.reportRasterizedFrameSize.isSupported) {
      return;
    }
    await _channel.invoke<void>(
      FushiWindowMethods.reportRasterizedFrameSize,
      <String, int>{'width': width, 'height': height},
    );
  }

  /// Dart 存活心跳：runner 的看门狗（`hang_watchdog.h`）据此判断「Dart 失联」——
  /// 主线程还在泵消息、本心跳却连续静默 ≥10 s 时抓 hang dump。发送方是
  /// `dart_heartbeat.dart`（每秒一次）。Windows 与 Linux runner 应答（Linux 的
  /// `app.fushi/window` 只实现这一个方法，`my_application.cc`）；清单没登记它的平台不发。
  static Future<void> dartHeartbeat() async {
    if (!FushiWindowMethods.dartHeartbeat.isSupported) {
      return;
    }
    await _channel.invoke<void>(FushiWindowMethods.dartHeartbeat);
  }

  /// BUG-1933：当前是否处于 runner 自有实现的全屏态。清单没登记它的平台恒 false
  /// （window_manager 在 Windows 上不再进入全屏，其 isFullScreen 也恒 false，两边
  /// 不会都为 true）。
  static Future<bool> isFullscreen() async {
    if (!FushiWindowMethods.isFullscreen.isSupported) {
      return false;
    }
    return await _channel.invoke<bool>(FushiWindowMethods.isFullscreen) ??
        false;
  }

  /// 把窗口/任务栏图标设为 [path] 指向的本地图片（仅 Windows）。
  ///
  /// 原生侧用 WIC 解码图片成 big/small HICON 后 WM_SETICON。运行时只改当前
  /// 窗口图标，改不了 exe 文件本身（文件图标是嵌入资源）。清单没登记它的平台直接
  /// 返回 false 不触达 channel。成功返回 true；runner 拒收空路径（bad_args）时 false。
  static Future<bool> setWindowIcon(String path) async {
    if (!FushiWindowMethods.setWindowIcon.isSupported) {
      return false;
    }
    try {
      final bool? ok = await _channel.invoke<bool>(
        FushiWindowMethods.setWindowIcon,
        <String, String>{'path': path},
      );
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Windows 11 Snap Layouts：自绘最大化按钮的原生命中区。
  //
  // 系统标题栏隐藏后，系统看不到最大化按钮，悬停也就弹不出贴靠布局。runner
  // （caption_snap_button.h）在 Dart 上报的矩形里对 WM_NCHITTEST 答
  // HTMAXBUTTON；指针落在那块时 Flutter 收不到鼠标，悬停 / 按下 / 点击由原生
  // 经 `onCaptionMaxButton` 回传，按钮照常画状态层、由 Dart 执行最大化 / 还原。

  /// 原生侧报告的最大化按钮悬停态（指针在 HTMAXBUTTON 命中区里）。
  static final ValueNotifier<bool> captionMaxButtonHovered =
      ValueNotifier<bool>(false);

  /// 原生侧报告的最大化按钮按下态。
  static final ValueNotifier<bool> captionMaxButtonPressed =
      ValueNotifier<bool>(false);

  /// 原生命中区上完成的一次点击（按下与松开都在按钮上）。同一时刻只有一个
  /// 顶栏，后挂上的覆盖先前的。
  static VoidCallback? onCaptionMaxButtonClick;

  static bool _nativeHandlerInstalled = false;
  static Rect? _lastMaxButtonRect;

  static void _ensureNativeHandler() {
    if (_nativeHandlerInstalled) return;
    _nativeHandlerInstalled = true;
    _channel.setNativeCallHandler((
      FushiWindowMethod method,
      Object? arguments,
    ) async {
      if (method != FushiWindowMethods.onCaptionMaxButton) return null;
      switch (arguments) {
        case 'hover':
          captionMaxButtonHovered.value = true;
        case 'leave':
          captionMaxButtonHovered.value = false;
          captionMaxButtonPressed.value = false;
        case 'press':
          captionMaxButtonPressed.value = true;
        case 'release':
          captionMaxButtonPressed.value = false;
        case 'click':
          onCaptionMaxButtonClick?.call();
      }
      return null;
    });
  }

  /// 上报最大化按钮在 Flutter 视图里的矩形（**物理像素**）；null = 撤销命中区
  /// （按钮卸载 / 顶栏收起）。仅 Windows，同值不重复下发。
  static Future<void> setCaptionMaxButtonRect(Rect? physical) async {
    if (!FushiWindowMethods.setCaptionMaxButtonRect.isSupported) return;
    final Rect? rounded = physical == null || physical.isEmpty
        ? null
        : Rect.fromLTRB(
            physical.left.roundToDouble(),
            physical.top.roundToDouble(),
            physical.right.roundToDouble(),
            physical.bottom.roundToDouble(),
          );
    if (rounded == _lastMaxButtonRect) return;
    _lastMaxButtonRect = rounded;
    if (rounded == null) {
      captionMaxButtonHovered.value = false;
      captionMaxButtonPressed.value = false;
    }
    _ensureNativeHandler();
    await _channel
        .invoke<void>(FushiWindowMethods.setCaptionMaxButtonRect, <String, int>{
          'left': rounded?.left.toInt() ?? 0,
          'top': rounded?.top.toInt() ?? 0,
          'right': rounded?.right.toInt() ?? 0,
          'bottom': rounded?.bottom.toInt() ?? 0,
        });
  }
}
