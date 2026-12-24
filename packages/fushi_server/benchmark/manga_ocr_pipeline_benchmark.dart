// 漫画整卷 OCR 流水线分阶段耗时与内存峰值基准（#5568）。
//
// 用真实 ONNX 模型跑生产装配（MangaOcrPipeline + RT-DETR + PP-OCR 行检测 + CTC 逐列识别 +
// 整页补扫），不带模型也不带漫画页：两者都由参数指过去。量性能用 AOT（在
// packages/fushi_server 下）：
//   dart compile exe benchmark/manga_ocr_pipeline_benchmark.dart -o <exe>
//   FUSHI_COMPUTE_LIB=<release 版 fushi_compute> <exe> --dir=<页图目录> --models=<模型目录>
//
// 选项：
//   --dir=<目录>            页图；有子目录时每个子目录算一类，分开出数。
//   --models=<目录>         RT-DETR 检测、PP-OCR 行检测、CTC 识别三个 .onnx 与字典。
//   --ort=<路径>            onnxruntime 动态库（默认走 ASR_ONNXRUNTIME_LIB 或系统查找）。
//   --max-pages=<N>         每类最多几页（默认 5）。
//   --warmup=<N>            计时前先跑几页（默认 1）。
//   --ignore-furigana       开「忽略振假名」（多走一步按墨迹裁注音）。
//   --stages                另在同一批页面与检出框上逐项量推理以外的各步。会把内存峰值
//                           推高，要看内存就不要带它。
//   --dump-digest=<文件>    把每页的文字、框、顺序写成 JSON。
//   --verify-digest=<文件>  与先前写下的 JSON 逐字比对，不一致退出码 1。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart';
import 'package:fushi_engine/ocr/charspot_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/ctc_column_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart';
import 'package:fushi_engine/ocr/manga_ocr_service_impl.dart';
import 'package:fushi_engine/ocr/nar_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/ocr/ocr_line_layout.dart';
import 'package:fushi_engine/ocr/ocr_page_tiling.dart';
import 'package:fushi_engine/ocr/ocr_ruby_trim.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi_engine/ocr/page_text_sweep.dart';
import 'package:fushi_engine/ocr/ppocr_line_detector.dart';
import 'package:fushi_engine/ocr/ppocr_line_recognizer.dart';
import 'package:fushi_engine/ocr/reading_order.dart';
import 'package:fushi_engine/ocr/routing_ocr_recognizer.dart';
import 'package:fushi_engine/ocr/text_detector.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final _BenchOptions options = _BenchOptions.parse(args);
  final Map<String, List<File>> groups = _collectImageGroups(
    Directory(options.inputDir),
    maxPagesPerGroup: options.maxPages,
  );
  if (groups.isEmpty) {
    stderr.writeln('No images found under ${options.inputDir}');
    exitCode = 2;
    return;
  }

  final _ModelBundle models = _resolveModelBundle(options.modelsDir);
  final String? ortLibrary = options.ortLibrary;

  stdout.writeln('=== Fushi Manga OCR Pipeline Benchmark (#5568) ===');
  stdout.writeln(
    'platform=${Platform.operatingSystem} '
    'cpus=${Platform.numberOfProcessors} '
    'dart=${Platform.version.split(' ').first}',
  );
  stdout.writeln('ignoreFurigana=${options.ignoreFurigana}');
  stdout.writeln(
    'rss_start=${_fmtMiB(ProcessInfo.currentRss)} '
    'max_rss_start=${_fmtMiB(ProcessInfo.maxRss)}',
  );

  final OcrSessionFactory factory = FfiOnnxSessionFactory(
    logName: kOcrLogName,
    libraryPathOverride: ortLibrary,
    resolveInputs: (Map<String, OnnxTensor> inputs, List<String> names) =>
        resolveOcrSessionInputs(inputs: inputs, sessionInputNames: names),
  );
  final int? intraThreads = ocrIntraOpNumThreads(
    platform: resolveOcrPlatform(Platform.operatingSystem),
    processorCount: Platform.numberOfProcessors,
  );

  final Stopwatch initSw = Stopwatch()..start();
  final _TimedOcrSession detSession = _TimedOcrSession(
    await factory.createSession(
      models.detectorPath,
      providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
      intraOpNumThreads: intraThreads,
    ),
  );
  final _TimedOcrSession ppDetSession = _TimedOcrSession(
    await factory.createSession(
      models.ppDetPath,
      providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
      intraOpNumThreads: intraThreads,
    ),
  );
  final _TimedOcrSession ctcRecSession = _TimedOcrSession(
    await factory.createSession(
      models.ctcRecPath,
      providers: const <OcrExecutionProvider>[OcrExecutionProvider.cpu],
      intraOpNumThreads: intraThreads,
    ),
  );
  final List<String> vocab = buildPpOcrCtcVocab(
    parseCharacterDict(
      await File(models.dictPath).readAsString(),
      models.dictFormat,
    ),
  );
  initSw.stop();
  stdout.writeln(
    'session_init=${_fmtMs(initSw.elapsedMicroseconds)} '
    'intraThreads=$intraThreads '
    'rss_after_init=${_fmtMiB(ProcessInfo.currentRss)} '
    'max_rss_after_init=${_fmtMiB(ProcessInfo.maxRss)}',
  );

  final TextDetector detector = TextDetector(detSession);
  final PpOcrLineDetector lineDetector = PpOcrLineDetector(ppDetSession);
  final PpOcrLineRecognizer lineRecognizer = PpOcrLineRecognizer(
    ctcRecSession,
    vocab: vocab,
  );
  final CtcColumnOcrRecognizer primary = CtcColumnOcrRecognizer(
    lineDetector: lineDetector,
    lineRecognizer: lineRecognizer,
    ignoreFurigana: options.ignoreFurigana,
  );
  final RoutingOcrRecognizer recognizer = RoutingOcrRecognizer(
    mangaOcr: primary,
    lineDetector: lineDetector,
    lineRecognizer: lineRecognizer,
  );
  final PpOcrPageTextSweeper sweeper = PpOcrPageTextSweeper(
    lineDetector: lineDetector,
    lineRecognizer: lineRecognizer,
  );
  final MangaOcrPipeline pipeline = MangaOcrPipeline(
    detector: detector,
    recognizer: recognizer,
    sweeper: sweeper,
  );

  try {
    // Warmup
    final List<File> allFiles = <File>[
      for (final List<File> list in groups.values) ...list,
    ];
    for (int i = 0; i < math.min(options.warmup, allFiles.length); i++) {
      final img.Image page = await decodeMangaPageFile(allFiles[i]);
      await pipeline.processPage(pageIndex: i, image: page);
    }
    detSession.reset();
    ppDetSession.reset();
    ctcRecSession.reset();

    final _VolumeTotals grandTotal = _VolumeTotals('ALL');
    final _MicroBreakdown microTotal = _MicroBreakdown();
    final Map<String, Object?> digestPages = <String, Object?>{};

    for (final MapEntry<String, List<File>> entry in groups.entries) {
      final _VolumeTotals groupTotal = _VolumeTotals(entry.key);
      for (int i = 0; i < entry.value.length; i++) {
        final File file = entry.value[i];
        detSession.reset();
        ppDetSession.reset();
        ctcRecSession.reset();

        final Stopwatch decodeSw = Stopwatch()..start();
        final img.Image page = await decodeMangaPageFile(file);
        decodeSw.stop();
        final int decodeUs = decodeSw.elapsedMicroseconds;

        final Stopwatch pageSw = Stopwatch()..start();
        final OcrPageResult result = await pipeline.processPage(
          pageIndex: i,
          image: page,
        );
        pageSw.stop();
        final int pipelineUs = pageSw.elapsedMicroseconds;
        digestPages['${entry.key}/${p.basename(file.path)}'] =
            _serializePageResult(result);

        final _PageMetrics metrics = _PageMetrics(
          width: page.width,
          height: page.height,
          blocks: result.blocks.length,
          lines: result.blocks.fold<int>(
            0,
            (int acc, OcrBlock b) =>
                acc + (b.lineBoxes?.length ?? b.lines.length),
          ),
          chars: result.blocks.fold<int>(
            0,
            (int acc, OcrBlock b) => acc + b.text.length,
          ),
          decodeUs: decodeUs,
          pipelineUs: pipelineUs,
          detInferUs: detSession.inferUs,
          detCalls: detSession.calls,
          ppDetInferUs: ppDetSession.inferUs,
          ppDetCalls: ppDetSession.calls,
          ctcRecInferUs: ctcRecSession.inferUs,
          ctcRecCalls: ctcRecSession.calls,
        );
        groupTotal.add(metrics);
        grandTotal.add(metrics);

        // 细粒度非推理阶段归因（复现同页同框的纯计算与拷贝耗时）。
        if (options.stages) {
          _measureMicroStages(
            page: page,
            result: result,
            ignoreFurigana: options.ignoreFurigana,
            out: microTotal,
          );
        }
      }
      _printGroupSummary(groupTotal);
      await stdout.flush();
    }

    stdout.writeln('');
    stdout.writeln('=== Volume Totals (${grandTotal.pages} pages) ===');
    _printGroupSummary(grandTotal);
    stdout.writeln(
      'rss_end=${_fmtMiB(ProcessInfo.currentRss)} '
      'max_rss_peak=${_fmtMiB(ProcessInfo.maxRss)}',
    );
    if (options.stages) {
      stdout.writeln('');
      _printMicroBreakdown(microTotal, grandTotal);
    }

    final String digestJson = const JsonEncoder.withIndent(
      '  ',
    ).convert(digestPages);
    if (options.dumpDigestPath != null) {
      await File(options.dumpDigestPath!).writeAsString(digestJson);
      stdout.writeln('digest_written=${options.dumpDigestPath}');
    }
    if (options.verifyDigestPath != null) {
      final String expected = await File(
        options.verifyDigestPath!,
      ).readAsString();
      if (expected == digestJson) {
        stdout.writeln(
          'digest_verify=EXACT_MATCH (${digestPages.length} pages)',
        );
      } else {
        stderr.writeln(
          'digest_verify=MISMATCH against ${options.verifyDigestPath}',
        );
        exitCode = 1;
      }
    }
    await stdout.flush();
  } finally {
    await detSession.close();
    await ppDetSession.close();
    await ctcRecSession.close();
  }
}

