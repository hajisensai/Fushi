/// 离线导入命令：`import epub|manga|text|auto` 与 `books backfill-isbn`。
///
/// ```
/// fushi_server import epub  <file.epub|.mobi|.azw3|dir…>           [--json]
/// fushi_server import manga <dir|archive|.mokuro|manga.json…> [--title t] [--json]
/// fushi_server import text  <file.txt…> [--title t] [--author a]  [--json]
/// fushi_server import auto  <path…>                                [--json]
/// fushi_server books backfill-isbn                                 [--json]
/// ```
///
/// 落库形态与服务端库扫描（`library_scanner.dart`）、代下载按域入库
/// （`discovery_import_host.dart`）一致：调的是同一批引擎导入原语，只是**不带
/// `sourceId`**——命令行导入等价于 app 里的手动导入，不属于任何库根，也就不会被
/// 库根对账回收。重复条目一律 `DuplicatePolicy.skip()`（批量后台，不交互）：同名已在库
/// 即跳过并如实报 `skipped`。
///
/// 已知边界（不是本命令能修的）：
/// - PDF：走引擎的 `PdfImporter`（PDFium 由 `initServerPdfium` 加载），与代下载同口径：
///   PDFium 加载不了报 `unsupportedOnThisHost`，文档本身打不开报 `documentUnreadable`。
/// - 坏掉的 EPUB / 漫画图包同样报 `documentUnreadable: <坏在哪里>`（`guardDiscoveryImport`），
///   只算这一本失败，后面的照样入库。
/// - `import auto` 对 zip / rar / 7z 小说包沿用代下载执行器的行为：解到**压缩包旁**
///   的同名目录再分类（执行器为下载目录设计，会在输入目录里留下解压产物）。
/// - zip / 7z / rar（含加密包）都由原生库 `fushi_compute` 解，不需要外部工具。无头服务端
///   没有口令来源，加密包报 `archivePasswordRequired`（漫画包抛
///   `MangaArchivePasswordException`）。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_isbn_backfill.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryImportOutcome;
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_executor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_probe.dart'
    show looksLikeImageArchiveInBackground;
import 'package:fushi_engine/media/manga/manga_folder_plan.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show ScanBookItem, classifyLocalSourceDirectory, listLocalSourceEntries;
import 'package:fushi_engine/media/library_scan/source_file_system.dart'
    show SourceFileEntry;
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart'
    show kMangaOcrOutDirName, kMangaOcrOutputFileName;
import 'package:fushi_engine/utils/archive/archive_volumes.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/discovery_import_host.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_runtime.dart';
import 'package:path/path.dart' as p;

String get kImportUsage => tr(
  '''
import epub  <file.epub|.mobi|.azw3|dir…>              导入 EPUB / Kindle 书（目录 = 递归收其中全部）
import manga <dir|archive|.mokuro|manga.json…> [--title t]
                                                     导入漫画（mokuro 卷 / 纯页图目录 / cbz·zip·cbr·rar·cb7 / 纯图 EPUB·MOBI·AZW3）
import text  <file.txt…> [--title t] [--author a]     文本（txt/md/html…）转 EPUB 后入库
import auto  <path…>                                  按扩展名 / 目录内容分域入库（书 / 漫画 / 有声书）
books backfill-isbn                                  给缺 ISBN 的存量 EPUB 回填 ISBN
（以上都支持 --json；重复条目跳过不报错）''',
  '''
import epub  <file.epub|.mobi|.azw3|dir…>              import EPUB / Kindle books (directory = recursively collect all of them)
import manga <dir|archive|.mokuro|manga.json…> [--title t]
                                                     import manga (mokuro volume / image-only directory / cbz·zip·cbr·rar·cb7 / image-only EPUB·MOBI·AZW3)
import text  <file.txt…> [--title t] [--author a]     convert text (txt/md/html…) to EPUB and import it
import auto  <path…>                                  import by extension / directory content (books / manga / audiobooks)
books backfill-isbn                                  backfill ISBN for existing EPUBs that lack one
(All of the above support --json; duplicates are skipped without error)''',
);

