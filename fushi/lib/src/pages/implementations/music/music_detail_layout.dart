/// 音乐详情页（本地与在线的专辑 / 歌单、单曲、在线艺人）共用的外壳与区块（设计稿 2026-12-30）：版式是
/// 书籍详情页同一套三栏（[BookDetailLayout]），左 = 封面与动作，中 = 曲目，右 = 收听记录
/// 与资料。没有横幅色块、水印大字与歪封面。
///
/// 内容层：颜色取主题（重设计外壳按封面换色、墨水屏是纸面原色），按钮 / 分段等都是公共
/// 组件，外观差异由它们自己分设计系统。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart' show LyricLine, LyricTimeline;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/book_detail_sections.dart'
    show DetailActivityCard;
import 'package:fushi/src/media/detail/media_detail_kit.dart'
    show
        MediaDetailMenuItem,
        MediaDetailPrimaryButton,
        MediaDetailSecondaryButton;
import 'package:fushi/src/media/detail/music_detail_data.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart'
    show WorkDetailScaffold;
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_view_style.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart'
    show MusicAvatar;
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show MusicFloatingBarHost;
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicMenuAction;
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart'
    show MusicTrackPanelScope;
import 'package:fushi/src/stats/study_goals.dart' show formatStudyGoalDuration;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlockColors;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiSearchField;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiIconButtonControl;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 曲目区够宽才排得下双列（也才给切换键）。
const double kMusicDetailTwoColumnMinWidth = 600;

/// 详情页外壳：作品详情页同一个 [WorkDetailScaffold]（按封面换色，页名滚过标题后才进
/// 页头；墨水屏是纸面原色），多出音乐封面的取色与底下浮着的播放条。[body] 拿到的
/// context 在换过色的主题之下。
class MusicDetailScaffold extends StatelessWidget {
  const MusicDetailScaffold({
    required this.title,
    required this.body,
    this.coverPath,
    this.embeddedFromPath,
    this.replayKey,
    super.key,
  });

  /// 变化时（切页签）重放进场。
  final Object? replayKey;
  final String title;

  /// 取色用的封面。
  final String? coverPath;
  final String? embeddedFromPath;
  final WidgetBuilder body;

  @override
  Widget build(BuildContext context) => MusicFloatingBarHost(
    child: MusicCoverTintSource(
      coverPath: coverPath,
      embeddedFromPath: embeddedFromPath,
      builder: (BuildContext context, ImageProvider? tint) =>
          WorkDetailScaffold(
            title: title,
            coverImage: tint,
            child: FushiEntranceScope(
              replayKey: replayKey,
              child: Builder(builder: body),
            ),
          ),
    ),
  );
}

/// 播放（占满）+ 圆形随机播放。[shuffle] 为 null（单曲）时只有播放。
class MusicDetailPlayButtons extends StatelessWidget {
  const MusicDetailPlayButtons({
    required this.playKey,
    required this.onPlay,
    this.shuffleKey,
    this.onShuffle,
    this.shuffle = true,
    this.label,
    super.key,
  });

  /// 播放键上的字，缺省「播放」。
  final String? label;
  final Key playKey;
  final VoidCallback? onPlay;
  final Key? shuffleKey;
  final VoidCallback? onShuffle;
  final bool shuffle;

  @override
  Widget build(BuildContext context) => Row(
    children: <Widget>[
      Expanded(
        child: MediaDetailPrimaryButton(
          buttonKey: playKey,
          icon: FushiIcons.play,
          label: label ?? t.music_play_all,
          onPressed: onPlay,
        ),
      ),
      if (shuffle) ...<Widget>[
        const SizedBox(width: 8),
        MediaDetailSecondaryButton(
          buttonKey: shuffleKey,
          icon: FushiIcons.shuffle,
          label: t.music_shuffle_play,
          iconOnly: true,
          onPressed: onShuffle,
        ),
      ],
    ],
  );
}

