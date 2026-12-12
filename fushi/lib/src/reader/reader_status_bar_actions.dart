import 'dart:convert';

import 'package:fushi/src/reader/reader_status_bar_layout.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:material_ui/material_ui.dart' show immutable;

/// 页眉 / 页脚左中右分区上可绑的手势（反馈 JONk4qmF8V：「点击、长按这个阅读状态栏
/// 的左边中间右边，也可以配置不同的按键」）。
enum ReaderStatusBarGesture {
  tap('tap'),
  longPress('long_press');

  const ReaderStatusBarGesture(this.storageValue);

  /// 持久化名（JSON 键的后半段），重排枚举不影响已落盘的值。
  final String storageValue;
}

/// 需要光标 / 点击位置 / 已开查词弹窗作上下文的动作：点一下状态栏给不出这些上下文，
/// 绑上去也不会做任何事，不进选择器。
const Set<ShortcutAction> _kContextBoundActions = <ShortcutAction>{
  ShortcutAction.readerLookupAtCursor,
  ShortcutAction.readerShiftLookup,
  ShortcutAction.readerEnterCaret,
  ShortcutAction.readerCreateCardFromPopup,
  ShortcutAction.audiobookSeekToClickedSentence,
};

/// 分区手势可绑的动作：小说阅读器分派计划里阅读器 / 有声书两个 scope 的
/// [ShortcutAction]（与键盘 / 手柄 / 鼠标绑定是同一张动作表、同一个执行体
/// `_executeShortcutAction`），去掉 [_kContextBoundActions]；声明序即选择器里的
/// 展示序。不另立一套「状态栏动作」枚举——新加的阅读器动作自动可绑，守卫
/// `reader_status_bar_test.dart` 盯着每个可绑动作在执行体里都有分支。
List<ShortcutAction> readerStatusBarBindableActions() => <ShortcutAction>[
  for (final ShortcutScope scope in const <ShortcutScope>[
    ShortcutScope.reader,
    ShortcutScope.audiobook,
  ])
    for (final ShortcutAction action in ShortcutAction.actionsForScope(scope))
      if (!_kContextBoundActions.contains(action)) action,
];

/// 页眉 / 页脚六个分区 × 两种手势 → 动作。没绑的分区保持原样：点按 = 唤出 / 收起
/// 控制栏，长按无动作。默认全空（拍板「默认都不显示」）。
///
/// 存成独立偏好 `reader_status_bar_actions`（JSON 对象，键 `<槽位>.<手势>`、值
/// [ShortcutAction.key]），与槽位布局 `reader_status_bar_layout` 分开：布局管「哪格
/// 显示什么」，本表管「点哪格做什么」，各自的编辑器各写各的。
@immutable
class ReaderStatusBarActions {
  const ReaderStatusBarActions._(this._bindings);

  static const ReaderStatusBarActions defaults = ReaderStatusBarActions._(
    <(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>{},
  );

  final Map<(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>
  _bindings;

  /// 可绑手势的分区：页眉 / 页脚各三格（「不显示」托盘不是分区）。
  static const List<ReaderStatusBarSlot> zones = <ReaderStatusBarSlot>[
    ...ReaderStatusBarSlot.headerSlots,
    ...ReaderStatusBarSlot.footerSlots,
  ];

  bool get isEmpty => _bindings.isEmpty;

  ShortcutAction? actionFor(
    ReaderStatusBarSlot zone,
    ReaderStatusBarGesture gesture,
  ) => _bindings[(zone, gesture)];

  /// 换一格的绑定；[action] 为 null = 解绑（回到原来的点按行为）。
  ReaderStatusBarActions withAction(
    ReaderStatusBarSlot zone,
    ReaderStatusBarGesture gesture,
    ShortcutAction? action,
  ) {
    assert(zone != ReaderStatusBarSlot.hidden, '「不显示」托盘不是分区');
    final Map<(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>
    next =
        Map<(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>.of(
          _bindings,
        );
    if (action == null) {
      next.remove((zone, gesture));
    } else {
      next[(zone, gesture)] = action;
    }
    return ReaderStatusBarActions._(Map.unmodifiable(next));
  }

  static String _keyOf(ReaderStatusBarSlot zone, ReaderStatusBarGesture g) =>
      '${zone.storageValue}.${g.storageValue}';

  String encode() {
    if (_bindings.isEmpty) return '';
    return jsonEncode(<String, String>{
      for (final ReaderStatusBarSlot zone in zones)
        for (final ReaderStatusBarGesture g in ReaderStatusBarGesture.values)
          if (_bindings[(zone, g)] case final ShortcutAction a)
            _keyOf(zone, g): a.key,
    });
  }

  /// 宽松解码：坏 JSON / 未知分区 / 未知或不可绑的动作逐项丢弃，其余照常生效。
  static ReaderStatusBarActions decode(String raw) {
    if (raw.trim().isEmpty) return defaults;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return defaults;
    }
    if (decoded is! Map<String, dynamic>) return defaults;
    final Set<ShortcutAction> bindable = readerStatusBarBindableActions()
        .toSet();
    final Map<(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>
    bindings =
        <(ReaderStatusBarSlot, ReaderStatusBarGesture), ShortcutAction>{};
    for (final ReaderStatusBarSlot zone in zones) {
      for (final ReaderStatusBarGesture g in ReaderStatusBarGesture.values) {
        final Object? value = decoded[_keyOf(zone, g)];
        if (value is! String) continue;
        final ShortcutAction? action = ShortcutAction.fromKey(value);
        if (action == null || !bindable.contains(action)) continue;
        bindings[(zone, g)] = action;
      }
    }
    return bindings.isEmpty
        ? defaults
        : ReaderStatusBarActions._(Map.unmodifiable(bindings));
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderStatusBarActions && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}
