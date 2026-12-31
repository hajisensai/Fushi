/// 在线直读章的「边看边识别」：从读者当前页起逐页识别，识别完一页就热替换一页。
///
/// 整卷任务（`startMangaReaderVolumeOcr`）要一个章目录来读页图、写 manga.json，
/// 直读章没有——页图只在直读会话的临时目录里按需落盘，章读完会话一关就删。以前
/// 这里干脆什么都不做（设计稿 2026-09-12 §1.2），而在线源正是手机上的主要读法，
/// 于是手机上看在线漫画只能「先下载、再等整章识别完」。
///
/// 这里改走页级入口：本地 ONNX 用常驻页会话（[MangaOcrPageService.openPageSession]，
/// 推理会话只建一次），Lens / 系统 OCR 直接识别单页字节。只识别读者眼前这页与
/// 后面 [kMangaStreamOcrLookahead] 页，不替读者把整章都传上去 / 算一遍；结果
/// 只活在本次会话里（和直读页图同生命周期），想留住就下载这一章。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'package:fushi/src/diagnostics/manga_ocr_diag.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart'
    show VideoDiagLevel, VideoDiagLog;
import 'package:fushi/src/media/manga/manga_ocr_engine_probe.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart'
    show GoogleLensMangaOcrRunner;
import 'package:fushi/src/media/manga/ocr/manga_ai_ocr_stream.dart'
    show mangaAiOcrContextFor;
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart'
    show SystemOcrMangaRunner;
import 'package:fushi/src/media/manga/reader/manga_stream_ocr_types.dart';
import 'package:fushi/src/ocr/screen_ocr_language.dart'
    show mangaOcrRecognitionLanguage;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';

export 'package:fushi/src/media/manga/reader/manga_stream_ocr_types.dart';

/// 为一个直读会话解析引擎并建好单页识别器。
///
/// 引擎解析与整卷路径（`startMangaReaderVolumeOcr`）同一口径：用户在场，Lens
/// 可用但先过上传同意闸门。[lensLanguage] 是有依据的识别语言，null = 没有依据
/// （识别按日语，大模型重读不带期望语言）。[imageDirPath] 是直读会话的页图目录，本地 ONNX 的
/// 页会话在它下面写逐页缓存（随会话目录一起删）。
Future<MangaStreamOcrSetup> prepareMangaStreamOcr({
  required String imageDirPath,
  required MangaOcrWizardEngines engines,
  required MangaOcrEnginePreference preference,
  required String? lensLanguage,
  required Future<bool> Function() confirmLensUpload,
  MangaAiOcrContext? aiContext,
}) async {
  // 显式偏好只探那一个引擎；auto 要完整能力表，全探。
  final MangaOcrEngineAvailability availability = await probeMangaOcrEngines(
    engines,
    only: mangaOcrProbeTargetFor(preference),
  );
  final MangaOcrEngineId? engine = resolveMangaOcrEngine(
    preference: preference,
    hasExistingMetadata: false,
    capabilities: availability.capabilities,
  );
  if (engine == null || !availability.isUsable(engine)) {
    return const MangaStreamOcrNoEngine();
  }
  final MangaStreamOcrSetup setup = await _prepareEngine(
    engine,
    imageDirPath: imageDirPath,
    engines: engines,
    recognitionLanguage: mangaOcrRecognitionLanguage(lensLanguage),
    confirmLensUpload: confirmLensUpload,
  );
  if (setup is! MangaStreamOcrReady) return setup;
  // 用户在场：档位还没选过时在这里问一次「默认交给 LLM」（见
  // MangaOcrWizardEngines.decideAiDefault），工厂随后按新档位建实例。
  await engines.decideAiDefault?.call();
  final MangaAiOcrRefiner? refiner = engines.aiRefinerFactory?.call();
  if (refiner == null) return setup;
  // 期望语言：字幕由调用方给（轨语言 + 视频标题），漫画与整卷任务同一判据。
  refiner.context =
      aiContext ??
      mangaAiOcrContextFor(engine: setup.engine, lensLanguage: lensLanguage);
  return MangaStreamOcrReady(
    setup.engine,
    setup.recognizer,
    ai: MangaStreamAiRefinement(
      refiner: refiner,
      cache: MangaAiOcrCache.forVolume(imageDirPath, refiner.provider),
    ),
  );
}

