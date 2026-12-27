import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/anime_source_video_path.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/video/anime_source_book_spec.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/video/online/anime_source_library.dart';
import 'package:fushi/src/media/video/online/anime_source_video_client.dart';

/// 媒体库里的在线视频作品逐部重取集清单、补上新集（后台库更新探针用）。
///
/// 串行，单部失败只跳过这一部；每部补到的集交给 [onAdded]，返回总集数。
Future<int> refreshAnimeSourceLibraryWorks({
  required FushiDatabase database,
  required MihonManager manager,
  required Future<void> Function(String workTitle, List<RemoteVideoInfo> added)
  onAdded,
}) async {
  // 一部作品取一份规格（同扩展、同源、同作品 URL 即同一部）。
  final List<AnimeSourceBookSpec> works = <AnimeSourceBookSpec>[];
  for (final VideoBookRow row in await VideoLibraryProjection.of(
    database,
  ).rows()) {
    if (!isAnimeSourceVideoPath(
      rootRegistry.tryResolveNullable(row.videoPath),
    )) {
      continue;
    }
    final AnimeSourceBookSpec? spec = AnimeSourceBookSpec.tryParse(
      row.streamSpecJson,
    );
    if (spec == null || works.any(spec.sameWorkAs)) continue;
    works.add(spec);
  }
  if (works.isEmpty) return 0;
  // 只读库（不联网刷新仓库索引），与重开入库集同口径。
  await manager.reload();
  final AnimeSourceLibrary library = AnimeSourceLibrary(database: database);
  int total = 0;
  for (final AnimeSourceBookSpec spec in works) {
    AnimeSourceVideoClient? client;
    try {
      final MangaOnlineSourceRow? sourceRow = findEnabledMihonSource(
        manager,
        extensionPackage: spec.extensionPackage,
        sourceId: spec.sourceId,
      );
      // 扩展卸载 / 停用：这一部查不了，跳过（重开时播放页会给明确提示）。
      if (sourceRow == null) continue;
      final MihonSourceContext context = await manager.contextForSource(
        sourceRow,
      );
      final List<MihonEpisode> episodes = await manager.animeRuntime
          .getEpisodes(
            context.extension,
            context.source,
            spec.anime,
            preferences: context.preferences,
          );
      // 源返回空清单多半是源挂了 / 被拦：不当成「没有新集」以外的任何信号。
      if (episodes.isEmpty) continue;
      client = AnimeSourceVideoClient(
        manager: manager,
        context: context,
        anime: spec.anime,
        episodes: sortEpisodesForPlayback(episodes),
      );
      final List<RemoteVideoInfo> added = await library.addMissing(client);
      total += added.length;
      await onAdded(spec.anime.title, added);
    } on DatabaseWorkCancelledException {
      // 换库 / 关库（BUG-5387 审查遗留）：整轮停下，不当成这一部失败接着查下一部。
      rethrow;
    } on Object catch (error) {
      debugPrint('[video-library-update] ${spec.anime.title} failed: $error');
    } finally {
      client?.dispose();
    }
  }
  return total;
}
