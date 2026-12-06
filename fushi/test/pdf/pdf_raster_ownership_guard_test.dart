// PDF 引擎收口守卫（架构审计 pdf-raster-dart-ui-app-only）。
//
// 扫描面：fushi/lib 与各包 lib（先列 packages/ 找包）。
// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**
//
// 根因：PDF 页图的渲染 + 编码曾散在 app 里（`PdfEngine.renderPagePng` 用 dart:ui 在 UI
// isolate 上逐页编 PNG、`book_format_rebuild` 再各写一份），无头服务端因此拿不到 PDF 能力。
// 现在 PDF 引擎整体在 `packages/fushi_engine/lib/pdf/`（pdfrx_engine），宿主只经 `pdfium`
// 钩子提供 PDFium 初始化；渲染出的 BGRA 像素一律在后台 isolate 里交给 Rust
// （`FushiComputeImage.bgraEncode`）编码。
//
// 本守卫按**能力出口**收口，而不是认 import 或某个类型 / 函数名（复审实测过：只认 import 时，
// 拿引擎公开的「打开文档」入口自己 `.render(` 就绕过去了；只认函数名时，换个名字用 dart:ui
// 编码也绕过去了）。能拿到 `PdfDocument` / `PdfPage` 的出口只有三种：
//   - 打开文档：`PdfDocument.open*` 只在引擎内部的 `src/pdf_document_open.dart`，它的
//     `openPdfDocument` 与整个 `pdf/src/` 只给 `packages/fushi_engine/lib/pdf/` 用；
//   - `package:pdfrx_engine`：只在引擎 PDF 模块与服务端的 PDFium 加载处 import；
//   - Flutter 版 `package:pdfrx`（viewer 组件 + Flutter 初始化）：只在阅读器白名单里 import。
// 在此之上，「能碰 PDF 的文件」= import 了上面任一个，或 import 了 `package:fushi_engine/pdf/`
// 的文件：
//   ① 这些文件里调 `.render(` 的只有 pdf_raster.dart（阅读器 viewer 自己画页，渲染页图经
//      `renderPdfPage`）；
//   ② 这些文件里不出现 dart:ui 的图像编解码 API（`ImageDescriptor` / `ImmutableBuffer` /
//      `decodeImageFromPixels` / `instantiateImageCodec` / `ImageByteFormat` / `toByteData(`），
//      也不出现旧函数名 renderPagePng / bgraToPng；
//   ③ pdf_raster.dart 的编码走 bgraEncode 且在 Isolate.run 里。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

const String kEnginePdfDir = 'packages/fushi_engine/lib/pdf/';
const String kEnginePdfInternalDir = 'packages/fushi_engine/lib/pdf/src/';
const String kRasterOwner = 'packages/fushi_engine/lib/pdf/pdf_raster.dart';
const String kDocumentOpenOwner =
    'packages/fushi_engine/lib/pdf/src/pdf_document_open.dart';

/// 引擎 PDF 模块之外，可以 import `package:pdfrx_engine` 的文件（只做 PDFium 的加载）。
const Set<String> kEngineImportAllowlist = <String>{
  'packages/fushi_server/lib/src/server_pdfium.dart',
};

/// 可以 import Flutter 版 `package:pdfrx` 的 app 文件：PDF 阅读器的 viewer 与它的 Flutter 侧
/// PDFium 初始化。新增渲染 / 读文本层需求一律走引擎 `package:fushi_engine/pdf/`。
const Set<String> kViewerAllowlist = <String>{
  'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
  'fushi/lib/src/pdf/pdf_engine.dart',
  // viewer 的视口参数（锁定横向滚动），不渲染、不读文本层。
  'fushi/lib/src/pdf/pdf_horizontal_scroll_lock.dart',
  'fushi/lib/src/pdf/pdf_page_ready.dart',
  'fushi/lib/src/pdf/pdf_text_search.dart',
};