/// 漫画图包载体（与 `MangaArchiveImporter.importArchive` 能吃的格式一致；`.7z` 不在内：
/// 它只认 ZIP 容器 + 归档解包点处理的 rar/cbr/cb7）。
const Set<String> _kMangaArchiveExtensions = <String>{
  '.cbz',
  '.zip',
  '.cbr',
  '.rar',
  '.cb7',
};

/// `import auto` 的分域结果。
enum AutoImportKind {
  /// 书（EPUB / 文本 / PDF / 需要先解压的小说包）→ 执行器 novel 域。
  novel,

  /// 有声书（正文 + 字幕 + 音频）→ 执行器 audiobook 域（对齐落库）。
  audiobook,

  /// 漫画图包（cbz / cbr / cb7 / 图片 zip·rar）→ 执行器 manga 域。
  mangaArchive,

  /// 本地漫画卷（`.mokuro` / `manga.json` / 纯页图目录 / 纯图 EPUB）→ 同 `import manga`。
  mangaLocal,

  /// 认不出。
  unsupported,
}

class AutoImportRoute {
  const AutoImportRoute(
    this.kind, {
    this.files = const <String>[],
    this.reason,
  });

  final AutoImportKind kind;

  /// 目录输入时递归枚举出的文件（交给执行器的 `importPaths`）；单文件输入为空。
  final List<String> files;

  /// [AutoImportKind.unsupported] 的原因。
  final String? reason;
}

/// 报错里列给用户看的 EPUB 容器扩展名。
final String _kEpubFormats = kEpubContainerExtensions.join(' / ');

String _ext(String path) => p.extension(path).toLowerCase();

bool _isText(String path) {
  final String ext = _ext(path);
  return ext.isNotEmpty &&
      TextToEpub.supportedExtensions.contains(ext.substring(1));
}

bool _isMangaJson(String path) =>
    p.basename(path).toLowerCase() == kMangaOcrOutputFileName;

