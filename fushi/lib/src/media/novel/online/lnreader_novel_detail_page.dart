import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_online_epub.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show Bookmark, ReaderPosition, ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart' show BookFormat, EpubBookRow;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/media/novel/online/lnreader_book_download.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare_action.dart';
import 'package:fushi/src/media/novel/online/lnreader_web_login.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/online/online_shelf_removal.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart'
    show buildCollectionReaderMediaItem;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi/src/media/media_source.dart';

/// 小说源的作品页：详情 + 章节目录。默认**在线阅读**，另有「加入书架」「下载」。
///
/// 版式是三域共用的 [BookDetailLayout] + `work_detail_sections.dart`：左栏封面与动作、
/// 中栏简介与章节列表、右栏资料与下载范围。
/// - 点某一章 / 「在线阅读」= 在线读这一章（[LnReaderOnlineLibrary]：作品第一次在线
///   打开时建成全章占位书进书架，阅读器读到哪章取哪章）；
/// - 「加入书架」= 只建那本在线书、不开阅读器（2026-09-27 起与「下载」分开：此前
///   「加入书架」实际是整本下载，与漫画「加入书架」语义不一致）；在书架里时同一
///   位置是「移出书架」，与书架长按删除同一条路径；
/// - 「下载」/ 行尾下载按钮 = 把选定范围整本下载成 EPUB。
/// 两条路都落到普通书，阅读器 / 查词 / 制卡 / 统计 / 同步全部复用。
class LnReaderNovelDetailPage extends ConsumerStatefulWidget {
  const LnReaderNovelDetailPage({
    required this.manager,
    required this.plugin,
    required this.item,
    required this.imageHeaders,
    super.key,
    this.openExternal,
  });

  final LnReaderManager manager;
  final LnReaderInstalledPlugin plugin;
  final LnReaderNovelItem item;
  final Map<String, String> imageHeaders;

  /// 测试注入：默认用系统浏览器打开（[launchUrl]）。
  final Future<void> Function(Uri url)? openExternal;

  @override
  ConsumerState<LnReaderNovelDetailPage> createState() =>
      _LnReaderNovelDetailPageState();
}

