/// 本地歌单页（v148，反馈 0tRY-D2JgG）：歌单里的本地曲目与远程曲目（YouTube / 在线插件）
/// 排在同一条队列里，可播放 / 随机播放 / 批量生成字幕 / 导入文件夹 / 改名 / 导出 `.m3u8` /
/// 删除，每行可「从这个歌单移除」、可从行尾把手拖拽重排。版式与专辑页同一套三栏
/// （`music_detail_layout.dart`）。
///
/// 条目解析见 `loadMusicPlaylistItems`（解析不到的条目跳过、不删）；曲库行读缓存
/// （`MusicLibraryProjection`，与曲库页共用）报变了就重读。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/music_detail_data.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart'
    show MusicAudioIntake, MusicFolderImport;
import 'package:fushi/src/media/music/music_disc_art.dart'
    show MusicDiscArtIndex;
import 'package:fushi/src/media/music/music_folder_playlist.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_local_playlists.dart'
    show MusicPlaylistExportItem;
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/music_detail_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_playlist_actions.dart'
    show musicExportPlaylistM3u8, musicPlaylistErrorText;
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicMenuAction, MusicItemMenu, MusicMenuAnchor, showMusicActionMenu;
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show openMusicPlayerIfPreferred;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/screen_visibility_aware.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 推入一个本地歌单页。
void openMusicLocalPlaylist(BuildContext context, MusicPlaylistRow playlist) =>
    unawaited(
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          zoomFromCard: true,
          builder: (_) => MusicLocalPlaylistPage(playlist: playlist),
        ),
      ),
    );

class MusicLocalPlaylistPage extends ConsumerStatefulWidget {
  const MusicLocalPlaylistPage({
    super.key,
    required this.playlist,
    this.itemsLoader,
  });

  /// 打开时的歌单行（改名后以重读到的为准）。
  final MusicPlaylistRow playlist;

  /// 测试注入：替代读库。
  final Future<List<MusicPlaylistItem>> Function()? itemsLoader;

  @override
  ConsumerState<MusicLocalPlaylistPage> createState() =>
      _MusicLocalPlaylistPageState();
}

typedef _PlaylistData = ({
  MusicPlaylistRow? playlist,
  List<MusicPlaylistItem> items,
  Map<String, MusicAlbumRow> albums,
});

