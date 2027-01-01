/// 漫画阅读器的导航面板：上面色块说现在在哪，下面章节 / 页面 / 书签三段在原地切换
/// （2027-01-01 拍板把原来三个分开的面板合成一个，统一从右侧打开）。
///
/// 章节、页面、书签三个入口各自直达对应的段。用不了的段不出现：本地卷没有章节，
/// 正文没装好没有页面，书行没有 uid 用不了书签；要直达的段用不了就不打开面板。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart' show MangaChapterStateRow;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_pane.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_bookmarks.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_page_grid.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheet, ReaderSideSheetSide, showReaderSideSheet;
import 'package:fushi/src/reader/reader_navigation_hero.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_stats_position.dart'
    show ReaderPositionSnapshot;
import 'package:fushi/src/stats/stat_format.dart' show formatStatTime;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 面板的段。
enum MangaNavigationTab { chapters, pages, bookmarks }

/// 用户在面板里选中的去处；跳转由阅读器执行。
sealed class MangaNavigationTarget {
  const MangaNavigationTarget();
}

/// 书架条目章节表里的第 [index] 章。
class MangaChapterTarget extends MangaNavigationTarget {
  const MangaChapterTarget(this.index);
  final int index;
}

/// 本章 0-based 第 [page] 页。
class MangaPageTarget extends MangaNavigationTarget {
  const MangaPageTarget(this.page);
  final int page;
}

class MangaBookmarkTarget extends MangaNavigationTarget {
  const MangaBookmarkTarget(this.bookmark);
  final Bookmark bookmark;
}

/// 各章的已读状态与已下载的章键。
typedef MangaChapterMarks = ({
  Map<String, MangaChapterStateRow> states,
  Set<String> downloaded,
});

/// 「章节」段的数据。
@immutable
class MangaNavigationChapters {
  const MangaNavigationChapters({
    required this.entry,
    required this.currentChapterKey,
    required this.initialNewestFirst,
    required this.load,
    this.onNewestFirstChanged,
  });

  final OnlineMangaLibraryEntry entry;
  final String? currentChapterKey;
  final bool initialNewestFirst;
  final ValueChanged<bool>? onNewestFirstChanged;
  final Future<MangaChapterMarks> Function() load;
}

/// 「页面」段的数据。
@immutable
class MangaNavigationPages {
  const MangaNavigationPages({
    required this.currentPages,
    required this.thumbnail,
    this.createPrefetcher,
  });

  /// 当前屏上的页（双页两页都算）。
  final Set<int> Function() currentPages;
  final ImageProvider? Function(int pageIndex) thumbnail;
  final MangaPageGridPrefetcher? Function()? createPrefetcher;
}

/// 打开导航面板并停在 [initialTab]；返回用户选中的去处，关掉返回 null。
/// [initialTab] 那一段用不了时直接返回 null、不打开。
Future<MangaNavigationTarget?> showMangaNavigationPanel({
  required BuildContext context,
  required MangaNavigationTab initialTab,
  required ValueListenable<int> page,
  required String title,
  required ReaderPositionSnapshot Function() position,
  ImageProvider? cover,
  Future<double?> Function()? loadMsPerPage,
  MangaNavigationChapters? chapters,
  MangaNavigationPages? pages,
  MangaBookmarkPaneActions? bookmarks,
}) async {
  final bool available = switch (initialTab) {
    MangaNavigationTab.chapters => chapters != null,
    MangaNavigationTab.pages => pages != null,
    MangaNavigationTab.bookmarks => bookmarks != null,
  };
  if (!available) return null;
  return showReaderSideSheet<MangaNavigationTarget>(
    context: context,
    side: ReaderSideSheetSide.right,
    bottomSheetWhenCompact: true,
    builder: (BuildContext sheetContext) => MangaNavigationPanel(
      initialTab: initialTab,
      page: page,
      title: title,
      cover: cover,
      position: position,
      loadMsPerPage: loadMsPerPage,
      chapters: chapters,
      pages: pages,
      bookmarks: bookmarks,
      onSelect: (MangaNavigationTarget target) =>
          Navigator.of(sheetContext).pop(target),
      onClose: () => Navigator.of(sheetContext).maybePop(),
    ),
  );
}

