import 'dart:convert';
import 'dart:io';

import 'package:fushi_audio/fushi_audio_core.dart' show compareAudioFilePath;
import 'package:fushi_core/fushi_core.dart'
    show EpubBookRow, FushiDatabase, runIsolateWithRoots;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';

/// 一本已导入书是从哪条路打开的（[OpenedEpubBook.source]）。
enum EpubOpenSource {
  /// OPF 主解析成功。
  parsed,

  /// OPF 解析失败，按书行 `chaptersJson` / `tocJson` 重建（导入时落库的元数据）。
  storedMetadata,

  /// 解析失败且书行没有可用元数据：按解压目录里的 HTML 文件重建。
  directoryScan,
}

/// 一本已导入 EPUB 的「打开」：主解析、DB 元数据回退、目录回退、书内路径解析、
/// 每章字数与 `chaptersJson` 口径回写、目录锚点偏移，都在这一个对象上。
///
/// 读盘与解析一律在后台 isolate（[open] / [reparse] / [recountChapters] /
/// [tocAnchorCharOffsets]），阅读器页面只调用它，不再自己拼路径、读文件或建书：
/// 以前回退路径（`_buildBookFromDb` / `_buildLegacyBook`）在 UI isolate 上同步把
/// 整本书 HTML 读进内存，大书开书卡顿；解压目录越界解析也在页面里手抄了多份，
/// 份与份之间漂移就是 BUG-1218（一处 canonicalize 建键，LRU 永不命中、大小写敏感
/// 平台 404）。路径解析只走 [root]（[EpubExtractRoot]）。
final class OpenedEpubBook {
  OpenedEpubBook._({
    required this.book,
    required this.root,
    required this.source,
    required this.storedCharCounts,
    required this.storedCharCountsCurrent,
  });

  /// 打开的书。网页小说书阅读中途 spine 末尾长新章时原地并入
  /// （[EpubBook.adoptTrailingChapters]），实例不换。
  final EpubBook book;

  /// 解压根与书内 href 的越界解析。
  final EpubExtractRoot root;

  /// 这本书是从哪条路打开的；不是 [EpubOpenSource.parsed] 时页面提示「解析失败，
  /// 已按备用方式打开」。
  final EpubOpenSource source;

  /// 书行 `chaptersJson` 里可直接复用的每章字数（[storedChapterCharCounts]）；
  /// 不可用（旧书 / 数量不符 / 脏数据）为 null，调用方以零占位并后台 [recountChapters]。
  final List<int>? storedCharCounts;

  /// [storedCharCounts] 已是当前口径（[kChapterCharCountCaliber]），可兼作
  /// [EpubBook.setChapterCharCountHints] 的免解析短路提示；否则要后台按新口径重算回写。
  final bool storedCharCountsCurrent;

  /// 在后台 isolate 打开解压根 [root] 下的书。[stored] 是这本书的书行（回退建书与
  /// 复用每章字数用，没有书行为 null）；[untitledTitle] 是目录回退时的书名。
  ///
  /// OPF 解析抛 [FormatException] 时依次回退：书行元数据 → 解压目录扫描。其余异常
  /// 原样抛出（与主解析路径一致，交给调用方的开书失败处理）。
  static Future<OpenedEpubBook> open({
    required EpubExtractRoot root,
    required EpubBookRow? stored,
    required String untitledTitle,
  }) => runIsolateWithRoots(
    () => openSync(root: root, stored: stored, untitledTitle: untitledTitle),
    debugName: 'OpenedEpubBook.open',
  );

