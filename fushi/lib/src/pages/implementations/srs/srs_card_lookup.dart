/// 复习卡面查词：卡面上点词 / 悬停取词 → 与阅读器、视频页同一个查词弹窗，弹窗里的释义
/// 继续点词一层层嵌套查下去。
///
/// - 弹窗、嵌套、制卡、收藏、自动发音全部复用 [DictionaryPageMixin] +
///   [DictionaryPopupController]（与 texthooker / 悬浮歌词 / 首页词典同一套弹窗引擎）；
///   弹窗里制卡走用户当前的制卡目标（可能就是 Fushi 复习本身）。
/// - 宿主 [SrsCardLookupHost] 把弹窗栈挂进根 Overlay（与 texthooker 同法：整棵浮层中和
///   到净缩放 1，点词得到的全局矩形与浮层同一坐标系）。
/// - 卡面上的取词表面（WebView 卡面、原生绘制的词条 / 例句）经 [SrsCardLookupScope]
///   拿到 [SrsCardLookupController] 并登记为 [SrsCardLookupSurface]：弹窗打开时整屏
///   dismiss barrier 盖住卡面，barrier 上的点按 / 悬停由控制器按坐标转回对应表面，
///   于是「弹窗开着时点卡面上的下一个词」直接换词，不必先关再点。
/// - 交互设置与阅读器同源：点按查词（`highlight_on_tap`）、悬停即查词
///   （`hover_auto_lookup`，另外按住 Shift 悬停恒可查）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/lookup/lookup_popup_pop_scope.dart';
import 'package:fushi/src/utils/fushi_touch_tracker_js.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiNoteHandle;
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionarySearchResult, FushiRubySpan, shiftRubySpans;
import 'package:fushi_engine/sync/immersion_mine_payload.dart'
    show ImmersionMinePayload;

import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart'
    show FavoriteLookupContext;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/lookup/sentence_extraction.dart';
import 'package:fushi/src/lookup/source_lookup_sentence.dart'
    show withFallbackMiningSentence;
import 'package:fushi/src/media/video/subtitle_transcript_text.dart'
    show subtitleTranscriptLookupSpan;
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningSentenceSection, AdvancedMiningSubmission;
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart'
    show SurfaceShortcutHit, resolveDictionaryPopupInputToken;
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/popup_body_static_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_realm.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, MinePopupResult, OpenAdvancedMiningCallback;
import 'package:fushi/src/reader/reader_host_hover_lookup.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart'
    show ReaderSelectionScripts;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/shortcuts/shortcut_surface.dart' show ShortcutSurface;
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/focus/webview_hover_presence.dart'
    show kResetHoverAnchorJs;
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 卡面取词的交互设置（与阅读器同源）。
typedef SrsCardLookupSettings = ({bool tap, bool hoverAuto});

/// 生产设置：阅读器的「点按查词」与「悬停即查词」。偏好层没就绪（极早期 / 测试）时
/// 按默认值（点按查词开、悬停即查词关）。
SrsCardLookupSettings srsCardLookupSettingsFromReader() {
  try {
    return (
      tap: ReaderFushiSource.instance.highlightOnTap,
      hoverAuto: ReaderFushiSource.instance.hoverAutoLookup,
    );
  } on Exception catch (_) {
    return (tap: true, hoverAuto: false);
  }
}

/// 一次查词请求（来自某个取词表面）。
@immutable
class SrsCardLookupRequest {
  const SrsCardLookupRequest({
    required this.term,
    required this.anchor,
    this.sentence = '',
    this.fromHover = false,
    this.origin,
    this.onMatched,
    this.rubySpans = const <FushiRubySpan>[],
  });

  /// 查询串（命中字起到段尾，引擎按最长匹配回报命中长度）。
  final String term;

  /// [term] 上来源自带的振假名（卡面 / 网页的 `<ruby>`、原生卡面的结构化 ruby），引擎
  /// 据此让读音吻合的同长度候选排前。
  final List<FushiRubySpan> rubySpans;

  /// 被点文字的全局矩形（弹窗据此避让、绝不盖住被查词）。
  final Rect anchor;

  /// 被查词所在的那句话：弹窗里制卡时 JS 没带例句就用它兜底。
  final String sentence;
  final bool fromHover;

  /// 发起查词的表面（弹窗关闭 / 换词时其它表面据此清掉自己的选区高亮）。
  final SrsCardLookupSurface? origin;

  /// 查到结果后回报命中字数（WebView 卡面与原生文字区都据此在卡面上高亮被查词）。
  final void Function(int matchedChars)? onMatched;
}

/// 卡面上的一块取词表面（WebView 卡面 / 原生文字区）。
abstract interface class SrsCardLookupSurface {
  /// 全局坐标 [globalPosition] 落在本表面上时在该处取词并返回 true；不在本表面上返回
  /// false。dismiss barrier 盖住卡面时，点按 / 悬停经这里转回卡面。
  bool lookupAt(Offset globalPosition, {required bool fromHover});

  /// 弹窗栈开 / 关（[origin] 是这次查词的发起表面）：表面据此清选区、更新页内门控。
  void onLookupStateChanged({
    required bool open,
    required SrsCardLookupSurface? origin,
  });
}

/// 能给本次查词的制卡提供媒体素材的取词表面（app 内浏览器里扩展的网页视频查词：当前解码帧 +
/// 字幕时间窗 + 可裁原始流，与浏览器扩展「立即出卡」同一份素材）。
///
/// 表面只**提供素材**，不制卡：落卡仓库与结局呈现归查词宿主（本机制卡链 + 与纯文本制卡同一
/// 个呈现口，见 `DictionaryPageMixin.mineEntryWithImmersionPayload`）。查词宿主制卡时先问本次
/// 查词的**发起表面**（嵌套层也算在这次查词里）；没实现本接口的表面（复习卡面、网页正文取词）
/// 照常走纯文本制卡。
abstract interface class SrsCardLookupMediaSource {
  /// 本次制卡的沉浸素材。[fields] 已补过例句兜底；[documentTitle] / [sourceUrl] 是宿主的卡片
  /// 来源（无痕标签页为 null）。返回 null = 此刻没有素材可带（普通网页、页面没回应），宿主改走
  /// 纯文本制卡；返回的载荷不带媒体（[ImmersionMinePayload.isImmersion] 为 false：视频字幕行
  /// 但画面受保护）时也走纯文本，并按 [ImmersionMinePayload.fromVideoCue] 标明这句本来有原声。
  Future<ImmersionMinePayload?> miningMediaPayload(
    Map<String, String> fields, {
    required String? documentTitle,
    required String? sourceUrl,
  });
}

/// 查词结果的数据源（测试注入；生产走 [DictionaryLookupService.lookup]）。
typedef SrsCardLookupSearch =
    Future<DictionarySearchResult> Function(String term, int maximumTerms);

/// 卡面查词宿主的「高级制卡」语境：查词所在那句（空串 = 没有语境）。
FavoriteLookupContext? srsLookupMiningContext(String sentence) =>
    sentence.isEmpty ? null : FavoriteLookupContext(sentence: sentence);

/// 卡面查词的数据源覆写点：null（生产）= 本机词典。widget 测试覆写成假词典。
final Provider<SrsCardLookupSearch?> srsCardLookupSearchProvider =
    Provider<SrsCardLookupSearch?>((Ref ref) => null);

/// 卡面查词的控制器：页面持有，宿主 [SrsCardLookupHost] 接上弹窗栈，各取词表面经
/// [SrsCardLookupScope] 找到它。
class SrsCardLookupController extends ChangeNotifier {
  SrsCardLookupController({SrsCardLookupSettings Function()? settings})
    : _settings = settings ?? srsCardLookupSettingsFromReader;

  final SrsCardLookupSettings Function() _settings;
  final List<SrsCardLookupSurface> _surfaces = <SrsCardLookupSurface>[];
  _SrsCardLookupHostState? _host;
  bool _open = false;
  SrsCardLookupSurface? _origin;
  final ReaderHostHoverLookupGate _barrierHover = ReaderHostHoverLookupGate();

  /// 当前交互设置（每次取词现读，设置页改了立即跟随）。
  SrsCardLookupSettings get settings => _settings();

  /// 查词弹窗（或搜索期占位）是否在屏上。打开期间复习页的空格 / Enter / 数字键
  /// 不翻面、不评分。
  bool get isOpen => _open;

  /// 栈里可见弹窗层数（测试观察嵌套用）。
  @visibleForTesting
  int get debugVisibleDepth => _host?._visibleDepth ?? 0;

  /// 最近一次查词的查询串（测试观察用）。
  @visibleForTesting
  List<String> get debugQueries =>
      List<String>.unmodifiable(_host?._queries ?? const <String>[]);

  void register(SrsCardLookupSurface surface) {
    if (!_surfaces.contains(surface)) _surfaces.add(surface);
  }

  void unregister(SrsCardLookupSurface surface) {
    _surfaces.remove(surface);
    if (identical(_origin, surface)) _origin = null;
  }

  /// [surface] 的正文 WebView 新建 / 重建（`onWebViewCreated`）。它正是本次查词的
  /// 发起表面时，让弹窗栈把静态硬件层挪到新 WebView 上（见 [PopupBodyStaticLayerGate]）。
  void bodyWebViewChanged(SrsCardLookupSurface surface) {
    if (!identical(surface, _origin)) return;
    _host?._popup.bodyStaticLayer.bodyChanged();
  }

  /// 本次查词发起表面的正文 WebView viewId：表面实现了 [PopupBodyWebViewProvider]
  /// （复习卡面 / 浏览器标签页）才有，原生文字区 / 扩展浮窗为 null。
  Object? _originBodyWebViewId() {
    final SrsCardLookupSurface? origin = _origin;
    if (origin case final PopupBodyWebViewProvider provider) {
      return provider.popupBodyWebViewId;
    }
    return null;
  }

  /// 从某个表面发起一次顶层查词（换掉整栈）。宿主没挂上时 no-op。
  void lookup(SrsCardLookupRequest request) {
    final _SrsCardLookupHostState? host = _host;
    if (host == null || request.term.trim().isEmpty) return;
    _origin = request.origin;
    for (final SrsCardLookupSurface s in List<SrsCardLookupSurface>.of(
      _surfaces,
    )) {
      if (!identical(s, request.origin)) {
        s.onLookupStateChanged(open: true, origin: request.origin);
      }
    }
    host._present(request);
  }

  /// 在弹窗栈之上再压一层（弹窗释义里点词的嵌套查词入口，测试也走它）。
  Future<int> pushNested(String query, Rect selectionRect) =>
      _host?._pushNested(query, selectionRect, const <FushiRubySpan>[]) ??
      Future<int>.value(0);

