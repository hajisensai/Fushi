/// 拍板台 CL9cgrzfJ1（反馈「Windows 漫画 OCR 开着时翻页越来越慢、退出漫画重进才恢复」）
/// 的真机复现 + 回归：同一卷真实漫画在三种状态下各翻同样的页，量正文 WebView 的 DOM
/// 规模与翻页耗时。
///
///   A 没识别过（手动触发，无 OCR 层）；
///   B 开书自动整卷识别，停在首屏等它跑完，再翻页（反馈现场）；
///   C 退出重进（整卷已识别，文档按当前跨页重建）。
///
/// 回归断言钉的是机制而不是耗时（耗时只打印）：整卷任务跑到哪一页，正文文档里都只有
/// 眼前这一跨页挂着 OCR 字符节点——B 的 DOM 规模必须与 C 相同，不随识别过的页数涨。
///
/// 需要本机私有素材（版权页图与模型都不入库），缺素材时跳过：
///
///   OCR_MODEL_SEED=<本地 ONNX 模型目录（ocr_models/manga-ctc）>
///   MANGA_VOLUME_SEED=<卷目录副本：manga.json + images/；路径只用 ASCII>
///
/// 两个 dart-define 要经 `-Command` 传成数组（`-File` 会把逗号后的那个并进前一个的值）：
///
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -Command
///     "& .\tool\run_windows_itest.ps1 integration_test/manga_ocr_pageturn_perf_itest.dart
///        -KeepUserDirs -DartDefine 'OCR_MODEL_SEED=…','MANGA_VOLUME_SEED=…'"
///
/// 2026-12-14 本机实测（152 页真实卷，本机 ONNX，双页）：修复前 B 的文档 12148 个元素、
/// 翻页中位数 457 ms、最长一帧 518 ms，A / C 是 555～596 个元素、106 ms；修复后三态
/// 都是 ~600 个元素、104～106 ms。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show LocalProgressWrite, ReaderCharAnchor, ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart'
    show kDefaultMangaOcrLocalModel;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _modelSeed = String.fromEnvironment('OCR_MODEL_SEED');
const String _volumeSeed = String.fromEnvironment('MANGA_VOLUME_SEED');

/// 每个阶段翻多少跨页。
const int _turns = 30;

/// 递归复制并保留文件修改时间（逐页缓存按 mtime 校验）。
void _copyTree(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final FileSystemEntity entity in from.listSync(followLinks: false)) {
    final String target = p.join(to.path, p.basename(entity.path));
    if (entity is Directory) {
      _copyTree(entity, Directory(target));
    } else if (entity is File) {
      entity.copySync(target);
      File(target).setLastModifiedSync(entity.lastModifiedSync());
    }
  }
}

/// 正文文档的规模快照：元素总数、OCR 块数、挂着 OCR 块的页、屏上的页。
const String _domStatsJs = '''
(function () {
  var pages = Array.prototype.slice.call(document.querySelectorAll('.manga-page'));
  var withOcr = pages.filter(function (page) {
    return !!page.querySelector('.ocr-box');
  }).map(function (page) { return Number(page.dataset.page); });
  var visible = window.__mangaVisiblePages ? window.__mangaVisiblePages() : [];
  var loaded = visible.every(function (index) {
    var page = document.querySelector('.manga-page[data-page="' + index + '"]');
    return page && page.getAttribute('data-ocr-loaded') === '1';
  });
  return JSON.stringify({
    elements: document.getElementsByTagName('*').length,
    boxes: document.querySelectorAll('.ocr-box').length,
    ocrPages: withOcr,
    visible: visible,
    visibleLoaded: loaded
  });
})()
''';

/// 帧间隔记录器（每份文档装一次）：翻页期间最长的一帧能看出合成 / 布局卡顿。
const String _installFrameProbeJs = '''
(function () {
  if (window.__perfProbe) return 1;
  window.__perfProbe = { gaps: [], last: 0 };
  function loop(time) {
    var probe = window.__perfProbe;
    if (probe.last) probe.gaps.push(time - probe.last);
    probe.last = time;
    requestAnimationFrame(loop);
  }
  requestAnimationFrame(loop);
  return 1;
})()
''';

const String _drainFrameProbeJs = '''
(function () {
  var probe = window.__perfProbe;
  if (!probe) return JSON.stringify({ frames: 0, max: 0 });
  var gaps = probe.gaps;
  probe.gaps = [];
  var max = 0;
  for (var i = 0; i < gaps.length; i++) if (gaps[i] > max) max = gaps[i];
  return JSON.stringify({ frames: gaps.length, max: Math.round(max) });
})()
''';