  /// [open] 的同步体（后台 isolate 里跑；单测直接调）。
  static OpenedEpubBook openSync({
    required EpubExtractRoot root,
    required EpubBookRow? stored,
    required String untitledTitle,
  }) {
    EpubBook book;
    EpubOpenSource source;
    try {
      book = EpubParser.parseFromExtracted(root.directory);
      source = EpubOpenSource.parsed;
    } on FormatException {
      final EpubBook? fromStored = stored == null
          ? null
          : _bookFromStoredMetadata(stored, root);
      if (fromStored != null) {
        book = fromStored;
        source = EpubOpenSource.storedMetadata;
      } else {
        book = _bookFromDirectoryScan(
          root,
          title: untitledTitle,
          coverHref: stored?.coverPath,
        );
        source = EpubOpenSource.directoryScan;
      }
    }
    final int chapterCount = book.chapters.length;
    final List<int>? counts = stored == null
        ? null
        : storedChapterCharCounts(stored.chaptersJson, chapterCount);
    final bool countsCurrent =
        stored != null &&
        storedChapterCharCaliberIsCurrent(stored.chaptersJson, chapterCount);
    // 双页配对与「插图并入正文」开书就要逐章问「是不是纯图片页」：在这里（后台）
    // 一次答完，UI isolate 不再为它读盘解析。
    book.primeChapterImageFacts(counts: countsCurrent ? counts : null);
    return OpenedEpubBook._(
      book: book,
      root: root,
      source: source,
      storedCharCounts: counts,
      storedCharCountsCurrent: countsCurrent,
    );
  }

  /// 正在后台建的插图表。插图册与歌词模式插图可能几乎同时要它，各起一个 isolate 既
  /// 重复整书解析，又会同时写同一份盘上缓存。
  Future<List<EpubImageRef>>? _imagesInFlight;

  /// 书的插图表：已建好直接返回，否则在后台 isolate 取好（优先读盘上缓存）再经
  /// [EpubBook.adoptImages] 回填，之后同一本书的读取都不再重扫；并发请求共用一个
  /// 在途 Future。[EpubBook.images] 逐章同步读文件 + 整章解析，UI isolate 上长篇会卡
  /// 上百毫秒到秒级。缓存路径在根 isolate 解析（装配点带不进后台 isolate），后台带回
  /// 的缓存读写失败也在根 isolate 记日志。
  Future<List<EpubImageRef>> images() {
    if (book.hasImages) return Future<List<EpubImageRef>>.value(book.images);
    return _imagesInFlight ??= _buildImages();
  }

  Future<List<EpubImageRef>> _buildImages() async {
    try {
      final String? cacheFile = (await epubImageIndexCacheFileFor(
        root.directory,
      ))?.path;
      final EpubBook snapshot = book;
      final EpubImageIndexLoad result = await runIsolateWithRoots(
        () => cacheFile == null
            ? EpubImageIndexLoad(images: snapshot.images)
            : loadEpubImagesWithCache(snapshot, File(cacheFile)),
        debugName: 'OpenedEpubBook.images',
      );
      reportEpubImageIndexCacheFailures(
        'OpenedEpubBook.images',
        result.failures,
      );
      book.adoptImages(result.images);
      return book.images;
    } finally {
      // 成功后 [EpubBook.hasImages] 已为真；失败时清掉，下次再试。
      _imagesInFlight = null;
    }
  }

  /// 网页小说书取回末尾一章后，解压树的 spine 末尾续挂了新章：后台 isolate 重解析
  /// 解压树，交给 [EpubBook.adoptTrailingChapters] 并进已打开的书。
  Future<EpubBook> reparse() {
    final String directory = root.directory;
    final int known = book.chapters.length;
    return runIsolateWithRoots(
      () => EpubParser.parseFromExtracted(directory)
        // 只有尾部新章会被并进来。
        ..primeChapterImageFacts(from: known),
      debugName: 'OpenedEpubBook.reparse',
    );
  }

  /// [EpubBook.chapterImageSrcs]，还没扫过的章放后台 isolate 扫（结果记回章节）。
  Future<List<String>> chapterImageSrcs(int index) async {
    if (index < 0 || index >= book.chapters.length) return const <String>[];
    final EpubChapter chapter = book.chapters[index];
    if (!chapter.isRasterImage && chapter.imageFacts == null) {
      final int version = chapter.contentVersion;
      final EpubChapterImageFacts facts = await _scanImageFacts(chapter);
      chapter.adoptImageFacts(facts, scannedVersion: version);
      return facts.srcs;
    }
    return book.chapterImageSrcs(index);
  }

  static Future<EpubChapterImageFacts> _scanImageFacts(EpubChapter chapter) =>
      runIsolateWithRoots(
        chapter.scanImageFacts,
        debugName: 'OpenedEpubBook.chapterImageSrcs',
      );