class _MusicLocalPlaylistPageState extends ConsumerState<MusicLocalPlaylistPage>
    with
        MediaVisibilityDependent<MusicLocalPlaylistPage>,
        StateResourceScope<MusicLocalPlaylistPage>,
        ScreenVisibilityAware<MusicLocalPlaylistPage> {
  late Future<_PlaylistData> _data = _load();
  _PlaylistData? _shown;

  /// 收听记录（测试注入条目、没接库时为 null）。
  MusicListeningStatsWatch? _listening;

  AppModel get _app => ref.read(appProvider);

  @override
  void initState() {
    super.initState();
    if (widget.itemsLoader == null && _app.isDatabaseReady) {
      final MusicListeningStatsWatch listening = _listening =
          MusicListeningStatsWatch(_app.database);
      onTeardown(listening.dispose);
      listenTo(listening.hasStats, () {
        if (mounted) setState(() {});
      });
      _libraryRows = ownSubscription(
        MusicLibraryProjection.of(_app.database).watch().listen(
          (MusicLibraryRows rows) {
            // null = 在途那次读还没记版本：它随后记下的不会比这份旧，不用再读一遍。
            final int? loaded = _loadedRevision;
            if (loaded == null || rows.libraryRevision == loaded) return;
            _reload();
          },
          // 失败已由读缓存记日志，下一次写入再试。
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
  }

  /// 曲库行读缓存的订阅（只当「变了没有」的信号：条目可能指向已软删 / 不在音乐库里的曲目，
  /// 内容仍由 [_load] 读）；本页看不见时暂停，露出时补齐。
  StreamSubscription<MusicLibraryRows>? _libraryRows;

  /// [_data] 是在哪一版曲库之后读的；没读成为 -1（下一份快照会再读）。
  int? _loadedRevision;

  @override
  void onScreenVisibilityChanged({required bool visible}) {
    if (visible) {
      _libraryRows?.resume();
    } else {
      _libraryRows?.pause();
    }
  }

  /// 解锁 / 重新上锁 / 专辑上锁状态变了：重读（上锁专辑的曲目不列、不播）。
  @override
  void onMediaVisibilityChanged() => _reload();

  void _reload() => setState(() {
    _data = _load();
  });

  Future<_PlaylistData> _load() async {
    final Future<List<MusicPlaylistItem>> Function()? loader =
        widget.itemsLoader;
    if (loader != null) {
      return (
        playlist: widget.playlist,
        items: await loader(),
        albums: const <String, MusicAlbumRow>{},
      );
    }
    final FushiDatabase db = _app.database;
    final MediaVisibility visibility = mediaVisibility;
    // 先记版本再读：读的过程中又变了，下一份快照会触发重读。
    try {
      _loadedRevision = (await MusicLibraryProjection.of(
        db,
      ).current()).libraryRevision;
    } on Object {
      _loadedRevision = -1;
      rethrow;
    }
    final _PlaylistData data = await _playlistData(
      db,
      widget.playlist.playlistUid,
      visibility,
    );
    if (mounted) {
      _listening?.watch(<String>{
        for (final MusicPlaylistItem i in data.items) i.entry.trackUid,
      });
    }
    return data;
  }

  /// 拖拽重排：先在页面上挪好（不等重读，免得松手后跳回原位），再写库。只列出解析得到的
  /// 条目；解析不到的（别的设备的曲目 / 门没过的远程曲目）按原相对顺序排在后面。
  Future<void> _reorder(_PlaylistData d, int from, int to) async {
    if (from == to) return;
    final List<MusicPlaylistItem> next = List<MusicPlaylistItem>.of(d.items);
    next.insert(to, next.removeAt(from));
    final _PlaylistData moved = (
      playlist: d.playlist,
      items: next,
      albums: d.albums,
    );
    setState(() {
      _shown = moved;
      _data = Future<_PlaylistData>.value(moved);
    });
    try {
      await _app.database.reorderMusicPlaylist(
        (d.playlist ?? widget.playlist).playlistUid,
        <int>[for (final MusicPlaylistItem i in next) i.entryId],
        at: DateTime.now().millisecondsSinceEpoch,
      );
    } on Object catch (e) {
      FushiToast.show(
        msg: musicPlaylistErrorText(e),
        severity: ToastSeverity.error,
      );
      if (mounted) _reload();
    }
  }

  @override
  Widget build(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.tracks,
    fallback: MusicViewStyle.list,
    builder: _buildPage,
  );

  /// [style]：曲目排成单列曲目行（可拖动排序）或多列封面色块（不能拖动排序：要排序切回
  /// 列表；「从这个歌单移除」照旧在右键 / 「⋯」菜单里）。
  Widget _buildPage(BuildContext context, MusicViewStyle style) =>
      FutureBuilder<_PlaylistData>(
        future: _data,
        builder: (BuildContext context, AsyncSnapshot<_PlaylistData> snap) {
          final _PlaylistData? d = snap.data ?? _shown;
          _shown = d;
          final List<({String? coverPath, String? embeddedFromPath})> covers =
              d == null
              ? const <({String? coverPath, String? embeddedFromPath})>[]
              : _covers(d);
          return MusicDetailScaffold(
            title: d?.playlist?.name ?? widget.playlist.name,
            coverPath: covers.firstOrNull?.coverPath,
            embeddedFromPath: covers.firstOrNull?.embeddedFromPath,
            body: (BuildContext context) => d == null
                ? const FushiLoadingView()
                : _layout(context, style, d, covers),
          );
        },
      );

  /// 不重样的封面，按曲目次序，最多四张。
  static List<({String? coverPath, String? embeddedFromPath})> _covers(
    _PlaylistData d,
  ) {
    final Set<({String? coverPath, String? embeddedFromPath})> out =
        <({String? coverPath, String? embeddedFromPath})>{};
    // 没有目录封面的专辑按专辑去重：同一张专辑的几首内嵌封面是同一张图。
    final Set<String> embeddedAlbums = <String>{};
    for (final MusicPlaylistItem i in d.items) {
      if (out.length == 4) break;
      switch (i.entry) {
        case final MusicRemoteEntry e:
          if (e.coverUrl case final String url) {
            out.add((coverPath: url, embeddedFromPath: null));
          }
        case MusicLocalEntry(:final MusicTrackRow track):
          final String? cover = rootRegistry.tryResolveNullable(
            d.albums[track.albumUid]?.coverPath,
          );
          if (cover != null) {
            out.add((coverPath: cover, embeddedFromPath: null));
          } else if (embeddedAlbums.add(track.albumUid ?? track.trackUid)) {
            out.add((
              coverPath: null,
              embeddedFromPath: rootRegistry.localPathOrEmpty(track.path),
            ));
          }
      }
    }
    return out.toList(growable: false);
  }

  Widget _layout(
    BuildContext context,
    MusicViewStyle style,
    _PlaylistData d,
    List<({String? coverPath, String? embeddedFromPath})> covers,
  ) {
    final MusicPlaylistRow p = d.playlist ?? widget.playlist;
    final List<MusicPlaylistItem> items = d.items;
    final bool blocks = musicCoverBlocksActive(context, style);
    final List<MusicMenuAction> commands = _playlistCommands(
      _app,
      p,
      d,
      closeDetail: true,
    );
    VoidCallback? run(String id) {
      final MusicMenuAction? action = commands
          .where((MusicMenuAction a) => a.id == id)
          .firstOrNull;
      return action == null
          ? null
          : () => unawaited(
              runMusicDetailAction(context, action, musicPlaylistErrorText),
            );
    }

    ValueKey<String> keyOf(String id) =>
        ValueKey<String>('music_local_playlist_$id');
    final int durationMs = items.fold(
      0,
      (int sum, MusicPlaylistItem i) =>
          sum +
          (switch (i.entry) {
                MusicLocalEntry(:final MusicTrackRow track) => track.durationMs,
                MusicRemoteEntry(:final MusicRemoteTrackRow track) =>
                  track.durationMs,
              } ??
              0),
    );
    final MusicListeningStatsWatch? listening = _listening;
    return BookDetailLayout(
      title: p.name,
      coverShape: BookDetailCoverShape.album,
      coverImage: null,
      cover: MusicPlaylistMosaic(covers: covers, title: p.name),
      meta: <BookDetailMeta>[
        BookDetailMeta(t.music_playlists_local),
        BookDetailMeta(t.music_tracks_count(count: items.length)),
        if (durationMs > 0) BookDetailMeta(musicDetailDuration(durationMs)),
      ],
      primaryAction: MusicDetailPlayButtons(
        playKey: keyOf('play'),
        onPlay: run('play'),
        shuffleKey: keyOf('shuffle'),
        onShuffle: run('shuffle'),
      ),
      actions: musicDetailMenuItems(
        context,
        keyOf: (MusicMenuAction a) => keyOf(a.id),
        actions: commands.where(
          (MusicMenuAction a) => a.id != 'play' && a.id != 'shuffle',
        ),
        errorText: musicPlaylistErrorText,
      ),
      sections: <Widget>[
        SliverToBoxAdapter(
          child: MusicDetailTracksHeading(
            count: items.length,
            kind: MusicViewKind.tracks,
            current: style,
            styles: <MusicViewStyle>[
              if (items.isNotEmpty &&
                  musicViewStyleSwitchable(context)) ...<MusicViewStyle>[
                MusicViewStyle.list,
                MusicViewStyle.blocks,
              ],
            ],
          ),
        ),
        SliverToBoxAdapter(
          child: items.isEmpty
              ? FushiPlaceholderMessage(
                  icon: FushiIcons.playlist,
                  message: t.music_server_playlist_empty,
                )
              : MusicDetailRows(
                  child: MusicTrackList.entries(
                    key: const ValueKey<String>('music-local-playlist-tracks'),
                    entries: <MusicLibraryEntry>[
                      for (final MusicPlaylistItem i in items) i.entry,
                    ],
                    albums: d.albums,
                    context: MusicQueueContext.mixed,
                    shrinkWrap: true,
                    style: style,
                    playlist: MusicTrackListPlaylist(
                      playlist: p,
                      entryIds: <int>[
                        for (final MusicPlaylistItem i in items) i.entryId,
                      ],
                      onReorder: widget.itemsLoader == null && !blocks
                          ? (int from, int to) =>
                                unawaited(_reorder(d, from, to))
                          : null,
                    ),
                    source: _source(p),
                  ),
                ),
        ),
      ],
      aside: <Widget>[
        if (listening != null && listening.hasStats.value)
          MusicDetailListeningCard(watch: listening),
      ],
    );
  }
}

Future<_PlaylistData> _playlistData(
  FushiDatabase db,
  String uid,
  MediaVisibility mediaVisibility,
) async {
  final List<MusicPlaylistItem> items = await loadMusicPlaylistItems(
    db,
    uid,
    hiddenTrack: mediaVisibility.hidesMusicTrack,
  );
  final Map<String, MusicAlbumRow> albums = await db
      .listMusicAlbumsByUid(<String>{
        for (final MusicPlaylistItem i in items)
          if (i.entry case MusicLocalEntry(:final MusicTrackRow track))
            ?track.albumUid,
      });
  return (
    playlist: await db.getMusicPlaylist(uid),
    items: items,
    albums: albums,
  );
}

MusicPlaySource _source(MusicPlaylistRow p) =>
    MusicPlaySource.playlist(p.playlistUid, title: p.name);

void _playAll(
  BuildContext context,
  AppModel app,
  MusicPlaylistRow p,
  _PlaylistData d, {
  bool shuffle = false,
}) {
  final MusicTrackPathOf trackPathOf = musicTrackPathsOf(<MusicTrackRow>[
    for (final MusicPlaylistItem i in d.items)
      if (i.entry case MusicLocalEntry(:final MusicTrackRow track)) track,
  ]);
  final List<MusicPlayItem> items = <MusicPlayItem>[
    for (final MusicPlaylistItem i in d.items)
      ?i.entry.playItem(d.albums, trackPathOf: trackPathOf),
  ];
  unawaited(
    app.musicHost.musicSession.engine.playQueue(
      items,
      shuffle: shuffle,
      source: _source(p),
    ),
  );
  openMusicPlayerIfPreferred(context);
}

/// 导出 `.m3u8`：只导本地曲库曲目（文件路径）；远程曲目没有可写进列表文件的地址
/// （串流地址会过期、可能带凭据），计入跳过数提示。
void _export(MusicPlaylistRow p, _PlaylistData d) {
  final List<MusicPlaylistExportItem> items = <MusicPlaylistExportItem>[
    for (final MusicPlaylistItem i in d.items)
      if (i.entry case MusicLocalEntry(:final MusicTrackRow track))
        MusicPlaylistExportItem(
          location: rootRegistry.localPathOrEmpty(track.path),
          title: track.title,
          artist: track.artistCredit,
          durationMs: track.durationMs,
        ),
  ];
  unawaited(
    musicExportPlaylistM3u8(
      name: p.name,
      items: items,
      skipped: d.items.length - items.length,
    ),
  );
}

/// 选一个文件夹导入音乐库，并把里面的歌按目录 / 文件名次序追加到这个歌单末尾（已在歌单里的
/// 跳过）。文件夹已被现有来源盖住时重扫那个来源，不另加来源。
Future<void> _importFolder(
  BuildContext context,
  AppModel app,
  MusicPlaylistRow p,
) async {
  final String? path = await pickRealDirectoryPath(
    context: context,
    appModel: app,
    dialogTitle: t.music_playlist_import_folder,
  );
  if (path == null || !context.mounted) return;
  final bool? locked = await chooseMusicFolderLock(context, app.database);
  if (locked == null || !context.mounted) return;
  final FushiProgressDialogHandle dialog = showFushiProgressDialog(
    context: context,
    title: t.music_playlist_folder_importing,
  );
  try {
    final MusicFolderImport result = await MusicAudioIntake(
      app.database,
    ).importMusicFolder(path, locked: locked, reuseCovering: true);
    final int added = await appendMusicFolderToPlaylist(
      app.database,
      root: result.rootPath,
      playlistUid: p.playlistUid,
    );
    MusicDiscArtIndex.instance.invalidate();
    if (added > 0) {
      FushiToast.show(
        msg: t.music_playlist_folder_added(n: added, name: p.name),
        severity: ToastSeverity.success,
      );
    } else if (result.error == null) {
      FushiToast.show(msg: t.music_playlist_folder_nothing_new);
    }
    // 有文件没读到时可能没加全，加进去了也要说。
    if (result.error case final String error) {
      FushiToast.show(
        msg: t.music_scan_failed(error: error),
        severity: ToastSeverity.warning,
      );
    }
  } finally {
    dialog.close();
  }
}

Future<void> _rename(
  BuildContext context,
  AppModel app,
  MusicPlaylistRow p,
) async {
  final String? name = await showFushiTextInputDialog(
    context: context,
    title: t.music_action_rename_playlist,
    labelText: t.music_action_playlist_name,
    initialValue: p.name,
    icon: FushiIcons.edit,
  );
  if (name == null || name.isEmpty || name == p.name) return;
  await app.database.renameMusicPlaylist(
    p.playlistUid,
    name,
    at: DateTime.now().millisecondsSinceEpoch,
  );
}

Future<void> _delete(
  BuildContext context,
  AppModel app,
  MusicPlaylistRow p, {
  required bool closeDetail,
}) async {
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.music_action_delete_playlist,
    message: t.music_action_delete_playlist_confirm(name: p.name),
    icon: FushiIcons.delete,
    destructive: true,
    nearTrigger: true,
  );
  if (!ok || !context.mounted) return;
  await app.database.deleteMusicPlaylist(
    p.playlistUid,
    at: DateTime.now().millisecondsSinceEpoch,
  );
  FushiToast.show(
    msg: t.music_action_playlist_deleted(name: p.name),
    severity: ToastSeverity.success,
  );
  if (closeDetail && context.mounted) {
    unawaited(Navigator.of(context).maybePop());
  }
}

List<MusicMenuAction> _playlistCommands(
  AppModel app,
  MusicPlaylistRow p,
  _PlaylistData data, {
  required bool closeDetail,
}) => <MusicMenuAction>[
  if (data.items.isNotEmpty) ...<MusicMenuAction>[
    MusicMenuAction(
      id: 'play',
      label: t.music_play_all,
      icon: FushiIcons.play,
      run: (BuildContext context) async => _playAll(context, app, p, data),
    ),
    MusicMenuAction(
      id: 'shuffle',
      label: t.music_shuffle_play,
      icon: FushiIcons.shuffle,
      run: (BuildContext context) async =>
          _playAll(context, app, p, data, shuffle: true),
    ),
  ],
  if (musicSubtitleGenerationAvailableForEntries(<MusicLibraryEntry>[
    for (final MusicPlaylistItem i in data.items) i.entry,
  ]))
    MusicMenuAction(
      id: 'subtitles',
      label: t.music_subtitle_generate_playlist,
      icon: FushiIcons.subtitles,
      run: (BuildContext context) => openMusicEntriesSubtitleGenerateSheet(
        context: context,
        appModel: app,
        entries: <MusicLibraryEntry>[
          for (final MusicPlaylistItem i in data.items) i.entry,
        ],
        title: p.name,
        playlistUid: p.playlistUid,
      ),
    ),
  MusicMenuAction(
    id: 'importFolder',
    label: t.music_playlist_import_folder,
    icon: FushiIcons.folder,
    run: (BuildContext context) => _importFolder(context, app, p),
  ),
  MusicMenuAction(
    id: 'rename',
    label: t.music_action_rename_playlist,
    icon: FushiIcons.edit,
    run: (BuildContext context) => _rename(context, app, p),
  ),
  if (data.items.isNotEmpty)
    MusicMenuAction(
      id: 'export',
      label: t.music_action_export_playlist,
      icon: FushiIcons.share,
      run: (BuildContext context) async => _export(p, data),
    ),
  MusicMenuAction(
    id: 'delete',
    label: t.music_action_delete_playlist,
    icon: FushiIcons.delete,
    run: (BuildContext context) =>
        _delete(context, app, p, closeDetail: closeDetail),
  ),
];

/// 只接本地歌单，远端歌单的只读能力仍由各后端提供。
MusicItemMenu localPlaylistMenu(
  BuildContext context,
  MusicPlaylistRow playlist,
) => MusicItemMenu(
  buttonKey: ValueKey<String>('music-playlist-menu-${playlist.playlistUid}'),
  open: (MusicMenuAnchor? anchor) async {
    final AppModel app = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appProvider);
    try {
      final FushiDatabase db = app.database;
      final _PlaylistData data = await _playlistData(
        db,
        playlist.playlistUid,
        await MediaVisibility.load(db),
      );
      final MusicPlaylistRow? row = data.playlist;
      if (!context.mounted || row == null) return;
      await showMusicActionMenu(
        context,
        actions: _playlistCommands(app, row, data, closeDetail: false),
        errorText: musicPlaylistErrorText,
        anchor: anchor,
      );
    } on Object catch (error) {
      FushiToast.show(
        msg: musicPlaylistErrorText(error),
        severity: ToastSeverity.error,
      );
    }
  },
);
