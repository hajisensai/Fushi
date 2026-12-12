import 'package:flutter/painting.dart' show ImageCache, PaintingBinding;

import 'package:fushi/src/diagnostics/video_diag_log.dart';

/// 漫画 OCR 计时诊断（拍板台 CL9cgrzfJ1）。
///
/// 反馈「Windows 漫画 OCR 开着时翻页越来越慢、退出漫画重进才恢复」附来的 3000 行日志里
/// 只有视频帧统计，没有一行漫画 OCR 的计时或队列记录：症状像队列积压，也像内存随页数
/// 增长，但没有证据分不出是哪一个。这里把漫画 OCR 全链路的时序打进同一条性能时间轴
/// （[VideoDiagLog]，类别 [VideoDiagCategory.mangaOcr]），与阅读器的 `frame` 帧耗时
/// 用同一把 uptime 尺对齐：
///
/// * **整卷任务**（[MangaOcrJobDiagTrace]，注册表持有，五种引擎同一口径）：排队等了多久、
///   排队时同书 / 全局还有几个任务；逐页到达间隔（≈该页识别耗时，缓存命中页接近 0）、
///   剩余页数；读者翻到某页后它等了多久才出结果（改道等待）；收尾落盘耗时；结局。
/// * **阅读器**：每次翻页一行缓存快照（Flutter imageCache 占用、已有 OCR 的页数、直读
///   识别结果缓存），每次热替换一页的耗时与尚未处理的进度事件数（积压）。
/// * **直读识别**（在线章边看边识别）：取页图 / 识别各自耗时、点名队列长度、结果缓存数、
///   翻到的页等了多久。
///
/// 门控与视频诊断同一个开关（设置 › 诊断 › 性能诊断日志）：关着时 [mangaOcrDiagEnabled]
/// 为 false，[MangaOcrJobDiagTrace.begin] 返回 null，各埋点只剩一次布尔判断，零开销。
///
/// 每行只含毫秒数、计数与页号，不含书名、路径、页图文件名（页身份只在内存里比对，不落
/// 日志），所以整类可以原样进反馈附件（[VideoDiagCategory.feedbackSafe]）。
bool mangaOcrDiagEnabled() =>
    videoDiagEnabledFor(VideoDiagCategory.mangaOcr, VideoDiagLevel.v);

/// 记一行漫画 OCR 诊断。调用方拼消息前先问 [mangaOcrDiagEnabled]。
void mangaOcrDiag(String message, {VideoDiagLevel level = VideoDiagLevel.v}) =>
    videoDiag(VideoDiagCategory.mangaOcr, level, message);

/// Flutter 解码图缓存的占用快照（翻页一行）：页图若在 Flutter 侧越积越多，这里会一路涨。
String mangaImageCacheSnapshot() {
  final ImageCache cache = PaintingBinding.instance.imageCache;
  return 'imageCache=${cache.currentSize}/${cache.maximumSize} '
      'bytes=${cache.currentSizeBytes >> 20}/${cache.maximumSizeBytes >> 20}MB '
      'live=${cache.liveImageCount} pending=${cache.pendingImageCount}';
}

/// 单页识别慢到值得单独标 warn 的阈值（毫秒）。桌面本地模型一页通常一两秒内。
const int kMangaOcrSlowPageMs = 10000;

/// 一个整卷 OCR 任务的计时流水。只在诊断开着时存在（[begin] 返回 null 即关），
/// 由 `MangaOcrRunningJob` 持有，注册表在各节点调用。
///
/// [clock] / [sink] 可注入（测试）；生产取 [VideoDiagLog.uptimeMs] 与 [mangaOcrDiag]。
class MangaOcrJobDiagTrace {
  MangaOcrJobDiagTrace({
    required this.id,
    required this.engine,
    required int Function() clock,
    required void Function(VideoDiagLevel level, String message) sink,
  }) : _clock = clock,
       _sink = sink,
       _startedAtMs = clock(),
       _lastPageAtMs = clock();

  static int _nextId = 1;

