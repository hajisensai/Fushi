import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:image/image.dart' as img;

/// TODO-1127：有声书片段导出把「选区中间夹带的 EPUB 插图」渲进卡片。守卫抽取纯函数解析、
/// 图片按归一化位置归属、以及横排 / 竖排同一 HTML 渲染路径都把插图注入画面。
Uint8List _solidPng(int width, int height, int r, int g, int b) {
  final img.Image image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('assignClipImagesToCues (TODO-1127 图片按归一化位置归属)', () {
    final Uint8List a = Uint8List.fromList(<int>[1]);
    final Uint8List b = Uint8List.fromList(<int>[2]);
    final Uint8List c = Uint8List.fromList(<int>[3]);

    test('无图 每段空列表', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: <int?>[0, 50, 100],
        images: const <({int normOffset, Uint8List bytes})>[],
      );
      expect(out.length, 3);
      expect(out.every((List<Uint8List> l) => l.isEmpty), isTrue);
    });

    test('图归属到归一化起点<=图偏移的最后一个cue', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: <int?>[0, 100, 200],
        images: <({int normOffset, Uint8List bytes})>[
          (normOffset: 150, bytes: a),
        ],
      );
      expect(out[0], isEmpty);
      expect(out[1], <Uint8List>[a]);
      expect(out[2], isEmpty);
    });

    test('图在所有cue之前或偏移未知(-1) 兜底挂第0段绝不丢', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: <int?>[100, 200],
        images: <({int normOffset, Uint8List bytes})>[
          (normOffset: -1, bytes: a),
          (normOffset: 10, bytes: b),
        ],
      );
      expect(out[0], <Uint8List>[a, b]);
      expect(out[1], isEmpty);
    });

    test('多张图按normOffset升序保留文档序分配到各段', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: <int?>[0, 100, 200],
        images: <({int normOffset, Uint8List bytes})>[
          (normOffset: 250, bytes: c),
          (normOffset: 50, bytes: a),
          (normOffset: 120, bytes: b),
        ],
      );
      expect(out[0], <Uint8List>[a]);
      expect(out[1], <Uint8List>[b]);
      expect(out[2], <Uint8List>[c]);
    });

    test('无法解码归一化偏移的cue(null)不作归属锚点', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: <int?>[0, null, 200],
        images: <({int normOffset, Uint8List bytes})>[
          (normOffset: 150, bytes: a),
        ],
      );
      expect(out[0], <Uint8List>[a]);
      expect(out[1], isEmpty);
      expect(out[2], isEmpty);
    });

    test('cueCount==0 空结果不崩', () {
      final List<List<Uint8List>> out = assignClipImagesToCues(
        cueNormStarts: const <int?>[],
        images: <({int normOffset, Uint8List bytes})>[
          (normOffset: 0, bytes: a),
        ],
      );
      expect(out, isEmpty);
    });
  });

  group('clipSelectionImagesFromResult (JS 契约解析)', () {
    test('解析合法JSON数组', () {
      const String raw =
          '[{"src":"https://fushi.local/epub/a.png",'
          '"normOffset":42},{"src":"https://fushi.local/epub/b.jpg",'
          '"normOffset":100}]';
      final List<({String src, int normOffset})> out =
          ReaderSelectionScripts.clipSelectionImagesFromResult(raw);
      expect(out.length, 2);
      expect(out[0].src, 'https://fushi.local/epub/a.png');
      expect(out[0].normOffset, 42);
      expect(out[1].normOffset, 100);
    });

    test('null 空 null字面量 空列表', () {
      expect(
        ReaderSelectionScripts.clipSelectionImagesFromResult(null),
        isEmpty,
      );
      expect(ReaderSelectionScripts.clipSelectionImagesFromResult(''), isEmpty);
      expect(
        ReaderSelectionScripts.clipSelectionImagesFromResult('null'),
        isEmpty,
      );
      expect(
        ReaderSelectionScripts.clipSelectionImagesFromResult('[]'),
        isEmpty,
      );
    });

    test('缺src跳过 缺normOffset归-1兜底挂前段', () {
      const String raw =
          '[{"normOffset":5},'
          '{"src":"https://fushi.local/epub/x.png"}]';
      final List<({String src, int normOffset})> out =
          ReaderSelectionScripts.clipSelectionImagesFromResult(raw);
      expect(out.length, 1);
      expect(out[0].src, 'https://fushi.local/epub/x.png');
      expect(out[0].normOffset, -1);
    });

    test('非法JSON 空列表不抛', () {
      expect(
        ReaderSelectionScripts.clipSelectionImagesFromResult('{not json'),
        isEmpty,
      );
    });
  });

  group('buildAudiobookClipHtml (WebView注入插图data-uri)', () {
    final AudiobookClipTextLayout layout = computeClipTextLayout(
      textLength: 4,
      baseFontSize: 40,
      vertical: true,
      lineHeight: 1.6,
      background: const Color(0xFF000000),
      foreground: const Color(0xFFFFFFFF),
      highlight: const Color(0xFFFF0000),
    );

    test('段落含插图 HTML内联data-uri img.clip-img', () {
      final Uint8List png = _solidPng(8, 8, 0, 255, 0);
      final String html = buildAudiobookClipHtml(
        segments: <AudiobookClipTextSegment>[
          AudiobookClipTextSegment(text: '第一句', images: <Uint8List>[png]),
          const AudiobookClipTextSegment(text: '第二句'),
        ],
        layout: layout,
      );
      expect(html.contains('<img class="clip-img"'), isTrue);
      expect(html.contains('src="data:image/png;base64,'), isTrue);
      expect(html.contains('.clip-img {'), isTrue);
    });

    test('段落无插图 无img与旧行为一致零差异', () {
      final String html = buildAudiobookClipHtml(
        segments: const <AudiobookClipTextSegment>[
          AudiobookClipTextSegment(text: '第一句'),
          AudiobookClipTextSegment(text: '第二句'),
        ],
        layout: layout,
      );
      expect(html.contains('<img'), isFalse);
    });

    test('JPEG字节 data-image-jpeg魔数分辨mime', () {
      final img.Image image = img.Image(width: 8, height: 8);
      img.fill(image, color: img.ColorRgb8(10, 20, 30));
      final Uint8List jpg = Uint8List.fromList(img.encodeJpg(image));
      final String html = buildAudiobookClipHtml(
        segments: <AudiobookClipTextSegment>[
          AudiobookClipTextSegment(text: 'あ', images: <Uint8List>[jpg]),
        ],
        layout: layout,
      );
      expect(html.contains('src="data:image/jpeg;base64,'), isTrue);
    });
  });

  test('横排 HTML 同样内联插图 data-uri 且为 horizontal-tb TODO-1127', () {
    final AudiobookClipTextLayout horizontal = computeClipTextLayout(
      textLength: 3,
      baseFontSize: 40,
      vertical: false,
      lineHeight: 1.6,
      background: const Color(0xFF000000),
      foreground: const Color(0xFFFFFFFF),
      highlight: const Color(0xFFFF0000),
    );
    final Uint8List greenPng = _solidPng(400, 400, 0, 255, 0);
    final String withImage = buildAudiobookClipHtml(
      segments: <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(text: '第一句', images: <Uint8List>[greenPng]),
      ],
      layout: horizontal,
    );
    final String withoutImage = buildAudiobookClipHtml(
      segments: const <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(text: '第一句'),
      ],
      layout: horizontal,
    );
    expect(withImage, contains('writing-mode: horizontal-tb'));
    expect(
      withImage,
      contains('<img class="clip-img" src="data:image/png;base64,'),
    );
    expect(withoutImage.contains('<img'), isFalse);
    // 插图排在该句之后（阅读顺序），而不是塞进句内。
    expect(
      withImage.indexOf('第一句'),
      lessThan(withImage.indexOf('<img class="clip-img"')),
    );
  });

  test('source guard: JS侧抽取选区插图三函数在位 TODO-1127', () {
    final String source = ReaderSelectionScripts.source();
    expect(source.contains('nativeSelectionImages:'), isTrue);
    expect(source.contains('resolveClipImageSrc:'), isTrue);
    expect(source.contains('imageNormOffset:'), isTrue);
  });
}
