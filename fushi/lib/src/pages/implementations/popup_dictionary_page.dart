import 'dart:async';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionarySearchResult, FushiRubySpan, shiftRubySpans;
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/floating_ball/screen_ocr_card_image.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_clip.dart'
    show CrossAppAudioSnapshot;
import 'package:fushi/src/lookup/lookup_ime_binding.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show
        LookupSize,
        kLookupPopupEmptyHeight,
        kLookupPopupMinHeight,
        resolveExternalPopupCardBounds,
        resolveExternalPopupCardHeight;
import 'package:fushi/src/lookup/ocr_block_sentence.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_frame.dart';
import 'package:fushi/src/lookup/source_line_sentence.dart';
import 'package:fushi/src/lookup/source_lookup_sentence.dart'
    show withFallbackMiningSentence;
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart'
    show FavoriteLookupContext;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_mining_target.dart'
    show DictionaryPopupMiningTargetButton;
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSubmission;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, MinePopupResult, PrepareMineFields;
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/misc/popup_channel.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/lookup/swipe_dismiss_wrapper.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/lookup/pre_mine_sentence_edit.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

class PopupDictionaryPage extends ConsumerStatefulWidget {
  const PopupDictionaryPage({
    required this.searchTerm,
    required this.lookupEventSource,
    this.searchGeneration = 0,
    this.sourceCharIndex = -1,
    this.sourceBlock,
    this.sourceBlockOffset = -1,
    this.cardImage,
    this.miningAudio,
    this.anchorRect,
    this.subtitleWindowRect,
    this.closeInApp,
    this.autoSearchOnOpen = true,
    this.showSearchBar = true,
    this.sourceTextCollapsed = false,
    this.embedded = false,
    this.onMined,
    this.onLookupStarted,
    this.onHeadword,
    super.key,
  });

  final String searchTerm;

  /// 这个查词窗的查词记成哪个来源（spec 2026-12-11「实现契约 B」）：系统取词 / 独立查词窗是
  /// [SrsLookupSource.global]，第二块屏伴屏是 [SrsLookupSource.other]。
  final SrsLookupSource lookupEventSource;

  /// BUG-2899：被点字在 [searchTerm] 里的 UTF-16 下标。>= 0 表示 [searchTerm] 是
  /// 被点字所在的**整行原文**（截屏识字 / 悬浮字幕点字）：源文本条保留整行，首查
  /// 从被点字起做扫描查词，之后还能在条上点同一行的别的字；整行同时作为制卡
  /// `{sentence}`（BUG-2900）。-1 = 整串就是查询（系统 PROCESS_TEXT / fushi://lookup）。
  final int sourceCharIndex;

  /// BUG-3487：截屏识字时被点字所在 OCR text block 的全文（块内各行按 `\n` 拼接），
  /// [sourceBlockOffset] 是 [searchTerm] 那一行在块里的起始 UTF-16 偏移。两者都有效时
  /// 制卡 `{sentence}` 取块里包含被点字的整句（[ocrBlockSentenceAt]），竖排 / 折行长句
  /// 不再只剩被点的那一行；否则回落为整行（BUG-2900）。源文本条同样显示块里把这一行
  /// 扩到首尾两句句界的那段（反馈 8Su1XoCjtl，[ocrBlockSpanAroundLine]）。
  final String? sourceBlock;
  final int sourceBlockOffset;

  /// 反馈 Gz7z6Y6Mbr：截屏识字这次点字的卡图来源（定格帧文件 + 文本块），制卡时裁成
  /// 卡图（[DictionaryPageMixin.miningCardImage]）。其它入口为 null。
  final ScreenOcrCardImage? cardImage;

  /// 跨应用语音挖掘（拍板 oqk37s3QFL）：这次查词那一刻落下的最近一段其他 app 声音
  /// （宿主在收到新词时就发起，不拖慢查词）。没开「缓存其他应用的声音」时结果为 null。
  final Future<CrossAppAudioSnapshot?>? miningAudio;

  /// TODO-872：app 外悬浮字幕条点字传来的「被查字屏幕矩形」（逻辑像素，与本全屏查词
  /// 窗同坐标系）。非空 → 卡片贴被查字旁定位（[computeFloatingLyricPopupRect]）；为 null
  /// 即非悬浮字幕入口（系统 PROCESS_TEXT / fushi://lookup）→ 保持原 [Alignment.topCenter]
  /// 贴顶。anchorRect 变化也纳入 [didUpdateWidget] 复用判定，让同一常驻热页连续点不同字
  /// 位置也跟着更新。
  final Rect? anchorRect;

  /// TODO-708 P1 ⑥：app 外悬浮字幕条「整条字幕窗屏幕矩形」（逻辑像素，与 [anchorRect]
  /// 同坐标系，已含状态栏平移）。非空时作为弹窗避让锚（超集，同时覆盖被查字与未点的
  /// 其它字），弹窗不遮整条字幕窗；为 null 时回退按 [anchorRect]（被查字单字）避让。
  /// 仅悬浮字幕入口带此值；其它入口（系统 PROCESS_TEXT / fushi://lookup）恒 null。
  final Rect? subtitleWindowRect;

  /// TODO-951 症状C：app 外查词窗常驻不重建，宿主（popup_main）每次新 ProcessText
  /// 把递增的 generation 一并透传——即便是同一个词的连续查词，widget 配置也会变，
  /// [didUpdateWidget] 据此触发复用热槽的原地重查（消除 ValueKey 重建整页的闪烁）。
  final int searchGeneration;

  final VoidCallback? closeInApp;
  final bool autoSearchOnOpen;

  /// TODO-708 P3 ③：是否在卡片顶部显示搜索输入框（含搜索/关闭行）。默认 true——
  /// 系统 PROCESS_TEXT / 独立查词窗（fushi://lookup）需要它重查任意词。悬浮字幕
  /// 「点字查词」入口（[popup_main] 构造 [anchorRect] != null 处）传 false，回到旧
  /// 「4.1」轻形态：点字直接出词卡、无搜索输入框；关闭按钮仍恒可用（独立渲染，不随
  /// 搜索栏隐藏）。源文本面板（[SourceLookupTextPanel]）不受此参数影响，保留点选重查。
  final bool showSearchBar;

  /// Initial source visibility for each external request; mining keeps the full text.
  final bool sourceTextCollapsed;

  /// Dual-screen companion: the card fills its host (the companion's Lookup
  /// tab) instead of floating at the top of a transparent full-screen window;
  /// there is no tap-outside-to-close layer (nothing is behind it).
  final bool embedded;

  /// Called with the outcome of every mining attempt made from this page
  /// (the companion tells the main screen a card was mined).
  final void Function(MinePopupResult result)? onMined;

  /// Replaces this page's own lookup counter (TODO-1204): called for every
  /// lookup the page starts (top / nested / repeated). The second-screen
  /// companion passes one that has the main engine count the lookup for the
  /// media on top; null = count here as usual.
  final VoidCallback? onLookupStarted;

  /// Called with the dictionary headword the host's lookup (the
  /// [searchTerm] / [sourceCharIndex] scan, not a nested or re-scanned one)
  /// matched, once its result is in. The companion labels its history with it.
  final ValueChanged<String>? onHeadword;

  @override
  ConsumerState<PopupDictionaryPage> createState() =>
      _PopupDictionaryPageState();
}

