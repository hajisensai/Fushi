import 'dart:async';

import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_parser_rule.dart';
import 'package:fushi_engine/media/torrent/bt_site_probe.dart';
import 'package:fushi_engine/media/torrent/bt_site_providers.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:http/http.dart' as http;

/// 用户 BT 站的增删改 / 探测 / 测试搜索，挂在发现域服务上（改完要重建它的源注册表）。
extension BtSiteHost on DiscoveryHost {
  /// 增删改 / 启停 / 重新检测 BT 站后的统一写回口：落偏好 → 重建下载流水线
  /// 运行时（资源 provider 是构造期快照）→ 重建发现源注册表 → 唤醒因「没有
  /// 可用 BT 站」暂停的订阅（新站点下一次检查立刻接上，不等节流间隔）。
  Future<void> setBtSites(Iterable<BtSiteConfig> sites) async {
    await context.prefsRepo.setBtSites(sites);
    final DownloadCenterHost downloads = context.downloadCenter.full;
    await downloads.reloadVideoDownloadPipelineRuntime();
    await reloadDiscoverySources();
    final VideoDownloadSubscriptionService? subscriptions =
        downloads.videoDownloadSubscriptionService;
    if (subscriptions != null) {
      unawaited(
        subscriptions.wakeBtSiteMissingSubscriptions().catchError(
          (Object error, StackTrace stack) => ErrorLogService.instance.log(
            'AppModel.setBtSites.wake',
            error,
            stack,
          ),
        ),
      );
    }
  }

  /// 自动识别一个 BT 站地址是哪种站点（添加 / 重新检测）。失败抛
  /// [BtSiteProbeException]，界面只显示中性提示。给了 [parser]（用户导入的解析
  /// 规则）就不自动识别，改为按规则验证，[cookie] 随请求发给站点。
  Future<BtSiteProbeResult> detectBtSite(
    String url, {
    bool allowInsecureHttp = false,
    BtSiteParserRule? parser,
    String cookie = '',
  }) async {
    final http.Client client = await context.createDownloadHttpClient();
    try {
      return await probeBtSite(
        url,
        client: client,
        allowInsecureHttp: allowInsecureHttp,
        parser: parser,
        cookie: cookie,
      );
    } finally {
      client.close();
    }
  }

  /// 设置页「测试搜索」：用 [query] 在 [site] 上搜一次它生效的第一个视频域，返回
  /// 条数；失败抛 [ExternalProviderFailure]（或底层异常）。站点没有生效的视频域
  /// 时返回 null（只用于发现页的站点没有资源搜索可测）。
  Future<int?> testBtSiteSearch(
    BtSiteConfig site, {
    String query = 'test',
  }) async {
    final http.Client client = await context.createDownloadHttpClient();
    final VideoResourceProvider? provider = createBtSiteResourceProvider(
      site.copyWith(enabled: true),
      client,
    );
    if (provider == null) {
      // 没有 provider 接手 client，就没人会关它。
      client.close();
      return null;
    }
    try {
      final VideoDiscoveryCategory category = provider.categories.first;
      final ProviderBatchResult<VideoResourceCandidate> result = await provider
          .search(
            VideoResourceSearchRequest(
              query: query,
              media: VideoMediaReference(
                providerId: 'bt-site-test',
                mediaId: 'bt-site-test',
                mediaKind: category == VideoDiscoveryCategory.movie
                    ? VideoMetadataMediaKind.movie
                    : VideoMetadataMediaKind.tv,
                discoveryCategory: category,
                title: query,
              ),
              limit: 100,
            ),
          );
      if (result.isTotalFailure) throw result.failures.first;
      return result.items.length;
    } finally {
      provider.close();
    }
  }
}