/// 仓库根相对路径 → 去掉注释后的源码。
Map<String, String> _dartSources() {
  final List<Directory> roots = <Directory>[
    Directory('lib'),
    ...Directory('../packages').listSync().whereType<Directory>().map(
      (Directory d) => Directory('${d.path}/lib'),
    ),
  ];
  final Map<String, String> out = <String, String>{};
  for (final Directory root in roots.where((Directory d) => d.existsSync())) {
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      final String norm = f.path.replaceAll('\\', '/');
      final String rel = norm.startsWith('../')
          ? norm.substring(3)
          : 'fushi/$norm';
      out[rel] = maskComments(f.readAsStringSync());
    }
  }
  return out;
}

final RegExp _engineImport = RegExp(r'''import\s+['"]package:pdfrx_engine/''');
final RegExp _viewerImport = RegExp(r'''import\s+['"]package:pdfrx/''');
final RegExp _enginePdfImport = RegExp(
  r'''import\s+['"]package:fushi_engine/pdf/''',
);
final RegExp _enginePdfInternalImport = RegExp(
  r'''import\s+['"]package:fushi_engine/pdf/src/''',
);
final RegExp _documentOpen = RegExp(r'\bPdfDocument\s*\.\s*open\w*\s*\(');
final RegExp _openPdfDocumentCall = RegExp(r'\bopenPdfDocument\b');
final RegExp _renderCall = RegExp(r'\.\s*render\s*\(');
final RegExp _dartUiImageCodec = RegExp(
  r'\bImageDescriptor\b|\bImmutableBuffer\b|\bdecodeImageFromPixels\b|'
  r'\binstantiateImageCodec\w*\b|\bImageByteFormat\b|\.toByteData\s*\(|'
  r'\brenderPagePng\b|\bbgraToPng\b',
);

/// [src] 能不能碰 PDF（拿到 `PdfDocument` / `PdfPage` 或引擎 PDF 模块的出口）。
bool touchesPdf(String src) =>
    _engineImport.hasMatch(src) ||
    _viewerImport.hasMatch(src) ||
    _enginePdfImport.hasMatch(src);

/// 判据 ①：[rel] 不是 pdf_raster.dart，却在能碰 PDF 的前提下自己调 `.render(`。
bool rendersPdfOutsideOwner(String rel, String src) =>
    rel != kRasterOwner && touchesPdf(src) && _renderCall.hasMatch(src);

/// 判据 ②：能碰 PDF 的文件里出现 dart:ui 的图像编解码。
bool encodesPdfWithDartUi(String src) =>
    touchesPdf(src) && _dartUiImageCodec.hasMatch(src);

/// 打开文档的出口泄到引擎 PDF 模块之外：`openPdfDocument` 或 `pdf/src/` 在模块外被引用，或
/// `PdfDocument.open*` 出现在 [kDocumentOpenOwner] 之外。
bool leaksDocumentOpen(String rel, String src) {
  final bool inModule = rel.startsWith(kEnginePdfDir);
  if (!inModule &&
      (_openPdfDocumentCall.hasMatch(src) ||
          _enginePdfInternalImport.hasMatch(src))) {
    return true;
  }
  return rel != kDocumentOpenOwner && _documentOpen.hasMatch(src);
}

