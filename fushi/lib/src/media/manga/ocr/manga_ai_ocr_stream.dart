/// 把任意引擎的整卷 OCR 任务接上大模型识别（[MangaAiOcrRefiner]）。
///
/// 做成任务的**跟随步骤**（[MangaOcrJobFollower]，由注册表驱动）而不是改各引擎、
/// 也不是包在事件流里：五个引擎各有一条产出路径，而「框里的字交给大模型重读」
/// 与谁检测的框无关；包在事件流里则任务的 finished 必须等大模型清空、全局 OCR
/// 名额被大模型请求一直占着，外部 mokuro / 配对主机（进度不带页内容）更是把全部
/// 重读推到卷尾串行。现在的形状：
/// - 任务进行中，带页的进度进一条**顺序**队列送大模型（读者先看到本地结果），
///   读完从 [MangaOcrJobFollower.updates] 补发同一页；
/// - finished 立即落盘（注册表只同步并入已改好的页），名额随任务结束释放；
/// - 落盘后剩下的页在任务之外继续送，改好的页**攒批**后经
///   `runExclusiveOnMangaJson` 读改写书根 manga.json——只在盘上那页仍是我们重读的
///   那份本地结果时才替换（期间整卷被重新识别过就放弃，不拿旧页的重读覆盖新
///   结果），落盘后按盘上序号补发这些页。
///
/// 攒批（[kMangaAiOcrFlushPageCount] 页或 [kMangaAiOcrFlushInterval]，先到先写，
/// 收尾冲刷）：每次回写都是「整份读 + 换页 + 整份原子写」，逐页写的总量随
/// 页数平方增长（实测 200 页 × 15 块的卷：书根 manga.json 约 0.64 MB，逐页写 200
/// 次累计 129 MB；16 页一批是 13 次、约 8 MB）；整段在后台 isolate，
/// 只解码要核对的页。
/// 冲刷前进程被杀不丢钱：大模型结果有自己的逐页缓存，重跑同卷从缓存回放。
///
/// 任何失败（网络、鉴权、回复不合格、读图失败）都保留本地结果，只记一条日志。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';

/// 漫画重读的上下文，整卷任务与边读边识别共用。
///
/// [lensLanguage] 是有依据的识别语言（`evidencedMangaOcrLanguage`），null = 不知道——
/// 期望语言随之留空，不能拿识别器的日语回落来顶：那会把没标语言的非日文漫画整卷判成
/// 「认错」送给大模型。只有 Google Lens 与系统 OCR 按这个语言识别；本地 ONNX / 外部 CLI /
/// 配对主机不读该项，用默认上下文。
MangaAiOcrContext mangaAiOcrContextFor({
  required MangaOcrEngineId engine,
  required String? lensLanguage,
  String? title,
}) => switch (engine) {
  MangaOcrEngineId.googleLens || MangaOcrEngineId.systemOcr =>
    MangaAiOcrContext(language: lensLanguage, title: title),
  MangaOcrEngineId.localOnnx ||
  MangaOcrEngineId.externalMokuro ||
  MangaOcrEngineId.pairedHost => const MangaAiOcrContext(),
};

/// 一页的处理记录：[base] 是送去重读的那份本地页的签名，[result] 是重读后的
/// 签名（没换成任何块时为 null）。签名就是那一页的文件文本，落盘直接用它。
typedef _PageRecord = ({String base, String? result});

/// 待写批里的一页：落盘用的补丁，与落盘后补发的那一页。
typedef _PendingPage = ({MangaJsonPagePatch patch, MokuroImage page});

/// 落盘后的回写攒到这么多页就冲刷一次。
const int kMangaAiOcrFlushPageCount = 16;

/// 最早一页攒了这么久还没凑够页数也冲刷（大模型慢 / 被限流时，改好的页不无限
/// 等下一页回来）。
const Duration kMangaAiOcrFlushInterval = Duration(seconds: 15);

