import 'dart:async';
import 'dart:io';

import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_manual_mark.dart';
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdateQuery;
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show JapaneseLanguage;
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/download/online_manga_download_gate.dart';
import 'package:fushi/src/media/detail/book_detail_actions.dart';
import 'package:fushi/src/media/detail/book_detail_data.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/book_detail_sections.dart';
import 'package:fushi/src/media/detail/book_detail_source.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_import_flow.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_entry.dart';
import 'package:fushi/src/pages/implementations/collections_page.dart'
    show FavoriteOriginNavigator;
import 'package:fushi/src/stats/study_goals.dart' show formatStudyGoalDuration;
import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_download_verdicts.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_list.dart';
import 'package:fushi/src/media/manga/library/manga_series_download_banner.dart';
import 'package:fushi/src/media/download_tasks/manga_download_tasks_section.dart'
    show mangaDownloadTaskFocus;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/utils/misc/reveal_in_file_manager.dart'
    show currentRevealHost, revealFirstOf;
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/selection/media_selection_controller.dart';
import 'package:fushi/src/media/selection/selection_gestures.dart';
import 'package:fushi/src/utils/components/fushi_bottom_action_bar.dart';
import 'package:fushi/src/media/online/online_shelf_removal.dart';
import 'package:fushi/src/media/banner/banner_picker_sheet.dart'
    show BannerPickerTarget, showBannerPickerSheet;
import 'package:fushi/src/media/banner/book_banner_sources.dart'
    show loadBookBannerPickerTarget;
import 'package:fushi/src/media/detail/item_scrape_detail.dart';
import 'package:fushi/src/media/detail/item_scrape_detail_view.dart';
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show readingRestartsOnOpen;
import 'package:fushi_engine/media/kavita/kavita_models.dart'
    show kavitaPageIndex;
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart'
    show ItemScrapeKey;
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart'
    show onlineSourceLanguageLabel;
import 'package:fushi/src/media/manga/library/online_manga_failure_text.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_page.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_auto_ocr.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show
        FavoriteSentence,
        FavoriteSentenceRepository,
        ReaderPosition,
        ReaderProgressStore;
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:path/path.dart' as p;
import 'package:path/path.dart' show PathMap;
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/media/video/anime_source_models.dart'
    show extensionJsonInt;
import 'package:fushi/src/media/links/media_link_entries.dart'
    show MediaLinkEntry;
import 'package:fushi/src/media/links/media_link_inference_host.dart'
    show mediaLinkInferCallback;
import 'package:fushi/src/media/links/media_link_opener.dart'
    show mediaLinkRemoteVideoSources, mediaLinkSearchAction, openMediaLinkEntry;
import 'package:fushi/src/media/links/media_links_section.dart'
    show MediaLinksSection;
import 'package:fushi/src/media/tracking/book_tracking_dialog.dart';
import 'package:fushi/src/media/tracking/tracking_series_card_open.dart';
import 'package:fushi/src/media/manga/library/online_manga_challenge_action.dart';

/// 作品页要显示**哪一部**作品。
///
/// 两个变体的差别只在「条目从哪来、能不能落库」，头部、章节列表、阅读入口全部
/// 是同一套代码——所以这里用 sealed 穷尽，而不是给页面塞一堆可空参数再靠
/// 「恰有一个非空」的隐式约定分流（与 `MihonBrowseTarget` 同款处理）。
sealed class MangaSeriesTarget {
  const MangaSeriesTarget();
}

/// 已在书架的条目。**只带 bookKey**：作品页因此不需要任何来源上下文就能开，
/// 源挂了、扩展被禁用、甚至离线，用户依然能看到自己书架里这部作品有哪些章。
class ShelfMangaSeriesTarget extends MangaSeriesTarget {
  const ShelfMangaSeriesTarget(
    this.bookKey, {
    this.item,
    this.showShelfMenu,
    this.scrape,
    this.siblingTarget,
  });

  final String bookKey;

  /// 书架传进来的媒体条目。开阅读器时原样交回 `AppModel.openMedia`，让沉浸
  /// 模式、wakelock、audio handler、历史记账与 v88 前逐字相同。书架以外的入口
  /// （源浏览）没有它，开阅读器时现造一条。
  final MediaItem? item;

  /// 书架卡的长按菜单（删除 / 重命名 / 统计 / 合集 / 标签 / Profile / 转格式…）。
  ///
  /// 作品页打开的是**同一个**对话框，不另抄一份动作：那些动作绑着书架的状态
  /// （读完集合、远端清单、模块快照、刷新纪律），且一律先 pop 掉菜单对话框——
  /// 拆成作品页按钮的话第一下就会把作品页自己弹掉。书架以外的入口为 null，
  /// 作品页就不露这一项。
  final Future<void> Function()? showShelfMenu;

  /// 「刮削资料 / 重新刮削」：书架书卡菜单「在线刮削封面」**同一个**流程（门面写
  /// 封面 + 资料 + 背景），与书详情页的刮削按钮同源。null = 刮削不可用（「在线
  /// 服务」模块关着 / 书架以外的入口），作品页不出这个按钮。
  final Future<void> Function()? scrape;

  /// 「同系列」点另一卷时那一卷的目标：书架给，带齐那一卷自己的 [item] /
  /// [showShelfMenu] / [scrape]，与从书架直接打开它一样。书架以外的入口为 null，那一卷
  /// 只带 bookKey 打开。
  final ShelfMangaSeriesTarget? Function(String bookKey)? siblingTarget;
}

/// 还没入库的在线作品，来自一次源浏览。
///
/// [seed] 的 `chapters` 通常是空的（网格上只有标题和封面），进页后由
/// [OnlineMangaLibraryService.refreshFromSource] 拉齐。
class SourceMangaSeriesTarget extends MangaSeriesTarget {
  const SourceMangaSeriesTarget({
    required this.adapter,
    required this.seed,
    this.service,
    this.sourceLabel,
    this.remoteCoverBuilder,
  });

  /// 拉详情/章节/页面用的运行时半边。
  ///
  /// **只给 adapter 就能把这一页显示出来**：源浏览进来的作品还没入库，展示它不该
  /// 需要数据库、更不该需要整个 AppModel（那会让「点开一个作品」依赖应用初始化，
  /// 也让这条路径没法在 widget 测试里单独立起来）。
  final OnlineMangaRuntimeAdapter adapter;

  final OnlineMangaLibraryEntry seed;

  /// 书架半边。缺席时页面照常展示，只是「加入书架」不可用——由页面按需从
  /// AppModel 解析；解析不到就保持缺席，不炸页面。
  final OnlineMangaLibraryService? service;

  final String? sourceLabel;

  /// 未入库时怎么画封面。
  ///
  /// 入库后封面走本地落盘那张（作品页首屏不该依赖网络）；但**还没入库**时本地
  /// 什么都没有，只能由来源自己提供取图控件——Mihon 要经扩展的 imageProxy 带鉴权
  /// 头，各运行时的取图方式没有公共分母。作品页因此不自己开取图路径，只留这个
  /// 口子。
  final Widget Function(BuildContext context)? remoteCoverBuilder;
}

/// 漫画作品页。
///
/// 这一层在 v88 前**根本不存在**：书架点开漫画直接钻进 `MangaFushiPage` 的某一
/// 章，而那一章由 `currentChapterIndex` 决定、第一次开书就被钉死成最旧的一话。
/// 于是「加入书架后只能看第一章」——章节列表明明已经完整存在
/// `sourceMetadata` 里，却没有任何界面展示它，唯一的章节列表藏在
/// 发现→来源→搜索→详情 的深处，而那个页面构造需要源上下文，书架够不着。
///
/// 设计要点：
/// - **先离线渲染，再后台刷新**。首屏只读库里的描述符，一次网络调用都不发；
///   刷新失败只在顶部挂一条可重试的提示条，不遮挡任何已有内容。
/// - **与运行时无关**。只跟 [OnlineMangaLibraryService] 打交道，Mihon 与
///   互联对端走同一条路径。
/// - **本地卷也进这里**（用户明确要求的一致性）：本地 mokuro 卷没有章节，
///   章节区换成页数/进度，不假装有章节列表。
class MangaSeriesPage extends ConsumerStatefulWidget {
  const MangaSeriesPage({
    required this.target,
    super.key,
    this.ocrEnginesOverride,
    this.lensDisclosureOverride,
    this.openExternal,
  });

  final MangaSeriesTarget target;

  /// 测试缝：「在网站打开」默认用系统浏览器（[launchUrl]）。
  final Future<void> Function(Uri url)? openExternal;

  /// 测试缝：「识别本章 / 识别全部已下载」的引擎集合（null = 生产装配
  /// `resolveMangaOcrWizardEngines`）。
  final MangaOcrWizardEngines? ocrEnginesOverride;

  /// 测试缝：Google Lens 上传同意闸门（null = [ensureGoogleLensDisclosure]）。
  final GoogleLensDisclosureGate? lensDisclosureOverride;

  @override
  ConsumerState<MangaSeriesPage> createState() => _MangaSeriesPageState();
}

