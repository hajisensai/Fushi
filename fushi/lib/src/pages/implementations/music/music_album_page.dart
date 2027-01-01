/// 专辑页（设计 §11.2；版式 2026-12-30 定稿，与书籍详情页同一套三栏）：大封面、碟片分组、格式徽章（`FLAC 24/96` / `DSD64` / `Hi-Res`）、
/// 整碟播放（album ReplayGain）与随机播放（track ReplayGain）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';

import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/music_detail_data.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart'
    show WorkDetailFacts;
import 'package:fushi/src/media/links/media_link_entries.dart'
    show MediaLinkEntry;
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart'
    show mediaLinkRemoteVideoSources, mediaLinkSearchAction, openMediaLinkEntry;
import 'package:fushi/src/media/links/media_links_section.dart'
    show MediaLinksSection;

import 'package:fushi/src/media/music/music_format_badge.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_resume_points_watch.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/selection/media_selection_controller.dart';
import 'package:fushi/src/media/selection/selection_gestures.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_album_dlsite_section.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_detail_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_disc_actions.dart';

import 'package:fushi/src/pages/implementations/music/music_item_links.dart'
    show openLocalMusicArtist;
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart'
    show
        musicSubtitleGenerationAvailableForEntries,
        openMusicEntriesSubtitleGenerateSheet;
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicItemMenu, MusicMenuAction;
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show openMusicPlayerIfPreferred;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 一张专辑要显示的格式徽章（去重、按出现顺序；混格式专辑各列一枚）+ 是否 Hi-Res。
({List<String> badges, bool hiRes}) musicAlbumBadges(
  List<MusicTrackRow> tracks,
) {
  final List<String> badges = <String>[];
  bool hiRes = false;
  for (final MusicTrackRow t in tracks) {
    final String b = musicFormatBadge(
      codec: t.codec,
      isLossless: t.isLossless,
      sampleRate: t.sampleRate,
      bitDepth: t.bitDepth,
      bitrateKbps: t.isLossless ? null : t.bitrate,
    );
    if (b.isNotEmpty && !badges.contains(b)) badges.add(b);
    hiRes =
        hiRes ||
        musicIsHiRes(
          codec: t.codec,
          isLossless: t.isLossless,
          sampleRate: t.sampleRate,
          bitDepth: t.bitDepth,
        );
  }
  return (badges: badges, hiRes: hiRes);
}

class MusicAlbumPage extends ConsumerStatefulWidget {
  const MusicAlbumPage({
    super.key,
    required this.album,
    required this.tracks,
    this.embeddedCoverPath,
    this.disc,
  });

  final MusicAlbumRow album;

  /// 已按碟号 / 轨号排好的曲目。
  final List<MusicTrackRow> tracks;
  final String? embeddedCoverPath;

  /// 光盘来源（演唱会 / MV 合集 DVD·BD，§9.2）；普通专辑为 null。
  final MusicDiscSourceRow? disc;

  @override
  ConsumerState<MusicAlbumPage> createState() => _MusicAlbumPageState();
}

