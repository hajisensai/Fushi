part of 'music_plugin_pages.dart';

// 推荐页「封面网格」版式（设计稿 2026-12-25，`fushi/build/music_online_grid_design`）：
// 快捷格一条 → 每日推荐（日期 + 当天的歌的封面）→ 歌单 / 专辑封面网格 → 榜单 →
// 其余曲目段两两并排。颜色只来自封面与主题强调色，不铺取色底、不画水印大字。
// 拼贴 / 规整色块走 [_MusicPluginRecommendViewState._pluginBlocks] 的 sliver 分支，
// Apple 外观走 apple_music_recommend_layout.part.dart；墨水屏与封面网格共用这里。

/// 窄于这个宽度（手机竖屏）时封面栏目改横向滑动，不排网格。
const double kMusicRecommendNarrowWidth = 600;

/// 封面网格的列间距。
const double kMusicRecommendGridGap = 20;

/// 每日推荐的文字区占几列（宽窗），右边其余各列一首歌一张封面。
const int kMusicRecommendDailyTextColumns = 2;

/// 每日推荐排成「文字 + 封面」一行所需的最小宽度；更窄时文字在上、封面横滑在下。
const double _kDailyRowMinWidth = 900;

/// 曲目段两两并排所需的最小宽度（每半边至少放得下两列曲目）。
const double _kTrackPairMinWidth = 1240;

/// 横滑时一张封面的宽。
const double _kRecommendCarouselCover = 136;

/// 横滑时一张榜单卡的宽。
const double _kRecommendCarouselChart = 318;

/// [width] 宽时整页共用的封面列数（每日推荐、歌单、小榜单同一套列，左右缘对齐）：
/// 目标列宽随窗口从 150 放大到 205。
int musicRecommendGridColumns(double width) {
  final double target = (width / 10).clamp(150.0, 205.0);
  return math.max(
    2,
    ((width + kMusicRecommendGridGap) / (target + kMusicRecommendGridGap))
        .floor(),
  );
}

/// 快捷格的列数与行数（窄窗两列两行，其余一行）。
({int columns, int rows}) musicRecommendQuickLayout(double width) => (
  columns: width >= 1500
      ? 6
      : width >= 860
      ? 4
      : width >= kMusicRecommendNarrowWidth
      ? 3
      : 2,
  rows: width >= kMusicRecommendNarrowWidth ? 1 : 2,
);

/// 把内容大半相同的歌单 / 专辑栏目并成一栏：后一栏至少一半条目已在前面某一栏里时，
/// 只把没出现过的条目接到那一栏后面、自己不再单列，标题用后一栏的（网易云的
/// 「每日推荐歌单」与「推荐歌单」几乎是同一批，合起来叫「推荐歌单」）。带浏览条件（[MusicPluginHomeSection.more]）的栏目与
/// 带预览曲目的榜单不参与；曲目段原样保留。
List<MusicPluginHomeSection> musicRecommendMergeSections(
  List<MusicPluginHomeSection> sections,
) {
  bool mergeable(MusicPluginHomeSection s) =>
      s.kind != MusicPluginHomeKind.tracks &&
      s.more == null &&
      !_isRankSection(s);
  final List<MusicPluginHomeSection> out = <MusicPluginHomeSection>[];
  for (final MusicPluginHomeSection s in sections) {
    int into = -1;
    if (mergeable(s) && s.items.isNotEmpty) {
      final Set<Object> ids = s.items.map(_collectionId).toSet();
      into = out.indexWhere((MusicPluginHomeSection o) {
        if (o.kind != s.kind || !mergeable(o)) return false;
        final Set<Object> have = o.items.map(_collectionId).toSet();
        return ids.where(have.contains).length * 2 >= ids.length;
      });
    }
    if (into < 0) {
      out.add(s);
      continue;
    }
    final MusicPluginHomeSection first = out[into];
    final Set<Object> seen = <Object>{};
    out[into] = MusicPluginHomeSection(
      id: first.id,
      title: s.title,
      subtitle: first.subtitle,
      kind: first.kind,
      items: <Object>[
        for (final Object item in <Object>[...first.items, ...s.items])
          if (seen.add(_collectionId(item))) item,
      ],
    );
  }
  return out;
}

