// 卡顿黑匣子的操作轨迹（用户 2026-11-29：「遇到卡顿又不知道怎么形容、也不知道怎么重新触发」）。
//
// 一个环形缓冲，记最近的用户操作与页面切换，卡顿记录里附上「卡之前你做了什么」：
// - 指针：按下到抬起合成一条（点按 / 长按 / 拖动，带设备类型与逻辑坐标），滚轮 / 触控板连续
//   滚动合并成一条（次数 + 累计位移）；悬停移动不记。
// - 按键：带 Ctrl / Alt / ⌘ 的组合键与功能键（方向、翻页、回车、Esc、F 键、手柄键……）记键名；
//   会打出字的按键**只记次数、不记内容**（连续打字合并成「typing ×N」）。
// - 页面：根导航器的 push / pop / replace / remove（路由名或类型；整页路由在下一帧补上页面
//   widget 的类型名）；app 生命周期切换。
//
// 开销：每个指针 / 按键事件一次类型判断与一次环形缓冲写入；只在黑匣子开着时挂上（[install]）。
// 与设计系统无关（纯诊断数据层）。

import 'dart:collection';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 环形缓冲最多留几条。
const int kInteractionTrailCapacity = 240;

/// 卡顿记录附带卡顿开始前多久的操作。
const Duration kInteractionTrailLookback = Duration(seconds: 10);

/// 相邻滚动 / 打字 / 按键重复在这个间隔内合并成一条。
const Duration kInteractionTrailMergeGap = Duration(milliseconds: 600);

/// 按下到抬起位移不超过这么多逻辑像素算点按（否则算拖动）。
const double kInteractionTrailTapSlop = 18;

/// 按住超过这个时长不动算长按。
const Duration kInteractionTrailLongPress = Duration(milliseconds: 500);

/// 一条轨迹。[detail] 可在合并时更新（滚动累计、页面名补齐）。
class TrailEntry {
  TrailEntry({required this.at, required this.kind, required this.detail});

  DateTime at;
  final String kind;
  String detail;

  /// 合并计数（滚动次数、打字次数、按键重复次数）。
  int count = 1;
}