class _MusicAlbumPageState extends ConsumerState<MusicAlbumPage>
    with
        MediaVisibilityDependent<MusicAlbumPage>,
        StateResourceScope<MusicAlbumPage> {
  /// 收听记录（没接库的单页测试里为 null）。
  MusicListeningStatsWatch? _listening;
  MusicMoreAlbums? _more;
  Set<String> _withLyrics = const <String>{};
  bool _extrasRequested = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_extrasRequested) unawaited(_loadExtras());
  }

  @override
  void onMediaVisibilityChanged() => unawaited(_loadExtras());

  /// 关库途中是 null：还挂着的页面不去取已关的连接。
  FushiDatabase? get _openDatabase =>
      _app.isDatabaseReady ? _app.database : null;

  /// 同艺人的其他专辑 + 哪几首有歌词。
  Future<void> _loadExtras() async {
    _extrasRequested = true;
    final FushiDatabase? db = _openDatabase;
    if (db == null) return;
    try {
      final MusicMoreAlbums? more = await loadMusicMoreAlbums(
        db,
        album,
        mediaVisibility,
      );
      final Set<String> lyrics = await loadMusicTracksWithLyrics(db, <String>[
        for (final MusicTrackRow t in tracks) t.trackUid,
      ]);
      if (!mounted) return;
      setState(() {
        _more = more;
        _withLyrics = lyrics;
      });
    } on Exception catch (error, stack) {
      // 读不到（含读到一半关库）就不出这两样，曲目照常显示；与书 / 漫画详情页同一口径。
      ErrorLogService.instance.log('MusicAlbumPage.extras', error, stack);
    }
  }

  void _watchListening() => _listening?.watch(<String>{
    for (final MusicTrackRow t in tracks) t.trackUid,
  });

  late MusicAlbumRow album = widget.album;

  late List<MusicTrackRow> tracks = widget.tracks;
  late MusicDiscSourceRow? disc = widget.disc;
  bool _busy = false;

  /// 已经在退回曲库（专辑被移除）。
  bool _leaving = false;

  AppModel get _app => ref.read(appProvider);

  /// 曲目多选（拍板台 IDeN5PYaI7）：跨碟按曲目 uid 选，与曲目列表（[MusicTrackList]）
  /// 同一套控制器、底部动作条（[MusicTrackSelectionBar]）与勾选圈。
  final MediaSelectionController _selection = MediaSelectionController();

  /// 多选底栏浮层（第一次进多选时挂上，之后常驻，退出时播收起动效）。
  final OverlayPortalController _barPortal = OverlayPortalController();

  bool get _selecting => _selection.active;

  /// 曲目换了（重扫 / 批量移除之后）：可见顺序重登记，选中集剔掉已经不在的曲目。
  void _syncSelectionOrder() {
    final List<String> keys = <String>[
      for (final MusicTrackRow t in tracks) t.trackUid,
    ];
    _selection
      ..setVisibleOrder(loose: keys, collections: const <int>[])
      ..retainExisting(loose: keys.toSet(), collections: const <int>{});
  }

  /// 进入多选并选中 [trackUid]。
  void _enterSelection(String trackUid) {
    if (!_barPortal.isShowing) _barPortal.show();
    setState(() {
      _syncSelectionOrder();
      _selection.enterWith(SelectionSlot.loose(trackUid));
    });
  }

  void _exitSelection() => setState(_selection.exit);

  /// 点一首：多选态 = 勾选（Shift = 区间扩选）；桌面 Ctrl / ⌘ / Shift + 点击 = 直接进
  /// 多选；否则 [orElse]（起播）。
  void _tapTrack(String trackUid, VoidCallback orElse) {
    if (_selecting) {
      setState(
        () => _selection.applyTap(
          SelectionSlot.loose(trackUid),
          selectionTapKind(),
        ),
      );
      return;
    }
    if (selectionEntryModifierPressed(context)) {
      _enterSelection(trackUid);
      return;
    }
    orElse();
  }

  /// 长按：多选态 = 勾选，平时 = 进多选（触屏上的进入方式）。
  void _longPressTrack(String trackUid) =>
      _selecting ? _tapTrack(trackUid, () {}) : _enterSelection(trackUid);

  bool _isSelected(String trackUid) =>
      _selecting && _selection.looseKeys.contains(trackUid);

  /// 批量动作跑完：退出多选（选中的曲目可能已经不在这张专辑里了）。
  Future<void> _runBatch(
    Future<void> Function(List<MusicLibraryEntry> picked) action,
  ) async {
    final Set<String> keys = _selection.looseKeys;
    final List<MusicLibraryEntry> picked = <MusicLibraryEntry>[
      for (final MusicTrackRow t in tracks)
        if (keys.contains(t.trackUid)) MusicLocalEntry(t),
    ];
    if (picked.isEmpty) return;
    try {
      await action(picked);
    } catch (e) {
      FushiToast.show(
        msg: t.music_action_failed(error: '$e'),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (mounted) _exitSelection();
  }

  Widget _selectionBar(Map<String, MusicAlbumRow> albums) {
    final AppModel app = _app;
    final MusicPlayerEngine engine = app.musicHost.musicSession.engine;
    final bool queue = musicQueueEditable(engine);
    return MusicTrackSelectionBar(
      count: _selection.length,
      onSelectAll: () => setState(
        () => _selection.selectAll(
          loose: _selection.visibleLooseKeys,
          collections: const <int>[],
        ),
      ),
      onExit: _exitSelection,
      onPlayNext: queue
          ? () => unawaited(
              _runBatch(
                (List<MusicLibraryEntry> picked) => musicQueueEntries(
                  engine,
                  picked,
                  albums,
                  trackPathOf: musicTrackPathsOf(tracks),
                  next: true,
                ),
              ),
            )
          : null,
      onAddToQueue: queue
          ? () => unawaited(
              _runBatch(
                (List<MusicLibraryEntry> picked) => musicQueueEntries(
                  engine,
                  picked,
                  albums,
                  trackPathOf: musicTrackPathsOf(tracks),
                  next: false,
                ),
              ),
            )
          : null,
      library: app.isDatabaseReady ? _selectionLibraryActions(app) : null,
    );
  }

  MusicSelectionLibraryActions _selectionLibraryActions(AppModel app) =>
      MusicSelectionLibraryActions(
        addToPlaylist: () => unawaited(
          _runBatch(
            (List<MusicLibraryEntry> picked) =>
                musicAddEntriesToLocalPlaylist(context, app.database, picked),
          ),
        ),
        generateSubtitles:
            musicSubtitleGenerationAvailableForEntries(<MusicLibraryEntry>[
              for (final MusicTrackRow t in tracks) MusicLocalEntry(t),
            ])
            ? () => unawaited(
                _runBatch(
                  (List<MusicLibraryEntry> picked) =>
                      openMusicEntriesSubtitleGenerateSheet(
                        context: context,
                        appModel: app,
                        entries: picked,
                        title: t.music_selection_count(n: picked.length),
                      ),
                ),
              )
            : null,
        removeFromLibrary: () => unawaited(
          _runBatch(
            (List<MusicLibraryEntry> picked) =>
                musicRemoveEntriesFromLibrary(context, app.database, picked),
          ),
        ),
      );

  /// 把正文包上多选底栏浮层与「返回键先退出多选」。
  Widget _withSelection(Map<String, MusicAlbumRow> albums, Widget body) =>
      PopScope(
        canPop: !_selecting,
        onPopInvokedWithResult: (bool didPop, Object? _) {
          if (!didPop && _selecting) _exitSelection();
        },
        child: OverlayPortal(
          controller: _barPortal,
          overlayChildBuilder: (BuildContext context) =>
              MusicTrackSelectionBarHost(
                visible: _selecting,
                bar: _selectionBar(albums),
              ),
          child: body,
        ),
      );

  @override
  void initState() {
    super.initState();
    _syncSelectionOrder();
    if (_openDatabase case final FushiDatabase db) {
      final MusicListeningStatsWatch listening = _listening =
          MusicListeningStatsWatch(db);
      onTeardown(listening.dispose);
      listenTo(listening.hasStats, () {
        if (mounted) setState(() {});
      });
      _watchListening();
      // 章节导入 / MusicBrainz 对号 / 重扫都在别处落库，这里跟着共用的行读缓存走。
      final MusicLibraryProjection library = MusicLibraryProjection.of(db);
      _libraryRevision = library.latest?.libraryRevision;
      ownSubscription(
        library.watch().listen(
          _onLibraryRows,
          // 失败已由读缓存记日志，下一次写入再试。
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
  }

  /// 手上的行对应的 [MusicLibraryRows.libraryRevision]：打开时带来的行取自那时的曲库快照；
  /// 读缓存那时还没加载过就以头一份为准。
  int? _libraryRevision;

  void _onLibraryRows(MusicLibraryRows rows) {
    final int shown = _libraryRevision ??= rows.libraryRevision;
    if (_leaving || rows.libraryRevision == shown) return;
    _libraryRevision = rows.libraryRevision;
    final MusicAlbumRow? a = rows.albumByUid[album.albumUid];
    if (a == null) {
      // 专辑被移除（光盘从曲库移除），或曲目全被移出音乐库（整张移除 / 多选全移除）：专辑墙
      // 已不列它，退回曲库；撤销提示挂在曲库那层的 ScaffoldMessenger 上，照样能点。
      _leave();
      return;
    }
    final List<MusicTrackRow> tracksNow = sortAlbumTracks(<MusicTrackRow>[
      for (final MusicTrackRow t in rows.tracks)
        if (t.albumUid == a.albumUid) t,
    ]);
    final String? discUid = a.discUid;
    final MusicDiscSourceRow? d = discUid == null
        ? null
        : <MusicDiscSourceRow?>[
            for (final MusicDiscSourceRow d in rows.discs)
              if (d.discUid == discUid) d,
          ].firstOrNull;
    // 别的专辑变了：这页不用重建。
    if (a == album && d == disc && listEquals(tracksNow, tracks)) return;
    setState(() {
      album = a;
      tracks = tracksNow;
      disc = d;
      _syncSelectionOrder();
    });
    _watchListening();
    unawaited(_loadExtras());
  }

  /// 退回曲库（只退一次：表变更会连发好几次重读）。只摘本页这条路由：本页上面压着别的
  /// 页（播放页、别的详情）时 `maybePop` 会把顶上那页弹掉，专辑页反而留着。
  void _leave() {
    if (_leaving) return;
    _leaving = true;
    final NavigatorState navigator = Navigator.of(context);
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || route.isCurrent) {
      unawaited(navigator.maybePop());
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  /// 专辑动作（光盘的导入 / 对号 / 移除整张盘；普通专辑整张移出音乐库）。
  Future<void> _runAlbumAction(MusicAlbumMenuAction action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await runMusicAlbumMenuAction(
        context: context,
        app: _app,
        action: action,
        album: album,
        disc: disc,
        tracks: tracks,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.albumTracks,
    fallback: MusicViewStyle.list,
    builder: _buildPage,
  );

  void _openAlbum(MusicAlbumRow other, String? embedded) {
    unawaited(() async {
      final List<MusicTrackRow> tracks = await _app.database.listMusicTracks(
        albumUid: other.albumUid,
      );
      final String? discUid = other.discUid;
      final MusicDiscSourceRow? disc = discUid == null
          ? null
          : await _app.database.getMusicDiscSource(discUid);
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          zoomFromCard: true,
          builder: (_) => MusicAlbumPage(
            album: other,
            tracks: sortAlbumTracks(tracks),
            embeddedCoverPath: embedded,
            disc: disc,
          ),
        ),
      );
    }());
  }

  /// [style]：各碟曲目排成单列或双列（窄了恒单列）。
  Widget _buildPage(BuildContext context, MusicViewStyle style) {
    final String? coverPath = rootRegistry.tryResolveNullable(album.coverPath);
    final Map<String, MusicAlbumRow> albumMap = <String, MusicAlbumRow>{
      album.albumUid: album,
    };
    return MusicDetailScaffold(
      title: album.title,
      coverPath: coverPath,
      embeddedFromPath: widget.embeddedCoverPath,
      body: (BuildContext context) => _withSelection(
        albumMap,
        _layout(context, style, coverPath: coverPath, albums: albumMap),
      ),
    );
  }

  Widget _layout(
    BuildContext context,
    MusicViewStyle style, {
    required String? coverPath,
    required Map<String, MusicAlbumRow> albums,
  }) {
    final String? embedded = widget.embeddedCoverPath;
    final ({List<String> badges, bool hiRes}) fmt = musicAlbumBadges(tracks);
    final MusicDiscSourceRow? disc = this.disc;
    final List<MusicAlbumCommand> commands = musicAlbumCommands(
      disc: disc,
      tracks: tracks,
      databaseReady: _app.isDatabaseReady,
    );
    VoidCallback? run(MusicAlbumMenuAction action) => _busy || tracks.isEmpty
        ? null
        : () => unawaited(_runAlbumAction(action));
    final int durationMs = tracks.fold(
      0,
      (int sum, MusicTrackRow t) => sum + (t.durationMs ?? 0),
    );
    final String? date = album.releaseDate;
    final ({int bytes, String? folder}) files = musicTrackFiles(tracks);
    final List<(String, String)> facts = <(String, String)>[
      if (date != null && date.isNotEmpty) (t.music_detail_info_released, date),
      if (files.bytes > 0)
        (t.music_detail_info_size, FushiByteFormat.bytes(files.bytes)),
      if (files.folder case final String folder)
        (t.music_detail_info_location, folder),
    ];
    final MusicListeningStatsWatch? listening = _listening;
    final MusicMoreAlbums? more = _more;
    return BookDetailLayout(
      title: album.title,
      subtitle: album.albumArtistCredit ?? t.music_artist_unknown,
      coverShape: BookDetailCoverShape.album,
      coverImage: null,
      cover: MusicCover(
        coverPath: coverPath,
        embeddedFromPath: embedded,
        title: album.title,
        borderRadius: BorderRadius.zero,
      ),
      metaBadges: <Widget>[
        if (disc != null)
          IgnorePointer(
            child: MusicDiscBadge(
              key: const ValueKey<String>('music-album-disc-badge'),
              disc: disc,
            ),
          ),
      ],
      meta: <BookDetailMeta>[
        BookDetailMeta(t.music_detail_kind_album),
        if (date != null && date.length >= 4)
          BookDetailMeta(date.substring(0, 4)),
        BookDetailMeta(t.music_tracks_count(count: tracks.length)),
        if (durationMs > 0) BookDetailMeta(musicDetailDuration(durationMs)),
        for (final String b in fmt.badges) BookDetailMeta(b),
        if (fmt.hiRes) BookDetailMeta('', strong: t.music_hi_res_badge),
      ],
      primaryAction: MusicDetailPlayButtons(
        playKey: const ValueKey<String>('music_album_play'),
        onPlay: run(MusicAlbumMenuAction.play),
        shuffleKey: const ValueKey<String>('music_album_shuffle'),
        onShuffle: run(MusicAlbumMenuAction.shuffle),
      ),
      actionsKey: const ValueKey<String>('music-album-actions'),
      actions: musicDetailMenuItems(
        context,
        keyOf: (MusicMenuAction a) => ValueKey<String>(
          commands
              .firstWhere((MusicAlbumCommand c) => c.action.name == a.id)
              .key,
        ),
        actions: <MusicMenuAction>[
          for (final MusicAlbumCommand cmd in commands)
            if (cmd.action != MusicAlbumMenuAction.play &&
                cmd.action != MusicAlbumMenuAction.shuffle)
              MusicMenuAction(
                id: cmd.action.name,
                label: cmd.label,
                icon: cmd.icon,
                run: (_) => _runAlbumAction(cmd.action),
              ),
        ],
        errorText: (Object e) => t.music_action_failed(error: '$e'),
        enabled: !_busy,
      ),
      notices: <Widget>[
        if (disc != null && tracks.isEmpty)
          Text(
            t.music_disc_not_imported,
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
      sections: <Widget>[
        // 音声 / ASMR 专辑：按作品编号（RJ…）显示 DLsite 资料；认不出编号整块不出现。
        if (_app.isDatabaseReady && musicAlbumHasDlsiteWork(album, tracks))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 20),
              child: MusicAlbumDlsiteSection(
                album: album,
                tracks: tracks,
                scraper: _app.musicHost.musicScrape.dlsite,
              ),
            ),
          ),
        if (tracks.isNotEmpty)
          SliverToBoxAdapter(child: _trackBlock(style, albums)),
        if (more != null)
          SliverToBoxAdapter(
            child: MusicMoreAlbumsSection(
              more: more,
              onOpen: _openAlbum,
              onOpenArtist: () =>
                  unawaited(openLocalMusicArtist(context, _app, more.artist)),
            ),
          ),
      ],
      aside: <Widget>[
        if (listening != null && listening.hasStats.value)
          MusicDetailListeningCard(watch: listening),
        if (facts.isNotEmpty) WorkDetailFacts(facts: facts),
        // 跨模块「同一作品」（作品图谱 media_links）：专辑 → 动画合集 / 游戏，与曲目
        // 详情页同一个区块与「查找相关作品」入口。
        MediaLinksSection(
          embedded: true,
          remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
          database: _app.database,
          self: (kind: MediaLinkKind.musicAlbum, key: album.albumUid),
          onOpen: (MediaLinkEntry e) =>
              openMediaLinkEntry(context: context, ref: ref, entry: e),
          searchActionFor: (MediaLinkKind k) =>
              mediaLinkSearchAction(context: context, ref: ref, kind: k),
          onInfer: mediaLinkInferCallback(
            ref: ref,
            self: (kind: MediaLinkKind.musicAlbum, key: album.albumUid),
          ),
        ),
      ],
    );
  }

  /// 「曲目」标题 + 各碟。
  Widget _trackBlock(MusicViewStyle style, Map<String, MusicAlbumRow> albums) =>
      LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) {
          final Map<int?, List<MusicTrackRow>> discs = groupTracksByDisc(
            tracks,
          );
          final bool roomy =
              musicTrackRowSurfaceActive(context) &&
              box.maxWidth >= kMusicDetailTwoColumnMinWidth;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              MusicDetailTracksHeading(
                count: tracks.length,
                kind: MusicViewKind.albumTracks,
                current: style,
                styles: <MusicViewStyle>[
                  if (roomy) ...<MusicViewStyle>[
                    MusicViewStyle.list,
                    MusicViewStyle.columns,
                  ],
                ],
              ),
              for (final MapEntry<int?, List<MusicTrackRow>> d
                  in discs.entries) ...<Widget>[
                if (d.key case final int number)
                  _DiscHeading(number: number, count: d.value.length),
                MusicDetailRows(
                  child: _AlbumDiscList(
                    tracks: d.value,
                    allTracks: tracks,
                    albums: albums,
                    album: album,
                    withLyrics: _withLyrics,
                    columns: roomy && style == MusicViewStyle.columns ? 2 : 1,
                    selection: _AlbumTrackSelection(
                      active: _selecting,
                      isSelected: _isSelected,
                      tap: _tapTrack,
                      longPress: _longPressTrack,
                      enter: _enterSelection,
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      );
}

/// 「碟 1  12 首」。
class _DiscHeading extends StatelessWidget {
  const _DiscHeading({required this.number, required this.count});

  final int number;
  final int count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        spacing: 10,
        children: <Widget>[
          Text(
            t.music_disc_label(n: number),
            style: context.fushiType.titleSmall.copyWith(
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
            ),
          ),
          Text(
            t.music_tracks_count(count: count),
            style: context.fushiType.bodyMedium.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 专辑页传给每一碟的多选状态与入口（选择状态归整页，跨碟一份）。
class _AlbumTrackSelection {
  const _AlbumTrackSelection({
    required this.active,
    required this.isSelected,
    required this.tap,
    required this.longPress,
    required this.enter,
  });

  final bool active;
  final bool Function(String trackUid) isSelected;
  final void Function(String trackUid, VoidCallback orElse) tap;
  final void Function(String trackUid) longPress;
  final void Function(String trackUid) enter;
}

/// 一碟的曲目。点一首 = 整张专辑为队列（album 语境），从这首开始。有会被续播的断点
/// （`music_resume.dart`）的轨：行尾显示剩余时间，下面一条细进度条（与 [MusicTrackList]
/// 同一套显示）——广播剧 CD 迁进来是一张专辑，按轨浏览主要在这里。
class _AlbumDiscList extends ConsumerStatefulWidget {
  const _AlbumDiscList({
    required this.tracks,
    required this.allTracks,
    required this.albums,
    required this.album,
    required this.selection,
    required this.withLyrics,
    this.columns = 1,
  });

  final _AlbumTrackSelection selection;
  final List<MusicTrackRow> tracks;
  final List<MusicTrackRow> allTracks;
  final Map<String, MusicAlbumRow> albums;
  final MusicAlbumRow album;

  /// 有歌词的曲目（行上多一个图标）。
  final Set<String> withLyrics;

  /// 排几列（双列按行排：1、2 同一行）。
  final int columns;

  @override
  ConsumerState<_AlbumDiscList> createState() => _AlbumDiscListState();
}

class _AlbumDiscListState extends ConsumerState<_AlbumDiscList>
    with StateResourceScope<_AlbumDiscList> {
  /// 这一碟的断点：挂上时按块查齐，之后只吃这一碟里那几首的改动。
  late final MusicResumePointsWatch _resume;

  List<MusicTrackRow> get tracks => widget.tracks;

  static Iterable<String> _uids(List<MusicTrackRow> tracks) =>
      tracks.map((MusicTrackRow t) => t.trackUid);

  @override
  void initState() {
    super.initState();
    _resume = ref
        .read(musicHostProvider)
        .musicSession
        .watchResumePoints(_uids(widget.tracks));
    // 先登记 dispose、后挂监听：撤销逆序 = 先摘监听、再 dispose。
    onTeardown(_resume.dispose);
    listenTo(_resume, _onResumeChanged);
  }

  @override
  void didUpdateWidget(_AlbumDiscList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tracks, widget.tracks)) {
      _resume.watch(_uids(widget.tracks));
    }
  }

  void _onResumeChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    final MusicResumeMode mode = watchMusicResumeMode(ref);
    final List<MusicTrackRow> allTracks = widget.allTracks;
    final MusicAlbumRow album = widget.album;
    final List<Duration?> resumes = <Duration?>[
      for (final MusicTrackRow t in tracks)
        musicTrackResumeOf(t, _resume[t.trackUid], mode),
    ];
    final MusicTrackPathOf trackPathOf = musicTrackPathsOf(allTracks);
    void play(int i) => unawaited(
      engine.playQueue(
        <MusicPlayItem>[
          for (final MusicTrackRow t in allTracks)
            musicPlayItemOf(t, album: album, trackPathOf: trackPathOf),
        ],
        startIndex: allTracks.indexOf(tracks[i]),
        context: MusicQueueContext.album,
        source: MusicPlaySource.album(
          album.albumUid,
          title: album.title,
          cover: rootRegistry.tryResolveNullable(album.coverPath),
        ),
      ),
    );
    void playFrom(int i) {
      play(i);
      openMusicPlayerIfPreferred(context);
    }

    final _AlbumTrackSelection sel = widget.selection;
    void tap(int i) => sel.tap(tracks[i].trackUid, () => playFrom(i));
    void longPress(int i) => sel.longPress(tracks[i].trackUid);
    Widget check(int i) => MusicSelectionCheck(
      key: ValueKey<String>('music-album-track-check-${tracks[i].trackUid}'),
      selected: sel.isSelected(tracks[i].trackUid),
    );
    // 与曲目列表同一份本地曲目菜单（右键 / 上下文菜单键 / 行尾「⋯」/ 色块长按）：播放 /
    // 入队 / 详情 / 加入歌单 / 从音乐库移除，末尾追加「多选」。
    MusicItemMenu menuOf(int i) => musicLocalTrackMenu(
      context,
      tracks[i],
      album: album,
      trackPathOf: trackPathOf,
      onPlay: () => playFrom(i),
      extra: <MusicMenuAction>[
        MusicMenuAction(
          id: 'select',
          label: t.music_selection_enter,
          icon: FushiIcons.checklist,
          run: (_) async => sel.enter(tracks[i].trackUid),
        ),
      ],
    );
    Widget withMenu(int i, Widget row) => menuOf(i).contextMenu(child: row);
    Widget? subtitleOf(int i) => musicTrackSubtitleWithResume(
      tracks[i],
      tracks[i].artistCredit == null ||
              tracks[i].artistCredit == album.albumArtistCredit
          ? null
          : Text(tracks[i].artistCredit!),
      resumes[i],
    );
    if (musicTrackRowSurfaceActive(context)) {
      Widget row(BuildContext context, int i) => withMenu(
        i,
        MusicNowPlayingTrack(
          trackUid: tracks[i].trackUid,
          builder: (BuildContext context, bool playing) => MusicTrackRowSurface(
            key: ValueKey<String>('music-album-track-${tracks[i].trackUid}'),
            title: tracks[i].title,
            subtitleWidget: subtitleOf(i),
            ordinal: tracks[i].trackNo?.toString() ?? '',
            badges: <Widget>[
              if (widget.withLyrics.contains(tracks[i].trackUid))
                FushiIcon(
                  FushiIcons.lyrics,
                  size: 16,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  semanticLabel: t.music_detail_has_lyrics,
                ),
            ],
            coverPath: rootRegistry.tryResolveNullable(album.coverPath),
            embeddedFromPath: rootRegistry.localPathOrEmpty(tracks[i].path),
            durationText: musicTrackTimeLabel(tracks[i].durationMs, resumes[i]),
            playing: playing,
            onTap: () => tap(i),
            onLongPress: () => longPress(i),
            // 触屏没有右键：行尾「⋯」打开与右键同一份菜单。
            trailing: sel.active
                ? <Widget>[check(i)]
                : <Widget>[menuOf(i).button()],
          ),
        ),
      );
      final int cols = widget.columns;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int r = 0; r * cols < tracks.length; r++)
            musicTrackGridRow(
              context: context,
              row: r,
              cols: cols,
              itemCount: tracks.length,
              itemBuilder: row,
            ),
        ],
      );
    }
    return Column(
      children: <Widget>[
        for (int i = 0; i < tracks.length; i++)
          withMenu(
            i,
            FushiPressScale(
              child: FushiGroupedListItem(
                key: ValueKey<String>(
                  'music-album-track-${tracks[i].trackUid}',
                ),
                index: i,
                count: tracks.length,
                selected: sel.isSelected(tracks[i].trackUid),
                onTap: () => tap(i),
                onLongPress: () => longPress(i),
                child: FushiListItem(
                  leading: SizedBox(
                    width: 28,
                    child: Text(
                      tracks[i].trackNo?.toString() ?? '',
                      textAlign: TextAlign.end,
                      style: context.fushiType.bodySmall,
                    ),
                  ),
                  title: Text(
                    tracks[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: subtitleOf(i),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        musicTrackTimeLabel(tracks[i].durationMs, resumes[i]),
                        style: context.fushiType.bodySmall,
                      ),
                      if (sel.active) check(i) else menuOf(i).button(),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
