import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/browse_page.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';

/// 浏览页二级页面（`_BrowseSwipeSections`）：切换控件在页头二级一排（2026-12-25
/// 重设计），正文里不再有标签条；选中值的真相在宿主；越过首 / 末段接力一次。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  Future<void> pump(
    WidgetTester tester, {
    required List<String> values,
    required String selected,
    ValueChanged<String>? onChanged,
    ValueChanged<int>? onEdge,
    bool onScreen = true,
  }) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: TickerMode(
              enabled: onScreen,
              child: debugBrowseSwipeSections<String>(
                values: values,
                selected: selected,
                onChanged: onChanged,
                onEdgeOverscroll: onEdge,
                pageBuilder: (String value) =>
                    Center(child: Text('page $value')),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('正文不画标签条，页面从顶边开始', (WidgetTester tester) async {
    await pump(tester, values: <String>['视频', '漫画'], selected: '视频');
    expect(find.byType(LibrarySectionTabs<String>), findsNothing);
    expect(find.text('page 视频'), findsOneWidget);
    expect(tester.getTopLeft(find.byType(TabBarView)).dy, 0);
  });

  testWidgets('宿主换选中段：在屏上滑过去，不在屏上直接到位', (WidgetTester tester) async {
    const List<String> values = <String>['视频', '漫画', '书'];
    await pump(tester, values: values, selected: '视频');
    await pump(tester, values: values, selected: '漫画');
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('page 视频'), findsOneWidget, reason: '还在滑动途中');
    await tester.pumpAndSettle();
    expect(find.text('page 漫画'), findsOneWidget);

    // 别的页签改了共享的内容域：本页的 ticker 关着，不能停在半路。
    await pump(tester, values: values, selected: '书', onScreen: false);
    await tester.pump();
    await tester.pump();
    expect(
      tester.getTopLeft(find.byType(TabBarView)).dx,
      tester
          .getTopLeft(
            find
                .ancestor(
                  of: find.text('page 书'),
                  matching: find.byType(Center),
                )
                .first,
          )
          .dx,
    );
  });

  testWidgets('横滑换段回调宿主；越过末段累计够了只接力一次', (WidgetTester tester) async {
    final List<String> changed = <String>[];
    final List<int> edges = <int>[];
    await pump(
      tester,
      values: <String>['视频', '漫画'],
      selected: '漫画',
      onChanged: changed.add,
      onEdge: edges.add,
    );
    await tester.drag(find.byType(TabBarView), const Offset(-30, 0));
    await tester.pumpAndSettle();
    expect(edges, isEmpty, reason: '轻微误拖不接力');
    await tester.timedDrag(
      find.byType(TabBarView),
      const Offset(-300, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pumpAndSettle();
    expect(edges, <int>[1]);
    expect(changed, isEmpty);
    await tester.drag(find.byType(TabBarView), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(changed, <String>['视频']);
  });
}