  /// 关掉最上面一层；没有可见弹窗返回 false。
  bool closeTop() => _host?._closeTop() ?? false;

  /// 关掉整栈。
  void closeAll() => _host?._closeAll();

  /// 把 [globalPosition] 交给落点所在的取词表面（barrier 转发用）。
  bool lookupAt(Offset globalPosition, {required bool fromHover}) {
    for (final SrsCardLookupSurface s in List<SrsCardLookupSurface>.of(
      _surfaces,
    )) {
      if (s.lookupAt(globalPosition, fromHover: fromHover)) return true;
    }
    return false;
  }

  void _setOpen(bool open) {
    if (open == _open) return;
    _open = open;
    if (!open) _barrierHover.reset();
    for (final SrsCardLookupSurface s in List<SrsCardLookupSurface>.of(
      _surfaces,
    )) {
      s.onLookupStateChanged(open: open, origin: _origin);
    }
    notifyListeners();
  }

  /// 弹窗打开时页面的按键闸：Esc 与 [dismiss] 为 true 的键关一层；会翻面 / 评分 / 换卡的键
  /// 一律吞掉（不落到复习 / 浏览动作上）；其它键照常。弹窗没开时返回 null（页面照常处理）。
  ///
  /// [dismiss]：页面按快捷键注册表判定这个键是不是「关闭词典」/「返回上一级」（用户改过的键、
  /// 自绑的键都算，反馈 wJmcCQBVn1）；本控制器不认注册表，只认写死的 Esc 兜底。
  KeyEventResult? guardKey(KeyEvent event, {bool dismiss = false}) {
    if (!_open) return null;
    final LogicalKeyboardKey key = event.logicalKey;
    if (dismiss || key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) closeTop();
      return KeyEventResult.handled;
    }
    if (srsLookupSwallowedKeys.contains(key)) return KeyEventResult.handled;
    return null;
  }

  /// 卡面 WebView 键盘桥回传的 token 在弹窗打开时的处置：返回 true = 已消费（页面
  /// 不再按复习 / 浏览动作处理）。`Escape` 与 [dismiss] 为 true 的 token 关一层（[dismiss] 同
  /// [guardKey]）。
  bool guardBridgeToken(String token, {bool dismiss = false}) {
    if (!_open) return false;
    if (dismiss || token == 'Escape') closeTop();
    return true;
  }
}

/// 弹窗打开期间吞掉的键（翻面 / 评分 / 换卡）。
final Set<LogicalKeyboardKey> srsLookupSwallowedKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.space,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.numpad1,
  LogicalKeyboardKey.numpad2,
  LogicalKeyboardKey.numpad3,
  LogicalKeyboardKey.numpad4,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
};

/// 把 [SrsCardLookupController] 交给卡面里的取词表面。[controller] 为 null = 这棵子树
/// 不取词（例如正面预热在 Offstage 里的释义 WebView）。
class SrsCardLookupScope extends InheritedWidget {
  const SrsCardLookupScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final SrsCardLookupController? controller;

  static SrsCardLookupController? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<SrsCardLookupScope>()
      ?.controller;

  @override
  bool updateShouldNotify(SrsCardLookupScope oldWidget) =>
      !identical(oldWidget.controller, controller);
}

/// 查词宿主上制卡时的外部来源：页面标题 + 网址（app 内浏览器的当前网页）。
///
/// 用通用记录类型而不是浏览器的来源类，宿主层不依赖 web_browser 层。
typedef SrsCardLookupCardSource = ({String title, Uri url});

/// 卡面查词宿主：给 [child] 提供 [SrsCardLookupScope]，把弹窗栈挂进根 Overlay。
class SrsCardLookupHost extends ConsumerStatefulWidget {
  const SrsCardLookupHost({
    super.key,
    required this.controller,
    required this.lookupEventSource,
    required this.child,
    this.onClosed,
    this.cardSource,
    this.inputSurface = ShortcutSurface.appRoot,
    this.forwardedActions = const <ShortcutAction>{ShortcutAction.globalBack},
    this.pageOwnsBack = false,
  });

  final SrsCardLookupController controller;

  /// 页面自己有返回阶梯、且已把「先关查词弹窗」排在最前（app 内浏览器）：宿主不再拦返回，
  /// 免得一次退两级。默认由宿主拦（[LookupPopupPopScope]）。
  final bool pageOwnsBack;

  /// 这块卡面上的查词记成哪个来源（spec 2026-12-11「实现契约 B」）：复习页 = [SrsLookupSource.srsReview]
  /// （训练按泄漏规则只取作答之后的），卡片浏览预览与 app 内浏览器 = [SrsLookupSource.other]。
  final SrsLookupSource lookupEventSource;
  final Widget child;

  /// 整栈关掉之后（页面据此经 PageFocusOwnership 回收焦点）。
  final VoidCallback? onClosed;

  /// 弹窗里制卡时的卡片来源，制卡那一刻现取（标签页可能已导航）。返回 null = 不带来源
  /// （如无痕标签页）。不传（复习卡面）时制卡与以前完全一样。
  final SrsCardLookupCardSource? Function()? cardSource;

  /// 查词弹窗持焦或鼠标侧键落在弹窗 / barrier 上时的解析界面。
  /// 复习页传 [ShortcutSurface.srsReview]，其余调用方默认 [ShortcutSurface.appRoot]
  /// （含弹窗覆盖层与 universal `globalBack`）。
  final ShortcutSurface? inputSurface;

  /// 弹窗持焦 / 弹窗表面鼠标键需要交回宿主逐层关闭的动作集合。
  final Set<ShortcutAction> forwardedActions;

  @override
  ConsumerState<SrsCardLookupHost> createState() => _SrsCardLookupHostState();
}

/// 一次制卡从复习页读走的东西：被查那句、查词出自的那张卡。
typedef _SrsMiningInputs = ({
  String sentence,
  SrsCardLookupSurface? origin,
  String? documentTitle,
  String? sourceUrl,
});

