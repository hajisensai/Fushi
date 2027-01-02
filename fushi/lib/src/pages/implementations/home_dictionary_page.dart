import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_swipe_action_row.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show Clipboard, KeyDownEvent, KeyEvent, SystemChannels;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/types/dictionary_media_type.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/models/dictionary_maintenance_service.dart'
    show DictionaryMaintenanceService;
import 'package:fushi/src/models/dictionary_repository.dart'
    show DictionaryRepository;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart'
    show lookupHighlightCharCount;
import 'package:fushi/src/pages/base_tab_page.dart';
import 'package:fushi/src/lookup/advanced_mining_handoff.dart';
import 'package:fushi/src/lookup/advanced_mining_handoff_gate.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSentenceSection, AdvancedMiningSubmission;
import 'package:fushi/src/lookup/lookup_ime_binding.dart';
import 'package:fushi/src/lookup/source_lookup_sentence.dart';
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show WordAudioRequest;
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart'
    show DictBrowsePanel;
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_reader.dart'
    show DictBrowseArticleSurface, DictBrowseReaderHost;
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_import_surface.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/lookup/apple/apple_lookup_history_row.dart';
import 'package:fushi/src/pages/implementations/lookup_history_row.dart';
import 'package:fushi/src/pages/implementations/shared_lookup_popup_host.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_divider.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_static_masthead.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';
import 'package:fushi/src/srs/lookup_event_recorder.dart';

/// 测试可见的查词状态探针：让 widget 行为测试直接断言「查词后 _isSearching 已复位」
/// 与「_loadMore 不再被永久阻塞」，从而钉住 [TODO-555] 的回归不变量
/// （searchDictionary 抛异常时不得卡住转圈 / 加载更多）。
@visibleForTesting
abstract class HomeDictionarySearchDebug {
  /// 当前是否处于查词中（true 时 query body 显示转圈、_loadMore 被阻塞）。
  bool get debugIsSearching;

  /// 触发一次「加载更多」（等价于滚动到底），返回派发的 future（被卡死时为
  /// 已完成 future，调用本身被 _isSearching 守卫吞掉）。
  Future<void> debugLoadMore();

  /// 直接发起一次查词（等价于在搜索框提交 [term]），返回内部派发的 future
  /// 以便测试 await 失败路径，避免依赖 UI 文本输入的异步链。[writeHistory] 默认
  /// false 以隔离历史写入 / autoRead 等副作用，只验证查词状态机。
  Future<void> debugSearch(String term, {bool writeHistory});

  /// 直接走 HomeDictionaryPage 的生产 `_pushNestedPopup` 路径打开 app 内查词浮层。
  /// [selectionRect] 是被查词的屏幕矩形（缺省为左上角附近的固定点），用来把浮卡摆到
  /// 指定位置（如软键盘避让的真机复测要让卡片落在屏幕下半）。
  /// 前提：结果区已挂载（先 [debugSearch]），浮层挂在结果区之后（BUG-6353）。
  Future<int> debugOpenPopup(String term, {Rect? selectionRect});

  /// 走同一条生产路径在当前栈顶之上再压一层**嵌套**浮层（不复用常驻热槽，与用户在
  /// 弹窗里点词的路径一致）。BUG-2039 ③ 的停驻 realm 接管只在这条路径上发生。
  Future<int> debugOpenNestedPopup(String term);

  /// 当前顶层浮层的 WebView State 身份（用于断言「再嵌套接管的是同一个 WebView」）。
  Object? get debugTopPopupWebViewState;

  /// 当前可见栈深度与停驻 realm 数。
  ({int depth, int parkedRealms}) get debugPopupStackShape;

  /// 当前顶层浮层按 DOM 测量得到的自适应总高；尚未测量/无层时为 null。
  double? get debugTopPopupAutoFitHeight;

  /// 在当前顶层浮层 WebView 内执行验收脚本（测试功能按钮与 DOM 状态）。
  Future<dynamic> debugEvaluateTopPopup(String source);

  /// 在顶层浮层上走快捷键 popupOpenFind 的同一入口（打开内容内搜索，并把键盘焦点交进
  /// WebView）。没有可见浮层时返回 false。
  Future<bool> debugOpenFindInTopPopup();

  /// 关闭整条浮层栈，等价于用户从顶层关闭。
  void debugClosePopup();
}

/// 「把用户送进搜索框」的一次请求。承载面（[HomeDictionaryPage]）不保活——切走即
/// 销毁、切回冷建，所以请求必须是**可挂起、由页面消费掉**的值，而不是一次性的
/// 通知脉冲：底栏点「查词」时页面还没挂载，脉冲发出去无人接。与桌面取词的
/// [DesktopLookupService.pendingRequest] 同范式。
///
/// [intent] 是这条请求的**意图**，不是调用方的旗标堆叠（见 [DictionaryFocusIntent]）。
@immutable
class DictionaryFocusRequest {
  const DictionaryFocusRequest(this.intent);

  final DictionaryFocusIntent intent;
}

/// 「把用户送进搜索框」时对已有查询的处置——一个调用来源一种意图，别再往上堆 bool。
enum DictionaryFocusIntent {
  /// 只聚焦，不动已有文本：热键「聚焦搜索框」= 「我要编辑当前查询」。
  keepQuery,

  /// 先清空搜索框与查询结果再聚焦：用户从导航（底栏 / 侧栏 rail）点进查词 =
  /// 「我要查个新词」，键盘随焦点弹起。
  clearQuery,

  /// 聚焦并**全选**已有文本：app 外热键「置顶主窗并打开查词页」。用户按它多半是要查
  /// 新词——直接打字就替换；但也可能只是切回来看上次的结果（尤其配合「查词页按 Esc
  /// 最小化」来回切），什么都不打就原样保留。浏览器地址栏 Ctrl+L 的模型。
  selectQuery,
}

/// 搜索区建议面板最多列几条最近搜索（MD3 chip）。
const int _kRecentSearchLimit = 8;

/// Apple 建议面板是 inset grouped 行，比 chip 占高，只列这么多条。
const int _kRecentSearchAppleRows = 5;

/// MD3 Expressive 结果卡圆角（extra-large 形状档）。
const double _kResultCardRadiusMd3 = 28;

/// 按下「制卡」那一刻结果区的例句；[chosen] = 用户在高级制卡里选过 / 改过，直接写进例句。
typedef _ResultMiningInputs = ({String sentence, bool chosen});

/// The body content for the Dictionary tab in the main menu.
class HomeDictionaryPage extends BaseTabPage {
  const HomeDictionaryPage({
    super.key,
    this.focusSignal,
    this.showBackButton = false,
    this.initialQuery,
  });

  /// 待消费的聚焦请求（见 [DictionaryFocusRequest]）。本页消费后置回 null，故同一
  /// 请求不会被重复执行，下一次点击也总是 null→request 的真实变化。
  final ValueNotifier<DictionaryFocusRequest?>? focusSignal;

  /// 挂载后立即当作用户输入查一次的文本（不写查词历史）。新手引导用它把练习句子
  /// 直接喂进本页：源文本条显示整句，用户在真实查词面板里点词。与在搜索框里粘贴
  /// 这句话走**同一条** [_search] 路径，不另开入口。
  final String? initialQuery;

  /// 本页作为**独立路由**承载时（查词 tab 被「功能模块」隐藏，热键/桌面取词仍要有
  /// 落地面，见 HomePage 的 `_revealDictionary`）在页头左侧显示返回箭头。作为 tab
  /// 内容时恒 false —— 切 tab 不产生路由栈，画一个返回箭头没有可返回的目标。
  final bool showBackButton;

  @override
  BaseTabPageState<HomeDictionaryPage> createState() =>
      _HomeDictionaryPageState();
}

