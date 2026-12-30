import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/bt_site_preferences.dart';
import 'package:fushi/src/media/discovery/sources/nyaa_discovery_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_body_bt_sites.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_video_discovery_routes.dart';
import 'package:fushi/src/pages/implementations/bt_site_settings_section.dart';
import 'package:fushi/src/restricted/bt_site_settings_feature.dart';
import 'package:fushi/src/restricted/discovery_feature.dart';
import 'package:fushi/src/restricted/video_discovery_ops_feature.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/torrent/bt_site_config.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';
import 'package:flutter/widgets.dart';

/// 用户 BT 站展开的发现源、BT 站设置、视频发现「搜资源 → 入队」的操作。
void installDiscoveryFeature() {
  discoveryFeature.install(const _DiscoveryFeature());
  btSiteSettingsFeature.install(const _BtSiteSettingsFeature());
  videoDiscoveryOps.install(buildVideoDiscoveryOps);
}

final class _DiscoveryFeature implements DiscoveryFeature {
  const _DiscoveryFeature();

  @override
  List<MediaDiscoverySource> btSiteSources({
    required PreferencesRepository prefs,
  }) => <MediaDiscoverySource>[
    // 用户添加的 BT 站：Nyaa 式站点按各自生效的发现域展开成发现源（一条
    // 配置 = 一个源实例，停用的不登记，同 OPDS / AList 自配源）。没有内置站。
    ...nyaaDiscoverySourcesForBtSites(
      prefs.btSites,
      // 每次请求按当前偏好取：源实例常驻，偏好可随时改。
      qualityFilter: () =>
          NyaaQualityFilter.fromIndex(prefs.discoveryNyaaQualityFilter),
    ),
  ];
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
