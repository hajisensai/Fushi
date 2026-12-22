import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/misc/swipe_dismiss_threshold.dart';

/// 触屏 / 触控笔用哪个手势触发画面字幕查词（反馈 3g6YdW5W91）。
///
/// 只约束触摸类指针：鼠标恒为单击（悬停查词另有自己的开关），所以这份配置跨设备
/// 同步到桌面也不改变鼠标行为。落盘存枚举 name。
enum VideoSubtitleLookupTrigger {
  tap,
  longPress,
  doubleTap;

  /// 旧档没有这个键 / 不认识的值 → [tap]（既有行为）。
  static VideoSubtitleLookupTrigger fromName(Object? name) {
    for (final VideoSubtitleLookupTrigger value in values) {
      if (value.name == name) return value;
    }
    return tap;
  }
}

/// 画面字幕（文本字幕层、图形字幕 OCR 层）与播放器之间的触摸手势归属。
///
/// 只对**按下点落在字上**的触摸指针生效，字外一律不参与：
///
/// | 触发方式 | 单击字 | 双击字 | 长按字 |
/// |---|---|---|---|
/// | 单击 | 查词 | 查词 | 播放器（临时倍速） |
/// | 长按 | 播放器（显隐控制条） | 播放器（快进快退 / 暂停） | 查词 |
/// | 双击 | 播放器（显隐控制条） | 查词 | 播放器（临时倍速） |
///
/// 字幕层恒吸收落在字上的命中（进度条走裸 Listener，只能靠截断命中链挡，BUG-838），
/// 播放器控制条因此收不到这次单击，由 [onTap] 显式转交；双击与长按由控制条的祖先
/// 手势层处理，本来就收得到。
class SubtitleTouchLookup {
  const SubtitleTouchLookup({
    required this.trigger,
    this.onTap,
    this.onLookupPointer,
  });

  /// 恒单击查词（没有「单击画面」可让位的宿主）。
  static const SubtitleTouchLookup tapOnly = SubtitleTouchLookup(
    trigger: _alwaysTap,
  );

  static VideoSubtitleLookupTrigger _alwaysTap() =>
      VideoSubtitleLookupTrigger.tap;

  /// 按下那一刻现读，改设置不必等字幕层重建。
  final VideoSubtitleLookupTrigger Function() trigger;

  /// 触摸单击落在字上、但单击不查词：按「单击画面」处理。
  final VoidCallback? onTap;

  /// 这根指针归查词：宿主旁路 Listener 不得再拿它拼「双击画面」。
  final ValueChanged<int>? onLookupPointer;

  /// 这类指针的单击是不是查词。
  bool tapLooksUp(PointerDeviceKind kind) =>
      !isTouchLikePointer(kind) || trigger() == VideoSubtitleLookupTrigger.tap;
}

/// [SubtitleTouchLookup] 的触摸识别器（长按 / 双击查词，以及让给播放器的单击）。
///
/// [lookupAt] 按全局坐标反查：点在字上返回「查这个字」的动作（按下时就定下是哪个字，
/// 长按期间字幕换句不会查错），不在字上返回 null——识别器不收指针、不进竞技场。
Map<Type, GestureRecognizerFactory> subtitleTouchLookupGestures({
  required SubtitleTouchLookup touch,
  required VoidCallback? Function(Offset globalPosition) lookupAt,
}) => <Type, GestureRecognizerFactory>{
  if (touch.onTap != null)
    _SubtitleTouchTapRecognizer:
        GestureRecognizerFactoryWithHandlers<_SubtitleTouchTapRecognizer>(
          _SubtitleTouchTapRecognizer.new,
          (_SubtitleTouchTapRecognizer instance) => instance
            ..accepts = ((PointerDownEvent event) {
              return !touch.tapLooksUp(event.kind) &&
                  lookupAt(event.position) != null;
            })
            ..onTap = touch.onTap,
        ),
  _SubtitleTouchDoubleTapRecognizer:
      GestureRecognizerFactoryWithHandlers<_SubtitleTouchDoubleTapRecognizer>(
        _SubtitleTouchDoubleTapRecognizer.new,
        (_SubtitleTouchDoubleTapRecognizer instance) => instance
          ..touch = touch
          ..lookupAt = lookupAt
          ..onDoubleTap = instance.runLookup,
      ),
  _SubtitleTouchLongPressRecognizer:
      GestureRecognizerFactoryWithHandlers<_SubtitleTouchLongPressRecognizer>(
        _SubtitleTouchLongPressRecognizer.new,
        (_SubtitleTouchLongPressRecognizer instance) => instance
          ..touch = touch
          ..lookupAt = lookupAt
          ..onLongPress = instance.runLookup,
      ),
};

class _SubtitleTouchTapRecognizer extends TapGestureRecognizer {
  bool Function(PointerDownEvent event)? accepts;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      (accepts?.call(event) ?? false) && super.isPointerAllowed(event);
}

class _SubtitleTouchDoubleTapRecognizer extends DoubleTapGestureRecognizer {
  late SubtitleTouchLookup touch;
  late VoidCallback? Function(Offset globalPosition) lookupAt;
  VoidCallback? _candidate;
  VoidCallback? _lookup;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    _candidate = null;
    final bool wanted =
        isTouchLikePointer(event.kind) &&
        switch (touch.trigger()) {
          VideoSubtitleLookupTrigger.tap => false,
          VideoSubtitleLookupTrigger.doubleTap => true,
          // 双击归播放器：在这里认下来只为不把它拆成两次「单击画面」。
          VideoSubtitleLookupTrigger.longPress => touch.onTap != null,
        };
    if (wanted) _candidate = lookupAt(event.position);
    return _candidate != null && super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (touch.trigger() == VideoSubtitleLookupTrigger.doubleTap) {
      _lookup = _candidate;
      touch.onLookupPointer?.call(event.pointer);
    } else {
      _lookup = null;
    }
    super.addAllowedPointer(event);
  }

  void runLookup() => _lookup?.call();
}

class _SubtitleTouchLongPressRecognizer extends LongPressGestureRecognizer {
  late SubtitleTouchLookup touch;
  late VoidCallback? Function(Offset globalPosition) lookupAt;
  VoidCallback? _candidate;
  VoidCallback? _lookup;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    _candidate =
        isTouchLikePointer(event.kind) &&
            touch.trigger() == VideoSubtitleLookupTrigger.longPress
        ? lookupAt(event.position)
        : null;
    return _candidate != null && super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (state == GestureRecognizerState.ready) _lookup = _candidate;
    super.addAllowedPointer(event);
  }

  void runLookup() {
    final int? pointer = primaryPointer;
    if (pointer != null) touch.onLookupPointer?.call(pointer);
    _lookup?.call();
  }
}
