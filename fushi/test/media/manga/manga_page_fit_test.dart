import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart';
import 'package:fushi_compute/fushi_compute.dart' show FfcResampleFilter;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import '../../helpers/real_until.dart';

/// BUG-4704：4K 页图卷打开后内存暴涨闪退。页图按显示尺寸降采样后再交给 WebView：
/// 拦截器侧的尺寸规划 / 串行转码 / LRU（[MangaPageFitter]），文档侧按排版宽度挂
/// `fit=` 的 src（生成文档里**真实的** `_refitPage`，node 跑）。
void main() {
  group('mangaFitWidthOf', () {
    Uri u(String query) => Uri.parse('https://manga.local/img/a.jpg$query');

    test('reads a positive fit width and ignores garbage', () {
      expect(mangaFitWidthOf(u('?fit=1280')), 1280);
      expect(mangaFitWidthOf(u('?s=1&v=2&fit=640')), 640);
      expect(mangaFitWidthOf(u('')), isNull);
      expect(mangaFitWidthOf(u('?fit=0')), isNull);
      expect(mangaFitWidthOf(u('?fit=-3')), isNull);
      expect(mangaFitWidthOf(u('?fit=x')), isNull);
      expect(mangaFitWidthOf(u('?fit=70000')), isNull);
    });
  });

  group('mangaFitTarget', () {
    test('4K page shown at tablet width is downscaled keeping its aspect', () {
      // 926×650dp@2.63 横屏双页：每页约 1216 物理像素宽，取整到 1280 档。
      expect(
        mangaFitTarget(sourceWidth: 3840, sourceHeight: 5400, fitWidth: 1280),
        (width: 1280, height: 1800),
      );
    });

    test('keeps the original when not larger, or the saving is small', () {
      expect(
        mangaFitTarget(sourceWidth: 1200, sourceHeight: 1700, fitWidth: 1280),
        isNull,
      );
      expect(
        mangaFitTarget(sourceWidth: 1280, sourceHeight: 1800, fitWidth: 1280),
        isNull,
      );
      // 0.9² = 0.81 > 0.64：省下不到四成像素，转码不值。
      expect(
        mangaFitTarget(sourceWidth: 1000, sourceHeight: 1400, fitWidth: 900),
        isNull,
      );
      expect(
        mangaFitTarget(sourceWidth: 1000, sourceHeight: 1400, fitWidth: 768),
        (width: 768, height: 1075),
      );
      expect(
        mangaFitTarget(sourceWidth: 0, sourceHeight: 10, fitWidth: 5),
        isNull,
      );
    });
  });

  group('mangaEnhancedFitTarget (画质缩放)', () {
    test('any real downscale is resampled, not only big savings', () {
      // 标准档 0.9 倍不转（省得不多），画质档要转：WebView 的缩放会混叠网点。
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 1000,
          sourceHeight: 1400,
          fitWidth: 900,
        ),
        (width: 900, height: 1260),
      );
    });

    test('only an exact width match serves the original', () {
      // 页图要按屏幕物理像素 1:1 点对点上屏：差几个像素也交给内核重采样，
      // 不交 WebView 再缩一遍（2026-12-01「比别的阅读器糊」）。
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 1000,
          sourceHeight: 1400,
          fitWidth: 1000,
        ),
        isNull,
      );
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 1000,
          sourceHeight: 1400,
          fitWidth: 1024,
        ),
        (width: 1024, height: 1434),
      );
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 1000,
          sourceHeight: 1400,
          fitWidth: 976,
        ),
        (width: 976, height: 1366),
      );
    });

    test('display downscale uses the sharpest kernel', () {
      expect(kMangaEnhancedDownFilter, FfcResampleFilter.lanczos3);
    });

    test('low-res sources are pre-upscaled, capped at 2x and pixel budget', () {
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 720,
          sourceHeight: 1024,
          fitWidth: 1216,
        ),
        (width: 1216, height: 1729),
      );
      // 深度缩放要 8 倍：封顶 2 倍，余下交给 WebView。
      expect(
        mangaEnhancedFitTarget(
          sourceWidth: 720,
          sourceHeight: 1024,
          fitWidth: 5760,
        ),
        (width: 1440, height: 2048),
      );
      // 像素上限：3000×4200 的 2 倍是 2520 万像素，超 1677 万的上限，按面积收。
      final ({int width, int height})? capped = mangaEnhancedFitTarget(
        sourceWidth: 3000,
        sourceHeight: 4200,
        fitWidth: 6000,
      );
      expect(capped, isNotNull);
      expect(
        capped!.width * capped.height,
        lessThanOrEqualTo(kMangaEnhancedMaxPixels),
      );
      expect(capped.width, greaterThan(3000 * 1.03));
    });

    test('URL carries the quality tier', () {
      MangaFitQuality of(String q) => mangaFitQualityOf(
        Uri.parse('https://manga.local/img/a.jpg?fit=640$q'),
      );
      expect(of('&fq=1'), MangaFitQuality.enhanced);
      expect(of('&fq=g'), MangaFitQuality.enhancedTextGamma);
      expect(of(''), MangaFitQuality.standard);
      expect(of('&fq=zzz'), MangaFitQuality.standard);
      expect(
        MangaFitQuality.fromPreferences(enhanced: false, gammaCorrect: true),
        MangaFitQuality.standard,
        reason: 'Gamma 校正只是画质缩放的子开关',
      );
    });
  });

  group('文字感知 Gamma 校正的文字框', () {
    MokuroBlock block(double l, double t, double r, double b) => MokuroBlock(
      rectangle: MokuroRect.fromLTRB(l, t, r, b),
      isVertical: true,
      fontSize: 20,
      zIndex: 0,
      lines: const <String>['あ'],
    );

    test('block boxes are normalised to the page, degenerate ones dropped', () {
      final Float32List boxes = mangaTextBoxesOf(
        MokuroImage(
          url: 'p.jpg',
          size: const MokuroSize(1000, 2000),
          blocks: <MokuroBlock>[
            block(100, 200, 300, 600),
            block(50, 50, 50, 80), // 零宽
            block(900, 1900, 1200, 2400), // 越界夹回
          ],
        ),
      );
      const List<double> want = <double>[0.1, 0.1, 0.3, 0.3, 0.9, 0.95, 1, 1];
      expect(boxes.length, want.length);
      for (int i = 0; i < want.length; i++) {
        expect(boxes[i], closeTo(want[i], 1e-6), reason: 'index $i');
      }
      expect(
        mangaTextBoxesOf(
          const MokuroImage(
            url: 'p.jpg',
            size: MokuroSize.zero,
            blocks: <MokuroBlock>[],
          ),
        ),
        isEmpty,
      );
    });

    test('signature changes when OCR adds or moves a box', () {
      final Float32List a = Float32List.fromList(<double>[0.1, 0.1, 0.3, 0.3]);
      final Float32List b = Float32List.fromList(<double>[0.1, 0.1, 0.3, 0.31]);
      expect(mangaTextBoxSignature(Float32List(0)), '0');
      expect(mangaTextBoxSignature(a), startsWith('1-'));
      expect(
        mangaTextBoxSignature(a),
        mangaTextBoxSignature(Float32List.fromList(a)),
      );
      expect(mangaTextBoxSignature(a), isNot(mangaTextBoxSignature(b)));
    });
  });

  group('mangaFitTargetFor', () {
    // 读头分流（manga-6）与转码段共用这一个判据：画质档下「不值得转」的范围与
    // 标准档不同（会转码甚至预放大），读头若只按标准档判，画质缩放在这些页上就失效。
    test('enhanced tier transcodes what the standard tier would skip', () {
      ({int width, int height})? of(
        int sw,
        int sh,
        int fit,
        MangaFitQuality quality,
      ) => mangaFitTargetFor(
        sourceWidth: sw,
        sourceHeight: sh,
        fitWidth: fit,
        quality: quality,
      );
      // 0.9 倍：标准档省得不多给原图，画质档差出容差要重采样。
      expect(of(1000, 1500, 900, MangaFitQuality.standard), isNull);
      expect(of(1000, 1500, 900, MangaFitQuality.enhanced), (
        width: 900,
        height: 1350,
      ));
      // 低清源显示得更大：标准档从不放大，画质档预放大。
      expect(of(600, 900, 1200, MangaFitQuality.standard), isNull);
      expect(of(600, 900, 1200, MangaFitQuality.enhancedTextGamma), (
        width: 1200,
        height: 1800,
      ));
      // 两档都给原图 / 都转的情形与各自的纯函数一致。
      expect(of(1000, 1500, 1000, MangaFitQuality.enhanced), isNull);
      expect(of(1000, 1500, 990, MangaFitQuality.enhanced), (
        width: 990,
        height: 1485,
      ));
      expect(
        of(3840, 5400, 1280, MangaFitQuality.standard),
        mangaFitTarget(sourceWidth: 3840, sourceHeight: 5400, fitWidth: 1280),
      );
    });
  });

  group('MangaPageFitter', () {
    test('enhanced and standard results are cached separately', () async {
      final List<MangaFitQuality> modes = <MangaFitQuality>[];
      final MangaPageFitter fitter = MangaPageFitter(
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              modes.add(quality);
              return Uint8List(quality == MangaFitQuality.enhanced ? 7 : 5);
            },
      );
      Future<Uint8List> load() async => Uint8List(4);
      expect((await fitter.fit('p', 640, load))!.length, 5);
      expect(
        (await fitter.fit(
          'p',
          640,
          load,
          quality: MangaFitQuality.enhanced,
        ))!.length,
        7,
      );
      expect(
        (await fitter.fit(
          'p',
          640,
          load,
          quality: MangaFitQuality.enhanced,
        ))!.length,
        7,
      );
      expect(modes, <MangaFitQuality>[
        MangaFitQuality.standard,
        MangaFitQuality.enhanced,
      ]);
    });

    test('text gamma: boxes reach the transcoder and key the cache', () async {
      final List<String> seen = <String>[];
      final MangaPageFitter fitter = MangaPageFitter(
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              seen.add('${quality.name}:${textBoxes?.length}');
              return Uint8List(3);
            },
      );
      Future<Uint8List> load() async => Uint8List(4);
      final Float32List one = Float32List.fromList(<double>[0, 0, 0.5, 0.5]);
      await fitter.fit(
        'p',
        640,
        load,
        quality: MangaFitQuality.enhancedTextGamma,
      );
      await fitter.fit(
        'p',
        640,
        load,
        quality: MangaFitQuality.enhancedTextGamma,
        textBoxes: one,
      );
      await fitter.fit(
        'p',
        640,
        load,
        quality: MangaFitQuality.enhancedTextGamma,
        textBoxes: Float32List.fromList(one),
      );
      // 非 Gamma 档不看框，也不把框传下去。
      await fitter.fit(
        'p',
        640,
        load,
        quality: MangaFitQuality.enhanced,
        textBoxes: one,
      );
      expect(seen, <String>[
        'enhancedTextGamma:0',
        'enhancedTextGamma:4',
        'enhanced:null',
      ]);
    });

    test('one transcode at a time; same page and width deduped', () async {
      int running = 0;
      int maxRunning = 0;
      int transcodes = 0;
      final List<Completer<void>> gates = <Completer<void>>[];
      final MangaPageFitter fitter = MangaPageFitter(
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              transcodes++;
              running++;
              if (running > maxRunning) maxRunning = running;
              final Completer<void> gate = Completer<void>();
              gates.add(gate);
              await gate.future;
              running--;
              return Uint8List(width ~/ 100);
            },
      );
      int loads = 0;
      Future<Uint8List> load() async {
        loads++;
        return Uint8List(10);
      }

      Future<void> settle(int gateCount) async {
        await untilReal(
          () => !(gates.length < gateCount),
          what: '!(gates.length < gateCount)',
        );
      }

      final Future<Uint8List?> a1 = fitter.fit('a', 1280, load);
      final Future<Uint8List?> a2 = fitter.fit('a', 1280, load);
      final Future<Uint8List?> b = fitter.fit('b', 1280, load);
      await settle(1);
      await Future<void>.delayed(Duration.zero);
      expect(gates, hasLength(1), reason: '第二张必须排队，不能并发解两张原图');
      gates.first.complete();
      await settle(2);
      expect(gates, hasLength(2));
      gates[1].complete();
      final Uint8List? first = await a1;
      expect(first!.length, 12);
      expect(await a2, same(first));
      expect((await b)!.length, 12);
      expect(maxRunning, 1);
      expect(transcodes, 2);
      expect(loads, 2);
    });

    test(
      'caches results incl. "serve the original"; bounded by bytes',
      () async {
        int transcodes = 0;
        final MangaPageFitter fitter = MangaPageFitter(
          maxCacheBytes: 250,
          transcoder:
              (
                Uint8List bytes,
                int width, {
                required MangaFitQuality quality,
                Float32List? textBoxes,
              }) async {
                transcodes++;
                return width == 1 ? null : Uint8List(100);
              },
        );
        int loads = 0;
        Future<Uint8List> load() async {
          loads++;
          return Uint8List(4);
        }

        expect(await fitter.fit('orig', 1, load), isNull);
        expect(await fitter.fit('orig', 1, load), isNull);
        expect(loads, 1, reason: '「给原图」的结论也要缓存，命中时连原图都不读');

        await fitter.fit('p1', 640, load);
        await fitter.fit('p2', 640, load);
        expect(fitter.cachedBytes, 200);
        await fitter.fit('p1', 640, load); // 命中并刷新 p1。
        expect(transcodes, 3);
        await fitter.fit('p3', 640, load); // 超限：淘汰最久没用的 p2。
        expect(fitter.cachedBytes, lessThanOrEqualTo(250));
        await fitter.fit('p1', 640, load);
        expect(transcodes, 4, reason: 'p1 刚用过，不该被淘汰');
        await fitter.fit('p2', 640, load);
        expect(transcodes, 5, reason: 'p2 已被淘汰，要重转');
      },
    );

    test('a failing transcode surfaces the error and is not cached', () async {
      int calls = 0;
      final MangaPageFitter fitter = MangaPageFitter(
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              calls++;
              if (calls == 1) throw StateError('native failure');
              return Uint8List(3);
            },
      );
      Future<Uint8List> load() async => Uint8List(4);
      await expectLater(fitter.fit('x', 640, load), throwsStateError);
      expect((await fitter.fit('x', 640, load))!.length, 3);
    });

    test(
      'pages that need no shrink skip the queue and never start a transcode',
      () async {
        // manga-6：原图已经够小的页（头里读得出来）不该排在别的页整张转码后面，
        // 更不该为了得出「给原图」再起一次 isolate。
        final List<Completer<void>> gates = <Completer<void>>[];
        final List<int> transcoded = <int>[];
        final MangaPageFitter fitter = MangaPageFitter(
          planner:
              (
                Uint8List bytes,
                int width, {
                required MangaFitQuality quality,
              }) => bytes.first == 1,
          transcoder:
              (
                Uint8List bytes,
                int width, {
                required MangaFitQuality quality,
                Float32List? textBoxes,
              }) async {
                transcoded.add(bytes.first);
                final Completer<void> gate = Completer<void>();
                gates.add(gate);
                await gate.future;
                return Uint8List(7);
              },
        );
        int smallLoads = 0;
        final Future<Uint8List?> big = fitter.fit(
          'big',
          1280,
          () async => Uint8List.fromList(<int>[1]),
        );
        await untilReal(() => gates.isNotEmpty, what: 'gates.isNotEmpty');
        expect(gates, hasLength(1), reason: '大页正在转码，队列被占着');
        final Uint8List? small = await fitter
            .fit('small', 1280, () async {
              smallLoads++;
              return Uint8List.fromList(<int>[0]);
            })
            .timeout(const Duration(seconds: 2));
        expect(small, isNull, reason: '不需要缩的页当场给原图，不等大页转完');
        expect(transcoded, <int>[1], reason: '不需要缩的页不进转码段');
        expect(
          await fitter.fit('small', 1280, () async {
            smallLoads++;
            return Uint8List.fromList(<int>[0]);
          }),
          isNull,
        );
        expect(smallLoads, 1, reason: '「给原图」的结论照样缓存');
        gates.single.complete();
        expect((await big)!.length, 7);
      },
    );

    test('the pre-queue probe judges by the requested quality tier', () async {
      // 读头分流必须跟画质档走：同一张页图标准档判「给原图」，画质档要转码。
      final List<MangaFitQuality> probed = <MangaFitQuality>[];
      final List<MangaFitQuality> transcoded = <MangaFitQuality>[];
      final MangaPageFitter fitter = MangaPageFitter(
        planner:
            (Uint8List bytes, int width, {required MangaFitQuality quality}) {
              probed.add(quality);
              return quality != MangaFitQuality.standard;
            },
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              transcoded.add(quality);
              return Uint8List(9);
            },
      );
      Future<Uint8List> load() async => Uint8List(4);
      expect(await fitter.fit('p', 900, load), isNull);
      expect(
        (await fitter.fit(
          'p',
          900,
          load,
          quality: MangaFitQuality.enhanced,
          urgent: () => true,
        ))!.length,
        9,
      );
      expect(probed, <MangaFitQuality>[
        MangaFitQuality.standard,
        MangaFitQuality.enhanced,
      ]);
      expect(transcoded, <MangaFitQuality>[MangaFitQuality.enhanced]);
      expect(
        await fitter.fit('p', 900, load),
        isNull,
        reason: '标准档「给原图」的结论按档缓存，不被画质档的结果串掉',
      );
      expect(probed, hasLength(2));
    });

    test(
      'the on-screen page jumps the transcode queue; nothing is dropped',
      () async {
        // manga-6：WebView 先请求的是 ±2 的预热邻页时，当前跨页不能排在它们后面
        // 等几张 4K 整张转码；但排着的邻页也不能丢（WebView 在等响应）。
        final List<String> order = <String>[];
        final List<Completer<void>> gates = <Completer<void>>[];
        final MangaPageFitter fitter = MangaPageFitter(
          planner:
              (
                Uint8List bytes,
                int width, {
                required MangaFitQuality quality,
              }) => true,
          transcoder:
              (
                Uint8List bytes,
                int width, {
                required MangaFitQuality quality,
                Float32List? textBoxes,
              }) async {
                order.add(String.fromCharCode(bytes.first));
                final Completer<void> gate = Completer<void>();
                gates.add(gate);
                await gate.future;
                return Uint8List(5);
              },
        );
        Future<Uint8List> load(String name) async =>
            Uint8List.fromList(<int>[name.codeUnitAt(0)]);
        int onScreen = -1;
        Future<Uint8List?> request(String name, int pageIndex) => fitter.fit(
          name,
          1280,
          () => load(name),
          urgent: () => onScreen == pageIndex,
        );

        Future<void> settle(int gateCount) async {
          await untilReal(
            () => !(gates.length < gateCount),
            what: '!(gates.length < gateCount)',
          );
        }

        final Future<Uint8List?> a = request('a', 0);
        final Future<Uint8List?> b = request('b', 1);
        final Future<Uint8List?> c = request('c', 2);
        final Future<Uint8List?> d = request('d', 3);
        await settle(1);
        for (int i = 0; i < 10; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        // 排队期间读者翻到了 d：出队那一刻才判优先级。
        onScreen = 3;
        gates[0].complete();
        await settle(2);
        expect(order, <String>['a', 'd']);
        gates[1].complete();
        await settle(3);
        gates[2].complete();
        await settle(4);
        gates[3].complete();
        await Future.wait(<Future<Uint8List?>>[a, b, c, d]);
        expect(order, <String>['a', 'd', 'b', 'c']);
      },
    );

    test('dispose settles queued pages without transcoding them', () async {
      final List<Completer<void>> gates = <Completer<void>>[];
      int transcodes = 0;
      final MangaPageFitter fitter = MangaPageFitter(
        planner:
            (Uint8List bytes, int width, {required MangaFitQuality quality}) =>
                true,
        transcoder:
            (
              Uint8List bytes,
              int width, {
              required MangaFitQuality quality,
              Float32List? textBoxes,
            }) async {
              transcodes++;
              final Completer<void> gate = Completer<void>();
              gates.add(gate);
              await gate.future;
              return Uint8List(5);
            },
      );
      Future<Uint8List> load() async => Uint8List(1);
      final Future<Uint8List?> running = fitter.fit('a', 1280, load);
      final Future<Uint8List?> queued = fitter.fit('b', 1280, load);
      await untilReal(() => gates.isNotEmpty, what: 'gates.isNotEmpty');
      for (int i = 0; i < 10; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      fitter.dispose();
      gates.single.complete();
      expect((await running)!.length, 5);
      expect(await queued, isNull);
      expect(transcodes, 1);
    });
  });

  group('document', () {
    String doc({
      required bool fit,
      bool enhanced = false,
      bool gamma = false,
    }) => mangaWindowDocument(
      const <MokuroImage>[
        MokuroImage(
          url: 'p0.jpg',
          size: MokuroSize(3840, 5400),
          blocks: <MokuroBlock>[],
        ),
      ],
      const <String>['https://manga.local/img/p0.jpg?s=ab&v=1'],
      mode: MangaReadingMode.spread,
      spreadDirection: 'rtl',
      inlineSelectionJs: '',
      fitImagesToDisplay: fit,
      readerPreferences: MangaReaderPreferences(
        enhancedScaling: enhanced,
        gammaCorrectScaling: gamma,
      ),
    );

    test('fit mode leaves src to the script: original never fetched first', () {
      final String fitted = doc(fit: true);
      expect(
        fitted,
        contains('<img data-src="https://manga.local/img/p0.jpg?s=ab&amp;v=1"'),
      );
      expect(fitted.contains('<img src='), isFalse);
      expect(fitted, contains('var FIT_IMAGES = true;'));
      // BUG-5910：不降采样也不在 HTML 里写 src——按 0×0 解析的文档里 HTML 的 src 全在
      // 「视口」里，lazy 拦不住；src 一律由脚本在视口可用后挂。
      final String plain = doc(fit: false);
      expect(
        plain,
        contains('<img data-src="https://manga.local/img/p0.jpg?s=ab&amp;v=1"'),
      );
      expect(plain.contains('<img src='), isFalse);
      expect(plain, contains('var FIT_IMAGES = false;'));
    });

    Future<void> runHarness(String document, String harness) async {
      final int from = document.indexOf('  var FIT_IMAGES = ');
      final int to = document.indexOf('  function _layoutSource(page){');
      expect(from, greaterThan(0));
      expect(to, greaterThan(from));
      final String section = document.substring(from, to);
      final String script = harness.replaceFirst('/*SECTION*/', section);
      final Directory dir = Directory.systemTemp.createTempSync('manga-fit-');
      try {
        final File file = File('${dir.path}/verify.js')
          ..writeAsStringSync(script);
        final ProcessResult result = await Process.run('node', <String>[
          file.path,
        ], runInShell: Platform.isWindows);
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test(
      'enhanced scaling: exact physical width, fq flag, 1:1 crisp',
      () async {
        await runHarness(doc(fit: true, enhanced: true), _enhancedHarness);
        expect(
          doc(fit: true, enhanced: true, gamma: true),
          contains("var FIT_HQ = '&fq=g';"),
        );
        expect(doc(fit: true), contains("var FIT_HQ = '';"));
      },
    );

    test(
      'text gamma: page carries its box signature, URL carries tb=',
      () async {
        final String document = doc(fit: true, enhanced: true, gamma: true);
        expect(document, contains('data-tb="0"'));
        expect(document, contains('var FIT_TEXT_GAMMA = true;'));
        expect(
          doc(fit: true, enhanced: true),
          contains('var FIT_TEXT_GAMMA = false;'),
        );
        expect(
          doc(fit: false, enhanced: true, gamma: true).contains('data-tb='),
          isFalse,
        );
        await runHarness(document, _textGammaHarness);
      },
    );

    test('_refitPage asks for layout width x dpr x zoom tier', () async {
      final String document = doc(fit: true);
      final int from = document.indexOf('  var FIT_IMAGES = ');
      final int to = document.indexOf('  function _layoutSource(page){');
      expect(from, greaterThan(0));
      expect(to, greaterThan(from));
      final String section = document.substring(from, to);
      final String script = _harness.replaceFirst('/*SECTION*/', section);
      final Directory dir = Directory.systemTemp.createTempSync('manga-fit-');
      try {
        final File file = File('${dir.path}/verify.js')
          ..writeAsStringSync(script);
        final ProcessResult result = await Process.run('node', <String>[
          file.path,
        ], runInShell: Platform.isWindows);
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test(
      'BUG-5351: a shown page swaps tiers only after the new image decoded',
      () async {
        // 双击放大 / 缩回落定后换 `fit=` 档：直接改在屏 async 图的 src，新图到货那一帧
        // 还没解码，整页露底色黑闪。必须先离屏 decode() 再换，换上去的那张同步解码。
        final String document = doc(fit: true);
        final int from = document.indexOf('  var FIT_IMAGES = ');
        final int to = document.indexOf('  function _layoutSource(page){');
        expect(from, greaterThan(0));
        expect(to, greaterThan(from));
        final String section = document.substring(from, to);
        final String script = _swapHarness.replaceFirst('/*SECTION*/', section);
        final Directory dir = Directory.systemTemp.createTempSync('manga-fit-');
        try {
          final File file = File('${dir.path}/verify.js')
            ..writeAsStringSync(script);
          final ProcessResult result = await Process.run('node', <String>[
            file.path,
          ], runInShell: Platform.isWindows);
          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
    );

    for (final bool webtoon in <bool>[false, true]) {
      test(
        'a rotation re-requests only pages near the view (webtoon=$webtoon)',
        () async {
          // BUG-5910 同族：浏览器对显示过的页图不再懒加载，转屏 / 改窗口大小后给每张读过的页
          // 换档，等于读过几页就立刻发几张新档图。窗口外的页只记过期，回到窗口里再换。
          final String document = doc(fit: true);
          final int from = document.indexOf('  var FIT_IMAGES = ');
          final int to = document.indexOf('  function _layoutSource(page){');
          expect(from, greaterThan(0));
          expect(to, greaterThan(from));
          final String section = document.substring(from, to);
          final String script = _staleHarness
              .replaceFirst('/*WEBTOON*/', '$webtoon')
              .replaceFirst('/*SECTION*/', section);
          final Directory dir = Directory.systemTemp.createTempSync(
            'manga-fit-',
          );
          try {
            final File file = File('${dir.path}/verify.js')
              ..writeAsStringSync(script);
            final ProcessResult result = await Process.run('node', <String>[
              file.path,
            ], runInShell: Platform.isWindows);
            expect(
              result.exitCode,
              0,
              reason: '${result.stdout}\n${result.stderr}',
            );
          } finally {
            dir.deleteSync(recursive: true);
          }
        },
      );
    }

    test('long-strip scrolling refits pages left stale by a rotation', () {
      // 长条模式没有翻页落位（_warmNeighbours），过期页只能靠滚动停下后的 _scheduleRefit 换档；
      // 旧条件只在放大时才排。
      expect(
        doc(fit: true),
        contains('if (ZOOM > 1.01 || _staleFitPages > 0) _scheduleRefit();'),
      );
    });

    group('online pages with placeholder geometry', () {
      // 在线直读章没取到的页，payload 里是占位尺寸：按它算的 `fit=` 档与宽高比校验都是错的。
      // 这类页先挂原图，原图到了回填真实尺寸后才换降采样图；已测出尺寸的页照常直接降采样。
      String onlineDoc() => mangaWindowDocument(
        const <MokuroImage>[
          MokuroImage(
            url: 'p0.jpg',
            size: MokuroSize(1350, 1920),
            blocks: <MokuroBlock>[],
          ),
          MokuroImage(
            url: 'p1.jpg',
            size: MokuroSize(1350, 1920),
            blocks: <MokuroBlock>[],
          ),
        ],
        const <String>[
          'https://manga.local/img/p0.jpg?v=1',
          'https://manga.local/img/p1.jpg?v=1',
        ],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageNumbers: const <int>[0, 1],
        fitImagesToDisplay: true,
        geometryPendingPages: const <int>{1},
        readerPreferences: MangaReaderPreferences(
          enhancedScaling: true,
          gammaCorrectScaling: false,
        ),
      );

      test(
        'pending page is flagged and its original stays out of the HTML',
        () {
          final String document = onlineDoc();
          expect(
            document,
            contains('<img data-src="https://manga.local/img/p0.jpg?v=1"'),
          );
          // BUG-5910：尺寸未知的页也只写 data-src，原图由脚本在视口可用后挂（_pendingHarness）。
          expect(
            document,
            contains('<img data-src="https://manga.local/img/p1.jpg?v=1"'),
          );
          expect(document.contains('<img src='), isFalse);
          expect('data-fit-pending="1"'.allMatches(document).length, 1);
          final int page1 = document.indexOf('data-page="1"');
          final int flag = document.indexOf('data-fit-pending="1"');
          expect(flag, greaterThan(page1));
          expect(
            mangaWindowDocument(
              const <MokuroImage>[
                MokuroImage(
                  url: 'p0.jpg',
                  size: MokuroSize(1350, 1920),
                  blocks: <MokuroBlock>[],
                ),
              ],
              const <String>['https://manga.local/img/p0.jpg?v=1'],
              mode: MangaReadingMode.spread,
              spreadDirection: 'rtl',
              inlineSelectionJs: '',
              fitImagesToDisplay: false,
              geometryPendingPages: const <int>{0},
            ).contains('data-fit-pending="1"'),
            isFalse,
            reason: '没开降采样时不打标记',
          );
        },
      );

      test('the load handler clears the flag before backfilling geometry', () {
        final String document = onlineDoc();
        final int clear = document.indexOf(
          "page.removeAttribute('data-fit-pending');",
        );
        final int backfill = document.indexOf(
          '      window.__mangaUpdatePageGeometry(',
        );
        expect(clear, greaterThan(0));
        expect(backfill, greaterThan(clear));
      });

      test('_refitPage waits for real geometry, then fits to it', () async {
        await runHarness(onlineDoc(), _pendingHarness);
      });
    });

    /// 跑排版段（FIT 常量 … 首排版 + resize 监听），比 [runHarness] 多带 `_layoutSource`、
    /// `_layoutSourceBox`、`_inspectSource` 与开卷首排版。
    Future<void> runLayoutHarness(String document, String harness) async {
      final int from = document.indexOf('  var FIT_IMAGES = ');
      final int to = document.indexOf('  function _recenterPan(){');
      expect(from, greaterThan(0));
      expect(to, greaterThan(from));
      final String section = document.substring(from, to);
      final String script = harness.replaceFirst('/*SECTION*/', section);
      final Directory dir = Directory.systemTemp.createTempSync('manga-fit-');
      try {
        final File file = File('${dir.path}/verify.js')
          ..writeAsStringSync(script);
        final ProcessResult result = await Process.run('node', <String>[
          file.path,
        ], runInShell: Platform.isWindows);
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      } finally {
        dir.deleteSync(recursive: true);
      }
    }

    test('dragging the window edge re-requests only the final tier', () async {
      // manga-22：resize 一秒几十次，每次都直接换 `fit=` 档的话，已加载的页每跨过
      // 一个 128 px 档就排一次整张转码；resize 路径只排版，换图走 200 ms 合并。
      await runLayoutHarness(doc(fit: true), _resizeHarness);
    });

    // BUG-5910：新建的 WebView 在 Flutter 给它尺寸之前就解析了文档（0×0）。旧实现照常
    // 排版、挂图：排版缩放 ≤ 0 → 每页都退回原图，跨页 0 宽叠在一处 → lazy 认为整卷都在
    // 视口里，一百多张原图齐取；真实尺寸一到又按显示宽度把每页重取一遍，Java 堆被拦截
    // 响应的字节撑爆（OutOfMemoryError），当前页排在队尾，屏幕一直黑着。
    for (final bool enhanced in <bool>[false, true]) {
      test('a document parsed at 0×0 requests nothing until the real size '
          '(enhanced=$enhanced)', () async {
        await runLayoutHarness(
          doc(fit: true, enhanced: enhanced),
          _zeroViewportHarness,
        );
      });
    }
    test(
      'the zero-viewport gate also covers the no-downscale document',
      () async {
        await runLayoutHarness(doc(fit: false), _zeroViewportHarness);
      },
    );
  });
}

const String _zeroViewportHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false, IS_VERTICAL_PAGED=false, RESERVE_R=0, RESERVE_B=0;
var ROTATE_WIDE=false, SPREAD_GUTTER=false;
const listeners={};
// 新建的 WebView：文档按 0×0 解析。
const window={innerWidth:0,innerHeight:0,devicePixelRatio:3.75,
  addEventListener(type,fn){ (listeners[type]=listeners[type]||[]).push(fn); }};
function resize(w,h){ window.innerWidth=w; window.innerHeight=h; listeners.resize.forEach(function(fn){ fn(); }); }
const timers=[];
function setTimeout(fn){ timers.push(fn); return timers.length; }
function clearTimeout(id){ if (id) timers[id-1]=null; }
function flushTimers(){ timers.splice(0).forEach(function(fn){ if (fn) fn(); }); }
function getComputedStyle(){ return {marginBottom:'0px'}; }
function _applyWidePolicy(){}
function _bridge(){ return null; }
function mkPage(i){
  const base='https://manga.local/img/p'+i+'.jpg?s=ab&v=1';
  const img={a:{'data-src':base},sets:0,complete:false,naturalWidth:0,
    getAttribute(k){ return k in this.a ? this.a[k] : null; },
    setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
  const source={style:{}};
  return {img, base, dataset:{pw:'1300',ph:'1752',spreadPages:'1'},style:{},
    previousElementSibling:null,
    getAttribute(k){ return k==='data-spread' ? String(i) : null; },
    querySelector(sel){ return sel==='img' ? img : source; },
    getBoundingClientRect(){ return {top:0,bottom:10}; }};
}
const pages=[0,1,2,3,4,5,6,7].map(mkPage);
const document={body:{style:{}},documentElement:{style:{}},
  querySelectorAll(){ return pages; }, querySelector(){ return pages[0]; }};
/*SECTION*/
const srcs=()=>pages.map(function(p){ return p.img.a.src; });
assert.deepEqual(srcs(), pages.map(function(){ return undefined; }),
  '0×0 下不挂任何页图（旧实现：每页都挂上原图，整卷齐取）');
flushTimers();
assert.equal(pages.filter(function(p){ return p.img.sets; }).length, 0, '0×0 下也不排合并换图');
// Flutter 给了尺寸（典型手机竖屏 384×823 CSS px，DPR 3.75）：立刻首排版、挂图，不等 200 ms 合并。
resize(384,823);
pages.forEach(function(p){
  assert.equal(p.img.sets, 1, '可用视口下每页只挂一次 src');
  if (FIT_IMAGES) {
    assert.match(p.img.a.src, /[?&]fit=\d+/, '按显示宽度取图，不先取原图');
  } else {
    assert.equal(p.img.a.src, p.base, '不降采样的文档挂原图');
  }
});
const fitted=srcs();
flushTimers();
assert.deepEqual(srcs(), fitted, '首排版后的合并换图不再改 src');
// 切到别的应用：WebView 缩成 0×0 再回来。不按 0 宽换档，回来尺寸没变就一张不重取。
resize(0,0);
flushTimers();
resize(384,823);
flushTimers();
assert.deepEqual(srcs(), fitted, '收起再回来同尺寸不重取');
pages.forEach(function(p){ assert.equal(p.img.sets, 1); });
''';

const String _swapHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2.625};
const decodes=[];
class Image {
  constructor(){ this.src=''; }
  decode(){ return new Promise((resolve,reject)=>{ decodes.push({src:this.src,resolve,reject}); }); }
}
const base='https://manga.local/img/p0.jpg?s=ab&v=1';
const img={a:{'data-src':base}, sets:0, complete:false, naturalWidth:0, decoding:'async',
  getAttribute(k){ return k in this.a ? this.a[k] : null; },
  setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
const page={dataset:{pw:'3840'}, __fitScale:0.2,
  getAttribute(k){ return k==='data-spread' ? '0' : null; },
  querySelector(){ return img; },
  getBoundingClientRect(){ return {top:0,bottom:10}; }};
const document={querySelectorAll(){ return [page]; }};
/*SECTION*/
const tick=()=>new Promise(r=>setImmediate(r));
(async()=>{
  _refitPage(page);
  assert.equal(img.a.src, base+'&fit=2048','首次挂 src（还没有画面）直接设');
  assert.equal(decodes.length,0);
  assert.equal(img.decoding,'async','首次加载不改成同步解码');
  img.complete=true; img.naturalWidth=2048;
  // 双击放大到 2×：在屏图先不动，离屏预取解码 2 档。
  ZOOM=2;
  _refitPage(page);
  assert.equal(img.a.src, base+'&fit=2048','解码完成前在屏图不换 src（否则黑闪一帧）');
  assert.equal(decodes.length,1);
  assert.equal(decodes[0].src, base+'&fit=4096');
  _refitPage(page);
  assert.equal(decodes.length,1,'同一档不重复预取');
  decodes[0].resolve(); await tick();
  assert.equal(img.a.src, base+'&fit=4096','解码好才换上');
  assert.equal(img.decoding,'sync','换上的在屏图同步解码，光栅等解码不露底');
  // 缩回途中又放大：过时的预取到货后丢弃，只认最后一次。
  ZOOM=1; _refitPage(page);
  ZOOM=3; _refitPage(page);
  assert.equal(decodes.length,3);
  decodes[1].resolve(); await tick();
  assert.equal(img.a.src, base+'&fit=4096','过时的 1 档预取不覆盖');
  decodes[2].resolve(); await tick();
  assert.equal(img.a.src, base+'&fit=8064');
  // 预取失败照换：交给在屏图的 error 监听打失败标记。
  ZOOM=1; _refitPage(page);
  decodes[3].reject(new Error('502')); await tick();
  assert.equal(img.a.src, base+'&fit=2048');
  // 预取中回到当前档：撤销挂起的换图。
  ZOOM=2; _refitPage(page);
  ZOOM=1; _refitPage(page);
  decodes[4].resolve(); await tick();
  assert.equal(img.a.src, base+'&fit=2048','回到当前档后挂起的换图作废');
})().catch(e=>{ console.error(e); process.exit(1); });
''';

const String _staleHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=/*WEBTOON*/;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2};
const decodes=[];
class Image {
  constructor(){ this.src=''; }
  decode(){ return new Promise((resolve)=>{ decodes.push({src:this.src,resolve}); }); }
}
function makePage(spread, top){
  const base='https://manga.local/img/p'+spread+'.jpg?v=1';
  const img={a:{'data-src':base}, sets:0, complete:false, naturalWidth:0, decoding:'async',
    getAttribute(k){ return k in this.a ? this.a[k] : null; },
    setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
  return {base, img, top, dataset:{pw:'1000'}, __fitScale:0.4,
    getAttribute(k){ return k==='data-spread' ? String(spread) : null; },
    querySelector(){ return img; },
    getBoundingClientRect(){ return {top:this.top,bottom:this.top+1000}; }};
}
// 分页：当前跨页 0，跨页 9 在窗口外。长条：near 在视口里，far 在下方五屏外。
const near=makePage(0, 0), far=makePage(9, 6000);
const document={querySelectorAll(){ return [near, far]; }};
/*SECTION*/
const tick=()=>new Promise(r=>setImmediate(r));
(async()=>{
  // 窗口外、还没有画面的页照常挂 src（交给懒加载），不算过期。
  _refitPage(near); _refitPage(far);
  assert.equal(near.img.a.src, near.base+'&fit=896');
  assert.equal(far.img.a.src, far.base+'&fit=896','没有画面的页直接挂 src');
  assert.equal(_staleFitPages, 0);
  for (const p of [near, far]) { p.img.complete=true; p.img.naturalWidth=896; }
  // 转屏：排版缩放变了。
  near.__fitScale=0.8; far.__fitScale=0.8;
  _refitPage(near); _refitPage(far);
  assert.equal(decodes.length, 1, '只有窗口内的页预取新档');
  assert.equal(decodes[0].src, near.base+'&fit=1664');
  assert.equal(far.img.a.src, far.base+'&fit=896', '窗口外已有画面的页不换档');
  assert.equal(far.img.sets, 1);
  assert.equal(far.__fitStale, true);
  assert.equal(_staleFitPages, 1);
  _refitPage(far);
  assert.equal(_staleFitPages, 1, '重复排换档不重复计数');
  decodes[0].resolve(); await tick();
  assert.equal(near.img.a.src, near.base+'&fit=1664');
  // 过期页回到窗口里：换成新档（预取解码后再换），计数清零。
  if (IS_WEBTOON) far.top=600; else CURRENT=9;
  _refitPage(far);
  assert.equal(decodes.length, 2);
  assert.equal(decodes[1].src, far.base+'&fit=1664');
  assert.equal(far.__fitStale, false);
  assert.equal(_staleFitPages, 0);
  decodes[1].resolve(); await tick();
  assert.equal(far.img.a.src, far.base+'&fit=1664');
  // 窗口外的页缩回原档（又转回来）同样只记过期；档位恰好回到在屏那张时不算过期。
  if (IS_WEBTOON) far.top=6000; else CURRENT=0;
  far.__fitScale=0.4; _refitPage(far);
  assert.equal(_staleFitPages, 1);
  far.__fitScale=0.8; _refitPage(far);
  assert.equal(far.__fitStale, false, '想要的档就是在屏那张：不过期');
  assert.equal(_staleFitPages, 0);
})().catch(e=>{ console.error(e); process.exit(1); });
''';

const String _resizeHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false, IS_VERTICAL_PAGED=false, RESERVE_R=0, RESERVE_B=0;
var ROTATE_WIDE=false, SPREAD_GUTTER=false;
const listeners={};
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2,
  addEventListener(type,fn){ (listeners[type]=listeners[type]||[]).push(fn); }};
const timers=[];
function setTimeout(fn){ timers.push(fn); return timers.length; }
function clearTimeout(id){ if (id) timers[id-1]=null; }
function flushTimers(){ timers.splice(0).forEach(function(fn){ if (fn) fn(); }); }
function getComputedStyle(){ return {marginBottom:'0px'}; }
function _applyWidePolicy(){}
function _bridge(){ return null; }
const img={a:{'data-src':'https://manga.local/img/p0.jpg?s=ab&v=1'},sets:0,
  complete:false,naturalWidth:0,
  getAttribute(k){ return k in this.a ? this.a[k] : null; },
  setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
const source={style:{}};
const page={dataset:{pw:'3840',ph:'5400',spreadPages:'1'},style:{},
  previousElementSibling:null,
  getAttribute(k){ return k==='data-spread' ? '0' : null; },
  querySelector(sel){ return sel==='img' ? img : source; },
  getBoundingClientRect(){ return {top:0,bottom:10}; }};
const document={body:{style:{}},documentElement:{style:{}},
  querySelectorAll(){ return [page]; }, querySelector(){ return page; }};
/*SECTION*/
assert.equal(img.sets,1,'开卷首排版立即取图，不等合并');
const opened=img.a.src;
for (let w=800; w<=1400; w+=40) {
  window.innerWidth=w;
  listeners.resize.forEach(function(fn){ fn(); });
}
assert.equal(img.sets,1,'拖动过程中不换档取图');
flushTimers();
assert.equal(img.sets,2,'停手后只按最终尺寸取一次');
assert.notEqual(img.a.src,opened);
assert.match(img.a.src,/&fit=\d+$/);
''';

const String _harness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2.625};
function mkPage(spread, pw, scale, base, nofit){
  const attrs={'data-spread':String(spread)};
  if (nofit) attrs['data-nofit']='1';
  const img={a:{}, sets:0, getAttribute(k){ return k in this.a ? this.a[k] : null; },
    setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
  if (base) img.a['data-src']=base;
  return {dataset:{pw:String(pw)}, __fitScale:scale, img,
    getAttribute(k){ return k in attrs ? attrs[k] : null; },
    querySelector(){ return img; },
    getBoundingClientRect(){ return {top:0,bottom:10}; }};
}
const pages=[];
const document={querySelectorAll(){ return pages; }};
/*SECTION*/
const base='https://manga.local/img/p0.jpg?s=ab&v=1';
const cur=mkPage(0,3840,0.2,base);
const next=mkPage(1,3840,0.2,'https://manga.local/img/p1.jpg?s=ab&v=1');
const off=mkPage(2,3840,0.2,'https://manga.local/img/p2.jpg',true);
const plain=mkPage(0,3840,0.2,null);
pages.push(cur,next,off,plain);
pages.forEach(_refitPage);
// 3840 × 0.2 × 2.625 = 2016 → 向上取整到 128 档 = 2048。
assert.equal(cur.img.a.src, base+'&fit=2048');
assert.equal(next.img.a.src,'https://manga.local/img/p1.jpg?s=ab&v=1&fit=2048');
assert.equal(off.img.a.src,undefined,'放弃降采样的页不再改 src');
assert.equal(plain.img.a.src,undefined,'没有 data-src（未开降采样）不碰');
_refitPage(cur);
assert.equal(cur.img.sets,1,'同一档不重设 src（不重新取图）');
ZOOM=1.6;
pages.forEach(_refitPage);
assert.equal(cur.img.a.src, base+'&fit=4096','屏上页放大到 2 档');
assert.equal(next.img.a.src,'https://manga.local/img/p1.jpg?s=ab&v=1&fit=2048','屏外邻页不跟着放大');
ZOOM=2.2;
_refitPage(cur);
// 2016 × 4 = 8064，恰是 128 的整数倍。
assert.equal(cur.img.a.src, base+'&fit=8064','超过 2 倍取 4 档');
ZOOM=1; CURRENT=1;
pages.forEach(_refitPage);
assert.equal(cur.img.a.src, base+'&fit=2048','离开屏幕退回 1 档');
// BUG-5910：缩放未知（还没排版）不是取原图的理由——0×0 视口下每页都是这个状态，旧实现
// 因此整卷原图齐取。什么都不挂，等排版（_layoutSource → _refitPage）。
const unknown=mkPage(0,3840,0,'https://manga.local/img/p3.jpg');
_refitPage(unknown);
assert.equal(unknown.img.a.src,undefined,'还没排版（缩放未知）不挂原图');
// manga.json 没给尺寸（pw 0）：没有可适配的宽度，原图是唯一的图。
const sizeless=mkPage(0,0,0.2,'https://manga.local/img/p4.jpg');
_refitPage(sizeless);
assert.equal(sizeless.img.a.src,'https://manga.local/img/p4.jpg','没有尺寸的页取原图');
// 视口不可用（0×0）：一张都不挂，连已排过版的页也不换档。
window.innerWidth=0;
const hidden=mkPage(0,3840,0.2,'https://manga.local/img/p5.jpg');
_refitPage(hidden);
_refitPage(sizeless);
assert.equal(hidden.img.a.src,undefined,'0×0 视口不挂图');
assert.equal(sizeless.img.sets,1,'0×0 视口不改已挂的图');
window.innerWidth=800;
''';

const String _pendingHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2};
const orig='https://manga.local/img/p1.jpg?v=1';
// HTML 里只有 data-src（BUG-5910），原图由 _refitPage 在视口可用时挂。
const img={a:{'data-src':orig}, sets:0,
  getAttribute(k){ return k in this.a ? this.a[k] : null; },
  setAttribute(k,v){ this.a[k]=String(v); this.sets++; }};
const attrs={'data-spread':'0','data-fit-pending':'1'};
// 占位尺寸 1350 宽、排版缩放 0.3。
const page={dataset:{pw:'1350'}, __fitScale:0.3,
  getAttribute(k){ return k in attrs ? attrs[k] : null; },
  removeAttribute(k){ delete attrs[k]; },
  querySelector(){ return img; },
  getBoundingClientRect(){ return {top:0,bottom:10}; }};
const document={querySelectorAll(){ return [page]; }};
/*SECTION*/
window.innerWidth=0;
_refitPage(page);
assert.equal(img.a.src, undefined, '0×0 视口：尺寸未知的页也不挂原图');
window.innerWidth=800;
_refitPage(page);
assert.equal(img.a.src, orig, '尺寸未知：不按占位尺寸换档，挂原图');
assert.equal(img.sets, 1);
_refitPage(page);
assert.equal(img.sets, 1, '原图在取，不重复挂');
// 原图到了：加载回调摘掉标记、回填真实尺寸（真实宽 2000），排版缩放按新几何变成 0.2。
page.removeAttribute('data-fit-pending');
page.dataset.pw='2000';
page.__fitScale=0.2;
_refitPage(page);
// 2000 × 0.2 × 2 = 800，恰是 32 的整数倍（画质缩放档）。原图还没 complete，直接换 src。
assert.equal(img.a.src, orig+'&fit=800&fq=1');
''';

const String _enhancedHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2.625};
const img={a:{'data-src':'https://manga.local/img/p0.jpg?v=1'}, complete:false, naturalWidth:0, naturalHeight:0,
  getAttribute(k){ return k in this.a ? this.a[k] : null; }, setAttribute(k,v){ this.a[k]=String(v); },
  removeAttribute(k){ delete this.a[k]; }};
const page={dataset:{pw:'3840', ph:'5400'}, __fitScale:0.2003, __srcScaleW:0.2003, __srcScaleH:0.2003,
  getAttribute(k){ return k==='data-spread' ? '0' : null; }, querySelector(){ return img; },
  getBoundingClientRect(){ return {top:0,bottom:10}; }};
const document={querySelectorAll(){ return [page]; }};
/*SECTION*/
_refitPage(page);
// 3840 × 0.2003 × 2.625 = 2019.02：按精确物理像素宽要图，不取整档（旧实现取到 32 / 128 的倍数再让 WebView 缩）。
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=2019&fq=1');
// 屏上页跟着 ZOOM 精确要图（不是 2 的幂档）：2019.02 × 1.5 = 3028.5。
ZOOM=1.5;
_refitPage(page);
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=3029&fq=1');
// 超过预放大上限（2 倍、16 Mpx：floor(sqrt(16777216 × 3840 / 5400)) = 3454）就按上限要图：
// 内核也只出这么大，ZOOM 再变不换 URL、不重转。
ZOOM=8;
_refitPage(page);
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=3454&fq=1');
ZOOM=6;
_refitPage(page);
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=3454&fq=1', '封顶后放大倍数变了也是同一张图');
// 点对点上屏：图到货且与屏幕物理像素 1:1（5400 × 0.2003 × 2.625 = 2839.3）→ data-crisp。
ZOOM=1;
img.complete=true; img.naturalWidth=2019; img.naturalHeight=2839;
_updateCrisp(page);
assert.equal(img.a['data-crisp'], '1', '1:1 时最近邻原样上屏，不让 WebView 双线性再糊一遍');
// 缩放手势途中不再 1:1：立刻摘掉，交回平滑缩放（最近邻非 1:1 会出锯齿）。
ZOOM=1.3;
_updateCrispAll();
assert.equal(img.a['data-crisp'], undefined);
// 原图（没转码 / 在线直读）与屏幕不是 1:1：不打。
ZOOM=1; img.naturalWidth=3840; img.naturalHeight=5400;
_updateCrisp(page);
assert.equal(img.a['data-crisp'], undefined);
// 还没加载完不打。
img.complete=false; img.naturalWidth=2019; img.naturalHeight=2839;
_updateCrisp(page);
assert.equal(img.a['data-crisp'], undefined);
''';

const String _textGammaHarness = r'''
const assert=require('node:assert/strict');
var ZOOM=1, CURRENT=0, IS_WEBTOON=false;
const window={innerWidth:800,innerHeight:1200,devicePixelRatio:2.625};
const img={a:{'data-src':'https://manga.local/img/p0.jpg?v=1'}, getAttribute(k){ return k in this.a ? this.a[k] : null; }, setAttribute(k,v){ this.a[k]=String(v); }};
const attrs={'data-spread':'0','data-tb':'0'};
const page={dataset:{pw:'3840'}, __fitScale:0.2, getAttribute(k){ return k in attrs ? attrs[k] : null; }, setAttribute(k,v){ attrs[k]=String(v); }, querySelector(){ return img; }, getBoundingClientRect(){ return {top:0,bottom:10}; }};
const document={querySelectorAll(){ return [page]; }};
/*SECTION*/
_refitPage(page);
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=2016&fq=g&tb=0');
// 后台 OCR 补上文字框：签名变了，页图按新框重取。
page.setAttribute('data-tb','3-abc');
_refitPage(page);
assert.equal(img.a.src, 'https://manga.local/img/p0.jpg?v=1&fit=2016&fq=g&tb=3-abc');
''';
