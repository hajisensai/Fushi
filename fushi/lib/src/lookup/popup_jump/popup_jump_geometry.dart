/// 弹窗跳转条摆在哪：全是纯函数，坐标系与弹窗卡片同一个 Stack。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';

/// 跳转条与卡片的间距。
const double kPopupJumpGap = 8;

/// 跳转条与被查的词至少隔开这么多。
const double kPopupJumpSelectionClearance = 4;

/// 跳转条离屏幕边（安全区）至少这么多。
const double kPopupJumpScreenMargin = 2;

enum PopupJumpSide {
  left,
  right,
  above,
  below;

  /// 竖着排（卡片左右两侧）。
  bool get vertical => this == left || this == right;
}

/// 一个方向上的尺寸：[thickness] 垂直于排列方向，[length] 沿排列方向；放不下时最多缩到
/// [minLength]（相等 = 不能缩）。
@immutable
class PopupJumpExtent {
  const PopupJumpExtent({
    required this.thickness,
    required this.length,
    required this.minLength,
  });

  final double thickness;
  final double length;
  final double minLength;
}

/// 各部件的尺寸（已乘界面大小和用户调的大小）；画的时候和算位置的时候读同一份。
@immutable
class PopupJumpMetrics {
  const PopupJumpMetrics({
    required this.touch,
    this.scale = 1,
    double? touchScale,
  }) : touchScale = touchScale ?? scale;

  factory PopupJumpMetrics.of(PopupJumpConfig config) {
    final double ui = config.scale.isFinite && config.scale > 0
        ? config.scale
        : 1;
    return PopupJumpMetrics(
      touch: config.touch,
      scale: ui * config.size,
      touchScale: ui * math.max(1, config.size),
    );
  }

  final bool touch;
  final double scale;

  /// 触屏点按区的倍率：字和图标调小时它不跟着缩。
  final double touchScale;

  double _hit(double mouse) => touch ? 48 * touchScale : mouse * scale;

  /// 底板沿排列方向两头的留白。
  double get padding => 4 * scale;

  // ── 竖条 ──
  double get barThickness => _hit(44);
  double get barArrow => _hit(36);
  double get barLabel => _hit(40);

  /// 两块胶囊之间的空。
  double get barSeparator => 8 * scale;

  // ── 书签 ──
  double get tabsThickness => 84 * scale;
  double get tabsRowHeight => _hit(36);

  /// 竖排时一张书签占的高（含 2 的间隔）；书签本身在桌面上约 30 高。
  double get tabExtent => _hit(32);

  /// 横排时一张书签占的宽。
  double get tabWidth => 84 * scale;
  double get tabsArrow => _hit(26);
  double get tabsLabel => _hit(44);
  double get tabsLabelVertical => _hit(26);
  double get tabsMore => _hit(30);

  /// 书签里一段的长度。
  double tabsSegmentLength(
    PopupJumpSegment segment, {
    required bool vertical,
    required int tabs,
  }) => switch (segment) {
    PopupJumpSegment.dictionaries => tabs * (vertical ? tabExtent : tabWidth),
    PopupJumpSegment.entries =>
      tabsArrow * 2 + (vertical ? tabsLabelVertical : tabsLabel),
    PopupJumpSegment.ends => tabsMore,
  };

  double barSegmentLength(PopupJumpSegment segment) =>
      segment == PopupJumpSegment.ends ? barArrow * 2 : barArrow * 2 + barLabel;

  PopupJumpExtent extent({
    required PopupNavDisplay display,
    required List<PopupJumpSegment> segments,
    required int tabs,
    required bool vertical,
  }) {
    if (display != PopupNavDisplay.tabs) {
      // 每段各是一块胶囊，各有自己的留白。
      double length = barSeparator * (segments.length - 1);
      for (final PopupJumpSegment segment in segments) {
        length += padding * 2 + barSegmentLength(segment);
      }
      return PopupJumpExtent(
        thickness: barThickness,
        length: length,
        minLength: length,
      );
    }
    double length = padding * 2;
    double minLength = padding * 2;
    for (final PopupJumpSegment segment in segments) {
      length += tabsSegmentLength(segment, vertical: vertical, tabs: tabs);
      // 书签列可以滚，至少露出两张半。
      minLength += segment == PopupJumpSegment.dictionaries
          ? math.min<double>(tabs.toDouble(), 2.5) *
                (vertical ? tabExtent : tabWidth)
          : tabsSegmentLength(segment, vertical: vertical, tabs: tabs);
    }
    return PopupJumpExtent(
      thickness: vertical ? tabsThickness : tabsRowHeight,
      length: length,
      minLength: minLength,
    );
  }
}