class _LnReaderNovelDetailPageState
    extends ConsumerState<LnReaderNovelDetailPage> {
  LnReaderNovel? _novel;
  bool _loading = true;
  Object? _error;

  /// [_novel] 是从书架书的描述符拼出来的旧目录（[_showShelfCatalog]），源站的
  /// 详情还没取回。只有章节列表可信：能读（序号就是那本书现在的 spine），不能
  /// 下载（作者 / 简介 / 封面都还没有，打出来的 EPUB 元数据是残的）。
  ///
  /// 不变式：为 true 时 [_shelfBook] 一定非空——旧目录只属于那本书，书移出书架
  /// 就一并撤掉。
  bool _catalogFromShelf = false;

  /// 章节列表进场动画的重播键：目录换了才换。旧目录 → 新目录而章节没变时保持
  /// 不变，已经在屏上的列表不重播一次进场。
  Object _chapterListKey = Object();

  /// 正在准备在线书（首次建占位书 / 同步章节列表）或移出书架，期间禁止重复点。
  bool _opening = false;

  /// 当前这次 [_opening] 是「加入 / 移出书架」发起的（转圈落在次按钮上，而不是
  /// 主按钮「在线阅读」）。
  bool _shelfActionRunning = false;

  /// 这部作品在书架上的在线书（null = 不在书架）。
  EpubBookRow? _shelfBook;

  /// 书架书的阅读位置（null = 从没打开过）：决定「继续阅读 · 某章」还是「开始阅读」。
  ReaderPosition? _position;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      // 重载（含 Cloudflare 验证通过后）重新取背景：图片请求头带着站点 cookie。
      _backdropUrl = null;
      _backdrop = null;
    });
    try {
      // 已上架的书先出旧目录：取详情要过插件（多页目录还是逐页串行取），这段
      // 时间不该对着骨架干等。已经有内容在屏上（刷新）就不用再垫。
      if (_novel == null) await _showShelfCatalog();
      await widget.manager.load(widget.plugin);
      final LnReaderNovel novel = await widget.manager.runtime.novel(
        widget.plugin.id,
        widget.item.path,
      );
      final EpubBookRow? shelfBook = await _onlineLibrary().findBook(
        widget.plugin.id,
        widget.item.path,
      );
      final ReaderPosition? position = await _readPosition(shelfBook);
      if (!mounted) return;
      setState(() {
        if (!_sameChapterPaths(_novel?.chapters, novel.chapters)) {
          _chapterListKey = Object();
        }
        _novel = novel;
        _catalogFromShelf = false;
        _shelfBook = shelfBook;
        _position = position;
        _loading = false;
      });
      if (shelfBook != null) await _refreshShelfDetails(novel);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'LnReaderNovelDetailPage.load',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  /// 源站详情回来后把头部信息记进书架书的描述符，下次进页的旧目录阶段就能
  /// 画出完整头部。只是缓存：写失败记日志，不影响已经在屏上的源站详情。
  Future<void> _refreshShelfDetails(LnReaderNovel novel) async {
    try {
      await _onlineLibrary().refreshDetails(widget.plugin.id, novel);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'LnReaderNovelDetailPage.refreshShelfDetails',
        error,
        stack,
      );
    }
  }

  /// 这部作品已在书架上时，用书里存着的章节列表（上次同步到的目录）与头部信息
  /// （简介 / 作者 / 状态 / 类型标签）先渲染，源站详情回来时头部高度不变、章节
  /// 列表不下移。不在书架 / 描述符读不出章节就什么都不做，照旧等源站。
  Future<void> _showShelfCatalog() async {
    final EpubBookRow? shelfBook = await _onlineLibrary().findBook(
      widget.plugin.id,
      widget.item.path,
    );
    final LnReaderOnlineBookDescriptor? descriptor =
        LnReaderOnlineBookDescriptor.tryParse(shelfBook?.sourceMetadata);
    final List<LnReaderChapter> chapters =
        descriptor?.chapters ?? const <LnReaderChapter>[];
    if (shelfBook == null || descriptor == null || chapters.isEmpty) return;
    final ReaderPosition? position = await _readPosition(shelfBook);
    if (!mounted || _novel != null) return;
    setState(() {
      _novel = LnReaderNovel(
        // 书名可能带同名并存的后缀；列表给的名字才是作品名。
        name: widget.item.name.isNotEmpty ? widget.item.name : shelfBook.title,
        path: widget.item.path,
        cover: widget.item.cover,
        summary: descriptor.details.summary,
        author: descriptor.details.author,
        status: descriptor.details.status,
        genres: descriptor.details.genres,
        chapters: chapters,
        totalPages: 1,
      );
      _catalogFromShelf = true;
      _chapterListKey = Object();
      _shelfBook = shelfBook;
      _position = position;
    });
  }

  static bool _sameChapterPaths(
    List<LnReaderChapter>? a,
    List<LnReaderChapter> b,
  ) =>
      a != null &&
      listEquals(
        <String>[for (final LnReaderChapter chapter in a) chapter.path],
        <String>[for (final LnReaderChapter chapter in b) chapter.path],
      );

  /// 菜单「登录」：登完立刻从源重取，用户不用自己想到去点刷新。
  Future<void> _login() async {
    final bool saved = await loginToLnReaderSource(
      context,
      manager: widget.manager,
      plugin: widget.plugin,
    );
    if (saved && mounted) await _load();
  }

  Future<void> _openWebsite() async {
    try {
      final String url = await widget.manager.runtime.resolveUrl(
        widget.plugin.id,
        widget.item.path,
        isNovel: true,
      );
      final Uri? uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) {
        FushiToast.show(
          msg: t.mihon_source_website_unavailable,
          severity: ToastSeverity.warning,
        );
        return;
      }
      await (widget.openExternal ?? _launchExternal)(uri);
    } on Object catch (error) {
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(
            error,
            logTag: 'LnReaderNovelDetailPage.openExternal',
          ),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  static Future<void> _launchExternal(Uri url) async {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  Future<ReaderPosition?> _readPosition(EpubBookRow? shelfBook) async {
    if (shelfBook == null || shelfBook.uid.isEmpty) return null;
    return ReaderProgressStore(
      ref.read(appProvider).database,
    ).findByBookUid(shelfBook.uid);
  }

  /// 读完回到作品页时刷新位置（「接着读」跟着落到新的章）与「读完」标记。
  Future<void> _refreshPosition() async {
    final EpubBookRow? shelfBook = await _onlineLibrary().findBook(
      widget.plugin.id,
      widget.item.path,
    );
    final ReaderPosition? position = await _readPosition(shelfBook);
    if (!mounted) return;
    setState(() {
      _shelfBook = shelfBook;
      _position = position;
    });
  }

  /// 「继续 / 开始阅读」落到哪一章（阅读器自己按存档恢复，这里只为文案）。
  int _resumeChapterIndex(List<LnReaderChapter> chapters) {
    final int? section = _position?.sectionIndex;
    if (section == null || section < 0 || section >= chapters.length) return 0;
    return section;
  }

  LnReaderOnlineLibrary _onlineLibrary() {
    final AppModel appModel = ref.read(appProvider);
    return LnReaderOnlineLibrary(
      manager: widget.manager,
      database: appModel.database,
      download: LnReaderBookDownload(
        manager: widget.manager,
        database: appModel.database,
        httpClientFactory: createAppHttpClient,
      ),
    );
  }

  /// 找到或建好这部作品的在线书（进书架），返回 bookKey；失败提示并返回 null。
  Future<String?> _ensureShelfBook(LnReaderNovel novel) async {
    setState(() => _opening = true);
    try {
      final LnReaderOnlineLibrary library = _onlineLibrary();
      final String bookKey = await library.ensureBook(
        plugin: widget.plugin,
        novel: novel,
        pendingText: t.novel_online_chapter_pending,
      );
      final EpubBookRow? shelfBook = await library.findBook(
        widget.plugin.id,
        widget.item.path,
      );
      if (!mounted) return bookKey;
      setState(() {
        _opening = false;
        _shelfBook = shelfBook;
      });
      ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
      ref.invalidate(srtBooksProvider);
      return bookKey;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'LnReaderNovelDetailPage.open',
        error,
        stack,
      );
      if (!mounted) return null;
      setState(() => _opening = false);
      FushiToast.show(
        msg: t.novel_online_open_failed(
          error: describeOnlineSourceError(error),
        ),
        severity: ToastSeverity.error,
      );
      return null;
    }
  }

  /// 「加入书架」：只建在线书、不开阅读器。
  Future<void> _addToShelf() async {
    final LnReaderNovel? novel = _novel;
    if (novel == null || novel.chapters.isEmpty || _opening) return;
    setState(() => _shelfActionRunning = true);
    String? bookKey;
    try {
      bookKey = await _ensureShelfBook(novel);
    } finally {
      if (mounted) setState(() => _shelfActionRunning = false);
    }
    if (bookKey == null || !mounted) return;
    FushiToast.show(
      msg: t.novel_detail_library_added,
      severity: ToastSeverity.success,
    );
  }

  /// 「移出书架」：与书架长按删除同一个确认框、同一条 `deleteBook` 路径。
  Future<void> _removeFromShelf() async {
    final EpubBookRow? book = _shelfBook;
    if (book == null || _opening) return;
    final AppModel appModel = ref.read(appProvider);
    final DeleteDecision? decision = await confirmRemoveOnlineWorkFromShelf(
      context: context,
      appModel: appModel,
      title: t.novel_detail_library_remove,
      message: t.novel_detail_library_remove_confirm,
      statisticsSubtitle: t.delete_statistics_book_desc,
    );
    if (decision == null || !mounted) return;
    setState(() {
      _opening = true;
      _shelfActionRunning = true;
    });
    try {
      final DeleteBookResult result = await ReaderFushiSource.instance
          .deleteBook(
            db: appModel.database,
            bookKey: book.bookKey,
            thumbnailsDirectory: appModel.thumbnailsDirectory,
            scope: decision.scope,
          );
      if (!mounted) return;
      if (!result.deleted) {
        final String reason = result.failureReason ?? '';
        FushiToast.show(
          msg: reason.isEmpty
              ? t.epub_delete_error
              : '${t.epub_delete_error}: $reason',
          severity: ToastSeverity.error,
        );
        return;
      }
      setState(() {
        _shelfBook = null;
        // 屏上还是那本书的旧目录：书没了，目录跟着撤（回到等源站 / 错误占位），
        // 不留一份拿去「加入书架」会建出残缺元数据的假详情。
        if (_catalogFromShelf) {
          _novel = null;
          _catalogFromShelf = false;
        }
      });
      ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
      ref.invalidate(srtBooksProvider);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'LnReaderNovelDetailPage.remove',
        error,
        stack,
      );
      if (mounted) {
        FushiToast.show(
          msg: describeOnlineSourceError(error),
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _opening = false;
          _shelfActionRunning = false;
        });
      }
    }
  }

  /// 在线阅读：找到或建好这部作品的在线书，再开阅读器。[chapterIndex] 为 null
  /// 时续读上次的位置（新书从第一章开始）。
  Future<void> _readOnline({int? chapterIndex}) async {
    final LnReaderNovel? novel = _novel;
    if (novel == null || novel.chapters.isEmpty || _opening) return;
    final String? bookKey = await _ensureShelfBook(novel);
    if (bookKey == null || !mounted) return;
    final AppModel appModel = ref.read(appProvider);
    final MediaItem item = buildCollectionReaderMediaItem(
      bookKey: bookKey,
      title: novel.name.isNotEmpty ? novel.name : widget.item.name,
      format: BookFormat.epub,
    );
    await appModel.openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: appModel),
      item: item,
      initialBookmarkJump: chapterIndex == null
          ? null
          : Bookmark(
              sectionIndex: chapterIndex,
              normCharOffset: 0,
              label: '',
              createdAt: DateTime.now(),
            ),
    );
    // 等阅读页关掉再刷新阅读位置：「继续阅读 · 某章」跟着落到新读到的章。
    await _refreshPosition();
  }

  Future<void> _download({int? chapterIndex}) async {
    final LnReaderNovel? novel = _novel;
    if (novel == null || novel.chapters.isEmpty || _catalogFromShelf) return;
    final RangeValues? range = await showAppDialog<RangeValues>(
      context: context,
      builder: (BuildContext context) => LnReaderChapterRangeDialog(
        chapters: novel.chapters,
        initialChapter: chapterIndex,
      ),
    );
    if (range == null || !mounted) return;
    await _downloadChapters(
      novel,
      novel.chapters.sublist(range.start.round(), range.end.round() + 1),
    );
  }

  /// 把 [selected] 打成一本 EPUB 放进书架（右栏「下载范围」直接走这里，不再弹一次
  /// 选范围的对话框）。
  Future<void> _downloadChapters(
    LnReaderNovel novel,
    List<LnReaderChapter> selected,
  ) async {
    if (selected.isEmpty || _catalogFromShelf) return;
    final AppModel appModel = ref.read(appProvider);
    final LnReaderDownloadOutcome? outcome =
        await showAppDialog<LnReaderDownloadOutcome>(
          context: context,
          barrierDismissible: false,
          builder: (BuildContext context) => LnReaderDownloadDialog(
            download: LnReaderBookDownload(
              manager: widget.manager,
              database: appModel.database,
              httpClientFactory: createAppHttpClient,
            ),
            plugin: widget.plugin,
            novel: novel,
            chapters: selected,
          ),
        );
    if (!mounted || outcome == null) return;
    switch (outcome) {
      case LnReaderDownloadSucceeded():
        ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
        ref.invalidate(srtBooksProvider);
        FushiToast.show(
          msg: t.novel_download_done(title: novel.name),
          severity: ToastSeverity.success,
        );
      case LnReaderDownloadFailed(:final Object error):
        final String message = error is LnReaderChapterDownloadException
            ? t.novel_download_failed(
                chapter: error.chapter.name,
                error: describeOnlineSourceError(error.cause),
              )
            : describeOnlineSourceError(error);
        FushiToast.show(msg: message, severity: ToastSeverity.error);
        // 章节被 Cloudflare 拦下时桥已记下挑战：重建一次让「站点验证」出现。
        setState(() {});
      case LnReaderDownloadAborted():
        FushiToast.show(msg: t.novel_download_cancelled);
    }
  }

  String get _title {
    final String name = _novel?.name ?? '';
    return name.isNotEmpty ? name : widget.item.name;
  }

  @override
  Widget build(BuildContext context) => WorkDetailScaffold(
    title: _title,
    subtitle: widget.plugin.name,
    coverImage: _backdropFor(_novel?.cover ?? widget.item.cover),
    child: FushiEntranceScope(child: Builder(builder: _buildBody)),
  );

  String? _backdropUrl;
  ImageProvider<Object>? _backdrop;

  /// 封面图片源（取色、量宽高比）：按封面地址缓存同一个 provider——`data:` 封面每次
  /// 新建的 [MemoryImage] 不相等，每帧重建会让取色反复重来、重新解码。
  ImageProvider<Object>? _backdropFor(String? url) {
    if (url == _backdropUrl && (_backdrop != null || url == null)) {
      return _backdrop;
    }
    _backdropUrl = url;
    return _backdrop = lnReaderCoverImage(
      url,
      site: widget.plugin.site,
      pluginHeaders: widget.imageHeaders,
      cloudflare: widget.manager.cloudflare,
    );
  }

  bool get _started => _position != null;

  bool get _finished => _shelfBook?.completedAt != null;

  Widget _buildBody(BuildContext context) {
    final LnReaderNovel? novel = _novel;
    final List<LnReaderChapter> chapters =
        novel?.chapters ?? const <LnReaderChapter>[];
    final String? summary = novel?.summary;
    final String author = novel?.author?.trim() ?? '';
    final String? status = lnReaderStatusLabel(novel?.status);
    final int resume = _resumeChapterIndex(chapters);
    final String resumeLabel = chapters.isEmpty
        ? t.novel_detail_read_online
        : workResumeLabel(
            WorkItemKind.novel,
            started: _started,
            itemLabel: chapters[resume].name,
            at: resume + 1,
          );
    // 「没读过的」不含正读到一半的那章，「接下来」从它后面数起。
    final List<LnReaderChapter> unread = _finished
        ? const <LnReaderChapter>[]
        : _started
        ? chapters.sublist(math.min(resume + 1, chapters.length))
        : chapters;
    final List<WorkDownloadRange<LnReaderChapter>> ranges =
        <WorkDownloadRange<LnReaderChapter>>[
          WorkDownloadRange<LnReaderChapter>(
            id: 'all',
            label: t.online_work_range_all,
            items: chapters,
          ),
          WorkDownloadRange<LnReaderChapter>(
            id: 'unread',
            label: t.online_work_range_unread_novel,
            items: unread,
          ),
          WorkDownloadRange<LnReaderChapter>(
            id: 'next',
            label: t.online_work_range_next_novel(n: _kNextChapters),
            items: unread.sublist(0, math.min(_kNextChapters, unread.length)),
          ),
        ];
    return BookDetailLayout(
      title: _title,
      meta: <BookDetailMeta>[
        if (author.isNotEmpty) BookDetailMeta(author),
        if (status != null) BookDetailMeta(status),
        for (final String genre in splitOnlineWorkGenres(novel?.genres).take(6))
          BookDetailMeta(genre),
        if (_shelfBook != null)
          BookDetailMeta(
            t.novel_detail_library_added,
            key: const ValueKey<String>('novel_detail_in_shelf_chip'),
            icon: FushiIcons.books,
          ),
        // LNReader 插件从第三方站点抓取（10-09「外部来源」提示）。
        for (final MediaDetailChip chip in extensionSourceDetailChips())
          BookDetailMeta(chip.label, icon: chip.icon, key: chip.key),
      ],
      coverImage: _backdrop,
      cover: LnReaderCover(
        url: novel?.cover ?? widget.item.cover,
        site: widget.plugin.site,
        pluginHeaders: widget.imageHeaders,
        cloudflare: widget.manager.cloudflare,
      ),
      primaryAction: MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('novel_detail_read_online'),
        icon: FushiIcons.readingMode,
        label: resumeLabel,
        // 转圈落在发起的那个按钮上：加入 / 移出书架的转圈在动作那一格。
        busy: _opening && !_shelfActionRunning,
        onPressed: chapters.isEmpty || _opening
            ? null
            : () => unawaited(_readOnline()),
      ),
      actionsKey: const ValueKey<String>('online_work_actions'),
      actions: _buildActions(chapters),
      synopsisKey: const ValueKey<String>('online_work_description'),
      synopsis: summary == null ? null : stripLnReaderHtml(summary),
      notices: _buildNotices(chapters),
      sections: <Widget>[
        SliverToBoxAdapter(
          child: FushiStaggeredEntrance(
            index: 3,
            child: WorkItemsHeader(
              title: t.mihon_chapters_title,
              summary: chapters.isEmpty
                  ? null
                  : WorkItemKind.novel.summary(
                      chapters.length,
                      at: _started ? resume + 1 : null,
                    ),
              jumpToCurrentKey: const ValueKey<String>(
                'novel_detail_jump_current',
              ),
              onJumpToCurrent: chapters.isEmpty || !_started
                  ? null
                  : () => _chapterRows.currentState?.jumpTo(resume),
              trailing: <Widget>[
                if (chapters.length > 1)
                  FushiTextButton(
                    key: const ValueKey<String>('novel_detail_jump_latest'),
                    onPressed: () =>
                        _chapterRows.currentState?.jumpTo(chapters.length - 1),
                    child: Text(t.online_work_jump_latest),
                  ),
              ],
            ),
          ),
        ),
        _buildChapterList(chapters),
      ],
      aside: <Widget>[
        WorkDetailFacts(
          key: const ValueKey<String>('novel_detail_facts'),
          facts: <(String, String)>[
            (t.book_detail_field_source, widget.plugin.name),
            if (author.isNotEmpty) (t.book_edit_author, author),
            if (status != null) (t.browse_rail_status, status),
            if (chapters.isNotEmpty)
              (
                t.mihon_chapters_title,
                WorkItemKind.novel.countLabel(chapters.length),
              ),
          ],
        ),
        if (novel != null && WorkDownloadRangeSection.available(ranges))
          WorkDownloadRangeSection<LnReaderChapter>(
            kind: WorkItemKind.novel,
            ranges: ranges,
            initialId: 'unread',
            note: t.online_work_range_note_novel,
            // 旧目录阶段不给下载：详情（作者 / 简介 / 封面）要等源站取回。
            onDownload: _catalogFromShelf
                ? null
                : (List<LnReaderChapter> selected) =>
                      unawaited(_downloadChapters(novel, selected)),
          ),
      ],
      fab: chapters.isEmpty
          ? null
          : MediaDetailResumeFab(
              buttonKey: const ValueKey<String>('novel_detail_resume_fab'),
              watching: false,
              started: _started,
              labelOverride: resumeLabel,
              onPressed: _opening ? null : () => unawaited(_readOnline()),
            ),
    );
  }

  bool get _loginAvailable =>
      lnReaderLoginTarget(
        cloudflare: widget.manager.cloudflare,
        site: widget.plugin.site,
      ) !=
      null;

  List<MediaDetailMenuItem> _buildActions(List<LnReaderChapter> chapters) {
    final bool shelfBusy = _opening && _shelfActionRunning;
    return <MediaDetailMenuItem>[
      // 同一个位置、同一个按钮：不在书架是「加入」，在书架是「移出」（与漫画作品页
      // 同一口径）。
      if (_shelfBook != null)
        MediaDetailMenuItem(
          key: const ValueKey<String>('novel_detail_library_remove'),
          icon: FushiIcons.filled(FushiIcons.libraryAdd),
          label: t.novel_detail_library_remove,
          busy: shelfBusy,
          enabled: !_opening,
          onSelected: () => unawaited(_removeFromShelf()),
        )
      else
        MediaDetailMenuItem(
          key: const ValueKey<String>('novel_detail_library_add'),
          icon: FushiIcons.libraryAdd,
          label: t.novel_detail_library_add,
          busy: shelfBusy,
          enabled: chapters.isNotEmpty && !_opening,
          onSelected: () => unawaited(_addToShelf()),
        ),
      MediaDetailMenuItem(
        key: const ValueKey<String>('novel_detail_download'),
        icon: FushiIcons.download,
        label: t.novel_detail_download,
        // 旧目录阶段不给下载：详情（作者 / 简介 / 封面）要等源站取回。
        enabled: chapters.isNotEmpty && !_catalogFromShelf,
        onSelected: () => unawaited(_download()),
      ),
      MediaDetailMenuItem(
        key: const ValueKey<String>('novel_detail_open_website'),
        icon: FushiIcons.openInNew,
        label: t.mihon_source_website_open,
        onSelected: () => unawaited(_openWebsite()),
      ),
      // 源站要登录才给章节 / 正文时的常驻入口（与漫画作品页同一口径）。
      if (_loginAvailable)
        MediaDetailMenuItem(
          key: const ValueKey<String>('novel_detail_login'),
          icon: FushiIcons.login,
          label: t.mihon_source_login,
          enabled: !_loading,
          onSelected: () => unawaited(_login()),
        ),
      MediaDetailMenuItem(
        key: const ValueKey<String>('novel_detail_refresh'),
        icon: FushiIcons.refresh,
        label: t.refresh,
        enabled: !_loading,
        onSelected: () => unawaited(_load()),
      ),
    ];
  }

  List<Widget> _buildNotices(List<LnReaderChapter> chapters) {
    final Object? error = _error;
    // 详情 / 章节下载被 Cloudflare 拦下时给出验证；加载失败时在错误旁给登录入口
    // （判不出是不是因为没登录，不猜）。
    final List<Widget> remedies = <Widget>[
      if (LnReaderCloudflareAction.shows(
        widget.manager.cloudflare,
        widget.plugin.id,
      ))
        LnReaderCloudflareAction(
          cloudflare: widget.manager.cloudflare,
          pluginId: widget.plugin.id,
          onVerified: () => unawaited(_load()),
        ),
      if (error != null && _loginAvailable)
        LnReaderLoginAction(
          manager: widget.manager,
          plugin: widget.plugin,
          onLoggedIn: _load,
        ),
    ];
    return <Widget>[
      // 已有章节时刷新失败：章节照常可读，只挂一条提示（没有章节时错误占据章节区，
      // 见 [_buildChapterList]）。
      if (error != null && chapters.isNotEmpty)
        FushiInlineNotice(
          severity: FushiNoticeSeverity.error,
          message: describeOnlineSourceError(error),
        ),
      if (remedies.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 8, children: remedies),
    ];
  }

  final GlobalKey<WorkItemListState> _chapterRows =
      GlobalKey<WorkItemListState>(debugLabel: 'novel_detail_chapters');

  /// 章节区（sliver）：加载骨架 / 错误占位 / 空占位 / 章节列表（错峰进场）。
  Widget _buildChapterList(List<LnReaderChapter> chapters) {
    final Object? error = _error;
    if (chapters.isNotEmpty) {
      return FushiEntranceScope(
        replayKey: _chapterListKey,
        child: WorkItemList(
          key: _chapterRows,
          kind: WorkItemKind.novel,
          itemCount: chapters.length,
          currentIndex: _started ? _resumeChapterIndex(chapters) : -1,
          itemKey: (int i) => 'novel_chapter_${chapters[i].path}',
          itemBuilder: (BuildContext context, int i) =>
              _buildChapterRow(chapters[i], i, chapters),
        ),
      );
    }
    return SliverToBoxAdapter(
      child: error != null && !_loading
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: FushiPlaceholderMessage(
                key: const ValueKey<String>('novel_detail_error'),
                icon: FushiIcons.error,
                tone: FushiPlaceholderTone.error,
                message: describeOnlineSourceError(error),
                action: FushiFilledButton.tonalIcon(
                  onPressed: () => unawaited(_load()),
                  icon: const FushiIcon(FushiIcons.refresh),
                  label: Text(t.retry),
                ),
              ),
            )
          : WorkItemsPlaceholder(
              loading: _loading,
              emptyText: t.novel_detail_chapters_empty,
            ),
    );
  }

  Widget _buildChapterRow(
    LnReaderChapter chapter,
    int index,
    List<LnReaderChapter> chapters,
  ) {
    final int resume = _resumeChapterIndex(chapters);
    final bool current = _started && index == resume;
    final bool read = _finished || (_started && index < resume);
    // 章内位置存的是万分比。
    final int percent = current
        ? ((_position?.normCharOffset ?? 0) / 100).round()
        : 0;
    final String release = chapter.releaseTime?.trim() ?? '';
    return WorkItemRow(
      number: '${index + 1}',
      title: chapter.name.isNotEmpty ? chapter.name : '${index + 1}',
      current: current,
      completed: read,
      status: read
          ? WorkItemKind.novel.doneLabel
          : percent > 0
          ? t.online_work_read_percent(n: percent)
          : release.isEmpty
          ? null
          : release,
      download: WorkItemDownload(
        key: ValueKey<String>('novel_chapter_download_${chapter.path}'),
        tooltip: t.novel_detail_chapter_download,
        onPressed: _catalogFromShelf
            ? null
            : () => unawaited(_download(chapterIndex: index)),
      ),
      onTap: _opening
          ? null
          : () => unawaited(_readOnline(chapterIndex: index)),
    );
  }
}