class _MangaSeriesPageState extends ConsumerState<MangaSeriesPage>
    with StateResourceScope<MangaSeriesPage> {
  EpubBookRow? _row;
  OnlineMangaLibraryEntry? _entry;
  OnlineMangaLibraryService? _service;
  OnlineMangaRuntimeAdapter? _adapter;
  Map<String, MangaChapterStateRow> _states =
      const <String, MangaChapterStateRow>{};
  String? _sourceLabel;

  bool _loading = true;
  bool _refreshing = false;

  /// 至少成功从源刷过一次。空章节列表的语言解释只在这之后出现：进页那一刻的
  /// seed 本来就是空的，那时提示「该源只收录 X 语言」是把「还没拉」说成「拉完了
  /// 没有」。
  bool _refreshSucceeded = false;
  bool _busy = false;

  /// 正在进行的入库（[_busy] 同时为 true）；这期间到的下载等同一次，见
  /// [_ensureInLibrary]。
  Future<void>? _addingToLibrary;
  Object? _fatalError;
  OnlineMangaUnavailable? _refreshError;
  Future<void> Function()? _challengeRetry;

  /// 章节排序：全局偏好（阅读器章节抽屉同一份）。没有 AppModel 时只在本页生效。
  bool get _newestFirst =>
      _prefsOrNull?.mangaChapterListNewestFirst ?? _localNewestFirst;
  bool _localNewestFirst = true;
  bool _unreadOnly = false;

  /// 正文滚动（窄屏整页 / 宽屏右栏）：快速滚动条与「跳到当前章节」都挂在它上。
  final ScrollController _scroll = ScrollController();

  /// 章节列表：「跳到上次的位置」用。
  final GlobalKey<WorkItemListState> _chapterRows =
      GlobalKey<WorkItemListState>(debugLabel: 'manga_series_chapter_rows');

  /// 下载状态位（设计稿 2026-09-12 §5）：任务行 + 磁盘判据，两份合成章节行上
  /// 的一个状态。本书的任务行一变就重算（别的书的任务变化不叫醒本页）；磁盘判据按章缓存，只重判任务行状态变了的章
  /// （[MangaChapterDownloadVerdicts]，manga-4），刷新串行合并（[_downloadRefresh]）。
  Map<String, MangaDownloadJobRow> _jobs =
      const <String, MangaDownloadJobRow>{};
  Set<String> _downloaded = const <String>{};

  /// 本书章节任务的变化订阅（HBK-AUDIT-050：只订本书，别的书写进度不叫醒本页）。
  StreamSubscription<Map<String, MangaDownloadJobRow>>? _jobsWatch;
  String? _jobsWatchBookKey;
  final MangaChapterDownloadVerdicts _downloadVerdicts =
      MangaChapterDownloadVerdicts();
  late final CoalescedAsyncRunner<void> _downloadRefresh = CoalescedAsyncRunner(
    _refreshDownloadStateOnce,
  );

  /// 任务目录 → 章 key 的索引（gap-mangamisc-4）：OCR 横幅 / 章节行每次 build 都要
  /// 把排队的任务目录对回章，逐章算 sha256 + 路径比较是「排队数 × 章数」。书目录或
  /// 章表变了才重建；[PathMap] 保留 `p.equals` 的比较语义。
  PathMap<String>? _chapterKeysByDirectory;
  String? _chapterKeysIndexBookDir;
  List<OnlineMangaChapter>? _chapterKeysIndexChapters;

  /// OCR 进度（BUG-2481）：注册表的「任务集合变了」信号 + 当前任务的事件流。
  /// 页面只观察，不拥有任务（所有权在注册表，BUG-2449）。
  StreamSubscription<void>? _ocrChangesWatch;
  StreamSubscription<MangaOcrBackgroundEvent>? _ocrEventsWatch;
  MangaOcrRunningJob? _ocrJob;
  MangaOcrBackgroundEvent? _ocrEvent;
  List<String> _ocrQueued = const <String>[];
  String? _bookDir;

  /// 已有识别结果的章（逐章「已识别文字」标识，反馈 wCgL364tgM）。从磁盘上章
  /// `manga.json` 推导（[ocrCompletedChapterKeys]），只在已下载集合变了 / 一个
  /// OCR 任务起止时重读；按代次只认最后一次。
  Set<String> _ocrDone = const <String>{};
  int _ocrDoneGeneration = 0;

  /// 章节多选（反馈 wCgL364tgM）：长按 / 右键 / Ctrl·Shift 点击进入，底栏批量
  /// 识别、标已读、标未读。
  final MediaSelectionController _selection = MediaSelectionController();

  /// 本地卷的阅读位置（`sectionIndex` = 页号，阅读器 `_persistPosition` 写）。
  ReaderPosition? _localPosition;

  /// 阅读记录、收藏句、同系列、读过的页（[loadBookDetailExtras]）。
  BookDetailExtras _extras = BookDetailExtras.empty;
  bool _extrasLoading = false;
  bool _extrasStale = false;

  /// 本地卷的库写入通知（[_watchLocalVolume]）；读取按代次只认最后一次。
  List<StreamSubscription<void>>? _localVolumeChanges;
  int _localVolumeGeneration = 0;

  /// 单本刮削资料（`item_scrape_meta` + `item_images`，没有就退到所属合集的作品
  /// 资料，[ItemScrapeDetail.loadWithCollectionFallback]）：海报 hero 的横版背景 /
  /// 艺术字 / 原名 / 评分·年份·类型 chip / 简介与「资料」区块，与书详情页同一份
  /// 展示（[ItemScrapeDetailView]）。刮削写回经 [_scrapeChanges] 重读，按代次只认
  /// 最后一次。
  ItemScrapeDetail _scrapeDetail = ItemScrapeDetail.empty;
  StreamSubscription<void>? _scrapeChanges;
  int _scrapeGeneration = 0;
  bool _scraping = false;
  bool _bannerOpen = false;

  AppModel get _appModel => ref.read(appProvider);

  /// 书目录按库里的行取（[onlineMangaBookDirectory]）：下载任务可能刚把旧目录
  /// 搬进下载根，手上的 [_row] 快照里的路径可能已经过时。
  Future<String> _resolveBookDir(String bookKey) => onlineMangaBookDirectory(
    _service?.database ?? _appModel.database,
    bookKey,
  );

  Widget _challengeAction(Object? error) => OnlineMangaChallengeAction(
    solver: switch (_adapter) {
      final OnlineMangaChallengeSolver solver => solver,
      _ => null,
    },
    error: error,
    onVerified: () => (_challengeRetry ?? _refreshFromSource)(),
  );

  /// 取 AppModel，取不到返回 null。
  ///
  /// 源浏览进来的作品页可以活在没有 `ProviderScope` 的树里（widget 测试就是这么
  /// 立起来的），而它展示所需的一切都在 target 的 adapter 里。所以「拿不到
  /// AppModel」是一种**正常状态**，不是错误：只是不能碰书架而已。
  AppModel? get _appModelOrNull {
    try {
      return ref.read(appProvider);
    } on Object {
      return null;
    }
  }

  /// 偏好；没有 AppModel 的树（见 [_appModelOrNull]）里是 null。
  PreferencesRepository? get _prefsOrNull =>
      _appModelOrNull == null ? null : ref.read(preferencesRepositoryProvider);

  /// 书架半边，按需解析。解析不到就一直是 null，页面照常展示。
  OnlineMangaLibraryService? _shelfServiceFor(OnlineMangaLibraryEntry entry) {
    final OnlineMangaLibraryService? existing = _service;
    if (existing != null) return existing;
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return null;
    try {
      return _service = appModel.onlineSourcesHost.onlineMangaLibraryService(
        entry.runtime,
      );
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaSeriesPage.resolveService',
        error,
        stack,
      );
      return null;
    }
  }

  /// 在库时的 bookKey；未入库的源条目为 null。
  String? get _bookKey => _row?.bookKey;

  /// 本条目的章节能不能下载（按运行时的合规门：Kavita 在 iOS 只直读不下载）。
  bool get _downloadsAllowed {
    final OnlineMangaLibraryEntry? entry = _entry;
    return entry == null || onlineMangaChapterDownloadsAvailable(entry.runtime);
  }

  String? get _bookUid {
    final String? uid = _row?.uid;
    return uid == null || uid.isEmpty ? null : uid;
  }

  /// 本地卷（无在线描述符）。
  bool get _isLocal => _entry == null && _row != null;

  /// 页头 / 识别横幅上的标题。本地卷走书架同一个显示名门面（改名是覆盖层，
  /// 不写 `epub_books.title`），否则从这里「管理本卷 › 重命名」之后页头不变。
  String get _displayTitle {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry != null) return entry.series.title;
    final EpubBookRow? row = _row;
    if (row == null) return t.manga_library;
    return displayTitleForBook(bookKey: row.bookKey, rawTitle: row.title);
  }

  @override
  void initState() {
    super.initState();
    if (_prefsOrNull case final PreferencesRepository prefs) {
      listenTo(
        PrefKeysListenable(prefs.core, const <String>{
          'manga_chapter_list_newest_first',
        }),
        _onSortPrefChanged,
      );
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_jobsWatch?.cancel());
    _jobsWatch = null;
    _jobsWatchBookKey = null;
    unawaited(_ocrChangesWatch?.cancel());
    unawaited(_ocrEventsWatch?.cancel());
    for (final StreamSubscription<void> sub
        in _localVolumeChanges ?? const <StreamSubscription<void>>[]) {
      unawaited(sub.cancel());
    }
    unawaited(_scrapeChanges?.cancel());
    _scroll.dispose();
    super.dispose();
  }

  /// 首次拿到 bookKey 后挂上注册表；之后任务起停都会把页面重新对到当前任务。
  void _watchOcr(String bookKey) {
    if (_ocrChangesWatch != null) return;
    final MangaOcrJobRegistry registry = ref.read(mangaOcrJobRegistryProvider);
    _ocrChangesWatch = ownSubscription(
      registry.changes.listen((_) => _syncOcrJob(bookKey)),
      slot: #ocrChanges,
    );
    _syncOcrJob(bookKey);
  }

  void _syncOcrJob(String bookKey) {
    if (!mounted) return;
    final MangaOcrJobRegistry registry = ref.read(mangaOcrJobRegistryProvider);
    final MangaOcrRunningJob? job = registry.running(bookKey);
    final List<String> queued = registry.queuedDirectories(bookKey);
    if (!identical(job, _ocrJob)) {
      unawaited(_ocrEventsWatch?.cancel());
      _ocrEventsWatch = job == null
          ? null
          : ownSubscription(
              job.events.listen(
                (MangaOcrBackgroundEvent event) {
                  if (mounted) setState(() => _ocrEvent = event);
                },
                onError: (Object _, StackTrace __) => _syncOcrJob(bookKey),
                onDone: () => _syncOcrJob(bookKey),
              ),
              slot: #ocrEvents,
            );
      _ocrEvent = job?.lastEvent;
    }
    // 任务起止（尤其是跑完）都可能改了某章 manga.json 的识别结果。
    final bool jobChanged = !identical(job, _ocrJob);
    setState(() {
      _ocrJob = job;
      _ocrQueued = queued;
    });
    if (jobChanged) unawaited(_refreshOcrDone());
  }

  /// 任务目录 → 章节 key（任务只认目录，章节行只认 key）。
  String? _chapterKeyForDirectory(String directory) {
    final String? bookDir = _bookDir;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (bookDir == null || entry == null) return null;
    PathMap<String>? index = _chapterKeysByDirectory;
    if (index == null ||
        _chapterKeysIndexBookDir != bookDir ||
        !identical(_chapterKeysIndexChapters, entry.chapters)) {
      index = _chapterKeysByDirectory = mangaChapterKeysByDirectory(
        bookDir,
        entry.chapters.map((OnlineMangaChapter chapter) => chapter.key),
      );
      _chapterKeysIndexBookDir = bookDir;
      _chapterKeysIndexChapters = entry.chapters;
    }
    return index[directory];
  }

  Set<String> get _ocrQueuedChapterKeys => <String>{
    for (final String directory in _ocrQueued)
      if (_chapterKeyForDirectory(directory) case final String key) key,
  };

  String? get _ocrRunningChapterKey {
    final MangaOcrRunningJob? job = _ocrJob;
    if (job == null) return null;
    return _chapterKeyForDirectory(job.job.managedDirectory);
  }

  Future<void> _cancelOcr() async {
    final String? bookKey = _bookKey;
    if (bookKey == null) return;
    await ref.read(mangaOcrJobRegistryProvider).cancel(bookKey);
  }

  /// 识别进度横幅：当前章 + 页进度 + 排队数 + 取消。没任务、没排队时不出现。
  Widget? _buildOcrBanner(BuildContext context) {
    final MangaOcrRunningJob? job = _ocrJob;
    final int queuedCount = _ocrQueued.length;
    if (job == null && queuedCount == 0) return null;
    final ThemeData theme = Theme.of(context);
    final MangaOcrBackgroundEvent? event = _ocrEvent;
    final int done = event?.pagesDone ?? 0;
    final int total = event?.pagesTotal ?? 0;
    final String? runningKey = _ocrRunningChapterKey;
    final OnlineMangaChapter? running = runningKey == null
        ? null
        : _entry?.chapters.cast<OnlineMangaChapter?>().firstWhere(
            (OnlineMangaChapter? chapter) => chapter?.key == runningKey,
            orElse: () => null,
          );
    // 本地卷整卷就是一个任务、没有章名，正在识别的就是这一卷。
    final String runningLabel = running != null
        ? mangaChapterDisplayName(running)
        : _isLocal
        ? _displayTitle
        : '';
    // 远程引擎先上传再识别，两段各自从 0 数起：上传段用上传文案（BUG-3605）。
    final bool uploading = event?.uploading ?? false;
    final List<String> lines = <String>[
      if (job != null && uploading) ...<String>[
        if (runningLabel.isNotEmpty) runningLabel,
        t.manga_remote_ocr_uploading(done: done, total: total),
      ] else if (job != null)
        t.manga_series_ocr_running(
          chapter: runningLabel,
          done: '$done',
          total: '$total',
        ),
      if (queuedCount > 0) t.manga_series_ocr_queued_count(count: queuedCount),
    ];
    return FushiCard(
      key: const ValueKey<String>('manga_series_ocr_banner'),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(lines.join(' · '), style: theme.textTheme.bodyMedium),
                const SizedBox(height: 8),
                FushiLinearProgressIndicator(
                  value: job == null || total <= 0 ? null : done / total,
                ),
              ],
            ),
          ),
          if (job != null)
            FushiIconButtonControl(
              key: const ValueKey<String>('manga_series_ocr_cancel'),
              tooltip: t.dialog_cancel,
              onPressed: () => unawaited(_cancelOcr()),
              icon: const FushiIcon(FushiIcons.close),
            ),
        ],
      ),
    );
  }

  /// 重算下载状态位并（首次）订阅任务表。只对在库条目有意义：未入库的作品既没有
  /// 任务也没有章目录。
  ///
  /// 串行合并（[CoalescedAsyncRunner]）：任务表的每个信号、用户动作都会请求，在跑的
  /// 那一轮结束后最多再补一轮。[invalidate] 的章 / [full] 全量下一轮必重判磁盘。
  Future<void> _refreshDownloadState({
    Iterable<String> invalidate = const <String>[],
    bool full = false,
  }) {
    _downloadVerdicts.invalidate(invalidate);
    if (full) _downloadVerdicts.invalidateAll();
    return _downloadRefresh.trigger();
  }

  Future<void> _refreshDownloadStateOnce() async {
    if (!mounted) return;
    final EpubBookRow? row = _row;
    final OnlineMangaLibraryEntry? entry = _entry;
    final AppModel? appModel = _appModelOrNull;
    if (row == null || entry == null || appModel == null) return;
    final MangaDownloadService downloads = appModel.mangaDownloadService;
    if (_jobsWatchBookKey != row.bookKey) {
      unawaited(_jobsWatch?.cancel());
      _jobsWatchBookKey = row.bookKey;
      _jobsWatch = ownSubscription(
        downloads
            .watchChapterJobsForBook(row.bookKey)
            .listen(
              (_) => unawaited(_refreshDownloadState()),
              onError: (Object error, StackTrace stack) {
                ErrorLogService.instance.log(
                  'MangaSeriesPage.watchDownloads',
                  error,
                  stack,
                );
              },
            ),
        slot: #jobsWatch,
      );
    }
    final Map<String, MangaDownloadJobRow> jobs = await downloads.jobsForBook(
      row.bookKey,
    );
    final String bookDir = await _resolveBookDir(row.bookKey);
    final Set<String> downloaded = await _downloadVerdicts.resolve(
      bookDir: bookDir,
      chapterKeys: <String>[
        for (final OnlineMangaChapter chapter in entry.chapters) chapter.key,
      ],
      jobs: jobs,
    );
    if (!mounted) return;
    final bool downloadedChanged = !setEquals(downloaded, _downloaded);
    // 本书显示数据没变（任务行、已下载集合、书目录都同上一轮）就不重建。
    if (!downloadedChanged && bookDir == _bookDir && mapEquals(jobs, _jobs)) {
      _watchOcr(row.bookKey);
      return;
    }
    setState(() {
      _jobs = jobs;
      _downloaded = downloaded;
      _bookDir = bookDir;
    });
    if (downloadedChanged) unawaited(_refreshOcrDone());
    _watchOcr(row.bookKey);
  }

  /// 重读「哪些已下载的章已有识别结果」。
  Future<void> _refreshOcrDone() async {
    final String? bookDir = _bookDir;
    if (bookDir == null) return;
    final int generation = ++_ocrDoneGeneration;
    final Set<String> done = await ocrCompletedChapterKeys(
      bookDir,
      _downloaded,
    );
    if (!mounted || generation != _ocrDoneGeneration) return;
    setState(() => _ocrDone = done);
  }

  /// 下载任务按 bookKey 记：未入库的作品先入库（与点章开读同一条规则）。返回能不能
  /// 接着排任务。入库要走网络取封面，途中再点别的章就等同一次入库。
  Future<bool> _ensureInLibrary() async {
    if (_bookKey == null) await _addToLibrary();
    return mounted && _bookKey != null;
  }

  Future<void> _enqueueChapter(OnlineMangaChapter chapter) async {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null || !await _ensureInLibrary()) return;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null) return;
    try {
      await appModel.mangaDownloadService.enqueueChapter(
        entry: entry,
        chapter: chapter,
        autoOcr: appModel.prefsRepo.mangaDownloadAutoOcr,
      );
      if (mounted) FushiToast.show(msg: t.manga_chapter_download_queued);
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.enqueue', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    }
    await _refreshDownloadState();
  }

  Future<void> _retryChapterDownload(OnlineMangaChapter chapter) async {
    final MangaDownloadJobRow? job = _jobs[chapter.key];
    final AppModel? appModel = _appModelOrNull;
    if (job == null || appModel == null) return;
    await appModel.mangaDownloadService.retry(job.jobId);
    await _refreshDownloadState();
  }

  /// 单章的暂停 / 继续 / 取消（行尾菜单）：都委托任务表服务，状态位随
  /// `watchJobs` 刷新。
  Future<void> _chapterJobAction(
    OnlineMangaChapter chapter,
    Future<void> Function(MangaDownloadService downloads, String jobId) action,
  ) async {
    final MangaDownloadJobRow? job = _jobs[chapter.key];
    final AppModel? appModel = _appModelOrNull;
    if (job == null || appModel == null) return;
    await action(appModel.mangaDownloadService, job.jobId);
    await _refreshDownloadState();
  }

  /// 本作下载队列横幅的整批动作（暂停全部 / 继续全部），范围限定这本书。
  Future<void> _bookJobsAction(
    Future<void> Function(MangaDownloadService downloads, String bookKey)
    action,
  ) async {
    final String? bookKey = _bookKey;
    final AppModel? appModel = _appModelOrNull;
    if (bookKey == null || appModel == null) return;
    await action(appModel.mangaDownloadService, bookKey);
    await _refreshDownloadState();
  }

  /// 取消本作全部未结束的下载（排队 / 下载中 / 暂停）：半成品会删，先确认。
  Future<void> _cancelAllDownloads() async {
    final int count = _jobs.values
        .where(
          (MangaDownloadJobRow job) => isMangaDownloadJobUnfinished(job.status),
        )
        .length;
    if (count == 0) return;
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.manga_series_download_cancel_all,
      message: t.manga_series_download_cancel_all_confirm(count: count),
      icon: FushiIcons.close,
      confirmLabel: t.manga_series_download_cancel_all,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _bookJobsAction(
      (MangaDownloadService downloads, String bookKey) =>
          downloads.cancelAll(bookKey: bookKey),
    );
  }

  /// 下载中心是否可达：它在浏览模块的「下载」页签里，浏览模块关着（「功能
  /// 模块」隐藏 / iOS 商店合规下没有）时不给跳转入口——横幅的暂停 / 取消照常可用。
  bool get _downloadTasksReachable =>
      _appModelOrNull?.moduleVisibility.isEnabled(ModuleId.browse) ?? false;

  /// 跳到下载中心「任务」并只看本作（与发现详情页「任务」同一条路径：写
  /// [externalBrowseRequest]，首页收到后退回根路由、切浏览页签并带上筛选）。
  void _openDownloadTasks() {
    final String? bookKey = _bookKey;
    if (bookKey == null) return;
    externalBrowseRequest.value = BrowseNavigationRequest(
      BrowseTab.downloads,
      downloadsWorkFocus: mangaDownloadTaskFocus(
        bookKey: bookKey,
        title: _displayTitle,
      ),
    );
  }

  /// 本作有未结束的下载任务时的队列横幅；没有返回 null。
  Widget? _buildDownloadBanner() {
    if (_bookKey == null) return null;
    final Iterable<MangaDownloadJobRow> jobs = _jobs.values;
    if (!MangaSeriesDownloadBanner.shows(jobs)) return null;
    return MangaSeriesDownloadBanner(
      jobs: jobs,
      onPauseAll: () => unawaited(
        _bookJobsAction(
          (MangaDownloadService downloads, String bookKey) =>
              downloads.pauseAll(bookKey: bookKey),
        ),
      ),
      onResumeAll: () => unawaited(
        _bookJobsAction(
          (MangaDownloadService downloads, String bookKey) =>
              downloads.resumeAll(bookKey: bookKey),
        ),
      ),
      onCancelAll: () => unawaited(_cancelAllDownloads()),
      onOpenTasks: _downloadTasksReachable ? _openDownloadTasks : null,
    );
  }

  /// 在系统文件管理器里定位某章的本地下载：与书架漫画卷同形，优先选中该章的
  /// `manga.json`，不在了再退回打开章目录；都打不开才提示。
  Future<void> _revealChapterDownload(OnlineMangaChapter chapter) async {
    final EpubBookRow? row = _row;
    if (row == null) return;
    final Directory chapterDir = mangaChapterDirectory(
      await _resolveBookDir(row.bookKey),
      chapter.key,
    );
    final bool revealed = await revealFirstOf(<String>[
      mangaChapterJsonFile(chapterDir).path,
      chapterDir.path,
    ]);
    if (revealed || !mounted) return;
    FushiToast.show(
      msg: t.media_file_location_failed,
      severity: ToastSeverity.error,
    );
  }

  /// 删除某章的本地下载。
  ///
  /// 2026-10 体验优化：原先菜单一点即删整章页图（重下要再跑一遍网络 + OCR），
  /// 先确认（写明章名），删完给 Toast。
  Future<void> _deleteChapterDownload(OnlineMangaChapter chapter) async {
    final EpubBookRow? row = _row;
    if (row == null) return;
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.manga_chapter_download_delete_action,
      message: chapter.name,
      icon: FushiIcons.delete,
      confirmLabel: t.dialog_delete,
      destructive: true,
      nearTrigger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await deleteChapterDownload(
        await _resolveBookDir(row.bookKey),
        chapter.key,
      );
      if (mounted) FushiToast.show(msg: t.storage_entry_delete_done);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaSeriesPage.deleteDownload',
        error,
        stack,
      );
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    }
    await _refreshDownloadState(invalidate: <String>[chapter.key]);
  }

  /// 「下载全部」：未下载且没有排队 / 执行中任务的章按章序（旧 → 新）入队。
  /// 已下载、已在队列里的不重复入队；一章都没有可下的就说清楚。暂停的章会被
  /// 重新排队（用户点「下载全部」就是要它们下）。
  Future<void> _downloadAll() async {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null) return;
    await _enqueueChapterBatch(
      entry.chapters.reversed,
      noneMessage: t.manga_series_download_all_none,
    );
  }

  /// 多选「下载所选」：与「下载全部」同一套跳过规则，只作用于所选章（旧 → 新）。
  /// 一章都没有可下的就留在多选态并提示。
  Future<void> _downloadSelected() async {
    final List<OnlineMangaChapter> targets = _selectedChapters.reversed.toList(
      growable: false,
    );
    final bool any = await _enqueueChapterBatch(
      targets,
      noneMessage: t.manga_chapter_selection_download_none,
    );
    if (!mounted || !any) return;
    setState(_selection.exit);
  }

  /// 按给定顺序把 [candidates] 里可下的章入队：已下载、已在飞（排队 / 下载中）
  /// 的跳过，锁定章跳过并报数。返回是否真的排了至少一章。
  Future<bool> _enqueueChapterBatch(
    Iterable<OnlineMangaChapter> candidates, {
    required String noneMessage,
  }) async {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null || !await _ensureInLibrary()) return false;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null) return false;
    // 锁定章（未登录 / 未购买）入队必败，整批跳过并说清楚跳了几个；用户登录并
    // 刷新后它们会脱锁，再点一次即可（BUG-2479）。
    int lockedSkipped = 0;
    final List<OnlineMangaChapter> pending = <OnlineMangaChapter>[];
    for (final OnlineMangaChapter chapter in candidates) {
      if (_downloaded.contains(chapter.key) || _isChapterPending(chapter)) {
        continue;
      }
      if (chapter.locked) {
        lockedSkipped++;
        continue;
      }
      pending.add(chapter);
    }
    if (lockedSkipped > 0) {
      FushiToast.show(
        msg: t.manga_series_download_all_locked_skipped(count: lockedSkipped),
      );
    }
    if (pending.isEmpty) {
      if (lockedSkipped == 0) FushiToast.show(msg: noneMessage);
      return false;
    }
    try {
      await appModel.mangaDownloadService.enqueueChapters(
        entry: entry,
        chapters: pending,
        autoOcr: appModel.prefsRepo.mangaDownloadAutoOcr,
      );
      if (mounted) {
        FushiToast.show(
          msg: t.manga_series_download_all_queued(count: pending.length),
        );
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.downloadAll', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    }
    await _refreshDownloadState();
    return true;
  }

  /// 点了锁定章：源站要登录并购买 / 租借才给页。弹窗给三条路——登录该源、
  /// 仍然下载（用户确信自己已解锁、只是列表没刷新）、取消。
  ///
  /// 返回 true = 继续入队下载。选「登录」时登录完自动刷新章节列表（锁位跟着
  /// 变），本次不入队。
  Future<bool> _promptLockedChapter(OnlineMangaChapter chapter) async {
    // 按章问「登录能不能解开」，不是按源：能登录的源也有登录后照样读不了的章
    // （BUG-2514 quirk 章），那时不给「登录」按钮、提示改成说清楚。
    final OnlineMangaLibraryEntry? entry = _entry;
    final OnlineMangaLoginTarget? login = switch (_adapter) {
      OnlineMangaLoginCapable(:final loginTargetForChapter)
          when entry != null =>
        loginTargetForChapter(entry, chapter),
      _ => null,
    };
    final bool loginUnavailable = login == null && _loginTarget != null;
    if (!mounted) return false;
    final _LockedChapterChoice?
    choice = await showAppDialog<_LockedChapterChoice>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        key: const ValueKey<String>('manga_chapter_locked_dialog'),
        title: Text(t.manga_chapter_locked_title),
        content: Text(
          '${chapter.name}\n\n'
          '${loginUnavailable ? t.manga_chapter_locked_login_unsupported_hint : t.manga_chapter_locked_hint}',
        ),
        actions: <Widget>[
          adaptiveDialogAction(
            context: dialogContext,
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(t.dialog_cancel),
          ),
          adaptiveDialogAction(
            context: dialogContext,
            onPressed: () =>
                Navigator.pop(dialogContext, _LockedChapterChoice.download),
            child: Text(t.manga_chapter_locked_download_anyway),
          ),
          if (login != null)
            KeyedSubtree(
              key: const ValueKey<String>('manga_chapter_locked_login'),
              child: adaptiveDialogAction(
                context: dialogContext,
                isDefaultAction: true,
                onPressed: () =>
                    Navigator.pop(dialogContext, _LockedChapterChoice.login),
                child: Text(t.mihon_source_login),
              ),
            ),
        ],
      ),
    );
    switch (choice) {
      case _LockedChapterChoice.download:
        return true;
      case _LockedChapterChoice.login:
        if (login != null) await _loginToSource(login);
        return false;
      case null:
        return false;
    }
  }

  /// 当前条目所属源的登录目标；适配器没这条流程（Aidoku / 互联对端）或源不接受
  /// 浏览器登录时为 null——AppBar 的登录按钮与锁章弹窗的「登录」项共用这一判据。
  OnlineMangaLoginTarget? get _loginTarget {
    final OnlineMangaLibraryEntry? entry = _entry;
    return switch (_adapter) {
      OnlineMangaLoginCapable(:final loginTarget) when entry != null =>
        loginTarget(entry),
      _ => null,
    };
  }

  /// 空章节列表的语言解释（BUG-2510）：只在「刷新成功结束、0 话」时给。刷新
  /// 途中是加载态、失败有提示条，那两种情况下都不该出现「该源只收录 X 语言」。
  OnlineMangaSourceLanguageScope? get _languageScope {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null ||
        entry.chapters.isNotEmpty ||
        _refreshing ||
        !_refreshSucceeded ||
        _refreshError != null) {
      return null;
    }
    return switch (_adapter) {
      OnlineMangaLanguageScoped(:final languageScope) => languageScope(entry),
      _ => null,
    };
  }

  /// 同一部作品换到同扩展的另一语言源看：开一页新的作品页，不动本页与书架状态
  /// （用户在那页决定要不要把那个源的版本加进书架）。
  Future<void> _openSiblingSource(OnlineMangaSiblingSource sibling) async {
    // 声明成 Object?：OnlineMangaLanguageScoped 不是 OnlineMangaRuntimeAdapter
    // 的子类型，`is!` 对 `OnlineMangaRuntimeAdapter?` 局部变量不提升。
    final Object? adapter = _adapter;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (adapter is! OnlineMangaLanguageScoped || entry == null || _busy) {
      return;
    }
    setState(() => _busy = true);
    final ({OnlineMangaRuntimeAdapter adapter, OnlineMangaLibraryEntry seed})
    handle;
    try {
      handle = await adapter.siblingOf(entry, sibling);
    } on OnlineMangaUnavailable catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.sibling', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => MangaSeriesPage(
          target: SourceMangaSeriesTarget(
            adapter: handle.adapter,
            seed: handle.seed,
            service: _service,
            sourceLabel: sibling.name,
            // 封面照本页的画法（本地落盘那张 / 源代理取图）：同一部作品、同一个
            // 扩展，取图路径一样，本页还压在导航栈里没销毁。
            remoteCoverBuilder: _buildCover,
          ),
          ocrEnginesOverride: widget.ocrEnginesOverride,
          lensDisclosureOverride: widget.lensDisclosureOverride,
        ),
      ),
    );
  }

  /// 「在网站打开」：作品在源站的网页（扩展的 `getMangaUrl`，兜底 baseUrl + url）
  /// 交给系统浏览器。打不开浏览器不算本页错误，只提示。
  Future<void> _openWebsite(
    OnlineMangaWebUrlCapable adapter,
    OnlineMangaLibraryEntry entry,
  ) async {
    final Uri? url = await adapter.webUrl(entry);
    if (!mounted) return;
    if (url == null) {
      FushiToast.show(
        msg: t.mihon_source_website_unavailable,
        severity: ToastSeverity.warning,
      );
      return;
    }
    try {
      await (widget.openExternal ?? _launchExternal)(url);
    } on Object catch (error) {
      if (!mounted) return;
      FushiToast.show(
        msg: onlineMangaFailureText(error),
        severity: ToastSeverity.error,
      );
    }
  }

  static Future<void> _launchExternal(Uri url) async {
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  Future<void> _loginToSource(OnlineMangaLoginTarget target) async {
    final Object? adapter = _adapter;
    if (adapter is! OnlineMangaLoginCapable) return;
    final bool saved = await adapter.logIn(context, target);
    if (!mounted || !saved) return;
    FushiToast.show(msg: t.mihon_source_login_saved);
    // 登录态变了，章节的锁位跟着变：立刻从源重取，用户不用自己想到去点刷新。
    await _refreshFromSource();
  }

  bool _isChapterPending(OnlineMangaChapter chapter) {
    final String? status = _jobs[chapter.key]?.status;
    return status != null && isMangaDownloadJobInFlight(status);
  }

  Future<void> _setAutoOcr(bool value) async {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return;
    await appModel.prefsRepo.setMangaDownloadAutoOcr(value);
    if (mounted) setState(() {});
  }

  /// 「识别本章」：已下载的章目录排一个整卷 OCR 任务（阅读器外触发，设计稿 §1.3）。
  ///
  /// 已有识别结果的章 = **重新识别**（丢掉逐页缓存重跑）；还没结果的章沿用缓存
  /// 续跑。此前不分这两种，模型没换时整卷缓存命中直接回放旧结果，用户点了
  /// 「识别本章」什么都不会变。
  ///
  /// 引擎解析与向导 / 下载钩子共用同一份探测（`manga_ocr_engine_probe.dart`）；
  /// 与后台钩子的差别只有「用户在场」：Lens 可以选，但要先过一次上传同意闸门。
  /// 任务经 `MangaOcrJobRegistry.enqueue` 按 bookKey 排队（BUG-2449 所有权 +
  /// 同书 FIFO），作品页只负责起任务，阅读器按 bookKey + 目录接回进度。
  Future<void> _ocrChapter(OnlineMangaChapter chapter) async {
    await _ocrChapters(<OnlineMangaChapter>[chapter]);
  }

  /// 「识别本章」与多选「识别所选章节」共用：[chapters] 里已下载、且没在识别 /
  /// 排队的章按给定顺序排任务。返回是否至少有一章是可识别的（没有一章可识别时
  /// 由多选调用方提示「需先下载」）。
  Future<bool> _ocrChapters(List<OnlineMangaChapter> chapters) async {
    final EpubBookRow? row = _row;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (row == null || entry == null || _busy) return false;
    final String bookDir = await _resolveBookDir(row.bookKey);
    final String? running = _ocrRunningChapterKey;
    final Set<String> queuedKeys = _ocrQueuedChapterKeys;
    final List<MangaOcrTarget> targets = <MangaOcrTarget>[];
    for (final OnlineMangaChapter chapter in chapters) {
      if (chapter.key == running || queuedKeys.contains(chapter.key)) continue;
      if (!await isChapterDownloaded(bookDir, chapter.key)) continue;
      // 只有「确实已有识别结果」才丢缓存重跑；没结果或 manga.json 读不出都续跑
      // ——读不出的坏文件不该被整章重跑悄悄覆盖。
      final bool onlyMissing =
          await readMangaOcrResultState(
            mangaChapterJsonFile(mangaChapterDirectory(bookDir, chapter.key)),
          ) !=
          MangaOcrResultState.hasResult;
      targets.add(
        mangaChapterOcrTarget(
          bookKey: row.bookKey,
          bookDir: bookDir,
          entry: entry,
          chapter: chapter,
          onlyMissing: onlyMissing,
          language: row.language,
        ),
      );
    }
    if (targets.isEmpty) return false;
    final int queued = await _enqueueChapterOcr(targets);
    if (queued > 0 && mounted) {
      FushiToast.show(msg: t.manga_series_ocr_queued);
    }
    return true;
  }

  /// 「识别全部已下载」：已下载且章 `manga.json` 里 blocks 全空的章依次排队。
  Future<void> _ocrAllDownloaded() async {
    final EpubBookRow? row = _row;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (row == null || entry == null || _busy) return;
    final String bookDir = await _resolveBookDir(row.bookKey);
    final List<MangaOcrTarget> targets = <MangaOcrTarget>[];
    for (final OnlineMangaChapter chapter in entry.chapters.reversed) {
      if (!_downloaded.contains(chapter.key)) continue;
      final MangaOcrTarget target = mangaChapterOcrTarget(
        bookKey: row.bookKey,
        bookDir: bookDir,
        entry: entry,
        chapter: chapter,
        language: row.language,
      );
      if (await readMangaOcrResultState(File(target.mangaJsonPath)) ==
          MangaOcrResultState.empty) {
        targets.add(target);
      }
    }
    if (targets.isEmpty) {
      FushiToast.show(msg: t.manga_series_ocr_all_none);
      return;
    }
    final int queued = await _enqueueChapterOcr(targets);
    if (queued > 0 && mounted) {
      FushiToast.show(msg: t.manga_series_ocr_queued);
    }
  }

  /// 解析引擎（一次），逐章排任务（共享路径 [enqueueMangaOcrTargets]，库页卡菜单 /
  /// 多选「识别文字」走同一条）。返回排上的章数。
  Future<int> _enqueueChapterOcr(List<MangaOcrTarget> targets) async {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return 0;
    return enqueueMangaOcrTargets(
      context: context,
      appModel: appModel,
      registry: ref.read(mangaOcrJobRegistryProvider),
      targets: targets,
      enginesOverride: widget.ocrEnginesOverride,
      lensGate: widget.lensDisclosureOverride,
    );
  }

  /// 书签 = 订阅开关：开订阅时默认同时开「新章自动下载」；关订阅把两位一起关
  /// （没有订阅的自动下载没有意义，探针只看 autoDownload）。
  Future<void> _toggleSubscription() async {
    final bool subscribed = !(_entry?.subscribed ?? false);
    await _writeSubscription(subscribed: subscribed, autoDownload: subscribed);
  }

  Future<void> _toggleAutoDownload() async {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null) return;
    await _writeSubscription(
      subscribed: entry.subscribed,
      autoDownload: !entry.autoDownload,
    );
  }

  Future<void> _writeSubscription({
    required bool subscribed,
    required bool autoDownload,
  }) async {
    final OnlineMangaLibraryService? service = _service;
    final OnlineMangaLibraryEntry? entry = _entry;
    final String? bookKey = _bookKey;
    if (service == null || entry == null || bookKey == null || _busy) return;
    try {
      final OnlineMangaLibraryEntry updated = await service.setSubscription(
        bookKey: bookKey,
        entry: entry,
        subscribed: subscribed,
        autoDownload: autoDownload,
      );
      if (mounted) setState(() => _entry = updated);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.subscribe', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    }
  }

  Future<void> _load() async {
    try {
      switch (widget.target) {
        case ShelfMangaSeriesTarget(:final String bookKey):
          await _loadFromShelf(bookKey);
        case SourceMangaSeriesTarget(
          :final OnlineMangaRuntimeAdapter adapter,
          :final OnlineMangaLibraryService? service,
          :final OnlineMangaLibraryEntry seed,
          :final String? sourceLabel,
        ):
          await _loadFromSource(adapter, service, seed, sourceLabel);
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.load', error, stack);
      if (mounted) setState(() => _fatalError = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadFromShelf(String bookKey) async {
    final EpubBookRow? row = await _appModel.database.getEpubBook(bookKey);
    if (row == null) {
      throw StateError('The book is no longer in the library: $bookKey');
    }
    final OnlineMangaLibraryEntry? entry = OnlineMangaLibraryEntry.tryParse(
      row.sourceMetadata,
    );
    // 服务解析失败（平台不支持等）不该挡住离线渲染——章节列表已经在描述符里
    // 了，用户至少要能看见自己书架里有什么。
    final OnlineMangaLibraryService? service = entry == null
        ? null
        : _shelfServiceFor(entry);
    final Map<String, MangaChapterStateRow> states = await _readChapterStates(
      row,
    );
    final ReaderPosition? position = await _readLocalPosition(row, entry);
    if (!mounted) return;
    setState(() {
      _row = row;
      _entry = entry;
      _service = service;
      _adapter = service?.adapter;
      _states = states;
      _localPosition = position;
    });
    _watchScrapeDetail(row);
    _watchExtras();
    if (entry != null && service != null) {
      unawaited(_resolveSourceLabel(service.adapter, entry));
      unawaited(_refreshFromSource(silent: true));
    }
    // 本地卷没有下载任务表，[_refreshDownloadState] 在它身上第一行就返回——注册表
    // 只能在这里挂，否则「识别本卷」排上了作品页也看不见进度。
    if (entry == null) {
      _watchOcr(row.bookKey);
      _watchLocalVolume(row.bookKey);
    }
    unawaited(_refreshDownloadState());
  }

  /// 本地卷才读：在线作品的进度按章记在 `manga_chapter_states`。
  Future<ReaderPosition?> _readLocalPosition(
    EpubBookRow row,
    OnlineMangaLibraryEntry? entry,
  ) async {
    if (entry != null || row.uid.isEmpty) return null;
    return ReaderProgressStore(_appModel.database).findByBookUid(row.uid);
  }

  Future<void> _loadFromSource(
    OnlineMangaRuntimeAdapter adapter,
    OnlineMangaLibraryService? service,
    OnlineMangaLibraryEntry seed,
    String? sourceLabel,
  ) async {
    // 已经入过库就直接切成书架条目：同一部作品不该因为「从哪进来的」而显示成
    // 两种状态（在库的那份有已读标记，seed 那份没有）。
    //
    // 书架半边可能整个缺席（没有 AppModel 的树里），那时就当「不在库」处理——
    // 展示照旧，只是入库按钮不可用。
    final OnlineMangaLibraryService? shelf = service ?? _shelfServiceFor(seed);
    EpubBookRow? existing;
    if (shelf != null) {
      try {
        existing = await shelf.find(seed);
      } on Object catch (error, stack) {
        ErrorLogService.instance.log('MangaSeriesPage.find', error, stack);
      }
    }
    final OnlineMangaLibraryEntry entry = existing == null
        ? seed
        : OnlineMangaLibraryEntry.tryParse(existing.sourceMetadata) ?? seed;
    final Map<String, MangaChapterStateRow> states = existing == null
        ? const <String, MangaChapterStateRow>{}
        : await _readChapterStates(existing);
    if (!mounted) return;
    setState(() {
      _row = existing;
      _entry = entry;
      _adapter = adapter;
      _service = shelf;
      _sourceLabel = sourceLabel;
      _states = states;
    });
    unawaited(_refreshFromSource(silent: true));
    unawaited(_refreshDownloadState());
  }

  Future<Map<String, MangaChapterStateRow>> _readChapterStates(
    EpubBookRow row,
  ) async {
    if (row.uid.isEmpty) return const <String, MangaChapterStateRow>{};
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null) return const <String, MangaChapterStateRow>{};
    return appModel.database.getMangaChapterStates(row.uid);
  }

  Future<void> _resolveSourceLabel(
    OnlineMangaRuntimeAdapter adapter,
    OnlineMangaLibraryEntry entry,
  ) async {
    final String? label = await adapter.sourceLabel(entry);
    if (mounted && label != null) setState(() => _sourceLabel = label);
  }

  /// 联网刷新作品详情 + 章节列表。
  ///
  /// [silent] = 进页时的自动刷新：失败只挂提示条，不弹 toast。用户手点刷新时
  /// 反过来——他在等一个明确回应。
  Future<void> _refreshFromSource({bool silent = false}) async {
    _challengeRetry = null;
    final OnlineMangaRuntimeAdapter? adapter = _adapter;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (adapter == null || entry == null || _refreshing) return;
    if (!adapter.isSupportedOnThisPlatform) {
      if (mounted) {
        setState(
          () => _refreshError = const OnlineMangaUnavailable(
            OnlineMangaUnavailableReason.platformUnsupported,
            'This manga runtime is not available on this platform',
          ),
        );
      }
      return;
    }
    setState(() {
      _refreshing = true;
      _refreshError = null;
    });
    try {
      final String? bookKey = _bookKey;
      final OnlineMangaLibraryService? service = _service;
      if (bookKey == null || service == null) {
        // 未入库（或够不着书架）：只拉，不落库。
        final OnlineMangaRefreshResult result = await adapter.refresh(entry);
        if (!mounted) return;
        setState(() {
          _entry = entry.copyWith(
            series: result.series,
            chapters: result.chapters,
          );
          _refreshSucceeded = true;
        });
        return;
      }
      // 有 [_service] 就有 AppModel。刷新途中页面可能关掉，之后不能再碰 `ref`。
      final AppModel appModel = _appModel;
      final PrefKavitaMangaSyncStampStore stamps = _kavitaStamps(
        appModel.prefsRepo,
      );
      final int fetchedAt = DateTime.now().millisecondsSinceEpoch;
      final OnlineMangaLibraryEntry updated = await service.refreshFromSource(
        bookKey: bookKey,
        entry: entry,
      );
      final EpubBookRow? row = await service.database.getEpubBook(bookKey);
      // Kavita：服务器的逐章已读状态并进本地章进度（别的设备读过的章在这里才看得到）。
      Map<String, MangaChapterStateRow>? reconciled;
      if (row != null &&
          updated.runtime == OnlineMangaRuntimeKind.kavita &&
          await reconcileKavitaChapterStates(
                db: service.database,
                bookUid: row.uid,
                chapters: updated.chapters,
                stamps: stamps,
                fetchedAt: fetchedAt,
              ) >
              0) {
        // A bulk import of server read marks: one report, highest chapter.
        appModel.reportPagedBookTrackingProgress(bookKey);
        reconciled = await service.database.getMangaChapterStates(row.uid);
      }
      // Kavita 对账隔着几次 await：期间订阅开关可能已落库并 setState，拿对账前读的
      // 行去 setState 会把页面上的订阅位显示回旧值。重读一次，与下面的 setState 之间
      // 不再隔 await（gap-mangamisc-1）。
      final EpubBookRow? latest =
          row != null && updated.runtime == OnlineMangaRuntimeKind.kavita
          ? await service.database.getEpubBook(bookKey)
          : row;
      if (!mounted) return;
      setState(() {
        // 取库里的最新描述符：刷新在飞时别的写方（订阅开关）可能后于本次落库。
        _entry = latest == null
            ? updated
            : OnlineMangaLibraryEntry.tryParse(latest.sourceMetadata) ??
                  updated;
        if (latest != null) _row = latest;
        if (reconciled != null) _states = reconciled;
        _refreshSucceeded = true;
      });
    } on OnlineMangaUnavailable catch (error, stack) {
      // 这条**才是**在线漫画的主流失败路径：adapter 已经把 Mihon/Aidoku 的运行时
      // 与网络异常全包成了 OnlineMangaUnavailable，兜底的 `on Object` 基本收不到
      // 东西。不在这里记，用户报「漫画刷不出来」时事后捞日志就是空的。
      ErrorLogService.instance.log(
        'MangaSeriesPage.refresh[${error.reason.name}]',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() => _refreshError = error);
      // 手点刷新才补 toast：提示条可能早已挂着，没有 toast 等于点了没反应。
      if (!silent) {
        FushiToast.show(
          msg: _loadErrorText(error),
          severity: ToastSeverity.error,
        );
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.refresh', error, stack);
      if (!mounted) return;
      final OnlineMangaUnavailable wrapped = OnlineMangaUnavailable(
        OnlineMangaUnavailableReason.runtimeFailure,
        onlineMangaFailureText(error),
        cause: error,
      );
      setState(() => _refreshError = wrapped);
      if (!silent) {
        FushiToast.show(
          msg: wrapped.userMessage,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _addToLibrary() {
    final Future<void>? adding = _addingToLibrary;
    if (adding != null) return adding;
    final OnlineMangaLibraryService? service = _service;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (service == null || entry == null || _busy || _row != null) {
      return Future<void>.value();
    }
    setState(() => _busy = true);
    return _addingToLibrary = _runAddToLibrary(service, entry);
  }

  Future<void> _runAddToLibrary(
    OnlineMangaLibraryService service,
    OnlineMangaLibraryEntry entry,
  ) async {
    try {
      final EpubBookRow row = await service.add(entry);
      if (!mounted) return;
      setState(() {
        _row = row;
        _entry = OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) ?? entry;
      });
      unawaited(_refreshDownloadState());
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.add', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    } finally {
      _addingToLibrary = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 移出书架 = 删这本书（DB 行 + 章节状态 + 下载任务行，`deleteEpubBook` 一个
  /// 事务级联）。确认框里「保留已下载章节」默认勾上：章节目录留在下载根、写好
  /// 书架侧车，之后可在下载页「重新入库」原样找回（bookKey / uid 不变，旧卡片的
  /// 来源随之重新连上）；取消勾选才连目录一起删。与书架长按删除同一条路径。
  ///
  /// 删完页面**不关**、退回「未入库」态：条目本身（作品 + 章节列表）还在手上，
  /// 用户可以立刻重新加入或换源；关页面反而把他丢回不知道哪一层的列表。
  Future<void> _removeFromLibrary() async {
    final EpubBookRow? row = _row;
    final OnlineMangaLibraryEntry? entry = _entry;
    final AppModel? appModel = _appModelOrNull;
    if (row == null || entry == null || appModel == null || _busy) return;
    final DeleteDecision? decision = await _confirmRemoveFromLibrary(appModel);
    if (decision == null || !mounted) return;
    setState(() => _busy = true);
    try {
      // 先停引用再销毁实体：正在识别 / 下载这本书的任务还握着目录句柄。OCR 连排队
      // 的一起放弃；下载用 remove（等正在飞的那个真停）而不是 cancel（只置标志
      // 就返回，worker 还在往目录里写页，随后的目录删除会撞 errno 32 留孤儿）。
      // 任务行随后由 deleteEpubBook 级联删，这里删掉也无妨。
      await _cancelOcr();
      final MangaDownloadService downloads = appModel.mangaDownloadService;
      final Map<String, MangaDownloadJobRow> jobs = await downloads.jobsForBook(
        row.bookKey,
      );
      for (final MangaDownloadJobRow job in jobs.values) {
        if (isMangaDownloadJobUnfinished(job.status)) {
          await downloads.remove(job.jobId);
        }
      }
      final DeleteBookResult result = await ReaderFushiSource.instance
          .deleteBook(
            db: appModel.database,
            bookKey: row.bookKey,
            thumbnailsDirectory: appModel.thumbnailsDirectory,
            scope: decision.scope,
            deleteStatistics: decision.deleteStatistics,
            keepDownloadedFiles: decision.keepDownloadedFiles,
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
        _row = null;
        _states = const <String, MangaChapterStateRow>{};
        _downloaded = const <String>{};
        _jobs = const <String, MangaDownloadJobRow>{};
        _downloadVerdicts.clear();
        // 丢掉三样只属于「在库」的状态：当前章、订阅、自动下载。
        _entry = entry.copyWith(
          clearCurrentChapter: true,
          subscribed: false,
          autoDownload: false,
        );
      });
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MangaSeriesPage.remove', error, stack);
      if (mounted) {
        FushiToast.show(
          msg: onlineMangaFailureText(error),
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 与书架长按删除同一个确认框（[confirmRemoveOnlineWorkFromShelf]）。
  Future<DeleteDecision?> _confirmRemoveFromLibrary(AppModel appModel) =>
      confirmRemoveOnlineWorkFromShelf(
        context: context,
        appModel: appModel,
        title: t.manga_series_remove_from_bookshelf,
        message: t.manga_series_remove_confirm,
        statisticsSubtitle: t.delete_statistics_manga_desc,
        keepDownloadsSubtitle: t.delete_keep_downloads_desc,
      );

  /// 「继续阅读」落到哪一章。
  int get _resumeIndex {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null) return -1;
    return OnlineMangaLibraryService.resumeChapterIndex(
      entry,
      _states,
      target: MangaResumeTargetKey.fromKey(
        _appModelOrNull?.prefsRepo.mangaResumeTarget ??
            kMangaResumeTargetDefault,
      ),
    );
  }

  /// 点章节：开读——已下载从磁盘读，未下载在线直读（2026-09-26 用户撤回设计稿
  /// 2026-09-12 §1.1「先下载再读」；下载入口不变，走章节行溢出菜单 / 下载全部）。
  /// 未入库的先入库——进度、已读标记、下载任务都按 bookKey 记，没有行就无处可落。
  Future<void> _openChapterAt(int index) async {
    final OnlineMangaLibraryService? service = _service;
    OnlineMangaLibraryEntry? entry = _entry;
    if (service == null || entry == null || _busy) return;
    if (index < 0 || index >= entry.chapters.length) return;
    setState(() => _busy = true);
    try {
      String? bookKey = _bookKey;
      if (bookKey == null) {
        // 从源里直接点章：先入库再读，否则进度、已读标记、断点续读全都无处可落。
        final EpubBookRow row = await service.add(entry);
        entry = OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) ?? entry;
        bookKey = row.bookKey;
        if (!mounted) return;
        setState(() {
          _row = row;
          _entry = entry;
        });
      }
      final OnlineMangaChapter chapter = entry.chapters[index];
      final String bookDir = await _resolveBookDir(bookKey);
      // 未下载的章也直接开读：阅读器按同一判据分流，已下载从磁盘读、未下载在线
      // 直读（2026-09-26 用户撤回设计稿 §1.1）。锁章（源标了要登录 / 购买）照旧
      // 先问：弹窗的出口是「仍然下载」/「登录」，选下载就入队、不开读。
      if (chapter.locked && !await isChapterDownloaded(bookDir, chapter.key)) {
        if (await _promptLockedChapter(chapter)) {
          await _enqueueChapter(chapter);
        }
        return;
      }
      // 按 key 选章、按写回后的章表重算下标（gap-mangamisc-1）：页面手上的章表
      // 可能比库里旧（刷新刚落库），旧下标交给阅读器会开错章。
      final OnlineMangaLibraryEntry selected = await service.selectChapter(
        bookKey: bookKey,
        entry: entry,
        chapterKey: chapter.key,
      );
      if (!mounted) return;
      setState(() => _entry = selected);
      await _openReader(
        bookKey,
        chapterIndex: selected.currentChapterIndex ?? index,
      );
      // 从阅读器回来必须重读：读了哪些页、哪章读完了全在阅读器里写的库。
      await _reloadAfterReading();
    } on OnlineMangaUnavailable catch (error, stack) {
      // 同 refresh：开章失败绝大多数落在这一支。先挂好重试态（错误卡上的「重试」
      // 重开这一章），再走与阅读器同一个失败呈现（记日志带原因 + 提示）。
      if (mounted) {
        _challengeRetry = () => _openChapterAt(index);
        setState(() => _refreshError = error);
      }
      reportMangaChapterNavigationFailure(
        'openChapter[${error.reason.name}]',
        error,
        stack,
        mounted: mounted,
        source: 'MangaSeriesPage',
      );
    } on Exception catch (error, stack) {
      // 章已不在章表（OnlineMangaChapterNotListed）等：与阅读器的选章 / 换章同一种呈现。
      reportMangaChapterNavigationFailure(
        'openChapter',
        error,
        stack,
        mounted: mounted,
        source: 'MangaSeriesPage',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 主按钮该不该是「重读」、从头开：读完了，且保存位置还停在末尾（重读到一半的卷接着
  /// 读，见 [readingRestartsOnOpen]）。漫画按双页展开的一屏算末尾。
  bool get _localRestarts {
    final EpubBookRow? row = _row;
    if (row == null) return false;
    final ReaderPosition? position = _localPosition;
    return readingRestartsOnOpen(
      completed: row.completedAt != null,
      position: position == null ? 0 : position.sectionIndex + 1,
      duration: row.chapterCount,
      lastScreenUnits: 2,
    );
  }

  /// [page]：点名的起始页（0 起）；没点名时「重读」（[_localRestarts]）从第一页开。
  Future<void> _openLocalBook({int? page}) async {
    final String? bookKey = _bookKey;
    if (bookKey == null) return;
    await _openReader(
      bookKey,
      initialPage: page ?? (_localRestarts ? 0 : null),
    );
    await _reloadAfterReading();
  }

  /// 开阅读器。
  ///
  /// **必须走 `openMedia`**，不能自己 `Navigator.push` 一个 `MangaFushiPage`：
  /// 沉浸模式、wakelock、audio handler 预热、`_currentMediaSource`、历史记账
  /// 全在 `openMedia` 里。v88 前书架是直接 `openMedia` 开阅读器的，作品页插在
  /// 中间后，这些副作用必须原样跟着阅读器走，否则漫画会静默丢掉一整套会话行为。
  ///
  /// `MangaFushiSource.buildLaunchPage` 仍然返回阅读器（不是作品页），所以这里
  /// 不会自我递归。
  /// [chapterIndex]：在线漫画点名要开的章，显式交给阅读器（不点名时阅读器按「重新
  /// 打开位置」偏好自己选章，那是首页「继续」等直接开书的语义）。
  Future<void> _openReader(
    String bookKey, {
    int? chapterIndex,
    int? initialPage,
  }) async {
    MediaItem? item = switch (widget.target) {
      ShelfMangaSeriesTarget(:final MediaItem? item) => item,
      SourceMangaSeriesTarget() => null,
    };
    item ??= await ReaderFushiSource.instance.mediaItemForBookKey(bookKey);
    if (!mounted) return;
    if (item == null) {
      // 条目刚入库、MediaItem 还建不出来（不该发生）：退回直接开阅读器，
      // 宁可少一层会话副作用，也不能让「点了没反应」。
      await Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) => FushiAppUiScaleNeutralizer(
            child: MangaFushiPage(
              item: null,
              bookKey: bookKey,
              initialChapterIndex: chapterIndex,
              initialPage: initialPage,
            ),
          ),
        ),
      );
      return;
    }
    final MediaItem launchItem = item;
    await _appModel.openMedia(
      ref: ref,
      mediaSource: MangaFushiSource.instance,
      item: launchItem,
      launchPageBuilder: () => MangaFushiSource.instance.buildChapterLaunchPage(
        item: launchItem,
        chapterIndex: chapterIndex,
        initialPage: initialPage,
      ),
    );
  }

  Future<void> _reloadAfterReading() async {
    final String? bookKey = _bookKey;
    if (bookKey == null || !mounted) return;
    final EpubBookRow? row = await _appModel.database.getEpubBook(bookKey);
    if (row == null || !mounted) return;
    final OnlineMangaLibraryEntry? entry =
        OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) ?? _entry;
    final Map<String, MangaChapterStateRow> states = await _readChapterStates(
      row,
    );
    final ReaderPosition? position = await _readLocalPosition(row, entry);
    if (!mounted) return;
    setState(() {
      _row = row;
      _entry = entry;
      _states = states;
      _localPosition = position;
    });
    unawaited(_reloadExtras());
    // 读的过程里章目录可能被别处动过（阅读器预下载走任务表，但互联 / 外部删除
    // 不一定）：回来时做一次全量复核。
    unawaited(_refreshDownloadState(full: true));
  }

  /// 同步基线的存取，直接握着偏好仓：等服务器答复期间页面可能已经关了，那之后不能再碰 `ref`，
  /// 所以在发请求之前就建好。
  static PrefKavitaMangaSyncStampStore _kavitaStamps(
    PreferencesRepository prefs,
  ) => PrefKavitaMangaSyncStampStore(
    read: () => prefs.prefOf<String>(kKavitaMangaSyncStatePref, ''),
    write: (String value) => prefs.setPref(kKavitaMangaSyncStatePref, value),
    readUnanswered: () =>
        prefs.prefOf<String>(kKavitaMangaUnansweredPagesPref, ''),
    writeUnanswered: (String value) =>
        prefs.setPref(kKavitaMangaUnansweredPagesPref, value),
  );

  /// Kavita 条目：标一批章已读 / 未读。**本机先生效**，再尽力写回服务器。
  ///
  /// 服务器写回失败（离线 / 出错）不阻断本机标记：本机照样改，同步基线留在服务器
  /// 上次已知的页（见 [alignKavitaMangaChapterMark] 的 `serverConfirmed`），开章时
  /// 由既有的逐章同步推上去；提示用户「已在本机标记、Kavita 还没更新」。
  ///
  /// 返回 true = 已按 Kavita 规则处理完本地状态（调用方只需重载）；false = 不是
  /// Kavita 条目（或没有可同步的章），调用方走普通的本地标记。
  ///
  /// 服务器答复之前用户可能就离开了作品页：对齐本地要用的库与基线存储在这里先取好。
  Future<bool> _markKavitaChapters(
    List<OnlineMangaChapter> chapters, {
    required bool read,
  }) async {
    final OnlineMangaLibraryEntry? entry = _entry;
    final String? bookUid = _bookUid;
    if (entry == null ||
        bookUid == null ||
        !KavitaMangaSyncSession.appliesTo(entry)) {
      return false;
    }
    final AppModel appModel = _appModel;
    final FushiDatabase database = appModel.database;
    final PrefKavitaMangaSyncStampStore stamps = _kavitaStamps(
      appModel.prefsRepo,
    );
    final int? seriesId = int.tryParse(entry.series.key);
    KavitaServerConfig? server;
    for (final KavitaServerConfig s in appModel.prefsRepo.kavitaServers) {
      if (s.id == entry.sourceId) server = s;
    }
    final List<OnlineMangaChapter> targets = <OnlineMangaChapter>[
      for (final OnlineMangaChapter c in chapters)
        if (int.tryParse(c.key) != null) c,
    ];
    if (targets.isEmpty) return false;
    // 整批一次对齐（一个事务、同一时间戳，gap-mangamisc-2）。
    Future<Map<int, int>> align({required bool confirmed}) async {
      final Map<String, int> agreed = await alignKavitaMangaChapterMarks(
        db: database,
        stamps: stamps,
        bookUid: bookUid,
        chapters: <KavitaChapterMarkTarget>[
          for (final OnlineMangaChapter c in targets)
            (
              chapterKey: c.key,
              totalPages: _asPages(c.raw['pages']),
              knownServerPage: _knownServerPage(c),
            ),
        ],
        read: read,
        serverConfirmed: confirmed,
      );
      return agreed.map(
        (String key, int page) => MapEntry<int, int>(int.parse(key), page),
      );
    }

    bool confirmed = false;
    if (seriesId == null || server == null || !server.isUsable) {
      await align(confirmed: false);
    } else {
      final KavitaMarkFailure? failure = await markKavitaChapters(
        api: KavitaApiRegistry.instance.apiFor(server),
        seriesId: seriesId,
        chapterIds: <int>[for (final c in targets) int.parse(c.key)],
        read: read,
        align: align,
      );
      if (failure != null) {
        ErrorLogService.instance.log(
          'MangaSeriesPage.kavitaMark',
          failure.error,
          failure.stack,
        );
      }
      confirmed = failure == null;
    }
    if (!confirmed && mounted) {
      FushiToast.show(
        msg: t.kavita_manga_mark_saved_locally,
        severity: ToastSeverity.warning,
      );
    }
    return true;
  }

  /// 作品页最近一次从服务器取到的这一章进度页（`raw` 里刷新时存的 `pages` /
  /// `pagesRead`）；不知道时 null。读完 = 最后一页，与 [reconcileKavitaChapterStates]
  /// 同口径。
  static int? _knownServerPage(OnlineMangaChapter chapter) {
    final int pages = _asPages(chapter.raw['pages']);
    final Object? rawRead = chapter.raw['pagesRead'];
    if (rawRead == null) return null;
    return kavitaPageIndex(_asPages(rawRead), totalPages: pages);
  }

  static int _asPages(Object? v) => switch (v) {
    final num n => n.toInt(),
    final String s => int.tryParse(s) ?? 0,
    _ => 0,
  };

  Future<void> _toggleChapterRead(OnlineMangaChapter chapter) async {
    final MangaChapterStateRow? state = _states[chapter.key];
    await _setChaptersRead(<OnlineMangaChapter>[
      chapter,
    ], read: state?.readAt == null);
  }

  /// 把 [chapters] 一起标为已读 / 未读（单章菜单与多选底栏共用）。Kavita 条目
  /// 走 [_markKavitaChapters]（本机先生效再写回服务器）。
  Future<void> _setChaptersRead(
    List<OnlineMangaChapter> chapters, {
    required bool read,
  }) async {
    final String? bookUid = _bookUid;
    if (bookUid == null || chapters.isEmpty) return;
    final AppModel appModel = _appModel; // 标记途中页面可能关掉。
    if (await _markKavitaChapters(chapters, read: read)) {
      // Kavita：本地状态已由 alignKavitaMangaChapterMarks 写好（含页与基线）。
      _reportTracking(appModel);
      await _reloadChapterStates();
      return;
    }
    final List<String> keys = <String>[
      for (final OnlineMangaChapter c in chapters) c.key,
    ];
    // 每种书一条写路径：章节式作品写章状态，单章作品（互联单卷）那一章是书级进度，
    // 由章状态仓按形态转交书级进度仓（开着的阅读器都收得到落地）。
    final MangaChapterWriteResult marked = await MangaProgressStore(
      appModel.database,
    ).markChaptersRead(bookUid: bookUid, chapterKeys: keys, read: read);
    // 书在标记期间被删了：什么都没写，也没有进度可报。
    if (marked is MangaBookGone) return;
    _reportTracking(appModel);
    await _reloadChapterStates();
  }

  /// Chapters were marked read / unread here (or by a Kavita refresh). Unread
  /// never lowers tracker progress; tracking works that out itself.
  ///
  /// [appModel] 由调用方在标记之前取好。
  void _reportTracking(AppModel appModel) {
    final String? bookKey = _bookKey;
    if (bookKey != null) appModel.reportPagedBookTrackingProgress(bookKey);
  }

  // ── 章节多选 ────────────────────────────────────────────────────────

  bool get _selecting => _selection.active;

  /// 多选只对在库作品开放：标已读要 bookUid，识别要 bookKey。
  bool get _selectionAvailable => _bookUid != null && _entry != null;

  void _exitSelection() => setState(_selection.exit);

  /// 长按 / 右键一行：没在多选态就进入并选中这一章，已在多选态就切换它。
  void _onChapterSelectGesture(OnlineMangaChapter chapter) {
    setState(() => _selection.enterWith(SelectionSlot.loose(chapter.key)));
  }

  /// 点一行：多选态 = 切换（Shift = 区间扩选）；桌面 Ctrl / ⌘ / Shift 点击 =
  /// 直接进多选；否则开读。
  void _onChapterTap(BuildContext context, OnlineMangaChapter chapter) {
    if (_selecting) {
      setState(
        () => _selection.applyTap(
          SelectionSlot.loose(chapter.key),
          selectionTapKind(),
        ),
      );
      return;
    }
    if (_selectionAvailable && selectionEntryModifierPressed(context)) {
      _onChapterSelectGesture(chapter);
      return;
    }
    final int index = _entry?.indexOfChapterKey(chapter.key) ?? -1;
    if (index >= 0) unawaited(_openChapterAt(index));
  }

  /// 当前选中且可见的章，按源顺序（新→旧）。
  List<OnlineMangaChapter> get _selectedChapters {
    final Set<String> keys = _selection.looseKeys;
    return <OnlineMangaChapter>[
      for (final OnlineMangaChapter c
          in _entry?.chapters ?? const <OnlineMangaChapter>[])
        if (keys.contains(c.key)) c,
    ];
  }

  void _selectAllChapters() => setState(
    () => _selection.selectAll(
      loose: _selection.visibleLooseKeys,
      collections: const <int>[],
    ),
  );

  Future<void> _markSelectedRead({required bool read}) async {
    final List<OnlineMangaChapter> targets = _selectedChapters;
    setState(_selection.exit);
    await _setChaptersRead(targets, read: read);
  }

  /// 识别所选：旧→新排队（与「识别全部已下载」同序）。没有一章可识别（都没
  /// 下载 / 都已在排队）时留在多选态并提示。
  Future<void> _ocrSelected() async {
    final List<OnlineMangaChapter> targets = _selectedChapters.reversed.toList(
      growable: false,
    );
    final bool any = await _ocrChapters(targets);
    if (!mounted) return;
    if (!any) {
      FushiToast.show(msg: t.manga_chapter_selection_ocr_none);
      return;
    }
    setState(_selection.exit);
  }

  /// 多选态底栏：已选数 + 全选 / 下载 / 识别 / 标已读 / 标未读 / 退出。底部动作条纯
  /// 图标（文字进 tooltip 与无障碍名称），走共享 [FushiBottomActionBar]（MD3
  /// 贴底 surfaceContainer 条 / Apple 悬浮玻璃面）；进出带尺寸 + 淡入动效。
  Widget _buildSelectionBar(BuildContext context) {
    final bool empty = _selection.isEmpty;
    final Widget bar = FushiBottomActionBar(
      key: const ValueKey<String>('manga_chapter_selection_bar'),
      leading: Text(
        t.manga_chapter_selection_count(n: _selection.length),
        key: const ValueKey<String>('manga_chapter_selection_count'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: <Widget>[
        FushiIconButtonControl(
          key: const ValueKey<String>('manga_chapter_selection_all'),
          tooltip: t.manga_chapter_selection_select_all,
          onPressed: _selectAllChapters,
          icon: const FushiIcon(FushiIcons.selectAll),
        ),
        if (_bookKey != null && _downloadsAllowed)
          FushiIconButtonControl(
            key: const ValueKey<String>('manga_chapter_selection_download'),
            tooltip: t.manga_chapter_selection_download,
            onPressed: empty || _busy
                ? null
                : () => unawaited(_downloadSelected()),
            icon: const FushiIcon(FushiIcons.download),
          ),
        if (_bookKey != null)
          FushiIconButtonControl(
            key: const ValueKey<String>('manga_chapter_selection_ocr'),
            tooltip: t.manga_chapter_selection_ocr,
            onPressed: empty || _busy ? null : () => unawaited(_ocrSelected()),
            icon: const FushiIcon(FushiIcons.ocr),
          ),
        FushiIconButtonControl(
          key: const ValueKey<String>('manga_chapter_selection_read'),
          tooltip: t.manga_series_mark_read,
          onPressed: empty
              ? null
              : () => unawaited(_markSelectedRead(read: true)),
          icon: const FushiIcon(FushiIcons.visibility),
        ),
        FushiIconButtonControl(
          key: const ValueKey<String>('manga_chapter_selection_unread'),
          tooltip: t.manga_series_mark_unread,
          onPressed: empty
              ? null
              : () => unawaited(_markSelectedRead(read: false)),
          icon: const FushiIcon(FushiIcons.visibilityOff),
        ),
        FushiIconButtonControl(
          key: const ValueKey<String>('manga_chapter_selection_exit'),
          tooltip: t.manga_chapter_selection_exit,
          onPressed: _exitSelection,
          icon: const FushiIcon(FushiIcons.close),
        ),
      ],
    );
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          SizeTransition(
            sizeFactor: animation,
            axisAlignment: -1,
            child: FadeTransition(opacity: animation, child: child),
          ),
      child: _selecting ? bar : const SizedBox.shrink(),
    );
  }

  /// 标记「这一章及更早的全部」为已读。
  ///
  /// 「更早」= 列表里**它之后**的所有章：源按新→旧返回，所以下标越大越旧。
  Future<void> _markUpToRead(OnlineMangaChapter chapter) async {
    final String? bookUid = _bookUid;
    final OnlineMangaLibraryEntry? entry = _entry;
    if (bookUid == null || entry == null) return;
    final int index = entry.indexOfChapterKey(chapter.key);
    if (index < 0) return;
    final List<OnlineMangaChapter> targets = entry.chapters.sublist(index);
    final AppModel appModel = _appModel; // 标记途中页面可能关掉。
    if (await _markKavitaChapters(targets, read: true)) {
      _reportTracking(appModel);
      await _reloadChapterStates();
      return;
    }
    final MangaChapterWriteResult marked =
        await MangaProgressStore(appModel.database).markChaptersRead(
          bookUid: bookUid,
          chapterKeys: <String>[for (final c in targets) c.key],
          read: true,
        );
    if (marked is MangaBookGone) return;
    _reportTracking(appModel);
    await _reloadChapterStates();
  }

  Future<void> _reloadChapterStates() async {
    final EpubBookRow? row = _row;
    if (row == null || !mounted) return;
    final Map<String, MangaChapterStateRow> states = await _readChapterStates(
      row,
    );
    if (mounted) setState(() => _states = states);
  }

  // ── 渲染 ────────────────────────────────────────────────────────────

  /// M3E 作品详情骨架（2026-10，与视频系列 / 在线作品页同一套
  /// `media_detail_kit.dart`）：AppBar 只留标题；原 AppBar 上的动作挪进 hero 的
  /// 主操作按钮组——登录 / 订阅是常驻的图标次按钮（BUG-2497：登录入口要直接
  /// 可见），在网站打开 / 刷新 / 自动下载 / OCR 进「⋯」。各动作的 ValueKey 原样
  /// 带到新组件上。
  @override
  Widget build(BuildContext context) {
    final String title = _displayTitle;
    // 正文铺到悬浮页头底下（脚手架默认 extendBodyBehindHeader）：封面模糊背景
    // 一直画到窗口顶端，页头只是胶囊。
    // 多选态下返回键 / Esc 先退出多选，不直接离开作品页。
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && _selecting) _exitSelection();
      },
      // 未入库的作品没有落盘封面：源封面由取图组件报上来取色（[WorkCoverLoaded]）。
      child: WorkCoverImageBuilder(
        builder: (BuildContext context, ImageProvider? remote) {
          final ImageProvider? cover = _coverImageProvider() ?? remote;
          return WorkDetailScaffold(
            title: title,
            coverImage: cover,
            bottomNavigationBar: _buildSelectionBar(context),
            child: _buildBody(context, cover),
          );
        },
      ),
    );
  }

  /// hero 标题上方的来源名（本地卷 / 源名 / 扩展包名）。
  String? _subtitle() {
    if (_isLocal) return t.manga_series_local_volume;
    final String? label = _sourceLabel;
    if (label != null && label.isNotEmpty) return label;
    return _entry?.extensionPackage;
  }

  /// 页面上是不是一点内容都没有。
  ///
  /// 未入库 + 一章都没拉到 = 这次是**加载**失败，不是刷新失败。两者要给完全不同
  /// 的界面：有内容时失败只挂一条不遮挡的横幅；什么都没有时必须把真实原因、
  /// 诊断入口和重试摆出来，否则用户只看到一页空白（BUG-1767 的原始症状就是
  /// 「只渲染一行光秃的异常文本，既没重试也拿不到堆栈」）。
  bool get _hasNothingToShow =>
      _row == null && (_entry?.chapters.isEmpty ?? true);

  Widget _buildBody(BuildContext context, ImageProvider? cover) {
    if (_loading) return const MediaDetailSkeleton();
    final Object? fatal = _fatalError;
    // 页头浮在正文上（extendBodyBehindHeader）：错误态自己让开页头。
    if (fatal != null) {
      return SafeArea(bottom: false, child: _buildFatalError(context, fatal));
    }
    final OnlineMangaUnavailable? loadError = _refreshError;
    if (loadError != null && _hasNothingToShow) {
      return SafeArea(
        bottom: false,
        child: _buildLoadError(context, loadError),
      );
    }
    // 与小说详情页同一套版式（[BookDetailLayout]）；墨水屏也走它，只是不按封面换色。
    return FushiEntranceScope(
      child: MangaChapterFastScrollbar(
        controller: _scroll,
        notificationPredicate: _isBodyScroll,
        child: Builder(
          builder: (BuildContext context) => _buildDetail(context, cover),
        ),
      ),
    );
  }

  Widget _buildDetail(BuildContext context, ImageProvider? cover) {
    final OnlineMangaSeries? series = _entry?.series;
    final OnlineMangaUnavailable? refreshError = _refreshError;
    final ItemScrapeDetailView view = _scrapeView;
    final EpubBookRow? row = _row;
    final BookDetailExtras extras = _extras;
    final BookReadingStats? stats = extras.stats;
    final Widget? ocrBanner = _buildOcrBanner(context);
    final ({String title, num? volume, List<String> editions}) name = _isLocal
        ? splitBookDetailTitle(_displayTitle)
        : (title: _displayTitle, volume: null, editions: const <String>[]);
    final num? volume = name.volume;
    final Future<void> Function()? scrape = _scrapeCallback;
    final String? origin = _subtitle();
    final String? author = view.author;
    final String? workStatus = _workStatus;
    final String? language = _sourceLanguage;
    final Widget? facts = view.factsSection(
      origin: _isLocal || origin == null || origin.isEmpty ? null : origin,
      extra: <(String, String)>[
        if (_isLocal && row != null)
          (t.book_detail_length, t.book_detail_page_count(n: row.chapterCount)),
        ?extras.librarySource?.fact,
        if (!_isLocal) ...<(String, String)>[
          if (author != null) (t.book_edit_author, author),
          if (workStatus != null) (t.browse_rail_status, workStatus),
          if (language != null) (t.mihon_extension_language_filter, language),
        ],
      ],
    );
    final BookReadPages? readPages = _isLocal ? extras.readPages : null;
    final String? bookKey = _bookKey;
    return BookDetailLayout(
      controller: _scroll,
      title: name.title,
      originalTitle: view.originalTitle,
      subtitle: <String>[
        if (volume != null) t.book_detail_volume_number(n: volume),
        if (_isLocal) ?view.author,
      ].join(' · '),
      meta: <BookDetailMeta>[
        if (!_isLocal && author != null) BookDetailMeta(author),
        if (workStatus != null) BookDetailMeta(workStatus),
        ...view.metaFacts(genreLimit: 0),
        for (final String edition in name.editions) BookDetailMeta(edition),
        // 在线作品的来源在右栏资料里。
        if (_isLocal && origin != null && origin.isNotEmpty)
          BookDetailMeta(origin),
        for (final MediaDetailChip chip in _statusChips())
          BookDetailMeta(chip.label, icon: chip.icon, key: chip.key),
        for (final String genre in _genreLabels(view)) BookDetailMeta(genre),
      ],
      backdrop: view.backdrop,
      coverImage: cover,
      cover: _buildCover(context),
      primaryAction: _buildPrimaryAction(),
      progress: _isLocal ? _localProgress(context) : null,
      actions: _buildActions(view),
      actionsKey: const ValueKey<String>('online_work_actions'),
      synopsis: view.summary ?? series?.description,
      synopsisKey: const ValueKey<String>('online_work_description'),
      notices: <Widget>[
        if (refreshError != null) _buildRefreshBanner(context, refreshError),
        if (!_isLocal) _buildDownloadBannerSlot(context),
        ?ocrBanner,
        if (_isLocal && !view.scraped && scrape != null)
          BookDetailUnscrapedNotice(
            onScrape: _scraping || _busy
                ? null
                : () => unawaited(_scrape(scrape)),
          ),
      ],
      stats: stats == null ? null : BookDetailReadingCard(stats: stats),
      sections: <Widget>[
        if (readPages != null)
          BookDetailRecentPagesSection(
            pages: readPages,
            onOpenPage: (int page) => unawaited(_openLocalBook(page: page)),
          ),
        if (extras.series.isNotEmpty)
          BookDetailSeriesSection(
            volumes: extras.series,
            coverOf: _volumeCover,
            onOpen: _openVolume,
          ),
        if (!_isLocal) _buildChapterList(context),
        if (extras.favorites.isNotEmpty)
          BookDetailFavoritesSection(
            favorites: extras.favorites,
            onOpen: (FavoriteSentence f) =>
                FavoriteOriginNavigator.openFavoriteSentence(
                  context: context,
                  ref: ref,
                  appModel: _appModel,
                  favorite: f,
                  displayTitle: _displayTitle,
                ),
          ),
      ],
      aside: <Widget>[
        ?facts,
        ?_buildDownloadRange(),
        ?_buildUpdateSwitches(),
        // 跨模块「同一作品」（作品图谱 media_links）：只对已入库的漫画（有 bookKey）。
        if (bookKey != null)
          MediaLinksSection(
            embedded: true,
            remoteVideoSources: mediaLinkRemoteVideoSources(ref: ref),
            database: _appModel.database,
            self: (kind: MediaLinkKind.book, key: bookKey),
            onOpen: (MediaLinkEntry e) =>
                openMediaLinkEntry(context: context, ref: ref, entry: e),
            searchActionFor: (MediaLinkKind k) =>
                mediaLinkSearchAction(context: context, ref: ref, kind: k),
            onInfer: mediaLinkInferCallback(
              ref: ref,
              self: (kind: MediaLinkKind.book, key: bookKey),
            ),
          ),
      ],
      fab: _buildResumeFab(),
    );
  }

  /// 本作下载队列：出现 / 消失带尺寸 + 淡入淡出（与多选底栏同一套动效）。
  Widget _buildDownloadBannerSlot(BuildContext context) {
    final Widget? banner = _buildDownloadBanner();
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          SizeTransition(
            sizeFactor: animation,
            axisAlignment: -1,
            child: FadeTransition(opacity: animation, child: child),
          ),
      child: banner == null
          ? const SizedBox.shrink()
          : KeyedSubtree(
              key: const ValueKey<String>('manga_series_download_banner_slot'),
              child: banner,
            ),
    );
  }

  /// 本地卷的进度：读到哪一页、还要多久。
  BookDetailProgress _localProgress(BuildContext context) {
    final EpubBookRow? row = _row;
    final ReaderPosition? position = _localPosition;
    final int total = row?.chapterCount ?? 0;
    final Duration? remaining = _extras.remaining;
    final String? time = remaining == null
        ? null
        : formatStudyGoalDuration(remaining.inMilliseconds, roundUp: true);
    final DateTime? completedAt = row?.completedAt;
    if (completedAt != null && _localRestarts) {
      return BookDetailProgress(
        value: 1,
        label: t.media_detail_status_completed,
        trailing: MaterialLocalizations.of(
          context,
        ).formatShortMonthDay(completedAt),
      );
    }
    if (position == null) {
      return BookDetailProgress(
        value: 0,
        label: t.book_detail_not_started,
        trailing: time == null ? null : t.book_detail_time_needed(time: time),
      );
    }
    final int page = position.sectionIndex + 1;
    return BookDetailProgress(
      value: total > 0 ? page / total : 0,
      label: total > 0
          ? t.book_detail_progress_page(page: page, total: total)
          : t.book_detail_page_number(n: page),
      trailing: time == null ? null : t.book_detail_time_left(time: time),
    );
  }

  /// 源给的连载状态；只有 Mihon 描述符带。
  String? get _workStatus {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (entry == null || entry.runtime != OnlineMangaRuntimeKind.mihon) {
      return null;
    }
    return extensionWorkStatusLabel(
      extensionJsonInt(entry.series.raw['status']),
    );
  }

  /// 源的内容语言；源不分语言（`all`）时为 null。
  String? get _sourceLanguage {
    final OnlineMangaLibraryEntry? entry = _entry;
    final String? language = switch (_adapter) {
      OnlineMangaLanguageScoped(:final languageScope) when entry != null =>
        languageScope(entry)?.language,
      _ => null,
    };
    return language == null || language.isEmpty
        ? null
        : onlineSourceLanguageLabel(language);
  }

  /// 右栏「下载范围」：已下载、在队列里、锁定的章不算进数量（反正不会下）。
  Widget? _buildDownloadRange() {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (_isLocal || entry == null || _service == null || !_downloadsAllowed) {
      return null;
    }
    List<OnlineMangaChapter> pick(
      Iterable<OnlineMangaChapter> chapters, {
      bool unread = true,
    }) => <OnlineMangaChapter>[
      for (final OnlineMangaChapter c in chapters)
        if (!c.locked &&
            !_downloaded.contains(c.key) &&
            !_isChapterPending(c) &&
            !(unread && _states[c.key]?.readAt != null))
          c,
    ];
    // 源按新 → 旧给；下载从旧到新排。
    final List<OnlineMangaChapter> ordered = entry.chapters.reversed.toList(
      growable: false,
    );
    final int resume = _resumeIndex;
    final List<WorkDownloadRange<OnlineMangaChapter>> ranges =
        <WorkDownloadRange<OnlineMangaChapter>>[
          WorkDownloadRange<OnlineMangaChapter>(
            id: 'all',
            label: t.online_work_range_all,
            items: pick(ordered, unread: false),
          ),
          WorkDownloadRange<OnlineMangaChapter>(
            id: 'unread',
            label: t.online_work_range_unread_manga,
            items: pick(ordered),
          ),
          WorkDownloadRange<OnlineMangaChapter>(
            id: 'next',
            label: t.online_work_range_next_manga(n: _kNextChapters),
            items: pick(
              resume < 0
                  ? ordered
                  : ordered.skip(entry.chapters.length - 1 - resume),
            ).take(_kNextChapters).toList(growable: false),
          ),
        ];
    if (!WorkDownloadRangeSection.available(ranges)) return null;
    return WorkDownloadRangeSection<OnlineMangaChapter>(
      kind: WorkItemKind.manga,
      ranges: ranges,
      initialId: 'next',
      onDownload: _busy
          ? null
          : (List<OnlineMangaChapter> chapters) => unawaited(
              _enqueueChapterBatch(
                chapters,
                noneMessage: t.manga_series_download_all_none,
              ),
            ),
    );
  }

  /// 在线作品的两个自动开关（在库才有）。
  Widget? _buildUpdateSwitches() {
    final OnlineMangaLibraryEntry? entry = _entry;
    if (_isLocal || entry == null || _row == null) return null;
    return BookDetailSwitches(
      items:
          <
            ({Key key, String label, bool value, ValueChanged<bool>? onChanged})
          >[
            if (_service != null && entry.subscribed && _downloadsAllowed)
              (
                key: const ValueKey<String>('manga_series_auto_download'),
                label: t.manga_series_auto_download,
                value: entry.autoDownload,
                onChanged: _busy
                    ? null
                    : (_) => unawaited(_toggleAutoDownload()),
              ),
            (
              key: const ValueKey<String>('manga_series_auto_ocr_chip'),
              label: t.manga_series_auto_ocr,
              value: _appModelOrNull?.prefsRepo.mangaDownloadAutoOcr ?? false,
              onChanged: (bool on) => unawaited(_setAutoOcr(on)),
            ),
          ],
    );
  }

  File? _volumeCover(BookSeriesVolume v) =>
      ReaderFushiSource.instance.displayCoverFileForBook(
        appModel: _appModel,
        bookKey: v.bookKey,
        extractDir: v.extractDir,
        coverPath: v.coverPath,
      );

  void _openVolume(BookSeriesVolume v) {
    final ShelfMangaSeriesTarget target = switch (widget.target) {
      ShelfMangaSeriesTarget(:final siblingTarget?) =>
        siblingTarget(v.bookKey) ?? ShelfMangaSeriesTarget(v.bookKey),
      _ => ShelfMangaSeriesTarget(v.bookKey),
    };
    unawaited(
      Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          builder: (_) => MangaSeriesPage(target: target),
        ),
      ),
    );
  }

  /// 首读一次，之后收藏句一变就重读（读完回来由 [_reloadAfterReading] 重读）。
  void _watchExtras() {
    listenTo(sourceScanActivity, () {
      if (mounted && _extras.librarySource != null) setState(() {});
    }, slot: #librarySourceScan);
    ownSubscription(
      FavoriteSentenceRepository(
        _appModel.database,
      ).watchChanges().listen((_) => unawaited(_reloadExtras())),
      slot: #extrasChanges,
    );
    unawaited(_reloadExtras());
  }

  /// 重读阅读记录 / 收藏句 / 同系列 / 读过的页。读的时候又来变化就再读一轮，不并发。
  Future<void> _reloadExtras() async {
    if (_extrasLoading) {
      _extrasStale = true;
      return;
    }
    _extrasLoading = true;
    try {
      do {
        _extrasStale = false;
        final String? bookKey = _bookKey;
        final AppModel? appModel = _appModelOrNull;
        if (bookKey == null || appModel == null) return;
        try {
          final BookDetailExtras extras = await loadBookDetailExtras(
            appModel.database,
            bookKey: bookKey,
            title: _displayTitle,
          );
          if (!mounted) return;
          setState(() => _extras = extras);
        } on Exception catch (error, stack) {
          // 这一轮读失败照旧显示旧数据；期间又来过变化就再读一轮。
          ErrorLogService.instance.log('MangaSeriesPage.extras', error, stack);
        }
      } while (_extrasStale && mounted);
    } finally {
      _extrasLoading = false;
    }
  }

  /// 「跳到当前章节」：当前章在懒列表里可能还没建出来，按它在显示顺序里的下标估位。
  void _jumpToCurrentChapter() {
    final OnlineMangaLibraryEntry? entry = _entry;
    final String? currentKey = entry?.currentChapter?.key;
    if (entry == null || currentKey == null) return;
    final int index = MangaChapterList.visibleChapters(
      chapters: entry.chapters,
      states: _states,
      newestFirst: _newestFirst,
      unreadOnly: _unreadOnly,
    ).indexWhere((OnlineMangaChapter c) => c.key == currentKey);
    _chapterRows.currentState?.jumpTo(index);
  }

  /// 章节区（sliver）：刷新中顶一条波浪进度（原 AppBar 刷新钮的转圈挪进了「⋯」菜单，
  /// 进行中的反馈落在被刷新的列表上）+ 共享的 [MangaChapterList]（懒建）。
  Widget _buildChapterList(BuildContext context) {
    // 区间选 / 全选按可见顺序（排序 + 只看未读之后）；顺序变了锚点作废，底栏
    // 计数补一帧（与合集详情页同一做法）。
    final OnlineMangaLibraryEntry? entry = _entry;
    if (_selection.setVisibleOrder(
          loose: <String>[
            for (final OnlineMangaChapter c in MangaChapterList.visibleChapters(
              chapters: entry?.chapters ?? const <OnlineMangaChapter>[],
              states: _states,
              newestFirst: _newestFirst,
              unreadOnly: _unreadOnly,
            ))
              c.key,
          ],
          collections: const <int>[],
        ) &&
        _selecting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    return SliverMainAxisGroup(
      slivers: <Widget>[
        if (_refreshing)
          const SliverToBoxAdapter(
            child: Padding(
              key: ValueKey<String>('manga_series_refreshing'),
              padding: EdgeInsets.only(bottom: 8),
              child: FushiLinearProgressIndicator(),
            ),
          ),
        MangaChapterList(
          listKey: _chapterRows,
          entry: _entry,
          states: _states,
          newestFirst: _newestFirst,
          unreadOnly: _unreadOnly,
          currentChapterKey: _entry?.currentChapter?.key,
          onSortToggled: _toggleSort,
          onJumpToCurrent: _entry?.currentChapter == null
              ? null
              : _jumpToCurrentChapter,
          onUnreadOnlyToggled: () => setState(() => _unreadOnly = !_unreadOnly),
          onChapterTap: (OnlineMangaChapter chapter) =>
              _onChapterTap(context, chapter),
          selectedChapterKeys: _selecting ? _selection.looseKeys : null,
          onChapterSelectGesture: _selectionAvailable
              ? _onChapterSelectGesture
              : null,
          ocrCompletedChapterKeys: _ocrDone,
          onToggleRead: _bookUid == null
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_toggleChapterRead(chapter)),
          onMarkUpToRead: _bookUid == null
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_markUpToRead(chapter)),
          downloadedChapterKeys: _downloaded,
          jobsByChapterKey: _jobs,
          ocrRunningChapterKey: _ocrRunningChapterKey,
          ocrProgress: _ocrJob == null
              ? null
              : (
                  done: _ocrEvent?.pagesDone ?? 0,
                  total: _ocrEvent?.pagesTotal ?? 0,
                  uploading: _ocrEvent?.uploading ?? false,
                ),
          ocrQueuedChapterKeys: _ocrQueuedChapterKeys,
          languageScope: _languageScope,
          onSiblingSourceTap: (OnlineMangaSiblingSource sibling) =>
              unawaited(_openSiblingSource(sibling)),
          onDownload: _service == null || !_downloadsAllowed
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_enqueueChapter(chapter)),
          downloadEnabled: !_busy || _addingToLibrary != null,
          onRetryDownload: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_retryChapterDownload(chapter)),
          onPauseDownload: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) => unawaited(
                  _chapterJobAction(
                    chapter,
                    (MangaDownloadService d, String id) => d.pause(id),
                  ),
                ),
          onResumeDownload: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) => unawaited(
                  _chapterJobAction(
                    chapter,
                    (MangaDownloadService d, String id) => d.resume(id),
                  ),
                ),
          onCancelDownload: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) => unawaited(
                  _chapterJobAction(
                    chapter,
                    (MangaDownloadService d, String id) => d.cancel(id),
                  ),
                ),
          onDeleteDownload: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_deleteChapterDownload(chapter)),
          onRevealDownload: _bookKey == null || currentRevealHost() == null
              ? null
              : (OnlineMangaChapter chapter) =>
                    unawaited(_revealChapterDownload(chapter)),
          onOcr: _bookKey == null
              ? null
              : (OnlineMangaChapter chapter) => unawaited(_ocrChapter(chapter)),
        ),
      ],
    );
  }

  /// 切换章节排序并写回全局偏好（阅读器章节抽屉同一份）。没有 AppModel（源浏览
  /// 立起的无 ProviderScope 树）时只在本页生效。
  void _toggleSort() {
    final bool next = !_newestFirst;
    final PreferencesRepository? prefs = _prefsOrNull;
    if (prefs != null) unawaited(prefs.setMangaChapterListNewestFirst(next));
    setState(() => _localNewestFirst = next);
  }

  /// 切配置、阅读器抽屉里切换都会改它。
  void _onSortPrefChanged() {
    if (mounted) setState(() {});
  }

  /// 快速滚动条只跟正文那个滚动视图：宽屏两栏时左栏（hero）也会冒滚动通知。
  bool _isBodyScroll(ScrollNotification notification) {
    if (notification.depth != 0 || !_scroll.hasClients) return false;
    final ScrollableState? scrollable = notification.context
        ?.findAncestorStateOfType<ScrollableState>();
    return scrollable != null &&
        _scroll.positions.contains(scrollable.position);
  }

  /// 可读文案：桥接层 message 往往是 `Exception: ...` 原串，经
  /// [OnlineMangaUnavailable.userMessage] 归一（2026-10 体验优化）；原串只进
  /// 「查看详情」。
  static String _loadErrorText(OnlineMangaUnavailable error) =>
      error.userMessage;

  /// 一点内容都拉不到时的完整错误视图。
  ///
  /// 三件事缺一不可（BUG-1767 用例逐条盯着）：**原因可见**（把桥接层给的
  /// message 原样摆出来，不是一句「加载失败」）、**诊断入口**（原生堆栈和失败
  /// 阶段太长不能铺在页面上，只能进可复制对话框）、**重试真的重发请求**。
  Widget _buildLoadError(BuildContext context, OnlineMangaUnavailable error) {
    // 源被禁用 / 平台不支持时重试永远不会成功，别给一个骗人的按钮。
    final bool retryable =
        error.reason == OnlineMangaUnavailableReason.runtimeFailure;
    return SingleChildScrollView(
      child: FushiPlaceholderMessage(
        icon: FushiIcons.cloudOff,
        tone: FushiPlaceholderTone.error,
        message: t.manga_online_detail_load_failed,
        // 原始异常（含堆栈）在「查看详情」对话框里，这里给可读短句。
        detail: _loadErrorText(error),
        detailMaxLines: 6,
        action: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (retryable)
              FushiFilledButton.icon(
                key: const ValueKey<String>('manga_series_error_retry'),
                onPressed: _refreshing
                    ? null
                    : () => unawaited(_refreshFromSource()),
                icon: const FushiIcon(FushiIcons.refresh),
                label: Text(t.retry),
              ),
            _challengeAction(error),
            FushiTextButton(
              key: const ValueKey<String>('manga_series_error_details'),
              onPressed: () => unawaited(
                showErrorDetails(
                  context,
                  title: t.mihon_extension_error,
                  error: error.diagnostics,
                ),
              ),
              child: Text(t.manga_online_error_view_detail),
            ),
          ],
        ),
      ),
    );
  }

  /// 读库本身失败（条目被删 / 数据库异常）：错误占位 + 重试（重新走一遍
  /// [_load]，不是只刷新源）。
  Widget _buildFatalError(BuildContext context, Object error) =>
      SingleChildScrollView(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.error,
          tone: FushiPlaceholderTone.error,
          message: t.manga_online_detail_load_failed,
          detail: onlineMangaFailureText(error),
          detailMaxLines: 6,
          action: FushiFilledButton.icon(
            key: const ValueKey<String>('manga_series_fatal_retry'),
            onPressed: _retryLoad,
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
        ),
      );

  void _retryLoad() {
    setState(() {
      _fatalError = null;
      _loading = true;
    });
    unawaited(_load());
  }

  /// 刷新失败提示条（hero 简介下方，不遮挡章节）。
  ///
  /// 按 [OnlineMangaUnavailableReason] 分流是有意义的：源被禁用和网络抽风给的
  /// 出路完全不同，把两者都渲染成「加载失败 + 重试」会让用户对着一个永远不会
  /// 成功的按钮反复点。按钮另起一行 Wrap：两栏左栏只有 400 宽，与文案并排必溢出。
  Widget _buildRefreshBanner(
    BuildContext context,
    OnlineMangaUnavailable error,
  ) {
    final ThemeData theme = Theme.of(context);
    final (String text, bool retryable) = switch (error.reason) {
      OnlineMangaUnavailableReason.sourceDisabled => (
        t.manga_series_source_disabled,
        false,
      ),
      OnlineMangaUnavailableReason.platformUnsupported => (
        t.manga_series_platform_unsupported,
        false,
      ),
      OnlineMangaUnavailableReason.runtimeFailure => (
        t.manga_series_refresh_failed,
        true,
      ),
    };
    return FushiCard(
      key: const ValueKey<String>('manga_series_refresh_banner'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              FushiIcon(FushiIcons.cloudOff, color: theme.colorScheme.error),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(text, style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 2),
                    Text(
                      t.manga_series_offline_hint,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: <Widget>[
              if (retryable)
                FushiTextButton(
                  onPressed: _refreshing
                      ? null
                      : () => unawaited(_refreshFromSource()),
                  child: Text(t.retry),
                ),
              _challengeAction(error),
              FushiTextButton(
                key: const ValueKey<String>('manga_series_error_details'),
                onPressed: () => unawaited(
                  showErrorDetails(
                    context,
                    title: t.manga_online_detail_load_failed,
                    error: '${error.reason}\n\n${error.message}',
                  ),
                ),
                child: Text(t.manga_online_error_view_detail),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 书名下事实行里的状态：已在书架、外部来源提示。
  List<MediaDetailChip> _statusChips() => <MediaDetailChip>[
    if (_row != null && !_isLocal)
      MediaDetailChip(
        t.video_discovery_in_library,
        icon: FushiIcons.check,
        key: const ValueKey<String>('manga_series_in_library_chip'),
      ),
    // 扩展源的作品来自第三方站点（10-09 所有者「外部来源」提示）；互联对端
    // 是用户自己的设备，本地卷没有在线来源，都不标。
    if (_entry case final OnlineMangaLibraryEntry entry
        when entry.runtime != OnlineMangaRuntimeKind.interconnect &&
            entry.runtime != OnlineMangaRuntimeKind.kavita)
      ...extensionSourceDetailChips(),
  ];

  /// 本地已落盘封面的路径；未入库 / 无封面为 null。
  String? _localCoverPath() {
    final EpubBookRow? row = _row;
    if (row == null) return null;
    final AppModel? appModel = _appModelOrNull;
    // BUG-5043：与书架卡同一入口（用户 override > 刮削卷封面 > 书自带封面），
    // 只读 row.coverPath 会让书架上刮削过的封面点进来又变回源原图。自带封面那一档
    // 仍是书架/制卡共用的 resolveCoverFilePath（TODO-1388 / BUG-703）；没有
    // AppModel（无 ProviderScope 的源浏览树）就只有这一档。
    if (appModel == null) {
      return ReaderFushiSource.resolveCoverFilePath(
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
        coverPath: row.coverPath,
      );
    }
    return ReaderFushiSource.instance
        .displayCoverFileForBook(
          appModel: appModel,
          bookKey: row.bookKey,
          extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
          coverPath: row.coverPath,
        )
        ?.path;
  }

  /// hero 大背景：本地封面模糊铺底。未入库的源条目只有来源自己的取图控件、拿不到
  /// ImageProvider，就只画色晕（不为背景另开一条取图路径）。
  ImageProvider? _coverImageProvider() {
    final String? path = _localCoverPath();
    // 走本地封面统一入口：漫画封面常是第一页页图，可能是 AVIF（裸 FileImage 解不开）。
    return path == null ? null : resizedFileImage(File(path));
  }

  /// 封面。
  ///
  /// 入库条目一律走**本地已落盘**的封面：作品页的首屏不该依赖网络，源挂了封面
  /// 也得在。没有本地封面（刚从源进来还没入库）才回退到占位块——真正的远端取图
  /// 由源浏览页的封面缓存负责，作品页不自己再开一条取图路径。
  Widget _buildCover(BuildContext context) {
    final String? resolved = _localCoverPath();
    if (resolved != null) {
      return Image(
        image: resizedFileImage(File(resolved)),
        fit: BoxFit.cover,
        // BUG-2496：坏封面文件解码失败退回占位块，不当致命 FlutterError。
        errorBuilder: (_, Object error, __) {
          ErrorLogService.instance.logDiagnostic(
            'MangaSeriesPage.coverDecode',
            '$resolved: $error',
          );
          return _coverPlaceholder(context);
        },
      );
    }
    final MangaSeriesTarget target = widget.target;
    if (target is SourceMangaSeriesTarget) {
      final Widget Function(BuildContext)? builder = target.remoteCoverBuilder;
      if (builder != null) return builder(context);
    }
    return _coverPlaceholder(context);
  }

  /// 无封面 / 封面解码失败的占位块：跟随主题的中性底（深浅色都可读），
  /// 不再是写死的深灰 #303030（浅色主题下是突兀的黑块、图标也看不清）。
  Widget _coverPlaceholder(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return ColoredBox(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: FushiIcon(
          FushiIcons.manga,
          size: 40,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 在飞下载（排队 / 执行中）的整体页进度：主按钮下挂波浪条。没有在飞任务 =
  /// null；页数还不知道 = -1（不确定进度）。
  double? get _downloadProgress {
    bool active = false;
    int done = 0;
    int total = 0;
    for (final MangaDownloadJobRow job in _jobs.values) {
      if (job.status != MangaDownloadJobStatus.queued &&
          job.status != MangaDownloadJobStatus.running) {
        continue;
      }
      active = true;
      done += job.pagesDone;
      total += job.pagesTotal;
    }
    if (!active) return null;
    if (total <= 0) return -1;
    return (done / total).clamp(0.0, 1.0);
  }

  /// 主按钮：本地卷「继续阅读」；在线作品「接着看第 N 话」（未入库点了会
  /// 先入库再读，见 [_openChapterAt]）。
  Widget _buildPrimaryAction() {
    if (_isLocal) {
      return MediaDetailPrimaryButton(
        buttonKey: const ValueKey<String>('manga_series_open_local'),
        icon: _localRestarts ? FushiIcons.replay : FushiIcons.play,
        label: _localPrimaryLabel,
        onPressed: _busy ? null : () => unawaited(_openLocalBook()),
      );
    }
    final OnlineMangaLibraryEntry? entry = _entry;
    final int resumeIndex = _resumeIndex;
    final OnlineMangaChapter? resumeChapter =
        entry != null && resumeIndex >= 0 && resumeIndex < entry.chapters.length
        ? entry.chapters[resumeIndex]
        : null;
    return MediaDetailPrimaryButton(
      buttonKey: const ValueKey<String>('manga_series_continue'),
      icon: FushiIcons.readingMode,
      label: _resumeLabel(resumeChapter),
      progress: _downloadProgress,
      onPressed: resumeChapter == null || _busy
          ? null
          : () => unawaited(_openChapterAt(resumeIndex)),
    );
  }

  String _resumeLabel(OnlineMangaChapter? chapter) => workResumeLabel(
    WorkItemKind.manga,
    started: _mangaStarted,
    itemLabel: chapter?.name ?? '',
    at: workItemNumber(chapter?.number),
  );

  /// 本地卷主按钮的文案；读到哪一页写在进度条下面，不在按钮里重复。
  String get _localPrimaryLabel => _localRestarts
      ? t.book_detail_read_again
      : MediaDetailResumeFab.labelFor(
          watching: false,
          started: _localPosition != null,
        );

  /// 读过没有：有当前章、或任一章读完 / 真翻过页（与章节列表「读了一半」同一判据）。
  bool get _mangaStarted =>
      _entry?.currentChapter != null ||
      _states.values.any(
        (MangaChapterStateRow state) =>
            state.readAt != null || state.lastPage > 0,
      );

  /// 右下角「继续 / 开始阅读」悬浮按钮：与 hero 主按钮同一个目标章。没有可读的章
  /// 时不出现。
  Widget? _buildResumeFab() {
    if (_isLocal) {
      return MediaDetailResumeFab(
        buttonKey: const ValueKey<String>('manga_series_resume_fab'),
        watching: false,
        started: _localPosition != null,
        labelOverride: _localPrimaryLabel,
        onPressed: _busy ? null : () => unawaited(_openLocalBook()),
      );
    }
    final OnlineMangaLibraryEntry? entry = _entry;
    final int resumeIndex = _resumeIndex;
    if (entry == null ||
        resumeIndex < 0 ||
        resumeIndex >= entry.chapters.length) {
      return null;
    }
    return MediaDetailResumeFab(
      buttonKey: const ValueKey<String>('manga_series_resume_fab'),
      watching: false,
      started: _mangaStarted,
      labelOverride: _resumeLabel(entry.chapters[resumeIndex]),
      onPressed: _busy ? null : () => unawaited(_openChapterAt(resumeIndex)),
    );
  }

  /// 「刮削资料」的实现；null = 不可用（「在线服务」模块关着 / 书架以外的入口）。
  Future<void> Function()? get _scrapeCallback => switch (widget.target) {
    ShelfMangaSeriesTarget(:final scrape) when _row != null => scrape,
    _ => null,
  };

  /// 带文字的动作：与小说详情页同一张表（[buildBookDetailActions]），在线作品再加上
  /// 书架 / 下载 / 订阅 / 登录 / 源站这几项。
  List<MediaDetailMenuItem> _buildActions(ItemScrapeDetailView view) {
    final Future<void> Function()? scrape = _scrapeCallback;
    final Future<void> Function()? showShelfMenu = switch (widget.target) {
      ShelfMangaSeriesTarget(:final showShelfMenu) => showShelfMenu,
      SourceMangaSeriesTarget() => null,
    };
    final EpubBookRow? row = _row;
    final String? bookKey = _bookKey;
    final AppModel? appModel = _appModelOrNull;
    final Uri? source = view.detailUri;
    final SourceLibraryRow? library = _extras.librarySource?.source;
    // 有声漫画只给本地卷：演出稿的页下标以整卷 `manga.json` 为坐标，在线作品按章
    // 各一份，没有统一的页坐标。
    final bool audio =
        _isLocal &&
        bookKey != null &&
        appModel != null &&
        appModel.moduleVisibility.isEnabled(ModuleId.manga) &&
        MangaAudioWorkbenchEntry.isAvailable;
    // 任务在跑 / 排队时由横幅接管（有取消），按钮置灰不重复排。
    final bool ocrScheduled = _ocrJob != null || _ocrQueued.isNotEmpty;
    return buildBookDetailActions(
      kind: _isLocal ? BookDetailKind.mangaVolume : BookDetailKind.mangaWork,
      hasAudio: _extras.hasAudio,
      scraped: view.scraped,
      sourceLabel: view.sourceLabel,
      leading: _isLocal ? const <MediaDetailMenuItem>[] : _onlineShelfItems(),
      importAudio:
          audio && appModel.moduleVisibility.isEnabled(ModuleId.listening)
          ? BookDetailActionHandler(
              () => unawaited(_importAudio(appModel, bookKey)),
              enabled: !_busy,
            )
          : null,
      makeAudio: audio
          ? BookDetailActionHandler(
              () => unawaited(_openAudioWorkbench(bookKey)),
              enabled: !_busy,
            )
          : null,
      recognizeText: row == null
          ? null
          : BookDetailActionHandler(
              () =>
                  unawaited(_isLocal ? _ocrLocalVolume() : _ocrAllDownloaded()),
              enabled: !_busy && !(_isLocal && ocrScheduled),
            ),
      ocrSettings: row == null
          ? null
          : BookDetailActionHandler(() => unawaited(_openOcrSettings())),
      scrape: scrape == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_scrape(scrape)),
              enabled: !_scraping && !_busy,
            ),
      banner: row == null || row.uid.isEmpty || appModel == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_openBanner(row)),
              enabled: !_bannerOpen && !_busy,
            ),
      track:
          bookKey == null ||
              appModel == null ||
              !isMediaTrackingEnabled(appModel.moduleVisibility)
          ? null
          : BookDetailActionHandler(
              () => unawaited(
                showBookTrackingDialog(
                  context,
                  service: appModel.mediaTrackingService,
                  bookKey: bookKey,
                  openSeriesCard: trackingSeriesCardOpener(appModel),
                ),
              ),
            ),
      openSource: source == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(
                openItemScrapeLink(source, launch: widget.openExternal),
              ),
            ),
      trailing: _isLocal ? const <MediaDetailMenuItem>[] : _onlineSourceItems(),
      rescanLibrarySource: library == null || appModel == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_rescanLibrarySource(appModel, library)),
              busy: sourceScanActivity.isScanning(library.id),
            ),
      showLibrarySource: library == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_showLibrarySource(library)),
            ),
      manage: showShelfMenu == null || row == null
          ? null
          : BookDetailActionHandler(
              () => unawaited(_openShelfMenu(showShelfMenu)),
              enabled: !_busy,
            ),
    );
  }

  Future<void> _rescanLibrarySource(
    AppModel appModel,
    SourceLibraryRow source,
  ) async {
    // 扫描期间页面可能已经关了，书架照样要刷新：容器先取好，不在 await 之后碰 `ref`。
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    await rescanBookLibrarySource(
      context,
      appModel: appModel,
      source: source,
      onLibraryChanged: () => _invalidateShelf(container),
    );
    if (mounted) await _reloadExtras();
  }

  Future<void> _showLibrarySource(SourceLibraryRow source) async {
    await showBookLibrarySource(context, source);
    if (!mounted) return;
    _invalidateShelf(ProviderScope.containerOf(context, listen: false));
    await _reloadExtras();
  }

  static void _invalidateShelf(ProviderContainer container) {
    container.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    container.invalidate(srtBooksProvider);
  }

  Future<void> _importAudio(AppModel appModel, String bookKey) async {
    await pickAndImportMangaAudio(appModel.database, bookKey);
    if (mounted) await _reloadExtras();
  }

  Future<void> _openAudioWorkbench(String bookKey) async {
    await MangaAudioWorkbenchEntry.open(context, bookKey: bookKey);
    if (mounted) await _reloadExtras();
  }

  /// 在线作品排在最前的几项：加入 / 移出书架、下载全部、订阅、登录源站。
  List<MediaDetailMenuItem> _onlineShelfItems() {
    final OnlineMangaLibraryEntry? entry = _entry;
    final bool inLibrary = _row != null;
    final OnlineMangaLoginTarget? login = _loginTarget;
    return <MediaDetailMenuItem>[
      // 同一个位置、同一个按钮：不在库是「加入」，在库是「移出」（用户诉求：加了
      // 要能取消）。移出走书架同一条 deleteBook 路径，连已下载章节一起删。
      if (inLibrary)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_remove_from_bookshelf'),
          icon: FushiIcons.filled(FushiIcons.libraryAdd),
          label: t.manga_series_remove_from_bookshelf,
          enabled: !_busy,
          onSelected: () => unawaited(_removeFromLibrary()),
        )
      else
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_add_to_bookshelf'),
          icon: FushiIcons.libraryAdd,
          label: t.mihon_add_to_bookshelf,
          enabled: !_busy,
          onSelected: () => unawaited(_addToLibrary()),
        ),
      // 未入库时点了先入库再排任务（见 [_ensureInLibrary]）。
      if (entry != null && _service != null && _downloadsAllowed)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_download_all'),
          icon: FushiIcons.download,
          label: t.manga_series_download_all,
          enabled: !_busy,
          onSelected: () => unawaited(_downloadAll()),
        ),
      if (entry != null && inLibrary && _service != null)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_subscribe'),
          icon: entry.subscribed
              ? FushiIcons.filled(FushiIcons.bookmark)
              : FushiIcons.bookmarkAdd,
          label: entry.subscribed
              ? t.manga_series_unsubscribe
              : t.manga_series_subscribe,
          enabled: !_busy,
          onSelected: () => unawaited(_toggleSubscription()),
        ),
      // 源站要登录才给锁章（BUG-2497）：入口放在用户看到「锁」的这一页、常驻
      // 可见，不必先点一条锁章再从弹窗里找。
      if (login != null)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_login'),
          icon: FushiIcons.login,
          label: t.mihon_source_login,
          enabled: !_busy && !_refreshing,
          onSelected: () => unawaited(_loginToSource(login)),
        ),
    ];
  }

  /// 在线作品与源站有关的几项：换个来源、在网站打开、多选、刷新章节。
  List<MediaDetailMenuItem> _onlineSourceItems() {
    final OnlineMangaLibraryEntry? entry = _entry;
    final Object? adapter = _adapter;
    return <MediaDetailMenuItem>[
      if (entry != null &&
          adapter is OnlineMangaSourceSearchCapable &&
          adapter.hasOtherSources(entry))
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_change_source'),
          icon: FushiIcons.swap,
          label: t.online_work_change_source,
          onSelected: () => unawaited(
            adapter.searchOtherSources(context, entry.series.title),
          ),
        ),
      // 源站网页入口：只有在线源（Mihon）有网页可去，互联对端没有。
      if (entry != null && adapter is OnlineMangaWebUrlCapable)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_open_website'),
          icon: FushiIcons.openInNew,
          label: t.mihon_source_website_open,
          onSelected: () => unawaited(_openWebsite(adapter, entry)),
        ),
      if (_selectionAvailable && entry!.chapters.isNotEmpty)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_select'),
          icon: _selecting ? FushiIcons.close : FushiIcons.checklist,
          label: _selecting ? t.dialog_cancel : t.batch_select,
          onSelected: () => setState(_selection.toggleMode),
        ),
      if (entry != null)
        MediaDetailMenuItem(
          key: const ValueKey<String>('manga_series_refresh'),
          icon: FushiIcons.refresh,
          label: t.manga_series_refresh,
          enabled: !_refreshing,
          onSelected: () => unawaited(_refreshFromSource()),
        ),
    ];
  }

  /// 「横幅…」面板：写进这一卷自己的 `item_images`（用户口径，之后刮削不覆盖）；
  /// 在线来源跟刮削同一道「在线服务」模块门。
  Future<void> _openBanner(EpubBookRow row) async {
    final AppModel? appModel = _appModelOrNull;
    if (appModel == null || _bannerOpen) return;
    setState(() => _bannerOpen = true);
    try {
      final BannerPickerTarget target = await loadBookBannerPickerTarget(
        db: appModel.database,
        key: ItemScrapeKey(MediaKind.epub, row.uid),
        title: _displayTitle,
        onlineEnabled: appModel.moduleVisibility.isEnabled(ModuleId.services),
        thumbnailsDirectory: appModel.thumbnailsDirectory,
      );
      if (!mounted) return;
      await showBannerPickerSheet(context: context, target: target);
    } finally {
      if (mounted) setState(() => _bannerOpen = false);
    }
    await _reloadScrapeDetail();
  }

  Future<void> _openOcrSettings() async {
    await MangaOcrSettingsPage.push(context);
    if (mounted) setState(() {});
  }

  /// 挂刮削资料：首读一次，之后资料表 / 附加图一变就重读。没有 uid 的旧行没有
  /// 刮削身份，保持空。
  void _watchScrapeDetail(EpubBookRow row) {
    if (row.uid.isEmpty || _scrapeChanges != null) return;
    final FushiDatabase db = _appModel.database;
    _scrapeChanges = ownSubscription(
      db.watchItemScrapeChanged().listen(
        (_) => unawaited(_reloadScrapeDetail()),
      ),
      slot: #scrapeChanges,
    );
    unawaited(_reloadScrapeDetail());
  }

  Future<void> _reloadScrapeDetail() async {
    final EpubBookRow? row = _row;
    if (row == null || row.uid.isEmpty) return;
    final int generation = ++_scrapeGeneration;
    try {
      final ItemScrapeDetail detail =
          await ItemScrapeDetail.loadWithCollectionFallback(
            _appModel.database,
            ItemScrapeKey(MediaKind.epub, row.uid),
            legacyEntryKeys: <String>[row.bookKey],
          );
      if (!mounted || generation != _scrapeGeneration) return;
      setState(() => _scrapeDetail = detail);
    } on Object catch (error, stack) {
      // 资料读不到时作品页照样可用（封面 / 卷信息 / 章节来自书架行），只记诊断。
      ErrorLogService.instance.log(
        'MangaSeriesPage.scrapeDetail',
        error,
        stack,
      );
    }
  }

  /// 「刮削资料 / 重新刮削」：书架同一个流程，写回后经 [_scrapeChanges] 重读；
  /// 合集资料不走单本表，结束时再主动重读一次。
  Future<void> _scrape(Future<void> Function() scrape) async {
    if (_scraping) return;
    setState(() => _scraping = true);
    try {
      await scrape();
    } finally {
      if (mounted) setState(() => _scraping = false);
    }
    await _reloadScrapeDetail();
  }

  /// 刮削资料的展示派生（与书详情页同一份）。
  ItemScrapeDetailView get _scrapeView => ItemScrapeDetailView(
    _scrapeDetail,
    title: _displayTitle,
    author: _isLocal ? _row?.author : _entry?.series.byline,
    keyPrefix: 'manga-series',
  );

  /// 类型标签：刮削资料优先，没有再用在线源自带的。
  List<String> _genreLabels(ItemScrapeDetailView view) {
    final List<String> scraped = view.genres(limit: 6);
    if (scraped.isNotEmpty) return scraped;
    return (_entry?.series.genreLabels ?? const <String>[]).take(6).toList();
  }

  /// 「管理本卷」：开书架同一个菜单。页面不按「菜单关了」去重读——书架的动作
  /// 一律先关菜单、之后才弹二次确认 / 落库，那时重读拿到的还是旧行。页面跟随
  /// 的是库的写入通知（[_watchLocalVolume]）。
  Future<void> _openShelfMenu(Future<void> Function() showShelfMenu) =>
      showShelfMenu();

  /// 本地卷跟随库里的真实状态：行没了 / 转成普通书 = 这一页不成立，退出；改名
  /// （`preferences` 里的覆盖层）、重置进度、标记读完则重读刷新。
  void _watchLocalVolume(String bookKey) {
    if (_localVolumeChanges != null) return;
    final FushiDatabase db = _appModel.database;
    void sync(Object? _) => unawaited(_syncLocalVolume(bookKey));
    _localVolumeChanges = <StreamSubscription<void>>[
      db
          .tableUpdates(
            TableUpdateQuery.onAllTables(
              <ResultSetImplementation<dynamic, dynamic>>[
                db.epubBooks,
                // 本地卷的进度是它唯一那一章的状态（设计 §3.9），不在 reader_positions。
                db.mangaChapterStates,
              ],
            ),
          )
          .listen(sync),
      // 改名覆盖层在偏好里：偏好表的变化信号只经偏好入口取。
      db.watchPrefRowsChanged().listen(sync),
    ];
    for (final StreamSubscription<void> sub in _localVolumeChanges!) {
      ownSubscription(sub);
    }
  }

  Future<void> _syncLocalVolume(String bookKey) async {
    final int generation = ++_localVolumeGeneration;
    final EpubBookRow? row = await _appModel.database.getEpubBook(bookKey);
    final ReaderPosition? position = row == null
        ? null
        : await _readLocalPosition(row, null);
    if (!mounted || generation != _localVolumeGeneration) return;
    if (row == null || BookFormat.parseOrEpub(row.format) != BookFormat.manga) {
      // 阅读器还压在上面时不动栈（删书 / 转格式只能从菜单发起，走到这里时
      // 作品页就是顶层）。
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop();
      }
      return;
    }
    setState(() {
      _row = row;
      _localPosition = position;
    });
  }

  /// 「识别本卷」：与阅读器进书自动识别同一条路径（只补尚无结果的页），排进
  /// app 级注册表；进度与取消由页上的识别横幅接管。
  Future<void> _ocrLocalVolume() async {
    final EpubBookRow? row = _row;
    final AppModel? appModel = _appModelOrNull;
    if (row == null || appModel == null || _busy) return;
    final String directory = rootRegistry.localPathOrEmpty(row.extractDir);
    final MangaReaderVolumeOcrOutcome outcome = await startMangaReaderVolumeOcr(
      bookKey: row.bookKey,
      imageDirPath: directory,
      mangaJsonPath: p.join(directory, row.epubPath),
      volumeTitle: _displayTitle,
      startPage: _localPosition?.sectionIndex ?? 0,
      engines:
          widget.ocrEnginesOverride ??
          resolveMangaOcrWizardEngines(
            context: context,
            db: appModel.database,
            bookLanguage: row.language,
          ),
      registry: ref.read(mangaOcrJobRegistryProvider),
      preference: MangaOcrEnginePreferenceKey.fromKey(
        appModel.prefsRepo.mangaOcrEnginePreference,
      ),
      lensLanguage: appModel.prefsRepo.mangaOcrLanguageFor(
        bookLanguage: row.language,
      ),
      confirmLensUpload: () async {
        if (!mounted) return false;
        return (widget.lensDisclosureOverride ?? ensureGoogleLensDisclosure)(
          context,
        );
      },
    );
    if (!mounted) return;
    switch (outcome) {
      case MangaReaderVolumeOcrQueued():
      case MangaReaderVolumeOcrAlreadyScheduled():
        FushiToast.show(msg: t.manga_series_ocr_queued);
      case MangaReaderVolumeOcrNoEngine():
        FushiToast.show(
          msg: t.manga_series_ocr_no_engine,
          severity: ToastSeverity.error,
        );
      case MangaReaderVolumeOcrLensDeclined():
      case MangaReaderVolumeOcrNotApplicable():
        break;
    }
  }
}

/// 「接下来 N 话」一次下几话。
const int _kNextChapters = 10;

/// 锁定章弹窗的三条路；取消 = null。
enum _LockedChapterChoice { login, download }