// 以下四个是识别器里「框 → 模型输入」那一步，含裁剪（与竖列转向）。
void _lineDetectorInput(img.Image page, OcrRect box) =>
    ppDetPrepareInput(page, crop: cropOcrBlock(page, box)!.bounds);

void _lineRecognizerInput(
  img.Image page,
  OcrRect line, {
  required bool vertical,
}) => ppRecPreprocess(
  page,
  crop: cropOcrBlock(page, line)!.bounds,
  rotateCcw90: vertical,
);

void _charspotInput(img.Image page, OcrRect box) => charspotPreprocess(
  page,
  crop: cropOcrBlock(page, box)!.bounds,
  budget: kCharspotSmallCellBudget,
);

void _narInput(img.Image page, OcrRect box) =>
    narPreprocess(page, crop: cropOcrBlock(page, box)!.bounds);

void _measureMicroStages({
  required img.Image page,
  required OcrPageResult result,
  required bool ignoreFurigana,
  required _MicroBreakdown out,
}) {
  final List<OcrRect> blockBoxes = <OcrRect>[
    for (final OcrBlock b in result.blocks) b.box,
  ];
  // 1. RT-DETR preprocess (full page -> 640x640 CHW)
  final Stopwatch sw = Stopwatch()..start();
  final LetterboxTransform tf = computeLetterbox(page.width, page.height);
  rtdetrPreprocess(page, tf);
  out.rtdetrPreprocessUs += sw.elapsedMicroseconds;

  // 2. Reading order sort
  sw
    ..reset()
    ..start();
  computeReadingOrder(blockBoxes, rightToLeft: true);
  out.readingOrderUs += sw.elapsedMicroseconds;

  // 3. Per-block direct crop + PP-det preprocess + Charspot/NAR preprocess
  for (final OcrBlock block in result.blocks) {
    if (cropOcrBlock(page, block.box) == null) continue;
    out.blockCrops++;

    sw
      ..reset()
      ..start();
    _lineDetectorInput(page, block.box);
    out.ppDetPreprocessUs += sw.elapsedMicroseconds;

    sw
      ..reset()
      ..start();
    _charspotInput(page, block.box);
    out.charspotPreprocessUs += sw.elapsedMicroseconds;

    sw
      ..reset()
      ..start();
    _narInput(page, block.box);
    out.narPreprocessUs += sw.elapsedMicroseconds;

    final List<OcrRect> lines = block.lineBoxes ?? <OcrRect>[block.box];
    if (lines.length >= 2) {
      sw
        ..reset()
        ..start();
      final bool vertical = voteOcrLineOrientation(lines) ?? block.vertical;
      final List<OcrRect> geomKept = dropOcrRubyLines(
        lines,
        vertical: vertical,
      );
      orderOcrLinesForReading(
        mergeOcrLineFragments(
          absorbOcrCrossLines(geomKept, vertical: vertical),
          vertical: vertical,
        ),
        vertical: vertical,
      );
      out.lineLayoutGeomUs += sw.elapsedMicroseconds;

      sw
        ..reset()
        ..start();
      dropOcrRubyLinesByInk(page, lines, vertical: vertical);
      out.rubyInkFilterUs += sw.elapsedMicroseconds;
    }

    for (final OcrRect line in lines) {
      if (ignoreFurigana) {
        sw
          ..reset()
          ..start();
        trimOcrRubyBands(page, line, vertical: block.vertical);
        out.rubyBandTrimUs += sw.elapsedMicroseconds;
      }

      if (cropOcrBlock(page, line) == null) continue;
      out.lineCrops++;

      sw
        ..reset()
        ..start();
      _lineRecognizerInput(page, line, vertical: block.vertical);
      out.ppRecPreprocessUs += sw.elapsedMicroseconds;
    }
  }

  // 4. Page tiling & merge
  sw
    ..reset()
    ..start();
  final List<OcrRect> tiles = planOcrPageTiles(page.width, page.height);
  if (tiles.isNotEmpty && result.blocks.isNotEmpty) {
    final List<OcrTextLine> tiledLines = <OcrTextLine>[];
    for (int t = 0; t < tiles.length; t++) {
      final OcrRect tile = tiles[t];
      for (final OcrBlock b in result.blocks) {
        final List<OcrRect> lbs = b.lineBoxes ?? <OcrRect>[b.box];
        for (int k = 0; k < lbs.length; k++) {
          final OcrRect r = lbs[k];
          if (r.horizontalOverlaps(tile) && r.verticalOverlaps(tile)) {
            tiledLines.add(
              OcrTextLine(
                text: k < b.lines.length ? b.lines[k] : b.text,
                rect: r,
                tile: t,
              ),
            );
          }
        }
      }
    }
    mergeTiledOcrLines(tiledLines, tiles);
  }
  out.pageTilingMergeUs += sw.elapsedMicroseconds;
}

