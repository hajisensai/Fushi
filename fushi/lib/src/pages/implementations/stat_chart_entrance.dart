import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 图表进场动画（2026-10 统计中心重设计）：把 0→1 的进度喂给 [builder]，柱高 /
/// 环弧随之长满。时长取 [FushiMotion.long]、曲线 [FushiMotion.enter]——两套设计
/// 系统共用；墨水屏 / 系统「减弱动态效果」下 [fushiMotionDuration] 归零，图表
/// 直接画满。[replayKey] 变化时重播一次。
class StatChartEntrance extends StatelessWidget {
  const StatChartEntrance({
    required this.replayKey,
    required this.builder,
    super.key,
  });

  final Object replayKey;
  final Widget Function(BuildContext context, double progress) builder;

  @override
  Widget build(BuildContext context) {
    final Duration duration = fushiMotionDuration(context, FushiMotion.long);
    return TweenAnimationBuilder<double>(
      key: ValueKey<Object>(replayKey),
      tween: Tween<double>(begin: duration == Duration.zero ? 1 : 0, end: 1),
      duration: duration,
      curve: FushiMotion.enter,
      builder: (BuildContext context, double value, Widget? _) =>
          builder(context, value),
    );
  }
}