class _PopupDictionaryPageState extends ConsumerState<PopupDictionaryPage>
    with DictionaryPageMixin, StateResourceScope<PopupDictionaryPage> {
  /// 独立查词页（外部弹窗）不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  /// 独立查词页没有自己的播放，查词不按住任何东西，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  late final DictionaryPopupController _popup = DictionaryPopupController(
    lowMemory: false,
    onLookupStackDepthChanged: recordLookupStackDepth,
    lookupSource: widget.lookupEventSource,
  );
  final GlobalKey _resultStackKey = GlobalKey();
  bool _isClosing = false;
  String _sourceLookupText = '';
  late bool _sourceTextCollapsed;
  final ScrollController _sourceScrollController = ScrollController();

  /// BUG-2900：外部入口带来的整行原文，基础层制卡时补进 `{sentence}`。只在
  /// [PopupDictionaryPage.sourceCharIndex] >= 0 时非空；用户在搜索栏另查别的词即清空
  /// （那时结果已与这行无关）。
  String _sourceSentence = '';

  /// 反馈 8Su1XoCjtl：截屏识字带了所属块时源文本条显示的那段（被点行扩到首尾两句的
  /// 句界、拼掉 OCR 折行，[ocrBlockSpanAroundLine]）；没有块 / 块对不上时为 null，条上
  /// 是被点的那一行。只随宿主推来的新请求重算（[_sourceSpanOf]）。
  OcrBlockSpan? _sourceSpan;

  /// 最近一次「出自这一行」的基础层查询串：宿主推来整行时的首查（[_lookupWidgetSource]）
  /// 与源文本条点字两个入口记下，[_withSourceSentence] 用**相等**判定基础层当前词条是否
  /// 仍出自这一行。不能用「是这行的子串」判：释义里的词头 / 汉字链接原地跳转后，跳到的
  /// 词（如「天」）恰好也是行的子串，就会把整行误填进无关词条的 `{sentence}`。
  String _sourceLineQuery = '';

  /// 源文本条上「这次查的是哪几个字」的扫描高亮，与首页词典 tab 同一口径。
  ///
  /// 顶层查词（宿主推来新词 / 搜索栏提交 / 开页自动查词）会把 [_sourceLookupText]
  /// 换成查询串本身，命中段起点即条首（0）；源文本条点字则整句不动、起点是被点的
  /// 那个字素簇（见 [_pushSearch] 的 `scan`）。长度两种情形都要等引擎回报。
  SourceLookupHighlight? _sourceHighlight;

  /// 迟到匹配长度的发号器（见首页词典 tab 的同名字段）。
  int _sourceHighlightGeneration = 0;

  late final TextEditingController _searchController;
  final FocusNode _searchFocusNode = FocusNode();
  late final LookupImeBinding _imeBinding = LookupImeBinding(
    languageOf: () => appModel.effectiveLookupImeLanguage,
  );

  AppModel get appModel => ref.read(appProvider);

  @override
  AppModel get mixinAppModel => appModel;

  @override
  ScreenOcrCardImage? get miningCardImage => widget.cardImage;

  /// 截屏识字的定格帧文件只活到下一次截屏（原生写新帧时清旧帧）：一收到来源就读进
  /// 内存（[ScreenOcrCardImage.readBytes] 留住第一次读到的字节），用户看完词再点
  /// 「+」/ 高级制卡时又截过屏，这张卡也照样带图。
  void _preloadCardImage() {
    final ScreenOcrCardImage? source = widget.cardImage;
    if (source != null) unawaited(source.readBytes());
  }

  @override
  Future<CrossAppAudioSnapshot?>? get miningAudioSnapshot => widget.miningAudio;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  // 弹窗词典页只在宿主初始化完成（偏好已装载）后出现：直接读用户的字号。
  double get _dictionaryHeadwordScale =>
      appModel.prefsRepo.dictionaryFontSize /
      appModel.prefsRepo.defaultDictionaryFontSize;

  void _onShortcutRegistryChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    listenTo(
      appModel.shortcutRegistry,
      _onShortcutRegistryChanged,
      slot: #shortcuts,
    );
    _preloadCardImage();
    _sourceTextCollapsed = widget.sourceTextCollapsed;
    _searchController = TextEditingController(text: widget.searchTerm);
    _imeBinding.attach(focusNode: _searchFocusNode);
    // TODO-1204：接线查词计数（每次查词 +1 → lookup_mining_counters）。
    final VoidCallback? onLookupStarted = widget.onLookupStarted;
    if (onLookupStarted == null) {
      attachLookupCounter(_popup);
    } else {
      _popup.onLookupStarted = onLookupStarted;
    }
    _sourceSpan = _sourceSpanOf(widget);
    _sourceLookupText = _sourceSpan?.text ?? widget.searchTerm.trim();
    _sourceSentence = _sentenceOf(widget);
    _sourceLineQuery = '';
    // TODO-951 症状C：开页 seed 一个常驻隐藏热槽，弹窗 WebView 冷加载一次后全程复用
    // （与 reader/video/首页查词同范式），消除「每次查词重建 WebView 露白屏一瞬」。
    // 本页只在 AppModel 初始化完成后才挂载（独立查词窗的根组件在那之前只画加载态）。
    schedulePostFrame((_) {
      if (mounted) _seedWarmPopup();
    });
    if (widget.autoSearchOnOpen) {
      schedulePostFrame((_) {
        if (!mounted) return;
        _lookupWidgetSource();
      });
    }
  }

  static String _sentenceOf(PopupDictionaryPage page) =>
      page.sourceCharIndex >= 0
      ? _sentenceAtLineUnit(page, page.sourceCharIndex)
      : '';

  /// 行内 UTF-16 下标 [unitInLine] 那个字所在的整句（BUG-3487）：有所属块就从块里截，
  /// 块与行对不上 / 截不出（无标点的超长块）时回落为整行。
  static String _sentenceAtLineUnit(PopupDictionaryPage page, int unitInLine) {
    final String line = page.searchTerm;
    if (unitInLine < 0 || unitInLine >= line.length) return line.trim();
    return _sentenceAtBlockUnit(page, page.sourceBlockOffset + unitInLine);
  }

  /// 块下标 [blockUnit] 那个字所在的整句；没有块 / 块对不上 / 截不出时回落为整行。
  static String _sentenceAtBlockUnit(PopupDictionaryPage page, int blockUnit) {
    final String? block = _sourceBlockOf(page);
    if (block != null) {
      final String? sentence = ocrBlockSentenceAt(block, blockUnit);
      if (sentence != null) return sentence;
    }
    return page.searchTerm.trim();
  }

  /// 反馈 8Su1XoCjtl：源文本条显示的那段（见 [_sourceSpan]）。只有带被点字下标的整行
  /// 入口、且所属块在给定偏移处确实是这一行时才有。
  static OcrBlockSpan? _sourceSpanOf(PopupDictionaryPage page) {
    if (page.sourceCharIndex < 0) return null;
    final String? block = _sourceBlockOf(page);
    if (block == null) return null;
    final String line = page.searchTerm;
    return ocrBlockSpanAroundLine(
      block,
      lineStart: page.sourceBlockOffset + line.length - line.trimLeft().length,
      lineEnd: page.sourceBlockOffset + line.trimRight().length,
    );
  }

  /// 外部入口那段原文在源文本条上的文字与被点字在其中的 UTF-16 下标：有 [_sourceSpan]
  /// 时是块里拼好的那段，否则是被点的那一行（下标即宿主报的行内下标）。
  ({String text, int tapUnit}) get _sourceStrip {
    final OcrBlockSpan? span = _sourceSpan;
    if (span == null) {
      return (text: widget.searchTerm, tapUnit: widget.sourceCharIndex);
    }
    return (
      text: span.text,
      tapUnit: span.textIndexOf(
        widget.sourceBlockOffset + widget.sourceCharIndex,
      ),
    );
  }

  /// 查词串接在条上后缀后面的块内续文（BUG-4707）：条是块里拼好的那段时从那段末尾
  /// 接，否则从被点行末尾接（[_blockContinuationOf]）。
  String get _sourceStripContinuation {
    final OcrBlockSpan? span = _sourceSpan;
    final String? block = widget.sourceBlock;
    if (span == null || block == null) return _blockContinuationOf(widget);
    return ocrBlockContinuationAfterLine(block, lineEnd: span.blockEnd);
  }

  /// [PopupDictionaryPage.sourceBlock] 在 [PopupDictionaryPage.sourceBlockOffset] 处
  /// 确实是这一行时返回块全文，对不上（或没有块）返回 null——绝不按错位的偏移截句 /
  /// 拼续文。
  static String? _sourceBlockOf(PopupDictionaryPage page) {
    final String line = page.searchTerm;
    final String? block = page.sourceBlock;
    final int offset = page.sourceBlockOffset;
    if (block == null ||
        offset < 0 ||
        offset + line.length > block.length ||
        block.substring(offset, offset + line.length) != line) {
      return null;
    }
    return block;
  }

  /// BUG-4707：查词串要跨过 OCR 折行——词被折到下一行时
  /// 只扫到行尾会把它截断。返回块里接在这行后面的续文（没有块 / 块对不上时为空串），
  /// 首查与条上点字都把它接在行内后缀后面。源文本条是块里拼好的那段时改从那段末尾接
  /// （[_sourceStripContinuation]），这里只剩块对不上时的兜底。
  static String _blockContinuationOf(PopupDictionaryPage page) {
    final String? block = _sourceBlockOf(page);
    if (block == null) return '';
    // 行内后缀出自 sourceLookupSuffixAt（取的是 trim 后的行），续文要不要补空格
    // 得按去掉行尾空白后的末字判断，否则 'I like the ' 会拼成 'theweather'。
    return ocrBlockContinuationAfterLine(
      block,
      lineEnd: page.sourceBlockOffset + page.searchTerm.trimRight().length,
    );
  }

  /// 宿主推来的这一次查词：整串入口直接查整串；带被点字下标的整行入口（BUG-2899）
  /// 把整行放上源文本条，从被点字起扫描查词——与在条上点那个字同一条路径。
  /// The query of the host's lookup whose headword [PopupDictionaryPage.onHeadword]
  /// still waits for; null once reported (or for any other search).
  String? _headwordQuery;

  @override
  void onPopupSearchResult(String query, DictionarySearchResult result) {
    final ValueChanged<String>? onHeadword = widget.onHeadword;
    if (onHeadword == null || query != _headwordQuery) return;
    _headwordQuery = null;
    final String word = result.entries.first.word;
    if (word.isNotEmpty) onHeadword(word);
  }

  void _lookupWidgetSource() {
    final String text = widget.searchTerm;
    final ({String text, int tapUnit}) strip = _sourceStrip;
    final ({String suffix, int start})? scan = widget.sourceCharIndex < 0
        ? null
        : sourceLookupSuffixAt(
            strip.text,
            sourceGraphemeIndexOfUnit(strip.text, strip.tapUnit),
          );
    if (scan == null) {
      _sourceLineQuery = '';
      _headwordQuery = text.trim();
      _pushSearch(text, Rect.zero, reuseWarmSlot: true);
      return;
    }
    final String query = scan.suffix + _sourceStripContinuation;
    _sourceLineQuery = query.trim();
    _headwordQuery = query.trim();
    final String line = strip.text.trim();
    _searchController.text = line;
    _searchController.selection = TextSelection.collapsed(offset: line.length);
    setState(() => _sourceLookupText = line);
    _pushSearch(
      query,
      Rect.zero,
      reuseWarmSlot: true,
      scan: SourceLookupScan.fromSuffix(suffix: query, charIndex: scan.start),
    );
  }

  /// TODO-951 症状C：seed 常驻隐藏热槽。低内存模式 [DictionaryPopupController.seedWarmSlot]
  /// 内部早退。与 home_dictionary_page._seedWarmPopup 同范式。
  void _seedWarmPopup() {
    if (!mounted) return;
    _popup.lowMemory = appModel.prefsRepo.lowMemoryMode;
    setState(() => _popup.seedWarmSlot());
  }

  @override
  void didUpdateWidget(PopupDictionaryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.cardImage, widget.cardImage)) _preloadCardImage();
    // TODO-951 症状C：宿主常驻本页、每次新 ProcessText 改 searchTerm/searchGeneration。
    // 复用常驻热槽原地查新词（reuseWarmSlot:true），不重建整页 → 不闪。term 与
    // generation 任一变化都重查（同词连续查词靠 generation 触发）。
    // 折叠参数只决定原文初始显隐、不改查询：单独变了就只同步显隐，不重查。每个新请求
    // 仍按本次请求的参数重置（下方 changed 分支）。
    if (oldWidget.sourceTextCollapsed != widget.sourceTextCollapsed) {
      _sourceTextCollapsed = widget.sourceTextCollapsed;
    }
    final bool changed =
        oldWidget.searchTerm != widget.searchTerm ||
        oldWidget.searchGeneration != widget.searchGeneration ||
        oldWidget.sourceCharIndex != widget.sourceCharIndex ||
        oldWidget.sourceBlock != widget.sourceBlock ||
        oldWidget.sourceBlockOffset != widget.sourceBlockOffset ||
        oldWidget.anchorRect != widget.anchorRect ||
        oldWidget.subtitleWindowRect != widget.subtitleWindowRect;
    if (!changed) return;
    _sourceTextCollapsed = widget.sourceTextCollapsed;
    // 热复用下的新请求独占原文视口：即便原文与上次相同也从头开始，再由原文条把被点的字
    // 滚进视口（[SourceLookupTextPanel.revealHighlight]）。
    schedulePostFrame((_) {
      if (mounted && _sourceScrollController.hasClients) {
        _sourceScrollController.jumpTo(0);
      }
    });
    // TODO-1336：warm 复用（Android 侧 FlutterEngineCache 缓存 :popup 引擎、finishPopup 只
    // 隐藏 Activity 不销毁本 State；同一 PopupDictionaryPage 实例经 didUpdateWidget 反复复用）
    // 下，宿主再次推来新词 == 重新打开这张常驻热页。_close() 首次关闭把 _isClosing 置 true
    // 后此 State 不随关闭销毁 → 永不复位 → 首次查词关闭后所有关闭路径都被 _close 开头的
    // 闭锁早退卡死（弹窗打开后关不掉）。每次「重开」在此复位闭锁，让每轮查词都能正常关闭。
    _isClosing = false;
    _sourceSpan = _sourceSpanOf(widget);
    _sourceSentence = _sentenceOf(widget);
    _sourceLineQuery = '';
    final String trimmed = widget.searchTerm.trim();
    if (trimmed.isEmpty) {
      // 悬浮球「查词」/ 剪贴板为空：宿主有意推来空词，常驻热页回到只有搜索栏的
      // 初始态（隐藏上一次的结果、清空搜索框与源文本条），否则用户看到的是上一个词。
      schedulePostFrame((_) {
        if (!mounted || widget.searchTerm.trim().isNotEmpty) return;
        setState(() {
          _popup.dismissAt(0);
          _searchController.clear();
          _sourceLookupText = '';
          _sourceHighlight = null;
          _sourceHighlightGeneration++;
        });
      });
      return;
    }
    schedulePostFrame((_) {
      if (!mounted) return;
      _lookupWidgetSource();
    });
  }

  @override
  void dispose() {
    _imeBinding.detach();
    _sourceScrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    // TODO-058：弹窗 controller 现持有挂起层兜底 Timer，dispose 取消防泄漏。
    _popup.dispose();
    super.dispose();
  }

  /// 顶层查词（来自宿主新词 / 搜索栏提交 / 源文本面板点选）传 [reuseWarmSlot]=true，
  /// 复用常驻热槽原地查新词（不重建 WebView）；嵌套下钻（弹窗内点词/链接）默认
  /// [reuseWarmSlot]=false，[pushNestedPopup] append 一条子层。
  Future<void> _pushSearch(
    String query,
    Rect selectionRect, {
    bool reuseWarmSlot = false,
    // 源文本条点字发起的「扫描查词」（Yomitan 式）。非空时本条与搜索框都**不动**：
    // 变的只有下方那份结果和条上的高亮跨度，锚点就是被点的那个字素簇。
    SourceLookupScan? scan,
    // 释义里点词带来的来源振假名，以 [query] 为坐标系（下面随句首空白平移）。
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    // 释义里点词时被点处那一句（反馈 TnKWBi4C-9），嵌套层制卡的例句。
    String contextSentence = '',
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) return;
    // 此前每次点字都把条上的整句换成「被点字起的后缀」，被点字左边的上下文就此丢
    // 失：在「と言いつつ」上点「つ」，条上只剩「つつ」，再想点回「言」已经没得点。
    // Yomitan 的扫描是整句不动、只挪高亮，所以扫描查词不再接管这两处。
    final int anchorIndex = scan?.charIndex ?? 0;
    if (scan == null && _searchController.text != trimmed) {
      _searchController.text = trimmed;
      _searchController.selection = TextSelection.collapsed(
        offset: trimmed.length,
      );
    }
    final int highlightGeneration = ++_sourceHighlightGeneration;
    if (mounted) {
      setState(() {
        if (scan == null) _sourceLookupText = trimmed;
        // 先框住被点的那个字给即时反馈，引擎回报匹配长度后再扩成整词。
        _sourceHighlight = SourceLookupHighlight(start: anchorIndex, length: 1);
      });
    }
    final int matchedUnits = await pushNestedPopup(
      query: trimmed,
      selectionRect: selectionRect,
      controller: _popup,
      autoRead: true,
      // TODO-951 症状C：顶层查词复用常驻热槽（已预热 WebView 原地查新词，不重建 → 不闪）。
      reuseWarmSlot: reuseWarmSlot,
      // 独立查词窗是整窗卡片（非贴选区小浮卡），搜索期保持卡片显示、空白由
      // DictionaryPopupLayer 的加载盖板兜住——不走「搜索期隐藏 + anchored 占位卡」。
      revealWhileSearching: true,
      rubySpans: shiftRubySpans(
        rubySpans,
        leadingStrip: query.length - query.trimLeft().length,
        length: trimmed.length,
      ),
      contextSentence: contextSentence,
    );
    if (!mounted || highlightGeneration != _sourceHighlightGeneration) return;
    setState(() {
      _sourceHighlight = resolveSourceLookupHighlight(
        query: trimmed,
        // 顶层查词时条上渲染的就是 trimmed 本身，条首即被查的那个字（锚点 0）；
        // 扫描查词时条上是整句，锚点是被点的那个字。
        tappedGraphemeIndex: anchorIndex,
        matchedUnits: matchedUnits,
        leadingStripUnits: appModel.lookupLeadingStripUnits(trimmed),
      );
    });
  }

  /// 源文本条点字 = 扫描查词：复用常驻热槽原地换结果（TODO-951 症状C），条上的整句与
  /// 搜索框里的整句都留着，只有高亮跨度跟着挪。条上是外部入口那一行时，这次查询串
  /// 记作「出自这一行」（BUG-2900 制卡句子的判据）。
  Future<void> _lookupFromSourceStrip(String suffix, Rect rect, int charIndex) {
    // 条上是外部入口那一行时，后缀同样接上块里的后续行（BUG-4707）。
    final String query = _sourceSentence.isEmpty
        ? suffix
        : suffix + _sourceStripContinuation;
    final OcrBlockSpan? span = _sourceSpan;
    if (_sourceSentence.isNotEmpty && span != null) {
      // BUG-3487：条上点的别的字可能落在块里的另一句（条上可以有好几句）。
      final int unit = span.text.characters.take(charIndex).toString().length;
      _sourceSentence = _sentenceAtBlockUnit(widget, span.blockIndexOf(unit));
    } else if (_sourceSentence.isNotEmpty && widget.sourceBlock != null) {
      // 块与行对不上：条上是被点的那一行，按行内下标截（截不出回落为整行）。
      final String line = widget.searchTerm;
      final int leading = line.length - line.trimLeft().length;
      final int unit =
          leading + line.trim().characters.take(charIndex).toString().length;
      _sourceSentence = _sentenceAtLineUnit(widget, unit);
    }
    _sourceLineQuery = _sourceSentence.isEmpty ? '' : query.trim();
    return _pushSearch(
      query,
      rect,
      reuseWarmSlot: true,
      scan: SourceLookupScan.fromSuffix(suffix: query, charIndex: charIndex),
    );
  }

  void _popAt(int index) {
    if (index <= 0) return;
    popNestedPopupAt(index, _popup);
  }

  /// 弹窗内原地跳转（词头 / 链接 / 汉字）。跳成功后搜索栏跟着显示当前词——此前嵌套
  /// 层走 [_pushSearch] 时搜索栏也是随下钻词走的，保持这一观感。
  Future<void> _navigateInPlace(
    int index,
    DictionaryPopupEntry entry,
    String query, {
    String? refineSource,
  }) async {
    await navigatePopupInPlace(
      controller: _popup,
      index: index,
      entry: entry,
      query: query,
      autoRead: true,
      refineSource: refineSource,
    );
    _syncSearchBarToEntry(entry);
  }

  Future<void> _navigateHistory(
    DictionaryPopupEntry entry, {
    required bool forward,
  }) async {
    await navigatePopupHistory(
      controller: _popup,
      entry: entry,
      forward: forward,
    );
    _syncSearchBarToEntry(entry);
  }

  void _syncSearchBarToEntry(DictionaryPopupEntry entry) {
    if (!mounted || !_popup.entries.contains(entry)) return;
    final String term = entry.searchTerm;
    if (term.isEmpty || _searchController.text == term) return;
    _searchController.text = term;
    _searchController.selection = TextSelection.collapsed(offset: term.length);
  }

  Future<void> _close() async {
    if (_isClosing) return;
    _isClosing = true;
    final VoidCallback? closeInApp = widget.closeInApp;
    if (closeInApp != null) {
      closeInApp();
      return;
    }
    // BUG-1757：`_isClosing` 唯一的复位点是「宿主推来新词」（didUpdateWidget）。
    // 所以关闭一旦没真正发生，这个闭锁就永远解不开——X / 点外面 / 横滑 / 系统返回
    // 全部撞上开头那句早退，窗口留在屏幕上、外观毫无变化，用户侧就是「关不掉」。
    // 原生侧会告诉我们有没有人真的接下这次关闭；没接就把锁解开让用户能再关一次。
    final bool accepted = await PopupChannel.instance.finishPopup();
    if (!accepted && mounted) {
      _isClosing = false;
    }
  }

  void _onSearchSubmit(String text) {
    if (text.trim().isEmpty) return;
    _searchFocusNode.unfocus();
    _sourceSentence = '';
    _sourceLineQuery = '';
    // TODO-951 症状C：保留常驻热槽（pruneToWarmSlot），别 clear 掉热 WebView；
    // 顶层重查走 reuseWarmSlot 原地复用。
    setState(_popup.pruneToWarmSlot);
    _pushSearch(text.trim(), Rect.zero, reuseWarmSlot: true);
  }

  /// BUG-2900：基础层的结果来自外部入口那一行，制卡 / 覆写时用整行补 `{sentence}`
  /// （JS 送来的非空句子仍优先）。嵌套层查的是释义里的词，句子不再是这行，走原路径。
  /// 基础层原地跳到释义里的别的词（链接 / 词头 / 汉字）后，当前词条不再出自这行，同样
  /// 不补；判据是「基础层当前查询串**等于**最近一次出自这行的查询串」
  /// （[_sourceLineQuery]），后退回原词条时自然又成立。
  Map<String, String> _withSourceSentence(Map<String, String> fields) =>
      AdvancedMineFields.preserve(
        fields,
        (AdvancedMineFields.inputsOf<SourceLineMiningInputs>(fields) ??
                _captureMiningInputs())
            .apply(fields, layerIndex: 0),
      );

  SourceLineMiningInputs _captureMiningInputs() => SourceLineMiningInputs(
    baseTerm: _popup.entries.isEmpty ? '' : _popup.entries.first.searchTerm,
    sourceQuery: _sourceLineQuery,
    sentence: _sourceSentence,
    cardImage: widget.cardImage,
  );

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  @override
  String? get popupBaseSentence => _sourceSentence;

  PrepareMineFields _nestedSentenceFields(DictionaryPopupEntry entry) {
    final String sentence = entry.contextSentence;
    return (Map<String, String> fields) => AdvancedMineFields.preserve(
      fields,
      withFallbackMiningSentence(fields, sentence),
    );
  }

  Future<MinePopupResult> _mineBaseEntry(Map<String, String> fields) =>
      _reportMined(_editSentenceThen(_withSourceSentence(fields), onMineEntry));

  /// 反馈 uEnwXmBIR0：卡上点了「编辑例句后制卡」（payload 带「先编辑例句」标记）就先在
  /// 本窗口弹编辑框，改好的句子交给 [mine]；在编辑框里取消 = 不制这张卡。其余请求原样
  /// 交给 [mine]。句子音频随这次查词的快照照旧带上（与例句无关）。
  Future<MinePopupResult> _editSentenceThen(
    Map<String, String> fields,
    Future<MinePopupResult> Function(Map<String, String> fields) mine,
  ) async {
    final Map<String, String>? edited = await applyPreMineSentenceEdit(
      fields,
      initialSentence: fields['sentence'] ?? '',
      editor: (String sentence) async =>
          mounted ? showPreMineSentenceEditor(context, sentence) : null,
    );
    if (edited == null) return const MinePopupResult.cancelled();
    return mine(AdvancedMineFields.preserve(fields, edited));
  }

  Future<MinePopupResult> _reportMined(Future<MinePopupResult> pending) async {
    final MinePopupResult result = await pending;
    widget.onMined?.call(result);
    return result;
  }

  Future<MinePopupResult> _updateBaseEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _editSentenceThen(
    _withSourceSentence(fields),
    (Map<String, String> edited) => onUpdateEntry(note, edited),
  );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_popup.entries.length > 1) {
          _popAt(_popup.entries.length - 1);
        } else {
          _close();
        }
      },
      child: FushiOverlayScaffold(
        // Embedded (companion Lookup tab): the host already lays the page out
        // inside its insets and reserves the bottom bar's height itself, so a
        // second SafeArea here would apply that bottom padding twice (the card
        // filled only ~55 % of the tab). The floating window keeps its own.
        safeArea: !widget.embedded,
        // 根因修复（BUG-054）：弹窗词典窗口经 popup_main 同样套了 FushiAppUiScale，
        // 其 DictionaryPopupLayer→DictionaryPopupWebView 会被 FittedBox 拉糊。整页在
        // 中和器下渲染（净缩放=1），WebView 走原生密度、其上的关闭遮罩/嵌套层共用
        // 同一真实坐标系。
        body: FushiAppUiScaleNeutralizer(child: _buildOuterContainer()),
      ),
    );
  }

  Widget _buildOuterContainer() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double gap = tokens.spacing.gap;
    if (widget.embedded) {
      // 副屏「查词」页：卡片填满整页、不按内容收缩——外壳就是上界高度，WebView
      // 按它布局、没有被裁掉的一截（按内容收缩只用于浮卡，见 [_buildPositionedCard]）。
      return Padding(
        padding: EdgeInsets.all(gap),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              _buildCard(
                tokens,
                fullCardHeight: constraints.maxHeight,
                webViewOverflowHeight: 0,
              ),
        ),
      );
    }
    return Stack(
      children: <Widget>[
        // 透明背景：点击卡片外部关闭弹窗（背后是触发查词的其它 app 画面）。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close,
            child: const SizedBox.expand(),
          ),
        ),
        // 浮动卡片，外观对齐书内查词弹窗（圆角 + 边框 + 横滑关闭）。
        // TODO-872：带 anchorRect（悬浮字幕条点字）时贴被查字旁定位；否则保持原
        // Alignment.topCenter 贴顶（系统 PROCESS_TEXT / fushi://lookup 等其它入口）。
        _buildPositionedCard(tokens, gap),
      ],
    );
  }

  /// app 外查词窗的「有效最大宽高」= [AppModel.overlayLookupEffectiveSize]（跟随 app
  /// 内最大宽高 / 解锁「app 外覆盖窗独立尺寸」后读独立的宽高键）——与设置页那组滑杆
  /// 同一真值。BUG（反馈 K9YPrjtZE1）：此前宽只读 app 内 popupMaxWidth、高根本不读设置
  /// （写死 `可用高 × 0.72` 固定高度），平板上卡片近乎全屏、调设置无效。
  LookupSize get _externalPopupMaxSize => appModel.overlayLookupEffectiveSize;

  /// 弹窗盒子尺寸的缩放 = 界面大小（[AppModel.appUiScale]）。本页整树在
  /// [FushiAppUiScaleNeutralizer] 下（净缩放 = 1），基准常量 / 设置值必须由宿主自己乘，
  /// 与 base_source_page、global_lookup_controller 同一约定；弹窗缩放系数只放大内容与
  /// 顶栏（`PopupDictionaryEntry.popupUiScale`），不进盒子尺寸。
  double get _popupBoxScale => appModel.themeNotifier.appUiScale;

  /// 驱动卡片高度的层：栈里最上面一个可见层（嵌套层与基础层一样满卡渲染、盖住下层，
  /// 用户看到的就是它）。其按内容测得的外壳高度（或「未找到」空态高度）决定卡片收到
  /// 多高；搜索中 / 尚未测到为 null → 卡片取上界。
  double? get _cardFitHeight {
    final List<DictionaryPopupEntry> entries = _popup.entries;
    for (int i = entries.length - 1; i >= 0; i--) {
      final DictionaryPopupEntry entry = entries[i];
      if (entry.visible) {
        return entry.layoutAutoFitHeight(
          emptyHeight: kLookupPopupEmptyHeight * _popupBoxScale,
        );
      }
    }
    return null;
  }

  /// TODO-872：anchorRect 为 null → [Alignment.topCenter] 贴顶；非空 → 用
  /// [computeFloatingLyricPopupRect] 算出贴被查字旁的矩形，[Positioned] 定位。
  ///
  /// 两个分支的尺寸同一口径：宽高上界 = [resolveExternalPopupCardBounds]（设置值，再以
  /// 可用空间封顶），实际高度 = [resolveExternalPopupCardHeight]（按内容收缩、不超上界）。
  /// 收缩只收外壳：WebView 仍按上界高度布局、超出裁掉（webViewOverflowHeight），内容
  /// 增减不改原生表面尺寸，与 app 内弹窗（dictionary_page_mixin）同一机制。
  Widget _buildPositionedCard(FushiDesignTokens tokens, double gap) {
    // setAutoFitHeight 只 notify 控制器，卡片外壳高度要跟着重算。
    return ListenableBuilder(
      listenable: _popup,
      builder: (BuildContext context, Widget? _) =>
          _buildPositionedCardFor(tokens, gap),
    );
  }

  Widget _buildPositionedCardFor(FushiDesignTokens tokens, double gap) {
    final Rect? anchor = widget.anchorRect;
    final double? fitHeight = _cardFitHeight;
    if (anchor == null) {
      return Positioned.fill(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final LookupSize bounds = resolveExternalPopupCardBounds(
              availableWidth: constraints.maxWidth - gap * 2,
              availableHeight: constraints.maxHeight - gap * 2,
              maxSize: _externalPopupMaxSize,
              uiScale: _popupBoxScale,
            );
            final double height = resolveExternalPopupCardHeight(
              maxHeight: bounds.height,
              fitHeight: fitHeight,
            );
            // 贴顶居中。
            return Stack(
              children: <Widget>[
                _framedCard(
                  context,
                  rect: Rect.fromLTWH(
                    (constraints.maxWidth - bounds.width) / 2,
                    gap,
                    bounds.width,
                    height,
                  ),
                  screen: constraints.biggest,
                  selection: null,
                  content: _buildCard(
                    tokens,
                    fullCardHeight: bounds.height,
                    webViewOverflowHeight: bounds.height - height,
                  ),
                ),
              ],
            );
          },
        ),
      );
    }
    // TODO-708 P1 ⑥：避让锚优先用「整条字幕窗矩形」（超集，覆盖被查字与未点的其它字），
    // 弹窗不遮整条字幕窗；无字幕窗矩形时回退被查字单字（TODO-872 行为）。
    final Rect avoidRect = widget.subtitleWindowRect ?? anchor;
    // [Positioned] 只能是 Stack 的直接子节点：LayoutBuilder 自己是一个 RenderObject，
    // 直接在它的 builder 里返回 Positioned 会抛 `BoxParentData is not a subtype of
    // StackParentData`，整张卡片画不出来、只剩背后的透明关闭层（截屏识字 / 悬浮字幕
    // 点字弹出来是一层灰、没有查词卡）。所以先用 Positioned.fill 占满外层 Stack，
    // 在里面量尺寸，再由自带的 Stack 承载定位后的卡片。
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final Size screen = Size(constraints.maxWidth, constraints.maxHeight);
          final LookupSize bounds = resolveExternalPopupCardBounds(
            availableWidth: constraints.maxWidth - gap * 2,
            availableHeight: constraints.maxHeight - gap * 2,
            maxSize: _externalPopupMaxSize,
            uiScale: _popupBoxScale,
          );
          // 上界矩形：WebView 按它的高度布局；落点再按收缩后的高度重算（贴字上方时
          // 卡片底边仍贴着字，不因收缩悬空）。
          final Rect fullRect = computeFloatingLyricPopupRect(
            glyphRect: avoidRect,
            screen: screen,
            maxWidth: bounds.width,
            maxHeight: bounds.height,
            gap: gap,
          );
          final Rect rect = computeFloatingLyricPopupRect(
            glyphRect: avoidRect,
            screen: screen,
            maxWidth: bounds.width,
            maxHeight: resolveExternalPopupCardHeight(
              maxHeight: bounds.height,
              fitHeight: fitHeight,
            ),
            gap: gap,
          );
          return Stack(
            children: <Widget>[
              _framedCard(
                context,
                rect: rect,
                screen: screen,
                selection: avoidRect,
                content: _buildCard(
                  tokens,
                  fullCardHeight: fullRect.height,
                  webViewOverflowHeight: fullRect.height - rect.height,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 卡片加外侧的跳转条。卡片与 app 内弹窗同一落位原语（软键盘避让，见
  /// [KeyboardAvoidingPositioned]）；里面那一摞弹窗层的网页都登记到这一个外壳。
  Widget _framedCard(
    BuildContext context, {
    required Rect rect,
    required Size screen,
    required Rect? selection,
    required Widget content,
  }) => PopupJumpFrame(
    card: avoidKeyboardInset(
      rect: rect,
      screen: screen,
      keyboardInset: MediaQuery.viewInsetsOf(context).bottom,
      minTop: MediaQuery.paddingOf(context).top + kPopupKeyboardGap,
    ),
    safe: popupJumpSafeArea(context, screen),
    selection: selection,
    visible: !lookupPopupHiddenByDialog,
    shortcutSurface: dictionaryPopupInputSurface,
    // [card] 已让过键盘，再让一次不变。
    builder: (BuildContext context, Rect card) =>
        KeyboardAvoidingPositioned(rect: card, screen: screen, child: content),
  );

  /// 整张查词卡的不透明底色：外层卡片与基础层盖板（[DictionaryPopupLayer.coverFillColor]）
  /// 共用这一个值。
  Color _cardColor(FushiDesignTokens tokens) =>
      (appModel.overrideDictionaryColor ?? tokens.surfaces.page).withValues(
        alpha: 1.0,
      );

  /// [fullCardHeight] 是外壳上界高度（WebView 按它布局），[webViewOverflowHeight] 是
  /// 外壳按内容收缩后被裁掉的那截（上界 − 实际高）。
  Widget _buildCard(
    FushiDesignTokens tokens, {
    required double fullCardHeight,
    required double webViewOverflowHeight,
  }) => FushiSkinSwitch(
    // M3E 顶部区域（MD3 设计系统；Apple 与墨水屏维持各自原样）：关闭钮并进搜索栏
    // 同一枚 tonal 胶囊，顶栏与源文本条之间不再画硬分隔线、改用间距区分，源文本条
    // 命中高亮走 primaryContainer。见 [_buildM3eSearchToolbar]。
    material: (BuildContext context) => _buildCardBody(
      tokens,
      fullCardHeight: fullCardHeight,
      webViewOverflowHeight: webViewOverflowHeight,
      tonalChrome: !isEinkTheme(context),
    ),
    apple: (_) => _buildCardBody(
      tokens,
      fullCardHeight: fullCardHeight,
      webViewOverflowHeight: webViewOverflowHeight,
      tonalChrome: false,
    ),
  );

  /// [tonalChrome]：M3E tonal 顶部区域（关闭钮并进搜索胶囊、无硬分隔线、源文本
  /// tonal 高亮、移动端浮卡投影）；否则是关闭钮 + 搜索栏 + 发丝分隔线的原样。
  Widget _buildCardBody(
    FushiDesignTokens tokens, {
    required double fullCardHeight,
    required double webViewOverflowHeight,
    required bool tonalChrome,
  }) {
    // 移动端的 app 外查词窗是全屏透明窗里的一张浮卡，投影不会被窗边裁掉：M3E 浮动
    // 表面用投影托起、去掉发丝描边。桌面独立窗贴着窗边，投影会被裁掉，仍靠描边勾
    // 轮廓（BUG-2166 / BUG-818），不动。
    final TargetPlatform platform = Theme.of(context).platform;
    final bool floatingSurface =
        tonalChrome &&
        (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
    final Widget? miningTarget = _buildMiningTargetButton();
    final Widget card = FushiPopupSurface(
      color: _cardColor(tokens),
      // 独立的系统查词浮窗：Apple 下玻璃采不到窗口背后的其它 app，画不透明面板。
      standaloneWindow: true,
      showBorder: !floatingSurface,
      elevation: floatingSurface ? 3 : 0,
      child: Column(
        children: [
          // TODO-951 症状B：关闭是「结果」，滑动只是其中一种「触发行为」，二者解耦。
          // 关闭 X 渲染在 [SwipeDismissWrapper] 之外（不在其 Listener 子树内）——点 X 永远
          // 直接 [_close]（无滑出动画），不会因 X 落在可滑区里被横拖手势误判/连带播放滑动
          // 特效。横滑只裹搜索栏本体（拖它仍可滑出关闭，那是滑动这一触发行为本身的动画）。
          if (widget.showSearchBar && tonalChrome)
            _buildM3eSearchToolbar(tokens, miningTarget)
          else if (widget.showSearchBar)
            Row(
              children: <Widget>[
                _buildCloseButton(),
                Expanded(child: _buildSwipeChrome(_buildSearchBar())),
                if (_sourceLookupText.trim().isNotEmpty) _buildSourceToggle(),
                if (miningTarget != null) miningTarget,
              ],
            )
          else
            // TODO-708 P3 ③：悬浮字幕点字入口无搜索输入框，关闭行只留右上关闭按钮。
            // 关闭按钮渲染在 [SwipeDismissWrapper] 之外（TODO-951 症状B：点 X 直接关、
            // 无滑出动画）；横滑只裹左侧留白区（拖它仍可滑出关闭）。
            Row(
              children: <Widget>[
                Expanded(child: _buildSwipeChrome(const SizedBox(height: 36))),
                if (_sourceLookupText.trim().isNotEmpty) _buildSourceToggle(),
                if (miningTarget != null) miningTarget,
                _buildCloseButton(),
              ],
            ),
          if (tonalChrome)
            const SizedBox(height: 4)
          else
            FushiDividerControl(
              height: 1,
              thickness: 1,
              color: tokens.surfaces.outline,
            ),
          // 原文与结果各滚各的：原文限高（外部浮窗 1/3、伴屏嵌入 1/2）在自己的视口里
          // 滚，结果 WebView 是固定大小的 Expanded，不随原文滚动逐帧改尺寸（见
          // [BoundedSourceLookupViewport]）。
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return Column(
                  children: <Widget>[
                    if (_sourceLookupText.trim().isNotEmpty)
                      _buildSourceRegion(
                        maxHeight:
                            constraints.maxHeight *
                            (widget.embedded
                                ? kInAppSourceViewportFraction
                                : kExternalSourceViewportFraction),
                      ),
                    Expanded(
                      child: _buildStack(
                        context,
                        fullCardHeight: fullCardHeight,
                        webViewOverflowHeight: webViewOverflowHeight,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
    // 基础层（栈深 1）用整卡横滑关闭窗口；一旦下钻到嵌套层，外层横滑必须停用——
    // SwipeDismissWrapper 基于 Listener，指针移动会同时派发到所有祖先 Listener，
    // 外层若仍在，横滑嵌套层会连带平移整张卡片（BUG-051 的第二症状）。
    // 嵌套层各自持有横滑（仅返回上一层），故此处只在基础层套外层横滑。
    // TODO-407②：平台/偏好禁用滑动关闭时（Windows/Linux 默认）整卡不给鼠标挂横滑，
    // 用搜索栏的关闭按钮兜底；BUG-2770 起触摸 / 触控笔仍可横滑（见 _buildSwipeChrome）。
    return card;
  }

  /// M3E 顶部区域：一枚 tonal 全圆角胶囊（与搜索框同色 `surfaces.search`）托住
  /// 「关闭 + 搜索输入 + 粘贴 + 搜索」，四周留 8 不贴卡边——M3 Expressive 搜索栏
  /// 形态，取代旧的「光秃的 × + 一枚独立搜索胶囊」。关闭钮仍在
  /// [SwipeDismissWrapper] 之外（TODO-951 症状B：点 × 直接关、不连带滑出动画），
  /// 横滑只裹搜索输入区；关闭钮套 [FushiPressScale] 带按压弹簧。
  Widget _buildM3eSearchToolbar(
    FushiDesignTokens tokens,
    Widget? miningTarget,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: DecoratedBox(
        key: const ValueKey<String>('popup_dictionary_search_toolbar'),
        decoration: ShapeDecoration(
          color: tokens.surfaces.search,
          shape: const StadiumBorder(),
        ),
        child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Row(
            children: <Widget>[
              FushiPressScale(child: _buildCloseButton()),
              Expanded(child: _buildSwipeChrome(_buildSearchBar())),
              if (_sourceLookupText.trim().isNotEmpty) _buildSourceToggle(),
              if (miningTarget != null) FushiPressScale(child: miningTarget),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSourceToggle() {
    return FushiIconButton(
      key: const ValueKey<String>('popup_source_toggle'),
      icon: _sourceTextCollapsed
          ? FushiIcons.expandMore
          : FushiIcons.expandLess,
      tooltip: _sourceTextCollapsed
          ? t.popup_source_text_expand
          : t.popup_source_text_collapse,
      padTouchTarget: true,
      onTap: () => setState(() => _sourceTextCollapsed = !_sourceTextCollapsed),
    );
  }

  Widget _buildSourceRegion({required double maxHeight}) {
    // 禁止套 AnimatedSize / FushiAnimatedSize 逐帧改源文本区高度：下方是同列
    // Expanded(WebView)，动画期每帧改 BoxConstraints 会向 Android `:popup` 的
    // TLHC 平台视图（SurfaceAndroidViewController）连发多次 setSize，纹理表面重建
    // 与 Chromium 排版排队滞后，表现为跳转按钮条消失数秒或分步跳变（反馈 fypA6aWBRE）。
    // 展开 / 收起一次性切到终态高度，确保下方 WebView 最多只做 1 次 resize。
    if (_sourceTextCollapsed) return const SizedBox.shrink();
    // key 只随请求代数变：同一原文的新请求（热复用）重建本条以重新露出被点的字；窗口
    // 尺寸变化不重建（本条订阅窗口尺寸自己重排 reveal），免得缩放窗口时逐帧重建整条。
    final Widget source = SourceLookupTextPanel(
      key: ValueKey<int>(widget.searchGeneration),
      text: _sourceLookupText,
      coordinateSpaceKey: _resultStackKey,
      dictionaryHeadwordScale: _dictionaryHeadwordScale,
      highlight: _sourceHighlight,
      revealHighlight: true,
      initialCharIndex: widget.sourceCharIndex < 0
          ? 0
          : sourceGraphemeIndexOfUnit(_sourceStrip.text, _sourceStrip.tapUnit),
      // 源文本面板点选 = 扫描查词：复用常驻热槽原地换结果（TODO-951 症状C），
      // 条上的整句与搜索框里的整句都留着，只有高亮跨度跟着挪。
      onLookup: _lookupFromSourceStrip,
    );
    return BoundedSourceLookupViewport(
      controller: _sourceScrollController,
      maxHeight: maxHeight,
      scrollKey: const ValueKey<String>('popup_source_scroll'),
      child: source,
    );
  }

  Widget _buildSwipeChrome(Widget child) {
    if (_popup.entries.length > 1) return child;
    final bool mouseSwipe = ReaderFushiSource.instance.enableSwipeToClose;
    // BUG-2770：鼠标滑关关（Windows/Linux 默认）时整卡仍按触摸开关挂 touchOnly
    // 横滑——此前整卡直接不包，触屏上独立查词窗怎么滑都关不掉。
    if (!mouseSwipe && !ReaderFushiSource.instance.enableTouchSwipeToClose) {
      return child;
    }
    return SwipeDismissWrapper(
      sensitivity: ReaderFushiSource.instance.dismissSwipeSensitivity,
      onDismiss: _close,
      touchOnly: !mouseSwipe,
      child: child,
    );
  }

  Widget _buildSearchBar() {
    // onClose: null —— 关闭 X 由 [_buildCloseButton] 在 swipe wrapper 之外独立渲染
    // （TODO-951 症状B 解耦），搜索栏本身不再带 X。
    return PopupDictionarySearchBar(
      controller: _searchController,
      focusNode: _searchFocusNode,
      onClose: null,
      onSubmit: _onSearchSubmit,
      hintLocales: appModel.lookupImeHintLocales,
    );
  }

  /// 用户建议 #fiwDIpFep7：应用外查词也能就地切配置 / 牌组，与 in-app 宿主同一判据（随制卡
  /// 模块开关）。Anki 设置已迁进 Drift、热复用路径按 prefs_version 失效 Anki 派生状态
  /// （BUG-3683），本进程（Android `:popup` / 悬浮词典引擎）与主 app 读写同一行。本窗口的
  /// 结果恒来自本机（没有 resourceSource），不需要 in-app 那条「远端结果不显示」的排除。
  ///
  /// 放在搜索条 / 关闭行上（在横滑区之外，点它不会连带滑动判定），而不是词头行：基础层
  /// 不给弹窗宿主控件（BUG-3731），关闭与切换都在这一行。制卡模块关着时返回 null。
  Widget? _buildMiningTargetButton() {
    if (!appModel.moduleVisibility.isEnabled(ModuleId.cardCreation)) {
      return null;
    }
    return DictionaryPopupMiningTargetButton(
      constraints: BoxConstraints.tightFor(
        width: _CompactPopupCloseButton.height,
        height: _CompactPopupCloseButton.height,
      ),
    );
  }

  /// TODO-951 症状B：独立于滑动手势的关闭入口。点它直接 [_close]（无滑出动画），
  /// 渲染在 [SwipeDismissWrapper] 之外，任何平台/是否启用滑动关闭都恒可关、不耦合动画。
  Widget _buildCloseButton() {
    return _CompactPopupCloseButton(
      key: const ValueKey<String>('popup_dictionary_close_button'),
      onClose: _close,
    );
  }

  Widget _buildStack(
    BuildContext context, {
    required double fullCardHeight,
    required double webViewOverflowHeight,
  }) {
    if (_popup.entries.isEmpty) return const SizedBox.shrink();

    // TODO-951 症状C：常驻热槽（visible=false）也要进树保持其 WebView 预热；停靠几何
    // 走共享 [parkedPopupLayer]（BUG-135 单一真相：真·屏外 screen.width+8 + Visibility），
    // 与 reader/video/首页三宿主同机制（TODO-1379）。Clip.none 让停在屏外的层不被裁、
    // 继续预热。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double cardWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 0;
        final double cardHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 0;
        return Stack(
          key: _resultStackKey,
          clipBehavior: Clip.none,
          children: <Widget>[
            for (int i = 0; i < _popup.entries.length; i++)
              _buildLayer(
                context,
                i,
                cardSize: Size(cardWidth, cardHeight),
                fullCardHeight: fullCardHeight,
                webViewOverflowHeight: webViewOverflowHeight,
              ),
            // BUG-2039 ③：本页此前是**唯一一个建了控制器却从不渲染停驻层**的宿主。
            // 控制器在所有出栈路径上都会把离栈层的 WebView 键停驻
            // （`_retireEntries`，本页 `truncateTo` 走的就是它），宿主不把它们挂在
            // 屏外，键背后的 element 当帧就被销毁——`_takeRealmKey()` 下次接管到的
            // 是一把已死的键，嵌套查词静默退回冷建。与另外六个宿主同一条原语。
            ...parkedRealmPopupLayers(
              parkedRealms: _popup.parkedRealms,
              screen: Size(cardWidth, cardHeight),
              isDark:
                  (appModel.overrideDictionaryTheme ?? Theme.of(context))
                      .brightness ==
                  Brightness.dark,
              overrideFillColor: appModel.overrideDictionaryColor,
            ),
          ],
        );
      },
    );
  }

  /// app 外查词窗口本身已是一张约束卡片，下钻层不再用「贴选区的小浮卡」
  /// （那是全屏阅读器内 `buildNestedPopupLayer` 的语义，套进小卡里会被压成小窗），
  /// 而是与基础层一样满卡渲染、不透明覆盖下层（BUG-051 的第一症状）。
  /// 基础层（index 0）透明、横滑交由整卡外层；嵌套层不透明、自带横滑返回上一层。
  Widget _buildLayer(
    BuildContext context,
    int index, {
    required Size cardSize,
    required double fullCardHeight,
    required double webViewOverflowHeight,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final DictionaryPopupEntry entry = _popup.entries[index];
    final int builtSession = entry.lookupSession;
    final bool isBase = index == 0;
    final bool isDark =
        (appModel.overrideDictionaryTheme ?? Theme.of(context)).brightness ==
        Brightness.dark;
    final Widget layer = DictionaryPopupLayer(
      // 本页的弹窗栈由 [_popup] 登记为弹窗动作的执行体（栈顶可见层）。
      shortcutRouting: DictionaryPopupShortcutRouting.stack,
      shortcutSurface: dictionaryPopupInputSurface,
      onLookupMined: () {
        final DictionaryPopupLookup lookup = _popup.lookupOf(entry);
        return (Map<String, String> fields, MinePopupResult result) {
          final LookupMinedCard? card = result.lookupMinedCard(fields);
          if (card != null) _popup.noteLookupMined(lookup, card);
        };
      },
      // 弹窗持焦时它自己四个动作的键经回传桥交回 Dart（app 内 popup.js 的键盘判定是关的，
      // BUG-5968），与本 mixin 建的嵌套层同一个入口（含对话框期间不落地的门）。
      inputSpec: dictionaryPopupInputSpec,
      onHostInputToken: routeDictionaryPopupHostInputToken,
      // TODO-1065：独立查词窗（popup_main 宿主 / 悬浮字幕外部弹窗）跑在透明浮动窗里，
      // 圆角卡由 Flutter FushiPopupSurface 画；令弹窗 WebView `<html>` 透明，消除
      // documentElement 不透明填充铺满整窗的泛白（in-app 与桌面 global-lookup 不受影响）。
      transparentDocumentBackground: true,
      result: entry.result,
      restoreScrollTop: entry.restoreScrollTop,
      lookupSession: entry.lookupSession,
      isSearching: entry.isSearching,
      // TODO-951 症状C：常驻热槽（isWarmSlot）的 WebView 全程挂载、冷加载一次后复用，
      // 消除「每次查词重建弹窗 WebView 露白屏一瞬」。与 reader/video/首页查词同口径。
      keepWebViewWarm: entry.isWarmSlot,
      webViewKey: entry.webViewKey,
      // TODO-869：本层有后代弹窗时注入 __hasChildPopup，点卡片本体留白才能关子窗。
      hasChildPopup: index < _popup.entries.length - 1,
      isDark: isDark,
      topBarScale: dictionaryPopupTopBarScale(
        appUiScale: appModel.popupDictionary.popupUiScale,
        dictionaryFontSize: appModel.prefsRepo.dictionaryFontSize,
      ),
      showBorder: false,
      swipeDismissible: !isBase,
      enableSwipeToClose: ReaderFushiSource.instance.enableSwipeToClose,
      // BUG-2770：触摸 / 触控笔滑关未设置时所有平台默认开（鼠标仍按上一行）。
      enableTouchSwipeToClose:
          ReaderFushiSource.instance.enableTouchSwipeToClose,
      overrideFillColor: isBase
          ? Colors.transparent
          : (appModel.overrideDictionaryColor ?? tokens.surfaces.page),
      // 基础层面板透明（整卡由外层画），盖板却必须不透明：否则热槽 WebView 里
      // popup.js 自画的「未找到」透出来，与 Flutter 占位叠成两份。
      coverFillColor: isBase ? _cardColor(tokens) : null,
      onDismiss: isBase ? _close : () => _popAt(index),
      onClose: isBase ? null : () => _popAt(index),
      onBack: null,
      // 弹窗内原地跳转历史（词头 / 链接 / 汉字点击）：跳过才给返回 / 前进。
      historyNav: entry.hasNavigationHistory
          ? DictionaryPopupHistoryNav(
              canGoBack: entry.canGoBack,
              canGoForward: entry.canGoForward,
              onBack: () => _navigateHistory(entry, forward: false),
              onForward: () => _navigateHistory(entry, forward: true),
            )
          : null,
      onRendered: () {
        if (entry.lookupSession != builtSession) return;
        if (_popup.revealRendered(entry) && mounted) setState(() {});
      },
      // 外壳按内容收缩只收裁剪框：WebView 仍按上界高度布局（见 [_buildPositionedCard]）。
      webViewOverflowHeight: webViewOverflowHeight,
      // 按内容测得外壳高度：JS 上报的视口对应的外壳是上界高度 [fullCardHeight]（WebView
      // 按它布局），差值增减即「源文本条 + 内容」的总高，不必在 Dart 猜各条的高度。
      // 上限 = 上界（设置值并以可用空间封顶）。与 app 内弹窗同一 [resolveAutoFitPopupHeight]。
      onContentMetrics: (double contentHeight, double viewportHeight) {
        if (!mounted ||
            !_popup.entries.contains(entry) ||
            entry.lookupSession != builtSession) {
          return;
        }
        final double minHeight = kLookupPopupMinHeight * _popupBoxScale;
        final double nextHeight = resolveAutoFitPopupHeight(
          currentPopupHeight: fullCardHeight,
          contentHeight: contentHeight,
          viewportHeight: viewportHeight,
          minHeight: minHeight < fullCardHeight ? minHeight : fullCardHeight,
          maxHeight: fullCardHeight,
        );
        _popup.setAutoFitHeight(entry, nextHeight);
      },
      // TODO-951 症状A：点**本层卡片本体的空白区**（popup.js 在 __hasChildPopup 为真时
      // 发 tapOutside，见 BUG-434）只关该层衍生的后代层（关一层），保留本层 + 祖先——
      // 不再 base 层 `_close` 整窗、nested 层 `_popAt(index)` 连本层一起关。与三个 in-app
      // 宿主的 dismissDescendantsOf(index) / truncateTo(index+1) 同语义。
      onTapOutside: () => _dismissDescendantsOf(index),
      onScrolledToBottom: entry.allLoaded
          ? null
          : () => loadMoreForEntry(entry: entry, controller: _popup),
      onTextSelected: (text, localRect, rubySpans, contextSentence) {
        if (_popup.entries.length > index + 1) {
          setState(() => _popup.truncateTo(index + 1));
        }
        _pushSearch(
          text,
          localRect,
          rubySpans: rubySpans,
          contextSentence: contextSentence,
        );
      },
      // 词头 / 交叉引用链接 / 汉字（onLinkClick 通道）：**原地跳转**而不是叠一层
      // 满卡子层——对齐 Hoshi Reader iOS（同一个 WebView 换内容，← → 在历史页间
      // 来回）。释义正文点词（onTextSelected）仍叠子层。
      onLinkClick: (query, localRect) => _navigateInPlace(index, entry, query),
      // 拍板台 Um72dWD9Cz：「查不到」时点词块 / 改查询词，同一层原地换词。
      onRefineQuery: (String query, String source) =>
          _navigateInPlace(index, entry, query, refineSource: source),
      refineSource: entry.refineSource,
      // 跨应用语音缓存（拍板 design-cross-app-audio-trim-ui）：每层的「+」都带这次查词
      // 截的句子音频，所以每层都给「调整句子音频」面板，读的是同一份快照。
      crossAppAudio: miningAudioSnapshot,
      // 嵌套层的词从释义正文点出来：例句是被点处那一句（反馈 TnKWBi4C-9）。
      onMineEntry: isBase
          ? _mineBaseEntry
          : (Map<String, String> fields) =>
                _reportMined(_editSentenceThen(fields, onMineEntry)),
      onUpdateEntry: isBase
          ? _updateBaseEntry
          : (AnkiNoteHandle note, Map<String, String> fields) =>
                _editSentenceThen(
                  fields,
                  (Map<String, String> edited) => onUpdateEntry(note, edited),
                ),
      // 嵌套层的词是从释义正文点出来的，例句就是被点处那一句；基础层按出自的那一行补
      // （[_withSourceSentence]）。
      prepareMiningFields: isBase ? null : () => _nestedSentenceFields(entry),
      createMiningSubmission: () {
        final DictionaryPopupLookup lookup = _popup.lookupOf(entry);
        return createMiningHandoff(() => mounted && _popup.holdsLookup(lookup));
      },
      // 不在提交时就关（settleOnSubmit 留空）：本窗是应用外查词窗，关掉它 `:popup` 进程就
      // 没有任何前台组件了，Android 随时可以冻结 / 回收它，卡会写到一半。等卡落地再关。
      // 「制卡后行为」听查词那一行（[lookupHostModule]）。伴屏里嵌着的是常驻面板，没有
      // 弹窗可关，收下后不动它。
      mineSettlement: MineSettlement(
        captureOrigin: () => _popup.captureLookupOnScreen(entry),
        onAccepted: widget.embedded
            ? null
            : () {
                if (!mounted) return;
                applyAfterMiningPopupAction(
                  afterMiningPopupAction,
                  dropPauseMark: dropLookupPauseMark,
                  closeAll: () => unawaited(_close()),
                );
              },
      ),
      // 反馈 uEnwXmBIR0：应用外查词窗给「编辑例句后制卡」（编辑框就在本窗口弹）。
      preMineSentenceEdit: true,
      onDuplicateCheck: checkDuplicate,
      onOverwriteTargetNoteId: findOverwriteTargetNote,
      onCopySentence: copySentenceHandlerForLayer(index, _popup),
      // 反馈 z26A3IZcKZ：☆ 收藏此前没接线，webview 的 favoriteEntry 桥见回调为 null 直接回
      // false（点了没反应、不落库）。收藏写主库 FavoriteWords（:popup 已以可写方式开着 Drift
      // 主库，与本窗的查词 / 制卡统计同一个库），与 app 内弹窗同一个 [onFavoriteEntry]；
      // 原句与制卡 `{sentence}` 同源（基础层补外部入口那一行，嵌套层是被点处那一句）。
      onFavoriteEntry: (Map<String, String> fields) => onFavoriteEntry(
        fields,
        lookupContext: FavoriteLookupContext(
          sentence:
              (isBase
                  ? _withSourceSentence(fields)
                  : withFallbackMiningSentence(
                      fields,
                      entry.contextSentence,
                    ))['sentence'] ??
              '',
        ),
      ),
      onFavoriteCheck: onFavoriteCheck,
      // 制卡目标切换不放层顶栏：基础层没有 header / 关闭 / 返回 / 历史，层顶栏整条不画，
      // 按钮跟着消失（BUG-3731）。本窗口在自己的搜索条上给一颗（[_buildMiningTargetButton]），
      // 基础层与嵌套层共用，不在子层顶栏里重复出现。
      showMiningTargetSwitch: false,
    );

    // TODO-951 症状C：可见层满卡渲染（BUG-051）；隐藏层（常驻热槽 / 挂起冷层）交给共享
    // [parkedPopupLayer] 停到真·屏外继续预热（BUG-135 收口处，与 reader/video/首页同
    // 机制）。TODO-1379：此前只在卡片局部坐标系挪 `cardWidth + 8` + IgnorePointer——
    // 窄卡/宽屏下隐藏的 Android 原生 WebView 平台视图仍留在屏内，IgnorePointer 只挡
    // Flutter 命中测试、挡不住原生视图直接截获触摸，弹窗内上下滚动/点击全被吃掉（横滑
    // 关闭是 Flutter 层手势所以幸存）。screen 取窗口尺寸：卡片原点 ≥ 0，卡片局部
    // x = screen.width + 8 必在窗外，原生视图放行触摸。
    return parkedPopupLayer(
      // 与 base_source_page / mixin 侧 BUG-941 同根因：相邻层（占位/隐藏热槽）插拔时
      // 无 key 的 Positioned 会按位置错配更新、拆建原生 WebView 平台视图，热槽冷重载。
      // 以 entry 身份钉住整层。
      key: ObjectKey(entry),
      pos: Rect.fromLTWH(0, 0, cardSize.width, cardSize.height),
      // BUG-797/1040/1327/1364 同族收口：查词浮层的**每个**子项都必须与
      // [DictionaryPageMixin.lookupPopupHiddenByDialog] 相与。本表面（安卓独立查词窗）
      // 今天恰好接不出对话框——`_buildLayer` 没传 `onMinedCardAction` / `onOpenInAnki` /
      // `onOpenSentenceContextModal`，唯三会调 `runWithLookupPopupHidden` 的入口都不在，
      // 于是计数恒 0、本条件恒真。但「安全」来自这个**非局部**的接线巧合，而不是本层
      // 自身：哪天给这里补上制卡动作对话框，安卓原生 WebView 平台视图会立刻按 airspace
      // 盖住它（BUG-797 的原始症状，且这窗就是安卓专用）。故在此显式接线，让不变量由
      // 本层自己持有（守卫 test/pages/lookup_overlay_dialog_gate_guard_test.dart）。
      visible: entry.visible && !lookupPopupHiddenByDialog,
      entranceStartProgress: popupEntranceProgressAfter(
        entry.searchPlaceholderShownFor,
      ),
      screen: MediaQuery.sizeOf(context),
      // 跳转条画在整张卡外侧，归卡片那一层（[_framedCard]）。
      jumpBar: false,
      child: layer,
    );
  }

  /// TODO-951 症状A：关闭第 [index] 层**衍生的所有后代层**（index 更大的全部），保留
  /// 本层 + 祖先。线性扁平栈里 index 即 depth，故后代 = `index+1..end`，用
  /// [DictionaryPopupController.truncateTo] 精确裁。点最顶层（无后代）= no-op 栈不变。
  /// 与三个 in-app 宿主（base_source_page.dismissDescendantsOf /
  /// dictionary_page_mixin._dismissDescendantsOfLayer）同语义。
  void _dismissDescendantsOf(int index) {
    if (index < 0 || index >= _popup.entries.length - 1) return; // 无后代=no-op
    setState(() => _popup.truncateTo(index + 1));
  }
}

class PopupDictionarySearchBar extends StatelessWidget {
  const PopupDictionarySearchBar({
    required this.controller,
    required this.focusNode,
    required this.onSubmit,
    this.onClose,
    this.hintLocales,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSubmit;
  final VoidCallback? onClose;

  /// 输入法语言提示，由页面从偏好算出来传进来（组件自己不读 provider）。
  final List<Locale>? hintLocales;

  @override
  Widget build(BuildContext context) {
    return FushiCompactSearchRow(
      controller: controller,
      focusNode: focusNode,
      hintText: t.search,
      onSubmit: onSubmit,
      onClose: onClose,
      hintLocales: hintLocales,
      closeButtonKey: const ValueKey<String>('popup_dictionary_close_button'),
      fieldKey: const ValueKey<String>('popup_dictionary_search_field'),
      searchButtonKey: const ValueKey<String>('popup_dictionary_search_button'),
    );
  }
}

/// TODO-951 症状B：独立于滑动手势的关闭按钮。渲染在 [SwipeDismissWrapper] 之外，
/// 点它直接调 [onClose]（无滑出动画），与 search bar 内的旧关闭按钮视觉一致（[FushiIcons.close]
/// + 20 图标）。键沿用 `popup_dictionary_close_button`（桌面焦点驱动测试
/// + 既有 widget 测试都按此键定位）。
///
/// TODO-1144：高度对齐 [FushiCompactSearchRow] 的 44（其内是 `SizedBox(height: 44)`）。
/// 头部 Row 里关闭按钮与搜索栏并排，之前裸盒 36 高、搜索卡 44 高，居中对齐后产生 8px
/// 高差且背景不一致；命中区改为 36 宽 × 44 高与搜索卡等高（图标仍 20），消除高差。
class _CompactPopupCloseButton extends StatelessWidget {
  const _CompactPopupCloseButton({required this.onClose, super.key});

  final VoidCallback onClose;

  /// 与 [FushiCompactSearchRow] 内 `SizedBox(height: 44)` 同高，头部 Row 两侧等高对齐。
  static const double height = 44;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return SizedBox(
      width: 36,
      height: height,
      child: FushiIconButton(
        icon: FushiIcons.close,
        enabledColor: tokens.surfaces.onVariant,
        size: 20,
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        padding: EdgeInsets.zero,
        onTap: onClose,
      ),
    );
  }
}