/// 扫描文档只走本机，既不探测远程主机也不启用联网重读。
Future<MangaStreamOcrSetup> prepareOfflinePageOcr({
  required String imageDirPath,
  required MangaOcrWizardEngines engines,
}) async {
  final MangaOcrWizardEngines offline = engines.withoutAiRefinement();
  final MangaOcrEnginePreference preference =
      MangaOcrEnginePreferenceKey.fromKey(
        offline.initialEnginePreference ?? kDefaultMangaOcrEnginePreference.key,
      );
  const MangaOcrEnginePreference local = MangaOcrEnginePreference.localOnnx;
  const MangaOcrEnginePreference system = MangaOcrEnginePreference.systemOcr;
  final List<MangaOcrEnginePreference> order = preference == system
      ? const <MangaOcrEnginePreference>[system, local]
      : const <MangaOcrEnginePreference>[local, system];
  for (final MangaOcrEnginePreference candidate in order) {
    final MangaStreamOcrSetup setup = await prepareMangaStreamOcr(
      imageDirPath: imageDirPath,
      engines: offline,
      preference: candidate,
      lensLanguage: offline.initialLensLanguage,
      confirmLensUpload: () async => false,
    );
    if (setup is MangaStreamOcrReady) return setup;
  }
  return const MangaStreamOcrNoEngine();
}

Future<MangaStreamOcrSetup> _prepareEngine(
  MangaOcrEngineId engine, {
  required String imageDirPath,
  required MangaOcrWizardEngines engines,
  required String recognitionLanguage,
  required Future<bool> Function() confirmLensUpload,
}) async {
  switch (engine) {
    case MangaOcrEngineId.localOnnx:
      final MangaOcrService service = engines.service;
      if (service is! MangaOcrPageService) {
        return const MangaStreamOcrUnsupported();
      }
      return MangaStreamOcrReady(
        engine,
        LocalMangaStreamPageRecognizer(
          service: service as MangaOcrPageService,
          imageDirPath: imageDirPath,
        ),
      );
    case MangaOcrEngineId.googleLens:
      final GoogleLensMangaOcrRunner? lens = engines.lensRunner;
      if (lens == null) return const MangaStreamOcrNoEngine();
      if (!await confirmLensUpload()) return const MangaStreamOcrLensDeclined();
      return MangaStreamOcrReady(
        engine,
        BytesMangaStreamPageRecognizer(
          (Uint8List bytes, String relativeUrl) => lens.recognizePageBytes(
            bytes,
            relativeUrl: relativeUrl,
            language: recognitionLanguage,
          ),
          recognizePixels: (OcrRgbaImage image, String url) =>
              lens.recognizePagePixels(
                image,
                relativeUrl: url,
                language: recognitionLanguage,
              ),
        ),
      );
    case MangaOcrEngineId.systemOcr:
      final SystemOcrMangaRunner? system = engines.systemOcrRunner;
      if (system == null) return const MangaStreamOcrNoEngine();
      return MangaStreamOcrReady(
        engine,
        BytesMangaStreamPageRecognizer(
          (Uint8List bytes, String relativeUrl) => system.recognizePageBytes(
            bytes,
            relativeUrl: relativeUrl,
            language: recognitionLanguage,
          ),
          recognizePixels: (OcrRgbaImage image, String url) =>
              system.recognizePagePixels(
                image,
                relativeUrl: url,
                language: recognitionLanguage,
              ),
        ),
      );
    case MangaOcrEngineId.externalMokuro:
    case MangaOcrEngineId.pairedHost:
      return const MangaStreamOcrUnsupported();
  }
}

