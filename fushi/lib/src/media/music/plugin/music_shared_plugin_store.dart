import 'dart:typed_data';

import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';

import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 音乐 / 歌词插件（`LocalMusicPluginManager`，`<数据库目录>/music_plugins/`）。
final class MusicSharedPluginStore implements SharedPluginStore {
  const MusicSharedPluginStore(this._manager);

  final LocalMusicPluginManager _manager;

  @override
  String get kind => 'musicPlugin';

  @override
  Future<List<SharedPluginPackage>> installed() async => <SharedPluginPackage>[
    // 只共享本机真装着的包：经互联中继用的插件不在本机，没有包可给。
    for (final InstalledMusicPlugin p in (await _manager.listInstalled()).where(
      (InstalledMusicPlugin p) => !_manager.isLocked(p.id),
    ))
      if (p.info case final MusicPluginPackageInfo info)
        SharedPluginPackage(
          id: p.id,
          label: info.manifest.name,
          digest: info.digest,
          signer: info.signer,
        )
      else
        SharedPluginPackage.unavailable(id: p.id, label: p.id),
  ];

  @override
  Future<Uint8List?> exportPackage(String id) => _manager.exportPackage(id);

  @override
  Future<SharedPluginPackage> inspect(Uint8List zip) async {
    final MusicPluginPackageInfo info = await _manager.inspect(zip);
    return SharedPluginPackage(
      id: info.manifest.id,
      label: info.manifest.name,
      digest: info.digest,
      signer: info.signer,
    );
  }

  @override
  Future<void> install(Uint8List zip, String digest) async {
    await _manager.install(zip, digest);
  }

  @override
  Future<void> uninstall(String id) => _manager.uninstall(id);
}