class _HomeDictionaryPageState extends BaseTabPageState<HomeDictionaryPage>
    with
        DictionaryPageMixin,
        WidgetsBindingObserver,
        SharedLookupPopupOwnerState<HomeDictionaryPage>
    implements HomeDictionarySearchDebug, DictBrowseReaderHost {
  /// 词典清单与查词历史不是 Listenable，变化只由 AppModel 广播；查词弹窗 mixin 另读十几项
  /// 外观偏好。
  @override
  AppModelScope get appModelScope => AppModelScope.everything;

  @override
  AppModel get mixinAppModel => appModel;

  /// 首页查词不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.global;

  /// 首页查词没有自己的播放，查词不按住任何东西，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  @override
  ThemeData get mixinTheme => theme;

  @override
  MediaType get mediaType => DictionaryMediaType.instance;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  /// 语言取 [appModelNoUpdate] 而**不是** `appModel`：后者在 mounted 时是
  /// `ref.watch`（`base_page.dart`），而 [LookupImeBinding.attach] 在 `initState`
  /// 里**同步**调一次 `languageOf()`——在 build 之外建立 InheritedWidget 依赖会被
  /// Flutter 当场抛（debug 下点进查词 tab 直接红屏）。这里也本来就不该 watch：
  /// 输入法语言变了只需下次同步时读到新值，不需要整页重建。
  late final LookupImeBinding _imeBinding = LookupImeBinding(
    languageOf: () => appModelNoUpdate.effectiveLookupImeLanguage,
  );

  DictionarySearchResult? _result;

  // ── 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md §7）──────────────
  // 本页只持有翻阅会话、交接搜索词与挂载点；翻阅的全部 UI 与状态在 dict_browse/。

  DictBrowseSession? _browseSessionOrNull;

  DictBrowseSession get _browse => _browseSessionOrNull ??= DictBrowseSession(
    prefs: ref.read(preferencesRepositoryProvider),
    dictionaries: () => appModelNoUpdate.lookupViewDictionaries,
    selection: () => appModelNoUpdate.lookupSelection,
    // 停在翻阅页上时：导入 / 删除 / 开关词典、后台补建键表完成都就地重读词典组。
    refreshOn: <Listenable>[
      DictionaryRepository.dictionariesRevision,
      DictionaryMaintenanceService.headwordIndexesRevision,
    ],
  )..addListener(_onBrowseChanged);

  /// 本页此刻是不是宽屏布局：页面最外层的 LayoutBuilder 一次算出、经
  /// [_WideLayoutWatcher] 的生命周期方法记下（不在 builder 里赋值）。页头、搜索区、正文与
  /// 返回键在 build 里一律用参数传下去的同一个值；只有事件回调（桥入口）读这个字段。
  bool _layoutWide = false;

  /// 上次按哪一版词典组刷新过翻阅桥（[DictBrowseSession.groupRevision]）。
  int _bridgeGroupRevision = -1;

  /// 翻阅阅读区的正文表面由本页造（依赖反转，见 [DictBrowseReaderHost]）：WebView 挂本页的
  /// 查词弹窗栈与制卡回调，与查词结果区同一套。
  @override
  DictBrowseArticleSurface createArticleSurface() =>
      _DictBrowseArticleSurface(this);

  /// 阅读区 WebView 的高级制卡入口（[advancedMiningOpenerFor] 是受保护成员，经本页转交）。
  OpenAdvancedMiningCallback? _articleMiningOpener(
    GlobalKey<DictionaryPopupWebViewState> webViewKey,
  ) => advancedMiningOpenerFor(webViewKey);

  /// 查词结果里的翻阅桥（可翻阅词典 + 文案）；null = 没有可翻阅的词典。
  DictionaryBrowseBridge? _browseBridge;
  int _browseBridgeGeneration = 0;

  void _onBrowseChanged() {
    if (!mounted) return;
    setState(() {});
    // 直接进了翻阅（宽屏开关 / 窄屏「打开词典页时 = 翻阅」）而还没查过词：查词结果的
    // 渲染回调不会来，翻阅正文里划词弹出的查词弹窗也要有「在 X 中翻阅」——词典组每重读
    // 一次就刷新一次桥。
    final DictBrowseSession? session = _browseSessionOrNull;
    if (session != null && session.groupRevision != _bridgeGroupRevision) {
      _bridgeGroupRevision = session.groupRevision;
      unawaited(_refreshBrowseBridge());
    }
  }

  @override
  DictionaryBrowseBridge? get popupBrowseBridge =>
      kDictBrowseFeatureEnabled ? _browseBridge : null;

  @override
  void onPopupOpenInBrowse(String dictionary, String key) {
    if (!kDictBrowseFeatureEnabled) return;
    if (_hasVisiblePopup) _popNestedPopupAt(0);
    _openInBrowseFromLookup(dictionary, key);
  }

  /// 桥：「在 X 中翻阅」/「本词典还有」→ 带（词典, 键）进翻阅并定位（spec §7.2）。
  void _openInBrowseFromLookup(String dictionary, String key) {
    if (!kDictBrowseFeatureEnabled) return;
    unawaited(_browse.openFromLookup(dictionary, key, compact: !_layoutWide));
  }

  /// 查词结果画完之后（绝不拖慢查词本身）：按翻阅会话最近一次读到的索引状态刷新可翻阅
  /// 词典，再单独检索「本词典还有」的候选推给结果区。状态只由会话读（每次读完
  /// [DictBrowseSession.groupRevision] +1，[_onBrowseChanged] 再调回这里），这里不另问引擎。
  Future<void> _refreshBrowseBridge() async {
    if (!kDictBrowseFeatureEnabled) return;
    final DictionarySearchResult? result = _result;
    final int generation = ++_browseBridgeGeneration;
    final DictBrowseSession session = _browse;
    if (!session.controller.groupLoaded) {
      // 还没读过状态：起会话读一次，读到后经 _onBrowseChanged 回到这里。读失败不改
      // groupRevision，不会因此反复重读；下一次查词结果画完再试。
      session.ensureStarted();
      return;
    }
    final DictionaryBrowseBridge? bridge = dictBrowseBridgeFor(
      session.bridgeDictionaries,
    );
    if (bridge?.dictionaries.join('\u0000') !=
        _browseBridge?.dictionaries.join('\u0000')) {
      setState(() => _browseBridge = bridge);
      // 桥先随这一帧下发（重发桥会清掉已推的候选），候选再推。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _browseBridgeGeneration) return;
    }
    if (bridge == null || result == null) return;
    final Set<String> shown = <String>{
      for (final DictionaryEntry e in result.entries) e.dictionaryName,
    };
    final List<String> dictionaries = <String>[
      for (final String d in bridge.dictionaries)
        if (shown.contains(d)) d,
    ];
    final List<String> expressions = <String>{
      for (final DictionaryEntry e in result.entries)
        if (dictionaries.contains(e.dictionaryName)) e.word,
    }.toList();
    final Map<String, Object?> candidates =
        await fetchDictBrowseBridgeCandidates(
          engine: session.engine,
          expressions: expressions,
          dictionaries: dictionaries,
          hiddenPrefixesOf: ref
              .read(preferencesRepositoryProvider)
              .dictBrowseHiddenKeyPrefixesOf,
        );
    if (!mounted ||
        generation != _browseBridgeGeneration ||
        !identical(result, _result)) {
      return;
    }
    _resultWebViewKey.currentState?.setBrowseCandidates(candidates);
  }

  /// 宽屏：页头的「查词 / 翻阅」开关（spec §7.1，D15 会话内记住）。切到翻阅时把搜索
  /// 框里的词带过去。
  Widget _buildModeSwitch() {
    return adaptiveSegmentedButton<DictionaryPageMode>(
      context: context,
      tonal: true,
      segments: <ButtonSegment<DictionaryPageMode>>[
        ButtonSegment<DictionaryPageMode>(
          value: DictionaryPageMode.lookup,
          label: Text(
            t.dict_browse_mode_lookup,
            key: const ValueKey<String>('dict_browse_mode_lookup'),
          ),
        ),
        ButtonSegment<DictionaryPageMode>(
          value: DictionaryPageMode.browse,
          label: Text(
            t.dict_browse_mode_browse,
            key: const ValueKey<String>('dict_browse_mode_browse'),
          ),
        ),
      ],
      selected: <DictionaryPageMode>{DictBrowseSession.lastWideMode},
      onSelectionChanged: (Set<DictionaryPageMode> v) {
        if (v.isEmpty) return;
        final DictionaryPageMode mode = v.first;
        if (mode == DictionaryPageMode.browse) {
          final String word = _controller.text.trim();
          if (word.isNotEmpty) {
            _browse.controller.setPanel(DictBrowsePanel.search);
            _browse.controller.setQuery(word);
          }
        }
        _browse.setWideMode(mode);
        setState(() {});
      },
    );
  }

  /// 查词弹窗栈与根 Overlay 浮层宿主。首页外壳里与游戏 tab 的 texthooker 共用同一个
  /// （只有一个常驻热槽 WebView，拍板台 design-shared-lookup-webview）；外壳外（独立
  /// 查词路由、新手引导）私有一个。
  late final SharedLookupPopupHost _popupHost;

  /// 外壳外私有的宿主（本页负责销毁）；共用时为 null。
  SharedLookupPopupHost? _ownedPopupHost;

  DictionaryPopupController get _popup => _popupHost.controller;

  final GlobalKey _resultStackKey = GlobalKey();

  /// 原文限高视口（[BoundedSourceLookupViewport]）的滚动控制器。
  final ScrollController _sourceScrollController = ScrollController();

  /// 结果区 [DictionaryPopupWebView] 的 key——顶层查词把 WebView 局部 localRect 经它的
  /// render box `localToGlobal` 映成屏幕坐标（[popupWordScreenRect]），与提到根 Overlay
  /// 后的弹窗坐标系（真实屏幕空间）统一（TODO-617）。
  final GlobalKey<DictionaryPopupWebViewState> _resultWebViewKey =
      GlobalKey<DictionaryPopupWebViewState>();

  /// 本页所在的保活 tab 此刻是否是当前 tab（[SectionVisibility]；不在首页外壳里
  /// ——独立查词路由、新手引导——恒为 true）。藏着时不消费待查词与聚焦请求，
  /// 变成可见后再消费（见 [didChangeDependencies]）。
  bool _sectionVisible = true;

  bool _isSearching = false;
  String _lastQuery = '';
  bool _allLoaded = false;
  Timer? _debounceTimer;
  String _sourceLookupText = '';
  int _searchGeneration = 0;

  /// 结果区的查词事件（spec 2026-12-11「实现契约 B」）。结果区不是弹窗：输入框边打边查的中间结果不算一次查词，
  /// 与查词历史同一个判据——用户「定下」的结果才算（显式查词 / 回车 / 失焦提交 / 源文本条点字 / 点开历史），
  /// 从定下那一刻起到换词 / 清空 / 离屏（tab 切走、被整页盖住）为止是这一次查词。
  final LookupEventSessionSet<int> _resultLookupEvents =
      LookupEventSessionSet<int>();

  /// 结果区「一次查词」的序号：顶层查词 / 扫描查词 / 点开历史各 +1，「加载更多」不变（同一次查词变长）。
  int _resultLookupSeq = 0;

  /// 已定下的那次查词的序号（见 [_resultLookupEvents]）。
  int _resultLookupConfirmed = -1;

  /// 因离屏结束的那次查词的序号：回到屏上不再算一次新查词。
  int _resultLookupRetired = -1;

  /// 结果区此刻在不在屏上（保活 tab 切走 / 被不透明路由盖住时宿主的 [TickerMode] 关闭）。由
  /// [didChangeDependencies] 按 [TickerMode] 更新，状态迁移（[_confirmResultLookup]）直接用它同步，不经重建。
  bool _resultOnScreen = true;

  /// 把结果区此刻的状态交给 [_resultLookupEvents]（幂等）。两类触发：状态迁移当场调（定下一次查词：
  /// [_confirmResultLookup]；可见性变化：[didChangeDependencies]），以及 build 时对齐结果本身的变化（换词 / 清空 /
  /// 加载更多都在 setState 里改 [_result]）。查词的开始时刻不依赖重建时序。
  void _syncResultLookupEvents() {
    // 翻阅层与查词层在同一路由，页面级 TickerMode 看不见两层的交替。
    // 只记录查词层真正可见的时段，不把翻阅正文的时间算在上一条查词里。
    final DictBrowseSession? browse = _browseSessionOrNull;
    final bool lookupVisible = !kDictBrowseFeatureEnabled
        ? true
        : _layoutWide
        ? DictBrowseSession.lastWideMode == DictionaryPageMode.lookup
        : browse == null ||
              (!browse.browseRoot &&
                  browse.compactDepth == DictBrowseCompactDepth.none);
    final bool onScreen = _resultOnScreen && lookupVisible;
    final DictionarySearchResult? result = _result;
    final int seq = _resultLookupSeq;
    final bool live =
        result != null &&
        seq == _resultLookupConfirmed &&
        seq != _resultLookupRetired;
    if (live && !onScreen && _resultLookupEvents.sessionFor(seq) != null) {
      _resultLookupRetired = seq;
    }
    _resultLookupEvents.sync(<LookupEventSurface<int>>[
      if (live && onScreen && seq != _resultLookupRetired)
        (
          key: seq,
          source: lookupEventSource,
          result: result,
          sentence: () {
            final String? sentence = _resultLookupContext?.sentence;
            return sentence == null
                ? null
                : (sentence: sentence, shownMs: null);
          },
        ),
    ]);
  }

  /// 拍板台 rf--UcsGta：应用外热键查词开了「抓取上下文」时随请求带来的当前句与前后句
  /// （[DesktopLookupRequest.capturedContext]），以及它对应的源文本。只在源文本条仍是
  /// 那次请求的文本时生效（[_activeCapturedContext]）——用户改查别的词就不再属于它。
  CapturedSentenceContext? _capturedContext;
  String _capturedSourceText = '';

  /// 结果区高级制卡选的前后句（与阅读器 / 视频同一份草稿语义），每次新请求清空。
  final MiningSentenceDraft _capturedDraft = MiningSentenceDraft();

  /// 拍板台 rf--UcsGta-overlay：应用外查词覆盖窗点「高级制卡」转交过来的词条。结果区
  /// 画完**这次请求**的结果后为它打开高级制卡对话框；用户先改查了别的词就作废——
  /// 铸新查词代（[_mintSearchGeneration]）时立刻撤销，在途的定位回包也会被闸门挡下
  /// （HBK-AUDIT-003）。状态机见 [AdvancedMiningHandoffGate]。
  late final AdvancedMiningHandoffGate<
    DictionarySearchResult,
    DictionaryPopupWebViewState
  >
  _advancedMiningGate =
      AdvancedMiningHandoffGate<
        DictionarySearchResult,
        DictionaryPopupWebViewState
      >(
        currentGeneration: () => _searchGeneration,
        renderedTarget: _advancedMiningRenderTarget,
        locate: _locateHandedOffEntry,
        open: _openHandedOffAdvancedMining,
        onNotFound: _onHandedOffEntryNotFound,
      );

  /// 源文本条上「这次查的是哪几个字」的 Yomitan 式扫描高亮。
  ///
  /// 查词是「从被点的字到串尾」的整段后缀交给引擎最长匹配（BUG-1478），所以查询串
  /// 本身看不出命中了多长；不标出来，用户在「と言いつつ」上点第一个字，根本无从
  /// 判断结果是「と言い」还是「と」。跨度长度只能等引擎回报，故本页持有它。
  ///
  /// 迟到回报由 [_searchGeneration] 一并挡住：高亮现在与下方结果同源于一次主查词，
  /// 结果被判过期，长度也就到不了这里，不再需要第二个发号器（那正是它被摘掉的原因）。
  SourceLookupHighlight? _sourceHighlight;

  /// 源文本条是否与结果卡的词头重复（整段源文本恰好就是命中的那个词）。
  ///
  /// 搜索框直接查一个词时，源文本条上是同一个词、整段都被扫描高亮框住，紧接着结果卡
  /// 的词头又把它（带注音）大字画一遍——用户看到的是「绿色色块大字 + 词头大字」两份
  /// 同一个词。条的价值在于对整句做 Yomitan 式扫描，整段即命中的那个词时它没有可
  /// 扫描的余地，此时收起。
  ///
  /// 只在扫描高亮落地时（与结果同一帧）重算；新查询在途时沿用上一次的判定，避免旧
  /// 结果还挂着、新高亮未到的那几十毫秒里条先冒出来再缩回去。默认收起：首次查询在
  /// 结果到来前结果卡本就不在场。
  bool _sourceStripRedundant = true;

  bool _historyWritten = false;

  /// 搜索区（搜索栏 + 其下的「最近搜索」面板）是否持有焦点。决定 SearchView 式
  /// 展开（最近搜索面板）与 Apple 下大标题折叠。按**整个搜索区**而不是只按输入框
  /// 判：手柄 / Tab 从输入框走到面板里的建议上时面板不能收起，否则焦点所在的那一项
  /// 当场被摘掉。
  bool _searchRegionFocused = false;

  /// 搜索区的身份：宽窄布局切换（拖窗跨断点）时搜索区换了父节点，用 GlobalKey 让
  /// 输入框连同焦点 / 组字状态一起搬过去，而不是重建成一个失焦的新输入框。
  final GlobalKey _searchRegionKey = GlobalKey(
    debugLabel: 'home-dictionary-search-region',
  );

  /// 仅测试可见：最近一次派发的查词 future（[debugSearch] 返回它以便
  /// await 失败路径）。生产路径仍 fire-and-forget，不改变行为。
  Future<void>? _lastDispatchedSearch;

  /// 软键盘此刻是否弹着（移动端，窗口底部 viewInsets > 0）。由
  /// [didChangeMetrics] 维护：Scaffold 会把 body 的 viewInsets 抹成 0，本页读
  /// `MediaQuery.viewInsetsOf` 拿不到，必须看 View 本身。
  bool _softKeyboardVisible = false;

  bool _readSoftKeyboardVisible() {
    return (View.maybeOf(context)?.viewInsets.bottom ?? 0) > 0;
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final bool visible = _readSoftKeyboardVisible();
    if (visible == _softKeyboardVisible) return;
    setState(() => _softKeyboardVisible = visible);
  }

  /// 搜索栏尾部「收起键盘」的显示判据（反馈 cczhbM7ZOI）：只在触屏平台、搜索框
  /// 持焦且软键盘真的弹着时出现——此前收键盘只能点一块不聚焦的空白（查词页几乎没有），
  /// 返回键又会清空查询或退出 app。
  bool get _showsHideKeyboardButton {
    final TargetPlatform platform = Theme.of(context).platform;
    if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
      return false;
    }
    return _softKeyboardVisible && _searchFocusNode.hasFocus;
  }

  /// 只收键盘、不交焦点：与提交后收键盘（BUG-2686）同一理由——unfocus 会被
  /// FushiFocusRoot 的被动修复把焦点还回搜索框，键盘又弹一次。再点一下框
  /// （EditableText.requestKeyboard）键盘就回来。
  void _hideSoftKeyboard() {
    unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
  }

  Widget _buildHideKeyboardButton() {
    return FushiStaggeredEntrance(
      key: const ValueKey<String>('home_dictionary_hide_keyboard_entrance'),
      index: 0,
      child: FushiIconButton(
        key: const ValueKey<String>('home_dictionary_hide_keyboard_button'),
        tooltip: t.lookup_page_hide_keyboard,
        icon: FushiIcons.keyboard,
        onTap: _hideSoftKeyboard,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    // BUG-5489：词典文件状态变了（装载判定 / 重新导入后）就重画空态说明与结果上方横幅。
    listenTo(DictionaryFileHealthMonitor.instance, _onDictionaryFileHealth);
    _popupHost =
        SharedLookupPopupScope.maybeOf(context) ??
        (_ownedPopupHost = SharedLookupPopupHost());
    // 私有宿主随本页销毁：先于 detach 登记 = 逆序撤销时先 detach、后释放（摘根
    // Overlay 浮层 entry 再释放 controller，见 dispose）。initState 半途抛错时同样
    // 按这个顺序撤（BUG-5604）。
    final SharedLookupPopupHost? ownedPopupHost = _ownedPopupHost;
    if (ownedPopupHost != null) onTeardown(ownedPopupHost.dispose);
    // 登记为宿主页；成为渲染方时经 [onSharedLookupPopupClaimed] 接线查词计数。
    _popupHost.attach(this);
    onTeardown(() => _popupHost.detach(this));
    WidgetsBinding.instance.addObserver(this);
    onTeardown(() => WidgetsBinding.instance.removeObserver(this));
    // 挂载时键盘可能已经弹着（从别的输入框切过来），补读一次初值。
    schedulePostFrame((_) => didChangeMetrics());
    listenTo(appModelNoUpdate.dictionarySearchAgainNotifier, _searchAgain);
    listenTo(
      appModelNoUpdate.dictionaryEntriesNotifier,
      _onDictionaryEntriesChanged,
    );
    _searchFocusNode.addListener(_onFocusChanged);
    _imeBinding.attach(focusNode: _searchFocusNode);
    listenTo(widget.focusSignal, _consumeFocusRequest);
    listenTo(DesktopLookupService.instance, _onDesktopLookupPending);
    // TODO-376：挂载即消费一次挂载前已排入的 pending。桌面悬浮字幕点词 / 深链在切到
    // 本 tab *之前* 就把待查词排进 pendingText 并 notify，那次 notify 发生在本页
    // addListener 之前收不到。故挂载即排一次后帧消费已存在的 pending（有 pending 才
    // 消费，无 pending 则 no-op，不会乱消费）。
    schedulePostFrame((_) {
      if (mounted) _onDesktopLookupPending();
    });
    // 同理，导航点进本 tab 的聚焦请求也排在本页挂载**之前**（本页不保活，点击那
    // 一刻它还不存在），挂载即消费一次已排入的 pending。
    schedulePostFrame((_) {
      if (mounted) _consumeFocusRequest();
    });
    // 新手引导的练习句子：挂载后当作用户输入查一次（不写历史），源文本条随即显示
    // 整句供点词。
    final String? initialQuery = widget.initialQuery;
    if (initialQuery != null && initialQuery.trim().isNotEmpty) {
      schedulePostFrame((_) {
        if (mounted) _search(initialQuery, writeHistory: false);
      });
    }
    // TODO-931: 首页查词原本每次 lookup 走 replaceStack 销毁+冷建弹窗 WebView，连点会让某次
    // WebView 析构撞上上一个 WebView 仍在途的 WebResourceRequested 拦截 deferral → Windows
    // inappwebview fork 里 use-after-free 崩溃。与 reader（base_source_page）/ video 一致，
    // 开页 seed 一个常驻隐藏热槽：弹窗 WebView 冷加载一次后全程复用，消除「每次查词销毁+重建
    // WebView」的高频 create/destroy。
    schedulePostFrame((_) {
      if (mounted) _seedWarmPopup();
    });
  }

  /// TODO-931：开页 seed 一个常驻隐藏热槽，使查词弹窗 WebView 冷加载一次后全程复用
  /// （消除连点时反复 create/destroy WebView 触发的 Windows UAF 崩溃）。低内存模式不保留
  /// 热槽（[DictionaryPopupController.seedWarmSlot] 据 lowMemory 早退）。热槽隐藏在栈中，
  /// 真实挂载到根 Overlay 由 [_syncPopupOverlay] 在结果区渲染后完成（彼时才有可 lookup 的
  /// 词条 WebView）。
  void _seedWarmPopup() {
    if (!mounted) return;
    // 本页只在 AppModel 初始化完成后才挂载（根组件在那之前只画加载态）。
    _popup.lowMemory = appModel.prefsRepo.lowMemoryMode;
    setState(() => _popup.seedWarmSlot());
  }

  /// 消费一条待处理的聚焦请求（挂载后 / 在场时收到通知都走这里）。
  void _consumeFocusRequest() {
    final ValueNotifier<DictionaryFocusRequest?>? signal = widget.focusSignal;
    final DictionaryFocusRequest? request = signal?.value;
    if (signal == null || request == null) return;
    // 所在保活 tab 还藏着：请求留着，变成可见后由 [didChangeDependencies] 再消费。
    // 「点导航切到查词」是先切 tab 再发请求，请求到达时本页还没按新的可见性重建，
    // 外层的 ExcludeFocus 仍在——这时聚焦会被吞掉。
    if (!_sectionVisible) return;
    // 被全屏路由（阅读器 / 播放器）压在底下的 tab 承载不消费：同一个 focusSignal
    // 此刻还有另一个消费者——HomePage 为「被遮住」推的独立查词路由（同一个
    // HomeDictionaryPage、同一条信号）。底下这份先监听、先抢走请求，往看不见的
    // 搜索框上 requestFocus 等于把请求吞掉，用户看到的是最上层那页没有焦点。留给
    // 真正可见的那份消费。
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    signal.value = null;
    // 与 [_onDesktopLookupPending] 同一条纪律：不在帧中（idle，或已经在后帧回调里
    // ——挂载即消费那条路就是从 initState 的后帧回调进来的）直接执行，只有 build /
    // layout 进行中才排后帧。addPostFrameCallback **不调度帧**——「已经在查词页上
    // 再按热键」这条路没有任何 setState，排进去的回调要等到别的东西凑巧触发一帧
    // 才跑，焦点请求就这样悬空。
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      _applyFocusRequest(request);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyFocusRequest(request);
      });
    }
  }

  void _applyFocusRequest(DictionaryFocusRequest request) {
    if (!mounted) return;
    switch (request.intent) {
      case DictionaryFocusIntent.clearQuery:
        // _clearSearch 自带 requestFocus——清空与聚焦是同一个动作，别拆成两步。
        _clearSearch();
      case DictionaryFocusIntent.selectQuery:
        // 先选区后聚焦：EditableText 拿到焦点时只会把**无效**选区重置到文末，
        // 合法的全选原样保留。
        _controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _controller.text.length,
        );
        _focusSearchField();
      case DictionaryFocusIntent.keepQuery:
        _focusSearchField();
    }
  }

  /// 把用户送进搜索框并确保软键盘弹起（BUG-2687）。
  ///
  /// 光 `requestFocus` 不够：搜索框**已经有焦点**时它是空操作，而移动端焦点在、
  /// 键盘不在是常态——提交后收了键盘（BUG-2686）、系统返回键收了键盘，焦点都还
  /// 留在框里。此时已在查词页再点「查词」，框清空了键盘却不弹。
  /// [EditableTextState.requestKeyboard] 正是「点一下输入框」的语义：没焦点就
  /// 聚焦，有焦点就向输入法再要一次键盘。
  void _focusSearchField() {
    if (!_searchFocusNode.canRequestFocus) return;
    final EditableTextState? editable = _searchFocusNode.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (editable != null && editable.mounted) {
      editable.requestKeyboard();
    } else {
      _searchFocusNode.requestFocus();
    }
  }

  void _onDesktopLookupPending() {
    // 所在保活 tab 藏着时不消费（与「本页还没挂载」同义）：待查词留给把查词页
    // 显示出来的那条路——切到本 tab 后由 [didChangeDependencies] 消费，或 HomePage
    // 被遮住时推出来的独立查词路由在挂载后消费。
    if (!_sectionVisible) return;
    final DesktopLookupRequest? request =
        DesktopLookupService.instance.pendingRequest;
    if (request == null) return;
    DesktopLookupService.instance.clearPending();
    _sourceLookupText = request.text;
    _capturedContext = request.capturedContext;
    _capturedSourceText = request.text;
    _capturedDraft.clear();
    // 新的外部查词请求取代之前等着的转交；这次带来的转交在它的查词铸代后才挂上。
    _advancedMiningGate.revoke();
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      _runDesktopLookup(request);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _runDesktopLookup(request);
      });
    }
  }

  void _runDesktopLookup(DesktopLookupRequest request) {
    if (!mounted) return;
    // 显式查词（深链 / 浏览器扩展 / 悬浮字幕点词）：把主窗唤到前台。
    unawaited(DesktopLookupService.instance.bringPendingLookupToFront());
    // force——显式查词意图，即便与上次同词也要重查，页面不叠加「同词不重查」去重。
    _search(request.text, autoRead: false, force: true);
    // 转交来的高级制卡只认这一次查词的结果（_search 已同步铸出它的查词代，铸代时
    // 撤销的是旧转交，这里才挂上本次的）。
    _advancedMiningGate.arm(
      request.advancedMining,
      generation: _searchGeneration,
    );
  }

  /// 铸新查词代。一次新查词 / 清空都意味着之前等着的转交不再属于眼下的结果，
  /// 当场撤销（HBK-AUDIT-003），不留到下一次渲染或在途回包才发现。
  int _mintSearchGeneration() {
    _advancedMiningGate.revoke();
    return ++_searchGeneration;
  }

  /// 结果区 WebView 每画完一次（`popupRendered`）都会来；有转交来的高级制卡在等时，
  /// 由闸门确认画好的是那次请求的结果，再去定位词条、打开对话框。
  void _onResultRendered() {
    unawaited(_advancedMiningGate.onRendered());
    unawaited(_refreshBrowseBridge());
  }

  /// 结果区此刻画好的是当前结果时回它与承载它的 WebView；还在查 / 没画完回 null。
  AdvancedMiningRenderTarget<
    DictionarySearchResult,
    DictionaryPopupWebViewState
  >?
  _advancedMiningRenderTarget() {
    if (!mounted || _isSearching) return null;
    final DictionarySearchResult? result = _result;
    final DictionaryPopupWebViewState? webView = _resultWebViewKey.currentState;
    if (result == null ||
        webView == null ||
        !webView.hasRenderedResult(result)) {
      return null;
    }
    return (result: result, view: webView);
  }

  Future<int> _locateHandedOffEntry(
    AdvancedMiningRenderTarget<
      DictionarySearchResult,
      DictionaryPopupWebViewState
    >
    target,
    AdvancedMiningHandoff handoff,
  ) => target.view.entryDomIndexFor(
    expression: handoff.expression,
    reading: handoff.reading,
    matched: handoff.matched,
  );

  Future<void> _openHandedOffAdvancedMining(
    int index,
    AdvancedMiningHandoff handoff,
  ) async {
    if (!mounted) return;
    await advancedMiningOpenerFor(
      _resultWebViewKey,
      lookupContext: () => _resultLookupContext,
      sentenceSection: _capturedSentenceSection,
    )?.call(
      index,
      handoff.matched,
      handoff.expression,
      handoff.wordAudio,
      handoff.slot,
    );
  }

  /// 主窗结果里没有这个词条（两边词典配置不同步、读音对不上之类）。结果已经摆在
  /// 眼前，用户可以自己点；不猜下标，猜错就是制错卡。
  void _onHandedOffEntryNotFound(AdvancedMiningHandoff handoff) {
    ErrorLogService.instance.log(
      'HomeDictionaryPage.advancedMiningHandoff',
      'entry not found in the main-window result: $handoff',
      StackTrace.current,
    );
  }

  void _onFocusChanged() {
    if (!_searchFocusNode.hasFocus) {
      _commitHistory();
    }
  }

  /// 当前这次查词已定下（见 [_resultLookupEvents]）：当场开始计，不等重建。
  void _confirmResultLookup() {
    if (_resultLookupConfirmed == _resultLookupSeq) return;
    _resultLookupConfirmed = _resultLookupSeq;
    _syncResultLookupEvents();
  }

  /// 失焦提交：写查词历史，并把这次结果定为一次查词。
  void _commitHistory() {
    if (!_writeHistory()) return;
    _confirmResultLookup();
  }

  /// 把当前结果写进查词历史（已写过 / 没有可写的结果时返回 false）。只写历史，不碰查词事件：销毁时也调它，
  /// 那时查词事件已经全部结束（[dispose]）。
  bool _writeHistory() {
    if (_historyWritten) return false;
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty || _result == null || _result!.entries.isEmpty) {
      return false;
    }
    _historyWritten = true;
    appModel.mediaHistoryRepo.addToSearchHistory(
      historyKey: mediaType.uniqueKey,
      searchTerm: trimmed,
    );
    appModel.addToDictionaryHistory(result: _result!);
    return true;
  }

  void _onDictionaryEntriesChanged() {
    if (!mounted) return;
    final model = appModelNoUpdate;
    if (!model.isMediaOpen &&
        DictionaryMediaType.instance ==
            model.mediaTypes.values
                .toList()[model.prefsRepo.currentHomeTabIndex]) {
      setState(() {});
    }
  }

  // ── 「返回上一级」最小化主窗（用户请求，Flow Launcher 式用法）────────────
  //
  // app 外热键把主窗置顶到本页 → 查完按「返回上一级」（默认 Esc）→ 主窗最小化、OS 把
  // 前台交还给之前的程序，全程不碰鼠标。偏好默认关；开了之后它**优先于**本页
  // PopScope 的「关弹窗 → 清查询」阶梯——用户要的是一键收窗，走完阶梯要按三下，
  // 而查询与结果原样留着，下次热键回来搜索框全选、直接打字就替换。
  //
  // 执行体只有这一份，两条输入通道汇进来：
  //   · Flutter 持焦（搜索框 / 历史列表）：本页 [_handleLookupPageKey]，挂在整页
  //     子树上，比 HomePage / app 根的 globalBack 更近，先到先认领；
  //   · 弹窗持焦（用户点过结果卡片，焦点在根 Overlay 的 WebView 子树里，按键**永远
  //     到不了**本页与 HomePage 的 Focus，BUG-1347）：既有的弹窗输入桥
  //     [dictionaryPopupInputSurface] → [onDictionaryPopupInputToken]。
  // 两边都解析注册表里的 [ShortcutAction.globalBack]，不硬编码 Esc——改键跟着走。
  // 落地在本页而不是 HomePage：tab 承载与独立路由承载（查词模块关掉时）都是同一个
  // HomeDictionaryPage，放这里两种承载天然一致。

  /// 偏好开着且当前平台真有「最小化」这回事。
  bool get _escapeMinimizesWindow =>
      DesktopLookupService.isDesktop &&
      appModel.prefsRepo.lookupPageEscapeMinimizesWindow;

  /// 最小化主窗；返回是否真的发出（非桌面 / 插件缺席返回 false，按键不认领）。
  Future<bool> _minimizeWindowFromLookupPage() =>
      DesktopLookupService.instance.minimizeMainWindow();

  KeyEventResult _handleLookupPageKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_escapeMinimizesWindow) return KeyEventResult.ignored;
    // TODO-847 同款：IME 组字时 logicalKey 被改写成 process，传 physicalKey 让注册
    // 表走物理键回退；搜索框正在组字（focusedEditableText != null）时传 null 关闭回
    // 退——那一下 Esc 是在取消组字，不是要收窗。
    if (!appModel.shortcutRegistry.triggers(
      ShortcutAction.globalBack,
      KeyboardShortcutInput(
        event.logicalKey,
        modifiers: activeModifierKeys(),
        physicalKey: focusedEditableText() == null ? event.physicalKey : null,
      ),
    )) {
      return KeyEventResult.ignored;
    }
    unawaited(_minimizeWindowFromLookupPage());
    return KeyEventResult.handled;
  }

  /// 弹窗持焦时把「返回上一级」交回本页（偏好关着时不装桥：空表 = 弹窗那边什么都
  /// 不拦，Esc 照旧沿根 Overlay 冒到 app 根，行为与改动前逐字相同）。
  @override
  ShortcutSurface? get dictionaryPopupInputSurface =>
      _escapeMinimizesWindow ? ShortcutSurface.home : null;

  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions =>
      _escapeMinimizesWindow
      ? const <ShortcutAction>{ShortcutAction.globalBack}
      : const <ShortcutAction>{};

  @override
  bool onDictionaryPopupInputToken(String token) {
    // 首页分派计划含 universal 层（「返回上一级」就在那里）。
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.home,
    );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    if (hit.action != ShortcutAction.globalBack) return false;
    if (!_escapeMinimizesWindow) return false;
    unawaited(_minimizeWindowFromLookupPage());
    return true;
  }

  void _onDictionaryFileHealth() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _resultLookupEvents.endAll();
    _advancedMiningGate.dispose();
    _sourceScrollController.dispose();
    _searchFocusNode.removeListener(_onFocusChanged);
    _imeBinding.detach();
    // 销毁只写历史、不再「定下」查词：页面已经没了，这一刻定下的查词停留为零（查词事件上面已全部结束）。
    _writeHistory();
    _debounceTimer?.cancel();
    _searchFocusNode.dispose();
    _controller.dispose();
    // 共用宿主：注销即可（渲染方是本页时宿主把栈交给 texthooker 并收回热槽）。私有
    // 宿主随本页销毁：先摘根 Overlay 浮层 entry 再释放 controller（TODO-617：entry 移除后
    // 不会再被根 Overlay 重建，杜绝销毁期用失效 State 重建浮层；TODO-058：controller 的
    // 挂起层兜底 Timer 随之取消）。两步都登记在 initState（detach 先撤、私有宿主
    // 后释放），在这里跑完整份撤销清单。
    _browseSessionOrNull
      ?..removeListener(_onBrowseChanged)
      ..dispose();
    releaseResources();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownerRoute = ModalRoute.of(context);
    // 根 Overlay 的浮层不跟宿主路由一起隐藏：普通不透明路由完成转场后，以及
    // 保活 tab 隐藏时，宿主的 TickerMode 会关闭。把这一可见性信号上报宿主，本页是
    // 渲染方而不可见时浮层让位（inert），保留查词会话供返回时恢复；非不透明菜单不
    // 关闭宿主的 TickerMode。宿主帧后刷新浮层（根 Overlay 是祖先，不能当帧反向标脏）。
    _popupHost.setOwnerVisible(
      this,
      TickerMode.of(context) && sharedLookupPopupOwnerActive,
    );
    // 结果区离屏 / 回屏是查词事件的状态迁移：当场同步（离屏结束这次查词，回屏不算新的一次）。
    final bool onScreen = TickerMode.valuesOf(context).enabled;
    if (onScreen != _resultOnScreen) {
      _resultOnScreen = onScreen;
      _syncResultLookupEvents();
    }
    // 保活 tab 由藏转显：补做「切入查词页」时要做的事——消费切过来之前排入的
    // 待查词（TODO-376）与聚焦请求。本页不保活时这两件事靠每次切入重新挂载、在
    // initState 的后帧回调里做；现在是同一条路换了个触发点。排后帧：外层分区此刻
    // 才开始按新的可见性重建，同步聚焦会被它的 ExcludeFocus 吞掉。
    final bool visible = SectionVisibility.of(context);
    if (visible != _sectionVisible) {
      _sectionVisible = visible;
      if (visible) {
        schedulePostFrame((_) {
          if (!mounted || !_sectionVisible) return;
          _onDesktopLookupPending();
          _consumeFocusRequest();
        });
      }
    }
  }

  /// TODO-617 / BUG-121：失活当帧根 Overlay 仍可能重建 entry，失活态由
  /// [SharedLookupPopupOwnerState] 统一置位（浮层空渲染、inert）。
  @override
  SharedLookupPopupHost get sharedLookupPopupHost => _popupHost;

  bool get _hasActiveQuery => _controller.text.isNotEmpty;

  /// 清空查询并把用户送回搜索框（键盘随之弹起，BUG-2687）——除非用户在查词设置里
  /// 关掉了「自动弹出键盘」（反馈 cczhbM7ZOI）：那时只清空，焦点与键盘原样不动。
  /// 导航点进查词（[DictionaryFocusIntent.clearQuery]）、结果顶部下拉、返回键清空都
  /// 经过这里，所以一个判据管住全部「替用户弹键盘」的路径；显式热键「聚焦搜索框」
  /// （keepQuery / selectQuery）不经过这里，照常聚焦。
  void _clearSearch() {
    _resetQuery();
    if (appModel.prefsRepo.lookupPageAutoShowKeyboard) _focusSearchField();
  }

  /// 清掉查询串、结果与扫描状态（不碰焦点）。[_clearSearch] 清完把用户送回
  /// 搜索框；Apple 搜索栏的「取消」（[_cancelSearch]）清完交出焦点。
  void _resetQuery() {
    _mintSearchGeneration();
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _controller.clear();
    // TODO-931：保留常驻热槽（pruneToWarmSlot），别 clear 掉热 WebView。
    _popupHost.pruneToWarmSlotFor(this);
    _result = null;
    _isSearching = false;
    _lastQuery = '';
    _allLoaded = false;
    _sourceLookupText = '';
    _sourceHighlight = null;
    _sourceStripRedundant = true;
    _historyWritten = false;
    setState(() {});
  }

  void _clearSearchFromResultPull() {
    // 反馈 3D-JH966Kr：往上翻结果顶到头会被甩回搜索历史——查词设置里可关。
    if (!appModel.prefsRepo.lookupPagePullToClear) return;
    // TODO-931：常驻热槽使 entries 永不空，可见性判据改用 hasVisiblePopup（隐藏热槽不算）。
    if (_hasVisiblePopup || (_ownsPopup && _popup.isSearchingUi)) return;
    _clearSearch();
  }

  /// Apple 搜索栏的「取消」：清空查询、收起键盘并交出焦点，大标题随之展开回来
  /// （iOS 搜索控制器的取消语义）。
  void _cancelSearch() {
    if (_hasActiveQuery) _resetQuery();
    _searchFocusNode.unfocus();
    if (_searchRegionFocused) setState(() => _searchRegionFocused = false);
  }

  /// 词典页下拉 = **手动同步**（云备份 + 互联两条通道）。
  ///
  /// 与书架 / 视频页不同，词典页没有「远端词典列表」这种视图——词典资源是被**同步进
  /// 来的**（同步流程的 dictionaries 阶段，互联通道走 listRemoteDictionaries）。所以这里
  /// 下拉只有同步一件事，跑完 setState 重读 `appModel.dictRepo.dictionaries` /
  /// `dictionaryHistory`（本页不走 Riverpod，数据直读 AppModel），让同步落地的新词典
  /// 和新查词历史立刻显示。
  ///
  /// 只挂在历史列表 / 空态上，**不挂查询结果屏**：那一屏的下拉早已被「清空查询」占用
  /// （[_clearSearchFromResultPull]，手势的真实来源是结果 WebView 内的 JS），再叠一层
  /// 刷新就是两个手势抢同一个下拉。
  Future<void> _pullToRefreshDictionary() async {
    // 同步模块门在 [runPullToRefreshSync] 里：模块关掉时只剩重读本地列表。
    await runPullToRefreshSync(context: context, appModel: appModel);
    if (!mounted) return;
    setState(() {});
  }

  // ── build ──────────────────────────────────────────────────────────

  /// 宽屏主从（左栏搜索 + 历史、右栏结果）的判据：与 [DesktopContentLayout] 同一
  /// 断点（expanded，≥ 840），按**真实**宽度判档（BUG-401：界面缩放下逻辑宽被放大）。
  bool _isWideLayout(double logicalWidth) =>
      windowSizeClassReal(logicalWidth, FushiAppUiScale.of(context)) ==
      WindowSizeClass.expanded;

  /// MD3 窄屏的 tab 承载不画页头：底栏已标明「查词」，页头只剩一行重复的大标题 +
  /// 一枚清空历史，白占搜索栏上方一整行（用户 2026-10-18 实报「只有查词有这个多余
  /// 的标题」——库页页头放的是库导航，不多余）。清空历史并进搜索栏一行，与
  /// Cupertino 同位。独立路由仍要页头：返回键是它唯一的出口。
  bool _hidesCompactPageHeader(BuildContext context) =>
      !widget.showBackButton &&
      windowSizeClassReal(
            MediaQuery.sizeOf(context).width,
            FushiAppUiScale.of(context),
          ) ==
          WindowSizeClass.compact;

  /// 重设计外壳（墨水屏除外）：页头换成页头大字（[FushiStaticMasthead]）。窄屏
  /// 的 tab 承载照旧不画页头（[_hidesCompactPageHeader]，用户 2026-11-12 复核
  /// 「去掉大标题」），清空历史仍在搜索栏那一行。
  bool _mastheadHeader(BuildContext context) => shellRedesignActive(context);

  /// 窄屏根页（不是独立路由）正处在搜索态：搜索区持焦或已有查询。只在窄屏——
  /// 桌面 / 平板的大标题不挤占结果区；独立路由的返回键在页头里，是 iOS 上唯一的
  /// 出口（见 [build] 注释）。页头在搜索态收不收由 [_LookupPageSkin.searchHeader] 定。
  bool _compactRootSearching(BuildContext context) =>
      !widget.showBackButton &&
      MediaQuery.sizeOf(context).width < 600 &&
      (_searchRegionFocused || _hasActiveQuery);

  @override
  Widget build(BuildContext context) {
    _syncResultLookupEvents();
    // BUG-3685：探针挂在本页路由里，路由被压住 / 回到栈顶时刷新根 Overlay 浮层。
    return LookupOwnerRouteProbe(
      onChanged: _onLookupOwnerRouteChanged,
      child: _buildPage(context),
    );
  }

  /// BUG-3685（反馈 5yWS2o6U6q）：查词浮层挂在根 Overlay、跟随本页路由。别的整页
  /// 推上来（设置 / 反馈……）时本页不再是栈顶，[DictionaryPageMixin] 把浮层停靠屏外、
  /// 撤掉整屏 barrier——否则 `Overlay.rearrange` 把浮层排回最顶，压住新页面、吃掉点击。
  /// 本页所在路由，在 [didChangeDependencies]（element 仍 active）里取：[lookupOwnerRoute]
  /// 由根 Overlay 浮层在它自己的 build 里读，那时本页可能已 deactivate（换宿主 / 卸载
  /// 的同一帧），不能再从本页 context 往上找。
  ModalRoute<Object?>? _ownerRoute;

  @override
  ModalRoute<Object?>? get lookupOwnerRoute => mounted ? _ownerRoute : null;

  /// [LookupOwnerRouteProbe] 回报本页路由栈顶状态变了：帧后刷新根 Overlay 浮层 entry
  /// （它只在自己 build 时读 [lookupOwnerRoute]；探针回调在 build 阶段，不能同步刷新）。
  void _onLookupOwnerRouteChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPopupOverlay();
    });
  }

  /// 宽 / 窄判据只有这一处：页面最外层按本页实际拿到的宽度算一次（侧栏占宽时页面
  /// 比窗口窄，按窗口宽判会让页头开关与正文布局各说各的），作为参数传给页头、搜索区、
  /// 正文与返回键。
  Widget _buildPage(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final bool wide = _isWideLayout(box.maxWidth);
        return _WideLayoutWatcher(
          wide: wide,
          onChanged: _onLayoutWideChanged,
          child: _buildPageFor(context, wide: wide),
        );
      },
    );
  }

  /// [_WideLayoutWatcher] 在宽 / 窄变化时调（首次挂载也调，[initial] 为 true）。翻阅中
  /// 换布局（旋转 / 拖窗口）：换成另一种布局的翻阅形态接着看——帧后做，不在 build 里通知。
  void _onLayoutWideChanged(bool wide, {required bool initial}) {
    _layoutWide = wide;
    _syncResultLookupEvents();
    if (initial || !kDictBrowseFeatureEnabled) return;
    final DictBrowseSession? session = _browseSessionOrNull;
    if (session == null) return;
    if (!wide) {
      schedulePostFrame((_) => session.adoptCompactLayout());
      return;
    }
    if (session.compactDepth == DictBrowseCompactDepth.none) return;
    schedulePostFrame((_) => session.adoptWideLayout());
  }

  Widget _buildPageFor(BuildContext context, {required bool wide}) {
    // 所在保活 tab 藏着时不参与系统返回：看不见的页面不能吃掉用户的返回键，也
    // 不能在背后清自己的查询（HBK-AUDIT-017，与 [SectionPopScope] 同一判据）。
    final bool sectionVisible = SectionVisibility.of(context);
    // 窄屏翻阅流的推入层；宽屏恒为 none（宽屏没有推入层）。
    final DictBrowseCompactDepth compactDepth = wide
        ? DictBrowseCompactDepth.none
        : (_browseSessionOrNull?.compactDepth ?? DictBrowseCompactDepth.none);
    return PopScope(
      // TODO-931：常驻热槽永远占着 entries[0]，返回判据改用 hasVisiblePopup（隐藏热槽不拦返回）。
      canPop:
          !sectionVisible ||
          (!_hasActiveQuery &&
              !_hasVisiblePopup &&
              compactDepth == DictBrowseCompactDepth.none),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !sectionVisible) return;
        // 窄屏翻阅流：弹窗之外，返回先退一层推入页（词条 → 候选 → 查词）。宽屏没有推入
        // 层（转宽屏时已清零，见 [DictBrowseSession.adoptWideLayout]）。
        if (!_hasVisiblePopup &&
            !wide &&
            (_browseSessionOrNull?.popCompact() ?? false)) {
          return;
        }
        // BUG-4930（反馈 r3wf1i68Qn）：软键盘弹着、搜索框持焦时，返回的语义是
        // 「收起键盘」（Android 惯例），只收键盘、保留查询与结果。输入第一个字后
        // canPop 翻成 false，Flutter 才向系统登记 OnBackInvokedCallback——比键盘
        // 弹起时 IME 登记的回调晚、同优先级后登记者先收，于是导航栏的收键盘 ﹀
        // 被分发给本页，此前直接落进下面的 _clearSearch 把输入清掉。
        if (_softKeyboardVisible && _searchFocusNode.hasFocus) {
          _hideSoftKeyboard();
          return;
        }
        if (_hasVisiblePopup) {
          _popNestedPopupAt(_popup.lastVisibleIndex);
        } else if (_hasActiveQuery) {
          _clearSearch();
        }
      },
      // 「返回上一级」最小化主窗（见 [_handleLookupPageKey]）：挂在整页子树上、
      // 只拦不抢焦点（canRequestFocus: false + skipTraversal），偏好关着时恒 ignored。
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleLookupPageKey,
        child: FushiFileDropTarget(
          debugLabel: 'home-dictionary',
          onDrop: _handleDictionaryHomeDrop,
          // BUG-1658：页头必须在 DesktopContentLayout 外——dictionary 档的 16/24px
          // 侧向留白只属于查词正文（文字流贴边可读性差），叠到页头上会让本页大标题
          // 相对书架/视频/游戏等库页整体右移（用户实报「每个页面的页头宽度不一样」）。
          child: Column(
            children: [
              // Cupertino 档由外层导航栏顶替页头，但独立路由（查词模块被关掉时
              // 走的 `_StandaloneDictionaryRoute`）是个裸 Scaffold，页头里的返回键
              // 是它唯一的可见出口——iOS 没有系统返回键，`canPop` 又在有查询词时
              // 关掉侧滑，藏掉页头就等于把用户锁在查词页里。
              // MD3 窄屏同理不画页头（见 [_hidesCompactPageHeader]）。
              if (!_hidesCompactPageHeader(context) || widget.showBackButton)
                _LookupPageSkin.of(context).searchHeader(
                  searching: _compactRootSearching(context),
                  build: (bool collapsed) => _buildCollapsibleHeader(
                    collapsed: collapsed,
                    child: _buildPageHeader(wide: wide),
                  ),
                ),
              Expanded(
                child: DesktopContentLayout(
                  kind: DesktopContentKind.dictionary,
                  child: _buildContentLayout(wide: wide),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 正文区：宽屏主从、窄屏单栏（搜索区 + 同步进度 + 历史 / 结果）。
  /// [wide] 是页面最外层算出的判据（见 [_buildPage]）；这里的 LayoutBuilder 只量正文
  /// 宽度给宽屏主从分栏用，不再判宽 / 窄。
  Widget _buildContentLayout({required bool wide}) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        if (!kDictBrowseFeatureEnabled) {
          if (wide) {
            return KeyedSubtree(
              key: const ValueKey<String>('dict_lookup_wide_view'),
              child: _buildWideLayout(box.maxWidth),
            );
          }
          return Column(
            children: <Widget>[
              _buildSearchRegion(wide: false),
              Expanded(child: _buildBody()),
            ],
          );
        }
        if (wide) {
          // 宽屏翻阅（spec §7.1，模式开关在页头）：查词与翻阅两层都挂着、只交叉淡化可见
          // 的那层。不用 AnimatedSwitcher——它让旧子树多活一个过渡周期，淡出途中切回
          // 查词会出现两份持有 _resultWebViewKey / _resultStackKey 的查词子树。翻阅层
          // 第一次进入后才挂。
          final bool browse =
              DictBrowseSession.lastWideMode == DictionaryPageMode.browse;
          return Stack(
            children: <Widget>[
              _DictionaryModeLayer(
                visible: !browse,
                child: KeyedSubtree(
                  key: const ValueKey<String>('dict_lookup_wide_view'),
                  child: _buildWideLayout(box.maxWidth),
                ),
              ),
              if (browse || (_browseSessionOrNull?.wideViewMounted ?? false))
                _DictionaryModeLayer(
                  visible: browse,
                  child: DictBrowseWideView(
                    key: const ValueKey<String>('dict_browse_wide_view'),
                    session: _browse,
                    host: this,
                  ),
                ),
            ],
          );
        }
        // 窄屏：查词页之上叠翻阅流（偏好「打开词典页时 = 翻阅」时根就是翻阅）。
        return DictBrowseCompactFlow(
          session: _browse,
          host: this,
          browseRoot:
              ref.watch(preferencesRepositoryProvider).dictBrowseOpenMode ==
              DictionaryPageMode.browse,
          root: Column(
            children: [
              _buildSearchRegion(wide: false),
              Expanded(child: _buildBody()),
            ],
          ),
        );
      },
    );
  }

  /// 大标题的折叠壳。结构恒定（ClipRect → AnimatedAlign → AnimatedOpacity →
  /// ExcludeFocus → 页头），只换系数：按状态增删这几层会让页头整棵重挂。折叠后
  /// 页头退出焦点遍历——高度为 0 的按钮不能还是 Tab / 手柄的落点。时长走
  /// [fushiMotionDuration]，墨水屏 / 减弱动态效果下瞬间到位。
  Widget _buildCollapsibleHeader({
    required bool collapsed,
    required Widget child,
  }) {
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    return ClipRect(
      child: AnimatedAlign(
        alignment: Alignment.bottomCenter,
        heightFactor: collapsed ? 0 : 1,
        duration: duration,
        curve: collapsed ? FushiMotion.exit : FushiMotion.enter,
        child: AnimatedOpacity(
          opacity: collapsed ? 0 : 1,
          duration: duration,
          curve: FushiMotion.standard,
          child: ExcludeFocus(excluding: collapsed, child: child),
        ),
      ),
    );
  }

  /// 宽屏主从：左栏 = 搜索区 + 查词历史，右栏 = 结果卡。两栏同时在场，查过的词
  /// 随手点回右栏，不必先清空搜索框退回历史屏（窄屏单栏仍是「历史 ⇄ 结果」切换）。
  Widget _buildWideLayout(double width) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          width: supportingPaneWidthForLayout(width),
          child: Column(
            children: <Widget>[
              _buildSearchRegion(wide: true),
              Expanded(
                child: FushiRefreshIndicator(
                  onRefresh: _pullToRefreshDictionary,
                  child: _buildHistoryOrPlaceholder(),
                ),
              ),
            ],
          ),
        ),
        // BUG-6051：tab 的主滚动控制器（home_page 给每个 tab 全平台继承）在宽屏只归
        // 左栏；右栏整体隔开，里面现有与日后新增的任何滚动视图都认领不到它（一个
        // controller 挂两个 position，桌面 Scrollbar 会每帧报错）。
        Expanded(
          child: PrimaryScrollController.none(
            child: _hasActiveQuery ? _buildQueryBody() : _buildIdleResultPane(),
          ),
        ),
      ],
    );
  }

  /// 宽屏右栏的空态：还没有查询时一张同形的结果卡，里面提示输入要查的词。
  Widget _buildIdleResultPane() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiStaggeredEntrance(
      key: const ValueKey<String>('home_dictionary_state_idle'),
      index: 0,
      child: FushiCard(
        margin: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          0,
          tokens.spacing.page,
          tokens.spacing.page,
        ),
        padding: EdgeInsets.zero,
        borderRadius: _resultCardRadius(),
        pressScale: false,
        child: switch (_LookupPageSkin.of(
          context,
        ).idlePlaceholderIcon(eink: isEinkTheme(context))) {
          final IconData icon => Center(
            child: FushiPlaceholderMessage(
              icon: icon,
              message: t.floating_ball_lookup_hint,
            ),
          ),
          null => _LookupIdleState(onLookupClipboard: _lookupClipboard),
        },
      ),
    );
  }

  /// 空态「粘贴剪贴板查词」：读剪贴板纯文本填进搜索框并查（与搜索框回车同路径）。
  Future<void> _lookupClipboard() async {
    final String text = (await Clipboard.getData('text/plain'))?.text ?? '';
    if (!mounted) return;
    final String trimmed = text.trim();
    if (trimmed.isEmpty) {
      FushiToast.show(msg: t.floating_ball_clipboard_empty);
      return;
    }
    _search(trimmed);
  }

  void _handleDictionaryHomeDrop(List<String> paths, Offset globalPosition) {
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    final List<String> importPaths = classifyDroppedFilesForDictionary(paths);
    debugPrint(
      '[fushi-drop] [home-dictionary] importPaths=${importPaths.length} '
      'paths=${paths.length} global=$globalPosition',
    );
    if (importPaths.isEmpty) {
      debugPrint('[fushi-drop] [home-dictionary] intent=unsupportedSurface');
      FushiToast.show(
        msg: t.drag_drop_unsupported_on_dictionary,
        severity: ToastSeverity.error,
      );
      return;
    }
    unawaited(appModel.showDictionaryMenu(initialImportPaths: importPaths));
  }

  Widget _buildPageHeader({required bool wide}) {
    if (_mastheadHeader(context)) return _buildMasthead(wide: wide);
    return FushiPageHeader(
      title: t.nav_lookup,
      leading: widget.showBackButton
          ? FushiRouteBackButton(
              key: const ValueKey<String>('home-dictionary-route-back'),
              onPressed: () => Navigator.of(context).maybePop(),
            )
          : null,
      actions: <Widget>[
        if (kDictBrowseFeatureEnabled && wide) _buildModeSwitch(),
        // Apple：词典管理（导入 / 排序 / 启用）放在大标题的页头动作里——iOS 搜索栏
        // 右侧只留「取消」。MD3 把它放在搜索栏尾部的 tonal 圆钮（见搜索区）。
        ..._LookupPageSkin.of(
          context,
        ).headerManageActions(onTap: appModel.showDictionaryMenu),
        // 收藏夹入口已收敛到首页 dashboard（用户定案 2026-10-14）。
        FushiIconButton(
          tooltip: t.clear_dictionary_title,
          icon: FushiIcons.deleteSweep,
          onTap: _showDeleteDictionaryHistoryPrompt,
        ),
      ],
    );
  }

  /// 重设计外壳的页头大字（设计稿查词页 `.cap-B`）：页名「查词」+ 模块徽标，右侧
  /// 动作组 = 原页头动作（Apple 的词典管理 + 清空历史）。查词页没有一级切换 /
  /// 二级页签（稿里的「查词 / 历史 / 词典」是示意，代码里历史与结果同屏主从、
  /// 词典管理是弹层），主按钮位也不另造（稿里的「OCR 查词」本页没有）。独立
  /// 路由的返回键作前导。
  Widget _buildMasthead({required bool wide}) {
    return FushiStaticMasthead(
      key: const ValueKey<String>('home-dictionary-masthead'),
      title: t.nav_lookup,
      leading: widget.showBackButton
          ? FushiRouteBackButton(
              key: const ValueKey<String>('home-dictionary-route-back'),
              onPressed: () => Navigator.of(context).maybePop(),
            )
          : null,
      actions: <Widget>[
        if (kDictBrowseFeatureEnabled && wide) _buildModeSwitch(),
        ..._LookupPageSkin.of(
          context,
        ).headerManageActions(onTap: appModel.showDictionaryMenu),
        FushiIconButton(
          tooltip: t.clear_dictionary_title,
          icon: FushiIcons.deleteSweep,
          onTap: _showDeleteDictionaryHistoryPrompt,
        ),
      ],
    );
  }

  /// 搜索区 = 搜索栏 + 其下的「最近搜索」面板（SearchView 式：搜索区持焦且框为空
  /// 时展开）。整块是一个 [TextFieldTapRegion]：触屏点建议 / 「取消」不算点在输入
  /// 框外，输入框不会先失焦把面板收掉、吞掉这一下点击。
  /// [wide]：页面判据（见 [_buildPage]）；窄屏才有「翻阅 ↗」。
  Widget _buildSearchRegion({required bool wide}) {
    return KeyedSubtree(
      key: _searchRegionKey,
      child: TextFieldTapRegion(
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (bool focused) {
            if (!mounted || focused == _searchRegionFocused) return;
            setState(() => _searchRegionFocused = focused);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildSearchHeader(wide: wide),
              _buildRecentSearchesPanel(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchHeader({required bool wide}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _LookupPageSkin skin = _LookupPageSkin.of(context);
    final double horizontalPadding = tokens.spacing.page;
    final bool searching = _searchRegionFocused || _hasActiveQuery;
    // 窄屏有查询时这一行要让给输入框：词典管理、清空历史与输入辅助钮先收起（清空
    // 输入即回来），「翻阅」与「收起键盘」共用一个位置（打字时只有后者有用）。否则
    // 输入框只剩三四个字宽，看不到自己输入了什么。
    final bool compactSearching = !wide && _hasActiveQuery;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        0,
        horizontalPadding,
        tokens.spacing.gap,
      ),
      // Let the MD3 SearchBar own its height instead of forcing kToolbarHeight.
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: skin.searchFieldFrame(
              eink: isEinkTheme(context),
              focused: _searchRegionFocused,
              child: FushiSearchField(
                fieldKey: const ValueKey<String>(
                  'home_dictionary_search_field',
                ),
                clearButtonKey: const ValueKey<String>(
                  'home_dictionary_search_clear_button',
                ),
                controller: _controller,
                focusNode: _searchFocusNode,
                hintText: t.search_ellipsis,
                onChanged: _onQueryChanged,
                onClear: _clearSearch,
                onSubmitted: _search,
                // 页面顶部的独立搜索栏：MD3 是 56 高的 M3 SearchBar；Apple iOS
                // 档是 44 高的大标题下搜索栏（kFushiAppleSearchBarHeight）。
                size: FushiSearchFieldSize.large,
                hideAssistWhenFilled: !wide,
                // MD3：SearchBar 尾部一枚 tonal 圆钮直达词典管理（导入 / 排序 /
                // 启用），收进搜索栏的 trailing 槽（48 触控区，按钮本体 40）。
                // 墨水屏不铺 tonal 底。Apple 下没有这枚钮（与原来一致）。
                trailing: <Widget>[
                  if (_showsHideKeyboardButton) _buildHideKeyboardButton(),
                  if (!compactSearching)
                    ...skin.searchBarManageButton(
                      () => FushiIconButton(
                        key: const ValueKey<String>(
                          'home_dictionary_manage_button',
                        ),
                        tooltip: t.dictionaries,
                        icon: FushiIcons.dictionary,
                        backgroundColor: isEinkTheme(context)
                            ? null
                            : Theme.of(context).colorScheme.secondaryContainer,
                        enabledColor: isEinkTheme(context)
                            ? null
                            : Theme.of(
                                context,
                              ).colorScheme.onSecondaryContainer,
                        constraints: const BoxConstraints.tightFor(
                          width: 40,
                          height: 40,
                        ),
                        onTap: appModel.showDictionaryMenu,
                      ),
                    ),
                ],
              ),
            ),
          ),
          // 结构恒定：AnimatedSize 一直在，只换里面是「取消」还是零尺寸。
          FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            alignment: AlignmentDirectional.centerStart,
            child: skin.searchCancel(
              searching: searching,
              build: () => Padding(
                padding: EdgeInsetsDirectional.only(start: tokens.spacing.gap),
                child: FushiTextButton(
                  key: const ValueKey<String>('home_dictionary_search_cancel'),
                  onPressed: _cancelSearch,
                  child: Text(t.dialog_cancel),
                ),
              ),
            ),
          ),
          // 窄屏：查词页的「翻阅」带当前词推入翻阅候选页（spec §7.1）。
          if (kDictBrowseFeatureEnabled &&
              !wide &&
              !(compactSearching && _showsHideKeyboardButton))
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: tokens.spacing.gap / 2,
              ),
              child: FushiIconButton(
                key: const ValueKey<String>('home_dictionary_browse_button'),
                tooltip: t.dict_browse_mode_browse,
                icon: FushiIcons.books,
                onTap: () => _browse.openCompactList(query: _controller.text),
              ),
            ),
          if (!compactSearching && _hidesCompactPageHeader(context))
            FushiIconButton(
              key: const ValueKey<String>('home_dictionary_search_row_clear'),
              tooltip: t.clear_dictionary_title,
              icon: FushiIcons.deleteSweep,
              onTap: _showDeleteDictionaryHistoryPrompt,
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_hasActiveQuery) {
      // 查询结果屏不包 RefreshIndicator：那儿的下拉是「清空查询」
      // （[_clearSearchFromResultPull]），两个手势不能抢同一个下拉。
      return _buildQueryBody();
    }
    return FushiRefreshIndicator(
      onRefresh: _pullToRefreshDictionary,
      child: _buildHistoryOrPlaceholder(),
    );
  }

  Widget _buildHistoryOrPlaceholder() {
    if (appModel.dictRepo.dictionaryHistory.isNotEmpty) {
      return _buildDictionaryHistory();
    }
    // 冷启动头几百毫秒历史还在后台装载：这时画「还没查过词」会先闪空态再跳成列表。
    // 留白到装载落定（AppModel 会通知重画）；没装词典的引导不依赖历史，照常画。
    if (appModel.dictRepo.dictionaryHistoryLoading &&
        appModel.dictRepo.dictionaries.isNotEmpty) {
      return const SizedBox.expand();
    }
    return _buildPlaceholder();
  }

  /// 查询屏三态（结果 / 查询中 / 无结果）。每态一个 key：状态切换时新内容淡入
  /// 上移（[FushiStaggeredEntrance] 的单项用法——没有进场窗口祖先，挂载即播一次，
  /// 墨水屏 / 减弱动态效果下瞬间出现），同一态内换了一份结果不重播。
  ///
  /// 不用 AnimatedSwitcher 交叉淡化：它让旧子树多活一个过渡周期，而结果屏持有结果
  /// WebView 与 Stack 的 GlobalKey——旧结果屏还没退场就又切回结果屏（清空后立刻点
  /// 回一条历史）会出现两份同 key 子树。
  ///
  /// 「无结果」只在查询真的结束且为空时出现（[resolveQueryBodyState]）：查询在途、或
  /// 输入已变而新查询还在去抖窗口里（手里的空结果属于上一个输入）都算加载中——旧实现
  /// 在去抖窗口与「结果因输入已变被丢弃」两处会先闪一下「未找到」再跳成结果。加载指示
  /// 器走 [FushiDeferredLoading]：150ms 后才露出、露出后至少停 300ms 再淡出。
  Widget _buildQueryBody() {
    final QueryBodyState state = resolveQueryBodyState(
      hasResults: _result != null && _result!.entries.isNotEmpty,
      searching: _isSearching,
      queryPending: _debounceTimer?.isActive ?? false,
    );
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        _buildQueryStateBody(state),
        FushiDeferredLoading(
          active: state == QueryBodyState.loading,
          background: fushiOpaquePageColor(context),
        ),
      ],
    );
  }

  Widget _buildQueryStateBody(QueryBodyState state) {
    if (state == QueryBodyState.results) {
      return FushiStaggeredEntrance(
        key: const ValueKey<String>('home_dictionary_state_results'),
        index: 0,
        child: _buildSearchResultBody(),
      );
    }
    if (state == QueryBodyState.loading) {
      return const SizedBox.shrink(
        key: ValueKey<String>('home_dictionary_state_searching'),
      );
    }
    return FushiStaggeredEntrance(
      key: const ValueKey<String>('home_dictionary_state_empty'),
      index: 0,
      child: Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.searchOff,
          message: _result?.remoteUnreachable == true
              ? t.sync_err_peer_unreachable
              : t.no_search_results,
          // BUG-5489：查不到是因为词典文件不在 / 读不到时如实说。
          detailMaxLines: 5,
          detail: dictionaryLookupFileNotice(
            DictionaryFileHealthMonitor.instance.value,
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool noDictionaries = appModel.dictRepo.dictionaries.isEmpty;
    // 一本词典都没有：与库页导入面同一套引导首块 + 方式块（IM23，与词典管理页空态
    // 共用 [DictionaryImportEmptySurface]）。方式块推进词典管理页并让它跑对应的
    // 那条导入流程（实现只有管理页一份）；整页拖放已由本页外层落点接住。
    if (noDictionaries) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.gap,
          tokens.spacing.page,
          tokens.spacing.page,
        ),
        child: DictionaryImportEmptySurface(
          key: const ValueKey<String>('home_dictionary_import_surface'),
          onAction: (DictionaryImportAction action) =>
              appModel.showDictionaryMenu(initialAction: action),
        ),
      );
    }
    final Widget content = FushiPlaceholderMessage(
      icon: mediaType.outlinedIcon,
      message: t.info_empty_home_tab,
    );
    // 空态也要能下拉同步——RefreshIndicator 需要一个真实 Scrollable 后代，裸 Center
    // 没有滚动就吃不到下拉手势。撑到 minHeight = 视口高度既保住原来的垂直居中，又让
    // AlwaysScrollableScrollPhysics 在内容不满一屏时仍然响应下拉。
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              // 空态挂载即淡入（无进场窗口祖先 → 单项进场只播一次）。
              child: Center(
                child: FushiStaggeredEntrance(index: 0, child: content),
              ),
            ),
          ),
    );
  }

  // ── recent searches (SearchView suggestions) ───────────────────────

  /// 最近搜索（新的在前），给搜索区的建议面板用。
  List<String> _recentSearches() {
    return appModel.mediaHistoryRepo
        .getSearchHistory(historyKey: mediaType.uniqueKey)
        .reversed
        .where((String term) => term.trim().isNotEmpty)
        .take(_kRecentSearchLimit)
        .toList(growable: false);
  }

  void _searchRecent(String term) {
    // 建议面板随即收起（框里有字了），先把焦点交回输入框，手柄 / Tab 不落空。
    if (!_searchFocusNode.hasFocus && _searchFocusNode.canRequestFocus) {
      _searchFocusNode.requestFocus();
    }
    _search(term);
  }

  void _removeRecentSearch(String term) {
    // 仓库先同步删缓存再异步落库，这一帧重建时被滑走的那行已经不在列表里。
    unawaited(
      appModel.mediaHistoryRepo.removeFromSearchHistory(
        historyKey: mediaType.uniqueKey,
        searchTerm: term,
      ),
    );
    setState(() {});
  }

  void _clearRecentSearches() {
    appModel.mediaHistoryRepo.clearSearchHistory(
      historyKey: mediaType.uniqueKey,
    );
    if (!_searchFocusNode.hasFocus && _searchFocusNode.canRequestFocus) {
      _searchFocusNode.requestFocus();
    }
    setState(() {});
  }

  /// SearchView 式建议面板：搜索区持焦且框为空时在搜索栏下展开最近搜索。监听
  /// 输入框本身（关了自动搜索时打字不经 setState），一敲字就收起。
  Widget _buildRecentSearchesPanel() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _controller,
      builder: (BuildContext context, TextEditingValue value, Widget? _) {
        final List<String> recents = _searchRegionFocused && value.text.isEmpty
            ? _recentSearches()
            : const <String>[];
        // 结构恒定：AnimatedSize 一直在，展开 / 收起只换里面的内容。每次展开
        // 新挂一个进场窗口，建议逐项错峰进场。
        return FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.enter,
          alignment: Alignment.topCenter,
          child: recents.isEmpty
              ? const SizedBox(width: double.infinity)
              : FushiEntranceScope(child: _buildRecentSearches(recents)),
        );
      },
    );
  }

  Widget _buildRecentSearches(List<String> recents) {
    final Widget title = _buildSectionTitle(
      t.lookup_recent_searches,
      trailing: FushiTextButton(
        key: const ValueKey<String>('home_dictionary_recent_clear'),
        onPressed: _clearRecentSearches,
        child: Text(t.clear),
      ),
    );
    // 设计系统在根上分派：MD3 建议 chip，Apple inset grouped 行。
    return FushiSkinSwitch(
      material: (_) => _buildRecentSearchChips(recents, title),
      apple: (_) => _buildRecentSearchRows(recents, title),
    );
  }

  /// MD3 最近搜索：建议 chip（全胶囊、tonal 面），点即查、× 删一条。
  Widget _buildRecentSearchChips(List<String> recents, Widget title) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spacing.gap),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          title,
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
            child: Wrap(
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                for (int i = 0; i < recents.length; i++)
                  FushiStaggeredEntrance(
                    key: ValueKey<String>(
                      'home_dictionary_recent_${recents[i]}',
                    ),
                    index: i,
                    child: FushiPressScale(
                      child: FushiTagChip(
                        label: recents[i].replaceAll('\n', ' '),
                        tone: FushiTagChipTone.surface,
                        onTap: () => _searchRecent(recents[i]),
                        onDeleted: () => _removeRecentSearch(recents[i]),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Apple 最近搜索：inset grouped——时钟图标 + 词，左滑删除一条，标题行「清除」
  /// 清空全部（键盘 / 手柄删除走它）。
  Widget _buildRecentSearchRows(List<String> recents, Widget title) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final List<String> rows = recents
        .take(_kRecentSearchAppleRows)
        .toList(growable: false);
    return Padding(
      padding: EdgeInsets.only(bottom: tokens.spacing.gap),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          title,
          for (int i = 0; i < rows.length; i++)
            FushiStaggeredEntrance(
              key: ValueKey<String>('home_dictionary_recent_${rows[i]}'),
              index: i,
              child: FushiGroupedListItem(
                index: i,
                count: rows.length,
                margin: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
                // 分隔线从文字起点开始（行首 18 号时钟 + 12 间距之后）。
                separatorIndent: metrics.rowHorizontal + 30,
                onTap: () => _searchRecent(rows[i]),
                child: FushiSwipeActionRow(
                  rowKey: ValueKey<String>(
                    'home_dictionary_recent_swipe_${rows[i]}',
                  ),
                  icon: CupertinoIcons.delete,
                  label: t.dialog_delete,
                  onAction: () => _removeRecentSearch(rows[i]),
                  background: const FushiSwipeActionBackground(
                    icon: CupertinoIcons.delete,
                    destructive: true,
                    borderRadius: BorderRadius.zero,
                  ),
                  child: FushiListItem(
                    minHeight: 44,
                    leading: FushiIcon(
                      CupertinoIcons.clock,
                      size: 18,
                      color: apple.secondaryLabel,
                    ),
                    title: Text(rows[i].replaceAll('\n', ' ')),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 分组外标题（「最近搜索」「查词历史」）：MD3 = sectionLabel，Apple = 13 号
  /// semibold secondaryLabel 并缩进到行文字起点。[trailing] 放标题行尾的动作。
  Widget _buildSectionTitle(String text, {Widget? trailing}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _LookupPageSkin skin = _LookupPageSkin.of(context);
    final double inset = skin.sectionTitleInset(context, tokens);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page + inset,
        tokens.spacing.gap / 2,
        tokens.spacing.page,
        tokens.spacing.gap / 2,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: skin.sectionTitleStyle(context, tokens),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  // ── dictionary history list ────────────────────────────────────────

  Widget _buildDictionaryHistory() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 空结果条目本来就画成 SizedBox.shrink，这里直接滤掉：分组要按可见行判首尾
    // （圆角 / 分隔线），不能被看不见的空行打断。
    final List<DictionarySearchResult> historyResults = appModel
        .dictRepo
        .dictionaryHistory
        .reversed
        .where((DictionarySearchResult r) => r.entries.isNotEmpty)
        .toList();
    if (historyResults.isEmpty) {
      return _buildPlaceholder();
    }
    // 设计系统在根上分派：Apple 一套（inset grouped + 色点 + Apple 菜单），M3E
    // 重设计外壳是色条行，旧外壳 / 墨水屏是分段分组行。三者的数据与动作都来自
    // [_historyRowData]。
    final bool collage = shellRedesignActive(context);
    final int count = historyResults.length;
    final EdgeInsets margin = EdgeInsets.symmetric(
      horizontal: tokens.spacing.page,
    );
    // 进场窗口：历史屏每次挂载（首开 / 清空查询退回 / 宽窄切换）首屏行错峰淡入，
    // 滚动带出来的行瞬间出现。
    return FushiEntranceScope(
      child: ListView.builder(
        padding: EdgeInsets.only(
          top: tokens.spacing.gap / 2,
          bottom: tokens.spacing.page,
        ),
        // 历史只有一两条、撑不满一屏时，默认 physics 不可滚 → 下拉同步吃不到手势。
        physics: const AlwaysScrollableScrollPhysics(),
        controller: DictionaryMediaType.instance.scrollController,
        // 第 0 项是分组标题「查词历史」，其后才是历史行。
        itemCount: count + 1,
        itemBuilder: fushiStaggeredItemBuilder((
          BuildContext context,
          int index,
        ) {
          if (index == 0) return _buildSectionTitle(t.lookup_history_title);
          final int row = index - 1;
          final DictionarySearchResult result = historyResults[row];
          final LookupHistoryRowData data = _historyRowData(result);
          return FushiSkinSwitch(
            apple: (_) => AppleLookupHistoryRow(
              key: ValueKey<String>(
                'home_dictionary_history_${row}_${data.term}',
              ),
              data: data,
              index: row,
              count: count,
              margin: margin,
            ),
            material: (_) => _buildMaterialHistoryRow(
              data,
              row: row,
              count: count,
              margin: margin,
              collage: collage,
            ),
          );
        }),
      ),
    );
  }

  /// M3E 查词历史行：重设计外壳（[collage]）是色条行，旧外壳 / 墨水屏是分段分组行。
  Widget _buildMaterialHistoryRow(
    LookupHistoryRowData data, {
    required int row,
    required int count,
    required EdgeInsets margin,
    required bool collage,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (collage) {
      // 重设计外壳的查词历史（设计稿 #lookup L1）：左侧按词取色的色条、完整
      // 词形（不截断）、写法 / 读音、行尾命中词典数，悬停 / 聚焦露出「⋯」。
      return Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          0,
          tokens.spacing.page,
          2,
        ),
        child: LookupHistoryCollageRow(
          key: ValueKey<String>('home_dictionary_history_${row}_${data.term}'),
          term: data.term,
          subtitle: data.subtitle('・'),
          dictionaryCount: data.dictionaryCount,
          selected: data.selected,
          onOpen: data.onOpen,
          onFavorite: data.onFavorite,
          onRemove: data.onRemove,
        ),
      );
    }
    // M3E 分段分组：titleMedium 词 + bodySmall 读音，行尾 tonal 计数胶囊；
    // 没有箭头（整行可点，状态层 / 选中 secondaryContainer + 形变由分段外壳
    // 负责）；悬停 / 聚焦时行尾露出「⋯」（收藏 / 移出历史）。
    return FushiGroupedListItem(
      index: row,
      count: count,
      margin: margin,
      selected: data.selected,
      onTap: data.onOpen,
      child: _LookupHistoryRow(
        term: data.term,
        subtitle: data.subtitle('  '),
        dictionaryCount: data.dictionaryCount,
        selected: data.selected,
        onFavorite: data.onFavorite,
        onRemove: data.onRemove,
      ),
    );
  }

  /// 一条查词历史的显示内容与动作——三套行（Apple / M3E 色条 / M3E 分段）共用的
  /// 唯一一份业务：写法 / 读音取舍、命中词典数、选中判据、回看 / 收藏 / 移出。
  LookupHistoryRowData _historyRowData(DictionarySearchResult result) {
    final String searchTerm = result.searchTerm.trim();
    final DictionaryEntry first = result.entries.first;
    final String word = first.word;
    final String reading = first.reading;
    final bool hasWordInfo = word.isNotEmpty && word != searchTerm;
    final bool hasReading =
        reading.isNotEmpty && reading != word && reading != searchTerm;
    return LookupHistoryRowData(
      term: searchTerm.replaceAll('\n', ' '),
      subtitleParts: <String>[if (hasWordInfo) word, if (hasReading) reading],
      dictionaryCount: result.entries
          .map((DictionaryEntry e) => e.dictionaryName)
          .toSet()
          .length,
      selected: _hasActiveQuery && _lastQuery == searchTerm,
      onOpen: () {
        _controller.text = searchTerm;
        _controller.selection = TextSelection.collapsed(
          offset: searchTerm.length,
        );
        _showCachedResult(result);
      },
      onFavorite: () => unawaited(
        onFavoriteEntry(<String, String>{
          'expression': word.isNotEmpty ? word : searchTerm,
          'reading': reading,
          'glossary': first.plainMeaning,
        }),
      ),
      onRemove: () =>
          appModel.removeFromDictionaryHistory(searchTerm: result.searchTerm),
    );
  }

  // ── search logic ───────────────────────────────────────────────────

  void _onQueryChanged(String query) {
    _debounceTimer?.cancel();
    _historyWritten = false;
    if (query.isEmpty) {
      _clearSearch();
      return;
    }
    if (!appModel.prefsRepo.autoSearchEnabled) return;
    final int delay = appModel.prefsRepo.searchDebounceDelay;
    if (delay <= 0) {
      if (mounted) _search(query, writeHistory: false);
    } else {
      _debounceTimer = Timer(Duration(milliseconds: delay), () {
        if (!mounted) return;
        _search(query, writeHistory: false);
        // 计时器已不再 active：_search 走缓存 / 同查询早退时不会自己 setState，这里
        // 补一帧，结果区才会从「加载中」落到真实状态。
        setState(() {});
      });
      // 去抖窗口内结果区要按「加载中」画（[resolveQueryBodyState]），不是旧结果的空态。
      if (mounted) setState(() {});
    }
  }

  void _searchAgain() {
    _lastQuery = '';
    _search(_controller.text);
  }

  void _showCachedResult(DictionarySearchResult cached) {
    setState(() {
      // 点开一条历史 = 用户定下的一次查词。
      _resultLookupConfirmed = ++_resultLookupSeq;
      _result = cached;
      _isSearching = false;
      // Non-empty cache always allows one scroll-to-bottom probe;
      // _loadMore will set _allLoaded if nothing new comes back.
      _allLoaded = cached.entries.isEmpty;
      _lastQuery = cached.searchTerm.trim();
      // 源文本条同步换成这条历史的查询串。此前这里只换 _result 和搜索框，不动
      // _sourceLookupText——历史列表只在查询框为空时可见，而清空输入框并不经
      // _clearSearch，于是点开一条历史后源文本条上留的可能是上一次桌面取词的整句
      // 旧文本。那在没有高亮时只是「有点怪」，加了扫描高亮就会变成「框在一段跟结果
      // 毫无关系的文字上」：命中长度以本条 cached 为准，坐标系却是别人的串。
      _sourceLookupText = _lastQuery;
      // 缓存结果同样带 bestLength，扫描高亮按同一条换算落到句首命中段——否则从
      // 历史点回一条旧查询，原文条上会是一片没有任何标记的裸文本。
      _applyScanHighlight(
        SourceLookupScan(query: _lastQuery, charIndex: 0),
        cached,
      );
      // TODO-931：保留常驻热槽。
      _popupHost.pruneToWarmSlotFor(this);
    });
  }

  void _search(
    String query, {
    int? overrideMaximumTerms,
    bool writeHistory = true,
    bool? autoRead,
    // BUG-1025：跳过「与上次查询相同即不重查」守卫。剪贴板/热键/显式查词经
    // DesktopLookupService 排队时已做过时间窗去重判定（同词超窗口 = 用户显式重查），
    // 页面这层若再叠加一次永久内容去重，用户第二次复制同一个词依旧查不了。
    bool force = false,
    // 源文本条点字发起的「扫描查词」（Yomitan 式）：查询串是被点字起的后缀，但
    // 条上的整句、搜索框里的整句都**不动**——变的只是下方的结果和条上的高亮跨度。
    // 非空即表示本次查词由该锚点发起，同时充当高亮的坐标锚。
    SourceLookupScan? scanAnchor,
  }) {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) return;
    // 「接管搜索框与源文本条」的顶层查词：只有既不是「加载更多」、也不是扫描查词
    // 的那一类。加载更多只是把同一个查询串的词头上限调大；扫描查词则要把整句留在
    // 条上和搜索框里，被点的字只是句中的一段。
    final bool replaceSourceLookupText =
        overrideMaximumTerms == null && scanAnchor == null;
    // 朗读与写历史解耦：旧实现把朗读写在 writeHistory 分支里，等于拿「要不要记
    // 历史」代答「要不要读」。输入框防抖查词（writeHistory=false）确实不该读，但
    // 扫描查词要读、又不该把用户点过的每个字都灌进历史，两者不能再共用一个开关。
    final bool autoReadResult = writeHistory || scanAnchor != null;

    if (!force && _lastQuery == trimmed && overrideMaximumTerms == null) {
      if (_sourceLookupText != trimmed && mounted) {
        setState(() {
          _sourceLookupText = trimmed;
          // 源文本换了就得重定位扫描高亮：这条早退路径不重查（结果沿用 _result），
          // 但高亮的坐标系是源文本条，换了串不重算就会框在错的位置上。
          final DictionarySearchResult? current = _result;
          if (current == null) {
            _sourceHighlight = null;
          } else {
            _applyScanHighlight(
              SourceLookupScan(query: trimmed, charIndex: 0),
              current,
            );
          }
        });
      }
      if (writeHistory &&
          !_historyWritten &&
          _result != null &&
          _result!.entries.isNotEmpty) {
        _historyWritten = true;
        _confirmResultLookup();
        appModel.mediaHistoryRepo.addToSearchHistory(
          historyKey: mediaType.uniqueKey,
          searchTerm: trimmed,
        );
        appModel.addToDictionaryHistory(result: _result!);
      }
      return;
    }
    _lastQuery = trimmed;
    overrideMaximumTerms ??= appModel.maximumTerms;

    // 只有接管搜索框的顶层查词才把输入框同步成查询串。扫描查词的查询串是句中后缀，
    // 同步过去会把用户眼前的整句换成半截；「加载更多」的查询串与框内本就一致，这条
    // 守卫对它是恒真的空操作。
    if (replaceSourceLookupText && _controller.text != trimmed) {
      _controller.text = trimmed;
      _controller.selection = TextSelection.collapsed(offset: trimmed.length);
    }

    if (mounted) {
      final int searchGeneration = _mintSearchGeneration();
      // 「加载更多」是同一次查词变长；其余（顶层 / 扫描查词）是新的一次。
      if (replaceSourceLookupText || scanAnchor != null) _resultLookupSeq++;
      setState(() {
        _isSearching = true;
        if (replaceSourceLookupText) _sourceLookupText = trimmed;
        // TODO-931：保留常驻热槽。
        _popupHost.pruneToWarmSlotFor(this);
      });
      final Future<void> dispatched = _searchWithGeneration(
        trimmed: trimmed,
        overrideMaximumTerms: overrideMaximumTerms,
        writeHistory: writeHistory,
        autoRead: autoRead,
        autoReadResult: autoReadResult,
        searchGeneration: searchGeneration,
        // 派发那一刻搜索框里是什么，结果落地时就得还是什么，否则这次结果已被用户
        // 改写的输入作废。此前这里直接拿 `trimmed` 与输入框比——对「查询串恒等于
        // 输入框」的老路径成立，对扫描查词（框里是整句、查询串是后缀）恒不成立，
        // 结果会被自己的守卫全部丢掉。
        inputTextAtDispatch: _controller.text,
        // 「加载更多」（overrideMaximumTerms 非空）不换源文本，也就不该动扫描高亮：
        // 它只是把同一个查询串的词头上限调大，命中段没变，而用户此刻的高亮可能已经
        // 是他点出来的某个词，重设会把它弹回句首。扫描查词则按被点字的下标重定位。
        // 这里不能再判 `overrideMaximumTerms == null`：它上面已被 `??=` 补过默认值，
        // 那个判空恒假，主查词会一路拿到 null 锚点、高亮再也不落。用入口处算好的
        // 标志，它记的正是「本次是不是接管搜索框与源文本条的顶层查词」。
        highlightAnchor:
            scanAnchor ??
            (replaceSourceLookupText
                ? SourceLookupScan(query: trimmed, charIndex: 0)
                : null),
      );
      _lastDispatchedSearch = dispatched;
      unawaited(dispatched);
    } else if (replaceSourceLookupText) {
      _sourceLookupText = trimmed;
    }
  }

  Future<void> _searchWithGeneration({
    required String trimmed,
    required int overrideMaximumTerms,
    required bool writeHistory,
    required bool? autoRead,
    required int searchGeneration,
    required bool autoReadResult,
    required String inputTextAtDispatch,
    required SourceLookupScan? highlightAnchor,
  }) async {
    // 用 try/finally 守卫整条失败路径：searchDictionary 走远程网络查询 +
    // fushidicts C++ FFI，任一环节抛异常都不能让 _isSearching 永久为 true
    // （否则 _buildQueryBody 永久转圈、_loadMore 永久阻塞）。finally 始终复位，
    // 但只对仍是当前 generation 的请求 setState，避免污染已被新请求覆盖的状态。
    try {
      final DictionarySearchResult result = await ref
          .read(dictionaryLookupProvider)
          .lookup(
            LookupQuery(
              rawTerm: trimmed,
              maxTerms: overrideMaximumTerms,
              wildcards: true,
            ),
          );
      if (!mounted ||
          searchGeneration != _searchGeneration ||
          _controller.text != inputTextAtDispatch) {
        return;
      }

      _result = result;
      _allLoaded = !result.truncated;
      if (highlightAnchor != null) _applyScanHighlight(highlightAnchor, result);
      // 显式查词与源文本条点字是定下的查词（与朗读同一判据）；边打边查的结果等提交。
      if (autoReadResult) _confirmResultLookup();

      if (writeHistory) {
        _historyWritten = true;
        appModel.mediaHistoryRepo.addToSearchHistory(
          historyKey: mediaType.uniqueKey,
          searchTerm: trimmed,
        );
        if (result.entries.isNotEmpty) {
          appModel.addToDictionaryHistory(result: result);
        }
      }
      if (autoReadResult && result.entries.isNotEmpty) {
        // autoRead 覆盖：null 沿用全局 autoReadOnLookup（正常输入查词不变），
        // 桌面剪贴板/热键路径显式传 false 抑制朗读。
        final bool shouldAutoRead =
            autoRead ?? ReaderFushiSource.instance.autoReadOnLookup;
        if (shouldAutoRead) {
          final entry = result.entries.first;
          if (entry.word.isNotEmpty) {
            autoReadWord(
              WordAudioRequest.fromEntry(entry),
              popupState: () => _resultWebViewKey.currentState,
            );
          }
        }
      }
    } finally {
      // 仅当本请求仍是最新 generation 时复位（保留过期守卫，避免对已被新请求
      // 覆盖的状态 setState）。异常 / 正常 / 命中 stale 守卫的 return 都会执行此处。
      if (mounted && searchGeneration == _searchGeneration) {
        setState(() {
          _isSearching = false;
        });
      }
    }
  }

  void _loadMore() {
    if (_isSearching || _allLoaded || _result == null) return;
    // BUG-1478：按词头递增（见 base_source_page 同处注释）。
    final int current = _result!.headwordCount;
    // 「更多」要更多的是**眼下这份结果**的查询串。扫描查词之后它是句中的一段后缀，
    // 而搜索框里仍是整句——照旧拿 `_controller.text` 去加载更多，会把结果整个换成
    // 另一个词的，用户只是滚到底就看见结果被掉包。
    final String activeQuery = _lastQuery.isNotEmpty
        ? _lastQuery
        : _controller.text;
    _lastQuery = '';
    _search(
      activeQuery,
      overrideMaximumTerms: current + appModel.maximumTerms,
      writeHistory: false,
    );
  }

  @override
  bool get debugIsSearching => _isSearching;

  @override
  Future<void> debugLoadMore() {
    _lastDispatchedSearch = null;
    _loadMore();
    return _lastDispatchedSearch ?? Future<void>.value();
  }

  @override
  Future<void> debugSearch(String term, {bool writeHistory = false}) {
    _lastDispatchedSearch = null;
    _search(term, writeHistory: writeHistory);
    return _lastDispatchedSearch ?? Future<void>.value();
  }

  @override
  Future<int> debugOpenPopup(String term, {Rect? selectionRect}) {
    // 浮层由结果区 build 的帧后回调挂到根 Overlay（_syncPopupOverlay）；结果区不在时
    // 查词照跑、浮层却永远挂不上（BUG-6353）。钩子前提不满足就直接报错。
    if (!_hasActiveQuery || (_result?.entries.isEmpty ?? true)) {
      throw StateError(
        'debugOpenPopup needs the result area mounted: call debugSearch '
        'first (BUG-6353)',
      );
    }
    return _pushNestedPopup(
      term,
      selectionRect ?? const Rect.fromLTWH(180, 180, 24, 24),
      reuseWarmSlot: true,
    );
  }

  @override
  Future<int> debugOpenNestedPopup(String term) => _pushNestedPopup(
    term,
    const Rect.fromLTWH(220, 220, 24, 24),
    reuseWarmSlot: false,
  );

  @override
  Object? get debugTopPopupWebViewState {
    final int index = _popup.lastVisibleIndex;
    return index < 0 ? null : _popup.entries[index].webViewKey.webViewState;
  }

  @override
  ({int depth, int parkedRealms}) get debugPopupStackShape => (
    depth: _popup.lastVisibleIndex + 1,
    parkedRealms: _popup.parkedRealms.length,
  );

  @override
  double? get debugTopPopupAutoFitHeight {
    final int index = _popup.lastVisibleIndex;
    return index < 0 ? null : _popup.entries[index].autoFitHeight;
  }

  @override
  Future<dynamic> debugEvaluateTopPopup(String source) async {
    final int index = _popup.lastVisibleIndex;
    if (index < 0) return null;
    return _popup.entries[index].webViewKey.webViewState?.debugEval(source);
  }

  @override
  Future<bool> debugOpenFindInTopPopup() async {
    final int index = _popup.lastVisibleIndex;
    if (index < 0) return false;
    final DictionaryPopupWebViewState? state =
        _popup.entries[index].webViewKey.webViewState;
    if (state == null) return false;
    await state.openFind();
    return true;
  }

  @override
  void debugClosePopup() {
    final int index = _popup.lastVisibleIndex;
    if (index >= 0) _popNestedPopupAt(index);
  }

  // ── search results with nested popups ──────────────────────────────

  Widget _buildSearchResultBody() {
    // TODO-617：每次 build 后把查词弹窗栈同步到根 Overlay（栈非空插入 / 刷新，栈空摘除）。
    // 弹窗 push/pop 都走 setState → 重 build → 本同步，使根 Overlay 总反映当前栈。
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool hasSourceText =
        _sourceLookupText.trim().isNotEmpty && !_sourceStripRedundant;
    // 结果区是一张内容卡（MD3 surfaceContainerLow / 28 圆角；Apple 实色二级分组底 /
    // inset grouped 圆角）：源文本条是卡头，结果 WebView 是卡身。WebView 文档背景
    // 透明（popup.css `html.fushi-glass-host`），词条直接落在卡面上。卡片不裁剪
    // （Clip.none）——给平台视图加圆角裁剪在 Android 混合合成下有额外合成开销；
    // 卡身的内边距把滚动中的正文挡在圆角之内。
    // 手机窄屏：卡外 20 + 卡内 4 + popup.css body 10 叠成单侧 34pt 的空边，393pt
    // 宽的屏幕两侧白丢近 70pt。窄屏把卡外边距收到 gap/2、卡内水平内边距归零，正文
    // 只剩 body 自己的 10px（顶部 gap 内边距处 28 圆角弧线只内缩约 8px，正文不出卡）。
    final bool compact = _isCompactResultLayout();
    final double cardSideMargin = compact
        ? tokens.spacing.gap / 2
        : tokens.spacing.page;
    final double bodySideInset = compact ? 0 : tokens.spacing.gap / 2;
    final String? fileNotice = dictionaryLookupFileNotice(
      DictionaryFileHealthMonitor.instance.value,
    );
    return FushiCard(
      margin: EdgeInsets.fromLTRB(
        cardSideMargin,
        0,
        cardSideMargin,
        tokens.spacing.gap,
      ),
      padding: EdgeInsets.zero,
      borderRadius: _resultCardRadius(),
      pressScale: false,
      clipBehavior: Clip.none,
      // 原文与结果各滚各的（PR #4100 拍板第 2 点）：原文限高（可用高度的
      // [kInAppSourceViewportFraction]）在自己的视口里滚，结果 WebView 是固定大小的
      // Expanded，不随原文滚动逐帧改尺寸（TODO-1152 / 平台视图 resize，见
      // [BoundedSourceLookupViewport]），也不会出现原文滚走后从 WebView 区滚不回来。
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) => Column(
          key: const ValueKey<String>('home_dictionary_content'),
          children: [
            if (hasSourceText) ...<Widget>[
              Padding(
                padding: EdgeInsets.only(top: tokens.spacing.gap),
                child: BoundedSourceLookupViewport(
                  controller: _sourceScrollController,
                  maxHeight:
                      constraints.maxHeight * kInAppSourceViewportFraction,
                  scrollKey: const ValueKey<String>(
                    'home_dictionary_source_scroll',
                  ),
                  child: SourceLookupTextPanel(
                    text: _sourceLookupText,
                    dictionaryHeadwordScale:
                        appModel.prefsRepo.dictionaryFontSize /
                        appModel.prefsRepo.defaultDictionaryFontSize,
                    highlight: _sourceHighlight,
                    // 换原文 / 点字后把命中的字（无高亮时是首字）滚进原文视口，只滚这个视口。
                    revealHighlight: true,
                    initialCharIndex: 0,
                    // 点字换的是下方那份结果（Yomitan 式扫描），不再压一张浮在字上的查词卡，
                    // 所以本条不再需要回报任何弹窗坐标系的 rect——rect 与 globalCoordinates
                    // 都随之退场。结果卡内部选词 / 点链才继续走弹窗栈（见下方 WebView）。
                    onLookup: (String query, Rect _, int charIndex) =>
                        _lookupFromSourceStrip(query, charIndex),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
                child: const FushiDivider(),
              ),
            ],
            // BUG-5489：部分词典文件不在 / 读不到时，结果上方挂一条说明——结果不全的原因。
            if (fileNotice != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.gap,
                  tokens.spacing.gap,
                  tokens.spacing.gap,
                  0,
                ),
                child: FushiStaggeredEntrance(
                  index: 0,
                  child: FushiInlineNotice(
                    key: const ValueKey<String>(
                      'home_dictionary_file_health_notice',
                    ),
                    severity: FushiNoticeSeverity.warning,
                    icon: FushiIcons.warning,
                    message: fileNotice,
                  ),
                ),
              ),
            // 根因修复（BUG-054）：结果区 WebView 仍整块在中和器下渲染（净缩放=1），否则被全局
            // 「界面大小」FittedBox 拉糊。源文本条是普通 app UI，留在中和器外继续吃界面大小。
            // TODO-617：嵌套弹窗栈不再挂在此页内 Stack（会被结果子区域 / DesktopContentLayout
            // 限宽 + padding + 默认 hardEdge 裁住），改由 [SharedLookupPopupHost] 渲染在根 Overlay。
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  bodySideInset,
                  hasSourceText ? tokens.spacing.gap / 2 : tokens.spacing.gap,
                  bodySideInset,
                  tokens.spacing.gap,
                ),
                child: FushiAppUiScaleNeutralizer(
                  // 手机布局里正文铺到悬浮底栏下面（home_page 的 extendBody），底栏占的高度在
                  // 底部 padding 里；扣掉结果卡自己让出的两道间距，就是它压住 WebView 的高度。
                  child: Builder(
                    builder: (BuildContext innerContext) => Stack(
                      key: _resultStackKey,
                      children: [
                        const SizedBox.shrink(
                          key: ValueKey<String>(
                            'home_dictionary_result_evidence',
                          ),
                        ),
                        DictionaryPopupWebView(
                          key: _resultWebViewKey,
                          result: _result!,
                          bottomCoverInset: math.max(
                            0,
                            MediaQuery.paddingOf(innerContext).bottom -
                                2 *
                                    tokens.spacing.gap *
                                    FushiAppUiScale.of(context),
                          ),
                          host: AppPopupBridgeHost(
                            // 结果区是查词页的正文、不是弹窗：弹窗动作只作用于从它点出来的
                            // 浮层栈（[SharedLookupPopupHost] 的 controller 登记）。它若也
                            // 登记，查词页一有结果就算「弹窗可见」，键盘 / 手柄的弹窗键会
                            // 落到结果区而不是盖在上面的浮层。
                            shortcutRouting:
                                DictionaryPopupShortcutRouting.none,
                            selection: PopupSelectionBridge(
                              // TODO-617：顶层查词把 WebView 局部 localRect 经结果 WebView 的 render box
                              // localToGlobal 映成屏幕坐标（popupWordScreenRect），与根 Overlay 弹窗同系。
                              // localRect==Zero 时直传 Zero，由 mixin fallbackSelectionRect 兜底。
                              onTextSelected:
                                  (
                                    text,
                                    localRect,
                                    rubySpans,
                                    contextSentence,
                                  ) {
                                    _pushNestedPopup(
                                      text,
                                      _resultWordScreenRect(localRect),
                                      reuseWarmSlot: true,
                                      rubySpans: rubySpans,
                                      contextSentence: contextSentence,
                                    );
                                  },
                              onLinkClick: (query, localRect) {
                                _pushNestedPopup(
                                  query,
                                  _resultWordScreenRect(localRect),
                                  reuseWarmSlot: true,
                                );
                              },
                            ),
                            mining: PopupMiningBridge(
                              settlement: null,
                              deckChoice: true,
                              // BUG-3216：结果卡制卡补上源文本条那一句作例句（查词页没有书 /
                              // 视频的「当前句」，以前 Sentence 恒空）。只接结果区：浮层里从
                              // 释义点出来的词，源文本那句不是它的语境。
                              onMineEntry: (Map<String, String> fields) =>
                                  onMineEntry(_withSourceSentence(fields)),
                              createSubmission: () =>
                                  createMiningHandoff(_resultLookupCurrent()),
                              prepareFields: null,
                              onLookupMined: () {
                                final int lookupSeq = _resultLookupSeq;
                                return (
                                  Map<String, String> fields,
                                  MinePopupResult result,
                                ) {
                                  final LookupMinedCard? card = result
                                      .lookupMinedCard(fields);
                                  if (card != null) {
                                    _resultLookupEvents.noteMined(
                                      lookupSeq,
                                      card,
                                    );
                                  }
                                };
                              },
                              onUpdateEntry:
                                  (
                                    AnkiNoteHandle note,
                                    Map<String, String> fields,
                                  ) => onUpdateEntry(
                                    note,
                                    _withSourceSentence(fields),
                                  ),
                              onDuplicateCheck: checkDuplicate,
                              onOverwriteTargetNoteId: findOverwriteTargetNote,
                              // 反馈 -xJWu33WgJ：结果区以前只接了 + 与覆写最新卡两条，点 ✓
                              // （这个词以前就制过卡）时 popup.js 按「app 内宿主有原生操作单」
                              // 调 minedCardAction，这里没接 → 桥回空结果、静默无反应，以前
                              // 制的那张没句子的卡永远覆写不了。☆ / ↗ / 高级制卡同样漏接。
                              // 与浮层各层（DictionaryPageMixin.buildNestedPopupLayer）同一套。
                              onMinedCardAction:
                                  (
                                    Map<String, String> fields, {
                                    bool openChooser = false,
                                  }) => onMinedCardAction(
                                    _withSourceSentence(fields),
                                    openChooser: openChooser,
                                  ),
                              onQueueOverwrite: (Map<String, String> fields) =>
                                  onQueueOverwrite(_withSourceSentence(fields)),
                              onOpenInAnki: onOpenInAnki,
                              onOpenAdvancedMining: advancedMiningOpenerFor(
                                _resultWebViewKey,
                                lookupContext: () => _resultLookupContext,
                                sentenceSection: _capturedSentenceSection,
                              ),
                            ),
                            favorites: PopupFavoriteBridge(
                              // ☆ 与高级制卡的字段预填同读结果区语境（源文本条那一句），
                              // 与上面制卡 / ✓ 的例句同源（[_resultLookupContext]）。
                              onFavoriteEntry: (Map<String, String> fields) =>
                                  onFavoriteEntry(
                                    fields,
                                    lookupContext: _resultLookupContext,
                                  ),
                              onFavoriteCheck: onFavoriteCheck,
                            ),
                            sentences: PopupSentenceBridge(
                              onCopySentence: PopupSentenceBridge.copyHandlerOf(
                                () => _resultLookupContext?.sentence,
                              ),
                              onAppendSentence: null,
                              onSetSentenceContext: null,
                              onClearSentenceDraft: null,
                              contextCounts: null,
                              contextLocked: _capturedDraft.locked,
                            ),
                            crossAppAudio: null,
                            input: null,
                            reading: null,
                            // 词典翻阅的桥（spec §7.2）：可翻阅词典的卡头「在 X 中翻阅」、
                            // 卡底「本词典还有」。
                            browse: _browseBridge == null
                                ? null
                                : PopupBrowseBridge(
                                    links: _browseBridge!,
                                    onOpenInBrowse: _openInBrowseFromLookup,
                                  ),
                            layout: PopupLayoutBridge(
                              onTapOutside: null,
                              onContentMetrics: null,
                              onRenderError: null,
                              onScrolledToBottom: _allLoaded ? null : _loadMore,
                              onTopPullReleased: _clearSearchFromResultPull,
                              onSideSwipeReleased: null,
                              onRendered: _onResultRendered,
                              // BUG-3064：结果正文在 WebView 里滚，Flutter 收不到滚动通知；
                              // 转发给外壳，底栏随下滑收起与库页 ListView 同一台状态机。
                              forwardScrollToHost: true,
                            ),
                          ),
                          // TODO-1152：结果区 WebView 填满 [Expanded]（固定大区域，不随原文滚动改尺寸）。
                          // Windows 上 WebView2 内容在 put_Bounds 撑高后 render 完即 idle 无
                          // damage，宿主 WGC 帧池采不到新暴露下半区（下半屏黑）。渲染完补一次
                          // 表面重绘 nudge 逼出完整视口帧。嵌套弹窗内容自适应、无此问题，不开。
                          nudgeSurfaceOnRender: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 结果卡是否按手机窄屏收窄两侧空边：与 [DesktopContentLayout] 同一 compact
  /// 断点（< 600），按**真实**宽度判档（BUG-401：界面缩放下逻辑宽被放大）。
  bool _isCompactResultLayout() =>
      windowSizeClassReal(
        MediaQuery.sizeOf(context).width,
        FushiAppUiScale.of(context),
      ) ==
      WindowSizeClass.compact;

  /// 结果卡（及宽屏右栏空态卡）的圆角：MD3 Expressive 大面板 28；Apple 走 inset
  /// grouped 分组圆角（iOS ≈ 24 / 桌面 12），与同屏历史分组同形。
  // Apple：与全 app 分组容器同一圆角 token（FushiAppleMetrics.groupRadius，经
  // fushiCardBorderRadius）；FushiCard 的 Apple 面是 FushiAppleGroupSurface 的
  // RoundedSuperellipseBorder（连续曲率）。
  BorderRadius _resultCardRadius() =>
      _LookupPageSkin.of(context).resultCardRadius(context);

  /// TODO-617：把结果区 WebView 报的局部 [localRect]（CSS px，原点=WebView 左上）映成屏幕
  /// 坐标，供提到根 Overlay 的弹窗按真实屏幕空间定位。Zero（无 rect 的 textSelected）直传
  /// Zero 让 mixin 兜底。
  Rect _resultWordScreenRect(Rect localRect) {
    if (localRect == Rect.zero) return Rect.zero;
    return popupWordScreenRect(
      webViewKey: _resultWebViewKey,
      localRect: localRect,
      fallback: localRect,
    );
  }

  /// TODO-617：把查词弹窗栈同步到根 Overlay（[SharedLookupPopupHost] 持有 entry）。栈非空
  /// 且未插入则插入、栈空则摘除、否则 markNeedsBuild 刷新。在 [_buildSearchResultBody] 的
  /// post-frame 调，使根 Overlay 总反映当前栈。
  void _syncPopupOverlay() {
    if (!mounted) return;
    _popupHost.sync(context);
  }

  /// TODO-617：根 Overlay 里的查词弹窗栈内容——透明 dismiss 遮罩 + 搜索期加载占位卡 + 各层
  /// [DictionaryPopupLayer]。根 Overlay 在 [FushiAppUiScale] 的 FittedBox 之内（缩放后的
  /// 小画布），WebView 在此栅格化再拉大会字糊（BUG-051）；[SharedLookupPopupHost] 用
  /// `FushiAppUiScaleNeutralizer` 把整棵子树中和回真实视口、净缩放=1（清晰），其坐标系即
  /// 真实屏幕空间，与顶层 / 嵌套选区的 localToGlobal 屏幕 rect 同系，定位自洽。宿主的
  /// Stack 是 `Clip.none`，飘出窗的弹窗 / 屏外热槽不被裁（BUG-135）。`screen` = 中和后
  /// 内层 LayoutBuilder 约束 = 整窗。
  @override
  List<Widget> buildSharedLookupPopupLayers(BuildContext context, Size screen) {
    return <Widget>[
      // BUG-1327：对话框期间连 barrier 一起撤——浮层子树挂在根 Overlay，排在
      // showAppDialog 推的路由之上，全屏 barrier 会把落在对话框上的点击吃掉并
      // 判成「点弹窗外面」关栈。判据收口在 [shouldShowLookupDismissBarrier]。
      if (shouldShowLookupDismissBarrier(
        hasVisiblePopup: _hasVisiblePopup,
        isSearching: _popup.isSearchingUi,
        hiddenByDialog: lookupPopupHiddenByDialog,
      ))
        Positioned.fill(
          // BUG-1757：barrier 收口成唯一原语 [LookupDismissBarrier]，
          // 横拖走它内部不入竞技场的 Listener 旁路 + 可单测的判轴。
          child: LookupDismissBarrier(
            // 本表面不按落点分流，点真空白一律关栈根层。
            onTapDismiss: (_) => _popNestedPopupAt(0),
            // TODO-1052：水平拖过阈关一层（逐层关）。
            onSwipeDismiss: _dismissTopNestedPopup,
            swipeEnabled: ReaderFushiSource.instance.enableSwipeToClose,
            // BUG-2770：触摸半边未设置时所有平台默认开。
            touchSwipeEnabled:
                ReaderFushiSource.instance.enableTouchSwipeToClose,
            sensitivity: ReaderFushiSource.instance.dismissSwipeSensitivity,
            shortcutSurface: dictionaryPopupInputSurface,
            // 弹窗可见时 barrier 吃掉全部指针，页面根收不到——「浮窗矩形
            // 之外」按鼠标非主键这半边只能在这里接（见钩子文档）。
            onNonPrimaryButtonDown: onDismissBarrierNonPrimaryButton,
          ),
        ),
      // 搜索期加载占位卡（搜索→就绪才显示，与书内同观感）。
      if (_popup.isSearchingUi && _popup.pendingRect != null)
        buildPopupLoadingPlaceholder(
          rect: _popup.pendingRect!,
          screen: screen,
          verticalWriting: _popup.pendingVerticalWriting,
          controller: _popup,
        ),
      for (int i = 0; i < _popup.entries.length; i++)
        _buildNestedPopupLayer(i, screen),
      ...buildParkedRealmLayers(screen: screen, controller: _popup),
    ];
  }

  @override
  ThemeData? get sharedLookupPopupTheme => appModel.overrideDictionaryTheme;

  /// TODO-1204：成为弹窗栈渲染方时接线查词计数（每次查词 +1 → lookup_mining_counters）。
  @override
  void onSharedLookupPopupClaimed(DictionaryPopupController controller) =>
      attachLookupCounter(controller);

  /// 栈里是本页的查词会话（共用宿主时也可能是 texthooker 的）。
  bool get _ownsPopup => _popupHost.isRenderOwner(this);

  /// 源文本条点字（或 Shift 悬停）：把**下方那份查词结果**换成从该字起的最长匹配，
  /// 并把 Yomitan 式扫描高亮落到真正被匹配的那几个字上。
  ///
  /// 此前这里压的是一张浮在被点字上的查词卡（`_pushNestedPopup`）。那让同一次查词
  /// 裂成两个可见面：条上的高亮挪了、卡片盖在条下面另起一套结果，而页面本体那份
  /// 结果还停在上一个词上；再点一个字又是一张卡。Yomitan 的扫描没有这一层——挪的
  /// 始终是同一份结果。所以这里改走主查词管线（[_search]），条上的整句与搜索框里的
  /// 整句都留着不动，变的只有下方结果和高亮跨度。
  ///
  /// 分两拍：先立刻框住被点的那个字（点下去就有反馈，不用干等查词往返），引擎回报
  /// 匹配长度后再由 [_applyScanHighlight] 扩成整词；中途用户又点了别的字，迟到的那
  /// 次回报会被 `_searchGeneration` 挡在门外。
  void _lookupFromSourceStrip(String query, int charIndex) {
    final SourceLookupScan scan = SourceLookupScan.fromSuffix(
      suffix: query,
      charIndex: charIndex,
    );
    if (scan.query.isEmpty) return;
    setState(() {
      _sourceHighlight = SourceLookupHighlight(
        start: scan.charIndex,
        length: 1,
      );
    });
    _search(
      scan.query,
      // 点同一个字两次仍要重查：与桌面取词同理（BUG-1025），显式手势不该被「与上次
      // 查询相同即不重查」的内容去重吞掉。
      force: true,
      // 用户点过的每个字都灌进查词历史会把历史刷成噪声；朗读由 scanAnchor 单独开
      // （见 [_search] 里的 autoReadResult）。
      writeHistory: false,
      scanAnchor: scan,
    );
  }

  /// 把一次查词的引擎命中长度落成源文本条上的扫描高亮。
  ///
  /// 引擎的候选串**全部是查询串的前缀**（`scan_candidates` 只从串首锚定、由长到短
  /// 地截），所以命中段的起点恒为查询串的串首；[SourceLookupScan.charIndex] 给出那个
  /// 串首落在条上的位置——主查词（搜索框提交 / 桌面取词 / 深链 / 点回历史）是条首
  /// 0，源文本条点字是被点的那个字。两者是同一个换算的两种锚。
  void _applyScanHighlight(
    SourceLookupScan anchor,
    DictionarySearchResult result,
  ) {
    _sourceHighlight = resolveSourceLookupHighlight(
      query: anchor.query,
      tappedGraphemeIndex: anchor.charIndex,
      matchedUnits: lookupHighlightCharCount(
        result: result,
        searchTerm: anchor.query,
        language: JapaneseLanguage.instance,
      ),
      leadingStripUnits: appModel.lookupLeadingStripUnits(anchor.query),
    );
    _sourceStripRedundant = isSourceStripRedundant(
      text: _sourceLookupText,
      highlight: _sourceHighlight,
    );
  }

  /// BUG-3216 / BUG-4209：结果区的查词语境——源文本条上扫描高亮所在的那一句。结果区
  /// 的制卡、✓ 操作单（覆写 / 新增重复卡）、排队覆写、高级制卡字段预填、☆ 收藏全读
  /// 这一份；没有可用的源文本（空 / 与查询串重复而隐藏）时为 null。只属于结果区：浮层
  /// 里的词语境是被点处那一句（[miningFieldsForLayer]），所以不覆写宿主级的
  /// [favoriteLookupContext]。
  FavoriteLookupContext? get _resultLookupContext {
    final String? captured = _capturedMiningSentence;
    if (captured != null) return FavoriteLookupContext(sentence: captured);
    final String sentence = sourceLookupMiningSentence(
      sourceText: _sourceLookupText,
      highlight: _sourceHighlight,
      stripRedundant: _sourceStripRedundant,
    );
    return sentence.isEmpty ? null : FavoriteLookupContext(sentence: sentence);
  }

  /// 结果区制卡字段：JS 没带例句时补上 [_resultLookupContext] 那一句。高级制卡里
  /// 选过前后句 / 改过句子（[_capturedDraft] 非空或有手改）时那就是用户对这张卡的
  /// 明确选择，直接写进例句。
  Map<String, String> _withSourceSentence(Map<String, String> fields) {
    final _ResultMiningInputs inputs =
        AdvancedMineFields.inputsOf<_ResultMiningInputs>(fields) ??
        _captureResultInputs();
    return AdvancedMineFields.preserve(
      fields,
      inputs.chosen
          ? <String, String>{...fields, 'sentence': inputs.sentence}
          : withFallbackMiningSentence(fields, inputs.sentence),
    );
  }

  bool Function() _resultLookupCurrent() {
    final int lookupSeq = _resultLookupSeq;
    return () => mounted && lookupSeq == _resultLookupSeq;
  }

  _ResultMiningInputs _captureResultInputs() => (
    sentence: _resultLookupContext?.sentence ?? '',
    chosen:
        _capturedMiningSentence != null &&
        (!_capturedDraft.isEmpty || _capturedDraft.hasEdits),
  );

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureResultInputs(),
      );

  /// 源文本条仍是那次应用外请求的文本时，请求带来的抓取上下文；否则 null。
  CapturedSentenceContext? get _activeCapturedContext =>
      _capturedContext != null && _sourceLookupText == _capturedSourceText
      ? _capturedContext
      : null;

  /// 抓取上下文合成的例句（当前句 + 草稿里选的前后句）；没有抓取上下文时 null。
  String? get _capturedMiningSentence {
    final CapturedSentenceContext? context = _activeCapturedContext;
    // 锁定的上下文对后面查的每个词都有效，不要求这次查词也带着抓取上下文。
    if (_capturedDraft.isLocked) return _capturedDraft.composeText('');
    if (context == null || context.current.isEmpty) return null;
    return _capturedDraft.composeText(context.current);
  }

  /// 结果区高级制卡的句子分区：抓取上下文切出了前后句才有，否则 null（对话框照旧
  /// 没有句子分区；手输查词没有来源，拍板台 rf--UcsGta 明确不做）。
  AdvancedMiningSentenceSection? _capturedSentenceSection() {
    final CapturedSentenceContext? context = _activeCapturedContext;
    // 锁着时分区总在：它是解锁的入口。
    if (_capturedDraft.isLocked) {
      return capturedContextSentenceSection(
        draft: _capturedDraft,
        context: context ?? CapturedSentenceContext.empty,
      );
    }
    if (context == null || !context.hasNeighbours) return null;
    return capturedContextSentenceSection(
      draft: _capturedDraft,
      context: context,
    );
  }

  Future<int> _pushNestedPopup(
    String query,
    Rect selectionRect, {
    bool reuseWarmSlot = false,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
    String contextSentence = '',
    bool verticalWriting = false,
  }) {
    // 共用宿主：栈里若是 texthooker 的会话，先收回热槽、渲染方换成本页（嵌套层本来
    // 就是本页的会话，no-op）。
    _popupHost.claimForLookup(this);
    return pushNestedPopup(
      query: query,
      selectionRect: selectionRect,
      controller: _popup,
      reuseWarmSlot: reuseWarmSlot,
      autoRead: true,
      rubySpans: rubySpans,
      contextSentence: contextSentence,
      verticalWriting: verticalWriting,
    );
  }

  /// 反馈 TnKWBi4C-9：浮层里的词是从释义正文点出来的，例句就是被点处那一句
  /// （[DictionaryPopupEntry.contextSentence]）——与 Yomitan 在弹窗释义里扫词同口径。
  /// 源文本条那句只属于结果区（BUG-3216），不是浮层词的语境，所以这里不用它。
  @override
  PrepareMineFields miningFieldsForLayer(
    int index,
    DictionaryPopupController controller,
  ) {
    final String sentence = index < controller.entries.length
        ? controller.entries[index].contextSentence
        : '';
    return (Map<String, String> fields) => AdvancedMineFields.preserve(
      fields,
      withFallbackMiningSentence(fields, sentence),
    );
  }

  /// TODO-931：本页的会话是否有任何**可见**弹窗层（常驻隐藏热槽不算；共用宿主时栈里
  /// 是 texthooker 的会话则不算本页的）。
  bool get _hasVisiblePopup => _ownsPopup && _popup.hasVisiblePopup;

  /// TODO-1052：查词浮层 barrier 上「水平拖过阈关一层」。判轴/累积/阈值全部收在
  /// [LookupDismissBarrier] 内（BUG-1757：横拖不进手势竞技场）。过阈关一层（逐层
  /// 关，非清整栈；清整栈仍是点真空白的 tap）。
  void _dismissTopNestedPopup() {
    _popNestedPopupAt(_popup.lastVisibleIndex);
  }

  void _popNestedPopupAt(int index) {
    popNestedPopupAt(index, _popup);
  }

  Widget _buildNestedPopupLayer(int index, Size screen) {
    return buildNestedPopupLayer(
      index: index,
      screen: screen,
      controller: _popup,
      onPush: (text, rect, rubySpans, contextSentence) => _pushNestedPopup(
        text,
        rect,
        rubySpans: rubySpans,
        contextSentence: contextSentence,
      ),
      onPop: _popNestedPopupAt,
    );
  }

  // ── dialogs ────────────────────────────────────────────────────────

  void _showDeleteDictionaryHistoryPrompt() async {
    await showAppDialog(
      context: context,
      builder: (context) => HomeDictionaryClearHistoryDialog(
        onConfirm: () async {
          Navigator.pop(context);
          await appModel.clearDictionaryHistory();
          if (mounted) setState(() {});
        },
      ),
    );
  }
}

@visibleForTesting
class HomeDictionaryClearHistoryDialog extends StatelessWidget {
  const HomeDictionaryClearHistoryDialog({required this.onConfirm, super.key});

  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.72,
      child: FushiModalSheetFrame(
        title: t.clear_dictionary_title,
        leadingIcon: FushiIcons.deleteSweep,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Text(
          t.clear_dictionary_description,
          style: tokens.type.listSubtitle,
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              child: Text(t.dialog_cancel),
              onPressed: () => Navigator.pop(context),
            ),
            adaptiveDialogAction(
              context: context,
              isDestructiveAction: true,
              child: Text(t.dialog_clear),
              onPressed: onConfirm,
            ),
          ],
        ),
      ),
    );
  }
}

/// 搜索栏聚焦时的 M3E 抬升：spring 微放大 + level2 投影；失焦落回。墨水屏 / 减弱
/// 动态效果下瞬间到位（[fushiMotionDuration] 归零）。Apple 设计系统不套（enabled=false
/// 时原样返回 child，不多一层）。
class _SearchFocusLift extends StatelessWidget {
  const _SearchFocusLift({
    required this.enabled,
    required this.focused,
    required this.child,
  });

  final bool enabled;
  final bool focused;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final Duration duration = fushiMotionDuration(context, FushiMotion.medium);
    final ColorScheme cs = Theme.of(context).colorScheme;
    return AnimatedScale(
      scale: focused ? 1.012 : 1.0,
      duration: duration,
      curve: FushiSpringCurve.spatial,
      child: AnimatedContainer(
        duration: duration,
        curve: FushiMotion.standard,
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          shadows: focused
              ? <BoxShadow>[
                  BoxShadow(
                    color: cs.shadow.withValues(alpha: 0.18),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                  BoxShadow(
                    color: cs.shadow.withValues(alpha: 0.10),
                    blurRadius: 2,
                    offset: const Offset(0, 1),
                  ),
                ]
              : const <BoxShadow>[],
        ),
        child: child,
      ),
    );
  }
}

/// M3E 查词历史行：titleMedium 词 + bodySmall 读音、行尾
/// tonal 计数胶囊；悬停 / 焦点时露出「⋯」菜单（收藏 / 移出历史）。行点击、状态层、
/// 选中色块与形变由外层 [FushiGroupedListItem] 负责。
class _LookupHistoryRow extends StatefulWidget {
  const _LookupHistoryRow({
    required this.term,
    required this.subtitle,
    required this.dictionaryCount,
    required this.selected,
    required this.onFavorite,
    required this.onRemove,
  });

  final String term;
  final String? subtitle;
  final int dictionaryCount;
  final bool selected;
  final VoidCallback onFavorite;
  final VoidCallback onRemove;

  @override
  State<_LookupHistoryRow> createState() => _LookupHistoryRowState();
}

class _LookupHistoryRowState extends State<_LookupHistoryRow> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;
    final bool reveal = _hovered || _focused;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    // 只服务 M3E / 墨水屏：Apple 设计系统走 AppleLookupHistoryRow（根上分派）。
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FushiListItem(
        // 字阶与前景色都交给 FushiListItem 的列表规格（listTitle / bodyMedium），
        // 不写死颜色：选中行的文字由分段外壳切到 onSecondaryContainer。
        title: Text(widget.term),
        subtitle: widget.subtitle == null ? null : Text(widget.subtitle!),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              constraints: const BoxConstraints(minWidth: 24),
              height: 20,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                shape: const StadiumBorder(),
                color: widget.selected ? cs.surface : cs.secondaryContainer,
              ),
              child: Text(
                '${widget.dictionaryCount}',
                style: tt.labelSmall?.copyWith(
                  color: widget.selected
                      ? cs.onSurface
                      : cs.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            // 「⋯」始终挂在树里（菜单打开期间按钮不能被卸载，否则选中项会被
            // PopupMenuButton 因 !mounted 丢弃），只按悬停 / 焦点换透明度；藏起来时
            // 仍可 Tab 到，焦点进来即显形。
            Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (bool focused) {
                if (focused != _focused) setState(() => _focused = focused);
              },
              child: AnimatedOpacity(
                duration: duration,
                curve: FushiMotion.standard,
                opacity: reveal ? 1 : 0,
                child: FushiOverflowMenu<String>(
                  tooltip: t.lookup_history_more,
                  icon: FushiIcons.moreHoriz,
                  iconSize: 20,
                  items: <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(
                      value: 'favorite',
                      child: Text(t.lookup_history_favorite),
                    ),
                    PopupMenuItem<String>(
                      value: 'remove',
                      child: Text(t.lookup_history_remove),
                    ),
                  ],
                  onSelected: (String value) {
                    if (value == 'favorite') {
                      widget.onFavorite();
                    } else if (value == 'remove') {
                      widget.onRemove();
                    }
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 宽屏右栏还没有查询时的 M3E 空态：花形色块图标弹入、标题 + 提示、「粘贴剪贴板
/// 查词」tonal 按钮，各块错峰进场。最近查过的词只在左栏历史里列（设计稿 #lookup
/// L1：这里再放一排「最近」chip 与左栏重复）。
class _LookupIdleState extends StatelessWidget {
  const _LookupIdleState({required this.onLookupClipboard});

  final Future<void> Function() onLookupClipboard;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme tt = Theme.of(context).textTheme;
    final List<Widget> blocks = <Widget>[
      SizedBox.square(
        dimension: 112,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: cs.primaryContainer,
            shape: fushiLeadingShapeBorder(FushiLeadingShape.flower),
          ),
          child: FushiIcon(
            FushiIcons.manageSearch,
            size: 48,
            color: cs.onPrimaryContainer,
          ),
        ),
      ),
      const SizedBox(height: 24),
      Text(
        t.lookup_idle_title,
        textAlign: TextAlign.center,
        style: tt.headlineSmall?.copyWith(
          color: cs.onSurface,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 8),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Text(
          t.lookup_idle_hint,
          textAlign: TextAlign.center,
          style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
      const SizedBox(height: 24),
      FushiFilledButton.tonalIcon(
        key: const ValueKey<String>('home_dictionary_idle_clipboard'),
        onPressed: () => unawaited(onLookupClipboard()),
        icon: const FushiIcon(FushiIcons.paste, size: 18),
        label: Text(t.floating_ball_action_clipboard),
      ),
    ];
    return FushiEntranceScope(
      child: Center(
        // 只是窗口矮时的溢出兜底，不是页面主体：不认 tab 的全平台
        // PrimaryScrollController。宽屏下左栏空态也挂着它，两边都认就是一个
        // controller 挂两个 position，桌面常驻 Scrollbar 每帧报错（BUG-6051）。
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < blocks.length; i++)
                FushiStaggeredEntrance(index: i, child: blocks[i]),
            ],
          ),
        ),
      ),
    );
  }
}

/// 查词页在两套设计系统下的版式取舍（页面级皮肤契约，[fushiStyleBySkin]）。
sealed class _LookupPageSkin implements FushiSkinStyle {
  const _LookupPageSkin();

  static _LookupPageSkin of(BuildContext context) =>
      fushiStyleBySkin<_LookupPageSkin>(
        context,
        material: () => const _LookupPageMaterialSkin(),
        apple: () => const _LookupPageAppleSkin(),
      );

  /// 页头在搜索态（[searching]：窄屏根页、搜索区持焦或已有查询）的形态，[build]
  /// 按「收起」建页头。
  Widget searchHeader({
    required bool searching,
    required Widget Function(bool collapsed) build,
  });

  /// 包住搜索栏（[child]）的那一层：持焦时的抬升效果。
  Widget searchFieldFrame({
    required bool eink,
    required bool focused,
    required Widget child,
  });

  /// 搜索栏尾部的词典管理钮（[build] 建钮）。
  List<Widget> searchBarManageButton(Widget Function() build);

  /// 搜索栏右侧的「取消」（[build] 建钮）；[searching] = 持焦或已有查询。结构恒定：
  /// 外面的 AnimatedSize 一直在，这里只给钮或零尺寸。
  Widget searchCancel({
    required bool searching,
    required Widget Function() build,
  });

  /// 空态的占位图标；null = M3E 的「粘贴剪贴板查词」空态（墨水屏除外）。
  IconData? idlePlaceholderIcon({required bool eink});

  /// 页头动作里的词典管理入口（导入 / 排序 / 启用）：只在 Apple——iOS 搜索栏右侧
  /// 只留「取消」。
  List<Widget> headerManageActions({required VoidCallback onTap});

  /// 分组外标题（「最近搜索」「查词历史」）缩进与字样：MD3 = sectionLabel；Apple =
  /// 13 号 semibold secondaryLabel，缩进到行文字起点。
  double sectionTitleInset(BuildContext context, FushiDesignTokens tokens);

  TextStyle? sectionTitleStyle(BuildContext context, FushiDesignTokens tokens);

  /// 结果卡圆角。
  BorderRadius resultCardRadius(BuildContext context);
}

final class _LookupPageMaterialSkin extends _LookupPageSkin {
  const _LookupPageMaterialSkin();

  /// M3E 页头不随搜索收起。
  @override
  Widget searchHeader({
    required bool searching,
    required Widget Function(bool collapsed) build,
  }) => build(false);

  /// 持焦时 spring 微放大 + level2 投影（[_SearchFocusLift]）；墨水屏不套。
  @override
  Widget searchFieldFrame({
    required bool eink,
    required bool focused,
    required Widget child,
  }) => _SearchFocusLift(enabled: !eink, focused: focused, child: child);

  /// SearchBar 尾部一枚 tonal 圆钮直达词典管理（导入 / 排序 / 启用）。
  @override
  List<Widget> searchBarManageButton(Widget Function() build) => <Widget>[
    build(),
  ];

  @override
  Widget searchCancel({
    required bool searching,
    required Widget Function() build,
  }) => const SizedBox.shrink();

  @override
  IconData? idlePlaceholderIcon({required bool eink}) =>
      eink ? FushiIcons.manageSearch : null;

  @override
  List<Widget> headerManageActions({required VoidCallback onTap}) =>
      const <Widget>[];

  @override
  double sectionTitleInset(BuildContext context, FushiDesignTokens tokens) =>
      tokens.spacing.gap / 2;

  @override
  TextStyle? sectionTitleStyle(
    BuildContext context,
    FushiDesignTokens tokens,
  ) => tokens.type.sectionLabel;

  @override
  BorderRadius resultCardRadius(BuildContext context) =>
      const BorderRadius.all(Radius.circular(_kResultCardRadiusMd3));
}

final class _LookupPageAppleSkin extends _LookupPageSkin {
  const _LookupPageAppleSkin();

  /// 搜索中折叠大标题，把高度让给建议与结果（iOS UISearchController 搜索态隐藏导航栏
  /// 大标题的同款）。
  @override
  Widget searchHeader({
    required bool searching,
    required Widget Function(bool collapsed) build,
  }) => build(searching);

  @override
  Widget searchFieldFrame({
    required bool eink,
    required bool focused,
    required Widget child,
  }) => child;

  /// iOS 搜索栏右侧只留「取消」，词典管理在页头动作里（[headerManageActions]）。
  @override
  List<Widget> searchBarManageButton(Widget Function() build) =>
      const <Widget>[];

  /// iOS 搜索栏的「取消」：搜索中才滑出，点了退出搜索。
  @override
  Widget searchCancel({
    required bool searching,
    required Widget Function() build,
  }) => searching ? build() : const SizedBox.shrink();

  @override
  IconData? idlePlaceholderIcon({required bool eink}) => CupertinoIcons.search;

  @override
  List<Widget> headerManageActions({required VoidCallback onTap}) => <Widget>[
    FushiIconButton(
      key: const ValueKey<String>('home-dictionary-manage'),
      tooltip: t.dictionaries,
      icon: CupertinoIcons.book,
      onTap: onTap,
    ),
  ];

  @override
  double sectionTitleInset(BuildContext context, FushiDesignTokens tokens) =>
      FushiAppleMetrics.of(context).rowHorizontal;

  @override
  TextStyle? sectionTitleStyle(
    BuildContext context,
    FushiDesignTokens tokens,
  ) => settingsAppleSectionTitleStyle(context);

  /// 与全 app 分组容器同一圆角 token（FushiAppleMetrics.groupRadius，经
  /// fushiCardBorderRadius）。
  @override
  BorderRadius resultCardRadius(BuildContext context) =>
      fushiCardBorderRadius(context);
}

/// 宽屏查词 / 翻阅两层之一：始终挂着，看不见时透明、不收指针 / 焦点 / 读屏、停掉动画。
class _DictionaryModeLayer extends StatelessWidget {
  const _DictionaryModeLayer({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !visible,
        child: ExcludeFocus(
          excluding: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            // 淡化本身的动画在外层（TickerMode 只停层内的动画，不然淡出会冻住）。
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: fushiMotionDuration(context, FushiMotion.medium),
              curve: FushiMotion.standard,
              child: TickerMode(enabled: visible, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// 翻阅阅读区的正文表面（[DictBrowseArticleSurface] 的实现）：一个整条阅读呈现的
/// [DictionaryPopupWebView]，划词 / 链接退路走本页的查词弹窗栈（根 Overlay，BUG-3685 的
/// 路由跟随照旧），制卡 / 收藏 / 高级制卡与查词结果区同一套回调（spec §6.1「制卡走现有
/// onMineEntry 字段链」）。阅读区是本页正文的一部分：焦点归属与本页相同（本页登记在
/// native_surface_focus_guard 的非持焦宿主里，BUG-5695），不另立焦点所有者。
class _DictBrowseArticleSurface implements DictBrowseArticleSurface {
  _DictBrowseArticleSurface(this._page);

  final _HomeDictionaryPageState _page;
  final GlobalKey<DictionaryPopupWebViewState> _webViewKey =
      GlobalKey<DictionaryPopupWebViewState>(debugLabel: 'dict-browse-article');

  Rect _screenRect(Rect local) {
    if (local == Rect.zero) return Rect.zero;
    return popupWordScreenRect(
      webViewKey: _webViewKey,
      localRect: local,
      fallback: local,
    );
  }

  void _push(
    String text,
    Rect localRect,
    List<FushiRubySpan> rubySpans,
    String contextSentence,
  ) => unawaited(
    _page._pushNestedPopup(
      text,
      _screenRect(localRect),
      reuseWarmSlot: true,
      rubySpans: rubySpans,
      contextSentence: contextSentence,
      verticalWriting:
          _webViewKey.currentState?.takeSelectionVertical() ?? false,
    ),
  );

  @override
  void lookupLinkText(String text, Rect localRect) =>
      _push(text, localRect, const <FushiRubySpan>[], '');

  @override
  void scrollToAnchor(String anchor) =>
      _webViewKey.currentState?.scrollArticleToAnchor(anchor);

  @override
  Future<void> mineFirstVisibleEntry() async {
    await _webViewKey.currentState?.mineFirstVisibleEntry();
  }

  @override
  Widget build({
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
    ValueChanged<int>? onSwipe,
  }) {
    final _HomeDictionaryPageState page = _page;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => page._syncPopupOverlay(),
    );
    // 与查词结果区同一做法（BUG-054）：WebView 整块在中和器下渲染（净缩放 = 1），否则被
    // 全局「界面大小」的 FittedBox 拉糊（DictionaryPopupWebView 对此有断言）。
    return FushiAppUiScaleNeutralizer(
      child: DictionaryPopupWebView(
        key: _webViewKey,
        result: result,
        article: article,
        host: AppPopupBridgeHost(
          // 阅读区是页面正文、不是弹窗：不登记弹窗快捷键（同查词结果区）。
          shortcutRouting: DictionaryPopupShortcutRouting.none,
          selection: PopupSelectionBridge(
            onTextSelected:
                (
                  String text,
                  Rect localRect,
                  List<FushiRubySpan> rubySpans,
                  String contextSentence,
                ) => _push(text, localRect, rubySpans, contextSentence),
            onLinkClick: lookupLinkText,
          ),
          mining: PopupMiningBridge(
            settlement: null,
            deckChoice: true,
            onMineEntry: page.onMineEntry,
            // 阅读区的制卡没有随查词变化的宿主输入（例句由页面随字段送来）。
            createSubmission: null,
            prepareFields: null,
            onLookupMined: null,
            onUpdateEntry: page.onUpdateEntry,
            onDuplicateCheck: page.checkDuplicate,
            onOverwriteTargetNoteId: page.findOverwriteTargetNote,
            onMinedCardAction:
                (Map<String, String> fields, {bool openChooser = false}) =>
                    page.onMinedCardAction(fields, openChooser: openChooser),
            onQueueOverwrite: page.onQueueOverwrite,
            onOpenInAnki: page.onOpenInAnki,
            onOpenAdvancedMining: page._articleMiningOpener(_webViewKey),
          ),
          favorites: PopupFavoriteBridge(
            onFavoriteEntry: (Map<String, String> fields) =>
                page.onFavoriteEntry(fields),
            onFavoriteCheck: page.onFavoriteCheck,
          ),
          sentences: null,
          crossAppAudio: null,
          input: null,
          reading: PopupArticleBridge(
            onEntryLink: onEntryLink,
            onArticleSwipe: onSwipe,
          ),
          browse: null,
          layout: PopupLayoutBridge(
            onTapOutside: null,
            onScrolledToBottom: null,
            forwardScrollToHost: false,
            onTopPullReleased: null,
            onSideSwipeReleased: null,
            onRendered: onRendered,
            onContentMetrics: null,
            onRenderError: null,
          ),
        ),
        // 阅读区填满一块固定大区域：Windows WebView2 渲染完补一次表面 nudge（TODO-1152）。
        nudgeSurfaceOnRender: true,
      ),
    );
  }
}

/// 把页面最外层算出的宽 / 窄判据交给页面 State：变化（以及首次挂载）时在生命周期方法里
/// 回调一次，不在 LayoutBuilder 的 builder 里改页面状态。纯布局辅助，与设计系统无关。
class _WideLayoutWatcher extends StatefulWidget {
  const _WideLayoutWatcher({
    required this.wide,
    required this.onChanged,
    required this.child,
  });

  final bool wide;
  final void Function(bool wide, {required bool initial}) onChanged;
  final Widget child;

  @override
  State<_WideLayoutWatcher> createState() => _WideLayoutWatcherState();
}

class _WideLayoutWatcherState extends State<_WideLayoutWatcher> {
  @override
  void initState() {
    super.initState();
    widget.onChanged(widget.wide, initial: true);
  }

  @override
  void didUpdateWidget(_WideLayoutWatcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wide != widget.wide) {
      widget.onChanged(widget.wide, initial: false);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
