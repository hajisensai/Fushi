import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_probe.dart'
    show looksLikeImageArchiveInBackground;
import 'package:fushi/src/media/manga/import/manga_folder_batch.dart';
import 'package:fushi/src/media/manga/import/manga_pdf_importer.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_dialog.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_catalog_dialog.dart';
import 'package:fushi/src/sync/interconnect_manga_ocr_client.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// Narrow application-facing facade for the manga feature.
///
/// Generic book/navigation UI must call this facade instead of importing
/// reader, OCR, online-catalog, and storage implementations independently.
abstract final class MangaModule {
  static bool canImportPath(String path) =>
      mangaImportCanImport(<String>[path]);

  static Future<String> importMokuro({
    required FushiDatabase db,
    required String path,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
  }) => MangaImporter.importFromMokuroPath(
    db: db,
    mokuroPath: path,
    title: title,
    policy: policy,
    onProgress: onProgress,
  );

  static bool isImageArchive(String path) =>
      MangaArchiveImporter.looksLikeImageArchive(path);

  /// [isImageArchive] 的后台版（manga-3）：开包判定跑在一次性 isolate 上，`.epub`
  /// 探测的解压落点建在 [db] 的书库根下（`.tmp-*`），不进系统临时目录。
  static Future<bool> probeImageArchive(FushiDatabase db, String path) =>
      looksLikeImageArchiveInBackground(path, db: db);

  /// 目录里有没有页图（[ImportCarrier] 的目录分支判据）。
  static bool directoryHasPageImages(String path) =>
      mangaDirectoryHasPageImages(path);

  /// 目录直接子层的整卷载体文件数（[ImportCarrier] 的目录分支判据）。
  static int directoryCarrierFileCount(String path) =>
      mangaCarrierFilesIn(Directory(path)).length;

  /// 目录直接子层的 `.mokuro` 数（[ImportCarrier] 的目录分支判据，BUG-2785）。
  static int directoryMokuroFileCount(String path) =>
      mangaMokuroFilesIn(Directory(path)).length;

  /// 目录直接子层**恰好一个** `.mokuro` 时返回它的路径，否则 null。
  ///
  /// 载体判成 [ImportCarrier.mangaMokuro] 的目录要经它换成那个文件再导入——
  /// `importMokuro` 吃的是 `.mokuro` 文件，不是目录。
  static String? directorySingleMokuroPath(String path) {
    final List<File> files = mangaMokuroFilesIn(Directory(path));
    return files.length == 1 ? files.single.path : null;
  }

  /// 一个装着整卷载体文件的目录 → 逐卷导入（BUG-1649）。一卷失败不中断整批，
  /// 每卷结局在返回的报告里，由调用方一次性汇报。
  static Future<MangaBatchImportReport> importBatchFolder({
    required FushiDatabase db,
    required String path,
    void Function(int done, int total)? onVolumeProgress,
  }) => importMangaBatchFolder(
    db: db,
    path: path,
    onVolumeProgress: onVolumeProgress,
  );

  /// 一组同时选中 / 拖入的漫画载体逐卷导入（见 [importMangaBatchPaths]）。
  static Future<MangaBatchImportReport> importBatchPaths({
    required FushiDatabase db,
    required List<String> paths,
    void Function(int done, int total)? onVolumeProgress,
  }) => importMangaBatchPaths(
    db: db,
    paths: paths,
    onVolumeProgress: onVolumeProgress,
  );

  /// 整目录页图导入（拖入一个漫画文件夹的落地路径）。OCR blocks 留空，之后可由
  /// 任一整卷引擎补齐——故 OCR 失败绝不会导致这本书消失。
  static Future<String> importImageFolder({
    required FushiDatabase db,
    required String path,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
  }) => MangaImporter.importFromImageFolder(
    db: db,
    imageDirPath: path,
    title: title,
    policy: policy,
    onProgress: onProgress,
  );

