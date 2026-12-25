/// Kavita EPUB 系列详情：章（文件）列表，每章可「阅读」（下载成缓存副本后入库阅读，
/// 缓存有上限、按最近使用淘汰）或「下载」（持久副本）。
///
/// 打开 = [KavitaBookService.openOrImport]（已在本地就不重复下载）+ 打开后
/// [KavitaBookService.trimCache]；下载 = 打开 + [KavitaBookService.pin]；移除下载 =
/// [KavitaBookService.removeDownload]（真删本地文件与书架条目）。下载是用户自有内容的
/// 离线副本，问 `userConfiguredServersAvailable`（不挂下载中心的 `downloads` 门；
/// 2026-10-27 用户拍板 iOS 也保留），阅读不受限。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_browse_page.dart'
    show KavitaSeriesCover;
import 'package:fushi/src/pages/implementations/kavita/kavita_discard_unsyncable_dialog.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show fushiPageBackgroundColor;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/kavita/kavita_manual_mark.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_failures/fushi_failures.dart'
    show NativeLibraryUnavailableError;
import 'package:fushi/src/utils/components/fushi_action_menu.dart'
    show FushiMenuAction, showFushiActionMenu;

class KavitaBookSeriesPage extends ConsumerStatefulWidget {
  const KavitaBookSeriesPage({
    required this.server,
    required this.series,
    required this.api,
    this.service,
    super.key,
  });

  /// 注入的书服务（测试用）；null = 用 appProvider 的数据库与临时目录自建。
  final KavitaBookService? service;

  final KavitaServerConfig server;
  final KavitaSeries series;
  final KavitaApi api;

  @override
  ConsumerState<KavitaBookSeriesPage> createState() =>
      _KavitaBookSeriesPageState();
}

/// 章节在服务器上的已读百分比（0-100）；没有页数信息时为 0。
int kavitaChapterReadPercent(KavitaChapter chapter) {
  if (chapter.pages <= 0) return 0;
  return ((chapter.pagesRead * 100) ~/ chapter.pages).clamp(0, 100);
}

/// 章节行的进度文案：读完 / 读了一部分 / 没读（空串）。
String kavitaChapterProgressLabel(KavitaChapter chapter) {
  if (chapter.isRead) return t.kavita_book_progress_finished;
  final int percent = kavitaChapterReadPercent(chapter);
  return percent > 0 ? t.kavita_book_progress_percent(percent: '$percent') : '';
}

