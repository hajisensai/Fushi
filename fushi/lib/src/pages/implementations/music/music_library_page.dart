/// 音乐库页（设计 §11.2）：分区 专辑 · 艺人 · 歌曲 · 作品 · 歌单。不做统计概况卡（D9）。
/// 「作品」分区的数据来自作品图谱（docs/specs/2026-10-24-cross-media-links.md），P0 先空态。
library;

import 'dart:async';
import 'dart:io' show FileSystemEntity;

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/music/music_adopt_prompt.dart';
import 'package:fushi/src/models/library_landing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/music/music_folder_playlist.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_corpus/fushi_corpus.dart'
    show CorpusHit, CorpusSourceKind;
import 'package:fushi_music/fushi_music.dart'
    show
        MusicPluginCapability,
        MusicPluginManager,
        MusicPluginManifest,
        MusicPluginSearchType;

import 'package:fushi/src/corpus/library_corpus_service.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart'
    show CompanionLibraryKind;
import 'package:fushi/src/second_screen/companion/modules/library_companion_hook.dart';
import 'package:fushi/src/second_screen/companion/modules/library_companion_schema.dart';
import 'package:fushi/src/mining/mined_origin_navigation.dart'
    show playMusicOriginClip;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/privacy/media_lock_dialogs.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart'
    show FushiBlockSectionTitle, FushiContinueBlocks;
import 'package:fushi/src/utils/components/fushi_continue_hero.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show FushiCoverBlocks;
import 'package:fushi/src/media/music/music_format_badge.dart';
import 'package:fushi/src/media/media_search_text.dart';
import 'package:fushi/src/media/music/music_audio_intake.dart'
    show MusicAudioIntake, MusicAudioIntakeResult, MusicFolderImport;
import 'package:fushi/src/media/music/music_disc_art.dart'
    show MusicDiscArtIndex, shareMusicDiscArtAcrossVersions;
import 'package:fushi/src/media/music/music_file_drop.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/pages/implementations/music/music_album_page.dart';
import 'package:fushi/src/pages/implementations/music/music_cd_detail.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_disc_actions.dart';
import 'package:fushi/src/models/library_grid_columns.dart'
    show LibraryGridDomain;
import 'package:fushi/src/pages/implementations/library_layout/library_chrome_spec.dart';
import 'package:fushi/src/pages/implementations/library_view_options.dart'
    show libraryGridSizeClassOf;
import 'package:fushi/src/pages/implementations/library_layout/library_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_import_view.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_browse_widgets.dart'
    show AppleMusicEntityRow;
import 'package:fushi/src/pages/implementations/music/apple/apple_music_list_layout.dart';
import 'package:fushi/src/pages/implementations/music/music_local_playlist_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_local_playlist_page.dart';
import 'package:fushi/src/pages/implementations/music/music_playlist_actions.dart'
    show musicImportPlaylistFile, musicPlaylistErrorText;
import 'package:fushi/src/pages/implementations/music/music_playlist_sort_button.dart';
import 'package:fushi/src/pages/implementations/music/music_plugin_pages.dart';
import 'package:fushi/src/pages/implementations/music/music_device_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show MusicBarReserve, MusicFloatingBarHost, openMusicPlayerPage;
import 'package:fushi_engine/media/media_extensions.dart'
    show kAudioExtensions, kVideoExtensions;
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerBrowser;
import 'package:fushi/src/pages/implementations/music/music_server_pages.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/pages/implementations/music/music_shortcuts.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/pages/implementations/music/music_sources_page.dart';
import 'package:fushi/src/pages/implementations/music/music_sources_recommend.dart';
import 'package:fushi/src/media/music/music_online_sources.dart';
import 'package:fushi/src/media/music/server/music_servers.dart';
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart'
    show MusicItemMenu, MusicPlaylistTarget, musicCreatePlaylist;
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_unified_search.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/pages/implementations/media_sources_view.dart'
    show MediaSourcesViewState;
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/models/store_compliance.dart'
    show interconnectMusicLibraryAvailable;
import 'package:fushi/src/sync/sync_repository.dart' show SyncRepository;
import 'package:fushi/src/pages/implementations/media_library_shell.dart'
    show LibrarySectionGroup, libraryImportChromeButton;
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeBar,
        FushiFloatingChromeController,
        FushiFloatingChromeInset,
        FushiFloatingChromeInsetSpacer,
        FushiFloatingChromeOverlay,
        FushiFloatingChromeScope,
        FushiFloatingChromeScrollInset;
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart'
    show fushiNotificationDrivesPageChrome;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_reorderable_column.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/screen_visibility_aware.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/section_swipe_navigator.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

part 'music_library_companion.part.dart';

/// 曲库分区（浏览维度）。格式 / 来源 / 有无逐字歌词是筛选条件，不做成分区（§11.2）。
///
/// [recommend] 是插件音源的推荐页（docs/specs/2026-10-28-music-plugins.md §4 `home`）：只在
/// 装了声明 `home` 能力的插件时出现，没配音源不显示。
///
/// 页签只表示「看什么类型」（用户 2026-10-29 拍板，设计稿
/// `fushi/build/music_design/music_ia.html`）。首页只负责浏览：搜索一律走右上角按钮推入的
/// 二级搜索页（宽窄屏同一套，用户 2026-10-29 拍板），不在页签里就地过滤。
///
/// [discs]（设计稿 #music M1「曲库 tab 增加『光盘』」）：光盘专辑——从光盘添加的
/// （DVD / BD / 音频 CD，带 `discUid`）与目录里有盘面扫描图的 CD 专辑
/// （[MusicDiscArtIndex]）。
///
/// [sources] / [plugins]：「在线」组的「来源」（音源排序与开关 + 歌词来源）与「插件」
/// （安装 / 启停 / 登录），与书 / 漫画 / 视频库「在线」组的「来源」「扩展」同位
/// （拍板台 4GBgF6TrNr：音乐不再从曲库页「⋯」单独推一页来源）。
enum MusicLibrarySection {
  home,
  recommend,
  songs,
  albums,
  artists,
  playlists,
  works,
  discs,
  sources,
  plugins,
}

/// 音乐分区所属的一级分组（与书 / 漫画 / 视频 / 游戏库同一分法，见
/// [LibrarySectionGroup]）：推荐 / 来源 / 插件归「在线」；其余是本地曲库。
LibrarySectionGroup musicLibrarySectionGroupOf(MusicLibrarySection s) =>
    switch (s) {
      MusicLibrarySection.recommend ||
      MusicLibrarySection.sources ||
      MusicLibrarySection.plugins => LibrarySectionGroup.online,
      MusicLibrarySection.home ||
      MusicLibrarySection.songs ||
      MusicLibrarySection.albums ||
      MusicLibrarySection.artists ||
      MusicLibrarySection.playlists ||
      MusicLibrarySection.works ||
      MusicLibrarySection.discs => LibrarySectionGroup.library,
    };

/// 「在线」组此刻的成员（按页签序）：推荐只在有带首页的来源时出（[hasRecommend]），
/// 来源恒在（Apple Music / 服务器 / 歌词来源都在这里开），插件只在本机能跑插件时出
/// （[pluginsAvailable]，iOS 合规门下没有）。纯函数。
List<MusicLibrarySection> musicOnlineSections({
  required bool hasRecommend,
  required bool pluginsAvailable,
}) => <MusicLibrarySection>[
  if (hasRecommend) MusicLibrarySection.recommend,
  MusicLibrarySection.sources,
  if (pluginsAvailable) MusicLibrarySection.plugins,
];

/// 在线来源重读后音乐页停在哪个分区。打开音乐页恒落在曲库（与书 / 漫画 / 视频 /
/// 游戏库一致，用户 2026-11-21 拍板）：装了带推荐的插件也不把默认页抢成推荐，推荐
/// 只在用户点「推荐」时进入；推荐来源没了，停在推荐页的回到 [lastLibrary]。纯函数。
MusicLibrarySection musicLibrarySectionAfterSourcesChanged({
  required MusicLibrarySection current,
  required MusicLibrarySection lastLibrary,
  required bool hasRecommend,
}) => !hasRecommend && current == MusicLibrarySection.recommend
    ? lastLibrary
    : current;

String musicLibrarySectionLabel(MusicLibrarySection s) => switch (s) {
  MusicLibrarySection.home => t.music_section_home,
  MusicLibrarySection.recommend => t.music_section_recommend,
  MusicLibrarySection.albums => t.music_section_albums,
  MusicLibrarySection.artists => t.music_section_artists,
  MusicLibrarySection.songs => t.music_section_songs,
  MusicLibrarySection.works => t.music_section_works,
  MusicLibrarySection.playlists => t.music_section_playlists,
  MusicLibrarySection.discs => t.music_section_discs,
  MusicLibrarySection.sources => t.library_view_sources,
  MusicLibrarySection.plugins => t.music_view_plugins,
};

/// 音乐分区在 Apple 侧栏子项里的图标。
IconData musicLibrarySectionIcon(MusicLibrarySection s) => switch (s) {
  MusicLibrarySection.home || MusicLibrarySection.recommend => FushiIcons.home,
  MusicLibrarySection.songs => FushiIcons.music,
  MusicLibrarySection.albums => FushiIcons.collections,
  MusicLibrarySection.artists => FushiIcons.person,
  MusicLibrarySection.playlists => FushiIcons.playlist,
  MusicLibrarySection.works => FushiIcons.bookmarks,
  MusicLibrarySection.discs => FushiIcons.mic,
  MusicLibrarySection.sources => FushiIcons.server,
  MusicLibrarySection.plugins => FushiIcons.widgets,
};

/// 生效的来源过滤：指向的插件已不在（被停用 / 卸载）时回到全部来源（`null`）。
///
/// [searchServers] 是搜索页来源 chip 列的那一份（含离线的已配对设备，[_musicChipServers]）。
String? _musicEffectiveSourceFilter(
  String? filter,
  List<MusicPluginManifest> searchPlugins, [
  List<MusicServerBrowser> searchServers = const <MusicServerBrowser>[],
]) {
  if (filter == null || filter == kMusicSearchLocalSource) return filter;
  return searchPlugins.any((MusicPluginManifest m) => m.id == filter) ||
          searchServers.any((MusicServerBrowser b) => b.serverId == filter)
      ? filter
      : null;
}

/// 按来源过滤后参与搜索的服务器（歌单类型服务器不参与，由结果视图自己判断）。
List<MusicServerBrowser> _musicFilteredServers(
  String? effectiveFilter,
  List<MusicServerBrowser> searchServers,
) {
  if (effectiveFilter == kMusicSearchLocalSource) {
    return const <MusicServerBrowser>[];
  }
  return <MusicServerBrowser>[
    for (final MusicServerBrowser b in searchServers)
      if (effectiveFilter == null || b.serverId == effectiveFilter) b,
  ];
}

/// 按来源过滤后参与搜索的插件；[type] 非空时只留支持该类型的。[effectiveFilter] 取
/// [_musicEffectiveSourceFilter] 的结果。
List<MusicPluginManifest> _musicFilteredSources(
  String? effectiveFilter,
  List<MusicPluginManifest> searchPlugins, [
  MusicPluginSearchType? type,
]) {
  if (effectiveFilter == kMusicSearchLocalSource) {
    return const <MusicPluginManifest>[];
  }
  return <MusicPluginManifest>[
    for (final MusicPluginManifest m in searchPlugins)
      if ((type == null || m.searchTypes.contains(type.wire)) &&
          (effectiveFilter == null || m.id == effectiveFilter))
        m,
  ];
}

/// 来源过滤是否保留本地结果（全部来源 / 只看本地）。
bool _musicSearchIncludesLocal(String? effectiveFilter) =>
    effectiveFilter == null || effectiveFilter == kMusicSearchLocalSource;

/// 来源 chip 列的服务器：参与搜索的服务器 + 并进曲库但此刻离线的已配对设备（目录在本机，离线
/// 照样搜得到它的条目，也就能按它过滤）。
List<MusicServerBrowser> _musicChipServers(_MusicSearchInputs inputs) {
  final Set<String> listed = <String>{
    for (final MusicServerBrowser b in inputs.searchServers) b.serverId,
  };
  return <MusicServerBrowser>[
    ...inputs.searchServers,
    for (final MusicDeviceLibrary d in inputs.devices)
      if (!listed.contains(d.device.hostKey)) d.browser,
  ];
}

/// 曲库里的条目（本机 + 并进来的已配对设备 + 混排服务器专辑）按 [query] 筛出的结果。搜索走统一
/// 归一化（[filterByMediaSearch]）：大小写 / 全半角 / 假名同口径。[effectiveFilter]：全部来源 =
/// 全要；「本地」= 只要本机的（含混排服务器专辑，照旧）；某台设备 = 只要那台的。
MusicSearchLocalItems _musicLocalMatches(
  _MusicSearchInputs inputs,
  String query,
  String? effectiveFilter,
) {
  final MusicLibrarySnapshot snap = inputs.snapshot;
  final bool local = _musicSearchIncludesLocal(effectiveFilter);
  bool deviceShown(MusicDeviceSource? d) =>
      d != null && (effectiveFilter == null || effectiveFilter == d.hostKey);
  return MusicSearchLocalItems(
    albums: !local
        ? const <MusicAlbumRow>[]
        : filterByMediaSearch<MusicAlbumRow>(
            snap.albums,
            query,
            (MusicAlbumRow a) => <String>[a.title, ?a.albumArtistCredit],
          ),
    serverAlbums: filterByMediaSearch<MusicServerAlbumRef>(
      <MusicServerAlbumRef>[
        for (final MusicServerAlbumRef a in snap.deviceAlbums)
          if (deviceShown(a.device)) a,
        if (local) ...inputs.serverAlbums,
      ],
      query,
      (MusicServerAlbumRef a) => <String>[a.album.title, ?a.album.artist],
    ),
    artists: filterByMediaSearch<MusicArtistRow>(
      effectiveFilter == null
          ? snap.artists
          : <MusicArtistRow>[
              for (final MusicArtistRow a in snap.artists)
                if (local
                    ? !snap.deviceOnlyArtists.contains(a.artistUid)
                    : snap.artistDevices[a.artistUid]?.devices.any(
                            deviceShown,
                          ) ??
                          false)
                  a,
            ],
      query,
      (MusicArtistRow a) => <String>[a.name],
    ),
    tracks: !local
        ? const <MusicTrackRow>[]
        : filterByMediaSearch<MusicTrackRow>(
            snap.tracks,
            query,
            (MusicTrackRow r) => <String>[r.title, ?r.artistCredit],
          ),
    deviceTracks: filterByMediaSearch<MusicRemoteEntry>(
      <MusicRemoteEntry>[
        for (final MusicRemoteEntry e in snap.deviceTracks)
          if (deviceShown(e.device)) e,
      ],
      query,
      (MusicRemoteEntry e) => <String>[e.title, ?e.artist],
    ),
    playlists: !local
        ? const <MusicPlaylistRow>[]
        : filterByMediaSearch<MusicPlaylistRow>(
            snap.playlists,
            query,
            (MusicPlaylistRow p) => <String>[p.name],
          ),
    albumByUid: snap.albumByUid,
    artistDevices: snap.artistDevices,
  );
}

/// 二级搜索页要的曲库数据：曲库页数据变化（扫描完成 / 插件启停）时推给已打开的搜索页。
typedef _MusicSearchInputs = ({
  MusicLibrarySnapshot snapshot,
  List<MusicServerAlbumRef> serverAlbums,
  List<MusicPluginManifest> searchPlugins,
  List<MusicServerBrowser> searchServers,

  /// 并进曲库的已配对设备：它们的曲目 / 专辑 / 艺人在 [snapshot] 里搜，不再向设备另搜一遍。
  List<MusicDeviceLibrary> devices,
});

class MusicLibraryPage extends ConsumerStatefulWidget {
  const MusicLibraryPage({
    super.key,
    this.snapshotLoader,
    this.serverAlbumsLoader,
    this.deviceCatalog,
  });

  /// 测试注入：替代读数据库。
  final Future<MusicLibrarySnapshot> Function()? snapshotLoader;

  /// 测试注入：替代读「混排进曲库」的服务器专辑。
  final Future<List<MusicServerAlbumRef>> Function()? serverAlbumsLoader;

  /// 测试注入：替代进程级的已配对设备音乐目录。
  final InterconnectMusicCatalog? deviceCatalog;

  @override
  ConsumerState<MusicLibraryPage> createState() => _MusicLibraryPageState();
}

