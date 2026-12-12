import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

import 'headword_browse_native_test.dart' show buildMdx;

/// [FushiDicts.ensureInlinedStylesheetMarkers]：存量 MDX 词典的 styles.css 补写第一行的
/// 「已内联样式表」标记，在真原生库上走 Dart 封送 + 维护命令这段（原生语义——规范化、
/// 排除媒体库里的名字、非简单词典不动——由 ctest `mdx_inlined_stylesheets_marker_test` 钉）。
///
/// fushidicts_ffi 动态库是硬依赖，缺库（或库里没有 `fushidicts_ensure_inlined_stylesheets`
/// 导出）直接失败、不 skip：加载器按 `FUSHI_DICTS_LIB` → 本仓 `native/fushidicts/prebuilt/<平台>/`
/// 的顺序找。
const String _title = 'InlinedCssFixture';
const String _css = '.s{color:#123}\n';
const String _marker = '/* fushi-inlined-stylesheets: ["style.css"] */';

void main() {
  group('styles.css 已内联样式表标记迁移（真原生库）', () {
    // 可空而非 late：缺库时 setUpAll 就失败，tearDownAll 照样会跑。
    Directory? root;
    late String dictDir;

    File stylesOf(String dir) => File('$dir/styles.css');

    setUpAll(() async {
      root = Directory.systemTemp.createTempSync('fushi_inlined_css');
      final String base = root!.path;
      File('$base/style.css').writeAsStringSync(_css);
      final File mdx = File('$base/$_title.mdx')
        ..writeAsBytesSync(
          buildMdx(_title, <(String, String)>[
            ('apple', '<link href="style.css" rel="stylesheet"><b>apple</b>'),
          ]),
        );
      final FushiImportResult imported = await FushiDicts.importDictionary(
        mdx.path,
        '$base/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      dictDir = '$base/out/${imported.title}';
    });

    tearDownAll(() async {
      await FushiDicts.shutdown();
      try {
        root?.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响结论。
      }
    });

    test('新导入带标记；删掉标记的存量被补写，再调不重写', () async {
      expect(stylesOf(dictDir).readAsStringSync(), '$_marker\n$_css');

      // 模拟标记之前导入的存量词典。
      stylesOf(dictDir).writeAsStringSync(_css);

      final InlinedStylesheetsReport first =
          await FushiDicts.ensureInlinedStylesheetMarkers(<String>[
            dictDir,
            '${root!.path}/out/NoSuchDict',
          ]);
      expect(first.results, <String, InlinedStylesheetsOutcome>{
        dictDir: InlinedStylesheetsOutcome.written,
      }, reason: '不存在的目录跳过，不进结果');
      expect(first.written, <String>[dictDir]);
      expect(first.failed, isEmpty);
      expect(first.deferred, isEmpty);
      expect(stylesOf(dictDir).readAsStringSync(), '$_marker\n$_css');

      final InlinedStylesheetsReport second =
          await FushiDicts.ensureInlinedStylesheetMarkers(<String>[dictDir]);
      expect(second.results, <String, InlinedStylesheetsOutcome>{
        dictDir: InlinedStylesheetsOutcome.upToDate,
      });
      expect(stylesOf(dictDir).readAsStringSync(), '$_marker\n$_css');
    });
  });
}
