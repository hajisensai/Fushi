import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/listenable_selector.dart';

/// 数得出还挂着几个监听的通知源。
class _Source extends ChangeNotifier {
  int listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners--;
    super.removeListener(listener);
  }

  void ping() => notifyListeners();
}

void main() {
  testWidgets('值变了才重建；换通知源只留新的那条监听，卸下后一条不留', (WidgetTester tester) async {
    final _Source a = _Source();
    final _Source b = _Source();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    String title = 'one';
    int builds = 0;
    Widget host(Listenable source) => Directionality(
      textDirection: TextDirection.ltr,
      child: ListenableSelector<String>(
        listenable: source,
        select: () => title,
        builder: (BuildContext context, String value) {
          builds++;
          return Text(value);
        },
      ),
    );

    await tester.pumpWidget(host(a));
    expect((a.listeners, builds), (1, 1));
    a.ping();
    await tester.pump();
    expect(builds, 1);
    title = 'two';
    a.ping();
    await tester.pump();
    expect(find.text('two'), findsOneWidget);
    expect(builds, 2);

    await tester.pumpWidget(host(b));
    expect((a.listeners, b.listeners), (0, 1));
    title = 'three';
    b.ping();
    await tester.pump();
    expect(find.text('three'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(b.listeners, 0);
  });
}
