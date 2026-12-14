import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ocr/local_screen_ocr.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_engine/ocr/ocr_types.dart';
import 'package:image/image.dart' as img;

/// Linux screen OCR runs on the local OCR model (Linux has no system OCR): the
/// freeze layer needs lines in screenshot pixels, and a missing model must come
/// back as "model unavailable", not as a generic failure.
void main() {
  group('systemOcrPageFromRecognition', () {
    test('one line per recognized line, boxes in screenshot pixels', () {
      final SystemOcrPageResult page = systemOcrPageFromRecognition(
        const OcrRecognition(
          text: '勉強する\n食べる',
          vertical: false,
          lines: <String>['勉強する', ' 食べる '],
          lineBoxes: <OcrRect>[
            OcrRect(left: 10, top: 20, right: 110, bottom: 44),
            OcrRect(left: 10, top: 60, right: 90, bottom: 84),
          ],
        ),
        width: 1280,
        height: 800,
      );
      expect(page.imageWidth, 1280);
      expect(page.imageHeight, 800);
      expect(page.lines.map((SystemOcrTextLine l) => l.text), <String>[
        '勉強する',
        '食べる',
      ]);
      expect(page.lines.first.rect, const Rect.fromLTRB(10, 20, 110, 44));
      expect(page.lines.every((SystemOcrTextLine l) => !l.isVertical), isTrue);
    });

    test('drops empty lines and boxes without area', () {
      final SystemOcrPageResult page = systemOcrPageFromRecognition(
        const OcrRecognition(
          text: 'あ',
          vertical: true,
          lines: <String>['  ', 'あ', 'い'],
          lineBoxes: <OcrRect>[
            OcrRect(left: 0, top: 0, right: 10, bottom: 10),
            OcrRect(left: 5, top: 5, right: 25, bottom: 60),
            OcrRect(left: 30, top: 5, right: 30, bottom: 60),
          ],
        ),
        width: 100,
        height: 100,
      );
      expect(page.lines, hasLength(1));
      expect(page.lines.single.text, 'あ');
      expect(page.lines.single.isVertical, isTrue);
    });

    test('text without line geometry becomes one line over the image', () {
      final SystemOcrPageResult page = systemOcrPageFromRecognition(
        const OcrRecognition(text: ' 文字 ', vertical: false),
        width: 640,
        height: 360,
      );
      expect(page.lines.single.text, '文字');
      expect(page.lines.single.rect, const Rect.fromLTWH(0, 0, 640, 360));
    });

    // 反馈 Eemf0HOZhj（BUG-4069）：本机模型的逐字命中格切到各行、换成行内区间作
    // 词框，点字按字格定位（与 Windows OCR 词框同一路径），不再整行等分。
    test('glyph boxes become per-line segments in line-local offsets', () {
      OcrGlyphBox glyph(int start, double left, double top) => OcrGlyphBox(
        start: start,
        end: start + 1,
        rect: OcrRect(left: left, top: top, right: left + 20, bottom: top + 24),
      );
      final SystemOcrPageResult page = systemOcrPageFromRecognition(
        OcrRecognition(
          text: 'あい うえ',
          vertical: false,
          // 第二行带一个行首空格：trim 后字格区间要跟着左移。
          lines: const <String>['あい', ' うえ'],
          lineBoxes: const <OcrRect>[
            OcrRect(left: 10, top: 20, right: 50, bottom: 44),
            OcrRect(left: 10, top: 60, right: 60, bottom: 84),
          ],
          glyphBoxes: <OcrGlyphBox>[
            glyph(0, 10, 20),
            glyph(1, 30, 20),
            glyph(3, 20, 60),
            glyph(4, 40, 60),
          ],
        ),
        width: 100,
        height: 100,
      );
      final SystemOcrTextLine second = page.lines[1];
      expect(second.text, 'うえ');
      expect(second.segments.map((SystemOcrTextSegment s) => s.start), <int>[
        0,
        1,
      ]);
      expect(second.segments[1].rect, const Rect.fromLTRB(40, 60, 60, 84));
      expect(
        page.lines.first.segments.map((SystemOcrTextSegment s) => s.start),
        <int>[0, 1],
      );
    });

    test('out-of-order glyph boxes leave the line without segments', () {
      final SystemOcrPageResult page = systemOcrPageFromRecognition(
        const OcrRecognition(
          text: 'あい',
          vertical: false,
          lines: <String>['あい'],
          lineBoxes: <OcrRect>[
            OcrRect(left: 10, top: 20, right: 50, bottom: 44),
          ],
          glyphBoxes: <OcrGlyphBox>[
            OcrGlyphBox(
              start: 1,
              end: 2,
              rect: OcrRect(left: 30, top: 20, right: 50, bottom: 44),
            ),
            OcrGlyphBox(
              start: 0,
              end: 1,
              rect: OcrRect(left: 10, top: 20, right: 30, bottom: 44),
            ),
          ],
        ),
        width: 100,
        height: 100,
      );
      expect(page.lines.single.segments, isEmpty);
    });

    test('nothing read -> empty page', () {
      expect(
        systemOcrPageFromRecognition(
          const OcrRecognition(text: '', vertical: false),
          width: 1,
          height: 1,
        ).isEmpty,
        isTrue,
      );
    });
  });

  group('LocalScreenOcr', () {
    late Directory work;
    final Uint8List png = Uint8List.fromList(
      img.encodePng(img.Image(width: 4, height: 2)),
    );

    setUp(() => work = Directory.systemTemp.createTempSync('screen_ocr_'));
    tearDown(() => work.deleteSync(recursive: true));

    test(
      'model not downloaded -> model_unavailable, no session opened',
      () async {
        final _FakeService service = _FakeService(ready: false);
        final LocalScreenOcr ocr = LocalScreenOcr(service, workDir: work);
        expect(await ocr.isAvailable(), isFalse);
        await expectLater(
          ocr.recognize(png, language: 'ja'),
          throwsA(
            isA<SystemOcrUnavailableException>().having(
              (SystemOcrUnavailableException e) => e.reason,
              'reason',
              kSystemOcrModelUnavailableReason,
            ),
          ),
        );
        expect(service.opened, 0);
      },
    );

    test('decodes the PNG to RGBA, reuses one text-image session', () async {
      final _FakeService service = _FakeService(ready: true);
      final LocalScreenOcr ocr = LocalScreenOcr(service, workDir: work);
      final SystemOcrPageResult first = await ocr.recognize(
        png,
        language: 'ja',
      );
      await ocr.recognize(png, language: 'ja');
      expect(service.opened, 1);
      expect(service.textImagesOnly, isTrue);
      expect(service.session.sizes, <String>['4x2:32', '4x2:32']);
      expect(first.lines.single.text, '日本語');
      await ocr.dispose();
      expect(service.session.closed, isTrue);
    });

    test(
      'idle timer never closes the session under a running recognition',
      () async {
        final _FakeService service = _FakeService(ready: true);
        final LocalScreenOcr ocr = LocalScreenOcr(
          service,
          workDir: work,
          idleTimeout: const Duration(milliseconds: 40),
        );
        await ocr.recognize(png, language: 'ja');
        // The second one starts before the first one's idle timer fires and
        // is still running when it would have fired.
        final Completer<void> gate = Completer<void>();
        service.session.gate = gate;
        final Future<SystemOcrPageResult> running = ocr.recognize(
          png,
          language: 'ja',
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(service.session.closed, isFalse);
        gate.complete();
        expect((await running).lines.single.text, '日本語');
        // Idle again: now it closes.
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(service.session.closed, isTrue);
      },
    );

    // 智能遮布关掉 / 离开播放页时识别可能正在 native 侧跑：dispose 必须等它跑完再
    // 关会话，之后的识别直接拒绝。
    test('dispose waits for running recognitions before closing', () async {
      final _FakeService service = _FakeService(ready: true);
      final LocalScreenOcr ocr = LocalScreenOcr(service, workDir: work);
      final Completer<void> gate = Completer<void>();
      service.session.gate = gate;
      final Future<SystemOcrPageResult> running = ocr.recognizeRgba(
        Uint8List(4 * 2 * 4),
        width: 4,
        height: 2,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.session.sizes, hasLength(1));
      bool disposed = false;
      final Future<void> disposing = ocr.dispose().then((_) => disposed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(disposed, isFalse);
      expect(service.session.closed, isFalse);
      gate.complete();
      expect((await running).lines.single.text, '日本語');
      await disposing;
      expect(service.session.closed, isTrue);
      await expectLater(
        ocr.recognizeRgba(Uint8List(4), width: 1, height: 1),
        throwsStateError,
      );
    });

    test('an image that does not decode is a format error', () async {
      final LocalScreenOcr ocr = LocalScreenOcr(
        _FakeService(ready: true),
        workDir: work,
      );
      await expectLater(
        ocr.recognize(Uint8List.fromList(<int>[1, 2, 3]), language: 'ja'),
        throwsFormatException,
      );
    });
  });
}

class _FakeSession implements MangaOcrPageSession, MangaOcrTextImageSession {
  final List<String> sizes = <String>[];
  bool closed = false;
  Completer<void>? gate;

  @override
  Future<OcrRecognition> recognizeTextImage(
    Uint8List rgba, {
    required int width,
    required int height,
  }) async {
    sizes.add('${width}x$height:${rgba.length}');
    await gate?.future;
    return const OcrRecognition(
      text: '日本語',
      vertical: false,
      lines: <String>['日本語'],
      lineBoxes: <OcrRect>[OcrRect(left: 0, top: 0, right: 3, bottom: 2)],
    );
  }

  @override
  Future<void> close() async => closed = true;

  @override
  Future<OcrPageResult> ocrPage(String relativeUrl) =>
      throw StateError('text only');
}

class _FakeService implements MangaOcrService, MangaOcrPageService {
  _FakeService({required this.ready});

  final bool ready;
  final _FakeSession session = _FakeSession();
  int opened = 0;
  bool? textImagesOnly;

  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => MangaOcrModelStatus(
    detectorReady: ready,
    recognizerReady: ready,
    diskBytes: 0,
    totalBytes: 0,
  );

  @override
  Future<MangaOcrPageSession> openPageSession({
    required String imageDirPath,
    void Function(MangaOcrAcceleration acceleration)? onAcceleration,
    bool textImagesOnly = false,
  }) async {
    opened++;
    this.textImagesOnly = textImagesOnly;
    return session;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
