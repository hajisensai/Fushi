import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:flutter/rendering.dart' show RenderBox;

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mined_card_undo.dart' show mineResultToastAction;
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart'
    show MangaAudioRegistration, loadMangaAudio;
import 'package:fushi/src/media/manga/audio/manga_audio_mining.dart';
import 'package:fushi/src/media/manga/manga_mining_crop.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart'
    show mangaSentenceGroupBlockIndices, mangaSentenceGroupNormalizedRect;
import 'package:fushi/src/media/manga/manga_panel_model_service.dart'
    show downloadMangaPanelModel;
import 'package:fushi/src/media/manga/manga_reading_mode.dart'
    show isMangaStripPage;
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/manga_lookup_pause.dart'
    show MangaLookupSentence;
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart'
    show resolveMangaPageImage;
import 'package:fushi/src/media/manga/reader/page/manga_mining_sentence.dart';
import 'package:fushi/src/media/manga/reader/page/manga_page_scratch_io.dart';
import 'package:fushi/src/media/manga/reader/page/manga_panel_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_selection_dispatch.dart';
import 'package:fushi/src/media/nsfw/nsfw_card_image.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/popup_mine_task.dart';
import 'package:fushi/src/mining/mining_playback_volume_gain.dart'
    show audiobookMiningClipGainDb, audiobookPlaybackVolumeCurve;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/base_source_page.dart' show LookupOrigin;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:fushi/src/second_screen/companion/companion_lookup_routing.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show AudiobookRepository, kFavoriteSentenceSourceManga;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_page_crop.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart'
    show kMangaPanelModelManifest;
import 'package:path/path.dart' as p;

/// 漫画页交给 [MangaLookupMiningController] 的最小视图：当前正文、页源与卡图来源、
/// 书身份 / 出处复习会话、查词弹窗栈（基类 `BaseSourcePageState` 的同名成员直接
/// 满足）以及朗读的「查词暂停」接线。查词制卡本身不持有正文 payload，也不碰 widget 树。
abstract interface class MangaLookupMiningHost {
  /// 页面还挂着（`State.mounted`）。
  bool get lookupHostAlive;

  /// 本页的书身份（句子音频按它找漫画有声登记、制卡历史按它记出处）。
  String get lookupHostBookKey;

  /// 当前正文（页表 + OCR 块）。
  MokuroPayload? get lookupHostPayload;

  /// 本卷页图目录（本地卷按 manga.json 解析页图）。
  String? get lookupHostImagesDir;

  /// 当前页源（在线章节按需物化页图）。
  MangaReaderSession? get lookupHostPageSession;

  /// 书架在线条目的当前章 key（本地卷为 null）。
  String? get lookupHostChapterKey;

  /// 读者眼前的页（0-based）。
  int get lookupHostCurrentPage;

  /// 当前 spread 首页图的绝对路径（旧 payload 不知道命中页时的卡图兜底）。
  String? get lookupHostCurrentPageImagePath;

  /// 现取当前页图（在线直读章翻页那一刻当前页可能还没落进会话缓存）。
  Future<File?> lookupHostCurrentPageFile();

  /// 当前章是在线直读章（不取漫画有声成品音频）。
  bool get lookupHostStreamingChapter;

  /// 持久书行的 uid（出处链接；在线阅读没有持久书行时为 null）。
  String? get lookupHostBookUid;

  /// 书名（制卡出处 / 书名标签，raw 标题）。
  String? get lookupHostBookTitle;

  /// 出处复习会话（制卡改写复习卡）；不在复习时为 null。
  SourceReviewSession? get lookupHostReviewSession;

  /// 当前 Anki 后端。
  BaseAnkiRepository get lookupHostAnkiRepository;

  /// 屏幕尺寸（弹窗栈与 WebView 同是全出血 sibling，坐标空间就是整屏）。
  Size get lookupHostScreenSize;

  /// JS 客户区到屏幕的实际布局变换。
  RenderBox? get mangaViewport;

  /// 正文 WebView（画 / 清被查词高亮）；页面卸载后为 null。
  InAppWebViewController? get lookupHostWebView;

  /// 查词所在句子交给当前媒体源（收藏 / 制卡的句子来源）。
  void lookupHostSetCurrentSentence(String sentence);

  /// 查后从句首重播要知道查的是哪句（弹窗或副屏随后打开时认领，BUG-5024）。
  void lookupHostNoteSentence(MangaLookupSentence? sentence);

  /// 页内查词弹窗将要打开：朗读同步按住（关弹窗由页面的 `onAllPopupsDismissed` 放手）。
  void lookupHostOpenedOnPage();

  /// 本卷正在朗读时播放器的音量（句子音频跟随播放音量）；没在朗读时为 null。
  double? get lookupHostReadAloudVolume;

  // ── 基类 BaseSourcePageState 的同名成员 ─────────────────────────────

  /// 本页查词记账用的书身份。
  ({String? bookKey, String? title})? get lookupBookIdentity;

