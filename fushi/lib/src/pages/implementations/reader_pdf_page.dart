import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_compute/fushi_compute.dart' show FfcBgraEncoding;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/epub/book_file_location.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/lookup/sentence_extraction.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/audiobook/audiobook_launch_refusal.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/nsfw/nsfw_card_image.dart';
import 'package:fushi/src/media/display_title.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSections, AdvancedMiningSubmission;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/reader/bookmark_edit_dialog.dart';
import 'package:fushi/src/reader/reader_audiobook_list.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/pdf/pdf_horizontal_scroll_lock.dart';
import 'package:fushi/src/pdf/pdf_restore_anchor.dart';
import 'package:fushi/src/pdf/pdf_page_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi/src/media/video/graphic_subtitle_ocr.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi/src/pdf/pdf_page_ready.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kPdfLockHorizontalScrollPref;
import 'package:fushi/src/prefs/pref_providers.dart';
import 'package:fushi/src/pdf/pdf_search_sheet.dart';
import 'package:fushi/src/pdf/pdf_text_search.dart';
import 'package:fushi_engine/pdf/pdf_raster.dart'
    show renderPdfPage, renderPdfOcrImage;
import 'package:fushi_engine/pdf/pdf_text_sections.dart';
import 'package:fushi_engine/pdf/pdfium_runtime.dart' show ensurePdfium;
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/read_unit_ledger.dart';
import 'package:fushi/src/stats/reading_clock_lifecycle.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_color.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/media/video/video_exit_flush.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 已加载页只有同时提供文字和字框才能原生取词。扫描仪有时保留空白占位行。
bool pdfPageNeedsOcr(String text, int rectCount) =>
    rectCount == 0 || text.trim().isEmpty;

/// PDF 阅读器页面（Phase 1 渲染 / Phase 2 点选查词 / Phase 3 页码进度 / Phase 4 制卡）。
///
/// 与 EPUB 的 [ReaderFushiPage] 平行：那边是 WebView + JS 选区 + 章内字符偏移，这边是
/// pdfrx（PDFium）+ 字符级 `charRects` + **页码**。两者最终汇到同一批共享设施：
/// [BaseSourcePageState.searchDictionaryResult]（查词弹窗/朗读）、[ReaderProgressStore]
/// （阅读位置）、[StudyClock]（时长统计）、[AnkiMiningContext]（制卡）。
///
/// PDF 绝对路径由 `EpubBooks` 行经 `bookMainFilePath` 还原（唯一真相源，不自拼）。
class ReaderPdfPage extends BaseSourcePage {
  const ReaderPdfPage({
    super.key,
    required super.item,
    required this.bookKey,
    this.initialPageIndex,
  });

  final String bookKey;

  /// 调用方点名的起始页（0 起计，越界钳到末页）；取代保存位置，只作用于首次装载。
  /// 经 `openMedia(initialBookmarkJump:)` 的书签 `sectionIndex` 传入（PDF 书签的
  /// sectionIndex 本就是 0 起计页码），桌面控制通道 `library open --page` 用它。
  final int? initialPageIndex;

  @override
  BaseSourcePageState<ReaderPdfPage> createState() => _ReaderPdfPageState();
}

/// 一次制卡从页面读走的东西：被查那句、它在句中的位置、当时那一页（栅格化成卡图）。
typedef _PdfMiningInputs = ({
  String sentence,
  int sentenceOffset,
  int pageIndex,
});

