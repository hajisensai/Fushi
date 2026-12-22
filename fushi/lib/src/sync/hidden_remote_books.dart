import 'dart:convert';

import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/sync/interconnect_role.dart'
    show authenticatedInterconnectClient;
import 'package:fushi/src/sync/cloud_remote_book_client.dart';
import 'package:fushi/src/sync/own_library_remote_sources.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_utils.dart'
    show syncFolderIdEmbedsLegacyRoot;
import 'package:fushi/src/sync/hidden_remote_book.dart';

/// [hidden] 里是否有条目隐藏了这本远端书（书架过滤占位卡用）。
bool isRemoteBookHidden(
  List<HiddenRemoteBook> hidden, {
  required String sourceId,
  required String? sourceHost,
  required String remoteId,
}) => hidden.any(
  (HiddenRemoteBook h) =>
      h.hides(sourceId: sourceId, sourceHost: sourceHost, remoteId: remoteId),
);

/// 书架当前的远端书来源，按优先级排好：互联对端（开启且鉴权成功）与云盘备份后端
/// **并存**（拍板台 pr4581-remote-sources，与视频库同一条规则
/// [resolveOwnLibraryRemoteSources]）。此前是「有互联就只用互联，没有才回退云盘」，
/// 同时配了两边的人云盘上 host 没有的书在书架上看不到。书架与「已从本机移除的远端书」
/// 列表共用这一条判定；同一本书两边都有时由书架的合并层只留互联那条
/// （`mergeRemoteBookListings`）。
///
/// 一个来源解析失败（云盘建同步根时网络不通等）记进
/// [OwnLibraryRemoteSources.failures]，不连坐另一个来源。
///
/// [createRootFolder] = false 给只读查询用（「已从本机移除的远端书」列表核对书还在
/// 不在）：云盘同步根只用本会话已解析过的 / 上次同步落盘的那个，一个都没有就不出
/// 云盘来源，**不**去远端建目录、也不跑旧根改名迁移（BUG-3245：以前光是打开设置页
/// 就会在用户云盘上建出同步根）。
Future<OwnLibraryRemoteSources<RemoteBookClient>> resolveShelfRemoteBookSources(
  FushiDatabase database, {
  bool createRootFolder = true,
}) => resolveOwnLibraryRemoteSources<RemoteBookClient>(
  interconnect: () => resolveShelfInterconnectBookClient(database),
  cloud: () => resolveShelfCloudRemoteBookClient(
    database,
    createRootFolder: createRootFolder,
  ),
);

/// 书架的互联来源：互联开启且鉴权成功 → 互联对端，否则 null。
Future<RemoteBookClient?> resolveShelfInterconnectBookClient(
  FushiDatabase database,
) async {
  return authenticatedInterconnectClient(SyncRepository(database));
}

/// 书架的云盘来源：云备份通道开着、后端是文件箱且鉴权成功 → [CloudRemoteBookClient]，
/// 否则 null。[createRootFolder] 见 [resolveShelfRemoteBookSources]。
Future<RemoteBookClient?> resolveShelfCloudRemoteBookClient(
  FushiDatabase database, {
  bool createRootFolder = true,
}) async {
  final SyncRepository syncRepo = SyncRepository(database);
  // 云备份通道被用户关掉时不出云盘来源（与同步通道枚举同一判据）。
  if (!await syncRepo.isCloudSyncEnabled()) return null;
  final SyncBackendType type = await syncRepo.getBackendType();
  // 云备份通道的后端一定是文件箱；配置里若留着互联类型，这里没有云盘书可列。
  final SyncBackend? backend = fileStoreOf(resolveSyncBackend(type));
  if (backend == null) return null;
  if (!await backend.restoreAuth(syncRepo)) return null;
  final String? rootFolderId = createRootFolder
      ? await backend.findOrCreateRootFolder()
      : await _knownRootFolderId(syncRepo, backend);
  if (rootFolderId == null) return null;
  final String? account = await backend.currentEmail;
  final String? server = switch (type) {
    SyncBackendType.webDav => await syncRepo.getWebDavUrl(),
    SyncBackendType.ftp => jsonEncode([
      await syncRepo.getFtpHost(),
      await syncRepo.getFtpPort(),
    ]),
    SyncBackendType.sftp => jsonEncode([
      await syncRepo.getSftpHost(),
      await syncRepo.getSftpPort(),
    ]),
    _ => null,
  };
  return CloudRemoteBookClient(
    coverAccount: account == null || account.isEmpty
        ? null
        : jsonEncode([server, account]),
    backend: backend,
    backendType: type,
    rootFolderId: rootFolderId,
    database: database,
  );
}

/// 不碰远端就知道的同步根：本会话已解析过的，或上次同步落盘的（嵌着改名前旧根名的
/// 陈旧路径不算，与 `SyncFolderCache.restoreCache` 同一口径）。
Future<String?> _knownRootFolderId(
  SyncRepository syncRepo,
  SyncBackend backend,
) async {
  final String? cached = backend.cachedRootFolderId;
  if (cached != null) return cached;
  final String? persisted = await syncRepo.getRootFolderId(
    syncChannelScopeOf(backend),
  );
  if (persisted == null || syncFolderIdEmbedsLegacyRoot(persisted)) {
    return null;
  }
  return persisted;
}
