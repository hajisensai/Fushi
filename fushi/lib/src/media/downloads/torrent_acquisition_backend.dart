import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/manga/mihon/mihon_enabled_sources.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/online/anime_source_detail_page.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_aggregate_search_view.dart'
    show MediaServerSearchOutcome, searchMediaServerSession;
import 'package:fushi/src/pages/implementations/media_server/media_server_routes.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_session.dart';
import 'package:fushi/src/storage/storage_usage_service.dart'
    show formatStorageBytes;
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show MangaOnlineSourceRow;
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';

/// [registry] 里有没有会参与 [category] 这类作品查询的来源。与
/// [VideoResourceRegistry.search] 的选源口径相同（注册了 = 已启用的用户站点 /
/// Torznab，再按域归属 [videoResourceProviderApplies] 取交集）：没有适用这类作品
/// 的来源时，BT 渠道报「未配置」而不是「无结果」。
bool hasApplicableVideoResourceProvider(
  VideoResourceRegistry registry,
  VideoDiscoveryCategory? category,
) => registry.providers.any(
  (VideoResourceProvider provider) =>
      videoResourceProviderApplies(provider, category),
);

/// BT 渠道：只走 [VideoResourceRegistry] 的公共接口。面板预览前几条资源与总数，
/// 真正的挑选 / 落地 / 提交仍在现有资源搜索页（[openSearch]）里完成。
class TorrentAcquisitionBackend implements VideoAcquisitionChannelBackend {
  const TorrentAcquisitionBackend({
    required this.registry,
    required this.openSearch,
    required this.configure,
    this.previewLimit = 3,
  });

  final VideoResourceRegistry? Function() registry;
  final VideoAcquisitionOpen openSearch;
  final VideoAcquisitionOpen configure;
  final int previewLimit;

  @override
  VideoAcquisitionChannel get channel => VideoAcquisitionChannel.torrent;

  @override
  Future<VideoAcquisitionLookup> lookup(
    VideoMediaReference reference, {
    VideoAcquisitionProgress? onProgress,
  }) async {
    final VideoResourceRegistry? registry = this.registry();
    if (registry == null ||
        !hasApplicableVideoResourceProvider(
          registry,
          reference.discoveryCategory,
        )) {
      return VideoAcquisitionLookup.unconfigured(configure: configure);
    }
    final VideoResourceSearchResult result = await registry.search(
      VideoResourceSearchRequest(media: reference),
    );
    if (result.items.isEmpty &&
        result.successfulProviderCount == 0 &&
        result.failures.isNotEmpty) {
      throw result.failures.first;
    }
    return VideoAcquisitionLookup.hits(
      <VideoAcquisitionHit>[
        for (final VideoResourceCandidate candidate in result.items.take(
          previewLimit,
        ))
          VideoAcquisitionHit(
            id:
                '${persistedVideoResourceProviderId(candidate)}:'
                '${candidate.remoteId}',
            title: candidate.title,
            meta: <String>[
              if (candidate.sizeBytes case final int size when size > 0)
                formatStorageBytes(size),
              if (candidate.resolution case final String resolution) resolution,
              if (candidate.seeders > 0) '↑${candidate.seeders}',
            ],
          ),
      ],
      totalCount: result.items.length,
      failedSourceCount: result.sources
          .where((VideoResourceSourceReport report) => report.failed)
          .length,
      entry: openSearch,
    );
  }
}