/// 本地 ONNX：首次识别时开一个常驻页会话（几百 MB 模型只加载一次），之后逐页
/// 复用；结果从会话写好的逐页缓存读回。
class LocalMangaStreamPageRecognizer
    implements MangaStreamPageRecognizer, MangaStreamTextImageRecognizer {
  LocalMangaStreamPageRecognizer({
    required MangaOcrPageService service,
    required this.imageDirPath,
    int? textImageParallelism,
  }) : _service = service,
       parallelism =
           textImageParallelism ?? defaultMangaStreamTextImageParallelism();

  final MangaOcrPageService _service;
  final String imageDirPath;
  Future<MangaOcrPageSession>? _session;
  bool _closed = false;

  /// 文字图会话池（只建文字识别会话：不加载漫画检测器）。首次识别时一次开满，
  /// 请求派给在途最少的会话。
  @override
  final int parallelism;
  final List<Future<MangaOcrPageSession>> _textSessions =
      <Future<MangaOcrPageSession>>[];
  final List<int> _textLoad = <int>[];

  @override
  Future<OcrRecognition> recognizeTextImage(
    Uint8List rgba, {
    required int width,
    required int height,
  }) async {
    if (_closed) throw StateError('stream OCR recognizer is closed');
    if (_textSessions.isEmpty) {
      for (int i = 0; i < parallelism; i++) {
        _textSessions.add(
          _service.openPageSession(
            imageDirPath: imageDirPath,
            textImagesOnly: true,
          ),
        );
        _textLoad.add(0);
      }
    }
    int slot = 0;
    for (int i = 1; i < _textLoad.length; i++) {
      if (_textLoad[i] < _textLoad[slot]) slot = i;
    }
    _textLoad[slot]++;
    try {
      final MangaOcrPageSession session = await _textSessions[slot];
      if (session is! MangaOcrTextImageSession) {
        throw StateError('page session cannot recognize text images');
      }
      return await (session as MangaOcrTextImageSession).recognizeTextImage(
        rgba,
        width: width,
        height: height,
      );
    } finally {
      _textLoad[slot]--;
    }
  }

  @override
  Future<MokuroImage> recognize(File pageFile) async {
    if (_closed) throw StateError('stream OCR recognizer is closed');
    final MangaOcrPageSession session = await (_session ??= _service
        .openPageSession(imageDirPath: imageDirPath));
    final String relativeUrl = normalizeMangaUrl(
      p.relative(pageFile.path, from: imageDirPath),
    );
    final OcrPageResult result = await session.ocrPage(relativeUrl);
    return buildMangaPayloadFromResults(
      <MangaOcrPageFile>[
        MangaOcrPageFile(file: pageFile, relativeUrl: relativeUrl),
      ],
      <OcrPageResult>[result],
    ).images.single;
  }

  /// 内存像素走同一个常驻页会话（[MangaOcrPagePixelsSession]）：同一条整页管线，
  /// 不读文件、不解码、不写逐页缓存。
  @override
  Future<MokuroImage> recognizePixels(
    OcrRgbaImage image, {
    required String url,
  }) async {
    if (_closed) throw StateError('stream OCR recognizer is closed');
    final MangaOcrPageSession session = await (_session ??= _service
        .openPageSession(imageDirPath: imageDirPath));
    if (session is! MangaOcrPagePixelsSession) {
      throw StateError('page session cannot recognize in-memory pages');
    }
    final OcrPageResult result = await (session as MangaOcrPagePixelsSession)
        .ocrPagePixels(image);
    return mokuroImageFromOcrPage(result, url: url);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final List<Future<MangaOcrPageSession>> sessions =
        <Future<MangaOcrPageSession>>[?_session, ..._textSessions];
    _session = null;
    _textSessions.clear();
    _textLoad.clear();
    await Future.wait(<Future<void>>[
      for (final Future<MangaOcrPageSession> session in sessions)
        () async {
          try {
            await (await session).close();
          } on Object {
            // 会话根本没建起来（模型缺失等）：没有资源要放。
          }
        }(),
    ]);
  }
}

/// Lens / 系统 OCR：读出页图字节（或直接拿内存像素）识别，没有常驻资源。
class BytesMangaStreamPageRecognizer implements MangaStreamPageRecognizer {
  BytesMangaStreamPageRecognizer(
    this._recognize, {
    required Future<MokuroImage> Function(OcrRgbaImage image, String url)
    recognizePixels,
  }) : _recognizePixels = recognizePixels;

  final Future<MokuroImage> Function(Uint8List bytes, String relativeUrl)
  _recognize;
  final Future<MokuroImage> Function(OcrRgbaImage image, String url)
  _recognizePixels;

  @override
  Future<MokuroImage> recognize(File pageFile) async =>
      _recognize(await pageFile.readAsBytes(), p.basename(pageFile.path));

  @override
  Future<MokuroImage> recognizePixels(
    OcrRgbaImage image, {
    required String url,
  }) => _recognizePixels(image, url);

  @override
  Future<void> close() async {}
}