/// 摆好的位置。
@immutable
class PopupJumpPlacement {
  const PopupJumpPlacement({
    required this.side,
    required this.rect,
    this.travel = 0,
  });

  final PopupJumpSide side;
  final Rect rect;

  /// 竖排时上下位置从 0% 到 100% 走多远；0 = 没有可拖的余地。
  final double travel;

  @override
  bool operator ==(Object other) =>
      other is PopupJumpPlacement &&
      other.side == side &&
      other.rect == rect &&
      other.travel == travel;

  @override
  int get hashCode => Object.hash(side, rect, travel);

  @override
  String toString() => 'PopupJumpPlacement($side, $rect, travel: $travel)';
}

/// 按用户调的大小摆；调大到哪面都放不下就逐档缩回 100%，再放不下才是 null。画的时候要用
/// 返回的 config 画，尺寸才和位置对得上。
({PopupJumpConfig config, PopupJumpPlacement placement})? fitPopupJump(
  PopupJumpConfig config,
  PopupJumpPlacement? Function(PopupJumpConfig config) place,
) {
  for (double size = config.size; ; size = math.max(1, size - 0.1)) {
    final PopupJumpConfig fitted = config.withSize(size);
    final PopupJumpPlacement? placement = place(fitted);
    if (placement != null) return (config: fitted, placement: placement);
    if (size <= 1) return null;
  }
}

/// [segments] 为空或四面都放不下时返回 null，由网页在正文上方自己留一行。
///
/// 依次试：首选侧 → 另一侧 → 卡片上 / 下沿外（先试背着被查的词的那一边）。[safe] 是能画的
/// 区域（屏幕去掉安全区、宿主预留和软键盘）；[card] 是键盘避让后的卡片。竖排时 [position]
/// （0..1）在卡片高度里取位置，条比卡片长时在「底对齐」与「顶对齐」之间取。碰到 [selection]
/// 就沿排列方向让开，让不开就换一面。
PopupJumpPlacement? resolvePopupJumpPlacement({
  required Rect card,
  required Rect safe,
  required Rect? selection,
  required bool left,
  required double position,
  required PopupJumpExtent vertical,
  required PopupJumpExtent horizontal,
}) {
  final Rect area = safe.deflate(
    math.min(kPopupJumpScreenMargin, math.max(0, safe.shortestSide / 2)),
  );
  final Rect? word =
      selection == null ||
          selection.isEmpty ||
          !selection.isFinite ||
          !selection.overlaps(safe)
      ? null
      : selection.inflate(kPopupJumpSelectionClearance);
  final bool wordAbove = word != null && word.center.dy < card.center.dy;
  final List<PopupJumpSide> order = <PopupJumpSide>[
    if (left) ...<PopupJumpSide>[PopupJumpSide.left, PopupJumpSide.right],
    if (!left) ...<PopupJumpSide>[PopupJumpSide.right, PopupJumpSide.left],
    if (wordAbove) ...<PopupJumpSide>[PopupJumpSide.below, PopupJumpSide.above],
    if (!wordAbove) ...<PopupJumpSide>[
      PopupJumpSide.above,
      PopupJumpSide.below,
    ],
  ];
  for (final PopupJumpSide side in order) {
    final PopupJumpPlacement? placed = side.vertical
        ? _placeBeside(card, area, word, side, position, vertical)
        : _placeAlong(card, area, word, side, left, horizontal);
    if (placed != null) return placed;
  }
  return null;
}

/// 卡片让位后至少还剩这么高；再矮就不让，由网页在正文上方自己留一行。
const double kPopupJumpMinCardHeight = 160;

/// 四面都放不下跳转条时，卡片在背着 [selection] 的那一头让出一条。返回让位后的卡片；本来就放得下、
/// 或者让不出来，都原样返回 [card]。
///
/// [fits] = 卡片是这个矩形时跳转条有没有地方；[thickness] 是横排时的厚度。只按「可能画多长」判、不看
/// 网页此刻报没报状态，所以结果回来前后卡片高度不跳。
Rect yieldPopupJumpCard({
  required Rect card,
  required Rect safe,
  required Rect? selection,
  required double thickness,
  required bool Function(Rect card) fits,
}) {
  if (fits(card)) return card;
  final double need = kPopupJumpScreenMargin + thickness + kPopupJumpGap;
  final Rect below = Rect.fromLTRB(
    card.left,
    card.top,
    card.right,
    math.min(card.bottom, safe.bottom - need),
  );
  final Rect above = Rect.fromLTRB(
    card.left,
    math.max(card.top, safe.top + need),
    card.right,
    card.bottom,
  );
  final bool wordAbove =
      selection != null && selection.center.dy < card.center.dy;
  for (final Rect less
      in wordAbove ? <Rect>[below, above] : <Rect>[above, below]) {
    if (less.height >= kPopupJumpMinCardHeight && fits(less)) return less;
  }
  return card;
}

