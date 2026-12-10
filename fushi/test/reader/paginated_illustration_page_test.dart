@Tags(<String>['chrome'])
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-6035（反馈 9XCCWWj6qw）：翻页模式的插图页。
///
/// 带插图的小说卷首（封面 / 彩页 / 目录图，「插图并入正文」后排在首个正文章开头）在竖排翻页
/// 里贴在页右缘、左边空一大片，装得下的下一张插图并排挤进同一页，往左翻一页就被一起翻过去。
/// 真 Chrome 跑生产 CSS + 生产分页引擎，竖排单页 / 竖排对开 / 横排单页 / 横排双页逐页翻完
/// 整章，断言每张块级插图都被翻到、独占一页（同一页没有别的插图、没有正文）、在页内两轴
/// 居中，且插图外层 `<p>` / `<div>` 的段距、内边距、边框、尾随 `<br>`（含段距设置）不产生
/// 空白页。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe(needsChrome: true);

  Future<String> cssFor({
    required String writingMode,
    required ReaderViewMode viewMode,
    required ReaderPageSpread spread,
    double paragraphSpacing = 0,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final ReaderSettings settings = ReaderSettings(db);
      await settings.refreshFromDb();
      await settings.setWritingMode(writingMode);
      await settings.setViewMode(viewMode);
      await settings.setPageSpread(spread);
      await settings.setParagraphSpacing(paragraphSpacing);
      return ReaderContentStyles.css(settings: settings);
    } finally {
      await db.close();
    }
  }

  test('only paginated mode turns block illustrations into pages', () async {
    for (final ReaderViewMode mode in ReaderViewMode.values) {
      final String css = await cssFor(
        writingMode: 'vertical-rl',
        viewMode: mode,
        spread: ReaderPageSpread.single,
      );
      expect(
        css.contains(ReaderContentStyles.paginatedIllustrationPageCss),
        mode == ReaderViewMode.paginated,
        reason: mode.storedName,
      );
    }
  });

  test(
    'every block illustration gets its own centred page in all paginated '
    'layouts',
    () async {
      final String node = runtime.requireNode();
      final List<Map<String, String>> cases = <Map<String, String>>[];
      // 段距 > 0 时阅读器给 p 加 `margin-* !important`，强制分页后的外边距按规范保留，
      // 插图外层 p 的段距不清零就会把撑满一页的插图挤出本页（复审补的两种）。
      for (final (String wm, ReaderPageSpread spread, double spacing)
          in <(String, ReaderPageSpread, double)>[
            ('vertical-rl', ReaderPageSpread.single, 0),
            ('vertical-rl', ReaderPageSpread.double, 0),
            ('horizontal-tb', ReaderPageSpread.single, 0),
            ('horizontal-tb', ReaderPageSpread.double, 0),
            ('vertical-rl', ReaderPageSpread.double, 1.5),
            ('horizontal-tb', ReaderPageSpread.single, 1.5),
          ]) {
        cases.add(<String, String>{
          'name': '$wm/${spread.name}/spacing=$spacing',
          'css': await cssFor(
            writingMode: wm,
            viewMode: ReaderViewMode.paginated,
            spread: spread,
            paragraphSpacing: spacing,
          ),
        });
      }
      final NodeHarnessResult run = await runNodeHarness(
        node,
        'test/reader/paginated_illustration_page_harness.mjs',
        <String, Object>{
          'cases': cases,
          'engine': readerEngineShellScript(ReaderViewMode.paginated),
        },
        timeout: const Duration(seconds: 100),
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      expect(run.stdout, contains('PASS 6 paginated layouts'));
    },
    skip: runtime.skipReason,
    timeout: const Timeout(Duration(seconds: 150)),
  );
}