void _printGroupSummary(_VolumeTotals t) {
  if (t.pages == 0) return;
  final int totalUs = t.decodeUs + t.pipelineUs;
  final int inferUs = t.detInferUs + t.ppDetInferUs + t.ctcRecInferUs;
  final int nonInferPipelineUs = math.max(0, t.pipelineUs - inferUs);
  final int nonInferTotalUs = t.decodeUs + nonInferPipelineUs;
  final double inferPct = totalUs == 0 ? 0 : inferUs * 100.0 / totalUs;
  final double decodePct = totalUs == 0 ? 0 : t.decodeUs * 100.0 / totalUs;
  final double nonInferPipePct = totalUs == 0
      ? 0
      : nonInferPipelineUs * 100.0 / totalUs;

  stdout.writeln(
    '[${t.name}] pages=${t.pages} '
    'avgDim=${(t.sumWidth / t.pages).round()}x${(t.sumHeight / t.pages).round()} '
    'blocks=${t.blocks} (${(t.blocks / t.pages).toStringAsFixed(1)}/p) '
    'lines=${t.lines} (${(t.lines / t.pages).toStringAsFixed(1)}/p) '
    'chars=${t.chars}',
  );
  stdout.writeln(
    '  total=${_fmtMs(totalUs)} (${_fmtMs(totalUs ~/ t.pages)}/p) | '
    'decode=${_fmtMs(t.decodeUs)} (${decodePct.toStringAsFixed(1)}%) | '
    'infer=${_fmtMs(inferUs)} (${inferPct.toStringAsFixed(1)}%) | '
    'nonInferPipeline=${_fmtMs(nonInferPipelineUs)} (${nonInferPipePct.toStringAsFixed(1)}%) | '
    'allNonInfer=${_fmtMs(nonInferTotalUs)} (${(100 - inferPct).toStringAsFixed(1)}%)',
  );
  stdout.writeln(
    '  infer split: '
    'rtdetr=${_fmtMs(t.detInferUs)} (${t.detCalls}x) | '
    'ppdet=${_fmtMs(t.ppDetInferUs)} (${t.ppDetCalls}x) | '
    'ctcrec=${_fmtMs(t.ctcRecInferUs)} (${t.ctcRecCalls}x)',
  );
}

