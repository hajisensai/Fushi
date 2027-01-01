import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pdf/pdf_restore_anchor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

// PDF 开书恢复位置（反馈 9yIjrfNBey：每次重开都回到更前面的页）。
//
// tests-for-changes: fushi/lib/src/pages/implementations/reader_pdf_page.dart

/// 逐步加载的文档：刚打开时后面各页都按首页的尺寸估，之后才换成真实尺寸。
class _ProgressiveDocument implements PdfDocument {
  _ProgressiveDocument(this.count, this.first, this.rest) {
    _pages = <PdfPage>[for (int i = 1; i <= count; i++) _Page(this, i, first)];
  }

  final int count;
  final Size first;
  final Size rest;
  final StreamController<PdfDocumentEvent> _events =
      StreamController<PdfDocumentEvent>.broadcast();
  late List<PdfPage> _pages;

  void loadRealSizes({int? upTo}) {
    _pages = <PdfPage>[
      for (int i = 1; i <= count; i++)
        _Page(this, i, i > 1 && i <= (upTo ?? count) ? rest : first),
    ];
    _events.add(
      PdfDocumentPageStatusChangedEvent(
        this,
        changes: <int, PdfPageStatusChange>{
          for (final PdfPage p in _pages.skip(1))
            p.pageNumber: PdfPageStatusChange.modified(page: p),
        },
      ),
    );
  }

  @override
  List<PdfPage> get pages => _pages;
  @override
  String get sourceName => 'fake-progressive';
  @override
  PdfPermissions? get permissions => null;
  @override
  bool get isEncrypted => false;
  @override
  Stream<PdfDocumentEvent> get events => _events.stream;
  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
  }) async {}
  @override
  bool isIdenticalDocumentHandle(Object? other) => identical(this, other);
  @override
  Future<List<PdfOutlineNode>> loadOutline() async => <PdfOutlineNode>[];
  @override
  Future<void> dispose() => _events.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Page implements PdfPage {
  _Page(this.document, this.pageNumber, this.size);

  @override
  final PdfDocument document;
  @override
  final int pageNumber;
  final Size size;
  @override
  double get width => size.width;
  @override
  double get height => size.height;
  @override
  PdfPageRotation get rotation => PdfPageRotation.none;
  @override
  bool get isLoaded => true;
  @override
  PdfPageRenderCancellationToken createCancellationToken() =>
      _CancellationToken();
  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode =
        PdfAnnotationRenderingMode.annotationAndForms,
    int flags = 0,
    PdfPageRenderCancellationToken? cancellationToken,
  }) async => null;
  @override
  Future<PdfPageRawText?> loadText() async => null;
  @override
  Future<List<PdfLink>> loadLinks({
    bool compact = false,
    bool enableAutoLinkDetection = true,
  }) async => <PdfLink>[];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CancellationToken implements PdfPageRenderCancellationToken {
  @override
  Future<void> cancel() async {}
  @override
  bool get isCanceled => false;
}

/// 不加载 pdfium：假文档自己给页面，引擎只需要能「初始化完」。
class _NoEngine implements PdfrxEntryFunctions {
  @override
  Future<void> init() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() {
    PdfrxEntryFunctions.instance = _NoEngine();
    Pdfrx.cacheDirectoryPath = Directory.systemTemp.path;
  });

  Future<(PdfViewerController, List<int?>)> open(
    WidgetTester tester,
    _ProgressiveDocument doc,
  ) async {
    final PdfViewerController controller = PdfViewerController();
    final List<int?> changes = <int?>[];
    final PdfRestoreAnchor anchor = PdfRestoreAnchor();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(doc),
          controller: controller,
          params: PdfViewerParams(
            calculateInitialPageNumber: (_, __) => 20,
            sizeDelegateProvider: anchor,
            onViewerReady: (_, PdfViewerController c) => anchor.placed(c, 20),
            onPageChanged: changes.add,
          ),
        ),
      ),
    );
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(controller.pageNumber, 20);
    return (controller, changes);
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  }

  for (final (Size first, Size rest) in <(Size, Size)>[
    (const Size(600, 200), const Size(600, 900)),
    (const Size(600, 800), const Size(600, 850)),
    (const Size(400, 600), const Size(600, 850)),
  ]) {
    testWidgets('stays on the saved page when $first turns into $rest', (
      WidgetTester tester,
    ) async {
      final _ProgressiveDocument doc = _ProgressiveDocument(40, first, rest);
      final (PdfViewerController controller, List<int?> changes) = await open(
        tester,
        doc,
      );
      // 分两批到位：第二批的基准是第一批之后重新放好的位置。
      doc.loadRealSizes(upTo: 15);
      await settle(tester);
      doc.loadRealSizes();
      await settle(tester);
      expect(controller.pageNumber, 20);
      expect(
        changes.every((int? page) => page == 20),
        isTrue,
        reason: '$changes',
      );
      final Rect page = controller.layout.pageLayouts[19];
      expect(controller.visibleRect.top, closeTo(page.top, 20));
      await close(tester);
    });
  }

  testWidgets('leaves the viewport alone once the reader has moved', (
    WidgetTester tester,
  ) async {
    final _ProgressiveDocument doc = _ProgressiveDocument(
      40,
      const Size(600, 800),
      const Size(600, 850),
    );
    final (PdfViewerController controller, _) = await open(tester, doc);
    await controller.goToPage(pageNumber: 25, duration: Duration.zero);
    await settle(tester);
    doc.loadRealSizes();
    await settle(tester);
    expect(controller.pageNumber, 25);
    await close(tester);
  });

  test('the reader hands the saved page to the viewer as its initial page', () {
    final String source = File(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    ).readAsStringSync();
    expect(
      source,
      contains('calculateInitialPageNumber: _initialPageNumber,'),
      reason: 'ready 之后再翻到存着的页，终点会随版面变化停错页',
    );
    expect(source, contains('sizeDelegateProvider: _restoreAnchor,'));
  });
}
