/// 播放界面的两个设置面板。都是一个入口、一个面板、按页签分（[MusicTabbedPanel]），改了
/// 立即作用在背后的真画面上，不再叠第二层弹窗、没有「确定」：
///
/// - 播放设置（歌词页顶栏「设置」，[showMusicPlayerSettingsPanel]）：「歌词」= 翻译 / 罗马音 /
///   注音 / 字号 / 非当前行 / 背景 + 这首歌的整首偏移；「音乐」= 设置 › 音乐 整个分类。
/// - 动画设置（全屏歌词动画的悬停条，[showMusicVisualizerPanel]）：「样式」= 随机 + 样式网格；
///   「调整」= 当前样式与它的背景的参数；「动画」= AI 主题 + 强度 / 背景 / 字号；「字幕」。
///
/// 除样式网格与参数外都是设置 › 音乐 › 歌词那一页的**投影**（settings_schema_music_lyrics.dart），
/// 行对象就是设置页声明的那一份、经同一个设置渲染器画出来，不另写一套开关。
///
/// 外壳是播放页的浮层（[showMusicFloatingPanel]）：横屏靠右浮动、遮罩很淡，竖屏是底部弹层。
/// 当前这首有哪些副行（翻译 / 罗马音 / 注音）由 [MusicLyricsExtrasScope] 交给那三行的说明，
/// 面板开着时切歌也跟着变。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_sheet.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_floating_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_extras.dart';
import 'package:fushi/src/pages/implementations/music/music_settings_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_tabbed_panel.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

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

/// 面板宽度上限（横屏靠右浮动时）；样式网格在这个宽度下是两列。
const double _kPanelMaxWidth = 420;

/// 横屏浮动时离窗口四边的距离：靠右、让开右上角的工具栏，不挡居中 / 偏左的歌词。
const EdgeInsets _kPanelMargin = EdgeInsets.fromLTRB(24, 72, 16, 16);

