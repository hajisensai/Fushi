import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart' show MangaOnlineSourceRow;

import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_backends.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi/src/media/video/online/anime_source_detail_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';

/// 生产：视频 Mihon 运行时上已启用的 Aniyomi 源（与浏览页同一份「已启用」口径
/// [enabledMangaOnlineSources]），命中点进 [AnimeSourceDetailPage]。
Future<List<VideoAcquisitionSearchTarget>> mihonAnimeAcquisitionTargets(
  MihonManager manager,
) async {
  // 只等本地就绪段（建目录 + 读库，不发网络）：这里只要已装扩展里启用的来源，
  // 与在线漫画开章同一口径（MihonLibraryAdapter._context）。等完整 initialise()
  // 会陪着刷新扩展仓库目录——仓库多 / 连不上时以分钟计，找片就一直转圈。
  // 本地段后半（回收预览 / 暂存 APK）失败时来源可能已读出——有来源就照常搜；一个
  // 来源都没读出来又抛了，才如实当「整个渠道失败」报，而不是伪装成「没装扩展」。
  Object? initError;
  try {
    await manager.ensureLocalReady();
  } on Object catch (error) {
    initError = error;
  }
  final List<MangaOnlineSourceRow> rows = enabledMangaOnlineSources(manager);
  if (rows.isEmpty && initError != null) {
    throw VideoAcquisitionChannelFailure(initError);
  }
  return <VideoAcquisitionSearchTarget>[
    for (final MangaOnlineSourceRow row in rows)
      VideoAcquisitionSearchTarget(
        id: 'mihon:${row.extensionPackage}:${row.sourceId}',
        name: row.name,
        search: (String query) async {
          // 与源浏览页、AI 操作目录同一个取数会话：先取源的默认筛选再搜。
          final MihonSourceSession session = MihonSourceSession.forRow(
            manager,
            row,
          );
          await session.prepare();
          final MihonSourceContext context = session.context;
          final OnlineBrowsePageResult<MihonCatalogueEntry> page = await session
              .fetch(OnlineBrowseQuery.search(query), 1);
          return <VideoAcquisitionHit>[
            for (final MihonAnime anime
                in page.items.whereType<MihonAnime>().take(
                  kVideoAcquisitionPerSourceLimit,
                ))
              VideoAcquisitionHit(
                id: 'mihon:${row.extensionPackage}:${row.sourceId}:${anime.url}',
                title: anime.title,
                subtitle: row.name,
                meta: <String>[if (row.language.isNotEmpty) row.language],
                open: (BuildContext buildContext) =>
                    Navigator.of(buildContext).push<void>(
                      adaptivePageRoute<void>(
                        context: buildContext,
                        zoomFromCard: true,
                        builder: (_) => AnimeSourceDetailPage(
                          manager: manager,
                          sourceContext: context,
                          anime: anime,
                        ),
                      ),
                    ),
              ),
          ];
        },
      ),
  ];
}