/// `import auto` 的分域判据（只读文件系统，不落库；单测直接调）。
///
/// 单文件按扩展名；zip / rar / epub 先看包里是不是纯图（`looksLikeImageArchive`，
/// 与漫画导入同一判据，跑在后台 isolate：服务端事件循环上同步整本解析一本几百 MB
/// 的文字 EPUB，期间所有请求都停住——BUG-4909 遗留）。给了 [db] 时 `.epub` 探测的
/// 解压落点建在书库根的 `.tmp-*`（崩溃残留归导入残留清扫管），不进系统临时目录。目录按内容，优先级：有音频 → 有声书；有 `.mokuro` →
/// 漫画卷；有漫画图包 → 漫画；有 EPUB / 文本 / PDF → 书；有页图目录 → 漫画卷；
/// 只剩 zip / rar / 7z → 书（执行器解开再分类）。书优先于页图是因为小说目录里常带
/// 封面图，而漫画目录里很少混正文。
Future<AutoImportRoute> routeAutoImport(
  String path, {
  FushiDatabase? db,
}) async {
  final FileSystemEntityType type = FileSystemEntity.typeSync(path);
  if (type == FileSystemEntityType.directory) {
    // 与库扫描同一份列目录 + 过滤（垃圾条目 / 下载暂存目录不参与路由，BUG-5658）。
    final List<String> files = <String>[
      for (final SourceFileEntry e in await listLocalSourceEntries(path))
        if (!e.isDirectory &&
            !p
                .split(p.relative(e.path, from: path))
                .contains(kMangaOcrOutDirName))
          e.path,
    ]..sort();
    if (files.isEmpty) {
      return AutoImportRoute(
        AutoImportKind.unsupported,
        reason: tr('空目录', 'Empty directory'),
      );
    }
    if (files.any(
      (String f) => AudiobookStorage.audioExtensions.contains(_ext(f)),
    )) {
      return AutoImportRoute(AutoImportKind.audiobook, files: files);
    }
    if (files.any((String f) => _ext(f) == '.mokuro' || _isMangaJson(f))) {
      return const AutoImportRoute(AutoImportKind.mangaLocal);
    }
    if (files.any(
      (String f) => const <String>{'.cbz', '.cbr', '.cb7'}.contains(_ext(f)),
    )) {
      return AutoImportRoute(AutoImportKind.mangaArchive, files: files);
    }
    if (files.any(
      (String f) => isEpubContainerPath(f) || _ext(f) == '.pdf' || _isText(f),
    )) {
      return AutoImportRoute(AutoImportKind.novel, files: files);
    }
    if (!planMangaFoldersInDirectory(Directory(path)).isEmpty) {
      return const AutoImportRoute(AutoImportKind.mangaLocal);
    }
    if (files.any(isDiscoveryArchivePath)) {
      return AutoImportRoute(AutoImportKind.novel, files: files);
    }
    return AutoImportRoute(
      AutoImportKind.unsupported,
      reason: tr(
        '目录里没有可导入的书 / 漫画 / 有声书',
        'No importable books / manga / audiobooks in the directory',
      ),
    );
  }
  final String ext = _ext(path);
  if (ext == '.mokuro' || _isMangaJson(path)) {
    return const AutoImportRoute(AutoImportKind.mangaLocal);
  }
  if (const <String>{'.cbz', '.cbr', '.cb7'}.contains(ext)) {
    return const AutoImportRoute(AutoImportKind.mangaArchive);
  }
  if (isEpubContainerPath(path)) {
    return await looksLikeImageArchiveInBackground(path, db: db)
        ? const AutoImportRoute(AutoImportKind.mangaLocal)
        : const AutoImportRoute(AutoImportKind.novel);
  }
  if (ext == '.zip' || ext == '.rar') {
    return await looksLikeImageArchiveInBackground(path, db: db)
        ? const AutoImportRoute(AutoImportKind.mangaArchive)
        : const AutoImportRoute(AutoImportKind.novel);
  }
  if (ext == '.7z' || ext == '.pdf' || _isText(path)) {
    return const AutoImportRoute(AutoImportKind.novel);
  }
  // 分卷包：第一卷当整个包（执行器解开再分类），后续卷随第一卷解开、不单独导入。
  if (isFirstSplitArchiveVolume(path)) {
    return const AutoImportRoute(AutoImportKind.novel);
  }
  if (isLaterSplitArchiveVolume(path)) {
    return AutoImportRoute(
      AutoImportKind.unsupported,
      reason: tr(
        '分卷压缩包的后续卷：从第一卷（.001）导入',
        'Later volume of a split archive: import the first volume (.001)',
      ),
    );
  }
  if (AudiobookStorage.audioExtensions.contains(ext) ||
      kDiscoverySubtitleExtensions.contains(ext)) {
    // 单个音频 / 字幕凑不齐有声书三件套：交给执行器按缺哪样给出稳定原因码。
    return const AutoImportRoute(AutoImportKind.audiobook);
  }
  return AutoImportRoute(
    AutoImportKind.unsupported,
    reason: tr(
      '认不出的文件类型 ${ext.isEmpty ? '(无扩展名)' : ext}',
      'Unrecognized file type ${ext.isEmpty ? '(no extension)' : ext}',
    ),
  );
}

/// 一个输入（或输入展开出的一卷）的导入结果。
class ImportItem {
  ImportItem({required this.path, required this.domain});

  final String path;

  /// `book` / `manga` / `audiobook`；认不出时 `unknown`。
  final String domain;

  /// `imported` / `skipped`（同名已在库）/ `failed`。
  String status = 'failed';
  final List<String> bookKeys = <String>[];
  String? error;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'domain': domain,
    'status': status,
    'bookKeys': bookKeys,
    if (error != null) 'error': error,
  };
}

/// 一次 import 命令的执行器：持有数据库与日志，按域调引擎导入原语。
class _Importer {
  _Importer(this.db, this.log, this.err)
    : _executor = DiscoveryImportExecutor(
        importers: buildServerDiscoveryImporters(db),
        subtitleLangCode: kLearningLanguageCode,
      );

  final FushiDatabase db;
  final ServerLog log;
  final StringSink err;
  final DiscoveryImportExecutor _executor;

