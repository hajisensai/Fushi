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

/// 分页模式段落可跨页（拍板 kk19EbWI7h）：此前放不下的段落整段去下一页，字号大时页底空出
/// 很多行，书 / 用户的 CSS 也盖不掉。
///
/// 真 Chrome 跑生产 CSS + 生产引擎，用反馈里的窗口（632×840）和大字号：
/// * 分页（竖排 / 横排 / 竖排对开）：页面填满（页底空行不超过断行规则需要的两行）、
///   段落跨页时每页至少两行、标题不被拆开也不单独留在页底、注音整个在正文框内、插图独占
///   一页；逐页翻的页码、按字符偏移恢复、有声书跟读落点都对得上新的分页。
/// * 书籍 CSS 编辑器写的普通规则（不带 `!important`）能改回整段不拆 / 改行数。
/// * 连续 / VN：不发断页规则，排版与旧规则在场时逐矩形相同，恢复与跟读照常。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  Future<String> cssFor({
    required String writingMode,
    required ReaderViewMode viewMode,
    ReaderPageSpread spread = ReaderPageSpread.single,
    bool prioritizeBookStyles = true,
    bool paginatedLineFlow = false,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode(writingMode);
      await settings.setViewMode(viewMode);
      await settings.setPageSpread(spread);
      await settings.setFontSize(34);
      await settings.setPrioritizeReaderStyles(prioritizeBookStyles);
      return ReaderContentStyles.css(
        settings: settings,
        paginatedLineFlow: paginatedLineFlow,
        fontFaces:
            '@font-face { font-family: "$_fixtureFamily"; '
            'src: url("${_dataUri('test/reader/fixtures/eink_cjk_subset.woff2')}") '
            'format("woff2"); }',
        fontFamily: '"$_fixtureFamily"',
      ).replaceAll(
        ReaderCustomFontCss.resourceUrl(ReaderVerticalPunctuationFont.urlPath),
        _dataUri(ReaderVerticalPunctuationFont.assetKey),
      );
    } finally {
      await db.close();
    }
  }

  test('break rules are paginated-only and yield to plain book CSS', () async {
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final String css = await cssFor(
        writingMode: 'vertical-rl',
        viewMode: mode,
      );
      final bool paginated = mode == ReaderViewMode.paginated;
      expect(
        css.contains(
          ReaderContentStyles.paginatedFlowCss(prioritizeBookStyles: true),
        ),
        paginated,
        reason: mode.storedName,
      );
      expect(css.contains('orphans:'), paginated, reason: mode.storedName);
    }
    expect(
      ReaderContentStyles.paginatedFlowCss(prioritizeBookStyles: true),
      isNot(contains('!important')),
    );
    final String forced = await cssFor(
      writingMode: 'vertical-rl',
      viewMode: ReaderViewMode.paginated,
      prioritizeBookStyles: false,
    );
    expect(forced, contains('orphans: 2 !important;'));
    // 有声书「按行推进」要一行一行地补，不留两行。
    final String lineFlow = await cssFor(
      writingMode: 'vertical-rl',
      viewMode: ReaderViewMode.paginated,
      paginatedLineFlow: true,
    );
    expect(lineFlow, contains('orphans: 1 !important;'));
    expect(lineFlow, isNot(contains('orphans: 2')));
  });

  test(
    'paragraphs fill pages, keep two lines and keep positions in every mode',
    () async {
      final String node = runtime.requireNode();
      final List<Map<String, Object?>> cases = <Map<String, Object?>>[];
      Future<void> add(
        String name, {
        required String writingMode,
        required ReaderViewMode viewMode,
        ReaderPageSpread spread = ReaderPageSpread.single,
        String bookCss = '',
        String expectFlow = 'split',
      }) async {
        // 真 Chrome 跑，CSS 也要取 Blink 平台的那份（宿主是 Mac 时默认会带上 WebKit 规则）。
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          cases.add(<String, Object?>{
            'name': name,
            'css': await cssFor(
              writingMode: writingMode,
              viewMode: viewMode,
              spread: spread,
            ),
            'bookCss': bookCss,
            'viewMode': viewMode.storedName,
            'expectFlow': expectFlow,
            'width': spread == ReaderPageSpread.double ? 1280 : 632,
          });
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }

      for (final String wm in <String>['vertical-rl', 'horizontal-tb']) {
        await add(
          '$wm/paginated',
          writingMode: wm,
          viewMode: ReaderViewMode.paginated,
        );
        await add(
          '$wm/paginated book CSS keeps paragraphs whole',
          writingMode: wm,
          viewMode: ReaderViewMode.paginated,
          bookCss: 'p { break-inside: avoid; }',
          expectFlow: 'whole',
        );
        await add(
          '$wm/continuous',
          writingMode: wm,
          viewMode: ReaderViewMode.continuous,
        );
        await add('$wm/vn', writingMode: wm, viewMode: ReaderViewMode.vn);
      }
      await add(
        'vertical-rl/paginated spread',
        writingMode: 'vertical-rl',
        viewMode: ReaderViewMode.paginated,
        spread: ReaderPageSpread.double,
      );
      await add(
        'horizontal-tb/paginated book CSS asks for three lines',
        writingMode: 'horizontal-tb',
        viewMode: ReaderViewMode.paginated,
        bookCss: 'p { orphans: 3; widows: 3; }',
        expectFlow: 'three',
      );
      final Map<String, Object?> payload = <String, Object?>{
        'cases': cases,
        'engines': <String, String>{
          for (final ReaderViewMode mode in ReaderViewMode.values)
            mode.storedName: readerEngineShellScript(mode),
        },
      };
      // 留一份给本机直接 `node test/reader/paginated_paragraph_split_harness.mjs < 它` 调试。
      File(
        '${Directory.systemTemp.path}/fushi_paragraph_split_payload.json',
      ).writeAsStringSync(jsonEncode(payload));
      final NodeHarnessResult run = await runNodeHarness(
        node,
        'test/reader/paginated_paragraph_split_harness.mjs',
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

String _dataUri(String path) =>
    'data:font/woff2;base64,${base64Encode(File(path).readAsBytesSync())}';

const String _fixtureFamily = 'Fushi Split Fixture CJK';
