import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/graphic_subtitle_ocr_types.dart';
import 'package:fushi/src/pdf/pdf_page_ocr.dart';
import 'package:fushi/src/pdf/pdf_page_ready.dart';
import 'package:fushi/src/pages/implementations/reader_pdf_page.dart'
    show pdfPageNeedsOcr;

void main() {
  test(
    'native text takes precedence unless missing or only placeholder whitespace',
    () {
      expect(pdfPageNeedsOcr('文字', 2), isFalse);
      expect(pdfPageNeedsOcr('文字', 0), isTrue);
      expect(pdfPageNeedsOcr(' \n', 2), isTrue);
      expect(pdfPageNeedsOcr('', 0), isTrue);
    },
  );

  const GraphicSubtitleOcrFrame page = GraphicSubtitleOcrFrame(
    imageSize: Size(800, 400),
    chars: <GraphicSubtitleOcrChar>[
      (
        sentence: '𠮷野家',
        graphemeIndex: 1,
        rect: Rect.fromLTWH(200, 100, 40, 20),
      ),
    ],
  );
  test(
    'display-space raster uses scaled page frame exactly once and returns UTF-16 offsets',
    () {
      const Rect old = Rect.fromLTWH(0, 0, 800, 400);
      const Rect current = Rect.fromLTWH(51, 70, 1600, 800);
      final Offset point = pdfRemapToPageRect(
        const Offset(210, 105),
        from: old,
        to: current,
      );
      final PdfOcrHit? hit = pdfOcrHit(page, current, point);
      expect(hit!.text.substring(hit.offset), '野家');
      expect(hit.documentRect, const Rect.fromLTWH(451, 270, 80, 40));
      expect(pdfOcrHit(page, current, const Offset(52, 71)), isNull);
      expect(pdfOcrHit(page, Rect.zero, Offset.zero), isNull);
    },
  );
  test(
    'repeated taps share recognition; only eight pages stay resident',
    () async {
      final List<int> calls = <int>[];
      final PdfPageOcrCache cache = PdfPageOcrCache((int i) async {
        calls.add(i);
        return page;
      });
      addTearDown(cache.dispose);
      await Future.wait([cache.load(1), cache.load(1)]);
      for (int i = 2; i <= 8; i++) {
        await cache.load(i);
      }
      await cache.load(1);
      await cache.load(9);
      await cache.load(2);
      expect(calls, [1, 2, 3, 4, 5, 6, 7, 8, 9, 2]);
    },
  );
  test(
    'failed pages are not cached; closing drops pending and queued pages',
    () async {
      final Completer<GraphicSubtitleOcrFrame?> wait =
          Completer<GraphicSubtitleOcrFrame?>();
      final Completer<void> started = Completer<void>();
      final List<int> calls = <int>[];
      final PdfPageOcrCache cache = PdfPageOcrCache((int i) async {
        calls.add(i);
        if (calls.length == 1) throw StateError('not ready');
        started.complete();
        return wait.future;
      });
      await expectLater(cache.load(1), throwsStateError);
      final Future<GraphicSubtitleOcrFrame?> first = cache.load(1);
      final Future<GraphicSubtitleOcrFrame?> second = cache.load(2);
      await started.future;
      cache.dispose();
      wait.complete(page);
      expect(await first, isNull);
      expect(await second, isNull);
      expect(calls, [1, 1]);
    },
  );
}