  /// 跑一个导入动作，把「返回 key / 返回 null（重复）/ 抛业务异常」统一落进 [item]。
  Future<ImportItem> _run(
    ImportItem item,
    Future<List<String>?> Function() action,
  ) async {
    err.writeln(
      tr(
        '导入 ${item.domain}: ${item.path}',
        'Importing ${item.domain}: ${item.path}',
      ),
    );
    try {
      return _settle(item, await action());
    } on Exception catch (e, stack) {
      return _fail(item, e, stack);
    }
  }

  static ImportItem _settle(ImportItem item, List<String>? keys) {
    if (keys == null || keys.isEmpty) {
      item.status = 'skipped';
    } else {
      item
        ..status = 'imported'
        ..bookKeys.addAll(keys);
    }
    return item;
  }

  ImportItem _fail(ImportItem item, Object error, StackTrace? stack) {
    switch (error) {
      case DuplicateImportCancelledException():
        item.status = 'skipped';
      case DiscoveryImportBlockedException(:final blocker, :final detail):
        item.error = detail == null ? blocker.name : '${blocker.name}: $detail';
      default:
        item.error = '$error';
        log.log('cli.import(${item.path})', error, stack);
    }
    return item;
  }

  static List<String>? _one(String? key) => key == null ? null : <String>[key];

  Future<List<ImportItem>> epub(String path) async {
    // 目录：与库扫描同一份列目录 + 过滤 + 归类判据（垃圾条目 / 下载暂存目录不算书，
    // BUG-5658）；服务端不收 PDF（与库根扫描同一项宿主能力）。
    final List<String> files = FileSystemEntity.isDirectorySync(path)
        ? (<String>[
            for (final ScanBookItem item in (await classifyLocalSourceDirectory(
              path,
              kind: SourceLibraryKind.book,
              includePdf: false,
            )).plan.books)
              item.bookPath,
          ]..sort())
        : <String>[path];
    if (files.isEmpty) {
      return <ImportItem>[
        ImportItem(path: path, domain: 'book')
          ..error = tr(
            '目录里没有 $_kEpubFormats',
            'No $_kEpubFormats in the directory',
          ),
      ];
    }
    return <ImportItem>[
      for (final String file in files)
        await _run(
          ImportItem(path: file, domain: 'book'),
          () async => _one(await importDiscoveryEpub(db, file)),
        ),
    ];
  }

  Future<ImportItem> text(String path, {String? title, String? author}) =>
      _run(ImportItem(path: path, domain: 'book'), () async {
        if (title == null && author == null) {
          return _one(await importDiscoveryText(db, path));
        }
        // 与 `importDiscoveryText` 同路（TextToEpub → EpubImporter.import），只多了
        // 用户给定的标题 / 作者。
        final String effectiveTitle = title ?? discoveryImportStem(path);
        final Uint8List bytes = await TextToEpub.convert(
          file: File(path),
          title: effectiveTitle,
          language: BookLanguageEvidence.none,
          chapterRule: await textChapterRuleFor(db, effectiveTitle),
          author: author,
        );
        return _one(
          await EpubImporter.import(
            db: db,
            bytes: bytes,
            fileName: '$effectiveTitle.epub',
            policy: const DuplicatePolicy.skip(),
          ),
        );
      });