/// 「接下来 N 章」一次下几章。
const int _kNextChapters = 50;

/// 插件报的连载状态 → 显示文案。
///
/// 与上游 `@libs/novelStatus` 的取值一一对应；`Unknown` 不带信息不显示；插件自己
/// 塞的非标准值原样显示（不猜）。
String? lnReaderStatusLabel(String? status) => switch (status?.trim()) {
  null || '' || 'Unknown' => null,
  'Ongoing' => t.novel_status_ongoing,
  'Completed' => t.novel_status_completed,
  'Licensed' => t.novel_status_licensed,
  'Publishing Finished' => t.novel_status_publishing_finished,
  'Cancelled' => t.novel_status_cancelled,
  'On Hiatus' => t.novel_status_on_hiatus,
  final String other => other,
};

/// 选下载范围：一个区间滑块（键盘方向键可调）+ 两端章节名 + 「全部章节」。
/// 返回 0 基的闭区间 `[start, end]`。
class LnReaderChapterRangeDialog extends StatefulWidget {
  const LnReaderChapterRangeDialog({
    required this.chapters,
    this.initialChapter,
    super.key,
  });

  final List<LnReaderChapter> chapters;

  /// Null selects the whole book. A chapter row selects only its chapter.
  final int? initialChapter;

  @override
  State<LnReaderChapterRangeDialog> createState() =>
      _LnReaderChapterRangeDialogState();
}

