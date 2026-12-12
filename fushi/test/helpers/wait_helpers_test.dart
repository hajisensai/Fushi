import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'listenable_wait.dart';
import 'pending_wait.dart';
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
}

/// 能从外面看「还有没有监听者」的 [ValueNotifier]（`hasListeners` 是 protected）。
class _Probe extends ValueNotifier<int> {
  _Probe() : super(0);

  bool get listened => hasListeners;
}