  /// [needle] 首次出现在哪一章的 [EpubBook.chapterPlainText] 里（没有为 -1）。逐章读盘 +
  /// 整章扫描，找不到时扫完全书，所以整段在后台 isolate。
  Future<int> chapterIndexContaining(String needle) {
    final EpubBook snapshot = book;
    return runIsolateWithRoots(() {
      for (int i = 0; i < snapshot.chapters.length; i++) {
        if (snapshot.chapterPlainText(i).contains(needle)) return i;
      }
      return -1;
    }, debugName: 'OpenedEpubBook.chapterIndexContaining');
  }

  /// 后台 isolate 按当前口径（[kChapterCharCountCaliber]）重算每章字数，外加每章「读到
  /// 时还是在线书占位页」（正文含 [pendingChapterMarker]）的标记：占位章的计数只是
  /// 说明文字的字数，写回书行时不能盖掉书行里那一章的值（见 [persistChapterCharCounts]）。
  Future<({List<int> counts, List<bool> pending})> recountChapters({
    required String pendingChapterMarker,
  }) {
    final EpubBook snapshot = book;
    return runIsolateWithRoots(
      () => recountChaptersSync(snapshot, pendingChapterMarker),
      debugName: 'OpenedEpubBook.recountChapters',
    );
  }

  /// [recountChapters] 的同步体。
  static ({List<int> counts, List<bool> pending}) recountChaptersSync(
    EpubBook book,
    String pendingChapterMarker,
  ) {
    final List<int> counts = <int>[];
    final List<bool> pending = <bool>[];
    for (int i = 0; i < book.chapters.length; i++) {
      counts.add(book.chapterCharacterCount(i));
      pending.add(book.chapters[i].html.contains(pendingChapterMarker));
    }
    return (counts: counts, pending: pending);
  }

  /// TODO-1192：把后台按当前口径重算出的每章字数 [counts] 回写进书行
  /// `chaptersJson`，并打上口径版本 [kChapterCharCountCaliber]，使书架总字数与下次
  /// 开书都用新口径，不必每次开书重算。只覆写 `characters` / `charCaliber` 两个字段、
  /// 保留原有条目结构（id / href / mediaType 等）——绝不改章节数或顺序；数量不符
  /// （竞态换书 / 脏数据）宁可跳过不写，也不写坏结构（下次开书再算）。
  ///
  /// [keepStored] 为 true 的章只打口径标记、`characters` 保留书行里的值：重算读到的
  /// 是在线书占位页，而在线书加载器（后台预取）可能已在重算读盘之后把这一章的正文
  /// 字数写进书行。读与写放在同一个事务里，和加载器的读改写（同样在事务里）串行。
  static Future<void> persistChapterCharCounts({
    required FushiDatabase database,
    required String bookKey,
    required List<int> counts,
    required List<bool> keepStored,
  }) => database.transaction(() async {
    final EpubBookRow? row = await database.getEpubBook(bookKey);
    if (row == null) return;
    final Object? decoded = _decodeJson(row.chaptersJson);
    if (decoded is! List ||
        decoded.length != counts.length ||
        keepStored.length != counts.length) {
      return;
    }
    final List<Object?> updated = <Object?>[];
    for (int i = 0; i < decoded.length; i++) {
      final Object? entry = decoded[i];
      if (entry is! Map) return;
      final Map<String, Object?> next = Map<String, Object?>.from(entry);
      if (!keepStored[i] || next['characters'] is! int) {
        next['characters'] = counts[i];
      }
      next['charCaliber'] = kChapterCharCountCaliber;
      updated.add(next);
    }
    await database.updateEpubBookChaptersJson(bookKey, jsonEncode(updated));
  });

  /// 后台 isolate 算整本目录里每个带 `#fragment` 的条目，其锚点在所属章内的字符偏移
  /// （[EpubBook.chapterAnchorCharOffsets] 口径），键见 [tocAnchorKey]。「一个 xhtml
  /// 装整卷、目录靠锚点分节」的书一章就是几万字，不能在 UI 线程解析。目录里一个锚点
  /// 都没有时不起 isolate，直接返回空表。
  static Future<Map<String, int>> tocAnchorCharOffsets(EpubBook book) {
    if (!_tocHasFragment(book.toc)) {
      return Future<Map<String, int>>.value(const <String, int>{});
    }
    return runIsolateWithRoots(
      () => tocAnchorCharOffsetsSync(book),
      debugName: 'OpenedEpubBook.tocAnchorCharOffsets',
    );
  }

