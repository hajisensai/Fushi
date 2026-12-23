import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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
    this.onTapPointer,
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

  /// 这根指针按在字上、单击不查词：它若是一次单击，稍后经 [onTap] 转交。宿主旁路
  /// Listener 不得在抬起时先把它当「单击画面」处理一遍。
  final ValueChanged<int>? onTapPointer;

  /// 这根指针归查词：宿主旁路 Listener 不得再拿它拼「双击画面」。
  final ValueChanged<int>? onLookupPointer;

  /// 这类指针的单击是不是查词。
  bool tapLooksUp(PointerDeviceKind kind) =>
      !isTouchLikePointer(kind) || trigger() == VideoSubtitleLookupTrigger.tap;
}

/// 整层一份的字幕查词手势（鼠标 / 触摸单击、触摸长按 / 双击）。
///
/// 识别器挂在本层，不挂在字框或字幕盒上：那些节点随字幕换句、消失而销毁，按住期间节点
/// 没了手势就跟着没了（外层长按倍速胜出），双击的两下落在相邻字框也拼不成一次。点中
/// 哪个字在**按下时**由 [lookupAt] 定下，之后不再依赖那个节点存在。
///
/// 只收命中路径经过 [SubtitleGlyphHitArea] 的指针，与「截断下层命中」严格同一判据；
/// 没有字幕在屏时不收任何指针。本层 translucent，自己不拦下层。
class SubtitleLookupGestureLayer extends StatefulWidget {
  const SubtitleLookupGestureLayer({
    required this.touch,
    required this.lookupAt,
    required this.child,
    super.key,
  });

  final SubtitleTouchLookup touch;

  /// 全局坐标处的「查这个字」动作；不在字上返回 null。
  final VoidCallback? Function(Offset globalPosition) lookupAt;

  final Widget child;

  @override
  State<SubtitleLookupGestureLayer> createState() =>
      _SubtitleLookupGestureLayerState();
}

class _SubtitleLookupGestureLayerState
    extends State<SubtitleLookupGestureLayer> {
  VoidCallback? _lookupAt(Offset globalPosition) =>
      _reachesGlyph(globalPosition) ? widget.lookupAt(globalPosition) : null;

  bool _reachesGlyph(Offset globalPosition) {
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final BoxHitTestResult result = BoxHitTestResult();
    box.hitTest(result, position: box.globalToLocal(globalPosition));
    return result.path.any(
      (HitTestEntry entry) => entry.target is _RenderSubtitleGlyphHitArea,
    );
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: <Type, GestureRecognizerFactory>{
        _SubtitleLookupTapRecognizer:
            GestureRecognizerFactoryWithHandlers<_SubtitleLookupTapRecognizer>(
              _SubtitleLookupTapRecognizer.new,
              (_SubtitleLookupTapRecognizer instance) => instance
                ..touch = widget.touch
                ..lookupAt = _lookupAt
                ..onTap = instance.runLookup,
            ),
        ...subtitleTouchLookupGestures(
          touch: widget.touch,
          lookupAt: _lookupAt,
        ),
      },
      child: widget.child,
    );
  }
}

/// 单击查词：鼠标恒是，触摸看 [SubtitleTouchLookup.trigger]。按下点不在字上就不收指针、
/// 不进竞技场，盖在下面的控制条 `onTap` 独占胜出（BUG-553）。
class _SubtitleLookupTapRecognizer extends TapGestureRecognizer {
  late SubtitleTouchLookup touch;
  late VoidCallback? Function(Offset globalPosition) lookupAt;
  VoidCallback? _candidate;
  VoidCallback? _lookup;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    _candidate = touch.tapLooksUp(event.kind) ? lookupAt(event.position) : null;
    if (_candidate == null) return false;
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (state == GestureRecognizerState.ready) _lookup = _candidate;
    super.addAllowedPointer(event);
  }

  void runLookup() => _lookup?.call();
}

/// 字的命中区（BUG-838）：命中字时**吸收**指针（[RenderBox.hitTest] 返回 true），父
/// [Stack] 就此止步，不再向下命中 media_kit 进度条。
///
/// 为何不能只靠手势竞技场：media_kit `MaterialSeekBar` 的 seek 走**裸** [Listener]，
/// 不参与竞技场，只要指针在命中路径上就触发——查词赢了竞技场也拦不住它，只能在更上层
/// 于命中阶段截断。
///
/// 只对 [hitTestChar] 为真的点吸收；字缝 / 空白 / 盒外返回 false，穿透到下层——进度条
/// seek、点画面唤起控制条一切照旧（BUG-198 / BUG-553）。
class SubtitleGlyphHitArea extends SingleChildRenderObjectWidget {
  const SubtitleGlyphHitArea({this.hitTestChar, super.child, super.key});

  /// 按**全局**坐标判定该点是否命中字；null = 整块都是字。
  final bool Function(Offset globalPosition)? hitTestChar;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSubtitleGlyphHitArea(hitTestChar);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderSubtitleGlyphHitArea).hitTestChar = hitTestChar;
  }
}

class _RenderSubtitleGlyphHitArea extends RenderProxyBox {
  _RenderSubtitleGlyphHitArea(this.hitTestChar);

  bool Function(Offset globalPosition)? hitTestChar;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    if (!(hitTestChar?.call(localToGlobal(position)) ?? true)) return false;
    hitTestChildren(result, position: position);
    result.add(BoxHitTestEntry(this, position));
    return true;
  }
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
            ..onAccepted = touch.onTapPointer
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
  ValueChanged<int>? onAccepted;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      (accepts?.call(event) ?? false) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    onAccepted?.call(event.pointer);
    super.addAllowedPointer(event);
  }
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
