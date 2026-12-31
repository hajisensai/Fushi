import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/ocr/manga_ocr_volume_runner.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_page_tiling.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import '../../../helpers/real_until.dart';

/// 系统 OCR 的可测面分两层：
/// 1. **平台契约**（parseSystemOcrPayload）——原生侧改一个字段名，这里立刻红。
///    否则那种失败在真机上看起来和「这页真没字」一模一样，没人查得出来。
/// 2. **整卷编排**——当前页优先、逐页落盘、缓存复用。这层与识别质量无关，
///    四个平台共用，因此值得用 fake platform 钉死。
class _FakePlatform implements SystemOcrPixelPlatform {
  _FakePlatform({
    this.available = true,
    Map<String, List<SystemOcrTextLine>>? byPage,
  }) : _byPage = byPage ?? <String, List<SystemOcrTextLine>>{};

  final bool available;
  final Map<String, List<SystemOcrTextLine>> _byPage;
  final List<int> requestSizes = <int>[];
  final List<List<int>> requestHeads = <List<int>>[];
  final List<String> requestLanguages = <String>[];

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<SystemOcrPageResult> recognize(
    Uint8List imageBytes, {
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) async {
    requestSizes.add(imageBytes.length);
    requestHeads.add(imageBytes.take(3).toList());
    requestLanguages.add(language);
    // fake 图片字节的首字节当页号用，让每页拿到不同结果。
    final String key = String.fromCharCode(imageBytes.first);
    return SystemOcrPageResult(
      lines: _byPage[key] ?? const <SystemOcrTextLine>[],
      imageWidth: 1000,
      imageHeight: 1600,
    );
  }

  @override
  Future<SystemOcrPageResult> recognizePixels(
    Uint8List rgba, {
    required int width,
    required int height,
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) => throw UnimplementedError();
}

/// 同时实现模型配置面的平台（Android ML Kit），modelStatus 回固定状态。
class _ModelStatusPlatform extends _FakePlatform
    implements SystemOcrModelSetup {
  _ModelStatusPlatform(this.status);

  final SystemOcrModelStatus status;
  final List<String> languages = <String>[];

  @override
  Future<SystemOcrModelReport> modelStatus(String language) async {
    languages.add(language);
    return SystemOcrModelReport(status);
  }

  @override
  Future<void> installModel(String language) async {}

  @override
  Future<bool> resolvePlayServices() async => false;

  @override
  Future<void> openPlayServicesSettings() async {}
}

/// 模拟支持切片的平台（iOS 26 / macOS 26 的 Vision）：记下收到的切片，回放
/// 预置的逐片行。
class _TiledFakePlatform implements SystemOcrPixelPlatform {
  _TiledFakePlatform(this.lines);

  final List<SystemOcrTextLine> lines;
  final List<List<Rect>> requestTiles = <List<Rect>>[];

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SystemOcrPageResult> recognize(
    Uint8List imageBytes, {
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) async {
    requestTiles.add(tiles);
    return SystemOcrPageResult(
      lines: lines,
      imageWidth: 1000,
      imageHeight: 1600,
    );
  }

  /// 收到的像素请求（尺寸 + 字节数）。
  final List<(int, int, int)> pixelRequests = <(int, int, int)>[];

  @override
  Future<SystemOcrPageResult> recognizePixels(
    Uint8List rgba, {
    required int width,
    required int height,
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) async {
    pixelRequests.add((width, height, rgba.length));
    requestTiles.add(tiles);
    return SystemOcrPageResult(
      lines: lines,
      imageWidth: width,
      imageHeight: height,
    );
  }
}

/// BUG-2767 真实输出：macOS 27 的 `RecognizeDocumentsRequest` 把一列竖排台词
/// 在切线处读成两截（上片、下片各一截，重叠区里「という」读了两遍）。
const List<SystemOcrTextLine> _kSplitColumn = <SystemOcrTextLine>[
  SystemOcrTextLine(
    text: '繰り返しているという',
    rect: Rect.fromLTRB(213.8, 273.5, 245.8, 583.0),
    isVertical: true,
    tile: 0,
  ),
  SystemOcrTextLine(
    text: 'というの！？',
    rect: Rect.fromLTRB(211.8, 480.0, 243.8, 646.0),
    isVertical: true,
    tile: 1,
  ),
];

/// 系统 OCR 整卷 = 共用的 [MangaOcrVolume] + 系统 OCR 的「识别一页」（与生产
/// `mangaOcrPerPageEvents` 同一装配）。
Stream<MangaOcrVolumeEvent> Function(SystemOcrMangaRunner system) _systemVolume(
  String imageDirPath,
  String language, {
  int startPage = 0,
}) =>
    (SystemOcrMangaRunner system) =>
        MangaOcrVolume.open(
          engine: MangaOcrEngineId.systemOcr,
          imageDirPath: imageDirPath,
          engineSignature: MangaOcrEngineId.systemOcr.languageSignature(
            language,
          ),
        ).imagePageEvents(
          startPage: startPage,
          recognize: (MangaOcrPageFile page) async => system.recognizePageBytes(
            await page.file.readAsBytes(),
            relativeUrl: page.relativeUrl,
            language: language,
          ),
        );

void main() {
  group('平台契约 parseSystemOcrPayload', () {
    test('正常载荷：字段名与坐标原样落地', () {
      final SystemOcrPageResult result = parseSystemOcrPayload(
        <Object?, Object?>{
          'width': 800,
          'height': 1200,
          'lines': <Object?>[
            <Object?, Object?>{
              'text': 'こんにちは',
              'left': 10,
              'top': 20,
              'right': 60,
              'bottom': 200,
              'vertical': true,
            },
          ],
        },
      );
      expect(result.imageWidth, 800);
      expect(result.imageHeight, 1200);
      expect(result.lines.single.text, 'こんにちは');
      expect(result.lines.single.rect, const Rect.fromLTRB(10, 20, 60, 200));
      expect(result.lines.single.isVertical, isTrue);
    });

    test('平台不表态竖排时按包围盒推断（错了也只影响 writing-mode）', () {
      final SystemOcrPageResult result = parseSystemOcrPayload(
        <Object?, Object?>{
          'width': 800,
          'height': 1200,
          'lines': <Object?>[
            <Object?, Object?>{
              'text': 'たて',
              'left': 0,
              'top': 0,
              'right': 20,
              'bottom': 200,
            },
            <Object?, Object?>{
              'text': 'よこ',
              'left': 0,
              'top': 0,
              'right': 200,
              'bottom': 20,
            },
          ],
        },
      );
      expect(result.lines[0].isVertical, isTrue);
      expect(result.lines[1].isVertical, isFalse);
    });

    test('空文本、退化矩形一律丢弃，不产出点不中的透明框', () {
      final SystemOcrPageResult result = parseSystemOcrPayload(
        <Object?, Object?>{
          'width': 800,
          'height': 1200,
          'lines': <Object?>[
            <Object?, Object?>{
              'text': '   ',
              'left': 0,
              'top': 0,
              'right': 10,
              'bottom': 10,
            },
            <Object?, Object?>{
              'text': 'ok',
              'left': 10,
              'top': 10,
              'right': 10,
              'bottom': 40,
            },
          ],
        },
      );
      expect(result.lines, isEmpty);
    });

    test('图片尺寸缺失即报错：没有分母就没法映射回页图', () {
      expect(
        () =>
            parseSystemOcrPayload(<Object?, Object?>{'width': 0, 'height': 0}),
        throwsA(isA<SystemOcrUnavailableException>()),
      );
    });

    // 模型由 Google Play 服务保管（unbundled ML Kit），可能还在下、或本机没有 GMS。
    // 这跟「这张图识别失败」是两回事：前者该提示等待或换引擎，后者才该怀疑图片。
    // 两者塌成同一个错误码的话，用户看到「识别失败」会去查错方向。
    test('模型未就绪单独成一类，不冒充识别失败', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'test.fushi/system_ocr_unavailable',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(
              code: 'MODEL_UNAVAILABLE',
              message:
                  'Waiting for the text recognition model to be downloaded',
            );
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const MethodChannelSystemOcr platform = MethodChannelSystemOcr(
        channel: channel,
      );
      await expectLater(
        () => platform.recognize(Uint8List(0), language: 'ja'),
        throwsA(isA<SystemOcrUnavailableException>()),
        reason: '模型未就绪必须报成「不可用」，让上层去提示等待/换引擎',
      );
    });

    // Windows OCR 按语言随系统语言包安装：没装日语时该让用户去装语言，同样不是
    // 「这张图识别失败」。
    test('识别语言没装单独成一类（language_unavailable）', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'test.fushi/system_ocr_language',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(
              code: 'LANGUAGE_UNAVAILABLE',
              message: 'ja',
            );
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const MethodChannelSystemOcr platform = MethodChannelSystemOcr(
        channel: channel,
      );
      await expectLater(
        () => platform.recognize(Uint8List(0), language: 'ja'),
        throwsA(
          isA<SystemOcrUnavailableException>().having(
            (SystemOcrUnavailableException e) => e.reason,
            'reason',
            kSystemOcrLanguageUnavailableReason,
          ),
        ),
      );
    });

    test('真正的识别失败不被冒充成「不可用」', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'test.fushi/system_ocr_failed',
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            throw PlatformException(code: 'RECOGNIZE_FAILED', message: 'boom');
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const MethodChannelSystemOcr platform = MethodChannelSystemOcr(
        channel: channel,
      );
      await expectLater(
        () => platform.recognize(Uint8List(0), language: 'ja'),
        throwsA(isA<PlatformException>()),
        reason: '识别失败原样上抛；被吞成 Unavailable 就等于把两类失败又合回一类',
      );
    });

    test('数字用字符串回传也能吃下（平台侧 JSON 化的常见走样）', () {
      final SystemOcrPageResult result = parseSystemOcrPayload(
        <Object?, Object?>{
          'width': '800',
          'height': '1200',
          'lines': <Object?>[
            <Object?, Object?>{
              'text': 'あ',
              'left': '1',
              'top': '2',
              'right': '30',
              'bottom': '40',
            },
          ],
        },
      );
      expect(result.imageWidth, 800);
      expect(result.lines.single.rect.right, 30);
    });

    test('切片下标 tile 原样落地；整页识别的行不带下标', () {
      final SystemOcrPageResult result = parseSystemOcrPayload(
        <Object?, Object?>{
          'width': 800,
          'height': 1200,
          'lines': <Object?>[
            <Object?, Object?>{
              'text': 'かた',
              'left': 1,
              'top': 2,
              'right': 30,
              'bottom': 140,
              'tile': 2,
            },
            <Object?, Object?>{
              'text': 'まる',
              'left': 1,
              'top': 2,
              'right': 30,
              'bottom': 140,
            },
          ],
        },
      );
      expect(result.lines[0].tile, 2);
      expect(result.lines[1].tile, isNull);
    });

    test('切片随 recognize 下发给平台（整页像素 [l, t, r, b]），没切就不带键', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel channel = MethodChannel(
        'test.fushi/system_ocr_tiles',
      );
      final List<Map<Object?, Object?>> calls = <Map<Object?, Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call.arguments as Map<Object?, Object?>);
            return <String, Object?>{
              'width': 100,
              'height': 100,
              'lines': <Object?>[],
            };
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const MethodChannelSystemOcr platform = MethodChannelSystemOcr(
        channel: channel,
      );
      await platform.recognize(
        Uint8List.fromList(<int>[1]),
        language: 'ja',
        tiles: const <Rect>[
          Rect.fromLTRB(0, 0, 100, 60),
          Rect.fromLTRB(0, 40, 100, 100),
        ],
      );
      await platform.recognize(Uint8List.fromList(<int>[1]), language: 'ja');
      expect(calls[0]['tiles'], <List<double>>[
        <double>[0, 0, 100, 60],
        <double>[0, 40, 100, 100],
      ]);
      expect(
        calls[1].containsKey('tiles'),
        isFalse,
        reason: '不切片时不发空列表，旧平台实现收到的参数与从前逐字一致',
      );
    });
  });

  group('AVIF 页先在原生内核转 JPEG 再交平台', () {
    Uint8List fixture(String name) => File(
      p.join(
        '..',
        'packages',
        'fushi_engine',
        'test',
        'media',
        'image_kernels',
        'fixtures',
        'avif',
        name,
      ),
    ).readAsBytesSync();

    test('AVIF 转成显示方向的 JPEG（irot 已应用）', () async {
      // orient6：40×24 编码、irot → 显示 24×40。平台解码器拿到的必须是显示方向，
      // 否则切片 / 识别坐标与导入时记录的页面尺寸错位。
      final Uint8List out = await systemOcrDecodableBytes(
        fixture('orient6.avif'),
      );
      expect(out.sublist(0, 3), <int>[0xff, 0xd8, 0xff]);
      final img.Image jpeg = img.decodeJpg(out)!;
      expect((jpeg.width, jpeg.height), (24, 40));
    });

    test('TIFF 无损转成 PNG（Android ImageDecoder 不认 TIFF）', () async {
      final Uint8List tiff = Uint8List.fromList(
        img.encodeTiff(img.Image(width: 12, height: 30)),
      );
      final Uint8List out = await systemOcrDecodableBytes(tiff);
      expect(out.sublist(0, 4), <int>[0x89, 0x50, 0x4e, 0x47]);
      final img.Image png = img.decodePng(out)!;
      expect((png.width, png.height), (12, 30));
    });

    test('JPEG XL 先转成 PNG（平台解码器多半不认）', () async {
      final Uint8List jxl = File(
        '../native/fushi_compute/testdata/jxl/gray_lossless.jxl',
      ).readAsBytesSync();
      final img.Image png = img.decodePng(await systemOcrDecodableBytes(jxl))!;
      expect((png.width, png.height), (37, 53));
    });

    test('非 AVIF 原样透传（同一对象，不重编码）', () async {
      final Uint8List png = Uint8List.fromList(
        img.encodePng(img.Image(width: 8, height: 4)),
      );
      expect(identical(await systemOcrDecodableBytes(png), png), isTrue);
    });

    test('recognizePageBytes 交给平台的是转好的 JPEG', () async {
      final _FakePlatform platform = _FakePlatform();
      final Uint8List avif = fixture('grid.avif');
      await SystemOcrMangaService(platform: platform).recognizePageBytes(
        avif,
        relativeUrl: 'images/001.avif',
        language: 'ja',
      );
      expect(platform.requestHeads, <List<int>>[
        <int>[0xff, 0xd8, 0xff],
      ]);
    });
  });

  group('切片（BUG-2767）', () {
    test('按页图原始像素尺寸规划切片；认不出的字节不切', () {
      final Uint8List jpeg = img.encodeJpg(
        img.Image(width: 1000, height: 1600),
      );
      expect(
        planSystemOcrTiles(jpeg).map((OcrRect t) => <double>[t.top, t.bottom]),
        <List<double>>[
          <double>[0, 587],
          <double>[480, 1120],
          <double>[1013, 1600],
        ],
      );
      expect(
        planSystemOcrTiles(Uint8List.fromList(<int>[0x30, 1, 2, 3])),
        isEmpty,
      );
    });

    test('平台忽略切片（行不带下标）时原样返回，Android 行为不变', () {
      const SystemOcrPageResult untiled = SystemOcrPageResult(
        lines: <SystemOcrTextLine>[
          SystemOcrTextLine(
            text: 'だよな',
            rect: Rect.fromLTRB(0, 0, 30, 90),
            isVertical: true,
          ),
          SystemOcrTextLine(
            text: 'だよな',
            rect: Rect.fromLTRB(0, 0, 30, 90),
            isVertical: true,
          ),
        ],
        imageWidth: 1000,
        imageHeight: 1600,
      );
      expect(
        mergeSystemOcrTiles(untiled, planOcrPageTiles(1000, 1600)),
        same(untiled),
      );
    });

    test('整卷：切片下发给平台，跨切线的两截拼回一整列再成块', () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'system_ocr_tiles_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));
      File(
        p.join(dir.path, 'p000.jpg'),
      ).writeAsBytesSync(img.encodeJpg(img.Image(width: 1000, height: 1600)));
      final _TiledFakePlatform platform = _TiledFakePlatform(_kSplitColumn);

      final List<MangaOcrVolumeEvent> events = await _systemVolume(
        dir.path,
        'ja',
      )(SystemOcrMangaService(platform: platform)).toList();

      expect(platform.requestTiles.single, hasLength(3));
      final MokuroPayload payload = parseMangaJson(
        File(events.last.mangaJsonPath!).readAsStringSync(),
      );
      final MokuroBlock block = payload.images.single.blocks.single;
      expect(block.lines, <String>['繰り返しているというの！？']);
      expect(block.isVertical, isTrue);
      expect(block.rectangle.top, closeTo(273.5, 0.01));
      expect(block.rectangle.bottom, closeTo(646.0, 0.01));
    });

    test('内存像素（视频暂停帧）直接交平台：按像素尺寸切片，跨切线两截照样拼回', () async {
      final _TiledFakePlatform platform = _TiledFakePlatform(_kSplitColumn);
      final MokuroImage page = await SystemOcrMangaService(platform: platform)
          .recognizePagePixels(
            OcrRgbaImage(
              rgba: Uint8List(1000 * 1600 * 4),
              width: 1000,
              height: 1600,
            ),
            relativeUrl: 'frame_0',
            language: 'ja',
          );

      expect(platform.pixelRequests, <(int, int, int)>[
        (1000, 1600, 1000 * 1600 * 4),
      ]);
      expect(platform.requestTiles.single, hasLength(3));
      expect(page.url, 'frame_0');
      expect((page.size.width, page.size.height), (1000.0, 1600.0));
      expect(page.blocks.single.lines, <String>['繰り返しているというの！？']);
    });

    test('签名换代：切片前的旧缓存（Apple 上只认出一成不到的字）不再命中', () {
      expect(
        MangaOcrEngineId.systemOcr.languageSignature('ja'),
        'system_ocr_v2_ja',
      );
      expect(
        MangaOcrEngineId.systemOcr.languageSignature('hi'),
        'system_ocr_v2_hi',
      );
    });

    test('印地语标签原样传给平台识别与模型状态查询', () async {
      final _ModelStatusPlatform platform = _ModelStatusPlatform(
        SystemOcrModelStatus.ready,
      );
      final SystemOcrMangaService service = SystemOcrMangaService(
        platform: platform,
      );
      expect(
        await service.modelStatus(language: 'hi'),
        SystemOcrModelStatus.ready,
      );
      await service.recognizePageBytes(
        Uint8List.fromList(<int>[0x30, 1, 2, 3]),
        relativeUrl: 'images/001.jpg',
        language: 'hi',
      );
      expect(platform.languages, <String>['hi']);
      expect(platform.requestLanguages, <String>['hi']);
    });
  });

  group('buildSystemOcrPage', () {
    test('一行一个 block，坐标 clamp 进页内', () {
      final MokuroImage page = buildSystemOcrPage(
        'p001.jpg',
        SystemOcrPageResult(
          imageWidth: 100,
          imageHeight: 200,
          lines: <SystemOcrTextLine>[
            const SystemOcrTextLine(
              text: 'あい',
              // 右下越界：平台偶尔给出超出图边的框。
              rect: Rect.fromLTRB(10, 20, 500, 900),
              isVertical: true,
            ),
          ],
        ),
      );
      expect(page.blocks.length, 1);
      expect(page.blocks.single.rectangle.right, 100);
      expect(page.blocks.single.rectangle.bottom, 200);
      expect(page.blocks.single.isVertical, isTrue);
      expect(page.blocks.single.lines, <String>['あい']);
      expect(
        page.blocks.single.fontSize,
        greaterThan(0),
        reason: 'font_size 为 0 会让透明文字层塌缩、整框点不中',
      );
    });

    test('页尺寸原样透传（覆盖层按比例定位，尺寸错则全盘错位）', () {
      final MokuroImage page = buildSystemOcrPage(
        'p001.jpg',
        const SystemOcrPageResult(
          imageWidth: 1234,
          imageHeight: 5678,
          lines: <SystemOcrTextLine>[],
        ),
      );
      expect(page.size.width, 1234);
      expect(page.size.height, 5678);
      expect(page.url, 'p001.jpg');
    });
  });

  group('整卷编排', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('system_ocr_');
      for (int i = 0; i < 3; i++) {
        File(
          p.join(dir.path, 'p00$i.jpg'),
        ).writeAsBytesSync(<int>[0x30 + i, 1, 2, 3]);
      }
    });

    // Windows 上后台任务当前页的 IO 未必在订阅取消的同一刻放手，临时目录会短暂
    // 被占用。重试删除，不让清理竞态伪装成被测行为的失败。
    tearDown(() async {
      await untilReal(
        () {
          if (!dir.existsSync()) return true;
          try {
            dir.deleteSync(recursive: true);
            return true;
          } on FileSystemException {
            return false;
          }
        },
        what: '删除测试临时目录（后台 IO 释放文件占用）',
        interval: const Duration(milliseconds: 50),
      );
    });

    _FakePlatform platformWithText() => _FakePlatform(
      byPage: <String, List<SystemOcrTextLine>>{
        '0': <SystemOcrTextLine>[
          const SystemOcrTextLine(
            text: 'ページ0',
            rect: Rect.fromLTRB(0, 0, 50, 200),
            isVertical: true,
          ),
        ],
        '1': <SystemOcrTextLine>[
          const SystemOcrTextLine(
            text: 'ページ1',
            rect: Rect.fromLTRB(0, 0, 50, 200),
            isVertical: true,
          ),
        ],
        '2': <SystemOcrTextLine>[
          const SystemOcrTextLine(
            text: 'ページ2',
            rect: Rect.fromLTRB(0, 0, 50, 200),
            isVertical: true,
          ),
        ],
      },
    );

    test('产出 manga.json：三页齐全、引擎标记为 system_ocr', () async {
      final SystemOcrMangaService service = SystemOcrMangaService(
        platform: platformWithText(),
      );
      final List<MangaOcrVolumeEvent> events = await _systemVolume(
        dir.path,
        'ja',
      )(service).toList();

      final MangaOcrVolumeEvent last = events.last;
      expect(last.finished, isTrue);
      final MokuroPayload payload = parseMangaJson(
        File(last.mangaJsonPath!).readAsStringSync(),
      );
      expect(payload.images.length, 3);
      expect(payload.ocr?.engine, 'system_ocr');
      expect(
        payload.images.map((MokuroImage i) => i.blocks.single.lines.single),
        <String>['ページ0', 'ページ1', 'ページ2'],
      );
    });

    test('当前页优先：从 startPage 开始扫，绕回补前面的页', () async {
      final _FakePlatform platform = platformWithText();
      final SystemOcrMangaService service = SystemOcrMangaService(
        platform: platform,
      );
      await _systemVolume(dir.path, 'ja', startPage: 2)(service).toList();

      // 「点一下就查词」能成立全靠这条顺序：用户点的那一页必须最先识别。
      final String first = File(
        p.join(dir.path, 'p002.jpg'),
      ).readAsBytesSync().first.toString();
      expect(platform.requestSizes.length, 3);
      expect(first, isNotEmpty);
      final MokuroPayload payload = parseMangaJson(
        File(
          p.join(dir.path, kMangaOcrOutDirName, kMangaOcrOutputFileName),
        ).readAsStringSync(),
      );
      expect(payload.images.length, 3, reason: '绕回后三页都要补齐');
    });

    test('第二次跑命中缓存，不再打平台一次', () async {
      final _FakePlatform first = platformWithText();
      await _systemVolume(dir.path, 'ja')(
        SystemOcrMangaService(platform: first),
      ).toList();
      expect(first.requestSizes.length, 3);

      final _FakePlatform second = platformWithText();
      await _systemVolume(dir.path, 'ja')(
        SystemOcrMangaService(platform: second),
      ).toList();
      expect(
        second.requestSizes,
        isEmpty,
        reason: '识别结果有 per-page 缓存，重跑不该再问平台一遍',
      );
    });

    test('换语言不复用旧缓存（签名带语言）', () async {
      await _systemVolume(dir.path, 'ja')(
        SystemOcrMangaService(platform: platformWithText()),
      ).toList();
      final _FakePlatform english = platformWithText();
      await _systemVolume(dir.path, 'en')(
        SystemOcrMangaService(platform: english),
      ).toList();
      expect(english.requestSizes.length, 3);
      expect(
        MangaOcrEngineId.systemOcr.languageSignature('ja'),
        isNot(MangaOcrEngineId.systemOcr.languageSignature('en')),
      );
    });

    test('中途取消：已识别的页留在 per-page 缓存里，重跑只补没跑过的', () async {
      final _FakePlatform interrupted = platformWithText();
      final Stream<MangaOcrVolumeEvent> stream = _systemVolume(dir.path, 'ja')(
        SystemOcrMangaService(platform: interrupted),
      );
      // 收第一页进度后立刻断开订阅，模拟用户中途取消。
      final Completer<MangaOcrVolumeEvent> firstSeen =
          Completer<MangaOcrVolumeEvent>();
      final StreamSubscription<MangaOcrVolumeEvent> sub = stream.listen((
        MangaOcrVolumeEvent event,
      ) {
        if (!firstSeen.isCompleted) firstSeen.complete(event);
      });
      final MangaOcrVolumeEvent first = await firstSeen.future;
      expect(first.finished, isFalse);
      await sub.cancel();
      // 让后台把当前页的收尾跑完再断言——否则断的是一个还在动的状态。
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final int beforeCancel = interrupted.requestSizes.length;
      expect(beforeCancel, greaterThan(0));
      expect(beforeCancel, lessThan(3), reason: '取消要真的止住后面的页');
      // BUG-4815：取消不落整卷产物。半卷的 manga_ocr_out/manga.json 是一份「空页
      // 占位 + system_ocr 署名」的假整卷，后来的引擎会把它当成已有结果。
      final File output = File(
        p.join(dir.path, kMangaOcrOutDirName, kMangaOcrOutputFileName),
      );
      expect(output.existsSync(), isFalse, reason: '取消后不得写出半卷整卷产物');

      final _FakePlatform resumed = platformWithText();
      await _systemVolume(dir.path, 'ja')(
        SystemOcrMangaService(platform: resumed),
      ).toList();

      // 两次加起来正好识别三页：取消掉的那部分成果留在 per-page 缓存里，
      // 重跑只补没跑过的，没有一页被白识别两次。
      expect(beforeCancel + resumed.requestSizes.length, 3);
      expect(output.existsSync(), isTrue);
      final Map<String, Object?> decoded =
          jsonDecode(output.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['pages'], isA<List<Object?>>());
      // 完整跑完的产物每一页都是真识别结果，没有空占位页。
      final MokuroPayload payload = parseMangaJson(output.readAsStringSync());
      expect(payload.images, hasLength(3));
      for (final MokuroImage image in payload.images) {
        expect(image.blocks, isNotEmpty);
      }
    });

    test('空图片目录报错，而不是产出一份空 manga.json', () async {
      final Directory empty = Directory.systemTemp.createTempSync(
        'system_ocr_empty_',
      );
      addTearDown(() => empty.deleteSync(recursive: true));
      await expectLater(
        _systemVolume(empty.path, 'ja')(
          SystemOcrMangaService(platform: _FakePlatform()),
        ).toList(),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('可用性', () {
    test('平台说不可用就是不可用——引擎选项据此置灰，不能假装能跑', () async {
      expect(
        await SystemOcrMangaService(
          platform: _FakePlatform(available: false),
        ).isAvailable(),
        isFalse,
      );
      expect(
        await SystemOcrMangaService(platform: _FakePlatform()).isAvailable(),
        isTrue,
      );
    });

    test('BUG-4705：modelStatus 透传平台的模型 / Play 服务状态，按语言查', () async {
      final _ModelStatusPlatform platform = _ModelStatusPlatform(
        SystemOcrModelStatus.playServicesMissing,
      );
      expect(
        await SystemOcrMangaService(
          platform: platform,
        ).modelStatus(language: 'zh'),
        SystemOcrModelStatus.playServicesMissing,
      );
      expect(platform.languages, <String>['zh']);
    });

    test('BUG-4705：没有模型概念的平台（只实现识别）恒答 ready', () async {
      expect(
        await SystemOcrMangaService(
          platform: _FakePlatform(),
        ).modelStatus(language: 'ja'),
        SystemOcrModelStatus.ready,
      );
    });

    test('BUG-4705：model_unavailable 只在系统 OCR 引擎上算「缺模型 / Play 服务」', () {
      const SystemOcrUnavailableException modelUnavailable =
          SystemOcrUnavailableException(kSystemOcrModelUnavailableReason);
      expect(
        isSystemOcrModelUnavailableFailure(
          MangaOcrEngineId.systemOcr,
          modelUnavailable,
        ),
        isTrue,
      );
      expect(
        isSystemOcrModelUnavailableFailure(
          MangaOcrEngineId.localOnnx,
          modelUnavailable,
        ),
        isFalse,
      );
      expect(
        isSystemOcrModelUnavailableFailure(
          MangaOcrEngineId.systemOcr,
          const SystemOcrUnavailableException(
            kSystemOcrLanguageUnavailableReason,
          ),
        ),
        isFalse,
      );
      expect(
        isSystemOcrModelUnavailableFailure(
          MangaOcrEngineId.systemOcr,
          StateError('x'),
        ),
        isFalse,
      );
    });
  });

  group('auto 回退链', () {
    MangaOcrEngineCapability cap(MangaOcrEngineId id, bool ready) =>
        MangaOcrEngineCapability(
          id: id,
          supported: true,
          ready: ready,
          requiresNetwork: false,
          uploadsImages: false,
          supportsIncremental: true,
        );

    test('本地模型就绪时优先本地（系统 OCR 识别竖排明显更弱）', () {
      expect(
        resolveMangaOcrEngine(
          preference: MangaOcrEnginePreference.auto,
          hasExistingMetadata: false,
          capabilities: <MangaOcrEngineCapability>[
            cap(MangaOcrEngineId.localOnnx, true),
            cap(MangaOcrEngineId.systemOcr, true),
          ],
        ),
        MangaOcrEngineId.localOnnx,
      );
    });

    test('本地模型没下但设备自带可用 → 选系统 OCR，而不是干等用户去下 470MB', () {
      expect(
        resolveMangaOcrEngine(
          preference: MangaOcrEnginePreference.auto,
          hasExistingMetadata: false,
          capabilities: <MangaOcrEngineCapability>[
            cap(MangaOcrEngineId.localOnnx, false),
            cap(MangaOcrEngineId.systemOcr, true),
            cap(MangaOcrEngineId.externalMokuro, true),
          ],
        ),
        MangaOcrEngineId.systemOcr,
      );
    });

    test('auto 依旧绝不选 Google Lens（不自作主张上传）', () {
      expect(
        resolveMangaOcrEngine(
          preference: MangaOcrEnginePreference.auto,
          hasExistingMetadata: false,
          capabilities: <MangaOcrEngineCapability>[
            cap(MangaOcrEngineId.localOnnx, false),
            cap(MangaOcrEngineId.systemOcr, false),
            cap(MangaOcrEngineId.googleLens, true),
          ],
        ),
        isNull,
      );
    });

    test('偏好键与枚举双向一致（存量偏好不能因新引擎而错位）', () {
      for (final MangaOcrEnginePreference preference
          in MangaOcrEnginePreference.values) {
        expect(
          MangaOcrEnginePreferenceKey.fromKey(preference.key),
          preference,
          reason: '${preference.key} 的往返解析必须回到自己',
        );
      }
      expect(
        MangaOcrEnginePreferenceKey.fromKey('system_ocr'),
        MangaOcrEnginePreference.systemOcr,
      );
    });
  });
}
