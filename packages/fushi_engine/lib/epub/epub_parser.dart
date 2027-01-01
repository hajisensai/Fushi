import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart'
    show WriteResidueKind, deleteWriteResidueSync, runIsolateWithRoots;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'package:fushi_engine/epub/book_original_layout.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/epub/epub_series.dart';
import 'package:fushi_engine/epub/isbn.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart'
    show TextChapterRule, kTextChapterRuleMetaName;
import 'package:fushi_engine/utils/archive/native_zip.dart';

/// EPUB 本身的 zip 容器坏了：下载被截断（缺中央目录 / 尾记录）、条目 CRC 不符、
/// deflate 流损坏等。与「EPUB 结构不合规」（缺 OPF 等）区分开，UI 据此提示用户
/// 「文件不完整或已损坏，请重新下载」，而不是甩出 archive 包的英文异常原文。
///
/// 继承 [FormatException]：替换的正是 archive 抛的 `FormatException` /
/// `ArchiveException`（后者也继承 [FormatException]），既有 `on FormatException`
/// 的捕获照常命中。只带字符串字段，可原样穿过 `Isolate.run` 的边界。
class EpubArchiveCorruptException extends FormatException {
  const EpubArchiveCorruptException(super.message);

  @override
  String toString() => 'EpubArchiveCorruptException: $message';
}

/// Pure Dart EPUB parser — no native FFI, no WebView, no IndexedDB.
///
/// Two entry points:
/// - [parse]: takes raw ZIP bytes, extracts to `extractDir`, returns [EpubBook].
/// - [parseFromExtracted]: re-parses an already-extracted directory (e.g. after
///   app restart, when the book is already on disk).
class EpubParser {
  /// 测试计数：从磁盘读 zip 中央目录（[openStagedFromPath] / [parseSyncFromPath]）
  /// 的次数。只在本 isolate 内计数（HBK-AUDIT-013：漫画整卷导入一本 EPUB 只读一次）。
  @visibleForTesting
  static int debugZipDirectoryReadCount = 0;

  /// 测试计数：[parseFromExtracted]（container / OPF / spine 解析）的次数。只在本
  /// isolate 内计数。
  @visibleForTesting
  static int debugParseFromExtractedCount = 0;

  /// `ZipDecoder().decodeBytes(bytes, verify: true)` 的等价物：先不校验地解码，再在
  /// 返回前逐条解压并用 native/fushi_compute 的 CRC-32 核对（包内纯 Dart CRC 是瓶颈）。
  /// 与 `verify: true` 一致：全部条目都核对，核对完才交给调用方解压落盘。
  /// zip 层的任何失败（找不到尾记录、条目解压失败、CRC 不符）统一抛
  /// [EpubArchiveCorruptException]，`message` 保留 archive 的原始原因供日志诊断。
  static Archive _decodeVerified(Uint8List bytes) =>
      _corruptAsEpubException(() {
        final Archive archive = ZipDecoder().decodeBytes(bytes);
        for (final ArchiveFile file in archive.files) {
          final Object? content = file.content;
          if (content is List<int> && ffcCrc32(content) != file.crc32) {
            throw EpubArchiveCorruptException(
              'Invalid CRC for file in archive: ${file.name}',
            );
          }
        }
        return archive;
      });

  /// Parse EPUB [bytes], extract to [extractDir], return [EpubBook].
  static Future<EpubBook> parse(Uint8List bytes, String extractDir) async {
    return parseSync(bytes, extractDir);
  }

  /// Synchronous parse — safe for use in `compute()` isolates.
  static EpubBook parseSync(Uint8List bytes, String extractDir) {
    // HBK-AUDIT-106: verify: true enables per-entry CRC32 checks so a corrupt
    // deflate stream surfaces as an error instead of being extracted as silent
    // garbage (mojibake / broken images).
    final Archive archive = _decodeVerified(bytes);
    _extractArchive(
      archive,
      extractDir,
      (ArchiveFile file, String path) =>
          File(path).writeAsBytesSync(file.content as List<int>),
    );
    return parseFromExtracted(extractDir);
  }

  /// 从磁盘上的 [filePath] 流式解压到 [extractDir] 并解析。
  ///
  /// 只读中央目录，条目逐个原生解压落盘（[extractZipEntryToFile]，每次一个 4 MB
  /// 读块），边写边核对 CRC-32（HBK-AUDIT-106 的校验语义不变）。此前是
  /// `readAsBytesSync` 整本读进内存、再把每个条目解压缓存在 `ArchiveFile` 上做
  /// CRC：峰值≈文件体积 + 全部解压内容，2 GiB 以上的纯图 EPUB 漫画在移动端直接
  /// 内存耗尽。
  ///
  /// 容器损坏（缺尾记录 / CRC 不符 / deflate 坏）抛 [EpubArchiveCorruptException]；
  /// 这时若 [extractDir] 是本次新建的，连同写了一半的条目一起删掉。
  ///
  /// [includeImageSpineItems]：见 [parseFromExtracted]。
  ///
  /// 以下三个参数只有漫画导入（`MangaArchiveImporter`）传，书籍导入不传、行为不变：
  /// - [cap]：按实际解出字节封顶（[ZipExtractionCap]），超限抛
  ///   [ZipExtractionLimitException]（不换成 [EpubArchiveCorruptException]）；
  /// - [extractEntry]：返回 false 的文件条目不落盘（「是不是纯图漫画」的探测只要
  ///   container / OPF / spine 文档，不必把每张页图解出来）；
  /// - [onEntryExtracted]：每落盘一个文件条目回调一次，供进度条推进。
  static EpubBook parseSyncFromPath(
    String filePath,
    String extractDir, {
    bool includeImageSpineItems = false,
    ZipExtractionCap? cap,
    bool Function(String entryName)? extractEntry,
    void Function()? onEntryExtracted,
  }) {
    final EpubStagedExtraction staged = openStagedFromPath(
      filePath,
      extractDir,
      includeImageSpineItems: includeImageSpineItems,
      cap: cap,
      deferEntry: extractEntry == null
          ? null
          : (String name) => !extractEntry(name),
      onEntryExtracted: onEntryExtracted,
    );
    staged.close();
    return staged.book;
  }

  /// 分两段解压的 [parseSyncFromPath]：中央目录**只读一次**，先解 [deferEntry]
  /// 返回 false 的条目（null = 全部）并解析出 [EpubStagedExtraction.book]，调用方
  /// 看过这本书再决定要不要 [EpubStagedExtraction.extractDeferred] 补解其余条目
  /// （HBK-AUDIT-013）。
  ///
  /// 给「先凭 container / OPF / spine 定性、再解页图」的漫画整卷导入用：此前它调
  /// 两遍 [parseSyncFromPath]，中央目录、OPF / spine、章节页图引用都做两遍。补解的
  /// 只是页图等资源文件；书的章节 / 资源表 / 系列只由 OPF 与 spine 文档决定，第一段
  /// 解析出的 [EpubStagedExtraction.book] 补解之后照样成立（唯一看盘上图片在不在的
  /// 是封面回退，漫画导入不用它）。
  ///
  /// 失败语义与 [parseSyncFromPath] 相同：容器损坏抛 [EpubArchiveCorruptException]，
  /// [extractDir] 若是本次新建的就连同写了一半的条目一起删；超出 [cap] 抛
  /// [ZipExtractionLimitException]。正常返回后调用方必须
  /// [EpubStagedExtraction.close]。
  ///
  /// [filePath] 也可以是 Kindle 书（mobi / azw / azw3，按内容认，见
  /// [epubContainerKindSync]）：原生库把它展开成同一种目录树，其余一字不变。给了
  /// [deferEntry] 时第一段只写文档与样式，第二段写图片与字体（Kindle 没有可逐条挑的条目名，
  /// 按这条固定的界线分）；[onEntryExtracted] 按写出的文件数回调。有加密 / 不支持的抛
  /// [KindleBookRejectedException]，坏文件同样是 [EpubArchiveCorruptException]。
  static EpubStagedExtraction openStagedFromPath(
    String filePath,
    String extractDir, {
    bool includeImageSpineItems = false,
    ZipExtractionCap? cap,
    bool Function(String entryName)? deferEntry,
    void Function()? onEntryExtracted,
  }) {
    final Directory dir = Directory(extractDir);
    final bool createdHere = !dir.existsSync();
    final _EpubContainer container = switch (epubContainerKindSync(filePath)) {
      EpubContainerKind.zip => _ZipContainer.open(
        filePath,
        extractDir,
        cap: cap,
        deferEntry: deferEntry,
        onEntryExtracted: onEntryExtracted,
      ),
      EpubContainerKind.kindle => _KindleContainer(
        filePath,
        extractDir,
        cap: cap,
        staged: deferEntry != null,
        onEntryExtracted: onEntryExtracted,
      ),
    };
    final EpubStagedExtraction staged = EpubStagedExtraction._(
      container: container,
      extractDir: extractDir,
      createdHere: createdHere,
    );
    try {
      container.extractStage(deferred: false);
      staged.book = parseFromExtracted(
        extractDir,
        includeImageSpineItems: includeImageSpineItems,
      );
      return staged;
    } catch (e) {
      container.close();
      if (e is EpubArchiveCorruptException) staged._deleteCreatedDir();
      rethrow;
    }
  }

