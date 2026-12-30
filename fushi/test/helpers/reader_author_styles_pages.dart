import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_head.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';
import 'package:fushi_core/fushi_core.dart';

import 'node_runtime.dart';
import 'reader_engine_js_fixture.dart';

/// `test/reader/reader_author_styles_harness.mjs` 的页面与断言（真 Chrome 里按生产的下发
/// 方式打开一章，读元素的计算样式）。
///
/// 一步：换成 [css]（null = 不换）、等 [mounted] 章挂上、晋升 [promote] 章、给元素加上
/// [classes]（元素 id → class，模拟阅读器点亮高亮，本步核对完摘掉），然后逐项核对
/// [expect]（CSS 属性 → 元素 id → 计算值；`advance` = 文字的实际宽度）。
Map<String, Object?> authorStyleStep(
  String name, {
  String? css,
  int? mounted,
  int? promote,
  Map<String, String>? classes,
  Map<String, Map<String, String>> expect =
      const <String, Map<String, String>>{},
}) => <String, Object?>{
  'name': name,
  'css': ?css,
  'mounted': ?mounted,
  'promote': ?promote,
  'classes': ?classes,
  'expect': expect,
};

/// 三种 view mode 各一份内存设置。
Future<ReaderSettings> authorStyleSettings(ReaderViewMode mode) async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final ReaderSettings settings = ReaderSettings(db);
  await settings.refreshFromDb();
  await settings.setWritingMode('horizontal-tb');
  await settings.setViewMode(mode);
  return settings;
}

/// 一页：[chapters] 的第一章是打开的那章；给了多章时开无缝衔接（只对连续模式有意义）。
Map<String, Object?> authorStylePage({
  required String name,
  required ReaderViewMode mode,
  required List<String> chapters,
  required String css,
  required List<Map<String, Object?>> steps,
}) {
  String url(int i) => 'http://book.test/ch$i.xhtml';
  String served(String chapter) => utf8.decode(
    ReaderResourceSanitizer.buildChapterHtml(
      utf8.encode(chapter),
      mergedImagesHtml: '',
      headStart: ReaderChapterHead.cachedStart,
      headEnd: '<style id="fushi-reader-style">$css</style>',
      contentLanguage: 'ja',
    ).bytes,
  );
  String boot = ReaderEngineBundle.boot(readerEngineFixtureConfig(mode));
  if (chapters.length > 1) {
    const String off =
        '"seamlessChapters":false,"seamlessChapterIndex":-1,'
        '"seamlessChapterOrder":[]';
    expect(boot, contains(off), reason: '夹具 config 的无缝衔接字段变了');
    final String order = jsonEncode(<Map<String, Object?>>[
      for (int i = 0; i < chapters.length; i++)
        <String, Object?>{'index': i, 'url': url(i)},
    ]);
    boot = boot.replaceFirst(
      off,
      '"seamlessChapters":true,"seamlessChapterIndex":0,'
      '"seamlessChapterOrder":$order',
    );
  }
  return <String, Object?>{
    'name': name,
    'html': served(chapters.first).replaceFirst(
      '</head>',
      '<script>${ReaderEngineBundle.source(mode)}</script></head>',
    ),
    'files': <String, String>{
      for (int i = 0; i < chapters.length; i++) url(i): served(chapters[i]),
    },
    'bridge': webViewEventBridgeScript(),
    'boot': boot,
    'steps': steps,
  };
}

/// 跑完全部 [pages] 并断言全绿；没有 node / Chrome 时标跳过。
Future<void> expectAuthorStylePages(List<Map<String, Object?>> pages) async {
  final String? node = resolveNodeExecutable();
  if (node == null) {
    markTestSkipped('node not found on PATH; skipping JS execution');
    return;
  }
  final NodeHarnessResult run = await runNodeHarness(
    node,
    'test/reader/reader_author_styles_harness.mjs',
    <String, Object>{'pages': pages},
    timeout: const Duration(seconds: 75),
  );
  if (run.exitCode == 77) {
    markTestSkipped('Chrome unavailable: ${run.stdout}');
    return;
  }
  expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
  expect(run.stdout, contains('PASS ${pages.length} pages'));
}