void main() {
  final Map<String, String> sources = _dartSources();

  test('扫描范围覆盖 app 与引擎 PDF 模块', () {
    expect(sources.keys, contains(kRasterOwner));
    expect(sources.keys, contains(kDocumentOpenOwner));
    expect(sources.keys, contains('fushi/lib/src/pdf/pdf_engine.dart'));
  });

  test('package:pdfrx_engine 只在引擎 PDF 模块与服务端 PDFium 加载处', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (_engineImport.hasMatch(e.value) &&
            !e.key.startsWith(kEnginePdfDir) &&
            !kEngineImportAllowlist.contains(e.key))
          e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'PDF 的打开 / 栅格化 / 文本层只经 package:fushi_engine/pdf/，别处不另开 PDFium',
    );
  });

  test('Flutter 版 package:pdfrx 只在 PDF 阅读器白名单里', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (_viewerImport.hasMatch(e.value) &&
            !kViewerAllowlist.contains(e.key))
          e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          'package:pdfrx 只给阅读器 viewer 用；读文本层 / 渲染页图走引擎 package:fushi_engine/pdf/',
    );
  });

  test('打开 PDF 文档的出口不出引擎 PDF 模块', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (leaksDocumentOpen(e.key, e.value)) e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          'PdfDocument 只在 pdf/src/pdf_document_open.dart 里打开，openPdfDocument 只给引擎 '
          'PDF 模块用：交出 PdfDocument 就交出了渲染能力',
    );
  });

  test('能碰 PDF 的文件里只有 pdf_raster.dart 调 .render(', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (rendersPdfOutsideOwner(e.key, e.value)) e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'PDF 页渲染只经引擎 renderPdfPage / rasterizeDocumentToJpegs，别处不另写一份',
    );
  });

  test('能碰 PDF 的文件里不出现 dart:ui 的图像编解码', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (encodesPdfWithDartUi(e.value)) e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'PDF 像素一律在后台 isolate 里交 fushi_compute 编码（pdf_raster.dart）',
    );
  });

  test('pdf_raster.dart 在后台 isolate 里交 Rust 编码', () {
    final String src = sources[kRasterOwner]!;
    expect(src.contains('bgraEncode('), isTrue);
    // 后台 isolate 经带根入口起（第 3 批：裸 Isolate.run 起的 isolate 没有根登记，lint
    // fushi_isolate_with_roots 禁用）。
    expect(
      RegExp(r'\brunIsolateWithRoots\(').hasMatch(src),
      isTrue,
      reason: '编码必须经 runIsolateWithRoots 在后台 isolate 里跑',
    );
    expect(src.contains('package:flutter'), isFalse);
    expect(src.contains('dart:ui'), isFalse);
  });

  group('判据自测：复审实测过的绕法必须命中', () {
    const String app = 'fushi/lib/src/some/feature.dart';
    const String engineImport =
        "import 'package:fushi_engine/pdf/pdf_raster.dart';\n";

    test('只 import 引擎 pdf + .render( 也算自己渲染', () {
      expect(
        rendersPdfOutsideOwner(
          app,
          '${engineImport}f(p) async => (await openPdfDocument(p)).pages.first.render();',
        ),
        isTrue,
      );
      expect(
        rendersPdfOutsideOwner(
          app,
          "import 'package:pdfrx/pdfrx.dart';\nf(PdfPage page) => page .render (fullWidth: 1);",
        ),
        isTrue,
      );
      expect(
        rendersPdfOutsideOwner(app, 'f(t) => t.render();'),
        isFalse,
        reason: '不碰 PDF 的文件里的 .render( 不是本类',
      );
      expect(
        rendersPdfOutsideOwner(kRasterOwner, '${engineImport}x.render();'),
        isFalse,
      );
    });

    test('模块外打开文档：引用 openPdfDocument / pdf/src / PdfDocument.open* 都命中', () {
      expect(
        leaksDocumentOpen(app, '${engineImport}f(p) => openPdfDocument(p);'),
        isTrue,
      );
      expect(
        leaksDocumentOpen(
          app,
          "import 'package:fushi_engine/pdf/src/pdf_document_open.dart';\n",
        ),
        isTrue,
      );
      expect(
        leaksDocumentOpen(
          'fushi/lib/src/pdf/pdf_engine.dart',
          'f(p) => PdfDocument.openFile(p);',
        ),
        isTrue,
      );
      expect(
        leaksDocumentOpen(
          'packages/fushi_engine/lib/pdf/pdf_importer.dart',
          'f(p) => openPdfDocument(p);',
        ),
        isFalse,
      );
      expect(
        leaksDocumentOpen(
          kDocumentOpenOwner,
          'f(p) => PdfDocument.openFile(p);',
        ),
        isFalse,
      );
    });

    test('换个函数名用 dart:ui 编码也命中', () {
      expect(
        encodesPdfWithDartUi(
          '${engineImport}Future<void> toPng(b) async { '
          'final d = ImageDescriptor.raw(b, width: 1, height: 1, '
          'pixelFormat: PixelFormat.bgra8888); }',
        ),
        isTrue,
      );
      expect(
        encodesPdfWithDartUi(
          "import 'package:pdfrx/pdfrx.dart';\n"
          'f(img) => img.toByteData(format: ImageByteFormat.png);',
        ),
        isTrue,
      );
      expect(encodesPdfWithDartUi('f(img) => img.toByteData();'), isFalse);
    });
  });
}