Object _collectionId(Object item) => switch (item) {
  MusicPluginPlaylist p => p.id,
  MusicPluginAlbum a => a.id,
  _ => item,
};

/// 榜单栏目：有歌单带前几首预览。
bool _isRankSection(MusicPluginHomeSection s) =>
    s.kind == MusicPluginHomeKind.playlists &&
    s.items.whereType<MusicPluginPlaylist>().any(
      (MusicPluginPlaylist p) => p.previewTracks.isNotEmpty,
    );

/// 封面网格版式下一行等宽格：不满一行用空位补齐，格子宽与上下各行一致。
Widget _recommendGridRow({
  required int columns,
  required double gap,
  required List<Widget> children,
}) => Row(
  crossAxisAlignment: CrossAxisAlignment.start,
  spacing: gap,
  children: <Widget>[
    for (int i = 0; i < columns; i++)
      Expanded(
        child: i < children.length ? children[i] : const SizedBox.shrink(),
      ),
  ],
);

/// 窄窗的横滑一排：各卡按内容取高（放大字号也不溢出）。
Widget _recommendCarousel({
  required double itemWidth,
  required List<Widget> children,
}) => HorizontalDragScrollable(
  child: SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: <Widget>[
        for (final Widget child in children)
          SizedBox(width: itemWidth, child: child),
      ],
    ),
  ),
);

/// 推荐页封面卡：封面 + 标题 +（可选）副行。悬停时封面右下角冒出播放键；[onPlay]
/// 与 [onTap] 是两个动作（歌单：播放 / 打开），相同动作（曲目）时只给 [onTap]。
class _RecommendCoverCard extends StatelessWidget {
  const _RecommendCoverCard({
    super.key,
    required this.title,
    required this.cover,
    required this.onTap,
    this.onPlay,
    this.subtitle,
    this.titleLines = 2,
    this.playing = false,
  });

  final String title;
  final String? subtitle;
  final String? cover;
  final int titleLines;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;