class MangaNavigationPanel extends StatefulWidget {
  const MangaNavigationPanel({
    required this.initialTab,
    required this.page,
    required this.title,
    required this.position,
    required this.onSelect,
    required this.onClose,
    this.cover,
    this.loadMsPerPage,
    this.chapters,
    this.pages,
    this.bookmarks,
    super.key,
  });

  final MangaNavigationTab initialTab;

  /// 当前页：面板开着时翻页，色块与当前页标记跟着走。
  final ValueListenable<int> page;

  /// 话名（书架在线条目）或书名（本地卷）。
  final String title;
  final ImageProvider? cover;
  final ReaderPositionSnapshot Function() position;

  /// 读一页大约多少毫秒；没有样本（或没给）时不显示「还需」。
  final Future<double?> Function()? loadMsPerPage;
  final MangaNavigationChapters? chapters;
  final MangaNavigationPages? pages;
  final MangaBookmarkPaneActions? bookmarks;
  final ValueChanged<MangaNavigationTarget> onSelect;
  final VoidCallback onClose;

  @override
  State<MangaNavigationPanel> createState() => _MangaNavigationPanelState();
}

class _MangaNavigationPanelState extends State<MangaNavigationPanel>
    with SingleTickerProviderStateMixin {
  late final List<MangaNavigationTab> _tabs = <MangaNavigationTab>[
    if (widget.chapters != null) MangaNavigationTab.chapters,
    if (widget.pages != null) MangaNavigationTab.pages,
    if (widget.bookmarks != null) MangaNavigationTab.bookmarks,
  ];
  TabController? _controller;
  double? _msPerPage;
  MangaChapterMarks? _marks;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMsPerPage());
    unawaited(_loadMarks());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller ??= TabController(
      length: _tabs.length,
      initialIndex: _tabs.indexOf(widget.initialTab).clamp(0, _tabs.length - 1),
      animationDuration: fushiMotionDuration(context, FushiMotion.medium),
      vsync: this,
    );
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _loadMsPerPage() async {
    final Future<double?> Function()? load = widget.loadMsPerPage;
    if (load == null) return;
    try {
      final double? value = await load();
      if (mounted) setState(() => _msPerPage = value);
    } on Object catch (error, stack) {
      // 只影响「还需」这一项：不显示它。
      ErrorLogService.instance.log(
        'MangaNavigationPanel.msPerPage',
        error,
        stack,
      );
    }
  }

  Future<void> _loadMarks() async {
    final MangaNavigationChapters? chapters = widget.chapters;
    if (chapters == null) return;
    MangaChapterMarks marks = (
      states: const <String, MangaChapterStateRow>{},
      downloaded: const <String>{},
    );
    try {
      marks = await chapters.load();
    } on Object catch (error, stack) {
      // 读不到已读 / 已下载标记时章节照样能列、能跳。
      ErrorLogService.instance.log(
        'MangaNavigationPanel.chapterMarks',
        error,
        stack,
      );
    }
    if (mounted) setState(() => _marks = marks);
  }

  Widget _hero(BuildContext context, {required bool compact}) {
    final ReaderPositionSnapshot at = widget.position();
    final int? page = at.chapterCurrent;
    final int? pages = at.chapterTotal;
    final int? chapter = at.bookCurrent;
    final int? chapters = at.bookTotal;
    final double? msPerPage = _msPerPage;
    final ImageProvider? cover = widget.cover;
    return ReaderNavigationHero(
      title: widget.title,
      subtitle: chapter == null || chapters == null
          ? null
          : t.reader_nav_progress_chapter(current: chapter, total: chapters),
      cover: cover == null
          ? null
          : Image(
              image: cover,
              fit: BoxFit.cover,
              errorBuilder: (BuildContext context, _, __) => ColoredBox(
                color: Theme.of(context).colorScheme.secondaryContainer,
              ),
            ),
      fraction: page == null || pages == null ? null : page / pages,
      compact: compact,
      footer: <Widget>[
        if (page != null && pages != null) ...<Widget>[
          Text(
            t.reader_stats_position_progress_pages(current: page, total: pages),
          ),
          // 当前页还没翻走，剩余页数含它（与统计面板同一口径）。
          if (msPerPage != null)
            Text(
              t.manga_nav_time_to_finish(
                time: formatStatTime(((pages - page + 1) * msPerPage).round()),
              ),
              key: const ValueKey<String>('manga_nav_time_to_finish'),
            ),
        ],
      ],
    );
  }

  String _label(MangaNavigationTab tab) => switch (tab) {
    MangaNavigationTab.chapters => t.manga_series_chapters_action,
    MangaNavigationTab.pages => t.manga_nav_tab_pages,
    MangaNavigationTab.bookmarks => t.manga_reader_bookmarks,
  };

  Widget _pane(MangaNavigationTab tab) {
    switch (tab) {
      case MangaNavigationTab.chapters:
        final MangaNavigationChapters chapters = widget.chapters!;
        final MangaChapterMarks? marks = _marks;
        if (marks == null) {
          return const Center(child: FushiCircularProgressIndicator());
        }
        return MangaChapterPane(
          entry: chapters.entry,
          states: marks.states,
          currentChapterKey: chapters.currentChapterKey,
          downloadedChapterKeys: marks.downloaded,
          initialNewestFirst: chapters.initialNewestFirst,
          onNewestFirstChanged: chapters.onNewestFirstChanged,
          onChapterTap: (OnlineMangaChapter chapter) {
            final int index = chapters.entry.indexOfChapterKey(chapter.key);
            if (index >= 0) widget.onSelect(MangaChapterTarget(index));
          },
        );
      case MangaNavigationTab.pages:
        final MangaNavigationPages pages = widget.pages!;
        return ValueListenableBuilder<int>(
          valueListenable: widget.page,
          builder: (BuildContext context, int _, __) => MangaPageGridPane(
            pageCount: widget.position().chapterTotal ?? 0,
            currentPages: pages.currentPages(),
            thumbnail: pages.thumbnail,
            createPrefetcher: pages.createPrefetcher,
            onSelect: (int page) => widget.onSelect(MangaPageTarget(page)),
          ),
        );
      case MangaNavigationTab.bookmarks:
        return ValueListenableBuilder<int>(
          valueListenable: widget.page,
          builder: (BuildContext context, int _, __) => MangaBookmarkPane(
            actions: widget.bookmarks!,
            onSelect: (Bookmark bookmark) =>
                widget.onSelect(MangaBookmarkTarget(bookmark)),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final bool compact =
          constraints.maxHeight.isFinite &&
          constraints.maxHeight < kReaderNavCompactHeroBelow;
      return ReaderSideSheet(
        title: t.section_navigation,
        onClose: widget.onClose,
        scrollable: false,
        bottom: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                kReaderPanelInset,
                4,
                kReaderPanelInset,
                12,
              ),
              child: FushiAnimatedSize(
                duration: fushiMotionDuration(context, FushiMotion.medium),
                curve: FushiMotion.release,
                alignment: Alignment.topCenter,
                child: ValueListenableBuilder<int>(
                  valueListenable: widget.page,
                  builder: (BuildContext context, int _, __) =>
                      _hero(context, compact: compact),
                ),
              ),
            ),
            if (_tabs.length > 1)
              ReaderPanelControlledTabs(
                key: const ValueKey<String>('manga_nav_tabs'),
                controller: _controller!,
                padding: const EdgeInsets.fromLTRB(
                  kReaderPanelInset,
                  0,
                  kReaderPanelInset,
                  8,
                ),
                tabs: <({String label, Key? key})>[
                  for (final MangaNavigationTab tab in _tabs)
                    (
                      label: _label(tab),
                      key: ValueKey<String>('manga-nav-tab-${tab.name}'),
                    ),
                ],
              ),
          ],
        ),
        child: TabBarView(
          controller: _controller,
          children: <Widget>[
            for (final MangaNavigationTab tab in _tabs) _pane(tab),
          ],
        ),
      );
    },
  );
}
