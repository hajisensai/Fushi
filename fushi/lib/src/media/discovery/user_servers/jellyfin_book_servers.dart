/// 已登录的 Jellyfin 里，哪几台有书籍库。
///
/// 登录与服务器管理只有媒体服务器那一份（`SyncRepository` 的列表键，视频 / 音乐也读它）；
/// 这里不另存配置，只回答「它有没有书可看」。大多数人的 Jellyfin 只放视频：不先问就登记，
/// 书和漫画页会凭空多出一个点进去是空的来源。
///
/// 没有书籍库的不列；问不到（离线 / 登录失效）的照列——来源行会写明连不上并能重试，
/// 不能让一台有书的服务器因为暂时连不上就从界面上消失。名单在偏好键变化（登录 / 登出 /
/// 重新登录）、下次启动时重算；书 / 漫画页在场时回到前台也重问（[recheckOnResume]）：书籍库是在
/// 服务器那边建的，本机收不到通知。
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart' show PrefsCore;

/// 回到前台重问的最短间隔：桌面端每次切回窗口都算回到前台。
const Duration kJellyfinBookRecheckInterval = Duration(minutes: 1);

class JellyfinBookServers {
  JellyfinBookServers({
    required PrefsCore prefs,
    required void Function() onChanged,
    http.Client Function()? clientFactory,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _prefs = prefs,
       _onChanged = onChanged,
       _clientFactory = clientFactory {
    _prefs.addKeyListener(SyncRepository.mediaServersPrefKey, _schedule);
    _schedule();
  }

  final DateTime Function() _now;
  final PrefsCore _prefs;
  final void Function() _onChanged;
  final http.Client Function()? _clientFactory;

  /// sourceId → 上次问到的结论。[session] 变了（重新登录 / 改线路）才重问。
  final Map<String, ({String session, bool listed})> _answers =
      <String, ({String session, bool listed})>{};

  List<JellyfinServerConfig> _servers = const <JellyfinServerConfig>[];
  List<JellyfinServerConfig> _configured = const <JellyfinServerConfig>[];
  Future<void>? _rechecking;

  /// 上次把各台都问一遍的时刻。
  DateTime? _askedAllAt;
  bool _closed = false;

  /// 可以列出来的服务器，按用户添加顺序。
  List<JellyfinServerConfig> get servers => _servers;

  /// 偏好监听在写入的调用栈里触发，发现源注册表也在构造途中取本对象：都不能当场回调。
  void _schedule() => scheduleMicrotask(_refresh);

  /// 每台都再问一遍。这次问不到的沿用上次的结论；还在问就并进那一次。
  Future<void> recheck() => _rechecking ??= _refresh(
    again: true,
  ).whenComplete(() => _rechecking = null);

  /// 回到前台：离上次全部问过不到 [kJellyfinBookRecheckInterval] 就不问。
  Future<void> recheckOnResume() async {
    final DateTime? last = _askedAllAt;
    if (last != null &&
        _now().difference(last) < kJellyfinBookRecheckInterval) {
      return;
    }
    await recheck();
  }

  Future<void> _refresh({bool again = false}) async {
    if (_closed) return;
    // 第一次刷新手上没有答案，同样是各台都问。
    if (again || _askedAllAt == null) _askedAllAt = _now();
    final List<JellyfinServerConfig> configured =
        SyncRepository.decodeJellyfinServers(
          _prefs.rawOf(SyncRepository.mediaServersPrefKey),
        );
    final Set<String> ids = <String>{
      for (final JellyfinServerConfig s in configured) s.sourceId,
    };
    _configured = configured;
    _answers.removeWhere((String id, _) => !ids.contains(id));
    _publish();
    await Future.wait(<Future<void>>[
      for (final JellyfinServerConfig server in configured)
        if (again ||
            _answers[server.sourceId]?.session != server.sessionIdentity)
          _ask(server),
    ]);
  }

  Future<void> _ask(JellyfinServerConfig server) async {
    final String session = server.sessionIdentity;
    final bool? hasBooks = await _hasBooks(server);
    // 问的途中登出 / 重新登录了：答案属于上一个会话。
    if (_closed || !_configured.any((s) => s.sessionIdentity == session)) {
      return;
    }
    final ({String session, bool listed})? last = _answers[server.sourceId];
    _answers[server.sourceId] = (
      session: session,
      listed: hasBooks ?? (last?.session != session || last!.listed),
    );
    _publish();
  }

  void _publish() {
    final List<JellyfinServerConfig> next = <JellyfinServerConfig>[
      for (final JellyfinServerConfig s in _configured)
        if (_answers[s.sourceId]?.listed ?? false) s,
    ];
    final bool changed =
        next.map((JellyfinServerConfig s) => s.sessionIdentity).join('\n') !=
        _servers.map((JellyfinServerConfig s) => s.sessionIdentity).join('\n');
    _servers = List<JellyfinServerConfig>.unmodifiable(next);
    if (changed) _onChanged();
  }

  /// 问不到返回 null。
  Future<bool?> _hasBooks(JellyfinServerConfig server) async {
    final JellyfinApi api = server
        .buildClient(httpClient: _clientFactory?.call())
        .api;
    try {
      return (await api.views(
        server.userId,
      )).any((JellyfinLibraryView view) => view.isBooks);
    } on Object {
      return null;
    } finally {
      api.close();
    }
  }

  void close() {
    _closed = true;
    _prefs.removeKeyListener(SyncRepository.mediaServersPrefKey, _schedule);
  }
}
