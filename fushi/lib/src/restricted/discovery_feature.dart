import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;

/// 内置 / 预置发现源与用户 BT 站（`StoreRestrictedCapability.externalDiscovery`）。
abstract interface class DiscoveryFeature {
  /// 发现源注册表里除用户自配服务器以外的源。
  List<MediaDiscoverySource> builtInSources({
    required PreferencesRepository prefs,
    required Future<http.Client> Function() httpClientFactory,
  });

  /// 旧内置 BT 站的一次性升级迁移；失败记日志、不抛。
  Future<void> settleLegacyBuiltinBtSites({
    required PreferencesRepository prefs,
    required FushiDatabase database,
  });
}

final RestrictedSlot<DiscoveryFeature> discoveryFeature =
    RestrictedSlot<DiscoveryFeature>('discovery');
