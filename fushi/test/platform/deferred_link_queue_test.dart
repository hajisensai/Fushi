import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/deferred_link_queue.dart';
import 'package:material_ui/material_ui.dart';

/// 外部链接冷启动排队的共用实现（快捷方式 / 小组件 / 排行榜 / 年度总结都用它）。
/// 各类链接的「就绪前只留最后一条 / 宿主卸载即丢弃」由各自的测试覆盖，这里钉
/// [DeferredLinkQueue.exclusive] 的单飞语义。
void main() {
  testWidgets('exclusive：上一条没跑完不并发，跑完只落等待期间的最后一条', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    final List<int> ran = <int>[];
    final List<Completer<void>> inFlight = <Completer<void>>[];
    final DeferredLinkQueue<int> queue = DeferredLinkQueue<int>(
      isActive: () => true,
      exclusive: true,
      run: (int link) {
        ran.add(link);
        final Completer<void> done = Completer<void>();
        inFlight.add(done);
        return done.future;
      },
    );

    queue.enqueue(1, ready: true);
    await tester.pump();
    expect(ran, <int>[1]);

    queue.enqueue(2, ready: true);
    queue.enqueue(3, ready: true);
    await tester.pump();
    expect(ran, <int>[1], reason: '第一条还在跑：不并发跑第二条');
    expect(queue.pending, 3);

    inFlight.single.complete();
    await tester.pump();
    await tester.pump();
    expect(ran, <int>[1, 3], reason: '跑完再落等待期间的最新一条');
    expect(queue.pending, isNull);
  });

  testWidgets('非 exclusive：每条到达都在下一帧落地，不等上一条', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    final List<int> ran = <int>[];
    final DeferredLinkQueue<int> queue = DeferredLinkQueue<int>(
      isActive: () => true,
      run: (int link) {
        ran.add(link);
        return Completer<void>().future;
      },
    );

    queue.enqueue(1, ready: true);
    await tester.pump();
    queue.enqueue(2, ready: true);
    await tester.pump();
    expect(ran, <int>[1, 2]);
  });
}
