import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_resource_row.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';

import '../browse/browse_shell_harness.dart';

/// 搜索结果行（设计稿 d5 / p4）：宽屏数字各占一列，窄屏并进副行；下载进度与状态写
/// 在行内。三种外观都要排得下。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  DiscoveryResourceRow row({required bool wide, bool downloading = false}) =>
      DiscoveryResourceRow(
        title: '無職転生 ～異世界行ったら本気だす～ 24.epub',
        source: 'Calibre-Web',
        wide: wide,
        sizeText: '36.9 MiB',
        seeders: 86,
        leechers: 3,
        dateText: '2024-03-22',
        status: downloading ? '正在下载 62%' : null,
        showProgress: downloading,
        progress: downloading ? 0.62 : null,
        leading: wide
            ? const DiscoveryResourceLeading(
                cover: null,
                source: 'Calibre-Web',
                shapeIndex: 1,
              )
            : null,
        actions: const <Widget>[SizedBox.square(dimension: 48)],
        onTap: () {},
      );

  for (final BrowseSkin skin in BrowseSkin.values) {
    testWidgets('${skin.name} 宽屏：大小 / 做种 / 日期与表头逐列右对齐', (
      WidgetTester tester,
    ) async {
      await pumpBrowseShell(
        tester,
        Column(
          children: <Widget>[
            const DiscoveryResourceTableHeader(
              columns: DiscoveryResourceColumns(),
            ),
            row(wide: true),
          ],
        ),
        skin: skin,
        size: kBrowseWide,
      );
      expect(tester.takeException(), isNull);
      for (final (String header, String cell) in <(String, String)>[
        (t.discovery_column_size, '36.9 MiB'),
        (t.discovery_column_seeders, '86 / 3'),
        (t.discovery_column_date, '2024-03-22'),
      ]) {
        expect(
          tester.getRect(find.text(header)).right,
          moreOrLessEquals(
            tester.getRect(find.text(cell)).right,
            // 墨水屏的卡片有 1px 描边（画成底色）。
            epsilon: 1,
          ),
          reason: header,
        );
      }
    });

    testWidgets('${skin.name} 窄屏：数字并进副行，进度条写在行内', (WidgetTester tester) async {
      await pumpBrowseShell(
        tester,
        ListView(children: <Widget>[row(wide: false, downloading: true)]),
        skin: skin,
        size: kBrowseNarrow,
      );
      expect(tester.takeException(), isNull);
      final Finder meta = find.textContaining('36.9 MiB');
      expect(meta, findsOneWidget);
      final String text = tester.widget<Text>(meta).textSpan!.toPlainText();
      expect(
        text,
        '36.9 MiB · Calibre-Web · '
        '${t.discovery_seeders_leechers(seeders: 86, leechers: 3)} · '
        '2024-03-22 · 正在下载 62%',
      );
      expect(
        tester
            .widget<FushiLinearProgressIndicator>(
              find.byType(FushiLinearProgressIndicator),
            )
            .value,
        0.62,
      );
      // 标题不截断：卷号常在文件名尾部。
      expect(
        tester.widget<Text>(find.textContaining('24.epub')).overflow,
        isNull,
      );
    });
  }
}
