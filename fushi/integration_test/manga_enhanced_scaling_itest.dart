/// 漫画「画质缩放」真机 E2E（`docs/specs/2026-11-20-manga-upscale-design.md` ① 默认档）：
/// 真实低清卷（带 OCR）开书，量当前页的页图 URL / 实际像素宽，抓 WebView 真像素，再在
/// 一个 OCR 块的首字上模拟点击，命中的必须是那个字（换了缩放后的图，OCR 仍在原图坐标系）。
/// 放大到 250% 后再抓一张、再点一次（画质档预放大低清源的路径）。
/// 画质档默认不带 Gamma 校正（2026-12-01 起默认关，URL 带 `fq=1`）；页图按屏上精确物理像素宽
/// 要来，与屏幕 1:1 时 `<img>` 带 `data-crisp`（`image-rendering:pixelated` 点对点上屏）。
/// 静止时另抓一张摘掉 `data-crisp` 的对照（同一张图交 WebView 双线性），量两张的边缘锐度。
///
/// 需要本机私有素材（版权页图不入库）：
///
///   --dart-define=MANGA_VOLUME_SEED=<卷目录：manga.json（含 OCR 块）+ 页图>
///   --dart-define=MANGA_ENHANCED=1|0（画质缩放开 / 关；同一卷各跑一次对比）
///   --dart-define=MANGA_PROBE_PAGE=<页号>（默认 40）
///   --dart-define=MANGA_AI_UPSCALE=off|light|high（低清页 AI 超分，设计文档 §4；默认 off）
///   --dart-define=MANGA_ORT_CORE=<DirectML core 的 onnxruntime.dll>（高质量档要 DirectML；启动前选中它，
///     与 app 启动时 `selectGpuRuntimeAtStartup` 选下载的 core 是同一条路）
///
/// 开超分时：等页图 URL 换成带 `sr=` 的超分结果（首次要下载模型），`data-src` 也带 `sr=`（气泡放大层
/// 克隆页、读 `data-src`，拿到的就是超分图），再照常抓图、点字、放大、再点字。
///
/// 缺素材时跳过（CI 没有这些私有文件）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_fushi_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/onnx/onnx_inference_ort.dart'
    show OrtRuntimeSelection, selectOrtRuntime;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_audio/fushi_audio.dart'
    show LocalProgressWrite, ReaderCharAnchor, ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _volumeSeed = String.fromEnvironment('MANGA_VOLUME_SEED');
const bool _enhanced =
    String.fromEnvironment('MANGA_ENHANCED', defaultValue: '1') == '1';
const String _aiUpscale = String.fromEnvironment(
  'MANGA_AI_UPSCALE',
  defaultValue: 'off',
);
const String _ortCore = String.fromEnvironment('MANGA_ORT_CORE');
const int _probePage = int.fromEnvironment(
  'MANGA_PROBE_PAGE',
  defaultValue: 40,
);

