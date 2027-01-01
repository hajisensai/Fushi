/// 「书 ↔ 漫画」转化的**产物重建 + 落库**（`book_format_convert.dart` 只做判定）。
///
/// ## 一句话
///
/// 转化不是翻一个字段，是**让目标格式的磁盘产物存在，然后把行指过去**。身份
/// （`EpubBooks.bookKey` = 主键 = 合集/标签/进度/统计/Profile 的 entryKey）与书目录
/// （`extractDir`，三种格式共用同一个）全程不动，所以转化天然零悬挂引用。
///
/// ## 「源产物」是什么（这是本文件最容易踩错的一条）
///
/// 三种 format 的书侧源产物形态不同，且**都不是 `extractDir/epubPath`**（路径由
/// `book_file_location.dart` 的 `bookMainFilePath` 单点决定，本文件只探测）：
/// - `format='epub'`：源产物 = **解压书目录本身**。本仓的 EPUB 导入即解压、
///   从不在书目录里留一份独立 `.epub`；`epubPath` 只是导入时的原始文件名，
///   `p.join(extractDir, epubPath)` **永远指不到真实文件**（BUG-088 已就此坏过一次：
///   同步的 `File(book.epubPath).existsSync()` 守卫因此静默跳过了每一次上传）。
///   照着「原始 `.epub` 仍在书目录里」去探测，每一本 EPUB 都会被判成
///   [BookConvertBlocker.sourceMissing]，转化对文字书/图片书**全线不可用**。
/// - `format='pdf'`：源产物 = `extractDir/document.pdf`（导入时真的拷进去了）。
/// - `format='manga'`：`epubPath` = `manga.json`，是漫画侧产物；书侧源产物要么是
///   仍在的 `document.pdf`，要么是仍在的 EPUB 解压树，要么压根没有过
///   （`.mokuro`/裸图片目录导入的漫画）。
///
/// ## 往返不掉东西
///
/// 转回书**不删**漫画产物（`manga.json` + `images/`），转成漫画时若 `manga.json`
/// 仍然完好就直接复用。于是「书 → 漫画 → 书 → 漫画」的往返不会把整卷 OCR 结果
/// 冲掉——OCR 是用户花小时级时间跑出来的，重建一次就没了才是真的丢数据。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:drift/drift.dart' show Value;
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/epub/book_file_location.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi/src/media/manga/book_format_convert.dart';
import 'package:fushi/src/media/manga/pdf_text_layer_backfill.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/pdf/pdf_raster.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi_engine/pdf/pdfium_runtime.dart'
    show PdfDocumentUnreadableException;
import 'package:fushi_engine/sync/ttu_filename.dart';

/// 把 [pdfPath] 的每一页栅格化成页图落进 [staging]，返回页数（真实实现是引擎的
/// [rasterizeDocumentToJpegs]：宽 [kPdfPageRasterWidth] 的 JPEG，编码在后台 isolate）。
///
/// 注入点：PDFium 是平台原生库，`flutter test` 里拉不起来（native assets 不布置、
/// worker isolate 直接 open 失败）。把这一处原生依赖收成可替换函数，转化的编排、
/// 产物布局与落库就都能被真单测覆盖，而不是只能靠真机跑一遍。
typedef PdfPageStager =
    Future<int> Function(
      String pdfPath,
      Directory staging,
      void Function(int done, int total)? onProgress,
    );

/// 读 [pdfPath] 的页数（「漫画 → PDF」转回时算 `chapterCount`）。同上，可注入。
typedef PdfPageCounter = Future<int> Function(String pdfPath);

/// 一本书的源产物探测结果：喂给 `book_format_convert.dart` 纯判定的**事实**。
class BookConvertProbe {
  const BookConvertProbe({required this.probe, required this.sourcePath});

  /// 判定所需的磁盘事实。
  final BookSourceProbe probe;

  /// 转成漫画时要读的源产物绝对路径（EPUB 行 = 解压书目录；PDF 行 = 那个 PDF）。
  final String sourcePath;
}

/// 转化引擎。静态入口 + 两个可注入的原生依赖。
abstract final class BookFormatRebuild {
  /// 单测注入点（见 [PdfPageStager]）。null = 用真实的 PDFium 实现。
  @visibleForTesting
  static PdfPageStager? debugPdfPageStager;

