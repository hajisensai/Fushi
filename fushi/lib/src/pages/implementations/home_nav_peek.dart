import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_render_service.dart'
    show isLocalMangaVolume;
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_entry.dart';
import 'package:fushi/src/media/download_tasks/download_task_browser.dart'
    show downloadTaskStatusLabel, selectDownloadTasks;
import 'package:fushi/src/media/download_tasks/download_task_entry.dart'
    show DownloadTaskEntry, DownloadTaskStatus;
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/collections/book_continue.dart';
import 'package:fushi/src/media/collections/book_read_progress.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart'
    show filterShelfEntriesByMangaSplit;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/media_server/media_server_library.dart'
    show localMediaServerItemKeyOfVideo;
import 'package:fushi/src/media/media_cover_source.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart';
import 'package:fushi/src/media/video/video_library_overview.dart'
    show formatVideoPosition;
import 'package:fushi/src/mining/gal_hook_session_controller.dart'
    show GalHookSessionController;
import 'package:fushi/src/mining/galgame_home_selection.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_library_query.dart'
    show GalgameLibraryView;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/audiobook/audiobook_transcribe_tasks_section.dart'
    show AudiobookTranscribeTasksSection;
import 'package:fushi/src/media/discovery/discovery_download_tasks_section.dart'
    show DiscoveryDownloadTasksSection;
import 'package:fushi/src/media/download_tasks/download_task_share.dart';
import 'package:fushi/src/media/download_tasks/manga_download_tasks_section.dart'
    show MangaDownloadTaskSources, mangaDownloadTaskSnapshot;
import 'package:fushi/src/pages/implementations/download_task_sources.dart'
    show DownloadTaskSource, collectDownloadTaskSnapshot;
import 'package:fushi/src/pages/implementations/interconnect_download_tasks_section.dart'
    show interconnectDownloadTaskEntries;
import 'package:fushi/src/sync/interconnect_download_manager.dart'
    show interconnectDownloadManagerProvider;
import 'package:fushi/src/pages/implementations/fushi_web_browser_page.dart'
    show fushiWebBrowserRoute, openFushiWebBrowser;
import 'package:fushi/src/pages/implementations/music/music_cover.dart'
    show MusicEmbeddedCoverCache, musicCoverImageProvider;
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show musicNowPlayingByline, openMusicPlayerIfPreferred;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_recent_destinations.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/web_browser/data/web_browser_store.dart';
import 'package:fushi/src/web_browser/data/web_browser_store_provider.dart';
import 'package:fushi/src/web_browser/web_browser_prefs.dart'
    show webBrowserRestoreTabs;
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show openLocalVideoBook, openRemoteVideoStream;
import 'package:fushi/src/media/video/video_continue_watching.dart';
import 'package:fushi/src/sync/remote_cover_image.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteVideoClient, RemoteVideoSource;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsReviewCell;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_engine/media/collections/collection_cover.dart'
    show loadCollectionOwnCoverCandidates;
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi/src/utils/cover_image.dart'
    show kLocalCoverDecodePixelWidth, resizedFileImage;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        MediaCollectionRow,
        MediaKind,
        MusicAlbumRow,
        MusicTrackRow,
        EpubBookRow,
        VideoBookRow,
        VideoMetadataImageRow,
        VideoMetadataWorkRow,
        VideoDownloadJobRow,
        VideoFileSpecRow,
        kActivityMediaVideo,
        rootRegistry;
import 'package:fushi_engine/srs/srs_db_store.dart' show SrsDeckSummary;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show Dictionary, DictionarySearchResult, JapaneseLanguage;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/pages/implementations/home_continue_compose.dart';
import 'package:fushi/src/pages/implementations/dashboard_continue_logic.dart'
    show DashboardVideoProgress, dashboardVideoContinueProgress;
import 'package:fushi/src/pages/implementations/home_dashboard_derived.dart'
    show HomeDashboardVideoIndex;
import 'package:fushi/src/sync/interconnect_sync_backend.dart'
    show InterconnectSyncBackend;
import 'package:fushi/src/utils/misc/dashboard_remote_continue_feed.dart'
    show RemoteContinueFeed;
import 'package:fushi/src/utils/misc/dashboard_remote_merge.dart'
    show RemoteContinueCandidate;
import 'package:fushi/src/utils/misc/dashboard_server_continue.dart'
    show ServerContinueCandidate;
import 'package:fushi/src/utils/misc/dashboard_server_continue_feed.dart'
    show ServerContinueFeed;
import 'package:fushi/src/utils/misc/dashboard_server_continue_gates.dart'
    show serverContinueGates;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart'
    show collectionMemberVolumeNumber;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show shelfReadFraction;
import 'package:fushi_engine/media/video/m3u8_playlist.dart'
    show playlistEpisodeCount;
import 'package:fushi_engine/stats/stat_facts.dart' show StatRecency;
import 'package:material_ui/material_ui.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi_engine/media/video/organize/video_library_listing.dart'
    show videoFileSpecsByLocalPath;

/// 速览卡最多列几个「最近」条目。
const int _kPeekRecentCount = 4;

/// 列表式速览（查词 / 网页 / 设置）最多列几行：一行只有一行字高，比封面排得多。
const int _kPeekListCount = 5;

/// 首页侧栏每个 [HomeTab] 的 M3E 专属形状（[AdaptiveNavItem.railShape]）：选中时
/// 图标背后由圆形变过来。各模块一个固定形状，看形状就知道在哪。
RoundedPolygon homeNavRailShapeFor(HomeTab tab) => switch (tab) {
  HomeTab.home => MaterialShapes.cookie4Sided,
  HomeTab.books => MaterialShapes.cookie9Sided,
  HomeTab.manga => MaterialShapes.clover4Leaf,
  HomeTab.video => MaterialShapes.softBurst,
  HomeTab.music => MaterialShapes.puffyDiamond,
  HomeTab.browse => MaterialShapes.sunny,
  HomeTab.dictionaries => MaterialShapes.gem,
  HomeTab.srs => MaterialShapes.pentagon,
  HomeTab.games => MaterialShapes.cookie7Sided,
  HomeTab.web => MaterialShapes.flower,
  HomeTab.settings => MaterialShapes.cookie12Sided,
};

/// 首页侧栏悬停速览卡的数据源（[AdaptiveNavItem.peek]）：书 / 漫画 / 视频 /
/// 游戏四个库页给「继续」+「最近」；复习给「继续」= 第一个还有待复习卡的顶层
/// 牌组（与首页复习条「开始复习」同一个 [SrsDeckListData.firstRootWithWork]）、
/// 「最近」= 其余顶层牌组；浏览给下载任务：「继续」= 最近更新的进行中任务（带
/// 进度），「最近」= 其余最近更新的任务（2026-10-25 用户「侧边栏预览给复习和
/// 浏览加一下」）。2026-10-26 用户「所有的都支持一下」补齐其余目的地：首页 =
/// 与 dashboard「继续」区同一份 [composeHomeContinue] 编排（含互联远端、服务器条目，
/// BUG-5331）；音乐 = 正在播放 + 最近播放（按专辑折叠）；查词 = 查词历史（没有
/// 历史时列已装词典）；网页 = 上次的标签页 + 浏览历史；设置 = 最近打开的分类
/// （还没打开过时列前几个分类）。
///
/// 口径对齐各自打开的库页：书 / 漫画的继续项与书架顶部「继续阅读」、首页「继续」
/// 区同一份 [selectMediaItemContinueCandidates]（合集 Next-Up、散书只收在读）；视频按最后播放时刻；
/// 游戏按最后游玩时刻、没有完成度。打开方式也与首页同：书 / 漫画进阅读器、
/// 视频进播放页、游戏切到游戏库（首页同样不直接启动游戏）。
AdaptiveNavPeek homeNavPeekFor(
  HomeTab tab, {
  required WidgetRef ref,
  required AppModel appModel,
  required BuildContext Function() contextOf,
  required VideoBookRepository Function() videoRepo,
  required ValueChanged<HomeTab> goToTab,
  required VoidCallback openDownloads,
}) {
  switch (tab) {
    case HomeTab.home:
      return AdaptiveNavPeek(
        load: () => _loadHome(
          ref: ref,
          appModel: appModel,
          contextOf: contextOf,
          videoRepo: videoRepo(),
          goToTab: goToTab,
        ),
      );
    case HomeTab.books:
    case HomeTab.manga:
      return AdaptiveNavPeek(
        coverMaterial: ShelfCoverMaterial.glossyBook,
        load: () async => (await _loadBooks(
          ref: ref,
          appModel: appModel,
          manga: tab == HomeTab.manga,
          contextOf: contextOf,
        )).toData(),
      );
    case HomeTab.video:
      return AdaptiveNavPeek(
        coverMaterial: ShelfCoverMaterial.glossyPoster,
        load: () async => (await _loadVideos(
          appModel: appModel,
          repo: videoRepo(),
          share: ref.read(videoContinueShareProvider),
          contextOf: contextOf,
          openVideoTab: () => goToTab(HomeTab.video),
        )).toData(),
      );
    case HomeTab.games:
      return AdaptiveNavPeek(
        coverMaterial: ShelfCoverMaterial.gameCase,
        load: () async => (await _loadGames(
          appModel: appModel,
          open: () => goToTab(HomeTab.games),
        )).toData(),
      );
    case HomeTab.music:
      return AdaptiveNavPeek(
        load: () => _loadMusic(
          appModel: appModel,
          openMusic: () => goToTab(HomeTab.music),
          onPlayed: () {
            final BuildContext context = contextOf();
            if (context.mounted) openMusicPlayerIfPreferred(context);
          },
        ),
      );
    case HomeTab.dictionaries:
      return AdaptiveNavPeek(
        load: () => _loadDictionary(
          appModel: appModel,
          openDictionary: () => goToTab(HomeTab.dictionaries),
        ),
      );
    case HomeTab.web:
      return AdaptiveNavPeek(
        load: () =>
            _loadWeb(ref: ref, appModel: appModel, contextOf: contextOf),
      );
    case HomeTab.settings:
      return AdaptiveNavPeek(
        load: () => _loadSettings(
          ref: ref,
          appModel: appModel,
          contextOf: contextOf,
          openSettings: () => goToTab(HomeTab.settings),
        ),
      );
    case HomeTab.srs:
      return AdaptiveNavPeek(
        load: () => _loadSrsDecks(
          ref: ref,
          contextOf: contextOf,
          openDecks: () => goToTab(HomeTab.srs),
        ),
      );
    case HomeTab.browse:
      return AdaptiveNavPeek(
        load: () => _loadDownloads(
          ref: ref,
          appModel: appModel,
          openDownloads: openDownloads,
        ),
      );
  }
}

