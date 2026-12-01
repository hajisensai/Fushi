// PDF 引擎收口守卫（架构审计 pdf-raster-dart-ui-app-only）。
//
// 根因：PDF 页图的渲染 + 编码曾散在 app 里（`PdfEngine.renderPagePng` 用 dart:ui 在 UI
// isolate 上逐页编 PNG、`book_format_rebuild` 再各写一份），无头服务端因此拿不到 PDF 能力。
// 现在 PDF 引擎整体在 `packages/fushi_engine/lib/pdf/`（pdfrx_engine），宿主只经 `pdfium`
// 钩子提供 PDFium 初始化；渲染出的 BGRA 像素一律在后台 isolate 里交给 Rust
// （`FushiComputeImage.bgraEncode`）编码。本守卫按「谁能碰 PDFium」收口，而不是认某个类型名
// （`final rendered = await page.render(...)` 里根本不出现 `PdfImage`）：
//   ① `package:pdfrx_engine` 只在引擎 PDF 模块与服务端的 PDFium 加载处 import；
//   ② Flutter 版 `package:pdfrx`（viewer 组件 + Flutter 初始化）只在 app 的阅读器白名单里 import；
//   ③ 能碰 PDFium 的文件里，调 `.render(` 的只有 pdf_raster.dart（阅读器 viewer 自己画页，不调它）；
//   ④ dart:ui 版的 PDF 编码（renderPagePng / bgraToPng）不再出现；
//   ⑤ pdf_raster.dart 的编码走 bgraEncode 且在 Isolate.run 里。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

const String kEnginePdfDir = 'packages/fushi_engine/lib/pdf/';
const String kRasterOwner = 'packages/fushi_engine/lib/pdf/pdf_raster.dart';

/// 引擎 PDF 模块之外，可以 import `package:pdfrx_engine` 的文件（只做 PDFium 的加载）。
const Set<String> kEngineImportAllowlist = <String>{
  'packages/fushi_server/lib/src/server_pdfium.dart',
};

/// 可以 import Flutter 版 `package:pdfrx` 的 app 文件：PDF 阅读器的 viewer 与它的 Flutter 侧
/// PDFium 初始化。新增渲染 / 读文本层需求一律走引擎 `package:fushi_engine/pdf/`。
const Set<String> kViewerAllowlist = <String>{
  'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
  'fushi/lib/src/pdf/pdf_engine.dart',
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

void main() {
  final Map<String, String> sources = _dartSources();

  test('扫描范围覆盖 app 与引擎 PDF 模块', () {
    expect(sources.keys, contains(kRasterOwner));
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

  test('能碰 PDFium 的文件里只有 pdf_raster.dart 调 .render(', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (e.key != kRasterOwner &&
            (_engineImport.hasMatch(e.value) ||
                _viewerImport.hasMatch(e.value)) &&
            RegExp(r'\.render\(').hasMatch(e.value))
          e.key,
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'PDF 页渲染只经引擎 renderPdfPage / rasterizeDocumentToJpegs，别处不另写一份',
    );
  });

  test('dart:ui 版的 PDF 编码不再出现', () {
    final List<String> offenders = <String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (RegExp(r'\brenderPagePng\b|\bbgraToPng\b').hasMatch(e.value)) e.key,
    ];
    expect(offenders, isEmpty);
  });

  test('pdf_raster.dart 在后台 isolate 里交 Rust 编码', () {
    final String src = sources[kRasterOwner]!;
    expect(src.contains('bgraEncode('), isTrue);
    expect(src.contains('Isolate.run'), isTrue);
    expect(src.contains('package:flutter'), isFalse);
    expect(src.contains('dart:ui'), isFalse);
  });
}