  /// 单测注入点（见 [PdfPageCounter]）。null = 用真实的 PDFium 实现。
  @visibleForTesting
  static PdfPageCounter? debugPdfPageCounter;

  /// 探测 [row] 的书目录，产出判定所需的事实。
  ///
  /// 纯 IO，不做任何判断——「能不能转」全部交给 `book_format_convert.dart` 的纯
  /// 函数，这样判据只有一份、且能不碰磁盘地单测。
  ///
  /// 整段在后台 isolate 里跑：要解析 OPF、逐章扫一遍正文判是不是纯图，两千页的书是
  /// 大几百毫秒。
  static Future<BookConvertProbe> probeSource(EpubBookRow row) =>
      computeWithRoots(_probeBookSource, (
        // 「主产物在哪」只有 [bookMainFilePath] 一份真相源；这里只探测它存不存在。
        source: bookMainFilePath(row),
        format: BookFormat.parseOrEpub(row.format),
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      ), debugName: 'book-convert-probe');

  static BookConvertProbe _probeBookSource(
    ({String source, BookFormat format, String extractDir}) book,
  ) {
    final String source = book.source;
    switch (book.format) {
      case BookFormat.pdf:
        return BookConvertProbe(
          probe: BookSourceProbe(
            sourceExists: File(source).existsSync(),
            // PDF 恒可栅格化成页图，这一位对 PDF 无意义。
            sourceIsImageArchive: false,
          ),
          sourcePath: source,
        );
      case BookFormat.epub:
        final EpubBook? parsed = tryParseExtractedBook(source);
        return BookConvertProbe(
          probe: BookSourceProbe(
            sourceExists: parsed != null,
            sourceIsImageArchive:
                parsed != null && MangaArchiveImporter.isPureImageEpub(parsed),
          ),
          sourcePath: source,
        );
      case BookFormat.manga:
        return BookConvertProbe(
          probe: BookSourceProbe(
            sourceExists: File(source).existsSync(),
            sourceIsImageArchive: false,
            recoverableOriginalPath: recoverableBookSource(book.extractDir),
          ),
          sourcePath: source,
        );
    }
  }

  /// 磁盘探测 + 纯判定的合成：这本书能不能转成 [target]？
  ///
  /// UI 在**点击时**调它（而不是在建菜单时）：探测要解析 OPF，放进 build 会把
  /// 书架每次重绘都拖进磁盘 IO；而且被挡住时给一句具体原因，比灰掉一个按钮有用。
  static Future<BookConvertVerdict> resolveVerdict({
    required EpubBookRow row,
    required BookFormatTarget target,
  }) async {
    final BookConvertProbe probed = await probeSource(row);
    final BookFormat format = BookFormat.parseOrEpub(row.format);
    switch (target) {
      case BookFormatTarget.manga:
        return verdictToManga(
          format: format,
          sourceAbsolutePath: probed.sourcePath,
          probe: probed.probe,
        );
      case BookFormatTarget.book:
        return verdictToBook(format: format, probe: probed.probe);
    }
  }

  /// 执行转化：重建目标格式的磁盘产物，再在**单事务**里把行指过去。
  ///
  /// 判定不通过时抛 [BookConvertBlockedException]（调用方据 [BookConvertBlocker]
  /// 给出具体说明），重建失败时抛 [MangaImportException] 或底层 IO 异常。
  /// [onProgress] 回报 `(done, total)`：转漫画时是页，转回书时不回报（一次解析）。
  ///
  /// **失败不改行**：产物重建整段跑完才写库。半途失败只可能在书目录里留下多余的
  /// 页图，行仍指向原格式，书照旧能打开——这比「行已改、产物没建完」安全得多。
  static Future<void> convert({
    required FushiDatabase db,
    required EpubBookRow row,
    required BookFormatTarget target,
    void Function(int done, int total)? onProgress,
  }) async {
    final BookConvertVerdict verdict = await resolveVerdict(
      row: row,
      target: target,
    );
    final BookConvertBlocker? blocker = verdict.blocker;
    if (blocker != null) throw BookConvertBlockedException(blocker);
    final String source = verdict.sourcePath!;
    switch (target) {
      case BookFormatTarget.manga:
        await _rebuildToManga(
          db: db,
          row: row,
          sourcePath: source,
          sourceFormat: BookFormat.parseOrEpub(row.format),
          onProgress: onProgress,
        );
      case BookFormatTarget.book:
        await _rebuildToBook(db: db, row: row, sourcePath: source);
    }
  }