class _ReaderPdfPageState extends BaseSourcePageState<ReaderPdfPage>
    implements ReaderAudiobookView {
  final PdfViewerController _pdfController = PdfViewerController();

  @override
  ModuleId? get lookupHostModule => ModuleId.books;

  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.reader;

  /// 本页查词不按住有声书播放（没有接「查词时暂停」，缺口登记在 BUG-5756），没有
  /// 暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  /// 每页结构化文本缓存（`loadStructuredText` 有解析成本，点一次查一次会卡）。
  /// key = 0-based 页索引。
  final Map<int, PdfPageText> _pageTextCache = <int, PdfPageText>{};

  /// 本页 dispose 时完成：等逐步加载中的页（[pdfLoadedPage]）随之放弃——viewer
  /// 卸载后 pdfrx 停止逐步加载，没加载的页永远不会来。
  final Completer<void> _disposeSignal = Completer<void>();

  late final Future<_PdfBookLoad?> _loadFuture = _load();

  /// 打开时读回的书行（标题/总页数）与已保存页码，供恢复与进度落库使用。
  EpubBookRow? _bookRow;

  /// P4 写侧收敛：查词 / 制卡计数归属本书（此前 PDF 漏覆写，全落 '' 汇总桶）。
  /// 口径照抄 EPUB 阅读器（reader_fushi_page 的同名覆写）：[bookKey] 存书身份，
  /// title 恒 raw（`_bookRow?.title`，统计聚合键不过 display-title 门面）。
  @override
  ({String? bookKey, String? title})? get lookupBookIdentity =>
      (bookKey: widget.bookKey, title: _bookRow?.title);

  /// v82：位置/书签子表键（= [_bookRow] 的 `uid`，_load 时一次解析）。null =
  /// 书行缺失或旧行无 uid——相关读写跳过，不拿 bookKey 兜底写孤儿行。
  String? _bookUid;
  int _restorePageIndex = 0;
  final PdfRestoreAnchor _restoreAnchor = PdfRestoreAnchor();

  /// 本页在进度仓里的写口（[_bookUid] 解析出来后开）。位置只经它落库；别的写者
  /// （互联 / 云同步）落进来时按同一条裁决决定要不要跟过去（[_onExternalLanding]）。
  ReaderProgressSession? _progressSession;

  /// 当前页（0-based）。pdfrx 的 `pageNumber` 是 1-based，落库统一 0-based
  /// （与 `ReaderPositions.sectionIndex` 的 EPUB 章 index 口径一致）。
  int _currentPageIndex = 0;

  /// Discord 动态的「在读这本书」来源（`presence_hub.dart`）；空闲判定靠本页
  /// StudyClock 的 touch（studyMediaKey = bookKey）。
  final PresenceSlot _presence = PresenceHub.instance.open();
  final DateTime _presenceStartedAt = DateTime.now();

  /// 把动态对齐到当前书与页（页级粒度；重复内容由 hub 去重）。PDF 的「章」就是页，
  /// 不当章报，只报全书进度。
  void _syncPresence() {
    final EpubBookRow? row = _bookRow;
    if (row == null) {
      _presence.update(null);
      return;
    }
    final int pageCount = row.chapterCount;
    _presence.update(
      PresenceActivity(
        kind: PresenceKind.book,
        subject: PresenceBookSubject(widget.bookKey),
        title: displayTitleForBook(
          bookKey: widget.bookKey,
          rawTitle: row.title,
        ),
        progress: PresenceReadingProgress(
          fraction: pageCount > 0
              ? ((_currentPageIndex + 1) / pageCount).clamp(0.0, 1.0)
              : null,
        ),
        startedAt: _presenceStartedAt,
        studyMediaKind: kActivityMediaBook,
        studyMediaKey: widget.bookKey,
      ),
    );
  }

  /// 桌面控制通道遥控面（见 [_PdfPageSessionRemote]）。
  late final _PdfPageSessionRemote _sessionRemote = _PdfPageSessionRemote(this);
  int _lastSavedPageIndex = -1;

  /// 「读过」判据的唯一账本（2026-09-06 裁定，三域共用，见
  /// `docs/plans/2026-09-06-read-unit-ledger.md`）：**翻走即计 + 会话覆盖并集**。
  /// 单元 = 页号半开区间 `[page, page+1)`；离开一页那一刻把它（若本会话未覆盖）
  /// 记进时钟当前段的页数。跳 N 页只计跳走前那页、跳过的从未成为当前单元；往回翻 /
  /// 回到已读页并集已覆盖 → 0；无存档预置（续读时存档页是当前单元，翻走计一次）。
  /// 此前是标量水位 `_sessionMaxPageIndex`（BUG-2222：跳 N 页计 N 页），已废。
  late final ReadUnitLedger _readLedger = ReadUnitLedger(
    isRunning: () => _studyClock?.isRunning ?? false,
    onCredit: (List<(int, int)> fresh) =>
        _studyClock?.addPages(readUnitsLength(fresh)),
    onRetract: (List<(int, int)> retracted) =>
        _studyClock?.retractPages(readUnitsLength(retracted)),
  );
  Timer? _saveDebounce;

  /// v92：本页唯一的阅读时钟兼累计器（同 EPUB 侧 `_studyClock`）。页面不再持有
  /// 任何会话时长字段——旧的 `_sessionReadingMs` / `_sessionStartTime` 形态整个消失。
  StudyClock? _studyClock;

  /// 学习计时门（与 PDF 阅读器共用一份判据，[StudyClockRunGate]）：在前台（BUG-892
  /// 切屏暂停）且没被根导航上的路由压住（整页 / 对话框 / 侧板 / 菜单，BUG-3994：此前
  /// 本页只看生命周期，开着整页 SRS / 设置 / 反馈中心也照计）才走。
  late final StudyClockRunGate _studyClockGate = StudyClockRunGate.forClock(
    () => _studyClock,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _studyClockGate.attach(ModalRoute.of(context));
  }

  int _tapGeneration = 0;
  GraphicSubtitleOcrSession? _ocrSession;
  late final PdfPageOcrCache _ocrCache = PdfPageOcrCache(_recognizePage);

  /// 顶栏 + 翻页胶囊是否显示。点页面外背景、或页内空白 / 图片（没命中字）时翻转，
  /// 点到字照旧查词——与小说阅读器「点空白唤 / 收 chrome」同一手感。
  bool _chromeVisible = true;

  /// PDF 自带目录（outline），懒加载一次；空列表 = 已加载但该 PDF 无目录。
  List<PdfOutlineNode>? _outline;

  /// 最近一次查词命中的句子与词在句中的偏移，喂制卡（[AnkiMiningContext]）。
  String _lastSentence = '';
  int _lastSentenceOffset = 0;
  CapturedSentenceContext? _lastSentenceContext;
  final MiningSentenceDraft _miningDraft = MiningSentenceDraft();

  /// 本书有声书会话的控制器（进程级 [AudiobookSession] 持有，本页只读、不 dispose）。
  /// null = 本书没挂有声书 / 听书模块关闭 / 会话还没起来。
  AudiobookPlayerController? _audiobookController;

  /// 当前画在页上的字幕句高亮（PDF 页坐标的逐行矩形），null = 不画。
  _PdfCueHighlight? _cueHighlight;

  /// 上一次同步高亮时的句（同句的重复通知不重算矩形）。
  AudioCue? _highlightedCue;

  /// 高亮异步计算的代次：取页文本要 await，期间句子又变了就丢弃旧结果。
  int _cueHighlightGeneration = 0;

  /// 每页文本层的归一化映射缓存（匹配器偏移 → `fullText` 码元下标）。
  final Map<int, NormalizedTextWithOffsets> _normalizedPageText =
      <int, NormalizedTextWithOffsets>{};

  /// 画高亮的回调列表必须是同一个实例：[PdfViewerParams] 按值比较，每次 build
  /// 新建列表会让 pdfrx 认为参数变了。
  late final List<PdfViewerPagePaintCallback> _pagePaintCallbacks =
      <PdfViewerPagePaintCallback>[_paintCueHighlight, _paintSearchHighlight];

  /// 全文搜索会话（拍板台 KN4kdP4JB8）：本页持有，关掉搜索面板再打开结果还在；
  /// 命中 / 当前命中一变就让 pdfrx 重画页上高亮。
  late final PdfTextSearchController _search = PdfTextSearchController(
    loadPage: _searchPageSource,
  )..addListener(_onSearchChanged);

  /// 命中判定容差（PDF point）。点在字符矩形外但足够近仍算命中；超出即视为点在
  /// 空白/图片上不查词（对齐 pdfrx 自身 `_findTextAndIndexForPoint` 的 8pt）。
  static const double _kHitTestMarginPt = 8;

  /// 交给词典引擎的最长子串长度。引擎做最长匹配 + 去屈折并回吐命中长度，故这里
  /// **不做分词**——与视频字幕查词（取到句尾逐字查）同构。
  static const int _kLookupWindow = 30;

  /// 学习时钟段 dateKey 的统计历法读取器（激活配置，绑在 ProviderContainer 上）：
  /// initState 里取一次，时钟在页面卸载后的收尾 flush 照样能调。
  late final StatCalendar Function() _activeStatCalendar;

  @override
  void initState() {
    super.initState();
    _activeStatCalendar = activeStatCalendarReader(
      ProviderScope.containerOf(context, listen: false),
    );
    // Discord 动态槽位随本页撤销（initState 半途抛错时 dispose 不会来）。
    onTeardown(_presence.close);
    onTeardown(
      watchReadingClockLifecycle(
        setStopped: _studyClockGate.setLifecycleStopped,
        flushPosition: _flushPosition,
      ),
    );
    // 进程退出兜底：把未落盘的页码 + 学习段 flush 掉（与 EPUB 阅读器同纪律）。
    ExitFlushRegistry.instance.register(_flushForExit);
    // 桌面控制通道（`fushi_cli reader ...`）的遥控面；dispose 注销。
    readerSessionRemotes.register(_sessionRemote);
  }

  @override
  void dispose() {
    ExitFlushRegistry.instance.unregister(_flushForExit);
    readerSessionRemotes.unregister(_sessionRemote);
    _saveDebounce?.cancel();
    unawaited(_progressSession?.close());
    // 有声书：解绑本页回调（会话可能比本页活得久，后台续播）；没开「退出后续播」
    // 时一并停掉。正常退出已在 onSourcePagePop 停过，这里是硬拆栈的兜底，二次 stop
    // 对已清空的会话是 no-op。
    appModel.audiobookHost.audiobookSession.detachReader(this);
    _stopAudiobookUnlessBackground('ReaderPdf.disposeStopAudiobook');
    // 硬拆栈的兜底（正常退出走 onSourcePagePop 的 await 路径）：dispose 是同步的，没人能
    // await 这里的写，一律经 [ExitFlushRegistry.run]——当场落库，退出路径等它写完。关书
    // 不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），detach 只停表。
    // 时钟为空 = 本页从没开始计时，整段跳过。
    _studyClockGate.dispose();
    _studyClock?.detach();
    _search
      ..removeListener(_onSearchChanged)
      ..dispose();
    _disposeSignal.complete();
    _tapGeneration++;
    _ocrCache.dispose();
    unawaited(_ocrSession?.close());
    ExitFlushRegistry.instance.run(_flushPosition);
    super.dispose();
  }

  /// 进程退出 / 退后台的统一 flush（[ExitFlushRegistry]）：只落位置。退出不是翻走，
  /// 站着的那页不结算（`ReadUnitLedger` 类文档）；学习段由时钟 stop / detach 写穿。
  Future<void> _flushForExit() async {
    await _flushPosition();
  }

  @override
  Future<void> onSourcePagePop() async {
    // 关书不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），只落盘 + 停表。
    // 返回书架的正常路径：await 落盘，保证书架 recency/进度立刻正确。
    await _flushPosition();
    await _studyClock?.stop();
    // 与 EPUB 阅读器同律（BUG-1273）：不 await stop——native 播放器的拆除耗时不可控，
    // 不能挡住返回；会话可见状态在 stop 的同步首段就已清空。
    _stopAudiobookUnlessBackground('ReaderPdf.popStopAudiobook');
  }

  // ── 加载 / 恢复 ───────────────────────────────────────────────────────

  Future<_PdfBookLoad?> _load() async {
    await ensurePdfium();
    final FushiDatabase db = appModel.database;
    final EpubBookRow? row = await db.getEpubBook(widget.bookKey);
    if (row == null) return null;
    final String path = bookMainFilePath(row);
    if (!File(path).existsSync()) return null;

    _bookRow = row;
    // v82：位置/书签键 = EpubBooks.uid（行在手直接取；空 uid 视同缺失，读写跳过）。
    _bookUid = row.uid.isEmpty ? null : row.uid;

    // 读回已保存页码（sectionIndex = 0-based 页）。越界守卫按总页数。
    final String? bookUid = _bookUid;
    final ReaderProgressStore store = ReaderProgressStore(db);
    final ReaderPosition? saved = bookUid == null
        ? null
        : widget.initialPageIndex == null
        ? await store.readForOpening(bookUid)
        : await store.findByBookUid(bookUid);
    if (bookUid != null) {
      unawaited(_progressSession?.close());
      _progressSession = store.openSession(
        bookUid,
        opened: saved,
        anchorOf: (ReaderPosition _) => _pageAnchor,
        onExternalLanding: _onExternalLanding,
      );
    }
    if (saved != null &&
        saved.sectionIndex >= 0 &&
        saved.sectionIndex < row.chapterCount) {
      _restorePageIndex = saved.sectionIndex;
      _currentPageIndex = saved.sectionIndex;
      _lastSavedPageIndex = saved.sectionIndex;
    }
    final int? requested = widget.initialPageIndex;
    if (requested != null && row.chapterCount > 0) {
      final int page = requested.clamp(0, row.chapterCount - 1);
      _restorePageIndex = page;
      _currentPageIndex = page;
    }

    // v92：唯一时钟（同 EPUB 侧）；空闲门 + 生命周期前台门只对阅读面生效。
    _studyClock ??= StudyClock(
      database: db,
      calendar: _activeStatCalendar,
      mediaKind: kActivityMediaBook,
      mediaKey: widget.bookKey,
      title: row.title,
      format: BookFormat.pdf.dbValue,
      idleTimeout: appModel.prefsRepo.readingIdleTimeout,
      onWriteError: (Object e, StackTrace st) =>
          ErrorLogService.instance.log('StudyClock.write(pdf)', e, st),
      handOffWrite: ExitFlushRegistry.instance.run,
    );
    // 建表时已在后台 / 已被盖住就不起表（BUG-3994）。
    _studyClockGate.sync();
    _syncPresence();
    // 本书挂了有声书就接上会话（不等它：文档先渲染，播放条随后出现）。
    unawaited(_resolveAudiobookSession());
    return _PdfBookLoad(path: path, row: row);
  }

  void _onViewerReady(PdfDocument document, PdfViewerController controller) {
    _restoreAnchor.placed(controller, _initialPageNumber(document, controller));
    // 会话可能先于文档就绪：文档到了再按当前句补画一次高亮。
    _syncCueHighlight(force: true);
  }

  /// 开书落在哪一页（pdfrx 页码是 1-based）。交给 viewer 当初始页，不在 ready 之后再翻过去：
  /// 刚打开时后面各页的尺寸先按首页估，翻页动画的终点也就按估值算；动画途中真实尺寸到位，
  /// 版面变了终点却不变，停在更靠前的一页，又被存成新的阅读位置。版面定下来之前由
  /// [_restoreAnchor] 一直停在这一页。
  int _initialPageNumber(PdfDocument document, PdfViewerController _) =>
      (_restorePageIndex + 1).clamp(1, math.max(1, document.pages.length));

  // ── 页码进度 ──────────────────────────────────────────────────────────

  void _onPageChanged(int? pageNumber) {
    if (pageNumber == null) return;
    final int pageIndex = pageNumber - 1;
    if (pageIndex < 0) return;
    // v92 阅读空闲门：翻页 = 用户输入。
    _studyClock?.touch();
    // 翻走即计：到达新页 = 离开上一页，账本结算上一页（首次覆盖才 addPages，与时长
    // 同段同 uid）；本页要等下次翻走才计。
    _readLedger.arrive(pageIndex, pageIndex + 1);
    if (_currentPageIndex != pageIndex) _tapGeneration++;
    _currentPageIndex = pageIndex;
    _syncPresence();
    // 500ms debounce（与 EPUB 阅读器同口径）：连续翻页只落最后一次。
    if (pageIndex == _lastSavedPageIndex) return;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persistPosition(pageIndex));
    });
  }

  /// Tracking was told this session that the PDF was finished.
  bool _trackingReportedEnd = false;

  /// 别的写者落到本书的位置：按进度仓的同一条裁决，本页没翻过（还停在会话最后看见
  /// 的那一页）就跟过去；翻过就保持，下一次落库按同一规则胜出。
  void _onExternalLanding(ReaderPosition landed) {
    final ReaderProgressSession? session = _progressSession;
    if (session == null || !mounted) return;
    final ReaderSessionVerdict verdict = session.reconcile(
      landed,
      sectionIndex: _currentPageIndex,
      normCharOffset: 0,
      charAnchor: _pageAnchor,
    );
    if (verdict != ReaderSessionVerdict.keepCurrent) return;
    final int pageCount = _bookRow?.chapterCount ?? 0;
    if (landed.sectionIndex < 0 || landed.sectionIndex >= pageCount) return;
    session.follow(landed);
    _lastSavedPageIndex = landed.sectionIndex;
    if (_pdfController.isReady) {
      unawaited(_pdfController.goToPage(pageNumber: landed.sectionIndex + 1));
    } else {
      _restorePageIndex = landed.sectionIndex;
      _currentPageIndex = landed.sectionIndex;
    }
  }

  /// PDF 无章内字符偏移：精确锚恒 0。库里任何一行（别的写者写的无锚行也一样）在 PDF
  /// 的坐标里都是这个锚（会话的 anchorOf），落库与外部落地的裁决用同一个完整位置。
  static const ReaderCharAnchor _pageAnchor = ReaderCharAnchor.exact(0);

  Future<void> _persistPosition(int pageIndex) async {
    _lastSavedPageIndex = pageIndex;
    final FushiDatabase db = appModel.database;
    // v82：uid 缺失时只跳过位置写入（不拿 bookKey 兜底造孤儿行）；下方「已读完」
    // 标记走 bookKey 键的 epub_books 表，照常执行。
    final ReaderProgressSession? session = _progressSession;
    if (session != null) {
      try {
        await session.commit(
          sectionIndex: pageIndex,
          normCharOffset: 0,
          charAnchor: _pageAnchor,
        );
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderPdfPage._persistPosition',
          e,
          stack,
        );
      }
    }
    // 翻到最后一页 → 幂等写「已读完」（判据用总页数，PDF 无 chapters）。
    final int pageCount = _bookRow?.chapterCount ?? 0;
    if (pageCount > 0 && pageIndex >= pageCount - 1) {
      try {
        await db.markEpubBookCompletedIfUnset(widget.bookKey, DateTime.now());
      } catch (e, stack) {
        ErrorLogService.instance.log('ReaderPdfPage.markCompleted', e, stack);
      }
      // One PDF = one volume: only finishing it is worth reporting, once.
      if (!_trackingReportedEnd) {
        _trackingReportedEnd = true;
        appModel.reportPagedBookTrackingProgress(widget.bookKey);
      }
    }
  }

  Future<void> _flushPosition() async {
    _saveDebounce?.cancel();
    if (_bookRow == null) return;
    if (_currentPageIndex != _lastSavedPageIndex) {
      await _persistPosition(_currentPageIndex);
    }
    await _flushReadingStats();
  }

  /// 把「上一次 tick 到现在」的部分窗口结算并落库（不停表）。PDF 无字数，时钟只记
  /// 时长；「页数」绝不塞进字数口径。
  Future<void> _flushReadingStats() async {
    await _studyClock?.flushNow();
  }

  // ── Phase 2：点选查词 ─────────────────────────────────────────────────

  /// 读第 [pageIndex] 页（0 起）的文本层（不缓存）：逐步加载下先等这页真正加载
  /// （HBK-AUDIT-210：占位页读出的是空文本，会被当成「无文本层」）。文档未就绪 /
  /// 本页已销毁返回 null。
  Future<PdfPageText?> _loadPageText(int pageIndex) async {
    if (!mounted || !_pdfController.isReady) return null;
    return _pdfController.useDocument<PdfPageText?>(
      (PdfDocument document) =>
          pdfLoadPageText(document, pageIndex, cancel: _disposeSignal.future),
    );
  }

  /// 取（并缓存）某页的结构化文本。[pageIndex] 为 0-based。
  Future<PdfPageText?> _pageText(int pageIndex) async {
    final PdfPageText? cached = _pageTextCache[pageIndex];
    if (cached != null) return cached;
    try {
      final PdfPageText? text = await _loadPageText(pageIndex);
      if (text == null || !mounted) return null;
      _pageTextCache[pageIndex] = text;
      return text;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderPdfPage.loadStructuredText',
        e,
        stack,
      );
      return null;
    }
  }

  /// 单击正文即查词（对齐视频字幕「点字查词」，日语最顺手）。
  ///
  /// [documentPosition] 是 pdfrx 的**文档坐标**（整册布局空间，未缩放）。流程：
  /// 文档点 → 命中页 → 页内 PDF 坐标 → 最近字符索引 → 从该字符起取子串当查询词 →
  /// 字符矩形换算成屏幕矩形当弹窗锚点。
  ///
  /// 返回是否命中了字（发起了查词）；false = 原生文字或本地识别都未命中，
  /// 调用方据此切换 chrome 显隐。
  Future<bool> _lookupAtDocumentPosition(
    Offset documentPosition,
    int generation,
  ) async {
    if (!_pdfController.isReady) return false;
    final PdfPageLayout layout = _pdfController.layout;
    final List<PdfPage> pages = _pdfController.pages;

    for (int i = 0; i < pages.length && i < layout.pageLayouts.length; i++) {
      final Rect tappedRect = layout.pageLayouts[i];
      if (!tappedRect.contains(documentPosition)) continue;

      final PdfPageText? text = await _pageText(i);
      if (generation != _tapGeneration || text == null) return false;
      GraphicSubtitleOcrFrame? frame;
      if (pdfPageNeedsOcr(text.fullText, text.charRects.length)) {
        try {
          final bool fresh = _ocrCache.isNew(i);
          if (fresh) {
            FushiToast.show(msg: t.floating_ball_ocr_recognizing);
          }
          frame = await _ocrCache.load(i);
          if (mounted &&
              generation == _tapGeneration &&
              fresh &&
              frame != null &&
              frame.isEmpty) {
            FushiToast.show(msg: t.floating_ball_ocr_empty);
          }
        } catch (error, stack) {
          ErrorLogService.instance.log('ReaderPdfPage.ocr', error, stack);
          if (mounted && generation == _tapGeneration) {
            FushiToast.show(
              msg: error is GraphicSubtitleOcrUnavailable
                  ? t.floating_ball_ocr_model_missing
                  : t.manga_ocr_wizard_failed,
              severity: ToastSeverity.error,
            );
          }
          return false;
        }
        if (frame == null || generation != _tapGeneration) return false;
      }
      if (!mounted || !_pdfController.isReady) return false;
      // 等文本层时这页可能刚从逐步加载的占位实例换成真实例（尺寸 / 旋转与页框
      // 这时才准），坐标换算一律用等完之后的实例与布局；点击点是按点下时的旧
      // 页框给的，按页内相对位置搬到新页框（布局重排后旧文档坐标已不在原处）。
      final PdfPage page = _pdfController.pages[i];
      final Rect pageRect = _pdfController.layout.pageLayouts[i];
      final Offset pagePosition = pdfRemapToPageRect(
        documentPosition,
        from: tappedRect,
        to: pageRect,
      );

      if (frame != null) {
        final PdfOcrHit? hit = pdfOcrHit(frame, pageRect, pagePosition);
        if (hit == null) return false;
        await _lookupFromChar(
          fullText: hit.text,
          charIndex: hit.offset,
          documentRect: hit.documentRect,
        );
        return true;
      }
      // 文档坐标 → 页内 PDF 坐标（原点左下、Y 轴向上、单位 point）。
      final PdfPoint pt = pagePosition
          .translate(-pageRect.left, -pageRect.top)
          .toPdfPoint(page: page, scaledPageSize: pageRect.size);

      final int? charIndex = _closestCharIndex(text.charRects, pt);
      if (charIndex == null) return false; // 点在空白/图片上：不查词，也不关栈。

      await _lookupFromChar(
        fullText: text.fullText,
        documentRect: text.charRects[charIndex].toRectInDocument(
          page: page,
          pageRect: pageRect,
        ),
        nativeText: text,
        charIndex: charIndex,
      );
      return true;
    }
    return false;
  }

  /// 正文单击：命中字就查词，否则翻转 chrome 显隐。
  Future<void> _onDocumentTap(Offset documentPosition) async {
    final int generation = ++_tapGeneration;
    final bool lookedUp = await _lookupAtDocumentPosition(
      documentPosition,
      generation,
    );
    if (generation != _tapGeneration) return;
    if (lookedUp || !mounted) return;
    _toggleChrome();
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
  }

  /// chrome 实际是否显示：文档未就绪（加载中 / 文件丢失）时没有可点的正文去唤回
  /// 顶栏，而返回键是 iOS 上唯一出口（`canPop: false` 关了侧滑），此时恒显示。
  bool get _chromeShown => _chromeVisible || !_pdfController.isReady;

  /// 在 [charRects] 里找命中（或容差内最近）的字符索引；超出容差返回 null。
  static int? _closestCharIndex(List<PdfRect> charRects, PdfPoint pt) {
    double bestDistanceSquared = double.infinity;
    int? bestIndex;
    for (int c = 0; c < charRects.length; c++) {
      final PdfRect rect = charRects[c];
      if (rect.containsPoint(pt)) return c;
      final double d2 = rect.distanceSquaredTo(pt);
      if (d2 < bestDistanceSquared) {
        bestDistanceSquared = d2;
        bestIndex = c;
      }
    }
    if (bestIndex == null) return null;
    if (bestDistanceSquared > _kHitTestMarginPt * _kHitTestMarginPt) {
      return null;
    }
    return bestIndex;
  }

  /// 由命中字符发起查词：组装查询串 + 句子（喂制卡/收藏）+ 屏幕锚点矩形。
  Future<void> _lookupFromChar({
    required String fullText,
    required Rect documentRect,
    required int charIndex,
    PdfPageText? nativeText,
  }) async {
    final int generation = _tapGeneration;
    if (charIndex < 0 || charIndex >= fullText.length) return;

    // 不分词：从命中字符起取一段交给引擎做最长匹配（引擎回吐真实命中长度）。
    final String searchTerm = fullText.substring(
      charIndex,
      math.min(charIndex + _kLookupWindow, fullText.length),
    );
    if (searchTerm.trim().isEmpty) return;

    // 整句喂给制卡/收藏通道（复用阅读器同款 [extractSentenceAt]，同一套句读口径）。
    //
    // PDF 的 fullText 在**视觉换行**处普遍带 \n/\r，而换行是分句符——直接分句会把每个
    // 视觉行切成一句，制卡拿到半截话。这里用**等长替换**把 \n/\r 换成空格（1 字符换
    // 1 字符，charIndex 与 charRects 的索引对齐**完全不变**），只让句读标点决定句子边界。
    final String flattened = fullText
        .replaceAll('\n', ' ')
        .replaceAll('\r', ' ');
    final SentenceExtractionResult extracted = extractSentenceAt(
      flattened,
      charIndex,
      1,
    );
    _lastSentence = extracted.sentence.trim();
    _lastSentenceOffset = extracted.selStart;
    _lastSentenceContext = splitCapturedContext(
      contextText: flattened,
      selStart: charIndex,
      selLen: 1,
    );
    _miningDraft.clear();
    if (_lastSentence.isNotEmpty) {
      appModel.currentMediaSource?.setCurrentSentence(
        selection: FushiTextSelection(text: _lastSentence),
      );
    }

    final Rect? selectionRect = _screenRectForChar(documentRect);
    if (selectionRect == null || !mounted) return;

    prunePopupStack(0);
    final int highlightCount = await searchDictionaryResult(
      searchTerm: searchTerm,
      selectionRect: selectionRect,
    );
    if (!mounted || highlightCount <= 0) return;

    // 把引擎实际命中的词在 PDF 上做原生蓝选高亮（复用 pdfrx 选区，零手绘），
    // 与 EPUB 查词后高亮原文同语义。两端 inclusive。
    if (nativeText != null && generation == _tapGeneration) {
      _highlightMatchedTerm(nativeText, charIndex, highlightCount);
    }
  }

  /// 原生字符和识别字框都由当前 viewer 映射到全局弹窗锚点。
  Rect? _screenRectForChar(Rect documentRect) {
    final Rect? localRect = _pdfController.doc2local.rectToLocal(
      context,
      documentRect,
    );
    if (localRect == null) return null;
    final RenderBox? box = _pdfController.renderBox;
    if (box == null) return null;
    final Offset globalTopLeft = box.localToGlobal(localRect.topLeft);
    return globalTopLeft & localRect.size;
  }

  void _highlightMatchedTerm(PdfPageText text, int charIndex, int length) {
    try {
      final int endIndex = math.min(
        charIndex + length - 1,
        text.charRects.length - 1,
      );
      if (endIndex < charIndex) return;
      unawaited(
        _pdfController.textSelectionDelegate.setTextSelectionPointRange(
          PdfTextSelectionRange.fromPoints(
            PdfTextSelectionPoint(text, charIndex),
            PdfTextSelectionPoint(text, endIndex),
          ),
        ),
      );
    } catch (e, stack) {
      // 高亮是锦上添花，失败绝不影响已弹出的查词结果。
      ErrorLogService.instance.log('ReaderPdfPage.highlight', e, stack);
    }
  }

  Future<GraphicSubtitleOcrFrame?> _recognizePage(int index) async {
    if (!mounted || !_pdfController.isReady) return null;
    final GraphicSubtitleOcrSession session = _ocrSession ??=
        GraphicSubtitleOcrSession(
          prepare: (String dir) async {
            if (!mounted) return const MangaStreamOcrNoEngine();
            return prepareOfflinePageOcr(
              imageDirPath: dir,
              engines: resolveMangaOcrWizardEngines(
                context: context,
                db: appModel.database,
                bookLanguage: _bookRow?.language,
              ),
            );
          },
        );
    try {
      await session.resolveEngine();
      if (!mounted || !_pdfController.isReady) return null;
      final OcrRgbaImage? image = await _pdfController
          .useDocument<OcrRgbaImage?>((PdfDocument document) async {
            final PdfPage? page = await pdfLoadedPage(
              document,
              index,
              cancel: _disposeSignal.future,
            );
            if (page == null) return null;
            return renderPdfOcrImage(page);
          });
      if (!mounted) return null;
      if (image == null) throw StateError('PDF page raster unavailable');
      return await session.recognize(image);
    } catch (_) {
      _ocrSession = null;
      await session.close();
      rethrow;
    }
  }

  // ── 全文搜索（拍板台 KN4kdP4JB8）─────────────────────────────────────

  /// 其他命中的底色（浅黄）与当前命中（橙）：正片叠底画在页上，黑字照常透出；
  /// 与有声书字幕句的高亮黄（[FushiColor.defaultHighlightYellow]）错开，两者同时
  /// 出现时分得清。
  static const Color _kSearchHitColor = Color(0xFFFFF59D);
  static const Color _kSearchActiveHitColor = Color(0xFFFFB74D);

  /// 搜索读第 [pageIndex] 页（0 起）的文本层。已因查词 / 有声书高亮缓存过的页直接
  /// 复用；其余页现读现丢（不进 [_pageTextCache]：整本书逐字矩形常驻内存太重），
  /// 命中的逐行矩形在这一刻算好随结果留下。
  Future<PdfSearchPageSource?> _searchPageSource(int pageIndex) async {
    if (!mounted || !_pdfController.isReady) return null;
    try {
      final PdfPageText? text =
          _pageTextCache[pageIndex] ?? await _loadPageText(pageIndex);
      if (text == null) return null;
      return (
        fullText: text.fullText,
        rectsFor: (int start, int end) => <PdfRect>[
          for (final PdfTextFragmentBoundingRect r in PdfPageTextRange(
            pageText: text,
            start: start,
            end: end,
          ).enumerateFragmentBoundingRects())
            r.bounds,
        ],
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.searchPageText', e, stack);
      return null;
    }
  }

  void _onSearchChanged() {
    if (mounted && _pdfController.isReady) _pdfController.invalidate();
  }

  /// 打开搜索面板；点结果 = 关面板、跳到该命中并高亮。
  Future<void> _openSearch() async {
    if (!_pdfController.isReady) return;
    final int pageCount = _pdfController.pageCount;
    await adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => PdfSearchSheet(
        controller: _search,
        pageCount: pageCount,
        onSelect: (int index) {
          Navigator.of(sheetContext).pop();
          unawaited(_revealSearchHit(_search.select(index)));
        },
      ),
    );
  }

  /// 把命中滚进视口（跨页即跳页）；没算出矩形时退回跳到所在页。
  Future<void> _revealSearchHit(PdfTextSearchHit? hit) async {
    if (hit == null || !mounted || !_pdfController.isReady) return;
    if (hit.rects.isEmpty) {
      await _pdfController.goToPage(pageNumber: hit.pageIndex + 1);
      return;
    }
    final Rect target = _pdfController.calcRectForRectInsidePage(
      pageNumber: hit.pageIndex + 1,
      rect: hit.rects.boundingRect(),
    );
    await _pdfController.ensureVisible(target, margin: 48);
  }

  /// pdfrx 每画一页调一次：这页上的搜索命中画浅黄，当前命中画橙。
  void _paintSearchHighlight(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final List<int> onPage = _search.hitIndicesOnPage(page.pageNumber - 1);
    if (onPage.isEmpty) return;
    final int? current = _search.currentIndex;
    final List<PdfTextSearchHit> hits = _search.hits;
    final Paint paint = Paint()
      ..blendMode = BlendMode.multiply
      ..style = PaintingStyle.fill;
    for (final int i in onPage) {
      paint.color = i == current ? _kSearchActiveHitColor : _kSearchHitColor;
      for (final PdfRect rect in hits[i].rects) {
        canvas.drawRect(
          rect.toRectInDocument(page: page, pageRect: pageRect),
          paint,
        );
      }
    }
  }

  // ── Phase 5：书签（复用 EPUB 的 Bookmarks 表）───────────────────────

  /// 在当前页加书签。PDF 复用同一张 `Bookmarks` 表：`sectionIndex` 存 0-based 页码
  /// （与 [ReaderPositions] 同口径），`normCharOffset` 恒 0。键 = 书 uid（v82），
  /// PDF 行已在 `EpubBooks`，删书时由 `deleteEpubBook` 显式级联清掉，零额外接线。
  Future<void> _addBookmarkAtCurrentPage() async {
    final EpubBookRow? row = _bookRow;
    final String? bookUid = _bookUid;
    if (row == null || bookUid == null) return;
    try {
      await BookmarkRepository(appModel.database).addBookmark(
        bookUid,
        Bookmark(
          sectionIndex: _currentPageIndex,
          normCharOffset: 0,
          // 标签用页序（1-based，与页码指示器一致）；纯数字免 i18n。
          label: 'P.${_currentPageIndex + 1}',
          createdAt: DateTime.now(),
          bookUid: bookUid,
          bookTitle: row.title,
        ),
      );
      if (!mounted) return;
      FushiToast.show(
        msg: t.pdf_bookmark_added,
        severity: ToastSeverity.success,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.addBookmark', e, stack);
    }
  }

  Future<void> _showBookmarks() async {
    final String? bookUid = _bookUid;
    if (bookUid == null) return;
    List<Bookmark> bookmarks;
    try {
      bookmarks = await BookmarkRepository(
        appModel.database,
      ).getBookmarks(bookUid);
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.getBookmarks', e, stack);
      return;
    }
    if (!mounted) return;
    if (bookmarks.isEmpty) {
      FushiToast.show(msg: t.pdf_bookmarks_empty, severity: ToastSeverity.info);
      return;
    }
    await adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext context) => _PdfBookmarkSheet(
        bookmarks: bookmarks,
        onSelect: (Bookmark bookmark) {
          Navigator.of(context).pop();
          unawaited(
            _pdfController.goToPage(pageNumber: bookmark.sectionIndex + 1),
          );
        },
        onEdit: (Bookmark bookmark, BookmarkTextEdit edit) =>
            saveBookmarkTextEdit(appModel.database, bookmark, edit),
        onDelete: (Bookmark bookmark) async {
          final int? id = bookmark.id;
          if (id == null) return;
          try {
            await BookmarkRepository(appModel.database).removeBookmarkById(id);
          } catch (e, stack) {
            ErrorLogService.instance.log(
              'ReaderPdfPage.removeBookmark',
              e,
              stack,
            );
          }
        },
      ),
    );
  }

  // ── Phase 5：目录（PDF outline）导航 ──────────────────────────────────

  /// 打开 PDF 自带目录（outline / bookmarks）。懒加载：只在用户点开时解析一次。
  Future<void> _showOutline() async {
    if (!_pdfController.isReady) return;
    List<PdfOutlineNode> outline = _outline ?? const <PdfOutlineNode>[];
    if (_outline == null) {
      try {
        outline = await _pdfController.document.loadOutline();
        _outline = outline;
      } catch (e, stack) {
        ErrorLogService.instance.log('ReaderPdfPage.loadOutline', e, stack);
        _outline = const <PdfOutlineNode>[];
        outline = _outline!;
      }
    }
    if (!mounted) return;
    if (outline.isEmpty) {
      FushiToast.show(msg: t.pdf_outline_empty, severity: ToastSeverity.info);
      return;
    }
    await adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext context) => _PdfOutlineSheet(
        nodes: outline,
        currentPage: _pdfController.pageNumber,
        onSelect: (PdfOutlineNode node) {
          Navigator.of(context).pop();
          if (node.dest != null) {
            unawaited(_pdfController.goToDest(node.dest));
          }
        },
      ),
    );
  }

  // ── 有声书：会话接管 / 跨页跟随 / 字幕句高亮 ────────────────────────────

  /// 解析并接管本书的有声书会话（与 EPUB 阅读器同一个进程级 [AudiobookSession]）。
  ///
  /// 已有同书会话（退书后台听书再进 / 书架迷你条起的）直接复用；否则起新会话。
  /// 听书模块关闭时不碰会话，也不拉起媒体通知（模块专属后台不启动）。
  Future<void> _resolveAudiobookSession() async {
    if (!appModel.moduleVisibility.isEnabled(ModuleId.listening)) return;
    try {
      final AudiobookSessionStartRequest req;
      switch (await appModel.newAudiobookSessionLauncher().resolve(
        widget.bookKey,
      )) {
        case AudiobookLaunchReady(:final AudiobookSessionStartRequest request):
          req = request;
        case AudiobookLaunchNoAudio():
          return;
        case final AudiobookLaunchAudioIncomplete refusal:
          // 登记的音频缺文件：不起会话（BUG-6019），告诉用户缺哪个、怎么修。
          if (mounted) showAudiobookAudioIncomplete(refusal);
          return;
      }
      if (!mounted) return;
      // 会话挂媒体通知与控制流前要等 audio_service 就绪（同 EPUB 阅读器）。
      await appModel.audioCtrl.initialiseHandler();
      if (!mounted) return;
      final AudiobookSession session = appModel.audiobookHost.audiobookSession;
      final AudiobookPlayerController? existing = session.controller;
      AudiobookPlayerController? controller;
      if (existing != null && session.book?.bookKey == req.info.bookKey) {
        controller = existing;
        // 复用的会话可能是别处按章灌的 cue：PDF 一律用扁平全书 cue（句的页码在
        // textFragmentId 的 `s=` 里），换列表不打断当前句（BUG-2781）。
        controller.setAllBookCues(req.cues);
        controller.setChapterCues(req.cues);
      } else {
        controller = await session.start(
          info: req.info,
          audioFiles: req.audioFiles,
          prefs: req.prefs,
          persist: req.persist,
          cues: req.cues,
          remote: req.remote,
        );
      }
      if (controller == null) return;
      if (!mounted) {
        // 会话起来时本页已经退了：按「退出后续播」偏好决定留不留。
        if (!appModel.prefsRepo.audiobookBackgroundPlay &&
            identical(session.controller, controller)) {
          await session.stop();
        }
        return;
      }
      session.attachReader(this);
      setState(() => _audiobookController = controller);
      _syncCueHighlight(force: true);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdf.startAudiobook', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_load_error,
          severity: ToastSeverity.error,
        );
      }
    }
  }

  /// 没开「退出后续播」时停掉本页接管的会话（fire-and-forget，见 onSourcePagePop）。
  void _stopAudiobookUnlessBackground(String logTag) {
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null || appModel.prefsRepo.audiobookBackgroundPlay) {
      return;
    }
    final AudiobookSession session = appModel.audiobookHost.audiobookSession;
    if (!identical(session.controller, controller)) return;
    unawaited(
      session.stop().catchError((Object e, StackTrace s) {
        ErrorLogService.instance.log(logTag, e, s);
      }),
    );
  }

  /// [page]（0 起）是否有一部分在视口内。
  bool _isPageVisible(int page) {
    if (!_pdfController.isReady) return false;
    final List<Rect> layouts = _pdfController.layout.pageLayouts;
    if (page < 0 || page >= layouts.length) return false;
    return layouts[page].overlaps(_pdfController.visibleRect);
  }

  /// 控制器的跨章参照系「reader 当前挂着哪一章」在 PDF 上的对应：所有页同时在一条
  /// 连续文档里，当前句所在页**只要还露在视口里**就算「正文已在那里」，不必跨页；
  /// 否则是视口主页（[_currentPageIndex]）。只看主页的话，句子落在下半屏露出的下一页
  /// 时会被判成跨页、把视口生硬地拽过去。文档未就绪返回 -1（控制器不跨章）。
  @override
  int getCurrentReaderSection() {
    if (!_pdfController.isReady) return -1;
    final AudioCue? cue = _audiobookController?.currentCue;
    final int? cuePage = cue == null
        ? null
        : SubtitleRematchCodec.tryDecode(cue.textFragmentId)?.sectionIndex;
    if (cuePage != null && _isPageVisible(cuePage)) return cuePage;
    return _currentPageIndex;
  }

  /// 句子播到了视口外的另一页（跟随音频开着）：翻到那一页，再回执控制器清跨章守卫。
  /// 回执无论成败都必须发，否则守卫卡住、句子不再推进（BUG-2529）。
  @override
  Future<void> onCueCrossChapter(int sectionIndex) async {
    // attachReader 先于本页记下控制器（setState 在其后），回执对象以会话为准。
    final AudiobookPlayerController? controller =
        _audiobookController ??
        appModel.audiobookHost.audiobookSession.controller;
    bool landed = false;
    try {
      if (mounted &&
          _pdfController.isReady &&
          sectionIndex >= 0 &&
          sectionIndex < _pdfController.pageCount) {
        await _pdfController.goToPage(pageNumber: sectionIndex + 1);
        landed = true;
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdf.cueCrossPage', e, stack);
    }
    if (controller == null) return;
    if (landed) {
      controller.notifySectionRestoreCompleted(
        currentReaderSection: sectionIndex,
        success: true,
      );
    } else {
      controller.abortChapterTransition();
    }
  }

  /// PDF 会话灌的是扁平全书 cue，「章首 / 章尾」就是全书首尾，越界没有下一章可载。
  @override
  Future<void> onBoundarySkip(int delta) async {}

  /// PDF 的阅读统计按页记（翻走即计），没有字数水位可抬。
  @override
  void onExplicitCueJump(AudioCue cue) {}

  @override
  void onUserAudioSeek(AudioCue? target) {}

  /// PDF 阅读器没有「跳转回退」面板，大跨度跳转不记出发点。
  @override
  void onBeforeAudioJump(int fromGlobalMs, JumpSource source) {}

  @override
  void onReaderCueChanged() {
    final AudiobookPlayerController? controller = _audiobookController;
    if (!mounted || controller == null) return;
    // 听书播放态是阅读输入（BUG-2212 同律）：播放中每次通知喂一次空闲门。
    if (controller.isPlaying) _studyClock?.touch();
    _syncCueHighlight();
  }

  /// 把控制器当前句同步成页上的高亮；需要时把句子滚进视口。
  ///
  /// 这一次通知的 reveal 由状态机给出（[AudiobookPlayerController.revealDecision]）：
  /// 显式跳句 / 强制对齐只随它发出的那一次通知生效；被动跟读只在句子变了时滚，不跟
  /// 用户的手动滚动抢。
  void _syncCueHighlight({bool force = false}) {
    final AudiobookPlayerController? controller = _audiobookController;
    if (controller == null) return;
    final AudioCue? cue = controller.currentCue;
    final bool cueChanged = !identical(cue, _highlightedCue);
    final bool reveal = switch (controller.revealDecision) {
      NoReveal() => false,
      PassiveReveal() => cueChanged,
      NavigationReveal() || ForceReveal() => true,
    };
    if (!force && !cueChanged && !reveal) return;
    _highlightedCue = cue;
    final int generation = ++_cueHighlightGeneration;
    unawaited(_applyCueHighlight(cue, generation, reveal: reveal));
  }

  Future<void> _applyCueHighlight(
    AudioCue? cue,
    int generation, {
    required bool reveal,
  }) async {
    _PdfCueHighlight? next;
    try {
      next = cue == null ? null : await _cueHighlightFor(cue);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdf.cueHighlight', e, stack);
    }
    if (!mounted || generation != _cueHighlightGeneration) return;
    _cueHighlight = next;
    if (!_pdfController.isReady) return;
    _pdfController.invalidate();
    if (!reveal || next == null) return;
    // 跨页句从起始页的那截开始露出（句首是读者要找的位置）。
    final MapEntry<int, List<PdfRect>> first = next.rectsByPage.entries.first;
    final Rect target = _pdfController.calcRectForRectInsidePage(
      pageNumber: first.key + 1,
      rect: first.value.boundingRect(),
    );
    await _pdfController.ensureVisible(target, margin: 48);
  }

  /// 句 → 页上逐行矩形。匹配器给的是起始页文本层归一化后的区间（`fushi-cue://s=页`），
  /// 跨页句的 `ne` 越过起始页长度、顺延到后续页（[pdfSplitCueRangeAcrossPages]）；
  /// 每页那一截经同一套归一化映射换回 `fullText` 下标（[pdfRawRangeForNormRange]），
  /// 再按 pdfrx 的文本片段拆成每行一块（与原生选区同一种画法）。没匹配上正文的句 /
  /// 页码越界 / 文本层读不到时返回 null，不画。
  Future<_PdfCueHighlight?> _cueHighlightFor(AudioCue cue) async {
    final SubtitleRematchFragment? frag = SubtitleRematchCodec.tryDecode(
      cue.textFragmentId,
    );
    if (frag == null || !_pdfController.isReady) return null;
    final List<PdfCuePageSpan> spans = await pdfSplitCueRangeAcrossPages(
      startPage: frag.sectionIndex,
      normStart: frag.normCharStart,
      normEnd: frag.normCharEnd,
      pageCount: _pdfController.pageCount,
      normLengthOf: (int page) async =>
          (await _normalizedTextOf(page))?.normalized.text.length,
    );
    final Map<int, List<PdfRect>> rectsByPage = <int, List<PdfRect>>{};
    for (final PdfCuePageSpan span in spans) {
      final ({PdfPageText text, NormalizedTextWithOffsets normalized})? page =
          await _normalizedTextOf(span.page);
      if (page == null) continue;
      final ({int start, int end})? range = pdfRawRangeForNormRange(
        page.normalized,
        normStart: span.normStart,
        normEnd: span.normEnd,
      );
      if (range == null || range.end > page.text.charRects.length) continue;
      final List<PdfRect> rects = <PdfRect>[
        for (final PdfTextFragmentBoundingRect r in PdfPageTextRange(
          pageText: page.text,
          start: range.start,
          end: range.end,
        ).enumerateFragmentBoundingRects())
          r.bounds,
      ];
      if (rects.isNotEmpty) rectsByPage[span.page] = rects;
    }
    return rectsByPage.isEmpty
        ? null
        : _PdfCueHighlight(rectsByPage: rectsByPage);
  }

  /// 某页（0 起）的文本层 + 其归一化映射（缓存）；文本层读不到返回 null。
  Future<({PdfPageText text, NormalizedTextWithOffsets normalized})?>
  _normalizedTextOf(int pageIndex) async {
    final PdfPageText? text = await _pageText(pageIndex);
    if (text == null) return null;
    final NormalizedTextWithOffsets normalized = _normalizedPageText
        .putIfAbsent(
          pageIndex,
          () => AudioTextNormalizer.normalizeWithOffsets(text.fullText),
        );
    return (text: text, normalized: normalized);
  }

  /// pdfrx 每画一页调一次：当前句在这页就把它的行矩形用荧光笔式正片叠底画上去
  /// （白纸上是 EPUB 同款高亮黄，黑字照常透出来）。
  void _paintCueHighlight(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final _PdfCueHighlight? highlight = _cueHighlight;
    final List<PdfRect>? rects = highlight?.rectsByPage[page.pageNumber - 1];
    if (rects == null) return;
    final Paint paint = Paint()
      ..color = FushiColor.defaultHighlightYellow
      ..blendMode = BlendMode.multiply
      ..style = PaintingStyle.fill;
    for (final PdfRect rect in rects) {
      canvas.drawRect(
        rect.toRectInDocument(page: page, pageRect: pageRect),
        paint,
      );
    }
  }

  /// 底部有声书播放条（上一句 / 播放暂停 / 下一句 / 跟随音频），与翻页胶囊同一套
  /// 悬浮胶囊 + 弹簧显隐，随 chrome 一起收起。播放条组件本身接 MD3 / Apple 两套。
  Widget _buildAudiobookBar() {
    final AudiobookPlayerController? controller = _audiobookController;
    final bool show = controller != null && _chromeShown;
    return FushiChromeReveal(
      key: const ValueKey<String>('pdf_audiobook_bar'),
      visible: show,
      from: AxisDirection.down,
      child: controller == null || !show
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(
                bottom: kFushiFloatingToolbarEdgeMargin / 2,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: FushiFloatingPill(
                    color: fushiFloatingToolbarPalette(context).container,
                    child: ListenableBuilder(
                      listenable: controller,
                      builder: (BuildContext context, Widget? child) =>
                          AudiobookPlayBar(
                            controller: controller,
                            skipActionSeconds:
                                ReaderFushiSource.instance.skipActionSeconds,
                            reversed: appModel.prefsRepo.reverseReaderBottomBar,
                            invertSkip: ReaderFushiSource
                                .instance
                                .invertAudiobookSkipDirection,
                            backgroundColor: Colors.transparent,
                            foregroundColor: fushiFloatingToolbarPalette(
                              context,
                            ).foreground,
                            // PDF 阅读器没有有声书设置面板（倍速 / 音画同步在
                            // 书架迷你条与媒体通知里），不放一颗点了没反应的齿轮。
                            showSettingsButton: false,
                            onOpenSettings: () {},
                            onOpenCueList: () =>
                                unawaited(_showAudiobookCues(controller)),
                          ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  /// 字幕列表：PDF 阅读器没有有声书面板，同一份列表放进弹层。
  Future<void> _showAudiobookCues(AudiobookPlayerController controller) =>
      adaptiveModalSheet<void>(
        context: context,
        builder: (BuildContext sheetContext) => FushiModalSheetFrame(
          title: t.video_subtitle_list,
          leadingIcon: FushiIcons.subtitles,
          maxHeightFactor: 0.82,
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ReaderAudiobookList(
              tab: ReaderAudiobookListTab.cues,
              controller: controller,
              onCue: (AudioCue cue) {
                Navigator.of(sheetContext).pop();
                unawaited(jumpToAudiobookCue(controller, cue));
              },
            ),
          ),
        ),
      );

  // ── Phase 4：制卡 ─────────────────────────────────────────────────────

  /// 查词弹窗里点「+」制卡。句子来自最近一次查词（[_lastSentence]），卡图是**当前页
  /// 栅格化 PNG**（PDF 没有视频帧/封面图可用，页面本身就是最有信息量的图）。
  @override
  Future<MinePopupResult> onMineFromPopup(Map<String, String> fields) =>
      _mineFromPopup(fields);

  /// 点 ✓ 选「覆盖这张」：与新制同一条路（同一份句子 / 页图 / NSFW 口径），只把最后
  /// 一步换成 `updateMinedNote`。BUG-4933：此前落到基类空实现，覆写静默无效。
  @override
  Future<MinePopupResult> onUpdateFromPopup(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _mineFromPopup(fields, overwriteNote: note);

  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async {
    final CapturedSentenceContext? context = _lastSentenceContext;
    if (!_miningDraft.isLocked && (context == null || !context.hasNeighbours)) {
      return AdvancedMiningSections.none;
    }
    return AdvancedMiningSections(
      sentence: capturedContextSentenceSection(
        draft: _miningDraft,
        context: context ?? CapturedSentenceContext.empty,
      ),
    );
  }

  _PdfMiningInputs _captureMiningInputs() => (
    sentence: _miningDraft.isLocked
        ? _miningDraft.composeText('')
        : (_lastSentence.isEmpty
              ? ''
              : _miningDraft.composeText(_lastSentence)),
    sentenceOffset: _lastSentenceOffset,
    pageIndex: _currentPageIndex,
  );

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  /// [overwriteNote] 非空 = 覆写那张卡：不计入制卡统计，也不给「撤销」（撤销 = 删卡，
  /// 会把被覆写的旧卡一并删掉）。
  Future<MinePopupResult> _mineFromPopup(
    Map<String, String> fields, {
    AnkiNoteHandle? overwriteNote,
  }) async {
    final BaseAnkiRepository repo = ref.read(ankiRepositoryProvider);
    Directory? tempDir;
    try {
      // 高级制卡用提交那一刻冻结的；一键「+」当场取。
      final _PdfMiningInputs inputs =
          AdvancedMineFields.inputsOf<_PdfMiningInputs>(fields) ??
          _captureMiningInputs();
      final String sentence = inputs.sentence.isNotEmpty
          ? inputs.sentence
          : (fields['sentence'] ?? '');

      // 当前页栅格化成临时 PNG 当卡图；失败则无图落卡（不阻断制卡）。
      String? coverPath;
      final int sentenceOffset = inputs.sentenceOffset;
      final Future<Uint8List?> image = _renderPagePng(inputs.pageIndex);
      if (fields is AdvancedMineFields) fields.handoff.captured();
      final Uint8List? pagePng = await image;
      if (pagePng != null) {
        tempDir = await createScratchTemp('fushi_pdf_mine_');
        final File file = File(p.join(tempDir.path, 'page.png'));
        await file.writeAsBytes(pagePng, flush: true);
        coverPath = file.path;
      }
      // NSFW 书 +「制卡图片也模糊」：与漫画页图同口径，存原图、打 NSFW 标签让卡面遮住。
      final bool nsfwCover = await shouldMaskNsfwCardImage(
        db: appModel.database,
        path: coverPath,
        maskCardImages: appModel.prefsRepo.blurNsfwCardImages,
        kind: TagHostKind.epub,
        entryKey: widget.bookKey,
      );

      final AnkiMiningContext miningContext = AnkiMiningContext(
        sentence: sentence,
        documentTitle: _bookRow?.title,
        coverPath: coverPath,
        nsfwCover: nsfwCover,
        sentenceOffset: sentenceOffset,
        source: AnkiMiningSource.book,
        bookTitleTag: appModel.prefsRepo.autoAddBookNameToTags
            ? BaseAnkiRepository.sanitizeTitleTag(_bookRow?.title)
            : null,
      );

      FushiToast.showMine(
        msg: t.card_mining_pending,
        status: MineToastStatus.pending,
        term: fields['expression'],
        reading: fields['reading'],
      );
      final MineOutcome outcome = overwriteNote != null
          ? await repo.updateMinedNote(
              note: overwriteNote,
              rawPayloadJson: jsonEncode(fields),
              context: miningContext,
            )
          : await repo.mineEntry(
              rawPayloadJson: jsonEncode(fields),
              context: miningContext,
            );
      final described = describeMineOutcome(
        outcome,
        overwrite: overwriteNote != null,
      );
      if (described.record) {
        unawaited(_recordMinedCount());
      }
      if (described.success) {
        _miningDraft.clear();
        FushiToast.showMine(
          msg: described.message,
          status: described.status,
          detail: described.detail,
          term: fields['expression'],
          reading: fields['reading'],
          // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
          action: overwriteNote != null
              ? null
              : mineResultToastAction(
                  repo,
                  outcome,
                  expression: fields['expression'],
                ),
        );
        return MinePopupResult.mined(outcome);
      }
      // 失败原因交给弹窗就地说，不另弹 toast（见 MinePopupResult.message）。
      return MinePopupResult.failed(outcome, message: described.message);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.onMineFromPopup', e, stack);
      return MinePopupResult.error(e);
    } finally {
      // 卡图已由 repo 拷进 Anki 媒体库，临时目录用完即删。
      if (tempDir != null) {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {
          // 临时文件清理失败无害（系统临时目录会被回收）。
        }
      }
    }
  }

  Future<void> _recordMinedCount() async {
    // P4 写侧收敛：走 DB 复合入口（同事务全局汇总 + per-book 计数），并补上此前
    // 漏写的书身份（旧代码只写全局 addMiningCount，per-book 恒漏 → 恒等式单边偏差）。
    final ({String? bookKey, String? title})? identity = lookupBookIdentity;
    try {
      await appModel.database.recordMiningEvent(
        bookKey: identity?.bookKey,
        title: identity?.title ?? '',
        sourceType: kStatSourceBook,
        at: DateTime.now(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.recordMined', e, stack);
    }
  }

  /// 当前页栅格化成 PNG 字节（2x 提清晰度）。PDFium 渲染 + 原生编码，不依赖 GPU 帧回读。
  ///
  /// 运行期失败（[Exception]）记日志、返回 null（这页没图）；[Error]（编码库 `fushi_compute`
  /// 加载失败的 `NativeLibraryUnavailableError`、编程错误）原样上抛，与 [renderPdfPage] 同一口径。
  Future<Uint8List?> _renderPagePng(int pageIndex) async {
    try {
      if (!_pdfController.isReady) return null;
      final List<PdfPage> pages = _pdfController.pages;
      if (pageIndex < 0 || pageIndex >= pages.length) {
        return null;
      }
      final PdfPage page = pages[pageIndex];
      // 栅格化 + 编码与导入同一条引擎路径（编码在后台 isolate）。
      return await renderPdfPage(
        page,
        targetWidth: page.width * 2,
        encoding: FfcBgraEncoding.png,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('ReaderPdfPage.renderPage', e, stack);
      return null;
    }
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final String title = widget.item?.title ?? _bookRow?.title ?? '';
    // 「锁定横向滚动」按键订阅（拍板台 bL6GJbaxsI）：只在本 build 里 watch 一次，
    // 顶栏开关与 pdfrx 视口参数都吃这一份值。
    final bool horizontalScrollLocked = ref.watch(
      prefProvider(kPdfLockHorizontalScrollPref),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (didPop) return;
        // 查词弹窗开着：返回先逐层关弹窗，与小说阅读器同一次序。
        if (isDictionaryShown) {
          dismissTopPopup();
          return;
        }
        // 与外部导航收页（closeActive）/ 连按返回共用单飞门，退出只跑一遍。
        if (!claimSourceExit()) return;
        final NavigatorState navigator = Navigator.of(context);
        // BUG-2119 口径（视频页 / 阅读器同此）：**退出不等落库**。onWillPop 是位置
        // flush + closeMedia 两笔 drift 写，一条 SQLITE_BUSY 后未 reset 的写语句能让
        // 整条连接上每次 COMMIT 都抛错（2026-09-04 真机），旧写法 `await onWillPop()`
        // 一挂住，navigator.pop() 就永远到不了——AppBar 的返回键与被 `canPop: false`
        // 掐掉的侧滑走的是同一条链，iOS 上按了没反应就等于出不去。
        exitAfterPersist(
          persist: onWillPop,
          exit: () => navigator.pop(),
          onPersistError: (Object error, StackTrace stack) =>
              ErrorLogService.instance.log('ReaderPdf.exitFlush', error, stack),
        );
      },
      // 与小说阅读器同一套悬浮 chrome：顶部 FushiFloatingTopBar（返回 + 书名 /
      // 页码胶囊 + 书签 / 目录按钮组），底部一颗翻页胶囊（上一页 / 页码滑块 /
      // 下一页），都悬浮在正文之上，不再占一条贴边 AppBar。返回键恒在（iOS 无
      // 系统返回键，见 media_page_exit_affordance_guard）。
      child: Scaffold(
        backgroundColor: const Color(0xFF3A3A3A),
        body: Stack(
          children: <Widget>[
            Positioned.fill(child: _buildViewer(horizontalScrollLocked)),
            _buildFloatingHeader(title, horizontalScrollLocked),
            _buildFloatingPager(),
            // 查词弹窗层：必须在树里，否则 searchDictionaryResult 查到也不显示。
            buildDictionary(),
          ],
        ),
      ),
    );
  }

  /// 顶部悬浮栏：返回 + 书名（副标题是页码）+ 书签 / 目录按钮组。
  Widget _buildFloatingHeader(String title, bool horizontalScrollLocked) {
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    return Positioned(
      key: const ValueKey<String>('pdf_floating_header'),
      top: viewPadding.top + kFushiFloatingToolbarEdgeMargin / 2,
      left: viewPadding.left + kFushiFloatingToolbarEdgeMargin,
      right: viewPadding.right + kFushiFloatingToolbarEdgeMargin,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _pdfController,
          builder: (BuildContext context, Widget? child) {
            return FushiChromeReveal(
              visible: _chromeShown,
              child: FushiFloatingTopBar(
                // 标题压在页面上：Apple 也垫底（与小说 / 漫画阅读器一致）。
                titleBacking: true,
                leading: <FushiToolbarItem>[
                  fushiBackToolbarItem(
                    context,
                    key: const ValueKey<String>('pdf_back'),
                  ),
                ],
                title: title,
                subtitle: _pageIndicatorText() ?? '',
                titleTooltip: t.pdf_outline,
                onTitleTap: () => unawaited(_showOutline()),
                actions: <List<FushiToolbarItem>>[
                  // 放大到比视口宽、真能横滚时才露出锁按钮（拍板台 bL6GJbaxsI）。
                  if (_overflowsHorizontally())
                    <FushiToolbarItem>[
                      _horizontalScrollLockItem(horizontalScrollLocked),
                    ],
                  <FushiToolbarItem>[
                    FushiToolbarItem(
                      key: const ValueKey<String>('pdf_search'),
                      icon: FushiIcons.search,
                      label: t.pdf_search,
                      onPressed: () => unawaited(_openSearch()),
                    ),
                    FushiToolbarItem(
                      icon: FushiIcons.bookmarkAdd,
                      label: t.pdf_bookmarks,
                      onPressed: () => unawaited(_addBookmarkAtCurrentPage()),
                    ),
                    FushiToolbarItem(
                      icon: FushiIcons.bookmark,
                      label: t.pdf_bookmarks,
                      onPressed: () => unawaited(_showBookmarks()),
                    ),
                    FushiToolbarItem(
                      icon: FushiIcons.listView,
                      label: t.pdf_outline,
                      onPressed: () => unawaited(_showOutline()),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// 页面是否放大到比视口宽（横向还有可滚余量）。文档未就绪时 false。
  bool _overflowsHorizontally() {
    if (!_pdfController.isReady) return false;
    return pdfOverflowsHorizontally(
      documentWidth: _pdfController.documentSize.width,
      visibleWidth: _pdfController.visibleRect.width,
    );
  }

  /// 「锁定横向滚动」开关：选中态 = 已锁。写偏好即生效（[build] 按键订阅）。
  FushiToolbarItem _horizontalScrollLockItem(bool locked) {
    return FushiToolbarItem(
      key: const ValueKey<String>('pdf_horizontal_scroll_lock'),
      icon: locked ? FushiIcons.lock : FushiIcons.lockOpen,
      label: t.pdf_horizontal_scroll_lock,
      selected: locked,
      onPressed: () => unawaited(
        ref
            .read(preferencesRepositoryProvider)
            .set(kPdfLockHorizontalScrollPref, !locked),
      ),
    );
  }

  /// 拖动页码滑块时的预览页（1 起）；松手才真正跳页，null = 未在拖动。
  double? _scrubPage;

  /// 底部悬浮翻页胶囊：上一页 / M3E 页码滑块 / 下一页。文档未就绪、只有一页或
  /// 用户点空白收起 chrome 时收起（弹簧下沉）。
  Widget _buildFloatingPager() {
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    return Positioned(
      key: const ValueKey<String>('pdf_floating_pager'),
      left: viewPadding.left + kFushiFloatingToolbarEdgeMargin,
      right: viewPadding.right + kFushiFloatingToolbarEdgeMargin,
      bottom: viewPadding.bottom + kFushiFloatingToolbarEdgeMargin,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _pdfController,
          builder: (BuildContext context, Widget? child) {
            final bool ready = _pdfController.isReady;
            final int pageCount = ready ? _pdfController.pageCount : 0;
            final int page = (ready ? _pdfController.pageNumber : null) ?? 1;
            final bool show = ready && pageCount > 1 && _chromeVisible;
            final Widget pager = FushiChromeReveal(
              visible: show,
              from: AxisDirection.down,
              child: !show
                  ? const SizedBox.shrink()
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: FushiFloatingPill(
                          color: fushiFloatingToolbarPalette(context).container,
                          child: Row(
                            children: <Widget>[
                              FushiIconButtonControl(
                                tooltip: t.manga_previous_page,
                                icon: const FushiIcon(FushiIcons.chevronLeft),
                                onPressed: page <= 1
                                    ? null
                                    : () => unawaited(
                                        _pdfController.goToPage(
                                          pageNumber: page - 1,
                                        ),
                                      ),
                              ),
                              Expanded(
                                child: FushiSlider(
                                  key: const ValueKey<String>(
                                    'pdf_page_slider',
                                  ),
                                  value: (_scrubPage ?? page.toDouble())
                                      .clamp(1.0, pageCount.toDouble())
                                      .toDouble(),
                                  min: 1,
                                  max: pageCount.toDouble(),
                                  onChanged: (double v) =>
                                      setState(() => _scrubPage = v),
                                  onChangeEnd: (double v) {
                                    setState(() => _scrubPage = null);
                                    unawaited(
                                      _pdfController.goToPage(
                                        pageNumber: v.round(),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              FushiIconButtonControl(
                                tooltip: t.manga_next_page,
                                icon: const FushiIcon(FushiIcons.chevronRight),
                                onPressed: page >= pageCount
                                    ? null
                                    : () => unawaited(
                                        _pdfController.goToPage(
                                          pageNumber: page + 1,
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            );
            // 有声书播放条叠在翻页胶囊上方（本书挂了有声书才出现）；搜索有结果时
            // 命中导航胶囊夹在中间。
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildAudiobookBar(),
                PdfSearchNavigator(
                  controller: _search,
                  visible: _chromeShown,
                  onPrevious: () =>
                      unawaited(_revealSearchHit(_search.previous())),
                  onNext: () => unawaited(_revealSearchHit(_search.next())),
                  onShowResults: () => unawaited(_openSearch()),
                  onClose: _search.clear,
                ),
                pager,
              ],
            );
          },
        ),
      ),
    );
  }

  /// 页码「12 / 345」（纯数字，无需 i18n）；拖动滑块时显示预览页；未就绪时 null。
  String? _pageIndicatorText() {
    if (!_pdfController.isReady) return null;
    final double? scrub = _scrubPage;
    final int? page = scrub != null ? scrub.round() : _pdfController.pageNumber;
    if (page == null) return null;
    return '$page / ${_pdfController.pageCount}';
  }

  Widget _buildViewer(bool horizontalScrollLocked) {
    return FutureBuilder<_PdfBookLoad?>(
      future: _loadFuture,
      builder: (BuildContext context, AsyncSnapshot<_PdfBookLoad?> snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return buildLoading();
        }
        final _PdfBookLoad? load = snapshot.data;
        if (load == null) {
          return Center(child: Text(t.book_file_not_found));
        }
        // 锁定横向滚动：手势 / 滚轮 / 方向键三条平移入口一起从同一份锁派生。
        final PdfHorizontalScrollLock scrollLock = PdfHorizontalScrollLock(
          locked: horizontalScrollLocked,
        );
        return PdfViewer.file(
          load.path,
          controller: _pdfController,
          params: PdfViewerParams(
            backgroundColor: const Color(0xFF3A3A3A),
            panAxis: scrollLock.panAxis,
            interactionDelegateProvider: scrollLock.interactionDelegateProvider,
            onKey: scrollLock.onKey,
            calculateInitialPageNumber: _initialPageNumber,
            sizeDelegateProvider: _restoreAnchor,
            onViewerReady: _onViewerReady,
            onPageChanged: _onPageChanged,
            // 有声书字幕句高亮画在页面上（随缩放 / 滚动由 pdfrx 一起重绘）。
            pagePaintCallbacks: _pagePaintCallbacks,
            // 单击正文即查词（没命中字则切换 chrome）；点页面外背景切换 chrome。
            // 返回 true 吃掉 tap，阻止 pdfrx 默认清选区行为。
            onGeneralTap:
                (
                  BuildContext context,
                  PdfViewerController controller,
                  PdfViewerGeneralTapHandlerDetails details,
                ) {
                  if (details.type != PdfViewerGeneralTapType.tap) return false;
                  if (details.tapOn == PdfViewerPart.background) {
                    _toggleChrome();
                    return false;
                  }
                  unawaited(_onDocumentTap(details.documentPosition));
                  return true;
                },
          ),
        );
      },
    );
  }
}

/// 有声书当前句在 PDF 上的高亮：页（0 起）→ 该页 PDF 坐标下的逐行矩形。跨页句
/// 有多页；按页序插入，首项是句首所在页。
class _PdfCueHighlight {
  const _PdfCueHighlight({required this.rectsByPage});

  final Map<int, List<PdfRect>> rectsByPage;
}

/// [_ReaderPdfPageState._load] 的结果：PDF 磁盘路径 + 其 `EpubBooks` 行。
class _PdfBookLoad {
  const _PdfBookLoad({required this.path, required this.row});

  final String path;
  final EpubBookRow row;
}

/// PDF 书签弹层：列出本书书签（按创建时间倒序），点击跳页、可编辑标题 / 备注，删除即时
/// 从列表移除。
class _PdfBookmarkSheet extends StatefulWidget {
  const _PdfBookmarkSheet({
    required this.bookmarks,
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
  });

  final List<Bookmark> bookmarks;
  final void Function(Bookmark bookmark) onSelect;

  /// 把编辑落库，返回改后的书签（没写成为 null）。
  final Future<Bookmark?> Function(Bookmark bookmark, BookmarkTextEdit edit)
  onEdit;
  final Future<void> Function(Bookmark bookmark) onDelete;

  @override
  State<_PdfBookmarkSheet> createState() => _PdfBookmarkSheetState();
}

class _PdfBookmarkSheetState extends State<_PdfBookmarkSheet> {
  late final List<Bookmark> _items = List<Bookmark>.of(widget.bookmarks);

  Future<void> _edit(Bookmark bookmark) async {
    final BookmarkTextEdit? edit = await showBookmarkEditDialog(
      context: context,
      bookmark: bookmark,
      autoTitle: bookmark.label,
    );
    if (edit == null) return;
    final Bookmark? saved = await widget.onEdit(bookmark, edit);
    if (saved == null || !mounted) return;
    setState(() {
      final int index = _items.indexOf(bookmark);
      if (index >= 0) _items[index] = saved;
    });
  }

  Future<void> _delete(Bookmark bookmark) async {
    if (!await confirmBookmarkRemoval(context, bookmark)) return;
    await widget.onDelete(bookmark);
    if (!mounted) return;
    setState(() => _items.remove(bookmark));
  }

  /// 副标题：改过名的补上页码标签，再接备注；都没有为 null。
  Widget? _subtitle(Bookmark bookmark) {
    final String text = <String>[
      if (bookmark.customTitle != null) bookmark.label,
      if (bookmark.note != null) bookmark.note!,
    ].join('\n');
    return text.isEmpty ? null : Text(text);
  }

  @override
  Widget build(BuildContext context) {
    // adaptiveModalSheet：窄屏 M3E 底部弹层 / 宽屏居中浮动面板（圆角 28 + 图标
    // hero，由 FushiModalSheetFrame 的 leadingIcon 给）。书签是分段卡列表（首尾
    // 大圆角、行间 2），错峰进场。
    return FushiModalSheetFrame(
      title: t.pdf_bookmarks,
      leadingIcon: FushiIcons.bookmark,
      maxHeightFactor: 0.82,
      body: _items.isEmpty
          ? ReaderPanelEmpty(
              icon: FushiIcons.bookmark,
              message: t.pdf_bookmarks_empty,
            )
          : FushiEntranceScope(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _items.length,
                itemBuilder: (BuildContext context, int index) {
                  final Bookmark bookmark = _items[index];
                  return FushiStaggeredEntrance(
                    index: index,
                    child: FushiGroupedListItem(
                      index: index,
                      count: _items.length,
                      child: FushiListItem(
                        leading: const FushiListLeadingIcon(
                          FushiIcons.bookmark,
                        ),
                        title: Text(bookmark.displayTitle),
                        subtitle: _subtitle(bookmark),
                        subtitleMaxLines: 12,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            FushiIconButtonControl(
                              tooltip: t.reader_bookmark_edit,
                              icon: const FushiIcon(FushiIcons.edit),
                              onPressed: () => unawaited(_edit(bookmark)),
                            ),
                            FushiIconButtonControl(
                              tooltip: t.dialog_delete,
                              icon: const FushiIcon(FushiIcons.delete),
                              onPressed: () => unawaited(_delete(bookmark)),
                            ),
                          ],
                        ),
                        onTap: () => widget.onSelect(bookmark),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

/// PDF 目录弹层：把 pdfrx 的树形 [PdfOutlineNode] 拍平成带缩进的可点列表。
///
/// 用缩进而非可展开树：PDF 目录通常只有 2-3 层且条目不多，拍平一次可见全貌、点一下
/// 就跳，比逐层展开少两次交互。当前页所在的目录项高亮（与小说阅读器目录同一套
/// [ReaderPanelListItem]）。
class _PdfOutlineSheet extends StatelessWidget {
  const _PdfOutlineSheet({
    required this.nodes,
    required this.onSelect,
    this.currentPage,
  });

  final List<PdfOutlineNode> nodes;
  final void Function(PdfOutlineNode node) onSelect;

  /// 打开时的当前页（1 起）；null = 未知（不高亮）。
  final int? currentPage;

  /// 深度优先拍平，记录每个节点的层级用于缩进。
  static List<({PdfOutlineNode node, int depth})> _flatten(
    List<PdfOutlineNode> nodes, [
    int depth = 0,
  ]) {
    final List<({PdfOutlineNode node, int depth})> out =
        <({PdfOutlineNode node, int depth})>[];
    for (final PdfOutlineNode node in nodes) {
      out.add((node: node, depth: depth));
      if (node.children.isNotEmpty) {
        out.addAll(_flatten(node.children, depth + 1));
      }
    }
    return out;
  }

  /// 当前页落在哪一条目录项里：拍平序中页码不超过当前页的最后一条。
  static int? _currentIndex(
    List<({PdfOutlineNode node, int depth})> flat,
    int? currentPage,
  ) {
    if (currentPage == null) return null;
    int? best;
    for (int i = 0; i < flat.length; i++) {
      final int? page = flat[i].node.dest?.pageNumber;
      if (page != null && page <= currentPage) best = i;
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final List<({PdfOutlineNode node, int depth})> flat = _flatten(nodes);
    final int? current = _currentIndex(flat, currentPage);
    return FushiModalSheetFrame(
      title: t.pdf_outline,
      leadingIcon: FushiIcons.listView,
      maxHeightFactor: 0.82,
      body: FushiEntranceScope(
        child: ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          itemCount: flat.length,
          itemBuilder: (BuildContext context, int index) {
            final ({PdfOutlineNode node, int depth}) entry = flat[index];
            final int? pageNumber = entry.node.dest?.pageNumber;
            return readerPanelStagger(
              index,
              ReaderPanelListItem(
                title: entry.node.title,
                indent: entry.depth * 16.0,
                current: index == current,
                trailing: pageNumber != null
                    ? Text(
                        '$pageNumber',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      )
                    : null,
                onTap: () => onSelect(entry.node),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// PDF 阅读页对桌面控制通道（`fushi_cli reader ...`）的遥控实现：翻页与跳页都转调
/// 浮动翻页条上「上一页 / 下一页 / 拖动滑块」背后的同一个
/// `PdfViewerController.goToPage`。文档还没就绪时快照为 null、动作为 no-op。
class _PdfPageSessionRemote implements ReaderSessionRemote {
  _PdfPageSessionRemote(this._state);

  final _ReaderPdfPageState _state;

  PdfViewerController? get _ready {
    if (!_state.mounted) return null;
    final PdfViewerController controller = _state._pdfController;
    return controller.isReady ? controller : null;
  }

  @override
  ReaderSessionSnapshot? snapshot() {
    final PdfViewerController? controller = _ready;
    if (controller == null) return null;
    return ReaderSessionSnapshot(
      kind: ReaderSessionKind.pdf,
      bookKey: _state.widget.bookKey,
      title: _state._bookRow?.title,
      contentReady: true,
      pageIndex: (controller.pageNumber ?? 1) - 1,
      pageCount: controller.pageCount,
    );
  }

  @override
  Future<void> turnPage({required bool forward}) async {
    final PdfViewerController? controller = _ready;
    if (controller == null) return;
    final int page = controller.pageNumber ?? 1;
    final int target = forward ? page + 1 : page - 1;
    if (target < 1 || target > controller.pageCount) return;
    await controller.goToPage(pageNumber: target);
  }

  @override
  Future<bool> goToPage(int pageIndex) async {
    final PdfViewerController? controller = _ready;
    if (controller == null ||
        pageIndex < 0 ||
        pageIndex >= controller.pageCount) {
      return false;
    }
    await controller.goToPage(pageNumber: pageIndex + 1);
    return true;
  }

  @override
  Future<bool> goToChapter(int chapterIndex, {double progress = 0}) async =>
      false;

  @override
  Future<bool> goToBookPercent(double percent) async => false;
}
