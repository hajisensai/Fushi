import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';

/// 色块分区的标题（复习首页的牌组分区）：24 号 900 字重、收紧字距，读屏标为标题。
class FushiBlockSectionTitle extends StatelessWidget {
  const FushiBlockSectionTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    final TextStyle base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return Semantics(
      header: true,
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base.copyWith(
          fontSize: context.fushiType.headlineSmall.fontSize,
          fontWeight: FontWeight.w900,
          letterSpacing: -0.5,
          color: FushiDesignTokens.of(context).surfaces.onSurface,
        ),
      ),
    );
  }
}
