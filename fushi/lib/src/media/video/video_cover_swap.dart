/// 可撤销地换一集视频的封面。
///
/// 封面落在固定文件名上（`video_covers/<uid>.jpg`），换封面就是同路径覆盖，旧封面若在别的
/// 受管路径上也会随指针改写被回收——只记旧路径放不回来，所以先把旧文件的字节备份一份。
library;

import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/metadata/undo_backup_retention.dart';

/// 备份保留时长（与其余撤销备份一致）。
const Duration kVideoCoverBackupRetention = Duration(days: 30);

/// 撤销一次 [swapVideoCover] 的结果。
enum VideoCoverRevert {
  /// 封面引用、文件与来源标记都放回。
  done,

  /// 封面之后又被换过 / 清掉，或条目已不在：什么都没动。
  superseded,

  /// 旧封面的备份已不在（超过 [kVideoCoverBackupRetention] 或被清掉）：什么都没动。
  backupMissing,
}

/// 用 [pickedPath] 的图当 [bookUid] 的封面（[MediaCoverService.applyVideoCoverManual]），
/// 返回撤销凭据（可 JSON 编码）。读旧值、备份与写入在同一把封面锁里，中间不会插进别的
/// 写入。维护占用抛 [VideoScrapeMaintenanceActiveError]。
Future<Map<String, Object?>> swapVideoCover({
  required VideoBookRepository repo,
  required String bookUid,
  required String pickedPath,
  required Directory backupDirectory,
}) => _underCoverLock(() async {
  final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
  final StoredPath? before = (await repo.getByBookUid(bookUid))?.coverPath;
  final CoverMeta? meta = await store.getFresh(bookUid);
  final String? oldPath = rootRegistry.tryResolveNullable(before);
  String? backup;
  String? backupSha;
  if (oldPath != null && File(oldPath).existsSync()) {
    await backupDirectory.create(recursive: true);
    final DateTime now = DateTime.now();
    await pruneUndoBackups(
      backupDirectory,
      cutoff: now.subtract(kVideoCoverBackupRetention),
      logTag: 'video.coverBackup',
    );
    // 换封面会覆盖原件：备份先落盘，断电也留得住一份。
    final File copy = await copyFileToDisk(
      File(oldPath),
      p.join(
        backupDirectory.path,
        '${now.microsecondsSinceEpoch}_${p.basename(oldPath)}',
      ),
    );
    backup = copy.path;
    backupSha = await _sha(copy);
  }
  final String written = await MediaCoverService.applyVideoCoverManual(
    repo: repo,
    bookUid: bookUid,
    pickedPath: pickedPath,
  );
  return <String, Object?>{
    'bookUid': bookUid,
    'before': before?.encode(),
    'beforeMeta': meta?.toJson(),
    'backup': backup,
    'backupSha': backupSha,
    'after': rootRegistry.toStored(written).encode(),
    'afterSha': await _sha(File(written)),
  };
});

/// 按 [swapVideoCover] 的凭据放回旧封面；凭据形状不对抛 [FormatException]。
Future<VideoCoverRevert> revertVideoCoverSwap({
  required VideoBookRepository repo,
  required Map<String, Object?> receipt,
}) {
  final Object? uid = receipt['bookUid'];
  final Object? after = receipt['after'];
  final Object? afterSha = receipt['afterSha'];
  if (uid is! String ||
      after is! String ||
      afterSha is! String ||
      !receipt.containsKey('before')) {
    throw const FormatException('video cover receipt');
  }
  return _underCoverLock(() async {
    final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
    final VideoBookRow? row = await repo.getByBookUid(uid);
    final String? currentPath = rootRegistry.tryResolveNullable(row?.coverPath);
    if (row?.coverPath?.encode() != after ||
        currentPath == null ||
        !File(currentPath).existsSync() ||
        await _sha(File(currentPath)) != afterSha ||
        (await store.getFresh(uid))?.origin != CoverOrigin.manual) {
      return VideoCoverRevert.superseded;
    }
    final String? beforeRaw = receipt['before'] as String?;
    final StoredPath? before = beforeRaw == null
        ? null
        : StoredPath.parse(beforeRaw);
    final String? beforePath = rootRegistry.tryResolveNullable(before);
    final String? backup = receipt['backup'] as String?;
    // 旧封面在别处且文件还在（用户自己的图、别的受管文件）：只改回引用，不碰那个文件。
    final bool rewrite =
        backup != null &&
        beforePath != null &&
        (p.equals(beforePath, currentPath) || !File(beforePath).existsSync());
    if (rewrite &&
        (!File(backup).existsSync() ||
            await _sha(File(backup)) != receipt['backupSha'])) {
      return VideoCoverRevert.backupMissing;
    }
    // 先改引用再写文件：旧路径重新被引用之后，回收器才不会把刚放回的文件当孤儿删掉。
    if (before == null) {
      await repo.clearCover(uid);
    } else {
      await repo.updateCover(uid, before);
    }
    if (rewrite) {
      await MediaCoverService.applyCoverFile(
        source: File(backup),
        destPath: beforePath,
      );
    }
    if (beforePath == null || !p.equals(beforePath, currentPath)) {
      final File written = File(currentPath);
      if (written.existsSync()) await written.delete();
      await MediaCoverService.applyCoverRemoval(destPath: currentPath);
    }
    final Object? meta = receipt['beforeMeta'];
    if (meta is Map) {
      await store.set(uid, CoverMeta.fromJson(meta.cast<String, Object?>()));
    } else {
      await store.remove(uid);
    }
    return VideoCoverRevert.done;
  });
}

Future<T> _underCoverLock<T>(Future<T> Function() body) async {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) throw VideoScrapeMaintenanceActiveError();
  try {
    return await VideoCoverMutationGate.runExclusive(body);
  } finally {
    lease.release();
  }
}

Future<String> _sha(File file) => ffcSha256File(file.path);
