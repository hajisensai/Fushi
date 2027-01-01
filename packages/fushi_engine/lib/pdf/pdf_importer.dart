/// @docImport 'package:fushi_engine/pdf/pdfium_runtime.dart';
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_compute/fushi_compute.dart' show FfcBgraEncoding;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/epub/pdf_book_layout.dart';
import 'package:fushi_engine/foundation/engine_log.dart' show engineLog;
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException, writeCoverBytesAtomically;
import 'package:fushi_engine/media/source_library/source_dismissals.dart'
    show recordBookImportSource;
import 'package:fushi_engine/pdf/pdf_raster.dart';
import 'package:fushi_engine/pdf/src/pdf_document_open.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart';

/// PDF 阅读器（Phase 1）的导入器：把一份 PDF 作为「第二种书」落进 `EpubBooks`
/// 表（`format='pdf'`），复用整套书架 / 进度 / 删除管线，而非另建平行表。
///
/// 与 [EpubImporter] 的差别：PDF 不解压、无章节 HTML。落库形态：
/// - `epubPath` = 拷进书目录的 PDF 文件名（`document.pdf`）。
/// - `extractDir` = 该书目录（`<fushi_books>/<bookKey>/`），阅读器用
///   `p.join(extractDir, epubPath)` 还原 PDF 绝对路径。
/// - `coverPath` = pdfrx 栅格化首页得到的 `cover.png`（书架封面复用同一解析）。
/// - `chapterCount` = PDF 总页数；`chaptersJson='[]'`（PDF 无章字数，页码进度是
///   Phase 3 的事）。
///
/// 删除零改动复用 [FushiDatabase.deleteEpubBook]（按 bookKey 级联）+
/// 阅读器侧删书时的磁盘清理（`EpubStorage.deleteBookDir`）。
///
/// 引擎层实现（PDFium 经 [ensurePdfium] 由宿主装配），app 与无头服务端共用。
class PdfImporter {
  PdfImporter._();

  /// 书目录内固定的 PDF 文件名。阅读器按 `extractDir/epubPath` 还原绝对路径，故此名
  /// 与 `epubPath` 列必须一致。
  static const String kPdfFileName = PdfBookLayout.pdfFileName;

  /// 书目录内固定的封面文件名。
  static const String kCoverFileName = 'cover.png';

  /// 把 PDF 原件拷成书目录里的 [kPdfFileName]：首次导入与原地重建共用这一处裸写
  /// （cover_write_sink_bug_2496_guard_test 按锚点数这一行）。
  static Future<File> _copyPdfInto(String filePath, String dir) =>
      File(filePath).copy(p.join(dir, kPdfFileName));

  /// 互联 `pdfBooks` 模块收下对端推来的 PDF 原件（`LibraryPdfBookImporter`）：
  /// app 与无头服务端的 `LibraryHostDependencies.pdfBookImporter` 都接这一份，
  /// 两边收同一份 PDF 的落库结果一致。
  static Future<String> importPushed(
    FushiDatabase db,
    File pdfFile,
    String title,
  ) => importFromPath(
    db: db,
    filePath: pdfFile.path,
    fileName: '$title.pdf',
    title: title,
  );

  /// 从磁盘路径导入一份 PDF。成功返回 bookKey（= 净化后的标题，`EpubBooks` 主键）；
  /// 用户在同名弹窗取消时抛 [DuplicateImportCancelledException]（由调用方按取消处理）；
  /// 其它失败抛异常并回滚本次自己建的行与目录。
  ///
  /// [title] 由导入对话框传入（用户可编辑的标题输入框值）——PDF 元数据里的标题不可靠，
  /// 以用户输入为准，与文本转 EPUB 的口径一致。
  static Future<String> importFromPath({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    required String title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
  }) async {
    final BookImportLanding landing = await landFromPath(
      db: db,
      filePath: filePath,
      fileName: fileName,
      title: title,
      policy: policy,
      sourceId: sourceId,
    );
    return landing.bookKey;
  }