void _printMicroBreakdown(_MicroBreakdown m, _VolumeTotals total) {
  final int e2eUs = math.max(1, total.decodeUs + total.pipelineUs);
  String row(String name, int us, {String extra = ''}) {
    final double perPageMs = us / math.max(1, total.pages) / 1000.0;
    final double pctE2e = us * 100.0 / e2eUs;
    return '  ${name.padRight(28)} '
        'total=${_fmtMs(us).padLeft(10)}  '
        'avg=${perPageMs.toStringAsFixed(2).padLeft(7)} ms/p  '
        'e2e=${pctE2e.toStringAsFixed(2).padLeft(6)}%$extra';
  }

  stdout.writeln(
    '=== Non-Inference Sub-Stage Breakdown '
    '(${total.pages} pages, ${m.blockCrops} block crops, ${m.lineCrops} line crops) ===',
  );
  stdout.writeln(row('decode', total.decodeUs));
  stdout.writeln(row('page detector input', m.rtdetrPreprocessUs));
  stdout.writeln(row('reading order', m.readingOrderUs));
  stdout.writeln(row('block -> line detector input', m.ppDetPreprocessUs));
  stdout.writeln(row('line layout', m.lineLayoutGeomUs));
  stdout.writeln(row('drop ruby lines by ink', m.rubyInkFilterUs));
  stdout.writeln(row('trim ruby bands', m.rubyBandTrimUs));
  stdout.writeln(row('line -> recognizer input', m.ppRecPreprocessUs));
  stdout.writeln(row('page tiling + merge', m.pageTilingMergeUs));
  stdout.writeln(
    '  --- Alternative Recognizer Preprocessors (same block crops) ---',
  );
  stdout.writeln(
    row(
      'block -> charspot input',
      m.charspotPreprocessUs,
      extra: '  (${m.blockCrops} blocks)',
    ),
  );
  stdout.writeln(
    row(
      'block -> nar input',
      m.narPreprocessUs,
      extra: '  (${m.blockCrops} blocks)',
    ),
  );
}

