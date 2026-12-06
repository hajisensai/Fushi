import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/library/manga_adjacent_chapter.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart';

/// 漫画页交给 [MangaChapterPrefetcher] 的最小视图：书架在线条目、当前章与读到
/// 哪一页，以及此刻能不能往后预下载。
abstract interface class MangaChapterPrefetchHost {
  /// 页面还挂着。
  bool get prefetchHostAlive;

  /// 书架在线条目；本地书为 null（没有相邻章可言）。
  OnlineMangaLibraryEntry? get prefetchShelfEntry;

  /// 当前章在 [prefetchShelfEntry] 章表里的下标。
  int get prefetchChapterIndex;

  /// 持久化书行（uid 查章状态、bookKey 定位下载目录）；没有时为 null。
  EpubBookRow? get prefetchBookRow;

  /// 本书生效的阅读器偏好（跳过已读 / 跳过重复章节 / 预下载开关）。
  MangaReaderPreferences get prefetchPreferences;

  /// 当前页号与当前载荷页数（「读过约 2/3」判据）。
  int get prefetchCurrentPage;
  int get prefetchPageCount;

  /// 此刻不该预下载：当前章未下载 / 在线直读 / 正在换章 / 卡片来源回看。
  bool get prefetchBlocked;

  FushiDatabase get prefetchDatabase;

  MangaDownloadService get prefetchDownloads;
}

/// 书架在线条目的相邻章解析与「预下载下一话」（对齐 Mihon「预下载」）。相邻章判据
/// 只在这里写一次：翻过章节边界、底栏上一章 / 下一章、预下载三处共用。
final class MangaChapterPrefetcher {
  MangaChapterPrefetcher({required MangaChapterPrefetchHost host})
    : _host = host;

  final MangaChapterPrefetchHost _host;

  /// 本会话已判过预下载的章：每章每会话只判一次。
  final Set<String> _checkedChapterKeys = <String>{};

  /// 阅读顺序上的相邻章（源按新→旧，方向见 [kMangaNextChapterStep]），按本书
  /// 生效的「跳过已读 / 跳过重复章节」过滤；没有可去的章返回 null。
  Future<int?> adjacentChapterIndex({required bool forward}) async {
    final OnlineMangaLibraryEntry? entry = _host.prefetchShelfEntry;
    final EpubBookRow? row = _host.prefetchBookRow;
    if (entry == null) return null;
    final MangaReaderPreferences prefs = _host.prefetchPreferences;
    Set<String> readKeys = const <String>{};
    if (prefs.skipRead && row != null && row.uid.isNotEmpty) {
      final Map<String, MangaChapterStateRow> states = await _host
          .prefetchDatabase
          .getMangaChapterStates(row.uid);
      readKeys = <String>{
        for (final MapEntry<String, MangaChapterStateRow> e in states.entries)
          if (e.value.readAt != null) e.key,
      };
    }
    return resolveAdjacentMangaChapter(
      chapters: entry.chapters,
      currentIndex: _host.prefetchChapterIndex,
      forward: forward,
      readChapterKeys: readKeys,
      skipRead: prefs.skipRead,
      skipDuplicate: prefs.skipDuplicate,
    );
  }

  /// 预下载下一话：读在线章过了约 2/3（短章一进来就算），且下一话没下载、没在
  /// 队列里，就把它排进下载队列——连续阅读不必在每个章节边界停下来等下载。每章
  /// 每会话只判一次；本地书与来源回看会话不参与。
  ///
  /// 只有当前章本身是已下载章时才往后预下载（与 Mihon 同口径）：在线直读的用户
  /// 选的就是不下载，读到哪就把下一话持久化下到哪会悄悄累积流量与存储、并与直读
  /// 会话一起对源站翻倍并发（所有者 2026-09-26 拍板）。
  Future<void> maybePrefetchNext() async {
    final OnlineMangaLibraryEntry? entry = _host.prefetchShelfEntry;
    final EpubBookRow? row = _host.prefetchBookRow;
    final int index = _host.prefetchChapterIndex;
    final String? chapterKey =
        entry == null || index < 0 || index >= entry.chapters.length
        ? null
        : entry.chapters[index].key;
    if (entry == null ||
        row == null ||
        chapterKey == null ||
        _host.prefetchBlocked ||
        !_host.prefetchPreferences.downloadAhead ||
        _checkedChapterKeys.contains(chapterKey) ||
        !shouldPrefetchNextMangaChapter(
          currentPage: _host.prefetchCurrentPage,
          pageCount: _host.prefetchPageCount,
        )) {
      return;
    }
    _checkedChapterKeys.add(chapterKey);
    try {
      final int? target = await adjacentChapterIndex(forward: true);
      if (target == null || !_host.prefetchHostAlive) return;
      final OnlineMangaChapter next = entry.chapters[target];
      // 锁定章入队必败（要登录购买），预下载不替用户去撞。
      if (next.locked) return;
      if (await isChapterDownloaded(
        await onlineMangaBookDirectory(_host.prefetchDatabase, row.bookKey),
        next.key,
      )) {
        return;
      }
      // 已有任务行就不动：排队 / 下载中本来就会下完；失败 / 已取消是用户看得见
      // 的状态，后台静默重排会把「我取消了」悄悄推翻。
      final MangaDownloadService downloads = _host.prefetchDownloads;
      final MangaDownloadJobRow? job = (await downloads.jobsForBook(
        row.bookKey,
      ))[next.key];
      if (job != null && job.status != MangaDownloadJobStatus.done) return;
      if (!_host.prefetchHostAlive) return;
      await downloads.enqueueChapter(
        entry: entry,
        chapter: next,
        autoOcr: false,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.prefetchNextChapter',
        error,
        stack,
      );
    }
  }
}