/// 直读章的逐页识别调度：串行、只看读者眼前这一段。
///
/// 每次 [focus] 把窗口挪到读者当前页 `[page, page + lookahead]`；空闲时取窗口里
/// 第一个还没识别的页，取页图（[pageFile]，直读会话按需前台取）→ 识别 → 交给
/// [onPage]。一次只跑一页：手机上识别本身就是瓶颈，并发只会拖慢眼前这页。读者
/// 翻走后窗口跟着走，旧窗口里没轮到的页不再识别（翻回来时再补）。
///
/// [focus] 是读者翻页语义（窗口跟着眼前这页走、同一页原地不重试）；要某一页
/// 文字的人（漫画朗读）走 [request]：按需插队，且这一页一定有结局
/// （[onPage] 或 [onPageFailed]），不挪读者的窗口。
///
/// 有 [ai] 时是两段式（与整卷任务的跟随步骤同形）：本地结果照常立刻 [onPage]，
/// 同时把该页排进一条**页级顺序**的大模型队列；重读回来后对同一页再 [onPage]
/// 一次。大模型队列与本地识别互不阻塞——慢的是网络，不该拖住下一页的本地识别。
/// [close] 丢弃队列里没轮到的页并中止在途请求，之后不再回调。
class MangaStreamPageOcr {
  MangaStreamPageOcr({
    required this.pageCount,
    required this.pageFile,
    required MangaStreamPageRecognizer recognizer,
    required this.onPage,
    this.onPageFailed,
    this.onBusyChanged,
    this.onError,
    this.onAiError,
    this.lookahead = kMangaStreamOcrLookahead,
    this.ai,
  }) : _recognizer = recognizer;

  final int pageCount;
  final Future<File?> Function(int pageIndex) pageFile;
  final MangaStreamPageRecognizer _recognizer;
  final void Function(int pageIndex, MokuroImage page) onPage;

  /// 这一页这一轮没识别出来（取不到页图 / 识别抛错）。等这页文字的人（漫画朗读）
  /// 据此落定，而不是一直等：失败页本轮不再自动重试，读者重新翻到它（[focus]）
  /// 或有人再 [request] 它才再给一次机会。
  final void Function(int pageIndex)? onPageFailed;
  final void Function(bool busy)? onBusyChanged;
  final void Function(Object error, StackTrace stack)? onError;

  /// 大模型第二段的失败（只用于记日志；本地结果不受影响）。
  final void Function(Object error, StackTrace stack)? onAiError;
  final int lookahead;

  /// 大模型第二段；null = 只用本地结果。
  final MangaStreamAiRefinement? ai;

  /// 已识别的页 → 最新结果（大模型重读回来后换成重读版）：[request] 已识别的页
  /// 时同步交出。
  final Map<int, MokuroImage> _results = <int, MokuroImage>{};

  /// [request] 要的页（按要的先后），排在读者窗口之前识别；这一页有结局即移出。
  final Set<int> _requested = <int>{};

  /// 大模型的页级顺序队列（链尾）。
  Future<void> _aiQueue = Future<void>.value();

  /// 这一轮窗口里失败过的页：不在原地反复重试（离线 / 源坏了会刷满日志），
  /// 读者重新翻到它时再给一次机会。
  final Set<int> _failed = <int>{};
  int _focus = -1;

  /// 正在识别的页；空闲时为 null。
  int? _runningPage;
  bool _running = false;
  bool _closed = false;

  bool get isBusy => _running;

  /// 诊断（CL9cgrzfJ1）：读者翻到、还没出结果的页 → 翻到的时刻（uptime 毫秒）。
  /// 只在诊断开着时写入。
  final Map<int, int> _diagFocusAtMs = <int, int>{};

  /// 诊断快照：结果缓存页数、点名队列长度、失败页数、在跑的页、读者焦点。
  String get diagSnapshot =>
      'cached=${_results.length} requested=${_requested.length} '
      'failed=${_failed.length} running=${_runningPage ?? -1} focus=$_focus';

  /// 读者翻到了 [pageIndex]。
  void focus(int pageIndex) {
    if (_closed || pageCount <= 0) return;
    final int page = pageIndex.clamp(0, pageCount - 1);
    if (page != _focus) _failed.remove(page);
    _focus = page;
    if (mangaOcrDiagEnabled() && !_results.containsKey(page)) {
      _diagFocusAtMs.putIfAbsent(page, () => VideoDiagLog.instance.uptimeMs);
    }
    _pump();
  }

