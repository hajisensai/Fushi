/// 缓存的同步根 / 书文件夹定位符在远端已不存在时的作废与重新解析（BUG-2169）。
///
/// 定位符会跨轮、跨进程留着（内存里一份，[SyncRepository] 按通道落盘一份）。别的设备或
/// 网盘网页端删掉那个文件夹之后，它在两处都是陈旧的：只清内存，下一次恢复又从磁盘读回
/// 同一个旧值。所以作废一律两处一起做，且只在后端明确回「不存在」（[SyncNotFoundError]）
/// 时才做——网络故障不是文件夹没了，不能因此让每本书都重新找一遍文件夹。
library;

import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';

/// 作废一本书的文件夹定位符 [folderId]，其余书的映射不动。
Future<void> forgetBookFolder(
  SyncBackend backend,
  SyncRepository repo,
  String folderId,
) async {
  backend.evictFolderId(folderId);
  await repo.setFolderCache(
    syncChannelScopeOf(backend),
    backend.cachedFolderIds,
  );
}

/// 作废同步根。书文件夹都在它下面，跟着一起作废。
Future<void> forgetSyncRoot(SyncBackend backend, SyncRepository repo) async {
  final String? root = backend.cachedRootFolderId;
  if (root != null) backend.evictFolderId(root);
  await _forgetFolders(backend, repo);
}

/// 作废所有书文件夹，以及落盘的根与映射（换了根，磁盘上那份整个都旧了）。
Future<void> _forgetFolders(SyncBackend backend, SyncRepository repo) async {
  for (final String id in backend.cachedFolderIds.values.toSet()) {
    backend.evictFolderId(id);
  }
  await repo.clearFolderCache(syncChannelScopeOf(backend));
}

/// 每轮同步开头用：不信上一轮留在内存里的根，按名重新找（没有就建）。一轮只多一次请求，
/// 换来的是「两轮之间根被删 / 被换掉」不会让这一轮的每个阶段都打向旧根。
Future<String> refreshSyncRoot(SyncBackend backend, SyncRepository repo) async {
  final String? before = backend.cachedRootFolderId;
  if (before == null) return backend.findOrCreateRootFolder();
  backend.evictFolderId(before);
  final String root = await backend.findOrCreateRootFolder();
  if (backend.cachedRootFolderId != before) await _forgetFolders(backend, repo);
  return root;
}

/// 用同步根跑 [op]。根来自缓存、而远端已没有它时，作废后按名重新解析，再跑一次；
/// 刚解析出来的根仍回「不存在」就照常抛出。
Future<T> withSyncRoot<T>(
  SyncBackend backend,
  SyncRepository repo,
  Future<T> Function(String rootFolderId) op,
) async {
  final String? cached = backend.cachedRootFolderId;
  final String root = cached ?? await backend.findOrCreateRootFolder();
  try {
    return await op(root);
  } on SyncNotFoundError {
    if (cached == null) rethrow;
  }
  await forgetSyncRoot(backend, repo);
  return op(await backend.findOrCreateRootFolder());
}

/// 用一本书的文件夹跑 [op]，陈旧时的处理与 [withSyncRoot] 相同（只作废这一本）。
Future<T> withBookFolder<T>(
  SyncBackend backend,
  SyncRepository repo, {
  required String bookTitle,
  required String rootFolderId,
  required Future<T> Function(String folderId) op,
}) async {
  final bool cached = backend.cachedFolderIds.containsKey(
    sanitizeTtuFilename(bookTitle),
  );
  Future<String> ensure() => backend.ensureBookFolder(
    bookTitle: bookTitle,
    rootFolderId: rootFolderId,
  );
  final String folderId = await ensure();
  try {
    return await op(folderId);
  } on SyncNotFoundError {
    if (!cached) rethrow;
  }
  await forgetBookFolder(backend, repo, folderId);
  return op(await ensure());
}