class _SrsCardLookupHostState extends ConsumerState<SrsCardLookupHost>
    with DictionaryPageMixin, StateResourceScope<SrsCardLookupHost> {
  late final AppModel _appModel = ref.read(appProvider);
  late final DictionaryPopupController _popup = DictionaryPopupController(
    lowMemory: false,
    onLookupStackDepthChanged: recordLookupStackDepth,
    lookupSource: widget.lookupEventSource,
  );

  OverlayEntry? _overlayEntry;
  bool _overlayRebuildScheduled = false;
  bool _routeCurrent = true;

  /// 当前顶层查词所在的那句（弹窗里制卡的例句兜底）。
  String _sentence = '';

  /// 当前顶层查词的锚点：barrier 上再点同一个词 = 只关弹窗（与阅读器再点同词取消一致）。
  Rect? _topAnchor;
  final List<String> _queries = <String>[];

  @override
  AppModel get mixinAppModel => _appModel;

  /// SRS 卡片查词不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  /// 卡片查词不按住卡片音频（只是叠在复习页上的弹窗），没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  @override
  ThemeData get mixinTheme => Theme.of(context);

  @override
  String get lookupDiagHost => 'srs';

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => widget.inputSurface;

  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions =>
      widget.forwardedActions;

  @override
  bool onDictionaryPopupInputToken(String token) {
    final ShortcutSurface? surface = dictionaryPopupInputSurface;
    if (surface == null) return false;
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: _appModel.shortcutRegistry,
      token: token,
      surface: surface,
    );
    if (hit == null) return false;
    if (hit.ranOnPopup) return true;
    if (!dictionaryPopupForwardedActions.contains(hit.action)) return false;
    return _closeTop();
  }

  @override
  Future<DictionarySearchResult> searchPopupDictionary({
    required String term,
    required int maximumTerms,
    List<FushiRubySpan> rubySpans = const <FushiRubySpan>[],
  }) {
    final SrsCardLookupSearch? search = ref.read(srsCardLookupSearchProvider);
    if (search != null) return search(term, maximumTerms);
    return super.searchPopupDictionary(
      term: term,
      maximumTerms: maximumTerms,
      rubySpans: rubySpans,
    );
  }

  @override
  String? get miningDocumentTitle {
    final String? title = widget.cardSource?.call()?.title.trim();
    return title == null || title.isEmpty ? null : title;
  }

  @override
  String? get miningSourceUrl => widget.cardSource?.call()?.url.toString();

  @override
  Future<MinePopupResult> onMineEntry(Map<String, String> fields) async {
    final _SrsMiningInputs inputs = _miningInputsOf(fields);
    final Map<String, String> withSentence = withFallbackMiningSentence(
      fields,
      inputs.sentence,
    );
    if (inputs.origin case final SrsCardLookupMediaSource source) {
      // 向页面取素材要时间（B 站 playurl 由页面取）：先给「制卡中…」即时反馈。
      showMinePendingToast(withSentence);
      final ImmersionMinePayload? payload = await source.miningMediaPayload(
        withSentence,
        documentTitle: inputs.documentTitle,
        sourceUrl: inputs.sourceUrl,
      );
      if (payload != null) {
        return payload.isImmersion
            ? mineEntryWithImmersionPayload(withSentence, payload)
            : mineTextEntry(
                withSentence,
                originalSentenceAudioMissed: payload.fromVideoCue,
              );
      }
    }
    return super.onMineEntry(withSentence);
  }

  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => super.onUpdateEntry(
    note,
    withFallbackMiningSentence(fields, _miningInputsOf(fields).sentence),
  );

  /// 高级制卡用提交那一刻冻结的；一键「+」当场取。
  _SrsMiningInputs _miningInputsOf(Map<String, String> fields) =>
      AdvancedMineFields.inputsOf<_SrsMiningInputs>(fields) ??
      _captureMiningInputs();

  _SrsMiningInputs _captureMiningInputs() => (
    sentence: _sentence,
    origin: widget.controller._origin,
    documentTitle: miningDocumentTitle,
    sourceUrl: miningSourceUrl,
  );

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  @override
  String? get popupBaseSentence => _sentence;

  /// 「高级制卡」字段预填的例句兜底：与 [onMineEntry] 同一句（[_sentence]）。不给时
  /// mixin 退回宿主级 [favoriteLookupContext]（本宿主为 null），预填里 Sentence 恒空，
  /// 而真正落卡时 [onMineEntry] 又补上了这句——预填与落卡不一致（BUG-4942）。
  /// 按表面传、不覆写宿主级 getter：收藏行为不变。
  @override
  OpenAdvancedMiningCallback? advancedMiningOpenerFor(
    GlobalKey<DictionaryPopupRealmState> webViewKey, {
    FavoriteLookupContext? Function()? lookupContext,
    AdvancedMiningSentenceSection? Function()? sentenceSection,
  }) => super.advancedMiningOpenerFor(
    webViewKey,
    lookupContext: lookupContext ?? () => srsLookupMiningContext(_sentence),
    sentenceSection: sentenceSection,
  );

  int get _visibleDepth =>
      _popup.entries.where((DictionaryPopupEntry e) => e.visible).length;

  bool get _stackOpen => _popup.hasVisiblePopup || _popup.isSearchingUi;

  @override
  void initState() {
    super.initState();
    _attachHost(widget.controller);
    attachLookupCounter(_popup);
    _popup.bodyStaticLayer.resolveBody = () =>
        widget.controller._originBodyWebViewId();
    onTeardown(
      () => _popup.bodyStaticLayer.resolveBody = null,
      slot: #resolveBody,
    );
  }

  /// 把本 State 装成 [controller] 的宿主；退场 / 换 controller 时只在它还指着本
  /// State 时摘掉（槽位重登记会先撤上一条）。
  void _attachHost(SrsCardLookupController controller) {
    controller._host = this;
    onTeardown(() {
      if (identical(controller._host, this)) controller._host = null;
    }, slot: #host);
  }

  @override
  void didUpdateWidget(SrsCardLookupHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _attachHost(widget.controller);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 本页之上压了别的路由（编辑页 / 浏览 / 来源跳转 / 对话框）：弹窗栈挂在根 Overlay，
    // 不收起会盖在新路由上面。
    //
    // 例外：查词会话自己弹的对话框（高级制卡 / 制卡动作 / 笔记查看……都经
    // [runWithLookupPopupHidden]）也是压在本页之上的路由，但它属于这次查词——弹窗只停靠、
    // 不关栈。关栈会触发 [SrsCardLookupHost.onClosed]（浏览器里 = 扩展续播视频），且
    // 对话框确认时要回点的那层弹窗已被关掉（BUG-4942：点「高级制卡」视频自己播起来）。
    final bool current = ModalRoute.of(context)?.isCurrent ?? true;
    if (current != _routeCurrent) {
      _routeCurrent = current;
      if (!current && _stackOpen && !lookupPopupHiddenByDialog) {
        schedulePostFrame((_) {
          if (mounted && !lookupPopupHiddenByDialog) _closeAll();
        });
      }
      _scheduleOverlayRebuild();
    }
  }

  @override
  void dispose() {
    final OverlayEntry? entry = _overlayEntry;
    if (entry != null) {
      if (entry.mounted) entry.remove();
      entry.dispose();
      _overlayEntry = null;
    }
    widget.controller._setOpen(false);
    _popup.dispose();
    super.dispose();
  }

  /// 弹窗栈的每次变化都经 mixin 的 setState：顺带同步「是否打开」并重建浮层。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _afterStackChange();
  }

  void _afterStackChange() {
    final bool open = _stackOpen;
    final bool wasOpen = widget.controller.isOpen;
    widget.controller._setOpen(open);
    if (wasOpen && !open) {
      _topAnchor = null;
      widget.onClosed?.call();
    }
    _scheduleOverlayRebuild();
  }

  void _present(SrsCardLookupRequest request) {
    _popup.lowMemory = _appModel.prefsRepo.lowMemoryMode;
    _popup.seedWarmSlot();
    _sentence = request.sentence;
    _topAnchor = request.anchor;
    _queries.add(request.term.trim());
    unawaited(() async {
      final int matched = await pushNestedPopup(
        query: request.term,
        selectionRect: request.anchor,
        controller: _popup,
        replaceStack: true,
        reuseWarmSlot: true,
        autoRead: !request.fromHover,
        rubySpans: request.rubySpans,
      );
      if (mounted && matched > 0) request.onMatched?.call(matched);
    }());
  }

  /// [contextSentence]（释义里被点处那一句）只给「复制当前句」和目录标记用；制卡例句仍
  /// 取自卡片本身（[onMineEntry]）。
  Future<int> _pushNested(
    String query,
    Rect selectionRect,
    List<FushiRubySpan> rubySpans, [
    String contextSentence = '',
  ]) {
    _queries.add(query.trim());
    return pushNestedPopup(
      query: query,
      selectionRect: selectionRect,
      controller: _popup,
      rubySpans: rubySpans,
      contextSentence: contextSentence,
    );
  }

  int get _topVisibleIndex {
    final int i = _popup.lastVisibleIndex;
    return i < 0 ? 0 : i;
  }

  bool _closeTop() {
    if (!_stackOpen) return false;
    popNestedPopupAt(_topVisibleIndex, _popup);
    return true;
  }

  void _closeAll() {
    if (!_stackOpen) return;
    popNestedPopupAt(0, _popup);
  }

  /// barrier 上的点按：先关整栈；点在卡面的另一个词上则直接换查那个词（点回同一个词
  /// 只关弹窗）。
  void _onBarrierTap(Offset global) {
    final Rect? anchor = _topAnchor;
    _closeAll();
    if (anchor != null && anchor.inflate(2).contains(global)) return;
    if (!widget.controller.settings.tap) return;
    widget.controller.lookupAt(global, fromHover: false);
  }

  /// barrier 盖住卡面后，悬停查词只剩这里（与阅读器 BUG-861 同理）。
  void _onBarrierHover(PointerHoverEvent event) {
    final SrsCardLookupSettings s = widget.controller.settings;
    if (!widget.controller._barrierHover.shouldLookup(
      event.position,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      hoverAutoLookup: s.hoverAuto,
    )) {
      return;
    }
    final Rect? anchor = _topAnchor;
    if (anchor != null && anchor.inflate(2).contains(event.position)) return;
    widget.controller.lookupAt(event.position, fromHover: true);
  }

  void _scheduleOverlayRebuild() {
    if (_overlayRebuildScheduled) return;
    _overlayRebuildScheduled = true;
    schedulePostFrame((_) {
      _overlayRebuildScheduled = false;
      _syncOverlay();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncOverlay() {
    if (!mounted) return;
    if (_popup.entries.isEmpty && !_popup.isSearchingUi) {
      final OverlayEntry? entry = _overlayEntry;
      if (entry != null) {
        if (entry.mounted) entry.remove();
        entry.dispose();
        _overlayEntry = null;
      }
      return;
    }
    final OverlayEntry? existing = _overlayEntry;
    if (existing != null) {
      existing.markNeedsBuild();
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final OverlayEntry entry = OverlayEntry(builder: _buildOverlay);
    _overlayEntry = entry;
    overlay.insert(entry);
  }

  Widget _buildOverlay(BuildContext overlayContext) {
    // 本页被别的路由盖住时整棵浮层卸掉（不然盖在新路由上面）——但查词会话自己的对话框
    // （高级制卡等，[runWithLookupPopupHidden]）例外：弹窗只停靠屏外，webview 必须活着，
    // 对话框确认时还要回点那层弹窗的「+」。卸掉它 = 回点时 State 已释放，制卡报
    // 「查词弹窗已经关掉了」（反馈 F-B3nyup5x）。
    if (!mounted || (!_routeCurrent && !lookupPopupHiddenByDialog)) {
      return const SizedBox.shrink();
    }
    return LookupOverlayNavigator(
      child: FushiAppUiScaleNeutralizer(
        child: Theme(
          data: _appModel.overrideDictionaryTheme ?? Theme.of(overlayContext),
          child: Builder(
            builder: (BuildContext context) {
              if (!mounted) return const SizedBox.shrink();
              return Stack(
                clipBehavior: Clip.none,
                children: _buildPopups(context),
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _buildPopups(BuildContext context) {
    final Size screen = MediaQuery.sizeOf(context);
    return <Widget>[
      if (shouldShowLookupDismissBarrier(
        hasVisiblePopup: _popup.hasVisiblePopup,
        isSearching: _popup.isSearchingUi,
        hiddenByDialog: lookupPopupHiddenByDialog,
      ))
        Positioned.fill(
          child: LookupDismissBarrier(
            key: const ValueKey<String>('srs-lookup-barrier'),
            onTapDismiss: _onBarrierTap,
            onSwipeDismiss: () => _closeTop(),
            swipeEnabled: ReaderFushiSource.instance.enableSwipeToClose,
            touchSwipeEnabled:
                ReaderFushiSource.instance.enableTouchSwipeToClose,
            sensitivity: ReaderFushiSource.instance.dismissSwipeSensitivity,
            shortcutSurface: dictionaryPopupInputSurface,
            onPointerHover: _onBarrierHover,
            onNonPrimaryButtonDown: onDismissBarrierNonPrimaryButton,
          ),
        ),
      if (_popup.isSearchingUi && _popup.pendingRect != null)
        buildPopupLoadingPlaceholder(
          rect: _popup.pendingRect!,
          screen: screen,
          controller: _popup,
        ),
      for (int i = 0; i < _popup.entries.length; i++)
        buildNestedPopupLayer(
          index: i,
          screen: screen,
          controller: _popup,
          // 弹窗释义里点词 → 再压一层（嵌套查词，与阅读器 / 视频页同一入口）。
          onPush: _pushNested,
          onPop: (int index) => popNestedPopupAt(index, _popup),
        ),
      ...buildParkedRealmLayers(screen: screen, controller: _popup),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return SrsCardLookupScope(
      controller: widget.controller,
      child: widget.pageOwnsBack
          ? widget.child
          : LookupPopupPopScope(
              popup: widget.controller,
              isOpen: () => widget.controller.isOpen,
              closeTop: _closeTop,
              child: widget.child,
            ),
    );
  }
}

/// ------------------------------------------------------------------ WebView 卡面

/// 页内点按位移门（CSS 像素）：越过即「拖动」，不算点按（拖动滚动不误触）。
const int kSrsCardTapSlop = 12;

/// 页内长按时长（毫秒），与 Flutter 的 [kLongPressTimeout] 一致。
const int kSrsCardLongPressMs = 500;

/// 页内双击：两次点按的最长间隔（毫秒）与最远距离（CSS 像素），与 Flutter 的
/// [kDoubleTapTimeout] / [kDoubleTapSlop] 一致。
const int kSrsCardDoubleTapMs = 300;
const int kSrsCardDoubleTapSlop = 100;

/// 卡面 WebView 的指针脚本：取词 + 卡面手势（依赖 `window.fushiSelection`，即阅读器同一份
/// 选区脚本 [ReaderSelectionScripts.source]）。一条指针流水线、一个归属判定，不另挂第二套
/// 监听抢同一次点按。
///
/// - 点按：原始 pointerup / touchend + [kSrsCardTapSlop] 位移门（拖动滚动不误触；不依赖
///   合成 click，与歌词模式 BUG-280 同理）。点在链接、按钮、表单、`onclick` /
///   `role=button`、`cursor:pointer` 的元素上不取词——卡片模板自己的点击操作（展开释义、
///   切换注音、播放按钮、点按显示翻译）照旧；拖选出非空原生选区时也不取词。
/// - 悬停：按住 Shift 或开了「悬停即查词」，鼠标越过 8px 即取词（与阅读器 JS 腿同阈值）；
///   宿主侧接管悬停的平台（macOS，BUG-2508）由 `hostHover` 关掉本腿。
/// - 门控 `window.__fushiSrsLookup = {tap, hover, hostHover, open}` 由 Dart 下发；弹窗
///   打开期间（`open`）点按交给 Flutter 的 dismiss barrier 统一处置，页内不再取词。
/// - 卡面手势（门控 `window.__fushiSrsGestures`，见 [srsCardGestureGateScript]；没下发时
///   走上面的旧路径，网页浏览器标签页共用本脚本、行为不变）：点按先分归属——可点元素归页面
///   自己，点在字上（选区脚本 `getCharacterAtPoint` / 隐藏注音）归取词，其余才是「点空白」，
///   回报 `{t:'tap'}`（复习页按分区执行）。开了双击才为等第二击推迟单击；长按只在空白、
///   只认触屏 / 触控笔；滑动只认触屏 / 触控笔、要在长按时限内起动，越过位移门时按主轴锁定，
///   该轴没绑手势、或落点所在的可滚动容器还能往这个方向滚（那是滚动）、或正在拖选时不接管；
///   接管后逐帧回报 `{t:'drag'}`、松手回报 `{t:'release'}` 带速度，期间那条轴上真的滚了
///   就回报 `{t:'cancel'}`。坐标一律是页面 CSS 像素并附视口尺寸（`vw` / `vh`），Dart 侧换算。
const String kSrsCardLookupScript =
    '''
$kFushiTouchTrackerJs
(function(){
  if (window.__fushiSrsLookupInstalled) return;
  window.__fushiSrsLookupInstalled = true;
  var T = window.__fushiTouch, tid = null;
  var SLOP = $kSrsCardTapSlop, LONG_MS = $kSrsCardLongPressMs;
  var DBL_MS = $kSrsCardDoubleTapMs, DBL_SLOP = $kSrsCardDoubleTapSlop;
  function gate(){ return window.__fushiSrsLookup || {}; }
  function gest(){
    var g = window.__fushiSrsGestures;
    return g && g.on ? g : null;
  }
  function blocked(el){
    for (var n = el; n && n.nodeType === 1 && n !== document.body &&
        n !== document.documentElement; n = n.parentElement) {
      var tag = n.tagName;
      if (tag === 'A' || tag === 'BUTTON' || tag === 'INPUT' ||
          tag === 'SELECT' || tag === 'TEXTAREA' || tag === 'SUMMARY' ||
          tag === 'LABEL' || tag === 'AUDIO' || tag === 'VIDEO') return true;
      if (n.hasAttribute('onclick') || n.getAttribute('role') === 'button' ||
          n.isContentEditable) return true;
      try {
        if (window.getComputedStyle(n).cursor === 'pointer') return true;
      } catch (e) {}
    }
    return false;
  }
  function selectAt(x, y, hover){
    if (!window.fushiSelection) return;
    var el = document.elementFromPoint(x, y);
    if (!el || blocked(el)) return;
    // 模糊中的例句翻译不取词（srs_card_translation_blur.dart）。
    if (window.__fushiSrsTranslationBlocksLookup &&
        window.__fushiSrsTranslationBlocksLookup(x, y)) return;
    window.fushiSelection.selectText(x, y, 400, hover);
  }
  function hasSelection(){
    var sel = window.getSelection ? window.getSelection() : null;
    return !!(sel && !sel.isCollapsed && String(sel).length > 0);
  }
  // 点在字上（与取词同一判据：选区脚本的逐字命中；隐藏注音点了是揭示）。
  function hitsText(x, y){
    var s = window.fushiSelection;
    if (!s) return false;
    try {
      if (s._hiddenFuriganaRubyAt && s._hiddenFuriganaRubyAt(x, y)) return true;
      return !!(s.getCharacterAtPoint && s.getCharacterAtPoint(x, y));
    } catch (e) { return false; }
  }
  // 从这些元素上起手的拖动归它们自己（输入框拖选、滑块、媒体控件）。
  function ownsDrag(el){
    for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
      var tag = n.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' ||
          tag === 'AUDIO' || tag === 'VIDEO' || n.isContentEditable) return true;
    }
    return false;
  }
  // 落点所在的可滚动容器（含页面本身）在 axis 上的滚动位置快照。
  function scrollers(el, axis){
    var out = [];
    var root = document.scrollingElement || document.documentElement;
    for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
      if (n === root || n === document.body || n === document.documentElement) continue;
      var ov = '';
      try {
        var cs = window.getComputedStyle(n);
        ov = axis === 'x' ? cs.overflowX : cs.overflowY;
      } catch (e) {}
      if (ov === 'auto' || ov === 'scroll') out.push(n);
    }
    if (root) out.push(root);
    return out;
  }
  function pos(n, axis){ return axis === 'x' ? n.scrollLeft : n.scrollTop; }
  function maxPos(n, axis){
    return axis === 'x' ? n.scrollWidth - n.clientWidth : n.scrollHeight - n.clientHeight;
  }
  // 手指沿 axis 移动 d（>0 向右 / 向下）时，有没有容器会跟着滚（内容朝反方向走）。
  function canScroll(list, axis, d){
    for (var i = 0; i < list.length; i++) {
      var n = list[i], p = pos(n, axis), m = maxPos(n, axis);
      if (m <= 1) continue;
      if (d < 0 && p < m - 1) return true;
      if (d > 0 && p > 1) return true;
    }
    return false;
  }
  function scrolled(q){
    for (var i = 0; i < q.snap.length; i++) {
      if (Math.abs(pos(q.snap[i][0], q.axis) - q.snap[i][1]) > 1) return true;
    }
    return false;
  }
  function send(o){
    o.vw = window.innerWidth; o.vh = window.innerHeight;
    var s = JSON.stringify(o);
    // 卡面里经能力网关转发（BUG-5962，手势 handler 只以秘密名字注册）；没有网关的宿主
    // （浏览器标签页）照旧直调公开名。
    var g = window.__fushiSrsGated;
    if (typeof g === 'function') { g('$kSrsGestureHandler', s); return; }
    try { window.flutter_inappwebview.callHandler('$kSrsGestureHandler', s); } catch (e) {}
  }
  function nowMs(){ return Date.now(); }
  var cur = null;      // 当前这一次按下
  var pending = null;  // 开了双击时，等第二击的第一下空白点按 {x, y, timer}
  // 第二击没成双击：补发第一下的单击。
  function flushFirst(q){
    if (!q.first) return;
    var f = q.first; q.first = null;
    send({t: 'tap', x: f.x, y: f.y});
  }
  function velocity(q){
    var s = q.samples, last = s[s.length - 1], i = 0;
    while (i < s.length - 2 && last[2] - s[i][2] > 100) i++;
    var first = s[i], dt = last[2] - first[2];
    if (dt < 1) return [0, 0];
    return [(last[0] - first[0]) * 1000 / dt, (last[1] - first[1]) * 1000 / dt];
  }
  function start(x, y, target, touch){
    var g = gest();
    cur = {sx: x, sy: y, x: x, y: y, t0: nowMs(), moved: false, drag: false,
      axis: null, snap: null, long: false, timer: null, raf: 0, el: target,
      touch: touch, first: null, samples: [[x, y, nowMs()]]};
    if (!g) return;
    if (pending) {
      var p0 = pending;
      pending = null;
      clearTimeout(p0.timer);
      if (Math.abs(x - p0.x) <= DBL_SLOP && Math.abs(y - p0.y) <= DBL_SLOP) {
        cur.first = p0;
      } else {
        // 第二下离得太远：第一下就是单击，先报出去。
        send({t: 'tap', x: p0.x, y: p0.y});
      }
    }
    if (g.longPress && touch && !blocked(target) && !hitsText(x, y)) {
      var q = cur;
      q.timer = setTimeout(function(){
        if (cur !== q || q.moved) return;
        q.long = true;
        flushFirst(q);
        send({t: 'longPress', x: q.x, y: q.y});
      }, LONG_MS);
    }
  }
  function cancelDrag(q){
    if (!q.drag) return;
    q.drag = false;
    if (q.raf) { cancelAnimationFrame(q.raf); q.raf = 0; }
    send({t: 'cancel'});
  }
  function move(x, y){
    var q = cur;
    if (!q) return;
    q.x = x; q.y = y;
    var t = nowMs();
    q.samples.push([x, y, t]);
    while (q.samples.length > 2 && t - q.samples[0][2] > 150) q.samples.shift();
    var dx = x - q.sx, dy = y - q.sy;
    if (!q.moved && (Math.abs(dx) > SLOP || Math.abs(dy) > SLOP)) {
      q.moved = true;
      if (q.timer) { clearTimeout(q.timer); q.timer = null; }
      var g = gest();
      if (g && q.touch && !q.long && t - q.t0 < LONG_MS && !ownsDrag(q.el) &&
          !hasSelection()) {
        var axis = Math.abs(dx) >= Math.abs(dy) ? 'x' : 'y';
        var list = scrollers(q.el, axis);
        if ((axis === 'x' ? g.swipeX : g.swipeY) &&
            !canScroll(list, axis, axis === 'x' ? dx : dy)) {
          q.drag = true;
          q.axis = axis;
          q.snap = list.map(function(n){ return [n, pos(n, axis)]; });
        }
      }
    }
    if (!q.drag) return;
    if (hasSelection() || scrolled(q)) { cancelDrag(q); return; }
    if (!q.raf) {
      q.raf = requestAnimationFrame(function(){
        q.raf = 0;
        if (q.drag) send({t: 'drag', dx: q.x - q.sx, dy: q.y - q.sy});
      });
    }
  }
  function end(x, y){
    var q = cur;
    cur = null;
    if (!q) return;
    if (q.timer) { clearTimeout(q.timer); q.timer = null; }
    if (q.long) return;
    var g = gest();
    if (q.drag) {
      if (q.raf) { cancelAnimationFrame(q.raf); q.raf = 0; }
      q.x = x; q.y = y;
      q.samples.push([x, y, nowMs()]);
      if (hasSelection() || scrolled(q)) { cancelDrag(q); return; }
      var v = velocity(q);
      send({t: 'release', dx: x - q.sx, dy: y - q.sy, vx: v[0], vy: v[1]});
      return;
    }
    // 这一下已归卡面上的点按开关（翻译模糊的显示 / 再模糊，window 捕获阶段先于这里）：
    // 不取词，也不当作卡面手势的点按。
    if (window.__fushiSrsTapConsumed) { flushFirst(q); return; }
    var lg = gate();
    if (!g) {
      // 没有卡面手势：旧路径（取词；空白由选区脚本回报 onTapEmpty）。
      if (q.moved) return;
      if (!lg.tap || lg.open) return;
      if (hasSelection()) return;
      selectAt(x, y, false);
      return;
    }
    if (q.moved || lg.open || hasSelection()) { flushFirst(q); return; }
    var el = document.elementFromPoint(x, y);
    if (!el || blocked(el)) { flushFirst(q); return; }
    if (hitsText(x, y)) {
      flushFirst(q);
      if (lg.tap) selectAt(x, y, false);
      return;
    }
    if (q.first) {
      var f = q.first;
      q.first = null;
      send({t: 'doubleTap', x: f.x, y: f.y});
      return;
    }
    if (g.doubleTap) {
      var pt = {x: x, y: y, timer: null};
      pt.timer = setTimeout(function(){
        if (pending !== pt) return;
        pending = null;
        send({t: 'tap', x: pt.x, y: pt.y});
      }, DBL_MS);
      pending = pt;
      return;
    }
    send({t: 'tap', x: x, y: y});
  }
  function abort(){
    var q = cur;
    cur = null;
    if (!q) return;
    if (q.timer) clearTimeout(q.timer);
    cancelDrag(q);
    flushFirst(q);
  }
  window.__fushiSrsLookupTap = end;
  // 只认可信输入（BUG-5952）：手势会变成宿主动作（翻面、按滑动方向评分、查词），模板脚本
  // 合成的 touch / pointer / mouse 事件不算数。
  function real(e){ return !!e && e.isTrusted === true; }
  // 「单指」按触点 identifier 认，不看 e.touches.length：墨水屏会滞留永不 touchend 的幽灵
  // 触点，总数判据会让之后每一下轻点都被当多指（反馈 EETUnwU_ga）。见 fushi_touch_tracker_js.dart。
  document.addEventListener('touchstart', function(e){
    if (!real(e)) return;
    var t = T.begin(e);
    if (!t) return;
    if (T.multi(e, t.identifier)) { tid = null; abort(); return; }
    tid = t.identifier;
    start(t.clientX, t.clientY, e.target, true);
  }, {passive: true});
  document.addEventListener('touchmove', function(e){
    if (!real(e)) return;
    T.track(e);
    var t = T.find(e.touches, tid); if (!t) return;
    if (T.multi(e, tid)) { tid = null; abort(); return; }
    move(t.clientX, t.clientY);
  }, {passive: true});
  document.addEventListener('touchend', function(e){
    if (!real(e)) return;
    var t = T.find(e.changedTouches, tid);
    T.end(e);
    if (!t) return;
    var multi = T.multi(e, tid);
    tid = null;
    if (multi) { abort(); return; }
    end(t.clientX, t.clientY);
  }, {passive: true});
  document.addEventListener('touchcancel', function(e){
    T.end(e);
    if (T.find(e.changedTouches, tid)) { tid = null; abort(); }
  });
  document.addEventListener('pointerdown', function(e){
    if (!real(e) || e.pointerType === 'touch' || e.button !== 0) return;
    start(e.clientX, e.clientY, e.target, e.pointerType === 'pen');
  }, {passive: true});
  document.addEventListener('pointermove', function(e){
    if (!real(e) || e.pointerType === 'touch') return;
    move(e.clientX, e.clientY);
  }, {passive: true});
  document.addEventListener('pointerup', function(e){
    if (!real(e) || e.pointerType === 'touch' || e.button !== 0) return;
    end(e.clientX, e.clientY);
  }, {passive: true});
  document.addEventListener('pointercancel', function(e){
    if (e.pointerType === 'touch') return;
    abort();
  });
  var hx = -1, hy = -1;
  // 鼠标位置（px / py）与去重锚（hx / hy）是两份状态，口径同 selection.js 的
  // __fushiInstallHoverLookup：滚动 / 关弹窗只复位锚，鼠标离开 / 失焦才清位置。
  var px = -1, py = -1;
  var away = false;
  function hoverKeyFlag(){ return window.__fushiHoverKey || 'shiftKey'; }
  function hoverKeyName(){
    if (window.__fushiHoverKeyName) return window.__fushiHoverKeyName;
    var f = hoverKeyFlag();
    if (f === 'ctrlKey') return 'Control';
    if (f === 'altKey') return 'Alt';
    if (f === 'metaKey') return 'Meta';
    return 'Shift';
  }
  function editableNode(node){
    for (var n = node && node.nodeType === 1 ? node : node && node.parentElement;
         n && n.nodeType === 1; n = n.parentElement) {
      var tag = n.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || n.isContentEditable) return true;
    }
    return false;
  }
  function resetHoverAnchor(){ hx = -1; hy = -1; }
  function forgetHover(){ px = -1; py = -1; resetHoverAnchor(); }
  window.__fushiResetHoverAnchor = resetHoverAnchor;
  window.__fushiHoverPointerEntered = function(x, y){ away = false; px = x; py = y; };
  window.__fushiHoverPointerLeft = function(){ away = true; forgetHover(); };
  function triggerStationaryHover(){
    var g = gate();
    if (g.hostHover || g.open || away) return false;
    if (px < 0 || py < 0) return false;
    var dx = px - hx, dy = py - hy;
    if (hx >= 0 && dx * dx + dy * dy < 64) return false;
    hx = px; hy = py;
    selectAt(px, py, true);
    return true;
  }
  document.addEventListener('mousemove', function(e){
    if (!real(e)) return;
    var g = gate();
    if (g.hostHover || g.open) return;
    if (e.clientX >= 0 && e.clientY >= 0) { px = e.clientX; py = e.clientY; }
    else { forgetHover(); return; }
    if (!e[hoverKeyFlag()] && !g.hover) { hx = -1; hy = -1; return; }
    var dx = e.clientX - hx, dy = e.clientY - hy;
    if (hx >= 0 && dx * dx + dy * dy < 64) return;
    hx = e.clientX; hy = e.clientY;
    selectAt(e.clientX, e.clientY, true);
  }, {passive: true});
  document.addEventListener('keydown', function(e){
    if (!real(e) || e.repeat || e.isComposing) return;
    var f = hoverKeyFlag();
    if (e.key !== hoverKeyName()) return;
    if (f !== 'shiftKey' && e.shiftKey) return;
    if (f !== 'ctrlKey' && e.ctrlKey) return;
    if (f !== 'altKey' && e.altKey) return;
    if (f !== 'metaKey' && e.metaKey) return;
    if (editableNode(e.target) || editableNode(document.activeElement)) return;
    triggerStationaryHover();
  }, true);
  document.addEventListener('mouseleave', forgetHover);
  document.addEventListener('mouseout', function(e){
    if (!e || (!e.relatedTarget && !e.toElement)) forgetHover();
  });
  document.addEventListener('scroll', resetHoverAnchor, {passive: true, capture: true});
  if (typeof window.addEventListener === 'function') {
    window.addEventListener('blur', forgetHover);
  }
})();
''';

/// 卡面手势门控（`window.__fushiSrsGestures`）。null = 不接管手势（旧路径）。
String srsCardGestureGateScript(SrsCardGestureArming? arming) =>
    'window.__fushiSrsGestures = '
    '${arming == null ? 'null' : jsonEncode(arming.toJson())};';

// 卡面上被查词的高亮（阅读器选区脚本的 CSS Highlight / 包裹 span）。颜色取卡面主题的
/// 强调色；高亮只改底色，不动排版。
const String kSrsCardLookupCss = '''
::highlight(fushi-selection){background-color:color-mix(in srgb,var(--fushi-srs-accent,#3b82f6) 32%,transparent);color:inherit;}
.fushi-dict-highlight{background-color:color-mix(in srgb,var(--fushi-srs-accent,#3b82f6) 32%,transparent)!important;color:inherit;border-radius:2px;}
ruby.fushi-selection-ruby-active{background-color:color-mix(in srgb,var(--fushi-srs-accent,#3b82f6) 32%,transparent)!important;border-radius:2px;}
''';

/// 宿主侧取词（弹窗 barrier 上的点按、macOS 宿主悬停）的页内调用：落在模糊中的例句翻译上
/// （srs_card_translation_blur.dart）时不取词，其余同 [ReaderSelectionScripts.selectInvocation]。
String srsCardSelectInvocation(
  double x,
  double y,
  int maxLength, {
  required bool fromHover,
}) =>
    'if (!(window.__fushiSrsTranslationBlocksLookup && '
    'window.__fushiSrsTranslationBlocksLookup($x, $y))) '
    '${ReaderSelectionScripts.selectInvocation(x, y, maxLength, fromHover: fromHover)};';

/// 页内取词门控的下发脚本。弹窗关着（[open] 为 false）时一并复位悬停去重锚：去重只挡弹窗
/// 还开着时的连按，关窗后在同一个词上再按修饰键要能重查。
String srsCardLookupGateScript({
  required bool tap,
  required bool hover,
  required bool hostHover,
  required bool open,
}) =>
    'window.__fushiSrsLookup = {tap: $tap, hover: $hover, '
    'hostHover: $hostHover, open: $open};'
    '${open ? '' : kResetHoverAnchorJs}';

/// 安装取词能力的整段脚本（选区脚本 + 高亮样式 + 点按 / 悬停监听），幂等。
String srsCardLookupInstallScript(String selectionSource) =>
    '(function(){'
    'if (!window.fushiSelection) {$selectionSource\n}'
    'if (!document.getElementById("fushi-srs-lookup-css")) {'
    'var s = document.createElement("style");'
    's.id = "fushi-srs-lookup-css";'
    's.textContent = ${jsonEncode(kSrsCardLookupCss)};'
    'document.head.appendChild(s);}'
    '})();\n$kSrsCardLookupScript';

// ------------------------------------------------------------------ 原生文字区

/// 原生文字区里一段可取词的文字（挂在包住该文字的 [MetaData] 上）。
///
/// [text] 是整段的纯文本；文字由带注音的 [WidgetSpan] 拼成时（[SrsRubyText]），外层
/// 段落的纯文本里每个注音段只占一个占位符，[segments] 记下各段在两边的偏移以便换算。
@immutable
class SrsLookupTextData {
  const SrsLookupTextData(
    this.text, {
    this.segments,
    this.rubySpans = const <FushiRubySpan>[],
  });

  final String text;

  /// 卡面来源自带的注音（坐标系 = [text]，基字区间 + `<rt>` 读音）；不推断读音。
  final List<FushiRubySpan> rubySpans;

  /// 注音拼接文字的分段：`(outerStart, outerLength, fullStart, placeholder)`。
  final List<SrsLookupTextSegment>? segments;

  /// [text] 里的区间 `[start, end)` → 外层段落纯文本里要高亮的区间（[mapOuterOffset]
  /// 的反向）。注音段在外层只占一个占位符：区间碰到它就整段（占位符那一格）算进来。
  List<TextRange> outerRangesFor(int start, int end) {
    if (end <= start) return const <TextRange>[];
    final List<SrsLookupTextSegment>? segs = segments;
    if (segs == null) return <TextRange>[TextRange(start: start, end: end)];
    final List<TextRange> out = <TextRange>[];
    for (int i = 0; i < segs.length; i++) {
      final SrsLookupTextSegment s = segs[i];
      final int fullEnd = i + 1 < segs.length
          ? segs[i + 1].fullStart
          : text.length;
      final int from = start > s.fullStart ? start : s.fullStart;
      final int to = end < fullEnd ? end : fullEnd;
      if (to <= from) continue;
      out.add(
        s.placeholder
            ? TextRange(start: s.outerStart, end: s.outerStart + s.outerLength)
            : TextRange(
                start: s.outerStart + (from - s.fullStart),
                end: s.outerStart + (to - s.fullStart),
              ),
      );
    }
    return out;
  }

  /// 外层段落纯文本里的 UTF-16 偏移 → [text] 里的偏移；落在占位符上返回 null。
  int? mapOuterOffset(int outer) {
    final List<SrsLookupTextSegment>? segs = segments;
    if (segs == null) return outer;
    for (final SrsLookupTextSegment s in segs) {
      if (outer >= s.outerStart && outer < s.outerStart + s.outerLength) {
        return s.placeholder ? null : s.fullStart + (outer - s.outerStart);
      }
    }
    return null;
  }
}

/// [SrsLookupTextData.segments] 的一段。
@immutable
class SrsLookupTextSegment {
  const SrsLookupTextSegment({
    required this.outerStart,
    required this.outerLength,
    required this.fullStart,
    required this.placeholder,
  });

  final int outerStart;
  final int outerLength;
  final int fullStart;
  final bool placeholder;
}

/// 注音段（[WidgetSpan]）里的基字 / 注音文字：[fullStart] 是该段在整段纯文本里的起点。
@immutable
class SrsLookupRubySegment {
  const SrsLookupRubySegment({required this.fullStart, required this.isRuby});

  final int fullStart;

  /// 点在注音（假名）上：按该段起点取词。
  final bool isRuby;
}

/// 把一段原生文字标成可取词（[SrsNativeLookupRegion] 只认这样标过的文字，按钮 /
/// 词频标签 / 音调图之类不会被误查）。
Widget srsLookupText({required String text, required Widget child}) =>
    MetaData(metaData: SrsLookupTextData(text), child: child);

/// 一次原生取词命中。
typedef SrsNativeLookupHit = ({
  String term,
  String sentence,
  Rect anchor,
  RenderParagraph paragraph,
  int start,
  List<FushiRubySpan> rubySpans,
  // 承载整段 [SrsLookupTextData] 的外层段落（注音段的基字 / 注音是它里面的子段落；
  // 普通文字时就是 [paragraph]）与标记本身：查到结果后据此在卡面上高亮被查词。
  RenderParagraph outerParagraph,
  SrsLookupTextData data,
});

/// 一次原生取词命中查到 [matchedChars] 个字后，被查词在 [root] 坐标系里的高亮矩形
/// （与 WebView 卡面 `highlightSelection(count)` 同一语义：从查询起点起命中的那几个字）。
/// 注音段整段算进来（它在外层段落里是一个占位符）。纯几何，可单测。
List<Rect> srsNativeLookupHighlightRects(
  RenderBox root,
  SrsNativeLookupHit hit,
  int matchedChars,
) {
  final RenderParagraph outer = hit.outerParagraph;
  if (matchedChars <= 0 || !outer.attached || !root.attached) {
    return const <Rect>[];
  }
  final int end = (hit.start + matchedChars).clamp(
    hit.start,
    hit.data.text.length,
  );
  final Matrix4 toRoot = outer.getTransformTo(root);
  final List<Rect> rects = <Rect>[];
  for (final TextRange r in hit.data.outerRangesFor(hit.start, end)) {
    for (final TextBox b in outer.getBoxesForSelection(
      TextSelection(baseOffset: r.start, extentOffset: r.end),
    )) {
      rects.add(MatrixUtils.transformRect(toRoot, b.toRect()));
    }
  }
  return rects;
}

/// [srsNoLookup] 圈出的子树的标记。
const Object _kSrsNoLookup = Object();

/// 圈出一块「点按归控件、不取词」的交互子树（`<details>` 的折叠标题等）：命中路径上经过它的点按
/// [srsNativeLookupHitAt] 一律不取词。与 WebView 卡面 `blocked()` 把 SUMMARY / 按钮等交互元素排除在取词
/// 之外同一口径（BUG-4500：原生卡面点「语法详情」既展开折叠又弹查词）。
Widget srsNoLookup({required Widget child}) =>
    MetaData(metaData: _kSrsNoLookup, child: child);

/// 在 [root] 子树里按全局坐标找被点的字（纯几何，可单测）：命中路径上最深的
/// [RenderParagraph] + 最近的 [SrsLookupTextData] 标记 → 整段纯文本里的偏移 →
/// 查询串（命中字起到段尾；拉丁词回退到词首）。没有标记 / 点在字形盒外 / 命中路径经过
/// [srsNoLookup] 圈出的交互子树返回 null。
SrsNativeLookupHit? srsNativeLookupHitAt(RenderBox root, Offset global) {
  if (!root.attached || !root.hasSize) return null;
  final Offset local = root.globalToLocal(global);
  if (!(Offset.zero & root.size).contains(local)) return null;
  final BoxHitTestResult result = BoxHitTestResult();
  if (!root.hitTest(result, position: local)) return null;
  RenderParagraph? paragraph;
  RenderParagraph? outerParagraph;
  SrsLookupRubySegment? segment;
  SrsLookupTextData? data;
  for (final HitTestEntry entry in result.path) {
    final HitTestTarget target = entry.target;
    // 交互控件里的字（折叠标题等）不取词：标记可能在取词标记外面，整条路径都要看。
    if (target is RenderMetaData && identical(target.metaData, _kSrsNoLookup)) {
      return null;
    }
    if (data != null) continue;
    if (paragraph == null) {
      if (target is RenderParagraph) paragraph = outerParagraph = target;
      continue;
    }
    // 路径由深到浅：标记之前最后经过的段落就是承载整段文字的外层段落。
    if (target is RenderParagraph) outerParagraph = target;
    if (target is RenderMetaData) {
      final Object? meta = target.metaData;
      if (meta is SrsLookupRubySegment && segment == null) {
        segment = meta;
      } else if (meta is SrsLookupTextData) {
        data = meta;
      }
    }
  }
  if (paragraph == null ||
      outerParagraph == null ||
      data == null ||
      data.text.isEmpty) {
    return null;
  }
  final String paraText = paragraph.text.toPlainText(
    includeSemanticsLabels: false,
  );
  if (paraText.isEmpty) return null;
  final Offset paraLocal = paragraph.globalToLocal(global);
  // 逐字真实渲染盒命中（与视频字幕列表同一判据，BUG-916），点在字形盒外不算。
  int offset = -1;
  Rect? box;
  int utf16 = 0;
  for (final String g in paraText.characters) {
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: utf16, extentOffset: utf16 + g.length),
      boxHeightStyle: BoxHeightStyle.max,
    );
    for (final TextBox b in boxes) {
      final Rect r = b.toRect();
      if (r.contains(paraLocal)) {
        offset = utf16;
        box = r;
        break;
      }
    }
    if (offset >= 0) break;
    utf16 += g.length;
  }
  if (offset < 0 || box == null) return null;
  final int? full = segment != null
      ? (segment.isRuby ? segment.fullStart : segment.fullStart + offset)
      : data.mapOuterOffset(offset);
  if (full == null || full < 0 || full >= data.text.length) return null;
  final int graphemeIndex = data.text.substring(0, full).characters.length;
  final ({int start, String term}) span = subtitleTranscriptLookupSpan(
    data.text,
    graphemeIndex,
  );
  // 查询串止于行尾、最多 100 字（引擎按最长匹配回报命中长度，后面的字只是候选余量；
  // 跨行粘上下一段反而会造出假匹配）。
  String term = span.term;
  final int newline = term.indexOf('\n');
  if (newline >= 0) term = term.substring(0, newline);
  if (term.characters.length > 100) term = term.characters.take(100).string;
  if (term.trim().isEmpty) return null;
  final int startUtf16 = data.text.characters.take(span.start).string.length;
  final List<FushiRubySpan> rubySpans = srsLookupRubySpansForTerm(
    data.rubySpans,
    startUtf16,
    term.length,
  );
  final String sentence = extractSentenceAt(data.text, startUtf16, 1).sentence;
  return (
    term: term,
    sentence: sentence.isEmpty ? data.text : sentence,
    // 字形盒整个经段落到根的变换（含界面缩放）：只平移原点会把盒子的位置与高宽留在
    // 1/缩放，弹窗按偏高的下沿摆、盖住被查的那一行（复习页不在缩放中和层之下）。
    anchor: MatrixUtils.transformRect(paragraph.getTransformTo(null), box),
    paragraph: paragraph,
    start: startUtf16,
    rubySpans: rubySpans,
    outerParagraph: outerParagraph,
    data: data,
  );
}

/// 纯函数：整段文字上的注音 [spans] → 查询串 `[termStart, termStart+termLength)` 坐标系；
/// 基字被查询起点 / 终点截断的丢弃（[shiftRubySpans] 的判据）。
List<FushiRubySpan> srsLookupRubySpansForTerm(
  List<FushiRubySpan> spans,
  int termStart,
  int termLength,
) => shiftRubySpans(spans, leadingStrip: termStart, length: termLength);

/// 原生绘制的卡面区：点按 / 悬停取词（只认 [srsLookupText] 标过的文字）。
///
/// 用原始 [Listener] 而不进手势竞技场：卡面原有的点击（点卡切换词条 / 例句、点例句
/// 显示注音、播放音频、看大图）照常赢；需要让位的点击处理器经 [tookTap] 知道这一下
/// 已经被取词用掉了（Listener 的 pointerUp 先于竞技场的 tap 回调派发）。
class SrsNativeLookupRegion extends StatefulWidget {
  const SrsNativeLookupRegion({super.key, required this.child});

  final Widget child;

  @override
  State<SrsNativeLookupRegion> createState() => SrsNativeLookupRegionState();
}

class SrsNativeLookupRegionState extends State<SrsNativeLookupRegion>
    implements SrsCardLookupSurface {
  SrsCardLookupController? _controller;
  Offset? _down;
  bool _moved = false;
  bool _primary = false;
  SrsNativeLookupHit? _pendingHit;
  bool _tookTap = false;
  final ReaderHostHoverLookupGate _hover = ReaderHostHoverLookupGate();
  ({RenderParagraph paragraph, int start})? _hovered;

  /// 最近这次点按是否已被取词用掉（卡面自己的点击处理器据此让位）。
  bool get tookTap => _tookTap;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final SrsCardLookupController? next = SrsCardLookupScope.of(context);
    if (!identical(next, _controller)) {
      _controller?.unregister(this);
      _controller = next;
      next?.register(this);
    }
  }

  @override
  void dispose() {
    _controller?.unregister(this);
    super.dispose();
  }

  RenderBox? get _box {
    final RenderObject? r = context.findRenderObject();
    return r is RenderBox ? r : null;
  }

  @override
  bool lookupAt(Offset globalPosition, {required bool fromHover}) {
    final SrsCardLookupController? c = _controller;
    final RenderBox? box = _box;
    if (c == null || box == null || !mounted) return false;
    final SrsNativeLookupHit? hit = srsNativeLookupHitAt(box, globalPosition);
    if (hit == null) return false;
    return _lookupHit(c, hit, fromHover: fromHover);
  }

  bool _lookupHit(
    SrsCardLookupController c,
    SrsNativeLookupHit hit, {
    required bool fromHover,
  }) {
    if (fromHover) {
      final ({RenderParagraph paragraph, int start}) key = (
        paragraph: hit.paragraph,
        start: hit.start,
      );
      if (c.isOpen && _hovered == key) return true;
      _hovered = key;
    } else {
      _hovered = null;
    }
    _setHighlight(const <Rect>[]);
    c.lookup(
      SrsCardLookupRequest(
        term: hit.term,
        rubySpans: hit.rubySpans,
        anchor: hit.anchor,
        sentence: hit.sentence,
        fromHover: fromHover,
        origin: this,
        // 查到结果后在卡面上标出被查词（与 WebView 卡面的 highlightSelection 同口径）。
        // 弹窗开着时 barrier 盖住卡面、卡面不会滚动，矩形在关窗前一直有效。
        onMatched: (int matched) {
          final RenderBox? box = _box;
          if (!mounted || box == null || !c.isOpen) return;
          _setHighlight(srsNativeLookupHighlightRects(box, hit, matched));
        },
      ),
    );
    return true;
  }

  /// 被查词在本区域坐标系里的高亮矩形（空 = 不高亮）。
  List<Rect> _highlight = const <Rect>[];

  @visibleForTesting
  List<Rect> get debugHighlightRects => _highlight;

  void _setHighlight(List<Rect> rects) {
    if (!mounted || (rects.isEmpty && _highlight.isEmpty)) return;
    setState(() => _highlight = rects);
  }

  @override
  void onLookupStateChanged({
    required bool open,
    required SrsCardLookupSurface? origin,
  }) {
    // 弹窗关了，或别的表面发起了新查词：本区域的高亮作废。
    if (!open || !identical(origin, this)) _setHighlight(const <Rect>[]);
    if (!open) {
      _hovered = null;
      _hover.reset();
    }
  }

  void _onDown(PointerDownEvent e) {
    _down = e.position;
    _moved = false;
    _tookTap = false;
    _pendingHit = null;
    _primary = e.kind != PointerDeviceKind.mouse || e.buttons == kPrimaryButton;
    // 命中在按下时就算好：抬起那一刻可滚动的卡面正处在按住 / 拖动活动里，Scrollable
    // 会让子树暂时不参与命中测试（IgnorePointer），抬起时再测就落空。
    final SrsCardLookupController? c = _controller;
    final RenderBox? box = _box;
    if (!_primary || c == null || box == null || c.isOpen || !c.settings.tap) {
      return;
    }
    _pendingHit = srsNativeLookupHitAt(box, e.position);
  }

  void _onMove(PointerMoveEvent e) {
    final Offset? d = _down;
    if (d != null && (e.position - d).distance > kTouchSlop) _moved = true;
  }

  void _onUp(PointerUpEvent e) {
    final Offset? d = _down;
    final SrsNativeLookupHit? hit = _pendingHit;
    _down = null;
    _pendingHit = null;
    final SrsCardLookupController? c = _controller;
    if (d == null || hit == null || _moved || c == null || c.isOpen) return;
    _tookTap = _lookupHit(c, hit, fromHover: false);
  }

  void _onHover(PointerHoverEvent e) {
    final SrsCardLookupController? c = _controller;
    if (c == null || e.kind != PointerDeviceKind.mouse) return;
    final RenderBox? box = _box;
    if (box == null) return;
    if (!_hover.shouldLookup(
      box.globalToLocal(e.position),
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      hoverAutoLookup: c.settings.hoverAuto,
    )) {
      return;
    }
    lookupAt(e.position, fromHover: true);
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null) return widget.child;
    return Listener(
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: (_) {
        _down = null;
        _pendingHit = null;
      },
      onPointerHover: _onHover,
      child: CustomPaint(
        foregroundPainter: _highlight.isEmpty
            ? null
            : _SrsLookupHighlightPainter(
                rects: _highlight,
                color: Theme.of(
                  context,
                ).colorScheme.primary.withValues(alpha: 0.32),
              ),
        child: widget.child,
      ),
    );
  }
}

/// 原生卡面上被查词的高亮（半透明强调色圆角块，与 WebView 卡面 [kSrsCardLookupCss]
/// 的 `.fushi-dict-highlight` 同色同形）。
class _SrsLookupHighlightPainter extends CustomPainter {
  const _SrsLookupHighlightPainter({required this.rects, required this.color});

  final List<Rect> rects;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()..color = color;
    for (final Rect r in rects) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SrsLookupHighlightPainter oldDelegate) =>
      !identical(oldDelegate.rects, rects) || oldDelegate.color != color;
}

/// [SrsCardGestureRegion.excluded] 在命中路径上留下的标记。
const Object _kSrsCardGestureExcluded = Object();

/// 按下点落在什么上（只看本区域以内的命中）。
enum _SrsCardHit {
  /// 空白（可以算点空白 / 长按空白）。
  blank,

  /// 自己处理点按的子控件（按钮、图片、来源链接、例句注音 / 翻译切换）。
  target,

  /// [SrsCardGestureRegion.excluded] 圈出的子树（释义 WebView：那里的手势归页内脚本）。
  excluded,
}

/// 原生卡面上的卡面手势（与 WebView 卡面页内脚本 [kSrsCardLookupScript] 同一套判据）：
///
/// - **点按空白**：一次没有拖动的主键点按，落点上没有取词命中、没有带点击 / 长按处理的
///   子控件（按钮、图片、来源链接、例句注音切换、点按显示翻译），也不在 [excluded] 圈出的
///   子树上——满足才回报 [SrsCardGestureKind.tap]（复习页按分区执行；默认切换悬浮顶栏）。
///   [SrsCardGestureArming.doubleTap] 开着时第一下先等 [kDoubleTapTimeout]，第二下落在
///   [kDoubleTapSlop] 以内且同为空白点按就回报双击；没开就不等。
/// - **长按空白**（只认触屏 / 触控笔，[SrsCardGestureArming.longPress] 开着时）：按住
///   [kLongPressTimeout] 没动、且没按在字上（字上的长按归 [SelectionArea] 选词）。
/// - **滑动**（只认触屏 / 触控笔，对应轴开着时）：在长按时限内越过 [kTouchSlop] 时按主轴
///   锁定；竖直方向上卡面滚动（[scrollController]）还能往这个方向滚就是滚动、不接管；
///   接管后每次移动回报 [SrsCardGestureKind.drag]，松手回报 [SrsCardGestureKind.release]
///   带速度，由复习页判定（[srsClassifySwipe]）；途中那条轴上内容真的滚了（嵌套滚动）就
///   回报 [SrsCardGestureKind.cancel]。
///
/// 只旁观指针（Listener），不进手势竞技场：卡面的拖选、点按、滚动一概不受影响。命中在按下
/// 时判（抬起时可滚动的卡面正处在拖动活动里，子树暂不参与命中测试）。必须包在
/// [SrsNativeLookupRegion] **外面**：同一次抬起时取词区先处理，[tapTookLookup] 才已定。
class SrsCardGestureRegion extends StatefulWidget {
  const SrsCardGestureRegion({
    super.key,
    required this.onGesture,
    required this.tapTookLookup,
    required this.child,
    this.arming = SrsCardGestureArming.none,
    this.scrollController,
  });

  /// 圈出一块「手势不归原生区判定」的子树。
  static Widget excluded({required Widget child}) =>
      MetaData(metaData: _kSrsCardGestureExcluded, child: child);

  /// null = 不识别任何手势（外观页预览等）。
  final void Function(SrsCardGestureEvent event)? onGesture;

  /// 这一面开着的识别器。
  final SrsCardGestureArming arming;

  /// 这一下点按是否已被原生取词用掉。
  final bool Function() tapTookLookup;

  /// 卡面的竖直滚动：竖直滑动与滚动的分界（还能往手指方向滚 = 滚动）。
  final ScrollController? scrollController;
  final Widget child;

  @override
  State<SrsCardGestureRegion> createState() => _SrsCardGestureRegionState();
}

class _SrsCardGestureRegionState extends State<SrsCardGestureRegion> {
  int? _pointer;
  Offset _down = Offset.zero;
  Duration _downAt = Duration.zero;
  bool _touchLike = false;
  _SrsCardHit _hit = _SrsCardHit.blank;
  bool _moved = false;
  bool _long = false;
  bool _drag = false;
  Axis? _axis;
  Timer? _longTimer;
  VelocityTracker? _tracker;

  /// 开着双击时等第二击的第一下空白点按。
  ({Offset position, Timer timer})? _pending;

  /// 这一次按下是第二击：第一下的落点（没成双击时补发单击）。
  Offset? _first;

  @override
  void didUpdateWidget(SrsCardGestureRegion old) {
    super.didUpdateWidget(old);
    // 换面后不再开双击：挂着的第一下立即按单击发出，不让它晚 300ms。
    if (old.arming.doubleTap && !widget.arming.doubleTap) _flushPending();
  }

  @override
  void dispose() {
    _longTimer?.cancel();
    _pending?.timer.cancel();
    super.dispose();
  }

  void _emit(SrsCardGestureEvent event) {
    if (mounted) widget.onGesture?.call(event);
  }

  void _flushPending() {
    final ({Offset position, Timer timer})? p = _pending;
    if (p == null) return;
    _pending = null;
    p.timer.cancel();
    _emit(SrsCardGestureEvent(SrsCardGestureKind.tap, position: p.position));
  }

  /// 第二击没成双击：补发第一下的单击。
  void _flushFirst() {
    final Offset? first = _first;
    if (first == null) return;
    _first = null;
    _emit(SrsCardGestureEvent(SrsCardGestureKind.tap, position: first));
  }

  /// 按下点 [global] 落在什么上；顺带判是不是按在字上。
  ({_SrsCardHit hit, bool text}) _classify(Offset global) {
    final RenderObject? self = context.findRenderObject();
    if (self == null) return (hit: _SrsCardHit.target, text: false);
    final HitTestResult result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      global,
      View.of(context).viewId,
    );
    bool text = false;
    for (final HitTestEntry entry in result.path) {
      final HitTestTarget target = entry.target;
      if (identical(target, self)) {
        return (hit: _SrsCardHit.blank, text: text);
      }
      if (target is RenderParagraph) text = true;
      if (target is RenderMetaData &&
          identical(target.metaData, _kSrsCardGestureExcluded)) {
        return (hit: _SrsCardHit.excluded, text: text);
      }
      if (target is RenderSemanticsGestureHandler &&
          (target.onTap != null || target.onLongPress != null)) {
        return (hit: _SrsCardHit.target, text: text);
      }
      // 自报可点的控件：图标按钮（[FushiIconButton] 内层 InkWell 不进语义，命中路径上只有
      // 外层的 `Semantics(button: true)`）、视频片段画面等。不认它们，点按钮 / 点视频会
      // 被当成点空白，顺带切换悬浮顶栏。
      if (target is RenderSemanticsAnnotations) {
        final SemanticsProperties p = target.properties;
        if (p.button == true || p.link == true || p.onTap != null) {
          return (hit: _SrsCardHit.target, text: text);
        }
      }
    }
    return (hit: _SrsCardHit.target, text: text);
  }

  void _reset() {
    _pointer = null;
    _longTimer?.cancel();
    _longTimer = null;
    _tracker = null;
  }

  void _onDown(PointerDownEvent e) {
    if (widget.onGesture == null) return;
    if (_pointer != null) {
      // 第二根手指：这次不是单指手势。
      _abort();
      return;
    }
    final bool primary =
        e.kind != PointerDeviceKind.mouse || e.buttons == kPrimaryButton;
    // 查词弹窗开着时这一下是关弹窗（barrier 处置），卡面不再算手势。
    final bool lookupOpen = SrsCardLookupScope.of(context)?.isOpen ?? false;
    if (!primary || lookupOpen) return;
    final ({_SrsCardHit hit, bool text}) c = _classify(e.position);
    if (c.hit == _SrsCardHit.excluded) {
      _flushPending();
      return;
    }
    _pointer = e.pointer;
    _down = e.position;
    _downAt = e.timeStamp;
    _hit = c.hit;
    _moved = false;
    _long = false;
    _drag = false;
    _axis = null;
    _touchLike =
        e.kind == PointerDeviceKind.touch ||
        e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus;
    _tracker = VelocityTracker.withKind(e.kind)
      ..addPosition(e.timeStamp, e.position);
    final ({Offset position, Timer timer})? p = _pending;
    if (p != null) {
      if ((e.position - p.position).distance <= kDoubleTapSlop) {
        p.timer.cancel();
        _pending = null;
        _first = p.position;
      } else {
        _flushPending();
      }
    }
    if (widget.arming.longPress &&
        _touchLike &&
        c.hit == _SrsCardHit.blank &&
        !c.text) {
      final int pointer = e.pointer;
      _longTimer = Timer(kLongPressTimeout, () {
        if (_pointer != pointer || _moved) return;
        _long = true;
        _flushFirst();
        _emit(
          SrsCardGestureEvent(SrsCardGestureKind.longPress, position: _down),
        );
      });
    }
  }

  /// 手指沿竖直方向移动 [dy] 时卡面滚动会不会跟着滚。
  bool _canScrollVertically(double dy) {
    final ScrollController? sc = widget.scrollController;
    if (sc == null || !sc.hasClients) return false;
    for (final ScrollPosition pos in sc.positions) {
      if (!pos.hasContentDimensions || !pos.hasPixels) continue;
      if (dy < 0 && pos.pixels < pos.maxScrollExtent - 0.5) return true;
      if (dy > 0 && pos.pixels > pos.minScrollExtent + 0.5) return true;
    }
    return false;
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    _tracker?.addPosition(e.timeStamp, e.position);
    final Offset delta = e.position - _down;
    if (!_moved && delta.distance > kTouchSlop) {
      _moved = true;
      _longTimer?.cancel();
      _longTimer = null;
      final SrsCardGestureArming arming = widget.arming;
      if (_touchLike &&
          !_long &&
          arming.anySwipe &&
          e.timeStamp - _downAt < kLongPressTimeout) {
        final Axis axis = delta.dx.abs() >= delta.dy.abs()
            ? Axis.horizontal
            : Axis.vertical;
        final bool armed = axis == Axis.horizontal
            ? arming.swipeHorizontal
            : arming.swipeVertical;
        if (armed &&
            !(axis == Axis.vertical && _canScrollVertically(delta.dy))) {
          _drag = true;
          _axis = axis;
        }
      }
    }
    if (_drag) {
      _emit(SrsCardGestureEvent(SrsCardGestureKind.drag, delta: delta));
    }
  }

  void _onUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _tracker?.addPosition(e.timeStamp, e.position);
    final VelocityTracker? tracker = _tracker;
    _reset();
    if (_long) return;
    if (_drag) {
      _drag = false;
      _emit(
        SrsCardGestureEvent(
          SrsCardGestureKind.release,
          position: e.position,
          delta: e.position - _down,
          velocity: tracker?.getVelocity().pixelsPerSecond ?? Offset.zero,
        ),
      );
      return;
    }
    if (_moved || _hit != _SrsCardHit.blank || widget.tapTookLookup()) {
      _flushFirst();
      return;
    }
    final Offset? first = _first;
    if (first != null) {
      _first = null;
      _emit(SrsCardGestureEvent(SrsCardGestureKind.doubleTap, position: first));
      return;
    }
    if (widget.arming.doubleTap) {
      final Offset at = _down;
      late final ({Offset position, Timer timer}) entry;
      entry = (
        position: at,
        timer: Timer(kDoubleTapTimeout, () {
          if (!identical(_pending, entry)) return;
          _pending = null;
          _emit(SrsCardGestureEvent(SrsCardGestureKind.tap, position: at));
        }),
      );
      _pending = entry;
      return;
    }
    _emit(SrsCardGestureEvent(SrsCardGestureKind.tap, position: _down));
  }

  void _abort() {
    final bool dragging = _drag;
    _drag = false;
    _reset();
    if (dragging) _emit(const SrsCardGestureEvent(SrsCardGestureKind.cancel));
    _flushFirst();
  }

  /// 拖动途中那条轴上内容真的滚了（嵌套的可滚动区）：是滚动，不是滑动。越界回弹不算。
  bool _onScroll(ScrollUpdateNotification n) {
    if (_drag &&
        n.metrics.axis == _axis &&
        (n.scrollDelta ?? 0) != 0 &&
        !n.metrics.outOfRange) {
      _drag = false;
      _emit(const SrsCardGestureEvent(SrsCardGestureKind.cancel));
    }
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: _onScroll,
        child: Listener(
          onPointerDown: _onDown,
          onPointerMove: _onMove,
          onPointerUp: _onUp,
          onPointerCancel: (PointerCancelEvent e) {
            if (e.pointer == _pointer) _abort();
          },
          child: widget.child,
        ),
      );
}

/// WebView 卡面上方旁观到的那根指针，在**全局坐标**里量滑动的位移与速度。
///
/// 页内脚本 [kSrsCardLookupScript] 只负责判定「这一下是不是卡面滑动」（接管、作废、
/// 嵌套滚动），它量到的 `clientX/Y` 却是平台视图自己的坐标：Flutter 把指针递给平台视图前
/// 先 `globalToLocal`，滑动途中卡面又被复习页的 `SrsSwipeFollow` 跟手平移，于是页内位移 =
/// 手指位移 − 卡面已平移的量。跟手量又由这个位移算出，闭环一拖就来回振荡（卡面在偏移和
/// 弹回之间跳、提示角标闪；松手时位移被吃掉一截，够远也不算滑动）。所以拖动 / 松手事件的
/// 几何量一律换成这里量的全局值（[rebase]），与卡面怎么平移无关。
///
/// 只跟第一根按下的指针（第二根手指页内脚本自会作废这次手势）；抬起 / 取消后保留这次的
/// 读数，直到下一次按下——页内脚本的回报经平台通道，晚于宿主收到的指针事件。
class SrsHostPointerTrack {
  int? _pointer;
  bool _active = false;
  Offset _down = Offset.zero;
  Offset _last = Offset.zero;
  VelocityTracker? _tracker;
  Offset _velocity = Offset.zero;

  void down(PointerDownEvent e) {
    if (_active) return;
    _pointer = e.pointer;
    _active = true;
    _down = e.position;
    _last = e.position;
    _velocity = Offset.zero;
    _tracker = VelocityTracker.withKind(e.kind)
      ..addPosition(e.timeStamp, e.position);
  }

  void move(PointerMoveEvent e) {
    if (!_active || e.pointer != _pointer) return;
    _last = e.position;
    _tracker?.addPosition(e.timeStamp, e.position);
  }

  void up(PointerUpEvent e) {
    if (!_active || e.pointer != _pointer) return;
    _last = e.position;
    final VelocityTracker? tracker = _tracker
      ?..addPosition(e.timeStamp, e.position);
    _velocity = tracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    _active = false;
  }

  void cancel(PointerCancelEvent e) {
    if (e.pointer == _pointer) _active = false;
  }

  /// 页内回报的 [page] 换成全局几何：拖动 / 松手的位移取「按下 → 当前（松手）」，松手速度取
  /// 宿主侧速度；其余事件原样（点按落点已由调用方按平台视图变换换算）。宿主一次指针都没
  /// 见过时（没有平台视图的测试环境）原样返回。
  SrsCardGestureEvent rebase(SrsCardGestureEvent page) {
    if (_pointer == null) return page;
    return switch (page.kind) {
      SrsCardGestureKind.drag => SrsCardGestureEvent(
        page.kind,
        position: page.position,
        delta: _last - _down,
      ),
      SrsCardGestureKind.release => SrsCardGestureEvent(
        page.kind,
        position: _last,
        delta: _last - _down,
        velocity: _active
            ? _tracker?.getVelocity().pixelsPerSecond ?? Offset.zero
            : _velocity,
      ),
      _ => page,
    };
  }
}
