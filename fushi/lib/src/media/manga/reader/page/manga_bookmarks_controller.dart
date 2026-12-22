/// 漫画阅读页的书签（L4 拆漫画页 State 第三轮）：本书书签列表、当前屏上的那条、
/// 加 / 删、书签面板与跳到书签。
///
/// 原先散在 `_MangaFushiPageState` 里（`_bookmarkBookUid` / `_bookmarks` 两个字段，
/// `_reloadBookmarks`、`_bookmarkOnScreen`、`_bookmarkChapterName`、
/// `_toggleBookmarkHere`、`_showBookmarks`、`_jumpToBookmark(Unguarded)` 七个方法）。
/// 书签按页存，复用 Bookmarks 表（纯函数见 manga_reader_bookmarks.dart）；页面只经
/// [MangaBookmarksHost] 给它当前位置与跳转命令。
library;

import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_bookmarks.dart';
import 'package:fushi/src/reader/bookmark_edit_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark, BookmarkRepository;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:material_ui/material_ui.dart' show BuildContext, ImageProvider;

/// 书签控制器向页面要的东西：页面还在不在、弹面板用的 context、当前屏位置与
/// 跳转命令。章上下文（书架条目、当前章键）由 [MangaBookmarkChapterContext] 给。
abstract interface class MangaBookmarksHost {
  /// 页面还挂着（`State.mounted`）。
  bool get bookmarksHostAlive;

  /// 弹书签面板用的 context。
  BuildContext get bookmarksHostContext;

  /// 正文（manga.json）已装好：没装好时不判「屏上书签」、不加书签。
  bool get bookmarksHostContentLoaded;

  /// 当前可见页的半开区间（双页两页都算）。
  (int, int) bookmarksHostVisiblePageRange();

  /// 当前页（双页时 spread 第一页）：加书签落在这一页。
  int get bookmarksHostCurrentPage;

  /// 书行标题（不是书架在线条目时书签的书名）。
  String? get bookmarksHostRowTitle;

  /// 当前章第 [pageIndex] 页的缩略图（书签面板用）。
  ImageProvider? bookmarksHostPageThumbnail(int pageIndex);

  /// 同章跳到 0-based 页 [pageIndex]。
  Future<void> bookmarksHostJumpToPage(int pageIndex);

  /// 换到第 [chapterIndex] 章并落在 [initialPage]（先结算当前章进度）。
  Future<void> bookmarksHostSwitchToChapter(
    int chapterIndex, {
    required int initialPage,
  });

  /// 书签列表变了：页面重建（顶栏书签键的实心 / 空心跟着换）。
  void bookmarksHostChanged();
}

/// 书签要的「章」上下文：书架在线条目与当前章键（由装载器 `MangaChapterLoader` 实现）。
///
/// 书签只读这两项，不依赖整个装载器——装载器连着下载 / OCR / 偏好等一大片，直接 import
/// 会把本控制器拖进 lib/ 的大 import 环（import_cycle_guard_test）。
abstract interface class MangaBookmarkChapterContext {
  /// 当前书架在线条目（本地卷 / 不是书架条目时 null）。
  OnlineMangaLibraryEntry? get shelfEntry;

  /// 当前章在书架条目里的章键（不是书架条目时 null）。
  String? get shelfChapterKey;
}

/// 漫画阅读页书签的唯一持有者。
class MangaBookmarksController {
  MangaBookmarksController({
    required MangaBookmarksHost host,
    required FushiDatabase database,
    required MangaBookmarkChapterContext chapter,
  }) : _host = host,
       _database = database,
       _chapter = chapter;

  final MangaBookmarksHost _host;
  final FushiDatabase _database;
  final MangaBookmarkChapterContext _chapter;

  String? _bookUid;
  List<Bookmark> _items = const <Bookmark>[];

  /// 书签挂在哪本书上（书行 uid；书行还没读到 / uid 为空时 null）。
  String? get bookUid => _bookUid;

  /// 本书能用书签（书行有 uid）。
  bool get available => _bookUid != null;

  /// 当前屏上有书签（顶栏书签键实心）。
  bool get bookmarkedHere => onScreen() != null;

  /// 书行读到了：绑定书签所属的书并读一遍书签。
  void bindBook(String uid) {
    _bookUid = uid.isEmpty ? null : uid;
    unawaited(reload());
  }

