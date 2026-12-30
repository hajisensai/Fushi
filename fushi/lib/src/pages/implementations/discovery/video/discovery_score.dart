import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 评分：主题色星 + 加粗数字（热门特写与作品详情共用）。
class DiscoveryScore extends StatelessWidget {
  const DiscoveryScore({required this.score, super.key});

  final double score;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      FushiIcon(
        FushiIcons.filled(FushiIcons.star),
        size: 20,
        color: Theme.of(context).colorScheme.primary,
      ),
      const SizedBox(width: 4),
      Text(
        score.toStringAsFixed(1),
        style: context.fushiType.titleLargeEmphasized.tabular,
      ),
    ],
  );
}
