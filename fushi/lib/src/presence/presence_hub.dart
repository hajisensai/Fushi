/// 各页面 / 会话「现在在做什么」的汇总点（与设计系统无关，纯状态）。
///
/// 用法（每个来源一个槽位）：
/// ```dart
/// final PresenceSlot slot = PresenceHub.instance.open();
/// slot.update(PresenceActivity(...)); // 换章 / 换集 / 播放暂停时再 update
/// slot.close();                       // 离开页面 / 会话结束
/// ```
/// - `update(null)` = 这个来源暂时没有可报的（加载中）；
/// - 阅读类的空闲判定不用页面 touch：`StudyClock.start/touch` 经静态出口
///   [StudyClock.activitySink] 调 [PresenceHub.touchStudy]，按活动里的
///   `studyMediaKind` / `studyMediaKey` 找到槽位。
///
/// 多个来源同时有效时（边读书边放歌），[current] 取最近一次 update（内容变了）/ touch
/// 的那个。阅读类（书 / 漫画 / 游戏 / 复习）超过 [idleTimeout] 没有 touch / update 即失效；
/// 播放类（视频 / 音乐 / 有声书）只在 `playing` 时有效。隐私与设置不在这里判
/// （`discord_presence_controller.dart`），这里只回答「用户现在在做什么」。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/presence/presence_activity.dart';

/// 一个来源的槽位。只由开它的那方持有；[close] 之后再调用无操作。
final class PresenceSlot {
  PresenceSlot._(this._hub, this._order);

  final PresenceHub _hub;
  final int _order;
  PresenceActivity? _activity;
  DateTime _lastSignal = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;

  bool get isClosed => _closed;
  PresenceActivity? get activity => _activity;

  /// 报告（或替换）这个来源的动态。内容不变的重复 update 只刷新空闲计时，不通知。
  void update(PresenceActivity? activity) {
    if (_closed) return;
    final bool changed = activity != _activity;
    _activity = activity;
    _lastSignal = _hub._now();
    _hub._reevaluate(force: changed);
  }

  /// 手动标一次「用户还在」（多数页面不需要：StudyClock 会代劳）。
  void touch() {
    if (_closed) return;
    _lastSignal = _hub._now();
    _hub._reevaluate();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _activity = null;
    _hub._slots.remove(this);
    _hub._reevaluate(force: true);
  }
}

class PresenceHub extends ChangeNotifier {
  PresenceHub({
    DateTime Function()? now,
    this.idleTimeout = kDefaultIdleTimeout,
  }) : _now = now ?? DateTime.now;

  /// 与阅读统计空闲门默认值一致（`reading.stats_idle_timeout_minutes`）。
  static const Duration kDefaultIdleTimeout = Duration(minutes: 10);

  static final PresenceHub instance = PresenceHub();

  final DateTime Function() _now;
  final List<PresenceSlot> _slots = <PresenceSlot>[];
  int _nextOrder = 0;
  Timer? _idleTimer;
  PresenceActivity? _current;

  /// 阅读类来源无动静多久算离开。app 端跟随阅读统计的空闲阈值设置。
  Duration idleTimeout;

  /// 当前胜出的动态；没有有效来源时为 null。
  PresenceActivity? get current => _current;

  PresenceSlot open() {
    final PresenceSlot slot = PresenceSlot._(this, _nextOrder++);
    _slots.add(slot);
    return slot;
  }

  /// `StudyClock` 的活动出口：把对应槽位标成「用户还在」。
  void touchStudy(String mediaKind, String mediaKey) {
    bool hit = false;
    for (final PresenceSlot slot in _slots) {
      final PresenceActivity? a = slot._activity;
      if (a != null &&
          a.studyMediaKind == mediaKind &&
          a.studyMediaKey == mediaKey) {
        slot._lastSignal = _now();
        hit = true;
      }
    }
    if (hit) _reevaluate();
  }

  /// 空闲阈值变了（设置页改动）后重算。
  void setIdleTimeout(Duration value) {
    if (value == idleTimeout) return;
    idleTimeout = value;
    _reevaluate();
  }

  bool _eligible(PresenceSlot slot, DateTime now) {
    final PresenceActivity? a = slot._activity;
    if (a == null) return false;
    if (a.kind.isPlayback) return a.playing;
    return now.difference(slot._lastSignal) < idleTimeout;
  }

  void _reevaluate({bool force = false}) {
    final DateTime now = _now();
    PresenceSlot? winner;
    DateTime? nextIdleDeadline;
    for (final PresenceSlot slot in _slots) {
      if (!_eligible(slot, now)) continue;
      final PresenceActivity a = slot._activity!;
      if (!a.kind.isPlayback) {
        final DateTime deadline = slot._lastSignal.add(idleTimeout);
        if (nextIdleDeadline == null || deadline.isBefore(nextIdleDeadline)) {
          nextIdleDeadline = deadline;
        }
      }
      if (winner == null ||
          slot._lastSignal.isAfter(winner._lastSignal) ||
          (slot._lastSignal == winner._lastSignal &&
              slot._order > winner._order)) {
        winner = slot;
      }
    }
    _idleTimer?.cancel();
    _idleTimer = nextIdleDeadline == null
        ? null
        : Timer(
            nextIdleDeadline.difference(now) + const Duration(seconds: 1),
            _reevaluate,
          );
    final PresenceActivity? next = winner?._activity;
    if (force || next != _current) {
      final bool changed = next != _current;
      _current = next;
      if (changed) notifyListeners();
    }
  }

  @visibleForTesting
  int get debugSlotCount => _slots.length;

  @override
  void dispose() {
    _idleTimer?.cancel();
    super.dispose();
  }
}