  /// 漫画：目录 = 引擎归组出的每个 `.mokuro` 卷 / 纯页图卷各一行（与库扫描同口径），
  /// 再加目录里的图包与 `manga.json`；单文件按格式分派。[title] 只在恰好一卷时生效。
  Future<List<ImportItem>> manga(String path, {String? title}) async {
    if (!FileSystemEntity.isDirectorySync(path)) {
      return <ImportItem>[await _mangaFile(path, title: title)];
    }
    final MangaFolderPlan plan = planMangaFoldersInDirectory(Directory(path));
    final List<String> extras = <String>[
      for (final SourceFileEntry e in await listLocalSourceEntries(path))
        if (!e.isDirectory &&
            (_kMangaArchiveExtensions.contains(_ext(e.path)) ||
                _isMangaJson(e.path)) &&
            !p
                .split(p.relative(e.path, from: path))
                .contains(kMangaOcrOutDirName))
          e.path,
    ]..sort();
    // `<目录>/manga_ocr_out/manga.json` 是对本目录跑 OCR 的产物：页 url 相对本目录。
    final File ocrOut = File(
      p.join(path, kMangaOcrOutDirName, kMangaOcrOutputFileName),
    );
    final int volumes =
        plan.mokuroPaths.length +
        plan.imageFolders.length +
        extras.length +
        (ocrOut.existsSync() ? 1 : 0);
    if (volumes == 0) {
      return <ImportItem>[
        ImportItem(path: path, domain: 'manga')
          ..error = tr(
            '目录里没有可导入的漫画卷',
            'No importable manga volumes in the directory',
          ),
      ];
    }
    if (title != null && volumes > 1) {
      err.writeln(
        tr(
          '目录里有 $volumes 卷，--title 只对单卷生效，已忽略',
          'The directory has $volumes volumes; --title only applies to a single volume and was ignored',
        ),
      );
    }
    final String? single = volumes == 1 ? title : null;
    final List<ImportItem> items = <ImportItem>[];
    if (ocrOut.existsSync()) {
      // 有 OCR 产物时本目录就是一卷（页图目录 + 文字层），不再把页图目录另导一遍。
      items.add(
        await _mangaFile(ocrOut.path, title: single ?? p.basename(path)),
      );
      return items;
    }
    for (final String mokuro in plan.mokuroPaths) {
      items.add(await _mangaFile(mokuro, title: single));
    }
    for (final String folder in plan.imageFolders) {
      items.add(
        await _run(
          ImportItem(path: folder, domain: 'manga'),
          () async => _one(
            await MangaImporter.importFromImageFolder(
              db: db,
              imageDirPath: folder,
              title: single ?? plan.imageFolderTitle(folder),
              policy: const DuplicatePolicy.skip(),
            ),
          ),
        ),
      );
    }
    for (final String file in extras) {
      items.add(await _mangaFile(file, title: single));
    }
    return items;
  }

  Future<ImportItem> _mangaFile(String path, {String? title}) {
    final ImportItem item = ImportItem(path: path, domain: 'manga');
    final String ext = _ext(path);
    if (ext == '.mokuro') {
      return _run(
        item,
        () async => _one(
          await MangaImporter.importFromMokuroPath(
            db: db,
            mokuroPath: path,
            title: title,
            policy: const DuplicatePolicy.skip(),
          ),
        ),
      );
    }
    if (_isMangaJson(path)) {
      // OCR 产物落在 `<页图目录>/manga_ocr_out/manga.json`，页 url 相对页图目录。
      final Directory parent = File(path).parent;
      final String imageRoot = p.basename(parent.path) == kMangaOcrOutDirName
          ? parent.parent.path
          : parent.path;
      return _run(
        item,
        () async => _one(
          await MangaImporter.importFromMangaJson(
            db: db,
            mangaJsonPath: path,
            imageRootPath: imageRoot,
            title: title ?? p.basename(imageRoot),
            policy: const DuplicatePolicy.skip(),
          ),
        ),
      );
    }
    if (_kMangaArchiveExtensions.contains(ext) || isEpubContainerPath(path)) {
      return _run(
        item,
        () async => _one(
          await MangaArchiveImporter.importArchive(
            db: db,
            archivePath: path,
            title: title ?? discoveryImportStem(path),
            policy: const DuplicatePolicy.skip(),
          ),
        ),
      );
    }
    item.error = tr(
      '不是漫画卷（只收目录 / .mokuro / manga.json / cbz·zip·cbr·rar·cb7 / 纯图 EPUB·MOBI·AZW3）',
      'Not a manga volume (only directories / .mokuro / manga.json / cbz·zip·cbr·rar·cb7 / image-only EPUB·MOBI·AZW3 are accepted)',
    );
    return Future<ImportItem>.value(item);
  }