PopupJumpPlacement? _placeBeside(
  Rect card,
  Rect area,
  Rect? word,
  PopupJumpSide side,
  double position,
  PopupJumpExtent extent,
) {
  final double x = side == PopupJumpSide.right
      ? card.right + kPopupJumpGap
      : card.left - kPopupJumpGap - extent.thickness;
  if (x < area.left || x + extent.thickness > area.right) return null;
  // 能缩的条不长过卡片（卡片太矮时以最短长度为准）；不能缩的条原样。
  final double wanted = math.min(
    extent.length,
    math.max(card.height, extent.minLength),
  );
  final ({double min, double max})? blocked =
      word != null && word.left < x + extent.thickness && word.right > x
      ? (min: word.top, max: word.bottom)
      : null;
  final double? length = _fitLength(
    wanted: wanted,
    minLength: extent.minLength,
    min: area.top,
    max: area.bottom,
    blocked: blocked,
  );
  if (length == null) return null;
  double lo = math.min(card.top, card.bottom - length);
  double hi = math.max(card.top, card.bottom - length);
  final double last = area.bottom - length;
  lo = lo.clamp(area.top, last);
  hi = hi.clamp(area.top, last);
  final double start = _clearOf(
    lo + (hi - lo) * position.clamp(0.0, 1.0),
    length: length,
    min: area.top,
    max: area.bottom,
    blocked: blocked,
  );
  // 让开选区后已经离开卡片那一段的，不算放在卡片旁边。
  if (start >= card.bottom || start + length <= card.top) return null;
  return PopupJumpPlacement(
    side: side,
    rect: Rect.fromLTWH(x, start, extent.thickness, length),
    travel: hi - lo,
  );
}

PopupJumpPlacement? _placeAlong(
  Rect card,
  Rect area,
  Rect? word,
  PopupJumpSide side,
  bool left,
  PopupJumpExtent extent,
) {
  final double y = side == PopupJumpSide.below
      ? card.bottom + kPopupJumpGap
      : card.top - kPopupJumpGap - extent.thickness;
  if (y < area.top || y + extent.thickness > area.bottom) return null;
  final ({double min, double max})? blocked =
      word != null && word.top < y + extent.thickness && word.bottom > y
      ? (min: word.left, max: word.right)
      : null;
  final double? length = _fitLength(
    wanted: math.min(extent.length, math.max(card.width, extent.minLength)),
    minLength: extent.minLength,
    min: area.left,
    max: area.right,
    blocked: blocked,
  );
  if (length == null) return null;
  final double start = _clearOf(
    (left ? card.left : card.right - length).clamp(
      area.left,
      area.right - length,
    ),
    length: length,
    min: area.left,
    max: area.right,
    blocked: blocked,
  );
  if (start >= card.right || start + length <= card.left) return null;
  return PopupJumpPlacement(
    side: side,
    rect: Rect.fromLTWH(start, y, length, extent.thickness),
  );
}

/// [min]..[max] 里去掉 [blocked] 之后放得下的长度：尽量 [wanted]，最少 [minLength]，
/// 再少就是放不下（null）。
double? _fitLength({
  required double wanted,
  required double minLength,
  required double min,
  required double max,
  required ({double min, double max})? blocked,
}) {
  final double room = blocked == null
      ? max - min
      : math.max(
          math.min(blocked.min, max) - min,
          max - math.max(blocked.max, min),
        );
  return room < minLength ? null : math.min(wanted, room);
}

/// 离 [start] 最近、又不碰 [blocked] 的起点；调用前 [_fitLength] 已保证至少有一边放得下。
double _clearOf(
  double start, {
  required double length,
  required double min,
  required double max,
  required ({double min, double max})? blocked,
}) {
  if (blocked == null ||
      start + length <= blocked.min ||
      start >= blocked.max) {
    return start;
  }
  final double before = blocked.min - length;
  final double after = blocked.max;
  final bool beforeFits = before >= min;
  final bool afterFits = after + length <= max;
  if (beforeFits && afterFits) {
    return start - before <= after - start ? before : after;
  }
  return beforeFits ? before : after;
}
