import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 用户添加的 BT 站展开的发现源（`StoreRestrictedCapability.externalDiscovery`）。
abstract interface class DiscoveryFeature {
  /// 用户 BT 站展开成的发现源。安装包不带任何站点。
  List<MediaDiscoverySource> btSiteSources({
    required PreferencesRepository prefs,
  });
}

final RestrictedSlot<DiscoveryFeature> discoveryFeature =
    RestrictedSlot<DiscoveryFeature>('discovery');
