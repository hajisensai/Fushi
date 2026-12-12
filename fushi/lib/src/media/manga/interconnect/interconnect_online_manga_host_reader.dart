import 'dart:typed_data';

import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show MangaPageChanged;
import 'package:fushi_engine/sync/online_manga_host_reader.dart';

/// 互联 host 侧：用本机在线漫画运行时给对端现取**没下载的章**。
///
/// 对端（尤其 iPhone——按 App Store 合规本机没有在线源宿主）经互联读 host 书架上的
/// Mihon / 网页漫画条目，取页走的是 host 自己的运行时，与 host 本机在线直读同一对
/// `resolveChapterPages` / `fetchChapterPage`。
///
/// 只认领 host 本平台真有运行时的条目：iOS host、Aidoku 遗留条目、以及本身就是从
/// 别的 host 收来的互联条目（不做二跳转发）一律 [canServe] false，对端只看到已下载的章。
class InterconnectOnlineMangaHostReader implements OnlineMangaHostReader {
  InterconnectOnlineMangaHostReader(this._serviceFor);

  /// 按 runtime 取书架服务（生产 = `OnlineSourcesHost.onlineMangaLibraryService`）。
  final OnlineMangaLibraryService Function(OnlineMangaRuntimeKind runtime)
  _serviceFor;

  /// 最近几章的页表：对端逐页取图，每页都重新解析整章页表会把源站打爆。失败的
  /// 解析不留（下次重试），容量够覆盖「当前章 + 预取下一章」再加几章余量。
  ///
  /// 页表经 [OnlineMangaChapterPageRefs] 持有：桌面 sidecar 一重启（装 / 更新 /
  /// 卸扩展），缓存里的取页引用整份作废，由它重解析换新（BUG-4917）；源端页表变了
  /// （页数或某页身份，audit-035）就把这份页表丢掉，对端下次按新页表重开。
  final Map<String, Future<OnlineMangaChapterPageRefs>> _pageTables =
      <String, Future<OnlineMangaChapterPageRefs>>{};
  static const int _pageTableCapacity = 8;

  @override
  bool canServe(String sourceMetadata) {
    final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
      sourceMetadata,
    );
    if (entry == null) return false;
    return _runtimeAvailable(entry.runtime);
  }

  @override
  Future<List<String?>> chapterPageKeys({
    required String bookKey,
    required String sourceMetadata,
    required Map<String, Object?> chapter,
  }) async {
    final OnlineMangaChapterPageRefs pages = await _pages(
      bookKey,
      sourceMetadata,
      chapter,
    );
    return <String?>[
      for (int index = 0; index < pages.length; index++) pages[index].pageKey,
    ];
  }

  @override
  Future<Uint8List> chapterPage({
    required String bookKey,
    required String sourceMetadata,
    required Map<String, Object?> chapter,
    required int index,
    required String? expectedPageKey,
  }) async {
    final Future<OnlineMangaChapterPageRefs> table = _pages(
      bookKey,
      sourceMetadata,
      chapter,
    );
    final OnlineMangaChapterPageRefs pages = await table;
    RangeError.checkValidIndex(index, null, 'index', pages.length);
    // 调用方按 [chapterPageKeys] 那份页表定的这一页（HBK-AUDIT-205）；那份页表可能
    // 已被淘汰、这里拿到的是重解析出的另一份。在取图所用的这份上核对身份，换了页
    // 就不取：按页序取会把另一页端出去。
    if (expectedPageKey != null && pages[index].pageKey != expectedPageKey) {
      throw MangaPageChanged(
        'online manga page $index changed at the source: $bookKey',
      );
    }
    try {
      return await pages.fetch(index);
    } catch (_) {
      if (pages.pageTableChanged) {
        _pageTables.removeWhere(
          (String _, Future<OnlineMangaChapterPageRefs> cached) =>
              identical(cached, table),
        );
      }
      rethrow;
    }
  }

  Future<OnlineMangaChapterPageRefs> _pages(
    String bookKey,
    String sourceMetadata,
    Map<String, Object?> chapterJson,
  ) {
    final OnlineMangaLibraryEntry entry = _parse(sourceMetadata);
    if (!_runtimeAvailable(entry.runtime)) {
      throw StateError('online manga runtime unavailable: ${entry.runtime}');
    }
    final OnlineMangaChapter? chapter = OnlineMangaChapter.fromJson(
      chapterJson,
    );
    if (chapter == null) {
      throw StateError('malformed online manga chapter: $bookKey');
    }
    final String cacheKey = _pageTableKey(entry, chapter);
    final Future<OnlineMangaChapterPageRefs>? cached = _pageTables.remove(
      cacheKey,
    );
    if (cached != null) {
      // 重新插到末尾 = 最近使用。
      _pageTables[cacheKey] = cached;
      return cached;
    }
    final OnlineMangaRuntimeAdapter adapter = _serviceFor(
      entry.runtime,
    ).adapter;
    final Future<OnlineMangaChapterPageRefs> resolving = adapter
        .resolveChapterPages(entry: entry, chapter: chapter)
        .then(
          (List<OnlineMangaPageRef> pages) => OnlineMangaChapterPageRefs(
            adapter: adapter,
            entry: entry,
            chapter: chapter,
            pages: pages,
          ),
        );
    _pageTables[cacheKey] = resolving;
    while (_pageTables.length > _pageTableCapacity) {
      _pageTables.remove(_pageTables.keys.first);
    }
    resolving.then<void>(
      (OnlineMangaChapterPageRefs _) {},
      onError: (Object _) {
        if (identical(_pageTables[cacheKey], resolving)) {
          _pageTables.remove(cacheKey);
        }
      },
    );
    return resolving;
  }

  /// 页表缓存键 = 决定这份页表的全部输入（`resolveChapterPages` 只看源与章）：运行时、扩展、源、作品、章。
  /// 不用 host 侧的 `bookKey`：它只在一个库里唯一，多库 host 上两个库的同名书会互相拿到对方的页表；
  /// 反过来同一部作品挂在两个库里，按源身份也能共用同一份解析结果。
  static String _pageTableKey(
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  ) => <String>[
    entry.runtime.wireValue,
    entry.extensionPackage,
    entry.sourceId,
    entry.series.key,
    chapter.key,
  ].join('\u0000');

  static OnlineMangaLibraryEntry _parse(String sourceMetadata) {
    final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
      sourceMetadata,
    );
    if (entry == null) {
      throw StateError('not an online manga entry');
    }
    return entry;
  }

  /// 判据不碰 `OnlineSourcesHost.mihonManager`：它在没有 Mihon 宿主的平台上直接抛。
  static bool _runtimeAvailable(OnlineMangaRuntimeKind runtime) {
    switch (runtime) {
      case OnlineMangaRuntimeKind.mihon:
        return OnlineSourceKind.manga.isAvailable;
      case OnlineMangaRuntimeKind.web:
        // 网页漫画不需要扩展宿主，只过合规门。
        return StoreRestrictedCapability.onlineMangaSource.isAvailable;
      case OnlineMangaRuntimeKind.aidoku:
      case OnlineMangaRuntimeKind.interconnect:
      // Kavita 条目在本机直连用户自己的服务器读，互联 host 不代读。
      case OnlineMangaRuntimeKind.kavita:
        return false;
    }
  }
}