/// [actions] → 封面下面带文字的动作格。动作抛错时按 [errorText] 提示。
List<MediaDetailMenuItem> musicDetailMenuItems(
  BuildContext context, {
  required Iterable<MusicMenuAction> actions,
  required Key Function(MusicMenuAction action) keyOf,
  required String Function(Object error) errorText,
  bool enabled = true,
}) => <MediaDetailMenuItem>[
  for (final MusicMenuAction a in actions)
    MediaDetailMenuItem(
      key: keyOf(a),
      icon: a.icon,
      // 格子窄，「本专辑 / 本歌单」在这一页是明摆着的。
      label: a.id == 'subtitles' ? t.video_subtitle_ai_generate_title : a.label,
      enabled: enabled,
      onSelected: () => unawaited(runMusicDetailAction(context, a, errorText)),
    ),
];

Future<void> runMusicDetailAction(
  BuildContext context,
  MusicMenuAction action,
  String Function(Object error) errorText,
) async {
  try {
    await action.run(context);
  } on Object catch (e) {
    FushiToast.show(msg: errorText(e), severity: ToastSeverity.error);
  }
}

/// 「在歌单里找」：输入框由页面持有（定位到正在播时要清它）。
@immutable
class MusicDetailFind {
  const MusicDetailFind({
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.onChanged,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final ValueChanged<String> onChanged;
}

/// 标题行窄于它时，找歌收成图标、排法收成一颗切换键。
const double kMusicDetailHeadingNarrowWidth = 560;

/// 「曲目 N 首」+ 右侧的找歌与排法切换（[styles] 不足两种时不出）。
class MusicDetailTracksHeading extends StatefulWidget {
  const MusicDetailTracksHeading({
    required this.count,
    required this.kind,
    required this.current,
    this.styles = const <MusicViewStyle>[],
    this.summary,
    this.find,
    super.key,
  });

  final int count;
  final MusicViewKind kind;
  final MusicViewStyle current;
  final List<MusicViewStyle> styles;

  /// 代替「N 首」的那句（「找到 3 首」「已加载 1000 / 3011 首」）。
  final String? summary;
  final MusicDetailFind? find;

  @override
  State<MusicDetailTracksHeading> createState() =>
      _MusicDetailTracksHeadingState();
}

class _MusicDetailTracksHeadingState extends State<MusicDetailTracksHeading> {
  /// 窄屏的找歌框是否展开。
  bool _finding = false;

  void _toggleFind(MusicDetailFind find) {
    final bool open = !(_finding || find.controller.text.isNotEmpty);
    setState(() => _finding = open);
    if (open) return;
    find.focusNode.unfocus();
    if (find.controller.text.isEmpty) return;
    find.controller.clear();
    find.onChanged('');
  }

  Widget _field(MusicDetailFind find, {required bool autofocus}) =>
      FushiSearchField(
        key: const ValueKey<String>('music-detail-find'),
        controller: find.controller,
        focusNode: find.focusNode,
        hintText: find.hintText,
        autofocus: autofocus,
        hideAssistWhenFilled: true,
        onChanged: find.onChanged,
        onSubmitted: find.onChanged,
        onClear: () {
          find.controller.clear();
          find.onChanged('');
        },
      );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 8),
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final ColorScheme cs = Theme.of(context).colorScheme;
        final FushiTypography type = context.fushiType;
        final bool narrow = box.maxWidth < kMusicDetailHeadingNarrowWidth;
        final MusicDetailFind? find = widget.find;
        final bool finding =
            find != null && (_finding || find.controller.text.isNotEmpty);
        final Widget row = ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Semantics(
                      header: true,
                      child: Text(
                        t.music_detail_tracks_heading,
                        style: type.titleLarge.copyWith(
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    Text(
                      widget.summary ??
                          t.music_tracks_count(count: widget.count),
                      key: const ValueKey<String>('music-detail-summary'),
                      style: type.bodyMedium.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (find != null)
                narrow
                    ? FushiIconButtonControl(
                        key: const ValueKey<String>('music-detail-find-toggle'),
                        tooltip: find.hintText,
                        isSelected: finding,
                        onPressed: () => _toggleFind(find),
                        icon: const FushiIcon(FushiIcons.search),
                      )
                    : SizedBox(
                        width: 232,
                        child: _field(find, autofocus: false),
                      ),
              if (widget.styles.length > 1) ...<Widget>[
                if (!narrow && find != null) const SizedBox(width: 12),
                MusicDetailStylePicker(
                  kind: widget.kind,
                  current: widget.current,
                  styles: widget.styles,
                  compact: narrow,
                ),
              ],
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            row,
            if (find != null)
              FushiAnimatedSize(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                alignment: Alignment.topCenter,
                child: narrow && finding
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _field(find, autofocus: true),
                      )
                    : const SizedBox(width: double.infinity),
              ),
          ],
        );
      },
    ),
  );
}

