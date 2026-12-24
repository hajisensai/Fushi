part of 'music_plugin_pages.dart';

// ---------------------------------------------------------------------------
// 插件音源的艺人 / 专辑 / 歌单详情与在线 MV（契约 docs/specs/2026-10-28-music-plugins.md §4）。
// 新字段 / 新能力都是可选的：旧插件没给的信息不显示，没声明的能力对应页签不出现。
// ---------------------------------------------------------------------------

/// 大数字的紧凑写法（79万 / 793K），按当前界面语言；intl 不认识的语言退回英文。
String formatMusicCompactCount(BuildContext context, int n) {
  final Locale l = Localizations.localeOf(context);
  final String locale =
      Intl.verifiedLocale(
        l.toLanguageTag(),
        NumberFormat.localeExists,
        onFailure: (_) => Intl.verifiedLocale(
          l.languageCode,
          NumberFormat.localeExists,
          onFailure: (_) => 'en',
        ),
      ) ??
      'en';
  return NumberFormat.compact(locale: locale).format(n);
}

/// 艺人统计一行（单曲 / 专辑 / MV / 粉丝；0 与缺失不显示）。
String musicPluginArtistStatsText(
  BuildContext context,
  MusicPluginArtistStats s,
) {
  String n(int v) => formatMusicCompactCount(context, v);
  return <String>[
    if (s.trackCount case final int c when c > 0)
      t.music_tracks_count(count: n(c)),
    if (s.albumCount case final int c when c > 0)
      t.music_server_album_count(count: n(c)),
    if (s.mvCount case final int c when c > 0)
      t.music_plugin_stat_mvs(count: n(c)),
    if (s.fanCount case final int c when c > 0)
      t.music_plugin_stat_fans(count: n(c)),
  ].join(' · ');
}

/// 曲目行上的「播放 MV」：曲目有 MV 且插件声明了 `mvStream` 才有。
VoidCallback? _mvAction(
  BuildContext context,
  WidgetRef ref,
  MusicPluginManifest manifest,
  MusicPluginTrack track,
) {
  final String? mvId = track.mvId;
  if (mvId == null || !manifest.can(MusicPluginCapability.mvStream)) {
    return null;
  }
  return () => unawaited(
    _openPluginMv(
      context,
      ref,
      manifest,
      mvId: mvId,
      title: track.title,
      artist: track.artists.isEmpty ? null : track.artistText,
      coverUrl: track.coverUrl,
    ),
  );
}

/// 在线 MV 交给视频播放页播放（[openMusicOnlineMvPage]，进入时暂停音乐）；
/// 进页时才取流（地址有时效）。
Future<void> _openPluginMv(
  BuildContext context,
  WidgetRef ref,
  MusicPluginManifest manifest, {
  required String mvId,
  required String title,
  String? artist,
  String? coverUrl,
}) {
  final MusicPluginSource src = ref
      .read(musicHostProvider)
      .musicPluginManager
      .source(manifest.id);
  return openMusicOnlineMvPage(
    context: context,
    key: '${manifest.id}/$mvId',
    title: title,
    artist: artist,
    coverUrl: coverUrl,
    source: MusicOnlineMv(
      resolve: () async {
        final MusicPluginMvStream s = await src.mvStream(
          mvId,
          quality: MusicPluginQuality.lossless,
        );
        return (url: s.url, headers: s.headers);
      },
      describeError: musicPluginErrorText,
    ),
  );
}

/// 插件简介正文：`<h>` 小标题画成分组标题，正文可选中（[parseMusicIntro]）。
List<Widget> _introBlocks(BuildContext context, String raw) => <Widget>[
  for (final MusicIntroBlock b in parseMusicIntro(raw))
    switch (b) {
      MusicIntroHeading() => FushiSectionTitle.group(b.text),
      MusicIntroParagraph() => Padding(
        padding: EdgeInsets.only(
          bottom: FushiDesignTokens.of(context).spacing.gap,
        ),
        child: FushiSelectableText(b.text, style: context.fushiType.bodyMedium),
      ),
    },
];

/// 可展开的长文本（专辑 / 歌单简介）：超过 [maxLines] 才出「展开 / 收起」。
class _ExpandableText extends StatefulWidget {
  const _ExpandableText(this.text, {super.key});

  /// 收起时最多显示的行数。
  static const int maxLines = 3;

