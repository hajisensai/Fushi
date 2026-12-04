import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/i18n/strings.g.dart' show LocaleSettings;
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart'
    show PortraitCoverImage;
import 'package:fushi_engine/media/collections/collection_cover.dart'
    show yieldGeneratedCollectionCoverToDiscCover;
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException, copyCoverFileAtomically;
import 'package:fushi_engine/media/video/bluray/bluray_disc_artwork.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show videoCoverFileName;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:path/path.dart' as p;

/// 盘合集用盘内自带的盘面图（`BDMV/META/DL`，见 [readBlurayDiscArtwork]）：
/// 同一部作品的几张盘刮削出来是同一张海报，盘面图才分得开。来源扫描（扫描引擎经
/// `LibraryScanHost.applyDiscArtwork` 接进来）与下载流水线入库原盘（BUG-4245：
/// `VideoDownloadPipelineHooks.discArtwork`）共用；新建与重扫的老合集
/// 都走这里，老库重扫一次就补上。
///
/// 按图头里的像素尺寸分流（阈值与卡片判横竖同一个
/// [PortraitCoverImage.portraitAspectThreshold]），两张都登记进附加图组、都**不碰**
/// 合集自有封面 `coverPath`（那是用户手选 / 导入海报的位置，见
/// `collection_cover.dart`）：
/// * 竖图 → [MediaImageKind.discCover]：竖卡封面链里排在自有封面之后、刮削海报
///   之前（`collectionOwnCoverCandidates`）。
/// * 横图 → [MediaImageKind.discArt]：只给横向槽位用，不把横图垫进竖卡。
///
/// 已登记且文件还在的槽位不重写；两个槽位都在时连盘都不读（重扫不重复读图）。
/// 选哪份语言的元数据跟界面语言（[blurayLanguageCodes]），没有就按盘上的顺序。
/// 写入走 [applyCollectionDiscImage]（刮削清理期租约 + 封面写互斥）；拿不到租约、图解不开都只跳过，不让整次扫描失败。
Future<void> applyBlurayDiscCollectionArtwork(
  FushiDatabase db,
  int collectionId,
  String discRootPath,
) async {
  final List<MediaImageRow> images = await db.getMediaImagesForCollection(
    collectionId,
  );
  Future<bool> filled(MediaImageKind kind) async {
    for (final MediaImageRow row in images) {
      if (row.kind == kind.dbValue) {
        return _existingFile(rootRegistry.localPathOrEmpty(row.path));
      }
    }
    return false;
  }

  final bool coverFilled = await filled(MediaImageKind.discCover);
  final bool artFilled = await filled(MediaImageKind.discArt);
  if (coverFilled && artFilled) return;

  final List<BlurayDiscArtwork> artwork = await readBlurayDiscArtwork(
    discRootPath,
    preferredLanguages: blurayLanguageCodes(
      LocaleSettings.currentLocale.languageCode,
    ),
  );
  if (artwork.isEmpty) return;
  BlurayDiscArtwork? largest(bool portrait) {
    BlurayDiscArtwork? best;
    for (final BlurayDiscArtwork a in artwork) {
      if ((a.aspect <= PortraitCoverImage.portraitAspectThreshold) !=
          portrait) {
        continue;
      }
      if (best == null || a.area > best.area) best = a;
    }
    return best;
  }

  try {
    for (final (MediaImageKind kind, bool done, BlurayDiscArtwork? art)
        in <(MediaImageKind, bool, BlurayDiscArtwork?)>[
          (MediaImageKind.discCover, coverFilled, largest(true)),
          (MediaImageKind.discArt, artFilled, largest(false)),
        ]) {
      if (done || art == null) continue;
      await applyCollectionDiscImage(
        database: db,
        collectionId: collectionId,
        kind: kind,
        sourcePath: art.path,
      );
    }
  } on StateError catch (e) {
    debugPrint('[SourceLibraryScanner] disc artwork skipped: $e');
  } on CoverImageInvalidException catch (e) {
    // 盘上的图是不可信输入：解不开就当没有，合集照旧回落到刮削图。
    debugPrint('[SourceLibraryScanner] disc artwork skipped: $e');
  } on FileSystemException catch (e) {
    debugPrint('[SourceLibraryScanner] disc artwork skipped: $e');
  }
}

Future<bool> _existingFile(String? path) async =>
    path != null && path.isNotEmpty && await File(path).exists();

/// 原盘盘面图（`media_images` 的 [MediaImageKind.discArt] 横图 /
/// [MediaImageKind.discCover] 竖图）：复制进
/// `video_covers/collections/<id>_disc.jpg` / `<id>_disc_cover.jpg` 再登记，门与
/// `MediaCoverService.applyCollectionCover` 相同（[VideoScrapeOperationGate] 清理期禁写 +
/// [VideoCoverMutationGate] 封面写互斥），字节经引擎封面 writer
/// [copyCoverFileAtomically] 落盘（校验图片 + 原子替换 + 驱逐解码缓存在同一函数里）。
/// **不碰** [MediaCollections.coverPath]（那是合集自有封面，见 `collection_cover.dart`）；
/// 登记竖图后让 `coverPath` 里未改动的刮削生成图退出自有层
/// （[yieldGeneratedCollectionCoverToDiscCover]），先刮削后扫描与先扫描后刮削收敛到同一
/// 终态。文件在合集封面目录里，删合集时随附加图组一起回收（`collection_asset_reclaim.dart`）。
///
/// 只有扫描 / 下载入库这一条盘面图路径用它，所以放在这里而不是 `MediaCoverService`：
/// 后者是用户选图的收口（书的 override 要 `AppModel`、视频走导入弹窗），经它写会把
/// 扫描这一侧拖进 AppModel 的大 import 环（`import_cycle_guard_test.dart`）。
/// [collectionCoversDirectory] 是测试接缝。
Future<String> applyCollectionDiscImage({
  required FushiDatabase database,
  required int collectionId,
  required MediaImageKind kind,
  required String sourcePath,
  Directory? collectionCoversDirectory,
}) async {
  final String suffix = switch (kind) {
    MediaImageKind.discArt => 'disc',
    MediaImageKind.discCover => 'disc_cover',
    _ => throw ArgumentError.value(kind, 'kind', 'not a disc image kind'),
  };
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) throw VideoScrapeMaintenanceActiveError();
  try {
    return await VideoCoverMutationGate.runExclusive(() async {
      final Directory covers =
          collectionCoversDirectory ?? await VideoStorage.collectionCoversDir();
      await covers.create(recursive: true);
      final String destPath = p.join(
        covers.path,
        videoCoverFileName('${collectionId}_$suffix'),
      );
      await copyCoverFileAtomically(
        source: File(sourcePath),
        destPath: destPath,
      );
      await database.setCollectionDiscImage(
        collectionId,
        kind,
        rootRegistry.toStored(destPath),
      );
      if (kind == MediaImageKind.discCover) {
        await yieldGeneratedCollectionCoverToDiscCover(database, collectionId);
      }
      return destPath;
    });
  } finally {
    lease.release();
  }
}
