import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart'
    show OnlineMangaSiblingSource, OnlineMangaSourceLanguageScope;
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';

/// 一章在「先下载再读」语义下的状态（设计稿 2026-09-12 §5）。
enum _ChapterDownloadState {
  notDownloaded,
  queued,
  downloading,
  paused,
  downloaded,
  failed,
}

/// 章节下载失败文案：原因为空时只给「失败」，否则「失败 · 原因」。
///
/// 2026-10 体验优化：章节列表与下载页任务行原各拼一份，下载页那份在原因为
/// 空时留下尾冒号；收成一个函数两处共用。
///
/// [lastError] 是下载服务持久化的原始异常串（`SocketException: Failed host
/// lookup ...`），库里保留原样供诊断；这里经 [describeOnlineSourceErrorText]
/// 归一成给用户看的短句再拼。
String mangaChapterDownloadFailedLabel(String? lastError) {
  final String raw = lastError?.trim() ?? '';
  if (raw.isEmpty) return t.manga_chapter_download_status_failed;
  final String reason = describeOnlineSourceErrorText(raw);
  return '${t.manga_chapter_download_status_failed} · $reason';
}

/// 章节列表（sliver，懒建）：宿主直接放进 `CustomScrollView` 的 slivers。
///
/// 作品页和阅读器里的「章节」抽屉用**同一个** widget：两处对「已读怎么显示、当前章
/// 怎么高亮、排序默认哪个方向、下载状态怎么标」的答案必须一致，各写一份必然漂移。
/// 行是三域共用的平铺行 [WorkItemRow]。
///
/// 必须懒建（#x2m35Gfrjh ANR）：上千话的在线源一次全建出来，每次重建 / 重排都要把上千
/// 行文字全部排版、重绘，低端机主线程被吃满。
class MangaChapterList extends StatelessWidget {
  const MangaChapterList({
    required this.entry,
    required this.states,
    required this.newestFirst,
    required this.unreadOnly,
    required this.onChapterTap,
    super.key,
    this.currentChapterKey,
    this.onSortToggled,
    this.onJumpToCurrent,
    this.onUnreadOnlyToggled,
    this.onToggleRead,
    this.onMarkUpToRead,
    this.showHeader = true,
    this.downloadedChapterKeys = const <String>{},
    this.jobsByChapterKey = const <String, MangaDownloadJobRow>{},
    this.onDownload,
    this.downloadEnabled = true,
    this.onDeleteDownload,
    this.onRevealDownload,
    this.onRetryDownload,
    this.onPauseDownload,
    this.onResumeDownload,
    this.onCancelDownload,
    this.onOcr,
    this.ocrRunningChapterKey,
    this.ocrProgress,
    this.ocrQueuedChapterKeys = const <String>{},
    this.ocrCompletedChapterKeys = const <String>{},
    this.selectedChapterKeys,
    this.onChapterSelectGesture,
    this.languageScope,
    this.onSiblingSourceTap,
    this.listKey,
  });

  /// 列表的 state：[WorkItemListState.jumpTo] 按 [visibleChapters] 的下标滚到某一话。
  final GlobalKey<WorkItemListState>? listKey;

  final OnlineMangaLibraryEntry? entry;
  final Map<String, MangaChapterStateRow> states;

  /// 源按新→旧返回，所以 `true` = 保持源顺序，`false` = 反转成第 1 话在前。
  final bool newestFirst;
  final bool unreadOnly;
  final String? currentChapterKey;

  final void Function(OnlineMangaChapter chapter) onChapterTap;
  final VoidCallback? onSortToggled;

  /// 区块标题里的「跳到当前章节」；null = 不出现（没有当前章 / 宿主不支持）。
  final VoidCallback? onJumpToCurrent;
  final VoidCallback? onUnreadOnlyToggled;
  final void Function(OnlineMangaChapter chapter)? onToggleRead;
  final void Function(OnlineMangaChapter chapter)? onMarkUpToRead;
  final bool showHeader;