final class _PhaseResult {
  _PhaseResult(this.name, this.before, this.after, this.turnMs, this.frameMax);

  final String name;
  final Map<String, Object?> before;
  final Map<String, Object?> after;
  final List<int> turnMs;
  final List<int> frameMax;

  int get medianTurnMs {
    final List<int> sorted = List<int>.of(turnMs)..sort();
    return sorted.isEmpty ? -1 : sorted[sorted.length ~/ 2];
  }

  int get maxTurnMs =>
      turnMs.isEmpty ? -1 : turnMs.reduce((int a, int b) => a > b ? a : b);

  int get maxFrameMs =>
      frameMax.isEmpty ? -1 : frameMax.reduce((int a, int b) => a > b ? a : b);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('whole-volume OCR keeps the reader document bounded', (
    WidgetTester tester,
  ) async {
    if (_modelSeed.isEmpty || _volumeSeed.isEmpty) {
      debugPrint(
        '[ocr-pageturn] OCR_MODEL_SEED / MANGA_VOLUME_SEED unset: skip',
      );
      return;
    }
    final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
    await launchFushiTestApp();
    final bool homeReady = await waitForHome(tester);
    FlutterError.onError = testErrorHandler;
    expect(homeReady, isTrue);
    final AppModel appModel = await readyAppModel(tester);

    // 模型装进隔离数据根里默认本地模型的目录（与生产同一个解析入口）。
    final Directory models = await kDefaultMangaOcrLocalModel.modelsDirectory();
    models.createSync(recursive: true);
    for (final FileSystemEntity entity in Directory(_modelSeed).listSync()) {
      if (entity is! File) continue;
      final File target = File(p.join(models.path, p.basename(entity.path)));
      if (!target.existsSync()) entity.copySync(target.path);
    }

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_ocr_pageturn_',
    );
    _copyTree(Directory(_volumeSeed), bookDir);
    // 回到「没识别过」：页表留着，文字块、整卷元数据与逐页缓存都去掉——缓存齐全时开书
    // 直接从缓存落定，根本不起整卷任务，测不到边识别边读的热替换。
    final Directory pageCache = Directory(
      p.join(bookDir.path, 'manga_ocr_out'),
    );
    if (pageCache.existsSync()) pageCache.deleteSync(recursive: true);
    final File mangaJson = File(p.join(bookDir.path, 'manga.json'));
    final Map<String, Object?> seed =
        (jsonDecode(mangaJson.readAsStringSync()) as Map)
            .cast<String, Object?>();
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[
      for (final Object? page in seed['pages']! as List<Object?>)
        <String, Object?>{
          ...(page! as Map).cast<String, Object?>(),
          'blocks': <Object?>[],
        },
    ];
    mangaJson.writeAsStringSync(jsonEncode(<String, Object?>{'pages': pages}));
    final int pageCount = pages.length;
    debugPrint('[ocr-pageturn] volume pages=$pageCount');

    final String key = 'ocr-pageturn-${DateTime.now().microsecondsSinceEpoch}';
    await appModel.database.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: 'OCR page turn fixture',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(bookDir.path),
        chapterCount: pageCount,
        chaptersJson: '[]',
        importedAt: DateTime.now().millisecondsSinceEpoch,
        format: const Value<String>('manga'),
      ),
    );
    final EpubBookRow book = await (appModel.database.select(
      appModel.database.epubBooks,
    )..where((table) => table.bookKey.equals(key))).getSingle();

    Future<void> setTrigger(String trigger) =>
        appModel.database.setMangaReaderOverride(book.uid, <String, Object?>{
          'mode': 'spread',
          'autoMode': false,
          'direction': 'ltr',
          'ocrTrigger': trigger,
        });

    Future<void> rewind() => ReaderProgressStore(appModel.database).commit(
      LocalProgressWrite(
        bookUid: book.uid,
        sectionIndex: 0,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.unmeasured,
      ),
    );

    Future<Object?> evaluate(String source) async {
      final dynamic reader = tester.state(find.byType(MangaFushiPage));
      // ignore: avoid_dynamic_calls
      return await reader.debugEvaluateJavascript(source) as Object?;
    }

    Future<Map<String, Object?>?> domStats() async {
      final Object? raw = await evaluate(_domStatsJs);
      if (raw is! String) return null;
      return (jsonDecode(raw) as Map).cast<String, Object?>();
    }

    List<int> intsOf(Object? value) => <int>[
      for (final Object? item in (value as List<Object?>?) ?? <Object?>[])
        (item! as num).toInt(),
    ];

    final NavigatorState navigator = appModel.navigatorKey.currentState!;

    Future<void> openReader() async {
      await rewind();
      final BuildContext context = navigator.context;
      if (!context.mounted) fail('navigator unmounted');
      unawaited(
        navigator.push(
          adaptivePageRoute<void>(
            context: context,
            builder: (BuildContext context) => FushiAppUiScaleNeutralizer(
              child: MangaFushiPage(item: null, bookKey: key),
            ),
          ),
        ),
      );
      for (int attempt = 0; attempt < 120; attempt++) {
        await tester.pump(const Duration(milliseconds: 250));
        if (find.byType(MangaFushiPage).evaluate().isEmpty) continue;
        final Map<String, Object?>? stats = await domStats();
        if (stats != null &&
            intsOf(stats['visible']).isNotEmpty &&
            stats['visibleLoaded'] == true) {
          await tester.pump(const Duration(seconds: 2));
          await evaluate(_installFrameProbeJs);
          return;
        }
      }
      fail('reader document never became ready');
    }

    Future<void> closeReader() async {
      navigator.popUntil((Route<dynamic> route) => route.isFirst);
      await tester.pump(const Duration(seconds: 3));
    }

    /// 往后翻 [_turns] 跨页，每步量「按键 → 新跨页在屏且它的 OCR 层已挂上」的墙钟。
    Future<_PhaseResult> measure(String name) async {
      final Map<String, Object?> before = (await domStats())!;
      final List<int> turnMs = <int>[];
      final List<int> frameMax = <int>[];
      List<int> visible = intsOf(before['visible']);
      await evaluate(_drainFrameProbeJs);
      for (int turn = 0; turn < _turns; turn++) {
        final Stopwatch clock = Stopwatch()..start();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        List<int>? landed;
        while (landed == null && clock.elapsed < const Duration(seconds: 20)) {
          await tester.pump(const Duration(milliseconds: 8));
          final Map<String, Object?>? stats = await domStats();
          if (stats == null) continue;
          final List<int> now = intsOf(stats['visible']);
          if (now.isNotEmpty &&
              now.every((int page) => !visible.contains(page)) &&
              stats['visibleLoaded'] == true) {
            landed = now;
          }
        }
        if (landed == null) fail('$name: turn $turn never landed');
        turnMs.add(clock.elapsedMilliseconds);
        visible = landed;
        // 翻页动画与页图解码落定后再翻下一步，各步互不重叠。
        await tester.pump(const Duration(milliseconds: 400));
        final Object? frames = await evaluate(_drainFrameProbeJs);
        if (frames is String) {
          frameMax.add(((jsonDecode(frames) as Map)['max'] as num).toInt());
        }
      }
      final Map<String, Object?> after = (await domStats())!;
      final _PhaseResult result = _PhaseResult(
        name,
        before,
        after,
        turnMs,
        frameMax,
      );
      debugPrint(
        '[ocr-pageturn] phase=$name '
        'before: elements=${before['elements']} boxes=${before['boxes']} '
        'ocrPages=${intsOf(before['ocrPages']).length} | '
        'after: elements=${after['elements']} boxes=${after['boxes']} '
        'ocrPages=${intsOf(after['ocrPages']).length} | '
        'turn median=${result.medianTurnMs}ms max=${result.maxTurnMs}ms '
        'frame max=${result.maxFrameMs}ms',
      );
      debugPrint('[ocr-pageturn] phase=$name turns=$turnMs frames=$frameMax');
      return result;
    }

    final String engineBefore = appModel.prefsRepo.mangaOcrEnginePreference;
    final String spreadBefore = appModel.prefsRepo.mangaSpreadPreference;
    final bool floatingBefore = appModel.prefsRepo.mangaChromeFloating;
    try {
      await appModel.prefsRepo.setMangaOcrEnginePreference('local_onnx');
      await appModel.prefsRepo.setMangaSpreadPreference('double');
      await appModel.prefsRepo.setMangaChromeFloating(false);

      // ── A：没识别过 ──────────────────────────────────────────────────
      await setTrigger('manual');
      await openReader();
      final _PhaseResult plain = await measure('A-no-ocr');
      await closeReader();

      // ── B：开书自动整卷识别，停在首屏等它跑完 ────────────────────────
      await setTrigger('automatic');
      await openReader();
      final Stopwatch ocrClock = Stopwatch()..start();
      bool finished = false;
      int peakElements = 0;
      int peakOcrPages = 0;
      for (int attempt = 0; attempt < 1800 && !finished; attempt++) {
        await tester.pump(const Duration(milliseconds: 500));
        if (attempt % 10 == 0) {
          final Map<String, Object?>? stats = await domStats();
          if (stats != null) {
            final int elements = (stats['elements']! as num).toInt();
            final int ocrPages = intsOf(stats['ocrPages']).length;
            if (elements > peakElements) peakElements = elements;
            if (ocrPages > peakOcrPages) peakOcrPages = ocrPages;
            debugPrint(
              '[ocr-pageturn] ocr t=${ocrClock.elapsed.inSeconds}s '
              'elements=$elements boxes=${stats['boxes']} ocrPages=$ocrPages',
            );
          }
        }
        final Object? decoded = jsonDecode(await mangaJson.readAsString());
        finished = decoded is Map && decoded['ocr'] != null;
        // 任务每识别完一页先写逐页缓存：一分半钟还没有缓存目录 = 任务没起来（没有引擎）。
        if (!finished && attempt == 180 && !pageCache.existsSync()) {
          fail('whole-volume OCR never started (local engine unavailable?)');
        }
      }
      expect(finished, isTrue, reason: 'whole-volume OCR must finish');
      debugPrint(
        '[ocr-pageturn] ocr finished in ${ocrClock.elapsed.inSeconds}s '
        'peakElements=$peakElements peakOcrPages=$peakOcrPages',
      );
      await tester.pump(const Duration(seconds: 3));
      final Map<String, Object?> settled = (await domStats())!;
      final _PhaseResult live = await measure('B-ocr-live');
      await closeReader();

      // ── C：退出重进 ──────────────────────────────────────────────────
      await openReader();
      final Map<String, Object?> reopened = (await domStats())!;
      final _PhaseResult reentered = await measure('C-reenter');
      await closeReader();

      debugPrint(
        '[ocr-pageturn] summary '
        'A median=${plain.medianTurnMs}ms max=${plain.maxTurnMs}ms '
        'frame=${plain.maxFrameMs}ms elements=${plain.after['elements']} | '
        'B median=${live.medianTurnMs}ms max=${live.maxTurnMs}ms '
        'frame=${live.maxFrameMs}ms elements=${live.before['elements']} | '
        'C median=${reentered.medianTurnMs}ms max=${reentered.maxTurnMs}ms '
        'frame=${reentered.maxFrameMs}ms '
        'elements=${reentered.before['elements']}',
      );

      // 机制断言：整卷识别跑完后，只有屏上这一跨页挂着 OCR 节点；文档规模与重进后一致。
      final List<int> settledVisible = intsOf(settled['visible']);
      expect(
        intsOf(
          settled['ocrPages'],
        ).where((int page) => !settledVisible.contains(page)),
        isEmpty,
        reason: 'OCR nodes must only be mounted on the on-screen spread',
      );
      expect(
        peakOcrPages,
        lessThanOrEqualTo(2),
        reason: 'OCR nodes must never pile up while the job runs',
      );
      expect(settled['visible'], reopened['visible']);
      expect(
        settled['boxes'],
        reopened['boxes'],
        reason: 'live-OCR document must hold the same OCR nodes as a re-entry',
      );
      expect(live.after['boxes'], reentered.after['boxes']);
      expect(live.after['ocrPages'], reentered.after['ocrPages']);
      // 元素总数允许差几个瞬时节点（换页闪屏层之类），量级必须一致。
      expect(
        ((settled['elements']! as num) - (reopened['elements']! as num)).abs(),
        lessThan(8),
        reason: 'live-OCR document must match the re-entered document',
      );
    } finally {
      navigator.popUntil((Route<dynamic> route) => route.isFirst);
      await tester.pump(const Duration(seconds: 1));
      await appModel.prefsRepo.setMangaOcrEnginePreference(engineBefore);
      await appModel.prefsRepo.setMangaSpreadPreference(spreadBefore);
      await appModel.prefsRepo.setMangaChromeFloating(floatingBefore);
      await appModel.database.deleteEpubBook(key);
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    }
  });
}