  /// [importFromPath]，并说明落到的是新建的行还是就地恢复的原有行（同
  /// [EpubImporter.landFromPath]）：导入之后还要转成漫画等、失败要撤的调用方用它。
  static Future<BookImportLanding> landFromPath({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    required String title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    int? sourceId,
  }) async {
    // 跳过策略（批量 / 后台）先判重再开 PDF：已在库的卷不再白白打开文档、栅格化封面。
    await precheckSkippedDuplicate(
      db: db,
      proposedTitle: title,
      format: BookFormat.pdf.dbValue,
      policy: policy,
    );

    // 先探测页数并栅格化首页当封面（打开一次 PDF 文档）。渲染在 bookKey 解析前完成，
    // 失败即整体失败、不落任何行/目录（打不开 / 没有页抛 [PdfDocumentUnreadableException]）。
    final int pageCount;
    Uint8List? coverPng;
    final PdfDocument document = await openPdfDocument(filePath);
    try {
      pageCount = document.pages.length;
      coverPng = await _renderCoverPng(document.pages.first);
    } finally {
      await document.dispose();
    }

    final BookImportLanding landing = await persistRendered(
      db: db,
      filePath: filePath,
      title: title,
      policy: policy,
      pageCount: pageCount,
      coverPng: coverPng,
      sourceId: sourceId,
    );
    await recordBookImportSource(db, path: filePath, bookKey: landing.bookKey);
    return landing;
  }