  Future<List<ImportItem>> auto(String path) async {
    final AutoImportRoute route = await routeAutoImport(path, db: db);
    switch (route.kind) {
      case AutoImportKind.mangaLocal:
        return manga(path);
      case AutoImportKind.unsupported:
        return <ImportItem>[
          ImportItem(path: path, domain: 'unknown')..error = route.reason,
        ];
      case AutoImportKind.novel:
        return _executorImport(
          path,
          DiscoveryMediaKind.novel,
          'book',
          route.files,
        );
      case AutoImportKind.audiobook:
        return _executorImport(
          path,
          DiscoveryMediaKind.audiobook,
          'audiobook',
          route.files,
        );
      case AutoImportKind.mangaArchive:
        return _executorImport(
          path,
          DiscoveryMediaKind.manga,
          'manga',
          route.files,
        );
    }
  }

  /// 交给代下载同一个执行器（分类 → 需要时解压 → 域原语）。目录 / 压缩包里有多本时
  /// 逐本一条结果（与 `import epub <目录>` 同口径）；单本或整包级的失败（解不开、
  /// 分类不出）是 [path] 自己一条。
  Future<List<ImportItem>> _executorImport(
    String path,
    DiscoveryMediaKind kind,
    String domain,
    List<String> files,
  ) async {
    final List<ImportItem> packed = <ImportItem>[];
    void onPackItem(
      String file,
      DiscoveryImportOutcome? outcome,
      Object? error,
      StackTrace? stack,
    ) {
      final ImportItem item = ImportItem(path: file, domain: domain);
      packed.add(
        outcome == null
            ? _fail(item, error!, stack)
            : _settle(item, _keysOf(outcome)),
      );
    }

    final ImportItem whole = await _run(
      ImportItem(path: path, domain: domain),
      () async {
        try {
          return _keysOf(
            files.isEmpty
                ? await _executor.importFile(
                    kind,
                    File(path),
                    onPackItem: onPackItem,
                  )
                : await _executor.importPaths(
                    kind,
                    files,
                    onPackItem: onPackItem,
                  ),
          );
        } on Exception {
          // 逐本结果里已经记过。
          if (packed.isNotEmpty) return null;
          rethrow;
        }
      },
    );
    return packed.isEmpty ? <ImportItem>[whole] : packed;
  }

  static List<String>? _keysOf(DiscoveryImportOutcome outcome) =>
      outcome.importedCount == 0 ? null : <String>[?outcome.summary];
}

class ImportCommands extends CliModule {
  const ImportCommands();

  @override
  List<String> get commands => const <String>['import', 'books'];

  @override
  void register(ArgParser parser) {
    final ArgParser import = parser.addCommand('import');
    addJsonFlag(import.addCommand('epub'));
    addJsonFlag(import.addCommand('manga')).addOption(
      'title',
      help: tr('卷标题（只对单卷生效）', 'Volume title (only applies to a single volume)'),
    );
    addJsonFlag(import.addCommand('text'))
      ..addOption(
        'title',
        help: tr('书名（缺省取文件名）', 'Book title (defaults to the file name)'),
      )
      ..addOption('author', help: tr('作者', 'Author'));
    addJsonFlag(import.addCommand('auto'));
    addJsonFlag(parser.addCommand('books').addCommand('backfill-isbn'));
  }

  @override
  String get usage => kImportUsage;

  @override
  Future<ExitCode> run(String name, ArgResults command, CliContext ctx) async {
    final CommandIo io = ctx.io;
    final ArgResults? leaf = command.command;
    if (name == 'books') {
      if (leaf == null) {
        return io.usage(
          tr('缺少子命令', 'Missing subcommand'),
          'books backfill-isbn [--json]',
        );
      }
      return ctx.withRuntime((ServerRuntime rt) => _backfillIsbn(rt, io));
    }
    if (leaf == null) {
      return io.usage(
        tr('缺少子命令', 'Missing subcommand'),
        'import epub|manga|text|auto <path…> [--json]',
      );
    }
    return _import(leaf, ctx);
  }

