import 'dart:async';
import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart' show FavoriteSentence;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show readingRestartsOnOpen, shelfReadFraction;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/async_file_existence_cache.dart'
    show PendingCoverImage;
import 'package:fushi/src/media/detail/book_detail_actions.dart';
import 'package:fushi/src/media/detail/book_detail_data.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/book_detail_sections.dart';
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/detail/item_scrape_detail_view.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatChars;
import 'package:fushi/src/stats/study_goals.dart' show formatStudyGoalDuration;
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 书 / 漫画 / 字幕书详情页此刻的书架侧状态（标题 / 作者 / 封面 / 进度）。
///
/// 详情页不自己解析书架身份：调用方（书架页）给一个现取函数，详情页在首帧、刮削
/// 写回后、从阅读器返回后各取一次——改名 / 换封面 / 读了几页都即时反映，不存镜像。
@immutable
class BookDetailSnapshot {
  const BookDetailSnapshot({
    required this.title,
    this.author,
    this.cover,
    this.progress = 0,
    this.completed = false,
  });

  /// 从书架条目的 [position] / [duration] 取：标过读完（[markedRead]）但保存位置在中间
  /// 的书正在重读，按在读显示、主按钮接着读。
  factory BookDetailSnapshot.fromShelf({
    required String title,
    required bool markedRead,
    required int position,
    required int duration,
    String? author,
    ImageProvider? cover,
  }) {
    final bool completed = readingRestartsOnOpen(
      completed: markedRead,
      position: position,
      duration: duration,
    );
    return BookDetailSnapshot(
      title: title,
      author: author,
      cover: cover,
      progress: shelfReadFraction(
        completed: completed,
        position: position,
        duration: duration,
      ),
      completed: completed,
    );
  }

  /// 显示名（已应用改名覆盖）。
  final String title;
  final String? author;

  /// 封面；null = 没有封面（用书名和作者排一张书皮）。
  final ImageProvider? cover;

  /// 阅读进度 0..1（与书卡副行同一个口径）。
  final double progress;

  /// 读完了，且没有正在重读（[readingRestartsOnOpen]）：主按钮写「重读」、从头开。
  final bool completed;

  /// 打开过（有进度且未读完）：主按钮写「继续阅读」。
  bool get started => progress > 0 && !completed;
}

/// 详情页上「书架菜单里也有」的那些动作：判据与实现都由书架页给，和长按菜单是同一份。
/// 字段全部 `required`：书架侧某一项不可用必须显式写 null，漏接编译不过。
@immutable
class BookDetailShelfActions {
  const BookDetailShelfActions({
    required this.importAudio,
    required this.hasAudio,
    required this.makeAudio,
    required this.track,
    required this.manage,
  });

  /// 导入 / 更换有声书。
  final VoidCallback? importAudio;
  final bool hasAudio;
  final VoidCallback? makeAudio;
  final VoidCallback? track;

  /// 「管理本书」：弹出这本书在书架上的完整菜单。
  final Future<void> Function()? manage;
}

/// 小说 / 字幕书 / PDF 的详情页：封面、主按钮、进度与动作在左，书名、简介、同系列、
/// 目录、收藏句在中，阅读记录、资料、同一作品在右（版式见 [BookDetailLayout]，窄窗
/// 自己收成两栏 / 单列）。漫画的详情页是 `MangaSeriesPage`，两页共用版式、区块与动作表
/// （[buildBookDetailActions]）。
///
/// 数据：书架侧状态经 [snapshot] 现取；刮削资料经 [loadDetail]、阅读记录 / 目录 / 收藏句
/// / 同系列经 [loadExtras] 读，[changes] 每发一次重读。没有任何刮削数据时照常显示封面 /
/// 书名 / 进度，并给「刮削资料」行动点。
///
/// 动作全部回调给书架页：主按钮 [onOpen] 与点书卡完全同一条路径，[onScrape] 是书卡菜单
/// 「在线刮削封面」的同一个流程；[onBanner] 打开「横幅…」面板。
class BookDetailPage extends StatefulWidget {
  const BookDetailPage({
    required this.snapshot,
    required this.loadDetail,
    required this.onOpen,
    this.shelfActions,
    this.loadExtras,
    this.exists,
    this.onScrape,
    this.onBanner,
    this.onOpenSection,
    this.onOpenFavorite,
    this.onOpenVolume,
    this.volumeCover,
    this.links,
    this.onRescanSource,
    this.onShowSource,
    this.changes = const <Stream<void>>[],
    this.shelfChanges,
    this.launchLink,
    super.key,
  });