  /// zip 层的 [FormatException]（含 archive 的 `ArchiveException`）统一换成
  /// [EpubArchiveCorruptException]，与 [_decodeVerified] 同口径。[RangeError] 也算：理由见 [decodeZip]。
  static T _corruptAsEpubException<T>(T Function() action) {
    try {
      return action();
    } on EpubArchiveCorruptException {
      rethrow;
    } on FormatException catch (e) {
      throw EpubArchiveCorruptException(e.message);
    } on RangeError catch (e) {
      throw EpubArchiveCorruptException('Corrupt zip: $e');
    }
  }

  /// 只读 OPF 元数据里的 `dc:language`，不解压、不解析 spine——给「导入前就要知道
  /// 书是什么语言」的轻量场景（转录弹层的语言初值）。不是 EPUB / 缺 container.xml
  /// / 缺 OPF / 没写语言一律返回 null；zip 或 XML 本身坏了照常抛，由调用方决定
  /// 记日志还是忽略（不在这里吞）。
  static String? readLanguageSync(String filePath) =>
      _readOpfMetadataSync(filePath, 'language');

  /// 只读 OPF 元数据里的 `dc:title`（同 [readLanguageSync] 的轻量读法与失败语义）。
  /// 给「导入前就要知道这本书会不会撞上库里的同名书」用——有声书自动转录在
  /// 排几个小时的转录之前先查重。
  static String? readTitleSync(String filePath) =>
      _readOpfMetadataSync(filePath, 'title');

  /// 只解压 container.xml 与 OPF 两个条目（各自核对 CRC）：此前整本读进内存并把
  /// 所有条目都解压校验一遍，导入前查个语言 / 标题就要为一本大书付出整本解压。
  static String? _readOpfMetadataSync(String filePath, String name) {
    if (epubContainerKindSync(filePath) == EpubContainerKind.kindle) {
      return _parseMetadata(
        XmlDocument.parse(_inspectKindle(filePath).opf),
        name,
      );
    }
    final InputFileStream input = InputFileStream(filePath);
    try {
      final Archive archive = _corruptAsEpubException(() => decodeZip(input));
      final ArchiveFile? container = _findArchiveFile(
        archive,
        p.posix.join('META-INF', 'container.xml'),
      );
      if (container == null) return null;
      final XmlDocument containerXml = XmlDocument.parse(
        decodeEpubText(_verifiedContent(container)),
      );
      final String? rootfilePath = _findRootfilePath(containerXml);
      if (rootfilePath == null) return null;
      final ArchiveFile? opf = _findArchiveFile(archive, rootfilePath);
      if (opf == null) return null;
      final XmlDocument opfXml = XmlDocument.parse(
        decodeEpubText(_verifiedContent(opf)),
      );
      return _parseMetadata(opfXml, name);
    } finally {
      input.closeSync();
    }
  }

  /// Kindle 书 [filePath] 里有几张图（含封面缩略图）；只读头部，不解正文。
  static int kindleImageCountSync(String filePath) =>
      _inspectKindle(filePath).images;

  /// 在后台 isolate 里跑 [kindleImageCountSync]（闭包只捕获路径）。
  static Future<int> kindleImageCount(String filePath) =>
      runIsolateWithRoots(() => kindleImageCountSync(filePath));

  static FfcKindleInfo _inspectKindle(String filePath) => kindleCall(
    filePath,
    action: () => ffcKindleInspectSync(filePath),
    corrupt: EpubArchiveCorruptException.new,
    tooLarge: ZipExtractionLimitException.new,
  );

  /// 解压单个条目并核对 CRC-32（不符抛 [EpubArchiveCorruptException]）。
  static List<int> _verifiedContent(ArchiveFile file) {
    final List<int> content = _corruptAsEpubException(
      () => file.content as List<int>,
    );
    if (ffcCrc32(content) != file.crc32) {
      throw EpubArchiveCorruptException(
        'Invalid CRC for file in archive: ${file.name}',
      );
    }
    return content;
  }

  /// 按 zip 内路径找条目：先精确匹配，再大小写不敏感（与 [_findContainerXml] 对
  /// 磁盘目录的宽容一致——有些打包器把 `META-INF` 写成小写）。
  static ArchiveFile? _findArchiveFile(Archive archive, String zipPath) {
    final String wanted = zipPath.replaceAll('\\', '/');
    final String wantedLower = wanted.toLowerCase();
    ArchiveFile? loose;
    for (final ArchiveFile file in archive.files) {
      if (!file.isFile) continue;
      final String name = file.name.replaceAll('\\', '/');
      if (name == wanted) return file;
      if (loose == null && name.toLowerCase() == wantedLower) loose = file;
    }
    return loose;
  }

  /// v115：只读**已解压**目录里的 container.xml + OPF，返回规范化后的 ISBN-13
  /// （见 [normalizeIsbn13]）；不解析 spine / 目录、不读正文。给存量书回填
  /// `epub_books.isbn` 用（`backfillEpubIsbns`）。缺 container / OPF 或包里没有
  /// 合法 ISBN 返回 null；XML 本身坏了照常抛，由调用方决定记日志还是跳过。
  static String? readIsbnFromExtracted(String extractDir) {
    final XmlDocument? opf = _readExtractedOpf(extractDir);
    return opf == null ? null : _parseIsbn(opf);
  }

  /// 只读已解压书的 OPF 标题，不解析正文。缺标题时与首次导入一样回退文件名。
  static String? readExtractedTitle(String extractDir, String fileName) {
    final XmlDocument? opf = _readExtractedOpf(extractDir);
    if (opf == null) return null;
    return _parseMetadata(opf, 'title') ?? p.basenameWithoutExtension(fileName);
  }

  static XmlDocument? _readExtractedOpf(String extractDir) {
    final File? containerFile = _findContainerXml(extractDir);
    if (containerFile == null) return null;
    final String? rootfilePath = _findRootfilePath(
      XmlDocument.parse(_readText(containerFile)),
    );
    if (rootfilePath == null) return null;
    final File opfFile = File(p.join(extractDir, rootfilePath));
    if (!opfFile.existsSync()) return null;
    return XmlDocument.parse(_readText(opfFile));
  }

