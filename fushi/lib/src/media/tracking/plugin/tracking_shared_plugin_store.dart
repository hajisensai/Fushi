import 'dart:typed_data';

import 'package:fushi/src/media/tracking/plugin/tracking_plugin_manager.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_models.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 追踪插件（`TrackingPluginManager`，`<数据库目录>/tracking_plugins/`）。随 app 自带的
/// Bangumi（内置）与 AniList / MangaBaka（预装）标为 bundled。
final class TrackingSharedPluginStore implements SharedPluginStore {
  const TrackingSharedPluginStore(this._manager);

  final TrackingPluginManager _manager;

  @override
  String get kind => 'trackingPlugin';

  @override
  Future<List<SharedPluginPackage>> installed() async => <SharedPluginPackage>[
    for (final InstalledTrackingPlugin p in await _manager.list())
      if (p.info case final TrackingPluginInfo info)
        SharedPluginPackage(
          id: p.id,
          label: info.name,
          digest: info.digest,
          signer: info.signer,
          bundled:
              p.builtIn ||
              p.included ||
              _manager.isBundled(p.id) ||
              _manager.isIncluded(p.id),
        )
      else if (!p.builtIn &&
          !p.included &&
          !_manager.isBundled(p.id) &&
          !_manager.isIncluded(p.id))
        SharedPluginPackage.unavailable(id: p.id, label: p.id),
  ];

  @override
  Future<Uint8List?> exportPackage(String id) => _manager.exportPackage(id);

  @override
  Future<SharedPluginPackage> inspect(Uint8List zip) async {
    final TrackingPluginInfo info = await _manager.inspect(zip);
    return SharedPluginPackage(
      id: info.id,
      label: info.name,
      digest: info.digest,
      signer: info.signer,
      bundled: _manager.isBundled(info.id) || _manager.isIncluded(info.id),
    );
  }

  @override
  Future<void> install(Uint8List zip, String digest) async {
    await _manager.install(zip, digest);
  }

  @override
  Future<void> uninstall(String id) => _manager.uninstall(id);
}
