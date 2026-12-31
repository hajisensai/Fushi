import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  int calls = 0;

  Widget host(FushiLoadMoreStatus status, {bool showButton = true}) =>
      TranslationProvider(
        child: MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: FushiLoadMoreFooter(
                status: status,
                showButton: showButton,
                failedText: '没拿到',
                endText: '没有更多了',
                onLoadMore: () => calls++,
              ),
            ),
          ),
        ),
      );
  final Finder spinner = find.byType(FushiCircularProgressIndicator);

  setUp(() => calls = 0);

  testWidgets('四种状态一样高，按钮与重试都续页', (WidgetTester tester) async {
    final Set<double> heights = <double>{};
    for (final FushiLoadMoreStatus status in FushiLoadMoreStatus.values) {
      await tester.pumpWidget(host(status));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      heights.add(tester.getSize(find.byType(FushiLoadMoreFooter)).height);
      if (status == FushiLoadMoreStatus.idle) {
        await tester.tap(find.text(t.discovery_load_more));
      }
      if (status == FushiLoadMoreStatus.failed) {
        expect(find.text('没拿到'), findsOneWidget);
        await tester.tap(find.text(t.retry));
      }
    }
    expect(heights, hasLength(1));
    expect(calls, 2);
    expect(find.text('没有更多了'), findsOneWidget);
  });

  testWidgets('点过按钮马上转圈，出现后至少停 500ms', (WidgetTester tester) async {
    await tester.pumpWidget(host(FushiLoadMoreStatus.idle));
    await tester.pumpWidget(host(FushiLoadMoreStatus.loading));
    expect(spinner, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(host(FushiLoadMoreStatus.idle));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text(t.discovery_load_more), findsNothing);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(t.discovery_load_more), findsOneWidget);
    expect(spinner, findsNothing);
  });

  testWidgets('没有按钮时等 300ms 才转圈，很快就好的不转', (WidgetTester tester) async {
    await tester.pumpWidget(host(FushiLoadMoreStatus.idle, showButton: false));
    await tester.pumpWidget(
      host(FushiLoadMoreStatus.loading, showButton: false),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(spinner, findsNothing);
    await tester.pumpWidget(host(FushiLoadMoreStatus.idle, showButton: false));
    await tester.pump(const Duration(seconds: 1));
    expect(spinner, findsNothing);
    await tester.pumpWidget(
      host(FushiLoadMoreStatus.loading, showButton: false),
    );
    await tester.pump(const Duration(milliseconds: 310));
    expect(spinner, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('退场中的按钮点不到', (WidgetTester tester) async {
    await tester.pumpWidget(host(FushiLoadMoreStatus.idle));
    final Offset at = tester.getCenter(find.text(t.discovery_load_more));
    await tester.pumpWidget(host(FushiLoadMoreStatus.loading));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tapAt(at);
    expect(calls, 0);
    await tester.pumpWidget(const SizedBox());
  });
}