  // ── 转成漫画 ────────────────────────────────────────────────────────

  static Future<void> _rebuildToManga({
    required FushiDatabase db,
    required EpubBookRow row,
    required String sourcePath,
    required BookFormat sourceFormat,
    void Function(int done, int total)? onProgress,
  }) async {
    final String bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
    final ({int pageCount, String coverRel})? reused =
        await _reusableMangaArtifactsOffUi(bookDir);
    final ({int pageCount, String coverRel}) artifacts =
        reused ??
        await _buildMangaArtifacts(
          bookDir: bookDir,
          sourcePath: sourcePath,
          sourceFormat: sourceFormat,
          onProgress: onProgress,
        );
    // PDF 自带文字层就直接写成文字块（真实逐字坐标），不必等 OCR。复用旧产物时
    // 也补：那批产物可能是加这一步之前转出来的。失败只记日志，开书时会再试。
    if (sourceFormat == BookFormat.pdf) {
      await MangaPdfTextLayer.ensure(bookDir);
    }

    await db.transaction(() async {
      // 单条 UPDATE 本就原子；包事务是为了让「转化落库是一个不可分单位」这条不变量
      // 在有人往里加第二条语句时**继续**成立，而不是那时才发现它从来没被保证过。
      await db.updateEpubBookFormat(
        row.bookKey,
        format: BookFormat.manga,
        epubPath: MangaStorage.kMangaJsonFileName,
        chapterCount: artifacts.pageCount,
        chaptersJson: '[]',
        coverPath: artifacts.coverRel,
        // 无条件清成 null = 跟随页图长宽比自动判定。复用旧产物时也照清：上一轮的
        // 手动覆盖未必还配得上这一批页图。
        mangaReadingMode: null,
      );
    });
  }

  /// [_reusableMangaArtifacts] 放进后台 isolate（整份解析 + 逐页探文件）。
  static Future<({int pageCount, String coverRel})?>
  _reusableMangaArtifactsOffUi(String bookDir) =>
      runIsolateWithRoots(() => _reusableMangaArtifacts(bookDir));

  /// 书目录里已有的漫画产物还能不能直接用：`manga.json` 解析得通、有页、且它引用的
  /// 每一张页图都还在。能用就返回页数与封面相对路径，否则 null（要重建）。
  static ({int pageCount, String coverRel})? _reusableMangaArtifacts(
    String bookDir,
  ) {
    final File json = File(p.join(bookDir, MangaStorage.kMangaJsonFileName));
    if (!json.existsSync()) return null;
    final MangaJsonDocument document;
    try {
      document = MangaJsonDocument.scan(json.readAsBytesSync());
    } catch (_) {
      return null;
    }
    if (document.pageCount == 0) return null;
    for (final String url in document.urls) {
      if (!MangaStorage.destFile(bookDir, url).existsSync()) return null;
    }
    return (pageCount: document.pageCount, coverRel: document.urls.first);
  }

  static Future<({int pageCount, String coverRel})> _buildMangaArtifacts({
    required String bookDir,
    required String sourcePath,
    required BookFormat sourceFormat,
    void Function(int done, int total)? onProgress,
  }) async {
    // 暂存是书目录的兄弟 `.tmp-*`（生产上就是书库根），不放系统临时目录也不放书目录里面：与书目录同卷，
    // 逐页栅格化出来的页图移进 `images/` 是 rename（数据根在别的盘时，系统临时目录
    // 等于每页写两遍）；又不在书目录内，不会和 EPUB 解压树 / 已有 `images/` 撞名；
    // 被杀留下的残留归导入残留清扫管。
    final Directory staging = Directory(
      await EpubStorage.createStagingDirectory(parentDir: p.dirname(bookDir)),
    );
    try {
      switch (sourceFormat) {
        case BookFormat.pdf:
          // PDFium 有自己的 worker、编码另在后台 isolate，编排留在这里。
          final PdfPageStager stager = debugPdfPageStager ?? _rasterizePdfPages;
          await stager(sourcePath, staging, onProgress);
        case BookFormat.epub:
          break;
        case BookFormat.manga:
          throw const MangaImportException('Already a manga');
      }
      // `return await`（不是 `return`）：在 async 函数里裸 `return future` 会让
      // finally 在 future 完成**之前**就跑，暂存目录被删在拷图中途，第二页起
      // PathNotFoundException。
      return await runIsolateJobWithRoots(
        _assembleMangaArtifacts,
        (
          extractedEpub: sourceFormat == BookFormat.epub ? sourcePath : null,
          staging: staging.path,
          bookDir: bookDir,
        ),
        onProgress: onProgress == null
            ? null
            : (Object? progress) {
                final (int done, int total) = progress! as (int, int);
                onProgress(done, total);
              },
        debugName: 'book-to-manga',
      );
    } finally {
      await deleteWriteResidue(staging, WriteResidueKind.staging);
    }
  }

