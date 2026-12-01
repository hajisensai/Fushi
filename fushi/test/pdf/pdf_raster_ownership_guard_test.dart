// PDF 栅格化收口守卫（架构审计 pdf-raster-dart-ui-app-only）。
//
// 根因：PDF 页图的渲染 + 编码曾散在 app 里（`PdfEngine.renderPagePng` 用 dart:ui 在 UI
// isolate 上逐页编 PNG、`book_format_rebuild` 再各写一份），无头服务端因此「没有 PDF 引擎」。
// 现在 PDF 引擎整体在 `packages/fushi_engine/lib/pdf/`（pdfrx_engine），宿主只经 `pdfium`
// 钩子提供 PDFium 初始化；渲染出的 BGRA 像素一律在后台 isolate 里交给 Rust
// （`FushiComputeImage.bgraEncode`）编码。本守卫把这条收口钉死：
//   ① 拿到 `PdfImage`（PdfPage.render 的产物）的只有 pdf_raster.dart；
//   ② dart:ui 版的 PDF 编码（renderPagePng / bgraToPng）不再出现；
//   ③ pdf_raster.dart 的编码走 bgraEncode 且在 Isolate.run 里。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

const String kRasterOwner = '../packages/fushi_engine/lib/pdf/pdf_raster.dart';

List<File> _dartSources() =>
    <Directory>[
          Directory('lib'),
          ...Directory('../packages').listSync().whereType<Directory>().map(
            (Directory d) => Directory('${d.path}/lib'),
          ),
        ]
        .where((Directory d) => d.existsSync())
        .expand((Directory d) => d.listSync(recursive: true))
        .whereType<File>()
        .where(
          (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
        )
        .toList(growable: false);

String _norm(String path) => path.replaceAll('\\', '/');

void main() {
  test('只有 pdf_raster.dart 拿 PdfPage.render 的像素', () {
    final List<String> offenders = <String>[
      for (final File f in _dartSources())
        if (_norm(f.path) != kRasterOwner &&
            RegExp(
              r'\bPdfImage\b',
            ).hasMatch(maskComments(f.readAsStringSync())))
          _norm(f.path),
    ];
    expect(
      offenders,
      isEmpty,
      reason: 'PDF 页渲染只经引擎 renderPdfPage / rasterizeDocumentToJpegs，别处不另写一份',
    );
  });

  test('dart:ui 版的 PDF 编码不再出现', () {
    final List<String> offenders = <String>[
      for (final File f in _dartSources())
        if (RegExp(
          r'\brenderPagePng\b|\bbgraToPng\b',
        ).hasMatch(maskComments(f.readAsStringSync())))
          _norm(f.path),
    ];
    expect(offenders, isEmpty);
  });

  test('pdf_raster.dart 在后台 isolate 里交 Rust 编码', () {
    final String src = maskComments(File(kRasterOwner).readAsStringSync());
    expect(src.contains('bgraEncode('), isTrue);
    expect(src.contains('Isolate.run'), isTrue);
    expect(src.contains("package:flutter"), isFalse);
    expect(src.contains("dart:ui"), isFalse);
  });
}
