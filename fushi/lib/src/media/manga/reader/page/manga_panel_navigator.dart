import 'dart:async';

import 'package:fushi/src/media/manga/manga_panel_detector.dart';
import 'package:fushi/src/media/manga/manga_panel_model_service.dart'
    show mangaPanelModelRevision;
import 'package:fushi/src/media/manga/manga_panel_navigation.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/manga_panel_prewarm.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/manga/panel_detection.dart';

/// 漫画页交给 [MangaPanelNavigator] 的最小视图：当前在读什么、怎么把焦点落到
/// 一个分镜上。分镜导航本身不碰 WebView 与 widget 树。
abstract interface class MangaPanelNavigatorHost {
  /// 页面还挂着（`State.mounted`）。迟到的检测结果与预热在页面卸载后一律丢弃。
  bool get panelHostAlive;

  /// 当前阅读模式是条漫（条漫没有分镜导航）。
  bool get panelHostIsWebtoon;

  /// 当前页源；换章期间可能为空。
  MangaReaderSession? get panelHostSession;

  List<MangaSpreadEntry> get panelHostSpreads;

  int get panelHostCurrentSpread;

  /// 阅读方向：`'rtl'` 或 `'ltr'`。
  String get panelHostSpreadDirection;

  /// 把视口聚焦到 [pageIndex] 页的 [panel] 分镜，并刷新页面（分镜序号角标）。
  Future<void> focusPanel(int pageIndex, PanelRect panel);
}

/// 漫画阅读页的 AI 分镜导航（会话态）：检测器所有权、逐页检测结果缓存、当前跨页
/// 的分镜游标、翻页预热与分镜导航开关的偏好订阅都在这里，页面只转交输入。
///
/// 检测结果在设备本地 LRU 中复用，游标只跟随当前 spread，不写入阅读进度。没有
/// 模型 / 检测器时所有输入自然回落到原有分页。
final class MangaPanelNavigator {
  MangaPanelNavigator({
    required MangaPanelNavigatorHost host,
    required PreferencesRepository prefs,
  }) : _host = host,
       _prefs = prefs {
    _navigationWasOn = prefs.mangaPanelNavigation;
    prefs.addListener(_onPrefsChanged);
  }

  final MangaPanelNavigatorHost _host;
  final PreferencesRepository _prefs;
  bool _disposed = false;

  /// 检测器的所有权槽：翻页预热 / 按键翻分镜 / 制卡裁切同时要它时只建一份，
  /// 页面关掉后才落地的那份当场关掉（gap-mangamisc-7）。
  final PanelDetectorSlot _detectorSlot = PanelDetectorSlot();
  final Map<int, PanelDetectionResult> _results = <int, PanelDetectionResult>{};
  final MangaPanelNavigationCursor _cursor = MangaPanelNavigationCursor();
  int _generation = 0;
  PanelDetectionStatus? _status;
  bool _navigationWasOn = false;

  /// 工厂回报「模型不可用」（未下载 / 校验失败 / 未装配）时的 [mangaPanelModelRevision]。
  /// 缓存它是因为工厂每次都对 9.8 MB 模型整份算 sha256，不缓存的话每次翻页 / 每次
  /// 制卡都白算一遍；任何入口（设置页 / 制卡对话框）下载完模型都会推进修订号，
  /// 下一次检测自动重试，不必重开书。
  int? _modelUnavailableRevision;

  /// 翻页预热分镜检测的单飞调度（manga-21）：检测器内部串行，快速翻页 / 跳页时
  /// 只追最新的跨页，不给翻过去的页排推理，免得按键时当前页排在陈旧预热后面。
  late final MangaPanelPrewarmer<({int generation, int spread})> _prewarmer =
      MangaPanelPrewarmer<({int generation, int spread})>(
        target: _prewarmTarget,
        warm: (({int generation, int spread}) target) =>
            entriesForSpread(target.spread),
        onError: (Object error, StackTrace stack) {
          ErrorLogService.instance.log(
            'MangaFushiPage.prewarmPanels',
            error,
            stack,
          );
        },
      );

