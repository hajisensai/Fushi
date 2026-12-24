/// 播放页「音乐设置」面板：与视频播放页（[VideoQuickSettingsSheet]）、有声书阅读器
/// 的书内设置同一机制——在播放界面里直接改本媒体的设置，不用退出去到全局设置。
///
/// 内容不另写一份：直接渲染设置页里「音乐」分类的同一份 [buildMusicDestination]
/// （唯一登记源）经 [resolveSettingsRenderer] 渲染，所以全局设置 › 音乐新增 / 修改的
/// 任何一行，这里自动同步出现。音乐设置全是全局偏好（无需播放器能力槽），改动经
/// 偏好仓库落盘、即时生效。
///
/// 这里只有正文；外壳与页签在歌词页的播放设置面板（[showMusicPlayerSettingsPanel]，
/// music_lyrics_display_sheet.dart），与「歌词」页并排。设计系统分支在渲染器里。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music.dart';
import 'package:material_ui/material_ui.dart';

/// 「音乐」分类的正文（自己滚动，放在定高的壳里）。[ref] 取自播放页，保证 [SettingsContext]
/// 读到同一个 AppModel。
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
    return resolveSettingsRenderer(context).buildDetailContent(
      settingsContext: createSettingsContext(ref: widget.ref),
      destination: buildMusicDestination(),
    );
  }
}