class _TimedOcrSession implements OcrSession {
  _TimedOcrSession(this._inner);

  final OcrSession _inner;
  int inferUs = 0;
  int calls = 0;

  void reset() {
    inferUs = 0;
    calls = 0;
  }

  @override
  Future<Map<String, OcrTensor>> run(Map<String, OcrTensor> inputs) async {
    final Stopwatch sw = Stopwatch()..start();
    final Map<String, OcrTensor> out = await _inner.run(inputs);
    sw.stop();
    inferUs += sw.elapsedMicroseconds;
    calls++;
    return out;
  }

  @override
  Future<void> close() => _inner.close();
}

class _PageMetrics {
  const _PageMetrics({
    required this.width,
    required this.height,
    required this.blocks,
    required this.lines,
    required this.chars,
    required this.decodeUs,
    required this.pipelineUs,
    required this.detInferUs,
    required this.detCalls,
    required this.ppDetInferUs,
    required this.ppDetCalls,
    required this.ctcRecInferUs,
    required this.ctcRecCalls,
  });

  final int width;
  final int height;
  final int blocks;
  final int lines;
  final int chars;
  final int decodeUs;
  final int pipelineUs;
  final int detInferUs;
  final int detCalls;
  final int ppDetInferUs;
  final int ppDetCalls;
  final int ctcRecInferUs;
  final int ctcRecCalls;
}

