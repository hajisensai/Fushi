import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';

/// 正文 WebView 在 Flutter 手势竞技场里认领长按的时限。
///
/// Android 上平台视图赢下竞技场之前，手指的按下与移动都只存在 Flutter 这边，WebView
/// 一个事件也收不到（`_PlatformViewGestureRecognizer`）；认领之后才补发，网页自己的
/// 长按计时从那时才开始。所以用户要按住的总时长 = 这个时限 + 系统的长按时限：沿用
/// Flutter 默认的 [kLongPressTimeout]（500ms）就要按住将近一秒，提前松手被当成点按、
/// 提前挪动手指被当成拖动，看起来就是「长按选不了字」（BUG-536 弹窗、反馈 NOHiAfmVUx
/// 复习卡）。这里不需要与系统长按菜单对齐，只要明显长于点按。
const Duration kWebViewContentLongPressDuration = Duration(milliseconds: 250);

/// 显示可选文字的 WebView（查词弹窗、复习卡面）认领的手势：谁渲染谁吃手势。所有这类
/// WebView 都用这一份，不各自拼识别器。
///
/// 不声明时 Android 上退化成空集合：长按被祖先上的 Flutter 识别器赢走，拖动要等祖先
/// 识别器越过触摸阈值放弃后才补发给 WebView（滚动一顿一跳）。
/// - 长按：交给网页的原生选字，时限见 [kWebViewContentLongPressDuration]。
/// - 横向拖：扩展选区 / 页内手势脚本；祖先的横拖关窗（TODO-896）不抢正文区。
/// - 纵向拖（[claimsVerticalDrag]）：页面自己滚动时才认领；页面跟内容等高、由外层 Flutter
///   滚动时不认领，否则外层滚不动。
Set<Factory<OneSequenceGestureRecognizer>> webViewContentGestureRecognizers({
  required bool claimsVerticalDrag,
}) => <Factory<OneSequenceGestureRecognizer>>{
  Factory<LongPressGestureRecognizer>(
    () =>
        LongPressGestureRecognizer(duration: kWebViewContentLongPressDuration),
  ),
  Factory<HorizontalDragGestureRecognizer>(
    () => HorizontalDragGestureRecognizer(),
  ),
  if (claimsVerticalDrag)
    Factory<VerticalDragGestureRecognizer>(
      () => VerticalDragGestureRecognizer(),
    ),
};
