import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 双击画面落在哪一块。
enum VideoDoubleTapZone { backward, center, forward }

/// 左右双击快进区各占画面宽度的可选百分比（拍板 3g6YdW5W91-rest）。中间剩下的是播放 / 暂停。
const List<int> kVideoDoubleTapZonePercents = <int>[15, 20, 25, 33];

/// 默认档：左右各三分之一（改成可选之前写死的分区）。
const int kVideoDoubleTapZoneDefaultPercent = 33;

/// 档位 → 每侧占画面宽度的比例。「33%」是「三分之一」的写法，按 1/3 算，老用户的分区
/// 一个像素都不变。
double videoDoubleTapZoneFraction(int percent) =>
    percent == 33 ? 1 / 3 : percent / 100;

/// 双击点 [dx]（画面本地坐标）落在哪一块。
VideoDoubleTapZone resolveVideoDoubleTapZone({
  required double dx,
  required double width,
  required int percent,
}) {
  final double side = width * videoDoubleTapZoneFraction(percent);
  if (dx < side) return VideoDoubleTapZone.backward;
  if (dx > width - side) return VideoDoubleTapZone.forward;
  return VideoDoubleTapZone.center;
}

/// 改「双击区域宽度」时在画面上把左右两块闪一下（平时不显示）。
///
/// 纯提示层、不拦指针；与设计系统无关（只是两块半透明主题色，没有控件外观）。
/// [percent] 变了才闪，首次挂载、其它设置变化都不闪。
class VideoDoubleTapZoneFlash extends StatefulWidget {
  const VideoDoubleTapZoneFlash({
    super.key,
    required this.percent,
    required this.color,
  });

  final int percent;
  final Color color;

  /// 淡入之后停留多久再淡出（够看清范围）。
  static const Duration hold = Duration(milliseconds: 900);

  @override
  State<VideoDoubleTapZoneFlash> createState() =>
      _VideoDoubleTapZoneFlashState();
}

class _VideoDoubleTapZoneFlashState extends State<VideoDoubleTapZoneFlash>
    with StateResourceScope<VideoDoubleTapZoneFlash> {
  bool _shown = false;

  @override
  void didUpdateWidget(covariant VideoDoubleTapZoneFlash oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.percent == widget.percent) return;
    _shown = true;
    ownTimer(
      Timer(VideoDoubleTapZoneFlash.hold, () {
        if (mounted) setState(() => _shown = false);
      }),
      slot: 'hide',
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget block = FractionallySizedBox(
      widthFactor: videoDoubleTapZoneFraction(widget.percent),
      heightFactor: 1,
      child: ColoredBox(color: widget.color),
    );
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.standard,
        child: Stack(
          children: <Widget>[
            Align(alignment: Alignment.centerLeft, child: block),
            Align(alignment: Alignment.centerRight, child: block),
          ],
        ),
      ),
    );
  }
}
