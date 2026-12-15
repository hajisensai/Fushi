/// 漫画阅读页的纯函数与纯状态对象（L4 拆漫画页 State 第 6 批）。
///
/// 原先是 `MangaFushiPage` 上的静态成员和阅读页库里的顶层类；它们不读页面状态、
/// 不碰 widget，单独成文件后测试与其它模块不必再 import 整个阅读页库。
library;

import 'dart:async';

import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart'
    show MangaSpreadEntry;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// Serializes burst page-turn input across asynchronous WebView window loads.
///
/// While one step is awaiting `loadData`, later inputs are reduced to a net
/// delta instead of being discarded. Once the in-flight step finishes, the
/// same drain continues until the accumulated intent reaches zero.
class MangaTurnQueue {
  int _pendingDelta = 0;
  bool _draining = false;

  /// 攒着还没消费的净步数（卡顿诊断日志与测试读）。
  int get pendingDelta => _pendingDelta;

  /// 是否有 drain 循环在跑（卡顿诊断日志与测试读）。
  bool get isDraining => _draining;

  /// 没有在跑的 drain、也没有攒着的步数——长按连发节流（`MangaReaderInputController`）
  /// 判「有没有翻页在飞」用。
  bool get isIdle => !_draining && _pendingDelta == 0;

  Future<void> enqueue(
    int delta, {
    required int maxMagnitude,
    required bool Function() canApply,
    required Future<void> Function(int step) applyStep,
  }) async {
    if (delta == 0 || maxMagnitude <= 0) return;
    _pendingDelta = (_pendingDelta + delta)
        .clamp(-maxMagnitude, maxMagnitude)
        .toInt();
    await drain(canApply: canApply, applyStep: applyStep);
  }

  /// 丢弃所有未消费的步数（换章：攒下的步数属于旧章）。正在执行的那一步不受
  /// 影响，drain 循环在它返回后看到 0 就停。
  void clear() => _pendingDelta = 0;

  /// 正在跑的 drain 循环结束时完成；没在 drain 时立即完成。
  Completer<void>? _drainDone;

  /// 等到眼下这一轮 drain 跑完（[enqueue] 在已有 drain 进行中时会立刻返回，
  /// 它排进去的那一步要等那一轮 drain 才消费）。
  ///
  /// 横滑跟手松手后，JS 要等 Dart「处理完这次翻页请求」才判断换没换页、没换才
  /// 回弹（BUG-3219）。只等 [enqueue] 不够：连滑时第二下的 enqueue 撞上第一下
  /// 还在跑的 drain 就立即返回，JS 以为没翻页先回弹，紧接着 drain 又把它翻过去，
  /// 页面「弹回去再翻过来」。**不能**在 applyStep 内部 await 它（自己等自己）。
  Future<void> get whenIdle => _drainDone?.future ?? Future<void>.value();

  Future<void> drain({
    required bool Function() canApply,
    required Future<void> Function(int step) applyStep,
  }) async {
    if (_draining || !canApply()) return;
    _draining = true;
    final Completer<void> done = Completer<void>();
    _drainDone = done;
    try {
      while (_pendingDelta != 0 && canApply()) {
        final int step = _pendingDelta > 0 ? 1 : -1;
        _pendingDelta -= step;
        await applyStep(step);
      }
    } finally {
      _draining = false;
      _drainDone = null;
      done.complete();
    }
  }
}

/// 窗口文档 generation 闸门（BUG-1153）。
///
/// WebView2 的 `loadData` Future 只证明导航被受理，旧文档可能还要多显示一帧、
/// 或迟到一次 `onLoadStop`。每份窗口文档都嵌了一个单调递增的 generation
/// （`window.__mangaDocumentGeneration`），收尾回调必须先用它证明「这份文档就是
/// 我刚请求的那一份」，否则整套解锁/平移/记进度都会作用在错的文档上。
///
/// 这里是纯函数，是为了让「旧 generation 被丢弃」这条不变量能被真正断言，而不是
/// 只断言 HTML 里写了个数字。
class MangaWindowGeneration {
  const MangaWindowGeneration._();

  /// 把 JS 回报的 `window.__mangaDocumentGeneration` 解析成 int。
  ///
  /// WebView 桥在不同平台上分别回 num / String，解析不出一律 null（fail-closed，
  /// 后续比较必然不等，回调被丢弃）。
  static int? parse(Object? raw) => switch (raw) {
    final num value => value.round(),
    final String value => int.tryParse(value),
    _ => null,
  };