class _VolumeTotals {
  _VolumeTotals(this.name);

  final String name;
  int pages = 0;
  int sumWidth = 0;
  int sumHeight = 0;
  int blocks = 0;
  int lines = 0;
  int chars = 0;
  int decodeUs = 0;
  int pipelineUs = 0;
  int detInferUs = 0;
  int detCalls = 0;
  int ppDetInferUs = 0;
  int ppDetCalls = 0;
  int ctcRecInferUs = 0;
  int ctcRecCalls = 0;

  void add(_PageMetrics m) {
    pages++;
    sumWidth += m.width;
    sumHeight += m.height;
    blocks += m.blocks;
    lines += m.lines;
    chars += m.chars;
    decodeUs += m.decodeUs;
    pipelineUs += m.pipelineUs;
    detInferUs += m.detInferUs;
    detCalls += m.detCalls;
    ppDetInferUs += m.ppDetInferUs;
    ppDetCalls += m.ppDetCalls;
    ctcRecInferUs += m.ctcRecInferUs;
    ctcRecCalls += m.ctcRecCalls;
  }
}

class _MicroBreakdown {
  int blockCrops = 0;
  int lineCrops = 0;
  int rtdetrPreprocessUs = 0;
  int readingOrderUs = 0;
  int ppDetPreprocessUs = 0;
  int lineLayoutGeomUs = 0;
  int rubyInkFilterUs = 0;
  int rubyBandTrimUs = 0;
  int ppRecPreprocessUs = 0;
  int charspotPreprocessUs = 0;
  int narPreprocessUs = 0;
  int pageTilingMergeUs = 0;
}

class _ModelBundle {
  const _ModelBundle({
    required this.detectorPath,
    required this.ppDetPath,
    required this.ctcRecPath,
    required this.dictPath,
    required this.dictFormat,
  });

  final String detectorPath;
  final String ppDetPath;
  final String ctcRecPath;
  final String dictPath;
  final PpOcrCharacterDictFormat dictFormat;
}

class _BenchOptions {
  const _BenchOptions({
    required this.inputDir,
    required this.modelsDir,
    this.ortLibrary,
    this.maxPages = 5,
    this.ignoreFurigana = false,
    this.stages = false,
    this.warmup = 1,
    this.dumpDigestPath,
    this.verifyDigestPath,
  });

  final String inputDir;
  final String modelsDir;
  final String? ortLibrary;
  final int maxPages;
  final bool ignoreFurigana;
  final bool stages;
  final int warmup;
  final String? dumpDigestPath;
  final String? verifyDigestPath;

  static _BenchOptions parse(List<String> args) {
    String? inputDir;
    String? modelsDir;
    String? ortLibrary;
    int maxPages = 5;
    bool ignoreFurigana = false;
    bool stages = false;
    int warmup = 1;
    String? dumpDigestPath;
    String? verifyDigestPath;
    for (final String arg in args) {
      if (arg.startsWith('--dir=')) {
        inputDir = arg.substring('--dir='.length);
      } else if (arg.startsWith('--models=')) {
        modelsDir = arg.substring('--models='.length);
      } else if (arg.startsWith('--ort=')) {
        ortLibrary = arg.substring('--ort='.length);
      } else if (arg.startsWith('--max-pages=')) {
        maxPages = int.parse(arg.substring('--max-pages='.length));
      } else if (arg == '--ignore-furigana') {
        ignoreFurigana = true;
      } else if (arg == '--stages') {
        stages = true;
      } else if (arg.startsWith('--warmup=')) {
        warmup = int.parse(arg.substring('--warmup='.length));
      } else if (arg.startsWith('--dump-digest=')) {
        dumpDigestPath = arg.substring('--dump-digest='.length);
      } else if (arg.startsWith('--verify-digest=')) {
        verifyDigestPath = arg.substring('--verify-digest='.length);
      } else {
        throw ArgumentError('Unknown argument: $arg');
      }
    }
    if (inputDir == null || modelsDir == null) {
      throw ArgumentError('--dir and --models are required');
    }
    return _BenchOptions(
      inputDir: inputDir,
      modelsDir: modelsDir,
      ortLibrary: ortLibrary,
      maxPages: maxPages,
      ignoreFurigana: ignoreFurigana,
      stages: stages,
      warmup: warmup,
      dumpDigestPath: dumpDigestPath,
      verifyDigestPath: verifyDigestPath,
    );
  }
}

