/// 自动生成的视频封面（抽帧 / 互联 host 下发）写入前后的来源准入（[CoverMetaStore]），
/// 以及它的反向操作：存储页按条目删一张自动截帧封面（[releaseAutoFrameVideoCover]）。
///
/// 用户手选 / 刮削的封面不让自动帧覆盖。写自动封面的各处共用这一份判据：入库后增强的
/// 封面作业（`VideoCoverEnrichment`）、库页「从画面重新抽封面」、互联下载落库后的封面。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_platform_hooks.dart'
    show evictImageCacheForFile;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart';
import 'package:fushi_engine/media/video/video_storage.dart';

/// 写自动封面前的准入：通过返回要在写入后提交的 [CoverMetaStore]，否则 null（来源受
/// 保护，或读不了来源记录）。
Future<CoverMetaStore?> prepareAutoFrameCoverWrite(String bookUid) async {
  try {
    final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
    return await allowsAutoCoverWrite(store, bookUid) ? store : null;
  } on Object catch (error) {
    engineLog.logDiagnostic(
      'AutoFrameCoverWrite.admission',
      'covers directory unavailable: $error',
    );
    return null;
  }
}

/// [bookUid] 的来源记录是否允许写自动封面；记录读不了按不允许算。
Future<bool> allowsAutoCoverWrite(CoverMetaStore store, String bookUid) async {
  try {
    return await store.allowsAutoFrameWrite(bookUid);
  } on Object catch (error) {
    engineLog.logDiagnostic(
      'AutoFrameCoverWrite.admission',
      'admission failed: $error',
    );
    return false;
  }
}

/// [prepareAutoFrameCoverWrite]（或调用方自己的准入）通过、封面落盘并写进库之后提交
/// 来源标记。返回是否提交成功（期间来源被改动 / 提交失败为 false）。
Future<bool> commitAutoFrameCoverWrite(
  CoverMetaStore store,
  String bookUid,
) async {
  try {
    final bool committed = await store.markAutoFrameAfterWrite(bookUid);
    if (!committed) {
      engineLog.logDiagnostic(
        'AutoFrameCoverWrite.commit',
        'changed during automatic write: $bookUid',
      );
    }
    return committed;
  } on Object catch (error) {
    // 旧 autoScraped/cleanupPending 标记保持不变，下一次全量清理仍会把这张
    // 自动生成物当作可重建资产收走；不能把元数据提交失败伪装成受保护成功。
    engineLog.logDiagnostic(
      'AutoFrameCoverWrite.commit',
      'commit failed: $error',
    );
    return false;
  }
}

/// 存储页删一张视频封面的结果。
enum AutoFrameCoverReleaseResult {
  /// 视频行的封面指针已清掉，来源记录已撤；文件由受管文件账本在无人引用后回收，
  /// 入库后增强的封面作业会按需重新抽帧。
  released,

  /// 这张封面此刻不是自动截帧（列出之后用户换成了手动封面、或来源记录不是
  /// [CoverOrigin.autoFrame]）：什么都没动。
  notAutoFrame,

  /// 封面指针在列出之后变了：什么都没动。
  pointerChanged,

  /// 合集 / 关联条目等别的行也指着这个文件：清掉视频行的指针回收不了它，什么都没动。
  referencedElsewhere,

  /// 刮削资料清理正占着视频封面的维护门：什么都没动，清理结束后再试。
  maintenanceActive,
}

/// 删 [bookUid] 的自动截帧封面 [coverPath]（本机绝对路径）：与手选封面、自动抽帧、刮削
/// 清理走同一对门（[VideoScrapeOperationGate] + [VideoCoverMutationGate]），在门内
/// 重读来源记录（仍是 [CoverOrigin.autoFrame] 才动），再在一个库事务里条件清掉视频行的
/// 指针（[FushiDatabase.releaseVideoBookCover]），最后按来源 compare-and-delete 撤掉
/// 来源记录、驱逐图片缓存。
///
/// 文件不在这里删：清指针的那次写由库触发器在同一事务里释放受管文件账本的引用，回收器
/// （Fushi 里唯一删受管文件的地方）在无人引用后删掉它。[coversDirectory] 只给测试注入。
Future<AutoFrameCoverReleaseResult> releaseAutoFrameVideoCover(
  FushiDatabase db, {
  required String bookUid,
  required String coverPath,
  Directory? coversDirectory,
}) async {
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) return AutoFrameCoverReleaseResult.maintenanceActive;
  try {
    return await VideoCoverMutationGate.runExclusive(() async {
      final CoverMetaStore store = CoverMetaStore(
        coversDirectory ?? await VideoStorage.coversDir(),
      );
      if ((await store.getFresh(bookUid))?.origin != CoverOrigin.autoFrame) {
        return AutoFrameCoverReleaseResult.notAutoFrame;
      }
      final CoverReleaseOutcome outcome = await db.releaseVideoBookCover(
        bookUid: bookUid,
        coverPath: rootRegistry.toStored(coverPath),
      );
      switch (outcome) {
        case CoverReleaseOutcome.pointerChanged:
          return AutoFrameCoverReleaseResult.pointerChanged;
        case CoverReleaseOutcome.notGenerated:
          return AutoFrameCoverReleaseResult.notAutoFrame;
        case CoverReleaseOutcome.referencedElsewhere:
          return AutoFrameCoverReleaseResult.referencedElsewhere;
        case CoverReleaseOutcome.released:
          break;
      }
      // 指针已清：来源记录按来源撤（期间别的写者改过来源就不动它）。撤不掉只会留一条
      // 「autoFrame」记录给一本没封面的书，下次抽帧照常覆盖它，不影响正确性。
      await store.removeAllWhereOrigin(<String>[
        bookUid,
      ], CoverOrigin.autoFrame);
      await evictImageCacheForFile(File(coverPath));
      return AutoFrameCoverReleaseResult.released;
    });
  } finally {
    lease.release();
  }
}