  /// 只读**已解压**目录里的 container.xml + OPF，返回 OPF 声明的系列（见
  /// [parseEpubSeries]）；给存量书回填系列用（`backfillEpubSeries`）。缺 container /
  /// OPF 或没有声明返回 null；XML 坏了照常抛。
  static EpubSeries? readSeriesFromExtracted(String extractDir) {
    final XmlDocument? opf = _readExtractedOpf(extractDir);
    return opf == null ? null : parseEpubSeries(opf);
  }

  /// Parse an already-extracted EPUB directory.
  ///
  /// [includeImageSpineItems]（BUG-3845 / OjZ-K53WBY）：EPUB 3 允许 spine 项直接
  /// 是 SVG 内容文档（`image/svg+xml`），固定版式漫画有的就是每页一个
  /// `<svg><image xlink:href="p-001.jpg"/></svg>`。默认（书籍 / 阅读器路径）仍只收
  /// HTML 类 spine 项——阅读器只按 HTML 注入分页脚本，且把 SVG 项插进 chapters 会
  /// 移位存量书 chaptersJson 里的章号。漫画导入只从章节里取页图、不渲染章节，传
  /// true 把 SVG 项也收成章节，否则这类书整本 0 章、抛「no readable chapters」。
  ///
  /// 同一开关也收 spine 项**直接就是位图**（`image/jpeg` 等）的书（反馈
  /// 8NPHawEd0I：Open Manga Format 的集英社电子版，`standard.opf` 的 spine 逐页
  /// 引用 JPEG，没有任何 XHTML 页）。这类章节本身就是页图（[EpubChapter
  /// .isRasterImage]），漫画导入从它取图，不读成 HTML。
  static EpubBook parseFromExtracted(
    String extractDir, {
    bool includeImageSpineItems = false,
  }) {
    debugParseFromExtractedCount += 1;
    final File? containerFile = _findContainerXml(extractDir);
    if (containerFile == null) {
      throw const FormatException(
        'Invalid EPUB: missing META-INF/container.xml',
      );
    }
    final XmlDocument containerXml = XmlDocument.parse(
      _readText(containerFile),
    );
    final String? rootfilePath = _findRootfilePath(containerXml);
    if (rootfilePath == null) {
      throw const FormatException('Invalid EPUB: no rootfile in container.xml');
    }

    final File opfFile = File(p.join(extractDir, rootfilePath));
    if (!opfFile.existsSync()) {
      throw FormatException('Invalid EPUB: OPF not found: $rootfilePath');
    }
    final String opfDir = p.dirname(opfFile.path);
    final XmlDocument opfXml = XmlDocument.parse(_readText(opfFile));
    // 整本书的 href 越界解析共用这一个根（根目录只 canonicalize 一次）。
    final EpubExtractRoot root = EpubExtractRoot(extractDir);

    final Map<String, _ManifestItem> manifest = _parseManifest(opfXml);
    final List<EpubChapter> chapters = _parseSpine(
      opfXml,
      manifest,
      opfDir,
      root,
      includeImageSpineItems: includeImageSpineItems,
    );
    if (chapters.isEmpty) {
      throw const FormatException('EPUB spine contains no readable chapters');
    }

    final String title =
        _parseMetadata(opfXml, 'title') ??
        p.basenameWithoutExtension(extractDir);
    final String? author = _parseMetadata(opfXml, 'creator');
    final String? language = _parseMetadata(opfXml, 'language');
    final String? isbn = _parseIsbn(opfXml);
    final String? coverHref = _parseCoverHref(opfXml, manifest, opfDir, root);
    final List<EpubTocItem> toc = _parseToc(opfXml, manifest, opfDir, root);
    final String? renditionSpread = _parseRenditionSpread(opfXml);
    final String? pageProgressionDirection = _parsePageProgressionDirection(
      opfXml,
    );
    final String? primaryWritingMode = _parsePrimaryWritingMode(opfXml);

    final Map<String, EpubResource> resources = <String, EpubResource>{};
    for (final _ManifestItem item in manifest.values) {
      // BUG-1218：键与 filePath 都保留真实大小写，见 [EpubExtractRoot.resolve]。
      // 大小写敏感平台上 filePath 折成小写就读不到；键折成小写则拦截器（BUG-1203）
      // 按真实 href 回查 OPF media-type 时查不中，静默退回扩展名兜底。
      final String? absPath = root.resolve(item.href, from: opfDir)?.path;
      if (absPath == null) {
        continue;
      }
      resources[_relHref(absPath, root)] = EpubResource(
        mediaType: item.mediaType,
        filePath: absPath,
      );
    }

    return EpubBook(
      title: title,
      author: author,
      language: language,
      isbn: isbn,
      chapters: chapters,
      toc: toc,
      coverHref: coverHref,
      resources: resources,
      rootDirectory: extractDir,
      renditionSpread: renditionSpread,
      pageProgressionDirection: pageProgressionDirection,
      primaryWritingMode: primaryWritingMode,
      series: parseEpubSeries(opfXml),
      textChapterRule: TextChapterRule.tryDecode(
        _namedMeta(opfXml, kTextChapterRuleMetaName),
      ),
    );
  }

  /// TODO-1234: enumerate the book's CSS files straight from the OPF manifest
  /// (`media-type="text/css"`), reading only `META-INF/container.xml` + the OPF
  /// (two small XML files) instead of walking the entire extracted tree.
  ///
  /// The old CSS-editor discovery ([BookCssRepository]) recursively listed the
  /// whole extract dir — thousands of image/font/xhtml entries for a manga or
  /// image-heavy EPUB — just to keep the handful of `.css` files (BUG-040 moved
  /// that walk off the UI thread but never reduced its O(all-files) cost, so the
  /// editor still spun for seconds). Manifest lookup is O(manifest).
  ///
  /// Returns extractDir-relative, forward-slash paths for the CSS items that
  /// actually exist on disk and stay inside [extractDir]. Never throws: if the
  /// OPF can't be located/parsed the CSS editor degrades to "no CSS files"
  /// rather than crashing (a book that opened at all has a valid OPF, so this
  /// only bites genuinely broken packages).
  static List<String> discoverCssRelativePaths(String extractDir) {
    try {
      final File? containerFile = _findContainerXml(extractDir);
      if (containerFile == null) {
        return const <String>[];
      }
      final XmlDocument containerXml = XmlDocument.parse(
        _readText(containerFile),
      );
      final String? rootfilePath = _findRootfilePath(containerXml);
      if (rootfilePath == null) {
        return const <String>[];
      }
      final File opfFile = File(p.join(extractDir, rootfilePath));
      if (!opfFile.existsSync()) {
        return const <String>[];
      }
      final String opfDir = p.dirname(opfFile.path);
      final XmlDocument opfXml = XmlDocument.parse(_readText(opfFile));
      final Map<String, _ManifestItem> manifest = _parseManifest(opfXml);

      final EpubExtractRoot root = EpubExtractRoot(extractDir);
      final List<String> cssPaths = <String>[];
      for (final _ManifestItem item in manifest.values) {
        if (item.mediaType.toLowerCase().trim() != 'text/css') {
          continue;
        }
        // 与资源表同一个越界解析器：越出解压根的条目丢掉，真实路径保留大小写，
        // 显示名与读取都用真实大小写。
        final EpubResolvedPath? css = root.resolve(item.href, from: opfDir);
        if (css == null || !css.file.existsSync()) {
          continue;
        }
        cssPaths.add(root.relativeHref(css));
      }
      return cssPaths;
    } catch (e, stack) {
      engineLog.log('EpubParser.discoverCssRelativePaths', e, stack);
      return const <String>[];
    }
  }

  // ── Extract ────────────────────────────────────────────────────────────────