  final BookDetailSnapshot Function() snapshot;
  final Future<ItemScrapeDetail> Function() loadDetail;
  final Future<void> Function() onOpen;

  /// 有声书 / 追踪 / 管理；每次构建现取（导入有声书后换成「更换」，见 [shelfChanges]）。
  final BookDetailShelfActions Function()? shelfActions;
  final Future<BookDetailExtras> Function()? loadExtras;

  /// 这本书还在不在库里；false = 从「管理本书」删掉了，页面自己退出。
  final Future<bool> Function()? exists;

  /// null = 刮削不可用（「在线服务」模块关着），不出刮削按钮。
  final Future<void> Function()? onScrape;

  /// 「横幅…」面板；null = 不出这一项（认不出条目身份）。
  final Future<void> Function()? onBanner;

  /// 从某一章（PDF 是页）打开；目录与「重读」用。
  final Future<void> Function(int sectionIndex)? onOpenSection;
  final ValueChanged<FavoriteSentence>? onOpenFavorite;
  final ValueChanged<BookSeriesVolume>? onOpenVolume;
  final File? Function(BookSeriesVolume volume)? volumeCover;

  /// 「同一作品」区块（书不在库里 / 没有稳定身份时为 null）。
  final Widget? links;

  /// 重新扫描这本书所在的来源 / 打开来源管理；只在这本书有来源时
  /// （[BookDetailExtras.librarySource]）才出这两项。
  final Future<void> Function(SourceLibraryRow source)? onRescanSource;
  final Future<void> Function(SourceLibraryRow source)? onShowSource;

  /// 任何一条流发事件就重读。
  final List<Stream<void>> changes;

  /// 书架侧状态换了新值（书单 / 字幕书单 / 读完集重载完）：重取 [snapshot] 与
  /// [shelfActions]。[changes] 是写库那一刻发的，早于书架重载，只用来重读库。
  final Listenable? shelfChanges;

  /// 「查看条目」打开外链（测试接缝；null = 系统浏览器）。
  final Future<void> Function(Uri uri)? launchLink;

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

class _BookDetailPageState extends State<BookDetailPage>
    with StateResourceScope<BookDetailPage> {
  ItemScrapeDetail _detail = ItemScrapeDetail.empty;
  BookDetailExtras _extras = BookDetailExtras.empty;
  bool _opening = false;
  bool _scraping = false;
  bool _bannerOpen = false;

  /// 读资料的那一轮还在跑 / 跑的时候又来了变化：合并成再跑一轮，不并发读。
  bool _reloading = false;
  bool _reloadAgain = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
    listenTo(sourceScanActivity, () {
      if (mounted && _extras.librarySource != null) setState(() {});
    });
    for (final Stream<void> change in widget.changes) {
      ownSubscription(change.listen((_) => unawaited(_reload())));
    }
    if (widget.shelfChanges case final Listenable shelf) {
      listenTo(shelf, () => setState(() {}));
    }
  }