/// 整卷任务的大模型跟随步骤。一个任务一个实例。
class MangaAiOcrJobFollower implements MangaOcrJobFollower {
  MangaAiOcrJobFollower({
    required this.imageDirPath,
    required MangaAiOcrRefiner refiner,
    MangaAiOcrCache? cache,
    this.discardCache = false,
    this.flushPageCount = kMangaAiOcrFlushPageCount,
    this.flushInterval = kMangaAiOcrFlushInterval,
  }) : assert(flushPageCount > 0),
       _refiner = refiner,
       _cache =
           cache ?? MangaAiOcrCache.forVolume(imageDirPath, refiner.provider);

  /// 本卷图片目录（页按 `MokuroImage.url` = 相对路径对回原图）。
  final String imageDirPath;

  /// 整卷「重新识别」：开工前清掉本提供商的大模型缓存，让模型真的重读一遍。
  final bool discardCache;

  /// 落盘后的回写攒批门槛：攒够 [flushPageCount] 页、或最早一页等了
  /// [flushInterval]，先到先冲刷；全部页送完时无条件冲刷。
  final int flushPageCount;
  final Duration flushInterval;

  final MangaAiOcrRefiner _refiner;
  final MangaAiOcrCache _cache;

  final StreamController<MangaOcrPageUpdate> _updates =
      StreamController<MangaOcrPageUpdate>.broadcast();
  final Completer<void> _done = Completer<void>();

  /// 按页 url 记处理过什么：每份本地页只送一次（不为「上次没换成」的页重复付费）。
  final Map<String, _PageRecord> _records = <String, _PageRecord>{};

  /// 顺序队列：同一时刻只有一页在等大模型（限流友好，也让缓存写入不交叠）。
  Future<void> _queue = Future<void>.value();
  Map<String, File>? _pageFiles;

  /// [takeRewrites] 已被调用：此后改好的页不会再随 finished 落盘，得自己读改写。
  bool _mergeTaken = false;

  /// 落盘后改好、还没并进书根 manga.json 的页（按改好的先后）。
  List<_PendingPage> _pending = <_PendingPage>[];

  /// 最早一页待写满 [flushInterval] 时冲刷；[_pending] 为空时没有计时器。
  Timer? _flushTimer;

  /// 已发出的冲刷链尾：收尾要等它们全部落盘、补发完才关 [updates]。
  Future<void> _flushTail = Future<void>.value();

  /// [onPersisted] 交来的书根 manga.json；取消时以 null 完成。
  final Completer<String?> _persistedPath = Completer<String?>();
  bool _prepared = false;
  bool _cancelled = false;
  bool _loggedFailure = false;
  bool _notedTransientFailure = false;

  @override
  Stream<MangaOcrPageUpdate> get updates => _updates.stream;

  @override
  Future<void> get done => _done.future;

  @override
  void onProgress(MangaOcrBackgroundEvent event) {
    final MokuroImage? page = event.page;
    final int? pageIndex = event.pageIndex;
    if (page == null || pageIndex == null || _cancelled) return;
    _enqueue(() => _refineAndPublish(page, pageIndex: pageIndex));
  }

  @override
  List<MangaJsonPagePatch> takeRewrites() {
    _mergeTaken = true;
    return <MangaJsonPagePatch>[
      for (final MapEntry<String, _PageRecord> e in _records.entries)
        if (e.value.result case final String result)
          (url: e.key, base: e.value.base, page: result),
    ];
  }

  @override
  void onPersisted(String mangaJsonPath, MangaJsonDocument written) {
    if (_cancelled) return;
    _mergeTaken = true;
    if (!_persistedPath.isCompleted) _persistedPath.complete(mangaJsonPath);
    unawaited(_refineRemaining(mangaJsonPath, written));
  }