  /// 下载状态位（设计稿 2026-09-12 §5）。两份输入合成一个状态：
  /// [downloadedChapterKeys] 是磁盘判据（`isChapterDownloaded`）的结果、
  /// [jobsByChapterKey] 是任务表里的行；下载中 / 排队 / 失败看任务行，已下载看
  /// 磁盘。默认都空 = 每章都显示成「未下载」（阅读器内的章节选择器只给磁盘那份）。
  final Set<String> downloadedChapterKeys;
  final Map<String, MangaDownloadJobRow> jobsByChapterKey;

  /// 溢出菜单里的下载动作；null = 不出现对应项。
  final void Function(OnlineMangaChapter chapter)? onDownload;

  /// false = 下载入口照画、此刻点不了（宿主正忙着别的操作）。
  final bool downloadEnabled;
  final void Function(OnlineMangaChapter chapter)? onDeleteDownload;

  /// 「打开文件位置」（只对已下载的章出现）；null = 不出现（移动端没有文件管理器
  /// 契约，宿主据此不接）。
  final void Function(OnlineMangaChapter chapter)? onRevealDownload;
  final void Function(OnlineMangaChapter chapter)? onRetryDownload;

  /// 排队 / 下载中的章「暂停下载」（半成品留着续跑）；null = 不出现。
  final void Function(OnlineMangaChapter chapter)? onPauseDownload;

  /// 已暂停的章「继续下载」；null = 不出现。
  final void Function(OnlineMangaChapter chapter)? onResumeDownload;

  /// 排队 / 下载中 / 已暂停的章「取消下载」（删半成品）；null = 不出现。
  final void Function(OnlineMangaChapter chapter)? onCancelDownload;

  /// 「识别本章」（只对已下载的章出现）；null = 不出现。
  final void Function(OnlineMangaChapter chapter)? onOcr;

  /// OCR 状态位（BUG-2481）：正在识别的那一章 + 页进度，以及排队中的章。
  final String? ocrRunningChapterKey;

  /// [uploading] = 远程引擎还在上传页图（计数是已上传页数，BUG-3605）。
  final ({int done, int total, bool uploading})? ocrProgress;
  final Set<String> ocrQueuedChapterKeys;

  /// 已有识别结果的章（反馈 wCgL364tgM：逐章显示是否已 OCR）。宿主从磁盘上章
  /// `manga.json` 的真实内容推导（`ocrCompletedChapterKeys`），不另存状态。
  final Set<String> ocrCompletedChapterKeys;

  /// 非 null = 多选态：行首换成勾选标记，行尾菜单收起，点行由宿主切换选择。
  final Set<String>? selectedChapterKeys;

  /// 长按 / 右键一行（进入多选或在多选态里切换该章）；null = 不支持多选。
  final void Function(OnlineMangaChapter chapter)? onChapterSelectGesture;

  /// 空章节列表的解释（BUG-2510）：该源只取哪种语言的章 + 同扩展其它语言的源。
  /// null = 不知道 / 不适用，空态沿用「还没有章节」。作品页只在「刷新已结束、
  /// 无错、0 话」时给，刷新途中或失败时都是 null——那两种情况各有自己的提示。
  final OnlineMangaSourceLanguageScope? languageScope;
  final void Function(OnlineMangaSiblingSource sibling)? onSiblingSourceTap;

