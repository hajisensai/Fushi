import 'dart:ui' as ui;

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:material_ui/material_ui.dart';

/// 糊着缩小退场、从略小放大着变清楚进场（[progress] 0 = 看不见，1 = 静止）。静止时
/// 不挂任何图层。与设计系统无关，时长由调用方给。
class FushiBlurSwap extends StatelessWidget {
  const FushiBlurSwap({
    required this.progress,
    required this.child,
    super.key,
    this.sigma = 3.5,
    this.scale = 0.96,
  });

  final double progress;
  final double sigma;

  /// 看不见时缩到多小。
  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double p = FushiMotion.standard
        .transform(progress.clamp(0.0, 1.0))
        .clamp(0.0, 1.0);
    final double blur = sigma * (1 - p);
    return Opacity(
      opacity: p,
      // 只是画面在换，读屏的名字一直是同一个。
      alwaysIncludeSemantics: true,
      child: Transform.scale(
        scale: scale + (1 - scale) * p,
        child: ImageFiltered(
          enabled: blur > 0.05 && p > 0,
          imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: child,
        ),
      ),
    );
  }
}