  /// [importFromPath] 的落盘落库段（PDF 已打开过、页数与封面字节已在手）。
  ///
  /// 与 EPUB / 漫画导入同一套书目录归属（BUG-5000，沿用 BUG-4840 的做法）：
  /// `document.pdf` 与封面先备进书库根下本次独占的 `.tmp-*`，再经
  /// [EpubImporter.placeUnderResolvedTitle] 在落位锁内「重取快照 → 挪进
  /// `<bookKey>/` → 插行」。此前是 [EpubStorage.bookDirectory]（存在即复用）直接往
  /// `<bookKey>/` 里写、失败无条件整个删掉：两份同名 PDF 并发导入会写进同一个目录，
  /// 后插行的那份撞主键失败、回滚时把先成功那本的书目录删掉；撞上崩溃留下的同名孤儿
  /// 目录时，失败回滚把「找回书库」本可恢复的孤儿一起删了。回滚现在只删本次自己建的
  /// 东西：暂存目录，与已落位而行没插成的目录。
  ///
  /// 公开只为测试（PDF 栅格化要 pdfium，单测里起不来）。
  @visibleForTesting
  static Future<BookImportLanding> persistRendered({
    required FushiDatabase db,
    required String filePath,
    required String title,
    required DuplicatePolicy policy,
    required int pageCount,
    required Uint8List? coverPng,
    int? sourceId,
  }) async {
    String? stagedDir;
    bool staged = false;
    String? coverRel;
    String? placedDir;
    String? insertedKey;
    try {
      final ({
        String storedTitle,
        String bookKey,
        int importedAtMs,
        bool restored,
      })
      placed = await EpubImporter.placeUnderResolvedTitle(
        db: db,
        proposedTitle: title,
        policy: policy,
        format: BookFormat.pdf.dbValue,
        // 同名 PDF 书受管内容已丢（UXtYShn4Yj）：备好的 document.pdf + 封面原子换进
        // 它的书目录，回写页数，不插行。
        restore: (EpubBookRow existing) async {
          await EpubStorage.moveDirIntoPlace(
            srcDir: Directory(stagedDir!),
            targetDir: rootRegistry.localPathOrEmpty(existing.extractDir),
            liveExtractDirs: const <String>[],
          );
          await writeRestoredBookMetadata(
            db: db,
            existing: existing,
            chapterCount: pageCount,
            chaptersJson: existing.chaptersJson,
            coverPath: coverRel,
          );
          return (
            storedTitle: existing.title,
            bookKey: existing.bookKey,
            importedAtMs: existing.importedAt,
            restored: true,
          );
        },
        // 书名键在锁内被别人占了要重新定夺时会再进来一次，已备好的不重做。
        stage: () async {
          if (staged) return;
          final String dir = await EpubImporter.createStagingDir(db);
          stagedDir = dir;
          // 把 PDF 拷进书目录（原文件在缓存/外部目录，阅读器需稳定内部副本）。
          await _copyPdfInto(filePath, dir);
          // BUG-2496：封面走收口（校验完整可解码 + 原子写）。pdfrx 渲染出的字节
          // 理应是完整 PNG，但栅格化失败/半截时不能让整本 PDF 导入失败——记诊断、
          // coverPath 留空，书架回落占位图。
          if (coverPng != null) {
            try {
              await writeCoverBytesAtomically(
                bytes: coverPng,
                destPath: p.join(dir, kCoverFileName),
              );
              coverRel = kCoverFileName;
            } on CoverImageInvalidException catch (e) {
              engineLog.logDiagnostic('PdfImporter.cover', e);
            }
          }
          staged = true;
        },
        place:
            (
              String storedTitle,
              String bookKey,
              LiveExtractDirs liveExtractDirs,
            ) async {
              final String bookDir = await EpubStorage.placeBookDir(
                srcDir: Directory(stagedDir!),
                targetDir: await EpubStorage.bookPath(bookKey),
                liveExtractDirs: liveExtractDirs,
              );
              placedDir = bookDir;
              final int importedAtMs = DateTime.now().millisecondsSinceEpoch;
              insertedKey = await db.insertEpubBook(
                bookRowFor(
                  bookKey: bookKey,
                  title: storedTitle,
                  coverRel: coverRel,
                  bookDir: bookDir,
                  pageCount: pageCount,
                  importedAt: importedAtMs,
                  sourceId: sourceId,
                ),
              );
              return (
                storedTitle: storedTitle,
                bookKey: bookKey,
                importedAtMs: importedAtMs,
                restored: false,
              );
            },
      );
      // 就地恢复不是新导入：不写「added」活动事件。
      final BookImportLanding landing = BookImportLanding(
        bookKey: placed.bookKey,
        restored: placed.restored,
      );
      if (landing.restored) return landing;

      // 与 EpubImporter 一致：写一条「added」活动事件喂首页时间轴。best-effort。
      try {
        await db.addActivityEvent(
          eventType: kActivityAdded,
          mediaType: kActivityMediaBook,
          title: placed.storedTitle,
          mediaKey: placed.bookKey,
          timestampMs: placed.importedAtMs,
        );
      } catch (e) {
        engineLog.log('PdfImporter.addActivityEvent', e, StackTrace.current);
      }

      return landing;
    } catch (e) {
      // 回滚：删掉可能已插入的行，以及**本次自己建的**目录——暂存目录，和已经落位
      // 但行没插成的书目录。别人的目录（活行的、孤儿的）从头到尾没被写过。
      final String? inserted = insertedKey;
      if (inserted != null) {
        try {
          await db.deleteEpubBook(inserted);
        } catch (rollbackError, stack) {
          engineLog.log('PdfImporter.rollbackDelete', rollbackError, stack);
        }
      }
      // 行已插成的：上面删掉那一行，账本把落位的书目录交给回收器（受管区域只有回收器
      // 删，BUG-5825），这里不删第二遍。
      for (final (String? own, WriteResidueKind kind)
          in <(String?, WriteResidueKind)>[
            if (inserted == null) (placedDir, WriteResidueKind.uncommitted),
            (stagedDir, WriteResidueKind.staging),
          ]) {
        if (own == null || (inserted != null && own == placedDir)) continue;
        try {
          deleteWriteResidueSync(Directory(own), kind);
        } catch (cleanupError, stack) {
          engineLog.log('PdfImporter.rollbackDir', cleanupError, stack);
        }
      }
      rethrow;
    }
  }

  /// 用 [filePath] 这份 PDF **就地重建**一本已入库 PDF 书的书目录 [extractDir]
  /// （`document.pdf` + 栅格化首页封面），返回页数与封面相对路径（栅格化失败为 null）。
  ///
  /// 来源扫描发现书目录丢了、而原件还在时用（BUG-5569）：不插新行、不派生新 bookKey、
  /// 不动 `extract_dir` 列，书的身份 / 进度 / 合集原样保留。与 EPUB 的
  /// [EpubImporter.rebuildExtractedInPlace] 同一套原子替换：新目录先备进暂存，持落位锁
  /// 经 [EpubStorage.moveDirIntoPlace] 换上（目标就是本书自己的目录，`liveExtractDirs`
  /// 传空 = 允许覆盖它）。
  static Future<({int pageCount, String? coverRel})> rebuildBookDirInPlace({
    required String filePath,
    required String extractDir,
  }) async {
    final int pageCount;
    Uint8List? coverPng;
    final PdfDocument document = await openPdfDocument(filePath);
    try {
      pageCount = document.pages.length;
      coverPng = await _renderCoverPng(document.pages.first);
    } finally {
      await document.dispose();
    }
    final String? coverRel = await restoreRenderedInPlace(
      filePath: filePath,
      extractDir: extractDir,
      coverPng: coverPng,
    );
    return (pageCount: pageCount, coverRel: coverRel);
  }