  /// 把 [archive] 的条目落到 [extractDir]（防 zip-slip、隐含父目录建成目录）；
  /// 单个文件条目怎么写由 [writeFile] 决定：内存解码的包直接写 `content`，
  /// 磁盘流式打开的包逐块解压（[parseSyncFromPath]）。
  static void _extractArchive(
    Archive archive,
    String extractDir,
    void Function(ArchiveFile file, String path) writeFile,
  ) {
    for (final _PlannedEntry entry in _planArchiveExtraction(
      archive,
      extractDir,
    )) {
      if (entry.isFile) {
        File(entry.path).parent.createSync(recursive: true);
        writeFile(entry.file, entry.path);
      } else {
        _ensureDirectory(entry.path);
      }
    }

    // HBK-AUDIT-102: release the decompressed/raw byte buffers cached on each
    // ArchiveFile (and the source InputStream views) instead of waiting for GC.
    // For large image-heavy manga EPUBs this bounds the import-time peak heap
    // and avoids OOM pressure inside the compute() isolate.
    archive.clearSync();
  }

  /// [archive] 每个条目的落盘计划：安全路径（越出 [extractDir] 的条目丢掉）与「写成
  /// 文件还是建成目录」。顺带建好 [extractDir] 本身。
  static List<_PlannedEntry> _planArchiveExtraction(
    Archive archive,
    String extractDir,
  ) {
    final Directory dir = Directory(extractDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final EpubExtractRoot root = EpubExtractRoot(extractDir);
    // 每个条目的安全落盘路径只算一次（越界解析内含一次 canonicalize，以前目录集合与
    // 写盘循环各算一遍：一本几千页的漫画 EPUB 白做上万次）。
    //
    // TODO-739：落盘路径必须保留条目大小写（[EpubExtractRoot] 的规则：校验用
    // canonicalize、真实路径用 normalize）。拿 canonicalize 的结果当写盘路径，Windows
    // 上 'META-INF/container.xml' 会写成 'meta-inf/...'，重新打包传给大小写敏感的对端
    // 后 parseFromExtracted 找不到 container.xml。
    final List<(ArchiveFile, String)> entries = <(ArchiveFile, String)>[
      for (final ArchiveFile file in archive)
        if (root.resolve(file.name) case final EpubResolvedPath filePath)
          (file, filePath.path),
    ];
    final Set<String> archiveDirectories = _archiveDirectoryPaths(
      entries,
      root,
    );
    return <_PlannedEntry>[
      for (final (ArchiveFile file, String filePath) in entries)
        _PlannedEntry(
          file,
          filePath,
          isFile: file.isFile && !archiveDirectories.contains(filePath),
        ),
    ];
  }

  // NOTE on HBK-AUDIT-034: the audit suggested only treating EXPLICIT non-file
  // entries as directories. That regresses valid EPUBs: many archives mark a
  // directory with a zero-byte FILE entry (e.g. "META-INF" with no trailing
  // slash, isFile==true) that is also the parent of real entries. A path that
  // is the parent of another entry MUST be a directory on the filesystem — a
  // path cannot be both a file and a directory — so the "file with content
  // that is also a parent" case the audit describes is unrepresentable for a
  // valid archive. Treating implied parents as directories is therefore
  // correct and is kept.
  static Set<String> _archiveDirectoryPaths(
    List<(ArchiveFile, String)> entries,
    EpubExtractRoot root,
  ) {
    final Set<String> directories = <String>{};
    for (final (ArchiveFile file, String filePath) in entries) {
      if (!file.isFile) {
        directories.add(filePath);
      }
      _addParentDirectories(directories, filePath, root);
    }
    return directories;
  }

  /// [filePath] 在解压根之内的各级父目录记进 [directories]。某一级已在集合里时它的
  /// 祖先也都已登记过，直接停（几千个条目只按不同目录数走，不逐条走到根）。
  static void _addParentDirectories(
    Set<String> directories,
    String filePath,
    EpubExtractRoot root,
  ) {
    String parent = p.dirname(filePath);
    while (root.contains(parent)) {
      if (!directories.add(parent)) return;
      final String next = p.dirname(parent);
      if (next == parent) {
        return;
      }
      parent = next;
    }
  }

  static void _ensureDirectory(String path) {
    if (FileSystemEntity.typeSync(path) == FileSystemEntityType.file) {
      File(path).deleteSync();
    }
    Directory(path).createSync(recursive: true);
  }

  // ── container.xml ──────────────────────────────────────────────────────────

  /// Locate `META-INF/container.xml` under [extractDir] with case-insensitive
  /// matching on both path segments.
  ///
  /// TODO-739: the canonical EPUB layout is upper-case `META-INF/container.xml`,
  /// and the extraction side ([_planArchiveExtraction]) now preserves the archive
  /// entry case. But books that were extracted by older builds (which
  /// lower-cased the path via `p.canonicalize`) sit on disk as
  /// `meta-inf/container.xml`. When such a book is opened on a case-sensitive
  /// filesystem after a re-extraction, an exact upper-case lookup would fail.
  /// Scanning the directory for a case-insensitive match rescues those legacy
  /// extractions without weakening the on-disk fix.
  static File? _findContainerXml(String extractDir) {
    // Fast path: the spec-correct upper-case location.
    final File exact = File(p.join(extractDir, 'META-INF', 'container.xml'));
    if (exact.existsSync()) {
      return exact;
    }
    final Directory? metaInf = _findChildDir(extractDir, 'META-INF');
    if (metaInf == null) {
      return null;
    }
    return _findChildFile(metaInf.path, 'container.xml');
  }

  /// Returns the child directory of [parentDir] whose name equals [name]
  /// ignoring case, or null if none exists. Prefers an exact-case match.
  static Directory? _findChildDir(String parentDir, String name) {
    final Directory parent = Directory(parentDir);
    if (!parent.existsSync()) {
      return null;
    }
    final String lower = name.toLowerCase();
    Directory? caseInsensitiveHit;
    for (final FileSystemEntity entity in parent.listSync(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final String base = p.basename(entity.path);
      if (base == name) {
        return entity;
      }
      if (caseInsensitiveHit == null && base.toLowerCase() == lower) {
        caseInsensitiveHit = entity;
      }
    }
    return caseInsensitiveHit;
  }

  /// Returns the child file of [parentDir] whose name equals [name] ignoring
  /// case, or null if none exists. Prefers an exact-case match.
  static File? _findChildFile(String parentDir, String name) {
    final Directory parent = Directory(parentDir);
    if (!parent.existsSync()) {
      return null;
    }
    final String lower = name.toLowerCase();
    File? caseInsensitiveHit;
    for (final FileSystemEntity entity in parent.listSync(followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final String base = p.basename(entity.path);
      if (base == name) {
        return entity;
      }
      if (caseInsensitiveHit == null && base.toLowerCase() == lower) {
        caseInsensitiveHit = entity;
      }
    }
    return caseInsensitiveHit;
  }

  // ── XML lookup primitives ──────────────────────────────────────────────────

  /// EPUB 允许用任意前缀绑定 OPF / OCF / NCX 命名空间：Calibre 4.x 导出的包文档
  /// 就写成 `<opf:package><opf:manifest><opf:item/>`。而 package:xml 的
  /// [XmlNode.findAllElements] 在不传 `namespace` 时按 **qualified name** 匹配，
  /// `'item'` 匹配不到 `<opf:item>` —— 于是 manifest 解析成空 map、spine 里每个
  /// itemref 都查不到条目被逐条静默跳过，最后整本书 0 章，
  /// [parseSyncFromPath] 抛 `EPUB spine contains no readable chapters`，
  /// 表现为「这本 EPUB 导入不了」。
  ///
  /// 修法不是逐个调用点补 `namespace: '*'`（那样下次新增查找还会漏第 12 处），
  /// 而是让按 local-name 匹配成为本文件里**唯一**的查找方式：所有按标签名的
  /// 查找一律走这三个原语。守卫见 `test/epub/epub_parser_namespace_test.dart`。
  static Iterable<XmlElement> _elements(XmlNode node, String localName) =>
      node.findAllElements(localName, namespace: '*');

  /// 直接子元素版的 [_elements]。
  static XmlElement? _childElement(XmlElement parent, String localName) =>
      parent.getElement(localName, namespace: '*');

  /// 属性版的 [_elements]：`epub:type` / `opf:role` 这类带前缀的属性同样按
  /// qualified name 匹配，裸 `getAttribute('type')` 取不到 `epub:type`。
  static String? _attribute(XmlElement el, String localName) =>
      el.getAttribute(localName) ?? el.getAttribute(localName, namespace: '*');

  static String? _findRootfilePath(XmlDocument container) {
    for (final XmlElement el in _elements(container, 'rootfile')) {
      final String? fullPath = el.getAttribute('full-path');
      if (fullPath != null && fullPath.isNotEmpty) {
        // Percent-decode to match the decoded manifest/chapter hrefs
        // (HBK-AUDIT-010).
        return decodeEpubHrefComponent(fullPath);
      }
    }
    return null;
  }

  // ── OPF manifest ───────────────────────────────────────────────────────────

  static Map<String, _ManifestItem> _parseManifest(XmlDocument opf) {
    final Map<String, _ManifestItem> result = <String, _ManifestItem>{};
    for (final XmlElement item in _elements(opf, 'item')) {
      final String? id = item.getAttribute('id');
      final String? href = item.getAttribute('href');
      final String? mediaType = item.getAttribute('media-type');
      if (id == null || href == null || mediaType == null) {
        continue;
      }
      result[id] = _ManifestItem(
        id: id,
        href: decodeEpubHrefComponent(href),
        mediaType: mediaType,
        properties: item.getAttribute('properties'),
      );
    }
    return result;
  }

  // ── OPF spine ──────────────────────────────────────────────────────────────

  static List<EpubChapter> _parseSpine(
    XmlDocument opf,
    Map<String, _ManifestItem> manifest,
    String opfDir,
    EpubExtractRoot root, {
    required bool includeImageSpineItems,
  }) {
    final List<EpubChapter> chapters = <EpubChapter>[];
    // HBK-AUDIT-103: spineIndex must reflect the itemref's true position in the
    // spine. The ordinal is derived from the itemref's index in the document
    // (`asMap()`), so it increments exactly once per itemref regardless of
    // which skip branch a malformed/non-HTML entry takes — the previous code
    // incremented `index` on only some `continue` paths, producing
    // inconsistent stored values.
    final List<XmlElement> itemrefs = _elements(
      opf,
      'itemref',
    ).toList(growable: false);
    for (int index = 0; index < itemrefs.length; index++) {
      final XmlElement itemref = itemrefs[index];
      final String? idref = itemref.getAttribute('idref');
      if (idref == null) {
        continue;
      }
      final _ManifestItem? item = manifest[idref];
      if (item == null) {
        continue;
      }
      // BUG-1203：与阅读器资源拦截器共用同一个谓词（epub_book.dart），不再各留副本。
      final bool rasterPage =
          includeImageSpineItems && _isRasterMediaType(item.mediaType);
      if (!isHtmlMediaType(item.mediaType) &&
          !(includeImageSpineItems && _isSvgMediaType(item.mediaType)) &&
          !rasterPage) {
        continue;
      }

      // BUG-1218：真实路径必须保留大小写，否则 Android/Linux 上 existsSync 全 false
      // → 整个 spine 被逐条静默跳过。见 [EpubExtractRoot.resolve]。
      final String? absPath = root.resolve(item.href, from: opfDir)?.path;
      if (absPath == null) {
        continue;
      }
      // 位图页不查盘：漫画导入先只解 container / OPF / spine 文档、页图延后补解
      // （`deferEntry`），此刻页图还不在盘上。真缺图由拷页时报「page not found」。
      if (!rasterPage && !File(absPath).existsSync()) {
        continue;
      }

      final String linear =
          itemref.getAttribute('linear')?.toLowerCase() ?? 'yes';

      final String? properties = itemref.getAttribute('properties');
      String? spreadProperty;
      if (properties != null) {
        if (properties.contains('page-spread-left')) {
          spreadProperty = 'page-spread-left';
        } else if (properties.contains('page-spread-right')) {
          spreadProperty = 'page-spread-right';
        }
      }

      // TODO-807: mark the EPUB navigation/TOC document so audiobook passive
      // cross-chapter follow never treats it as a jump target. EPUB 3 tags the
      // nav doc with `properties="nav"` on its manifest item — the same marker
      // [_parseToc] keys on. Japanese EPUBs commonly place this nav page as the
      // first linear spine item, so chapters[0] is the TOC; a cross-chapter
      // navigation that landed there showed the user the table of contents
      // instead of the next chapter. We keep the chapter in the list (its index
      // is serialized into chaptersJson and physically removing it would shift
      // every stored index of existing books) and only flag it; the navigation
      // logic skips flagged pages.
      final bool isNavDoc =
          item.properties != null && item.properties!.contains('nav');

      // TODO-296: defer the chapter XHTML read. _parseSpine still verifies the
      // file exists above, but the bytes are read + decoded lazily on first
      // [EpubChapter.html] access — open-book no longer slurps the whole book.
      chapters.add(
        EpubChapter.lazy(
          id: item.id,
          href: _relHref(absPath, root),
          mediaType: item.mediaType,
          filePath: absPath,
          spineIndex: index,
          linear: linear != 'no',
          spreadProperty: spreadProperty,
          isNav: isNavDoc,
        ),
      );
    }
    return chapters;
  }

  static bool _isSvgMediaType(String mediaType) =>
      mediaType.trim().toLowerCase() == 'image/svg+xml';

  // ── Metadata ───────────────────────────────────────────────────────────────

  static String? _parseMetadata(XmlDocument opf, String localName) {
    // dc:title, dc:creator etc. — [_elements] matches any prefix
    for (final XmlElement el in _elements(opf, localName)) {
      final String text = el.innerText.trim();
      if (text.isNotEmpty) {
        return text;
      }
    }
    return null;
  }

  // ── ISBN (v115) ────────────────────────────────────────────────────────────

  /// OPF `dc:identifier` 里的 ISBN，规范化成 ISBN-13。
  ///
  /// 两轮：先看**明确标成 ISBN** 的标识（EPUB 2 `opf:scheme="ISBN"`、`urn:isbn:` /
  /// `ISBN` 前缀、EPUB 3 `<meta refines="#id" property="identifier-type">` 的
  /// ONIX 码 02/15），再看裸数字标识（出版社常把 ISBN 直接写成 `978-…`，只有
  /// 校验位正确且 978/979 开头的才会被 [normalizeIsbn13] 接受，UUID / 自编号过不去）。
  /// 同一轮内按文档顺序取第一个合法值。
  static String? _parseIsbn(XmlDocument opf) {
    final Set<String> isbnTypedIds = <String>{
      for (final XmlElement meta in _elements(opf, 'meta'))
        if (meta.getAttribute('property') == 'identifier-type' &&
            const <String>{'02', '15'}.contains(meta.innerText.trim()))
          (meta.getAttribute('refines') ?? '').replaceFirst('#', ''),
    };
    final List<XmlElement> identifiers = _elements(
      opf,
      'identifier',
    ).toList(growable: false);
    bool isExplicit(XmlElement el) {
      final String text = el.innerText.trim().toLowerCase();
      return _attribute(el, 'scheme')?.trim().toLowerCase() == 'isbn' ||
          text.startsWith('urn:isbn') ||
          text.startsWith('isbn') ||
          isbnTypedIds.contains(el.getAttribute('id'));
    }

    for (final bool explicitPass in const <bool>[true, false]) {
      for (final XmlElement el in identifiers) {
        if (isExplicit(el) != explicitPass) continue;
        final String? isbn = normalizeIsbn13(el.innerText);
        if (isbn != null) return isbn;
      }
    }
    return null;
  }

  // ── Cover ──────────────────────────────────────────────────────────────────

  /// 书的封面**图片**（extractDir 相对 href），找不到可用的光栅图时为 null。
  ///
  /// Yg_v6Tnmc0：封面声明经常指向的不是图片而是一页 XHTML / SVG——EPUB 2 的
  /// `<meta name="cover">` 指到封面页 id、`<guide><reference type="cover">` 本来
  /// 就是页面、日系固定版式把 JPEG 包在 `<svg><image xlink:href>` 里。旧实现只
  /// 查 manifest id、不看 media-type，把 xhtml/svg 原样当封面返回，书架拿它当
  /// 图片解码 → 没封面。这里的契约是**结果必须是光栅图**：候选按声明优先级
  /// 逐个过 [_coverImageFrom]，图片直接用，XHTML / SVG 页取其中第一张引用到的
  /// 光栅图（`<img src>` / `<svg><image href>` / CSS 背景，相对该页解析）。
  /// 纯矢量 SVG（没有引用任何光栅图）书架画不了（无 SVG 解码器），跳过并落到
  /// 下一个候选，最后兜底 manifest 里第一张光栅图。
  static String? _parseCoverHref(
    XmlDocument opf,
    Map<String, _ManifestItem> manifest,
    String opfDir,
    EpubExtractRoot root,
  ) {
    final Map<String, _ManifestItem> byPath = <String, _ManifestItem>{};
    for (final _ManifestItem item in manifest.values) {
      final String? abs = root.resolve(item.href, from: opfDir)?.path;
      if (abs != null) byPath[_pathKey(abs)] = item;
    }
    final List<String> candidates = <String>[];
    void addHref(String href) {
      final String? abs = root.resolve(href, from: opfDir)?.path;
      if (abs != null) candidates.add(abs);
    }

    // EPUB 3: manifest item with properties="cover-image"
    for (final _ManifestItem item in manifest.values) {
      if (item.properties != null && item.properties!.contains('cover-image')) {
        addHref(item.href);
      }
    }
    // EPUB 2: <meta name="cover" content="cover-id"/>（content 偶尔写成 href）
    for (final XmlElement meta in _elements(opf, 'meta')) {
      if (meta.getAttribute('name')?.toLowerCase() != 'cover') continue;
      final String content = meta.getAttribute('content')?.trim() ?? '';
      if (content.isEmpty) continue;
      final _ManifestItem? item = manifest[content];
      addHref(item != null ? item.href : decodeEpubHrefComponent(content));
    }
    // EPUB 2: <guide><reference type="cover" href="cover.xhtml"/>
    for (final XmlElement ref in _elements(opf, 'reference')) {
      if (ref.getAttribute('type')?.toLowerCase() != 'cover') continue;
      final String href = (ref.getAttribute('href') ?? '')
          .split('#')
          .first
          .trim();
      if (href.isNotEmpty) addHref(decodeEpubHrefComponent(href));
    }

    final Set<String> tried = <String>{};
    for (final String candidate in candidates) {
      if (!tried.add(_pathKey(candidate))) continue;
      final String? image = _coverImageFrom(candidate, byPath, root, depth: 0);
      if (image != null) return _relHref(image, root);
    }
    // Fallback: first raster image resource
    for (final _ManifestItem item in manifest.values) {
      if (!_isRasterMediaType(item.mediaType)) continue;
      final String? abs = root.resolve(item.href, from: opfDir)?.path;
      if (abs != null && File(abs).existsSync()) {
        return _relHref(abs, root);
      }
    }
    return null;
  }

  /// manifest 路径查表键（Windows / macOS 文件系统不分大小写，EPUB 内部引用
  /// 大小写也常与 manifest 不一致）。
  static String _pathKey(String absPath) =>
      p.normalize(absPath).replaceAll('\\', '/').toLowerCase();

  /// [absPath] 指向的封面候选落到一张存在的光栅图（绝对路径），落不到为 null。
  /// XHTML / SVG 页最多再跟一层（页里引用了另一份 SVG 再引用 JPEG）。
  static String? _coverImageFrom(
    String absPath,
    Map<String, _ManifestItem> byPath,
    EpubExtractRoot root, {
    required int depth,
  }) {
    final File file = File(absPath);
    if (!file.existsSync()) return null;
    final String mediaType =
        byPath[_pathKey(absPath)]?.mediaType ?? fallbackMimeType(absPath);
    if (_isRasterMediaType(mediaType)) return absPath;
    final bool isPage =
        isHtmlMediaType(mediaType) ||
        mediaType.toLowerCase() == 'image/svg+xml';
    if (!isPage || depth > 1) return null;
    final List<String> refs;
    try {
      refs = EpubChapterScanner.instance
          .scan(
            normalizeSelfClosingRawTextTags(_readText(file)),
            EpubScanRequest.imageRefs,
          )
          .imageRefs!;
    } on FormatException {
      return null;
    }
    final String pageDir = p.dirname(absPath);
    for (final String raw in refs) {
      final String ref = raw.trim();
      if (ref.isEmpty || ref.startsWith('data:') || ref.contains('://')) {
        continue;
      }
      final String base = ref.split('#').first.split('?').first;
      if (base.isEmpty) continue;
      final String? target = root
          .resolve(decodeEpubHrefComponent(base), from: pageDir)
          ?.path;
      if (target == null) continue;
      final String? image = _coverImageFrom(
        target,
        byPath,
        root,
        depth: depth + 1,
      );
      if (image != null) return image;
    }
    return null;
  }

  /// 书架能直接解码的图片（SVG 不算：书架没有 SVG 解码器）。
  static bool _isRasterMediaType(String mediaType) {
    final String type = mediaType.toLowerCase();
    return type.startsWith('image/') && type != 'image/svg+xml';
  }

  // ── TOC ────────────────────────────────────────────────────────────────────

  static List<EpubTocItem> _parseToc(
    XmlDocument opf,
    Map<String, _ManifestItem> manifest,
    String opfDir,
    EpubExtractRoot root,
  ) {
    // EPUB 3: nav document
    for (final _ManifestItem item in manifest.values) {
      if (item.properties != null && item.properties!.contains('nav')) {
        // BUG-1218：大小写保留，否则大小写敏感平台上找不到 nav 文档 → TOC 空。
        final String? navPath = root.resolve(item.href, from: opfDir)?.path;
        if (navPath == null) {
          continue;
        }
        final File navFile = File(navPath);
        if (navFile.existsSync()) {
          final List<EpubTocItem> toc = _parseNavDoc(
            _readText(navFile),
            p.dirname(navFile.path),
            root,
          );
          if (toc.isNotEmpty) {
            return toc;
          }
        }
      }
    }
    // EPUB 2: NCX
    for (final XmlElement spine in _elements(opf, 'spine')) {
      final String? tocId = spine.getAttribute('toc');
      if (tocId != null && manifest.containsKey(tocId)) {
        final _ManifestItem ncxItem = manifest[tocId]!;
        // BUG-1218：同上，NCX 路径保留大小写。
        final String? ncxPath = root.resolve(ncxItem.href, from: opfDir)?.path;
        if (ncxPath == null) {
          return <EpubTocItem>[];
        }
        final File ncxFile = File(ncxPath);
        if (ncxFile.existsSync()) {
          return _parseNcx(_readText(ncxFile), p.dirname(ncxFile.path), root);
        }
      }
    }
    return <EpubTocItem>[];
  }

  /// Parse EPUB 3 nav document (XHTML with <nav epub:type="toc">).
  static List<EpubTocItem> _parseNavDoc(
    String navHtml,
    String navDir,
    EpubExtractRoot root,
  ) {
    try {
      final XmlDocument doc = XmlDocument.parse(navHtml);
      for (final XmlElement nav in _elements(doc, 'nav')) {
        final String? epubType = _attribute(nav, 'type');
        if (epubType == 'toc') {
          final XmlElement? ol = _childElement(nav, 'ol');
          if (ol != null) {
            return _parseNavOl(ol, navDir, root);
          }
        }
      }
    } catch (e, stack) {
      engineLog.log('EpubParser.parseNav', e, stack);
      // Malformed nav doc — fall through to NCX
    }
    return <EpubTocItem>[];
  }

  static List<EpubTocItem> _parseNavOl(
    XmlElement ol,
    String navDir,
    EpubExtractRoot root,
  ) {
    final List<EpubTocItem> items = <EpubTocItem>[];
    for (final XmlElement li in ol.childElements) {
      if (li.name.local != 'li') {
        continue;
      }
      String? label;
      String? href;
      List<EpubTocItem> children = <EpubTocItem>[];

      for (final XmlElement child in li.childElements) {
        if (child.name.local == 'a') {
          label = child.innerText.trim();
          // 图片目录项：<a> 里只有 <img>（图集/漫画/扉页目录的常见写法），
          // innerText 为空。拿图片自己的 alt / title 当标签，别让整条目录项无名。
          if (label.isEmpty) {
            label = _imageLabelWithin(child);
          }
          final String? rawHref = child.getAttribute('href');
          if (rawHref != null) {
            href = _resolveTocHref(rawHref, navDir, root);
          }
        } else if (child.name.local == 'span') {
          label ??= child.innerText.trim();
        } else if (child.name.local == 'ol') {
          children = _parseNavOl(child, navDir, root);
        }
      }

      if (label != null && label.isNotEmpty) {
        items.add(EpubTocItem(label: label, href: href, children: children));
      } else {
        // 取不到任何标签时只丢这一条**自己**，子树并入上一层——旧代码把已经解析
        // 好的整棵 children 跟着扔掉，一个无名分组节点就能让它名下所有章节从
        // 目录里消失（用户看到的「章节列表显示不全」）。
        items.addAll(children);
      }
    }
    return items;
  }

  /// `<a>` 内第一张图片的 `alt` / `title`，都没有时返回 null。
  /// 图片目录项（`<a><img/></a>`）没有任何文本，这是它唯一的自带标签来源。
  static String? _imageLabelWithin(XmlElement anchor) {
    for (final XmlElement e in anchor.descendantElements) {
      if (e.name.local != 'img') continue;
      for (final String attr in const <String>['alt', 'title']) {
        final String? value = e.getAttribute(attr)?.trim();
        if (value != null && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  /// Parse EPUB 2 NCX table of contents.
  static List<EpubTocItem> _parseNcx(
    String ncxContent,
    String ncxDir,
    EpubExtractRoot root,
  ) {
    try {
      final XmlDocument doc = XmlDocument.parse(ncxContent);
      final Iterable<XmlElement> navMaps = _elements(doc, 'navMap');
      if (navMaps.isEmpty) {
        return <EpubTocItem>[];
      }
      return _parseNavPoints(navMaps.first, ncxDir, root);
    } catch (e, stack) {
      engineLog.log('EpubParser.parseNcx', e, stack);
      return <EpubTocItem>[];
    }
  }

  static List<EpubTocItem> _parseNavPoints(
    XmlElement parent,
    String ncxDir,
    EpubExtractRoot root,
  ) {
    final List<EpubTocItem> items = <EpubTocItem>[];
    for (final XmlElement navPoint in parent.childElements) {
      if (navPoint.name.local != 'navPoint') {
        continue;
      }

      String label = '';
      String? href;
      for (final XmlElement child in navPoint.childElements) {
        if (child.name.local == 'navLabel') {
          final XmlElement? text = _childElement(child, 'text');
          if (text != null) {
            label = text.innerText.trim();
          }
        } else if (child.name.local == 'content') {
          final String? src = child.getAttribute('src');
          if (src != null) {
            href = _resolveTocHref(src, ncxDir, root);
          }
        }
      }

      final List<EpubTocItem> children = _parseNavPoints(
        navPoint,
        ncxDir,
        root,
      );

      if (label.isNotEmpty) {
        items.add(EpubTocItem(label: label, href: href, children: children));
      } else {
        // 与 nav 侧同理：无名 navPoint 只丢自己，名下子节点并入上一层，
        // 不让一个空 navLabel 把整段章节从目录里抹掉。
        items.addAll(children);
      }
    }
    return items;
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  /// [EpubExtractRoot.resolve] 的结果转成解压根相对、正斜杠、[normalizeHref]
  /// 归一化的 href（**大小写保留**）。
  ///
  /// 这个形式同时是 [EpubBook.resources] 的键，阅读器拦截器（BUG-1203）按同构造
  /// 的相对路径回查 OPF 声明的 media-type，两侧必须一致。
  static String _relHref(String absPath, EpubExtractRoot root) {
    return normalizeHref(
      p.relative(absPath, from: root.directory).replaceAll('\\', '/'),
    );
  }

  static String? _resolveTocHref(
    String rawHref,
    String baseDir,
    EpubExtractRoot root,
  ) {
    final String cleaned = rawHref
        .trim()
        .replaceAll('\\', '/')
        .replaceFirst(RegExp('^/'), '');
    if (cleaned.isEmpty) {
      return null;
    }

    final String fragment = cleaned.contains('#')
        ? cleaned.substring(cleaned.indexOf('#'))
        : '';
    final String base = cleaned.split('#').first.split('?').first;
    if (base.isEmpty) {
      return fragment.isEmpty ? null : fragment;
    }

    // Manifest/chapter hrefs are percent-decoded (_parseManifest), but TOC
    // src/href were not — a TOC pointing at %E7%AC%AC1.xhtml then never matched
    // the decoded chapter key. Decode the path part here too (HBK-AUDIT-010).
    final String absPath = p.join(baseDir, decodeEpubHrefComponent(base));
    final String relPath = p
        .relative(absPath, from: root.directory)
        .replaceAll('\\', '/');
    final String normalized = normalizeHref(relPath);
    return fragment.isEmpty ? normalized : '$normalized$fragment';
  }

  static String? _parseRenditionSpread(XmlDocument opf) {
    for (final XmlElement meta in _elements(opf, 'meta')) {
      final String? property = meta.getAttribute('property');
      if (property == 'rendition:spread') {
        final String value = meta.innerText.trim().toLowerCase();
        if (const {'landscape', 'both', 'portrait', 'none'}.contains(value)) {
          return value;
        }
      }
    }
    return null;
  }

  /// `<spine page-progression-direction>`：只认 `rtl` / `ltr`（大小写不敏感），
  /// `default` / 缺省 / 其它取值为 null。属性在规范里落在无命名空间，裸
  /// `getAttribute` 即可（见 [_attribute] 的说明）。
  static String? _parsePageProgressionDirection(XmlDocument opf) {
    for (final XmlElement spine in _elements(opf, 'spine')) {
      final String value =
          (spine.getAttribute('page-progression-direction') ?? '')
              .trim()
              .toLowerCase();
      if (value == 'rtl' || value == 'ltr') return value;
    }
    return null;
  }

  /// `primary-writing-mode` 元数据：EPUB 3.0 写成
  /// `<meta property="primary-writing-mode">vertical-rl</meta>`，Kindle / EPUB 2
  /// 写成 `<meta name="primary-writing-mode" content="horizontal-rl"/>`。原值小写
  /// 返回（解释交给 [BookOriginalLayout.resolve]），没声明为 null。
  static String? _parsePrimaryWritingMode(XmlDocument opf) {
    for (final XmlElement meta in _elements(opf, 'meta')) {
      final String? value =
          meta.getAttribute('property') == 'primary-writing-mode'
          ? meta.innerText
          : meta.getAttribute('name') == 'primary-writing-mode'
          ? meta.getAttribute('content')
          : null;
      final String normalized = (value ?? '').trim().toLowerCase();
      if (normalized.isNotEmpty) return normalized;
    }
    return null;
  }

  /// `<meta name="[name]" content="…"/>` 的 content，没有为 null。
  static String? _namedMeta(XmlDocument opf, String name) {
    for (final XmlElement meta in _elements(opf, 'meta')) {
      if (meta.getAttribute('name') == name) {
        return meta.getAttribute('content');
      }
    }
    return null;
  }

  /// Reads a text file with the shared UTF-8/BOM-tolerant decoder
  /// ([decodeEpubText], HBK-AUDIT-033) used by both structure parse and the
  /// TODO-296 lazy chapter read.
  static String _readText(File file) {
    return decodeEpubText(file.readAsBytesSync());
  }
}

class _ManifestItem {
  const _ManifestItem({
    required this.id,
    required this.href,
    required this.mediaType,
    this.properties,
  });

  final String id;
  final String href;
  final String mediaType;
  final String? properties;
}

/// [EpubParser._planArchiveExtraction] 的一项：条目、落盘路径、写文件还是建目录。
class _PlannedEntry {
  const _PlannedEntry(this.file, this.path, {required this.isFile});

  final ArchiveFile file;
  final String path;
  final bool isFile;
}

/// [EpubParser.openStagedFromPath] 打开的两段式解压：容器只打开一次，第一段已解
/// 并解析成 [book]，[extractDeferred] 补解第二段。用完必须 [close]（关源文件句柄、
/// 释放条目缓冲），[close] 可重复调用。
class EpubStagedExtraction {
  EpubStagedExtraction._({
    required _EpubContainer container,
    required String extractDir,
    required bool createdHere,
  }) : _container = container,
       _extractDir = extractDir,
       _createdHere = createdHere;

  final _EpubContainer _container;
  final String _extractDir;
  final bool _createdHere;
  bool _deferredDone = false;
  bool _closed = false;

  /// 第一段条目解压后的解析结果（见 [EpubParser.openStagedFromPath]）。
  late final EpubBook book;

  /// 补解第一段跳过的条目（[EpubParser.openStagedFromPath] 的 `deferEntry`）。只能
  /// 调一次、须在 [close] 之前。容器损坏时与第一段同样抛
  /// [EpubArchiveCorruptException]，并清掉本次新建的解压目录。
  void extractDeferred() {
    if (_closed) throw StateError('EpubStagedExtraction already closed');
    if (_deferredDone) throw StateError('deferred entries already extracted');
    _deferredDone = true;
    try {
      _container.extractStage(deferred: true);
    } on EpubArchiveCorruptException {
      close();
      _deleteCreatedDir();
      rethrow;
    }
  }

  /// 关源文件句柄并释放条目缓冲（HBK-AUDIT-102）。
  void close() {
    if (_closed) return;
    _closed = true;
    _container.close();
  }

  void _deleteCreatedDir() {
    if (!_createdHere) return;
    deleteWriteResidueSync(
      Directory(_extractDir),
      WriteResidueKind.uncommitted,
    );
  }
}

/// 装着一棵 EPUB 目录树的文件：分两段写盘。
abstract interface class _EpubContainer {
  /// 写出第一段（`deferred: false`）或被推迟的第二段。
  void extractStage({required bool deferred});

  /// 可重复调用。
  void close();
}

/// zip 容器（`.epub`）：中央目录只读一次，条目逐个流式解压。
class _ZipContainer implements _EpubContainer {
  _ZipContainer._({
    required InputFileStream input,
    required Archive archive,
    required List<_PlannedEntry> entries,
    required ZipExtractionCap? cap,
    required bool Function(String entryName)? deferEntry,
    required void Function()? onEntryExtracted,
  }) : _input = input,
       _archive = archive,
       _entries = entries,
       _cap = cap,
       _deferEntry = deferEntry,
       _onEntryExtracted = onEntryExtracted;

  factory _ZipContainer.open(
    String filePath,
    String extractDir, {
    required ZipExtractionCap? cap,
    required bool Function(String entryName)? deferEntry,
    required void Function()? onEntryExtracted,
  }) {
    final InputFileStream input = InputFileStream(filePath);
    Archive? archive;
    try {
      EpubParser.debugZipDirectoryReadCount += 1;
      final Archive decoded = EpubParser._corruptAsEpubException(
        () => decodeZip(input),
      );
      archive = decoded;
      return _ZipContainer._(
        input: input,
        archive: decoded,
        entries: EpubParser._planArchiveExtraction(decoded, extractDir),
        cap: cap,
        deferEntry: deferEntry,
        onEntryExtracted: onEntryExtracted,
      );
    } catch (_) {
      archive?.clearSync();
      input.closeSync();
      rethrow;
    }
  }

  final InputFileStream _input;
  final Archive _archive;
  final List<_PlannedEntry> _entries;
  final ZipExtractionCap? _cap;
  final bool Function(String entryName)? _deferEntry;
  final void Function()? _onEntryExtracted;
  bool _closed = false;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _archive.clearSync();
    _input.closeSync();
  }

  @override
  void extractStage({required bool deferred}) {
    final bool Function(String entryName)? deferEntry = _deferEntry;
    for (final _PlannedEntry entry in _entries) {
      if (!entry.isFile) {
        // 目录在第一段建好（第二段的文件父目录按需建）。
        if (!deferred) EpubParser._ensureDirectory(entry.path);
        continue;
      }
      final bool isDeferred = deferEntry != null && deferEntry(entry.file.name);
      if (isDeferred != deferred) continue;
      File(entry.path).parent.createSync(recursive: true);
      EpubParser._corruptAsEpubException(
        () => extractZipEntryToFile(
          entry.file,
          entry.path,
          verifyCrc32: true,
          cap: _cap,
        ),
      );
      _onEntryExtracted?.call();
    }
  }
}

/// Kindle 书：原生库一次写出一整段（见 [EpubParser.openStagedFromPath]），Dart 侧不持有句柄。
class _KindleContainer implements _EpubContainer {
  _KindleContainer(
    this._filePath,
    this._extractDir, {
    required ZipExtractionCap? cap,
    required bool staged,
    required void Function()? onEntryExtracted,
  }) : _cap = cap,
       _staged = staged,
       _onEntryExtracted = onEntryExtracted;

  final String _filePath;
  final String _extractDir;
  final ZipExtractionCap? _cap;
  final bool _staged;
  final void Function()? _onEntryExtracted;

  @override
  void extractStage({required bool deferred}) {
    if (deferred && !_staged) return;
    final ZipExtractionCap? cap = _cap;
    if (cap != null && cap.remainingBytes <= 0) {
      throw ZipExtractionLimitException(
        'expands beyond ${cap.maxTotalBytes} bytes',
      );
    }
    final FfcKindleUnpackStats stats = kindleCall(
      _filePath,
      action: () => ffcKindleUnpackSync(
        _filePath,
        _extractDir,
        parts: !_staged
            ? FfcKindleParts.all
            : deferred
            ? FfcKindleParts.media
            : FfcKindleParts.documents,
        maxTotalBytes: cap?.remainingBytes ?? 0,
      ),
      corrupt: EpubArchiveCorruptException.new,
      tooLarge: ZipExtractionLimitException.new,
    );
    cap?.addExpanded(stats.bytes);
    for (int i = 0; i < stats.files; i++) {
      _onEntryExtracted?.call();
    }
  }

  @override
  void close() {}
}