/// 操作轨迹单例。
class InteractionTrail {
  InteractionTrail({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static final InteractionTrail instance = InteractionTrail();

  final DateTime Function() _clock;
  final ListQueue<TrailEntry> _entries = ListQueue<TrailEntry>();
  final Map<
    int,
    ({DateTime at, Offset pos, PointerDeviceKind kind, int buttons})
  >
  _downs =
      <int, ({DateTime at, Offset pos, PointerDeviceKind kind, int buttons})>{};
  bool _installed = false;
  AppLifecycleListener? _lifecycle;
  late final NavigatorObserver navigatorObserver = _TrailNavigatorObserver(
    this,
  );

  /// 是否挂着。
  bool get installed => _installed;

  /// 快照（旧在前）。
  List<TrailEntry> get entries => List<TrailEntry>.unmodifiable(_entries);

  /// 挂上指针 / 按键 / 生命周期监听（幂等）。导航观察者常驻在 app 根的 observers 里，
  /// 没挂上时它直接返回。
  void install() {
    if (_installed) return;
    _installed = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(handlePointer);
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(
      onStateChange: (AppLifecycleState s) => record('app', s.name),
    );
  }

  /// 摘掉监听、清空缓冲（黑匣子关掉时）。
  void uninstall() {
    if (!_installed) return;
    _installed = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(handlePointer);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _lifecycle?.dispose();
    _lifecycle = null;
    _downs.clear();
    _entries.clear();
  }

  /// 记一条。
  void record(String kind, String detail) {
    _push(TrailEntry(at: _clock(), kind: kind, detail: detail));
  }

  void _push(TrailEntry e) {
    _entries.addLast(e);
    while (_entries.length > kInteractionTrailCapacity) {
      _entries.removeFirst();
    }
  }

  /// 与上一条同类且间隔够近就合并（更新时间与计数），返回是否合并了。
  bool _merge(String kind, void Function(TrailEntry last) update) {
    if (_entries.isEmpty) return false;
    final TrailEntry last = _entries.last;
    final DateTime now = _clock();
    if (last.kind != kind ||
        now.difference(last.at) > kInteractionTrailMergeGap) {
      return false;
    }
    last
      ..at = now
      ..count += 1;
    update(last);
    return true;
  }

  // ---- 指针 ----

  /// 全局指针路由（测试直接喂事件）。
  @visibleForTesting
  void handlePointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _downs[event.pointer] = (
        at: _clock(),
        pos: event.position,
        kind: event.kind,
        buttons: event.buttons,
      );
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      final down = _downs.remove(event.pointer);
      if (down == null) return;
      final Duration held = _clock().difference(down.at);
      final double moved = (event.position - down.pos).distance;
      final String device = _deviceName(down.kind);
      final String button = down.buttons == kSecondaryButton
          ? ' secondary'
          : down.buttons == kMiddleMouseButton
          ? ' middle'
          : '';
      final String gesture;
      if (event is PointerCancelEvent) {
        gesture = 'cancel';
      } else if (moved > kInteractionTrailTapSlop) {
        gesture = 'drag';
      } else if (held >= kInteractionTrailLongPress) {
        gesture = 'long-press';
      } else {
        gesture = 'tap';
      }
      final String where = gesture == 'drag'
          ? '${_pos(down.pos)}→${_pos(event.position)} ${held.inMilliseconds}ms'
          : _pos(down.pos);
      record('pointer', '$gesture($device$button) $where');
    } else if (event is PointerScrollEvent) {
      final Offset d = event.scrollDelta;
      if (!_merge('scroll', (TrailEntry last) {
        last.detail = _accumulateScroll(last.detail, d);
      })) {
        record('scroll', _accumulateScroll('', d, device: event.kind));
      }
    } else if (event is PointerPanZoomStartEvent) {
      record('scroll', 'trackpad gesture ${_pos(event.position)}');
    }
  }

  static String _pos(Offset p) => '(${p.dx.round()},${p.dy.round()})';

  static String _deviceName(PointerDeviceKind kind) => switch (kind) {
    PointerDeviceKind.touch => 'touch',
    PointerDeviceKind.mouse => 'mouse',
    PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => 'stylus',
    PointerDeviceKind.trackpad => 'trackpad',
    PointerDeviceKind.unknown => '?',
  };

  /// 滚动累计：`wheel(mouse) dy=+360 dx=0`。
  static String _accumulateScroll(
    String previous,
    Offset delta, {
    PointerDeviceKind? device,
  }) {
    final RegExpMatch? m = RegExp(
      r'^(\S+) dy=([-+]?\d+) dx=([-+]?\d+)$',
    ).firstMatch(previous);
    final String head =
        m?.group(1) ??
        'wheel(${_deviceName(device ?? PointerDeviceKind.mouse)})';
    final int dy = (int.tryParse(m?.group(2) ?? '') ?? 0) + delta.dy.round();
    final int dx = (int.tryParse(m?.group(3) ?? '') ?? 0) + delta.dx.round();
    String signed(int v) => v > 0 ? '+$v' : '$v';
    return '$head dy=${signed(dy)} dx=${signed(dx)}';
  }

  // ---- 按键 ----

  bool _onKey(KeyEvent event) {
    handleKey(event);
    return false; // 只看不吃
  }

