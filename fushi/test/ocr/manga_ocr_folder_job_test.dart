import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_cache_store.dart';
import 'package:fushi_engine/ocr/manga_ocr_local_model.dart';
import 'package:fushi_engine/ocr/manga_ocr_pipeline.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../sync/temp_dir_cleanup.dart';

/// 每页一个居中文字块的 fake 检测器，记录检测过的页尺寸。
class _FakeDetector implements OcrDetector {
  final List<String> detectedSizes = <String>[];

  @override
  Future<PageDetections> detect(img.Image page) async {
    detectedSizes.add('${page.width}x${page.height}');
    return PageDetections(
      textRegions: <DetectedTextRegion>[
        DetectedTextRegion(
          rect: OcrRect(
            left: 1,
            top: 1,
            right: page.width - 1.0,
            bottom: page.height - 1.0,
          ),
          score: 0.9,
          classId: 1,
          insideBubble: true,
        ),
      ],
      bubbles: const <OcrRect>[],
    );
  }
}

/// 用页宽标记文本的 fake 识别器（页宽在本测试里逐页唯一）。
class _FakeRecognizer implements OcrRecognizer {
  int calls = 0;

  @override
  Future<String> recognize(img.Image page, OcrRect box) async {
    calls++;
    return 'text-w${page.width}';
  }
}

/// 写一张 [width]x[height] 的真实 PNG（走真实解码路径）。
void _writePng(String path, int width, int height) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(img.encodePng(img.Image(width: width, height: height)));
}

/// 写一张 [width]x[height] 的真实 BMP（BUG-1121：bmp 页必须走完整解码路径）。
///
/// 手写标准 24 位 BI_RGB（扫描仪 / 画图软件出的就是这种）。不用 `img.encodeBmp`：它写的是
/// 24 位 + BI_BITFIELDS，不合 BMP 规范，原生解码器（2026-10-18 起）拒收。
void _writeBmp(String path, int width, int height) {
  final int stride = (width * 3 + 3) & ~3;
  final int size = 54 + stride * height;
  final ByteData b = ByteData(size)
    ..setUint8(0, 0x42)
    ..setUint8(1, 0x4d)
    ..setUint32(2, size, Endian.little)
    ..setUint32(10, 54, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, width, Endian.little)
    ..setInt32(22, height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, 24, Endian.little)
    ..setUint32(34, stride * height, Endian.little);
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(b.buffer.asUint8List());
}

