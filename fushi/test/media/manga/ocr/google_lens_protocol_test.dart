import 'dart:convert' show utf8;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_protocol.dart';
import 'package:fushi_engine/ocr/manga_ocr_engine_id.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:image/image.dart' as img;

import 'google_lens_fixture.dart';

void main() {
  test('prepares JPEG at quality path and caps longest edge to 1500', () {
    final img.Image source = img.Image(width: 2000, height: 1000);
    final GoogleLensPreparedImage prepared = GoogleLensProtocol.prepareImage(
      Uint8List.fromList(img.encodePng(source)),
    );
    expect(prepared.originalWidth, 2000);
    expect(prepared.originalHeight, 1000);
    expect(prepared.width, 1500);
    expect(prepared.height, 750);
    expect(prepared.data.take(2), <int>[0xff, 0xd8]);
  });

  test('内存像素（视频暂停帧）不解码：原生缩到长边 1500 编 JPEG，尺寸口径同 prepareImage', () {
    final img.Image source = img.Image(width: 2000, height: 1000);
    for (final img.Pixel px in source) {
      px
        ..r = px.x % 256
        ..g = px.y % 256
        ..b = 90;
    }
    final img.Image rgba = source.convert(numChannels: 4, alpha: 255);
    final GoogleLensPreparedImage prepared = GoogleLensProtocol.prepareRgba(
      OcrRgbaImage(
        rgba: rgba.getBytes(order: img.ChannelOrder.rgba),
        width: 2000,
        height: 1000,
      ),
    );
    expect((prepared.originalWidth, prepared.originalHeight), (2000, 1000));
    expect((prepared.width, prepared.height), (1500, 750));
    expect(prepared.data.take(2), <int>[0xff, 0xd8]);
    final img.Image jpeg = img.decodeJpg(prepared.data)!;
    expect((jpeg.width, jpeg.height), (1500, 750));
    // 面积平均缩小：中间一点的颜色仍接近源图对应位置。
    final img.Pixel mid = jpeg.getPixel(750, 375);
    expect(mid.b.toInt(), closeTo(90, 6));
    expect(mid.g.toInt(), closeTo(500 % 256, 8));
  });

  final img.Image rgbaPage = img.Image(
    width: 1000,
    height: 2000,
    numChannels: 4,
  );
  img.fill(rgbaPage, color: img.ColorRgba8(120, 60, 200, 128));
  for (final MapEntry<String, Uint8List> e in <String, Uint8List>{
    'RGBA PNG': img.encodePng(rgbaPage),
    'GIF': img.encodeGif(img.Image(width: 1000, height: 2000)),
  }.entries) {
    test('${e.key} 整页照样转成 JPEG 送检', () {
      final GoogleLensPreparedImage prepared = GoogleLensProtocol.prepareImage(
        e.value,
      );
      expect((prepared.width, prepared.height), (750, 1500));
      expect((prepared.originalWidth, prepared.originalHeight), (1000, 2000));
      final img.Image decoded = img.decodeJpg(prepared.data)!;
      expect((decoded.width, decoded.height), (750, 1500));
    });
  }

  test('内存像素不超限时不缩放', () {
    final GoogleLensPreparedImage prepared = GoogleLensProtocol.prepareRgba(
      OcrRgbaImage(rgba: Uint8List(64 * 36 * 4), width: 64, height: 36),
    );
    expect((prepared.width, prepared.height), (64, 36));
  });

  test('request contains image payload and Japanese locale', () {
    final Uint8List request = GoogleLensProtocol.makeRequest(
      imageData: Uint8List.fromList(<int>[9, 8, 7, 6]),
      width: 320,
      height: 240,
      language: 'ja',
      requestId: 42,
    );
    expect(_containsBytes(request, <int>[9, 8, 7, 6]), isTrue);
    expect(_containsBytes(request, <int>[0x6a, 0x61]), isTrue);
  });

  test('decodes line text, removes CJK spaces and records UTF-16 regions', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(),
      language: 'ja',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(result, hasLength(1));
    expect(result.single.sentence, '日本');
    expect(result.single.isVertical, isFalse);
    expect(result.single.regions, hasLength(2));
    expect(result.single.regions.first.utf16Start, 0);
    expect(result.single.regions.first.utf16End, 1);
    expect(result.single.regions.last.utf16Start, 1);
    expect(result.single.regions.last.utf16End, 2);
    expect(
      result.single.regions.first.normalizedBounds.left,
      closeTo(0.3, 1e-5),
    );
  });

  test('rotation produces vertical regions', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: '縦',
        secondWord: '書',
        width: 0.1,
        height: 0.4,
        rotation: 1.57079632679,
      ),
      language: 'ja',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(result.single.isVertical, isTrue);
    expect(
      result.single.regions.first.normalizedBounds.top,
      lessThan(result.single.regions.last.normalizedBounds.top),
    );
    expect(
      result.single.regions.first.normalizedBounds.height,
      lessThan(result.single.normalizedBounds.height * 0.75),
      reason: '旋转行应先沿基线拆字符，不能让每个字符占满整行 AABB',
    );
  });

  group('BUG-2878 逐字区按 Word 几何切分', () {
    // 照真实 Lens 响应（《君が一等星に光るまで》第 20 页「アトリは･･･」）建模：
    // 行框带尾部留白，省略号三个点挤在一个短 Word 里。整行均分时「は」的格子
    // 被切开、三个点各占一个大格，高亮压到前一个字。
    const Rect line = Rect.fromLTRB(0.48, 0.10, 0.52, 0.90);
    List<GoogleLensParagraph> decode(List<({String text, Rect? box})> words) =>
        GoogleLensProtocol.decodeResponse(
          makeGoogleLensFixture(
            centerX: line.center.dx,
            centerY: line.center.dy,
            width: line.width,
            height: line.height,
            words: words,
          ),
          language: 'ja',
          imageWidth: 1000,
          imageHeight: 1000,
        );

    test('竖排字格落在各自 Word 框内，不按整行均分', () {
      final GoogleLensParagraph paragraph =
          decode(const <({String text, Rect? box})>[
            (text: 'アトリは', box: Rect.fromLTRB(0.48, 0.12, 0.52, 0.56)),
            (text: '･･･', box: Rect.fromLTRB(0.48, 0.60, 0.52, 0.78)),
          ]).single;
      expect(paragraph.isVertical, isTrue);
      final List<Rect> cells = paragraph.regions
          .map((GoogleLensTextRegion region) => region.normalizedBounds)
          .toList();
      expect(cells, hasLength(7));
      expect(cells.first.top, closeTo(0.12, 1e-6));
      expect(cells[3].bottom, closeTo(0.56, 1e-6), reason: '「は」止于 Word 底边');
      expect(cells[4].top, closeTo(0.60, 1e-6));
      expect(cells.last.bottom, closeTo(0.78, 1e-6), reason: '行尾留白不分给字');
      expect(cells[0].height, closeTo(0.11, 1e-6));
      expect(cells[4].height, closeTo(0.06, 1e-6));
      expect(
        paragraph.regions.map((GoogleLensTextRegion r) => r.utf16Start),
        <int>[0, 1, 2, 3, 4, 5, 6],
      );
    });

    test('任一 Word 缺几何时整行退回均分', () {
      final GoogleLensParagraph paragraph = decode(
        const <({String text, Rect? box})>[
          (text: 'アトリは', box: Rect.fromLTRB(0.48, 0.12, 0.52, 0.56)),
          (text: '･･･', box: null),
        ],
      ).single;
      final List<Rect> cells = paragraph.regions
          .map((GoogleLensTextRegion region) => region.normalizedBounds)
          .toList();
      expect(cells, hasLength(7));
      for (final Rect cell in cells) {
        expect(cell.height, closeTo(0.8 / 7, 1e-6));
      }
      expect(cells.first.top, closeTo(0.10, 1e-6));
    });
  });

  test('horizontal lines are ordered from visual top to bottom', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: '上',
        secondWord: '',
        centerY: 0.3,
        secondLineText: '下',
        secondLineCenterY: 0.7,
      ),
      language: 'ja',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(result.single.sentence, '上下');
    expect(
      result.single.regions.first.normalizedBounds.top,
      lessThan(result.single.regions.last.normalizedBounds.top),
    );
  });

  test('malformed protobuf is rejected', () {
    expect(
      () => GoogleLensProtocol.decodeResponse(
        Uint8List.fromList(<int>[0x12, 0xff, 0xff]),
        language: 'ja',
        imageWidth: 1000,
        imageHeight: 1000,
      ),
      throwsA(isA<GoogleLensProtocolException>()),
    );
  });

  // BUG-1172：旋转必须按送检图的宽高比还原。Lens 的 width 按图宽归一、height 按
  // 图高归一，直接把两者混进同一组 sin/cos 只在正方形页成立；漫画页恒是竖长图。
  // 判据一律放在**像素空间**——旋转矩形的像素 AABB 与归一化口径无关。
  test('45 度斜行保留非方形页 AABB 并按 Niratan 横排方向切分', () {
    const int pageWidth = 1200;
    const int pageHeight = 1700;
    const double rotation = math.pi / 4;
    const double lineWidth = 0.4;
    const double lineHeight = 0.1;
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: '斜',
        secondWord: '体',
        width: lineWidth,
        height: lineHeight,
        rotation: rotation,
      ),
      language: 'ja',
      imageWidth: pageWidth,
      imageHeight: pageHeight,
    );
    expect(result.single.sentence, '斜体');
    expect(result.single.regions, hasLength(2));

    final double expectedLinePixelWidth =
        lineWidth * pageWidth * math.cos(rotation).abs() +
        lineHeight * pageHeight * math.sin(rotation).abs();
    final double expectedLinePixelHeight =
        lineWidth * pageWidth * math.sin(rotation).abs() +
        lineHeight * pageHeight * math.cos(rotation).abs();
    final Rect line = result.single.normalizedBounds;
    expect(line.width * pageWidth, closeTo(expectedLinePixelWidth, 0.5));
    expect(line.height * pageHeight, closeTo(expectedLinePixelHeight, 0.5));

    final Rect first = result.single.regions.first.normalizedBounds;
    expect(first.width * pageWidth, closeTo(expectedLinePixelWidth / 2, 0.5));
    expect(first.height * pageHeight, closeTo(expectedLinePixelHeight, 0.5));

    // Niratan 的最终命中语义按段落方向切 AABB：横排固定左到右，不再受
    // rotation 正负号影响而把字符命中顺序翻转。
    final Rect second = result.single.regions.last.normalizedBounds;
    expect(first.center.dx, lessThan(second.center.dx));
    expect(first.center.dy, closeTo(second.center.dy, 1e-5));
  });

  test('负 90 度竖排仍按视觉上到下切分', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: '上',
        secondWord: '下',
        width: 0.4,
        height: 0.08,
        rotation: -math.pi / 2,
      ),
      language: 'ja',
      imageWidth: 1200,
      imageHeight: 1700,
    );
    expect(result.single.isVertical, isTrue);
    expect(
      result.single.regions.first.normalizedBounds.top,
      lessThan(result.single.regions.last.normalizedBounds.top),
    );
  });

  test('90 度竖行在非方形页上的 X 半宽按页宽高比还原', () {
    const int pageWidth = 1200;
    const int pageHeight = 1700;
    const double lineWidth = 0.4;
    const double lineHeight = 0.06;
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: '縦',
        secondWord: '書',
        width: lineWidth,
        height: lineHeight,
        rotation: math.pi / 2,
      ),
      language: 'ja',
      imageWidth: pageWidth,
      imageHeight: pageHeight,
    );
    final Rect bounds = result.single.normalizedBounds;
    // 90° 时行的像素宽 = 未旋转时的像素高（lineHeight * 页高），与页宽无关。
    expect(bounds.width * pageWidth, closeTo(lineHeight * pageHeight, 0.5));
    // 行的像素高 = 未旋转时的像素宽（lineWidth * 页宽）。
    expect(bounds.height * pageHeight, closeTo(lineWidth * pageWidth, 0.5));
  });

  test('English decode keeps word spaces instead of CJK stripping', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(firstWord: 'Hello ', secondWord: 'world'),
      language: 'en',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(result.single.sentence, 'Hello world');
  });

  // 反馈 q1aeUzHshm：识别语言是日语（默认）时，画面里的英文也要留词间空格；日文行里
  // 识别器切词留下的空格照旧去掉。
  test('Japanese decode keeps spaces between Latin words only', () {
    String decode(String text, {String language = 'ja'}) =>
        GoogleLensProtocol.decodeResponse(
          makeGoogleLensFixture(firstWord: text, secondWord: ''),
          language: language,
          imageWidth: 1000,
          imageHeight: 1000,
        ).single.sentence;
    for (final String language in <String>['ja', 'zh']) {
      expect(
        decode('Did  you say "Hello, world" - or not?', language: language),
        'Did you say "Hello, world" - or not?',
      );
      expect(
        decode('Chapter 3 begins', language: language),
        'Chapter 3 begins',
      );
      expect(decode('日 本 語 を 話 す', language: language), '日本語を話す');
      expect(
        decode('彼 は Good morning と 言 っ た 。', language: language),
        '彼はGood morningと言った。',
      );
      expect(decode('すごい ! OK だ', language: language), 'すごい!OKだ');
      expect(decode('1 0 月 3 日', language: language), '10月3日');
    }
  });

  test('kept Latin spaces do not shift the per-character regions', () {
    final GoogleLensParagraph paragraph = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        words: <({String text, Rect? box})>[
          (text: '彼 ', box: const Rect.fromLTRB(0.1, 0.4, 0.2, 0.5)),
          (text: 'So ', box: const Rect.fromLTRB(0.2, 0.4, 0.4, 0.5)),
          (text: 'long', box: const Rect.fromLTRB(0.5, 0.4, 0.9, 0.5)),
        ],
      ),
      language: 'ja',
      imageWidth: 1000,
      imageHeight: 1000,
    ).single;
    expect(paragraph.sentence, '彼So long');
    expect(
      <String>[
        for (final GoogleLensTextRegion r in paragraph.regions)
          paragraph.sentence.substring(r.utf16Start, r.utf16End),
      ],
      <String>['彼', 'S', 'o', 'l', 'o', 'n', 'g'],
    );
    expect(paragraph.regions[3].normalizedBounds.left, closeTo(0.5, 1e-4));
  });

  // BUG-4179（反馈 vXYKPudf7U）：段落只有一行 sentence，拉丁文行界必须补空格，
  // 否则「SO / LONG」粘成 SOLONG，下游取词与查词都认不出词界。
  test('English multi-line paragraph joins lines with a word space', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: 'BEEN ',
        secondWord: 'SO',
        centerY: 0.3,
        secondLineText: 'LONG',
        secondLineCenterY: 0.7,
      ),
      language: 'en',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    final GoogleLensParagraph paragraph = result.single;
    expect(paragraph.sentence, 'BEEN SO LONG');
    expect(
      <String>[
        for (final GoogleLensTextRegion r in paragraph.regions)
          paragraph.sentence.substring(r.utf16Start, r.utf16End),
      ],
      <String>['B', 'E', 'E', 'N', 'S', 'O', 'L', 'O', 'N', 'G'],
    );
  });

  test('request carries the requested locale language on the wire', () {
    final Uint8List request = GoogleLensProtocol.makeRequest(
      imageData: Uint8List.fromList(<int>[9, 8, 7, 6]),
      width: 320,
      height: 240,
      language: 'en',
      requestId: 42,
    );
    expect(_containsBytes(request, <int>[0x65, 0x6e]), isTrue);
  });

  test('engine signature appends the language to the shared prefix', () {
    // 冻结的缓存目录名：`ja` 与历史常量逐字节相同，旧缓存无需迁移。
    expect(
      MangaOcrEngineId.googleLens.languageSignature('ja'),
      'google-lens-v2-niratan-ja',
    );
    expect(
      MangaOcrEngineId.googleLens.languageSignature('en'),
      'google-lens-v2-niratan-en',
    );
  });

  test(
    'normalizeLensLanguage keeps primary subtags and falls back otherwise',
    () {
      expect(normalizeLensLanguage('en'), 'en');
      expect(normalizeLensLanguage('hi'), 'hi');
      expect(normalizeLensLanguage('hi-IN'), 'hi');
      expect(normalizeLensLanguage('HI_Deva'), 'hi');
      expect(normalizeLensLanguage('pt-BR'), 'pt');
      expect(normalizeLensLanguage('zh_Hans'), 'zh');
      expect(normalizeLensLanguage('EN'), 'en');
      expect(normalizeLensLanguage(''), 'ja');
      expect(normalizeLensLanguage(null), 'ja');
      expect(normalizeLensLanguage('all'), 'ja');
      expect(normalizeLensLanguage('multi'), 'ja');
      expect(normalizeLensLanguage('42'), 'ja');
      expect(normalizeLensLanguage(null, fallback: 'en'), 'en');
    },
  );

  test('Hindi is selectable in OCR recognition language options', () {
    expect(kGoogleLensLanguageOptions, contains(('hi', 'हिन्दी')));
  });

  test('Hindi multi-line paragraph joins lines with a word space', () {
    final List<GoogleLensParagraph> result = GoogleLensProtocol.decodeResponse(
      makeGoogleLensFixture(
        firstWord: 'मैं ',
        secondWord: 'कल',
        centerY: 0.3,
        secondLineText: 'बाज़ार गया।',
        secondLineCenterY: 0.7,
      ),
      language: 'hi',
      imageWidth: 1000,
      imageHeight: 1000,
    );
    expect(result.single.sentence, 'मैं कल बाज़ार गया।');
  });

  test(
    'full BCP-47 tags normalize for CJK space stripping and wire LocaleContext',
    () {
      // zh-Hans, zh-Hant, ja-JP must strip bogus Lens inter-word spaces just like zh/ja.
      for (final String tag in const <String>['zh-Hans', 'zh-Hant', 'zh_TW']) {
        final List<GoogleLensParagraph> zh = GoogleLensProtocol.decodeResponse(
          makeGoogleLensFixture(firstWord: '你好 ', secondWord: '世界'),
          language: tag,
          imageWidth: 1000,
          imageHeight: 1000,
        );
        expect(zh.single.sentence, '你好世界', reason: 'tag=$tag');
      }
      final List<GoogleLensParagraph> ja = GoogleLensProtocol.decodeResponse(
        makeGoogleLensFixture(firstWord: '今日 ', secondWord: 'は'),
        language: 'ja-JP',
        imageWidth: 1000,
        imageHeight: 1000,
      );
      expect(ja.single.sentence, '今日は');

      // hi-IN preserves inter-word spaces.
      final List<GoogleLensParagraph> hi = GoogleLensProtocol.decodeResponse(
        makeGoogleLensFixture(firstWord: 'मैं ', secondWord: 'कल'),
        language: 'hi-IN',
        imageWidth: 1000,
        imageHeight: 1000,
      );
      expect(hi.single.sentence, 'मैं कल');

      // makeRequest writes the primary subtag (not raw 'zh-Hans'/'hi-IN') to LocaleContext.
      final Uint8List zhReq = GoogleLensProtocol.makeRequest(
        imageData: Uint8List.fromList(<int>[1, 2, 3]),
        width: 100,
        height: 100,
        language: 'zh-Hans',
        requestId: 7,
      );
      expect(_containsBytes(zhReq, utf8.encode('zh-Hans')), isFalse);
      expect(
        _containsBytes(zhReq, <int>[0x0a, 0x02, ...utf8.encode('zh')]),
        isTrue,
      );

      final Uint8List hiReq = GoogleLensProtocol.makeRequest(
        imageData: Uint8List.fromList(<int>[1, 2, 3]),
        width: 100,
        height: 100,
        language: 'hi-IN',
        requestId: 8,
      );
      expect(_containsBytes(hiReq, utf8.encode('hi-IN')), isFalse);
      expect(
        _containsBytes(hiReq, <int>[0x0a, 0x02, ...utf8.encode('hi')]),
        isTrue,
      );
    },
  );

  test(
    'cache signatures stay identical across wizard, reader, library, and job stream',
    () {
      for (final MangaOcrEngineId engine in const <MangaOcrEngineId>[
        MangaOcrEngineId.systemOcr,
        MangaOcrEngineId.googleLens,
      ]) {
        final String hiBase = engine.languageSignature('hi');
        for (final String variant in const <String>[
          'hi-IN',
          'hi-in',
          'HI_Deva',
        ]) {
          expect(engine.languageSignature(variant), hiBase);
        }
        expect(
          engine.languageSignature('zh-Hans'),
          engine.languageSignature('zh'),
        );
        expect(
          engine.languageSignature('ja-JP'),
          engine.languageSignature('ja'),
        );
      }
    },
  );
}

bool _containsBytes(Uint8List source, List<int> needle) {
  for (int offset = 0; offset <= source.length - needle.length; offset++) {
    bool matches = true;
    for (int index = 0; index < needle.length; index++) {
      if (source[offset + index] != needle[index]) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}