/// 排法切换：分段；[compact]（窄屏）收成一颗「点了换成另一种」的图标键。
class MusicDetailStylePicker extends StatelessWidget {
  const MusicDetailStylePicker({
    required this.kind,
    required this.current,
    required this.styles,
    required this.compact,
    super.key,
  });

  final MusicViewKind kind;
  final MusicViewStyle current;
  final List<MusicViewStyle> styles;
  final bool compact;

  static (IconData, String) _face(MusicViewStyle style, MusicViewKind kind) =>
      switch (style) {
        MusicViewStyle.list => (
          FushiIcons.listView,
          kind == MusicViewKind.albumTracks
              ? t.music_detail_columns_single
              : t.music_detail_view_list,
        ),
        MusicViewStyle.columns => (
          FushiIcons.viewColumn,
          t.music_detail_columns_double,
        ),
        MusicViewStyle.blocks || MusicViewStyle.wide => (
          FushiIcons.gridView,
          t.music_detail_view_blocks,
        ),
      };

  void _set(MusicViewStyle style) =>
      unawaited(MusicViewStyleStore.instance.set(kind, style));

  @override
  Widget build(BuildContext context) {
    if (compact) {
      final MusicViewStyle next = styles.firstWhere(
        (MusicViewStyle s) => s != current,
      );
      final (IconData icon, String label) = _face(next, kind);
      return FushiIconButtonControl(
        key: const ValueKey<String>('music-detail-style-toggle'),
        tooltip: label,
        onPressed: () => _set(next),
        icon: FushiIcon(icon),
      );
    }
    return SizedBox(
      width: 112,
      child: adaptiveSegmentedButton<MusicViewStyle>(
        context: context,
        segments: <ButtonSegment<MusicViewStyle>>[
          for (final MusicViewStyle s in styles)
            ButtonSegment<MusicViewStyle>(
              value: s,
              tooltip: _face(s, kind).$2,
              icon: FushiIcon(
                _face(s, kind).$1,
                key: ValueKey<String>('music-detail-style-${s.prefValue}'),
                semanticLabel: _face(s, kind).$2,
              ),
            ),
        ],
        selected: <MusicViewStyle>{current},
        onSelectionChanged: (Set<MusicViewStyle> picked) => _set(picked.single),
      ),
    );
  }
}