  /// 顶层弹窗锚点在「优先避让的大矩形」与「被点字形」之间二选一（BUG-3604），按本页
  /// 实际的弹窗尺寸 / 边距判断。
  Rect choosePopupAnchor({
    required Rect preferred,
    required Rect? fallback,
    required Size screen,
    bool verticalWriting,
  });

  /// 收起比 [keepCount] 更深的弹窗层。
  void prunePopupStack(int keepCount);

  /// 在 [selectionRect] 上查 [searchTerm] 并开查词弹窗；返回命中高亮长度（UTF-16）。
  Future<int> searchDictionaryResult({
    required String searchTerm,
    required Rect selectionRect,
    LookupOrigin origin,
  });

  /// 对话框打开期间把查词弹窗停靠屏外（BUG-797）。
  Future<R> runWithLookupPopupHidden<R>(Future<R> Function() body);
}

/// 漫画阅读页的查词与制卡（L7，会话态）：OCR 选区 → 查词弹窗（含手柄查词模式的
/// 截断与命中长度）、被查词高亮、制卡页与句子矩形 / 块的定格、「高级制卡」的漫画图片
/// 分区（原页图 + 裁切预选）、一键制卡 / 覆写（卡图裁切 / 打码 / NSFW 模糊、漫画有声
/// 句子音频、出处链接）与制卡统计 / 制卡历史都在这里。
///
/// 页面只把 WebView 的 `onTextSelected` 交进来，`BaseSourcePageState` 的覆写只留一行
/// 转发（基类契约）。
final class MangaLookupMiningController {
  MangaLookupMiningController({
    required MangaLookupMiningHost host,
    required PreferencesRepository prefs,
    required FushiDatabase database,
    required MangaPanelNavigator panels,
    required LookupMatchSearchHost matchSearch,
  }) : _host = host,
       _prefs = prefs,
       _database = database,
       _panels = panels,
       _matchSearch = matchSearch;

  final MangaLookupMiningHost _host;
  final PreferencesRepository _prefs;
  final FushiDatabase _database;
  final MangaPanelNavigator _panels;
  final LookupMatchSearchHost _matchSearch;

  /// 最近一次非空 OCR 选区所在的精确页及其卡图。页码非 null 而路径为 null 表示
  /// 精确页不可用，此时宁可不附图，也不能静默回退到双页 spread 的另一页。
  int? _miningPageIndex;

  /// 最近一次 OCR 选区那句话的文本矩形（相对原页图的 0..1，见
  /// [mangaSentenceGroupNormalizedRect]）及其所在页。制卡裁切的预选 / 自动裁到分镜都
  /// 从它出发；页码与 [_miningPageIndex] 对不上时视为没有。
  ({int pageIndex, Rect rect})? _miningTextRect;

  /// 最近一次 OCR 选区那句话的 OCR 块下标（同 [_miningTextRect] 的那次分组，见
  /// [mangaSentenceGroupBlockIndices]）及其所在页。制卡取漫画有声成品的句子音频用
  /// （[resolveMangaMiningAudioClip]）；页码与 [_miningPageIndex] 对不上时视为没有。
  ({int pageIndex, List<int> blocks})? _miningSentenceBlocks;
  String? _miningChapterId;
  Future<String?>? _miningPageImagePath;

  /// 最近一次查词的句子与词在句中偏移，喂制卡（[AnkiMiningContext]）。
  String _lastSentence = '';
  int _lastSentenceOffset = 0;

  /// 漫画同一页会混排竖排对白、横排拟声/标题，不能像 EPUB 一样从整页设置
  /// 推导。每次 OCR 命中都从 payload 更新，根弹窗据此左右/上下避让。
  bool _popupVerticalWriting = false;

  /// 最近一次查词命中是不是竖排（基类 `popupVerticalWriting` 的真值）。
  bool get popupVerticalWriting => _popupVerticalWriting;

  // ── 查词 ──────────────────────────────────────────────────────────────

  /// 查词与在线页物化并发（BUG-2555）。每次选区持有自己的 Future，慢的旧页落地
  /// 不写共享字段，也不会让下一次查词把正在等待中的制卡请求换成新页。
  Future<void> _selectPageForMining(int? pageIndex) async {
    _miningPageIndex = pageIndex;
    _miningChapterId = _host.lookupHostChapterKey;
    _miningPageImagePath = pageIndex == null
        ? null
        : _resolveMiningPage(pageIndex);
    await _miningPageImagePath;
  }

