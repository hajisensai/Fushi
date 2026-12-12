import 'dart:convert';

import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';

/// 阅读器里会把事件交回 Dart 的 WebView 表面。每个表面一个 [ReaderJsRouter] 实例，
/// 各自铸自己的文档 id。
enum ReaderJsSurface {
  /// 正文 WebView（章节文档与双页 spread 文档）。
  body,

  /// 歌词覆盖层 WebView。
  lyrics,
}

/// 事件参数末尾的信封 `{doc, gen}`（JS 侧 `window.fushiBridge.emit` 追加，见
/// `webViewEventBridgeScript`）。
///
/// * [doc]：发出事件的那份文档装载时由 router 铸的 id。router 只放行当前文档的事件。
/// * [gen]：文档发事件那一刻的导航代次。同一文档内导航（无缝换章）会变，所以**不能**
///   拿它判文档新旧；需要它的事件（初次恢复回执、spread 就绪、歌词就绪）从这里读。
final class ReaderJsEnvelope {
  const ReaderJsEnvelope({required this.doc, required this.gen});

  final int doc;
  final int gen;

  /// 从 handler 收到的原始参数表里剥出信封。末尾不是合法信封（缺失、多了键、值不是
  /// 整数）返回 null——那不是经 `emit` 发出的事件，router 一律丢弃。
  static ({List<Object?> args, ReaderJsEnvelope envelope})? split(
    List<dynamic> raw,
  ) {
    if (raw.isEmpty) return null;
    final Object? last = raw.last;
    if (last is! Map || last.length != 2) return null;
    final int? doc = _integer(last['doc']);
    final int? gen = _integer(last['gen']);
    if (doc == null || gen == null) return null;
    return (
      args: List<Object?>.unmodifiable(raw.sublist(0, raw.length - 1)),
      envelope: ReaderJsEnvelope(doc: doc, gen: gen),
    );
  }
}

int? _integer(Object? raw) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite && raw == raw.truncate()) return raw.toInt();
  return null;
}

double? _double(Object? raw) {
  if (raw is num && raw.isFinite) return raw.toDouble();
  if (raw is String) return double.tryParse(raw);
  return null;
}

Object? _at(List<Object?> args, int i) => i < args.length ? args[i] : null;

String? _string(Object? raw) => raw is String ? raw : null;

/// 「我跟哪次导航走」的事件：初次恢复回执、spread 就绪、歌词就绪。代次取自信封。
abstract interface class ReaderJsGenerationEvent {
  int get generation;
}

/// 阅读器 WebView → Dart 的全部事件，**唯一声明处**。
///
/// 每种消息一个子类、字段有类型；wire 名、所属表面、位置参数的解码都在
/// [ReaderJsEvent.specs] 里登记一次。router 按表面注册 handler（唯一的
/// `addJavaScriptHandler` 调用点），剥信封、丢过期文档，再把解码好的事件交给页面的
/// `switch`——新增一种消息只在这里加一个子类和一行登记。
sealed class ReaderJsEvent {
  const ReaderJsEvent();