/// 右栏里的一行：小图（歌手是正圆）+ 名字 + 可选副行 + 行尾小字。
class MusicDetailLinkRow extends StatelessWidget {
  const MusicDetailLinkRow({
    required this.title,
    required this.onTap,
    this.subtitle,
    this.trailing,
    this.coverPath,
    this.round = false,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? trailing;
  final String? coverPath;
  final bool round;
  final VoidCallback? onTap;

  static const double _cover = 42;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final String? subtitle = this.subtitle;
    final String? trailing = this.trailing;
    return BookDetailTap(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: <Widget>[
            SizedBox.square(
              dimension: _cover,
              child: round
                  ? MusicAvatar(coverPath: coverPath)
                  : MusicCover(
                      coverPath: coverPath,
                      title: title,
                      size: _cover,
                      borderRadius: FushiM3eShape.smallRadius,
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodyLarge.copyWith(color: cs.onSurface),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: type.bodySmall.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (trailing != null) ...<Widget>[
              const SizedBox(width: 12),
              Text(
                trailing,
                style: type.bodySmall.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 详情页里的曲目行用素行：配色跟页面走，不逐行取封面色，正在播放不压水印大字。
class MusicDetailRows extends StatelessWidget {
  const MusicDetailRows({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return MusicTrackPanelScope(
      plain: true,
      colors: FushiCoverBlockColors(
        container: FushiDesignTokens.of(context).surfaces.card,
        onContainer: cs.onSurface,
        accent: cs.primary,
        watermarkOpacity: 0,
      ),
      child: child,
    );
  }
}

/// 「收听记录」卡。
class MusicDetailListeningCard extends StatelessWidget {
  const MusicDetailListeningCard({required this.watch, super.key});

  final MusicListeningStatsWatch watch;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: watch,
    builder: (BuildContext context, Widget? _) => switch (watch.stats) {
      final MusicListeningStats stats => _card(context, stats),
      null => const SizedBox.shrink(),
    },
  );

  Widget _card(BuildContext context, MusicListeningStats stats) {
    final DateTime? last = DateTime.tryParse(stats.lastPlayedKey);
    return DetailActivityCard(
      heading: t.music_detail_listening_heading,
      totalMs: stats.totalMs,
      dayKeys: stats.dayKeys,
      dayMs: stats.dayMs,
      figures: <(String, String)>[
        ('${stats.plays}', t.music_detail_stat_plays),
        ('${stats.completed}', t.music_detail_stat_completed),
        (
          stats.isLastPlayedToday || last == null
              ? t.stat_today
              : MaterialLocalizations.of(context).formatShortMonthDay(last),
          t.music_detail_stat_last_played,
        ),
      ],
    );
  }
}

/// 总时长：一小时以上写「1小时 6分」，不到写「7分 11秒」。
String musicDetailDuration(int ms) {
  if (ms >= const Duration(hours: 1).inMilliseconds) {
    return formatStudyGoalDuration(ms);
  }
  final int seconds = ms ~/ 1000;
  return <String>[
    if (seconds >= 60) t.stat_axis_minutes(n: seconds ~/ 60),
    if (seconds % 60 > 0) t.stat_axis_seconds(n: seconds % 60),
  ].join(' ');
}

/// 歌单封面：前四张不同的封面拼成 2×2；不足四张用第一张。
class MusicPlaylistMosaic extends StatelessWidget {
  const MusicPlaylistMosaic({
    required this.covers,
    required this.title,
    super.key,
  });

  /// 不重样的封面来源（目录 / 网络封面，或内嵌封面所在的音频文件）。
  final List<({String? coverPath, String? embeddedFromPath})> covers;
  final String title;

  @override
  Widget build(BuildContext context) {
    Widget tile(int i) => MusicCover(
      coverPath: covers[i].coverPath,
      embeddedFromPath: covers[i].embeddedFromPath,
      borderRadius: BorderRadius.zero,
    );
    if (covers.length < 4) {
      return MusicCover(
        coverPath: covers.firstOrNull?.coverPath,
        embeddedFromPath: covers.firstOrNull?.embeddedFromPath,
        title: title,
        borderRadius: BorderRadius.zero,
      );
    }
    return Column(
      children: <Widget>[
        for (int r = 0; r < 2; r++)
          Expanded(
            child: Row(
              children: <Widget>[
                for (int c = 0; c < 2; c++) Expanded(child: tile(r * 2 + c)),
              ],
            ),
          ),
      ],
    );
  }
}

/// 横排封面里的一张专辑。
@immutable
class MusicDetailAlbumCard {
  const MusicDetailAlbumCard({
    required this.key,
    required this.title,
    required this.onTap,
    this.caption,
    this.coverPath,
    this.embeddedFromPath,
    this.wrap,
  });

  final Key key;
  final String title;
  final VoidCallback onTap;

  /// 年份。
  final String? caption;
  final String? coverPath;
  final String? embeddedFromPath;

  /// 给整张卡再包一层（右键菜单）。
  final Widget Function(Widget card)? wrap;
}

/// 标题 + 一横排专辑封面（「XX 的其他专辑」、艺人页热门曲下面的专辑）。
class MusicDetailAlbumStrip extends StatelessWidget {
  const MusicDetailAlbumStrip({
    required this.title,
    required this.albums,
    this.trailingKey,
    this.onViewAll,
    super.key,
  });

  final String title;
  final List<MusicDetailAlbumCard> albums;
  final Key? trailingKey;

  /// null = 不出「查看全部」。
  final VoidCallback? onViewAll;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      BookDetailSectionTitle(
        title,
        trailing: onViewAll == null ? null : t.music_sources_view_all,
        trailingKey: trailingKey,
        onTrailing: onViewAll,
      ),
      HorizontalDragScrollable(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final (int i, MusicDetailAlbumCard a) in albums.indexed)
                Padding(
                  padding: EdgeInsetsDirectional.only(start: i == 0 ? 0 : 16),
                  child: FushiStaggeredEntrance(
                    index: i,
                    child: a.wrap?.call(_card(context, a)) ?? _card(context, a),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _card(BuildContext context, MusicDetailAlbumCard album) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final String? caption = album.caption;
    return SizedBox(
      width: 148,
      child: BookDetailTap(
        key: album.key,
        onTap: album.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            MusicCover(
              coverPath: album.coverPath,
              embeddedFromPath: album.embeddedFromPath,
              title: album.title,
              size: 148,
              borderRadius: FushiM3eShape.smallRadius,
            ),
            const SizedBox(height: 10),
            Text(
              album.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: type.bodyMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            if (caption != null)
              Text(
                caption,
                style: type.bodySmall.copyWith(color: cs.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }
}

/// 「XX 的其他专辑」。
class MusicMoreAlbumsSection extends StatelessWidget {
  const MusicMoreAlbumsSection({
    required this.more,
    required this.onOpen,
    required this.onOpenArtist,
    super.key,
  });

  final MusicMoreAlbums more;
  final void Function(MusicAlbumRow album, String? embeddedCoverPath) onOpen;
  final VoidCallback onOpenArtist;

  @override
  Widget build(BuildContext context) => MusicDetailAlbumStrip(
    title: t.music_detail_more_albums(artist: more.artist),
    trailingKey: const ValueKey<String>('music-more-albums-all'),
    onViewAll: more.artistInLibrary ? onOpenArtist : null,
    albums: <MusicDetailAlbumCard>[
      for (final MusicAlbumRow a in more.albums)
        MusicDetailAlbumCard(
          key: ValueKey<String>('music-more-album-${a.albumUid}'),
          title: a.title,
          caption: switch (a.releaseDate) {
            final String date when date.length >= 4 => date.substring(0, 4),
            _ => null,
          },
          coverPath: rootRegistry.tryResolveNullable(a.coverPath),
          embeddedFromPath: more.embeddedCovers[a.albumUid],
          onTap: () => onOpen(a, more.embeddedCovers[a.albumUid]),
        ),
    ],
  );
}

/// 单曲页的歌词预览：四行；这首正在放时跟着唱到的那一行走。
class MusicDetailLyricsPreview extends StatelessWidget {
  const MusicDetailLyricsPreview({
    required this.timeline,
    required this.trackUid,
    required this.engine,
    required this.onOpenPlayer,
    super.key,
  });

  final LyricTimeline timeline;
  final String trackUid;
  final MusicPlayerEngine engine;
  final VoidCallback onOpenPlayer;

  static const int _lines = 4;

  /// 正在唱哪一行；没在放这首 / 歌词没有时间为 -1。
  int _current() {
    if (!timeline.isSynced || engine.current?.trackUid != trackUid) return -1;
    final int at = engine.position.inMilliseconds + timeline.offsetMs;
    int line = -1;
    for (int i = 0; i < timeline.lines.length; i++) {
      if (timeline.lines[i].startMs > at) break;
      line = i;
    }
    return line;
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      BookDetailSectionTitle(
        t.music_lyrics_title,
        trailing: t.music_detail_open_player,
        trailingKey: const ValueKey<String>('music-detail-open-player'),
        onTrailing: onOpenPlayer,
      ),
      FushiRowSelector<int>(
        changes: engine,
        select: _current,
        builder: _buildLines,
      ),
    ],
  );

  Widget _buildLines(BuildContext context, int current) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final List<LyricLine> lines = timeline.lines;
    final int last = (lines.length - _lines).clamp(0, lines.length);
    final int first = (current - 1).clamp(0, last);
    return Column(
      key: const ValueKey<String>('music-detail-lyrics'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (int i = first; i < lines.length && i < first + _lines; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: AnimatedDefaultTextStyle(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              style: context.fushiType.titleMedium.copyWith(
                height: 1.5,
                color: i == current ? cs.onSurface : cs.onSurfaceVariant,
              ),
              child: Text(lines[i].text),
            ),
          ),
      ],
    );
  }
}