  /// 一章的下载状态：磁盘判据优先（真正决定能不能读），其次看任务行。
  _ChapterDownloadState _downloadStateOf(OnlineMangaChapter chapter) {
    if (downloadedChapterKeys.contains(chapter.key)) {
      return _ChapterDownloadState.downloaded;
    }
    final MangaDownloadJobRow? job = jobsByChapterKey[chapter.key];
    switch (job?.status) {
      case MangaDownloadJobStatus.queued:
        return _ChapterDownloadState.queued;
      case MangaDownloadJobStatus.running:
        return _ChapterDownloadState.downloading;
      case MangaDownloadJobStatus.paused:
        return _ChapterDownloadState.paused;
      case MangaDownloadJobStatus.failed:
        return _ChapterDownloadState.failed;
      default:
        return _ChapterDownloadState.notDownloaded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<OnlineMangaChapter> chapters =
        entry?.chapters ?? const <OnlineMangaChapter>[];
    final List<OnlineMangaChapter> visible = _visibleChapters(chapters);
    return SliverMainAxisGroup(
      slivers: <Widget>[
        if (showHeader)
          SliverToBoxAdapter(child: _buildHeader(context, chapters.length)),
        if (chapters.isEmpty)
          SliverToBoxAdapter(child: _buildEmptyChapters(context))
        else if (visible.isEmpty)
          SliverToBoxAdapter(
            child: _buildEmpty(
              context,
              t.manga_series_all_read,
              icon: FushiIcons.success,
            ),
          )
        else
          WorkItemList(
            key: listKey,
            kind: WorkItemKind.manga,
            itemCount: visible.length,
            currentIndex: visible.indexWhere(
              (OnlineMangaChapter c) => c.key == currentChapterKey,
            ),
            expanded: selectedChapterKeys != null,
            itemKey: (int i) => 'manga_chapter_${visible[i].key}',
            itemBuilder: (BuildContext context, int i) =>
                _buildRow(context, visible[i]),
          ),
      ],
    );
  }

  List<OnlineMangaChapter> _visibleChapters(
    List<OnlineMangaChapter> chapters,
  ) => visibleChapters(
    chapters: chapters,
    states: states,
    newestFirst: newestFirst,
    unreadOnly: unreadOnly,
  );

  /// 列表实际显示的章节与顺序（「只看未读」筛选 + 排序方向）。宿主要按下标定位某一话
  /// （[WorkItemListState.jumpTo]）时用同一份口径算下标。
  static List<OnlineMangaChapter> visibleChapters({
    required List<OnlineMangaChapter> chapters,
    required Map<String, MangaChapterStateRow> states,
    required bool newestFirst,
    required bool unreadOnly,
  }) {
    final Iterable<OnlineMangaChapter> filtered = unreadOnly
        ? chapters.where(
            (OnlineMangaChapter chapter) => states[chapter.key]?.readAt == null,
          )
        : chapters;
    final List<OnlineMangaChapter> ordered = filtered.toList(growable: false);
    if (newestFirst) return ordered;
    return ordered.reversed.toList(growable: false);
  }

  /// 区块标题：「章节  97 话，看到第 49 话」，行尾跳转、只看未读、排序。
  Widget _buildHeader(BuildContext context, int total) => WorkItemsHeader(
    title: t.mihon_chapters_title,
    summary: total == 0
        ? null
        : WorkItemKind.manga.summary(
            total,
            at: workItemNumber(entry?.currentChapter?.number),
          ),
    newestFirst: newestFirst,
    sortKey: const ValueKey<String>('manga_chapter_sort'),
    onSortToggled: onSortToggled,
    jumpToCurrentKey: const ValueKey<String>('manga_chapter_jump_current'),
    onJumpToCurrent: onJumpToCurrent,
    trailing: <Widget>[
      if (onUnreadOnlyToggled != null)
        FushiSelectableChip(
          key: const ValueKey<String>('manga_chapter_unread_only'),
          label: t.manga_series_unread_only,
          selected: unreadOnly,
          onSelected: (_) => onUnreadOnlyToggled!(),
        ),
    ],
  );

  Widget _buildEmptyChapters(BuildContext context) {
    final OnlineMangaSourceLanguageScope? scope = languageScope;
    if (scope == null) return _buildEmpty(context, t.manga_series_no_chapters);
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: <Widget>[
          Text(t.manga_series_no_chapters, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          Text(
            t.manga_series_no_chapters_in_language(
              language: scope.language.toUpperCase(),
            ),
            key: const ValueKey<String>('manga_series_language_scope'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
          if (scope.siblings.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: <Widget>[
                for (final OnlineMangaSiblingSource sibling in scope.siblings)
                  FushiActionChipControl(
                    key: ValueKey<String>(
                      'manga_series_sibling_${sibling.sourceId}',
                    ),
                    label: Text(
                      t.manga_series_try_sibling_language(
                        language: sibling.language.toUpperCase(),
                      ),
                    ),
                    onPressed: onSiblingSourceTap == null
                        ? null
                        : () => onSiblingSourceTap!(sibling),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmpty(
    BuildContext context,
    String message, {
    IconData icon = FushiIcons.manga,
  }) => FushiPlaceholderMessage(icon: icon, message: message);

  Widget _buildRow(BuildContext context, OnlineMangaChapter chapter) {
    final MangaChapterStateRow? state = states[chapter.key];
    final bool read = state?.readAt != null;
    final _ChapterDownloadState download = _downloadStateOf(chapter);
    final MangaDownloadJobRow? job = jobsByChapterKey[chapter.key];
    final int pagesTotal = job?.pagesTotal ?? 0;
    final Set<String>? selection = selectedChapterKeys;
    final bool ocrBusy =
        chapter.key == ocrRunningChapterKey ||
        ocrQueuedChapterKeys.contains(chapter.key);
    final void Function(OnlineMangaChapter chapter)? selectGesture =
        onChapterSelectGesture;
    // 行的身份取章节 key（[WorkItemList] 给），相邻章节常有相同下载状态，状态探针放在
    // 每章内部。
    return KeyedSubtree(
      key: ValueKey<String>('manga_chapter_download_${download.name}'),
      child: WorkItemRow(
        title: chapter.name,
        number: workItemNumber(chapter.number),
        status: _status(chapter, state),
        details: _details(chapter, download, job),
        // 失败原因可能有两行（扩展抛的登录提示）。
        detailMaxLines: 3,
        current: chapter.key == currentChapterKey,
        completed: read,
        downloadState: switch (download) {
          _ChapterDownloadState.notDownloaded => MediaDetailDownloadState.none,
          _ChapterDownloadState.queued => MediaDetailDownloadState.queued,
          _ChapterDownloadState.downloading =>
            MediaDetailDownloadState.downloading,
          _ChapterDownloadState.paused => MediaDetailDownloadState.paused,
          _ChapterDownloadState.downloaded =>
            MediaDetailDownloadState.downloaded,
          _ChapterDownloadState.failed => MediaDetailDownloadState.failed,
        },
        downloadProgress: pagesTotal > 0
            ? ((job?.pagesDone ?? 0) / pagesTotal).clamp(0.0, 1.0)
            : null,
        // 失败 / 暂停的章走行尾菜单的「重试」「继续」，不在这里重新入队。
        download:
            onDownload == null ||
                download != _ChapterDownloadState.notDownloaded
            ? null
            : WorkItemDownload(
                key: ValueKey<String>(
                  'manga_chapter_download_button_${chapter.key}',
                ),
                tooltip: t.manga_chapter_download_action,
                onPressed: downloadEnabled ? () => onDownload!(chapter) : null,
              ),
        statusIcons: <MediaDetailStatusIcon>[
          // 正在识别 / 排队的章在标题下报进度，不同时挂「已识别」。
          if (!ocrBusy && ocrCompletedChapterKeys.contains(chapter.key))
            MediaDetailStatusIcon(
              key: const ValueKey<String>('manga_chapter_ocr_done'),
              icon: FushiIcons.ocr,
              label: t.manga_chapter_status_ocr_done,
            ),
        ],
        selected: selection?.contains(chapter.key),
        trailing: _buildMenu(chapter, download),
        onTap: () => onChapterTap(chapter),
        onLongPress: selectGesture == null
            ? null
            : () => selectGesture(chapter),
        onSecondaryTap: selectGesture == null
            ? null
            : () => selectGesture(chapter),
      ),
    );
  }

  /// 「看过」/「读到第 12/24 页」/ 上传日期。
  ///
  /// 「读了一半」= 有状态行、没读完、且真的翻过页：开了一下就退出（lastPage 0）不算。
  String? _status(OnlineMangaChapter chapter, MangaChapterStateRow? state) {
    if (state?.readAt != null) return WorkItemKind.manga.doneLabel;
    final int lastPage = state?.lastPage ?? 0;
    if (lastPage > 0) {
      final int? total = state?.pageCount;
      return total == null
          ? t.manga_series_read_progress_partial(page: '${lastPage + 1}')
          : t.manga_series_read_progress(
              page: '${lastPage + 1}',
              total: '$total',
            );
    }
    final int? uploadedAt = chapter.uploadedAt;
    return uploadedAt == null ? null : _formatDate(uploadedAt);
  }

  /// 标题下面：翻译组、进行中的下载 / 识别、失败原因。没下 / 已下载由行尾图标说。
  List<String> _details(
    OnlineMangaChapter chapter,
    _ChapterDownloadState download,
    MangaDownloadJobRow? job,
  ) => <String>[
    if (chapter.scanlator case final String s when s.isNotEmpty) s,
    ...switch (download) {
      _ChapterDownloadState.queued => <String>[
        t.manga_chapter_download_status_queued,
      ],
      _ChapterDownloadState.downloading => <String>[
        t.manga_chapter_download_status_downloading(
          done: '${job?.pagesDone ?? 0}',
          total: '${job?.pagesTotal ?? 0}',
        ),
      ],
      _ChapterDownloadState.paused => <String>[
        t.manga_chapter_download_status_paused(
          done: '${job?.pagesDone ?? 0}',
          total: '${job?.pagesTotal ?? 0}',
        ),
      ],
      // 失败原因原样露出来：扩展抛的 `Log in via WebView ...` 之类正是用户要知道的
      // 下一步；只写「下载失败」等于把答案藏起来（BUG-2479）。
      _ChapterDownloadState.failed => <String>[
        mangaChapterDownloadFailedLabel(job?.lastError),
      ],
      _ChapterDownloadState.downloaded ||
      _ChapterDownloadState.notDownloaded => const <String>[],
    },
    if (chapter.key == ocrRunningChapterKey &&
        (ocrProgress?.uploading ?? false))
      t.manga_remote_ocr_uploading(
        done: ocrProgress?.done ?? 0,
        total: ocrProgress?.total ?? 0,
      )
    else if (chapter.key == ocrRunningChapterKey)
      t.manga_chapter_ocr_status_running(
        done: '${ocrProgress?.done ?? 0}',
        total: '${ocrProgress?.total ?? 0}',
      )
    else if (ocrQueuedChapterKeys.contains(chapter.key))
      t.manga_chapter_ocr_status_queued,
  ];

  /// 行尾溢出菜单（已读 / 下载 / 识别）；一个动作都没接（阅读器章节弹层）时不画。
  Widget? _buildMenu(
    OnlineMangaChapter chapter,
    _ChapterDownloadState download,
  ) {
    final bool hasMenu =
        onToggleRead != null ||
        onMarkUpToRead != null ||
        onDownload != null ||
        onDeleteDownload != null ||
        onRevealDownload != null ||
        onRetryDownload != null ||
        onPauseDownload != null ||
        onResumeDownload != null ||
        onCancelDownload != null ||
        onOcr != null;
    if (!hasMenu) return null;
    return FushiOverflowMenu<String>(
      items: <PopupMenuEntry<String>>[
        if (onToggleRead != null)
          FushiPopupMenuItem<String>(
            value: 'toggle-read',
            label: states[chapter.key]?.readAt != null
                ? t.manga_series_mark_unread
                : t.manga_series_mark_read,
          ),
        if (onMarkUpToRead != null)
          FushiPopupMenuItem<String>(
            value: 'mark-up-to',
            label: t.manga_series_mark_previous_read,
          ),
        if (onDownload != null &&
            download == _ChapterDownloadState.notDownloaded)
          FushiPopupMenuItem<String>(
            value: 'download',
            enabled: downloadEnabled,
            label: t.manga_chapter_download_action,
          ),
        if (onRetryDownload != null && download == _ChapterDownloadState.failed)
          FushiPopupMenuItem<String>(
            value: 'retry-download',
            label: t.manga_chapter_download_retry_action,
          ),
        if (onPauseDownload != null &&
            (download == _ChapterDownloadState.queued ||
                download == _ChapterDownloadState.downloading))
          FushiPopupMenuItem<String>(
            key: const ValueKey<String>('manga_chapter_download_pause'),
            value: 'pause-download',
            label: t.manga_chapter_download_pause_action,
          ),
        if (onResumeDownload != null &&
            download == _ChapterDownloadState.paused)
          FushiPopupMenuItem<String>(
            key: const ValueKey<String>('manga_chapter_download_resume'),
            value: 'resume-download',
            label: t.manga_chapter_download_resume_action,
          ),
        if (onCancelDownload != null &&
            (download == _ChapterDownloadState.queued ||
                download == _ChapterDownloadState.downloading ||
                download == _ChapterDownloadState.paused))
          FushiPopupMenuItem<String>(
            key: const ValueKey<String>('manga_chapter_download_cancel'),
            value: 'cancel-download',
            label: t.manga_chapter_download_cancel_action,
          ),
        if (onOcr != null &&
            download == _ChapterDownloadState.downloaded &&
            chapter.key != ocrRunningChapterKey &&
            !ocrQueuedChapterKeys.contains(chapter.key))
          FushiPopupMenuItem<String>(
            key: const ValueKey<String>('manga_chapter_ocr'),
            value: 'ocr',
            label: t.manga_chapter_ocr_action,
          ),
        if (onRevealDownload != null &&
            download == _ChapterDownloadState.downloaded)
          FushiPopupMenuItem<String>(
            key: const ValueKey<String>('manga_chapter_reveal'),
            value: 'reveal-download',
            label: t.media_file_location_open,
          ),
        if (onDeleteDownload != null &&
            download == _ChapterDownloadState.downloaded)
          FushiPopupMenuItem<String>(
            value: 'delete-download',
            label: t.manga_chapter_download_delete_action,
          ),
      ],
      onSelected: (String value) {
        switch (value) {
          case 'toggle-read':
            onToggleRead?.call(chapter);
          case 'mark-up-to':
            onMarkUpToRead?.call(chapter);
          case 'download':
            onDownload?.call(chapter);
          case 'retry-download':
            onRetryDownload?.call(chapter);
          case 'pause-download':
            onPauseDownload?.call(chapter);
          case 'resume-download':
            onResumeDownload?.call(chapter);
          case 'cancel-download':
            onCancelDownload?.call(chapter);
          case 'reveal-download':
            onRevealDownload?.call(chapter);
          case 'delete-download':
            onDeleteDownload?.call(chapter);
          case 'ocr':
            onOcr?.call(chapter);
        }
      },
    );
  }

  static String _formatDate(int millis) {
    final DateTime date = DateTime.fromMillisecondsSinceEpoch(millis);
    final String month = date.month.toString().padLeft(2, '0');
    final String day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}

/// 长章节表的快速滚动条：一条可拖动的滚动条，几百话直接拖到想去的位置。
///
/// 只在移动端加：桌面端 [ScrollBehavior] 已经给竖向滚动视图套了可拖动的滚动条，
/// 再套一层会画两条。[notificationPredicate] 用来在多个滚动视图并存（作品页宽屏
/// 两栏）时只跟正文那一个。
class MangaChapterFastScrollbar extends StatelessWidget {
  const MangaChapterFastScrollbar({
    required this.controller,
    required this.child,
    super.key,
    this.thumbVisibility = false,
    this.notificationPredicate,
  });

  final ScrollController controller;
  final Widget child;
  final bool thumbVisibility;
  final ScrollNotificationPredicate? notificationPredicate;

  /// 当前平台是否需要补这条滚动条（桌面端已自带）。
  static bool neededOn(TargetPlatform platform) => switch (platform) {
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => true,
    TargetPlatform.linux ||
    TargetPlatform.macOS ||
    TargetPlatform.windows => false,
  };

  @override
  Widget build(BuildContext context) {
    if (!neededOn(Theme.of(context).platform)) return child;
    return FushiScrollbar(
      key: const ValueKey<String>('manga_chapter_fast_scrollbar'),
      controller: controller,
      thumbVisibility: thumbVisibility,
      notificationPredicate: notificationPredicate,
      child: child,
    );
  }
}