  /// 有人要第 [pageIndex] 页的文字（漫画朗读的当前页 / 预取页）。
  ///
  /// 与 [focus] 不同：不挪读者的识别窗口；无条件给这一页一次机会（含本轮失败过
  /// 的页——用户读到它 / 按重试就是要它）；保证这一页最终回调 [onPage] 或
  /// [onPageFailed] 之一（已识别的页同步交出最新结果）。已 [close] 时不回调：
  /// 关闭方自己负责落定等待者。
  void request(int pageIndex) {
    if (_closed) return;
    if (pageIndex < 0 || pageIndex >= pageCount) {
      onPageFailed?.call(pageIndex);
      return;
    }
    final MokuroImage? done = _results[pageIndex];
    if (done != null) {
      onPage(pageIndex, done);
      return;
    }
    _failed.remove(pageIndex);
    // 正在跑的就是它：跑完自然有结局，不再排队。
    if (_runningPage != pageIndex) _requested.add(pageIndex);
    _pump();
  }

  /// 停止调度并释放识别器。在跑的那页结果会被丢弃；大模型队列里没轮到的页
  /// 不再送，在途请求被中止。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    ai?.cancel();
    await _recognizer.close();
  }

  /// 本地结果已交出：把该页排进大模型队列，读完对同一页再交一次。
  void _enqueueAi(int pageIndex, MokuroImage local, File file) {
    final MangaStreamAiRefinement? stage = ai;
    if (stage == null) return;
    _aiQueue = _aiQueue.then((_) async {
      if (_closed) return;
      try {
        final MokuroImage? better = await stage.refine(local, file);
        if (better == null || _closed) return;
        _results[pageIndex] = better;
        onPage(pageIndex, better);
      } on Object catch (error, stack) {
        // 大模型失败只是少了一次改进，读者手里的本地结果照常可用；不打扰读者，
        // 只记日志（与整卷任务的跟随步骤同一口径）。
        if (!_closed) onAiError?.call(error, stack);
      }
    });
  }

  /// 诊断：一页的取页图 / 识别耗时，以及读者翻到它之后等了多久。
  void _diagPage(int pageIndex, String outcome, Stopwatch watch, int? fetchMs) {
    final int totalMs = watch.elapsedMilliseconds;
    final int? focusAt = _diagFocusAtMs.remove(pageIndex);
    final String timing = fetchMs == null
        ? 'total=${totalMs}ms'
        : 'fetch=${fetchMs}ms recognize=${totalMs - fetchMs}ms';
    final String focusWait = focusAt == null
        ? ''
        : ' focus-wait=${VideoDiagLog.instance.uptimeMs - focusAt}ms';
    mangaOcrDiag(
      'stream page=$pageIndex outcome=$outcome $timing$focusWait $diagSnapshot',
      level: outcome != 'ok' || totalMs >= kMangaOcrSlowPageMs
          ? VideoDiagLevel.warn
          : VideoDiagLevel.v,
    );
  }

  int? _nextPage() {
    // 有人点名要的页先跑（[request] 已清掉它的失败标记，且已识别的页不会进来）。
    for (final int page in _requested) {
      if (page != _runningPage) return page;
    }
    if (_focus < 0) return null;
    final int last = (_focus + lookahead).clamp(0, pageCount - 1);
    for (int page = _focus; page <= last; page++) {
      if (!_results.containsKey(page) && !_failed.contains(page)) return page;
    }
    return null;
  }

  void _pump() {
    if (_running || _closed) return;
    final int? page = _nextPage();
    if (page == null) return;
    _running = true;
    _runningPage = page;
    _requested.remove(page);
    onBusyChanged?.call(true);
    unawaited(_run(page));
  }

  Future<void> _run(int pageIndex) async {
    final Stopwatch? watch = mangaOcrDiagEnabled()
        ? (Stopwatch()..start())
        : null;
    try {
      final File? file = await pageFile(pageIndex);
      if (_closed) return;
      if (file == null) {
        _failed.add(pageIndex);
        onPageFailed?.call(pageIndex);
        if (watch != null) _diagPage(pageIndex, 'no-file', watch, null);
        return;
      }
      final int fetchMs = watch?.elapsedMilliseconds ?? 0;
      final MokuroImage page = await _recognizer.recognize(file);
      if (_closed) return;
      if (watch != null) _diagPage(pageIndex, 'ok', watch, fetchMs);
      _results[pageIndex] = page;
      onPage(pageIndex, page);
      _enqueueAi(pageIndex, page, file);
    } on Object catch (error, stack) {
      if (_closed) return;
      _failed.add(pageIndex);
      if (watch != null) _diagPage(pageIndex, 'error', watch, null);
      onPageFailed?.call(pageIndex);
      onError?.call(error, stack);
    } finally {
      _running = false;
      _runningPage = null;
      if (!_closed) {
        final bool more = _nextPage() != null;
        if (!more) onBusyChanged?.call(false);
        _pump();
      }
    }
  }
}
