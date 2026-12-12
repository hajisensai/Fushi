/// 播放页「音乐设置」面板：与视频播放页（[VideoQuickSettingsSheet]）、有声书阅读器
/// 的书内设置同一机制——在播放界面里直接改本媒体的设置，不用退出去到全局设置。
///
/// 内容不另写一份：直接渲染设置页里「音乐」分类的同一份 [buildMusicDestination]
/// （唯一登记源）经 [resolveSettingsRenderer] 渲染，所以全局设置 › 音乐新增 / 修改的
/// 任何一行，这里自动同步出现。音乐设置全是全局偏好（无需播放器能力槽），改动经
/// 偏好仓库落盘、即时生效。
///
/// 外壳走 [showMusicFloatingPanel]（宽屏浮起卡片 / 窄屏底部弹层，与音效、音质、队列
/// 同一外壳）；设计系统分支在渲染器里（MD3 / Apple 玻璃）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/music/music_floating_panel.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:material_ui/material_ui.dart';

/// 打开音乐设置面板。[ref] 取自播放页，保证 [SettingsContext] 读到同一个 AppModel。
Future<void> showMusicSettingsPanel(
  BuildContext context, {
  required WidgetRef ref,
}) {
  return showMusicFloatingPanel(
    context: context,
    maxWidth: 640,
    height: (MediaQuery.sizeOf(context).height * 0.8)
        .clamp(360, 760)
        .toDouble(),
    scrollable: false,
    builder: (BuildContext _) => MusicSettingsPanel(ref: ref),
  );
}

class MusicSettingsPanel extends StatefulWidget {
  const MusicSettingsPanel({required this.ref, super.key});

  final WidgetRef ref;

  @override
  State<MusicSettingsPanel> createState() => _MusicSettingsPanelState();
}

class _MusicSettingsPanelState extends State<MusicSettingsPanel>
    with SettingsContextHost<MusicSettingsPanel> {
  @override
  Widget build(BuildContext context) {
    final SettingsContext settingsContext = createSettingsContext(
      ref: widget.ref,
    );
    final SettingsDestination destination = buildMusicDestination();
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SettingsRenderer renderer = resolveSettingsRenderer(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.gap * 2,
            tokens.spacing.gap * 1.5,
            tokens.spacing.gap * 2,
            tokens.spacing.gap / 2,
          ),
          child: Text(
            '${t.nav_music} · ${t.settings}',
            style: context.fushiType.titleLarge.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: renderer.buildDetailContent(
            settingsContext: settingsContext,
            destination: destination,
          ),
        ),
      ],
    );
  }
}
