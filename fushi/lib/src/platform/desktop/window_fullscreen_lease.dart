import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:media_kit_video/media_kit_video.dart'
    show defaultEnterNativeFullscreen, defaultExitNativeFullscreen;

import 'package:fushi/src/shortcuts/global_navigation.dart'
    show readDesktopWindowFullscreen;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';

/// 视频类页面进出窗口全屏时用的形态。
enum WindowFullscreenStyle {
  /// 平台原生全屏：Windows 是 runner 自有的保边框全屏（BUG-1933），macOS / Linux 是
  /// media_kit 插件的原生全屏。
  native,

  /// macOS 应用自有的无边框全屏（原盘会话用：系统原生全屏会把 Esc 归系统）。
  borderless,
}

/// 窗口全屏的原生读写。平台差异只写在这里（[PlatformWindowFullscreenBackend]），
/// 单测注入假实现驱动 [WindowFullscreenLease] 的真值表。
abstract interface class WindowFullscreenBackend {
  /// 窗口此刻是否处于全屏；平台读不到时返回 null。
  Future<bool?> readFullscreen();

  Future<void> setNativeFullscreen(bool fullscreen);

  /// 切 macOS 无边框全屏；平台不支持 / runner 拒绝时返回 false。
  Future<bool> setBorderlessFullscreen(bool fullscreen);
}

/// 真实平台实现。
final class PlatformWindowFullscreenBackend implements WindowFullscreenBackend {
  const PlatformWindowFullscreenBackend();

  @override
  Future<bool?> readFullscreen() => readDesktopWindowFullscreen();

  @override
  Future<void> setNativeFullscreen(bool fullscreen) async {
    if (Platform.isWindows) {
      // BUG-1933：Windows 不走 media_kit 的 `Utils.EnterNativeFullscreen`（剥
      // WS_CAPTION|WS_THICKFRAME 让 DWM 重建窗口 visual，露一帧表面色），走 runner
      // 自有的保边框全屏。
      await WindowCaptionChannel.setFullscreen(fullscreen);
      return;
    }
    if (fullscreen) {
      await defaultEnterNativeFullscreen();
    } else {
      await defaultExitNativeFullscreen();
    }
  }

  @override
  Future<bool> setBorderlessFullscreen(bool fullscreen) =>
      WindowCaptionChannel.setBorderlessFullscreen(fullscreen);
}

/// 视频类页面（本地 / 远端 / 网页档视频页、网页视频页）对**窗口全屏**的唯一出入口
/// （BUG-6025）。
///
/// 窗口全屏是整扇窗口的状态，不属于哪个页面。视频页「进全屏」时窗口可能早已全屏——
/// 用户在阅读器里按 F11、在 macOS 点了绿灯、在 Linux 用窗口管理器快捷键全屏——此前
/// 每个出口都是「退出就无条件切回窗口态」，把用户自己开的全屏一并退掉。这里只记一件事：
/// **当前这段视频全屏是不是本租约自己把窗口切进全屏的**。只有是，退出时才切回；
/// 进入时窗口已全屏就是借用，退出时原样留着。
///
/// 租约是全局单例而不是每页一份：换集接管（BUG-2043）时原生全屏不退、由新集页接着用，
/// 新集页的 [enter] 读到窗口仍是全屏、而会话还在，就沿用旧页记下的归属，退出时照旧
/// 能还原——所有权跟着窗口走，不需要在页面之间传递。
///
/// 租约之外的写入方（`setDesktopWindowFullscreen`：F11、阅读器 / 漫画全屏、Esc 退全屏、
/// 最后一个宿主离场归还、进小窗前退全屏）改了窗口全屏，就由它接手，调
/// [supersede] 让本租约放手，之后视频页的退出不再碰窗口。
///
/// 所有操作按调用顺序串行执行：进入要先读真值再写，若与退出交错（双击连发、站点全屏钮
/// 连发、退页时进入还在途）会把「谁进的」记反。
abstract final class WindowFullscreenLease {
  static bool _active = false;
  static bool _restoreOnExit = false;
  static WindowFullscreenStyle _style = WindowFullscreenStyle.native;
  static Future<void> _tail = Future<void>.value();

  static WindowFullscreenBackend _backend =
      const PlatformWindowFullscreenBackend();

  /// 进入窗口全屏。窗口已全屏时不写原生：会话还在（换集接管 / 重复进入）就沿用原归属，
  /// 会话不在就记为借用（退出时不还原）。
  ///
  /// [preferBorderless]：先试 macOS 无边框全屏，runner 拒绝再回落原生全屏。
  static Future<void> enter({
    bool preferBorderless = false,
  }) => _serial(() async {
    // 无边框全屏不是 AppKit 的 fullScreen 态，读真值恒 false：会话还在就不能再切一次
    // （runner 会把全屏尺寸当成「进入前」的 frame 存下）。
    if (_active && _style == WindowFullscreenStyle.borderless) return;
    final bool alreadyFullscreen = (await _backend.readFullscreen()) == true;
    if (alreadyFullscreen) {
      if (!_active) {
        _active = true;
        _restoreOnExit = false;
        _style = WindowFullscreenStyle.native;
      }
      return;
    }
    // 窗口不在全屏：无论之前记过什么（别处已把窗口切回窗口态），这都是一段新会话。
    _active = true;
    _restoreOnExit = true;
    if (preferBorderless) {
      if (await _backend.setBorderlessFullscreen(true)) {
        _style = WindowFullscreenStyle.borderless;
        return;
      }
      ErrorLogService.instance.logDiagnostic(
        'WindowFullscreenLease.enter',
        'borderless fullscreen refused by the runner; using native fullscreen',
      );
    }
    _style = WindowFullscreenStyle.native;
    await _backend.setNativeFullscreen(true);
  });

  /// 结束本段视频全屏：只有是本租约切进去的才把窗口切回去。幂等，会话不在时 no-op。
  static Future<void> exit() => _serial(() async {
    if (!_active) return;
    _active = false;
    final bool restore = _restoreOnExit;
    _restoreOnExit = false;
    if (!restore) return;
    if (_style == WindowFullscreenStyle.borderless) {
      await _backend.setBorderlessFullscreen(false);
    } else {
      await _backend.setNativeFullscreen(false);
    }
  });

  /// 租约之外的写入方改了窗口全屏：本租约放手，之后的 [exit] 不再碰窗口。
  static void supersede() {
    _active = false;
    _restoreOnExit = false;
  }

  static Future<void> _serial(Future<void> Function() op) {
    final Future<void> result = _tail.then((_) => op());
    // 队尾只用来排队：上一步的错误已经经 `result` 交给它自己的调用方，不能让它
    // 卡死后面的每一次进出。
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @visibleForTesting
  static set debugBackend(WindowFullscreenBackend? backend) {
    _backend = backend ?? const PlatformWindowFullscreenBackend();
  }

  @visibleForTesting
  static bool get debugActive => _active;

  @visibleForTesting
  static bool get debugRestoreOnExit => _restoreOnExit;

  @visibleForTesting
  static void debugReset() {
    _active = false;
    _restoreOnExit = false;
    _style = WindowFullscreenStyle.native;
    _tail = Future<void>.value();
    _backend = const PlatformWindowFullscreenBackend();
  }
}