class _KavitaBookSeriesPageState extends ConsumerState<KavitaBookSeriesPage>
    with WidgetsBindingObserver, StateResourceScope<KavitaBookSeriesPage> {
  List<KavitaChapter> _chapters = const <KavitaChapter>[];
  Map<int, ({String bookKey, KavitaBookBinding binding})> _bound =
      const <int, ({String bookKey, KavitaBookBinding binding})>{};
  bool _loading = true;
  Object? _error;

  /// 正在下载的章 → 进度百分比（null = 大小未知）。
  final Map<int, int?> _busy = <int, int?>{};
  final Map<int, KavitaCancelToken> _tokens = <int, KavitaCancelToken>{};

  KavitaBookService? _service;

  Future<KavitaBookService> _ensureService() async {
    final KavitaBookService? existing = _service ?? widget.service;
    if (existing != null) return _service = existing;
    final AppModel appModel = ref.read(appProvider);
    final KavitaBookService created = KavitaBookService(
      db: appModel.database,
      appModel: appModel,
      tempRoot: await AppPaths.sessionTempDirectory(),
      apiFor: (String serverConfigId) => KavitaApiRegistry.instance
          .apiForServerId(appModel.prefsRepo.kavitaServers, serverConfigId),
    );
    return _service = created;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    unawaited(_load());
  }

  /// 应用从后台回来：服务器上的进度可能被别处（网页端标已读 / 未读）改过，静默重取。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_load(silent: true));
  }

  @override
  void dispose() {
    _settleGeneration++;
    for (final KavitaCancelToken token in _tokens.values) {
      token.cancel();
    }
    super.dispose();
  }

  /// [silent] = 刷新已有列表（回前台 / 下拉 / 读完回来 / 标记后）：不闪加载态，失败
  /// 只记日志、保留旧数据。章节的已读进度（`pagesRead`）只来自这次拉取，所以任何
  /// 「服务器可能变了」的时机都要走它。
  /// 返回这次是否成功取到并应用了列表。
  Future<bool> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final KavitaSeriesDetail detail = await widget.api.getSeriesDetail(
        widget.series.id,
      );
      final KavitaBookService service = await _ensureService();
      final Map<int, ({String bookKey, KavitaBookBinding binding})> bound =
          await service.boundChapters(widget.server.id);
      if (!mounted) return false;
      setState(() {
        _chapters = detail.allChapters;
        _bound = bound;
        _loading = false;
      });
      return true;
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('KavitaBookSeries.load', error, stack);
      if (!mounted || silent) return false;
      setState(() {
        _error = error;
        _loading = false;
      });
      return false;
    }
  }

  int _settleGeneration = 0;

  /// 阅读器关闭后重取：阅读器 dispose 时把最后一页交给关书推送，推送的 future 由
  /// [KavitaOpenBooks] 交出——等它结束（推成 / 超时 / 离线都算结束）再重取，列表上
  /// 的进度才是服务器的最新值。回来时阅读器路由可能还在退场动画里没 dispose，
  /// [KavitaOpenBooks.settled] 会一直等到它真正关书并推完。新一轮 / 页面销毁让旧一轮
  /// 作废。
  Future<void> _reloadAfterReader(String bookKey) async {
    final int generation = ++_settleGeneration;
    await KavitaOpenBooks.settled(bookKey);
    if (!mounted || generation != _settleGeneration) return;
    await _load(silent: true);
  }

  Future<void> _refreshBound() async {
    final KavitaBookService service = await _ensureService();
    final Map<int, ({String bookKey, KavitaBookBinding binding})> bound =
        await service.boundChapters(widget.server.id);
    if (mounted) setState(() => _bound = bound);
  }

  /// 确保这一章在本地，返回 bookKey；失败 / 取消返回 null（已提示用户）。
  Future<String?> _ensureLocal(KavitaChapter chapter) async {
    final KavitaBookService service = await _ensureService();
    final KavitaCancelToken token = KavitaCancelToken();
    _tokens[chapter.id] = token;
    setState(() => _busy[chapter.id] = null);
    try {
      return await service.openOrImport(
        serverConfigId: widget.server.id,
        api: widget.api,
        series: widget.series,
        chapter: chapter,
        cancelToken: token,
        onProgress: (int received, int? total) {
          if (!mounted || total == null || total <= 0) return;
          setState(() => _busy[chapter.id] = (received * 100) ~/ total);
        },
      );
    } on KavitaDownloadCancelled {
      return null;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('KavitaBookSeries.download', error, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(
            content: Text(
              t.kavita_book_download_failed(
                reason: error is KavitaApiException
                    ? 'HTTP ${error.statusCode}'
                    : error.runtimeType.toString(),
              ),
            ),
          ),
        );
      }
      return null;
    } finally {
      _tokens.remove(chapter.id);
      if (mounted) setState(() => _busy.remove(chapter.id));
    }
  }

  Future<void> _read(KavitaChapter chapter) async {
    final String? bookKey = await _ensureLocal(chapter);
    if (bookKey == null || !mounted) return;
    unawaited(_refreshBound());
    unawaited(_trimCache(keep: bookKey));
    final AppModel appModel = ref.read(appProvider);
    final MediaItem? item = await ReaderFushiSource.instance
        .mediaItemForBookKey(bookKey);
    if (item == null || !mounted) return;
    await appModel.openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: appModel),
      item: item,
    );
    // 阅读器关闭时会把进度推给服务器；回来后重取，列表上的进度才是服务器的最新值。
    if (mounted) unawaited(_reloadAfterReader(bookKey));
  }

  /// 手动标已读 / 未读（长按 / 右键菜单）：先改服务器，再把本地副本的位置与同步基线
  /// 对齐（见 [KavitaBookService.alignLocalWithServerMark]），最后重取列表。
  Future<void> _setRead(KavitaChapter chapter, {required bool read}) async {
    Object? failure;
    try {
      // 服务器答复之前用户可能就离开了本页，那之后不能再碰 `ref`：先取好。
      final KavitaBookService service = await _ensureService();
      final KavitaMarkFailure? refused = await markKavitaChapters(
        api: widget.api,
        seriesId: widget.series.id,
        chapterIds: <int>[chapter.id],
        read: read,
        align: ({required bool confirmed}) async {
          if (!confirmed) return const <int, int>{};
          final int? page = await service.alignLocalWithServerMark(
            serverConfigId: widget.server.id,
            chapterId: chapter.id,
            read: read,
            totalPages: chapter.pages,
          );
          return <int, int>{chapter.id: ?page};
        },
      );
      if (refused != null) {
        Error.throwWithStackTrace(refused.error, refused.stack);
      }
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('KavitaBookSeries.mark', error, stack);
      failure = error;
    }
    if (!mounted) return;
    FushiToast.show(
      msg: failure != null
          ? t.kavita_book_mark_failed(
              reason: failure is KavitaApiException
                  ? 'HTTP ${failure.statusCode}'
                  : failure.runtimeType.toString(),
            )
          : read
          ? t.kavita_book_marked_read
          : t.kavita_book_marked_unread,
      severity: failure != null ? ToastSeverity.error : ToastSeverity.success,
    );
    await _load(silent: true);
  }

  /// 章节菜单（长按 / 右键）：标已读 / 未读。右键在指针处弹统一右键菜单，长按走
  /// 面板（[showFushiActionMenu]）。
  Future<void> _showChapterMenu(KavitaChapter chapter) async {
    final bool read = chapter.isRead;
    final bool? markRead = await showFushiActionMenu<bool>(
      context: context,
      title: chapter.displayName,
      actions: <FushiMenuAction<bool>>[
        if (!read)
          FushiMenuAction<bool>(
            key: const ValueKey<String>('kavita-chapter-mark-read'),
            value: true,
            icon: FushiIcons.check,
            label: t.kavita_book_mark_read,
          ),
        if (read || chapter.pagesRead > 0)
          FushiMenuAction<bool>(
            key: const ValueKey<String>('kavita-chapter-mark-unread'),
            value: false,
            icon: FushiIcons.visibilityOff,
            label: t.kavita_book_mark_unread,
          ),
      ],
    );
    if (markRead == null || !mounted) return;
    await _setRead(chapter, read: markRead);
  }

  Future<void> _download(KavitaChapter chapter) async {
    final String? bookKey = await _ensureLocal(chapter);
    if (bookKey == null) return;
    final KavitaBookService service = await _ensureService();
    await service.pin(bookKey);
    if (mounted) await _refreshBound();
  }

  /// 「阅读」刚产生 / 用到一份缓存副本：把缓存收回上限（不挡开书，失败只记日志）。
  Future<void> _trimCache({required String keep}) async {
    try {
      final KavitaBookService service = await _ensureService();
      await service.trimCache(keep: keep);
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('KavitaBookSeries.trimCache', error, stack);
    }
    if (mounted) await _refreshBound();
  }

  Future<void> _removeDownload(String bookKey) async {
    final KavitaBookService service = await _ensureService();
    final bool hasUserData = await service.hasLocalUserData(bookKey);
    if (!mounted) return;
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        key: const ValueKey<String>('kavita-remove-download-confirm'),
        title: Text(t.kavita_book_remove_download),
        content: Text(
          hasUserData
              ? t.kavita_book_remove_download_confirm_user_data
              : t.kavita_book_remove_download_confirm,
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t.kavita_book_cancel),
          ),
          FushiTextButton(
            key: const ValueKey<String>('kavita-remove-download-ok'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(t.kavita_book_remove_download),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    KavitaLocalRemoval outcome = await service.removeDownload(bookKey);
    if (!mounted) return;
    if (outcome == KavitaLocalRemoval.keptUnsyncable &&
        await confirmDiscardUnsyncableKavitaBooks(context, count: 1)) {
      outcome = await service.removeDownload(bookKey, discardUnsyncable: true);
    }
    if (!mounted) return;
    final String? message = switch (outcome) {
      // 刚问过、用户选了保留：下载原样留着，不用再说一遍。
      KavitaLocalRemoval.removed || KavitaLocalRemoval.keptUnsyncable => null,
      KavitaLocalRemoval.keptUnsynced => t.kavita_book_remove_download_kept,
      KavitaLocalRemoval.failed => t.kavita_book_remove_download_failed,
    };
    if (message != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(message)));
    }
    await _refreshBound();
  }

  /// 海报面板的封面（取色 / 海报 / 背景带共用同一个 provider）；只在重设计外壳
  /// 下按需拉取，与系列封面格同一份进程内缓存（[KavitaSeriesCover.loadBytes]）。
  ImageProvider? _cover;
  bool _coverRequested = false;

  void _ensureCover() {
    if (_coverRequested) return;
    _coverRequested = true;
    unawaited(
      KavitaSeriesCover.loadBytes(
        api: widget.api,
        server: widget.server,
        series: widget.series,
      ).then(
        (Uint8List bytes) {
          if (!mounted || bytes.isEmpty) return;
          setState(() => _cover = MemoryImage(bytes));
        },
        // 封面拉不到：海报位画占位、按系列名折色相，页面照常可用。
        onError: (Object _) {},
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (shellRedesignActive(context)) {
      // 重设计外壳：海报面板版式（与漫画 / 视频作品详情同一套，见
      // media_poster_detail.dart）。返回键是 [MediaPosterDetailChrome] 的裸图标
      // 页头；加载 / 失败态也在同一外壳里。墨水屏走下面的原版式。
      _ensureCover();
      return Scaffold(
        backgroundColor: fushiPageBackgroundColor(context),
        body: MediaPosterDetailTheme(
          image: _cover,
          fallbackKey: widget.series.displayName,
          child: MediaPosterDetailChrome(
            title: widget.series.displayName,
            child: _body(),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: FushiAppBar(title: Text(widget.series.displayName)),
      body: _body(),
    );
  }

  /// 海报面板 hero（重设计外壳）：海报 = 系列封面（背景带拿它重模糊垫底），标题
  /// 上方是所在书库；主按钮从第一章没读完的章接着读（与章节行「打开」同一条
  /// [_read]），都读完时从第一章读。
  Widget _posterHero() {
    final KavitaSeries series = widget.series;
    final KavitaChapter next = _chapters.firstWhere(
      (KavitaChapter chapter) => !chapter.isRead,
      orElse: () => _chapters.first,
    );
    final bool started = _chapters.any(
      (KavitaChapter chapter) => chapter.pagesRead > 0,
    );
    final ImageProvider? cover = _cover;
    final String? original = series.originalName?.trim();
    return MediaPosterDetailHero(
      title: series.displayName,
      kicker: series.libraryName,
      originalTitle: original == null || original == series.displayName
          ? null
          : original,
      poster: SizedBox.expand(
        child: cover == null
            ? KavitaSeriesCover(
                api: widget.api,
                server: widget.server,
                series: series,
              )
            : Image(image: cover, fit: BoxFit.cover, gaplessPlayback: true),
      ),
      posterImage: cover,
      backdropFallback: cover,
      primaryAction: MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('kavita-series-read'),
        icon: FushiIcons.readingMode,
        label: MediaDetailResumeFab.labelFor(
          watching: false,
          started: started,
          itemLabel: next.displayName,
        ),
        onPressed: _busy.containsKey(next.id)
            ? null
            : () => unawaited(_read(next)),
      ),
    );
  }

  Widget _body() {
    if (_loading) return Center(child: adaptiveIndicator(context: context));
    if (_error != null) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.error,
        message: t.kavita_connect_failed(reason: ''),
        action: FushiFilledButton.icon(
          onPressed: () => unawaited(_load()),
          icon: const FushiIcon(FushiIcons.refresh),
          label: Text(t.retry),
        ),
      );
    }
    if (_chapters.isEmpty) {
      return FushiPlaceholderMessage(
        icon: FushiIcons.books,
        message: t.kavita_book_no_chapters,
      );
    }
    final bool canDownload = userConfiguredServersAvailable;
    if (shellRedesignActive(context)) {
      final double page = FushiDesignTokens.of(context).spacing.page;
      return FushiRefreshIndicator(
        onRefresh: () => _load(silent: true),
        child: FushiEntranceScope(
          child: MediaPosterDetailLayout(
            bottomPadding: page,
            header: _posterHero(),
            slivers: <Widget>[
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: page),
                sliver: SliverList.builder(
                  itemCount: _chapters.length,
                  itemBuilder: fushiStaggeredItemBuilder((
                    BuildContext context,
                    int index,
                  ) {
                    final KavitaChapter chapter = _chapters[index];
                    return _chapterTile(chapter, canDownload: canDownload);
                  }),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return FushiRefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: FushiEntranceScope(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: _chapters.length,
          itemBuilder: fushiStaggeredItemBuilder((
            BuildContext context,
            int index,
          ) {
            final KavitaChapter chapter = _chapters[index];
            return _chapterTile(chapter, canDownload: canDownload);
          }),
        ),
      ),
    );
  }

  Widget _chapterTile(KavitaChapter chapter, {required bool canDownload}) {
    final ({String bookKey, KavitaBookBinding binding})? local =
        _bound[chapter.id];
    final bool busy = _busy.containsKey(chapter.id);
    final int? percent = _busy[chapter.id];
    final bool pinned = local != null && !local.binding.cachedOnly;
    final String status = busy
        ? (percent == null
              ? t.kavita_book_downloading(percent: '…')
              : t.kavita_book_downloading(percent: '$percent'))
        : pinned
        ? t.kavita_book_downloaded
        : local != null
        ? t.kavita_book_cached
        : '';
    final String progress = kavitaChapterProgressLabel(chapter);
    final String subtitle = <String>[
      if (progress.isNotEmpty) progress,
      if (status.isNotEmpty) status,
    ].join(' · ');
    final Widget item = FushiListItem(
      key: ValueKey<String>('kavita_chapter_${chapter.id}'),
      title: Text(chapter.displayName),
      titleMaxLines: 2,
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      onTap: busy ? null : () => unawaited(_read(chapter)),
      trailing: busy
          ? FushiTextButton(
              onPressed: () => _tokens[chapter.id]?.cancel(),
              child: Text(t.kavita_book_cancel),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (canDownload && pinned)
                  FushiIconButtonControl(
                    tooltip: t.kavita_book_remove_download,
                    icon: const FushiIcon(FushiIcons.downloadDone),
                    onPressed: () => unawaited(_removeDownload(local.bookKey)),
                  )
                else if (canDownload)
                  FushiIconButtonControl(
                    tooltip: t.kavita_book_download,
                    icon: const FushiIcon(FushiIcons.download),
                    onPressed: () => unawaited(_download(chapter)),
                  ),
                FushiIconButtonControl(
                  tooltip: t.kavita_book_open,
                  icon: const FushiIcon(FushiIcons.books),
                  onPressed: () => unawaited(_read(chapter)),
                ),
              ],
            ),
    );
    // 右键走绑定表（ContextMenuTrigger），长按给触屏；下载中不弹（避免与取消抢）。
    if (busy) return item;
    return ContextMenuTrigger(
      onInvoke: (Offset _) => unawaited(_showChapterMenu(chapter)),
      child: GestureDetector(
        onLongPress: () => unawaited(_showChapterMenu(chapter)),
        child: item,
      ),
    );
  }
}