  Future<void> _reload() async {
    if (_reloading) {
      _reloadAgain = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadAgain = false;
        if (!await _stillExists()) return;
        await Future.wait(<Future<void>>[_reloadDetail(), _reloadExtras()]);
      } while (_reloadAgain && mounted);
    } finally {
      _reloading = false;
    }
  }

  Future<bool> _stillExists() async {
    final Future<bool> Function()? exists = widget.exists;
    if (exists == null || await exists()) return mounted;
    // 弹层还压在上面时不动栈：它收起后（[_manage] 返回）再判一次。
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop();
    }
    return false;
  }

  Future<void> _reloadDetail() async {
    try {
      final ItemScrapeDetail detail = await widget.loadDetail();
      if (!mounted) return;
      setState(() => _detail = detail);
    } catch (e, st) {
      // 资料读不到时页面照样可用（封面 / 书名 / 进度来自书架侧），只记诊断。
      ErrorLogService.instance.log('book_detail', 'load failed: $e', st);
    }
  }

  Future<void> _reloadExtras() async {
    final Future<BookDetailExtras> Function()? load = widget.loadExtras;
    if (load == null) return;
    try {
      final BookDetailExtras extras = await load();
      if (!mounted) return;
      setState(() => _extras = extras);
    } catch (e, st) {
      ErrorLogService.instance.log('book_detail', 'extras failed: $e', st);
    }
  }

  Future<void> _run(Future<void> Function() open) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      await open();
    } finally {
      // 从阅读器回来：进度 / 读完状态经 [BookDetailPage.snapshot] 重取。
      if (mounted) setState(() => _opening = false);
    }
    if (mounted) await _reload();
  }

  /// 主按钮：读完的书写「重读」，从头开；其余从保存位置接着读。
  Future<void> _open() {
    final Future<void> Function(int)? section = widget.onOpenSection;
    return _run(
      widget.snapshot().completed && section != null
          ? () => section(0)
          : widget.onOpen,
    );
  }

  Future<void> _scrape() async {
    final Future<void> Function()? onScrape = widget.onScrape;
    if (onScrape == null || _scraping) return;
    setState(() => _scraping = true);
    try {
      await onScrape();
    } finally {
      if (mounted) setState(() => _scraping = false);
    }
    await _reload();
  }

  Future<void> _banner() async {
    final Future<void> Function()? onBanner = widget.onBanner;
    if (onBanner == null || _bannerOpen) return;
    setState(() => _bannerOpen = true);
    try {
      await onBanner();
    } finally {
      if (mounted) setState(() => _bannerOpen = false);
    }
    await _reload();
  }

  /// 弹菜单 / 对话框或扫描来源之后重读：条目可能改了名、换了位置、被移除。
  Future<void> _manage(Future<void> Function() manage) async {
    await manage();
    if (mounted) await _reload();
  }

  List<MediaDetailMenuItem> _actions(ItemScrapeDetailView view) {
    final BookDetailShelfActions? shelf = widget.shelfActions?.call();
    BookDetailActionHandler? handler(VoidCallback? run) =>
        run == null ? null : BookDetailActionHandler(run);
    final Future<void> Function()? manage = shelf?.manage;
    final Uri? source = view.detailUri;
    final SourceLibraryRow? library = _extras.librarySource?.source;
    final Future<void> Function(SourceLibraryRow)? rescan =
        widget.onRescanSource;
    final Future<void> Function(SourceLibraryRow)? showSource =
        widget.onShowSource;
    return buildBookDetailActions(
      kind: BookDetailKind.book,
      hasAudio: shelf?.hasAudio ?? false,
      scraped: view.scraped,
      sourceLabel: view.sourceLabel,
      importAudio: handler(shelf?.importAudio),
      makeAudio: handler(shelf?.makeAudio),
      // 识别文字只对图片页有意义，流式书没有。
      recognizeText: null,
      ocrSettings: null,
      scrape: widget.onScrape == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_scrape()),
              enabled: !_scraping,
            ),
      banner: widget.onBanner == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_banner()),
              enabled: !_bannerOpen,
            ),
      track: handler(shelf?.track),
      openSource: source == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(
                openItemScrapeLink(source, launch: widget.launchLink),
              ),
            ),
      rescanLibrarySource: library == null || rescan == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_manage(() => rescan(library))),
              busy: sourceScanActivity.isScanning(library.id),
            ),
      showLibrarySource: library == null || showSource == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_manage(() => showSource(library))),
            ),
      manage: manage == null
          ? null
          : BookDetailActionHandler(() => unawaited(_manage(manage))),
    );
  }

  BookDetailProgress _progress(BuildContext context, BookDetailSnapshot snap) {
    final Duration? remaining = _extras.remaining;
    final String? time = remaining == null
        ? null
        : formatStudyGoalDuration(remaining.inMilliseconds, roundUp: true);
    if (snap.completed) {
      final DateTime? at = _extras.completedAt;
      return BookDetailProgress(
        value: 1,
        label: t.media_detail_status_completed,
        trailing: at == null
            ? null
            : MaterialLocalizations.of(context).formatShortMonthDay(at),
      );
    }
    if (!snap.started) {
      return BookDetailProgress(
        value: 0,
        label: t.book_detail_not_started,
        trailing: time == null ? null : t.book_detail_time_needed(time: time),
      );
    }
    final int? page = _extras.currentPage;
    final String? chapter = _extras.currentSectionTitle;
    final int percent = (snap.progress * 100).floor().clamp(1, 99);
    return BookDetailProgress(
      value: snap.progress,
      label: page != null
          ? t.book_detail_progress_page(page: page, total: _extras.pageCount)
          : <String>[
              if (chapter == null)
                t.book_read_progress(percent: percent)
              else ...<String>['$percent%', chapter],
            ].join(' · '),
      trailing: time == null ? null : t.book_detail_time_left(time: time),
    );
  }

  Widget _layout(BuildContext context, BookDetailSnapshot snap) {
    final ImageProvider? cover = snap.cover is PendingCoverImage
        ? null
        : snap.cover;
    final ItemScrapeDetailView view = ItemScrapeDetailView(
      _detail,
      title: snap.title,
      author: snap.author,
    );
    final BookDetailExtras extras = _extras;
    final BookReadingStats? stats = extras.stats;
    final ({String title, num? volume, List<String> editions}) name =
        splitBookDetailTitle(snap.title);
    final num? volume = name.volume;
    final String primaryLabel = snap.completed
        ? t.book_detail_read_again
        : MediaDetailResumeFab.labelFor(watching: false, started: snap.started);
    final VoidCallback? open = _opening ? null : () => unawaited(_open());
    final Widget typeset = BookDetailTypesetCover(
      title: snap.title,
      author: view.author,
    );
    final Future<void> Function(int)? openSection = widget.onOpenSection;
    final ValueChanged<BookSeriesVolume>? openVolume = widget.onOpenVolume;
    final ValueChanged<FavoriteSentence>? openFavorite = widget.onOpenFavorite;
    final Widget? facts = view.factsSection(
      extra: <(String, String)>[
        if (extras.pageCount > 0)
          (t.book_detail_length, t.book_detail_page_count(n: extras.pageCount))
        else if (extras.totalCharacters > 0)
          (t.book_detail_length, formatStatChars(extras.totalCharacters)),
        ?extras.librarySource?.fact,
      ],
    );
    return BookDetailLayout(
      title: name.title,
      titleKey: const ValueKey<String>('book-detail-title'),
      originalTitle: view.originalTitle,
      subtitle: <String>[
        if (volume != null) t.book_detail_volume_number(n: volume),
        ?view.author,
      ].join(' · '),
      meta: <BookDetailMeta>[
        for (final String edition in name.editions) BookDetailMeta(edition),
        ...view.metaFacts(),
      ],
      backdrop: view.backdrop,
      coverImage: cover,
      cover: cover == null
          ? typeset
          : Image(
              image: cover,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => typeset,
            ),
      primaryAction: MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('book-detail-open'),
        icon: snap.completed ? FushiIcons.replay : FushiIcons.play,
        label: primaryLabel,
        busy: _opening,
        onPressed: open,
      ),
      progress: _progress(context, snap),
      actions: _actions(view),
      synopsis: view.summary,
      synopsisKey: const ValueKey<String>('book-detail-summary'),
      notices: <Widget>[
        if (!view.scraped && widget.onScrape != null)
          BookDetailUnscrapedNotice(
            onScrape: _scraping ? null : () => unawaited(_scrape()),
          ),
      ],
      stats: stats == null ? null : BookDetailReadingCard(stats: stats),
      sections: <Widget>[
        if (extras.series.isNotEmpty && openVolume != null)
          BookDetailSeriesSection(
            volumes: extras.series,
            coverOf: widget.volumeCover ?? (_) => null,
            onOpen: openVolume,
          ),
        if (extras.toc.isNotEmpty && openSection != null)
          BookDetailTocSection(
            entries: extras.toc,
            onOpen: (BookTocEntry e) =>
                unawaited(_run(() => openSection(e.sectionIndex))),
          ),
        if (extras.favorites.isNotEmpty && openFavorite != null)
          BookDetailFavoritesSection(
            favorites: extras.favorites,
            onOpen: openFavorite,
          ),
      ],
      aside: <Widget>[?facts, ?widget.links],
      fab: MediaDetailResumeFab(
        buttonKey: const ValueKey<String>('book-detail-resume-fab'),
        watching: false,
        started: snap.started,
        labelOverride: snap.completed ? primaryLabel : null,
        onPressed: open,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final BookDetailSnapshot snap = widget.snapshot();
    // 版式建在换过色的主题之下（[MediaPosterDetailTheme]），所以经 Builder 取 context。
    final Widget body = FushiEntranceScope(
      child: Builder(builder: (BuildContext context) => _layout(context, snap)),
    );
    if (shellRedesignActive(context)) {
      return Scaffold(
        backgroundColor: fushiPageBackgroundColor(context),
        body: MediaPosterDetailTheme(
          image: snap.cover,
          fallbackKey: snap.title,
          child: MediaPosterDetailChrome(title: snap.title, child: body),
        ),
      );
    }
    // 墨水屏：同一套版式，纸面原色 + M3E 顶栏，不按封面换色。
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: FushiAppBar(),
      body: body,
    );
  }
}