Map<String, Object?> _serializePageResult(OcrPageResult result) {
  List<double> rectJson(OcrRect r) => <double>[
    r.left,
    r.top,
    r.right,
    r.bottom,
  ];
  return <String, Object?>{
    'width': result.imageWidth,
    'height': result.imageHeight,
    'blocks': <Map<String, Object?>>[
      for (final OcrBlock b in result.blocks)
        <String, Object?>{
          'box': rectJson(b.box),
          'vertical': b.vertical,
          'text': b.text,
          'lines': b.lines,
          'lineBoxes': b.lineBoxes == null
              ? null
              : <List<double>>[
                  for (final OcrRect r in b.lineBoxes!) rectJson(r),
                ],
          'lineTilt': b.lineTilt,
          'score': b.score,
          'insideBubble': b.insideBubble,
          'confidence': b.confidence,
          'glyphs': b.glyphBoxes == null
              ? null
              : <Map<String, Object?>>[
                  for (final OcrGlyphBox g in b.glyphBoxes!)
                    <String, Object?>{
                      's': g.start,
                      'e': g.end,
                      'r': rectJson(g.rect),
                    },
                ],
        },
    ],
  };
}

_ModelBundle _resolveModelBundle(String dirPath) {
  final List<File> files = Directory(
    dirPath,
  ).listSync().whereType<File>().toList();
  File pick(String what, bool Function(String name) test) => files.firstWhere(
    (File f) => test(p.basename(f.path)),
    orElse: () => throw StateError('no $what under --models'),
  );
  const String detector = 'detector-v4-s_int8.onnx';
  const String lineDetector = 'ppocrv6_small_det.onnx';
  final String dict = pick(
    'character dictionary',
    (String n) => n.endsWith('.yml') || n.endsWith('.txt'),
  ).path;
  return _ModelBundle(
    detectorPath: pick(detector, (String n) => n == detector).path,
    ppDetPath: pick(lineDetector, (String n) => n == lineDetector).path,
    ctcRecPath: pick(
      'recognizer',
      (String n) => n.endsWith('.onnx') && n != detector && n != lineDetector,
    ).path,
    dictPath: dict,
    dictFormat: dict.endsWith('.yml')
        ? PpOcrCharacterDictFormat.paddleYaml
        : PpOcrCharacterDictFormat.plainText,
  );
}

Map<String, List<File>> _collectImageGroups(
  Directory root, {
  required int maxPagesPerGroup,
}) {
  const Set<String> exts = <String>{'.jpg', '.jpeg', '.png', '.webp'};
  bool isImage(File f) => exts.contains(p.extension(f.path).toLowerCase());
  final List<Directory> subdirs =
      root.listSync().whereType<Directory>().toList()
        ..sort((Directory a, Directory b) => a.path.compareTo(b.path));
  final Map<String, List<File>> result = <String, List<File>>{};
  if (subdirs.isNotEmpty) {
    for (final Directory sub in subdirs) {
      final List<File> files =
          sub.listSync().whereType<File>().where(isImage).toList()
            ..sort((File a, File b) => a.path.compareTo(b.path));
      if (files.isNotEmpty) {
        result[p.basename(sub.path)] = files.take(maxPagesPerGroup).toList();
      }
    }
  }
  if (result.isEmpty) {
    final List<File> files =
        root.listSync().whereType<File>().where(isImage).toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));
    if (files.isNotEmpty) {
      result[p.basename(root.path)] = files.take(maxPagesPerGroup).toList();
    }
  }
  return result;
}

String _fmtMs(int us) => '${(us / 1000.0).toStringAsFixed(1)} ms';

String _fmtMiB(int bytes) =>
    '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
