import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/utils/components/fushi_expandable_text.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';

import '../../pages/browse/browse_shell_harness.dart';

/// 三域作品详情页共用的条目区与右栏区块。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  const Key asideKey = ValueKey<String>('aside');

  Future<GlobalKey<WorkItemListState>> pumpPage(
    WidgetTester tester, {
    required Size size,
    int count = 1000,
    int current = -1,
    bool expanded = false,
    bool aside = true,
    BrowseSkin skin = BrowseSkin.fushi,
  }) async {
    final GlobalKey<WorkItemListState> list = GlobalKey<WorkItemListState>();
    await pumpBrowseShell(
      tester,
      FushiEntranceScope(
        child: BookDetailLayout(
          title: 'Work',
          cover: const SizedBox.expand(),
          coverImage: null,
          primaryAction: const SizedBox(height: 48),
          actions: const <MediaDetailMenuItem>[],
          sections: <Widget>[
            WorkItemList(
              key: list,
              kind: WorkItemKind.novel,
              itemCount: count,
              currentIndex: current,
              expanded: expanded,
              itemKey: (int i) => 'row_$i',
              itemBuilder: (BuildContext context, int i) => WorkItemRow(
                number: '${i + 1}',
                title: 'Chapter ${i + 1}',
                // 行高不一：估位不能假设等高。
                details: <String>[if (i % 3 == 0) 'Fixture scans'],
                current: i == current,
              ),
            ),
          ],
          aside: <Widget>[
            if (aside)
              const WorkDetailFacts(
                key: asideKey,
                facts: <(String, String)>[('Source', 'Fixture')],
              ),
          ],
        ),
      ),
      skin: skin,
      size: size,
    );
    return list;
  }

  int builtRows() =>
      find.byType(WorkItemRow, skipOffstage: false).evaluate().length;
  final Finder toggle = find.byKey(
    const ValueKey<String>('work-items-toggle'),
    skipOffstage: false,
  );

  testWidgets('宽窗三栏：上千章只建视口附近的行，资料在旁边一屏可见，列表不收', (WidgetTester tester) async {
    await pumpPage(tester, size: const Size(1440, 900));
    expect(builtRows(), inInclusiveRange(5, 60));
    expect(toggle, findsNothing);
    expect(find.text('Fixture').hitTestable(), findsOneWidget);
  });

  testWidgets('宽窗三栏：读到的不在头一段时从它附近摆起，「全部」整份展开', (WidgetTester tester) async {
    await pumpPage(tester, size: const Size(1440, 900), current: 500);
    expect(find.text('Chapter 501').hitTestable(), findsOneWidget);
    expect(builtRows(), kWorkItemsCollapsedCount);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Chapter 1', skipOffstage: false), findsOneWidget);
    expect(builtRows(), lessThan(100));
    // 读到的就在头一段：整份摆出来，不收。
    await tester.pumpWidget(const SizedBox());
    await pumpPage(tester, size: const Size(1440, 900), current: 5);
    expect(toggle, findsNothing);
  });

  testWidgets('跳到还没建出来的一章：滚进视口（行高不一也能到）', (WidgetTester tester) async {
    final GlobalKey<WorkItemListState> list = await pumpPage(
      tester,
      size: const Size(1440, 900),
    );
    expect(find.text('Chapter 963', skipOffstage: false), findsNothing);
    list.currentState!.jumpTo(962);
    await tester.pumpAndSettle();
    expect(find.text('Chapter 963').hitTestable(), findsOneWidget);
    list.currentState!.jumpTo(999);
    await tester.pumpAndSettle();
    expect(find.text('Chapter 1000').hitTestable(), findsOneWidget);
    list.currentState!.jumpTo(4);
    await tester.pumpAndSettle();
    expect(find.text('Chapter 5').hitTestable(), findsOneWidget);
  });

  for (final Size size in <Size>[const Size(390, 844), const Size(1000, 800)]) {
    testWidgets('右栏叠在下面（宽 ${size.width}）：只摆当前章附近一段，「全部」就地展开', (
      WidgetTester tester,
    ) async {
      final GlobalKey<WorkItemListState> list = await pumpPage(
        tester,
        size: size,
        current: 500,
      );
      expect(builtRows(), kWorkItemsCollapsedCount);
      expect(find.text('Chapter 499', skipOffstage: false), findsOneWidget);
      expect(find.text('Chapter 501', skipOffstage: false), findsOneWidget);
      expect(
        find.descendant(
          of: toggle,
          matching: find.text(
            t.online_work_show_all_novel(n: 1000),
            skipOffstage: false,
          ),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
      // 跳到收起段外面的一章：自己展开再滚过去，仍然懒建。
      list.currentState!.jumpTo(999);
      await tester.pumpAndSettle();
      expect(find.text('Chapter 1000').hitTestable(), findsOneWidget);
      expect(builtRows(), lessThan(100));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(builtRows(), kWorkItemsCollapsedCount);
    });
  }

  testWidgets('多选（expanded）与没有右栏时不收', (WidgetTester tester) async {
    await pumpPage(tester, size: const Size(390, 844), expanded: true);
    expect(toggle, findsNothing);
    expect(find.text('Chapter 1', skipOffstage: false), findsOneWidget);
    await pumpPage(tester, size: const Size(390, 844), aside: false);
    expect(toggle, findsNothing);
  });

  for (final BrowseSkin skin in BrowseSkin.values) {
    testWidgets('章节行：宽处状态在行尾，窄处挪到标题下面（${skin.name}）', (
      WidgetTester tester,
    ) async {
      Future<void> pump(Size size) => pumpBrowseShell(
        tester,
        ListView(
          children: <Widget>[
            WorkItemRow(
              number: '7',
              title: 'Chapter title',
              status: 'Read',
              completed: true,
              download: WorkItemDownload(tooltip: 'Download', onPressed: () {}),
              onTap: () {},
            ),
          ],
        ),
        skin: skin,
        size: size,
      );
      await pump(const Size(900, 600));
      expect(
        tester.getTopLeft(find.text('Read')).dx,
        greaterThan(tester.getTopRight(find.text('Chapter title')).dx),
      );
      await pump(const Size(360, 600));
      expect(
        tester.getTopLeft(find.text('Read')).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.text('Chapter title')).dy,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('条目行：右键走上下文菜单绑定，不抢普通点击', (WidgetTester tester) async {
    int menus = 0;
    int taps = 0;
    await pumpBrowseShell(
      tester,
      ListView(
        children: <Widget>[
          WorkItemRow(
            title: 'Chapter title',
            onTap: () => taps++,
            onSecondaryTap: () => menus++,
          ),
        ],
      ),
      skin: BrowseSkin.fushi,
      size: const Size(900, 600),
    );
    await tester.tap(find.text('Chapter title'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(menus, 1);
    expect(taps, 0);
    await tester.tap(find.text('Chapter title'));
    await tester.pumpAndSettle();
    expect(menus, 1);
    expect(taps, 1);
  });

  testWidgets('下载范围：数量相同的项只留一个，按钮写明数量并交出选中的那批', (WidgetTester tester) async {
    final List<List<int>> requested = <List<int>>[];
    Future<void> pump({required int unread, required int next}) async {
      await pumpBrowseShell(
        tester,
        ListView(
          children: <Widget>[
            WorkDownloadRangeSection<int>(
              kind: WorkItemKind.novel,
              initialId: 'unread',
              onDownload: requested.add,
              ranges: <WorkDownloadRange<int>>[
                WorkDownloadRange<int>(
                  id: 'all',
                  label: 'All',
                  items: List<int>.generate(10, (int i) => i),
                ),
                WorkDownloadRange<int>(
                  id: 'unread',
                  label: 'Unread',
                  items: List<int>.generate(unread, (int i) => 10 - unread + i),
                ),
                WorkDownloadRange<int>(
                  id: 'next',
                  label: 'Next',
                  items: List<int>.generate(next, (int i) => 10 - unread + i),
                ),
              ],
            ),
          ],
        ),
        skin: BrowseSkin.fushi,
        size: const Size(400, 600),
      );
    }

    final Finder start = find.byKey(
      const ValueKey<String>('work-download-range-start'),
    );
    await pump(unread: 7, next: 5);
    expect(find.text(t.online_work_download_novel(n: 7)), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('work-download-range-next')),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.online_work_download_novel(n: 5)), findsOneWidget);
    await tester.tap(start);
    expect(requested.single, <int>[3, 4, 5, 6, 7]);

    // 剩下的不足 N 章：「接下来」与「没读过的」是同一批，只留一项；选中落回第一项。
    await pump(unread: 4, next: 4);
    expect(find.text('Next'), findsNothing);
    expect(find.text(t.online_work_download_novel(n: 10)), findsOneWidget);

    // 全读完：只剩「全部」，不摆只有一项的选择。
    await pump(unread: 0, next: 0);
    expect(find.text('All'), findsNothing);
    expect(find.text(t.online_work_download_novel(n: 10)), findsOneWidget);
  });

  testWidgets('简介展开 / 收起在关掉动效（墨水屏）时不在布局里弄脏自己', (WidgetTester tester) async {
    await pumpBrowseShell(
      tester,
      ListView(
        children: <Widget>[MediaDetailSynopsis(text: 'A long synopsis. ' * 80)],
      ),
      skin: BrowseSkin.eink,
      size: const Size(400, 900),
    );
    final Finder toggle = find.byKey(
      const ValueKey<String>('media-detail-synopsis-toggle'),
    );
    // 正文始终按全长排好，展开露出多少看组件自己的高度。
    final Finder text = find.byType(FushiExpandableText);
    final double collapsed = tester.getSize(text).height;
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(text).height, greaterThan(collapsed));
  });

  test('续读文案：有序号写第几条，没有序号带名字，没开始只写开始', () {
    expect(
      workResumeLabel(
        WorkItemKind.manga,
        started: true,
        itemLabel: 'Extra',
        at: '49',
      ),
      t.online_work_continue_manga(n: '49'),
    );
    expect(
      workResumeLabel(WorkItemKind.manga, started: true, itemLabel: 'Extra'),
      '${t.book_continue_reading} · Extra',
    );
    expect(
      workResumeLabel(
        WorkItemKind.video,
        started: false,
        itemLabel: 'Episode 1',
        at: '1',
      ),
      t.media_detail_start_watching,
    );
  });

  test('序号与类型拆分', () {
    expect(workItemNumber(12), '12');
    expect(workItemNumber(12.5), '12.5');
    expect(workItemNumber(-1), isNull);
    expect(splitOnlineWorkGenres('A, B、C，'), <String>['A', 'B', 'C']);
    expect(splitOnlineWorkGenres(null), isEmpty);
  });
}