void main() {
  group('estimateMangaFontSize', () {
    test('sqrt(面积/字符数) 估计', () {
      const OcrBlock block = OcrBlock(
        box: OcrRect(left: 0, top: 0, right: 40, bottom: 90),
        vertical: true,
        lines: <String>['あいうえ', 'かきくけこ'], // 9 字，面积 3600 → 20px
      );
      expect(estimateMangaFontSize(block), closeTo(20, 0.001));
    });

    test('无字符 / 零面积回 0（渲染端有兜底）', () {
      const OcrBlock empty = OcrBlock(
        box: OcrRect(left: 0, top: 0, right: 40, bottom: 90),
        vertical: false,
        lines: <String>[],
      );
      expect(estimateMangaFontSize(empty), 0);
      const OcrBlock zeroArea = OcrBlock(
        box: OcrRect(left: 5, top: 5, right: 5, bottom: 5),
        vertical: false,
        lines: <String>['あ'],
      );
      expect(estimateMangaFontSize(zeroArea), 0);
    });
  });

  test('组装 payload 时升级旧缓存中的倾斜竖排方向', () {
    const OcrPageResult cached = OcrPageResult(
      pageIndex: 0,
      imageWidth: 100,
      imageHeight: 140,
      blocks: <OcrBlock>[
        OcrBlock(
          box: OcrRect(left: 0, top: 0, right: 100, bottom: 140),
          vertical: false,
          lines: <String>['進化を体感'],
        ),
      ],
    );

    final MokuroPayload payload = buildMangaPayloadFromResults(
      <MangaOcrPageFile>[
        MangaOcrPageFile(file: File('unused.jpg'), relativeUrl: 'page.jpg'),
      ],
      const <OcrPageResult>[cached],
    );

    expect(payload.images.single.blocks.single.isVertical, isTrue);
  });

  group('ocrPageCacheFileName', () {
    test('子目录斜杠折叠', () {
      expect(ocrPageCacheFileName('p001.jpg'), 'p001.jpg.json');
      expect(ocrPageCacheFileName('vol1/p001.jpg'), 'vol1__p001.jpg.json');
    });
  });

  group('enumerateMangaPages', () {
    test('递归下钻、白名单扩展名、排除产物目录、自然序', () {
      final Directory root = Directory.systemTemp.createTempSync('manga_enum_');
      addTearDown(() => cleanupTempDir(root));
      _writePng(p.join(root.path, 'p10.png'), 10, 10);
      _writePng(p.join(root.path, 'p2.png'), 10, 10);
      _writePng(p.join(root.path, 'extra', 'p1.png'), 10, 10);
      // bmp 页：导入白名单认它，OCR 枚举也必须收（BUG-1121）。
      _writeBmp(p.join(root.path, 'p3.bmp'), 10, 10);
      // 二层子目录：**要收**。已入库书的页图在 `images/<源子目录>/页`，
      // mokuro.moe 的卷 CBZ 顶层带 `<卷名>/`，页图正落在这一层；旧实现只扫一层
      // 子目录，整本书一页都枚举不到（BUG-1434）。
      _writePng(p.join(root.path, 'extra', 'deep', 'x.png'), 10, 10);
      // 产物目录里的图：不收。
      _writePng(p.join(root.path, kMangaOcrOutDirName, 'y.png'), 10, 10);
      // 嵌套在子目录里的产物目录：同样不收。
      _writePng(
        p.join(root.path, 'extra', kMangaOcrOutDirName, 'z.png'),
        10,
        10,
      );
      // 非图片：不收。
      File(p.join(root.path, 'note.txt')).writeAsStringSync('x');

      final List<MangaOcrPageFile> pages = enumerateMangaPages(root);
      expect(
        pages.map((MangaOcrPageFile page) => page.relativeUrl).toList(),
        <String>[
          'extra/deep/x.png',
          'extra/p1.png',
          'p2.png',
          'p3.bmp',
          'p10.png',
        ],
        reason: '正斜杠相对 url + 自然序（p2 < p3 < p10）',
      );
    });

    // 反馈 R5-5ZYeLCR 的文件夹：补零位数前后不一（09 → 010 → 099 → 0100）。
    test('补零位数不一致的页名按页号排', () {
      final Directory root = Directory.systemTemp.createTempSync('manga_enum_');
      addTearDown(() => cleanupTempDir(root));
      final List<String> expected = <String>[
        '00.jpeg',
        for (int i = 1; i <= 185; i++) '0$i.jpg',
      ];
      for (final String name in expected.reversed) {
        File(p.join(root.path, name)).writeAsBytesSync(const <int>[]);
      }
      expect(
        enumerateMangaPages(
          root,
        ).map((MangaOcrPageFile page) => page.relativeUrl),
        expected,
      );
    });

    test('全角数字的页名同样按页号排', () {
      final Directory root = Directory.systemTemp.createTempSync('manga_enum_');
      addTearDown(() => cleanupTempDir(root));
      for (final String name in <String>['１０.jpg', '２.jpg', '１.jpg']) {
        File(p.join(root.path, name)).writeAsBytesSync(const <int>[]);
      }
      expect(
        enumerateMangaPages(
          root,
        ).map((MangaOcrPageFile page) => page.relativeUrl),
        <String>['１.jpg', '２.jpg', '１０.jpg'],
      );
    });

    test('下钻深度封顶 kMangaPageScanMaxDepth，更深的不收', () {
      final Directory root = Directory.systemTemp.createTempSync(
        'manga_enum_deep_',
      );
      addTearDown(() => cleanupTempDir(root));
      // 恰好在上限层：收。
      final List<String> atLimit = <String>[
        root.path,
        for (int i = 0; i < kMangaPageScanMaxDepth; i++) 'd$i',
        'ok.png',
      ];
      _writePng(p.joinAll(atLimit), 10, 10);
      // 再深一层：不收（防误选磁盘根时走穿整棵树）。
      final List<String> tooDeep = <String>[
        root.path,
        for (int i = 0; i < kMangaPageScanMaxDepth + 1; i++) 'e$i',
        'nope.png',
      ];
      _writePng(p.joinAll(tooDeep), 10, 10);

      final List<String> urls = enumerateMangaPages(
        root,
      ).map((MangaOcrPageFile page) => page.relativeUrl).toList();
      expect(urls, hasLength(1));
      expect(urls.single, endsWith('ok.png'));
    });

    test('跳过群晖 @eaDir、__MACOSX 与 ._ AppleDouble（BUG-4916）', () {
      // 放在 NAS 上 / 从 macOS 压缩包解出来的页图目录：缩略图与资源叉都是 .jpg，
      // 递归枚举不过滤就当成真页插进卷里（页数翻倍、空白页、OCR 白跑）。
      final Directory root = Directory.systemTemp.createTempSync(
        'manga_enum_junk_',
      );
      addTearDown(() => cleanupTempDir(root));
      _writePng(p.join(root.path, '001.png'), 10, 10);
      _writePng(p.join(root.path, 'ch2', '002.png'), 10, 10);
      _writePng(
        p.join(root.path, '@eaDir', '001.png', 'SYNOPHOTO_THUMB_M.png'),
        10,
        10,
      );
      _writePng(
        p.join(root.path, 'ch2', '@EADIR', '002.png', 'SYNOPHOTO_THUMB_S.png'),
        10,
        10,
      );
      _writePng(p.join(root.path, '__MACOSX', 'ch2', '002.png'), 10, 10);
      File(p.join(root.path, '._001.png')).writeAsBytesSync(<int>[0, 5, 22, 7]);
      File(
        p.join(root.path, 'ch2', '._002.png'),
      ).writeAsBytesSync(<int>[0, 5, 22, 7]);

      final List<String> urls = enumerateMangaPages(
        root,
      ).map((MangaOcrPageFile page) => page.relativeUrl).toList();
      expect(urls, <String>['001.png', 'ch2/002.png']);
    });
  });

  group('runMangaOcrFolderJob', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('manga_job_');
      // 页宽逐页唯一（40/50/60），fake 识别文本借页宽定位页。
      _writePng(p.join(root.path, 'p1.png'), 40, 80);
      _writePng(p.join(root.path, 'p2.png'), 50, 80);
      _writePng(p.join(root.path, 'p3.png'), 60, 80);
    });

    tearDown(() => cleanupTempDir(root));

    test('解码时烘焙 EXIF 方向，OCR 坐标与浏览器显示坐标一致', () async {
      final img.Image encoded = img.Image(width: 40, height: 80)
        ..exif.imageIfd.orientation = 6;
      final File page = File(p.join(root.path, 'oriented.jpg'));
      page.writeAsBytesSync(img.encodeJpg(encoded));

      final img.Image decoded = await decodeMangaPageFile(page);

      expect(decoded.width, 80);
      expect(decoded.height, 40);
      expect(decoded.exif.imageIfd.hasOrientation, isFalse);
    });

    test(
      'visible page fills only its cache and preserves volume output',
      () async {
        final File output = File(
          p.join(root.path, kMangaOcrOutDirName, kMangaOcrOutputFileName),
        );
        output.parent.createSync(recursive: true);
        output.writeAsStringSync('existing volume');
        final _FakeDetector detector = _FakeDetector();
        final OcrPageResult page = await runMangaOcrPageJob(
          imageDirPath: root.path,
          engineSignature: kLocalMangaOcrEngineSignature,
          detector: detector,
          recognizer: _FakeRecognizer(),
          relativeUrl: 'p2.png',
        );
        expect(detector.detectedSizes, <String>['50x80']);
        expect(page.imageWidth, 50, reason: '单页任务直接交回该页结果');
        expect(output.readAsStringSync(), 'existing volume');
        // 再要同一页：命中逐页缓存，不再跑推理，结果相同。
        final _FakeDetector again = _FakeDetector();
        final OcrPageResult cached = await runMangaOcrPageJob(
          imageDirPath: root.path,
          engineSignature: kLocalMangaOcrEngineSignature,
          detector: again,
          recognizer: _FakeRecognizer(),
          relativeUrl: 'p2.png',
        );
        expect(again.detectedSizes, isEmpty);
        expect(cached.imageWidth, 50);
        final _FakeDetector next = _FakeDetector();
        await runMangaOcrFolderJob(
          imageDirPath: root.path,
          engineSignature: kLocalMangaOcrEngineSignature,
          detector: next,
          recognizer: _FakeRecognizer(),
        );
        expect(next.detectedSizes, <String>['40x80', '60x80']);
        expect(parseMangaJson(output.readAsStringSync()).images, hasLength(3));
      },
    );

    test(
      'visible page request rejects paths absent from managed manifest',
      () async {
        final _FakeDetector detector = _FakeDetector();
        await expectLater(
          runMangaOcrPageJob(
            imageDirPath: root.path,
            engineSignature: kLocalMangaOcrEngineSignature,
            detector: detector,
            recognizer: _FakeRecognizer(),
            relativeUrl: '../outside.png',
          ),
          throwsArgumentError,
        );
        expect(detector.detectedSizes, isEmpty);
      },
    );

    test('全卷：逐页进度、manga.json 内容（url/尺寸/块）、缓存落盘', () async {
      final _FakeDetector detector = _FakeDetector();
      final _FakeRecognizer recognizer = _FakeRecognizer();
      final List<List<int>> progress = <List<int>>[];

      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: recognizer,
        onProgress: (int done, int total, int pageIndex) =>
            progress.add(<int>[done, total]),
      );

      expect(progress, <List<int>>[
        <int>[1, 3],
        <int>[2, 3],
        <int>[3, 3],
      ]);
      expect(
        outPath,
        p.join(root.path, kMangaOcrOutDirName, kMangaOcrOutputFileName),
      );

      final MokuroPayload payload = parseMangaJson(
        File(outPath).readAsStringSync(),
      );
      expect(payload.images, hasLength(3));
      expect(
        payload.images.map((MokuroImage image) => image.url).toList(),
        <String>['p1.png', 'p2.png', 'p3.png'],
      );
      expect(payload.images[1].size.width, 50);
      expect(payload.images[1].size.height, 80);
      expect(payload.images[0].blocks, hasLength(1));
      expect(payload.images[0].blocks.single.lines.single, 'text-w40');
      expect(payload.images[0].blocks.single.fontSize, greaterThan(0));

      // 逐页断点缓存：一页一文件。
      final Directory cacheDir = Directory(
        p.join(
          root.path,
          kMangaOcrOutDirName,
          kMangaOcrPagesCacheDirName,
          kLocalMangaOcrEngineSignature,
        ),
      );
      expect(
        cacheDir.listSync().map((FileSystemEntity e) => p.basename(e.path)),
        containsAll(<String>['p1.png.json', 'p2.png.json', 'p3.png.json']),
      );
    });

    test('BUG-5384 改道按页身份：目录多一张不在页表里的图，任务仍去识别读者那页', () async {
      // 书目录：images/ 下 3 页 + 一张排在最前、不在阅读器页表里的图。任务页表
      // = [000_extra, p1, p2, p3]，阅读器页表 = [p1, p2, p3]。
      final Directory book = Directory.systemTemp.createTempSync(
        'manga_job_identity_',
      );
      addTearDown(() => cleanupTempDir(book));
      _writePng(p.join(book.path, 'images', '000_extra.png'), 30, 80);
      _writePng(p.join(book.path, 'images', 'p1.png'), 40, 80);
      _writePng(p.join(book.path, 'images', 'p2.png'), 50, 80);
      _writePng(p.join(book.path, 'images', 'p3.png'), 60, 80);

      // 读者在阅读器第 3 页（p3，阅读器页号 2）。按旧的裸页号改道，任务会去跑
      // 它自己的第 2 张（p2）；按身份改道必须先跑 p3。
      final List<String?> requests = <String?>['images/p3.png'];
      final _FakeDetector detector = _FakeDetector();
      final List<int> progressPages = <int>[];
      await runMangaOcrFolderJob(
        imageDirPath: book.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: _FakeRecognizer(),
        onProgress: (int done, int total, int pageIndex) =>
            progressPages.add(pageIndex),
        takeFocus: () => requests.isEmpty ? null : requests.removeAt(0),
      );

      expect(detector.detectedSizes.first, '60x80', reason: '先识别的是 p3');
      expect(progressPages.first, 3, reason: '进度报的是任务自己页表里的页号');
    });

    test('BUG-5384 改道到不在任务页表里的身份：忽略，不挪游标', () async {
      final List<String?> requests = <String?>['images/missing.png'];
      final _FakeDetector detector = _FakeDetector();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: _FakeRecognizer(),
        startPage: 1,
        takeFocus: () => requests.isEmpty ? null : requests.removeAt(0),
      );
      expect(detector.detectedSizes, <String>['50x80', '60x80', '40x80']);
    });

    test('startPage：当前页先识别、进度带真实页号，manga.json 与从头跑一致', () async {
      final Directory fromStart = Directory.systemTemp.createTempSync(
        'manga_job_start0_',
      );
      addTearDown(() => cleanupTempDir(fromStart));
      _writePng(p.join(fromStart.path, 'p1.png'), 40, 80);
      _writePng(p.join(fromStart.path, 'p2.png'), 50, 80);
      _writePng(p.join(fromStart.path, 'p3.png'), 60, 80);
      final String baselinePath = await runMangaOcrFolderJob(
        imageDirPath: fromStart.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: _FakeDetector(),
        recognizer: _FakeRecognizer(),
      );

      final _FakeDetector detector = _FakeDetector();
      final List<List<int>> progress = <List<int>>[];
      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: _FakeRecognizer(),
        startPage: 1,
        onProgress: (int done, int total, int pageIndex) =>
            progress.add(<int>[done, total, pageIndex]),
      );

      expect(detector.detectedSizes, <String>[
        '50x80',
        '60x80',
        '40x80',
      ], reason: '读者在第 2 页（index 1）：它先识别，再向后，最后绕回开头');
      expect(progress, <List<int>>[
        <int>[1, 3, 1],
        <int>[2, 3, 2],
        <int>[3, 3, 0],
      ]);
      // 落盘时刻（completed_at_ms）随运行而变，不属于产物内容。
      String withoutCompletedAt(String path) => File(
        path,
      ).readAsStringSync().replaceAll(RegExp(r',"completed_at_ms":\d+'), '');
      expect(File(outPath).readAsStringSync(), contains('"completed_at_ms":'));
      expect(
        withoutCompletedAt(outPath),
        withoutCompletedAt(baselinePath),
        reason: '起点只影响处理顺序，不影响产物内容与页序',
      );
    });

    test('取消：页边界停 + 已完成页缓存保留；重跑只补缺页', () async {
      final _FakeDetector detector = _FakeDetector();
      final _FakeRecognizer recognizer = _FakeRecognizer();
      final OcrCancelToken token = OcrCancelToken();

      await expectLater(
        runMangaOcrFolderJob(
          imageDirPath: root.path,
          engineSignature: kLocalMangaOcrEngineSignature,
          detector: detector,
          recognizer: recognizer,
          cancelToken: token,
          onProgress: (int done, int total, int pageIndex) {
            if (done == 1) token.cancel();
          },
        ),
        throwsA(isA<OcrCancelledException>()),
      );
      expect(detector.detectedSizes, <String>['40x80'], reason: '取消后第二页不应再检测');

      // 重跑：第一页命中缓存，检测只补 p2/p3。
      final _FakeDetector detector2 = _FakeDetector();
      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector2,
        recognizer: recognizer,
      );
      expect(detector2.detectedSizes, <String>['50x80', '60x80']);
      final MokuroPayload payload = parseMangaJson(
        File(outPath).readAsStringSync(),
      );
      expect(payload.images, hasLength(3));
      expect(
        payload.images[0].blocks.single.lines.single,
        'text-w40',
        reason: '缓存页的识别结果必须原样进入 manga.json',
      );
    });

    // BUG-1173：缓存目录名带模型内容指纹，换模型后必须整卷重跑而不是复用旧结果。
    test('引擎签名不同（换模型）时不复用旧页缓存', () async {
      const String oldSignature = '$kLocalMangaOcrEngineSignature-aaaaaaaaaaaa';
      const String newSignature = '$kLocalMangaOcrEngineSignature-bbbbbbbbbbbb';
      final _FakeRecognizer recognizer = _FakeRecognizer();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: oldSignature,
        detector: _FakeDetector(),
        recognizer: recognizer,
      );
      final int callsAfterFirstRun = recognizer.calls;
      expect(callsAfterFirstRun, greaterThan(0));

      // 同签名重跑：全部命中缓存，识别器一次都不再调用。
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: oldSignature,
        detector: _FakeDetector(),
        recognizer: recognizer,
      );
      expect(recognizer.calls, callsAfterFirstRun, reason: '同模型必须走断点缓存');

      // 换模型（签名变）：旧结果不得复用，整卷重跑。
      final _FakeDetector newDetector = _FakeDetector();
      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: newSignature,
        detector: newDetector,
        recognizer: recognizer,
      );
      expect(newDetector.detectedSizes, <String>[
        '40x80',
        '50x80',
        '60x80',
      ], reason: '换模型后每页都要重新检测，不能沿用另一份模型的缓存');
      expect(recognizer.calls, greaterThan(callsAfterFirstRun));

      final Directory cacheRoot = Directory(
        p.join(root.path, kMangaOcrOutDirName, kMangaOcrPagesCacheDirName),
      );
      expect(
        Directory(p.join(cacheRoot.path, oldSignature)).existsSync(),
        isTrue,
      );
      expect(
        Directory(p.join(cacheRoot.path, newSignature)).existsSync(),
        isTrue,
      );
      expect(
        parseMangaJson(File(outPath).readAsStringSync()).ocr?.engineSignature,
        newSignature,
        reason: '产物元数据必须记录真正产出它的引擎签名',
      );
    });

    test('含 .bmp 页：整卷 OCR 真实解码、不再静默跳过（BUG-1121）', () async {
      final Directory mixed = Directory.systemTemp.createTempSync('manga_bmp_');
      addTearDown(() => cleanupTempDir(mixed));
      _writePng(p.join(mixed.path, 'p1.png'), 40, 80);
      _writeBmp(p.join(mixed.path, 'p2.bmp'), 50, 80);

      final _FakeDetector detector = _FakeDetector();
      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: mixed.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: _FakeRecognizer(),
      );

      expect(detector.detectedSizes, <String>[
        '40x80',
        '50x80',
      ], reason: 'bmp 页必须真实解码并进入检测，而非被扩展名白名单静默跳过');
      final MokuroPayload payload = parseMangaJson(
        File(outPath).readAsStringSync(),
      );
      expect(
        payload.images.map((MokuroImage image) => image.url).toList(),
        <String>['p1.png', 'p2.bmp'],
        reason: '产物 manga.json 必须包含 bmp 页（不缺页）',
      );
    });

    test('空目录报错（不产出空 manga.json）', () async {
      final Directory empty = Directory.systemTemp.createTempSync(
        'manga_empty_',
      );
      addTearDown(() => cleanupTempDir(empty));
      await expectLater(
        runMangaOcrFolderJob(
          imageDirPath: empty.path,
          engineSignature: kLocalMangaOcrEngineSignature,
          detector: _FakeDetector(),
          recognizer: _FakeRecognizer(),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('损坏缓存当 miss：该页重跑', () async {
      final _FakeRecognizer recognizer = _FakeRecognizer();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: _FakeDetector(),
        recognizer: recognizer,
      );
      // 毁掉第二页缓存。
      File(
        p.join(
          root.path,
          kMangaOcrOutDirName,
          kMangaOcrPagesCacheDirName,
          kLocalMangaOcrEngineSignature,
          'p2.png.json',
        ),
      ).writeAsStringSync('not json');
      final _FakeDetector detector = _FakeDetector();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: recognizer,
      );
      expect(detector.detectedSizes, <String>['50x80'], reason: '只有损坏缓存的页重新检测');
    });

    test('源图变化只失效对应页缓存', () async {
      final _FakeRecognizer recognizer = _FakeRecognizer();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: _FakeDetector(),
        recognizer: recognizer,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      _writePng(p.join(root.path, 'p2.png'), 55, 80);

      final _FakeDetector detector = _FakeDetector();
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: kLocalMangaOcrEngineSignature,
        detector: detector,
        recognizer: recognizer,
      );
      expect(detector.detectedSizes, <String>['55x80']);
    });
  });

  group('BUG-2813 行几何与旧版缓存升级', () {
    test('relayoutableMangaOcrEngineSignatures：同模型指纹的 v4 签名', () {
      expect(
        relayoutableMangaOcrEngineSignatures(
          '$kLocalMangaOcrEngineSignature-36f475259340',
        ),
        <String>['local-onnx-v4-antialias-text-dedup-36f475259340'],
      );
      expect(
        relayoutableMangaOcrEngineSignatures(kLocalMangaOcrEngineSignature),
        <String>['local-onnx-v4-antialias-text-dedup'],
      );
      expect(
        relayoutableMangaOcrEngineSignatures('google-lens-v2-niratan-ja'),
        isEmpty,
      );
      expect(
        relayoutableMangaOcrEngineSignatures(
          '${kLocalMangaOcrEngineSignature}x',
        ),
        isEmpty,
      );
    });

    MangaOcrMetadata meta(String engine, String signature) => MangaOcrMetadata(
      engine: engine,
      engineSignature: signature,
      schemaVersion: 1,
    );

    test('isMangaOcrRelayoutCandidate：只认本地引擎的 v4 结果', () {
      expect(
        isMangaOcrRelayoutCandidate(
          meta('local_onnx', 'local-onnx-v4-antialias-text-dedup-36f475259340'),
        ),
        isTrue,
      );
      expect(
        isMangaOcrRelayoutCandidate(
          meta('local_onnx', '$kLocalMangaOcrEngineSignature-36f475259340'),
        ),
        isFalse,
      );
      expect(
        isMangaOcrRelayoutCandidate(
          meta('google_lens', 'local-onnx-v4-antialias-text-dedup'),
        ),
        isFalse,
      );
      expect(isMangaOcrRelayoutCandidate(null), isFalse);
    });

    test('isMangaOcrRelayoutPending：当前本地模型推得出本卷旧签名才算', () {
      final MangaOcrMetadata v4 = meta(
        'local_onnx',
        'local-onnx-v4-antialias-text-dedup-36f475259340',
      );
      expect(
        isMangaOcrRelayoutPending(
          v4,
          localEngineSignature: '$kLocalMangaOcrEngineSignature-36f475259340',
        ),
        isTrue,
      );
      // 模型文件换过（指纹不同）：旧缓存不是当前模型的结果，排下去是整卷重认。
      expect(
        isMangaOcrRelayoutPending(
          v4,
          localEngineSignature: '$kLocalMangaOcrEngineSignature-0123456789ab',
        ),
        isFalse,
      );
      // 选的是另一个本地模型（签名体系不同）：同理不能当成升级。
      expect(
        isMangaOcrRelayoutPending(
          v4,
          localEngineSignature:
              '${MangaOcrLocalModel.mangaCtc.cacheSignature}-36f475259340',
        ),
        isFalse,
      );
      expect(
        isMangaOcrRelayoutPending(v4, localEngineSignature: null),
        isFalse,
      );
      expect(
        isMangaOcrRelayoutPending(
          meta(
            'google_lens',
            'local-onnx-v4-antialias-text-dedup-36f475259340',
          ),
          localEngineSignature: '$kLocalMangaOcrEngineSignature-36f475259340',
        ),
        isFalse,
      );
    });

    test('行框写成 mokuro lines_coords，解析回来一一对应', () {
      final List<MangaOcrPageFile> pages = <MangaOcrPageFile>[
        MangaOcrPageFile(file: File('p1.png'), relativeUrl: 'p1.png'),
      ];
      const OcrPageResult result = OcrPageResult(
        pageIndex: 0,
        imageWidth: 400,
        imageHeight: 600,
        blocks: <OcrBlock>[
          OcrBlock(
            box: OcrRect(left: 100, top: 50, right: 180, bottom: 250),
            vertical: true,
            lines: <String>['あいう', 'えお'],
            lineBoxes: <OcrRect>[
              OcrRect(left: 140, top: 50, right: 180, bottom: 250),
              OcrRect(left: 100, top: 50, right: 140, bottom: 190),
            ],
          ),
        ],
      );
      final MokuroPayload payload = buildMangaPayloadFromResults(
        pages,
        <OcrPageResult>[result],
      );
      final MokuroBlock block = parseMangaJson(
        jsonEncode(mangaPayloadToJson(payload)),
      ).images.single.blocks.single;
      expect(block.lines, <String>['あいう', 'えお']);
      expect(block.linesCoords, <List<List<double>>>[
        <List<double>>[
          <double>[140, 50],
          <double>[180, 50],
          <double>[180, 250],
          <double>[140, 250],
        ],
        <List<double>>[
          <double>[100, 50],
          <double>[140, 50],
          <double>[140, 190],
          <double>[100, 190],
        ],
      ]);
    });

    test('只有 v4 缓存的卷：整卷任务逐页只补几何，不检测不识别，产物带 lines_coords', () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'manga_relayout_',
      );
      addTearDown(() => cleanupTempDir(root));
      _writePng(p.join(root.path, 'p1.png'), 40, 80);
      _writePng(p.join(root.path, 'p2.png'), 50, 80);
      const String suffix = '-36f475259340';
      final List<MangaOcrPageFile> pages = enumerateMangaPages(root);
      final MangaOcrFilePageCache legacy = MangaOcrFilePageCache(
        cacheDir: Directory(
          p.join(
            root.path,
            kMangaOcrOutDirName,
            kMangaOcrPagesCacheDirName,
            'local-onnx-v4-antialias-text-dedup$suffix',
          ),
        ),
        pages: pages,
      );
      for (int i = 0; i < pages.length; i++) {
        await legacy.fill(
          i,
          () async => OcrPageResult(
            pageIndex: i,
            imageWidth: i == 0 ? 40 : 50,
            imageHeight: 80,
            blocks: const <OcrBlock>[
              OcrBlock(
                box: OcrRect(left: 1, top: 1, right: 30, bottom: 79),
                vertical: true,
                lines: <String>['あいうえ'],
              ),
            ],
          ),
        );
      }
      final _FakeDetector detector = _FakeDetector();
      final _RelayoutRecognizer recognizer = _RelayoutRecognizer();
      final String outPath = await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: '$kLocalMangaOcrEngineSignature$suffix',
        detector: detector,
        recognizer: recognizer,
      );
      expect(detector.detectedSizes, isEmpty);
      expect(recognizer.recognizeCalls, 0);
      expect(recognizer.layoutCalls, 2);
      final MokuroPayload payload = parseMangaJson(
        File(outPath).readAsStringSync(),
      );
      expect(
        payload.ocr!.engineSignature,
        '$kLocalMangaOcrEngineSignature$suffix',
      );
      for (final MokuroImage image in payload.images) {
        final MokuroBlock block = image.blocks.single;
        expect(block.lines, <String>['あい', 'うえ']);
        expect(block.linesCoords, hasLength(2));
      }
      // 再跑一次：当前版本缓存已齐，什么都不做。
      await runMangaOcrFolderJob(
        imageDirPath: root.path,
        engineSignature: '$kLocalMangaOcrEngineSignature$suffix',
        detector: detector,
        recognizer: recognizer,
      );
      expect(recognizer.layoutCalls, 2);
    });
  });
}

/// 只会给已识别文本补两列几何的识别器；被要求识别就报错。
class _RelayoutRecognizer implements LineLayoutOcrRecognizer {
  int recognizeCalls = 0;
  int layoutCalls = 0;

  @override
  Future<String> recognize(img.Image page, OcrRect box) async {
    recognizeCalls++;
    throw StateError('relayout must not re-recognise');
  }

  @override
  Future<OcrRecognition> layoutRecognized(
    img.Image page,
    OcrRect box,
    String text, {
    required bool vertical,
  }) async {
    layoutCalls++;
    final double mid = (box.left + box.right) / 2;
    return OcrRecognition(
      text: text,
      vertical: vertical,
      lines: <String>[text.substring(0, 2), text.substring(2)],
      lineBoxes: <OcrRect>[
        OcrRect(left: mid, top: box.top, right: box.right, bottom: box.bottom),
        OcrRect(left: box.left, top: box.top, right: mid, bottom: box.bottom),
      ],
    );
  }
}