  /// 任务期间排下的页都有结果之后，把 [written] 里还没处理过的页接着送，全部送完冲刷
  /// 收尾。先一次筛掉处理过的（整卷逐页比签名是几十毫秒的活，在后台做），不让几百个
  /// 立即返回的步骤在一次事件里排着跑完。筛不成就全部排上，每步自己还会再判一次。
  Future<void> _refineRemaining(
    String mangaJsonPath,
    MangaJsonDocument written,
  ) async {
    await _queue;
    if (_cancelled) return;
    List<int> remaining;
    try {
      remaining = await _unhandledPages(written, _records);
    } on Object catch (error, stack) {
      _logOnce(error, stack);
      remaining = List<int>.generate(written.pageCount, (int i) => i);
    }
    if (_cancelled) return;
    for (final int index in remaining) {
      _enqueue(() => _refineAndPublish(written.page(index)));
    }
    _enqueue(() async {
      await _flushPending(mangaJsonPath);
      _finish();
    });
  }

  @override
  Future<void> cancel() async {
    if (_cancelled) return;
    _cancelled = true;
    // 待写批直接丢（重跑从大模型逐页缓存回放）；定时冲刷由 [_finish] 停掉。
    _pending = <_PendingPage>[];
    _refiner.cancel();
    _finish();
  }