class _LnReaderChapterRangeDialogState
    extends State<LnReaderChapterRangeDialog> {
  late RangeValues _range = RangeValues(
    (widget.initialChapter ?? 0)
        .clamp(0, widget.chapters.length - 1)
        .toDouble(),
    (widget.initialChapter ?? widget.chapters.length - 1)
        .clamp(0, widget.chapters.length - 1)
        .toDouble(),
  );

  String _label(int index) {
    final LnReaderChapter chapter = widget.chapters[index];
    return '${index + 1}. ${chapter.name}';
  }

  @override
  Widget build(BuildContext context) {
    final int last = widget.chapters.length - 1;
    final int start = _range.start.round();
    final int end = _range.end.round();
    // 普通 AlertDialog：内含 RangeSlider，`.adaptive` 在 iOS / macOS 主题下没有
    // Material 祖先。
    return FushiAlertDialog(
      title: Text(t.novel_download_range_title),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              t.novel_download_range_hint(
                from: start + 1,
                to: end + 1,
                count: end - start + 1,
              ),
            ),
            if (last > 0) ...<Widget>[
              const SizedBox(height: 12),
              FushiRangeSlider(
                key: const ValueKey<String>('novel_download_range_slider'),
                values: _range,
                max: last.toDouble(),
                divisions: last,
                onChanged: (RangeValues value) => setState(
                  () => _range = RangeValues(
                    value.start.roundToDouble(),
                    value.end.roundToDouble(),
                  ),
                ),
              ),
              Text(
                _label(start),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                _label(end),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FushiTextButton(
                  onPressed: () =>
                      setState(() => _range = RangeValues(0, last.toDouble())),
                  child: Text(t.novel_download_range_all),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        adaptiveDialogAction(
          context: context,
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
        adaptiveDialogAction(
          context: context,
          onPressed: () => Navigator.pop(context, _range),
          child: Text(t.novel_download_start),
        ),
      ],
    );
  }
}

/// 下载对话框的结局。
sealed class LnReaderDownloadOutcome {
  const LnReaderDownloadOutcome();
}

class LnReaderDownloadSucceeded extends LnReaderDownloadOutcome {
  const LnReaderDownloadSucceeded(this.bookKey);

  final String bookKey;
}

class LnReaderDownloadFailed extends LnReaderDownloadOutcome {
  const LnReaderDownloadFailed(this.error);

  final Object error;
}

/// 用户取消，或在标题冲突时选择不导入。
class LnReaderDownloadAborted extends LnReaderDownloadOutcome {
  const LnReaderDownloadAborted();
}

/// 下载进度对话框：自己持有这次下载，不可点外部关闭，只能「取消」。
class LnReaderDownloadDialog extends StatefulWidget {
  const LnReaderDownloadDialog({
    required this.download,
    required this.plugin,
    required this.novel,
    required this.chapters,
    super.key,
  });

  final LnReaderBookDownload download;
  final LnReaderInstalledPlugin plugin;
  final LnReaderNovel novel;
  final List<LnReaderChapter> chapters;

  @override
  State<LnReaderDownloadDialog> createState() => _LnReaderDownloadDialogState();
}

class _LnReaderDownloadDialogState extends State<LnReaderDownloadDialog> {
  int _done = 0;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<DuplicateChoice> _askOnDuplicate(String proposedTitle) async {
    if (!mounted) return DuplicateChoice.cancel;
    final bool keep = await showFushiConfirmDialog(
      context: context,
      title: t.book_import_duplicate_title,
      message: t.book_import_duplicate_message(name: proposedTitle),
      cancelLabel: t.book_import_duplicate_cancel,
      confirmLabel: t.book_import_duplicate_keep,
    );
    return keep ? DuplicateChoice.suffix : DuplicateChoice.cancel;
  }

  Future<void> _run() async {
    LnReaderDownloadOutcome outcome;
    try {
      final String bookKey = await widget.download.run(
        plugin: widget.plugin,
        novel: widget.novel,
        chapters: widget.chapters,
        policy: DuplicatePolicy.ask(_askOnDuplicate),
        isCancelled: () => _cancelled,
        onProgress: (int done, int total) {
          if (mounted) setState(() => _done = done);
        },
      );
      outcome = LnReaderDownloadSucceeded(bookKey);
    } on LnReaderDownloadCancelled {
      outcome = const LnReaderDownloadAborted();
    } on DuplicateImportCancelledException {
      outcome = const LnReaderDownloadAborted();
    } on Object catch (error) {
      outcome = LnReaderDownloadFailed(error);
    }
    if (mounted) Navigator.of(context).pop(outcome);
  }

  @override
  Widget build(BuildContext context) {
    final int total = widget.chapters.length;
    final bool building = _done >= total;
    return PopScope(
      canPop: false,
      child: FushiAlertDialog(
        title: Text(widget.novel.name),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              building
                  ? t.novel_download_building
                  : t.novel_download_progress(done: _done + 1, total: total),
            ),
            const SizedBox(height: 12),
            FushiLinearProgressIndicator(
              key: const ValueKey<String>('novel_download_progress'),
              value: building ? null : _done / total,
            ),
          ],
        ),
        actions: <Widget>[
          adaptiveDialogAction(
            context: context,
            onPressed: _cancelled || building
                ? null
                : () => setState(() => _cancelled = true),
            child: Text(t.dialog_cancel),
          ),
        ],
      ),
    );
  }
}
