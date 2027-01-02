/// 弹窗网页与卡片外侧跳转条之间的接线。
///
/// 一层弹窗的 WebView 会带着 GlobalKey 在热槽、停驻层、嵌套层之间搬家，所以网页这边（
/// [PopupJumpSource]，随 WebView 的 State 活）自己留着状态，走到哪一层就登记进那一层外壳的
/// [PopupJumpController]；外壳只认「此刻在最上面、真有结果」的那一个。没有外壳的用法（查词页、
/// 副屏面板、字幕预览）找不到 [PopupJumpScope]，网页保持默认，自己在正文上方画。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';

/// 卡片外壳持有：登记网页、广播「画不画在外面」。
class PopupJumpController extends ChangeNotifier {
  final List<PopupJumpSource> _sources = <PopupJumpSource>[];
  bool _outside = false;
  bool _disposed = false;

  /// 外壳能把跳转条画在卡片外面。
  bool get outside => _outside;

  /// 此刻该画谁的状态：最后登记的、在屏上且盖在最上面的那一个。
  PopupJumpSource? get active {
    for (final PopupJumpSource source in _sources.reversed) {
      if (source.active) return source;
    }
    return null;
  }

  /// 已经读到的选项；同一个外壳里各网页读的是同一份偏好。
  PopupJumpConfig? get config {
    final PopupJumpConfig? current = active?.config;
    if (current != null) return current;
    for (final PopupJumpSource source in _sources.reversed) {
      if (source.config != null) return source.config;
    }
    return null;
  }

  /// 外壳每次排完位置调；只在变了的时候告诉网页。
  void setOutside(bool value) {
    if (_disposed || _outside == value) return;
    _outside = value;
    for (final PopupJumpSource source in _sources) {
      source._pushPlacement();
    }
  }

  void _attach(PopupJumpSource source) {
    if (_disposed) return;
    _sources.add(source);
    _changed();
  }

  void _detach(PopupJumpSource source) {
    if (_sources.remove(source)) _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sources.clear();
    super.dispose();
  }
}

/// 把外壳的 [PopupJumpController] 交给里面的 WebView。
class PopupJumpScope extends InheritedWidget {
  const PopupJumpScope({
    required this.controller,
    required super.child,
    super.key,
  });

  final PopupJumpController controller;

  static PopupJumpController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PopupJumpScope>()?.controller;

  @override
  bool updateShouldNotify(PopupJumpScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}

/// 一个弹窗网页：它报的状态、读到的选项，以及往回发的命令。
class PopupJumpSource {
  PopupJumpSource({
    required this.runJs,
    required this.evalJs,
    required this.savePosition,
  });

  /// 在这个网页里执行脚本；页面没就绪时由实现方忽略。
  final void Function(String source) runJs;

  /// 执行脚本并取回结果；页面没就绪时是 null。
  final Future<Object?> Function(String source) evalJs;

  /// 把拖出来的上下位置存进偏好。
  final Future<void> Function(int percent) savePosition;

  PopupJumpController? _controller;
  PopupJumpState _state = PopupJumpState.hidden;
  PopupJumpConfig? _config;
  bool _active = false;
  bool _pageReady = false;

  /// 已经告诉当前文档的位置；网页默认在正文里画（inline）。
  bool _sentOutside = false;

  PopupJumpState get state => _state;
  PopupJumpConfig? get config => _config;
  bool get active => _active;

  /// 走到了 [controller] 那一层（null = 没有外壳）。
  void bind(PopupJumpController? controller) {
    if (identical(_controller, controller)) return;
    _controller?._detach(this);
    _controller = controller;
    controller?._attach(this);
    _pushPlacement();
  }

  void dispose() => bind(null);

  void update({PopupJumpState? state, PopupJumpConfig? config, bool? active}) {
    final PopupJumpState nextState = state ?? _state;
    final PopupJumpConfig? nextConfig = config ?? _config;
    final bool nextActive = active ?? _active;
    if (nextState == _state && nextConfig == _config && nextActive == _active) {
      return;
    }
    _state = nextState;
    _config = nextConfig;
    _active = nextActive;
    _controller?._changed();
  }

  /// 文档换代：旧页面的状态作废，位置要重新告诉它。
  void pageGone() {
    _pageReady = false;
    _sentOutside = false;
    update(state: PopupJumpState.hidden);
  }

  /// 新文档能收脚本了。
  void pageReady(PopupJumpConfig config) {
    _pageReady = true;
    update(config: config);
    _pushPlacement();
  }

  void _pushPlacement() {
    final bool outside = _controller?.outside ?? false;
    if (!_pageReady || _sentOutside == outside) return;
    _sentOutside = outside;
    runJs(
      'window.fushiNavSetPlacement && '
      "window.fushiNavSetPlacement('${outside ? 'outside' : 'inline'}');",
    );
  }

  void jump(PopupJumpCommand command) => runJs(
    "window.fushiPopupJump && window.fushiPopupJump('${command.wire}');",
  );

  void jumpToDictionary(int index) => runJs(
    'window.fushiPopupJumpToDictionary && '
    'window.fushiPopupJumpToDictionary($index);',
  );

  void jumpToEntry(int index) => runJs(
    'window.fushiPopupJumpToEntry && window.fushiPopupJumpToEntry($index);',
  );

  /// 全部词条，按屏上顺序。
  Future<List<PopupJumpEntry>> entries() async => PopupJumpEntry.parseList(
    await evalJs(
      'JSON.stringify(window.fushiPopupJumpEntries '
      '? window.fushiPopupJumpEntries() : [])',
    ),
  );

  /// 松手：立刻按新位置画，不等偏好绕一圈回来。
  void commitPosition(int percent) {
    final PopupJumpConfig? config = _config;
    if (config == null) return;
    final int value = percent.clamp(0, 100).toInt();
    update(config: config.withPosition(value));
    unawaited(savePosition(value));
  }
}