  /// 诊断开着时开一条流水并记 `start`；关着返回 null（调用方一路 `?.`）。
  static MangaOcrJobDiagTrace? begin({
    required String engine,
    required int runningJobs,
  }) {
    if (!mangaOcrDiagEnabled()) return null;
    final MangaOcrJobDiagTrace trace = MangaOcrJobDiagTrace(
      id: _nextId++,
      engine: engine,
      clock: () => VideoDiagLog.instance.uptimeMs,
      sink: (VideoDiagLevel level, String message) =>
          mangaOcrDiag(message, level: level),
    );
    trace._log('start running-jobs=$runningJobs');
    return trace;
  }

  /// 进程内自增的任务号（日志里串起同一任务的各行；不用 bookKey，它可能是路径）。
  final int id;

  /// 引擎名（`localOnnx` / `googleLens` …）。
  final String engine;

  final int Function() _clock;
  final void Function(VideoDiagLevel level, String message) _sink;
  final int _startedAtMs;
  int _lastPageAtMs;
  int _pages = 0;
  int _totalPageMs = 0;
  int _maxPageMs = 0;
  bool _ended = false;

  /// 读者要过、还没出结果的页身份 → 要的时刻。
  final Map<String, int> _focusAtMs = <String, int>{};

  /// 改道请求积压数（读者翻过、任务还没跑到的页）。
  int get pendingFocus => _focusAtMs.length;

  void _log(String message, {VideoDiagLevel level = VideoDiagLevel.v}) =>
      _sink(level, 'job#$id engine=$engine $message');

  /// 任务经排队启动：在队里等了 [waitMs]，入队时同书前面有 [queuedAhead] 个。
  void queued({required int waitMs, required int queuedAhead}) {
    _log('queue-wait=${waitMs}ms queued-ahead=$queuedAhead');
  }

  /// 读者翻到身份为 [pageId] 的页（任务改道）。同一页重复翻只记第一次。
  void focusRequested(String pageId) {
    if (_ended) return;
    _focusAtMs.putIfAbsent(pageId, _clock);
    _log('focus pending-focus=${_focusAtMs.length}');
  }

  /// 一个进度事件。[pageId] 为 null = 不带页的进度（上传阶段 / 计数快照）。
  void progress({
    required int pagesDone,
    required int pagesTotal,
    required bool uploading,
    int? pageIndex,
    String? pageId,
  }) {
    if (_ended) return;
    final int now = _clock();
    final int dt = now - _lastPageAtMs;
    _lastPageAtMs = now;
    if (pageId == null) {
      _log(
        'progress done=$pagesDone/$pagesTotal uploading=$uploading dt=${dt}ms',
      );
      return;
    }
    _pages++;
    _totalPageMs += dt;
    if (dt > _maxPageMs) _maxPageMs = dt;
    final int? focusAt = _focusAtMs.remove(pageId);
    final String focusWait = focusAt == null
        ? ''
        : ' focus-wait=${now - focusAt}ms';
    _log(
      'page idx=${pageIndex ?? -1} done=$pagesDone/$pagesTotal '
      'remaining=${pagesTotal - pagesDone} dt=${dt}ms$focusWait '
      'pending-focus=${_focusAtMs.length}',
      level: dt >= kMangaOcrSlowPageMs ? VideoDiagLevel.warn : VideoDiagLevel.v,
    );
  }

  /// 整卷产物落进书根 manga.json 用了 [ingestMs]。
  void persisted({required int ingestMs, required int pagesTotal}) {
    _log('persist pages=$pagesTotal ingest=${ingestMs}ms');
  }

  /// 任务结束（[outcome]：`done` / `failed` / `cancelled`）。只记一次。
  void ended(String outcome) {
    if (_ended) return;
    _ended = true;
    final int avg = _pages == 0 ? 0 : _totalPageMs ~/ _pages;
    _log(
      'end outcome=$outcome total=${_clock() - _startedAtMs}ms '
      'pages=$_pages avg=${avg}ms max=${_maxPageMs}ms '
      'unserved-focus=${_focusAtMs.length}',
      level: outcome == 'failed' ? VideoDiagLevel.warn : VideoDiagLevel.info,
    );
  }
}
