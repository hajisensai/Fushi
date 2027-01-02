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

/// 艺人统计（单曲 / 专辑 / MV / 粉丝；0 与缺失不显示）。
List<String> _pluginArtistStats(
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
  ];
}

/// 艺人统计一行。
String musicPluginArtistStatsText(
  BuildContext context,
  MusicPluginArtistStats s,
) => _pluginArtistStats(context, s).join(' · ');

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

/// [tracks] 里有没有能看 MV 的（[_mvAction] 不为 null 的）。
bool _anyMv(MusicPluginManifest manifest, List<MusicPluginTrack> tracks) =>
    manifest.can(MusicPluginCapability.mvStream) &&
    tracks.any((MusicPluginTrack t) => t.mvId != null);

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

/// 打开 [artist] 的艺人页；插件不支持 artist 或没有 id 时为 null（不可点）。
VoidCallback? _openArtist(
  BuildContext context,
  MusicPluginManifest manifest,
  MusicPluginArtistRef artist, {
  String? coverUrl,
}) {
  final String? id = artist.id;
  if (id == null || !manifest.can(MusicPluginCapability.artist)) return null;
  return () => unawaited(
    _push(
      context,
      MusicPluginArtistPage(
        manifest: manifest,
        artist: MusicPluginArtist(
          id: id,
          name: artist.name,
          coverUrl: coverUrl,
        ),
      ),
    ),
  );
}

/// 各自可点的艺人名（进艺人页）；不可点的是普通文字。
Widget _artistLinks(
  BuildContext context,
  MusicPluginManifest manifest,
  List<MusicPluginArtistRef> artists,
  TextStyle style,
) => Wrap(
  crossAxisAlignment: WrapCrossAlignment.center,
  children: <Widget>[
    for (final (int i, MusicPluginArtistRef a) in artists.indexed) ...<Widget>[
      if (i > 0) Text(' / ', style: style),
      if (_openArtist(context, manifest, a) case final VoidCallback open)
        BookDetailTap(
          key: ValueKey<String>('music-plugin-artist-link-${a.id}'),
          onTap: open,
          child: Text(a.name, style: style),
        )
      else
        Text(a.name, style: style),
    ],
  ],
);

/// 详情页的曲目行够宽才把专辑名单独成列，不够时并进副行。
const double _kPluginAlbumColumnMinWidth = 640;

/// 窄于它（手机）时副行只写歌手。
const double _kPluginCompactRowMaxWidth = 480;