/// 速览卡封面的 NSFW 判定（拍板台 w04vrhUAaX）：「模糊 NSFW 封面」关着恒 false，
/// 否则按加载这一刻的快照判（速览每次展开都重新加载）。各模块速览都经这一个入口
/// 判，带封面的 [AdaptiveNavPeekEntry] 又强制要 `blurCover`，漏判写不出来。
@immutable
class NavPeekNsfwJudge {
  /// [snapshot] 为 null = 开关关着，什么都不模糊。
  const NavPeekNsfwJudge(this._snapshot);

  static const NavPeekNsfwJudge off = NavPeekNsfwJudge(null);

  static Future<NavPeekNsfwJudge> load(AppModel appModel) async =>
      appModel.prefsRepo.blurNsfwCovers
      ? NavPeekNsfwJudge(await MediaNsfwSnapshot.load(appModel.database))
      : off;

  final MediaNsfwSnapshot? _snapshot;

  /// 书 / 视频 / 合集 / 游戏这类可标 NSFW 的宿主。
  bool call(MediaNsfwTarget target) {
    final MediaNsfwSnapshot? snapshot = _snapshot;
    return snapshot != null && target.resolve(snapshot);
  }

  /// 音乐封面：与系统媒体卡、曲库封面同一口径（[MediaNsfwSnapshot.isMusicItemNsfw]，
  /// 专辑标记或封面图源）。
  bool music({String? albumUid, String? coverPath, String? embeddedFromPath}) {
    final MediaNsfwSnapshot? snapshot = _snapshot;
    return snapshot != null &&
        snapshot.isMusicItemNsfw(
          albumUid: albumUid,
          coverPath: coverPath,
          embeddedFromPath: embeddedFromPath,
        );
  }
}

/// 漫画速览行的有声状态：做不了有声（在线章节 / 读不出）的不在表里。
enum _MangaPeekAudio { none, ready }

/// [bookKeys] 里每本漫画的有声状态（[_MangaPeekAudio]）。只查要显示的那几本。
Future<Map<String, _MangaPeekAudio>> _loadMangaPeekAudio(
  AppModel appModel,
  Iterable<String> bookKeys,
) async {
  final Map<String, _MangaPeekAudio> out = <String, _MangaPeekAudio>{};
  for (final String key in bookKeys) {
    final EpubBookRow? row = await appModel.database.getEpubBook(key);
    if (row == null || !isLocalMangaVolume(row)) continue;
    out[key] = await mangaHasAudio(appModel.database, key)
        ? _MangaPeekAudio.ready
        : _MangaPeekAudio.none;
  }
  return out;
}

/// 书 / 漫画速览「最近」里的一项：继续阅读候选，或最近读过、不在继续阅读里的
/// 条目（按合集折叠后的单元，如整套读完的系列）。二者恰一非空。
typedef BookNavPeekItem<T> = ({
  BookContinueCandidate<T>? candidate,
  NavPeekUnit<T>? read,
});

/// 续读候选在速览里的副行前缀：「第 N 卷」（卷号判据同首页继续卡徽标，
/// [BookContinueCandidate.volumeNumber]），单卷合集退回合集名，散书 null。
String? bookNavPeekSeriesCue(
  BookContinueCandidate<MediaItem> candidate, {
  String? collectionName,
}) {
  final num? volume = candidate.volumeNumber(bookContinueDisplayTitle);
  if (volume != null) return t.home_continue_volume(n: volume);
  return candidate.isSeries ? collectionName : null;
}

/// 书 / 漫画速览的编排（纯函数，BUG-5332）：「继续」= 继续阅读第一项（与书架 /
/// 漫画库顶部「继续阅读」主卡同一份 [selectBookContinueCandidates] 结果）；
/// 「最近」= 其余继续阅读候选，再接最近读过的其它条目（按合集折叠，已在继续阅读
/// 里的合集 / 散书不再重复）。只看本机书架（与它打开的库页一致，不混互联远端）。
({BookContinueCandidate<T>? resume, List<BookNavPeekItem<T>> recent})
planBookNavPeek<T>({
  required List<BookContinueCandidate<T>> candidates,
  required List<T> recentlyRead,
  required String Function(T item) compositeKeyOf,
  required Map<String, int> primaryCollectionIdByEntry,
  required Map<int, MediaCollectionRow> collectionsById,
  int recentCount = _kPeekRecentCount,
}) {
  final Set<int> coveredCollections = <int>{
    for (final BookContinueCandidate<T> c in candidates)
      if (c.collectionId case final int id) id,
  };
  final Set<T> coveredItems = <T>{
    for (final BookContinueCandidate<T> c in candidates)
      if (!c.isSeries) c.item,
  };
  return (
    resume: candidates.firstOrNull,
    recent: <BookNavPeekItem<T>>[
      for (final BookContinueCandidate<T> c in candidates.skip(1))
        (candidate: c, read: null),
      for (final NavPeekUnit<T> unit in foldNavPeekByCollection<T>(
        recentFirst: recentlyRead,
        compositeKeyOf: compositeKeyOf,
        primaryCollectionIdByEntry: primaryCollectionIdByEntry,
        collectionsById: collectionsById,
      ))
        if (unit.collectionId == null
            ? !coveredItems.contains(unit.item)
            : !coveredCollections.contains(unit.collectionId))
          (candidate: null, read: unit),
    ].take(recentCount).toList(),
  );
}

/// 书 / 漫画速览条目的进度条比例与副行进度文案，与书架卡同一口径
/// （[shelfReadFraction] / [bookReadProgressLabel]）：标了读完的书满格写「已读完」，
/// 不按阅读位置写成 0%；百分比与书架一样向下取整。没有进度维度（`duration<=0`）
/// 且没标读完的条目两项都是 null（不画进度条）。
({double? fraction, String? label}) bookNavPeekProgress({
  required bool completed,
  required int position,
  required int duration,
}) {
  if (!completed && duration <= 0) return (fraction: null, label: null);
  final double fraction = shelfReadFraction(
    completed: completed,
    position: position,
    duration: duration,
  );
  return (
    fraction: fraction,
    label: bookReadProgressLabel(fraction, completed: completed),
  );
}

Future<NavPeekFeed> _loadBooks({
  required WidgetRef ref,
  required AppModel appModel,
  required bool manga,
  required BuildContext Function() contextOf,
}) async {
  // 上锁（未解锁）的书不进预览（[MediaVisibility]，唯一的上锁过滤入口）。
  final MediaVisibility lockVisibility = await MediaVisibility.load(
    appModel.database,
  );
  // 与库页同一条书 / 漫画分架谓词（[filterShelfEntriesByMangaSplit]）。
  final List<MediaItem> all = filterShelfEntriesByMangaSplit(<MediaItem>[
    for (final MediaItem item in await ref.read(
      fushiBooksProvider(JapaneseLanguage.instance).future,
    ))
      if (ReaderFushiSource.parseBookKey(item.mediaIdentifier)
          case final String? key
          when key == null || !lockVisibility.hidesBook(key))
        item,
  ], mangaOnly: manga);
  final Map<String, int> lastReadByUid = await ref.read(
    bookLastReadAtProvider.future,
  );
  final Map<String, String> uidByKey = await ref.read(
    epubBookUidByKeyProvider.future,
  );
  final Set<String> completed = await ref.read(
    completedEpubBookKeysProvider.future,
  );
  String keyOf(MediaItem item) =>
      ReaderFushiSource.parseBookKey(item.mediaIdentifier) ??
      item.mediaIdentifier;
  int recentOf(MediaItem item) {
    final String key = keyOf(item);
    return lastReadByUid[uidByKey[key] ?? key] ?? 0;
  }

  final _NavPeekCollections collections = await _loadCollections(appModel);
  final Map<String, int> memberSortIndex = collections.sortIndex;
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);
  String compositeKeyOf(MediaItem item) => bookCollectionEntryKey(
    item,
    epubUidByKey: uidByKey,
    primaryCollectionIdByEntry: collections.primaryByEntry,
  );
  final ({
    BookContinueCandidate<MediaItem>? resume,
    List<BookNavPeekItem<MediaItem>> recent,
  })
  plan = planBookNavPeek<MediaItem>(
    candidates: selectMediaItemContinueCandidates(
      books: all,
      lastReadAtByUid: lastReadByUid,
      epubUidByKey: uidByKey,
      completedBookKeys: completed,
      primaryCollectionIdByEntry: collections.primaryByEntry,
      collectionIds: collections.byId.keys.toSet(),
      memberSortIndex: memberSortIndex,
    ),
    recentlyRead: all.where((MediaItem item) => recentOf(item) > 0).toList()
      ..sort((MediaItem a, MediaItem b) => recentOf(b) - recentOf(a)),
    compositeKeyOf: compositeKeyOf,
    primaryCollectionIdByEntry: collections.primaryByEntry,
    collectionsById: collections.byId,
  );
  // 漫画行的有声入口（2026-11-20 反馈 #6）：已有有声版常显「有声」签，没有的
  // 悬停 / 聚焦时给「加声音」打开有声漫画工作台。生成 / 导入受听书模块门控。
  Map<String, _MangaPeekAudio> audio = const <String, _MangaPeekAudio>{};
  if (manga && appModel.moduleVisibility.isEnabled(ModuleId.listening)) {
    audio = await _loadMangaPeekAudio(appModel, <String>[
      if (plan.resume case final BookContinueCandidate<MediaItem> c)
        keyOf(c.item),
      for (final BookNavPeekItem<MediaItem> e in plan.recent)
        keyOf(e.candidate?.item ?? e.read!.item),
    ]);
  }
  // 条目呈现：标题恒为这一卷的书名（与书架 hero、首页继续卡同一份
  // [bookContinueDisplayTitle]）；副行 = 「第 N 卷」（续读候选，卷号判据同首页
  // 徽标）或合集名（最近读过的折叠单元）· 进度。
  AdaptiveNavPeekEntry entryOf(MediaItem item, {String? seriesCue}) {
    final ImageProvider image = ReaderFushiSource.instance
        .getDisplayThumbnailFromMediaItem(appModel: appModel, item: item);
    final bool noCover =
        image is MemoryImage && identical(image.bytes, kTransparentImage);
    final String bookKey = keyOf(item);
    final ({double? fraction, String? label}) readProgress =
        bookNavPeekProgress(
          completed: completed.contains(bookKey),
          position: item.position,
          duration: item.duration,
        );
    final double? progress = readProgress.fraction;
    final _MangaPeekAudio? audioState = audio[bookKey];
    final bool hasAudio = audioState == _MangaPeekAudio.ready;
    return AdaptiveNavPeekEntry(
      title: bookContinueDisplayTitle(item),
      cover: noCover ? null : image,
      blurCover: nsfw(MediaNsfwTarget.book(bookKey)),
      status: hasAudio ? t.manga_audio_workbench_has_audio : null,
      statusIcon: hasAudio ? FushiIcons.audio : null,
      statusTone: AdaptiveNavPeekStatusTone.active,
      action:
          audioState == _MangaPeekAudio.none &&
              MangaAudioWorkbenchEntry.isAvailable
          ? AdaptiveNavPeekAction(
              icon: FushiIcons.audio,
              label: t.manga_audio_workbench_add_sound,
              onPressed: () => unawaited(
                MangaAudioWorkbenchEntry.open(contextOf(), bookKey: bookKey),
              ),
            )
          : null,
      progress: progress,
      subtitle: _peekSubtitle(seriesCue, readProgress.label),
      onOpen: () => unawaited(
        appModel.openMedia(
          ref: ref,
          mediaSource: item.getMediaSource(appModel: appModel),
          item: item,
        ),
      ),
    );
  }

  NavPeekTimed candidateTimed(BookContinueCandidate<MediaItem> c) => (
    at: c.recentMs,
    entry: entryOf(
      c.item,
      seriesCue: bookNavPeekSeriesCue(
        c,
        collectionName: collections.byId[c.collectionId]?.name,
      ),
    ),
  );

  return NavPeekFeed(
    resume: plan.resume == null ? null : candidateTimed(plan.resume!),
    recent: <NavPeekTimed>[
      for (final BookNavPeekItem<MediaItem> e in plan.recent)
        if (e.candidate case final BookContinueCandidate<MediaItem> c)
          candidateTimed(c)
        else
          (
            at: recentOf(e.read!.item),
            entry: entryOf(e.read!.item, seriesCue: e.read!.collectionName),
          ),
    ],
  );
}