  /// 按键（测试直接喂事件）。
  @visibleForTesting
  void handleKey(KeyEvent event) {
    if (event is KeyUpEvent) return;
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    final bool chord =
        kb.isControlPressed || kb.isAltPressed || kb.isMetaPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    if (_isModifier(key)) return;
    final String? character = event.character;
    final bool typesText =
        !chord && character != null && character.isNotEmpty && character != ' ';
    if (typesText) {
      if (!_merge('typing', (TrailEntry last) {
        last.detail = 'typing ×${last.count}';
      })) {
        record('typing', 'typing ×1');
      }
      return;
    }
    final String label = <String>[
      if (kb.isControlPressed) 'Ctrl',
      if (kb.isAltPressed) 'Alt',
      if (kb.isMetaPressed) 'Meta',
      if (kb.isShiftPressed && chord) 'Shift',
      _keyName(key),
    ].join('+');
    if (event is KeyRepeatEvent) {
      if (_merge('key', (TrailEntry last) {
        last.detail = '$label (repeat ×${last.count})';
      })) {
        return;
      }
    }
    record('key', label);
  }

  static bool _isModifier(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight ||
      key == LogicalKeyboardKey.capsLock;

  static String _keyName(LogicalKeyboardKey key) {
    final String label = key.keyLabel;
    if (label.trim().isNotEmpty) return label == ' ' ? 'Space' : label;
    return key.debugName ?? '0x${key.keyId.toRadixString(16)}';
  }

  // ---- 页面 ----

  void _route(String verb, Route<dynamic>? route) {
    if (!_installed || route == null) return;
    final TrailEntry entry = TrailEntry(
      at: _clock(),
      kind: 'route',
      detail: '$verb ${describeRoute(route)}',
    );
    _push(entry);
    // 匿名整页路由（MaterialPageRoute 等）没名字：等它建好后从子树里找页面 widget 的类型名补上。
    if (verb != 'pop' && route is ModalRoute<dynamic>) {
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        final String? page = _pageNameIn(route.subtreeContext);
        if (page != null) entry.detail = '${entry.detail} → $page';
      }, debugLabel: 'InteractionTrail.routePage');
    }
  }

  /// 路由的可读名：有 `settings.name` 用它，否则用类型名（去掉泛型）。
  static String describeRoute(Route<dynamic> route) {
    final String? name = route.settings.name;
    if (name != null && name.isNotEmpty) return name;
    final String type = route.runtimeType.toString();
    final int generic = type.indexOf('<');
    return generic < 0 ? type : type.substring(0, generic);
  }

  /// 在 [context] 子树里（先序、最多访问 [maxElements] 个）找第一个类型名以 `Page` 结尾的 widget。
  static String? _pageNameIn(BuildContext? context, {int maxElements = 600}) {
    if (context == null || context is! Element || !context.mounted) {
      return null;
    }
    int visited = 0;
    String? found;
    void visit(Element e) {
      if (found != null || visited >= maxElements) return;
      visited++;
      final String type = e.widget.runtimeType.toString();
      final int generic = type.indexOf('<');
      final String name = generic < 0 ? type : type.substring(0, generic);
      if (name.endsWith('Page')) {
        found = name;
        return;
      }
      e.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  // ---- 输出 ----

  /// [from, to] 内的轨迹，每条一行：`-2.1s 14:03:10.512 pointer tap(touch) (120,540)`，相对 [to]。
  List<String> describeBetween(DateTime from, DateTime to) {
    final List<String> out = <String>[];
    for (final TrailEntry e in _entries) {
      if (e.at.isBefore(from) || e.at.isAfter(to)) continue;
      final double rel = e.at.difference(to).inMilliseconds / 1000;
      out.add(
        '${rel.toStringAsFixed(1)}s ${hmsMillis(e.at)} ${e.kind} ${e.detail}',
      );
    }
    return out;
  }

  /// 测试收尾。
  @visibleForTesting
  void resetForTest() {
    uninstall();
    _entries.clear();
  }
}

/// `14:03:10.512`。
String hmsMillis(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  final String ms = t.millisecond.toString().padLeft(3, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms';
}

class _TrailNavigatorObserver extends NavigatorObserver {
  _TrailNavigatorObserver(this._trail);

  final InteractionTrail _trail;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trail._route('push', route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trail._route('pop', route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _trail._route('remove', route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _trail._route('replace', newRoute);
}