/// 打开歌词页的播放设置面板。[extras] 是歌词页持有的「当前这首有哪些副行」，[offset] 为
/// null 时（没有同步歌词，偏移无意义）不出偏移行；[hasLyrics] 为假时没有「歌词」页。
/// [ref] 取自播放页，保证 [SettingsContext] 读到同一个 AppModel。
Future<void> showMusicPlayerSettingsPanel(
  BuildContext context, {
  required WidgetRef ref,
  required ValueListenable<MusicLyricsExtras> extras,
  required bool hasLyrics,
  MusicLyricsOffsetControl? offset,
}) => _showPanel(
  context,
  child: MusicLyricsExtrasScope(
    extras: extras,
    child: MusicTabbedPanel(
      key: const ValueKey<String>('music_player_settings_panel'),
      title: t.settings,
      tabs: <MusicPanelTab>[
        if (hasLyrics)
          MusicPanelTab(
            id: 'lyrics',
            label: t.music_lyrics_title,
            builder: (BuildContext _, ValueChanged<String> _) =>
                MusicLyricsSettingsBody(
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
        MusicPanelTab(
          id: 'music',
          label: t.nav_music,
          builder: (BuildContext _, ValueChanged<String> _) =>
              MusicSettingsPanel(ref: ref),
        ),
      ],
    ),
  ),
);

/// 动画设置面板里的「正在用哪个样式」：音乐与有声书各记各的样式与随机开关。
class MusicVisualizerStyleBinding {
  const MusicVisualizerStyleBinding({
    required this.changes,
    required this.mode,
    required this.random,
    required this.setMode,
    required this.setRandom,
  });

  /// [mode] / [random] 可能变了的通知（换歌、改偏好）；面板只在两者真的变了时重建。
  final Listenable changes;

  /// 画面上正在用的样式（开了随机时是本首抽中的那个）。
  final LyricVisualizerMode Function() mode;
  final bool Function() random;
  final Future<void> Function(LyricVisualizerMode mode) setMode;
  final Future<void> Function(bool random) setRandom;
}

/// 「样式」页已经有的两行，不在「动画」页重复列。
const Set<String> _kStyleTabItemIds = <String>{
  'music.visualizer_mode',
  'music.visualizer_random',
};

/// 只对音乐起作用的动画设置行：有声书没有 AI 主题和整首音频分析。
const Set<String> kMusicOnlyVisualizerItemIds = <String>{
  'music.visualizer_ai_theme_auto',
  'music.visualizer_models',
};

/// 打开全屏歌词动画的设置面板。[aiTheme] 可用时「动画」页带本首的 AI 主题；[omit] 是不
/// 列出的设置行 id。
Future<void> showMusicVisualizerPanel(
  BuildContext context, {
  required MusicVisualizerStyleBinding style,
  LyricVisualizerAiThemeController? aiTheme,
  Set<String> omit = const <String>{},
}) => _showPanel(
  context,
  // 竖屏只占半屏多一点，上面露出正在变的画面。
  sheetHeightFactor: 0.55,
  child: MusicVisualizerPanel(style: style, aiTheme: aiTheme, omit: omit),
);

Future<void> _showPanel(
  BuildContext context, {
  required Widget child,
  double sheetHeightFactor = 0.75,
}) => showMusicFloatingPanel(
  context: context,
  maxWidth: _kPanelMaxWidth,
  alignment: AlignmentDirectional.centerEnd,
  margin: _kPanelMargin,
  // 定高：换页签时面板不跳。
  height: math.min(
    math.max(0, MediaQuery.sizeOf(context).height - _kPanelMargin.vertical),
    760,
  ),
  scrollable: false,
  sheetHeightFactor: sheetHeightFactor,
  builder: (BuildContext _) => child,
);

/// 动画设置面板本体。
class MusicVisualizerPanel extends ConsumerStatefulWidget {
  const MusicVisualizerPanel({
    required this.style,
    this.aiTheme,
    this.omit = const <String>{},
    super.key,
  });

  final MusicVisualizerStyleBinding style;
  final LyricVisualizerAiThemeController? aiTheme;
  final Set<String> omit;

  @override
  ConsumerState<MusicVisualizerPanel> createState() =>
      _MusicVisualizerPanelState();
}

class _MusicVisualizerPanelState extends ConsumerState<MusicVisualizerPanel>
    with StateResourceScope<MusicVisualizerPanel> {
  late LyricVisualizerMode _mode = widget.style.mode();
  late bool _random = widget.style.random();

  @override
  void initState() {
    super.initState();
    listenTo(widget.style.changes, _onStyleChanged);
  }

  void _onStyleChanged() {
    if (!mounted) return;
    final LyricVisualizerMode mode = widget.style.mode();
    final bool random = widget.style.random();
    if (mode == _mode && random == _random) return;
    setState(() {
      _mode = mode;
      _random = random;
    });
  }

  /// 指定了一张就是不要随机了，否则点了画面不变。
  Future<void> _pick(LyricVisualizerMode mode) async {
    if (widget.style.random()) await widget.style.setRandom(false);
    await widget.style.setMode(mode);
    _onStyleChanged();
  }

  Future<void> _setRandom(bool random) async {
    await widget.style.setRandom(random);
    _onStyleChanged();
  }

  @override
  Widget build(BuildContext context) {
    final PreferencesRepository prefs = ref.watch(
      preferencesRepositoryProvider,
    );
    return ListenableBuilder(
      listenable: prefs,
      builder: (BuildContext context, Widget? _) => _build(prefs),
    );
  }

  Widget _build(PreferencesRepository prefs) {
    final Map<String, Map<String, Object?>> tunings =
        prefs.musicVisualizerTunings;
    final String? backgroundId = prefs.musicVisualizerBackground;
    final ({
      LyricVisualizerEntry? style,
      LyricVisualizerBackgroundEntry? background,
    })
    targets = lyricVisualizerTuningTargets(
      mode: _mode,
      tunings: tunings,
      backgroundId: backgroundId,
    );
    final bool tunable = targets.style != null || targets.background != null;
    return MusicTabbedPanel(
      key: const ValueKey<String>('music_visualizer_panel'),
      title: t.music_visualizer_settings,
      tabs: <MusicPanelTab>[
        MusicPanelTab(
          id: 'style',
          label: t.music_visualizer_tab_style,
          builder: (BuildContext _, ValueChanged<String> goTo) =>
              LyricVisualizerStylePage(
                current: _mode,
                random: _random,
                onPick: (LyricVisualizerMode m) => unawaited(_pick(m)),
                onRandomChanged: (bool v) => unawaited(_setRandom(v)),
                onTune: tunable ? () => goTo('tuning') : null,
              ),
        ),
        if (tunable)
          MusicPanelTab(
            id: 'tuning',
            label: t.music_visualizer_tab_tuning,
            builder: (BuildContext _, ValueChanged<String> _) =>
                LyricVisualizerTuningPage(
                  mode: _mode,
                  tunings: tunings,
                  backgroundId: backgroundId,
                  onChanged: (String key, Map<String, Object?> values) =>
                      unawaited(prefs.setMusicVisualizerTuning(key, values)),
                ),
          ),
        // 设置页「全屏动画」页签的分组，一组一页。
        for (final (int i, SettingsSection s) in _sections().indexed)
          MusicPanelTab(
            id: 'section_$i',
            label: s.title ?? t.music_visualizer_settings,
            builder: (BuildContext _, ValueChanged<String> _) =>
                MusicLyricsSettingsBody(
                  // 页签已经是分组名，正文不再重复一遍标题。
                  sections: () => <SettingsSection>[
                    SettingsSection(items: _sections()[i].items),
                  ],
                  leading: i == 0 && (widget.aiTheme?.available ?? false)
                      ? LyricVisualizerAiThemePanel(controller: widget.aiTheme!)
                      : null,
                ),
          ),
      ],
    );
  }

  List<SettingsSection> _sections() => <SettingsSection>[
    for (final SettingsSection s in musicLyricsTabSections(
      kMusicLyricsVisualizerTab,
    ))
      s.withItems(<SettingsItem>[
        for (final SettingsItem item in s.items)
          if (!_kStyleTabItemIds.contains(item.id) &&
              !widget.omit.contains(item.id))
            item,
      ]),
  ];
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

/// 一页投影行 +「全部歌词设置…」（自己滚动）。行值永远取偏好仓库的当前值（设置页同时改
/// 也会跟上）。
class MusicLyricsSettingsBody extends ConsumerStatefulWidget {
  const MusicLyricsSettingsBody({
    required this.sections,
    this.offset,
    this.leading,
    super.key,
  });

  /// 投影出的分组（每次 build 现取：schema 行是缓存外的新实例，值闭包读当前偏好）。
  final List<SettingsSection> Function() sections;
  final MusicLyricsOffsetControl? offset;

  /// 排在设置行之前的内容（本首的 AI 主题）。
  final Widget? leading;

  @override
  ConsumerState<MusicLyricsSettingsBody> createState() =>
      _MusicLyricsSettingsBodyState();
}

class _MusicLyricsSettingsBodyState
    extends ConsumerState<MusicLyricsSettingsBody>
    with SettingsContextHost<MusicLyricsSettingsBody> {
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
      title: t.music_lyrics_title,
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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ?widget.leading,
          resolveSettingsRenderer(context).buildDetailContent(
            settingsContext: settingsContext,
            destination: page,
            shrinkWrap: true,
            insetHorizontally: false,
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