  /// 登记表：wire 名 → 表面 + 解码。解码返回 null = 参数不合法（与改动前各 handler
  /// 开头的 `if (args.isEmpty) return;` 同口径），router 记一条诊断后丢弃。
  static final List<ReaderJsEventSpec> specs = <ReaderJsEventSpec>[
    // ── 正文与歌词共用（共享选词脚本 / 鼠标按住连发）──
    ReaderJsEventSpec(
      'onTextSelected',
      _both,
      (List<Object?> a, ReaderJsEnvelope e) =>
          ReaderTextSelected.decode(_string(_at(a, 0))),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onSelectionMenu',
      _both,
      (List<Object?> a, ReaderJsEnvelope e) =>
          ReaderSelectionMenu.decode(_string(_at(a, 0))),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onShiftHover', _both, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.length < 2) return null;
      return ReaderShiftHover(x: _double(a[0]) ?? 0, y: _double(a[1]) ?? 0);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onTapEmpty',
      _both,
      (List<Object?> a, ReaderJsEnvelope e) => ReaderTapEmpty(
        x: _double(_at(a, 0)),
        y: _double(_at(a, 1)),
        viewportWidth: _double(_at(a, 2)),
        viewportHeight: _double(_at(a, 3)),
      ),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onReaderMouseHoldRepeat',
      _both,
      (List<Object?> a, ReaderJsEnvelope e) =>
          ReaderMouseHoldRepeat(button: _integer(_at(a, 0)) ?? -1),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    // ── 正文 ──
    ReaderJsEventSpec(
      'onSelectionDragStarted',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) =>
          const ReaderSelectionDragStarted(),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    ReaderJsEventSpec(
      'onSelectionCleared',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderSelectionCleared(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      kReaderInjectionSegmentFailedHandler,
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => ReaderInjectionSegmentFailed(
        segment: _string(_at(a, 0)) ?? 'unknown',
        error: a.length > 1 ? '${a[1]}' : '',
      ),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onTextMapMismatch', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final int? expectedStudy = _integer(_at(a, 0));
      final int? actualStudy = _integer(_at(a, 1));
      final int? expectedMatchable = _integer(_at(a, 2));
      final int? actualMatchable = _integer(_at(a, 3));
      final String? traversal = _string(_at(a, 4));
      if (expectedStudy == null ||
          actualStudy == null ||
          expectedMatchable == null ||
          actualMatchable == null ||
          traversal == null) {
        return null;
      }
      return ReaderTextMapMismatch(
        traversal: traversal,
        expectedStudyUnits: expectedStudy,
        actualStudyUnits: actualStudy,
        expectedMatchableLength: expectedMatchable,
        actualMatchableLength: actualMatchable,
      );
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec(
      'onRestoreComplete',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) =>
          ReaderRestoreComplete(generation: e.gen, perfSnapshot: _at(a, 0)),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onRestoreFailed',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => ReaderRestoreFailed(
        generation: e.gen,
        reason: a.isEmpty ? '' : '${a.first}',
      ),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onSeamlessChapterActivated', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final int? to = _integer(_at(a, 0));
      final int? from = _integer(_at(a, 1));
      final int? seq = _integer(_at(a, 2));
      if (to == null || from == null || seq == null) return null;
      return ReaderSeamlessChapterActivated(to: to, from: from, seq: seq);
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec(
      'onReanchorSettled',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderReanchorSettled(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onReaderScroll',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderScrolled(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onEinkScrollPage',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderEinkScrollPage(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onInternalLink', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? url = _string(_at(a, 0));
      return url == null ? null : ReaderInternalLink(url: url);
    }, origin: ReaderJsEventOrigin.pageActivation),
    ReaderJsEventSpec('onTap', _body, (List<Object?> a, ReaderJsEnvelope e) {
      if (a.length < 2) return null;
      return ReaderTap(
        x: _double(a[0]) ?? 0,
        y: _double(a[1]) ?? 0,
        shiftKey: _at(a, 2) == true,
        viewportWidth: _double(_at(a, 3)),
        viewportHeight: _double(_at(a, 4)),
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onVnBlankTap',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderVnBlankTap(),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    ReaderJsEventSpec(
      'onSpreadTapEmpty',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderSpreadTapEmpty(),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    ReaderJsEventSpec('onSpreadKey', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? token = _string(_at(a, 0));
      return token == null ? null : ReaderSpreadKey(token: token);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec('onPageCurlDrag', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final ReaderPageCurlPhase? phase = ReaderPageCurlPhase.fromWire(
        _at(a, 0),
      );
      if (phase == null) return null;
      double at(int i) => _double(_at(a, i)) ?? 0;
      return ReaderPageCurlDrag(
        phase: phase,
        x: at(1),
        y: at(2),
        velocity: at(3),
        startX: at(4),
        startY: at(5),
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec('onSwipe', _body, (List<Object?> a, ReaderJsEnvelope e) {
      final String? dir = _string(_at(a, 0));
      return dir == null ? null : ReaderSwipe(direction: dir);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec('onWheelPaginate', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.length < 2) return null;
      final String? dir = _string(a[0]);
      final String? axis = _string(a[1]);
      if (dir == null || axis == null) return null;
      return ReaderWheelPaginate(
        direction: dir,
        axis: axis,
        // BUG-1745：只传两个参数的发送方按「横向即触摸板」推断。
        pointerKind:
            _string(_at(a, 2)) ?? (axis == 'horizontal' ? 'trackpad' : 'mouse'),
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onSpaceKey',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderSpaceKey(),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    ReaderJsEventSpec('onBoundarySwipe', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? dir = _string(_at(a, 0));
      if (dir == null) return null;
      // 缺省按鼠标推断（触摸边界 IIFE 只传 dir，本就是离散的一次性手势）。
      return ReaderBoundarySwipe(
        direction: dir,
        pointerKind: _string(_at(a, 1)) ?? 'wheel',
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onImageDetected',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) => const ReaderImageDetected(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onTextLeadsScreenCues', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.isEmpty) return null;
      return ReaderTextLeadsScreenCues(
        payload: a[0]?.toString() ?? '',
        adoptOnly: _at(a, 1) == 'adopt',
      );
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec('onImageRevealed', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.isEmpty) return null;
      return ReaderImageRevealed(key: a[0]?.toString() ?? '');
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec('onImageTap', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? url = _string(_at(a, 0));
      return url == null ? null : ReaderImageTap(url: url);
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec('onImageContextMenu', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? url = _string(_at(a, 0));
      if (url == null) return null;
      return ReaderImageContextMenu(
        url: url,
        x: _double(_at(a, 1)) ?? 0,
        y: _double(_at(a, 2)) ?? 0,
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec('onImageLongPress', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final String? url = _string(_at(a, 0));
      return url == null ? null : ReaderImageLongPress(url: url);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'spreadReady',
      _body,
      (List<Object?> a, ReaderJsEnvelope e) =>
          ReaderSpreadReady(generation: e.gen),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onPointerSeek', _body, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.length < 3) return null;
      final int button = _integer(a[0]) ?? -1;
      if (button < 0) return null;
      return ReaderPointerSeek(
        button: button,
        x: _double(a[1]) ?? 0,
        y: _double(a[2]) ?? 0,
      );
    }, origin: ReaderJsEventOrigin.pageInput),
    // ── 歌词 ──
    ReaderJsEventSpec(
      'onLyricsTapEmpty',
      _lyrics,
      (List<Object?> a, ReaderJsEnvelope e) => const LyricsTapEmpty(),
      origin: ReaderJsEventOrigin.pageInput,
    ),
    ReaderJsEventSpec('onLyricsPointerSeek', _lyrics, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.length < 2) return null;
      final int button = _integer(a[0]) ?? -1;
      if (button < 0) return null;
      return LyricsPointerSeek(button: button, cueIndex: _integer(a[1]) ?? -1);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onLyricsFollowResume',
      _lyrics,
      (List<Object?> a, ReaderJsEnvelope e) => const LyricsFollowResume(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onLyricsKey', _lyrics, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.isEmpty) return null;
      return LyricsKey(token: '${a[0]}');
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec('onLyricsCueTap', _lyrics, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.isEmpty) return null;
      return LyricsCueTap(cueIndex: _integer(a[0]) ?? -1);
    }, origin: ReaderJsEventOrigin.pageInput),
    ReaderJsEventSpec(
      'onLyricsReady',
      _lyrics,
      (List<Object?> a, ReaderJsEnvelope e) => LyricsReady(generation: e.gen),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec('onLyricsEdge', _lyrics, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      final int? dir = _integer(_at(a, 0));
      final int? view = _integer(_at(a, 2));
      if (dir == null || view == null) return null;
      return LyricsEdge(forward: dir > 0, viewIndex: view);
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec('onLyricsBrowse', _lyrics, (
      List<Object?> a,
      ReaderJsEnvelope e,
    ) {
      if (a.isEmpty) return null;
      return LyricsBrowse(browsing: a[0] == true);
    }, origin: ReaderJsEventOrigin.engine),
    ReaderJsEventSpec(
      'onLyricsVisible',
      _lyrics,
      (List<Object?> a, ReaderJsEnvelope e) => const LyricsVisible(),
      origin: ReaderJsEventOrigin.engine,
    ),
    ReaderJsEventSpec(
      'onLyricsBrowseDiag',
      _lyrics,
      (List<Object?> a, ReaderJsEnvelope e) => LyricsBrowseDiag(fields: a),
      origin: ReaderJsEventOrigin.engine,
    ),
  ];

  static const Set<ReaderJsSurface> _body = <ReaderJsSurface>{
    ReaderJsSurface.body,
  };
  static const Set<ReaderJsSurface> _lyrics = <ReaderJsSurface>{
    ReaderJsSurface.lyrics,
  };
  static const Set<ReaderJsSurface> _both = <ReaderJsSurface>{
    ReaderJsSurface.body,
    ReaderJsSurface.lyrics,
  };

  /// [surface] 上经能力网关转发的事件及其门（[ReaderJsEventOrigin.gate] 非 null 的那些）。
  /// 只在该表面装了能力闭包时生效（[ReaderJsRouter] 带 capability）。
  static Map<String, WebViewBridgeGate> gatesFor(
    ReaderJsSurface surface,
  ) => <String, WebViewBridgeGate>{
    for (final ReaderJsEventSpec spec in specsFor(surface))
      if (spec.origin.gate case final WebViewBridgeGate gate) spec.name: gate,
  };

  /// [surface] 上要注册的事件。
  static Iterable<ReaderJsEventSpec> specsFor(ReaderJsSurface surface) =>
      specs.where((ReaderJsEventSpec s) => s.surfaces.contains(surface));
}

/// 一种事件在 JS 侧由什么触发（BUG-6140）。每条登记都必须写明，新增事件因此要先回答
/// 「书内脚本能不能伪造它」。
///
/// 正文是不可信内容：EPUB 自带的脚本与阅读器引擎同处一个 realm，`fushiBridge.emit` /
/// `callHandler` 对谁都开放。能挡住伪造的只有文档起始能力闭包看到的 trusted 输入
/// （`WebViewBridgeCapability`）：[pageInput] / [pageActivation] 两类在有能力闭包的表面
/// （正文，见 [ReaderJsRouter]）上只以秘密名字注册、只经网关转发。
enum ReaderJsEventOrigin {
  /// 页内 trusted 指针 / 按键 / 滚轮输入的处理器直接发出（翻页、点按、右键、按键桥）：网关按
  /// [WebViewBridgeGate.recentInput] 放行。
  pageInput,

  /// 用户激活（点击链接）发出，宿主可能因此拉起外部应用：网关按
  /// [WebViewBridgeGate.activation] 放行，每次激活一次；宿主据此记作已确认的用户激活
  /// （`webview_escape_policy.dart`）。
  pageActivation,

  /// 引擎状态回报，或宿主经 `evaluateJavascript` 驱动（光标 / 手柄 / 有声书 / Dart 发起的
  /// 选词）的结果：页内网关看不到对应的输入，只能按公开名注册。宿主按不可信输入处理——
  /// 这类事件不得让宿主离开视图（拉起外部应用 / 开窗）。
  engine;

  /// 有能力闭包的表面上该事件走的网关；null = 按公开名注册。
  WebViewBridgeGate? get gate => switch (this) {
    ReaderJsEventOrigin.pageInput => WebViewBridgeGate.recentInput,
    ReaderJsEventOrigin.pageActivation => WebViewBridgeGate.activation,
    ReaderJsEventOrigin.engine => null,
  };
}

/// [ReaderJsEvent.specs] 的一行登记。
final class ReaderJsEventSpec {
  const ReaderJsEventSpec(
    this.name,
    this.surfaces,
    this.decode, {
    required this.origin,
  });

  /// wire 上的 handler 名（存量名，冻结不改）。
  final String name;

  final Set<ReaderJsSurface> surfaces;

  /// JS 侧由什么触发（决定有能力闭包的表面上是否经网关、按秘密名字注册）。
  final ReaderJsEventOrigin origin;

  /// [args] 是剥掉信封后的位置参数。
  final ReaderJsEvent? Function(List<Object?> args, ReaderJsEnvelope envelope)
  decode;
}

// ── 共用 ──

/// 选词命中（点按 / 悬停 / 键盘光标）。`payload` 是 JS `JSON.stringify` 的选区。
final class ReaderTextSelected extends ReaderJsEvent {
  const ReaderTextSelected({
    required this.selection,
    required this.controllerLookup,
    required this.hoverSeq,
  });

  final ReaderSelectionData selection;

  /// 手柄 / 键盘光标查词带回的上下文（原样透传给 `_handleTextSelected`）。
  final Object? controllerLookup;

  /// 悬停查词的序号（payload `fromHover == true` 且 `selectedSeq` 是正整数时）。router
  /// 在页面处理完这次事件后按它释放 JS 侧的悬停背压；非悬停查词为 null。
  final int? hoverSeq;

  static ReaderTextSelected? decode(String? json) {
    final Map<String, dynamic>? payload = _decodeObject(json);
    if (payload == null) return null;
    int? hoverSeq;
    if (payload['fromHover'] == true) {
      final int? seq = _integer(payload['selectedSeq']);
      if (seq != null && seq > 0) hoverSeq = seq;
    }
    return ReaderTextSelected(
      selection: ReaderSelectionData.fromJson(payload),
      controllerLookup: payload['controllerLookup'],
      hoverSeq: hoverSeq,
    );
  }
}

/// 移动端长按拖选松手：弹选区操作条。
final class ReaderSelectionMenu extends ReaderJsEvent {
  const ReaderSelectionMenu({required this.selection});

  final ReaderSelectionData selection;

  static ReaderSelectionMenu? decode(String? json) {
    final Map<String, dynamic>? payload = _decodeObject(json);
    if (payload == null) return null;
    return ReaderSelectionMenu(
      selection: ReaderSelectionData.fromJson(payload),
    );
  }
}

Map<String, dynamic>? _decodeObject(String? json) {
  if (json == null) return null;
  final Object? decoded = jsonDecode(json);
  return decoded is Map<String, dynamic> ? decoded : null;
}

/// 选词脚本未就绪时悬停的退回链：宿主在 (x, y) 选词。
final class ReaderShiftHover extends ReaderJsEvent {
  const ReaderShiftHover({required this.x, required this.y});

  final double x;
  final double y;
}

/// 点到空白。坐标与视口尺寸只有正文选词脚本带（点击翻页区域模板用）。
final class ReaderTapEmpty extends ReaderJsEvent {
  const ReaderTapEmpty({
    this.x,
    this.y,
    this.viewportWidth,
    this.viewportHeight,
  });

  final double? x;
  final double? y;
  final double? viewportWidth;
  final double? viewportHeight;
}

/// 页内鼠标按住连发的一跳。页面返回 false 让页内停掉连发。
final class ReaderMouseHoldRepeat extends ReaderJsEvent {
  const ReaderMouseHoldRepeat({required this.button});

  final int button;
}

// ── 正文 ──

final class ReaderSelectionDragStarted extends ReaderJsEvent {
  const ReaderSelectionDragStarted();
}

final class ReaderSelectionCleared extends ReaderJsEvent {
  const ReaderSelectionCleared();
}

/// 装章注入批里某段脚本抛错（[segment] 是 `ReaderInjectionSegment.wireName`）。
final class ReaderInjectionSegmentFailed extends ReaderJsEvent {
  const ReaderInjectionSegmentFailed({
    required this.segment,
    required this.error,
  });

  final String segment;
  final String error;
}

/// 引擎里某条正文遍历（[traversal]）数出来的总数，与 Dart 下发的章节坐标映射表
/// （`ReaderEngineConfig.textMapTotals`）不一致（JS `R.reconcileTextMap`）。
final class ReaderTextMapMismatch extends ReaderJsEvent {
  const ReaderTextMapMismatch({
    required this.traversal,
    required this.expectedStudyUnits,
    required this.actualStudyUnits,
    required this.expectedMatchableLength,
    required this.actualMatchableLength,
  });

  /// 数出 [actualStudyUnits] / [actualMatchableLength] 的那条遍历：`document`（装章时的
  /// 文档正文序列，分页 / 连续的坐标出自它）或 `vn-source`（VN 的 contentStream）。
  final String traversal;
  final int expectedStudyUnits;
  final int actualStudyUnits;
  final int expectedMatchableLength;
  final int actualMatchableLength;
}

final class ReaderRestoreComplete extends ReaderJsEvent
    implements ReaderJsGenerationEvent {
  const ReaderRestoreComplete({
    required this.generation,
    required this.perfSnapshot,
  });

  @override
  final int generation;

  /// JS `perfSnapshot()`。
  final Object? perfSnapshot;
}

final class ReaderRestoreFailed extends ReaderJsEvent
    implements ReaderJsGenerationEvent {
  const ReaderRestoreFailed({required this.generation, required this.reason});

  @override
  final int generation;
  final String reason;
}

/// 连续模式无缝换章：JS 已把邻章晋升为活动章。
final class ReaderSeamlessChapterActivated extends ReaderJsEvent {
  const ReaderSeamlessChapterActivated({
    required this.to,
    required this.from,
    required this.seq,
  });

  final int to;
  final int from;
  final int seq;
}

final class ReaderReanchorSettled extends ReaderJsEvent {
  const ReaderReanchorSettled();
}

/// 章内原生滚动。
final class ReaderScrolled extends ReaderJsEvent {
  const ReaderScrolled();
}

/// 墨水屏：连续模式滚过一屏。
final class ReaderEinkScrollPage extends ReaderJsEvent {
  const ReaderEinkScrollPage();
}

final class ReaderInternalLink extends ReaderJsEvent {
  const ReaderInternalLink({required this.url});

  final String url;
}

final class ReaderTap extends ReaderJsEvent {
  const ReaderTap({
    required this.x,
    required this.y,
    required this.shiftKey,
    this.viewportWidth,
    this.viewportHeight,
  });

  final double x;
  final double y;
  final bool shiftKey;
  final double? viewportWidth;
  final double? viewportHeight;
}

final class ReaderVnBlankTap extends ReaderJsEvent {
  const ReaderVnBlankTap();
}

final class ReaderSpreadTapEmpty extends ReaderJsEvent {
  const ReaderSpreadTapEmpty();
}

/// spread 文档键桥命中的 token（`InputBinding.serialize` 同形）。
final class ReaderSpreadKey extends ReaderJsEvent {
  const ReaderSpreadKey({required this.token});

  final String token;
}

enum ReaderPageCurlPhase {
  start,
  move,
  end,
  cancel;

  static ReaderPageCurlPhase? fromWire(Object? raw) {
    for (final ReaderPageCurlPhase phase in values) {
      if (phase.name == raw) return phase;
    }
    return null;
  }
}

/// 卷页跟手。坐标与速度都是视口比例（速度为每毫秒的视口宽比例）。
final class ReaderPageCurlDrag extends ReaderJsEvent {
  const ReaderPageCurlDrag({
    required this.phase,
    required this.x,
    required this.y,
    required this.velocity,
    required this.startX,
    required this.startY,
  });

  final ReaderPageCurlPhase phase;
  final double x;
  final double y;
  final double velocity;
  final double startX;
  final double startY;
}

/// 横扫翻页：`'left'` / `'right'`（手指方向，书写方向由 Dart 折算）。
final class ReaderSwipe extends ReaderJsEvent {
  const ReaderSwipe({required this.direction});

  final String direction;
}

final class ReaderWheelPaginate extends ReaderJsEvent {
  const ReaderWheelPaginate({
    required this.direction,
    required this.axis,
    required this.pointerKind,
  });

  /// `'forward'` / `'backward'`（主轴 delta 的符号）。
  final String direction;

  /// `'horizontal'` / `'vertical'`。
  final String axis;

  /// `'trackpad'` / `'mouse'`。
  final String pointerKind;
}

final class ReaderSpaceKey extends ReaderJsEvent {
  const ReaderSpaceKey();
}

/// 连续模式到章边界的跨章意图。
final class ReaderBoundarySwipe extends ReaderJsEvent {
  const ReaderBoundarySwipe({
    required this.direction,
    required this.pointerKind,
  });

  /// `'forward'` / `'backward'`。
  final String direction;

  /// `'wheel'` / `'trackpad'`。
  final String pointerKind;
}

/// 有声书 cue 推进跨过了插图。
final class ReaderImageDetected extends ReaderJsEvent {
  const ReaderImageDetected();
}

/// 文字领读：VN 当前屏的有声书句子首尾（JSON 文本）。
final class ReaderTextLeadsScreenCues extends ReaderJsEvent {
  const ReaderTextLeadsScreenCues({
    required this.payload,
    required this.adoptOnly,
  });

  final String payload;
  final bool adoptOnly;
}

/// 防剧透图被揭开（稳定 key，未归一化）。
final class ReaderImageRevealed extends ReaderJsEvent {
  const ReaderImageRevealed({required this.key});

  final String key;
}

final class ReaderImageTap extends ReaderJsEvent {
  const ReaderImageTap({required this.url});

  final String url;
}

final class ReaderImageContextMenu extends ReaderJsEvent {
  const ReaderImageContextMenu({
    required this.url,
    required this.x,
    required this.y,
  });

  final String url;
  final double x;
  final double y;
}

final class ReaderImageLongPress extends ReaderJsEvent {
  const ReaderImageLongPress({required this.url});

  final String url;
}

/// 双页 spread 文档就绪。
final class ReaderSpreadReady extends ReaderJsEvent
    implements ReaderJsGenerationEvent {
  const ReaderSpreadReady({required this.generation});

  @override
  final int generation;
}

/// 正文非左键按下（中键 / 侧键）。
final class ReaderPointerSeek extends ReaderJsEvent {
  const ReaderPointerSeek({
    required this.button,
    required this.x,
    required this.y,
  });

  final int button;
  final double x;
  final double y;
}

// ── 歌词 ──

final class LyricsTapEmpty extends ReaderJsEvent {
  const LyricsTapEmpty();
}

/// 歌词非左键按下；[cueIndex] 是所在行的窗口内下标，行外为 -1。
final class LyricsPointerSeek extends ReaderJsEvent {
  const LyricsPointerSeek({required this.button, required this.cueIndex});

  final int button;
  final int cueIndex;
}

final class LyricsFollowResume extends ReaderJsEvent {
  const LyricsFollowResume();
}

final class LyricsKey extends ReaderJsEvent {
  const LyricsKey({required this.token});

  final String token;
}

/// 点在行的字形之外：跳到这一句（窗口内下标）。
final class LyricsCueTap extends ReaderJsEvent {
  const LyricsCueTap({required this.cueIndex});

  final int cueIndex;
}

/// 歌词文档的 DOM API 就绪（iOS 上 loadData 可能不发 onLoadStop）。
final class LyricsReady extends ReaderJsEvent
    implements ReaderJsGenerationEvent {
  const LyricsReady({required this.generation});

  @override
  final int generation;
}

/// 滑动窗口：窗口首 / 末句进入视口外扩一屏。
final class LyricsEdge extends ReaderJsEvent {
  const LyricsEdge({required this.forward, required this.viewIndex});

  final bool forward;

  /// 视口中线句的窗口内下标。
  final int viewIndex;
}

/// JS 手动浏览态的进出。
final class LyricsBrowse extends ReaderJsEvent {
  const LyricsBrowse({required this.browsing});

  final bool browsing;
}

final class LyricsVisible extends ReaderJsEvent {
  const LyricsVisible();
}

/// 歌词「手动滚动脱离跟随」诊断：`[kind, 距上次程序化滚动 ms, 距上次用户输入 ms,
/// 已在浏览态, 在播放]`，参数不全时照原样记。
final class LyricsBrowseDiag extends ReaderJsEvent {
  const LyricsBrowseDiag({required this.fields});

  final List<Object?> fields;
}
