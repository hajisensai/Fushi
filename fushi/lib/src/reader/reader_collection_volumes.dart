/// 阅读器的「同合集卷」上下文（BUG-2521）：当前书所属主合集里的兄弟书，供章节
/// 列表 / 插图画廊出卷切换。
///
/// 数据只读、一次装载：合集归属与成员顺序都来自 `media_collection_items`（书域
/// entryKey = `EpubBooks.uid`，与书架折叠归属同口径），不另起持久化。兄弟卷的
/// EPUB 在需要「查看」（列目录 / 看插图）时才经 `OpenedEpubBook.open` 在后台
/// isolate 打开，按卷缓存。
library;

import 'dart:async' show unawaited;
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/epub/opened_epub_book.dart';

import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/reader/ttu_toc_flatten.dart';

/// 合集里的一卷（一本书）。
class ReaderVolume {
  const ReaderVolume({
    required this.bookKey,
    required this.uid,
    required this.title,
    required this.extractDir,
    required this.format,
  });

  final String bookKey;
  final String uid;
  final String title;
  final String extractDir;
  final BookFormat format;

  /// 只有 EPUB 卷能在本阅读器里「无感查看」（解析目录 / 插图）；PDF / 漫画卷
  /// 只能整卷切过去（由各自阅读器打开）。
  bool get canPeek => format == BookFormat.epub;
}

/// 当前书的同合集卷上下文：≥2 卷才成立（单卷合集 / 不在合集里 → null）。
class ReaderVolumeContext {
  const ReaderVolumeContext({
    required this.collectionId,
    required this.collectionName,
    required this.volumes,
    required this.currentIndex,
  });

  final int collectionId;
  final String collectionName;

  /// 合集内顺序（`sortIndex` 升序，与合集详情页 / 书架卡片同序）。
  final List<ReaderVolume> volumes;

  /// 当前书在 [volumes] 里的下标。
  final int currentIndex;

  ReaderVolume get current => volumes[currentIndex];
}

/// 装载当前书（[bookUid]）的同合集卷上下文。归属取**最小 collectionId**（与书架
/// 折叠归属 `getPrimaryCollectionIdByEntry` 同一判据）；成员里只收书行仍在库的
/// epub 域条目。
Future<ReaderVolumeContext?> loadReaderVolumeContext(
  FushiDatabase db, {
  required String bookUid,
}) async {
  if (bookUid.isEmpty) return null;
  final Map<String, int> primary = await db.getPrimaryCollectionIdByEntry();
  final int? collectionId = primary['${MediaKind.epub.dbValue}|$bookUid'];
  if (collectionId == null) return null;
  final MediaCollectionRow? collection = await db.getMediaCollectionById(
    collectionId,
  );
  if (collection == null) return null;
  final List<String> memberUids = <String>[
    for (final MediaCollectionItemRow item in await db.getCollectionItems(
      collectionId,
    ))
      if (item.mediaType == MediaKind.epub.dbValue) item.entryKey,
  ];
  final Map<String, EpubBookMeta> byUid = <String, EpubBookMeta>{
    for (final EpubBookMeta b in await db.getEpubBookMetas(uids: memberUids))
      b.uid: b,
  };
  final List<ReaderVolume> volumes = <ReaderVolume>[];
  for (final String uid in memberUids) {
    final EpubBookMeta? row = byUid[uid];
    if (row == null) continue; // 孤儿成员（书已删）→ 读取期过滤。
    volumes.add(
      ReaderVolume(
        bookKey: row.bookKey,
        uid: row.uid,
        title: row.title,
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
        format: BookFormat.parseOrEpub(row.format),
      ),
    );
  }
  if (volumes.length < 2) return null;
  final int currentIndex = volumes.indexWhere(
    (ReaderVolume v) => v.uid == bookUid,
  );
  if (currentIndex < 0) return null;
  return ReaderVolumeContext(
    collectionId: collectionId,
    collectionName: collection.name,
    volumes: volumes,
    currentIndex: currentIndex,
  );
}

/// 由解析好的 [EpubBook] 建章节列表（与阅读器自己的 `_buildTtuToc` 同一规则：
/// 无 TOC 的书按章序号自动命名）。[autoLabel] 接 i18n 的 `auto_chapter`。
List<TtuTocEntry> buildTtuTocForBook(
  EpubBook book, {
  required String Function(int n) autoLabel,
}) {
  if (book.toc.isEmpty) {
    return List<TtuTocEntry>.generate(
      book.chapters.length,
      (int i) => TtuTocEntry(index: i, label: autoLabel(i + 1)),
    );
  }
  return flattenTtuTocEntries(book.toc, book.chapterIndexForHref);
}

/// 打开一本已导入 EPUB 供「查看」（兄弟卷的目录 / 插图、书架端插图册）：与阅读器
/// 开书同一个入口 [OpenedEpubBook.open]——后台 isolate 解析，OPF 解析失败时同一套
/// 书行元数据 / 目录扫描回退；插图表走 [OpenedEpubBook.images]（盘上缓存、并发去重）。
///
/// [uid] 为空（旧行）或书行已不在时不带书行，回退只剩目录扫描；[title] 是目录回退时
/// 的书名。
Future<OpenedEpubBook> openImportedEpubForPeek(
  FushiDatabase db, {
  required String uid,
  required String extractDir,
  required String title,
}) async {
  final EpubBookRow? stored = uid.isEmpty
      ? null
      : await db.getEpubBookByUid(uid);
  return OpenedEpubBook.open(
    root: EpubExtractRoot(extractDir),
    stored: stored,
    untitledTitle: title,
  );
}

/// 兄弟卷打开结果缓存：同一卷只打开一次，失败不缓存（下次再试）。
class ReaderVolumeBookCache {
  ReaderVolumeBookCache(this._db);

  final FushiDatabase _db;
  final Map<String, Future<OpenedEpubBook>> _pending =
      <String, Future<OpenedEpubBook>>{};

  Future<OpenedEpubBook> bookFor(ReaderVolume volume) {
    return _pending.putIfAbsent(volume.uid, () {
      final Future<OpenedEpubBook> opened = openImportedEpubForPeek(
        _db,
        uid: volume.uid,
        extractDir: volume.extractDir,
        title: volume.title,
      );
      unawaited(
        opened.then<void>(
          (_) {},
          onError: (Object _) {
            _pending.remove(volume.uid);
          },
        ),
      );
      return opened;
    });
  }

  /// 把阅读器已打开的当前书直接登记进来（当前卷不重复打开，插图表也共用）。
  void seed(ReaderVolume volume, OpenedEpubBook opened) {
    _pending[volume.uid] = Future<OpenedEpubBook>.value(opened);
  }
}

/// 兄弟卷的插图文件解析：与阅读器 `_readerImageFileForUrl` 同一个越界解析器
/// （[EpubExtractRoot.resolve]），只是根目录换成该卷的。
File? volumeImageFile(ReaderVolume volume, EpubImageRef ref) =>
    volume.extractDir.isEmpty
    ? null
    : epubImageFileFor(EpubExtractRoot(volume.extractDir), ref);

/// 按解压根 [root] 解析 [ref] 指向的插图文件：必须落在根内、且文件真实存在，否则
/// null。兄弟卷与书架端插图册共用。
File? epubImageFileFor(EpubExtractRoot root, EpubImageRef ref) {
  final File? file = root.resolve(ref.src)?.file;
  return file != null && file.existsSync() ? file : null;
}
