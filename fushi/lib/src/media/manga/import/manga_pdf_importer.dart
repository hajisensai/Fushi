import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi/src/media/manga/book_format_convert.dart';
import 'package:fushi/src/media/manga/book_format_rebuild.dart';
import 'package:fushi_engine/media/manga/manga_import_events.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart'
    show recordBookImportSource;
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:meta/meta.dart';

/// 「一份 PDF 直接进漫画库」的落地路径。
///
/// 为什么不是第三条导入器：仓库里早就有把 PDF 变成漫画的**全部**零件——
/// [PdfImporter.importFromPath] 负责「PDF 落成一本书」（拷 `document.pdf` 进书目录、
/// 栅格化首页当封面、落 `format='pdf'` 的行），[BookFormatRebuild.convert] 负责
/// 「把这一行的产物重建成漫画」（逐页栅格化成 `images/`、写 `manga.json`、把行翻成
/// `format='manga'`）。本函数只是把这两步串起来，一行新的导入逻辑都不写。
///
/// 串起来（而不是「直接把 PDF 逐页栅格化后当图片目录导入」）的关键收益：书目录里
/// 仍留着那份 `document.pdf`，于是 [BookFormatRebuild] 的「漫画 → 转回 PDF」往返对
/// 这本书**依然成立**（判据是 `recoverableBookSource` 能不能找到 `document.pdf`）。
/// 走图片目录那条捷径导出来的漫画永远转不回去，那是单向的数据损失。
///
/// 失败即回滚：PDF 那一步自带回滚，但它成功、转化那一步失败时，书架上会凭空多出
/// 一本「PDF 书」而调用方却收到了一个异常——用户看到的是「导入失败」加一本没要过的
/// 书。本次新建的行删干净才是诚实的结局；PDF 那一步若是把内容换进了用户原来那本同名书
/// （就地恢复），那一行不是本次建的，留着（BUG-7041，[BookImportLanding.rollBack]）。
Future<String> importMangaFromPdf({
  required FushiDatabase db,
  required String pdfPath,
  required String fileName,
  required String title,
  DuplicatePolicy policy = const DuplicatePolicy.suffix(),
  void Function(int done, int total)? onProgress,
  int? sourceId,
}) async {
  final BookImportLanding landing = await PdfImporter.landFromPath(
    db: db,
    filePath: pdfPath,
    fileName: fileName,
    title: title,
    policy: policy,
    sourceId: sourceId,
  );
  await convertLandedPdfToManga(
    db: db,
    landing: landing,
    onProgress: onProgress,
  );
  // PDF 那一步记的是「书籍来源里的这个文件」；转成漫画后再记一次漫画来源里的。
  return recordBookImportSource(db, path: pdfPath, bookKey: landing.bookKey);
}

/// [importMangaFromPdf] 的第二步：把刚落库的 PDF 书 [landing] 转成漫画，失败撤掉本次新建的行。
///
/// 公开只为测试（第一步要 PDFium，`flutter test` 里起不来）。
@visibleForTesting
Future<void> convertLandedPdfToManga({
  required FushiDatabase db,
  required BookImportLanding landing,
  void Function(int done, int total)? onProgress,
}) async {
  final String bookKey = landing.bookKey;
  try {
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    if (row == null) {
      throw InvariantError('PDF 行导入后立刻查不到：$bookKey');
    }
    await BookFormatRebuild.convert(
      db: db,
      row: row,
      target: BookFormatTarget.manga,
      onProgress: onProgress,
    );
  } catch (_) {
    await _rollBack(db, landing);
    rethrow;
  }

  // 这条路不经 MangaImporter 的拷图插行（PDF 行就地翻成漫画），自己发入库事件。
  MangaImportEvents.notifyImported(MangaImportedEvent(bookKey: bookKey));
}

/// 撤掉本次操作刚建出来的书。只删行：书目录是这一行的受管文件，删行后账本把它交给回收器
/// （受管区域只有回收器删，BUG-5825），这里不再直接删目录。回滚自身失败只记日志，不掩盖
/// 原始异常。
Future<void> _rollBack(FushiDatabase db, BookImportLanding landing) async {
  try {
    await landing.rollBack(db);
  } catch (e, stack) {
    ErrorLogService.instance.log('importMangaFromPdf.rollbackDelete', e, stack);
  }
}