class _MusicLibraryPageState extends ConsumerState<MusicLibraryPage>
    with
        StateResourceScope<MusicLibraryPage>,
        ScreenVisibilityAware<MusicLibraryPage> {
  MusicLibrarySection _section = MusicLibrarySection.albums;

  /// 「我的」组（曲库）上次停留的分区：在推荐页时点组页签回到这里。
  MusicLibrarySection _lastLibrarySection = MusicLibrarySection.albums;

  /// 「在线」组上次停留的分区（推荐 / 来源 / 插件）：在曲库时点组页签回到这里；已下线
  /// （推荐没了）就退回组内第一个（[_onlineGroupValue]）。
  MusicLibrarySection? _lastOnlineSection;

  /// 「在线」组此刻的成员（[musicOnlineSections]）。
  List<MusicLibrarySection> get _onlineSections => musicOnlineSections(
    hasRecommend: _hasRecommend,
    pluginsAvailable: isMusicPluginSourcesAvailable,
  );

  /// 「在线」组页签此刻代表的分区（与库页壳 `_groupValue` 同一规则）。
  MusicLibrarySection _onlineGroupValue(List<MusicLibrarySection> members) {
    if (members.contains(_section)) return _section;
    final MusicLibrarySection? last = _lastOnlineSection;
    return last != null && members.contains(last) ? last : members.first;
  }

  /// 「导入」视图是否打开（IM12：导入钮切视图，不再弹菜单；选中态跟着它）。
  /// 不进 [MusicLibrarySection]：分区是「看什么类型」的页签，导入不是一种类型。
  bool _importOpen = false;

  /// 导入视图来源区的状态句柄（区头「添加来源」/「网络共享」方式块经它调用）。
  final GlobalKey<MediaSourcesViewState> _sourcesKey =
      GlobalKey<MediaSourcesViewState>();

  /// 本机曲库 + 已配对设备的曲库（[_mergeDevices] 的结果）；各分区与搜索都只读它。
  MusicLibrarySnapshot? _snapshot;

  /// 还没并设备的本机快照与当时的上锁判据：设备目录变化时只重并，不重读数据库。
  MusicLibrarySnapshot? _localSnapshot;
  MediaVisibility _visibility = MediaVisibility.all;

  /// 已配对设备的音乐目录（反馈 OS0rqfT2Yf）；没装配（测试 / 注入快照）时没有。
  late final InterconnectMusicCatalog? _deviceCatalog =
      widget.deviceCatalog ??
      (widget.snapshotLoader == null && interconnectMusicLibraryAvailable
          ? InterconnectMusicCatalog.instance
          : null);

  List<MusicDeviceLibrary> get _devices =>
      _deviceCatalog?.devices ?? const <MusicDeviceLibrary>[];

  MusicLibrarySnapshot _mergeDevices(MusicLibrarySnapshot local) =>
      local.withDevices(_devices, visibility: _visibility);

  /// 设备目录变了（取到新目录 / 上线 / 离线 / 取消配对）：拿现有的本机快照重并一次。
  void _onDevicesChanged() {
    final MusicLibrarySnapshot? local = _localSnapshot;
    if (!mounted || local == null) return;
    setState(() => _snapshot = _mergeDevices(local));
    _publishSearchInputs();
  }

  /// 问一次设备在不在、目录过没过期（目录自己限频，重复调不会多发请求）。
  void _refreshDevices({bool force = false}) {
    final InterconnectMusicCatalog? catalog = _deviceCatalog;
    if (catalog != null) unawaited(catalog.refresh(force: force));
  }

  void _onPairingChanged() => _refreshDevices(force: true);

  /// 显式 opt-in 混排进曲库的服务器专辑（服务器曲库 P5）。与本地快照分开取：服务器慢或
  /// 不在线不拖住本地曲库。
  List<MusicServerAlbumRef> _serverAlbums = const <MusicServerAlbumRef>[];
  bool _scanning = false;

  /// 有盘面扫描图的专辑（专辑 uid → 图路径，[MusicDiscArtIndex.albums]）：画成
  /// 「封面 + 唱片」色块、点开走 CD 详情（设计稿 M3）。快照读出后在后台识别。
  Map<String, String> get _discArt => MusicDiscArtIndex.instance.albums.value;

  void _onDiscArtChanged() {
    if (mounted) setState(() {});
  }

  /// 顶栏动作槽：本页把动作登记进来，由 [FushiFloatingChromeBar] 的动作组画出。
  final FushiShellActionsSlot _actionsSlot = FushiShellActionsSlot();

  /// 重设计外壳下页头大字的显隐 / 收缩（滚动驱动，与书架 / 视频 / 游戏库同一个
  /// [FushiFloatingChromeController]）。只有内容会滚到大字底下的分区（推荐页，
  /// [_chromeFloats]）把滚动喂给它；其余分区的列表自己不让位页头，照旧
  /// 排在大字下面、大字不收。
  final FushiFloatingChromeController _chrome = FushiFloatingChromeController();

  /// 本帧的当前分区是否浮在页头大字底下（[_chromeFloats] 的快照，滚动回调里用）。
  bool _floatingNow = false;

  /// 推荐页选中的来源 key（null = 全部）。重设计外壳下来源页签画在页头大字行里，
  /// 选中值由本页持有（[musicRecommendSourceTabs]）。
  String? _recommendSource;

  /// 推荐页「刷新全部来源」的外部入口：Apple macOS 档工具栏的刷新键经它调推荐
  /// 列表的刷新（与 iOS 下拉刷新、⌘R 同一个动作）。
  final MusicRecommendRefreshHandle _recommendRefresh =
      MusicRecommendRefreshHandle();

  /// 当前分区的内容是否滚到页头大字底下（大字随滚动收缩、底板模糊渐入）：重设计
  /// 外壳下的推荐页。只看外壳、不看库页布局——拼贴与封面网格共用同一套页头 / 页签
  /// （来源页签都在大字行里），布局只换卡片（2026-11-12 用户：「这两套布局顶部栏
  /// 和侧边栏和底部栏都应该是公用的」）。推荐页两种卡片版式的滚动视图都按
  /// `MediaQuery` 顶部内边距让位（[musicBrowsePagePadding]），能接住页头的让位；曲库
  /// 各分区的列表顶部只留固定间距（`music_track_list.dart` 等），接不住，保持排在
  /// 大字下面。
  /// 停在「在线 › 来源 / 插件」这两个管理视图：它们自挂 `.fushiplug` 落点，也不带
  /// 「继续收听」卡。
  bool get _inOnlineManageView =>
      !_importOpen &&
      (_section == MusicLibrarySection.sources ||
          _section == MusicLibrarySection.plugins);

  bool _chromeFloats(BuildContext context) =>
      shellRedesignActive(context) &&
      !_importOpen &&
      _section == MusicLibrarySection.recommend;

  bool _onChromeScroll(ScrollNotification notification) {
    if (!_floatingNow) return false;
    // 隐藏的保活分区 / 横滚卡片行发来的通知不算（后者 controller 内按轴过滤）。
    if (!fushiNotificationDrivesPageChrome(notification)) return false;
    return _chrome.handleScrollNotification(notification);
  }

  void _selectRecommendSource(String? key) {
    if (key == _recommendSource) return;
    // 换了来源面板，新面板从顶部开始：页头回来、大字展开。
    _chrome.resetToTop();
    setState(() => _recommendSource = key);
  }

  /// 已启用、校验通过的插件音源（合规门没过的平台恒为空）。
  List<MusicPluginManifest> _pluginSources = const <MusicPluginManifest>[];

  List<MusicPluginManifest> _pluginsWith(MusicPluginCapability cap) =>
      <MusicPluginManifest>[
        for (final MusicPluginManifest m in _pluginSources)
          if (m.can(cap)) m,
      ];

  /// 在线来源（插件音源 + 服务器）按「来源」页的顺序与显示开关。
  List<MusicOrderedSource> _onlineSources = const <MusicOrderedSource>[];

  /// 「推荐」来源 chip 列的来源：显示中、且有首页可看。
  List<MusicOnlineSource> get _recommendSources => <MusicOnlineSource>[
    for (final MusicOnlineSource s in enabledMusicOnlineSources(_onlineSources))
      if (musicSourceHasRecommend(s)) s,
  ];

  bool get _hasRecommend => _recommendSources.isNotEmpty;

  /// 有搜索能力、显示中的插件（来源 chip 列它们），按「来源」页顺序。
  List<MusicPluginManifest> get _searchPlugins => <MusicPluginManifest>[
    for (final MusicOnlineSource s in enabledMusicOnlineSources(_onlineSources))
      if (s is MusicPluginOnlineSource &&
          s.manifest.can(MusicPluginCapability.search))
        s.manifest,
  ];

  /// 显示中的服务器来源（统一搜索里与插件并列）。
  List<MusicServerBrowser> get _searchServers => <MusicServerBrowser>[
    for (final MusicOnlineSource s in enabledMusicOnlineSources(_onlineSources))
      if (s is MusicServerOnlineSource) s.browser,
  ];

  /// 已打开的二级搜索页读这里；曲库数据变化时经 [_publishSearchInputs] 推新值。
  final ValueNotifier<_MusicSearchInputs> _searchInputs =
      ValueNotifier<_MusicSearchInputs>((
        snapshot: MusicLibrarySnapshot.empty,
        serverAlbums: const <MusicServerAlbumRef>[],
        searchPlugins: const <MusicPluginManifest>[],
        searchServers: const <MusicServerBrowser>[],
        devices: const <MusicDeviceLibrary>[],
      ));

  void _publishSearchInputs() {
    _searchInputs.value = (
      snapshot: _snapshot ?? MusicLibrarySnapshot.empty,
      serverAlbums: _serverAlbums,
      searchPlugins: _searchPlugins,
      searchServers: _searchServers,
      devices: _devices,
    );
  }

  /// 搜索按钮 / 「在线」区的搜索框：推入二级搜索页（首页只负责浏览，不做就地搜索）。查询词只活在那一页里，返回后曲库页原样。
  Future<void> _openSearchPage() async {
    _publishSearchInputs();
    // 插件可能刚在设置里装上 / 启用：搜索页打开时顺手重读，读完经 notifier 推过去。
    unawaited(_reloadOnlineSources());
    _openSearchPages++;
    _syncLibraryRowsPaused();
    await Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => _MusicLibrarySearchPage(
          inputs: _searchInputs,
          localActions: _localActions,
        ),
      ),
    );
    if (!mounted) return;
    _openSearchPages--;
    _syncLibraryRowsPaused();
  }

  /// 还开着的二级搜索页：它盖住本页，画的却是本页的曲库（[_searchInputs]），开着时本页
  /// 照样要跟着库走。
  int _openSearchPages = 0;

  /// 最近播放的那首（播放事件流最新一条）；null = 没听过 / 测试注入快照。
  /// 最近播放过的曲目，每张专辑（散曲按曲目）只留最近那首、按最近播放排；
  /// 首个是「继续收听」主卡，其余是宽屏时主卡旁的封面行。
  List<MusicTrackRow> _recentTracks = const <MusicTrackRow>[];

  AppModel get _app => ref.read(appProvider);

  PreferencesRepository get _prefs => ref.read(preferencesRepositoryProvider);

  /// 插件管理器；只在能用插件音源的平台（[isMusicPluginSourcesUsable]）取。
  late final MusicPluginManager _plugins = ref
      .read(musicHostProvider)
      .musicPluginManager;

  /// Dual-screen companion (Library tab, Main mode): see
  /// `music_library_companion.part.dart`.
  late final LibraryCompanionHook _companion = _createMusicCompanion();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Album cards are plain focusable controls (not managed focus targets):
    // follow the primary focus itself.
    _companion.attach(context, focusChanges: FocusManager.instance);
  }

  /// 「色块 / 列表」样式切了：重画分区与页头切换键。
  void _onViewStyleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _section = _lastLibrarySection = LibrarySectionHistory.restore(
      LibraryLanding.music,
      MusicLibrarySection.values
          .where(
            (MusicLibrarySection s) =>
                musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library,
          )
          .toList(),
      MusicLibrarySection.albums,
    );
    listenTo(MusicViewStyleStore.instance, _onViewStyleChanged);
    listenTo(MusicDiscArtIndex.instance.albums, _onDiscArtChanged);
    if (_deviceCatalog case final InterconnectMusicCatalog catalog) {
      listenTo(catalog, _onDevicesChanged);
      // 配对增减、互联总开关：立刻重探，不等目录过期。
      listenTo(SyncRepository.fushiClientUrlsRevision, _onPairingChanged);
      listenTo(SyncRepository.interconnectEnabledRevision, _onPairingChanged);
      final AppLifecycleListener lifecycle = AppLifecycleListener(
        onResume: _refreshDevices,
      );
      onTeardown(lifecycle.dispose);
      _refreshDevices();
    }
    // 「在线 › 插件」/ 来源页拖放装上、卸掉、启停的插件：推荐页签与搜索来源跟着变。
    if (widget.snapshotLoader == null && isMusicPluginSourcesUsable) {
      ownSubscription(
        _plugins.changes.listen((_) {
          if (!mounted) return;
          // 上锁的内容一帧都不多留：来源里藏起来的立刻撤下；曲库快照是按更早的锁读的
          // （此刻藏着的插件里有它没滤掉的）才清空重读。装卸 / 启停 / 中继目录变化照旧
          // 显示着旧内容等新内容换上——清空会把整页换成加载态，滚动视图重挂、位置弹回
          // 顶部。
          _setOnlineSources(_onlineSources);
          if (_plugins.hiddenIds.any(
            (String id) => !_visibility.hidesMusicPlugin(id),
          )) {
            _clearLibrary();
          }
          _reloadVisibility();
          unawaited(_reloadOnlineSources());
        }),
      );
    }
    if (widget.snapshotLoader == null && _app.isDatabaseReady) {
      final FushiDatabase db = _app.database;
      // 曲库的行走共用的读缓存（首份也由它触发首载）；本页看不见时暂停，露出时补齐。
      _libraryRows = ownSubscription(
        MusicLibraryProjection.of(db).watch().listen(
          _onLibraryRows,
          // 失败已由读缓存记日志，下一次写入再试。
          onError: (Object _, StackTrace _) {},
        ),
      );
      // 专辑上锁 / 解除上锁：看不见时也立刻重读，露出来的第一帧不能还列着它。
      ownSubscription(
        db
            .tableUpdates(TableUpdateQuery.onTable(db.mediaLockedFlags))
            .listen((_) => _reloadVisibility()),
      );
      // 解锁 / 重新隐藏上锁的作品。
      listenTo(MediaLockSession.instance.unlocked, _onLockSessionChanged);
      _shownPlaylistSort = MusicPreferences(_prefs).musicPlaylistSort;
      listenTo(_prefs, _onPrefsChanged);
    }
    // 首载起跑就撤不回来（只认 mounted），放在同步装配全部完成之后（BUG-5604）。
    if (_libraryRows == null) unawaited(_reload());
    unawaited(_reloadServerAlbums());
    unawaited(_reloadOnlineSources());
  }

  void _onLockSessionChanged() {
    // 重新隐藏：来源与曲库内容都同步撤下，不等重读（来源的重读由插件管理器随后发的
    // changes 触发）。
    _setOnlineSources(_onlineSources);
    if (!MediaLockSession.instance.isUnlocked) _clearLibrary();
    _reloadVisibility();
  }

  /// 上锁判据变了：在途那轮是按旧判据算的，作废它再重读。
  void _reloadVisibility() {
    _visibilityEpoch++;
    unawaited(_reload());
  }

  /// 撤下按旧的锁状态读出来的曲库内容（换成加载态，等 [_reload]）。
  void _clearLibrary() {
    setState(() {
      _snapshot = null;
      _localSnapshot = null;
      _recentTracks = const <MusicTrackRow>[];
    });
    _publishSearchInputs();
  }

  @override
  void onScreenVisibilityChanged({required bool visible}) {
    _syncLibraryRowsPaused();
  }

  /// 没有人在看本页的曲库（本页看不见，也没有搜索页在用它）时暂停订阅，有人看时补齐。
  void _syncLibraryRowsPaused() {
    final bool wanted = isOnScreen || _openSearchPages > 0;
    // 没有订阅、或已经是要的状态（`pause` 按次数计，不能重复叫）。
    if (_libraryRows?.isPaused != wanted) return;
    if (wanted) {
      _libraryRows?.resume();
    } else {
      _libraryRows?.pause();
    }
  }

  @override
  void dispose() {
    _companion.dispose();
    _recommendRefresh.dispose();
    _searchInputs.dispose();
    _actionsSlot.dispose();
    _chrome.dispose();
    super.dispose();
  }

  /// 曲库行读缓存的订阅；测试注入快照 / 库没就绪时没有。
  StreamSubscription<MusicLibraryRows>? _libraryRows;

  /// 当前（或在途那轮）快照按哪一版行算的，见 [MusicLibraryRows.libraryRevision] /
  /// [MusicLibraryRows.recentRevision]。
  int _shownLibraryRevision = -1;
  int _shownRecentRevision = -1;

  int _visibilityEpoch = 0;
  late final CoalescedAsyncRunner<void> _libraryReload = CoalescedAsyncRunner(
    _loadLibrary,
  );

  void _onLibraryRows(MusicLibraryRows rows) {
    if (rows.libraryRevision != _shownLibraryRevision ||
        _libraryReload.isRunning) {
      // 在途那轮（上锁变化触发的）手上可能是更旧的行，跑完会盖掉这里换上的：补一轮。
      unawaited(_reload());
    } else if (rows.recentRevision != _shownRecentRevision) {
      // 只是又放了一首：曲库本身没变，只换「继续收听」那一排。
      _shownRecentRevision = rows.recentRevision;
      setState(() => _recentTracks = _recentTracksOf(rows, _visibility));
    }
    // 其余（测响度）不影响任何画面；起播时由引擎取最新的响度。
  }

  /// 重算曲库快照（单飞 + 尾沿：在途期间再触发只补一轮）。
  Future<void> _reload() => _libraryReload.trigger();

  Future<void> _loadLibrary() async {
    if (!mounted) return;
    final int epoch = _visibilityEpoch;
    final Future<MusicLibrarySnapshot> Function()? loader =
        widget.snapshotLoader;
    if (loader != null || !_app.isDatabaseReady) {
      final MusicLibrarySnapshot snap = loader == null
          ? MusicLibrarySnapshot.empty
          : await loader();
      if (mounted) {
        _showLibrary(snap, MediaVisibility.all, const <MusicTrackRow>[]);
      }
      return;
    }
    final FushiDatabase db = _app.database;
    final MusicLibraryLoad load = await loadMusicLibrary(db);
    // 在途期间上锁判据变了：这份作废，尾沿那轮会按新判据重算。
    if (!mounted ||
        epoch != _visibilityEpoch ||
        !_app.isDatabaseReady ||
        !identical(db, _app.database)) {
      return;
    }
    _shownLibraryRevision = load.rows.libraryRevision;
    _shownRecentRevision = load.rows.recentRevision;
    _showLibrary(
      load.snapshot,
      load.visibility,
      _recentTracksOf(load.rows, load.visibility),
    );
  }

  /// 歌单列表的排序：现在按哪种排、换一种、手动排序时行尾把手的拖拽（其它排序为 null）。
  /// 测试注入快照 / 库没开着（关库窗口）时整个没有：排序钮与把手都不出，等菜单选完时库已
  /// 关掉的那次换排序也不写。
  ({
    MusicPlaylistSort current,
    Future<void> Function(MusicPlaylistSort next) select,
    FushiReorderCallback? reorder,
  })?
  get _playlistSorting {
    if (widget.snapshotLoader != null || !_app.isDatabaseReady) return null;
    final MusicPlaylistSort current = MusicPreferences(
      _prefs,
    ).musicPlaylistSort;
    return (
      current: current,
      select: _setPlaylistSort,
      reorder: current == MusicPlaylistSort.manual
          ? (int from, int to) => unawaited(_reorderPlaylists(from, to))
          : null,
    );
  }

  /// 换歌单列表的排序；重读由 [_onPrefsChanged] 触发。
  Future<void> _setPlaylistSort(MusicPlaylistSort sort) async {
    final MusicPreferences musicPrefs = MusicPreferences(_prefs);
    final MusicPlaylistSort current = musicPrefs.musicPlaylistSort;
    try {
      await switchMusicPlaylistSort(
        _app.database,
        current: current,
        next: sort,
        at: DateTime.now().millisecondsSinceEpoch,
        write: musicPrefs.setMusicPlaylistSort,
      );
    } on Object catch (e) {
      FushiToast.show(
        msg: musicPlaylistErrorText(e),
        severity: ToastSeverity.error,
      );
    }
  }

  /// 上次按哪种排序列的歌单；偏好变了（本页 / 操作 / 换 Profile）就重读一遍。
  MusicPlaylistSort? _shownPlaylistSort;

  void _onPrefsChanged() {
    final MusicPlaylistSort sort = MusicPreferences(_prefs).musicPlaylistSort;
    if (sort == _shownPlaylistSort) return;
    setState(() => _shownPlaylistSort = sort);
    unawaited(_reload());
  }

  /// 拖完先在页面上挪好（不等重读，免得松手后跳回原位），再写库。
  Future<void> _reorderPlaylists(int from, int to) async {
    final MusicLibrarySnapshot? local = _localSnapshot;
    if (local == null || from == to) return;
    final List<MusicPlaylistRow> next = List<MusicPlaylistRow>.of(
      local.playlists,
    );
    next.insert(to, next.removeAt(from));
    final MusicLibrarySnapshot moved = local.withPlaylists(next);
    setState(() {
      _localSnapshot = moved;
      _snapshot = _mergeDevices(moved);
    });
    _publishSearchInputs();
    try {
      await _app.database.reorderMusicPlaylists(<String>[
        for (final MusicPlaylistRow p in next) p.playlistUid,
      ], at: DateTime.now().millisecondsSinceEpoch);
    } on Object catch (e) {
      FushiToast.show(
        msg: musicPlaylistErrorText(e),
        severity: ToastSeverity.error,
      );
      if (mounted) await _reload();
    }
  }

  void _showLibrary(
    MusicLibrarySnapshot snap,
    MediaVisibility visibility,
    List<MusicTrackRow> recent,
  ) {
    setState(() {
      _localSnapshot = snap;
      _visibility = visibility;
      _snapshot = _mergeDevices(snap);
      _recentTracks = recent;
    });
    _publishSearchInputs();
    unawaited(_resolveDiscArt(snap));
  }

  static List<MusicTrackRow> _recentTracksOf(
    MusicLibraryRows rows,
    MediaVisibility visibility,
  ) {
    final Set<String> seen = <String>{};
    return <MusicTrackRow>[
      for (final MusicTrackRow t in rows.recentTracks)
        if (t.albumUid == null || !visibility.hidesMusicAlbum(t.albumUid!))
          if (seen.add(t.albumUid ?? 'track:${t.trackUid}')) t,
    ].take(13).toList();
  }

  /// 识别快照里各专辑的盘面扫描图（后台 isolate 列目录，按目录缓存）。
  Future<void> _resolveDiscArt(MusicLibrarySnapshot snap) async {
    final Map<String, List<String>> tracksByAlbum = <String, List<String>>{};
    for (final MusicTrackRow t in snap.tracks) {
      final String? album = t.albumUid;
      if (album == null) continue;
      tracksByAlbum
          .putIfAbsent(album, () => <String>[])
          .add(rootRegistry.localPathOrEmpty(t.path));
    }
    final Map<String, String> resolved = tracksByAlbum.isEmpty
        ? const <String, String>{}
        : await MusicDiscArtIndex.instance.resolve(tracksByAlbum);
    // 标签不一致被拆成两张专辑的同一张 CD（一份带扫图、一份不带）共用盘面图。
    final Map<String, String> found = shareMusicDiscArtAcrossVersions(
      found: resolved,
      albums: <String, ({String title, List<String> trackPaths})>{
        for (final MapEntry<String, List<String>> e in tracksByAlbum.entries)
          if (snap.albumByUid[e.key] case final MusicAlbumRow a)
            e.key: (title: a.title, trackPaths: e.value),
      },
    );
    if (!mounted || !identical(snap, _localSnapshot)) return;
    MusicDiscArtIndex.instance.publish(found);
  }

  /// 「继续收听」：进播放页接着听。上次那首就是引擎此刻的当前曲（迷你条上那首）时
  /// 不重建队列、不从头重播，暂停着就接着放；否则从它所在专辑、那一首起播（散曲只播
  /// 它自己）。两种情况都进播放页，与专辑页「播放全部」、迷你条点按一致。
  void _continueListening(MusicTrackRow track, MusicLibrarySnapshot snap) {
    final MusicPlayerEngine engine = _app.musicHost.musicSession.engine;
    if (engine.current?.trackUid == track.trackUid) {
      if (!engine.playIntent) unawaited(engine.play());
    } else {
      final MusicAlbumRow? album = track.albumUid == null
          ? null
          : snap.albumByUid[track.albumUid];
      final List<MusicTrackRow> tracks = album == null
          ? <MusicTrackRow>[track]
          : snap.tracksOfAlbum(album.albumUid);
      final int start = tracks.indexWhere(
        (MusicTrackRow t) => t.trackUid == track.trackUid,
      );
      unawaited(
        engine.playQueue(
          <MusicPlayItem>[
            for (final MusicTrackRow t in tracks)
              musicPlayItemOf(t, album: album, trackPathOf: snap.trackPathOf),
          ],
          startIndex: start < 0 ? 0 : start,
          context: album == null
              ? MusicQueueContext.mixed
              : MusicQueueContext.album,
        ),
      );
    }
    openMusicPlayerPage(context);
  }

  /// 曲库顶部「继续收听」区：所有库页共用的「继续」组件
  /// [FushiContinueSpotlight]（2026-10-31 方案 A + 合一）。主卡是上次那首（专辑
  /// 封面 + 专辑名 + 曲名 · 艺人）；宽屏时最近听过的其余专辑排在旁边。点按 =
  /// 续播并进播放页，长按 / 右键 = 打开专辑（卡上不放按钮）。
  Widget? _buildContinueHero(MusicLibrarySnapshot snap) {
    if (_recentTracks.isEmpty) return null;
    MusicAlbumRow? albumOf(MusicTrackRow track) =>
        track.albumUid == null ? null : snap.albumByUid[track.albumUid];
    MusicCoverSource artOf(MusicTrackRow track) {
      final MusicAlbumRow? album = albumOf(track);
      return musicCoverSourceOf(
        track: track,
        album: album,
        albumEmbeddedPath: album == null
            ? null
            : snap.embeddedCoverPathOf(album),
      );
    }

    Widget coverOf(MusicTrackRow track, {BorderRadius? radius}) {
      final MusicCoverSource art = artOf(track);
      return MusicCover(
        coverPath: art.coverPath,
        embeddedFromPath: art.embeddedFromPath,
        borderRadius: radius,
      );
    }

    String? artistOf(MusicTrackRow track) =>
        track.artistCredit ?? albumOf(track)?.albumArtistCredit;
    Widget blockCoverOf(MusicTrackRow track) =>
        coverOf(track, radius: BorderRadius.zero);
    ImageProvider? tintOf(MusicTrackRow track) {
      final MusicCoverSource art = artOf(track);
      return musicCoverImageProvider(
        art.coverPath,
        embeddedFromPath: art.embeddedFromPath,
        size: 128,
      );
    }

    // 有盘面扫描图的专辑在色块版式下画成「封面 + 唱片」（W 原型）；没有就不画。
    Widget? discOf(MusicTrackRow track) {
      final String? path = _discArt[track.albumUid];
      if (path == null) return null;
      final MusicCoverSource art = artOf(track);
      return musicDiscArtImage(
        path,
        coverPath: art.coverPath,
        embeddedFromPath: art.embeddedFromPath,
      );
    }

    final MusicTrackRow track = _recentTracks.first;
    final MusicAlbumRow? album = albumOf(track);
    return FushiContinueSpotlight(
      sideRowKey: const ValueKey<String>('music-continue-side-row'),
      blockLabel: t.music_continue_listening,
      main: FushiContinueEntry(
        key: const ValueKey<String>('music-continue-hero'),
        focusId: const FushiFocusId('music-continue-hero'),
        cover: coverOf(track),
        blockCover: blockCoverOf(track),
        blockDisc: discOf(track),
        colorSource: tintOf(track),
        coverAspectRatio: 1,
        eyebrow: t.music_continue_listening,
        title: album?.title ?? track.title,
        metaLines: <String>[
          <String>[
            if (album != null) track.title,
            if (artistOf(track) case final String artist) artist,
          ].join(' · '),
        ],
        onOpen: () => _continueListening(track, snap),
        onLongPress: album == null ? null : () => _openAlbum(album),
      ),
      side: <FushiContinueEntry>[
        for (final MusicTrackRow t in _recentTracks.skip(1))
          if (albumOf(t) case final MusicAlbumRow? a)
            FushiContinueEntry(
              key: ValueKey<String>('music-continue-side/${t.trackUid}'),
              material: ShelfCoverMaterial.glossyAlbum,
              cover: coverOf(t),
              blockCover: blockCoverOf(t),
              blockDisc: discOf(t),
              colorSource: tintOf(t),
              coverAspectRatio: 1,
              title: a?.title ?? t.title,
              subtitle: artistOf(t),
              onOpen: () => _continueListening(t, snap),
              onLongPress: a == null ? null : () => _openAlbum(a),
            ),
      ],
    );
  }

  Future<void> _reloadServerAlbums() async {
    final Future<List<MusicServerAlbumRef>> Function()? loader =
        widget.serverAlbumsLoader;
    final List<MusicServerAlbumRef> albums = loader != null
        ? await loader()
        : (_app.isDatabaseReady
              ? await loadMixedServerAlbums(_app)
              : const <MusicServerAlbumRef>[]);
    if (!mounted) return;
    setState(() => _serverAlbums = albums);
    _publishSearchInputs();
  }

  /// 「在线 › 来源」里音源的顺序 / 开关 / 启用 / 服务器变了：重读推荐与搜索用的来源，
  /// 以及混排进曲库的服务器专辑。
  ///
  /// 来源视图在写完偏好后才回调：那时用户可能已经切走（来源视图已 dispose），本页
  /// 也可能已关掉，所以先判 mounted（之后的重读要经 ref 取 AppModel）。
  void _onOnlineSourcesChanged() {
    if (!mounted) return;
    unawaited(_reloadOnlineSources());
    unawaited(_reloadServerAlbums());
    // 加进曲库的服务器曲目此刻能不能播看服务器配置，那不在库表里。
    unawaited(_reload());
  }

  /// 「⋯ › 已移除的曲目」：从音乐库移除过的本地曲目（墓碑，拍板台 IDeN5PYaI7）在这里
  /// 恢复。它管的是本地曲库，跟着重扫一起放在曲库页的「⋯」里。
  Future<void> _openHiddenTracks() => Navigator.of(context).push<void>(
    adaptivePageRoute<void>(
      context: context,
      builder: (_) => const MusicHiddenTracksPage(),
    ),
  );

  Future<void> _addFolder({bool playlist = false}) async {
    final String? path = await pickRealDirectoryPath(
      context: context,
      appModel: _app,
      dialogTitle: t.music_folder_add,
    );
    if (path == null || !mounted) return;
    final bool? locked = await chooseMusicFolderLock(context, _app.database);
    if (locked == null || !mounted) return;
    setState(() => _scanning = true);
    try {
      final MusicFolderImport result = await MusicAudioIntake(
        _app.database,
      ).importMusicFolder(path, locked: locked, reuseCovering: playlist);
      final String? error = result.error;
      if (playlist && !locked && mounted) {
        final MusicPlaylistRow? created = await createMusicFolderPlaylist(
          _app.database,
          root: result.rootPath,
        );
        if (created != null) {
          FushiToast.show(
            msg: t.music_action_playlist_created(name: created.name),
          );
        } else if (error == null) {
          FushiToast.show(msg: t.music_library_search_empty);
        }
        // 有文件没读到时歌单可能不全，建成了也要说。
        if (error != null) _reportScanError(error);
      } else if (locked) {
        FushiToast.show(
          msg: MediaLockSession.instance.isUnlocked
              ? t.media_lock_marked_toast
              : t.media_lock_marked_hidden_toast,
        );
      } else if (error != null) {
        _reportScanError(error);
      } else if (result.alreadyCovered) {
        FushiToast.show(msg: t.music_folder_duplicate);
      } else {
        await _reportScan();
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    MusicDiscArtIndex.instance.invalidate();
    await _reload();
  }

  /// 「从本地添加 › 音频文件…」：指名的几个音频 / MV 交给音乐库（已被音乐来源覆盖的
  /// 重扫那个来源，其余「仅此一次」导入）。收的格式与音乐来源扫描一致：纯音频 + 视频
  /// 容器（MV，拍板台 left3568）。
  Future<void> _addAudioFiles() async {
    final List<String> paths = await pickRealFilePaths(
      context: context,
      appModel: _app,
      allowedExtensions: <String>{
        for (final String ext in kAudioExtensions) ext.substring(1),
        for (final String ext in kVideoExtensions) ext.substring(1),
      },
    );
    if (paths.isEmpty || !mounted) return;
    setState(() => _scanning = true);
    try {
      await _importMusicFiles(paths);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    MusicDiscArtIndex.instance.invalidate();
    await _reload();
  }

  /// 曲目文件交给音乐库并报结果（选文件与拖放共用）。
  Future<void> _importMusicFiles(List<String> paths) async {
    final MusicAudioIntakeResult result = await MusicAudioIntake(
      _app.database,
    ).importMusicFiles(paths);
    if (result.errors.isNotEmpty) {
      _reportScanError(result.errors.first);
    } else {
      await _reportScan();
    }
  }

  void _reportScanError(String error) => FushiToast.show(
    msg: t.music_scan_failed(error: error),
    severity: ToastSeverity.warning,
  );

  /// 拖进音乐页（曲库各分区与导入视图同一个处理，拍板台 left3568）：目录登记成音乐来源
  /// 并扫描，曲目文件（纯音频 + MV 视频容器）导入曲库，其余给「本页收什么」的提示
  /// （[planMusicDrop]）。扫描进行中不再叠一轮。
  Future<void> _handleMusicDrop(List<String> paths, Offset _) async {
    if (_scanning) {
      FushiToast.show(msg: t.music_drop_busy, severity: ToastSeverity.info);
      return;
    }
    final MusicDropPlan plan = planMusicDrop(
      paths,
      isDirectory: FileSystemEntity.isDirectorySync,
    );
    if (!plan.hasAny) {
      FushiToast.show(
        msg: t.drag_drop_unsupported_on_music,
        severity: ToastSeverity.info,
      );
      return;
    }
    setState(() => _scanning = true);
    try {
      bool scannedFolder = false;
      for (final String folder in plan.folders) {
        final MusicFolderImport result = await MusicAudioIntake(
          _app.database,
        ).importMusicFolder(folder);
        if (result.error case final String error) {
          _reportScanError(error);
        } else if (result.alreadyCovered) {
          FushiToast.show(msg: t.music_folder_duplicate);
        } else {
          scannedFolder = true;
        }
      }
      if (plan.files.isNotEmpty) {
        await _importMusicFiles(plan.files);
      } else if (scannedFolder) {
        await _reportScan();
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    MusicDiscArtIndex.instance.invalidate();
    await _sourcesKey.currentState?.reload();
    await _reload();
  }

  /// 「光盘 › 光盘镜像…」：选 `.iso` 文件登记成光盘专辑。
  Future<void> _addDiscImages() async {
    setState(() => _scanning = true);
    try {
      await pickAndAddMusicDiscImages(context: context, app: _app);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    await _reload();
  }

  /// 顶栏动作：搜索 · 视图平铺，来源与重扫在本页自己的「⋯」里；整组放不下时
  /// 再由 [FushiShellHeaderActions] 从尾部往前收，搜索恒外露。
  void _claimHeaderActions() {
    final bool idle = !_scanning;
    // 当前分区的「色块 / 列表」切换键（推荐 / 作品 / 墨水屏没有）。
    final (MusicViewKind, MusicViewStyle)? view =
        !_importOpen && musicViewStyleSwitchable(context)
        ? _libraryViewKind(_section)
        : null;
    _actionsSlot.claim(
      this,
      visible: true,
      actions: FushiShellHeaderActions(
        // Apple macOS 档（方案 A 拍板 Q7）：推荐页的刷新在工具栏（iOS 是下拉
        // 刷新，M3E 在各来源段头）。刷新中 / 没有插件推荐列表（单个服务器来源）
        // 时禁用。
        appleDesktopActions: <Widget>[
          if (!_importOpen && _section == MusicLibrarySection.recommend)
            ListenableBuilder(
              listenable: _recommendRefresh,
              builder: (BuildContext context, Widget? _) => FushiIconButton(
                key: const ValueKey<String>('music-recommend-refresh'),
                icon: FushiIcons.refresh,
                tooltip: t.music_plugin_home_refresh,
                onTap:
                    _recommendRefresh.available && !_recommendRefresh.refreshing
                    ? () => unawaited(_recommendRefresh.refresh())
                    : null,
              ),
            ),
        ],
        actions: <Widget>[
          FushiIconButton(
            key: const ValueKey<String>('music_open_search'),
            icon: FushiIcons.search,
            tooltip: t.music_library_search_hint,
            // 手机上也不收进「⋯」：曲库各分区没有搜索框，这颗是唯一入口
            // （拍板台 oeYQf0K5EU）。
            alwaysVisible: true,
            keepOnNarrowMasthead: true,
            onTap: () => unawaited(_openSearchPage()),
          ),
          if (!_importOpen && _section == MusicLibrarySection.playlists)
            if (_playlistSorting case final sorting?)
              musicPlaylistSortButton(
                current: sorting.current,
                // 菜单开着时可能开始关库，选完再过一次门。
                onChanged: (MusicPlaylistSort next) async =>
                    _playlistSorting?.select(next),
              ),
          if (view != null)
            musicViewStyleToggleButton(
              view.$1,
              _libraryStyle(context, _section),
            ),
          // 低频的本地曲库维护（重扫 / 已移除的曲目）收进「⋯」（设计稿 M1：顶栏只
          // 平铺 搜索 · 视图 · 添加；「添加」是工具栏右端的导入钮）。来源与插件不在
          // 这里：它们是「在线」组的页签，与书 / 漫画 / 视频库同位（拍板台
          // 4GBgF6TrNr）。
          FushiHeaderMoreButton(
            buttonKey: const ValueKey<String>('music-library-more'),
            entries: <FushiHeaderMoreEntry>[
              FushiHeaderMoreEntry(
                key: const ValueKey<String>('music_hidden_tracks'),
                icon: FushiIcons.visibilityOff,
                label: t.music_hidden_tracks_title,
                onSelected: _openHiddenTracks,
              ),
              FushiHeaderMoreEntry(
                key: const ValueKey<String>('music_rescan'),
                icon: FushiIcons.refresh,
                label: t.music_library_rescan,
                enabled: idle,
                onSelected: _rescan,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 导入钮（IM12）：与书 / 漫画 / 视频 / 游戏同一个导入钮，切到「导入」视图
  /// （[MusicImportView]），再点一次回到进来前的分区。原菜单里的动作（音乐文件夹 /
  /// 音频文件 / 光盘文件夹 / 光盘镜像 / 音频 CD）全部成了视图里的方式块。
  void _toggleImport() => setState(() {
    _chrome.resetToTop();
    _importOpen = !_importOpen;
  });

  /// 空曲库「去导入」（IM20：与书 / 视频 / 游戏同一个 CTA）。
  void _openImport() {
    if (_importOpen) return;
    _toggleImport();
  }

  /// 来源区一次扫描收尾：盘面图可能随新目录进来，失效后重读曲库。
  void _onSourcesChanged() {
    MusicDiscArtIndex.instance.invalidate();
    unawaited(_reload());
  }

  /// 「导入」视图：方式块动作就是原导入菜单那批函数（扫描中标记 / 重读都在这里）。
  Widget _buildImportView() => MusicImportView(
    key: const ValueKey<String>('music-import-view'),
    sourcesKey: _sourcesKey,
    pendingAdopt: MusicAdoptPendingRow(
      db: _app.database,
      prefs: MusicPreferences(ref.read(preferencesRepositoryProvider)),
    ),
    onAddFolder: _addFolder,
    onFolderPlaylist: () => _addFolder(playlist: true),
    onAddAudioFiles: _addAudioFiles,
    onAddDiscFolder: _addDisc,
    onAddDiscImages: _addDiscImages,
    onReadCd: _readCd,
    audioCdSupported: musicAudioCdSupported(),
    onLibraryChanged: _onSourcesChanged,
    onDrop: _handleMusicDrop,
    busy: _scanning,
  );

  void _selectSection(MusicLibrarySection v) {
    _refreshDevices();
    _showSection(v);
  }

  void _showSection(MusicLibrarySection v) => setState(() {
    // 换了分区，新页面从顶部开始：页头回来、大字展开。
    if (v != _section || _importOpen) _chrome.resetToTop();
    // 点任一分区页签都离开导入视图。
    _importOpen = false;
    _section = v;
    switch (musicLibrarySectionGroupOf(v)) {
      case LibrarySectionGroup.library:
        _lastLibrarySection = v;
        LibrarySectionHistory.remember(LibraryLanding.music, v);
      case LibrarySectionGroup.online:
        _lastOnlineSection = v;
    }
  });

  /// 「在线 › 来源」里「添加来源 › 音源插件」：就地切到「在线 › 插件」（与其它库页
  /// 「来源」去「扩展」同一做法）。
  void _selectPlugins() => _selectSection(MusicLibrarySection.plugins);

  /// 顶栏行（页签 + 动作组 + 导入钮）；[secondary] 只在页头大字顶栏里给。
  Widget _buildChromeBar({Widget? secondary, bool secondaryInline = false}) =>
      FushiFloatingChromeBar(
        secondaryInline: secondaryInline,
        tabs: _buildTopTabs(),
        slot: _actionsSlot,
        secondary: secondary,
        trailing: libraryImportChromeButton(
          selected: _importOpen,
          onTap: _toggleImport,
          focusIdPrefix: 'music-library-view',
        ),
      );

  /// 一级「曲库 / 在线」两组（与书 / 漫画 / 视频 / 游戏库壳同一分法）：在线组只有一个
  /// 成员时以它命名，否则叫「在线」（[LibrarySectionGroup.online]）。
  Widget _buildTopTabs() {
    final bool inLibrary =
        musicLibrarySectionGroupOf(_section) == LibrarySectionGroup.library;
    final MusicLibrarySection libraryValue = inLibrary
        ? _section
        : _lastLibrarySection;
    final List<MusicLibrarySection> online = _onlineSections;
    return LibrarySectionTabs<MusicLibrarySection>(
      tabs: <LibrarySectionTab<MusicLibrarySection>>[
        LibrarySectionTab<MusicLibrarySection>(
          value: libraryValue,
          label: t.music_library_tab,
          orderId: LibrarySectionGroup.library.name,
        ),
        LibrarySectionTab<MusicLibrarySection>(
          value: _onlineGroupValue(online),
          label: online.length == 1
              ? musicLibrarySectionLabel(online.single)
              : t.library_view_online,
          labelKey: const ValueKey<String>('music-library-online-tab'),
          orderId: LibrarySectionGroup.online.name,
        ),
      ],
      // 停在导入视图时高亮「曲库」组：导入管理的就是本地曲库。此时高亮只是视觉锚点、
      // 不是当前视图，点它照常切回曲库（与库页壳同一规则，BUG-4706）。
      selected: _importOpen ? libraryValue : _section,
      selectedIsCurrent: !_importOpen,
      onChanged: _selectSection,
      focusIdPrefix: 'music-library-view',
      floating: true,
    );
  }

  /// 当前组的二级胶囊（曲库：歌曲 / 专辑 / 艺人 / 歌单 / 作品；在线：推荐 / 来源 /
  /// 插件）；组内只有一个分区或在导入视图时为空。
  Widget _buildSubTabs(FushiDesignTokens tokens) {
    final Widget? tabs = _buildSubTabsBody();
    if (tabs == null) return const SizedBox.shrink();
    return Padding(
      // 与顶栏胶囊、页面内容同一条页边；二级下划线页签贴着顶栏（与书架 / 视频 /
      // 游戏库同一间距）。
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
      child: Align(alignment: AlignmentDirectional.centerStart, child: tabs),
    );
  }

  /// 当前组的二级页签本体（不带页边 / 对齐）；组内只有一个分区或在导入视图时为
  /// null。页头大字顶栏里交给大字行（[FushiFloatingChromeBar.secondary]）。
  Widget? _buildSubTabsBody() {
    // 导入视图不属于任何分区：不画二级页签。
    if (_importOpen) return null;
    if (musicLibrarySectionGroupOf(_section) == LibrarySectionGroup.online) {
      final List<MusicLibrarySection> online = _onlineSections;
      if (online.length < 2) return null;
      return LibrarySectionTabs<MusicLibrarySection>(
        // 换组即换一份页签（段数与段值都变），不复用旧 controller。
        key: const ValueKey<String>('music-library-online-subtabs'),
        tabs: <LibrarySectionTab<MusicLibrarySection>>[
          for (final MusicLibrarySection s in online)
            LibrarySectionTab<MusicLibrarySection>(
              value: s,
              label: musicLibrarySectionLabel(s),
              labelKey: ValueKey<String>('music-online-tab-${s.name}'),
            ),
        ],
        selected: _section,
        onChanged: _selectSection,
        focusIdPrefix: 'music-library-online',
        secondary: true,
        // 与库页壳一样，各组的二级页签各自记顺序（反馈 ndQ5eXLcqp）。
        orderKey: 'music-library-online',
      );
    }
    return LibrarySectionTabs<MusicLibrarySection>(
      key: const ValueKey<String>('music-library-library-subtabs'),
      tabs: <LibrarySectionTab<MusicLibrarySection>>[
        for (final MusicLibrarySection s in MusicLibrarySection.values)
          if (musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library)
            LibrarySectionTab<MusicLibrarySection>(
              value: s,
              label: musicLibrarySectionLabel(s),
            ),
      ],
      selected: _section,
      onChanged: _selectSection,
      focusIdPrefix: 'music-library-subview',
      secondary: true,
      // 二级用 M3 secondary tabs（文字 + 横贯下划线），不再是第二枚浮动胶囊：
      // 与一级按钮组胶囊拉开层级（2026-10-30 用户拍板方案 B）。
      // 反馈 ndQ5eXLcqp：长按 / 右键页签栏自定义曲库分区顺序。
      orderKey: 'music-library',
    );
  }

  Future<void> _rescan() async {
    setState(() => _scanning = true);
    try {
      final SourceLibraryScanner scanner = SourceLibraryScanner(
        _app.database,
        transcribeAudiobook: null,
      );
      String? error;
      for (final MediaSourceRow source
          in await _app.database.getMediaSourcesByKind(
            SourceLibraryKind.music.dbValue,
          )) {
        final SourceScanSummary summary = await scanner.scan(source);
        error ??= summary.error;
      }
      if (error != null) {
        FushiToast.show(msg: t.music_scan_failed(error: error));
      } else {
        await _reportScan();
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    // 重扫后重新识别盘面图（用户可能刚把扫图放进专辑目录）。
    MusicDiscArtIndex.instance.invalidate();
    await _reload();
  }

  Future<void> _addDisc() async {
    setState(() => _scanning = true);
    try {
      await pickAndAddMusicDiscs(context: context, app: _app);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    await _reload();
  }

  Future<void> _readCd() async {
    setState(() => _scanning = true);
    try {
      await readAudioCdIntoLibrary(context: context, app: _app);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
    await _reload();
  }

  Future<void> _reportScan() async {
    final int count = (await _app.database.listMusicTracks()).length;
    FushiToast.show(msg: t.music_scan_done(count: count));
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) =>
      handleMusicShortcutKey(
        event,
        registry: _app.shortcutRegistry,
        engine: _app.musicHost.musicSession.engine,
        // 曲库：裸方向键留给网格焦点移动（播放页才有裸 ←/→ ±5 秒）。
        surface: ShortcutSurface.musicLibrary,
      );

  /// 打开专辑：有盘面扫描图的 CD 专辑从被点的色块原位（[origin]，全局矩形）放大成
  /// CD 详情（设计稿 M3），其余进专辑页。
  void _openAlbum(MusicAlbumRow album, [Rect? origin]) {
    final MusicLibrarySnapshot snap = _snapshot ?? MusicLibrarySnapshot.empty;
    final String? discArt = _discArt[album.albumUid];
    if (discArt != null) {
      unawaited(
        showMusicCdDetail(
          context: context,
          album: album,
          tracks: snap.tracksOfAlbum(album.albumUid),
          embeddedCoverPath: snap.embeddedCoverPathOf(album),
          discArtPath: discArt,
          origin: origin,
          onOpenAlbumPage: () => _openAlbumPage(album),
        ),
      );
      return;
    }
    _openAlbumPage(album);
  }

  /// 完整专辑页（CD 详情右上角「专辑详情」也进这里）。
  void _openAlbumPage(MusicAlbumRow album) {
    final MusicLibrarySnapshot snap = _snapshot ?? MusicLibrarySnapshot.empty;
    unawaited(
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          zoomFromCard: true,
          builder: (_) => MusicAlbumPage(
            album: album,
            tracks: snap.tracksOfAlbum(album.albumUid),
            embeddedCoverPath: snap.embeddedCoverPathOf(album),
            disc: snap.discOf(album),
          ),
        ),
      ),
    );
  }

  Future<void> _openArtist(MusicArtistRow artist) async {
    final MusicLibrarySnapshot library =
        _snapshot ?? MusicLibrarySnapshot.empty;
    final List<MusicTrackRow> tracks = await _app.database
        .listMusicTracksByArtist(artist.artistUid);
    final MediaVisibility visibility = await MediaVisibility.load(
      _app.database,
    );
    tracks.removeWhere(
      (MusicTrackRow t) => visibility.hidesMusicTrack(t.trackUid),
    );
    // 同一位艺人在已配对设备上的曲目接在本机曲目后面，同一条队列。
    final List<MusicLibraryEntry> entries = <MusicLibraryEntry>[
      for (final MusicTrackRow t in tracks) MusicLocalEntry(t),
      ...library.deviceTracksOfArtist(artist.artistUid),
    ];
    if (!mounted || entries.isEmpty) return;
    await Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => MusicTrackListPage.entries(
          title: artist.name,
          entries: entries,
          albums: library.albumByUid,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicLibrarySnapshot? snap = _snapshot;
    // 首页的悬浮条宿主不给各 tab 加底部留白（会截短别的 tab 的列表），音乐页自己让位。
    _claimHeaderActions();
    final bool redesign = shellRedesignActive(context);
    final bool floats = _chromeFloats(context);
    _floatingNow = floats;
    // 「继续收听」属于曲库与推荐：「在线 › 来源 / 插件」是管理页，不带播放卡。
    final Widget? hero = snap == null || _importOpen || _inOnlineManageView
        ? null
        : _buildContinueHero(snap);
    final Widget sections = _importOpen
        ? _buildImportView()
        : _buildSectionsNavigator(
            context,
            snap,
            // 「继续收听」是当前分区列表的首块、跟着内容一起滚（与书架 / 视频 / 游戏库
            // 一样），不钉在列表上方：交给各分区的滚动视图当首块。
            leading: hero == null
                ? null
                : Padding(
                    padding: EdgeInsets.only(bottom: tokens.spacing.gap * 1.5),
                    child: hero,
                  ),
          );
    // 整页落点（拍板台 left3568）：导入视图自己带落点与虚线框（同一个处理），开着时
    // 外层这层让位，免得一次拖放被两层各处理一遍。
    return FushiFileDropTarget(
      debugLabel: 'music-library',
      // 「在线 › 来源 / 插件」自己挂 .fushiplug 落点（BUG-4712），同理让位。
      enabled: !_importOpen && !_inOnlineManageView,
      onDrop: _handleMusicDrop,
      child: MusicBarReserve(
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: _handleKey,
          // 顶栏与书架 / 漫画 / 视频 / 游戏库页同一套 M3E 浮动工具栏行
          // （[FushiFloatingChromeBar]，用户 2026-10-30「音乐的顶栏和其他的不太
          // 一样」）：宽窗下页面名胶囊（外壳经 [FushiShellInlineTitle] 交给本行画）
          // + 分区页签胶囊 + 右侧动作组同一行；动作登记进本页自己的 [_actionsSlot]，
          // 放不下按优先级收进「⋯」。
          child: FushiShellTitleScope(
            title: FushiShellTitleScope.maybeTitleOf(context) ?? '',
            actionsSlot: _actionsSlot,
            child: SafeArea(
              bottom: false,
              child: redesign
                  ? _buildMastheadPage(
                      tokens: tokens,
                      sections: sections,
                      floats: floats,
                    )
                  : _buildClassicPage(tokens: tokens, sections: sections),
            ),
          ),
        ),
      ),
    );
  }

  /// 重设计外壳：页头大字叠在内容上（[FushiFloatingChromeOverlay]，与书架 / 视频 /
  /// 游戏库同一套），滚动驱动大字收缩与 90% 底色模糊底板。二级页签交给大字行：曲库
  /// 组是歌曲 / 专辑 / 艺人 / 歌单 / 作品，推荐页是来源页签
  /// （[musicRecommendSourceTabs]）。
  ///
  /// 只有 [floats] 的分区（[_chromeFloats]）把内容铺到大字底下、把滚动喂给
  /// [_chrome]；其余分区整体排在大字下面（顶部让出 `MediaQuery` 里的让位 + 一档
  /// 间距，与改前的固定页头同一版面），滚动与版面通知都不往上报，大字不收。
  Widget _buildMastheadPage({
    required FushiDesignTokens tokens,
    required Widget sections,
    required bool floats,
  }) {
    // 推荐页内容浮在大字底下时，分区行下面再跟一行推荐的来源页签（三级，只属于
    // 推荐页）。
    final Widget? recommendTabs = floats
        ? musicRecommendSourceTabs(
            sources: _recommendSources,
            selected: _recommendSource,
            onSelect: _selectRecommendSource,
          )
        : null;
    final Widget body = NotificationListener<ScrollMetricsNotification>(
      // 不浮的分区：它的列表不是页头的主滚动区，版面通知（列表长度变了）不能
      // 拿去改大字的收缩进度。
      onNotification: (ScrollMetricsNotification _) => !_floatingNow,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onChromeScroll,
        // 页头让位并进 `MediaQuery` 顶部内边距：推荐页的滚动视图
        // （[musicBrowsePagePadding]）据此从大字下方起排、往下滚时滚到大字
        // 底下。树形恒定（只换内边距），切分区不重挂分区导航。
        child: FushiFloatingChromeScrollInset(
          child: Builder(
            builder: (BuildContext context) {
              final double top = MediaQuery.paddingOf(context).top;
              return Stack(
                children: <Widget>[
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SizedBox(height: floats ? 0 : top + tokens.spacing.gap),
                      Expanded(
                        child: MediaQuery.removePadding(
                          context: context,
                          removeTop: !floats,
                          child: sections,
                        ),
                      ),
                    ],
                  ),
                  if (_scanning)
                    Positioned(
                      top: top,
                      left: 0,
                      right: 0,
                      child: const FushiLinearProgressIndicator(),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    return LibraryLayout<MusicLibrarySection>(
      spec: _chromeSpec(accessory: recommendTabs),
      body: body,
      // M3E：音乐自己的页头大字（二级页签与推荐来源页签同排进大字行，不叠嵌套
      // 工具区），与改前逐像素相同。
      materialBuilder: (BuildContext context) {
        final Widget? groupTabs = _buildSubTabsBody();
        // 封面网格：在线组的页签与来源下拉并成一排，放得下就跟在「曲库 / 在线」后面
        // （2026-12-25 定稿）；拼贴布局照旧分两行排在大字下面。
        final bool inline =
            !_importOpen &&
            musicLibrarySectionGroupOf(_section) ==
                LibrarySectionGroup.online &&
            !musicRecommendPosterMode(context);
        final Widget? secondary = inline
            ? _inlineOnlineTabs(groupTabs, sourceMenu: floats)
            : groupTabs != null && recommendTabs != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: tokens.spacing.gap / 2,
                children: <Widget>[groupTabs, recommendTabs],
              )
            : groupTabs ?? recommendTabs;
        return FushiFloatingChromeScope(
          controller: _chrome,
          child: FushiFloatingChromeOverlay(
            masthead: true,
            chrome: _buildChromeBar(
              secondary: secondary,
              secondaryInline: inline,
            ),
            child: body,
          ),
        );
      },
    );
  }

  /// 封面网格下在线组的一排：分区页签 + 推荐页的来源下拉（[sourceMenu]）。来源名长短
  /// 不定（服务器名由用户起），下拉最多占半排、超出省略；页签用其余的宽，放不下时横滑。
  Widget? _inlineOnlineTabs(Widget? groupTabs, {required bool sourceMenu}) {
    final Widget? menu = sourceMenu
        ? musicRecommendSourceMenu(
            sources: _recommendSources,
            selected: _recommendSource,
            onSelect: _selectRecommendSource,
          )
        : null;
    if (groupTabs == null || menu == null) return groupTabs ?? menu;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) => Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: <Widget>[
          Flexible(child: groupTabs),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: c.maxWidth / 2),
            child: menu,
          ),
        ],
      ),
    );
  }

  /// 库页外壳要画什么（Apple 外壳由它画；M3E 走上面的 materialBuilder）。与
  /// [_buildTopTabs] / [_buildSubTabsBody] 同一份分组、同一组焦点 id 与顺序键。
  LibraryChromeSpec<MusicLibrarySection> _chromeSpec({Widget? accessory}) {
    final bool inLibrary =
        musicLibrarySectionGroupOf(_section) == LibrarySectionGroup.library;
    final MusicLibrarySection libraryValue = inLibrary
        ? _section
        : _lastLibrarySection;
    final List<MusicLibrarySection> online = _onlineSections;
    return LibraryChromeSpec<MusicLibrarySection>(
      title: FushiShellTitleScope.maybeTitleOf(context) ?? '',
      groups: <LibraryChromeGroup<MusicLibrarySection>>[
        LibraryChromeGroup<MusicLibrarySection>(
          group: LibrarySectionGroup.library,
          label: t.music_library_tab,
          value: libraryValue,
          members: <LibrarySectionTab<MusicLibrarySection>>[
            for (final MusicLibrarySection s in MusicLibrarySection.values)
              if (musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library)
                LibrarySectionTab<MusicLibrarySection>(
                  value: s,
                  label: musicLibrarySectionLabel(s),
                ),
          ],
          subFocusIdPrefix: 'music-library-subview',
          orderKey: 'music-library',
        ),
        LibraryChromeGroup<MusicLibrarySection>(
          group: LibrarySectionGroup.online,
          label: online.length == 1
              ? musicLibrarySectionLabel(online.single)
              : t.library_view_online,
          value: _onlineGroupValue(online),
          members: <LibrarySectionTab<MusicLibrarySection>>[
            for (final MusicLibrarySection s in online)
              LibrarySectionTab<MusicLibrarySection>(
                value: s,
                label: musicLibrarySectionLabel(s),
              ),
          ],
          subFocusIdPrefix: 'music-library-online',
          orderKey: 'music-library-online',
        ),
      ],
      // 停在导入视图时高亮「曲库」组（视觉锚点，BUG-4706）。
      selected: _importOpen ? libraryValue : _section,
      currentGroup: _importOpen ? null : musicLibrarySectionGroupOf(_section),
      selectedIsCurrent: !_importOpen,
      onSelect: _selectSection,
      focusIdPrefix: 'music-library-view',
      actionsSlot: _actionsSlot,
      chrome: _chrome,
      import: LibraryChromeImport(
        selected: _importOpen,
        onTap: _toggleImport,
        focusIdPrefix: 'music-library-view',
      ),
      iconOf: musicLibrarySectionIcon,
      accessory: accessory,
    );
  }

  /// 原外壳（墨水屏）：固定页头 + 曲库二级页签，下面是分区内容。
  Widget _buildClassicPage({
    required FushiDesignTokens tokens,
    required Widget sections,
  }) {
    // 外壳给库页留的顶部呼吸（[FushiFloatingChromeInset]）由页头上方的
    // 定高空白吃掉：本页工具栏是固定页头、不随滚动收起，下面各分区自己滚。
    // 子树 inset 归零，分区的滚动视图不再重复让位。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const FushiFloatingChromeInsetSpacer(),
        Expanded(
          child: FushiFloatingChromeInset(
            top: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 一级只放「曲库 / 推荐」两组（2026-10-30 用户拍板方案 D，
                // 与书 / 漫画 / 视频 / 游戏库同一分法）；入库动作收在右端的
                // 导入视图里（IM12）。
                _buildChromeBar(),
                _buildSubTabs(tokens),
                SizedBox(height: tokens.spacing.gap),
                if (_scanning) const FushiLinearProgressIndicator(),
                Expanded(child: sections),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 分区内容：触屏横滑切相邻分区，序即两级页签的视觉序（曲库各分区 → 推荐 → 来源
  /// → 插件），跨组照样接着滑；首 / 末再往外交给首页外壳切模块（与书架 / 视频 / 游戏库
  /// 同一层 [SectionSwipeNavigator]）。
  Widget _buildSectionsNavigator(
    BuildContext context,
    MusicLibrarySnapshot? snap, {
    Widget? leading,
  }) => SectionSwipeNavigator<MusicLibrarySection>(
    sections: <MusicLibrarySection>[
      for (final MusicLibrarySection s in MusicLibrarySection.values)
        if (musicLibrarySectionGroupOf(s) == LibrarySectionGroup.library) s,
      ..._onlineSections,
    ],
    selected: _section,
    onSelect: _selectSection,
    child: snap == null
        ? const FushiLoadingView()
        : AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            // 每个分区一份自己的主滚动控制器：切区淡出期间新旧两个主滚动视图同时在
            // 树上（tab 被藏起时 ticker 静音、旧子树一直不移除），共用外壳那一个会让
            // Scrollbar 断言「attached to more than one ScrollPosition」。与视频库
            // 外壳的保活分区同一套做法。
            child: KeyedSubtree(
              key: ValueKey<MusicLibrarySection>(_section),
              child: SectionPrimaryScrollScope(
                child: _buildSection(context, snap, leading: leading),
              ),
            ),
          ),
  );

  int _onlineRevision = 0;

  Future<void> _reloadOnlineSources() async {
    final int revision = ++_onlineRevision;
    if (widget.snapshotLoader != null) return;
    final List<MusicOrderedSource> ordered =
        await loadOrderedMusicOnlineSources(_app);
    if (!mounted || revision != _onlineRevision) return;
    _setOnlineSources(ordered);
  }

  /// 换上在线来源：唯一的写入口，此刻藏着的插件一律先滤掉
  /// （[visibleMusicOnlineSources]），推荐 / 搜索 / 账号歌单读到的都是滤过的。
  void _setOnlineSources(List<MusicOrderedSource> sources) {
    final List<MusicOrderedSource> ordered = visibleMusicOnlineSources(
      sources,
      (String id) => _plugins.isHidden(id),
    );
    setState(() {
      _onlineSources = ordered;
      // 账号歌单等不受「来源」页显示开关影响：列全部插件音源。
      _pluginSources = <MusicPluginManifest>[
        for (final MusicOrderedSource o in ordered)
          if (o.source case final MusicPluginOnlineSource p) p.manifest,
      ];
      _section = musicLibrarySectionAfterSourcesChanged(
        current: _section,
        lastLibrary: _lastLibrarySection,
        hasRecommend: _hasRecommend,
      );
    });
    _publishSearchInputs();
  }

  /// 统一搜索里本地条目的卡片与跳转（本地专辑卡带光盘菜单 / 格式徽章，复用曲库网格的）。
  MusicSearchLocalActions _localActions(MusicLibrarySnapshot snap) =>
      MusicSearchLocalActions(
        albumCard: (BuildContext context, MusicAlbumRow album) => _AlbumCard(
          key: ValueKey<String>('music-album-${album.albumUid}'),
          album: album,
          tracks: snap.tracksOfAlbum(album.albumUid),
          embeddedCoverPath: snap.embeddedCoverPathOf(album),
          disc: snap.discOf(album),
          discArtPath: _discArt[album.albumUid],
          onTap: (Rect? origin) => _openAlbum(album, origin),
        ),
        openAlbum: _openAlbum,
        openArtist: (MusicArtistRow a) => unawaited(_openArtist(a)),
      );

  /// [leading]：当前分区滚动视图的首块（「继续收听」，自带与下方内容的间距），随
  /// 内容一起滚；没有滚动视图的空态排在占位语上方。推荐页内容浮在页头大字底下时
  /// （[_chromeFloats]）来源选中值也由本页持有、页签画在大字行里。
  Widget _buildSection(
    BuildContext context,
    MusicLibrarySnapshot snap, {
    Widget? leading,
  }) {
    if (_section == MusicLibrarySection.recommend) {
      final bool hosted = _chromeFloats(context);
      return MusicSourcesRecommendView(
        sources: _recommendSources,
        onSourcesChanged: () => unawaited(_reloadOnlineSources()),
        selectedSource: hosted ? _recommendSource : null,
        onSelectSource: hosted ? _selectRecommendSource : null,
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[_onlineSearchEntry(context), ?leading],
        ),
        refreshHandle: _recommendRefresh,
      );
    }
    if (_section == MusicLibrarySection.sources) {
      return MusicOnlineSourcesView(
        key: const ValueKey<String>('music-section-sources'),
        onChanged: _onOnlineSourcesChanged,
        onOpenPlugins: isMusicPluginSourcesAvailable ? _selectPlugins : null,
        leading: _onlineSearchEntry(context),
      );
    }
    if (_section == MusicLibrarySection.plugins) {
      return const MusicPluginsView(
        key: ValueKey<String>('music-section-plugins'),
      );
    }
    final List<MusicPluginManifest> accountLists = _pluginsWith(
      MusicPluginCapability.library,
    );
    final bool accountPlaylists =
        _section == MusicLibrarySection.playlists && accountLists.isNotEmpty;
    if (snap.isEmpty &&
        _serverAlbums.isEmpty &&
        !accountPlaylists &&
        _section != MusicLibrarySection.works) {
      return _aboveEmptyState(
        context,
        leading,
        FushiPlaceholderMessage(
          icon: FushiIcons.music,
          message: t.music_library_empty,
          detail: t.music_library_empty_hint,
          // IM20：与书 / 视频 / 游戏同一个「去导入」，进导入视图选方式。
          action: FushiFilledButton.icon(
            key: const ValueKey<String>('music_empty_go_import'),
            onPressed: _openImport,
            icon: const FushiIcon(FushiIcons.libraryAdd),
            label: Text(t.library_empty_go_import),
          ),
        ),
      );
    }
    Widget buildMaterial(BuildContext context) {
      if (accountPlaylists) {
        return _playlistsWithAccounts(
          context,
          accountLists,
          snap.playlists,
          snap.playlistTrackCounts,
          leading: leading,
        );
      }
      return _localSection(context, _section, snap, leading: leading);
    }

    if (_section != MusicLibrarySection.playlists) {
      return buildMaterial(context);
    }
    return FushiSkinSwitch(
      apple: (BuildContext context) {
        return _ApplePlaylists(
          accounts: accountLists,
          playlists: snap.playlists,
          counts: snap.playlistTrackCounts,
          style: _libraryStyle(context, MusicLibrarySection.playlists),
          leading: leading,
          onReorder: _playlistSorting?.reorder,
        );
      },
      material: buildMaterial,
    );
  }

  /// 「在线」区（推荐 / 来源）列表首块的搜索框，跟着内容滚：与其它模块的在线区同一
  /// 档页内搜索框，点开进二级搜索页（曲库与各在线来源一起搜）。单个服务器来源自带
  /// 它自己的搜索，不再叠一个。
  Widget _onlineSearchEntry(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      bottom: FushiDesignTokens.of(context).spacing.gap * 1.5,
    ),
    child: FushiSearchEntryButton(
      key: const ValueKey<String>('music-online-search-entry'),
      hintText: t.music_library_search_hint,
      size: FushiSearchFieldSize.page,
      onPressed: () => unawaited(_openSearchPage()),
    ),
  );

  /// 专辑 / 光盘网格当前尺寸档下的「每行数量」，null = 自动。
  int? _gridFixedColumns(BuildContext context) => _prefs.libraryGridColumns(
    LibraryGridDomain.music,
    libraryGridSizeClassOf(context),
  );

  /// 写回「每行数量」（null = 自动）。偏好没装好时不给（[_gridColumnsWriter]）。
  void _setGridColumns(int? columns) {
    unawaited(
      _prefs.setLibraryGridColumns(
        LibraryGridDomain.music,
        libraryGridSizeClassOf(context),
        columns,
      ),
    );
    setState(() {});
  }

  /// 网格缩放口的写回。
  ValueChanged<int?> get _gridColumnsWriter => _setGridColumns;

  /// 本地（含混排服务器专辑）分区内容。
  Widget _localSection(
    BuildContext context,
    MusicLibrarySection section,
    MusicLibrarySnapshot snap, {
    Widget? leading,
  }) {
    return switch (section) {
      MusicLibrarySection.home || MusicLibrarySection.albums => _AlbumGrid(
        snapshot: snap,
        albums: section == MusicLibrarySection.home
            ? (snap.albums.toList()..sort(
                (MusicAlbumRow left, MusicAlbumRow right) =>
                    right.addedAt.compareTo(left.addedAt),
              ))
            : snap.albums,
        serverAlbums: <MusicServerAlbumRef>[
          ...snap.deviceAlbums,
          ..._serverAlbums,
        ],
        discArt: _discArt,
        onOpen: _openAlbum,
        style: _libraryStyle(context, MusicLibrarySection.albums),
        fixedColumns: _gridFixedColumns(context),
        onColumnsChanged: _gridColumnsWriter,
        leading: section == MusicLibrarySection.home
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ?leading,
                  // 与上面「继续收听」同一种区块标题：色块版式都用
                  // [FushiBlockSectionTitle]，其余版式用通用区块标题。
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: FushiContinueBlocks.active(context)
                        ? FushiBlockSectionTitle(t.music_server_recently_added)
                        : FushiSectionTitle(
                            t.music_server_recently_added,
                            padding: EdgeInsets.zero,
                          ),
                  ),
                ],
              )
            : leading,
      ),
      MusicLibrarySection.discs => _discSection(context, snap, leading),
      MusicLibrarySection.artists => _ArtistList(
        snapshot: snap,
        artists: snap.artists,
        onOpen: (MusicArtistRow a) => unawaited(_openArtist(a)),
        style: _libraryStyle(context, MusicLibrarySection.artists),
        leading: leading,
      ),
      // 本地曲目在前，加入音乐库的远程曲目（YouTube / 在线插件，v148）随后，同一条队列。
      // 在线组的分区不走这里（[_buildSection] 先分走），与歌曲同画法只为穷尽。
      MusicLibrarySection.songs ||
      MusicLibrarySection.recommend ||
      MusicLibrarySection.sources ||
      MusicLibrarySection.plugins => MusicTrackList.entries(
        entries: snap.songEntries,
        albums: snap.albumByUid,
        context: MusicQueueContext.mixed,
        style: _libraryStyle(context, MusicLibrarySection.songs),
        leading: leading,
      ),
      MusicLibrarySection.works => _aboveEmptyState(
        context,
        leading,
        FushiPlaceholderMessage(
          icon: FushiIcons.music,
          message: t.music_section_works,
          detail: t.music_works_empty,
        ),
      ),
      MusicLibrarySection.playlists =>
        snap.playlists.isEmpty
            ? _aboveEmptyState(
                context,
                leading,
                FushiPlaceholderMessage(
                  icon: FushiIcons.playlist,
                  message: t.music_playlists_empty,
                  action: const _LocalPlaylistActions(),
                ),
              )
            : _PlaylistList(
                playlists: snap.playlists,
                counts: snap.playlistTrackCounts,
                style: _libraryStyle(context, MusicLibrarySection.playlists),
                leading: leading,
                onReorder: _playlistSorting?.reorder,
              ),
    };
  }

  /// 没有滚动视图的空态：[leading]（「继续收听」）排在顶上、与列表首块同一处，
  /// 占位语在余下空间里居中。
  Widget _aboveEmptyState(
    BuildContext context,
    Widget? leading,
    Widget placeholder,
  ) {
    if (leading == null) return Center(child: placeholder);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.page,
            tokens.spacing.gap,
            tokens.spacing.page,
            0,
          ),
          child: leading,
        ),
        Expanded(child: Center(child: placeholder)),
      ],
    );
  }

  /// 「光盘」分区：从光盘添加的专辑 + 有盘面扫描图的 CD 专辑，与专辑分区同一套
  /// 卡片 / 样式；已配对设备上的光盘排在本机的后面。
  Widget _discSection(
    BuildContext context,
    MusicLibrarySnapshot snap,
    Widget? leading,
  ) {
    final List<MusicAlbumRow> discs = <MusicAlbumRow>[
      for (final MusicAlbumRow a in snap.albums)
        if (a.discUid != null || _discArt.containsKey(a.albumUid)) a,
    ];
    final Set<String> remote = <String>{
      for (final MusicDeviceLibrary d in _devices) ...d.discAlbumIds,
    };
    final List<MusicServerAlbumRef> deviceDiscs = <MusicServerAlbumRef>[
      for (final MusicServerAlbumRef a in snap.deviceAlbums)
        if (remote.contains(a.album.id)) a,
    ];
    if (discs.isEmpty && deviceDiscs.isEmpty) {
      return _aboveEmptyState(
        context,
        leading,
        FushiPlaceholderMessage(
          icon: FushiIcons.storage,
          message: t.music_section_discs,
          detail: t.music_discs_empty,
        ),
      );
    }
    return _AlbumGrid(
      key: const ValueKey<String>('music-library-discs'),
      snapshot: snap,
      albums: discs,
      serverAlbums: deviceDiscs,
      discArt: _discArt,
      onOpen: _openAlbum,
      style: _libraryStyle(context, MusicLibrarySection.discs),
      fixedColumns: _gridFixedColumns(context),
      onColumnsChanged: _gridColumnsWriter,
      leading: leading,
    );
  }

  Widget _groupTitle(BuildContext context, String text) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(
        top: tokens.spacing.section,
        bottom: tokens.spacing.gap,
      ),
      child: Text(text, style: context.fushiType.titleMedium),
    );
  }

  /// 歌单页签：先列已登录账号的歌单（每个声明 `library` 的插件一段），再列本地歌单。
  Widget _playlistsWithAccounts(
    BuildContext context,
    List<MusicPluginManifest> accounts,
    List<MusicPlaylistRow> local,
    Map<String, int> localCounts, {
    Widget? leading,
  }) {
    final List<Widget> blocks = <Widget>[
      ?leading,
      for (final MusicPluginManifest m in accounts)
        MusicPluginLibrarySection(
          key: ValueKey<String>('music-plugin-library-${m.id}'),
          manifest: m,
        ),
      _groupTitle(context, t.music_playlists_local),
      if (local.isEmpty) ...<Widget>[
        Text(t.music_playlists_empty, style: context.fushiType.bodySmall),
        const Align(
          alignment: AlignmentDirectional.centerStart,
          child: _LocalPlaylistActions(),
        ),
      ] else
        _PlaylistList(
          playlists: local,
          counts: localCounts,
          shrinkWrap: true,
          style: _libraryStyle(context, MusicLibrarySection.playlists),
          onReorder: _playlistSorting?.reorder,
        ),
    ];
    return FushiEntranceScope(
      child: ListView.builder(
        key: const ValueKey<String>('music-library-playlists-accounts'),
        padding: musicBrowsePagePadding(context),
        itemCount: blocks.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int i) => blocks[i],
        ),
      ),
    );
  }
}

/// 曲库各分区记样式的视图种类与原有画法（[MusicViewStyleStore]）；推荐 / 作品没有。
(MusicViewKind, MusicViewStyle)? _libraryViewKind(
  MusicLibrarySection s,
) => switch (s) {
  // 光盘分区是专辑的子集，与专辑分区共用同一份样式记忆。
  MusicLibrarySection.home ||
  MusicLibrarySection.albums ||
  MusicLibrarySection.discs => (MusicViewKind.albums, MusicViewStyle.blocks),
  MusicLibrarySection.artists => (MusicViewKind.artists, MusicViewStyle.list),
  MusicLibrarySection.songs => (MusicViewKind.tracks, MusicViewStyle.list),
  MusicLibrarySection.playlists => (
    MusicViewKind.playlists,
    MusicViewStyle.list,
  ),
  MusicLibrarySection.recommend ||
  MusicLibrarySection.works ||
  MusicLibrarySection.sources ||
  MusicLibrarySection.plugins => null,
};

/// [s] 分区在本页生效的样式（推荐 / 作品不用，给列表）。
MusicViewStyle _libraryStyle(BuildContext context, MusicLibrarySection s) {
  final (MusicViewKind, MusicViewStyle)? view = _libraryViewKind(s);
  return view == null
      ? MusicViewStyle.list
      : musicViewStyleOf(context, view.$1, view.$2);
}

class _AlbumGrid extends StatelessWidget {
  const _AlbumGrid({
    required this.snapshot,
    required this.albums,
    required this.onOpen,
    required this.style,
    this.discArt = const <String, String>{},
    this.serverAlbums = const <MusicServerAlbumRef>[],
    this.fixedColumns,
    this.onColumnsChanged,
    this.leading,
    super.key,
  });

  final MusicLibrarySnapshot snapshot;

  /// 网格最前随内容一起滚的一块（曲库的「继续收听」，[MusicStyledCollection.leading]）。
  final Widget? leading;

  /// 曲库「每行数量」（`library_grid_columns` 的 music 格；null = 自动）。
  final int? fixedColumns;

  /// 写回「每行数量」（Apple 外壳的捏合 / ⌘± / 滑杆）。
  final ValueChanged<int?>? onColumnsChanged;

  /// 本地专辑（[snapshot] 用来取各专辑的曲目）。
  final List<MusicAlbumRow> albums;

  /// 打开专辑；第二个参数是被点卡片的全局矩形（CD 详情从这里放大）。
  final void Function(MusicAlbumRow album, Rect? origin) onOpen;

  /// 有盘面扫描图的专辑（专辑 uid → 图路径）。
  final Map<String, String> discArt;

  /// 色块（封面网格布局下是原有的唱片网格卡）/ 单列行。
  final MusicViewStyle style;

  /// 已配对设备与混排服务器的专辑：排在本地专辑之后，卡片带设备图标 / 云朵、点开走服务器专辑页。
  final List<MusicServerAlbumRef> serverAlbums;

  /// 第 [i] 格：本地专辑在前、服务器专辑在后；[block] 非 null = 封面色块卡，
  /// [row] = 单列行，都没给 = 原有的唱片网格卡。
  Widget _cell(int i, {FushiCoverBlockSize? block, bool row = false}) {
    if (i >= albums.length) {
      final MusicServerAlbumRef ref = serverAlbums[i - albums.length];
      final Key key = ValueKey<String>(
        'music-server-album-${ref.browser.serverId}-${ref.album.id}',
      );
      if (row) {
        return MusicServerAlbumListRow(
          key: key,
          browser: ref.browser,
          album: ref.album,
          device: ref.device,
        );
      }
      if (block != null) {
        return MusicServerAlbumBlockCard(
          key: key,
          browser: ref.browser,
          album: ref.album,
          device: ref.device,
          // 服务器专辑没有盘面图来源；设备专辑的 id 就是专辑 uid。
          discArtPath: ref.device == null ? null : discArt[ref.album.id],
          size: block,
        );
      }
      return MusicServerAlbumCard(
        key: key,
        browser: ref.browser,
        album: ref.album,
        device: ref.device,
      );
    }
    final MusicAlbumRow album = albums[i];
    return _AlbumCard(
      key: ValueKey<String>('music-album-${album.albumUid}'),
      album: album,
      tracks: snapshot.tracksOfAlbum(album.albumUid),
      embeddedCoverPath: snapshot.embeddedCoverPathOf(album),
      disc: snapshot.discOf(album),
      discArtPath: discArt[album.albumUid],
      onTap: (Rect? origin) => onOpen(album, origin),
      block: block,
      row: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final EdgeInsets padding = withBottomSafeInset(
      context,
      EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.section,
      ),
    );
    // 专辑一律是方形「唱片」材质（用户 2026-10-26 拍板）；封面网格布局下行高按
    // 新卡算（[musicAlbumGridDelegate]：方形封面 + ShelfCardMeta 文字块），色块布局
    // （拼贴 / 规整色块）按目标块宽自动定列。
    return MusicStyledCollection(
      style: style,
      itemCount: albums.length + serverAlbums.length,
      padding: padding,
      leading: leading,
      gridMaterial: ShelfCoverMaterial.glossyAlbum,
      gridDelegate: musicAlbumGridDelegateFor(fixedColumns: fixedColumns),
      gridColumnsOf: (BuildContext context, double width) =>
          fixedColumns ?? musicAlbumGridColumns(context, width),
      onGridColumnsChanged: onColumnsChanged,
      gridCardBuilder: (BuildContext context, int i) => _cell(i),
      blockBuilder: (BuildContext context, int i, FushiCoverBlockSize size) =>
          _cell(i, block: size),
      rowBuilder: (BuildContext context, int i) => _cell(i, row: true),
    );
  }
}

class _AlbumCard extends ConsumerWidget {
  const _AlbumCard({
    super.key,
    required this.album,
    required this.tracks,
    required this.embeddedCoverPath,
    required this.onTap,
    this.disc,
    this.discArtPath,
    this.block,
    this.row = false,
  });

  /// 非 null = 封面色块卡（库页布局为拼贴 / 规整色块）。
  final FushiCoverBlockSize? block;

  /// 单列行（列表样式）：封面、专辑名、艺人 · 年份 · 曲目数。
  final bool row;

  final MusicAlbumRow album;
  final List<MusicTrackRow> tracks;
  final String? embeddedCoverPath;

  /// 点按；参数是卡片的全局矩形（CD 详情从这里放大，取不到为 null）。
  final ValueChanged<Rect?> onTap;

  /// 光盘来源：盘是一张带 `DVD` / `BD` 角标的专辑，右键 / 长按菜单里另有「章节导入为
  /// 曲目」（§9.2）；普通专辑的菜单只有「从音乐库移除」（拍板台 mmXVwo0Ibv）。
  final MusicDiscSourceRow? disc;

  /// 专辑目录里的盘面扫描图（设计稿 M3）：给了就是「封面 + 唱片」色块，chip 写
  /// 「CD」；没有就不画唱片（不造假唱片）。
  final String? discArtPath;

  /// 右键 / 长按菜单（[showMusicAlbumMenu]）：光盘专辑的盘动作，普通专辑整张移出音乐库。
  void _showAlbumMenu(BuildContext context, WidgetRef ref, Offset position) {
    final AppModel app = ref.read(appProvider);
    if (!app.isDatabaseReady) return;
    unawaited(
      showMusicAlbumMenu(
        context: context,
        app: app,
        globalPosition: position,
        album: album,
        disc: disc,
        tracks: tracks,
      ),
    );
  }

  /// 卡片中心处唤出菜单（长按用）。
  void _showAlbumMenuAtCenter(BuildContext context, WidgetRef ref) {
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox) return;
    _showAlbumMenu(
      context,
      ref,
      box.localToGlobal(box.size.center(Offset.zero)),
    );
  }

  /// [context] 所在卡片的全局矩形。
  static Rect? _originOf(BuildContext context) {
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 色块卡：有盘面图时是「封面 + 唱片」摆法（右下角 chip「CD」）；否则是普通方形
  /// 专辑块（副行歌手 · 年份，音频规格进 chip）。没有封面来源时不放 [MusicCover]，
  /// 色块按标题生成封面（设计稿 M2）。
  Widget _block(FushiCoverBlockSize size, String badge, Widget? discBadge) {
    final bool hasCover = musicHasCoverSource(
      rootRegistry.tryResolveNullable(album.coverPath),
      embeddedCoverPath,
    );
    final String? discArt = discArtPath;
    return MusicCoverTintSource(
      coverPath: rootRegistry.tryResolveNullable(album.coverPath),
      embeddedFromPath: embeddedCoverPath,
      builder: (BuildContext context, ImageProvider? tint) => FushiCoverBlock(
        size: size,
        art: FushiCoverBlockArt.square,
        metaKey: ValueKey<String>('music-album-meta-${album.albumUid}'),
        title: album.title,
        covers: <Widget>[
          if (hasCover)
            MusicCover(
              coverPath: rootRegistry.tryResolveNullable(album.coverPath),
              embeddedFromPath: embeddedCoverPath,
              borderRadius: BorderRadius.zero,
              title: album.title,
            ),
        ],
        tintImage: tint,
        disc: discArt == null
            ? null
            : musicDiscArtImage(
                discArt,
                coverPath: rootRegistry.tryResolveNullable(album.coverPath),
                embeddedFromPath: embeddedCoverPath,
              ),
        // 与书架 / 漫画 / 视频同一套文字区：副行「歌手 · 年份」，音频规格进
        // chip（有盘面图时 chip 是「CD」、规格不再重复），光盘规格徽标排在文字区
        // 底部。
        subtitle: <String>[
          album.albumArtistCredit ?? t.music_artist_unknown,
          ?_releaseYear(album.releaseDate),
          if (disc != null && tracks.isEmpty) t.music_disc_not_imported,
        ].join(' · '),
        chip: discArt != null ? 'CD' : (badge.isEmpty ? null : badge),
        trailing: discBadge,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final MusicDiscSourceRow? disc = this.disc;
    final MusicTrackRow? first = tracks.isEmpty ? null : tracks.first;
    final String badge = first == null
        ? ''
        : musicFormatBadge(
            codec: first.codec,
            isLossless: first.isLossless,
            sampleRate: first.sampleRate,
            bitDepth: first.bitDepth,
            bitrateKbps: first.bitrate,
          );
    final String subtitle = <String>[
      album.albumArtistCredit ?? t.music_artist_unknown,
      if (badge.isNotEmpty) badge,
      if (disc != null && tracks.isEmpty) t.music_disc_not_imported,
    ].join(' · ');
    final Widget? discBadge = disc == null
        ? null
        : IgnorePointer(child: MusicDiscBadge(disc: disc));
    if (row) {
      final Widget line = Builder(
        builder: (BuildContext context) => MusicCollectionRow(
          title: album.title,
          subtitle: <String>[
            album.albumArtistCredit ?? t.music_artist_unknown,
            ?_releaseYear(album.releaseDate),
            t.music_tracks_count(count: tracks.length),
            if (badge.isNotEmpty) badge,
            if (disc != null && tracks.isEmpty) t.music_disc_not_imported,
          ].join(' · '),
          coverPath: rootRegistry.tryResolveNullable(album.coverPath),
          embeddedFromPath: embeddedCoverPath,
          badges: <Widget>[?discBadge],
          onTap: () => onTap(_originOf(context)),
          onLongPress: () => _showAlbumMenuAtCenter(context, ref),
        ),
      );
      return ContextMenuTrigger(
        onInvoke: (Offset position) => _showAlbumMenu(context, ref, position),
        child: line,
      );
    }
    // 方形「唱片」材质卡（材质由网格外的 Scope 给）：封面上不压角标（用户
    // 2026-10-25），光盘规格徽标（CD / DVD / BD）进副行尾部，与视频库原盘卡同位。
    final FushiCoverBlockSize? block = this.block;
    final Widget card = FushiHoverLift(
      scale: kMusicHoverLiftScale,
      builder: (BuildContext context, bool _) => shelfCoverCard(
        onTap: () => onTap(_originOf(context)),
        onLongPress: () => _showAlbumMenuAtCenter(context, ref),
        child: block != null
            ? _block(block, badge, discBadge)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  AspectRatio(
                    aspectRatio: kShelfAlbumAspectRatio,
                    child: ShelfCoverFrame(
                      child: MusicCover(
                        coverPath: rootRegistry.tryResolveNullable(
                          album.coverPath,
                        ),
                        embeddedFromPath: embeddedCoverPath,
                        title: album.title,
                      ),
                    ),
                  ),
                  ShelfCardMeta(
                    key: ValueKey<String>('music-album-meta-${album.albumUid}'),
                    title: album.title,
                    subtitle: subtitle,
                    trailing: discBadge,
                  ),
                ],
              ),
      ),
    );
    // 右键菜单由绑定表决定唤出键（默认右键），右键被别的动作占用时自动让位。
    return ContextMenuTrigger(
      onInvoke: (Offset position) => _showAlbumMenu(context, ref, position),
      child: card,
    );
  }
}

/// 发行日期（`YYYY` / `YYYY-MM` / `YYYY-MM-DD`）里的年份；没有或不是年份开头为
/// null。
String? _releaseYear(String? releaseDate) =>
    releaseDate == null ? null : RegExp(r'^\d{4}').stringMatch(releaseDate);

class _ArtistList extends StatelessWidget {
  const _ArtistList({
    required this.snapshot,
    required this.artists,
    required this.onOpen,
    required this.style,
    this.leading,
  });

  /// 列表最前随内容一起滚的一块（曲库的「继续收听」）。
  final Widget? leading;

  /// 取各艺人的专辑（专辑艺人署名与艺人名相同的专辑）：数专辑、拿首张封面当头像。
  final MusicLibrarySnapshot snapshot;
  final List<MusicArtistRow> artists;
  final ValueChanged<MusicArtistRow> onOpen;

  /// 色块 / 单列行（墨水屏恒为原有的分组列表）。
  final MusicViewStyle style;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? leading = this.leading;
    final EdgeInsets padding = withBottomSafeInset(
      context,
      EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.section,
      ),
    );
    ValueKey<String> keyOf(MusicArtistRow a) =>
        ValueKey<String>('music-artist-${a.artistUid}');
    if (musicViewStyleSwitchable(context)) {
      final Map<String, List<MusicAlbumRow>> albumsByArtist =
          <String, List<MusicAlbumRow>>{};
      for (final MusicAlbumRow album in snapshot.albums) {
        final String? credit = album.albumArtistCredit;
        if (credit == null) continue;
        (albumsByArtist[credit] ??= <MusicAlbumRow>[]).add(album);
      }
      // 专辑数把已配对设备上的也算进去；设备名跟在后面（图标的文字版）。
      String? countOf(MusicArtistRow a) {
        final MusicArtistDevices? remote = snapshot.artistDevices[a.artistUid];
        final int n =
            (albumsByArtist[a.name]?.length ?? 0) + (remote?.albumCount ?? 0);
        final String text = <String>[
          if (n > 0) t.music_server_album_count(count: n),
          ...?remote?.devices.map(musicDeviceLabel),
        ].join(' · ');
        return text.isEmpty ? null : text;
      }

      // 只在设备上有、且那些设备都离线的艺人整条减淡。
      bool reachable(MusicArtistRow a) => _artistReachable(snapshot, a);

      // 艺人没有自己的图：头像取 TA 第一张专辑的封面（没有则人像占位）。
      MusicAlbumRow? coverAlbumOf(MusicArtistRow a) =>
          albumsByArtist[a.name]?.first;
      return MusicStyledCollection(
        style: style,
        itemCount: artists.length,
        padding: padding,
        leading: leading,
        blockBuilder: (BuildContext context, int i, FushiCoverBlockSize size) {
          final MusicArtistRow a = artists[i];
          final MusicAlbumRow? cover = coverAlbumOf(a);
          final MusicArtistDevices? remote =
              snapshot.artistDevices[a.artistUid];
          return MusicDeviceDim(
            online: reachable(a),
            child: MusicCollectionBlock(
              key: keyOf(a),
              size: size,
              title: a.name,
              subtitle: countOf(a),
              coverPath:
                  rootRegistry.tryResolveNullable(cover?.coverPath) ??
                  (cover == null ? remote?.coverUrl : null),
              embeddedFromPath: cover == null
                  ? null
                  : snapshot.embeddedCoverPathOf(cover),
              leadingIcon: remote == null
                  ? null
                  : musicDeviceIcon(online: remote.anyOnline),
              circular: true,
              onTap: () => onOpen(a),
            ),
          );
        },
        rowBuilder: (BuildContext context, int i) {
          final MusicArtistRow a = artists[i];
          final MusicAlbumRow? cover = coverAlbumOf(a);
          final MusicArtistDevices? remote =
              snapshot.artistDevices[a.artistUid];
          return MusicDeviceDim(
            online: reachable(a),
            child: MusicCollectionRow(
              key: keyOf(a),
              title: a.name,
              subtitle: countOf(a),
              coverPath:
                  rootRegistry.tryResolveNullable(cover?.coverPath) ??
                  (cover == null ? remote?.coverUrl : null),
              embeddedFromPath: cover == null
                  ? null
                  : snapshot.embeddedCoverPathOf(cover),
              badges: <Widget>[
                if (remote != null)
                  MusicDeviceBadge(devices: remote.devices, size: 16),
              ],
              circular: true,
              onTap: () => onOpen(a),
            ),
          );
        },
      );
    }
    // 墨水屏：原有的分组列表。
    final int lead = leading == null ? 0 : 1;
    return FushiEntranceScope(
      child: ListView.builder(
        padding: padding,
        itemCount: artists.length + lead,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int row) {
          if (leading != null && row == 0) return leading;
          final int i = row - lead;
          final MusicArtistRow artist = artists[i];
          final MusicArtistDevices? remote =
              snapshot.artistDevices[artist.artistUid];
          return FushiPressScale(
            child: FushiGroupedListItem(
              key: keyOf(artist),
              index: i,
              count: artists.length,
              onTap: () => onOpen(artist),
              child: FushiListItem(
                leading: const FushiListLeadingIcon(FushiIcons.person),
                title: Text(artist.name),
                subtitle: remote == null
                    ? null
                    : Text(remote.devices.map(musicDeviceLabel).join(' · ')),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacing.gap,
                  children: <Widget>[
                    if (remote != null)
                      MusicDeviceBadge(devices: remote.devices, size: 16),
                    const FushiIcon(FushiIcons.chevronRight),
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// 这位艺人现在有没有放得了的曲目来源：本机曲库里有，或至少一台有 TA 的设备连得上。
bool _artistReachable(MusicLibrarySnapshot snapshot, MusicArtistRow a) =>
    !snapshot.deviceOnlyArtists.contains(a.artistUid) ||
    (snapshot.artistDevices[a.artistUid]?.anyOnline ?? true);

/// 按 uid 打开一个本地歌单（导入后用）；歌单已不在（被删）时不动。
Future<void> _openLocalPlaylistByUid(
  BuildContext context,
  FushiDatabase db,
  String uid,
) async {
  final MusicPlaylistRow? p = await db.getMusicPlaylist(uid);
  if (p == null || !context.mounted) return;
  openMusicLocalPlaylist(context, p);
}

/// 本地歌单的「新建」「导入歌单文件」；库没开着（关库窗口）时没有。
({VoidCallback create, VoidCallback importFile})? _localPlaylistCommands(
  BuildContext context,
  AppModel app,
) => app.isDatabaseReady
    ? (
        create: () => _createLocalPlaylist(context, app),
        importFile: () => _importLocalPlaylist(context, app),
      )
    : null;

/// 「新建歌单」：问名字建一个空的本地歌单（歌曲在曲目菜单「加入歌单」里加），建好
/// 提示。M3E 色块按钮与 Apple「新建歌单…」行同用这一份。
void _createLocalPlaylist(BuildContext context, AppModel app) {
  unawaited(() async {
    final MusicPlaylistTarget? created = await musicCreatePlaylist(
      context,
      MusicLocalPlaylistEditor(app.database),
    );
    if (created == null) return;
    FushiToast.show(
      msg: t.music_action_playlist_created(name: created.title),
      severity: ToastSeverity.success,
    );
  }());
}

/// 「导入歌单文件」：选一个 `.m3u` / `.m3u8`，条目对曲库后建成本地歌单并打开。M3E
/// 色块按钮与 Apple「导入歌单文件…」行同用这一份。
void _importLocalPlaylist(BuildContext context, AppModel app) {
  final FushiDatabase db = app.database;
  unawaited(() async {
    final String? uid = await musicImportPlaylistFile(
      context: context,
      appModel: app,
      db: db,
    );
    if (uid == null || !context.mounted) return;
    await _openLocalPlaylistByUid(context, db, uid);
  }());
}

/// 本地歌单的「新建歌单」「导入歌单文件」（`.m3u` / `.m3u8`，导入后直接打开）。
class _LocalPlaylistActions extends StatelessWidget {
  const _LocalPlaylistActions();

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Wrap(
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap,
      children: const <Widget>[
        _NewLocalPlaylistButton(),
        _ImportLocalPlaylistButton(),
      ],
    );
  }
}

/// 「导入歌单文件」：选一个 `.m3u` / `.m3u8`，条目对曲库后建成本地歌单并打开。
class _ImportLocalPlaylistButton extends ConsumerWidget {
  const _ImportLocalPlaylistButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) => FushiPressScale(
    child: FushiFilledButton.tonalIcon(
      key: const ValueKey<String>('music_import_local_playlist'),
      onPressed: () =>
          _localPlaylistCommands(context, ref.read(appProvider))?.importFile(),
      icon: const FushiIcon(FushiIcons.folderOpen),
      label: Text(t.music_action_import_playlist),
    ),
  );
}

class _PlaylistList extends StatelessWidget {
  const _PlaylistList({
    required this.playlists,
    required this.counts,
    required this.style,
    this.shrinkWrap = false,
    this.leading,
    this.onReorder,
  });

  final List<MusicPlaylistRow> playlists;

  /// 非 null = 手动排序：列表样式每行行尾有拖拽把手（「第 from 个挪到最终下标 to」）；
  /// 封面色块不能拖，要排序切回列表（与歌单里的曲目同一约定）。
  final FushiReorderCallback? onReorder;

  /// 列表最前随内容一起滚的一块（曲库的「继续收听」）；[shrinkWrap] 时不画。
  final Widget? leading;

  /// 各歌单条目数（歌单 uid → 条数）。
  final Map<String, int> counts;

  /// 色块 / 单列行（墨水屏恒为原有的分组列表）。
  final MusicViewStyle style;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? leading = shrinkWrap ? null : this.leading;
    final EdgeInsets padding = shrinkWrap
        ? EdgeInsets.zero
        : withBottomSafeInset(
            context,
            EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap,
              tokens.spacing.page,
              tokens.spacing.section,
            ),
          );
    ValueKey<String> keyOf(MusicPlaylistRow p) =>
        ValueKey<String>('music-playlist-${p.playlistUid}');
    String countOf(MusicPlaylistRow p) =>
        t.music_tracks_count(count: counts[p.playlistUid] ?? 0);
    // 最前是「新建歌单 / 导入歌单文件」，其后每项一个本地歌单（点开 = 本地歌单页）。
    const Widget actions = Align(
      alignment: AlignmentDirectional.centerStart,
      child: _LocalPlaylistActions(),
    );
    final bool styled = musicViewStyleSwitchable(context);
    // 一行歌单：墨水屏是原有的分组列表，其余是单列行。[handle] = 手动排序的拖拽把手。
    Widget rowOf(BuildContext context, int i, {bool handle = false}) {
      final MusicPlaylistRow p = playlists[i];
      final MusicItemMenu menu = localPlaylistMenu(context, p);
      final List<Widget> trailing = <Widget>[
        menu.button(),
        if (handle) const MusicPlaylistDragHandle(),
      ];
      void open() => openMusicLocalPlaylist(context, p);
      return menu.contextMenu(
        child: styled
            ? MusicCollectionRow(
                trailing: trailing,
                key: keyOf(p),
                title: p.name,
                subtitle: countOf(p),
                onTap: open,
              )
            : FushiPressScale(
                child: FushiGroupedListItem(
                  key: keyOf(p),
                  index: i,
                  count: playlists.length,
                  onTap: open,
                  child: FushiListItem(
                    leading: const FushiListLeadingIcon(FushiIcons.playlist),
                    title: Text(p.name),
                    subtitle: Text(countOf(p)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: trailing,
                    ),
                  ),
                ),
              ),
      );
    }

    final FushiReorderCallback? onReorder =
        musicCoverBlocksActive(context, style) ? null : this.onReorder;
    if (onReorder != null) {
      final List<Widget> children = <Widget>[
        ?leading,
        Padding(
          padding: EdgeInsets.only(bottom: tokens.spacing.gap),
          child: actions,
        ),
        FushiReorderableColumn(
          itemCount: playlists.length,
          useDragHandles: true,
          keyForIndex: (int i) => ValueKey<String>(
            'music-playlist-order-${playlists[i].playlistUid}',
          ),
          onReorder: onReorder,
          itemBuilder: (BuildContext context, int i) => FushiStaggeredEntrance(
            index: i + 1,
            child: rowOf(context, i, handle: true),
          ),
        ),
      ];
      return FushiEntranceScope(
        child: shrinkWrap
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              )
            : ListView(padding: padding, children: children),
      );
    }
    if (styled) {
      return MusicStyledCollection(
        style: style,
        itemCount: playlists.length,
        padding: padding,
        shrinkWrap: shrinkWrap,
        leading: leading,
        header: actions,
        headerGap: tokens.spacing.gap,
        blockBuilder: (BuildContext context, int i, FushiCoverBlockSize size) {
          final MusicPlaylistRow p = playlists[i];
          final MusicItemMenu menu = localPlaylistMenu(context, p);
          return menu.contextMenu(
            child: MusicCollectionBlock(
              trailing: menu.button(),
              key: keyOf(p),
              size: size,
              title: p.name,
              subtitle: countOf(p),
              leadingIcon: FushiIcons.playlist,
              onTap: () => openMusicLocalPlaylist(context, p),
            ),
          );
        },
        rowBuilder: rowOf,
      );
    }
    // 墨水屏：原有的分组列表。
    final int lead = leading == null ? 0 : 1;
    return FushiEntranceScope(
      child: ListView.builder(
        shrinkWrap: shrinkWrap,
        primary: shrinkWrap ? false : null,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        padding: padding,
        itemCount: playlists.length + 1 + lead,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int row) {
          if (leading != null && row == 0) return leading;
          final int i = row - lead;
          if (i == 0) {
            return Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: actions,
            );
          }
          return rowOf(context, i - 1);
        }),
      ),
    );
  }
}

