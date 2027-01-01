/// 账号 id → 已登录的 Jellyfin 接口实例，给不依附某个页面、要跨重新登录存活的使用者（书类进度
/// 同步、有声书在线播放）。
///
/// 每次都现查偏好里的服务器列表：重新登录 / 改地址后自动换成新会话，登出后取不到。取到的
/// 实例归本类管，调用方不关、也不长期拿着（播放中的音源每次请求现取）。
library;

import 'package:fushi_core/fushi_core.dart' show PrefsCore;

import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';

class JellyfinAccountApis {
  JellyfinAccountApis(
    this._prefs, {
    JellyfinApi Function(JellyfinServerConfig config)? build,
  }) : _build = build ?? _buildApi;

  final PrefsCore _prefs;
  final JellyfinApi Function(JellyfinServerConfig config) _build;
  final Map<String, ({String session, JellyfinApi api})> _apis =
      <String, ({String session, JellyfinApi api})>{};
  bool _closed = false;

  static JellyfinApi _buildApi(JellyfinServerConfig config) =>
      config.buildClient().api;

  /// 账号对应的服务器配置；已登出为 null。
  JellyfinServerConfig? configOf(String accountId) {
    for (final JellyfinServerConfig server
        in SyncRepository.decodeJellyfinServers(
          _prefs.rawOf(SyncRepository.mediaServersPrefKey),
        )) {
      if (server.userId == accountId) return server;
    }
    return null;
  }

  /// 账号此刻的接口实例；已登出 / 已关闭为 null。
  JellyfinApi? apiOf(String accountId) {
    if (_closed) return null;
    final JellyfinServerConfig? config = configOf(accountId);
    final ({String session, JellyfinApi api})? held = _apis[accountId];
    if (held != null && held.session == config?.sessionIdentity) {
      return held.api;
    }
    held?.api.close();
    _apis.remove(accountId);
    if (config == null) return null;
    final JellyfinApi api = _build(config);
    _apis[accountId] = (session: config.sessionIdentity, api: api);
    return api;
  }

  void close() {
    _closed = true;
    for (final ({String session, JellyfinApi api}) held in _apis.values) {
      held.api.close();
    }
    _apis.clear();
  }
}