  /// 回报值与 [current] 严格相等才放行。
  ///
  /// 严格相等而不是 `>=`：既要丢掉迟到的旧文档（更小），也要丢掉解析失败与任何
  /// 对不上号的值。
  static bool isCurrent(Object? rawGeneration, int current) =>
      parse(rawGeneration) == current;
}

/// 长按 / 右键 JS payload（overlay 的 `_ocrHitPayload`）里的落点页号：整卷
/// 0-based，与 `data-page` 同一口径。没落在页上（页外空白 / 加载失败页，JS 报
/// `page: null`）或越界返回 null——作用于「那一页」的动作此时没有目标，不得回落
/// 到当前跨页：跨页里当前页只是两页中的一页，回落就会拿错图（反馈 NfaXdQeLyD）。
int? mangaHitPageIndex(Map<dynamic, dynamic> hit, int pageCount) {
  final Object? raw = hit['page'];
  if (raw is! num) return null;
  final int page = raw.toInt();
  if (page < 0 || page >= pageCount) return null;
  return page;
}

/// 围绕 [current]、半径 [radius] 的连续 spread 窗口，clamp 到 [0, spreadCount)。
/// 驱动单文档窗口化（哪些 spread 的 <img>/OCR 节点存活）。
List<int> mangaWindowRange({
  required int spreadCount,
  required int current,
  required int radius,
}) {
  if (spreadCount <= 0) return const <int>[];
  final int lo = (current - radius).clamp(0, spreadCount - 1);
  final int hi = (current + radius).clamp(0, spreadCount - 1);
  return <int>[for (int i = lo; i <= hi; i++) i];
}

/// 正文文档的「OCR 窗口」：允许挂 OCR 字符节点的页（整卷页号）。
///
/// = [loadedSpreads]（装载器物化了 OCR 层的跨页）里的页，长条模式再并上此刻视口里的页
/// [viewportPages]（缩小后一屏能露出窗口半径之外的页）。OCR 字符节点很密，正文文档里只让
/// 窗口里的页挂着；窗口外的页出了识别结果只进正文 payload，翻到它时再挂
/// （`mangaPageOcrResultScript` / `mangaOcrWindowScript`）。这是「哪些页挂 OCR 节点」的唯一
/// 判据：逐页热替换、开书补回缓存、整卷完成刷新、窗口就绪补挂都按它筛
/// （拍板台 CL9cgrzfJ1：逐页热替换原先不筛，文档随识别过的页数一路涨）。
Set<int> mangaOcrWindowPages({
  required List<MangaSpreadEntry> spreads,
  required Set<int> loadedSpreads,
  required List<int>? viewportPages,
}) => <int>{
  for (final int spread in loadedSpreads)
    if (spread >= 0 && spread < spreads.length) ...spreads[spread].pageIndices,
  ...?viewportPages,
};

/// 页内阅读模式切换（分页 ↔ 长条，各自保留用户选的变体）。
///
/// 四值枚举下不能再写成二元 `spread ? webtoon : spread`：用户选了
/// `pagedVertical` / `webtoonGaps` 之后按一次顶栏切换就会被打回 spread/webtoon，
/// 默默丢掉他选的布局。
MangaReadingMode mangaToggleReadingMode(MangaReadingMode mode) =>
    switch (mode) {
      MangaReadingMode.spread => MangaReadingMode.webtoon,
      MangaReadingMode.pagedVertical => MangaReadingMode.webtoonGaps,
      MangaReadingMode.webtoon => MangaReadingMode.spread,
      MangaReadingMode.webtoonGaps => MangaReadingMode.pagedVertical,
    };

/// `EpubBooks.mangaReadingMode` 列值 → 用户覆盖模式。null/空 = 未覆盖（调用方回落
/// [detectReadingMode] 自动判定）；未知值按 [MangaReadingModeSemantics.fromStorageKey]
/// 取 spread。
MangaReadingMode? mangaReadingModeOverrideFromDb(String? s) {
  if (s == null || s.isEmpty) return null;
  return MangaReadingModeSemantics.fromStorageKey(s);
}

/// Restore and live settings use the same precedence, including after the
/// user removes the current book's override with Reset to defaults.
MangaReadingMode mangaResolveReaderMode({
  required MangaReaderPreferences preferences,
  required MokuroPayload payload,
  required bool hasModeOverride,
  String? legacyMode,
}) {
  if (!hasModeOverride) {
    final MangaReadingMode? legacy = mangaReadingModeOverrideFromDb(legacyMode);
    if (legacy != null) return legacy;
  }
  return preferences.autoMode ? detectReadingMode(payload) : preferences.mode;
}
