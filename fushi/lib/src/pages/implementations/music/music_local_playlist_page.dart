/// 本地歌单页（v148，反馈 0tRY-D2JgG）：歌单里的本地曲目与远程曲目（YouTube / 在线插件）
/// 排在同一条队列里，可播放 / 随机播放 / 批量生成字幕 / 导入文件夹 / 改名 / 导出 `.m3u8` /
/// 删除，每行可「从这个歌单移除」、可从行尾把手拖拽重排。手机宽度下只平铺播放与随机，其余
/// 收进「⋯」（[musicDetailActions]）。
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
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_detail_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_playlist_actions.dart'
    show musicExportPlaylistM3u8, musicPlaylistErrorText;
import 'package:fushi/src/pages/implementations/music/music_server_pages.dart'
    show
        MusicDetailHero,
        kMusicAlbumDetailCoverSize,
        musicAlbumDetailCover,
        musicBrowsePagePadding,
        musicBrowseScaffold;
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicMenuAction, MusicItemMenu, MusicMenuAnchor, showMusicActionMenu;
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show openMusicPlayerIfPreferred;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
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

  AppModel get _app => ref.read(appProvider);

  @override
  void initState() {
    super.initState();
    if (widget.itemsLoader == null && _app.isDatabaseReady) {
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
    return _playlistData(db, widget.playlist.playlistUid, visibility);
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

  /// [style]：曲目排成单列曲目行（原有，可拖动排序）或多列封面色块（不能拖动
  /// 排序：要排序切回列表；「从这个歌单移除」照旧在右键 / 「⋯」菜单里）。
  Widget _buildPage(BuildContext context, MusicViewStyle style) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool blocks = musicCoverBlocksActive(context, style);
    return musicBrowseScaffold(
      context,
      title: _shown?.playlist?.name ?? widget.playlist.name,
      titleInBody: true,
      actions: <FushiToolbarItem>[
        if (musicViewStyleSwitchable(context))
          musicViewStyleToggle(MusicViewKind.tracks, style),
      ],
      body: (BuildContext context) => FutureBuilder<_PlaylistData>(
        future: _data,
        builder: (BuildContext context, AsyncSnapshot<_PlaylistData> snap) {
          final _PlaylistData? d = snap.data ?? _shown;
          if (d == null) return const FushiLoadingView();
          _shown = d;
          final MusicPlaylistRow p = d.playlist ?? widget.playlist;
          final List<MusicPlaylistItem> items = d.items;
          final String? cover = <String?>[
            for (final MusicPlaylistItem i in items)
              switch (i.entry) {
                final MusicRemoteEntry e => e.coverUrl,
                MusicLocalEntry(:final MusicTrackRow track) =>
                  rootRegistry.tryResolveNullable(
                    d.albums[track.albumUid]?.coverPath,
                  ),
              },
          ].nonNulls.firstOrNull;
          final List<Widget> actions = musicDetailActions(
            context,
            keyOf: (MusicMenuAction a) =>
                ValueKey<String>('music_local_playlist_${a.id}'),
            moreKey: const ValueKey<String>('music_local_playlist_more'),
            actions: _playlistCommands(_app, p, d, closeDetail: true),
            errorText: musicPlaylistErrorText,
          );
          final String meta = <String>[
            t.music_playlists_local,
            t.music_tracks_count(count: items.length),
          ].join(' · ');
          final List<Widget> children = <Widget>[
            MusicDetailHero(
              title: p.name,
              coverPath: cover,
              // 歌单里只有带内嵌封面的本地曲目时，色块取它的封面色。
              embeddedFromPath: cover != null
                  ? null
                  : <String?>[
                      for (final MusicPlaylistItem i in items)
                        if (i.entry case MusicLocalEntry(
                          :final MusicTrackRow track,
                        ))
                          rootRegistry.localPathOrEmpty(track.path),
                    ].nonNulls.firstOrNull,
              eyebrow: t.music_playlists_local,
              meta: t.music_tracks_count(count: items.length),
              actions: actions,
              legacy: Wrap(
                spacing: tokens.spacing.section,
                runSpacing: tokens.spacing.gap,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: <Widget>[
                  musicAlbumDetailCover(
                    MusicCover(
                      coverPath: cover,
                      size: kMusicAlbumDetailCoverSize,
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      spacing: tokens.spacing.gap * 0.5,
                      children: <Widget>[
                        Text(p.name, style: context.fushiType.headlineSmall),
                        Text(meta, style: context.fushiType.bodyMedium),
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
            if (items.isEmpty)
              FushiPlaceholderMessage(
                icon: FushiIcons.playlist,
                message: t.music_server_playlist_empty,
              )
            else
              MusicTrackList.entries(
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
                      ? (int from, int to) => unawaited(_reorder(d, from, to))
                      : null,
                ),
                source: _source(p),
              ),
          ];
          return FushiEntranceScope(
            child: ListView.separated(
              padding: musicBrowsePagePadding(context),
              itemCount: children.length,
              separatorBuilder: (_, int i) =>
                  SizedBox(height: i == 0 ? tokens.spacing.section : 0),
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