  /// 最近一次检测的状态（顶栏状态行用）；换章 / 换模式后清空。
  PanelDetectionStatus? get status => _status;

  /// 当前分镜序号（0 起）；没聚焦分镜时为负。
  int get cursorIndex => _cursor.index;

  /// 分镜导航对当前阅读模式生效：开关开着且不是条漫。
  bool get _active => _prefs.mangaPanelNavigation && !_host.panelHostIsWebtoon;

  PanelReadingDirection get readingDirection =>
      _host.panelHostSpreadDirection == 'rtl'
      ? PanelReadingDirection.rtl
      : PanelReadingDirection.ltr;

  /// 取（必要时创建）分镜检测器（模型已下载才有），模型不可用时返回 null。**不看**
  /// 「分镜导航」开关与阅读模式：制卡裁切只看模型是否可用，导航与条漫的门控在
  /// [tryTurn] / [prewarm]。
  Future<PanelDetector?> ensureDetector() async {
    final PanelDetector? existing = _detectorSlot.current;
    if (existing != null) return existing;
    if (_modelUnavailableRevision == mangaPanelModelRevision) return null;
    final int revision = mangaPanelModelRevision;
    final MangaPanelDetectorFactory? factory = mangaPanelDetectorFactory;
    if (factory == null) {
      _status = PanelDetectionStatus.unavailable;
      return null;
    }
    try {
      // 并发调用方共用同一次创建；页面在建 session 期间被关掉时，槽在落地那一刻
      // 把它关掉（不然就是一份永不释放的 ONNX session）。
      final PanelDetector? detector = await _detectorSlot.obtain(factory);
      if (_disposed || !_host.panelHostAlive) return null;
      // 用发起时的修订号：创建期间下载完模型推进了修订号的话，下一次照常重试。
      _modelUnavailableRevision = detector == null ? revision : null;
      _status = detector == null
          ? PanelDetectionStatus.unavailable
          : PanelDetectionStatus.ready;
      return detector;
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'MangaFushiPage.panelDetector',
        error,
        stack,
      );
      _status = PanelDetectionStatus.failed;
      return null;
    }
  }

  /// 检测 [pageIndex] 页的分镜（会话缓存命中直接返回）。
  Future<PanelDetectionResult> detect(int pageIndex) async {
    final PanelDetectionResult? cached = _results[pageIndex];
    if (cached != null) return cached;
    final PanelDetector? detector = await ensureDetector();
    if (detector == null) {
      return const PanelDetectionResult.unavailable('panel model unavailable');
    }
    final MangaReaderSession? session = _host.panelHostSession;
    if (session == null || pageIndex < 0 || pageIndex >= session.pageCount) {
      return const PanelDetectionResult.unavailable('page unavailable');
    }
    final int generation = _generation;
    try {
      // 整页 JPEG 解码 + 640×640 letterbox 都是纯 Dart 的同步大循环：一张
      // 2000×3000 的页在 UI isolate 上会把翻页卡住数百毫秒（移动端更久）。
      // 送进后台 isolate 的是编码字节、回来的是 ~4.9 MB 的 Float32List，比把
      // 解码后 24 MB 的 `img.Image` 搬回来还便宜。detector 缓存命中时
      // `detectPrepared` 根本不会调这个闭包，翻回读过的页一次解码都不做。
      final PanelDetectionResult result = await detector.detectPrepared(
        pageKey: session.cacheIdentity(pageIndex),
        direction: readingDirection,
        prepare: () async {
          final MangaPageBytes page = await session.page(pageIndex);
          return runIsolateWithRoots(
            () => preprocessPanelPageBytes(page.bytes),
          );
        },
      );
      if (!_disposed && _host.panelHostAlive && generation == _generation) {
        // 抛错得来的失败（读页 / 推理途中异常）不进会话缓存，下次翻分镜重试；
        // 检测器那一层同样不缓存它（gap-mangamisc-7）。
        if (!result.retryable) _results[pageIndex] = result;
        _status = result.status;
      }
      return result;
    } on Exception catch (error, stack) {
      // 只接读页 / 检测途中的业务失败。`preprocessPanelPageBytes` 用的 fushi_compute 是硬依赖，
      // 它的加载失败（[Error]，跨 `compute` 原样带回）不是「这页切不出分镜」，原样上抛。
      ErrorLogService.instance.log('MangaFushiPage.detectPanels', error, stack);
      return PanelDetectionResult(
        status: PanelDetectionStatus.failed,
        panels: const <PanelRect>[],
        error: '$error',
      );
    }
  }

  /// [spread] 跨页上按阅读顺序合并好的分镜列表。
  Future<List<MangaPanelEntry>> entriesForSpread(int spread) async {
    final List<MangaSpreadEntry> spreads = _host.panelHostSpreads;
    if (spread < 0 || spread >= spreads.length) {
      return const <MangaPanelEntry>[];
    }
    final List<({int pageIndex, List<PanelRect> panels})> pages =
        <({int pageIndex, List<PanelRect> panels})>[];
    for (final int pageIndex in spreads[spread].pageIndices) {
      final PanelDetectionResult result = await detect(pageIndex);
      if (result.usable) {
        pages.add((pageIndex: pageIndex, panels: result.panels));
      }
    }
    return mergeSpreadPanelEntries(pages, direction: readingDirection);
  }

  /// 翻一格分镜；当前跨页没有下一格（或分镜导航不生效）时返回 false，由调用方
  /// 照常翻页。
  Future<bool> tryTurn(bool forward) async {
    if (!_active) return false;
    final int generation = _generation;
    final List<MangaPanelEntry> entries = await entriesForSpread(
      _host.panelHostCurrentSpread,
    );
    // A mode/page/direction change invalidates the asynchronous detection. Let
    // this input take the normal page-turn path instead of swallowing it.
    if (_disposed || !_host.panelHostAlive || generation != _generation) {
      return false;
    }
    final MangaPanelEntry? entry = _cursor.moveEntries(
      entries,
      forward: forward,
    );
    if (entry == null) {
      _cursor.reset();
      return false;
    }
    await _host.focusPanel(entry.pageIndex, entry.panel);
    return true;
  }

  /// 落到一个跨页就在后台把它的分镜检测好（manga-21）：此前检测懒到按下翻页键
  /// 才做，第一次按键要等「建检测器 + 读页 + 预处理 + 推理」整条链。只在分镜导航
  /// 生效时做（与 [tryTurn] 同一判据）；结果照常经 [detect] 进会话缓存，换章 /
  /// 换模式推进代际后迟到的结果自动作废。同时只有一个预热在飞，见
  /// [MangaPanelPrewarmer]。
  void prewarm() => _prewarmer.request();

  /// 翻到新跨页：游标从头开始。
  void resetCursor() => _cursor.reset();

  /// 换章 / 换模式 / 换方向：作废在飞的检测并清空会话缓存。
  void reset() {
    _generation++;
    _cursor.reset();
    _results.clear();
    _status = null;
  }

  /// 分镜导航从关到开：当场预热当前跨页，不等下一次翻页再懒检测。值没变的偏好
  /// 通知（别的键）不动；关掉时不用清，[_prewarmTarget] 自己会拒绝。
  void _onPrefsChanged() {
    final bool on = _prefs.mangaPanelNavigation;
    final bool turnedOn = on && !_navigationWasOn;
    _navigationWasOn = on;
    if (turnedOn && _host.panelHostAlive) prewarm();
  }

  /// 预热目标：当前代际下的当前跨页；分镜导航不生效 / 页面已卸载时不预热。
  ({int generation, int spread})? _prewarmTarget() {
    if (_disposed || !_host.panelHostAlive || !_active) return null;
    return (generation: _generation, spread: _host.panelHostCurrentSpread);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _prefs.removeListener(_onPrefsChanged);
    _generation++;
    _prewarmer.dispose();
    _cursor.reset();
    _results.clear();
    unawaited(
      _detectorSlot.close().catchError((Object error, StackTrace stack) {
        ErrorLogService.instance.log(
          'MangaFushiPage.panelDetectorClose',
          error,
          stack,
        );
      }),
    );
  }
}
