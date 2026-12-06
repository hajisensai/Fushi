import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/cloud_remote_video_client.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/jellyfin_library_scope.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

/// 当前可用的远端视频来源，按优先级排好（TODO-2119 / 反馈 k5Ey2AglAf / 拍板台
/// pr4581-remote-sources）。只解析来源、不取清单。
///
/// 三个来源**并存**，能用的全部列出：
///  * **本机库的远端**：互联 host live 库与云盘目录各自独立解析、同时可用
///    （[resolveOwnLibraryRemoteSources]，与书架 `resolveShelfRemoteBookSources`
///    同一条规则）。此前是「有互联就只用互联，没有才回退云盘」，同时配了两边的人
///    云盘上 host 没有的视频在视频库里看不到。
///  * **媒体服务器**（Jellyfin / Emby）：开了「显示在视频库」（`jellyfin_show_in_library`）
///    就混入。
///
/// 优先级：互联 > 媒体服务器 > 云盘（互联能流播 / 续传 / 跨端断点，云盘只能整片下载
/// 或按块流播）。调用方把各来源的清单按返回顺序合并（`mergeRemoteVideoListings`：
/// 同一 id 只留优先级最高的来源那一条），每条视频按归属来源开播 / 下载 / 取封面；
/// 跨来源合集的连播按成员各自的来源取流（`openRemoteVideoStream` 的 `memberClients`）。
///
/// 这条规则只写在这里：视频库页的取数 / 打开合集与「同一作品」卡片的远端海报
/// 都经它，不会出现「库页认 Jellyfin、别处认云盘」的分叉。
///
/// [interconnect] / [jellyfin] / [cloud] 是测试注入点（`HomeVideoPage` 的
/// widget 钩子原样转进来），缺省走生产解析。Jellyfin 的混排闸门
/// （`jellyfin_show_in_library`，B4）放在注入点**之前**：注入的 client 同样过闸，
/// 闸门测试测的才是真判据。
Future<List<RemoteVideoSource>> resolveRemoteVideoSources({
  required PreferencesRepository prefs,
  required FushiDatabase database,
  Future<RemoteVideoClient?> Function()? interconnect,
  Future<JellyfinVideoClient?> Function()? jellyfin,
  Future<CloudRemoteVideoClient?> Function()? cloud,
}) async {
  // 各来源互不依赖，并行解析（各自要做一次鉴权恢复）。
  final Future<OwnLibraryRemoteSources<RemoteVideoSource>> ownFuture =
      resolveOwnLibraryRemoteSources<RemoteVideoSource>(
        interconnect:
            interconnect ??
            () => resolveInterconnectVideoClient(database: database),
        cloud: cloud ?? () => resolveCloudRemoteVideoClient(database: database),
      );
  final Future<JellyfinVideoClient?> serverFuture = !prefs.jellyfinShowInLibrary
      ? Future<JellyfinVideoClient?>.value()
      : jellyfin != null
      ? jellyfin()
      : resolveJellyfinLibraryClient(
          prefs: prefs,
          syncRepo: SyncRepository(database),
        );
  // ownFuture 自身不抛（各来源的错误收进 failures），先等可能抛错的 serverFuture。
  final RemoteVideoSource? server = await serverFuture;
  // 视频侧两个来源的解析都只读本机配置（不发网络请求），抛错即真异常：原样抛出。
  final List<RemoteVideoSource> own = (await ownFuture).sourcesOrThrow();
  // 优先级：互联 > 媒体服务器 > 云盘。own 已按互联 > 云盘排好，媒体服务器插在
  // 互联（live 流）之后、其它（云盘目录）之前。
  return <RemoteVideoSource>[
    for (final RemoteVideoSource s in own)
      if (s is RemoteVideoClient) s,
    ?server,
    for (final RemoteVideoSource s in own)
      if (s is! RemoteVideoClient) s,
  ];
}

/// 视频库可见的远端来源：「显示远端条目」（`show_remote_entries`）关着时为空。
///
/// 视频库页在取数与打开合集前用同一个开关挡住远端来源；库页以外要远端视频的地方
/// （「同一作品」卡片的远端海报）经这里，关掉远端条目的用户不会在别处又看到远端内容。
Future<List<RemoteVideoSource>> resolveVisibleRemoteVideoSources({
  required PreferencesRepository prefs,
  required FushiDatabase database,
}) async {
  if (!prefs.showRemoteEntries) return const <RemoteVideoSource>[];
  return resolveRemoteVideoSources(prefs: prefs, database: database);
}

/// 互联分支：互联开关开着且已配对（能恢复鉴权）时出它的 live 库，否则 null。
///
/// 互联已从 backendType 解耦成独立开关，可与云备份并存；关着时 null。
Future<RemoteVideoClient?> resolveInterconnectVideoClient({
  required FushiDatabase database,
}) async {
  final SyncRepository syncRepo = SyncRepository(database);
  if (!await syncRepo.isInterconnectEnabled()) return null;
  final InterconnectSyncBackend backend = InterconnectSyncBackend.instance;
  if (!await backend.restoreAuth(syncRepo)) return null;
  return backend;
}

/// 云盘分支（多端库联合视图 §2.2/§2.6）：把 `resolveSyncBackend` 的产物（含解混淆
/// 装饰层）包进 [CloudRemoteVideoClient]，读 `__videos__/videos.json` 目录清单。
/// 与书侧云分支同范式；互联后端（fushiServer）走 [resolveInterconnectVideoClient]，
/// 这里只对云盘后端出 client。云备份关掉 / 鉴权失败 / 无后端时 null。
Future<CloudRemoteVideoClient?> resolveCloudRemoteVideoClient({
  required FushiDatabase database,
}) async {
  final SyncRepository syncRepo = SyncRepository(database);
  // 云备份通道被用户关掉：不读云盘视频目录（与同步通道枚举同一判据）。
  if (!await syncRepo.isCloudSyncEnabled()) return null;
  final SyncBackendType type = await syncRepo.getBackendType();
  if (type == SyncBackendType.fushiServer) return null;
  final SyncRemote backend = resolveSyncBackend(type);
  if (!await backend.restoreAuth(syncRepo)) return null;
  return CloudRemoteVideoClient(backend: backend, backendType: type);
}