/// 速览「最近」里的一项：继续观看候选，或最近播放过、不在继续观看里的本地条目
/// （按合集折叠后的单元）。二者恰一非空。
typedef VideoNavPeekItem = ({
  VideoContinueCandidate? candidate,
  NavPeekUnit<VideoBookRow>? played,
});

/// 视频速览的编排（纯函数）：「继续」= 继续观看第一项（与视频首页首屏主卡同一份
/// [selectVideoContinueCandidates] 结果）；「最近」= 其余继续观看候选，再接最近播放
/// 过的其它本地条目（按合集折叠，已在继续观看里的合集 / 散片不再重复）。
({VideoContinueCandidate? resume, List<VideoNavPeekItem> recent})
planVideoNavPeek({
  required List<VideoContinueCandidate> candidates,
  required List<VideoBookRow> recentlyPlayed,
  required Map<String, int> primaryCollectionIdByEntry,
  required Map<int, MediaCollectionRow> collectionsById,
  int recentCount = _kPeekRecentCount,
}) {
  final Set<int> coveredCollections = <int>{};
  final Set<String> coveredUids = <String>{};
  for (final VideoContinueCandidate c in candidates) {
    switch (c) {
      case VideoContinueSeriesCandidate(:final MediaCollectionRow collection):
        coveredCollections.add(collection.id);
      case VideoContinueLocalCandidate(:final VideoBookRow book):
        coveredUids.add(book.bookUid);
      case VideoContinueRemoteCandidate(:final RemoteVideoInfo video):
        coveredUids.add(video.id);
    }
  }
  final List<NavPeekUnit<VideoBookRow>> played = <NavPeekUnit<VideoBookRow>>[
    for (final NavPeekUnit<VideoBookRow> unit
        in foldNavPeekByCollection<VideoBookRow>(
          recentFirst: recentlyPlayed,
          compositeKeyOf: (VideoBookRow v) =>
              MediaKind.video.compositeKey(v.bookUid),
          primaryCollectionIdByEntry: primaryCollectionIdByEntry,
          collectionsById: collectionsById,
        ))
      if (unit.collectionId == null
          ? !coveredUids.contains(unit.item.bookUid)
          : !coveredCollections.contains(unit.collectionId))
        unit,
  ];
  return (
    resume: candidates.firstOrNull,
    recent: <VideoNavPeekItem>[
      for (final VideoContinueCandidate c in candidates.skip(1))
        (candidate: c, played: null),
      for (final NavPeekUnit<VideoBookRow> unit in played)
        (candidate: null, played: unit),
    ].take(recentCount).toList(),
  );
}