/// 专辑 / 歌单详情，与本地专辑 / 歌单同一套三栏（[BookDetailLayout]）：封面与动作 |
/// 标题与曲目表（多碟 / 有分组时分段，有 MV 的曲目可直接看 MV）| 简介、资料、常听的歌手
/// 或关联作品。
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
    with
        StateResourceScope<_MusicPluginCollectionPageBody>,
        _PluginCollectAction<_MusicPluginCollectionPageBody> {
  /// 「在歌单里找」。过滤只影响列表显示：点一首仍以整张歌单为队列。
  final TextEditingController _find = TextEditingController();
  final FocusNode _findFocus = FocusNode(debugLabel: 'music-plugin-find');

  /// 歌单曲目那个懒列表（「定位到正在播」按它滚）；色块排法时 [_blocks] 是画它的组件。
  final GlobalKey _rows = GlobalKey();
  SliverFushiCoverBlocks? _blocks;

  /// 引擎此刻播的曲目（不管是不是这一页的）。
  String? _playingUid;

  MusicPluginCollectionIndex? _index;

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
    onTeardown(_findFocus.dispose);
    onTeardown(_find.dispose);
    if (widget.page.playlist == null) return;
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    _playingUid = engine.current?.trackUid;
    listenTo(engine, () {
      final String? uid = engine.current?.trackUid;
      if (!mounted || uid == _playingUid) return;
      setState(() => _playingUid = uid);
    });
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

  MusicPluginCollectionIndex _indexOf(_Collection c) {
    final MusicPluginCollectionIndex? index = _index;
    if (index != null && identical(index.tracks, c.tracks)) return index;
    return _index = MusicPluginCollectionIndex(
      c.tracks,
      declaredCount: c.playlist?.trackCount,
    );
  }

  /// 第 [i] 首的行；[detail] 见 [_TrackRow.detail]。
  Widget _trackRow(
    _Collection c,
    int i,
    void Function({int? start, bool shuffle}) play, {
    required int index,
    required int count,
    FushiCoverBlockSize? block,
    _TrackRowDetail detail = const _TrackRowDetail(),
  }) {
    final MusicPluginTrack track = c.tracks[i];
    final MusicPluginAlbum? album = c.album;
    return _TrackRow(
      track: track,
      index: index,
      count: count,
      leadingNumber: album != null,
      pluginId: widget.page.manifest.id,
      block: block,
      detail: album == null
          ? detail
          : _TrackRowDetail(
              albumArtist: album.artists
                  .map((MusicPluginArtistRef a) => a.name)
                  .join(' / '),
            ),
      onPlayMv: _mvAction(context, ref, widget.page.manifest, track),
      menu: musicPluginTrackMenu(
        context,
        ref,
        widget.page.manifest,
        track,
        inPlaylist: c.playlist,
        inAlbum: album,
        onChanged: _reloadTracks,
      ),
      onTap: () => play(start: i),
    );
  }

  /// 一段曲目（[shown] 是曲目下标）的 sliver：色块或懒建的行，行排 [columns] 列。
  Widget _trackSliver(
    _Collection c,
    List<int> shown,
    void Function({int? start, bool shuffle}) play, {
    bool blocks = false,
    int columns = 1,
    Key? listKey,
  }) {
    if (blocks) {
      final SliverFushiCoverBlocks sliver = SliverFushiCoverBlocks(
        listKey: listKey,
        itemCount: shown.length,
        itemBuilder: (BuildContext context, int i, FushiCoverBlockSize size) =>
            _trackRow(
              c,
              shown[i],
              play,
              index: i,
              count: shown.length,
              block: size,
            ),
      );
      if (listKey != null) _blocks = sliver;
      return sliver;
    }
    if (listKey != null) _blocks = null;
    final bool hasMv = _anyMv(widget.page.manifest, c.tracks);
    return MusicDetailRows(
      child: FushiSliverWidthBuilder(
        builder: (BuildContext context, double width) {
          Widget row(BuildContext context, int i) => _trackRow(
            c,
            shown[i],
            play,
            index: i,
            count: shown.length,
            detail: _TrackRowDetail.forWidth(context, width, hasMv: hasMv),
          );
          return SliverList(
            key: listKey,
            delegate: SliverChildBuilderDelegate(
              fushiStaggeredItemBuilder(
                columns == 1
                    ? row
                    : (BuildContext context, int r) => musicTrackGridRow(
                        context: context,
                        row: r,
                        cols: columns,
                        itemCount: shown.length,
                        itemBuilder: row,
                      ),
              ),
              childCount: (shown.length / columns).ceil(),
            ),
          );
        },
      ),
    );
  }

  /// 滚到正在播的那首；被「在歌单里找」滤掉时先清掉过滤。
  void _locate(MusicPluginCollectionIndex index, int track) {
    int at = index.find(_find.text).indexOf(track);
    if (at >= 0) {
      _scrollTo(at);
      return;
    }
    at = track;
    _find.clear();
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollTo(at);
    });
  }

  void _scrollTo(int item) {
    final SliverFushiCoverBlocks? blocks = _blocks;
    final RenderObject? list = _rows.currentContext?.findRenderObject();
    if (list is! RenderSliver) return;
    scrollToWorkItem(
      rowsKey: _rows,
      index: blocks?.rowOf(item, list.constraints.crossAxisExtent) ?? item,
      duration: FushiMotion.medium,
    );
  }

  /// 专辑的关联作品（原版 / 译制版 / 同系列……），副行是关系说明。
  Widget? _related(BuildContext context, MusicPluginAlbum? album) {
    final List<MusicPluginRelatedAlbum> related =
        album?.related ?? const <MusicPluginRelatedAlbum>[];
    if (related.isEmpty) return null;
    final MusicPluginManifest manifest = widget.page.manifest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        BookDetailSectionTitle(
          t.music_plugin_album_related,
          key: const ValueKey<String>('music-plugin-album-related'),
          top: 0,
        ),
        for (final MusicPluginRelatedAlbum r in related)
          musicWithContextMenu(
            musicPluginEntityMenu(context, ref, manifest, r.album),
            MusicDetailLinkRow(
              key: ValueKey<String>('music-plugin-related-${r.album.id}'),
              coverPath: r.album.coverUrl,
              title: r.album.title,
              subtitle: <String>[
                ?r.label,
                _pluginAlbumSubtitle(r.album),
              ].where((String x) => x.isNotEmpty).join(' · '),
              onTap: () => unawaited(
                _push(
                  context,
                  MusicPluginCollectionPage.album(
                    manifest: manifest,
                    album: r.album,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 「常听的歌手」：按这张歌单已加载的曲目数统计。
  Widget? _topArtists(BuildContext context, MusicPluginCollectionIndex index) {
    if (index.topArtists.isEmpty) return null;
    return Column(
      key: const ValueKey<String>('music-plugin-top-artists'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        BookDetailSectionTitle(t.music_detail_top_artists, top: 0),
        for (final MusicPluginTopArtist a in index.topArtists)
          MusicDetailLinkRow(
            key: ValueKey<String>(
              'music-plugin-top-artist-${a.artist.id ?? a.artist.name}',
            ),
            coverPath: a.coverUrl,
            round: true,
            title: a.artist.name,
            trailing: t.music_tracks_count(count: a.count),
            onTap: _openArtist(context, widget.page.manifest, a.artist),
          ),
        if (index.partial)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              t.music_detail_top_artists_partial(count: index.tracks.length),
              style: context.fushiType.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  List<BookDetailMeta> _meta(
    BuildContext context,
    _Collection c,
    MusicPluginCollectionIndex index,
  ) => <BookDetailMeta>[
    if (c.album != null) BookDetailMeta(t.music_detail_kind_album),
    BookDetailMeta(t.music_tracks_count(count: index.total)),
    if (c.album?.durationMs case final int ms when ms > 0)
      BookDetailMeta(_pluginAlbumDurationLabel(ms)),
    if (c.album?.hasSubtitles case final bool subtitles)
      BookDetailMeta(
        subtitles
            ? t.music_plugin_album_subtitles_yes
            : t.music_plugin_album_subtitles_no,
      ),
    if (c.playlist?.playCount case final int plays)
      BookDetailMeta(
        t.music_plugin_play_count(
          count: formatMusicCompactCount(context, plays),
        ),
      ),
    BookDetailMeta(widget.page.manifest.name),
    for (final String tag in c.playlist?.tags ?? const <String>[])
      BookDetailMeta('#$tag'),
  ];

  List<(String, String)> _facts(BuildContext context, _Collection c) {
    final MusicPluginAlbum? album = c.album;
    return <(String, String)>[
      if (album?.releaseDate ?? album?.year?.toString() case final String date)
        (t.music_detail_info_released, date),
      if (album?.company case final String company)
        (t.music_detail_info_publisher, company),
      if (album?.code case final String code) (t.music_detail_info_code, code),
      if (album?.language case final String language)
        (t.music_detail_info_language, language),
      if (c.playlist?.owner case final String owner)
        (t.music_detail_info_owner, owner),
      (t.music_detail_info_source, widget.page.manifest.name),
      if (c.playlist?.playCount case final int plays)
        (
          t.music_detail_info_plays,
          NumberFormat.decimalPattern('en').format(plays),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => MusicViewStyleBuilder(
    // 专辑里每首封面都一样：同本地专辑页，只分单列 / 双列。
    kind: widget.page.playlist == null
        ? MusicViewKind.albumTracks
        : MusicViewKind.tracks,
    fallback: MusicViewStyle.list,
    builder: _buildPage,
  );

  Widget _buildPage(BuildContext context, MusicViewStyle style) {
    final Map<_PluginCollectKey, bool> collected = ref.watch(
      _pluginCollectedProvider,
    );
    return FutureBuilder<_Collection>(
      future: _data,
      builder: (BuildContext context, AsyncSnapshot<_Collection> snap) {
        final _Collection? c = snap.hasError ? null : snap.data;
        return MusicDetailScaffold(
          title:
              c?.album?.title ??
              c?.playlist?.title ??
              widget.page.album?.title ??
              widget.page.playlist!.title,
          coverPath: c == null
              ? widget.page.album?.coverUrl ?? widget.page.playlist?.coverUrl
              : _collectionCover(c),
          body: (BuildContext context) {
            if (snap.hasError) {
              return musicBrowseErrorView(
                context,
                musicPluginErrorText(snap.error!),
                () => setState(() {
                  _data = _load();
                }),
              );
            }
            return c == null
                ? const FushiLoadingView()
                : _layout(context, style, c, collected);
          },
        );
      },
    );
  }

  Widget _layout(
    BuildContext context,
    MusicViewStyle style,
    _Collection c,
    Map<_PluginCollectKey, bool> collected,
  ) {
    final MusicPluginManifest manifest = widget.page.manifest;
    final MusicPluginAlbum? album = c.album;
    final MusicPluginPlaylist? playlist = c.playlist;
    final String title = album?.title ?? playlist!.title;
    final String? cover = _collectionCover(c);
    final MusicPluginCollectionIndex index = _indexOf(c);
    void play({int? start, bool shuffle = false}) => _playTracks(
      ref,
      manifest.id,
      c.tracks,
      start: start,
      shuffle: shuffle,
      context: album != null
          ? MusicQueueContext.album
          : MusicQueueContext.mixed,
      albumTitle: album == null ? null : title,
      coverUrl: album == null ? null : cover,
      source: album != null
          ? MusicPlaySource.pluginAlbum(
              manifest.id,
              widget.page.album!.id,
              title: title,
              cover: cover,
            )
          : MusicPlaySource.pluginPlaylist(
              manifest.id,
              widget.page.playlist!.id,
              title: title,
              cover: cover,
            ),
    );
    final String? uid = _playingUid;
    final int playing = playlist == null || uid == null
        ? -1
        : c.tracks.indexWhere(
            (MusicPluginTrack x) =>
                musicPluginTrackUid(manifest.id, x.id) == uid,
          );
    final String? description = album?.description ?? playlist?.description;
    return BookDetailLayout(
      title: title,
      coverShape: BookDetailCoverShape.album,
      coverImage: null,
      cover: MusicCover(
        coverPath: cover,
        title: title,
        borderRadius: FushiM3eShape.cardRadius,
      ),
      byline: album == null || album.artists.isEmpty
          ? null
          : (BuildContext context, TextStyle style) =>
                _artistLinks(context, manifest, album.artists, style),
      meta: _meta(context, c, index),
      primaryAction: MusicDetailPlayButtons(
        playKey: const ValueKey<String>('music_plugin_collection_play'),
        onPlay: c.tracks.isEmpty ? null : play,
        shuffleKey: const ValueKey<String>('music_plugin_collection_shuffle'),
        onShuffle: c.tracks.isEmpty ? null : () => play(shuffle: true),
      ),
      actions: <MediaDetailMenuItem>[
        ?_pluginDownloadAllItem(
          ref,
          manifest,
          c.tracks,
          album: album,
          playlist: playlist,
        ),
        if (playlist != null && _isOwnPluginPlaylist(manifest, playlist))
          MediaDetailMenuItem(
            key: const ValueKey<String>('music-plugin-playlist-delete'),
            icon: FushiIcons.delete,
            label: t.music_action_delete_playlist,
            onSelected: () =>
                unawaited(_deleteOwnPlaylist(context, ref, manifest, playlist)),
          )
        else if (manifest.can(MusicPluginCapability.collect))
          _collectItem(
            collected,
            manifest,
            album != null
                ? MusicPluginCollectType.album
                : MusicPluginCollectType.playlist,
            album?.id ?? playlist!.id,
            key: const ValueKey<String>('music-plugin-collection-collect'),
            snapshot: album?.collected ?? playlist?.collected,
          ),
        if (album?.sourceUrl case final String url)
          MediaDetailMenuItem(
            key: const ValueKey<String>('music_plugin_album_open_source'),
            icon: FushiIcons.openInNew,
            label: t.music_plugin_album_open_source,
            // 插件给的链接只收 https（解析时已核），用户点了才外部打开。
            onSelected: () => unawaited(
              launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
            ),
          ),
        if (playing >= 0)
          MediaDetailMenuItem(
            key: const ValueKey<String>('music-plugin-collection-locate'),
            icon: FushiIcons.myLocation,
            label: t.music_detail_locate_playing,
            onSelected: () => _locate(index, playing),
          ),
      ],
      synopsis: description == null ? null : musicIntroPlainText(description),
      synopsisKey: const ValueKey<String>(
        'music-plugin-collection-description',
      ),
      synopsisHeading: t.music_plugin_artist_bio,
      notices: <Widget>[
        // 专辑的可点标签（标签 / 声优 / 社团……）：先露一部分，可展开全部。
        if (album != null && album.tags.isNotEmpty)
          MusicPluginTagChips(
            key: const ValueKey<String>('music-plugin-collection-tags'),
            manifest: manifest,
            tags: album.tags,
            maxCollapsed: 12,
          ),
      ],
      sections: _sections(context, style, c, index, play),
      asideUnderActions: true,
      aside: <Widget>[
        if (playlist != null) ?_topArtists(context, index),
        WorkDetailFacts(facts: _facts(context, c)),
        ?_related(context, album),
      ],
    );
  }

  List<Widget> _sections(
    BuildContext context,
    MusicViewStyle style,
    _Collection c,
    MusicPluginCollectionIndex index,
    void Function({int? start, bool shuffle}) play,
  ) {
    if (c.playlist == null) {
      return <Widget>[
        FushiSliverWidthBuilder(
          builder: (BuildContext context, double width) =>
              _albumTracks(context, style, c, play, width),
        ),
      ];
    }
    final bool blocks = musicCoverBlocksActive(context, style);
    final String query = _find.text.trim();
    final List<int> shown = index.find(query);
    final Widget heading = SliverToBoxAdapter(
      child: MusicDetailTracksHeading(
        count: c.tracks.length,
        summary: query.isEmpty && !index.partial
            ? null
            : <String>[
                if (query.isNotEmpty)
                  t.music_detail_tracks_found(count: shown.length),
                if (index.partial)
                  t.music_detail_tracks_loaded(
                    loaded: c.tracks.length,
                    total: index.total,
                  ),
              ].join(' · '),
        kind: MusicViewKind.tracks,
        current: style,
        styles: c.tracks.isEmpty
            ? const <MusicViewStyle>[]
            : musicBlockViewStyles(context, gridCards: false),
        find: c.tracks.isNotEmpty
            ? MusicDetailFind(
                controller: _find,
                focusNode: _findFocus,
                hintText: t.music_detail_find_in_playlist,
                onChanged: (_) => setState(() {}),
              )
            : null,
      ),
    );
    if (shown.isEmpty) {
      return <Widget>[
        heading,
        SliverToBoxAdapter(
          child: FushiPlaceholderMessage(
            icon: query.isEmpty ? FushiIcons.playlist : FushiIcons.search,
            message: query.isEmpty
                ? t.music_server_playlist_empty
                : t.music_detail_find_empty(query: query),
          ),
        ),
      ];
    }
    return <Widget>[
      heading,
      _trackSliver(c, shown, play, blocks: blocks, listKey: _rows),
    ];
  }

  /// 专辑的「曲目」标题 + 各组曲目；[width] 是中栏宽，够宽才有双列。
  Widget _albumTracks(
    BuildContext context,
    MusicViewStyle style,
    _Collection c,
    void Function({int? start, bool shuffle}) play,
    double width,
  ) {
    final bool roomy =
        c.tracks.isNotEmpty &&
        musicTrackRowSurfaceActive(context) &&
        width >= kMusicDetailTwoColumnMinWidth;
    final int columns = roomy && style == MusicViewStyle.columns ? 2 : 1;
    return SliverMainAxisGroup(
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: MusicDetailTracksHeading(
            count: c.tracks.length,
            kind: MusicViewKind.albumTracks,
            current: style,
            styles: roomy
                ? const <MusicViewStyle>[
                    MusicViewStyle.list,
                    MusicViewStyle.columns,
                  ]
                : const <MusicViewStyle>[],
          ),
        ),
        if (c.tracks.isEmpty)
          SliverToBoxAdapter(
            child: FushiPlaceholderMessage(
              icon: FushiIcons.playlist,
              message: t.music_server_playlist_empty,
            ),
          ),
        for (final ({String? title, List<int> indices}) group
            in _pluginTrackGroups(c.tracks, isAlbum: true)) ...<Widget>[
          if (group.title case final String title)
            SliverToBoxAdapter(
              child: FushiSectionTitle.group(
                title,
                key: ValueKey<String>('music-plugin-track-group-$title'),
              ),
            ),
          _trackSliver(c, group.indices, play, columns: columns),
        ],
      ],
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

/// 一位艺人，与专辑 / 歌单同一套三栏：圆形头像与播放热门 / 关注 | 名字、统计与页签
/// （热门歌曲及其下的专辑横排 / 专辑 / MV / 相似艺人 / 详情）| 简介与相似艺人。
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
    extends ConsumerState<_MusicPluginArtistPageBody>
    with _PluginCollectAction<_MusicPluginArtistPageBody> {
  static const int _pageSize = 30;

  /// 右栏露几位相似艺人；更多的进「相似艺人」页签。
  static const int _similarAsideCount = 6;

  /// 热门歌曲下面那排专辑最多几张。
  static const int _albumStripCount = 12;

  /// 离底部不到这么多就取下一页。
  static const double _loadMoreExtent = 600;

  late Future<_ArtistData> _data = _load(useCache: true);

  /// 第几次加载：旧一轮的新结果晚到时不覆盖新一轮的。
  int _loadGen = 0;

  /// 页签行（常驻滚动视图里），用来取整页的滚动位置。
  final GlobalKey _tabRow = GlobalKey();
  _ArtistTab? _tab;
  List<_ArtistTab> _tabs = const <_ArtistTab>[];
  final _PagedFeed<MusicPluginAlbum> _albums = _PagedFeed<MusicPluginAlbum>();
  final _PagedFeed<MusicPluginMv> _mvs = _PagedFeed<MusicPluginMv>();

  MusicPluginSource get _src => ref
      .read(musicHostProvider)
      .musicPluginManager
      .source(widget.page.manifest.id);

  bool _can(MusicPluginCapability c) => widget.page.manifest.can(c);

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
      // 热门歌曲下面那排专辑：插件没随艺人一起给时用专辑页签的第一页。
      if (first == _ArtistTab.popular && d.albums.isEmpty) {
        _ensureLoaded(_ArtistTab.albums);
      }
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
    // 右栏放得下就不另出页签。
    if (_similar case final List<MusicPluginArtist> s
        when s.length > _similarAsideCount)
      _ArtistTab.similar,
    if (_hasDetailsTab(d.artist)) _ArtistTab.details,
  ];

  /// 有分段介绍，或简介本身带小标题（百科式，右栏只放得下摘要）才另出「详情」页签；
  /// 一段普通简介右栏就是全文。
  static bool _hasDetailsTab(MusicPluginArtist a) =>
      a.intro.isNotEmpty || _introHasHeadings(a.description);

  static bool _introHasHeadings(String? raw) =>
      raw != null &&
      parseMusicIntro(raw).any((MusicIntroBlock b) => b is MusicIntroHeading);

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
    final BuildContext? row = _tabRow.currentContext;
    final ScrollPosition? position = row == null
        ? null
        : Scrollable.maybeOf(row)?.position;
    if (position == null || !position.hasContentDimensions) return;
    if (position.extentAfter < _loadMoreExtent) {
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

  /// 分页列表尾部：加载中 / 出错重试 / 空。
  Widget _feedFooter(_ArtistTab tab, _PagedFeed<Object> feed) {
    if (feed.error != null || feed.loading || feed.hasMore) {
      final Object? error = feed.error;
      return FushiLoadMoreFooter(
        status: FushiLoadMoreStatus.of(
          hasMore: feed.hasMore,
          loading: feed.loading,
          failed: error != null,
        ),
        failedText: error == null ? null : musicPluginErrorText(error),
        onLoadMore: () => unawaited(_loadMore(tab)),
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
    final double available = math.max(1, width);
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

  /// 当前页签的内容（sliver）；[width] 是中栏宽。
  List<Widget> _content(
    BuildContext context,
    _ArtistData d,
    _ArtistTab tab,
    double width,
  ) {
    final MusicViewStyle style = _tabStyle(context, tab);
    final bool blocks = musicCoverBlocksActive(context, style);
    switch (tab) {
      case _ArtistTab.popular:
        return <Widget>[
          if (blocks)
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
            )
          else
            MusicDetailRows(
              child: SliverList(
                delegate: SliverChildBuilderDelegate(
                  fushiStaggeredItemBuilder(
                    (BuildContext context, int i) => _TrackRow(
                      track: d.tracks[i],
                      index: i,
                      count: d.tracks.length,
                      pluginId: widget.page.manifest.id,
                      detail: _TrackRowDetail.forWidth(
                        context,
                        width,
                        hasMv: _anyMv(widget.page.manifest, d.tracks),
                      ),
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
            ),
          if (_albumStrip(context, d) case final Widget strip)
            SliverToBoxAdapter(child: strip),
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
            // 网格委托按整页宽算列数（自己扣页边距），中栏两侧没有页边距。
            gridDelegate: musicAlbumGridDelegate(
              context,
              width + FushiDesignTokens.of(context).spacing.page * 2,
            ),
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

  /// 热门歌曲下面的一横排专辑；还没取到 / 没有为 null。
  Widget? _albumStrip(BuildContext context, _ArtistData d) {
    final List<MusicPluginAlbum> albums = d.albums.isNotEmpty
        ? d.albums
        : _albums.items;
    if (albums.isEmpty) return null;
    final MusicPluginManifest manifest = widget.page.manifest;
    return MusicDetailAlbumStrip(
      title: t.music_section_albums,
      trailingKey: const ValueKey<String>('music-plugin-artist-albums-all'),
      onViewAll: () => _select(_ArtistTab.albums),
      albums: <MusicDetailAlbumCard>[
        for (final MusicPluginAlbum a in albums.take(_albumStripCount))
          MusicDetailAlbumCard(
            key: ValueKey<String>('music-plugin-artist-strip-${a.id}'),
            title: a.title,
            caption: a.year?.toString() ?? a.releaseDate,
            coverPath: a.coverUrl,
            wrap: (Widget card) => musicWithContextMenu(
              musicPluginEntityMenu(context, ref, manifest, a),
              card,
            ),
            onTap: () => unawaited(
              _push(
                context,
                MusicPluginCollectionPage.album(manifest: manifest, album: a),
              ),
            ),
          ),
      ],
    );
  }

  /// 右栏的相似艺人；没取到为 null。
  Widget? _similarAside(BuildContext context) {
    final List<MusicPluginArtist> similar =
        _similar ?? const <MusicPluginArtist>[];
    if (similar.isEmpty) return null;
    final bool more = _tabs.contains(_ArtistTab.similar);
    final MusicPluginManifest manifest = widget.page.manifest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        BookDetailSectionTitle(
          t.music_artist_similar,
          key: const ValueKey<String>('music-plugin-artist-similar'),
          top: 0,
          trailing: more ? t.music_sources_view_all : null,
          trailingKey: const ValueKey<String>('music-plugin-similar-all'),
          onTrailing: more ? () => _select(_ArtistTab.similar) : null,
        ),
        for (final MusicPluginArtist a in similar.take(_similarAsideCount))
          musicWithContextMenu(
            musicPluginEntityMenu(context, ref, manifest, a),
            MusicDetailLinkRow(
              key: ValueKey<String>('music-plugin-similar-${a.id}'),
              coverPath: a.coverUrl,
              round: true,
              title: a.name,
              onTap: () => unawaited(
                _push(
                  context,
                  MusicPluginArtistPage(manifest: manifest, artist: a),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 页签 + 右侧的排法切换。只有一个页签时写成区块标题。
  Widget _tabHeader(BuildContext context, _ArtistTab tab) {
    final (MusicViewKind, MusicViewStyle)? view = _tabViewKind(tab);
    final List<MusicViewStyle> styles = view == null
        ? const <MusicViewStyle>[]
        : musicBlockViewStyles(
            context,
            gridCards: view.$1 == MusicViewKind.albums,
          );
    return Padding(
      key: _tabRow,
      padding: const EdgeInsets.only(top: 28, bottom: 12),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) => Row(
          children: <Widget>[
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _tabs.length > 1
                    ? LibrarySectionTabs<_ArtistTab>(
                        tabs: <LibrarySectionTab<_ArtistTab>>[
                          for (final _ArtistTab x in _tabs)
                            LibrarySectionTab<_ArtistTab>(
                              value: x,
                              label: _tabLabel(x),
                            ),
                        ],
                        selected: tab,
                        onChanged: _select,
                        focusIdPrefix: 'music-plugin-artist',
                        secondary: true,
                        fill: false,
                        overflowMenu: false,
                      )
                    : BookDetailSectionTitle(_tabLabel(tab), top: 0),
              ),
            ),
            if (view != null && styles.isNotEmpty) ...<Widget>[
              const SizedBox(width: 12),
              MusicDetailStylePicker(
                kind: view.$1,
                current: _tabStyle(context, tab),
                styles: styles,
                compact: box.maxWidth < kMusicDetailHeadingNarrowWidth,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MusicViewStyleStore.instance,
    builder: (BuildContext context, Widget? _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final Map<_PluginCollectKey, bool> collected = ref.watch(
      _pluginCollectedProvider,
    );
    return FutureBuilder<_ArtistData>(
      future: _data,
      builder: (BuildContext context, AsyncSnapshot<_ArtistData> snap) {
        final _ArtistData? d = snap.hasError ? null : snap.data;
        final _ArtistTab? tab = _tabs.contains(_tab) ? _tab : _tabs.firstOrNull;
        return MusicDetailScaffold(
          title: d?.artist.name ?? widget.page.artist.name,
          coverPath: d?.artist.coverUrl ?? widget.page.artist.coverUrl,
          replayKey: tab,
          body: (BuildContext context) {
            if (snap.hasError) {
              return musicBrowseErrorView(
                context,
                musicPluginErrorText(snap.error!),
                () => setState(() {
                  _data = _load();
                }),
              );
            }
            return d == null
                ? const FushiLoadingView()
                : NotificationListener<Notification>(
                    onNotification: (Notification n) {
                      if (n is ScrollNotification ||
                          n is ScrollMetricsNotification) {
                        _maybeLoadMore();
                      }
                      return false;
                    },
                    child: _layout(context, d, tab, collected),
                  );
          },
        );
      },
    );
  }

  Widget _layout(
    BuildContext context,
    _ArtistData d,
    _ArtistTab? tab,
    Map<_PluginCollectKey, bool> collected,
  ) {
    final MusicPluginArtist a = d.artist;
    final MusicPluginManifest manifest = widget.page.manifest;
    final String? avatar = a.coverUrl ?? widget.page.artist.coverUrl;
    void play({bool shuffle = false}) =>
        _playTracks(ref, manifest.id, d.tracks, shuffle: shuffle);
    final String? description = a.description;
    return BookDetailLayout(
      key: const ValueKey<String>('music-plugin-artist-layout'),
      title: a.name,
      coverShape: BookDetailCoverShape.artist,
      coverImage: null,
      cover: MusicAvatar(coverPath: avatar),
      originalTitle: a.aliases.isEmpty ? null : a.aliases.join(' / '),
      meta: <BookDetailMeta>[
        for (final String s in _pluginArtistStats(context, a.stats))
          BookDetailMeta(s),
        BookDetailMeta(manifest.name),
      ],
      primaryAction: d.tracks.isEmpty
          ? const SizedBox.shrink()
          : MusicDetailPlayButtons(
              label: t.music_plugin_artist_play_popular,
              playKey: const ValueKey<String>(
                'music-plugin-artist-play-popular',
              ),
              onPlay: play,
              shuffleKey: const ValueKey<String>(
                'music-plugin-artist-shuffle-popular',
              ),
              onShuffle: () => play(shuffle: true),
            ),
      actions: <MediaDetailMenuItem>[
        if (manifest.can(MusicPluginCapability.collect))
          _collectItem(
            collected,
            manifest,
            MusicPluginCollectType.artist,
            widget.page.artist.id,
            key: const ValueKey<String>('music-plugin-artist-follow'),
            snapshot: a.collected,
          ),
      ],
      // 百科式简介（带小标题 / 信息框）只放摘要，全文在「详情」页签。
      synopsis: description == null
          ? null
          : (_introHasHeadings(description)
                    ? musicIntroSummary(description)
                    : null) ??
                musicIntroPlainText(description),
      synopsisKey: const ValueKey<String>('music-plugin-artist-bio'),
      synopsisHeading: t.music_plugin_artist_bio,
      sections: <Widget>[
        if (tab == null)
          SliverToBoxAdapter(
            child: FushiPlaceholderMessage(
              icon: FushiIcons.music,
              message: t.music_server_search_empty,
            ),
          )
        else ...<Widget>[
          SliverToBoxAdapter(child: _tabHeader(context, tab)),
          ShelfCoverMaterialScope(
            material: ShelfCoverMaterial.glossyAlbum,
            child: FushiSliverWidthBuilder(
              builder: (BuildContext context, double width) =>
                  SliverMainAxisGroup(
                    slivers: _content(context, d, tab, width),
                  ),
            ),
          ),
        ],
      ],
      asideUnderActions: true,
      aside: <Widget>[?_similarAside(context)],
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
