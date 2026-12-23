/// 歌词页快捷面板（设计稿 lyrics_settings.html B 节，用户 2026-12-10 拍板）。
///
/// 两个面板，都是设置 › 音乐 › 歌词那一页的**投影**（settings_schema_music_lyrics.dart），
/// 行对象就是设置页声明的那一份、经同一个设置渲染器画出来，不另写一套开关：
/// - 「歌词显示」（歌词页顶栏）：翻译 / 罗马音 / 注音 / 字号 / 非当前行 / 背景，加上这首歌
///   的整首偏移（原来在主控件下方那一排的「偏移 ±」挪到这里）和「全部歌词设置…」；
/// - 「动画设置」（全屏歌词动画的悬停条）：「全屏动画」页签的全部分组 +「全部歌词设置…」。
///
/// 外壳是播放页的浮层（[showMusicFloatingPanel]）：横屏靠右浮动、遮罩很淡，改了直接看到
/// 歌词变化；竖屏是底部半屏。当前这首有哪些副行（翻译 / 罗马音 / 注音）由
/// [MusicLyricsExtrasScope] 交给那三行的说明，面板开着时切歌也跟着变。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/pages/implementations/music/music_floating_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_extras.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

export 'package:fushi/src/pages/implementations/music/music_lyrics_extras.dart'
    show MusicLyricsExtras;

/// 整首偏移的一档（毫秒）。
const int kMusicLyricsOffsetStepMs = 100;

/// 当前这首的整首偏移：歌词页持有值与写入（写库 + 循环区间跟随），面板只读写这个接口。
class MusicLyricsOffsetControl {
  const MusicLyricsOffsetControl({required this.offsetMs, required this.nudge});

  /// 当前偏移（正 = 歌词提前）。
  final ValueListenable<int> offsetMs;

  /// 按 [deltaMs] 调整并落库。
  final void Function(int deltaMs) nudge;
}

/// 快捷面板宽度上限（横屏靠右浮动时）。
const double _kPanelMaxWidth = 380;

/// 打开歌词显示快捷面板。[extras] 是歌词页持有的「当前这首有哪些副行」；[offset] 为
/// null 时（没有同步歌词，偏移无意义）不出偏移行。
Future<void> showMusicLyricsDisplaySheet(
  BuildContext context, {
  required ValueListenable<MusicLyricsExtras> extras,
  MusicLyricsOffsetControl? offset,
}) => _showQuickPanel(
  context,
  child: MusicLyricsExtrasScope(
    extras: extras,
    child: MusicLyricsQuickPanel(
      key: const ValueKey<String>('music_lyrics_quick_panel'),
      title: t.music_lyrics_display_title,
      sections: () => <SettingsSection>[
        SettingsSection(
          items: <SettingsItem>[
            ...musicLyricsQuickItems(kMusicLyricsQuickItemIds),
            ?_offsetItem(offset),
          ],
        ),
      ],
      offset: offset,
    ),
  ),
);

/// 只对音乐起作用的动画设置行：有声书自己记样式与随机，也没有 AI 主题和整首音频分析。
const Set<String> kMusicOnlyVisualizerItemIds = <String>{
  'music.visualizer_mode',
  'music.visualizer_random',
  'music.visualizer_ai_theme_auto',
  'music.visualizer_models',
};

/// 打开全屏歌词动画的快捷面板（「全屏动画」页签的投影）。[omit] 是不列出的行 id。
Future<void> showMusicVisualizerQuickPanel(
  BuildContext context, {
  Set<String> omit = const <String>{},
}) => _showQuickPanel(
  context,
  child: MusicLyricsQuickPanel(
    key: const ValueKey<String>('music_visualizer_quick_panel'),
    title: t.music_visualizer_settings,
    sections: () => <SettingsSection>[
      for (final SettingsSection s in musicLyricsTabSections(
        kMusicLyricsVisualizerTab,
      ))
        s.withItems(<SettingsItem>[
          for (final SettingsItem item in s.items)
            if (!omit.contains(item.id)) item,
        ]),
    ],
  ),
);