/// 歌单页签的 Apple 版（Apple Music 资料库 › 歌单，iOS 27 / macOS 27）：一张分组
/// 列表。有已登录账号歌单时先列各插件一段（[MusicPluginLibrarySection]，段头是
/// Apple 段头 + 裸字形），再列「本地歌单」一段；只有本地时不画段头（与 Apple Music
/// 一样直接是列表）。本地段首行「新建歌单…」、次行「导入歌单文件…」——两行与歌单行
/// 同几何（行首与封面同尺寸的方块 + 强调色字），空段就只剩这两行，不另叠空态插画与
/// 大按钮。列表自己不留顶部内边距：页头底下那一档间距由大字页头统一给（与曲库其它
/// 分区同一处），段与段之间的分组间距由段头自带。
class _ApplePlaylists extends ConsumerWidget {
  const _ApplePlaylists({
    required this.accounts,
    required this.playlists,
    required this.counts,
    required this.style,
    this.leading,
    this.onReorder,
  });

  /// 列表最前随内容一起滚的一块（曲库的「继续收听」）。
  final Widget? leading;

  /// 非 null = 手动排序：列表行尾有拖拽把手（同 [_PlaylistList.onReorder]）。
  final FushiReorderCallback? onReorder;

  /// 声明 `library` 能力的插件（各列一段「我的歌单」）。
  final List<MusicPluginManifest> accounts;
  final List<MusicPlaylistRow> playlists;