  Future<ExitCode> _import(ArgResults leaf, CliContext ctx) async {
    final CommandIo io = ctx.io;
    final String sub = leaf.name!;
    final String usageLine = switch (sub) {
      'epub' => 'import epub <file.epub|.mobi|.azw3|dir…> [--json]',
      'manga' =>
        'import manga <dir|archive|.mokuro|manga.json…> [--title t] [--json]',
      'text' => 'import text <file.txt…> [--title t] [--author a] [--json]',
      _ => 'import auto <path…> [--json]',
    };
    if (leaf.rest.isEmpty) {
      return io.usage(tr('缺少输入路径', 'Missing input path'), usageLine);
    }
    final List<String> paths = <String>[
      for (final String raw in leaf.rest) p.normalize(p.absolute(raw)),
    ];
    final String? title = leaf.options.contains('title')
        ? leaf['title'] as String?
        : null;
    final String? author = leaf.options.contains('author')
        ? leaf['author'] as String?
        : null;
    if (title != null && paths.length != 1) {
      return io.usage(
        tr('--title 只能配一个输入', '--title only works with a single input'),
        usageLine,
      );
    }
    final List<String> missing = <String>[
      for (final String path in paths)
        if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound)
          path,
    ];
    if (missing.isNotEmpty) {
      return io.fail(
        kExitNoInput,
        missing
            .map((String path) => tr('找不到: $path', 'Not found: $path'))
            .join('\n'),
      );
    }
    if (sub == 'epub') {
      for (final String path in paths) {
        if (!FileSystemEntity.isDirectorySync(path) &&
            !isEpubContainerPath(path)) {
          return io.usage(
            tr('不是 $_kEpubFormats: $path', 'Not one of $_kEpubFormats: $path'),
            usageLine,
          );
        }
      }
    }
    if (sub == 'text') {
      for (final String path in paths) {
        if (FileSystemEntity.isDirectorySync(path) ||
            !TextToEpub.isSupported(path)) {
          return io.usage(
            tr(
              '不支持的文本格式: $path（支持 ${TextToEpub.supportedExtensions.join(' / ')}）',
              'Unsupported text format: $path (supported: ${TextToEpub.supportedExtensions.join(' / ')})',
            ),
            usageLine,
          );
        }
      }
    }
    return ctx.withRuntime((ServerRuntime rt) async {
      final _Importer importer = _Importer(rt.db, rt.log, io.err);
      final List<ImportItem> items = <ImportItem>[];
      for (final String path in paths) {
        switch (sub) {
          case 'epub':
            items.addAll(await importer.epub(path));
          case 'manga':
            items.addAll(await importer.manga(path, title: title));
          case 'text':
            items.add(await importer.text(path, title: title, author: author));
          default:
            items.addAll(await importer.auto(path));
        }
      }
      return _report(items, io);
    });
  }

  ExitCode _report(List<ImportItem> items, CommandIo io) {
    int count(String status) =>
        items.where((ImportItem i) => i.status == status).length;
    final int imported = count('imported');
    final int skipped = count('skipped');
    final int failed = count('failed');
    if (io.json) {
      io.writeJson(<String, Object?>{
        'imported': imported,
        'skipped': skipped,
        'failed': failed,
        'items': <Map<String, Object?>>[
          for (final ImportItem i in items) i.toJson(),
        ],
      });
    } else {
      for (final ImportItem i in items) {
        switch (i.status) {
          case 'imported':
            io.out.writeln('imported  ${i.bookKeys.join(', ')}  ← ${i.path}');
          case 'skipped':
            io.out.writeln(
              tr(
                'skipped   （同名已在库）${i.path}',
                'skipped   (same name already in the library) ${i.path}',
              ),
            );
          default:
            io.out.writeln('failed    ${i.path}: ${i.error}');
        }
      }
      io.out.writeln(
        tr(
          '导入完成: +$imported, 跳过 $skipped, 失败 $failed',
          'Import done: +$imported, skipped $skipped, failed $failed',
        ),
      );
    }
    return batchExitCode(done: imported + skipped, failed: failed);
  }

  Future<ExitCode> _backfillIsbn(ServerRuntime rt, CommandIo io) async {
    final int written = await backfillEpubIsbns(rt.db);
    if (io.json) {
      io.writeJson(<String, Object?>{'written': written});
    } else {
      io.out.writeln(
        tr('已回填 ISBN: $written 本', 'ISBN backfilled: $written books'),
      );
    }
    return kExitOk;
  }
}