  /// [tocAnchorCharOffsets] 的同步体。同一章的锚点合成一次 DOM 遍历。
  static Map<String, int> tocAnchorCharOffsetsSync(EpubBook book) {
    final Map<int, Set<String>> byChapter = <int, Set<String>>{};
    void walk(List<EpubTocItem> nodes) {
      for (final EpubTocItem item in nodes) {
        final String? fragment = tocHrefFragment(item.href);
        final int index = book.chapterIndexForHref(item.href);
        if (fragment != null && index >= 0) {
          byChapter.putIfAbsent(index, () => <String>{}).add(fragment);
        }
        walk(item.children);
      }
    }

    walk(book.toc);
    final Map<String, int> offsets = <String, int>{};
    for (final MapEntry<int, Set<String>> entry in byChapter.entries) {
      book.chapterAnchorCharOffsets(entry.key, entry.value).forEach((
        String fragment,
        int offset,
      ) {
        offsets[tocAnchorKey(entry.key, fragment)] = offset;
      });
    }
    return offsets;
  }

  static bool _tocHasFragment(List<EpubTocItem> nodes) => nodes.any(
    (EpubTocItem item) =>
        tocHrefFragment(item.href) != null || _tocHasFragment(item.children),
  );

  // ── 回退建书 ──────────────────────────────────────────────────────────────

  /// OPF 解析失败时按书行元数据重建。章节按 `chaptersJson` 的顺序（章号与库里的阅读
  /// 位置 / 收藏一致），正文按路径懒读（与主解析同一个 [EpubChapter.lazy]，开书不把
  /// 整本 HTML 读进内存）；越出解压根的 href 保留章节占位但不读任何文件。书行元数据
  /// 不可用（没有章节 / 结构不对）为 null，调用方退到目录扫描。
  static EpubBook? _bookFromStoredMetadata(
    EpubBookRow row,
    EpubExtractRoot root,
  ) {
    final Object? rawChapters = _decodeJson(row.chaptersJson);
    if (rawChapters is! List || rawChapters.isEmpty) return null;
    final List<EpubChapter> chapters = <EpubChapter>[];
    // BUG-1203：资源拦截器按 [EpubBook.mediaType]（即 resources 表）判「这是不是该
    // 走 HTML 处理链的内容文档」。chaptersJson 里逐章存着导入时解析到的 mediaType，
    // 直接灌进去，主路径与回退路径就用同一份真相源。键与 filePath 与解析器资源表
    // 同构造（[EpubExtractRoot.relativeHref]，保留大小写）。
    final Map<String, EpubResource> resources = <String, EpubResource>{};
    for (int i = 0; i < rawChapters.length; i++) {
      final Object? entry = rawChapters[i];
      if (entry is! Map) return null;
      final Object? href = entry['href'];
      if (href is! String) return null;
      final Object? rawId = entry['id'];
      final Object? rawMediaType = entry['mediaType'];
      final String id = rawId is String ? rawId : 'section-$i';
      final String mediaType = rawMediaType is String
          ? rawMediaType
          : 'text/html';
      final EpubResolvedPath? file = root.resolve(href);
      if (file == null) {
        chapters.add(
          EpubChapter(
            id: id,
            href: href,
            mediaType: mediaType,
            html: '',
            spineIndex: i,
          ),
        );
        continue;
      }
      chapters.add(
        EpubChapter.lazy(
          id: id,
          href: href,
          mediaType: mediaType,
          filePath: file.path,
          spineIndex: i,
        ),
      );
      resources[normalizeHref(root.relativeHref(file))] = EpubResource(
        mediaType: mediaType,
        filePath: file.path,
      );
    }

    final List<EpubTocItem> toc = <EpubTocItem>[];
    final String? tocJson = row.tocJson;
    final Object? rawToc = tocJson == null ? null : _decodeJson(tocJson);
    if (rawToc is List) {
      for (final Object? item in rawToc) {
        if (item is! Map) continue;
        final Object? title = item['title'];
        final Object? href = item['href'];
        toc.add(
          EpubTocItem(
            label: title is String ? title : '',
            href: href is String ? href : null,
          ),
        );
      }
    }

    return EpubBook(
      title: row.title,
      author: row.author,
      chapters: chapters,
      toc: toc,
      // TODO-1299：主解析路径会设 coverHref，制卡才能带书籍封面；回退路径同样带上
      // 书行的 coverPath（导入时落库的相对封面路径）。
      coverHref: row.coverPath,
      resources: resources,
      rootDirectory: root.directory,
    );
  }