  /// [rebuildBookDirInPlace] 的落盘段（页数与封面字节已在手），返回封面相对路径。
  ///
  /// 公开只为测试（PDF 栅格化要 pdfium，单测里起不来）。
  @visibleForTesting
  static Future<String?> restoreRenderedInPlace({
    required String filePath,
    required String extractDir,
    required Uint8List? coverPng,
  }) async {
    final String staging = await EpubStorage.createStagingDirectory();
    try {
      await _copyPdfInto(filePath, staging);
      String? coverRel;
      if (coverPng != null) {
        try {
          await writeCoverBytesAtomically(
            bytes: coverPng,
            destPath: p.join(staging, kCoverFileName),
          );
          coverRel = kCoverFileName;
        } on CoverImageInvalidException catch (e) {
          engineLog.logDiagnostic('PdfImporter.cover', e);
        }
      }
      await EpubStorage.withBookPlacementLock(() async {
        await EpubStorage.moveDirIntoPlace(
          srcDir: Directory(staging),
          targetDir: extractDir,
          liveExtractDirs: const <String>[],
        );
      });
      return coverRel;
    } catch (_) {
      try {
        deleteWriteResidueSync(Directory(staging), WriteResidueKind.staging);
      } catch (cleanupError, stack) {
        engineLog.log('PdfImporter.rebuildInPlace', cleanupError, stack);
      }
      rethrow;
    }
  }

  /// PDF 书目录 → `EpubBooks` 行：导入（[importFromPath]）与「孤儿书目录重新登记」
  /// （[registerExistingBookDir]，BUG-4701）共用的唯一行构造口径。
  static EpubBooksCompanion bookRowFor({
    required String bookKey,
    required String title,
    required String? coverRel,
    required String bookDir,
    required int pageCount,
    required int importedAt,
    int? sourceId,
  }) {
    return EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      coverPath: coverRel != null ? Value(coverRel) : const Value.absent(),
      epubPath: kPdfFileName,
      extractDir: rootRegistry.toStored(bookDir),
      chapterCount: pageCount,
      chaptersJson: '[]',
      importedAt: importedAt,
      format: Value(BookFormat.pdf.dbValue),
      sourceId: sourceId != null ? Value(sourceId) : const Value.absent(),
    );
  }

  /// 把盘上已有、但没有书库行的 PDF 书目录 [bookDir]（`document.pdf` [+ `cover.png`]）
  /// 重新登记成书（BUG-4701）。[bookKey] 由调用方给定（= 目录名），不重新派生。
  /// 页数重新从 PDF 读；封面沿用目录里已有的 `cover.png`，没有就不补渲染（书架
  /// 回落占位图，与导入时封面渲染失败同态）。
  static Future<String> registerExistingBookDir({
    required FushiDatabase db,
    required String bookKey,
    required String title,
    required String bookDir,
  }) async {
    final PdfDocument document = await openPdfDocument(
      p.join(bookDir, kPdfFileName),
    );
    final int pageCount;
    try {
      pageCount = document.pages.length;
    } finally {
      await document.dispose();
    }
    return db.insertEpubBook(
      bookRowFor(
        bookKey: bookKey,
        title: title,
        coverRel: File(p.join(bookDir, kCoverFileName)).existsSync()
            ? kCoverFileName
            : null,
        bookDir: bookDir,
        pageCount: pageCount,
        importedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// 把 PDF 首页栅格化成封面 PNG 字节（失败返回 null，不阻断导入——书仍可无封面入架）。
  /// 宽 [kPdfCoverRasterWidth]，高度按页面纵横比等比。封面仍是 PNG（[kCoverFileName] 是存量
  /// 持久化名）。栅格化与编码本体在 `pdf_raster.dart`，与「PDF → 漫画」逐页页图同一条路径。
  static Future<Uint8List?> _renderCoverPng(PdfPage page) => renderPdfPage(
    page,
    targetWidth: kPdfCoverRasterWidth,
    encoding: FfcBgraEncoding.png,
  );
}
