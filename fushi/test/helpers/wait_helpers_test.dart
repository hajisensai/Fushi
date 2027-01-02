import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'listenable_wait.dart';
import 'pending_wait.dart';
import 'pump_real_until.dart';
import 'pump_until_state.dart';
import 'real_until.dart';

/// 等待 helper 的契约：条件成立就返回；等不到时按 `what` 报出是哪个条件没满足，
/// 不挂到测试框架的默认超时。
void main() {
  test('untilListenable：信号到来且条件成立即返回', () async {
    final _Probe n = _Probe();
    addTearDown(n.dispose);
    Future<void>.delayed(Duration.zero, () => n.value = 3);
    await untilListenable(n, () => n.value == 3, what: 'n 变成 3');
    expect(n.listened, isFalse, reason: '返回后要摘掉监听');
  });

  test('untilListenable：信号源漏并时按 what 报失败，不挂到默认超时', () async {
    final _Probe watched = _Probe();
    addTearDown(watched.dispose);
    bool other = false;
    // 条件读的是 other，但 signal 只并了 watched：other 变了也不会重判。
    Future<void>.delayed(Duration.zero, () => other = true);
    await expectLater(
      untilListenable(
        watched,
        () => other,
        what: '另一个状态源变 true',
        timeout: const Duration(milliseconds: 50),
      ),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          allOf(contains('另一个状态源变 true'), contains('signal')),
        ),
      ),
    );
    expect(watched.listened, isFalse);
  });

  test('untilReal / untilRealAsync：成立即返回，等不到按 what 报失败', () async {
    bool flag = false;
    Future<void>.delayed(const Duration(milliseconds: 10), () => flag = true);
    await untilReal(() => flag, what: 'flag 置位');
    int calls = 0;
    await untilRealAsync(() async => ++calls >= 3, what: '第三次判定');
    expect(calls, 3);
    await expectLater(
      untilReal(
        () => false,
        what: '永不成立的条件',
        timeout: const Duration(milliseconds: 30),
      ),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          contains('永不成立的条件'),
        ),
      ),
    );
  });

  // 机器速度不是断言：用例自己声明了更长的超时，helper 不能用自己的默认值提前判死。
  test('untilReal / untilRealAsync：普通 test() 里不传 timeout 就没有自己的总时限', () async {
    _shortenWidgetTimeout();
    bool flag = false;
    Timer(const Duration(milliseconds: 300), () => flag = true);
    await untilReal(() => flag, what: '比 testWidgets 默认时限更晚才成立的条件');
    final Stopwatch sw = Stopwatch()..start();
    await untilRealAsync(
      () async => sw.elapsed >= const Duration(milliseconds: 300),
      what: '同上（异步判据）',
    );
  });

  testWidgets('untilReal：testWidgets 里不传 timeout 就按默认总时限失败', (
    WidgetTester tester,
  ) async {
    _shortenWidgetTimeout();
    Object? error;
    await tester.runAsync(() async {
      try {
        await untilReal(() => false, what: '没传时限的永假条件', state: () => '现场快照');
      } on TestFailure catch (e) {
        error = e;
      }
    });
    expect(
      (error! as TestFailure).message,
      allOf(contains('没传时限的永假条件'), contains('现场快照')),
    );
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('PendingWait：默认没有自己的时限；测试结束仍没等到时按 what 报失败并放弃', () async {
    FutureOr<void> Function()? end;
    final PendingWait wait = PendingWait(
      '永不成立的条件',
      onTestEnd: (FutureOr<void> Function() cb) => end = cb,
    );
    wait.checkTimeout(); // 没给 timeout：永远不因墙钟判失败
    expect(wait.abandoned, isFalse);
    expect(
      () => end!(),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          contains('永不成立的条件'),
        ),
      ),
    );
    expect(wait.abandoned, isTrue);
    await wait.whenAbandoned;
  });

  test('PendingWait：条件成立（settle）后，测试收尾不再报错', () async {
    FutureOr<void> Function()? end;
    PendingWait(
      '已成立的条件',
      onTestEnd: (FutureOr<void> Function() cb) => end = cb,
    ).settle();
    await end!();
  });

  test('untilRealAsync：条件永不成立或判定自身卡死时在总时限内快速失败并打印等待描述、耗时与轮数', () async {
    await expectLater(
      untilRealAsync(
        () async => false,
        what: '永不满足的异步条件',
        timeout: const Duration(milliseconds: 50),
        interval: const Duration(milliseconds: 10),
      ),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          allOf(contains('永不满足的异步条件'), contains('ms'), contains('轮')),
        ),
      ),
    );

    final Stopwatch sw = Stopwatch()..start();
    await expectLater(
      untilRealAsync(
        () => Completer<bool>().future,
        what: '判定回调自身卡死',
        timeout: const Duration(milliseconds: 60),
      ),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          allOf(contains('判定回调自身卡死'), contains('ms')),
        ),
      ),
    );
    expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
  }, timeout: const Timeout(Duration(seconds: 3)));

  testWidgets('untilRealAsync：runAsync 内真实异步推进并刷新控件树后收敛', (
    WidgetTester tester,
  ) async {
    final ValueNotifier<String> label = ValueNotifier<String>('loading');
    addTearDown(label.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ValueListenableBuilder<String>(
          valueListenable: label,
          builder: (BuildContext context, String text, Widget? child) =>
              Text(text),
        ),
      ),
    );
    expect(find.text('loading'), findsOneWidget);

    await tester.runAsync(() async {
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 30),
          () => label.value = 'real-async-ready',
        ),
      );
      await untilRealAsync(
        () async {
          await tester.pump();
          return find.text('real-async-ready').evaluate().isNotEmpty;
        },
        what: '真实异步结果上屏',
        timeout: const Duration(seconds: 2),
      );
    });
    expect(find.text('real-async-ready'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 5)));

  testWidgets('untilRealAsync：runAsync 内空转 pump 时被测代码的假时钟 Timer 仍能触发收敛', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: _FakeTimerReadyWidget(delay: Duration(milliseconds: 60)),
      ),
    );
    expect(find.text('waiting'), findsOneWidget);

    await tester.runAsync(() async {
      await untilRealAsync(
        () async {
          await tester.pump();
          return find.text('timer-fired').evaluate().isNotEmpty;
        },
        what: '假时钟定时器触发后上屏',
        timeout: const Duration(milliseconds: 500),
        interval: const Duration(milliseconds: 10),
      );
    });
    expect(find.text('timer-fired'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 5)));

  testWidgets('pumpUntilFound：runAsync 内默认步长下假时钟 Timer 触发后仍能收敛', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: _FakeTimerReadyWidget(delay: Duration(milliseconds: 60)),
      ),
    );
    expect(find.text('waiting'), findsOneWidget);

    await tester.runAsync(() async {
      await pumpUntilFound(tester, find.text('timer-fired'));
    });
    expect(find.text('timer-fired'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 5)));

  testWidgets(
    'untilRealAsync：runAsync 内混用假时钟 Timer 但条件永不成立时按总时限退出，不毒害后续 runAsync',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: _FakeTimerReadyWidget(delay: Duration(seconds: 5)),
        ),
      );

      TestFailure? failure;
      await tester.runAsync(() async {
        try {
          await untilRealAsync(
            () async {
              await tester.pump();
              return find.text('timer-fired').evaluate().isNotEmpty;
            },
            what: '混用假时钟但永不成立',
            timeout: const Duration(milliseconds: 80),
            interval: const Duration(milliseconds: 10),
          );
        } on TestFailure catch (e) {
          failure = e;
        }
      });
      expect(failure, isNotNull);
      expect(
        failure!.message,
        allOf(contains('混用假时钟但永不成立'), contains('ms'), contains('轮')),
      );

      final int? probe = await tester.runAsync<int>(() async => 42);
      expect(probe, 42);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    timeout: const Timeout(Duration(seconds: 5)),
  );

  testWidgets('untilRealAsync：调用方回调已显式 pump 非零步长时不重复叠加假时钟', (
    WidgetTester tester,
  ) async {
    final DateTime start = tester.binding.clock.now();
    int calls = 0;
    await tester.runAsync(() async {
      await untilRealAsync(
        () async {
          calls++;
          await tester.pump(const Duration(milliseconds: 50));
          return calls >= 3;
        },
        what: '显式步长跑满 3 轮',
        interval: const Duration(milliseconds: 10),
      );
    });
    expect(calls, 3);
    expect(
      tester.binding.clock.now().difference(start),
      const Duration(milliseconds: 150),
    );
  }, timeout: const Timeout(Duration(seconds: 5)));

  testWidgets('pumpRealUntil：条件永不成立时按真实墙钟总时限退出并打印等待描述、耗时与轮数', (
    WidgetTester tester,
  ) async {
    expect(kDefaultRealWaitTimeout, greaterThan(Duration.zero));
    expect(kDefaultRealWaitTimeout, lessThan(const Duration(minutes: 10)));
    await expectLater(
      pumpRealUntil(
        tester,
        () => false,
        what: 'pumpRealUntil 永不成立',
        timeout: const Duration(milliseconds: 60),
        realStep: const Duration(milliseconds: 10),
      ),
      throwsA(
        isA<TestFailure>().having(
          (TestFailure f) => f.message,
          'message',
          allOf(contains('pumpRealUntil 永不成立'), contains('ms'), contains('轮')),
        ),
      ),
    );
  }, timeout: const Timeout(Duration(seconds: 5)));
}

/// 把 `testWidgets` 里的默认总时限改到毫秒级，用例结束还原。
void _shortenWidgetTimeout() {
  final Duration before = debugWidgetRealWaitTimeout;
  debugWidgetRealWaitTimeout = const Duration(milliseconds: 60);
  addTearDown(() => debugWidgetRealWaitTimeout = before);
}

/// 能从外面看「还有没有监听者」的 [ValueNotifier]（`hasListeners` 是 protected）。
class _Probe extends ValueNotifier<int> {
  _Probe() : super(0);

  bool get listened => hasListeners;
}

/// 在 widget 的 fakeAsync zone 中起一个真实常见形态的 [Timer]，到期后切文案。
class _FakeTimerReadyWidget extends StatefulWidget {
  const _FakeTimerReadyWidget({required this.delay});

  final Duration delay;

  @override
  State<_FakeTimerReadyWidget> createState() => _FakeTimerReadyWidgetState();
}

class _FakeTimerReadyWidgetState extends State<_FakeTimerReadyWidget> {
  Timer? _timer;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.delay, () {
      if (!mounted) return;
      setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Text(_ready ? 'timer-fired' : 'waiting');
}