  /// 暂存页图 → 书目录里的漫画产物，整段在后台 isolate 里跑：解析解压树、铺页图、逐页量
  /// 尺寸、按页同步探目标文件、整份编码 `manga.json`，每一步都随页数增长。
  /// `extractedEpub` 非 null 时先把那棵解压树的页图铺进暂存目录。
  static Future<({int pageCount, String coverRel})> _assembleMangaArtifacts(
    ({String? extractedEpub, String staging, String bookDir}) job,
    void Function(Object? progress) emit,
  ) async {
    final Directory staging = Directory(job.staging);
    Map<String, File> originals = const <String, File>{};
    if (job.extractedEpub case final String extractDir) {
      // 解压树就是页图来源；沿 spine 顺序铺成 `page_%06d.<ext>`，与压缩包导入
      // 走的是同一个函数（页序必须同口径）。
      final EpubBook? book = tryParseExtractedBook(extractDir);
      if (book == null) {
        throw const MangaImportException('Extracted EPUB could not be parsed');
      }
      originals = await MangaArchiveImporter.copyEpubPages(book, staging);
    }
    final MokuroPayload payload = await MangaImporter.payloadFromImageFolder(
      staging,
      originals: originals,
    );
    final List<String> destRels = MangaImporter.planMangaDestRels(
      srcDir: staging,
      payload: payload,
    );
    _refuseIfWouldClobberBookFiles(bookDir: job.bookDir, destRels: destRels);
    return MangaImporter.copyMangaArtifacts(
      srcDir: staging,
      payload: payload,
      destRels: destRels,
      bookDir: job.bookDir,
      onProgress: (int done, int total) => emit((done, total)),
      // 暂存目录是调用方自己建、finally 里删掉的：页图直接移进书目录。
      pageSource: MangaPageSource.disposable,
    );
  }

  /// 漫画产物落在 `<bookDir>/images/`，而 EPUB 的解压树也住在同一个书目录里。若某本
  /// EPUB 恰好自带顶层 `images/`，铺页图就会**覆盖掉书自己的资源**——转回书时那本书
  /// 少了几张图，且没有任何报错。
  ///
  /// 判据只有一条：目标路径已存在，而书目录里**没有** `manga.json`。没有 manga.json
  /// 就说明 `images/` 不是我们铺的，那是书自己的东西，宁可硬失败也不覆盖。反过来
  /// manga.json 在场时（重建 / 往返）覆盖的是我们自己的上一批产物，本来就该覆盖。
  static void _refuseIfWouldClobberBookFiles({
    required String bookDir,
    required List<String> destRels,
  }) {
    if (File(p.join(bookDir, MangaStorage.kMangaJsonFileName)).existsSync()) {
      return;
    }
    for (final String destRel in destRels) {
      final File dest = MangaStorage.destFile(bookDir, destRel);
      if (dest.existsSync()) {
        throw MangaImportException(
          'Refusing to overwrite an existing book file: $destRel',
        );
      }
    }
  }

  static Future<int> _rasterizePdfPages(
    String pdfPath,
    Directory staging,
    void Function(int done, int total)? onProgress,
  ) async {
    try {
      return await rasterizeDocumentToJpegs(
        pdfPath,
        staging,
        onProgress: onProgress,
      );
    } on PdfDocumentUnreadableException catch (e, stack) {
      Error.throwWithStackTrace(MangaImportException(e.reason), stack);
    } on PdfRasterException catch (e, stack) {
      Error.throwWithStackTrace(MangaImportException(e.toString()), stack);
    }
  }

  // ── 转回书 ──────────────────────────────────────────────────────────