/// 卷目录里的页图和 manga.json 复制进临时目录（保留 mtime）。
void _copyTree(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final FileSystemEntity entity in from.listSync(followLinks: false)) {
    final String target = p.join(to.path, p.basename(entity.path));
    if (entity is Directory) {
      if (p.basename(entity.path) == 'manga_ocr_out') continue;
      _copyTree(entity, Directory(target));
    } else if (entity is File) {
      entity.copySync(target);
      File(target).setLastModifiedSync(entity.lastModifiedSync());
    }
  }
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final Stopwatch clock = Stopwatch()..start();
  while (clock.elapsed < total) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'enhanced scaling serves resampled page bytes; OCR taps still hit',
    (WidgetTester tester) async {
      if (_volumeSeed.isEmpty) {
        debugPrint('[enhanced-scaling] MANGA_VOLUME_SEED unset: skip');
        return;
      }
      const String tag = _aiUpscale == 'off'
          ? (_enhanced ? 'on' : 'off')
          : 'sr-$_aiUpscale';
      if (_ortCore.isNotEmpty) {
        final OrtRuntimeSelection selection = await selectOrtRuntime(_ortCore);
        debugPrint('[enhanced-scaling] ORT core $_ortCore: $selection');
        expect(selection.ok, isTrue);
      }
      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      await launchFushiTestApp();
      final bool homeReady = await waitForHome(tester);
      FlutterError.onError = testErrorHandler;
      expect(homeReady, isTrue);
      final AppModel appModel = await readyAppModel(tester);

      final Directory bookDir = Directory.systemTemp.createTempSync(
        'manga_enhanced_scaling_',
      );
      _copyTree(Directory(_volumeSeed), bookDir);
      final Map<String, Object?> payload =
          (jsonDecode(
                    File(p.join(bookDir.path, 'manga.json')).readAsStringSync(),
                  )
                  as Map)
              .cast<String, Object?>();
      final List<Object?> pages = payload['pages']! as List<Object?>;
      final Map<String, Object?> probe = (pages[_probePage]! as Map)
          .cast<String, Object?>();
      final double pageWidth = (probe['width']! as num).toDouble();
      // 取本页第一个带行几何、首行至少 2 个字的块。
      final Map<String, Object?> block =
          <Map<String, Object?>>[
            for (final Object? b in probe['blocks']! as List<Object?>)
              (b! as Map).cast<String, Object?>(),
          ].firstWhere((Map<String, Object?> b) {
            final List<Object?> lines = b['lines']! as List<Object?>;
            return b['lines_coords'] != null &&
                lines.isNotEmpty &&
                (lines.first! as String).trim().characters.length >= 2;
          });
      final String firstLine =
          ((block['lines']! as List<Object?>).first! as String).trim();
      final List<List<double>> polygon = <List<double>>[
        for (final Object? point
            in (block['lines_coords']! as List<Object?>).first!
                as List<Object?>)
          <double>[
            for (final Object? v in point! as List<Object?>)
              (v! as num).toDouble(),
          ],
      ];
      double minOf(int axis) => polygon
          .map((List<double> q) => q[axis])
          .reduce((double a, double b) => a < b ? a : b);
      double maxOf(int axis) => polygon
          .map((List<double> q) => q[axis])
          .reduce((double a, double b) => a > b ? a : b);
      final bool vertical = block['vertical'] == true;
      final int count = firstLine.characters.length;
      // 首字字格中心（页图像素，原图坐标系）。
      final double px = vertical
          ? (minOf(0) + maxOf(0)) / 2
          : minOf(0) + (maxOf(0) - minOf(0)) / count / 2;
      final double py = vertical
          ? minOf(1) + (maxOf(1) - minOf(1)) / count / 2
          : (minOf(1) + maxOf(1)) / 2;
      debugPrint(
        '[enhanced-scaling] enhanced=$_enhanced page=$_probePage '
        'pageWidth=$pageWidth probe="$firstLine" at ($px, $py)',
      );

      final String key =
          'enhanced-scaling-${DateTime.now().microsecondsSinceEpoch}';
      await appModel.database.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: 'Enhanced scaling fixture',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: pages.length,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      final EpubBookRow book = (await appModel.database.getEpubBook(key))!;
      await appModel.database
          .setMangaReaderOverride(book.uid, <String, Object?>{
            'mode': 'spread',
            'autoMode': false,
            'direction': 'rtl',
            'ocrTrigger': 'manual',
            'downloadAhead': false,
            'enhancedScaling': _enhanced,
            'aiUpscale': _aiUpscale,
          });
      await ReaderProgressStore(appModel.database).commit(
        LocalProgressWrite(
          bookUid: book.uid,
          sectionIndex: _probePage,
          normCharOffset: 0,
          charAnchor: ReaderCharAnchor.unmeasured,
        ),
      );

      final String spreadBefore = appModel.prefsRepo.mangaSpreadPreference;
      final bool floatingBefore = appModel.prefsRepo.mangaChromeFloating;
      final NavigatorState navigator = appModel.navigatorKey.currentState!;
      try {
        await appModel.prefsRepo.setMangaSpreadPreference('single');
        await appModel.prefsRepo.setMangaChromeFloating(true);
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
        final Finder content = find.byKey(
          const ValueKey<String>('manga_content_ready'),
        );
        for (int i = 0; i < 160 && content.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
        expect(content, findsOneWidget);
        final dynamic reader = tester.state(find.byType(MangaFushiPage));

        Future<Map<String, Object?>> dom() async {
          final Object? raw = await reader.debugEvaluateJavascript('''
(function(){
  var page = document.querySelector('.manga-page[data-page="$_probePage"]');
  if (!page) return JSON.stringify({error: 'page not in window'});
  var im = page.querySelector('img');
  var r = page.getBoundingClientRect();
  var ir = im.getBoundingClientRect();
  return JSON.stringify({src: (im.getAttribute('src') || '').split('/img/').pop(),
    dataSrc: (im.getAttribute('data-src') || '').split('/img/').pop(),
    complete: im.complete, naturalWidth: im.naturalWidth,
    cssWidth: r.width, imgPhysWidth: ir.width * window.devicePixelRatio,
    crisp: im.getAttribute('data-crisp'),
    rendering: getComputedStyle(im).imageRendering,
    dpr: window.devicePixelRatio});
})()
''');
          if (raw is! String) return <String, Object?>{'js': 'not-ready'};
          return (jsonDecode(raw) as Map).cast<String, Object?>();
        }

        Future<Map<String, Object?>> settled(
          bool Function(Map<String, Object?>) ok,
        ) async {
          Map<String, Object?> state = await dom();
          for (int i = 0; i < 80 && !ok(state); i++) {
            await _pumpFor(tester, const Duration(milliseconds: 250));
            state = await dom();
          }
          return state;
        }

        Future<String> tapProbe() async {
          final Object? raw = await reader.debugEvaluateJavascript('''
(function(){
  var page = document.querySelector('.manga-page[data-page="$_probePage"]');
  var r = page.getBoundingClientRect();
  var x = r.left + $px / Number(page.getAttribute('data-pw')) * r.width;
  var y = r.top + $py / Number(page.getAttribute('data-ph')) * r.height;
  var res = window.__mangaBarrierTapAt ? window.__mangaBarrierTapAt(x, y) : 'no-hook';
  return JSON.stringify({res: res, hit: window.__mangaLastOcrHit || null});
})()
''');
          debugPrint('[enhanced-scaling] tap: $raw');
          final Map<String, Object?> result =
              (jsonDecode(raw! as String) as Map).cast<String, Object?>();
          final Object? hit = result['hit'];
          return hit is Map ? (hit['text'] as String? ?? '') : '';
        }

        Future<void> shoot(String name) async {
          final Uint8List? png = await reader.debugCaptureWebView();
          expect(png, isNotNull, reason: 'WebView capture');
          final String path =
              '${observeScreenshotDir().path}/enhanced-scaling-$tag-$name.png';
          File(path).writeAsBytesSync(png!, flush: true);
          debugPrint('[enhanced-scaling] shot $path (${png.length} bytes)');
        }

        bool loaded(Map<String, Object?> s) =>
            s['complete'] == true && ((s['naturalWidth'] as num?) ?? 0) > 0;
        bool upscaled(Map<String, Object?> s) =>
            loaded(s) && ((s['src'] as String?) ?? '').contains('sr=');
        if (_aiUpscale != 'off') {
          // 超分只在页显示得比原图大（显示宽 ≥ 原图宽 × 1.1）时做：100% 下是否满足取决于屏幕 DPR，
          // 所以先放大到 250% 再等结果。首次要下载模型（ArtCNN 0.2 MB / swin 两个 33 MB）再推理：
          // 最多等 3 分钟。
          expect(loaded(await settled(loaded)), isTrue);
          await _pumpFor(tester, const Duration(seconds: 2));
          await reader.debugEvaluateJavascript('window.__mangaSetZoom(250);');
          final Stopwatch wait = Stopwatch()..start();
          Map<String, Object?> state = await dom();
          while (!upscaled(state) &&
              wait.elapsed < const Duration(minutes: 3)) {
            await _pumpFor(tester, const Duration(milliseconds: 500));
            state = await dom();
          }
          debugPrint(
            '[enhanced-scaling] upscaled after ${wait.elapsed.inMilliseconds} ms '
            'dom=${jsonEncode(state)}',
          );
          expect(upscaled(state), isTrue, reason: 'page swapped to sr= image');
          // 气泡放大层克隆页、读 data-src 取全分辨率图：data-src 必须已是超分 URL。
          expect(state['dataSrc'], contains('sr='));
          await _pumpFor(tester, const Duration(seconds: 2));
          await shoot('sr-zoom250');
          expect(await tapProbe(), firstLine.characters.first);
          // 回到 100%：页图仍从超分结果缩下来（data-src 带 sr=），点字照样命中。
          await reader.debugEvaluateJavascript('window.__mangaSetZoom(100);');
          final Map<String, Object?> back = await settled(
            (Map<String, Object?> s) =>
                upscaled(s) &&
                ((s['naturalWidth'] as num?) ?? 0) <
                    ((state['naturalWidth'] as num?) ?? 0),
          );
          await _pumpFor(tester, const Duration(seconds: 2));
          debugPrint('[enhanced-scaling] sr rest dom=${jsonEncode(back)}');
          expect(upscaled(back), isTrue);
          await shoot('sr-rest');
          expect(await tapProbe(), firstLine.characters.first);
          expect(
            (await captureFlutterFrame(tester, 'enhanced-scaling-$tag')).saved,
            isTrue,
          );
          return;
        }
        final Map<String, Object?> rest = await settled(loaded);
        await _pumpFor(tester, const Duration(seconds: 2));
        debugPrint('[enhanced-scaling] rest dom=${jsonEncode(rest)}');
        expect(loaded(rest), isTrue);
        final String src = rest['src']! as String;
        expect(src, contains('fit='));
        // 画质缩放默认不带 Gamma 校正（fq=1、不挂 tb=）。
        expect(src.contains('fq=1'), _enhanced);
        expect(src.contains('tb='), isFalse);
        if (_enhanced) {
          // 按精确物理像素宽要图，与屏幕 1:1 → 点对点上屏。
          final num natural = rest['naturalWidth']! as num;
          final num phys = rest['imgPhysWidth']! as num;
          expect((natural - phys).abs(), lessThanOrEqualTo(1.0));
          expect(rest['crisp'], '1');
          expect(rest['rendering'], 'pixelated');
        }
        await shoot('rest');
        // 对照：同一张图摘掉 data-crisp，交给 WebView 平滑缩放。
        await reader.debugEvaluateJavascript(
          "document.querySelector('.manga-page[data-page=\"$_probePage\"] img')"
          ".removeAttribute('data-crisp');",
        );
        await _pumpFor(tester, const Duration(seconds: 1));
        await shoot('rest-smooth');
        expect(await tapProbe(), firstLine.characters.first);

        await reader.debugEvaluateJavascript('window.__mangaSetZoom(250);');
        final Map<String, Object?> zoomed = await settled(
          (Map<String, Object?> s) =>
              loaded(s) &&
              ((s['naturalWidth'] as num?) ?? 0) >
                  ((rest['naturalWidth'] as num?) ?? 0),
        );
        await _pumpFor(tester, const Duration(seconds: 2));
        debugPrint('[enhanced-scaling] zoomed dom=${jsonEncode(zoomed)}');
        if (_enhanced && _aiUpscale == 'off') {
          // 画质档：放大后预放大的图比原图宽（低清源），至多 2 倍。
          final num natural = (zoomed['naturalWidth'] as num?) ?? 0;
          expect(natural, greaterThan(pageWidth));
          expect(natural, lessThanOrEqualTo(pageWidth * 2));
        }
        if (_enhanced) {
          // 放大后按 ZOOM 精确要图（未超预放大上限时）仍是 1:1。
          final num natural = zoomed['naturalWidth']! as num;
          final num phys = zoomed['imgPhysWidth']! as num;
          if (natural < pageWidth * 2) {
            expect((natural - phys).abs(), lessThanOrEqualTo(1.0));
            expect(zoomed['crisp'], '1');
          }
        }
        await shoot('zoom250');
        expect(await tapProbe(), firstLine.characters.first);
        expect(
          (await captureFlutterFrame(tester, 'enhanced-scaling-$tag')).saved,
          isTrue,
        );
      } finally {
        navigator.popUntil((Route<dynamic> route) => route.isFirst);
        await tester.pump(const Duration(seconds: 1));
        await appModel.prefsRepo.setMangaSpreadPreference(spreadBefore);
        await appModel.prefsRepo.setMangaChromeFloating(floatingBefore);
        if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
