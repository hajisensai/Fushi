// PDF「锁定横向滚动」（拍板台 bL6GJbaxsI）。
//
// tests-for-changes: fushi/lib/src/pdf/pdf_horizontal_scroll_lock.dart
// tests-for-changes: fushi/lib/src/pages/implementations/reader_pdf_page.dart
// tests-for-changes: fushi/lib/**
//
// pdfrx 的平移有三条入口（手势 panAxis / 滚轮委托 / 方向键），锁只接一条就会从另两条
// 漏。这里既验锁派生出的三项参数，又守住 lib 里每个 `PdfViewerParams(` 都把三项一起
// 从 `PdfHorizontalScrollLock` 取——新加一个 PDF 视图漏接任何一项就红。
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pdf/pdf_horizontal_scroll_lock.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

class _RecordingDelegate implements PdfViewerScrollInteractionDelegate {
  final List<Offset> pans = <Offset>[];
  final List<double> zooms = <double>[];

  @override
  void init(PdfViewerController controller, TickerProvider vsync) {}

  @override
  void dispose() {}

  @override
  void stop() {}

  @override
  void pan(Offset delta, PdfViewerLayoutMetrics layoutMetrics) =>
      pans.add(delta);

  @override
  void zoom(
    double scale,
    Offset focalPoint,
    PdfViewerLayoutMetrics layoutMetrics,
  ) => zooms.add(scale);
}

const PdfViewerLayoutMetrics _metrics = PdfViewerLayoutMetrics(
  minScale: 0.5,
  maxScale: 8,
  coverScale: 1,
);

const PdfViewerKeyHandlerParams _keyParams = PdfViewerKeyHandlerParams();

void main() {
  group('PdfHorizontalScrollLock', () {
    test('unlocked keeps pdfrx defaults on all three pan paths', () {
      const PdfHorizontalScrollLock lock = PdfHorizontalScrollLock(
        locked: false,
      );
      expect(lock.panAxis, PanAxis.free);
      expect(
        lock.interactionDelegateProvider,
        const PdfViewerScrollInteractionDelegateProviderInstant(),
      );
      expect(lock.onKey, isNull);
    });

    test('locked restricts gesture pan to the vertical axis', () {
      expect(
        const PdfHorizontalScrollLock(locked: true).panAxis,
        PanAxis.vertical,
      );
    });

    test('locked wheel delegate drops the horizontal component', () {
      final _RecordingDelegate inner = _RecordingDelegate();
      final VerticalOnlyInteractionDelegate delegate =
          VerticalOnlyInteractionDelegate(inner);
      delegate.pan(const Offset(30, -12), _metrics);
      // Shift+wheel arrives as a pure horizontal delta: nothing moves.
      delegate.pan(const Offset(40, 0), _metrics);
      delegate.zoom(1.2, Offset.zero, _metrics);
      expect(inner.pans, <Offset>[const Offset(0, -12)]);
      expect(inner.zooms, <double>[1.2]);
    });

    test(
      'locked provider is a vertical-only delegate and compares by value',
      () {
        final PdfViewerScrollInteractionDelegateProvider provider =
            const PdfHorizontalScrollLock(
              locked: true,
            ).interactionDelegateProvider;
        expect(provider.create(), isA<VerticalOnlyInteractionDelegate>());
        expect(
          provider,
          const PdfHorizontalScrollLock(
            locked: true,
          ).interactionDelegateProvider,
        );
        expect(
          provider,
          isNot(
            const PdfHorizontalScrollLock(
              locked: false,
            ).interactionDelegateProvider,
          ),
        );
      },
    );

    test('locked key handler swallows left / right, defers the rest', () {
      final PdfViewerOnKeyCallback onKey = const PdfHorizontalScrollLock(
        locked: true,
      ).onKey!;
      expect(onKey(_keyParams, LogicalKeyboardKey.arrowLeft, true), isTrue);
      expect(onKey(_keyParams, LogicalKeyboardKey.arrowRight, false), isTrue);
      expect(onKey(_keyParams, LogicalKeyboardKey.arrowDown, true), isNull);
      expect(onKey(_keyParams, LogicalKeyboardKey.pageUp, true), isNull);
      // Stable tear-off: PdfViewerParams compares onKey by value.
      expect(onKey, const PdfHorizontalScrollLock(locked: true).onKey);
    });
  });

  test('pdfOverflowsHorizontally only when zoomed wider than the view', () {
    expect(
      pdfOverflowsHorizontally(documentWidth: 600, visibleWidth: 600),
      isFalse,
    );
    expect(
      pdfOverflowsHorizontally(documentWidth: 600, visibleWidth: 599.5),
      isFalse,
    );
    expect(
      pdfOverflowsHorizontally(documentWidth: 600, visibleWidth: 300),
      isTrue,
    );
  });

  test('every PdfViewerParams in lib wires all three lock params', () {
    final Directory lib = Directory('lib');
    final List<String> offenders = <String>[];
    int viewers = 0;
    for (final FileSystemEntity entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final String source = entity.readAsStringSync();
      int from = 0;
      while (true) {
        final int at = source.indexOf('PdfViewerParams(', from);
        if (at < 0) break;
        from = at + 1;
        viewers++;
        final String call = _balancedCall(source, at);
        for (final String param in <String>[
          'panAxis:',
          'interactionDelegateProvider:',
          'onKey:',
        ]) {
          final RegExp wired = RegExp(
            '${RegExp.escape(param)}\\s*\\w+\\.${param.substring(0, param.length - 1)}\\b',
          );
          if (!wired.hasMatch(call)) {
            offenders.add('${entity.path}: $param not from a lock');
          }
        }
        if (!call.contains('PdfHorizontalScrollLock') &&
            !source.contains('PdfHorizontalScrollLock(')) {
          offenders.add('${entity.path}: no PdfHorizontalScrollLock');
        }
      }
    }
    expect(viewers, greaterThan(0), reason: 'scan found no PdfViewerParams');
    expect(offenders, isEmpty);
  });
}

/// `PdfViewerParams(` 起到配对右括号为止的调用文本。
String _balancedCall(String source, int start) {
  final int open = source.indexOf('(', start);
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    final String c = source[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return source.substring(start, i + 1);
    }
  }
  return source.substring(start);
}