  final String text;

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = context.fushiType.bodyMedium.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _ExpandableText.maxLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: c.maxWidth);
        final bool overflows = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiAnimatedSize(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              curve: FushiSpringCurve.effects,
              alignment: Alignment.topLeft,
              child: Text(
                widget.text,
                style: style,
                maxLines: _expanded ? null : _ExpandableText.maxLines,
                overflow: _expanded ? null : TextOverflow.ellipsis,
              ),
            ),
            if (overflows || _expanded)
              FushiPressScale(
                child: FushiTextButton(
                  key: const ValueKey<String>(
                    'music-plugin-description-toggle',
                  ),
                  onPressed: () => setState(() {
                    _expanded = !_expanded;
                  }),
                  child: Text(
                    _expanded
                        ? t.music_plugin_description_less
                        : t.music_plugin_description_more,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 作品总时长（「1 小时 38 分」/「42 分钟」）。
String _pluginAlbumDurationLabel(int ms) {
  final Duration d = Duration(milliseconds: ms);
  final int hours = d.inHours;
  final int minutes = d.inMinutes.remainder(60);
  return hours > 0
      ? t.music_queue_duration_hours(hours: hours, minutes: minutes)
      : t.music_queue_duration_minutes(minutes: minutes);
}

/// 专辑曲目的分组：插件给了曲目分组（正篇 / 环境音版 / 特典……）时按组，组按首次出现的
/// 顺序排、没给组名的曲目归入无标题的一组；否则多碟专辑按碟分组；都没有不分组（一组无标题）。
List<({String? title, List<int> indices})> _pluginTrackGroups(
  List<MusicPluginTrack> tracks, {
  required bool isAlbum,
}) {
  if (isAlbum && tracks.any((MusicPluginTrack t) => t.group != null)) {
    final Map<String, List<int>> byGroup = <String, List<int>>{};
    for (int i = 0; i < tracks.length; i++) {
      (byGroup[tracks[i].group ?? ''] ??= <int>[]).add(i);
    }
    return <({String? title, List<int> indices})>[
      for (final MapEntry<String, List<int>> e in byGroup.entries)
        (title: e.key.isEmpty ? null : e.key, indices: e.value),
    ];
  }
  final Set<int> discs = <int>{
    for (final MusicPluginTrack t in tracks) t.discNo ?? 1,
  };
  if (!isAlbum || discs.length <= 1) {
    return <({String? title, List<int> indices})>[
      (title: null, indices: <int>[for (int i = 0; i < tracks.length; i++) i]),
    ];
  }
  final Map<int, List<int>> byDisc = <int, List<int>>{};
  for (int i = 0; i < tracks.length; i++) {
    (byDisc[tracks[i].discNo ?? 1] ??= <int>[]).add(i);
  }
  return <({String? title, List<int> indices})>[
    for (final MapEntry<int, List<int>> e in byDisc.entries)
      (title: t.music_disc_label(n: e.key), indices: e.value),
  ];
}

/// 可点的艺人名（进艺人页）；插件不支持 artist 或没有 id 时是普通文字。
/// [linkColor] 缺省主题 primary；详情页色块里传色块强调色——浅色主题下强调色与
/// 前景同色，再给可点的名字加下划线（[underlineLinks]）以示可点。
Widget _artistLinks(
  BuildContext context,
  MusicPluginManifest manifest,
  List<MusicPluginArtistRef> artists,
  TextStyle style, {
  Color? linkColor,
  bool underlineLinks = false,
}) {
  final bool linkable = manifest.can(MusicPluginCapability.artist);
  return Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: <Widget>[
      for (int i = 0; i < artists.length; i++) ...<Widget>[
        if (i > 0) Text(' / ', style: style),
        if (linkable && artists[i].id != null)
          FushiPressScale(
            child: FushiSkinSwitch(
              material: (BuildContext context) => InkWell(
                key: ValueKey<String>(
                  'music-plugin-artist-link-${artists[i].id}',
                ),
                borderRadius: FushiBorderRadius.chip,
                onTap: () => unawaited(
                  _push(
                    context,
                    MusicPluginArtistPage(
                      manifest: manifest,
                      artist: MusicPluginArtist(
                        id: artists[i].id!,
                        name: artists[i].name,
                      ),
                    ),
                  ),
                ),
                child: Text(
                  artists[i].name,
                  style: style.copyWith(
                    color: linkColor ?? Theme.of(context).colorScheme.primary,
                    decoration: underlineLinks
                        ? TextDecoration.underline
                        : null,
                    decorationColor: underlineLinks ? linkColor : null,
                  ),
                ),
              ),
              apple: (BuildContext context) => FushiAppleRow(
                key: ValueKey<String>(
                  'music-plugin-artist-link-${artists[i].id}',
                ),
                borderRadius: FushiAppleRadii.of(context).badgeRadius,
                onTap: () => unawaited(
                  _push(
                    context,
                    MusicPluginArtistPage(
                      manifest: manifest,
                      artist: MusicPluginArtist(
                        id: artists[i].id!,
                        name: artists[i].name,
                      ),
                    ),
                  ),
                ),
                child: Text(
                  artists[i].name,
                  style: style.copyWith(
                    color: linkColor ?? Theme.of(context).colorScheme.primary,
                    decoration: underlineLinks
                        ? TextDecoration.underline
                        : null,
                    decorationColor: underlineLinks ? linkColor : null,
                  ),
                ),
              ),
            ),
          )
        else
          Text(artists[i].name, style: style),
      ],
    ],
  );
}

/// 专辑 / 歌单详情：封面、标题、艺人（可点）/ 创建者、发行信息 / 播放数、简介（可展开）、
/// 整组播放 / 随机、曲目表（多碟时按碟分组；有 MV 的曲目可直接看 MV）。
class MusicPluginCollectionPage extends ConsumerWidget {
  const MusicPluginCollectionPage.album({
    super.key,
    required this.manifest,
    required MusicPluginAlbum this.album,
  }) : playlist = null;

  const MusicPluginCollectionPage.playlist({
    super.key,
    required this.manifest,
    required MusicPluginPlaylist this.playlist,
  }) : album = null;

  final MusicPluginManifest manifest;
  final MusicPluginAlbum? album;
  final MusicPluginPlaylist? playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MusicPluginPageGuard(
    manager: ref.read(musicHostProvider).musicPluginManager,
    pluginId: manifest.id,
    child: _MusicPluginCollectionPageBody(this),
  );
}

class _MusicPluginCollectionPageBody extends ConsumerStatefulWidget {
  const _MusicPluginCollectionPageBody(this.page);
  final MusicPluginCollectionPage page;

  @override
  ConsumerState<_MusicPluginCollectionPageBody> createState() =>
      _MusicPluginCollectionPageState();
}

typedef _Collection = ({
  MusicPluginAlbum? album,
  MusicPluginPlaylist? playlist,
  List<MusicPluginTrack> tracks,
});

/// 合集封面：平台没给（如「喜欢」歌单常常没有封面）时用第一首
/// 有封面的曲目顶上，和平台客户端的做法一致。
String? _collectionCover(_Collection c) =>
    c.album?.coverUrl ??
    c.playlist?.coverUrl ??
    c.tracks
        .map((MusicPluginTrack t) => t.coverUrl)
        .whereType<String>()
        .firstOrNull;

class _MusicPluginCollectionPageState
    extends ConsumerState<_MusicPluginCollectionPageBody>
    with StateResourceScope<_MusicPluginCollectionPageBody> {
  late Future<_Collection> _data = _load(useCache: true);

  /// 第几次加载：旧一轮的新结果晚到时不覆盖新一轮的。
  int _loadGen = 0;

  /// 歌单模式下订阅的收藏状态：这张歌单是该插件账号的喜欢歌单时，喜欢集合一变就重拉
  /// 曲目（喜欢 / 取消喜欢后列表要跟着变）。专辑模式不订阅。
  MusicPluginFavorites? _favorites;

  /// 上次看到的喜欢集合修订号；null = 还没认出这是喜欢歌单。
  int? _seenLikedRevision;

  @override
  void initState() {
    super.initState();
    if (widget.page.playlist == null) return;
    final MusicPluginFavorites? favorites = ref
        .read(musicHostProvider)
        .musicSession
        .favorites;
    if (favorites == null) return;
    _favorites = favorites;
    listenTo(favorites, _onFavoritesChanged);
    _seenLikedRevision = _likedRevision();
  }

  /// 这张歌单是喜欢歌单时返回喜欢集合修订号，否则 null。
  int? _likedRevision() {
    final MusicPluginFavorites? favorites = _favorites;
    final MusicPluginPlaylist? playlist = widget.page.playlist;
    if (favorites == null || playlist == null) return null;
    if (!favorites.isLikedPlaylist(widget.page.manifest.id, playlist.id)) {
      return null;
    }
    return favorites.likedRevisionOf(widget.page.manifest.id);
  }

  void _onFavoritesChanged() {
    final int? revision = _likedRevision();
    final int? seen = _seenLikedRevision;
    if (revision == null) return;
    _seenLikedRevision = revision;
    // 第一次认出是喜欢歌单只记基线；之后修订号变了才重拉。重拉期间 FutureBuilder
    // 保留旧列表（不闪成加载态）。
    if (seen == null || seen == revision || !mounted) return;
    setState(() {
      _data = _load();
    });
  }

  /// [useCache]：首次打开先显示上次的内容（[musicPluginStaleThenFresh]），新的到了再换上；
  /// 加歌 / 移除、喜欢集合变了、出错重试这些重拉要的就是新内容，不用缓存。
  Future<_Collection> _load({bool useCache = false}) {
    final int gen = ++_loadGen;
    final MusicPluginSource src = ref
        .read(musicHostProvider)
        .musicPluginManager
        .source(widget.page.manifest.id);
    final Future<_Collection> fresh = _fetch(
      src,
      cached: false,
    ).then((_Collection? c) => c!);
    if (!useCache) return fresh;
    return musicPluginStaleThenFresh<_Collection>(
      cached: _fetch(src, cached: true),
      fresh: fresh,
      onFresh: (_Collection c) {
        if (!mounted || gen != _loadGen) return;
        setState(() {
          _data = Future<_Collection>.value(c);
        });
      },
      onFreshError: (Object e) {
        if (!mounted || gen != _loadGen) return;
        FushiToast.show(
          msg: t.music_plugin_refresh_failed(error: musicPluginErrorText(e)),
          severity: ToastSeverity.error,
        );
      },
      onCacheError: logMusicPluginCacheError,
    );
  }

  /// 取一次合集：[cached] = 读上次的缓存（没有时为 null），否则向插件取新的（不为 null）。
  Future<_Collection?> _fetch(
    MusicPluginSource src, {
    required bool cached,
  }) async {
    final MusicPluginAlbum? album = widget.page.album;
    if (album != null) {
      final ({MusicPluginAlbum album, List<MusicPluginTrack> tracks})? r =
          cached ? await src.cachedAlbum(album.id) : await src.album(album.id);
      if (r == null) return null;
      return (
        album: r.album.withCover(r.album.coverUrl ?? album.coverUrl),
        playlist: null,
        tracks: r.tracks,
      );
    }
    final String id = widget.page.playlist!.id;
    final ({MusicPluginPlaylist playlist, List<MusicPluginTrack> tracks})? r =
        cached ? await src.cachedPlaylist(id) : await src.playlist(id);
    if (r == null) return null;
    return (
      album: null,
      playlist: r.playlist.withCover(
        r.playlist.coverUrl ?? widget.page.playlist!.coverUrl,
      ),
      tracks: r.tracks,
    );
  }

  /// 加歌 / 移除后重拉曲目（保留旧列表，不闪加载态）。
  void _reloadTracks() {
    if (!mounted) return;
    setState(() {
      _data = _load();
    });
  }

  /// 曲目行（多碟专辑按碟分组，组内序号与圆角按组算）。
  List<Widget> _trackRows(
    _Collection c,
    void Function({int start, bool shuffle}) play,
  ) {
    final List<MusicPluginTrack> tracks = c.tracks;
    final bool isAlbum = c.album != null;
    final List<({String? title, List<int> indices})> groups =
        _pluginTrackGroups(tracks, isAlbum: isAlbum);
    return <Widget>[
      for (final ({String? title, List<int> indices}) group
          in groups) ...<Widget>[
        if (group.title case final String title)
          FushiSectionTitle.group(
            title,
            key: ValueKey<String>('music-plugin-track-group-$title'),
          ),
        for (int j = 0; j < group.indices.length; j++)
          _TrackRow(
            track: tracks[group.indices[j]],
            index: j,
            count: group.indices.length,
            leadingNumber: isAlbum,
            pluginId: widget.page.manifest.id,
            onPlayMv: _mvAction(
              context,
              ref,
              widget.page.manifest,
              tracks[group.indices[j]],
            ),
            menu: musicPluginTrackMenu(
              context,
              ref,
              widget.page.manifest,
              tracks[group.indices[j]],
              inPlaylist: c.playlist,
              inAlbum: c.album,
              onChanged: _reloadTracks,
            ),
            onTap: () => play(start: group.indices[j]),
          ),
      ],
    ];
  }

  /// 专辑的关联作品（原版 / 译制版 / 同系列……）：段标题 + 每部一行（副行是关系说明）。
  List<Widget> _relatedRows(BuildContext context, _Collection c) {
    final List<MusicPluginRelatedAlbum> related =
        c.album?.related ?? const <MusicPluginRelatedAlbum>[];
    if (related.isEmpty) return const <Widget>[];
    return <Widget>[
      FushiSectionTitle.group(
        t.music_plugin_album_related,
        key: const ValueKey<String>('music-plugin-album-related'),
      ),
      for (int i = 0; i < related.length; i++)
        _EntityRow(
          key: ValueKey<String>('music-plugin-related-${related[i].album.id}'),
          index: i,
          count: related.length,
          cover: related[i].album.coverUrl,
          title: related[i].album.title,
          subtitle: <String>[
            ?related[i].label,
            _pluginAlbumSubtitle(related[i].album),
          ].where((String x) => x.isNotEmpty).join(' · '),
          onTap: () => unawaited(
            _push(
              context,
              MusicPluginCollectionPage.album(
                manifest: widget.page.manifest,
                album: related[i].album,
              ),
            ),
          ),
        ),
    ];
  }

  Widget _header(
    BuildContext context,
    _Collection c,
    void Function({int start, bool shuffle}) play,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicPluginAlbum? album = c.album;
    final MusicPluginPlaylist? playlist = c.playlist;
    final String title = album?.title ?? playlist!.title;
    final String? cover = _collectionCover(c);
    final String? description = album?.description ?? playlist?.description;
    final TextStyle body = context.fushiType.bodyMedium;
    final String meta = <String>[
      if (album != null) ...<String>[
        ?album.code,
        if (album.releaseDate != null)
          t.music_plugin_released_on(date: album.releaseDate!)
        else if (album.year != null)
          '${album.year}',
        ?album.company,
        ?album.language,
        if (album.durationMs case final int ms when ms > 0)
          _pluginAlbumDurationLabel(ms),
        if (album.hasSubtitles case final bool subs)
          subs
              ? t.music_plugin_album_subtitles_yes
              : t.music_plugin_album_subtitles_no,
      ],
      if (playlist?.playCount case final int plays)
        t.music_plugin_play_count(
          count: formatMusicCompactCount(context, plays),
        ),
      t.music_tracks_count(count: c.tracks.length),
      widget.page.manifest.name,
    ].join(' · ');
    final List<Widget> actions = <Widget>[
      FushiPressScale(
        child: FushiFilledButton.icon(
          key: const ValueKey<String>('music_plugin_collection_play'),
          onPressed: c.tracks.isEmpty ? null : play,
          icon: const FushiIcon(FushiIcons.play),
          label: Text(t.music_play_all),
        ),
      ),
      FushiPressScale(
        child: FushiOutlinedButton.icon(
          onPressed: c.tracks.isEmpty ? null : () => play(shuffle: true),
          icon: const FushiIcon(FushiIcons.shuffle),
          label: Text(t.music_shuffle_play),
        ),
      ),
      ..._pluginCollectionActions(
        context,
        ref,
        widget.page.manifest,
        album: album,
        playlist: playlist,
        collected: album?.collected ?? playlist?.collected,
        tracks: c.tracks,
      ),
      if (album?.sourceUrl case final String url)
        FushiPressScale(
          child: FushiOutlinedButton.icon(
            key: const ValueKey<String>('music_plugin_album_open_source'),
            // 插件给的链接只收 https（解析时已核），用户点了才外部打开。
            onPressed: () => unawaited(
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
            ),
            icon: const FushiIcon(FushiIcons.openInNew),
            label: Text(t.music_plugin_album_open_source),
          ),
        ),
    ];
    final String? owner = playlist?.owner;
    final String? tags = playlist != null && playlist.tags.isNotEmpty
        ? playlist.tags.map((String tag) => '#$tag').join('  ')
        : null;
    // 专辑的可点标签（标签 / 声优 / 社团……）：先露一部分，可展开全部。
    final Widget? albumTags = album != null && album.tags.isNotEmpty
        ? MusicPluginTagChips(
            key: const ValueKey<String>('music-plugin-collection-tags'),
            manifest: widget.page.manifest,
            tags: album.tags,
            maxCollapsed: 12,
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacing.gap,
      children: <Widget>[
        MusicDetailHero(
          title: title,
          coverPath: cover,
          eyebrow: album != null
              ? t.music_section_albums
              : t.music_section_playlists,
          byline: album != null && album.artists.isNotEmpty
              ? (BuildContext context, TextStyle style, Color accent) =>
                    _artistLinks(
                      context,
                      widget.page.manifest,
                      album.artists,
                      style,
                      linkColor: accent,
                      underlineLinks: true,
                    )
              : owner == null
              ? null
              : (BuildContext context, TextStyle style, Color _) =>
                    Text(t.music_plugin_playlist_by(name: owner), style: style),
          meta: meta,
          note: tags == null
              ? null
              : (BuildContext context, TextStyle style, Color _) =>
                    Text(tags, style: style),
          actions: actions,
          legacy: Wrap(
            spacing: tokens.spacing.section,
            runSpacing: tokens.spacing.gap,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: <Widget>[
              musicAlbumDetailCover(
                MusicCover(coverPath: cover, size: kMusicAlbumDetailCoverSize),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacing.gap * 0.5,
                  children: <Widget>[
                    Text(title, style: context.fushiType.headlineSmall),
                    if (album != null && album.artists.isNotEmpty)
                      _artistLinks(
                        context,
                        widget.page.manifest,
                        album.artists,
                        context.fushiType.titleMedium,
                      ),
                    if (owner != null)
                      Text(
                        t.music_plugin_playlist_by(name: owner),
                        style: context.fushiType.titleMedium,
                      ),
                    Text(meta, style: body),
                    if (tags != null)
                      Text(tags, style: context.fushiType.bodySmall),
                    Wrap(
                      spacing: tokens.spacing.gap,
                      runSpacing: tokens.spacing.gap,
                      children: actions,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ?albumTags,
        if (description != null)
          _ExpandableText(
            musicIntroPlainText(description),
            key: const ValueKey<String>('music-plugin-collection-description'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.tracks,
    // 原有画法：歌单是多列色块，专辑（各曲同一张封面、曲序有意义）是单列曲目行。
    fallback: widget.page.album != null
        ? MusicViewStyle.list
        : MusicViewStyle.blocks,
    builder: _buildPage,
  );

  Widget _buildPage(BuildContext context, MusicViewStyle layout) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool isAlbum = widget.page.album != null;
    // 曲目区可在色块 / 列表之间切换（墨水屏恒为列表）。
    final bool switchable = musicTrackRowSurfaceActive(context);
    return musicBrowseScaffold(
      context,
      title: widget.page.album?.title ?? widget.page.playlist!.title,
      titleInBody: true,
      actions: <FushiToolbarItem>[
        if (switchable) musicViewStyleToggle(MusicViewKind.tracks, layout),
      ],
      body: (BuildContext context) => FutureBuilder<_Collection>(
        future: _data,
        builder: (BuildContext context, AsyncSnapshot<_Collection> snap) {
          if (snap.hasError) {
            return musicBrowseErrorView(
              context,
              musicPluginErrorText(snap.error!),
              () => setState(() {
                _data = _load();
              }),
            );
          }
          final _Collection? c = snap.data;
          if (c == null) return const FushiLoadingView();
          final String title = c.album?.title ?? c.playlist!.title;
          final String? cover = _collectionCover(c);
          void play({int? start, bool shuffle = false}) => _playTracks(
            ref,
            widget.page.manifest.id,
            c.tracks,
            start: start,
            shuffle: shuffle,
            context: isAlbum
                ? MusicQueueContext.album
                : MusicQueueContext.mixed,
            albumTitle: isAlbum ? title : null,
            coverUrl: isAlbum ? cover : null,
            source: isAlbum
                ? MusicPlaySource.pluginAlbum(
                    widget.page.manifest.id,
                    widget.page.album!.id,
                    title: title,
                    cover: cover,
                  )
                : MusicPlaySource.pluginPlaylist(
                    widget.page.manifest.id,
                    widget.page.playlist!.id,
                    title: title,
                    cover: cover,
                  ),
          );
          final double heroGap = musicDetailHeroGap(
            context,
            tokens.spacing.gap,
          );
          // 重设计外壳、色块样式：曲目排成多列封面色块，按行惰性构建。
          if (musicCoverBlocksActive(context, layout)) {
            return FushiEntranceScope(
              child: CustomScrollView(
                slivers: <Widget>[
                  SliverPadding(
                    padding: musicBrowsePagePadding(context),
                    sliver: SliverMainAxisGroup(
                      slivers: <Widget>[
                        SliverToBoxAdapter(
                          child: FushiStaggeredEntrance(
                            index: 0,
                            child: _header(context, c, play),
                          ),
                        ),
                        SliverToBoxAdapter(child: SizedBox(height: heroGap)),
                        SliverFushiCoverBlocks(
                          itemCount: c.tracks.length,
                          itemBuilder:
                              (
                                BuildContext context,
                                int i,
                                FushiCoverBlockSize size,
                              ) => _TrackRow(
                                track: c.tracks[i],
                                index: i,
                                count: c.tracks.length,
                                pluginId: widget.page.manifest.id,
                                block: size,
                                menu: musicPluginTrackMenu(
                                  context,
                                  ref,
                                  widget.page.manifest,
                                  c.tracks[i],
                                  inPlaylist: c.playlist,
                                  onChanged: _reloadTracks,
                                ),
                                onTap: () => play(start: i),
                              ),
                        ),
                        for (final Widget w in _relatedRows(context, c))
                          SliverToBoxAdapter(child: w),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }
          final List<Widget> children = <Widget>[
            _header(context, c, play),
            ..._trackRows(c, play),
            ..._relatedRows(context, c),
          ];
          return FushiEntranceScope(
            child: ListView.separated(
              padding: musicBrowsePagePadding(context),
              itemCount: children.length,
              separatorBuilder: (_, int i) =>
                  SizedBox(height: i == 0 ? heroGap : 0),
              itemBuilder: fushiStaggeredItemBuilder(
                (BuildContext context, int i) => children[i],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 艺人页的页签（插件没给对应数据 / 能力时不出现）。
enum _ArtistTab { popular, albums, mvs, similar, details }

/// 一个分页列表（艺人专辑 / MV）的加载状态。
class _PagedFeed<T> {
  final List<T> items = <T>[];
  int page = 0;
  bool hasMore = true;
  bool loading = false;
  Object? error;

  bool get started => page > 0 || loading || error != null;
}

typedef _ArtistData = ({
  MusicPluginArtist artist,
  List<MusicPluginAlbum> albums,
  List<MusicPluginTrack> tracks,
});

/// 一位艺人：头部（头像 / 名字 / 别名 / 统计 / 播放热门）+ 分段页签：热门歌曲 / 专辑
/// （分页网格）/ MV（分页网格）/ 详情（简介与分段介绍）。
class MusicPluginArtistPage extends ConsumerWidget {
  const MusicPluginArtistPage({
    super.key,
    required this.manifest,
    required this.artist,
  });

  final MusicPluginManifest manifest;
  final MusicPluginArtist artist;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MusicPluginPageGuard(
    manager: ref.read(musicHostProvider).musicPluginManager,
    pluginId: manifest.id,
    child: _MusicPluginArtistPageBody(this),
  );
}

class _MusicPluginArtistPageBody extends ConsumerStatefulWidget {
  const _MusicPluginArtistPageBody(this.page);
  final MusicPluginArtistPage page;

  @override
  ConsumerState<_MusicPluginArtistPageBody> createState() =>
      _MusicPluginArtistPageState();
}

class _MusicPluginArtistPageState
    extends ConsumerState<_MusicPluginArtistPageBody> {
  static const int _pageSize = 30;

  /// 离底部不到这么多就取下一页。
  static const double _loadMoreExtent = 600;

  late Future<_ArtistData> _data = _load(useCache: true);

  /// 第几次加载：旧一轮的新结果晚到时不覆盖新一轮的。
  int _loadGen = 0;
  final ScrollController _scroll = ScrollController();
  _ArtistTab? _tab;
  List<_ArtistTab> _tabs = const <_ArtistTab>[];
  final _PagedFeed<MusicPluginAlbum> _albums = _PagedFeed<MusicPluginAlbum>();
  final _PagedFeed<MusicPluginMv> _mvs = _PagedFeed<MusicPluginMv>();

  MusicPluginSource get _src => ref
      .read(musicHostProvider)
      .musicPluginManager
      .source(widget.page.manifest.id);

  bool _can(MusicPluginCapability c) => widget.page.manifest.can(c);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// [useCache]：首次打开先显示上次的内容（[musicPluginStaleThenFresh]），新的到了再换上；
  /// 出错重试要的是新内容，不用缓存。
  Future<_ArtistData> _load({bool useCache = false}) {
    final int gen = ++_loadGen;
    final MusicPluginSource src = _src;
    final String id = widget.page.artist.id;
    final Future<_ArtistData> fresh = src
        .artist(id)
        .then((_ArtistData d) => _adopt(d, fresh: true));
    if (!useCache) return fresh;
    return musicPluginStaleThenFresh<_ArtistData>(
      cached: src
          .cachedArtist(id)
          .then((_ArtistData? d) => d == null ? null : _adopt(d, fresh: false)),
      fresh: fresh,
      onFresh: (_ArtistData d) {
        if (!mounted || gen != _loadGen) return;
        setState(() {
          _data = Future<_ArtistData>.value(d);
        });
      },
      onFreshError: (Object e) {
        if (!mounted || gen != _loadGen) return;
        FushiToast.show(
          msg: t.music_plugin_refresh_failed(error: musicPluginErrorText(e)),
          severity: ToastSeverity.error,
        );
      },
      onCacheError: logMusicPluginCacheError,
    );
  }

  /// 换上一份艺人数据：重算页签、取首个页签的分页；相似艺人只按新结果取一次（缓存与新结果
  /// 各取一次是重复的网络请求）。
  _ArtistData _adopt(_ArtistData d, {required bool fresh}) {
    if (mounted) {
      _tabs = _tabsFor(d);
      final _ArtistTab? first = _tab ?? _tabs.firstOrNull;
      if (first != null) _ensureLoaded(first);
      if (fresh) unawaited(_loadSimilar(d));
    }
    return d;
  }

  List<_ArtistTab> _tabsFor(_ArtistData d) => <_ArtistTab>[
    if (d.tracks.isNotEmpty) _ArtistTab.popular,
    if (_can(MusicPluginCapability.artistAlbums) || d.albums.isNotEmpty)
      _ArtistTab.albums,
    if (_can(MusicPluginCapability.artistMvs)) _ArtistTab.mvs,
    // 相似艺人取到才出页签（网易云要登录，取不到不报错、不占位）。
    if (_similar case final List<MusicPluginArtist> s when s.isNotEmpty)
      _ArtistTab.similar,
    if (d.artist.hasDetails) _ArtistTab.details,
  ];

  /// 相似艺人（`artistSimilar`）；null = 没取到 / 没有该能力。
  List<MusicPluginArtist>? _similar;

  Future<void> _loadSimilar(_ArtistData d) async {
    if (!_can(MusicPluginCapability.artistSimilar)) return;
    try {
      final List<MusicPluginArtist> s = await _src.similarArtists(
        widget.page.artist.id,
      );
      if (!mounted || s.isEmpty) return;
      setState(() {
        _similar = s;
        _tabs = _tabsFor(d);
      });
    } on Object catch (e) {
      debugPrint('music plugin similarArtists failed: $e');
    }
  }

  _PagedFeed<Object>? _feedOf(_ArtistTab? tab) => switch (tab) {
    _ArtistTab.albums when _can(MusicPluginCapability.artistAlbums) => _albums,
    _ArtistTab.mvs => _mvs,
    _ => null,
  };

  void _ensureLoaded(_ArtistTab tab) {
    final _PagedFeed<Object>? feed = _feedOf(tab);
    if (feed != null && !feed.started) unawaited(_loadMore(tab));
  }

  /// 当前页签滚到底附近（或首屏没填满）时取下一页。
  void _maybeLoadMore() {
    final _ArtistTab? tab = _tab ?? _tabs.firstOrNull;
    final _PagedFeed<Object>? feed = _feedOf(tab);
    if (feed == null || tab == null) return;
    if (feed.loading || !feed.hasMore || feed.error != null) return;
    if (!_scroll.hasClients) return;
    if (_scroll.position.extentAfter < _loadMoreExtent) {
      unawaited(_loadMore(tab));
    }
  }

  Future<void> _loadMore(_ArtistTab tab) async {
    final _PagedFeed<Object>? feed = _feedOf(tab);
    if (feed == null || feed.loading || !feed.hasMore) return;
    setState(() {
      feed.loading = true;
      feed.error = null;
    });
    try {
      final MusicPluginPage<Object> page = tab == _ArtistTab.albums
          ? await _src.artistAlbums(
              widget.page.artist.id,
              page: feed.page,
              pageSize: _pageSize,
            )
          : await _src.artistMvs(
              widget.page.artist.id,
              page: feed.page,
              pageSize: _pageSize,
            );
      if (!mounted) return;
      setState(() {
        feed.items.addAll(page.items);
        feed.page++;
        feed.hasMore = page.hasMore && page.items.isNotEmpty;
        feed.loading = false;
      });
      // 一页没填满视口时滚动不会发生，帧后再看一次。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeLoadMore();
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        feed.error = e;
        feed.loading = false;
      });
    }
  }

  void _select(_ArtistTab tab) {
    setState(() {
      _tab = tab;
    });
    _ensureLoaded(tab);
  }

  String _tabLabel(_ArtistTab tab) => switch (tab) {
    _ArtistTab.popular => t.music_plugin_popular,
    _ArtistTab.albums => t.music_section_albums,
    _ArtistTab.mvs => t.music_mv_section,
    _ArtistTab.similar => t.music_artist_similar,
    _ArtistTab.details => t.music_plugin_artist_tab_details,
  };

  Widget _header(BuildContext context, _ArtistData d) {
    final MusicPluginArtist a = d.artist;
    final String stats = musicPluginArtistStatsText(context, a.stats);
    final String? bioSummary = switch (a.description) {
      final String d => musicIntroSummary(d),
      null => null,
    };
    void play({bool shuffle = false}) =>
        _playTracks(ref, widget.page.manifest.id, d.tracks, shuffle: shuffle);
    final String meta = <String>[
      if (stats.isNotEmpty) stats,
      widget.page.manifest.name,
    ].join(' · ');
    final List<Widget> actions = <Widget>[
      if (d.tracks.isNotEmpty) ...<Widget>[
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('music-plugin-artist-play-popular'),
            onPressed: play,
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.music_plugin_artist_play_popular),
          ),
        ),
        FushiPressScale(
          child: FushiOutlinedButton.icon(
            onPressed: () => play(shuffle: true),
            icon: const FushiIcon(FushiIcons.shuffle),
            label: Text(t.music_shuffle_play),
          ),
        ),
      ],
      ..._followAction(a),
    ];
    final String? avatarPath = a.coverUrl ?? widget.page.artist.coverUrl;
    // 重设计外壳：头像（正圆）压在取色色块上，艺人名做水印大字；别名 / 简介摘要
    // 进色块文字区（简介摘要照旧可点、跳「详情」页签）。
    return MusicDetailHero(
      title: a.name,
      coverPath: avatarPath,
      roundCover: true,
      eyebrow: t.music_section_artists,
      byline: a.aliases.isEmpty
          ? null
          : (BuildContext context, TextStyle style, Color _) => Text(
              a.aliases.join(' / '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
      meta: meta,
      note: switch (bioSummary) {
        final String bio =>
          (BuildContext context, TextStyle style, Color _) => FushiPressScale(
            child: FushiSkinSwitch(
              material: (BuildContext context) => InkWell(
                key: const ValueKey<String>('music-plugin-artist-bio'),
                borderRadius: FushiBorderRadius.card,
                onTap: () => _select(_ArtistTab.details),
                child: Text(
                  bio,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
              apple: (BuildContext context) => FushiAppleRow(
                key: const ValueKey<String>('music-plugin-artist-bio'),
                borderRadius: FushiAppleRadii.of(context).highlightRadius,
                onTap: () => _select(_ArtistTab.details),
                child: Text(
                  bio,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ),
          ),
        null => null,
      },
      actions: actions,
      legacy: _legacyHeader(context, d, play),
    );
  }

  /// 墨水屏下的原版头部（头像 + 名字 + 别名 / 统计 / 简介 + 按钮）。
  Widget _legacyHeader(
    BuildContext context,
    _ArtistData d,
    void Function({bool shuffle}) play,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicPluginArtist a = d.artist;
    const double avatar = 144;
    final String stats = musicPluginArtistStatsText(context, a.stats);
    final String? bioSummary = switch (a.description) {
      final String d => musicIntroSummary(d),
      null => null,
    };
    final TextStyle muted = context.fushiType.bodyMedium.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Wrap(
      spacing: tokens.spacing.section,
      runSpacing: tokens.spacing.gap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        // 艺人头像是圆的，不是唱片，不套专辑材质（与列表行 / 搜索卡一致）。
        SizedBox.square(
          dimension: avatar,
          child: MusicCover(
            coverPath: a.coverUrl ?? widget.page.artist.coverUrl,
            size: avatar,
            // 艺人头像是正圆：半径随头像尺寸走，是几何而非圆角档位。
            borderRadius: BorderRadius.all(Radius.circular(avatar / 2)),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacing.gap * 0.5,
            children: <Widget>[
              Text(
                a.name,
                style: context.fushiType.headlineMedium.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (a.aliases.isNotEmpty)
                Text(
                  a.aliases.join(' / '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              Text(
                <String>[
                  if (stats.isNotEmpty) stats,
                  widget.page.manifest.name,
                ].join(' · '),
                style: context.fushiType.bodyMedium,
              ),
              // 简介摘要：第一行正文（跳过百科信息框）三行截断，点一下跳到「详情」页签看全文。
              if (bioSummary case final String bio)
                FushiPressScale(
                  child: InkWell(
                    key: const ValueKey<String>('music-plugin-artist-bio'),
                    borderRadius: FushiBorderRadius.card,
                    onTap: () => _select(_ArtistTab.details),
                    child: Text(
                      bio,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ),
                ),
              if (d.tracks.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(top: tokens.spacing.gap * 0.5),
                  child: Wrap(
                    spacing: tokens.spacing.gap,
                    runSpacing: tokens.spacing.gap,
                    children: <Widget>[
                      FushiPressScale(
                        child: FushiFilledButton.icon(
                          key: const ValueKey<String>(
                            'music-plugin-artist-play-popular',
                          ),
                          onPressed: play,
                          icon: const FushiIcon(FushiIcons.play),
                          label: Text(t.music_plugin_artist_play_popular),
                        ),
                      ),
                      FushiPressScale(
                        child: FushiOutlinedButton.icon(
                          onPressed: () => play(shuffle: true),
                          icon: const FushiIcon(FushiIcons.shuffle),
                          label: Text(t.music_shuffle_play),
                        ),
                      ),
                      ..._followAction(a),
                    ],
                  ),
                ),
              if (d.tracks.isEmpty) ..._followAction(a),
            ],
          ),
        ),
      ],
    );
  }

  /// 「关注」切换按钮；插件不支持时为空。
  List<Widget> _followAction(MusicPluginArtist a) => _pluginFollowActions(
    widget.page.manifest,
    widget.page.artist.id,
    followed: a.collected,
  );

  /// 分页列表尾部：加载中 / 出错重试 / 空。
  Widget _feedFooter(_ArtistTab tab, _PagedFeed<Object> feed) {
    if (feed.error case final Object e) {
      return Row(
        children: <Widget>[
          Expanded(
            child: Text(
              musicPluginErrorText(e),
              style: context.fushiType.bodySmall,
            ),
          ),
          FushiPressScale(
            child: FushiTextButton(
              onPressed: () => unawaited(_loadMore(tab)),
              child: Text(t.retry),
            ),
          ),
        ],
      );
    }
    if (feed.loading || feed.hasMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: FushiLinearProgressIndicator(),
      );
    }
    if (feed.items.isEmpty) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.music,
        message: t.music_server_search_empty,
      );
    }
    return const SizedBox.shrink();
  }

  SliverGridDelegate _mvGridDelegate(BuildContext context, double width) {
    const double maxExtent = 280;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double spacing = tokens.spacing.gap * 1.5;
    final double available = math.max(1, width - tokens.spacing.page * 2);
    final int columns = (available / (maxExtent + spacing)).ceil().clamp(
      1,
      1 << 10,
    );
    final double cardWidth = (available - (columns - 1) * spacing) / columns;
    return SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: maxExtent,
      mainAxisSpacing: spacing,
      crossAxisSpacing: spacing,
      mainAxisExtent: cardWidth * 9 / 16 + ShelfCardMeta.heightFor(context),
    );
  }

  List<Widget> _detailChildren(MusicPluginArtist a) => <Widget>[
    if (a.description case final String desc) ...<Widget>[
      FushiSectionTitle(t.music_plugin_artist_bio),
      ..._introBlocks(context, desc),
    ],
    for (final MusicPluginIntroSection s in a.intro) ...<Widget>[
      if (s.title case final String title) FushiSectionTitle(title),
      ..._introBlocks(context, s.text),
    ],
    if (!a.hasDetails)
      FushiPlaceholderMessage(
        icon: FushiIcons.info,
        message: t.music_plugin_artist_no_details,
      ),
  ];

  /// 页签记样式的视图种类与原有画法；MV / 详情没有。
  static (MusicViewKind, MusicViewStyle)? _tabViewKind(_ArtistTab? tab) =>
      switch (tab) {
        _ArtistTab.popular => (MusicViewKind.tracks, MusicViewStyle.list),
        _ArtistTab.albums => (MusicViewKind.albums, MusicViewStyle.blocks),
        _ArtistTab.similar => (MusicViewKind.artists, MusicViewStyle.list),
        _ArtistTab.mvs || _ArtistTab.details || null => null,
      };

  /// [tab] 在本页生效的样式（没有样式的页签给列表，不用）。
  MusicViewStyle _tabStyle(BuildContext context, _ArtistTab? tab) {
    final (MusicViewKind, MusicViewStyle)? view = _tabViewKind(tab);
    return view == null
        ? MusicViewStyle.list
        : musicViewStyleOf(context, view.$1, view.$2);
  }

  /// 当前页签的内容（sliver）。
  List<Widget> _content(
    BuildContext context,
    _ArtistData d,
    _ArtistTab tab,
    double width,
  ) {
    final MusicViewStyle style = _tabStyle(context, tab);
    final bool blocks = musicCoverBlocksActive(context, style);
    switch (tab) {
      case _ArtistTab.popular when blocks:
        return <Widget>[
          SliverFushiCoverBlocks(
            layout: shellContentLayoutOf(context),
            itemCount: d.tracks.length,
            itemBuilder:
                (BuildContext context, int i, FushiCoverBlockSize size) =>
                    musicPluginItemBlock(
                      context,
                      ref,
                      widget.page.manifest,
                      d.tracks,
                      i,
                      size,
                    ),
          ),
        ];
      case _ArtistTab.popular:
        return <Widget>[
          SliverList(
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                (BuildContext context, int i) => _TrackRow(
                  track: d.tracks[i],
                  index: i,
                  count: d.tracks.length,
                  pluginId: widget.page.manifest.id,
                  onPlayMv: _mvAction(
                    context,
                    ref,
                    widget.page.manifest,
                    d.tracks[i],
                  ),
                  menu: musicPluginTrackMenu(
                    context,
                    ref,
                    widget.page.manifest,
                    d.tracks[i],
                  ),
                  onTap: () => _playTracks(
                    ref,
                    widget.page.manifest.id,
                    d.tracks,
                    start: i,
                  ),
                ),
              ),
              childCount: d.tracks.length,
            ),
          ),
        ];
      case _ArtistTab.albums:
        final bool paged = _can(MusicPluginCapability.artistAlbums);
        final List<MusicPluginAlbum> albums = paged ? _albums.items : d.albums;
        final Widget? footer = paged
            ? SliverToBoxAdapter(child: _feedFooter(tab, _albums))
            : null;
        if (style == MusicViewStyle.list) {
          return <Widget>[
            SliverList(
              delegate: SliverChildBuilderDelegate(
                fushiStaggeredItemBuilder(
                  (BuildContext context, int i) => musicPluginItemTile(
                    context,
                    ref,
                    widget.page.manifest,
                    albums,
                    i,
                  ),
                ),
                childCount: albums.length,
              ),
            ),
            ?footer,
          ];
        }
        if (musicRecommendPosterMode(context)) {
          return <Widget>[
            SliverFushiCoverBlocks(
              layout: shellContentLayoutOf(context),
              itemCount: albums.length,
              itemBuilder:
                  (BuildContext context, int i, FushiCoverBlockSize size) =>
                      musicPluginItemBlock(
                        context,
                        ref,
                        widget.page.manifest,
                        albums,
                        i,
                        size,
                      ),
            ),
            ?footer,
          ];
        }
        return <Widget>[
          SliverGrid(
            gridDelegate: musicAlbumGridDelegate(context, width),
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                (BuildContext context, int i) => _PluginAlbumCard(
                  key: ValueKey<String>(
                    'music-plugin-artist-album-${albums[i].id}',
                  ),
                  manifest: widget.page.manifest,
                  album: albums[i],
                ),
              ),
              childCount: albums.length,
            ),
          ),
          ?footer,
        ];
      case _ArtistTab.mvs:
        return <Widget>[
          SliverGrid(
            gridDelegate: _mvGridDelegate(context, width),
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                (BuildContext context, int i) => _PluginMvCard(
                  key: ValueKey<String>('music-plugin-mv-${_mvs.items[i].id}'),
                  mv: _mvs.items[i],
                  onTap: () => unawaited(
                    _openPluginMv(
                      context,
                      ref,
                      widget.page.manifest,
                      mvId: _mvs.items[i].id,
                      title: _mvs.items[i].title,
                      artist: _mvs.items[i].artists.isEmpty
                          ? d.artist.name
                          : _mvs.items[i].artistText,
                      coverUrl: _mvs.items[i].coverUrl,
                    ),
                  ),
                ),
              ),
              childCount: _mvs.items.length,
            ),
          ),
          SliverToBoxAdapter(child: _feedFooter(tab, _mvs)),
        ];
      case _ArtistTab.similar:
        final List<MusicPluginArtist> similar =
            _similar ?? const <MusicPluginArtist>[];
        if (blocks) {
          return <Widget>[
            SliverFushiCoverBlocks(
              layout: shellContentLayoutOf(context),
              itemCount: similar.length,
              itemBuilder:
                  (BuildContext context, int i, FushiCoverBlockSize size) =>
                      musicPluginItemBlock(
                        context,
                        ref,
                        widget.page.manifest,
                        similar,
                        i,
                        size,
                      ),
            ),
          ];
        }
        return <Widget>[
          SliverList(
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                (BuildContext context, int i) => musicPluginItemTile(
                  context,
                  ref,
                  widget.page.manifest,
                  similar,
                  i,
                ),
              ),
              childCount: similar.length,
            ),
          ),
        ];
      case _ArtistTab.details:
        final List<Widget> children = _detailChildren(d.artist);
        return <Widget>[
          SliverList(
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                (BuildContext context, int i) => children[i],
              ),
              childCount: children.length,
            ),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MusicViewStyleStore.instance,
    builder: (BuildContext context, Widget? _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final _ArtistTab? shownTab = _tabs.contains(_tab)
        ? _tab
        : _tabs.firstOrNull;
    final (MusicViewKind, MusicViewStyle)? view =
        musicViewStyleSwitchable(context) ? _tabViewKind(shownTab) : null;
    return musicBrowseScaffold(
      context,
      title: widget.page.artist.name,
      titleInBody: true,
      // 当前页签（热门歌曲 / 专辑 / 相似艺人）的「色块 / 列表」切换键。
      actions: <FushiToolbarItem>[
        if (view != null)
          musicViewStyleToggle(view.$1, _tabStyle(context, shownTab)),
      ],
      body: (BuildContext context) => FutureBuilder<_ArtistData>(
        future: _data,
        builder: (BuildContext context, AsyncSnapshot<_ArtistData> snap) {
          if (snap.hasError) {
            return musicBrowseErrorView(
              context,
              musicPluginErrorText(snap.error!),
              () => setState(() {
                _data = _load();
              }),
            );
          }
          final _ArtistData? d = snap.data;
          if (d == null) return const FushiLoadingView();
          final FushiDesignTokens tokens = FushiDesignTokens.of(context);
          final List<_ArtistTab> tabs = _tabs;
          final _ArtistTab? tab = tabs.contains(_tab) ? _tab : tabs.firstOrNull;
          final EdgeInsets pad = musicBrowsePagePadding(context);
          return LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) =>
                ShelfCoverMaterialScope(
                  material: ShelfCoverMaterial.glossyAlbum,
                  child: FushiEntranceScope(
                    replayKey: tab,
                    child: CustomScrollView(
                      key: const ValueKey<String>('music-plugin-artist-scroll'),
                      controller: _scroll,
                      slivers: <Widget>[
                        SliverPadding(
                          padding: pad.copyWith(bottom: 0),
                          sliver: SliverList.list(
                            children: <Widget>[
                              FushiStaggeredEntrance(
                                index: 0,
                                child: _header(context, d),
                              ),
                              SizedBox(height: tokens.spacing.section),
                              if (tabs.length > 1 && tab != null) ...<Widget>[
                                FushiStaggeredEntrance(
                                  index: 1,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: adaptiveSegmentedButton<_ArtistTab>(
                                      context: context,
                                      segments: <ButtonSegment<_ArtistTab>>[
                                        for (final _ArtistTab x in tabs)
                                          ButtonSegment<_ArtistTab>(
                                            value: x,
                                            label: Text(_tabLabel(x)),
                                          ),
                                      ],
                                      selected: <_ArtistTab>{tab},
                                      onSelectionChanged: (Set<_ArtistTab> s) =>
                                          _select(s.first),
                                    ),
                                  ),
                                ),
                                SizedBox(height: tokens.spacing.section),
                              ],
                            ],
                          ),
                        ),
                        if (tab == null)
                          SliverToBoxAdapter(
                            child: FushiPlaceholderMessage(
                              icon: FushiIcons.music,
                              message: t.music_server_search_empty,
                            ),
                          )
                        else
                          SliverPadding(
                            padding: pad.copyWith(top: 0),
                            sliver: SliverMainAxisGroup(
                              slivers: _content(context, d, tab, c.maxWidth),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
          );
        },
      ),
    );
  }
}

/// 艺人页专辑网格的一张卡（专辑材质，悬停不放大）。
class _PluginAlbumCard extends ConsumerWidget {
  const _PluginAlbumCard({
    super.key,
    required this.manifest,
    required this.album,
  });

  final MusicPluginManifest manifest;
  final MusicPluginAlbum album;

  @override
  Widget build(BuildContext context, WidgetRef ref) => musicWithContextMenu(
    musicPluginEntityMenu(context, ref, manifest, album),
    _card(context),
  );

  Widget _card(BuildContext context) => FushiHoverLift(
    scale: kMusicHoverLiftScale,
    builder: (BuildContext context, bool _) => shelfCoverCard(
      onTap: () => unawaited(
        _push(
          context,
          MusicPluginCollectionPage.album(manifest: manifest, album: album),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AspectRatio(
            aspectRatio: kShelfAlbumAspectRatio,
            child: ShelfCoverFrame(
              child: MusicCover(coverPath: album.coverUrl),
            ),
          ),
          ShelfCardMeta(
            title: album.title,
            subtitle: <String>[
              if (album.releaseDate != null)
                album.releaseDate!
              else if (album.year != null)
                '${album.year}',
              if (album.trackCount != null)
                t.music_tracks_count(count: album.trackCount!),
            ].join(' · '),
          ),
        ],
      ),
    ),
  );
}

/// MV 网格的一张卡：16:9 封面（同一份专辑材质框，只是横版），时长 / 播放量 / 发布日期
/// 进副行（封面不压角标）。
class _PluginMvCard extends StatelessWidget {
  const _PluginMvCard({super.key, required this.mv, required this.onTap});

  final MusicPluginMv mv;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FushiHoverLift(
    scale: kMusicHoverLiftScale,
    builder: (BuildContext context, bool _) => shelfCoverCard(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ShelfCoverFrame(child: MusicCover(coverPath: mv.coverUrl)),
          ),
          ShelfCardMeta(
            title: mv.title,
            leadingIcon: FushiIcons.video,
            subtitle: <String>[
              if (mv.durationMs != null) formatMusicDuration(mv.durationMs),
              if (mv.playCount case final int plays)
                t.music_plugin_play_count(
                  count: formatMusicCompactCount(context, plays),
                ),
              ?mv.publishDate,
            ].join(' · '),
          ),
        ],
      ),
    ),
  );
}