Future<NavPeekFeed> _loadVideos({
  required AppModel appModel,
  required VideoBookRepository repo,
  required VideoContinueShare share,
  required BuildContext Function() contextOf,
  required VoidCallback openVideoTab,
}) async {
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);
  final MediaVisibility lockVisibility = await MediaVisibility.load(
    appModel.database,
  );
  final VideoContinueLibrary library = await loadVideoContinueLibrary(
    appModel.database,
    listBooks: VideoLibraryProjection.of(appModel.database).rows,
  );
  final VideoContinueInputs inputs = library.inputs();
  // 上锁（未解锁）的视频与上锁合集里的视频不进速览（与视频页同口径）。
  bool hiddenByCollection(VideoBookRow b) {
    final int? cid = inputs.collectionIdByUid[b.bookUid];
    return cid != null && lockVisibility.hidesCollection(cid);
  }

  final List<VideoBookRow> visible = <VideoBookRow>[
    for (final VideoBookRow b in library.books)
      if (!lockVisibility.hidesVideo(b.bookUid) && !hiddenByCollection(b)) b,
  ];
  // 与视频首页同一个纯函数、同一批表现算（每次悬停都按此刻的库与上锁口径，不吃
  // 视频页可能已过期的结果）；远端清单只用视频页取到的那份（速览本身不发网络请求）。
  final List<VideoContinueCandidate> candidates = selectVideoContinueCandidates(
    local: visible,
    remote: visibleHomeRemoteVideos(
      remote: share.remoteVideos ?? const <RemoteVideoInfo>[],
      local: visible,
      primaryCollectionByEntry: library.primaryCollectionByEntry,
      scrapedSeasons: library.scrapedSeasonByUid,
      directorySeasons: library.directorySeasons,
      visibility: lockVisibility,
      showRemoteEntries: appModel.prefsRepo.showRemoteEntries,
    ),
    inputs: inputs,
  );
  final List<VideoBookRow> recentlyPlayed =
      visible.where((VideoBookRow v) => (v.lastPlayedAt ?? 0) > 0).toList()
        ..sort(
          (VideoBookRow a, VideoBookRow b) =>
              (b.lastPlayedAt ?? 0) - (a.lastPlayedAt ?? 0),
        );
  final ({VideoContinueCandidate? resume, List<VideoNavPeekItem> recent}) plan =
      planVideoNavPeek(
        candidates: candidates,
        recentlyPlayed: recentlyPlayed,
        primaryCollectionIdByEntry: library.primaryCollectionByEntry,
        collectionsById: library.collectionsById,
      );
  // 每条远端视频配着产出它的来源（多个远端来源并存，反馈 k5Ey2AglAf）。
  final Map<String, RemoteVideoSource> remoteOwners = share.remoteOwners;

  // 合集项用合集自己的封面（与视频库合集卡同一条链），不是最近那一集的抽帧
  // 截图——否则一排都是分集画面，认不出是哪部剧。只查要显示的那几个合集。
  final Map<int, ImageProvider> covers = <int, ImageProvider>{};
  Future<void> loadCover(int? cid) async {
    if (cid == null || covers.containsKey(cid)) return;
    final MediaCollectionRow? collection = library.collectionsById[cid];
    if (collection == null) return;
    final ImageProvider? cover = await _videoCollectionCover(
      appModel,
      collection,
    );
    if (cover != null) covers[cid] = cover;
  }

  for (final VideoContinueCandidate? c in <VideoContinueCandidate?>[
    plan.resume,
    for (final VideoNavPeekItem item in plan.recent) item.candidate,
  ]) {
    if (c is VideoContinueSeriesCandidate) await loadCover(c.collection.id);
  }
  for (final VideoNavPeekItem item in plan.recent) {
    await loadCover(item.played?.collectionId);
  }

  ImageProvider? localCover(VideoBookRow v) {
    final String? cover = rootRegistry.tryResolveNullable(v.coverPath);
    return cover == null || cover.isEmpty || !File(cover).existsSync()
        ? null
        : resolveMediaCoverImage(kind: MediaKind.video, localPath: cover);
  }

  ImageProvider? remoteCover(RemoteVideoInfo v) {
    final String? path = v.coverPath;
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      return resizedFileImage(File(path));
    }
    final String? url = v.coverUrl;
    final RemoteCoverFetcher? fetcher = remoteCoverFetcherFor(
      remoteOwners[v.id],
    );
    if (url == null || url.isEmpty || fetcher == null) return null;
    return ResizeImage(
      RemoteCoverImage(url, fetcher, cacheKey: v.id),
      width: kLocalCoverDecodePixelWidth,
      allowUpscaling: false,
    );
  }

  void openLocal(VideoBookRow v, {int? collectionId}) {
    final BuildContext context = contextOf();
    if (!context.mounted) return;
    unawaited(
      openLocalVideoBook(
        context: context,
        repo: repo,
        bookUid: v.bookUid,
        playlistCollectionId: collectionId,
      ),
    );
  }

  // 远端那集与视频页远端卡同一条流播入口；来源没有 live 能力（云盘）或清单已不
  // 可用时切到视频页，由视频页的下载 / 不可达提示接手。
  void openRemote(RemoteVideoInfo v) {
    final BuildContext context = contextOf();
    if (!context.mounted) return;
    final RemoteVideoSource? source = remoteOwners[v.id];
    if (source is RemoteVideoClient) {
      unawaited(
        openRemoteVideoStream(
          context: context,
          repo: repo,
          client: source,
          video: v,
        ),
      );
    } else {
      openVideoTab();
    }
  }

  double? fraction(int positionMs, int? durationMs) =>
      positionMs <= 0 || durationMs == null || durationMs <= 0
      ? null
      : (positionMs / durationMs).clamp(0.0, 1.0);

  AdaptiveNavPeekEntry candidateEntry(VideoContinueCandidate c) {
    switch (c) {
      case VideoContinueSeriesCandidate():
        final VideoHomeSlot target = c.target;
        final int cid = c.collection.id;
        final VideoBookRow? local = target.local;
        final RemoteVideoInfo? remote = target.remote;
        return AdaptiveNavPeekEntry(
          title: c.title,
          subtitle: videoContinueSeriesSubtitle(c),
          blurCover:
              nsfw(MediaNsfwTarget.collection(cid)) ||
              (local != null && nsfw(MediaNsfwTarget.video(local.bookUid))),
          cover:
              covers[cid] ??
              (local != null ? localCover(local) : remoteCover(remote!)),
          progress:
              (local != null
                  ? fraction(local.lastPositionMs, local.durationMs)
                  : fraction(remote!.positionMs, remote.durationMs)) ??
              c.completedCount / c.members.length,
          onOpen: () => local != null
              ? openLocal(local, collectionId: cid)
              : openRemote(remote!),
        );
      case VideoContinueLocalCandidate(:final VideoBookRow book):
        return AdaptiveNavPeekEntry(
          title: book.title,
          blurCover: nsfw(MediaNsfwTarget.video(book.bookUid)),
          cover: localCover(book),
          subtitle: t.video_watched_up_to(
            time: formatVideoPosition(book.lastPositionMs),
          ),
          progress: fraction(book.lastPositionMs, book.durationMs),
          onOpen: () => openLocal(book),
        );
      case VideoContinueRemoteCandidate(:final RemoteVideoInfo video):
        return AdaptiveNavPeekEntry(
          title: video.title,
          cover: remoteCover(video),
          // 互联对端的视频不是本机可标 NSFW 的宿主。
          blurCover: false,
          subtitle: t.video_watched_up_to(
            time: formatVideoPosition(video.positionMs),
          ),
          progress: fraction(video.positionMs, video.durationMs),
          onOpen: () => openRemote(video),
        );
    }
  }

  AdaptiveNavPeekEntry playedEntry(NavPeekUnit<VideoBookRow> unit) {
    final VideoBookRow v = unit.item;
    final int? cid = unit.collectionId;
    final ImageProvider? collectionCover = cid == null ? null : covers[cid];
    return AdaptiveNavPeekEntry(
      title: unit.collectionName ?? v.title,
      // 这一集自己（含所在 NSFW 合集）；用的是合集封面时再看合集。
      blurCover:
          nsfw(MediaNsfwTarget.video(v.bookUid)) ||
          (collectionCover != null &&
              cid != null &&
              nsfw(MediaNsfwTarget.collection(cid))),
      cover: collectionCover ?? localCover(v),
      subtitle: _peekSubtitle(
        unit.collectionName == null ? null : v.title,
        v.lastPositionMs > 0 ? formatVideoPosition(v.lastPositionMs) : null,
      ),
      onOpen: () => openLocal(v, collectionId: cid),
    );
  }

  final VideoContinueCandidate? resume = plan.resume;
  return NavPeekFeed(
    resume: resume == null
        ? null
        : (at: resume.recentMs, entry: candidateEntry(resume)),
    recent: <NavPeekTimed>[
      for (final VideoNavPeekItem item in plan.recent)
        if (item.candidate case final VideoContinueCandidate c)
          (at: c.recentMs, entry: candidateEntry(c))
        else if (item.played case final NavPeekUnit<VideoBookRow> unit)
          (at: unit.item.lastPlayedAt ?? 0, entry: playedEntry(unit)),
    ],
  );
}

Future<NavPeekFeed> _loadGames({
  required AppModel appModel,
  required VoidCallback open,
}) async {
  final List<GalgameEntry> games = appModel.galgameRepo.games.isNotEmpty
      ? appModel.galgameRepo.games
      : await appModel.galgameRepo.load();
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);
  final MediaVisibility lockVisibility = await MediaVisibility.load(
    appModel.database,
  );
  return navPeekGamesFeed(
    games,
    hideNsfw: GalgameLibraryView.decode(
      appModel.prefsRepo.galgameLibraryView,
    ).hideNsfw,
    visibility: lockVisibility,
    // galgame Hook 只做 Windows（与游戏首页 `_session` 同一判据）。
    runningExe: Platform.isWindows
        ? galHookRunningExe(GalHookSessionController.instance.state)
        : null,
    nowMs: DateTime.now().millisecondsSinceEpoch,
    entryOf: (GalgameEntry g) {
      final String? cover = g.coverPath;
      return AdaptiveNavPeekEntry(
        title: g.displayName,
        cover: cover == null || cover.isEmpty || !File(cover).existsSync()
            ? null
            : resolveMediaCoverImage(kind: MediaKind.game, localPath: cover),
        blurCover: nsfw(MediaNsfwTarget.game(g.id, adult: g.isNsfw)),
        onOpen: open,
      );
    },
  );
}

/// 游戏速览：与游戏首页同一份可见口径（[galgameShownOnHome]：「隐藏成人向」偏好
/// + 上锁）与同一份「继续」选取（[galgameHomeContinue]：正在运行的游戏优先，
/// 从没玩过也算；否则最近玩过的）。正在运行的那条按此刻 [nowMs] 计时（首页速览
/// 混排时它就是最近的）。
NavPeekFeed navPeekGamesFeed(
  List<GalgameEntry> games, {
  required bool hideNsfw,
  required MediaVisibility visibility,
  required String? runningExe,
  required int nowMs,
  required AdaptiveNavPeekEntry Function(GalgameEntry game) entryOf,
}) {
  final List<GalgameEntry> visible = <GalgameEntry>[
    for (final GalgameEntry g in games)
      if (galgameShownOnHome(g, hideNsfw: hideNsfw, visibility: visibility)) g,
  ];
  final ({GalgameEntry? hero, List<GalgameEntry> rest}) cont =
      galgameHomeContinue(visible, runningExe: runningExe);
  final GalgameEntry? hero = cont.hero;
  final bool heroRunning =
      hero != null && galgameRunningEntry(visible, runningExe)?.id == hero.id;
  return NavPeekFeed(
    resume: hero == null
        ? null
        : (at: heroRunning ? nowMs : hero.lastPlayedMs, entry: entryOf(hero)),
    recent: <NavPeekTimed>[
      for (final GalgameEntry g in cont.rest.take(_kPeekRecentCount))
        (at: g.lastPlayedMs, entry: entryOf(g)),
    ],
  );
}

