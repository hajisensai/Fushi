import 'dart:async';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/manga_ocr_diag.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/feedback/feedback_video_diag_log.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_stream_ocr.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// 拍板台 CL9cgrzfJ1：漫画 OCR 计时诊断。反馈「OCR 开着翻页越来越慢、重进才恢复」
/// 附来的日志里没有一行漫画 OCR 计时 / 队列记录，根因无从判断。这里钉住：诊断开着时
/// 整卷任务（注册表）、直读识别、阅读器热替换都有计时行，关着时一行不写；行里不带
/// 路径 / 书名；类别登记进反馈白名单。
void main() {
  tearDown(VideoDiagLog.instance.resetForTesting);

  List<String> diagLines() => VideoDiagLog.instance.lines
      .where((String l) => l.contains('[${VideoDiagCategory.mangaOcr}]'))
      .toList();

  group('MangaOcrJobDiagTrace', () {
    late int now;
    late List<(VideoDiagLevel, String)> out;
    late MangaOcrJobDiagTrace trace;

    setUp(() {
      now = 1000;
      out = <(VideoDiagLevel, String)>[];
      trace = MangaOcrJobDiagTrace(
        id: 7,
        engine: 'localOnnx',
        clock: () => now,
        sink: (VideoDiagLevel level, String message) =>
            out.add((level, message)),
      );
    });

    test('逐页间隔、剩余页数与改道等待', () {
      trace.queued(waitMs: 250, queuedAhead: 1);
      now = 1400;
      trace.focusRequested('p5');
      trace.focusRequested('p5'); // 重复翻同一页只记第一次的时刻。
      now = 1800;
      trace.progress(
        pagesDone: 1,
        pagesTotal: 10,
        uploading: false,
        pageIndex: 0,
        pageId: 'p0',
      );
      now = 3000;
      trace.progress(
        pagesDone: 2,
        pagesTotal: 10,
        uploading: false,
        pageIndex: 5,
        pageId: 'p5',
      );
      final List<String> messages = out
          .map(((VideoDiagLevel, String) e) => e.$2)
          .toList();
      expect(
        messages[0],
        'job#7 engine=localOnnx queue-wait=250ms queued-ahead=1',
      );
      expect(
        messages[3],
        contains('page idx=0 done=1/10 remaining=9 dt=800ms'),
      );
      expect(messages[3], contains('pending-focus=1'));
      expect(messages[3], isNot(contains('focus-wait')));
      expect(
        messages[4],
        contains('page idx=5 done=2/10 remaining=8 dt=1200ms'),
      );
      expect(messages[4], contains('focus-wait=1600ms pending-focus=0'));
    });

    test('单页超过阈值记 warn；结局只记一次并带汇总', () {
      now += kMangaOcrSlowPageMs;
      trace.progress(
        pagesDone: 1,
        pagesTotal: 2,
        uploading: false,
        pageIndex: 0,
        pageId: 'p0',
      );
      expect(out.last.$1, VideoDiagLevel.warn);
      trace.focusRequested('p1');
      trace.ended('cancelled');
      trace.ended('done');
      trace.progress(pagesDone: 2, pagesTotal: 2, uploading: false);
      final List<String> ends = out
          .map(((VideoDiagLevel, String) e) => e.$2)
          .where((String m) => m.contains(' end '))
          .toList();
      expect(ends, hasLength(1));
      expect(ends.single, contains('outcome=cancelled'));
      expect(ends.single, contains('pages=1 avg=${kMangaOcrSlowPageMs}ms'));
      expect(ends.single, contains('unserved-focus=1'));
    });

    test('诊断关着时 begin 返回 null（零开销）', () {
      expect(
        MangaOcrJobDiagTrace.begin(engine: 'localOnnx', runningJobs: 1),
        isNull,
      );
      VideoDiagLog.instance.enableForTesting();
      expect(
        MangaOcrJobDiagTrace.begin(engine: 'localOnnx', runningJobs: 1),
        isNotNull,
      );
    });
  });

  group('注册表接线', () {
    Future<List<String>> runJob({required bool enabled}) async {
      if (enabled) VideoDiagLog.instance.enableForTesting();
      final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
      final StreamController<MangaOcrBackgroundEvent> source =
          StreamController<MangaOcrBackgroundEvent>();
      final MangaOcrRunningJob? running = await registry.enqueue(
        job: MangaOcrBackgroundJob(
          bookKey: 'C:/私人书库/魔法少女',
          managedDirectory: 'C:/私人书库/魔法少女/vol2',
          engine: MangaOcrEngineId.localOnnx,
          events: source.stream,
        ),
        mangaJsonPath: 'C:/私人书库/魔法少女/manga.json',
      );
      running!.focusPage('images/p3.jpg');
      source.add(
        const MangaOcrBackgroundEvent.progress(
          pagesDone: 1,
          pagesTotal: 4,
          pageIndex: 3,
          page: MokuroImage(
            url: 'images/p3.jpg',
            size: MokuroSize(100, 150),
            blocks: <MokuroBlock>[],
          ),
        ),
      );
      await pumpEventQueue();
      await registry.cancel(running.bookKey);
      await source.close();
      await pumpEventQueue();
      return diagLines();
    }

    test('开着：start / 排队 / 逐页 / 改道等待 / 结局都有，且不带路径', () async {
      final List<String> lines = await runJob(enabled: true);
      final String joined = lines.join('\n');
      expect(joined, contains('engine=localOnnx start running-jobs=1'));
      expect(joined, contains('queue-wait='));
      expect(joined, contains('page idx=3 done=1/4 remaining=3'));
      expect(joined, contains('focus-wait='));
      expect(joined, contains('end outcome=cancelled'));
      expect(joined, isNot(contains('私人书库')));
      expect(joined, isNot(contains('p3.jpg')));
    });

    test('关着：一行不写', () async {
      expect(await runJob(enabled: false), isEmpty);
    });
  });

  group('直读识别接线', () {
    test('每页记取页图 / 识别耗时、改道等待与缓存快照', () async {
      VideoDiagLog.instance.enableForTesting();
      final Directory dir = await Directory.systemTemp.createTemp('mocr_diag');
      addTearDown(() => dir.delete(recursive: true));
      final File file = File('${dir.path}/p0.png')..writeAsBytesSync(<int>[0]);
      final Completer<void> done = Completer<void>();
      final MangaStreamPageOcr ocr = MangaStreamPageOcr(
        pageCount: 1,
        pageFile: (int _) async => file,
        recognizer: _InstantRecognizer(),
        onPage: (int _, MokuroImage _) {
          if (!done.isCompleted) done.complete();
        },
      );
      addTearDown(ocr.close);
      ocr.focus(0);
      await done.future;
      final String line = diagLines().single;
      expect(line, contains('stream page=0 outcome=ok fetch='));
      expect(line, contains('recognize='));
      expect(line, contains('focus-wait='));
      expect(line, contains('cached=0 requested=0'));
      expect(line, isNot(contains(dir.path)));
    });
  });

  group('类别登记表', () {
    test('VideoDiagCategory 的每个类别都在 feedbackSafe 里登记', () {
      // 按语法树取 VideoDiagCategory 里声明类型为 String 的 static const 字段初值
      // （feedbackSafe 这张 Map 本身不是类别；不拿正则抠原文，regex_declaration_body_guard_test）。
      final CompilationUnitMember category = DartSource.file(
        'lib/src/diagnostics/video_diag_log.dart',
      ).typeDeclaration('VideoDiagCategory');
      final List<String> declared = <String>[
        for (final FieldDeclaration f in nodesOf<FieldDeclaration>(category))
          if (f.isStatic &&
              f.fields.isConst &&
              f.fields.type?.toSource() == 'String')
            for (final VariableDeclaration v in f.fields.variables)
              if (v.initializer case final Expression init?) stringValue(init),
      ];
      expect(declared, isNotEmpty);
      expect(
        VideoDiagCategory.feedbackSafe.keys.toSet(),
        declared.toSet(),
        reason: '新类别要在 feedbackSafe 里登记能否进反馈附件',
      );
    });

    test('漫画 OCR 计时行随反馈附件带走，查词行仍不带', () {
      expect(
        kFeedbackVideoDiagCategories,
        contains(VideoDiagCategory.mangaOcr),
      );
      expect(
        kFeedbackVideoDiagCategories,
        isNot(contains(VideoDiagCategory.lookup)),
      );
      final List<String> kept = videoDiagFeedbackLines(
        '2026-12-06 10:00:00.000000 [    1.000][v][mangaocr] job#1 engine=localOnnx page idx=3 dt=900ms\n'
        '2026-12-06 10:00:00.100000 [    1.100][v][lookup] begin term=秘密\n',
      );
      expect(kept, hasLength(1));
      expect(kept.single, contains('[mangaocr] job#1'));
    });
  });

  group('阅读器接线（源码守卫）', () {
    String code(String path) => maskComments(File(path).readAsStringSync());

    test('漫画阅读页随生命周期起停帧耗时探针', () {
      final String src = code(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      );
      expect(src, contains("VideoFrameTimingProbe(\n    label: 'manga',"));
      // 起停配对由 onTeardown 登记：initState 起探针并登记 stop，dispose 开头第一件事
      // 就释放这条登记（停探针排在 dispose 开头）。
      final int start = src.indexOf('_frameProbe.start();');
      final int register = src.indexOf(
        '_frameProbeRelease = onTeardown(_frameProbe.stop);',
      );
      expect(start, greaterThan(-1));
      expect(register, greaterThan(start), reason: '起探针之后登记 stop');
      final int dispose = src.indexOf('void dispose() {');
      final int release = src.indexOf('_frameProbeRelease.release();', dispose);
      expect(dispose, greaterThan(-1));
      expect(release, greaterThan(dispose));
      expect(release - dispose, lessThan(80), reason: '停探针排在 dispose 开头');
    });

    test('翻页快照与热替换计时都在，且先判开关再拼串', () {
      final String src = code(
        'lib/src/media/manga/reader/page/manga_reader_ocr_controller.dart',
      );
      expect(src, contains('if (mangaOcrDiagEnabled()) _diagTurn(pageIndex);'));
      expect(src, contains("_diagApplied('volume', pageIndex, watch, setMs)"));
      expect(src, contains("_diagApplied('page', pageIndex, watch, setMs)"));
      expect(src, contains('mangaImageCacheSnapshot()'));
    });
  });
}

class _InstantRecognizer implements MangaStreamPageRecognizer {
  @override
  Future<MokuroImage> recognize(File pageFile) async => const MokuroImage(
    url: 'p0.png',
    size: MokuroSize(100, 150),
    blocks: <MokuroBlock>[],
  );

  @override
  Future<MokuroImage> recognizePixels(
    OcrRgbaImage image, {
    required String url,
  }) => throw UnimplementedError();

  @override
  Future<void> close() async {}
}