  Future<String?> _resolveMiningPage(int pageIndex) async {
    final MokuroPayload? payload = _host.lookupHostPayload;
    final String? imagesDir = _host.lookupHostImagesDir;
    if (pageIndex < 0) return null;
    if (payload != null &&
        imagesDir != null &&
        pageIndex < payload.images.length) {
      final String? local = resolveMangaPageImage(
        payload,
        imagesDir,
        pageIndex,
      );
      if (local != null) return local;
    }
    final MangaReaderSession? session = _host.lookupHostPageSession;
    if (session == null || pageIndex >= session.pageCount) return null;
    try {
      final File? file = await session.localFile(pageIndex);
      return file != null && await file.exists() ? file.path : null;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.selectedCardImage',
        error,
        stack,
      );
      return null;
    }
  }

  /// 处理 OCR 文字命中后的选词 payload：记录所在句子（喂制卡/收藏）并在选区矩形上开查词
  /// 弹窗。词/句/矩形契约由纯函数 [dispatchMangaSelection] 承担（可单测）。返回命中
  /// 高亮长度（字素数），没查 / 无结果时为 0。
  ///
  /// [maxQueryGraphemes] 是手柄查词模式的右端上限。路由去副屏（副屏不回报命中长度）
  /// 时，[measureMatch]（手柄查词模式）为 true 就在本机按同一查询量出命中长度
  /// （[measureLookupMatchGraphemes]），否则 0。
  Future<int> processSelection(
    ReaderSelectionData data, {
    int? maxQueryGraphemes,
    bool measureMatch = false,
  }) async {
    if (!_host.lookupHostAlive) return 0;
    int matched = 0;
    _miningTextRect = _sentenceRectOf(data);
    _miningSentenceBlocks = _sentenceBlocksOf(data);
    // 查后从句首重播要知道查的是哪句（弹窗或副屏随后打开时认领，BUG-5024）。
    _host.lookupHostNoteSentence(_miningSentenceBlocks);
    final Size screen = _host.lookupHostScreenSize;
    final RenderBox? viewport = _host.mangaViewport;
    if (viewport == null) return 0;
    final MangaViewportTransform transform = MangaViewportTransform(viewport);
    await dispatchMangaSelection(
      data,
      fallbackScreen: viewport.size,
      transform: transform,
      maxQueryGraphemes: maxQueryGraphemes,
      selectPageForMining: _selectPageForMining,
      // 弹窗栈与 WebView 同是全出血 sibling（见 build 里的「屏幕尺寸 Stack」），
      // 坐标空间就是整屏 [screen]。
      chooseAnchor: (Rect groupRect, Rect? glyphRect, bool verticalWriting) =>
          _host.choosePopupAnchor(
            preferred: groupRect,
            fallback: glyphRect,
            screen: screen,
            verticalWriting: verticalWriting,
          ),
      setSentence: (String sentence) {
        // TODO-956 下限兜底：句子派生不出时退回词本身，绝不让收藏/制卡拿到空句。
        final MangaMiningSentence cut = cutMangaMiningSentence(
          sentence,
          data.mangaSentenceTapOffset,
          MangaMiningSentenceScope.fromKey(_prefs.mangaMiningSentenceScope),
        );
        final String resolved =
            ReaderSelectionScripts.resolveCurrentSentenceText(
              cut.sentence,
              data.text,
            );
        _lastSentence = resolved;
        _lastSentenceOffset = data.mangaSentenceTapOffset == null
            ? data.sentenceOffset
            : cut.offset;
        _host.lookupHostSetCurrentSentence(resolved);
      },
      search: (String term, Rect selectionRect, bool verticalWriting) async {
        // Dual-screen: the companion's Lookup tab shows it when it is up.
        if (await routeCompanionLookup(text: term, sentence: _lastSentence)) {
          if (measureMatch && _host.lookupHostAlive) {
            matched = await measureLookupMatchGraphemes(_matchSearch, term);
          }
          return;
        }
        if (!_host.lookupHostAlive) return;
        // 查词时暂停在发起这一刻同步按住（与小说阅读器 `_pauseForLookup` 同一时点）：
        // 不等弹窗报「渲染完成」——热槽复用 / 渲染超时兜底 / 无结果占位都不报或报得
        // 很晚，播放会一直响到关弹窗（反馈 WrLFAXNkSw）。路由到副屏的查词由副屏那边
        // 的 companion 来源按住，这里只管页内弹窗；关弹窗仍由页面的
        // `onAllPopupsDismissed` 放手。
        _host.lookupHostOpenedOnPage();
        _popupVerticalWriting = verticalWriting;
        _host.prunePopupStack(0);
        final int highlightCount = await _host.searchDictionaryResult(
          searchTerm: term,
          selectionRect: selectionRect,
          // Shift 悬停扫过 OCR 字时 JS 回传 fromHover，记成悬停查词。
          origin: data.fromHover ? LookupOrigin.hover : LookupOrigin.explicit,
        );
        matched = lookupMatchedGraphemes(term, highlightCount);
        if (!_host.lookupHostAlive) return;
        unawaited(_highlightSelection(highlightCount));
      },
    );
    return matched;
  }

  /// BUG-2554：查词后把命中的字符 Range 放进 CSS Highlight（覆盖层文档里有对应的
  /// `::highlight(fushi-selection)` 规则）。与阅读器 `_highlightAndShowPopup` 同一
  /// 解耦范式：弹窗先显示，高亮异步一跳后落地；count<=0（无词典结果）不画。
  Future<void> _highlightSelection(int highlightCount) async {
    final InAppWebViewController? controller = _host.lookupHostWebView;
    if (highlightCount <= 0 || controller == null) return;
    try {
      await controller.evaluateJavascript(
        source: ReaderSelectionScripts.highlightInvocation(highlightCount),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.highlight', e, stack);
    }
  }

  /// 整条查词弹窗栈关闭：清掉覆盖层里的被查词高亮（BUG-2554；半销毁 WebView 上
  /// eval 抛也不能阻断调用方的焦点归还）。
  Future<void> clearHighlight() async {
    try {
      await _host.lookupHostWebView?.evaluateJavascript(
        source: ReaderSelectionScripts.clearInvocation(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.clearHighlight', e, stack);
    }
  }

  /// 选区那句话在原页图上的归一化矩形：组号映射回该页 OCR 块求并集（同一次分组，
  /// 见 [mangaSentenceGroupBlockIndices]）。旧 payload / 无 OCR 时为 null。
  ({int pageIndex, Rect rect})? _sentenceRectOf(ReaderSelectionData data) {
    final int? pageIndex = data.mangaPageIndex;
    final int? group = data.mangaSentenceGroup;
    final MokuroPayload? payload = _host.lookupHostPayload;
    if (pageIndex == null ||
        group == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return null;
    }
    final Rect? rect = mangaSentenceGroupNormalizedRect(
      payload.images[pageIndex],
      group,
    );
    return rect == null ? null : (pageIndex: pageIndex, rect: rect);
  }

  /// 选区那句话的 OCR 块下标（与 [_sentenceRectOf] 同一次分组）。旧 payload / 无 OCR /
  /// 组号映射不到块时为 null。
  ({int pageIndex, List<int> blocks})? _sentenceBlocksOf(
    ReaderSelectionData data,
  ) {
    final int? pageIndex = data.mangaPageIndex;
    final int? group = data.mangaSentenceGroup;
    final MokuroPayload? payload = _host.lookupHostPayload;
    if (pageIndex == null ||
        group == null ||
        payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return null;
    }
    final List<int> blocks = mangaSentenceGroupBlockIndices(
      payload.images[pageIndex],
      group,
    );
    return blocks.isEmpty ? null : (pageIndex: pageIndex, blocks: blocks);
  }

  // ── 制卡 ──────────────────────────────────────────────────────────────

  /// 制卡句子音频：本卷登记过漫画有声成品、清单仍对得上本卷当前 OCR、查词句子的块落
  /// 在某一句里时，从那一句的音频裁出（[resolveMangaMiningAudioClip]），写进新临时目录。
  /// 其余情况（含在线直读章、裁片失败）返回 null，卡片照常做、不带句子音频——句子音频
  /// 不做 TTS 兜底（BUG-172）。参数都是调用方在第一个 await 前定格的快照。
  ///
  /// 句子音频跟随播放音量（d7mXlstcv9，与有声书卡同一开关同一套换算）：[liveVolume]
  /// 是本卷正在朗读时播放器的音量；没在朗读时取本卷记住的有声音量（下次起播就是它，
  /// 所听即所得）。开关关 → 原始电平。
  Future<String?> _mangaSentenceAudio({
    required MangaMiningFiles files,
    required MiningMediaCompression compression,
    required MangaAudioRegistration? registration,
    required String bookKey,
    required bool followVolume,
    required int headPadMs,
    required int tailPadMs,
    required MokuroPayload? payload,
    required int pageIndex,
    required List<int> blocks,
    required double? liveVolume,
  }) async {
    if (payload == null) return null;
    try {
      final MangaMiningAudioClip? clip = resolveMangaMiningAudioClip(
        registration: registration,
        payload: payload,
        pageIndex: pageIndex,
        blocks: blocks,
        headPadMs: headPadMs,
        tailPadMs: tailPadMs,
      );
      if (clip == null || !await File(clip.inputPath).exists()) return null;
      final Directory dir = await files.directory();
      final double? gainDb = audiobookMiningClipGainDb(
        followPlayback: followVolume,
        volume: followVolume
            ? liveVolume ??
                  await AudiobookRepository(_database).readVolume(bookKey)
            : null,
        curve: audiobookPlaybackVolumeCurve,
      );
      String? failure;
      final String? path = await TtsChannel.instance.extractAudioSegment(
        inputPath: clip.inputPath,
        startMs: clip.range.startMs,
        endMs: clip.range.endMs,
        outputPath: p.join(
          dir.path,
          'sentence.${compression.audioFormat.extension}',
        ),
        audioChannels: compression.audioChannels,
        audioBitrate: compression.audioBitrate,
        gainDb: gainDb,
        onFailure: (String summary) => failure = summary,
      );
      if (path == null) {
        ErrorLogService.instance.logDiagnostic(
          'MangaFushiPage.miningSentenceAudio',
          'sentence audio export failed: ${failure ?? 'unknown'}',
        );
        return null;
      }
      return path;
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.miningSentenceAudio',
        error,
        stack,
      );
      return null;
    }
  }

  /// 「高级制卡」对话框的漫画图片分区：原页图 + 裁切预选。漫画没有句子音频 / 视频图。
  /// 只在知道查词命中的是哪一页时提供（旧 payload 不知道页，裁了也对不上）。
  Future<AdvancedMiningSections> buildAdvancedMiningSections() async {
    final int? pageIndex = _miningPageIndex;
    final MangaReaderSession? session = _host.lookupHostPageSession;
    if (pageIndex == null ||
        session == null ||
        pageIndex < 0 ||
        pageIndex >= session.pageCount) {
      return AdvancedMiningSections.none;
    }
    final ({int pageIndex, Rect rect})? text = _miningTextRect;
    final Rect? textRect = text != null && text.pageIndex == pageIndex
        ? text.rect
        : null;
    final bool panelModelAvailable = await _panels.ensureDetector() != null;
    if (!_host.lookupHostAlive) return AdvancedMiningSections.none;

    // 预览与预选共用一次取页（在线章节可能要走网络 / 会话缓存）。
    Future<Uint8List?>? pageBytes;
    Future<Uint8List?> loadPage() =>
        pageBytes ??= loadMangaMiningPageBytes(session, pageIndex);

    Future<MangaCropSuggestions?> loadSuggestions() async {
      final Uint8List? bytes = await loadPage();
      if (bytes == null || !_host.lookupHostAlive) return null;
      final ({int width, int height})? size = await mangaPageOrientedSizeAsync(
        bytes,
      );
      if (size == null || !_host.lookupHostAlive) return null;
      final List<Rect> panels = await _miningPanels(pageIndex);
      return computeMangaCropSuggestions(
        pageIndex: pageIndex,
        pageSize: Size(size.width.toDouble(), size.height.toDouble()),
        panels: panels,
        textRect: textRect,
      );
    }

    return AdvancedMiningSections(
      mangaImage: AdvancedMiningMangaImageSection(
        loadPage: loadPage,
        loadSuggestions: loadSuggestions,
        panelModelAvailable: panelModelAvailable,
        // 下载完成由 downloadMangaPanelModel 推进模型修订号，本页的「不可用」缓存随之
        // 失效（见 [MangaPanelNavigator]），紧接着的预选就能用上分镜。
        downloadPanelModel: kMangaPanelModelManifest.isVerified
            ? () => downloadMangaPanelModel()
            : null,
        panelModelSizeBytes: kMangaPanelModelManifest.bytes,
      ),
    );
  }

  /// 制卡页 [pageIndex] 是否条漫长条（按 mokuro 给的原始像素尺寸，见
  /// [isMangaStripPage]）。看的是页面形状而不是阅读模式：普通漫画用 webtoon 模式
  /// 读时每页仍有分镜格，照样可以裁到分镜。没有 payload / 页越界 → false。
  bool _isStripPage(int pageIndex) {
    final MokuroPayload? payload = _host.lookupHostPayload;
    if (payload == null || pageIndex < 0) return false;
    if (pageIndex >= payload.images.length) return false;
    final MokuroSize size = payload.images[pageIndex].size;
    return isMangaStripPage(width: size.width, height: size.height);
  }

  /// 制卡用的分镜（归一化 [Rect]，阅读顺序）。条漫长条页没有分镜格；模型不可用 /
  /// 检测失败时为空——调用方据此退回文本外扩（对话框）或整页（一键制卡）。
  Future<List<Rect>> _miningPanels(int pageIndex) async {
    if (_isStripPage(pageIndex)) return const <Rect>[];
    if (await _panels.ensureDetector() == null) return const <Rect>[];
    final PanelDetectionResult result = await _panels.detect(pageIndex);
    if (!result.usable) return const <Rect>[];
    return result.panels.map(mangaPanelToRect).toList(growable: false);
  }

  /// 一键制卡「默认裁到所在分镜」：这句话所在分镜；没有文本位置 / 模型不可用 /
  /// 检测无命中一律 null（整页）。不按文本外扩去裁——自动裁错比不裁更糟。
  Future<Rect?> _autoPanelCropRect(
    String pageImage,
    Rect? textRect,
    PanelReadingDirection direction,
  ) async {
    if (textRect == null) return null;
    // 排队期间可以换章。分镜只用本次页文件，不能按页号再去当前章查图或缓存。
    final PanelDetector? detector = await _panels.ensureDetector();
    if (detector == null) return null;
    try {
      final PanelDetectionResult result = await detector.detectPrepared(
        pageKey: pageImage,
        direction: direction,
        prepare: () async {
          final Uint8List bytes = await File(pageImage).readAsBytes();
          return runIsolateWithRoots(() => preprocessPanelPageBytes(bytes));
        },
      );
      if (!result.usable) return null;
      return mangaContainingPanel(
        result.panels.map(mangaPanelToRect).toList(growable: false),
        textRect,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.miningPanels', error, stack);
      return null;
    }
  }

  /// 从原页图（[pageImage] 文件，不是屏幕渲染）裁出 [crop]，按制卡图片质量档缩放编码，
  /// 写进一个新临时目录。解码失败（如 AVIF）/ 读写失败返回 null，调用方用整页原图。
  Future<String?> _writeCroppedCover(
    String pageImage,
    Rect crop, {
    required MangaMiningFiles files,
    required MiningMediaCompression compression,
    List<MiningMosaicRegion> mosaic = const <MiningMosaicRegion>[],
  }) async {
    try {
      final Uint8List bytes = await File(pageImage).readAsBytes();
      final MangaPageCropResult? cropped = await cropMangaPageAsync(
        bytes,
        left: crop.left,
        top: crop.top,
        right: crop.right,
        bottom: crop.bottom,
        maxLongEdge: compression.screenshotMaxLongEdge,
        quality: compression.screenshotQuality,
        mosaic: mosaic,
      );
      if (cropped == null) {
        ErrorLogService.instance.logDiagnostic(
          'MangaFushiPage.cropCover',
          'page image not decodable (${p.extension(pageImage)}), '
              'using whole page',
        );
        return null;
      }
      final Directory dir = await files.directory();
      // 扩展名跟着真实编码走：两个 Anki 后端都按扩展名推导媒体类型。
      final File out = File(p.join(dir.path, 'card.${cropped.extension}'));
      await out.writeAsBytes(cropped.bytes, flush: true);
      return out.path;
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('MangaFushiPage.cropCover', error, stack);
      return null;
    }
  }

  /// 查词弹窗里点「+」制卡（[overwriteNote] 为 null）与覆写（非空，点 ✓ 选「覆盖
  /// 这张」）共用这一条。句子 = 最近一次查词的框内句（气泡即句子）；卡图 = **本次 OCR
  /// 命中页的文件路径**（旧 payload 才回退当前 spread 首页），直接传路径经
  /// [AnkiMiningContext.coverPath] 走 `{book-cover}`/`{card-image}` 通道。句子音频只在
  /// 本卷有漫画有声成品且命中这句时给（[_mangaSentenceAudio]），否则为 null。
  ///
  /// 句子、卡图（裁切 / 打码 / NSFW 模糊）、句子音频、出处链接都按同一份口径算，只有
  /// 最后一步分到 `mineEntry` / `updateMinedNote`。BUG-4933：此前覆写落到基类的空实现，
  /// 点了「覆盖」什么也不写、也不报错。覆写不计入制卡统计 / 历史，也不给「撤销」
  /// （撤销 = 删卡，会把被覆写的旧卡一并删掉）。出处复习会话里两者都改写复习卡。
  Future<MinePopupResult> mine(
    Map<String, String> fields, {
    AnkiNoteHandle? overwriteNote,
  }) async {
    fields = Map<String, String>.unmodifiable(fields);
    // 本次请求的「高级制卡」覆盖项、制卡页与句子矩形都在第一个 await 之前同步读齐：
    // 制卡排队期间用户可能已经点了别的字，页面状态会被新选区改写。
    final MiningRequestOverrides? overrides = MiningRequestOverrides.readFrom(
      fields,
    );
    final int? miningPageIndex = _miningPageIndex;
    final ({int pageIndex, Rect rect})? miningText = _miningTextRect;
    final Rect? miningTextRect =
        miningText != null && miningText.pageIndex == miningPageIndex
        ? miningText.rect
        : null;
    final ({int pageIndex, List<int> blocks})? miningBlocks =
        _miningSentenceBlocks;
    final List<int>? miningSentenceBlocks =
        miningBlocks != null && miningBlocks.pageIndex == miningPageIndex
        ? List<int>.unmodifiable(miningBlocks.blocks)
        : null;
    // 句子音频跟随播放音量：本卷正在朗读时的播放器音量，同样在第一个 await 前定格。
    final double? miningAudioVolume = _host.lookupHostReadAloudVolume;
    // 在线直读章不取成品音频（与 OCR「未下载不识别」一致）。
    final MokuroPayload? miningPayload = _host.lookupHostStreamingChapter
        ? null
        : _host.lookupHostPayload;
    final MangaCardImagePlan imagePlan = resolveMangaCardImagePlan(
      overrides: overrides,
      miningPageIndex: miningPageIndex,
      cropToPanelByDefault: _prefs.mangaMiningCropToPanel,
      stripPage: miningPageIndex != null && _isStripPage(miningPageIndex),
    );
    final String? planDiagnostic = imagePlan.diagnostic;
    if (planDiagnostic != null) {
      ErrorLogService.instance.logDiagnostic(
        'MangaFushiPage.miningCrop',
        planDiagnostic,
      );
    }
    final MangaMiningFiles files = MangaMiningFiles();
    final bool transient = _host.lookupHostStreamingChapter;
    final bool maskImages = _prefs.blurNsfwCardImages;
    final bool titleTag = _prefs.autoAddBookNameToTags;
    final bool followVolume = _prefs.miningAudioFollowPlaybackVolume;
    final int headPadMs = _prefs.miningAudioHeadPadMs;
    final int tailPadMs = _prefs.miningAudioTailPadMs;
    final MiningMediaCompression compression = MiningMediaCompression.resolve(
      imageTier: _prefs.miningImageQuality,
      audioTier: _prefs.miningAudioQuality,
      audioFormat: _prefs.miningAudioFormat,
    );
    final PanelReadingDirection direction = _panels.readingDirection;
    final ({String? bookKey, String? title})? identity =
        _host.lookupBookIdentity;
    final bool Function() isOrigin = PopupMineTask.captureOrigin();
    final BaseAnkiRepository repo = _host.lookupHostAnkiRepository;
    final SourceReviewSession? reviewSession = _host.lookupHostReviewSession;
    final String bookKey = _host.lookupHostBookKey;
    final String? bookUid = _host.lookupHostBookUid;
    final String? title = _host.lookupHostBookTitle;
    final int sentenceOffset = _lastSentenceOffset;
    final String rawPayloadJson = jsonEncode(fields);
    final CardSourceLink? sourceLink = bookUid == null
        ? null
        : CardSourceLink(
            kind: CardSourceKind.manga,
            uid: bookUid,
            bookKey: bookKey,
            sourceId:
                reviewSession?.link.sourceId ?? CardSourceLink.newSourceId(),
            pageIndex: _miningPageIndex ?? _host.lookupHostCurrentPage,
            chapterId: _miningPageIndex == null
                ? _host.lookupHostChapterKey
                : _miningChapterId,
          );
    try {
      final String sentence = _lastSentence.isNotEmpty
          ? _lastSentence
          : (fields['sentence'] ?? '');

      String? coverPath;
      String? pageImage;
      if (imagePlan.kind != MangaCardImageKind.omit) {
        if (miningPageIndex != null) {
          pageImage = await _miningPageImagePath;
        } else {
          pageImage = _host.lookupHostCurrentPageImagePath;
          if (pageImage == null && transient) {
            pageImage = (await _host.lookupHostCurrentPageFile())?.path;
          }
        }
        if (pageImage != null) {
          pageImage = await files.retainPage(pageImage, transient: transient);
        }
      }
      if (!isOrigin()) return const MinePopupResult.cancelled();
      if (reviewSession == null) PopupMineTask.accept();

      if (pageImage != null && File(pageImage).existsSync()) {
        // mokuro 页图自带合法图片扩展名；仅无扩展名的裁剪输出需要补 .png（M2）。
        coverPath = await ensureMangaCoverPng(pageImage);
        final Rect? cropRect = switch (imagePlan.kind) {
          MangaCardImageKind.crop => imagePlan.crop,
          MangaCardImageKind.autoPanel => await _autoPanelCropRect(
            pageImage,
            miningTextRect,
            direction,
          ),
          MangaCardImageKind.wholePage || MangaCardImageKind.omit => null,
        };
        if (cropRect != null) {
          // 从原图裁；任何一步失败都保留上面的整页原图，不让裁切弄丢卡图。
          // 例外：用户打了码——失败就不要卡图，绝不把没打码的整页送进卡片。
          final String? cropped = await _writeCroppedCover(
            pageImage,
            cropRect,
            files: files,
            compression: compression,
            mosaic: imagePlan.mosaic,
          );
          if (cropped != null) {
            coverPath = cropped;
          } else if (imagePlan.mosaic.isNotEmpty) {
            coverPath = null;
            ErrorLogService.instance.logDiagnostic(
              'MangaFushiPage.miningMosaic',
              'mosaic failed, card image omitted',
            );
          }
        }
      }

      // NSFW 漫画 +「制卡图片也模糊」：页图 / 裁切图照存原图，打 NSFW 标签让卡面遮住。
      final bool nsfwCover = await shouldMaskNsfwCardImage(
        db: _database,
        path: coverPath,
        maskCardImages: maskImages,
        kind: TagHostKind.epub,
        entryKey: bookKey,
      );
      // 句子音频：漫画有声成品里命中这句的那一句（设计 §3）；「高级制卡」选了不要音频
      // 就不取。
      final MangaAudioRegistration? registration = await loadMangaAudio(
        _database,
        bookKey,
      );
      final bool wantsSentenceAudio = reviewSession != null
          ? await reviewSession.wantsSentenceAudio(overrides: overrides)
          : await repo.wantsSentenceAudio(
              overrides: overrides,
              into: overwriteNote == null
                  ? null
                  : ExistingNoteTarget.note(overwriteNote),
            );
      String? sentenceAudioPath;
      if (miningPageIndex != null &&
          miningSentenceBlocks != null &&
          wantsSentenceAudio) {
        sentenceAudioPath = await _mangaSentenceAudio(
          files: files,
          compression: compression,
          registration: registration,
          bookKey: bookKey,
          headPadMs: headPadMs,
          tailPadMs: tailPadMs,
          followVolume: followVolume,
          payload: miningPayload,
          pageIndex: miningPageIndex,
          blocks: miningSentenceBlocks,
          liveVolume: miningAudioVolume,
        );
      }
      final AnkiMiningContext miningContext = AnkiMiningContext(
        sentence: sentence,
        documentTitle: title,
        coverPath: coverPath,
        nsfwCover: nsfwCover,
        sentenceAudioPath: sentenceAudioPath,
        originalSentenceAudioMissed:
            sentenceAudioPath == null && registration != null,
        sentenceOffset: sentenceOffset,
        sourceLink: sourceLink,
        source: AnkiMiningSource.manga,
        bookTitleTag: titleTag
            ? BaseAnkiRepository.sanitizeTitleTag(title)
            : null,
      );

      FushiToast.showMine(
        msg: t.card_mining_pending,
        status: MineToastStatus.pending,
        term: fields['expression'],
        reading: fields['reading'],
      );
      await PopupMineTask.mediaReady();
      if (reviewSession != null && !isOrigin()) {
        return const MinePopupResult.cancelled();
      }
      final MineOutcome outcome = reviewSession != null
          ? await _host.runWithLookupPopupHidden(
              () => reviewSession.mine(
                rawPayloadJson: rawPayloadJson,
                context: miningContext,
              ),
            )
          : overwriteNote != null
          ? await repo.updateMinedNote(
              note: overwriteNote,
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            )
          : await repo.mineEntry(
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            );
      final described = describeMineOutcome(
        outcome,
        overwrite: reviewSession != null || overwriteNote != null,
      );
      if (described.record && reviewSession == null) {
        await _recordMinedCount(identity);
        await _recordMinedSentence(
          bookKey: bookKey,
          fields: fields,
          sentence: sentence,
          title: title,
          // 在线章的页码离开章身份没有意义（制卡历史没有章 key 列），只给本地卷记页。
          pageIndex: sourceLink?.chapterId == null
              ? sourceLink?.pageIndex
              : null,
          note: outcome.note,
        );
      }
      if (described.success) {
        FushiToast.showMine(
          msg: described.message,
          status: described.status,
          detail: described.detail,
          term: fields['expression'],
          reading: fields['reading'],
          // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
          action: reviewSession != null || overwriteNote != null
              ? null
              : mineResultToastAction(repo, outcome),
        );
        return MinePopupResult.mined(outcome);
      }
      // BUG-1908/1915：重复 ≠ 没制成，见 MinePopupResult.duplicate；
      // 失败结局一律经 .failed(outcome) 这一个入口，别在各表面散写判据。
      // 失败原因交给弹窗就地说，不另弹 toast（见 MinePopupResult.message）。
      return MinePopupResult.failed(outcome, message: described.message);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.onMineFromPopup', e, stack);
      return const MinePopupResult();
    } finally {
      // 后端在 mineEntry / 审阅草稿落地时已把卡图读走（草稿库自己拷一份），临时裁图
      // 到这里就没人要了；与阅读器句子音频临时目录同一处理。
      await files.dispose();
    }
  }

  /// 制卡历史（收藏夹「制卡」行，可跳回原页）。来源 `manga`，出处 = bookKey + 页码。
  Future<void> _recordMinedSentence({
    required String bookKey,
    required Map<String, String> fields,
    required String sentence,
    required String? title,
    required int? pageIndex,
    required AnkiNoteHandle? note,
  }) async {
    try {
      await _database.addMinedSentence(
        source: kFavoriteSentenceSourceManga,
        dateKey: (await _database.resolveActiveStatCalendar()).dateKeyOf(
          DateTime.now(),
        ),
        expression: fields['expression'] ?? '',
        reading: fields['reading'] ?? '',
        glossary: fields['glossary'] ?? '',
        sentence: sentence,
        // 落库快照取 raw 标题（与阅读器同一身份红线），展示端按 bookKey 过门面。
        documentTitle: title,
        bookKey: bookKey,
        pageIndex: pageIndex,
        note: note?.stored,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.recordMinedSentence',
        e,
        stack,
      );
    }
  }

  Future<void> _recordMinedCount(
    ({String? bookKey, String? title})? identity,
  ) async {
    // P4 写侧收敛：走 DB 复合入口（同事务全局汇总 + per-book 计数），并补上此前
    // 漏写的书身份（旧代码只写全局 addMiningCount，per-book 恒漏 → 恒等式单边偏差）。
    try {
      await _database.recordMiningEvent(
        bookKey: identity?.bookKey,
        title: identity?.title ?? '',
        sourceType: kStatSourceBook,
        at: DateTime.now(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.recordMined', e, stack);
    }
  }
}
