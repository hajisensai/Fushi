@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_vertical_punctuation_font.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

/// 侧板开合让正文变窄 / 变宽时阅读位置不漂移：真 Chrome 跑生产 CSS + 生产引擎，三种
/// view mode × 横竖排（分页另验竖排双页）。断言见跑手文件头。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  Future<String> cssFor({
    required String writingMode,
    required ReaderViewMode viewMode,
    required ReaderSpreadLayout spread,
    required double fontSize,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode(writingMode);
      await settings.setViewMode(viewMode);
      await settings.setFontSize(fontSize);
      // 与跑手里 config 的页边距一致。
      await settings.setMarginTop(4);
      await settings.setMarginBottom(4);
      await settings.setMarginLeft(5);
      await settings.setMarginRight(5);
      // 引擎等字体加载完才恢复位置；字体文件只有 app 的资源服务器有，这里换成 data URI。
      return ReaderContentStyles.css(
        settings: settings,
        spreadLayout: spread,
      ).replaceAll(
        ReaderCustomFontCss.resourceUrl(ReaderVerticalPunctuationFont.urlPath),
        'data:font/woff2;base64,'
        '${base64Encode(File(ReaderVerticalPunctuationFont.assetKey).readAsBytesSync())}',
      );
    } finally {
      await db.close();
    }
  }

  test(
    'narrowing the text area and widening it again never moves the reading position',
    () async {
      final String node = runtime.requireNode();
      final List<Map<String, Object?>> cases = <Map<String, Object?>>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        for (final String wm in <String>['vertical-rl', 'horizontal-tb']) {
          for (final ReaderViewMode mode in ReaderViewMode.values) {
            for (final ReaderSpreadLayout spread in <ReaderSpreadLayout>[
              ReaderSpreadLayout.single,
              if (mode == ReaderViewMode.paginated && wm == 'vertical-rl')
                ReaderSpreadLayout.verticalDouble,
            ]) {
              Future<String> css(double fontSize) => cssFor(
                writingMode: wm,
                viewMode: mode,
                spread: spread,
                fontSize: fontSize,
              );
              cases.add(<String, Object?>{
                'name':
                    '$wm/${mode.storedName}/'
                    '${spread == ReaderSpreadLayout.single ? 'single' : 'double'}',
                'css': await css(26),
                'bigCss': await css(36),
                'viewMode': mode.storedName,
                'turns': 7,
                'paragraphs': mode == ReaderViewMode.vn ? 24 : 220,
              });
            }
          }
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      final Map<String, Object?> payload = <String, Object?>{
        'cases': cases,
        'margins': readerEngineMarkedSection('install', 'READER_MARGINS'),
        'engines': <String, String>{
          for (final ReaderViewMode mode in ReaderViewMode.values)
            mode.storedName: readerEngineShellScript(mode),
        },
      };
      // 留一份给本机直接 `node test/reader/reader_viewport_inset_harness.mjs < 它` 调试。
      File(
        '${Directory.systemTemp.path}/fushi_viewport_inset_payload.json',
      ).writeAsStringSync(jsonEncode(payload));
      final NodeHarnessResult run = await runNodeHarness(
        node,
        'test/reader/reader_viewport_inset_harness.mjs',
        payload,
        timeout: const Duration(seconds: 200),
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      expect(run.stdout, contains('PASS ${cases.length} layouts'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 260)),
  );
}