  /// 各歌单条目数（歌单 uid → 条数）。
  final Map<String, int> counts;

  /// 列表 / 色块（曲库页头的视图切换）。
  final MusicViewStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool blocks = musicCoverBlocksActive(context, style);
    String countOf(MusicPlaylistRow p) =>
        t.music_tracks_count(count: counts[p.playlistUid] ?? 0);
    final List<Widget> head = <Widget>[
      ?leading,
      for (final MusicPluginManifest m in accounts)
        MusicPluginLibrarySection(
          key: ValueKey<String>('music-plugin-library-${m.id}'),
          manifest: m,
        ),
      if (accounts.isNotEmpty)
        AppleMusicListSectionHeader(title: t.music_playlists_local),
      AppleMusicListActionRow(
        key: const ValueKey<String>('music_new_local_playlist'),
        icon: FushiIcons.add,
        title: '${t.music_action_new_playlist}…',
        onTap: () =>
            _localPlaylistCommands(context, ref.read(appProvider))?.create(),
      ),
      AppleMusicListActionRow(
        key: const ValueKey<String>('music_import_local_playlist'),
        icon: FushiIcons.folderOpen,
        title: '${t.music_action_import_playlist}…',
        separator: playlists.isNotEmpty && !blocks,
        onTap: () => _localPlaylistCommands(
          context,
          ref.read(appProvider),
        )?.importFile(),
      ),
      if (blocks && playlists.isNotEmpty)
        Padding(
          padding: EdgeInsets.only(top: tokens.spacing.gap),
          child: FushiCoverBlocks(
            layout: shellContentLayoutOf(context),
            staggerEntrance: false,
            itemCount: playlists.length,
            itemBuilder:
                (BuildContext context, int i, FushiCoverBlockSize size) {
                  final MusicPlaylistRow p = playlists[i];
                  final MusicItemMenu menu = localPlaylistMenu(context, p);
                  return menu.contextMenu(
                    child: MusicCollectionBlock(
                      key: ValueKey<String>('music-playlist-${p.playlistUid}'),
                      size: size,
                      title: p.name,
                      subtitle: countOf(p),
                      leadingIcon: FushiIcons.playlist,
                      trailing: menu.button(),
                      onTap: () => openMusicLocalPlaylist(context, p),
                    ),
                  );
                },
          ),
        ),
    ];
    // 行尾是「⋯」（与右键同一份菜单：改名 / 导入文件夹 / 生成字幕 / 删除……），手动排序时
    // 再加拖拽把手。
    Widget rowOf(BuildContext context, int index, {bool handle = false}) {
      final MusicPlaylistRow p = playlists[index];
      final MusicItemMenu menu = localPlaylistMenu(context, p);
      return menu.contextMenu(
        child: AppleMusicEntityRow(
          key: ValueKey<String>('music-playlist-${p.playlistUid}'),
          title: p.name,
          subtitle: countOf(p),
          separator: index < playlists.length - 1,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              menu.button(),
              if (handle) const MusicPlaylistDragHandle(),
            ],
          ),
          onTap: () => openMusicLocalPlaylist(context, p),
        ),
      );
    }

    final FushiReorderCallback? onReorder = blocks ? null : this.onReorder;
    if (onReorder != null && playlists.isNotEmpty) {
      head.add(
        FushiReorderableColumn(
          itemCount: playlists.length,
          useDragHandles: true,
          keyForIndex: (int i) => ValueKey<String>(
            'music-playlist-order-${playlists[i].playlistUid}',
          ),
          onReorder: onReorder,
          itemBuilder: (BuildContext context, int i) =>
              rowOf(context, i, handle: true),
        ),
      );
    }
    final int rowCount = blocks || onReorder != null ? 0 : playlists.length;
    return FushiEntranceScope(
      child: ListView.builder(
        key: const ValueKey<String>('music-library-playlists-apple'),
        padding: appleMusicListPagePadding(context),
        itemCount: head.length + rowCount,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
          if (i < head.length) return head[i];
          return rowOf(context, i - head.length);
        }),
      ),
    );
  }
}

