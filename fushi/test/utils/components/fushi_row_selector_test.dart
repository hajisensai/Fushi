import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';

void main() {
  testWidgets('值没变的行不重建；父级重建照常带上新内容', (WidgetTester tester) async {
    final FushiRowSignal signal = FushiRowSignal();
    addTearDown(signal.dispose);
    int current = 1;
    final Map<int, int> builds = <int, int>{};
    Widget list(String label) => Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: <Widget>[
          for (int i = 0; i < 4; i++)
            FushiRowSelector<bool>(
              key: ValueKey<int>(i),
              changes: signal,
              select: () => i == current,
              builder: (BuildContext context, bool on) {
                builds.update(i, (int n) => n + 1, ifAbsent: () => 1);
                return Text('$label$i${on ? '*' : ''}');
              },
            ),
        ],
      ),
    );
    await tester.pumpWidget(list('a'));
    builds.clear();
    current = 2;
    signal.notify();
    await tester.pump();
    expect(builds, <int, int>{1: 1, 2: 1});
    expect(find.text('a2*'), findsOne);
    signal.notify();
    await tester.pump();
    expect(builds, <int, int>{1: 1, 2: 1});
    await tester.pumpWidget(list('b'));
    expect(find.text('b2*'), findsOne);
    expect(find.text('b0'), findsOne);
  });

  testWidgets('挂载登记：换位后仍指向新行，卸载后查不到', (WidgetTester tester) async {
    final FushiMountedRows<String> rows = FushiMountedRows<String>();
    Widget row(int key, String id) => FushiMountedRow<String>(
      key: ValueKey<int>(key),
      rows: rows,
      row: id,
      child: SizedBox(key: ValueKey<String>('$key')),
    );
    await tester.pumpWidget(Column(children: <Widget>[row(1, 'a')]));
    // 同一个 id 换了一个新挂上的行：旧行随后卸载，不能把新行的登记删掉。
    await tester.pumpWidget(Column(children: <Widget>[row(2, 'a')]));
    expect(rows.contextOf('a')?.mounted, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(rows.contextOf('a'), isNull);
  });
}
