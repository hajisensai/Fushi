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

/// 阅读器三种模式下正文不被裁（PR #5431）：真 Chrome 跑生产 CSS + 生产引擎，四边都有
/// 安全区，横排 / 竖排各验一遍（分页另验对开与双栏）。断言见跑手文件头。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  Future<String> cssFor({
    required String writingMode,
    required ReaderViewMode viewMode,
    required ReaderSpreadLayout spread,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode(writingMode);
      await settings.setViewMode(viewMode);
      await settings.setFontSize(26);
      await settings.setLineHeight(1.1);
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
    'no reader mode cuts text at the page edge or the safe area',
    () async {
      final String node = runtime.requireNode();
      final List<Map<String, Object?>> cases = <Map<String, Object?>>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        for (final String wm in <String>['vertical-rl', 'horizontal-tb']) {
          for (final ReaderViewMode mode in ReaderViewMode.values) {
            for (final ReaderSpreadLayout spread in <ReaderSpreadLayout>[
              ReaderSpreadLayout.single,
              if (mode == ReaderViewMode.paginated)
                wm == 'vertical-rl'
                    ? ReaderSpreadLayout.verticalDouble
                    : ReaderSpreadLayout.horizontalDouble,
            ]) {
              final bool single = spread == ReaderSpreadLayout.single;
              cases.add(<String, Object?>{
                'name':
                    '$wm/${mode.storedName}/${single ? 'single' : 'double'}',
                'css': await cssFor(
                  writingMode: wm,
                  viewMode: mode,
                  spread: spread,
                ),
                'viewMode': mode.storedName,
                'width': single ? 700 : 1000,
                'paragraphs': switch (mode) {
                  ReaderViewMode.paginated => 160,
                  ReaderViewMode.continuous => 12,
                  ReaderViewMode.vn => 3,
                },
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
      // 留一份给本机直接 `node test/reader/reader_text_clipping_harness.mjs < 它` 调试。
      File(
        '${Directory.systemTemp.path}/fushi_text_clipping_payload.json',
      ).writeAsStringSync(jsonEncode(payload));
      final NodeHarnessResult run = await runNodeHarness(
        node,
        'test/reader/reader_text_clipping_harness.mjs',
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