  static Future<void> _rebuildToBook({
    required FushiDatabase db,
    required EpubBookRow row,
    required String sourcePath,
  }) async {
    // [recoverableBookSource] 只会回两种东西：`document.pdf` 这个**文件**，或仍解析
    // 得通的 EPUB **解压目录**。所以「是不是文件」就是「转回 PDF 还是转回 EPUB」，
    // 不需要再看扩展名（扩展名判据会在无扩展名的目录上悄悄退化）。
    final bool isPdf = FileSystemEntity.isFileSync(sourcePath);
    final BookFormat target = isPdf ? BookFormat.pdf : BookFormat.epub;

    final int chapterCount;
    final String chaptersJson;
    final String? coverPath;
    final String epubPath;
    // 转回 EPUB 时目录从解压树重新算（转成漫画期间这一列可能已失真）；PDF 无目录列。
    Value<String?> tocJson = const Value.absent();
    Value<String?> textChapterRule = const Value.absent();
    if (isPdf) {
      final PdfPageCounter counter = debugPdfPageCounter ?? _countPdfPages;
      chapterCount = await counter(sourcePath);
      // PDF 无章字数，进度按页（与 PdfImporter 落库口径一致）。
      chaptersJson = '[]';
      epubPath = p.basename(sourcePath);
      final File cover = File(
        p.join(
          rootRegistry.localPathOrEmpty(row.extractDir),
          PdfImporter.kCoverFileName,
        ),
      );
      coverPath = cover.existsSync() ? PdfImporter.kCoverFileName : null;
    } else {
      final RebuiltEpubTree parsed = await EpubImporter.reparseExtractedBook(
        sourcePath,
      );
      chapterCount = parsed.chapterCount;
      chaptersJson = parsed.chaptersJson;
      coverPath = parsed.coverPath;
      tocJson = Value(parsed.tocJson);
      textChapterRule = Value(parsed.textChapterRule);
      // 转成漫画时 `epubPath` 被写成 `manga.json`，原始文件名无处可存也无处可用
      // （EPUB 行的 epubPath 从不解析成真实文件）。这里合成的是同步侧
      // (`sync_manager._exportContentIfMissing`) 打包上传时用的同一个名字，
      // 全仓只有这一种「这本书的 epub 文件名」口径。
      epubPath = '${sanitizeTtuFilename(row.title)}.epub';
    }

    await db.transaction(() async {
      await db.updateEpubBookFormat(
        row.bookKey,
        format: target,
        epubPath: epubPath,
        chapterCount: chapterCount,
        chaptersJson: chaptersJson,
        // null = 保持原封面不变。转回书时若算不出封面（EPUB 无 cover-image、
        // PDF 的 cover.png 被删），保留漫画首页当封面也比把书架变成空白格好。
        coverPath: coverPath,
        // 表约定：非漫画行恒 null。
        mangaReadingMode: null,
        tocJson: tocJson,
        textChapterRule: textChapterRule,
      );
    });
  }

  static Future<int> _countPdfPages(String pdfPath) => pdfPageCount(pdfPath);

  // ── 共享探测原语 ────────────────────────────────────────────────────

  /// 解析一个**可能是** EPUB 解压树的目录；不是（缺 `META-INF/container.xml`、
  /// OPF 坏了、spine 空）就返回 null。
  static EpubBook? tryParseExtractedBook(String extractDir) {
    if (!Directory(extractDir).existsSync()) return null;
    try {
      return EpubParser.parseFromExtracted(extractDir);
    } on Exception {
      return null;
    }
  }

  /// 书目录里还能不能还原出**书侧**源产物：优先 `document.pdf`（PDF 导入拷进来的
  /// 那份），否则看解压树是不是仍解析得通。都没有 → null（`.mokuro`/裸图片目录
  /// 导入的漫画就是这一类，转回书对它没有意义）。
  static String? recoverableBookSource(String extractDir) {
    final String pdf = p.join(extractDir, PdfImporter.kPdfFileName);
    if (File(pdf).existsSync()) return pdf;
    if (tryParseExtractedBook(extractDir) != null) return extractDir;
    return null;
  }
}

/// 判定不通过时抛出，带上具体的 [blocker] 供调用方翻译成一句给用户看的原因。
class BookConvertBlockedException implements Exception {
  const BookConvertBlockedException(this.blocker);

  final BookConvertBlocker blocker;

  @override
  String toString() => 'BookConvertBlockedException: $blocker';
}