  /// 重读本书书签（顶栏书签键的实心 / 空心据此判定）。
  Future<void> reload() async {
    final String? bookUid = _bookUid;
    if (bookUid == null) return;
    try {
      final List<Bookmark> items = await BookmarkRepository(
        _database,
      ).getBookmarks(bookUid);
      if (!_host.bookmarksHostAlive) return;
      _items = items;
      _host.bookmarksHostChanged();
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.loadBookmarks',
        error,
        stack,
      );
    }
  }

  /// 当前屏上的书签（同章、页码落在可见页范围；双页两页都算）。
  Bookmark? onScreen([List<Bookmark>? bookmarks]) {
    if (!_host.bookmarksHostContentLoaded) return null;
    final (int start, int end) = _host.bookmarksHostVisiblePageRange();
    return mangaBookmarkOnScreen(
      bookmarks ?? _items,
      chapterKey: _chapter.shelfChapterKey,
      startPage: start,
      endPage: end,
    );
  }

  /// 书签所在章的章名（在线条目按章键查；查不到 / 本地卷 null）。
  String? _chapterName(String? chapterKey) {
    final OnlineMangaLibraryEntry? entry = _chapter.shelfEntry;
    if (entry == null || chapterKey == null) return null;
    final int index = entry.indexOfChapterKey(chapterKey);
    if (index < 0) return null;
    return mangaChapterDisplayName(entry.chapters[index]);
  }

  /// 当前屏有书签就移除，没有就在当前页加一条（书签快捷键 / 顶栏书签键）。
  Future<void> toggleHere() => toggle(onScreen());

  /// [existing] 非空就移除它，否则在当前页（双页时 spread 第一页）加一条。
  Future<void> toggle(Bookmark? existing) async {
    final String? bookUid = _bookUid;
    if (bookUid == null || !_host.bookmarksHostContentLoaded) return;
    if (existing != null && !await _confirmRemoval(existing)) return;
    final BookmarkRepository repo = BookmarkRepository(_database);
    try {
      if (existing != null) {
        final int? id = existing.id;
        if (id != null) await repo.removeBookmarkById(id);
        FushiToast.show(msg: t.reader_bookmark_removed);
      } else {
        final String? chapterKey = _chapter.shelfChapterKey;
        final int page = _host.bookmarksHostCurrentPage;
        await repo.addBookmark(
          bookUid,
          Bookmark(
            sectionIndex: page,
            normCharOffset: 0,
            label: mangaBookmarkStoredLabel(
              page: page,
              chapterName: _chapterName(chapterKey),
            ),
            createdAt: DateTime.now(),
            bookUid: bookUid,
            bookTitle:
                _chapter.shelfEntry?.series.title ??
                _host.bookmarksHostRowTitle,
            chapterKey: chapterKey,
          ),
        );
        FushiToast.show(
          msg: t.reader_bookmark_added,
          severity: ToastSeverity.success,
        );
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.toggleBookmark',
        error,
        stack,
      );
    }
    await reload();
  }

  Future<bool> _confirmRemoval(Bookmark bookmark) async {
    if (!_host.bookmarksHostAlive) return false;
    return confirmBookmarkRemoval(_host.bookmarksHostContext, bookmark);
  }

  /// 书签的自动标题（用户没起过标题时显示的那个）。
  String _autoTitle(Bookmark bookmark) => mangaBookmarkTitle(
    bookmark,
    chapterName: _chapterName(bookmark.chapterKey),
  );

  /// 编辑书签的标题 / 备注（不动页码与章键）。
  Future<void> _edit(Bookmark bookmark) async {
    if (!_host.bookmarksHostAlive) return;
    final BookmarkTextEdit? edit = await showBookmarkEditDialog(
      context: _host.bookmarksHostContext,
      bookmark: bookmark,
      autoTitle: _autoTitle(bookmark),
    );
    if (edit == null) return;
    await saveBookmarkTextEdit(_database, bookmark, edit);
  }

  /// 书签面板：只列本书的书签（在线条目其它章的也列出）。
  Future<void> showSheet() async {
    final String? bookUid = _bookUid;
    if (bookUid == null || !_host.bookmarksHostAlive) return;
    final BookmarkRepository repo = BookmarkRepository(_database);
    await showMangaBookmarkSheet(
      context: _host.bookmarksHostContext,
      load: () async {
        await reload();
        return _items;
      },
      onScreen: onScreen,
      toggleCurrent: toggle,
      onDelete: (Bookmark bookmark) async {
        final int? id = bookmark.id;
        if (id == null || !await _confirmRemoval(bookmark)) return;
        try {
          await repo.removeBookmarkById(id);
        } on Object catch (error, stack) {
          ErrorLogService.instance.log(
            'MangaFushiPage.removeBookmark',
            error,
            stack,
          );
        }
      },
      onEdit: _edit,
      onSelect: (Bookmark bookmark) => unawaited(_jumpTo(bookmark)),
      titleOf: _autoTitle,
      // 缩略图只给当前章的书签：其它章的页图不在当前 payload 里。
      thumbnailOf: (Bookmark bookmark) =>
          bookmark.chapterKey == _chapter.shelfChapterKey
          ? _host.bookmarksHostPageThumbnail(bookmark.sectionIndex)
          : null,
    );
  }

  /// 跳到书签：同章（或本地卷）跳页；在线其它章先存当前章进度再换章落页；章已不在
  /// 列表里给提示、不跳。
  Future<void> _jumpTo(Bookmark bookmark) => guardMangaChapterNavigation(
    'bookmarkJump',
    () => _jumpToUnguarded(bookmark),
    mounted: () => _host.bookmarksHostAlive,
  );

  Future<void> _jumpToUnguarded(Bookmark bookmark) async {
    final OnlineMangaLibraryEntry? entry = _chapter.shelfEntry;
    final MangaBookmarkJump jump = resolveMangaBookmarkJump(
      bookmark,
      currentChapterKey: _chapter.shelfChapterKey,
      chapterKeys: entry?.chapters
          .map((OnlineMangaChapter chapter) => chapter.key)
          .toList(growable: false),
    );
    switch (jump.kind) {
      case MangaBookmarkJumpKind.currentChapter:
        await _host.bookmarksHostJumpToPage(jump.page);
      case MangaBookmarkJumpKind.otherChapter:
        await _host.bookmarksHostSwitchToChapter(
          jump.chapterIndex!,
          initialPage: jump.page,
        );
      case MangaBookmarkJumpKind.chapterMissing:
        FushiToast.show(
          msg: t.manga_reader_bookmark_chapter_missing,
          severity: ToastSeverity.warning,
        );
    }
  }
}
