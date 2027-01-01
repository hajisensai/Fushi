import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_popup_pop_scope.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';

void main() {
  Future<NavigatorState> pumpPage(
    WidgetTester tester,
    ValueNotifier<int> layers, {
    bool sectionVisible = true,
  }) async {
    final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
    Route<void> page(Widget child) =>
        PageRouteBuilder<void>(pageBuilder: (_, _, _) => child);
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        navigatorKey: nav,
        onGenerateRoute: (_) => page(const Text('root', key: Key('root'))),
      ),
    );
    nav.currentState!.push(
      page(
        SectionVisibilityScope(
          visible: sectionVisible,
          child: LookupPopupPopScope(
            popup: layers,
            isOpen: () => layers.value > 0,
            closeTop: () => layers.value--,
            child: const Text('page'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return nav.currentState!;
  }

  testWidgets('返回逐层关弹窗，关完才离开页面', (WidgetTester tester) async {
    final ValueNotifier<int> layers = ValueNotifier<int>(0);
    addTearDown(layers.dispose);
    await pumpPage(tester, layers);
    layers.value = 2;
    await tester.pump();
    for (final int left in <int>[1, 0]) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(layers.value, left);
      expect(find.text('page'), findsOneWidget);
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
  });

  testWidgets('所在分区藏着：不拦返回，也不在背后关弹窗', (WidgetTester tester) async {
    final ValueNotifier<int> layers = ValueNotifier<int>(1);
    addTearDown(layers.dispose);
    await pumpPage(tester, layers, sectionVisible: false);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(layers.value, 1);
    expect(find.text('page'), findsNothing);
  });

  testWidgets('别的部件在 build 途中改弹窗栈：不在 build 阶段标脏', (WidgetTester tester) async {
    final ValueNotifier<int> layers = ValueNotifier<int>(0);
    addTearDown(layers.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          children: <Widget>[
            LookupPopupPopScope(
              popup: layers,
              isOpen: () => layers.value > 0,
              closeTop: () => layers.value--,
              child: const SizedBox(),
            ),
            Builder(
              builder: (_) {
                layers.value = 1;
                return const SizedBox();
              },
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      tester.widget<PopScope<Object?>>(find.byType(PopScope<Object?>)).canPop,
      isFalse,
    );
  });
}
