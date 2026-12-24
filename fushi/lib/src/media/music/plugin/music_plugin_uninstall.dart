import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';

import 'package:fushi/src/media/music/music_online_sources.dart';
import 'package:fushi/src/models/preferences_repository.dart';

/// 音乐域的管理器在带插件宿主的构建里就是 [LocalMusicPluginManager]（`MusicPluginFeature`
/// 建的那一份）：装 / 卸 / 启停这些只有本机宿主才有的操作从这里取。
LocalMusicPluginManager localMusicPluginManagerOf(MusicPluginManager manager) =>
    manager as LocalMusicPluginManager;

/// 卸载一个音乐插件（设置页「卸载」与控制通道 `music plugin-rm` 共用）：删包、插件存储与
/// 加密凭据，再清它在「来源」页的顺序与开关（停用不清：重新启用后还在原位）。[prefs] 为
/// null（偏好还没就绪）时只卸载。
Future<void> uninstallMusicPlugin(
  LocalMusicPluginManager manager,
  PreferencesRepository? prefs,
  String id,
) async {
  await manager.uninstall(id);
  if (prefs != null) {
    await forgetMusicOnlineSource(prefs, musicPluginSourceKey(id));
  }
}