/// 「新建歌单」：问名字建一个空的本地歌单（歌曲在曲目菜单「加入歌单」里加）。
class _NewLocalPlaylistButton extends ConsumerWidget {
  const _NewLocalPlaylistButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) => FushiPressScale(
    child: FushiFilledButton.tonalIcon(
      key: const ValueKey<String>('music_new_local_playlist'),
      onPressed: () =>
          _localPlaylistCommands(context, ref.read(appProvider))?.create(),
      icon: const FushiIcon(FushiIcons.add),
      label: Text(t.music_action_new_playlist),
    ),
  );
}

/// 二级搜索页（宽窄屏同一套，曲库页右上角搜索按钮推入）：顶栏是带返回的搜索框（自动聚焦），正文是统一搜索的综合结果，段标题
/// 「全部」再推一层该类型的完整结果。查询词 / 来源过滤只活在本页，返回即丢，曲库页原样。
///
/// 键盘 / 手柄：回车立即提交（[FushiSearchBar.onSubmitted] 跳过防抖）；Esc 先清空，
/// 已空时不消费，交给全局「返回上一级」退出本页。
class _MusicLibrarySearchPage extends StatefulWidget {
  const _MusicLibrarySearchPage({
    required this.inputs,
    required this.localActions,
  });

  /// 曲库页持有的数据（快照 / 混排服务器专辑 / 搜索插件），变化时推过来。
  final ValueListenable<_MusicSearchInputs> inputs;