Future<void> _showQuickPanel(BuildContext context, {required Widget child}) {
  final double height = MediaQuery.sizeOf(context).height;
  return showMusicFloatingPanel(
    context: context,
    maxWidth: _kPanelMaxWidth,
    // 横屏靠右浮动，不挡住居中 / 偏左的歌词列。
    alignment: AlignmentDirectional.centerEnd,
    margin: const EdgeInsets.fromLTRB(24, 72, 16, 16),
    builder: (BuildContext _) => musicFloatingPanelFloats(context)
        ? child
        // 竖屏：底部半屏。
        : ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height * 0.55),
            child: SingleChildScrollView(child: child),
          ),
  );
}

/// 偏移行：本面板自己的行（偏移是这首歌的页面状态，不是设置），与投影行同一个渲染器。
SettingsItem? _offsetItem(MusicLyricsOffsetControl? offset) {
  if (offset == null) return null;
  return SettingsStepperItem(
    id: 'music.lyrics_offset',
    title: t.music_lyrics_offset_title,
    subtitle: t.music_lyrics_offset_hint,
    icon: FushiIcons.timer,
    value: (SettingsContext _) => offset.offsetMs.value.toDouble(),
    step: kMusicLyricsOffsetStepMs.toDouble(),
    min: -600000,
    max: 600000,
    format: (double v) => '${v.round()} ms',
    onChanged: (SettingsContext _, double v) =>
        offset.nudge(v.round() - offset.offsetMs.value),
  );
}

/// 面板本体：标题 + 投影分组 +「全部歌词设置…」。行值永远取偏好仓库的当前值（设置页
/// 同时改也会跟上）。
class MusicLyricsQuickPanel extends ConsumerStatefulWidget {
  const MusicLyricsQuickPanel({
    required this.title,
    required this.sections,
    this.offset,
    super.key,
  });

  final String title;

  /// 投影出的分组（每次 build 现取：schema 行是缓存外的新实例，值闭包读当前偏好）。
  final List<SettingsSection> Function() sections;
  final MusicLyricsOffsetControl? offset;

  @override
  ConsumerState<MusicLyricsQuickPanel> createState() =>
      _MusicLyricsQuickPanelState();
}

class _MusicLyricsQuickPanelState extends ConsumerState<MusicLyricsQuickPanel>
    with SettingsContextHost<MusicLyricsQuickPanel> {
  @override
  Widget build(BuildContext context) {
    final SettingsContext settingsContext = createSettingsContext(ref: ref);
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[
        ref.watch(preferencesRepositoryProvider),
        widget.offset?.offsetMs,
      ]),
      builder: (BuildContext context, Widget? _) =>
          _build(context, settingsContext),
    );
  }

  Widget _build(BuildContext context, SettingsContext settingsContext) {
    final SettingsDestination page = SettingsDestination(
      id: SettingsDestinationId.music,
      title: widget.title,
      icon: FushiIcons.lyrics,
      sections: <SettingsSection>[
        ...widget.sections(),
        SettingsSection(
          items: <SettingsItem>[
            SettingsNavigationItem(
              id: 'music.lyrics_all_settings',
              title: t.music_lyrics_all_settings,
              icon: FushiIcons.settings,
              showIcon: true,
              onTap: _openAllSettings,
            ),
          ],
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.title,
                  style: context.fushiType.titleLarge.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              FushiIconButtonControl(
                key: const ValueKey<String>('music_lyrics_display_close'),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const FushiIcon(FushiIcons.close),
                onPressed: () => unawaited(Navigator.of(context).maybePop()),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: resolveSettingsRenderer(context).buildDetailContent(
              settingsContext: settingsContext,
              destination: page,
              shrinkWrap: true,
              insetHorizontally: false,
            ),
          ),
        ],
      ),
    );
  }

  /// 关掉面板，再推入完整的歌词设置页（同一个导航栈）。
  void _openAllSettings(SettingsContext c) {
    final NavigatorState navigator = Navigator.of(context);
    navigator.pop();
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (BuildContext _) =>
              const SettingsDetailPage.subPage(buildMusicLyricsDestination),
        ),
      ),
    );
  }
}
