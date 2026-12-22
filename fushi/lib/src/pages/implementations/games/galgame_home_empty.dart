import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 游戏首页空库态（BUG-4992）：与书架 / 视频库同一个共享空态
/// [FushiPlaceholderMessage]（MD3 饱和色块图标弹入 / Apple
/// ContentUnavailableView 式无底居中），在剩余空间里上下左右居中，不再是一张
/// 被拉满整列高度的窄卡。文案 =「还没有游戏」+ 拖放 .exe 提示；主按钮「导入
/// 游戏」、次按钮「去发现」。整块经 [FushiStaggeredEntrance] 进场（调用方包
/// [FushiEntranceScope]），两套设计系统同一条进场。[onDiscover] 为 null
/// （`externalDiscovery` 门控不可用）时不画「去发现」。
class GalgameHomeEmpty extends StatelessWidget {
  const GalgameHomeEmpty({
    required this.onImport,
    required this.onDiscover,
    super.key,
  });

  /// 空态主按钮的 key（测试按它找「导入游戏」）。
  static const Key importKey = ValueKey<String>('galgame-home-empty-import');

  /// 空态次按钮的 key（测试按它找「去发现」）。
  static const Key discoverKey = ValueKey<String>(
    'galgame-home-empty-discover',
  );

  final VoidCallback onImport;
  final VoidCallback? onDiscover;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiStaggeredEntrance(
      index: 0,
      child: FushiPlaceholderMessage(
        icon: FushiIcons.games,
        message: t.game_empty,
        detail: t.game_import_drop_hint,
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiFilledButton.icon(
              key: importKey,
              onPressed: onImport,
              icon: const FushiIcon(FushiIcons.libraryAdd),
              label: Text(t.game_home_import_games),
            ),
            if (onDiscover != null)
              FushiFilledButton.tonalIcon(
                key: discoverKey,
                onPressed: onDiscover,
                icon: const FushiIcon(FushiIcons.travelExplore),
                label: Text(t.game_home_go_discover),
              ),
          ],
        ),
      ),
    );
  }
}