  /// 本地条目的卡片与跳转（本地专辑卡住在曲库页）。
  final MusicSearchLocalActions Function(MusicLibrarySnapshot snap)
  localActions;

  @override
  State<_MusicLibrarySearchPage> createState() =>
      _MusicLibrarySearchPageState();
}

class _MusicLibrarySearchPageState extends State<_MusicLibrarySearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'music-search-page');
  String _query = '';

  /// 同曲库页：`null` = 全部来源，[kMusicSearchLocalSource] = 只看本地，其余为插件 id。
  String? _sourceFilter;

  /// 综合结果与各页签共用的服务器搜索（一次搜索含全部类型，切页签不重发）。并进曲库的设备只取
  /// 它的歌单：曲目 / 专辑 / 艺人已经在曲库结果里，再列一遍就重复了。
  late final MusicServerSearchCache _serverSearch = MusicServerSearchCache(
    playlistsOnly: _mergedDevice,
  );

  bool _mergedDevice(String serverId) => widget.inputs.value.devices.any(
    (MusicDeviceLibrary d) => d.device.hostKey == serverId,
  );

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  /// 「全部」：推入该类型的完整结果（本地在前、各插件分页接在后面）。
  void _openType(MusicPluginSearchType type) {
    final String query = _query;
    final String? filter = _sourceFilter;
    unawaited(
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) =>
              ValueListenableBuilder<_MusicSearchInputs>(
                valueListenable: widget.inputs,
                builder:
                    (
                      BuildContext context,
                      _MusicSearchInputs inputs,
                      Widget? _,
                    ) {
                      final String? effective = _musicEffectiveSourceFilter(
                        filter,
                        inputs.searchPlugins,
                        _musicChipServers(inputs),
                      );
                      return musicBrowseScaffold(
                        context,
                        title: musicLibrarySectionLabel(switch (type) {
                          MusicPluginSearchType.song =>
                            MusicLibrarySection.songs,
                          MusicPluginSearchType.album =>
                            MusicLibrarySection.albums,
                          MusicPluginSearchType.artist =>
                            MusicLibrarySection.artists,
                          MusicPluginSearchType.playlist =>
                            MusicLibrarySection.playlists,
                        }),
                        body: (BuildContext context) => MusicSearchResultsView(
                          key: ValueKey<String>(
                            'music-search-page-${type.wire}',
                          ),
                          type: type,
                          query: query,
                          sources: _musicFilteredSources(
                            effective,
                            inputs.searchPlugins,
                            type,
                          ),
                          servers: _musicFilteredServers(
                            effective,
                            <MusicServerBrowser>[
                              for (final MusicServerBrowser b
                                  in inputs.searchServers)
                                if (!_mergedDevice(b.serverId)) b,
                            ],
                          ),
                          serverSearch: _serverSearch,
                          local: _musicLocalMatches(inputs, query, effective),
                          localActions: widget.localActions(inputs.snapshot),
                        ),
                      );
                    },
              ),
        ),
      ),
    );
  }

  /// 搜索行 + 来源过滤。[masthead]：页头大字形态下作页名下一行（返回键在页头，
  /// 不再带页边与返回键）；否则是整条悬浮页头。
  Widget _header(
    BuildContext context,
    List<MusicPluginManifest> plugins,
    List<MusicServerBrowser> servers, {
    required bool masthead,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool searching = _query.trim().isNotEmpty;
    return Padding(
      padding: masthead
          ? EdgeInsets.zero
          : EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap,
              tokens.spacing.page,
              tokens.spacing.gap,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiSearchBar(
            fieldKey: const ValueKey<String>('music-search-page-field'),
            clearButtonKey: const ValueKey<String>('music-search-page-clear'),
            focusId: const FushiFocusId('music-search-page-field'),
            controller: _controller,
            focusNode: _focusNode,
            hintText: t.music_library_search_hint,
            autofocus: true,
            onBack: masthead
                ? null
                : () => unawaited(Navigator.of(context).maybePop()),
            onQueryChanged: (String q) => setState(() => _query = q),
            onSubmitted: (String q) => setState(() => _query = q),
            onClear: () => setState(() => _query = ''),
          ),
          // 来源过滤：同曲库页，只在有搜索词且有在线源时出现。
          if (searching && (plugins.isNotEmpty || servers.isNotEmpty))
            Padding(
              padding: EdgeInsets.only(top: tokens.spacing.gap),
              child: MusicSearchSourceChips(
                key: const ValueKey<String>('music-search-page-sources'),
                sources: plugins,
                servers: servers,
                selected: _musicEffectiveSourceFilter(
                  _sourceFilter,
                  plugins,
                  servers,
                ),
                onSelected: (String? v) => setState(() => _sourceFilter = v),
              ),
            ),
        ],
      ),
    );
  }

  /// 曲库歌词命中（Rust 语料索引的音乐文档），只留仍在曲库里的曲目（语料对账是异步的，
  /// 刚删的曲目可能还在索引里）。
  Future<List<CorpusHit>> _searchLyrics(
    String query,
    MusicLibrarySnapshot snapshot,
  ) async {
    final List<CorpusHit> hits = await LibraryCorpusService.instance.searchText(
      query,
      kind: CorpusSourceKind.music,
    );
    return musicLyricHitsInLibrary(hits, snapshot.tracks);
  }

  Future<void> _openLyricHit(CorpusHit hit) async {
    await playMusicOriginClip(
      app: ProviderScope.containerOf(context, listen: false).read(appProvider),
      trackUid: hit.key,
      positionMs: hit.pos,
    );
  }

  Widget _body(BuildContext context, _MusicSearchInputs inputs) {
    final String query = _query;
    if (query.trim().isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.search,
            message: t.music_library_search_hint,
          ),
        ),
      );
    }
    final String? effective = _musicEffectiveSourceFilter(
      _sourceFilter,
      inputs.searchPlugins,
      _musicChipServers(inputs),
    );
    final bool includesLocal = _musicSearchIncludesLocal(effective);
    return MusicSearchOverview(
      key: const ValueKey<String>('music-search-page-overview'),
      query: query,
      searchLyrics: includesLocal
          ? (String q) => _searchLyrics(q, inputs.snapshot)
          : null,
      onLyricHit: _openLyricHit,
      sources: _musicFilteredSources(effective, inputs.searchPlugins),
      servers: _musicFilteredServers(effective, inputs.searchServers),
      serverSearch: _serverSearch,
      local: _musicLocalMatches(inputs, query, effective),
      localActions: widget.localActions(inputs.snapshot),
      onSeeAll: _openType,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<_MusicSearchInputs>(
      valueListenable: widget.inputs,
      builder: (BuildContext context, _MusicSearchInputs inputs, Widget? _) {
        return MusicFloatingBarHost(
          child: FushiPageScaffold(
            masthead: true,
            title: t.music_library_search_hint,
            // 重设计外壳：页头大字（页名 + 返回键），搜索行在页名下一行；墨水屏
            // 照旧整条搜索页头。
            mastheadBottom: _header(
              context,
              inputs.searchPlugins,
              _musicChipServers(inputs),
              masthead: true,
            ),
            header: _header(
              context,
              inputs.searchPlugins,
              _musicChipServers(inputs),
              masthead: false,
            ),
            body: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              // 同上：新旧两态各用自己的主滚动控制器。
              child: KeyedSubtree(
                key: ValueKey<bool>(_query.trim().isEmpty),
                child: SectionPrimaryScrollScope(child: _body(context, inputs)),
              ),
            ),
          ),
        );
      },
    );
  }
}