/// 复习速览的副行：「新卡 3 · 学习中 1 · 到期 20」，只列非零的计数；三个都为
/// 零（今天已复习完）时为 null。口径与牌组列表 / 首页复习条同一份计数。
/// 到期那一项与牌组行同一份格式（[SrsReviewCell]），准备中再跟「(准备中)」，
/// RWKV 牌组的跟「（估计）」。
String? srsNavPeekCountsLabel({
  required int newCount,
  required int learnCount,
  required int reviewCount,
  bool reviewPending = false,
  int? reviewMinutesLeft,
  bool reviewEstimated = false,
}) {
  final String? review = SrsReviewCell(
    due: reviewCount,
    pending: reviewPending,
    minutesLeft: reviewMinutesLeft,
    estimated: reviewEstimated,
  ).label(omitZero: true);
  final List<String> parts = <String>[
    if (newCount > 0) '${t.srs_count_new} $newCount',
    if (learnCount > 0) '${t.srs_count_learn} $learnCount',
    ?review,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

Future<AdaptiveNavPeekData> _loadSrsDecks({
  required WidgetRef ref,
  required BuildContext Function() contextOf,
  required VoidCallback openDecks,
}) async {
  final SrsDeckListData? data = await ref.read(srsDeckListProvider.future);
  if (data == null) return const AdaptiveNavPeekData();
  // provider 已按牌组列表的口径藏掉空的默认牌组（[srsVisibleDecks]）。
  final List<SrsDeckSummary> roots = data.decks
      .where((SrsDeckSummary d) => d.depth == 0)
      .toList();
  AdaptiveNavPeekEntry entryOf(SrsDeckSummary deck) {
    final bool hasWork =
        deck.newCount + deck.learnCount + deck.reviewCount > 0 ||
        deck.rwkvPending;
    return AdaptiveNavPeekEntry.noCover(
      title: deck.fullName,
      subtitle:
          srsNavPeekCountsLabel(
            newCount: deck.newCount,
            learnCount: deck.learnCount,
            reviewCount: deck.reviewCount,
            reviewPending: deck.rwkvPending,
            reviewMinutesLeft: deck.reviewMinutesLeft,
            reviewEstimated: SrsReviewCell.ofDeck(deck).estimated,
          ) ??
          SrsReviewCell.ofDeck(deck).emptyTitle(t.home_srs_panel_done),
      // 有待复习的卡就直接进这个牌组的复习页（同首页复习条）；今天已复习完
      // 的牌组进复习里没卡可看，改为打开牌组列表。
      onOpen: hasWork
          ? () => srsRunLogged('HomeNavPeek.srsReview', () async {
              final BuildContext context = contextOf();
              if (!context.mounted) return;
              await Navigator.of(context).push<void>(
                adaptivePageRoute<void>(
                  context: context,
                  builder: (BuildContext context) => SrsReviewPage(
                    deckId: deck.deck.id,
                    deckName: deck.fullName,
                  ),
                ),
              );
            })
          : openDecks,
    );
  }

  final SrsDeckSummary? resume = data.firstRootWithWork;
  // 牌组没有封面：列表式（名称 + 今日计数），「继续」写成「开始复习」，
  // 其余牌组列在「牌组」下（2026-10-25 用户「复习不知道显示的是什么，要显示
  // 牌组之类的」）。
  return AdaptiveNavPeekData(
    listLayout: true,
    resumeLabel: t.home_srs_panel_start,
    recentLabel: t.nav_peek_decks,
    resume: resume == null ? null : entryOf(resume),
    recent: roots
        .where((SrsDeckSummary d) => d.deck.id != resume?.deck.id)
        .take(_kPeekRecentCount)
        .map(entryOf)
        .toList(),
  );
}

Future<AdaptiveNavPeekData> _loadDownloads({
  required WidgetRef ref,
  required AppModel appModel,
  required VoidCallback openDownloads,
}) async => navPeekDownloadData(
  await loadDownloadTaskSnapshot(appModel: appModel, ref: ref),
  openDownloads: openDownloads,
);

/// 侧栏下载速览的数据：与下载页同一份来源清单、同一份逐来源映射，只读此刻的
/// 本地状态，悬停一次不打网络、不扫盘：
///
/// * 视频任务读任务表；后端实时观测（暂停 / 排队、速率）不在悬停时去问，进行中
///   的任务按持久生命周期算作「下载中」。
/// * 远端 host 的代下载任务与「可重新入库」的漫画只由下载页去取，这里读下载页
///   最近一次的结果（[DownloadTaskShare]；下载页还没打开过时这两部分为空）。
///
/// 条目只用于展示字段：速览不调 builder、不挂动作。
Future<List<DownloadTaskEntry>> loadDownloadTaskSnapshot({
  required AppModel appModel,
  required WidgetRef ref,
}) => collectDownloadTaskSnapshot(
  videoJobs: () async => <DownloadTaskEntry>[
    if (downloadsUiFeature.orNull case final DownloadsUiFeature downloads)
      for (final VideoDownloadJobRow job
          in await appModel.database.getVideoDownloadJobs())
        downloads.jobTaskEntry(job, builder: _summaryOnlyTaskCard),
  ],
  source: (DownloadTaskSource source) => switch (source) {
    DownloadTaskSource.transcribe =>
      switch (AudiobookTranscribeTasksSection.appQueue(appModel)) {
        null => const <DownloadTaskEntry>[],
        final queue => AudiobookTranscribeTasksSection.entriesOf(queue),
      },
    DownloadTaskSource.direct => switch (DiscoveryDownloadTasksSection.appQueue(
      appModel,
    )) {
      null => const <DownloadTaskEntry>[],
      final queue => const DiscoveryDownloadTasksSection().entriesOf(
        queue,
        external: DiscoveryDownloadTasksSection.externalSourceResolver(
          appModel,
        ),
      ),
    },
    DownloadTaskSource.manga => mangaDownloadTaskSnapshot(
      MangaDownloadTaskSources.ofApp(appModel),
    ),
    DownloadTaskSource.remote => DownloadTaskShare.instance.entriesOf(
      DownloadTaskSharedPart.remoteHosts,
    ),
    DownloadTaskSource.interconnect => interconnectDownloadTaskEntries(
      ref,
      ref.read(interconnectDownloadManagerProvider),
    ),
  },
);

Widget _summaryOnlyTaskCard(BuildContext _) => const SizedBox.shrink();

/// 下载速览：与下载页「任务」列表同一份条目（[loadDownloadTaskSnapshot]：持久视频
/// 任务 + 旧番剧计划 / 直链 / 漫画 / 远端 host / 互联 / 转录入库），按页面缺省
/// 排序（[selectDownloadTasks]，新建的在前）。「继续」= 最前的那条下载中任务，
/// 「最近」= 其余的前几条；点哪条都进下载页。
AdaptiveNavPeekData navPeekDownloadData(
  List<DownloadTaskEntry> tasks, {
  required VoidCallback openDownloads,
}) {
  final List<DownloadTaskEntry> ordered = selectDownloadTasks(tasks);
  final AdaptiveNavPeekEntry Function(DownloadTaskEntry task) entryOf =
      navPeekDownloadEntry(openDownloads);
  final DownloadTaskEntry? resume = ordered
      .where(
        (DownloadTaskEntry task) => task.status == DownloadTaskStatus.active,
      )
      .firstOrNull;
  return AdaptiveNavPeekData(
    resume: resume == null ? null : entryOf(resume),
    resumeLabel: t.download_task_lifecycle_active,
    recentLabel: t.nav_downloads,
    summary: navPeekDownloadSummary(ordered),
    recent: ordered
        .where((DownloadTaskEntry task) => !identical(task, resume))
        .take(_kPeekRecentCount)
        .map(entryOf)
        .toList(),
  );
}

/// 下载任务的速览条目：标题与副行同任务卡（副行是资源名 / 来源 / 设备，同一部
/// 作品的不同集 / 版本靠它区分），尾部状态签是下载中的百分比或状态名
/// （[downloadTaskStatusLabel]，与下载页同一份文案）。
AdaptiveNavPeekEntry Function(DownloadTaskEntry task) navPeekDownloadEntry(
  VoidCallback openDownloads,
) => (DownloadTaskEntry task) {
  final String? cover = task.coverUrl;
  final double progress = task.status == DownloadTaskStatus.completed
      ? 1
      : (task.progress ?? 0).clamp(0.0, 1.0).toDouble();
  final AdaptiveNavPeekStatusTone tone = switch (task.status) {
    DownloadTaskStatus.active => AdaptiveNavPeekStatusTone.active,
    DownloadTaskStatus.completed => AdaptiveNavPeekStatusTone.done,
    DownloadTaskStatus.attention => AdaptiveNavPeekStatusTone.attention,
    DownloadTaskStatus.queued ||
    DownloadTaskStatus.paused ||
    DownloadTaskStatus.cancelled => AdaptiveNavPeekStatusTone.neutral,
  };
  final String? subtitle = task.subtitle?.trim();
  return AdaptiveNavPeekEntry(
    title: task.title,
    cover: cover == null || cover.isEmpty ? null : AppHttpImage(cover),
    // 下载任务不是可标 NSFW 的宿主（落库后才有作品身份）。
    blurCover: false,
    progress: progress,
    subtitle: subtitle == null || subtitle.isEmpty ? null : subtitle,
    status: task.status == DownloadTaskStatus.active
        ? '${(progress * 100).round()}%'
        : downloadTaskStatusLabel(task.status),
    statusTone: tone,
    onOpen: openDownloads,
  );
};

/// 下载速览页头的概况，与下载页顶部概况卡（`DownloadSummaryHero`）同一组计数：
/// 「下载中 2 · 排队 1 · 已完成 35」，需要处理的有才拼上。
String? navPeekDownloadSummary(List<DownloadTaskEntry> tasks) {
  if (tasks.isEmpty) return null;
  int count(DownloadTaskStatus status) =>
      tasks.where((DownloadTaskEntry task) => task.status == status).length;
  final int attention = count(DownloadTaskStatus.attention);
  return <String>[
    t.download_summary_active(n: count(DownloadTaskStatus.active)),
    t.download_summary_queued(n: count(DownloadTaskStatus.queued)),
    if (attention > 0) '${t.download_task_status_attention} $attention',
    t.download_summary_completed(n: count(DownloadTaskStatus.completed)),
  ].join(' · ');
}

/// 速览里的一个展示单元：散条目，或一个合集（由它最近的那个成员 [item] 代表，
/// [collectionName] 是合集名）。
@immutable
class NavPeekUnit<T> {
  const NavPeekUnit({
    required this.item,
    this.collectionId,
    this.collectionName,
  });

  final T item;

  /// null = 散条目。
  final int? collectionId;
  final String? collectionName;
}

/// 把按最近排好的 [recentFirst] 按所属合集折叠：同一合集只留最靠前（最近）的
/// 成员，单元顺序 = 各单元最近成员的出现顺序。归属判据与库页折叠同一份
/// （[primaryCollectionIdByEntry] 的主折叠合集；合集已删的孤儿引用退回散条目）。
List<NavPeekUnit<T>> foldNavPeekByCollection<T>({
  required List<T> recentFirst,
  required String Function(T item) compositeKeyOf,
  required Map<String, int> primaryCollectionIdByEntry,
  required Map<int, MediaCollectionRow> collectionsById,
}) {
  final Set<int> seen = <int>{};
  final List<NavPeekUnit<T>> units = <NavPeekUnit<T>>[];
  for (final T item in recentFirst) {
    final int? cid = primaryCollectionIdByEntry[compositeKeyOf(item)];
    final MediaCollectionRow? collection = cid == null
        ? null
        : collectionsById[cid];
    if (collection == null) {
      units.add(NavPeekUnit<T>(item: item));
    } else if (seen.add(collection.id)) {
      units.add(
        NavPeekUnit<T>(
          item: item,
          collectionId: collection.id,
          collectionName: collection.name,
        ),
      );
    }
  }
  return units;
}

/// 合集速览的副行：「第 3 卷标题 · 42%」；缺哪段就不拼哪段。
String? _peekSubtitle(String? member, String? progress) {
  final List<String> parts = <String>[
    if (member != null) member,
    if (progress != null) progress,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 速览折叠用的合集映射（一次读两张表）。
class _NavPeekCollections {
  const _NavPeekCollections({
    required this.byId,
    required this.primaryByEntry,
    required this.sortIndex,
  });

  final Map<int, MediaCollectionRow> byId;
  final Map<String, int> primaryByEntry;

  /// 复合键 → 在主折叠合集里的组内序。
  final Map<String, int> sortIndex;
}

Future<_NavPeekCollections> _loadCollections(AppModel appModel) async {
  final List<MediaCollectionRow> rows = await appModel.database
      .getAllMediaCollections();
  // 书架速览只问书 / 字幕书的归属：只取这两种（媒体服务器镜像的视频成员可达数万行）。
  final ({Map<String, int> primaryByEntry, Map<String, int> sortIndex})
  membership = splitPrimaryCollectionMembership(
    <String, ({int collectionId, int sortIndex})>{
      ...await appModel.database.getPrimaryCollectionMembershipOfKind(
        MediaKind.epub,
      ),
      ...await appModel.database.getPrimaryCollectionMembershipOfKind(
        MediaKind.srt,
      ),
    },
  );
  return _NavPeekCollections(
    byId: <int, MediaCollectionRow>{
      for (final MediaCollectionRow c in rows) c.id: c,
    },
    primaryByEntry: membership.primaryByEntry,
    sortIndex: membership.sortIndex,
  );
}

/// 视频合集的封面，顺序与视频库合集卡一致：自有层（合集自己的封面文件 → 原盘竖版
/// 盘面图，见 [loadCollectionOwnCoverCandidates]）→ 刮削作品的海报（cover /
/// poster，本地文件优先、没有落盘就走远端地址）→ null（调用方退回成员封面）。
Future<ImageProvider?> _videoCollectionCover(
  AppModel appModel,
  MediaCollectionRow collection,
) async {
  for (final String own in await loadCollectionOwnCoverCandidates(
    appModel.database,
    collection,
  )) {
    if (await File(own).exists()) return resizedFileImage(File(own));
  }
  final VideoMetadataWorkRow? work = await appModel.database
      .resolveVideoMetadataWorkForCollection(collection.id);
  if (work == null) return null;
  final List<VideoMetadataImageRow> images =
      (await appModel.database.getVideoMetadataImages(workId: work.id)).toList()
        ..sort(
          (VideoMetadataImageRow a, VideoMetadataImageRow b) =>
              a.position.compareTo(b.position),
        );
  for (final String kind in const <String>['cover', 'poster']) {
    for (final VideoMetadataImageRow row in images) {
      if (row.kind != kind) continue;
      final String? local = rootRegistry.tryResolveNullable(row.localPath);
      if (local != null && local.isNotEmpty && File(local).existsSync()) {
        return resizedFileImage(File(local));
      }
      if (row.remoteUrl.isNotEmpty) return AppCachedHttpImage(row.remoteUrl);
    }
  }
  return null;
}

/// 一个速览条目连同它的最近时刻（首页把各模块按时刻混排要用）。
typedef NavPeekTimed = ({int at, AdaptiveNavPeekEntry entry});

/// 单个库模块的速览结果（带时刻；[toData] 给该模块自己的卡）。
class NavPeekFeed {
  const NavPeekFeed({this.resume, this.recent = const <NavPeekTimed>[]});

  final NavPeekTimed? resume;
  final List<NavPeekTimed> recent;

  AdaptiveNavPeekData toData() => AdaptiveNavPeekData(
    resume: resume?.entry,
    recent: <AdaptiveNavPeekEntry>[
      for (final NavPeekTimed e in recent) e.entry,
    ],
  );
}

/// 首页速览的编排（纯函数）：与首页 dashboard「继续」区同一份 [composeHomeContinue]
/// 结果、同一顺序——「继续」= 第一张卡，「最近」= 接下来的 [recentCount] 张
/// （2026-11-22 用户拍板「每张卡跟它打开的页面一致」，BUG-5331）。
({HomeContinueUnit? resume, List<HomeContinueUnit> recent}) planHomeNavPeek(
  List<HomeContinueUnit> units, {
  int recentCount = _kPeekRecentCount,
}) => (
  resume: units.firstOrNull,
  recent: units.skip(1).take(recentCount).toList(),
);

/// 首页速览：输入按首页 dashboard 载入的同一批表 / provider 现读，互联远端补位与
/// 服务器条目只读首页取好的进程级结果（[RemoteContinueFeed] / [ServerContinueFeed]，
/// 悬停不发网络请求），交给与 dashboard 同一个 [composeHomeContinue] 编排。
Future<AdaptiveNavPeekData> _loadHome({
  required WidgetRef ref,
  required AppModel appModel,
  required BuildContext Function() contextOf,
  required VideoBookRepository videoRepo,
  required ValueChanged<HomeTab> goToTab,
}) async {
  final FushiDatabase db = appModel.database;
  final ModuleVisibility modules = appModel.moduleVisibility;
  final bool videoOn = modules.isEnabled(ModuleId.video);
  final MediaVisibility lockVisibility = await MediaVisibility.load(db);
  final Future<List<MediaItem>> booksF = ref.read(
    fushiBooksProvider(JapaneseLanguage.instance).future,
  );
  final Future<Map<String, int>> lastReadF = ref.read(
    bookLastReadAtProvider.future,
  );
  final Future<Map<String, String>> uidByKeyF = ref.read(
    epubBookUidByKeyProvider.future,
  );
  final Future<Set<String>> completedF = ref.read(
    completedEpubBookKeysProvider.future,
  );
  final Future<List<VideoBookRow>> videosF = VideoLibraryProjection.of(
    db,
  ).rows();
  final Future<List<MediaCollectionRow>> collectionsF = db
      .getAllMediaCollections();
  final Future<Map<String, ({int collectionId, int sortIndex})>> membershipF =
      db.getLocalPrimaryCollectionMembership();
  final Future<List<GalgameEntry>> gamesF = appModel.galgameRepo.isLoaded
      ? Future<List<GalgameEntry>>.value(appModel.galgameRepo.games)
      : appModel.galgameRepo.load();
  // 视频的最近观看时刻（与首页同一份观看域事实；视频模块关着时视频卡本就出局）。
  final Future<Map<String, int>> watchAtF = videoOn
      ? loadVisibleStatRecency(
          db,
          kActivityMediaVideo,
        ).then((StatRecency recency) => recency.byKey)
      : Future<Map<String, int>>.value(const <String, int>{});
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);

  final List<MediaItem> books = <MediaItem>[
    for (final MediaItem item in await booksF)
      if (!homeContinueHidesBook(lockVisibility, item)) item,
  ];
  final List<VideoBookRow> videos = <VideoBookRow>[
    for (final VideoBookRow v in await videosF)
      if (!lockVisibility.hidesVideo(v.bookUid)) v,
  ];
  final List<GalgameEntry> games = <GalgameEntry>[
    for (final GalgameEntry g in await gamesF)
      if (!lockVisibility.hidesGame(g.id)) g,
  ];
  final Map<String, String> uidByKey = await uidByKeyF;
  final ({Map<String, int> primaryByEntry, Map<String, int> sortIndex})
  membership = splitPrimaryCollectionMembership(await membershipF);
  final Map<int, MediaCollectionRow> collectionsById =
      <int, MediaCollectionRow>{
        for (final MediaCollectionRow c in await collectionsF) c.id: c,
      };
  final RemoteContinueFeed remoteFeed = RemoteContinueFeed.of(db);
  final ({bool mediaServers, bool audiobookshelf, String signature}) gates =
      serverContinueGates(prefs: appModel.prefsRepo, visibility: modules);
  final List<HomeContinueUnit> units = composeHomeContinue(
    HomeContinueInputs(
      books: books,
      lastReadByUid: await lastReadF,
      epubUidByKey: uidByKey,
      completedBookKeys: await completedF,
      bookTitleOf: bookContinueDisplayTitle,
      primaryCollectionByEntry: membership.primaryByEntry,
      memberSortIndex: membership.sortIndex,
      collectionNamesById: <int, String>{
        for (final MediaCollectionRow c in collectionsById.values) c.id: c.name,
      },
      videoIndex: HomeDashboardVideoIndex.build(
        videos: videos,
        primaryCollectionByEntry: membership.primaryByEntry,
        memberSortIndex: membership.sortIndex,
      ),
      videoWatchAtByUid: await watchAtF,
      localMediaServerItemKeyOf: localMediaServerItemKeyOfVideo,
      games: games,
      // 「显示远端条目」关着时首页不混排远端（首页取数前同一道门）。
      remote: appModel.prefsRepo.showRemoteEntries
          ? remoteFeed.current
          : const <RemoteContinueCandidate>[],
      server: ServerContinueFeed.of(db).current,
      mediaServerGate: gates.mediaServers,
      audiobookshelfGate: gates.audiobookshelf,
      isModuleEnabled: modules.isEnabled,
    ),
  );
  final ({HomeContinueUnit? resume, List<HomeContinueUnit> recent}) plan =
      planHomeNavPeek(units);
  final List<HomeContinueUnit> shown = <HomeContinueUnit>[
    ?plan.resume,
    ...plan.recent,
  ];

  // 视频进度条要总时长：只查要显示的本地文件（首页同一张探测缓存表）。
  final Map<String, VideoFileSpecRow> specs =
      await videoFileSpecsByLocalPath(db, <String>[
        for (final HomeContinueUnit u in shown)
          if (u is HomeContinueVideoUnit)
            rootRegistry.localPathOrEmpty(u.row.videoPath),
      ]);
  // 合集卡用合集自己的封面（与视频库合集卡同一条链），只查要显示的几个。
  final Map<int, ImageProvider> collectionCovers = <int, ImageProvider>{};
  for (final HomeContinueUnit u in shown) {
    if (u is! HomeContinueVideoUnit) continue;
    final MediaCollectionRow? collection = collectionsById[u.collectionId];
    if (collection == null || collectionCovers.containsKey(collection.id)) {
      continue;
    }
    final ImageProvider? cover = await _videoCollectionCover(
      appModel,
      collection,
    );
    if (cover != null) collectionCovers[collection.id] = cover;
  }
  final RemoteCoverFetcher? remoteFetcher = remoteCoverFetcherFor(
    InterconnectSyncBackend.instance,
  );

  ImageProvider? localCover(MediaKind kind, String? path) =>
      path == null || path.isEmpty || !File(path).existsSync()
      ? null
      : resolveMediaCoverImage(kind: kind, localPath: path);

  AdaptiveNavPeekEntry entryOf(HomeContinueUnit unit) {
    switch (unit) {
      case HomeContinueBookUnit(:final MediaItem item):
        final ImageProvider image = ReaderFushiSource.instance
            .getDisplayThumbnailFromMediaItem(appModel: appModel, item: item);
        final bool noCover =
            image is MemoryImage && identical(image.bytes, kTransparentImage);
        final int percent = item.duration > 0
            ? ((item.position / item.duration) * 100).clamp(0, 100).round()
            : 0;
        final int? ordinal = unit.memberOrdinal;
        final num? volume = ordinal == null
            ? null
            : collectionMemberVolumeNumber(
                title: unit.title,
                memberTitles: <String>[
                  for (final MediaItem m in unit.collectionMembers)
                    ReaderFushiSource.instance.getDisplayTitleFromMediaItem(m),
                ],
                memberOrdinal: ordinal,
              );
        final String? srtUid = ReaderFushiSource.parseSrtBookUid(
          item.mediaIdentifier,
        );
        final String? bookKey = ReaderFushiSource.parseBookKey(
          item.mediaIdentifier,
        );
        return AdaptiveNavPeekEntry(
          title: unit.displayTitle,
          cover: noCover ? null : image,
          blurCover: srtUid != null
              ? nsfw(MediaNsfwTarget.srtBook(srtUid))
              : bookKey != null && nsfw(MediaNsfwTarget.book(bookKey)),
          progress: percent / 100,
          subtitle: _peekSubtitle(
            unit.collectionName == null ? null : unit.title,
            volume != null ? t.home_continue_volume(n: volume) : '$percent%',
          ),
          onOpen: () => unawaited(
            appModel.openMedia(
              ref: ref,
              mediaSource: item.getMediaSource(appModel: appModel),
              item: item,
            ),
          ),
        );
      case HomeContinueVideoUnit(:final VideoBookRow row):
        final DashboardVideoProgress p = dashboardVideoContinueProgress(
          completed: row.completedAt != null,
          positionMs: row.lastPositionMs,
          durationMs:
              specs[rootRegistry.localPathOrEmpty(row.videoPath)]?.durationMs,
          currentEpisode: row.currentEpisode,
          playlistEpisodeCount: playlistEpisodeCount(row.playlistJson),
          collectionEpisode: unit.collectionEpisode,
          collectionEpisodeCount: unit.collectionEpisodeCount,
        );
        final int? episode = p.episode;
        final int? percent = p.percent;
        final int? positionMs = p.positionMs;
        final int? cid = unit.collectionId;
        final ImageProvider? collectionCover = cid == null
            ? null
            : collectionCovers[cid];
        return AdaptiveNavPeekEntry(
          title: unit.displayTitle,
          cover:
              collectionCover ??
              localCover(
                MediaKind.video,
                rootRegistry.tryResolveNullable(row.coverPath),
              ),
          blurCover:
              nsfw(MediaNsfwTarget.video(row.bookUid)) ||
              (collectionCover != null &&
                  cid != null &&
                  nsfw(MediaNsfwTarget.collection(cid))),
          progress: p.fraction,
          subtitle: _peekSubtitle(
            unit.collectionName == null ? null : row.title,
            episode != null
                ? t.home_continue_episode(n: episode)
                : percent != null
                ? '$percent%'
                : (positionMs != null ? formatVideoPosition(positionMs) : null),
          ),
          onOpen: () {
            final BuildContext context = contextOf();
            if (!context.mounted) return;
            // 与首页卡同一条续播入口：合集成员带主合集 id（剧集面板 / 连播）。
            unawaited(
              openLocalVideoBook(
                context: context,
                repo: videoRepo,
                bookUid: row.bookUid,
                playlistCollectionId: membership
                    .primaryByEntry[MediaKind.video.compositeKey(row.bookUid)],
              ),
            );
          },
        );
      case HomeContinueGameUnit(:final GalgameEntry game):
        // 游戏卡切到游戏库（首页同样不直接启动游戏，BUG-1111）。
        return AdaptiveNavPeekEntry(
          title: unit.displayTitle,
          subtitle: unit.collectionName == null ? null : game.displayName,
          cover: localCover(MediaKind.game, game.coverPath),
          blurCover: nsfw(MediaNsfwTarget.game(game.id, adult: game.isNsfw)),
          onOpen: () => goToTab(HomeTab.games),
        );
      case HomeContinueRemoteUnit(:final RemoteContinueCandidate candidate):
        final String? url = candidate.coverUrl;
        return AdaptiveNavPeekEntry(
          title: unit.displayTitle,
          subtitle: _peekSubtitle(
            unit.collectionName == null ||
                    unit.collectionName == candidate.title
                ? null
                : candidate.title,
            remoteFeed.deviceName ?? t.home_remote_source,
          ),
          cover: url == null || url.isEmpty || remoteFetcher == null
              ? null
              : ResizeImage(
                  RemoteCoverImage(url, remoteFetcher, cacheKey: candidate.id),
                  width: kLocalCoverDecodePixelWidth,
                  allowUpscaling: false,
                ),
          // 远端条目不是本机可标 NSFW 的宿主。
          blurCover: false,
          progress: candidate.isVideo ? null : candidate.percent / 100,
          // 与首页远端卡同一落地：切到对应库页，远端占位卡在那里承接播放 / 下载。
          onOpen: () =>
              goToTab(candidate.isVideo ? HomeTab.video : HomeTab.books),
        );
      case HomeContinueServerUnit(:final ServerContinueCandidate candidate):
        final String? url = candidate.coverUrl;
        final RemoteCoverFetcher? fetcher = candidate.coverFetcher;
        return AdaptiveNavPeekEntry(
          title: unit.displayTitle,
          subtitle: _peekSubtitle(
            unit.collectionName == null ||
                    unit.collectionName == candidate.title
                ? null
                : candidate.title,
            candidate.serverName,
          ),
          cover: url == null || url.isEmpty
              ? null
              : fetcher != null
              ? RemoteCoverImage(
                  url,
                  fetcher,
                  cacheKey: candidate.coverCacheKey,
                )
              : AppCachedHttpImage(url, cacheKey: candidate.coverCacheKey),
          // 媒体服务器条目不是本机可标 NSFW 的宿主。
          blurCover: false,
          progress: candidate.progress,
          // 与首页服务器卡同一落地：媒体服务器起播，ABS 打开条目详情页。
          onOpen: () {
            final BuildContext context = contextOf();
            if (!context.mounted) return;
            unawaited(
              candidate.open(context).catchError((Object e, StackTrace stack) {
                ErrorLogService.instance.log(
                  'homeNavPeek.openServerContinue',
                  e,
                  stack,
                );
              }),
            );
          },
        );
    }
  }

  final HomeContinueUnit? resume = plan.resume;
  return AdaptiveNavPeekData(
    resume: resume == null ? null : entryOf(resume),
    recent: <AdaptiveNavPeekEntry>[
      for (final HomeContinueUnit u in plan.recent) entryOf(u),
    ],
  );
}

/// 音乐：「继续」= 正在播放的曲目（点了切到音乐库，播放条在那里）；没在播时
/// 是最近播放的那张专辑（点了从那首接着整张播）。「最近」= 其余最近播放过的
/// 专辑（同一张专辑只占一格，由最近播的那首代表）。
Future<AdaptiveNavPeekData> _loadMusic({
  required AppModel appModel,
  required VoidCallback openMusic,
  required VoidCallback onPlayed,
}) async {
  final FushiDatabase db = appModel.database;
  final NavPeekNsfwJudge nsfw = await NavPeekNsfwJudge.load(appModel);
  final MusicPlayerEngine engine = appModel.musicHost.musicSession.engine;
  final MediaVisibility lockVisibility = await MediaVisibility.load(db);
  final List<MusicTrackRow> played = <MusicTrackRow>[
    for (final MusicTrackRow t in await db.listRecentlyPlayedMusicTracks(
      limit: 30,
    ))
      if (t.albumUid == null || !lockVisibility.hidesMusicAlbum(t.albumUid!)) t,
  ];
  final Map<String, MusicAlbumRow?> albums = <String, MusicAlbumRow?>{};
  Future<MusicAlbumRow?> albumOf(String? uid) async {
    if (uid == null) return null;
    if (albums.containsKey(uid)) return albums[uid];
    return albums[uid] = await db.getMusicAlbum(uid);
  }

  Future<void> playFrom(MusicTrackRow track, MusicAlbumRow? album) async {
    final String? uid = track.albumUid;
    final List<MusicTrackRow> tracks = uid == null
        ? <MusicTrackRow>[track]
        : sortAlbumTracks(await db.listMusicTracks(albumUid: uid));
    final int index = tracks.indexWhere(
      (MusicTrackRow t) => t.trackUid == track.trackUid,
    );
    await engine.playQueue(
      <MusicPlayItem>[
        for (final MusicTrackRow t in tracks)
          musicPlayItemOf(
            t,
            album: album,
            trackPathOf: musicTrackPathsOf(tracks),
          ),
      ],
      startIndex: index < 0 ? 0 : index,
      context: uid == null ? MusicQueueContext.mixed : MusicQueueContext.album,
    );
    onPlayed();
  }

  Future<AdaptiveNavPeekEntry> entryOf(MusicTrackRow track) async {
    final MusicAlbumRow? album = await albumOf(track.albumUid);
    final _NavPeekMusicCover cover = await _musicCover(
      db,
      nsfw,
      track: track,
      album: album,
    );
    return AdaptiveNavPeekEntry(
      title: album?.title ?? track.title,
      cover: cover.image,
      blurCover: cover.blur,
      subtitle: album == null ? track.artistCredit : track.title,
      onOpen: () => unawaited(playFrom(track, album)),
    );
  }

  String unitKey(MusicTrackRow t) => t.albumUid ?? t.trackUid;
  final Set<String> seen = <String>{};
  final List<MusicTrackRow> units = <MusicTrackRow>[
    for (final MusicTrackRow t in played)
      if (seen.add(unitKey(t))) t,
  ];

  final MusicPlayItem? current = engine.current;
  AdaptiveNavPeekEntry? resume;
  if (current != null) {
    // 「继续」照播放条画：标题 / 副行 / 封面都取播放项本身。服务器、插件、
    // Apple Music 的曲目 uid 是合成的、不在曲库表里，不能先去表里查。
    ImageProvider? cover = musicCoverImageProvider(
      current.coverPath,
      embeddedFromPath: current.embeddedCoverPath,
    );
    bool blurCover = nsfw.music(
      albumUid: current.albumUid,
      coverPath: current.coverPath,
      embeddedFromPath: current.embeddedCoverPath,
    );
    if (cover == null) {
      // 播放项自己没有封面来源：按曲库那一行补上。
      final MusicTrackRow? track = await db.getMusicTrack(current.trackUid);
      if (track != null) {
        final _NavPeekMusicCover picked = await _musicCover(
          db,
          nsfw,
          track: track,
          album: await albumOf(track.albumUid),
        );
        cover = picked.image;
        blurCover = blurCover || picked.blur;
      }
    }
    resume = navPeekNowPlayingEntry(
      current,
      cover: cover,
      blurCover: blurCover,
      onOpen: openMusic,
    );
    final String playingKey = current.albumUid ?? current.trackUid;
    units.removeWhere((MusicTrackRow t) => unitKey(t) == playingKey);
  } else if (units.isNotEmpty) {
    resume = await entryOf(units.removeAt(0));
  }
  return AdaptiveNavPeekData(
    resume: resume,
    resumeLabel: current == null ? null : t.music_now_playing,
    recent: <AdaptiveNavPeekEntry>[
      for (final MusicTrackRow track in units.take(_kPeekRecentCount))
        await entryOf(track),
    ],
  );
}

/// 音乐速览的「正在播放」条目：与播放条同一份标题与副行
/// （[musicNowPlayingByline]），只看播放项本身，曲库表外的曲目同样有。
AdaptiveNavPeekEntry navPeekNowPlayingEntry(
  MusicPlayItem item, {
  required ImageProvider? cover,
  required bool blurCover,
  required VoidCallback onOpen,
}) {
  final String byline = musicNowPlayingByline(item);
  return AdaptiveNavPeekEntry(
    title: item.title,
    cover: cover,
    blurCover: blurCover,
    subtitle: byline.isEmpty ? null : byline,
    onOpen: onOpen,
  );
}

/// 音乐速览条目的封面与它的 NSFW 模糊判定（同一份图源一起算出来）。
typedef _NavPeekMusicCover = ({ImageProvider? image, bool blur});

/// 曲目 / 专辑封面，顺序与 `MusicCover` 一致：专辑目录封面（本地文件或服务器
/// 地址）→ 内嵌封面（专辑指定的那首，否则这首自己）→ null。模糊判定按专辑与
/// 选中的图源（与曲库封面 `MusicNsfwCover` 同口径）。
Future<_NavPeekMusicCover> _musicCover(
  FushiDatabase db,
  NavPeekNsfwJudge nsfw, {
  required MusicTrackRow track,
  required MusicAlbumRow? album,
}) async {
  final MusicCoverSource pick = await loadMusicCoverSource(
    db,
    track: track,
    album: album,
  );
  return (
    image: await _musicCoverImage(pick),
    blur: nsfw.music(
      albumUid: track.albumUid,
      coverPath: pick.coverPath,
      embeddedFromPath: pick.embeddedFromPath,
    ),
  );
}

Future<ImageProvider?> _musicCoverImage(MusicCoverSource pick) async {
  final String? file = pick.coverPath;
  if (file != null) {
    if (file.startsWith('http://') || file.startsWith('https://')) {
      return AppHttpImage(file);
    }
    if (File(file).existsSync()) return resizedFileImage(File(file));
  }
  final String? embeddedPath = pick.embeddedFromPath;
  if (embeddedPath == null) return null;
  final Uint8List? bytes = await MusicEmbeddedCoverCache.instance.load(
    embeddedPath,
  );
  return bytes == null ? null : MemoryImage(bytes);
}

/// 查词：最近查过的词（点了直接在查词页查这个词，与悬浮字幕点词同一条显式查词
/// 路径）。还没查过词时列已装的词典，点了打开查词页。
Future<AdaptiveNavPeekData> _loadDictionary({
  required AppModel appModel,
  required VoidCallback openDictionary,
}) async {
  // 冷启动后历史在后台装载，落定前读到的空表不代表「没查过词」。
  await appModel.dictRepo.dictionaryHistoryLoaded;
  final List<DictionarySearchResult> history =
      appModel.dictRepo.dictionaryHistory;
  if (history.isNotEmpty) {
    final Set<String> seen = <String>{};
    final List<DictionarySearchResult> latest = <DictionarySearchResult>[
      for (final DictionarySearchResult r in history.reversed)
        if (seen.add(r.searchTerm)) r,
    ];
    return AdaptiveNavPeekData(
      listLayout: true,
      recentLabel: t.lookup_history_title,
      recent: <AdaptiveNavPeekEntry>[
        for (final DictionarySearchResult r in latest.take(_kPeekListCount))
          AdaptiveNavPeekEntry.noCover(
            title: r.searchTerm,
            icon: FushiIcons.history,
            subtitle: switch (r.entries.firstOrNull?.reading) {
              final String reading
                  when reading.isNotEmpty && reading != r.searchTerm =>
                reading,
              _ => null,
            },
            onOpen: () {
              DesktopLookupService.instance.triggerLookup(r.searchTerm);
              appModel.requestHomeDictionaryTab();
            },
          ),
      ],
    );
  }
  final Map<String, String> names = appModel.dictRepo.displayNameOverrides;
  return AdaptiveNavPeekData(
    listLayout: true,
    recentLabel: t.nav_peek_dictionaries,
    recent: <AdaptiveNavPeekEntry>[
      for (final Dictionary d
          in appModel.dictRepo.termDictionaries
              .where((Dictionary d) => !d.isTermHidden)
              .take(_kPeekListCount))
        AdaptiveNavPeekEntry.noCover(
          title: names[d.name] ?? d.name,
          onOpen: openDictionary,
        ),
    ],
  );
}

/// 网页：「继续」= 上次的标签页会话（点了打开浏览器按会话恢复、落在上次的前台
/// 标签上——不是再开一个同地址的新标签）；「最近」= 浏览历史。
Future<AdaptiveNavPeekData> _loadWeb({
  required WidgetRef ref,
  required AppModel appModel,
  required BuildContext Function() contextOf,
}) async {
  final WebBrowserStore store = ref.read(webBrowserStoreProvider);
  final WebBrowserSession? session = webBrowserRestoreTabs(appModel.prefsRepo)
      ? await store.loadSession()
      : null;
  final List<WebBrowserSessionTab> tabs =
      session?.tabs ?? const <WebBrowserSessionTab>[];
  final WebBrowserSessionTab? active =
      tabs
          .where((WebBrowserSessionTab e) => e.id == session?.activeTabId)
          .firstOrNull ??
      tabs.firstOrNull;
  String titleOf(String title, Uri url) =>
      title.trim().isNotEmpty ? title.trim() : url.host;
  final Set<String> seen = <String>{?active?.url.toString()};
  final List<WebBrowserHistoryEntry> history = <WebBrowserHistoryEntry>[
    for (final WebBrowserHistoryEntry h in await store.history(limit: 20))
      if (seen.add(h.url.toString())) h,
  ];
  return AdaptiveNavPeekData(
    listLayout: true,
    recentLabel: t.web_browser_history_title,
    resume: active == null
        ? null
        : AdaptiveNavPeekEntry.noCover(
            title: titleOf(active.title, active.url),
            icon: FushiIcons.tab,
            subtitle: active.url.host,
            onOpen: () {
              final BuildContext context = contextOf();
              if (!context.mounted) return;
              unawaited(
                Navigator.of(
                  context,
                ).push<void>(fushiWebBrowserRoute(context, '')),
              );
            },
          ),
    recent: <AdaptiveNavPeekEntry>[
      for (final WebBrowserHistoryEntry h in history.take(_kPeekListCount))
        AdaptiveNavPeekEntry.noCover(
          title: titleOf(h.title, h.url),
          icon: FushiIcons.history,
          subtitle: h.url.host,
          onOpen: () {
            final BuildContext context = contextOf();
            if (!context.mounted) return;
            unawaited(openFushiWebBrowser(context, h.url));
          },
        ),
    ],
  );
}

/// 设置：最近打开的一级分类（设备本地记录）；还没打开过时列前几个分类。点了
/// 切到设置并打开该分类。
Future<AdaptiveNavPeekData> _loadSettings({
  required WidgetRef ref,
  required AppModel appModel,
  required BuildContext Function() contextOf,
  required VoidCallback openSettings,
}) async {
  final BuildContext context = contextOf();
  if (!context.mounted) return const AdaptiveNavPeekData();
  final SettingsContext settingsContext = SettingsContext(
    context: context,
    ref: ref,
    readerSource: ReaderFushiSource.instance,
    refresh: () {},
  );
  final List<SettingsDestination> visible = buildSettingsSchema(
    settingsContext,
  ).where((SettingsDestination d) => d.isVisible(settingsContext)).toList();
  final Map<SettingsDestinationId, SettingsDestination> byId =
      <SettingsDestinationId, SettingsDestination>{
        for (final SettingsDestination d in visible) d.id: d,
      };
  final List<SettingsDestination> recent = <SettingsDestination>[
    for (final SettingsDestinationId id in readSettingsRecentDestinations(
      appModel.prefsRepo,
    ))
      ?byId[id],
  ];
  final List<SettingsDestination> shown = (recent.isEmpty ? visible : recent)
      .take(_kPeekListCount)
      .toList();
  return AdaptiveNavPeekData(
    listLayout: true,
    recentLabel: recent.isEmpty ? t.nav_peek_categories : null,
    recent: <AdaptiveNavPeekEntry>[
      for (final SettingsDestination d in shown)
        AdaptiveNavPeekEntry.noCover(
          title: d.title,
          icon: d.icon,
          onOpen: () {
            openSettings();
            settingsDestinationRequest.value = d.id;
          },
        ),
    ],
  );
}