  void _finish() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (!_persistedPath.isCompleted) _persistedPath.complete(null);
    if (!_done.isCompleted) _done.complete();
    if (!_updates.isClosed) unawaited(_updates.close());
  }

  void _emit(int pageIndex, MokuroImage page) {
    if (_cancelled || _updates.isClosed) return;
    _updates.add((pageIndex: pageIndex, page: page));
  }

  void _enqueue(Future<void> Function() step) {
    _queue = _queue.then((_) async {
      if (_cancelled) return;
      try {
        await _prepare();
        if (_cancelled) return;
        await step();
      } on Object catch (error, stack) {
        _logOnce(error, stack);
      }
    });
  }

  Future<void> _prepare() async {
    if (_prepared) return;
    _prepared = true;
    if (discardCache) await _cache.clear();
  }

  /// 送一页去重读；没换成任何块返回 null。
  Future<MokuroImage?> _refine(MokuroImage page) async {
    if (_isHandled(page, _records[page.url])) return null;
    final File? file = (_pageFiles ??= <String, File>{
      for (final MangaOcrPageFile entry in enumerateMangaPages(
        Directory(imageDirPath),
      ))
        entry.relativeUrl: entry.file,
    })[page.url];
    if (file == null) return null;
    final Uint8List bytes = await file.readAsBytes();
    if (_cancelled) return null;
    final ({MokuroImage page, MangaAiOcrPageStats stats}) result =
        await _refiner.refinePage(page, bytes, cache: _cache);
    final String? failure = result.stats.failure;
    if (failure != null) _noteRefineFailure(AiChatFailure(failure));
    final MokuroImage? better = result.stats.replaced == 0 || _cancelled
        ? null
        : result.page;
    _records[page.url] = (
      base: mangaPageSignature(page),
      result: better == null ? null : mangaPageSignature(better),
    );
    return better;
  }

  /// 重读一页并交出去：finished 落盘前改好的直接补发（[takeRewrites] 会把它并进
  /// 整卷结果）；落盘之后改好的进待写批，攒够了（或等久了、或全部送完）在写锁里
  /// 核对盘上仍是这份本地页、替换落盘，再按它在盘上的序号补发。[pageIndex] 是
  /// 任务进度给的页号（落盘后的页为 null）。
  Future<void> _refineAndPublish(MokuroImage page, {int? pageIndex}) async {
    final MokuroImage? better = await _refine(page);
    if (better == null || _cancelled) return;
    if (!_mergeTaken) {
      if (pageIndex != null) _emit(pageIndex, better);
      return;
    }
    final String? mangaJsonPath = await _persistedPath.future;
    if (mangaJsonPath == null || _cancelled) return;
    final _PageRecord record = _records[page.url]!;
    _pending.add((
      patch: (url: page.url, base: record.base, page: record.result!),
      page: better,
    ));
    if (_pending.length >= flushPageCount) {
      await _flushPending(mangaJsonPath);
      return;
    }
    _flushTimer ??= Timer(flushInterval, () {
      _flushTimer = null;
      unawaited(_flushPending(mangaJsonPath));
    });
  }

  /// 把待写批一次并进书根 manga.json 并补发；返回的 Future 在**此前发出的全部**
  /// 冲刷都落定后完成。写失败只记日志（这批页保留本地结果，与逐页写时一致），
  /// 不毒化后续冲刷。
  Future<void> _flushPending(String mangaJsonPath) {
    _flushTimer?.cancel();
    _flushTimer = null;
    final List<_PendingPage> batch = _pending;
    if (batch.isEmpty) return _flushTail;
    _pending = <_PendingPage>[];
    return _flushTail = _flushTail.then((_) async {
      try {
        final List<MangaOcrPageUpdate> written = await _writeUnchanged(
          mangaJsonPath,
          batch,
        );
        for (final MangaOcrPageUpdate update in written) {
          _emit(update.pageIndex, update.page);
        }
      } on Object catch (error, stack) {
        _logOnce(error, stack);
      }
    });
  }

  /// [batch] 里盘上那页没变的才换成改写页，返回实际换上的页及其**盘上**序号
  /// （见 [patchMangaJsonPages]，整段持写锁）。
  Future<List<MangaOcrPageUpdate>> _writeUnchanged(
    String mangaJsonPath,
    List<_PendingPage> batch,
  ) => runExclusiveOnMangaJson<List<MangaOcrPageUpdate>>(
    mangaJsonPath,
    () async {
      if (_cancelled) return const <MangaOcrPageUpdate>[];
      final Map<int, int> written = await patchMangaJsonPages(
        mangaJsonPath,
        <MangaJsonPagePatch>[for (final _PendingPage page in batch) page.patch],
      );
      return <MangaOcrPageUpdate>[
        for (final MapEntry<int, int> e in written.entries)
          (pageIndex: e.key, page: batch[e.value].page),
      ];
    },
  );

  /// 重读没成：限流 / 网络 / 5xx 是预期降级（保留本地文字，客户端已按提供商退避），
  /// 只记一条诊断，不当应用错误刷进报错日志——用户本机曾因此一个任务一条、两天
  /// 78 条 `rate_limited`。鉴权、400 这类非临时性失败是配置问题，照旧记错误。
  void _noteRefineFailure(AiChatFailure failure) {
    if (!failure.isTransient) {
      _logOnce(failure, StackTrace.current);
      return;
    }
    if (_notedTransientFailure) return;
    _notedTransientFailure = true;
    ErrorLogService.instance.logDiagnostic('MangaAiOcr.refinePage', failure);
  }

  void _logOnce(Object error, StackTrace stack) {
    if (_loggedFailure) return;
    _loggedFailure = true;
    ErrorLogService.instance.log('MangaAiOcr.refinePage', error, stack);
  }
}

/// [page] 已处理过：它就是送去重读的那份本地页，或就是重读后的结果。
bool _isHandled(MokuroImage page, _PageRecord? record) {
  if (record == null) return false;
  final String signature = mangaPageSignature(page);
  return record.base == signature || record.result == signature;
}

/// [written] 里还没处理过的页的下标，在后台 isolate 里比。
Future<List<int>> _unhandledPages(
  MangaJsonDocument written,
  Map<String, _PageRecord> records,
) => runIsolateWithRoots<List<int>>(
  () => <int>[
    for (int i = 0; i < written.pageCount; i++)
      if (!records.containsKey(written.urls[i]) ||
          !_isHandled(written.page(i), records[written.urls[i]]))
        i,
  ],
  debugName: 'manga-ai-remaining',
);
