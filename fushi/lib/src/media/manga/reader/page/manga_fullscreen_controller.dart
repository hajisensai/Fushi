/// 漫画阅读页的全屏（L4 拆漫画页 State 第 6 批）：桌面窗口全屏的镜像、所有权与
/// 往返串行化，以及移动端「全屏」偏好对应的系统栏沉浸。
///
/// 原先散在 `_MangaFushiPageState` 里（`_isWindowFullscreen` / `_ownsWindowFullscreen`
/// / `_fullscreenTransitioning` 三个字段、`WindowListener` 两个回调和六个方法）。
/// 页面只经 [MangaFullscreenHost] 两个口给它：是否还挂着、状态变了要重建。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:fushi/src/shortcuts/global_navigation.dart'
    show
        desktopWindowFullscreenSupported,
        readDesktopWindowFullscreen,
        setDesktopWindowFullscreen;
import 'package:window_manager/window_manager.dart';

/// 全屏控制器向页面要的东西。
abstract interface class MangaFullscreenHost {
  /// 页面还挂着（`State.mounted`）。
  bool get fullscreenHostAlive;

  /// 窗口全屏镜像变了：页面重建（全屏按钮图标跟着换）。
  void fullscreenHostChanged();
}

/// 漫画阅读页的全屏状态与命令的唯一持有者。
class MangaFullscreenController with WindowListener {
  MangaFullscreenController({required MangaFullscreenHost host}) : _host = host;

  final MangaFullscreenHost _host;

  bool _isWindowFullscreen = false;
  bool _ownsWindowFullscreen = false;
  bool _transitioning = false;

  /// 当前平台有没有可全屏的桌面窗口。
  bool get supported => desktopWindowFullscreenSupported;

  /// 桌面窗口此刻是否全屏（镜像；进页、按钮、Esc、F11 / 系统回调四条路都同步它）。
  bool get isWindowFullscreen => _isWindowFullscreen;

  /// 进页：订阅窗口事件，并问一次 native 真值（在别处进的全屏里打开本书，镜像
  /// 默认 false 就是错的）。
  void attach() {
    if (Platform.isWindows || Platform.isLinux) {
      windowManager.addListener(this);
    }
    if (desktopWindowFullscreenSupported) {
      unawaited(_readInitialFullscreenState());
    }
  }

  /// 拆页：退订；这次全屏是本页进的就交还（页面在 native 往返途中被拆掉时也由
  /// 这里负责把全屏还回去）。
  void dispose() {
    if (Platform.isWindows || Platform.isLinux) {
      windowManager.removeListener(this);
    }
    if (_ownsWindowFullscreen) {
      _ownsWindowFullscreen = false;
      unawaited(_restoreOwnedFullscreenAfterDispose());
    }
  }

  Future<void> _readInitialFullscreenState() async {
    final bool? fullscreen = await readDesktopWindowFullscreen();
    if (!_host.fullscreenHostAlive ||
        fullscreen == null ||
        fullscreen == _isWindowFullscreen) {
      return;
    }
    _isWindowFullscreen = fullscreen;
    _host.fullscreenHostChanged();
  }

  Future<void> _changeMangaFullscreen({bool? requested}) async {
    if (!desktopWindowFullscreenSupported || _transitioning) return;
    _transitioning = true;
    try {
      final bool fullscreen =
          requested ??
          !((await readDesktopWindowFullscreen()) ?? _isWindowFullscreen);
      if (!_host.fullscreenHostAlive) return;
      // Claim ownership before the native transition starts. If the route is
      // removed while the platform call is in flight, dispose can still issue
      // the matching exit instead of leaking a borderless fullscreen window.
      if (fullscreen) {
        _ownsWindowFullscreen = true;
      }
      final bool? applied = await setDesktopWindowFullscreen(fullscreen);
      if (!_host.fullscreenHostAlive) {
        if (fullscreen && _ownsWindowFullscreen) {
          _ownsWindowFullscreen = false;
          await _restoreOwnedFullscreenAfterDispose();
        }
        return;
      }
      if (applied == null) {
        if (fullscreen) _ownsWindowFullscreen = false;
        return;
      }
      _ownsWindowFullscreen = applied;
      if (_isWindowFullscreen != applied) {
        _isWindowFullscreen = applied;
        _host.fullscreenHostChanged();
      }
    } finally {
      _transitioning = false;
    }
  }

  /// 把桌面窗口全屏设成 [fullscreen]（本身串行化 native 往返）。
  Future<void> setWindowFullscreen(bool fullscreen) =>
      _changeMangaFullscreen(requested: fullscreen);

  /// 切换桌面窗口全屏（按钮 / 快捷键同一执行体）。
  Future<void> toggleWindowFullscreen() => _changeMangaFullscreen();

  /// 「返回上一级」在漫画页的一级：全屏中先退全屏，返回 true 吞掉这次返回。
  ///
  /// 判据不只认 [_ownsWindowFullscreen]（「这次全屏是我进的」）：用户用快捷键
  /// （默认 F11）进的全屏不会置那个标志，可他眼里那和按全屏按钮进的是同一个全屏，
  /// Esc 都该先把它退掉，而不是连人带全屏一起退出漫画。所有权标志仍然保留——它管的是
  /// 另一件事（页面在 native 往返途中被拆掉时由谁负责把全屏还回去）。
  ///
  /// 非全屏时只多读一次窗口状态，随后照常退页。
  Future<bool> exitOwnedFullscreenBeforePop() async {
    if (!_ownsWindowFullscreen &&
        (await readDesktopWindowFullscreen()) != true) {
      return false;
    }
    if (!_host.fullscreenHostAlive) return false;
    await setWindowFullscreen(false);
    return true;
  }

  /// 关书：本页进的全屏随页退掉。
  Future<void> releaseOwnedFullscreen() async {
    if (_ownsWindowFullscreen) {
      await setWindowFullscreen(false);
    }
  }

  /// 「全屏」设置项改了之后要不要动全屏：桌面窗口全屏只听本书显式覆盖（没有覆盖、
  /// 含「恢复默认」清掉覆盖时窗口保持现状，不拿全局默认去强切全屏，与开书同一口径）；
  /// 移动端比较新旧偏好。
  bool preferenceChanges({
    required bool hasOverride,
    required bool next,
    required bool previous,
  }) => desktopWindowFullscreenSupported
      ? hasOverride && next != _isWindowFullscreen
      : next != previous;

  /// 应用「全屏」设置项：桌面切窗口全屏；移动端切系统栏沉浸。
  Future<void> applyPreference(bool fullscreen) async {
    if (desktopWindowFullscreenSupported) {
      await setWindowFullscreen(fullscreen);
    } else if (Platform.isAndroid || Platform.isIOS) {
      await SystemChrome.setEnabledSystemUIMode(
        fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    }
  }

  Future<void> _restoreOwnedFullscreenAfterDispose() async {
    await setDesktopWindowFullscreen(false);
  }

  @override
  void onWindowEnterFullScreen() {
    if (!_host.fullscreenHostAlive || _isWindowFullscreen) return;
    _isWindowFullscreen = true;
    _host.fullscreenHostChanged();
  }

  @override
  void onWindowLeaveFullScreen() {
    _ownsWindowFullscreen = false;
    if (!_host.fullscreenHostAlive || !_isWindowFullscreen) return;
    _isWindowFullscreen = false;
    _host.fullscreenHostChanged();
  }
}
