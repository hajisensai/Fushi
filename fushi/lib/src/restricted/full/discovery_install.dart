import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/media/discovery/sources/core_audio_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/nyaa_discovery_source.dart';
import 'package:fushi/src/media/discovery/sources/shinnku_discovery_source.dart';
import 'package:fushi/src/media/discovery/user_servers/alist_discovery_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/ops/ctl_settings_body_bt_sites.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_video_discovery_routes.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_section.dart';
import 'package:fushi/src/restricted/bt_site_settings_feature.dart';
import 'package:fushi/src/restricted/discovery_feature.dart';
import 'package:fushi/src/restricted/video_discovery_ops_feature.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/bt_site_legacy_migration.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

/// 内置 / 预置发现源、用户 BT 站、视频发现「搜资源 → 入队」的操作。
void installDiscoveryFeature() {
  discoveryFeature.install(const _DiscoveryFeature());
  btSiteSettingsFeature.install(const _BtSiteSettingsFeature());
  videoDiscoveryOps.install(buildVideoDiscoveryOps);
}

final class _DiscoveryFeature implements DiscoveryFeature {
  const _DiscoveryFeature();

  @override
  List<MediaDiscoverySource> builtInSources({
    required PreferencesRepository prefs,
    required Future<http.Client> Function() httpClientFactory,
  }) => <MediaDiscoverySource>[
    CoreAudioDiscoverySource(httpClientFactory: httpClientFactory),
    // 用户添加的 BT 站：Nyaa 式站点按各自生效的发现域展开成发现源（一条
    // 配置 = 一个源实例，停用的不登记，同 OPDS / AList 自配源）。没有内置站。
    ...nyaaDiscoverySourcesForBtSites(
      prefs.btSites,
      // 每次请求按当前偏好取：源实例常驻，偏好可随时改。
      qualityFilter: () =>
          NyaaQualityFilter.fromIndex(prefs.discoveryNyaaQualityFilter),
    ),
    AListDiscoverySource(
      id: 'alist-erogame',
      displayName: 'erogame.space',
      priority: 20,
      baseUrl: 'https://alist.erogame.space',
      kinds: const <DiscoveryMediaKind>{DiscoveryMediaKind.game},
    ),
    ShinnkuDiscoverySource(),
  ];

  /// 旧内置 BT 站的一次性升级迁移（判据与规则见引擎 `bt_site_legacy_migration.dart`）。
  ///
  /// 老用户信号：首页首帧写的 `first_time_setup` / 新手引导写的 `onboarding_completed`
  /// 已落过盘（与 [PreferencesRepository.settleSrsMiningTargetInstallDefault] 同一判据；
  /// 本方法先于首页跑，全新安装此时两者都不存在），或旧内置源的启停偏好、订阅 / 任务
  /// 上引用旧内置 provider id 的数据。iOS 上旧版从没有发现源 / 下载中心，对应的站点不迁。
  @override
  Future<void> settleLegacyBuiltinBtSites({
    required PreferencesRepository prefs,
    required FushiDatabase database,
  }) async {
    // 偏好在 try 外读：下面的 catch 只兜迁移本身的失败，不兜「偏好没装载」。
    bool stored(String key) => prefs.getPref(key, defaultValue: null) != null;
    final bool existingInstall =
        stored('first_time_setup') || stored('onboarding_completed');
    try {
      await runLegacyBuiltinBtSitesMigration(
        prefs,
        existingInstall: existingInstall,
        usage: await scanLegacyBtSourceUsage(database),
        hostHadDiscoverySources:
            StoreRestrictedCapability.externalDiscovery.isAvailable,
        hostHadResourceSearch: StoreRestrictedCapability.downloads.isAvailable,
        onDecodeError: (Object error, StackTrace stack) => ErrorLogService
            .instance
            .log('AppModel.settleLegacyBuiltinBtSites.decode', error, stack),
      );
    } on Object catch (error, stack) {
      // 迁移失败不能拖垮启动；标记没写，下次启动重试。
      ErrorLogService.instance.log(
        'AppModel.settleLegacyBuiltinBtSites',
        error,
        stack,
      );
    }
  }
}

final class _BtSiteSettingsFeature implements BtSiteSettingsFeature {
  const _BtSiteSettingsFeature();

  @override
  String status(SettingsContext context) {
    final List<BtSiteConfig> sites = context.appModel.prefsRepo.btSites;
    if (sites.isEmpty) return t.settings_service_not_configured;
    return sites.any((BtSiteConfig site) => site.enabled)
        ? t.settings_service_configured
        : t.settings_service_disabled;
  }

  @override
  Widget body(SettingsContext context) => const BtSiteSettingsSection();

  @override
  CtlBodyPage ctlPage() => buildCtlBtSitesPage();
}