  /// 一份 PDF 直接进漫画库（按 PDF 导入 + 转成漫画，见 [importMangaFromPdf]）。
  /// [onProgress] 的 `(done, total)` 单位是**页**。
  static Future<String> importPdfAsManga({
    required FushiDatabase db,
    required String path,
    required String title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
  }) => importMangaFromPdf(
    db: db,
    pdfPath: path,
    fileName: p.basename(path),
    title: title,
    policy: policy,
    onProgress: onProgress,
    sourceId: sourceId,
  );

  static Future<String> importArchive({
    required FushiDatabase db,
    required String path,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
  }) => MangaArchiveImporter.importArchive(
    db: db,
    archivePath: path,
    title: title,
    policy: policy,
    onProgress: onProgress,
    sourceId: sourceId,
  );

  /// 未入库的裸图片文件夹 → 选引擎 → 整卷 OCR → 落库，返回新建 bookKey。
  ///
  /// [remoteRunnerOverride] / [desktopOverride] 只是测试缝，生产传 null 即可；
  /// 引擎依赖集由 [resolveMangaOcrWizardEngines] 统一装配，本入口不再手抄。
  static Future<String?> openOcrImportWizard({
    required BuildContext context,
    required FushiDatabase db,
    MangaOcrRemoteRunner? remoteRunnerOverride,
    bool? desktopOverride,
  }) {
    final MangaOcrWizardEngines engines = resolveMangaOcrWizardEngines(
      context: context,
      db: db,
      remoteRunnerOverride: remoteRunnerOverride,
      desktopOverride: desktopOverride,
    );
    return showAppDialog<String>(
      context: context,
      builder: (_) => MangaOcrWizardDialog(
        engines: engines,
        db: db,
        resolveEngines: (BuildContext ctx) => resolveMangaOcrWizardEngines(
          context: ctx,
          db: db,
          remoteRunnerOverride: remoteRunnerOverride,
          desktopOverride: desktopOverride,
        ),
      ),
    );
  }

  /// 对已入书架的漫画直接运行整卷 OCR。阅读器从当前页触发时，Lens 会先扫
  /// 当前页到末页，再从首页补齐；完成后原子替换本书的 `manga.json`。
  ///
  /// [onlyMissing] 为 false 是阅读器的「重新识别本卷」：已识别过的卷整卷重跑，
  /// 向导里可换引擎（逐页缓存按引擎签名分目录，换引擎一定真正重算）。
  ///
  /// 引擎依赖集与 [openOcrImportWizard] **共用同一个装配点**：两个入口各自手抄
  /// 参数表时，本入口漏掉了 `remoteRunner`，「配对主机」引擎在阅读器里永久不可见
  /// （BUG-1418）。
  static Future<MangaOcrBackgroundJob?> openBookOcr({
    required BuildContext context,
    required FushiDatabase db,
    required EpubBookRow book,
    required int startPage,
    bool onlyMissing = true,
    MangaOcrRemoteRunner? remoteRunnerOverride,
    bool? desktopOverride,
  }) async {
    final MangaOcrWizardEngines engines = resolveMangaOcrWizardEngines(
      context: context,
      db: db,
      remoteRunnerOverride: remoteRunnerOverride,
      desktopOverride: desktopOverride,
    );
    final MangaOcrFolderStatus status = await checkOcrFolderOffUi(
      rootRegistry.localPathOrEmpty(book.extractDir),
    );
    if (!context.mounted) return null;
    return showAppDialog<MangaOcrBackgroundJob>(
      context: context,
      builder: (_) => MangaOcrWizardDialog(
        engines: engines,
        db: db,
        existingBook: book,
        initialFolderStatus: status,
        startPage: startPage,
        onlyMissing: onlyMissing,
        launchInBackground: true,
        resolveEngines: (BuildContext ctx) => resolveMangaOcrWizardEngines(
          context: ctx,
          db: db,
          remoteRunnerOverride: remoteRunnerOverride,
          desktopOverride: desktopOverride,
        ),
      ),
    );
  }

  static Future<void> openOnlineCatalog({
    required BuildContext context,
    required FushiDatabase db,
  }) => showAppDialog<void>(
    context: context,
    builder: (_) => MokuroMoeCatalogDialog(db: db),
  );
}