  /// 这首正在播放：标题用强调色。
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? sub = subtitle;
    final VoidCallback? play = onPlay ?? onTap;
    return FushiHoverLift(
      scale: kMusicHoverLiftScale,
      builder: (BuildContext context, bool hovering) => InkWell(
        borderRadius: tokens.radii.cardRadius,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Stack(
              children: <Widget>[
                musicMaterialCover(MusicCover(coverPath: cover, title: title)),
                if (play != null)
                  PositionedDirectional(
                    end: 10,
                    bottom: 10,
                    child: _HoverPlayButton(visible: hovering, onPressed: play),
                  ),
              ],
            ),
            SizedBox(height: tokens.spacing.gap),
            Text(
              title,
              maxLines: titleLines,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodyMedium.copyWith(
                fontWeight: FontWeight.w600,
                color: playing ? cs.primary : cs.onSurface,
              ),
            ),
            if (sub != null && sub.isNotEmpty)
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.bodySmall.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 封面上悬停才出现的播放键。没显示时不接指针、不进焦点与语义——触屏 / 键盘用
/// 卡片本身的点按与菜单。
class _HoverPlayButton extends StatelessWidget {
  const _HoverPlayButton({required this.visible, required this.onPressed});

  final bool visible;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeFocus(
        child: ExcludeSemantics(
          excluding: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: duration,
            curve: FushiMotion.standard,
            child: AnimatedScale(
              scale: visible ? 1 : 0.6,
              duration: duration,
              curve: FushiMotion.standard,
              child: FushiIconButtonControl.filled(
                tooltip: t.music_play_all,
                onPressed: onPressed,
                icon: const FushiIcon(FushiIcons.play),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

MusicPlaySource? _pluginCollectionSource(
  MusicPluginManifest manifest,
  Object item,
) => switch (item) {
  MusicPluginAlbum a => MusicPlaySource.pluginAlbum(
    manifest.id,
    a.id,
    title: a.title,
    cover: a.coverUrl,
  ),
  MusicPluginPlaylist p => MusicPlaySource.pluginPlaylist(
    manifest.id,
    p.id,
    title: p.title,
    cover: p.coverUrl,
  ),
  _ => null,
};

/// 从卡片直接播放一张歌单 / 专辑：取曲目后整单入队；取不到时提示插件错误。
Future<void> _playPluginCollection(
  WidgetRef ref,
  MusicPluginManifest manifest,
  Object item,
) async {
  final MusicPluginSource src = _sourceOf(ref, manifest.id);
  final List<MusicPluginTrack> tracks;
  try {
    tracks = switch (item) {
      MusicPluginPlaylist p => (await src.playlist(p.id)).tracks,
      MusicPluginAlbum a => (await src.album(a.id)).tracks,
      _ => const <MusicPluginTrack>[],
    };
  } on Object catch (e) {
    FushiToast.show(
      msg: _pluginActionError(manifest, e),
      severity: ToastSeverity.error,
    );
    return;
  }
  if (!ref.context.mounted) return;
  _playTracks(
    ref,
    manifest.id,
    tracks,
    context: item is MusicPluginAlbum
        ? MusicQueueContext.album
        : MusicQueueContext.mixed,
    albumTitle: item is MusicPluginAlbum ? item.title : null,
    coverUrl: item is MusicPluginAlbum ? item.coverUrl : null,
    source: _pluginCollectionSource(manifest, item),
  );
}

/// 歌单 / 专辑栏目：宽窗排成与整页同一套列的封面网格，手机上横滑。
class _CoverShelf extends ConsumerWidget {
  const _CoverShelf({super.key, required this.manifest, required this.items});

  final MusicPluginManifest manifest;
  final List<Object> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<Widget> cards = <Widget>[
      for (final Object item in items)
        if (_pluginCoverTarget(manifest, item) case final target?)
          KeyedSubtree(
            key: ValueKey<String>('music-plugin-card-${target.id}'),
            child: musicWithContextMenu(
              musicPluginEntityMenu(context, ref, manifest, item),
              _RecommendCoverCard(
                title: target.title,
                cover: target.cover,
                onTap: () => unawaited(_push(context, target.page)),
                onPlay: () =>
                    unawaited(_playPluginCollection(ref, manifest, item)),
              ),
            ),
          ),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        if (c.maxWidth < kMusicRecommendNarrowWidth) {
          return _recommendCarousel(
            itemWidth: _kRecommendCarouselCover,
            children: cards,
          );
        }
        final int columns = musicRecommendGridColumns(c.maxWidth);
        // 列少（窗口窄）时补第二行，免得一栏只露三五张。
        final int rows = columns >= 8
            ? 1
            : math.min(2, (cards.length / columns).ceil());
        return Column(
          spacing: kMusicRecommendGridGap,
          children: <Widget>[
            for (int r = 0; r < rows; r++)
              _recommendGridRow(
                columns: columns,
                gap: kMusicRecommendGridGap,
                children: cards.skip(r * columns).take(columns).toList(),
              ),
          ],
        );
      },
    );
  }
}

/// 每日推荐（第一个曲目段）：左边段名 + 当天日期大字 + 播放 / 随机，右边直接排这
/// 一段的歌，点封面从那首起播。
class _DailyTracks extends ConsumerWidget {
  const _DailyTracks({
    super.key,
    required this.manifest,
    required this.section,
    required this.refresh,
  });

  final MusicPluginManifest manifest;
  final MusicPluginHomeSection section;

  /// 「换一批」键（与段头那枚同一个）。
  final Widget refresh;

  Widget _buttons(
    BuildContext context,
    WidgetRef ref,
    List<MusicPluginTrack> tracks,
  ) => Row(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      FushiButtonGroup(
        spacing: 2,
        children: <Widget>[
          FushiFilledButton.icon(
            key: ValueKey<String>('music-plugin-hero-play-${manifest.id}'),
            onPressed: () => _playTracks(ref, manifest.id, tracks),
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.music_play_all),
          ),
          FushiIconButtonControl.filledTonal(
            tooltip: t.music_shuffle_play,
            onPressed: () =>
                _playTracks(ref, manifest.id, tracks, shuffle: true),
            icon: const FushiIcon(FushiIcons.shuffle),
          ),
        ],
      ),
      refresh,
    ],
  );

  Widget _card(
    BuildContext context,
    WidgetRef ref,
    List<MusicPluginTrack> tracks,
    int i,
  ) {
    final MusicPluginTrack track = tracks[i];
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    final String uid = musicPluginTrackUid(manifest.id, track.id);
    return Opacity(
      key: ValueKey<String>('music-plugin-daily-${track.id}'),
      opacity: track.playable ? 1 : 0.5,
      child: musicWithContextMenu(
        musicPluginTrackMenu(context, ref, manifest, track),
        FushiRowSelector<bool>(
          changes: engine,
          select: () => engine.current?.trackUid == uid,
          builder: (BuildContext context, bool playing) => _RecommendCoverCard(
            title: track.title,
            subtitle: track.artistText,
            cover: track.coverUrl,
            titleLines: 1,
            playing: playing,
            onTap: track.playable
                ? () => _playTracks(ref, manifest.id, tracks, start: i)
                : null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiTypography type = context.fushiType;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    final List<MusicPluginTrack> tracks = section.items
        .whereType<MusicPluginTrack>()
        .toList();
    final Widget title = Text(
      section.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: type.headlineMedium.copyWith(fontWeight: FontWeight.w800),
    );
    final Widget meta = Text(
      '${MaterialLocalizations.of(context).formatMonthYear(DateTime.now())}'
      ' · ${manifest.name} · '
      '${t.music_plugin_hero_track_count(n: tracks.length)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: type.bodyMedium.copyWith(color: cs.onSurfaceVariant),
    );
    // 日期是装饰性的大字：按给定高度缩放，不随系统字号再放大（已经是页面里最大的字）。
    Widget date(double height) => ExcludeSemantics(
      child: SizedBox(
        height: height,
        child: FittedBox(
          child: Text(
            '${DateTime.now().day}',
            key: ValueKey<String>('music-plugin-daily-date-${manifest.id}'),
            textScaler: TextScaler.noScaling,
            style: type.displayLarge.copyWith(
              height: 1,
              fontWeight: FontWeight.w900,
              letterSpacing: -3,
              color: cs.primary,
            ),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        if (c.maxWidth < _kDailyRowMinWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap * 1.5,
            children: <Widget>[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: gap,
                spacing: gap,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: gap * 1.5,
                    children: <Widget>[
                      date(60),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[title, meta],
                        ),
                      ),
                    ],
                  ),
                  _buttons(context, ref, tracks),
                ],
              ),
              _recommendCarousel(
                itemWidth: _kRecommendCarouselCover,
                children: <Widget>[
                  for (
                    int i = 0;
                    i < math.min(tracks.length, kMusicPluginShelfPreview);
                    i++
                  )
                    _card(context, ref, tracks, i),
                ],
              ),
            ],
          );
        }
        final int columns = musicRecommendGridColumns(c.maxWidth);
        const double g = kMusicRecommendGridGap;
        final double cell = (c.maxWidth - g * (columns - 1)) / columns;
        const int textColumns = kMusicRecommendDailyTextColumns;
        final int covers = columns - textColumns;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: g,
          children: <Widget>[
            SizedBox(
              width: cell * textColumns + g * (textColumns - 1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  title,
                  date(math.min(cell * 0.6, 120)),
                  SizedBox(height: gap / 2),
                  meta,
                  SizedBox(height: gap * 1.5),
                  _buttons(context, ref, tracks),
                ],
              ),
            ),
            Expanded(
              child: _recommendGridRow(
                columns: covers,
                gap: g,
                children: <Widget>[
                  for (int i = 0; i < math.min(tracks.length, covers); i++)
                    _card(context, ref, tracks, i),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 榜单栏目：前几个带预览的榜排成卡（封面 + 前三首），其余缩成「小图 + 名字」一行；
/// 手机上只横滑带预览的榜，其余进「查看全部」。
class _ChartShelf extends StatelessWidget {
  const _ChartShelf({super.key, required this.manifest, required this.items});

  final MusicPluginManifest manifest;
  final List<Object> items;

  @override
  Widget build(BuildContext context) {
    final List<MusicPluginPlaylist> all = items
        .whereType<MusicPluginPlaylist>()
        .toList();
    final List<MusicPluginPlaylist> ranked = all
        .where((MusicPluginPlaylist p) => p.previewTracks.isNotEmpty)
        .toList();
    Widget card(MusicPluginPlaylist p) => _RankCard(
      key: ValueKey<String>('music-plugin-rank-${manifest.id}-${p.id}'),
      manifest: manifest,
      playlist: p,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        if (c.maxWidth < kMusicRecommendNarrowWidth) {
          return _recommendCarousel(
            itemWidth: _kRecommendCarouselChart,
            children: <Widget>[
              for (final MusicPluginPlaylist p in ranked.take(4)) card(p),
            ],
          );
        }
        final int cards = c.maxWidth >= 1500
            ? 4
            : c.maxWidth >= 960
            ? 3
            : 2;
        final List<MusicPluginPlaylist> top = ranked.take(cards).toList();
        final int columns = musicRecommendGridColumns(c.maxWidth);
        final List<MusicPluginPlaylist> rest = all
            .where((MusicPluginPlaylist p) => !top.contains(p))
            .take(columns)
            .toList();
        return Column(
          spacing: 12,
          children: <Widget>[
            _recommendGridRow(
              columns: cards,
              gap: kMusicRecommendGridGap,
              children: <Widget>[
                for (final MusicPluginPlaylist p in top) card(p),
              ],
            ),
            if (rest.isNotEmpty)
              _recommendGridRow(
                columns: columns,
                gap: kMusicRecommendGridGap,
                children: <Widget>[
                  for (final MusicPluginPlaylist p in rest)
                    _RankChip(
                      key: ValueKey<String>(
                        'music-plugin-card-playlist-${p.id}',
                      ),
                      manifest: manifest,
                      playlist: p,
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}

/// 没排进榜单卡的榜：小图 + 名字，点开进歌单。
class _RankChip extends ConsumerWidget {
  const _RankChip({super.key, required this.manifest, required this.playlist});

  final MusicPluginManifest manifest;
  final MusicPluginPlaylist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => musicWithContextMenu(
    musicPluginEntityMenu(context, ref, manifest, playlist),
    FushiPressScale(
      child: InkWell(
        borderRadius: FushiDesignTokens.of(context).radii.cardRadius,
        onTap: () => unawaited(
          _push(
            context,
            MusicPluginCollectionPage.playlist(
              manifest: manifest,
              playlist: playlist,
            ),
          ),
        ),
        child: Row(
          spacing: 12,
          children: <Widget>[
            SizedBox.square(
              dimension: 56,
              child: MusicCover(coverPath: playlist.coverUrl, size: 56),
            ),
            Expanded(
              child: Text(
                playlist.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.bodyMedium.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 其余曲目段（最近播放 / 新歌速递……）：宽窗两段并排，单出来的一段占整行。
class _TrackSections extends StatelessWidget {
  const _TrackSections({super.key, required this.sections});

  /// 每段的「段头 + 曲目」；`paired` = 与另一段并排，只有半边宽。
  final List<Widget Function({required bool paired})> sections;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints c) {
      final int columns = c.maxWidth >= _kTrackPairMinWidth ? 2 : 1;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < sections.length; i += columns)
            if (columns == 1 || i + 1 >= sections.length)
              sections[i](paired: false)
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: kMusicRecommendGridGap,
                children: <Widget>[
                  Expanded(child: sections[i](paired: true)),
                  Expanded(child: sections[i + 1](paired: true)),
                ],
              ),
        ],
      );
    },
  );
}

/// 推荐页顶上的快捷格：各插件「我喜欢的音乐」与私人电台在前，后面接最近播放
/// （[_RecentPlays.lead]）；统一卡面，不逐格取色。单看一个来源时没有最近播放。
class _QuickEntries extends ConsumerWidget {
  const _QuickEntries({
    super.key,
    required this.sources,
    required this.generation,
    required this.showRecent,
  });

  final List<MusicPluginManifest> sources;
  final int generation;
  final bool showRecent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppModel app = ref.watch(appProvider.notifier);
    final MusicPluginFavorites? favorites = ref
        .watch(musicHostProvider)
        .musicSession
        .favorites;
    Widget strip(BuildContext context) {
      final List<Widget> lead = <Widget>[
        for (final MusicPluginLikeState s
            in favorites?.states ?? const <MusicPluginLikeState>[])
          if (sources.any((MusicPluginManifest m) => m.id == s.manifest.id))
            _QuickTile(
              key: ValueKey<String>('music-liked-${s.manifest.id}'),
              title: t.music_liked_title,
              subtitle: s.loggedIn
                  ? s.manifest.name
                  : t.music_liked_login_hint(name: s.manifest.name),
              cover: s.playlist?.coverUrl,
              badge: FushiIcons.favorite,
              onTap: () => unawaited(_openPluginLiked(context, app, s)),
            ),
        for (final MusicPluginManifest m in sources)
          if (m.can(MusicPluginCapability.radio))
            _QuickTile(
              key: ValueKey<String>('music-plugin-radio-${m.id}'),
              title: t.music_plugin_radio_personal,
              subtitle: m.name,
              icon: FushiIcons.cast,
              onTap: () => unawaited(_startPluginRadio(context, ref, m)),
            ),
      ];
      if (showRecent) {
        return _RecentPlays(
          key: const ValueKey<String>('music-recent-plays'),
          generation: generation,
          sources: sources,
          lead: lead,
        );
      }
      return _QuickStrip(tiles: lead);
    }

    if (favorites == null) return strip(context);
    return ListenableBuilder(
      listenable: favorites,
      builder: (BuildContext context, Widget? _) => strip(context),
    );
  }
}

/// 快捷格的栅格：[tiles] 放不下（或给了 [more] 且还有没露出来的）时，末格换成
/// [more]。没有格子时整块不出现。
class _QuickStrip extends StatelessWidget {
  const _QuickStrip({required this.tiles, this.leadCount = 0, this.more});

  final List<Widget> tiles;

  /// 前几格恒显示（我喜欢 / 电台）：行数不够时加行，不被 [more] 挤掉。
  final int leadCount;
  final Widget? more;

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) return const SizedBox.shrink();
    final double gap = FushiDesignTokens.of(context).spacing.gap * 1.5;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final Widget? more = this.more;
        final (:int columns, :int rows) = musicRecommendQuickLayout(c.maxWidth);
        final int need = more == null ? tiles.length : leadCount + 1;
        final int capacity = columns * math.max(rows, (need / columns).ceil());
        final bool overflow = more != null && tiles.length > capacity;
        final List<Widget> shown = <Widget>[
          ...tiles.take(overflow ? capacity - 1 : capacity),
          if (overflow) more,
        ];
        return Padding(
          padding: EdgeInsets.only(
            top: FushiDesignTokens.of(context).spacing.gap,
          ),
          child: Column(
            spacing: gap,
            children: <Widget>[
              for (int r = 0; r * columns < shown.length; r++)
                _recommendGridRow(
                  columns: columns,
                  gap: gap,
                  children: shown.skip(r * columns).take(columns).toList(),
                ),
            ],
          ),
        );
      },
    );
  }
}
