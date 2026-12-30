import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';

/// 扩展行：一行标题 + 一行说明，紧凑行高；窄行不画预览按钮，点行展开版本 / 站点 / 源。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<void> pumpTile(
    WidgetTester tester, {
    String title = 'Asura Scans',
    double width = 600,
    List<String> details = const <String>[],
    bool? enabled,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: MangaExtensionManagementTile(
                index: 0,
                count: 1,
                title: title,
                subtitle: 'EN · Version 19',
                enabled: enabled,
                onEnabledChanged: enabled == null ? null : (_) {},
                secondaryLabel: 'Preview',
                onSecondary: () {},
                primaryLabel: 'Install',
                onPrimary: () {},
                details: details,
                toggleKey: const ValueKey<String>('row'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  double rowHeight(WidgetTester tester) =>
      tester.getSize(find.byType(FushiFlatRow)).height;

  testWidgets('行高就是设计稿的 70，说明再长也只占一行', (WidgetTester tester) async {
    await pumpTile(tester);
    expect(rowHeight(tester), moreOrLessEquals(70, epsilon: 2));
  });

  testWidgets('点行展开说明，再点收起', (WidgetTester tester) async {
    await pumpTile(tester, details: const <String>['lib 1.6', 'site.example']);
    final double closed = rowHeight(tester);
    expect(find.text('lib 1.6'), findsNothing);
    await tester.tap(find.text('Asura Scans'));
    await tester.pumpAndSettle();
    expect(find.text('lib 1.6'), findsOneWidget);
    expect(rowHeight(tester), greaterThan(closed));
    await tester.tap(find.text('Asura Scans'));
    await tester.pumpAndSettle();
    expect(find.text('lib 1.6'), findsNothing);
    expect(rowHeight(tester), closed);
  });

  testWidgets('窄行只留安装，标题留得出实宽；宽行预览与安装都在行尾', (WidgetTester tester) async {
    await pumpTile(
      tester,
      title: 'A very long extension name that needs room',
      width: 340,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Preview'), findsNothing);
    expect(find.text('Install'), findsOneWidget);
    expect(
      tester.getSize(find.textContaining('A very long')).width,
      greaterThan(140),
    );

    await pumpTile(tester);
    expect(find.text('Preview'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Install')).dx,
      greaterThan(tester.getTopRight(find.text('EN · Version 19')).dx),
    );
  });

  group('mangaSourceMetaLine', () {
    test('跳过空片段，用 · 串成一行', () {
      expect(
        mangaSourceMetaLine(<String?>['EN', null, '  ', 'Version 2', 'x.org']),
        'EN · Version 2 · x.org',
      );
      expect(mangaSourceMetaLine(<String?>[null, '']), '');
    });
  });

  group('mangaSourceHostLabel', () {
    test('去掉 scheme / www / 根路径', () {
      expect(
        mangaSourceHostLabel('https://www.silentquill.net'),
        'silentquill.net',
      );
      expect(mangaSourceHostLabel('https://asurascans.com/'), 'asurascans.com');
      expect(
        mangaSourceHostLabel('https://a.example/manga'),
        'a.example/manga',
      );
    });

    test('不是 URL 的（Aidoku 只有包 id）原样返回', () {
      expect(mangaSourceHostLabel('multi.batcave'), 'multi.batcave');
      expect(mangaSourceHostLabel('  '), '');
    });
  });
  // 2026-10-09 用户口径「18+ 改为 NSFW」：内容警告徽章只显示 i18n 文案，
  // 不再出现写死的「18+」。
  testWidgets('内容警告徽章显示 NSFW，不再是 18+', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        home: const Scaffold(
          body: MangaExtensionManagementTile(
            index: 0,
            count: 1,
            title: 'MyReadingManga',
            contentWarning: true,
          ),
        ),
      ),
    );
    await tester.pump();
    final Finder badge = find.byKey(
      const ValueKey<String>('extension_tile_nsfw_badge'),
    );
    expect(badge, findsOneWidget);
    expect(
      find.descendant(of: badge, matching: find.text(t.extension_nsfw_badge)),
      findsOneWidget,
    );
    expect(t.extension_nsfw_badge, 'NSFW');
    expect(find.text('18+'), findsNothing);
  });
}
