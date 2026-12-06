/// 自动生成的视频封面（抽帧 / 互联 host 下发）写入前后的来源准入（[CoverMetaStore]）。
///
/// 用户手选 / 刮削的封面不让自动帧覆盖。写自动封面的各处共用这一份判据：入库后增强的
/// 封面作业（`VideoCoverEnrichment`）、库页「从画面重新抽封面」、互联下载落库后的封面。
library;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_storage.dart';

/// 写自动封面前的准入：通过返回要在写入后提交的 [CoverMetaStore]，否则 null（来源受
/// 保护，或读不了来源记录）。
Future<CoverMetaStore?> prepareAutoFrameCoverWrite(String bookUid) async {
  try {
    final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
    return await store.allowsAutoFrameWrite(bookUid) ? store : null;
  } on Object catch (error) {
    engineLog.logDiagnostic(
      'AutoFrameCoverWrite.admission',
      'admission failed: $error',
    );
    return null;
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