  /// 解析失败且没有书行元数据：解压目录里的 HTML 文件按路径自然序当章节。
  static EpubBook _bookFromDirectoryScan(
    EpubExtractRoot root, {
    required String title,
    required String? coverHref,
  }) {
    final Directory dir = Directory(root.directory);
    final List<File> htmlFiles = dir.existsSync()
        ? (listTreeSync(dir.path, followLinks: true).whereType<File>().where((
              File f,
            ) {
              final String ext = p.extension(f.path).toLowerCase();
              return ext == '.html' || ext == '.xhtml' || ext == '.htm';
            }).toList()
            ..sort((File a, File b) => compareAudioFilePath(a.path, b.path)))
        : <File>[];
    final List<EpubChapter> chapters = <EpubChapter>[];
    for (final File f in htmlFiles) {
      final EpubResolvedPath? file = root.resolve(f.path);
      if (file == null) continue;
      chapters.add(
        EpubChapter.lazy(
          id: 'section-${chapters.length}',
          href: root.relativeHref(file),
          mediaType: 'text/html',
          filePath: file.path,
          spineIndex: chapters.length,
        ),
      );
    }
    return EpubBook(
      title: title,
      chapters: chapters,
      // TODO-1299：书行的 coverPath（旧书 / 无书行时为 null），纯目录回退也不丢封面。
      coverHref: coverHref,
      rootDirectory: root.directory,
    );
  }
}

/// [OpenedEpubBook.tocAnchorCharOffsets] 结果的键：章号 + 锚点 id。
String tocAnchorKey(int chapterIndex, String fragment) =>
    '$chapterIndex#$fragment';

/// TODO-131：从书行 `chaptersJson`（导入时写入的 `characters` 字段）复用每章字数，
/// 开书不对整本 EPUB 重算。仅当**每一章**都带合法非负 `characters` int、且条目数与
/// [expectedChapters] 严格一致时返回计数；任一缺失 / 类型错误 / 数量不符返回 null，
/// 调用方回退到后台 [OpenedEpubBook.recountChapters]。
List<int>? storedChapterCharCounts(String chaptersJson, int expectedChapters) {
  if (expectedChapters <= 0) return null;
  final Object? decoded = _decodeJson(chaptersJson);
  if (decoded is! List || decoded.length != expectedChapters) return null;
  final List<int> counts = <int>[];
  for (final Object? entry in decoded) {
    if (entry is! Map) return null;
    final Object? raw = entry['characters'];
    if (raw is! int || raw < 0) return null;
    counts.add(raw);
  }
  return counts;
}

/// TODO-1192：书行 `chaptersJson` 里每章 `characters` 是否已是当前口径
/// （[kChapterCharCountCaliber]）。仅当**每一章**条目都带 `charCaliber` == 当前版本、
/// 且条目数与 [expectedChapters] 一致时为 true。与 [storedChapterCharCounts] 拆开：
/// 后者只管「计数是否可用」（口径无关，旧书也先用旧计数别闪 0），本函数只管「口径
/// 是否最新」。
bool storedChapterCharCaliberIsCurrent(
  String chaptersJson,
  int expectedChapters,
) {
  if (expectedChapters <= 0) return false;
  final Object? decoded = _decodeJson(chaptersJson);
  if (decoded is! List || decoded.length != expectedChapters) return false;
  for (final Object? entry in decoded) {
    if (entry is! Map) return false;
    if (entry['charCaliber'] != kChapterCharCountCaliber) return false;
  }
  return true;
}

Object? _decodeJson(String raw) {
  try {
    return jsonDecode(raw);
  } on FormatException {
    return null;
  }
}
