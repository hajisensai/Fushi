import 'dart:async';

import 'package:test/test.dart';

import 'poll_until.dart';

/// pollUntil 的契约：条件成立就返回、不设自己的预算；测试结束仍没等到时按 reason
/// 报失败，被放弃的等待不再返回。
void main() {
  test('条件已成立：立即返回，不挂收尾', () async {
    int registered = 0;
    await pollUntil(() => true, reason: '恒成立', onTestEnd: (_) => registered++);
    expect(registered, 0);
  });

  test('条件稍后成立（同步 / 异步判据）：成立即返回，收尾不再报错', () async {
    final List<FutureOr<void> Function()> ends = <FutureOr<void> Function()>[];
    bool flag = false;
    Timer(const Duration(milliseconds: 20), () => flag = true);
    await pollUntil(() => flag, reason: 'flag 置位', onTestEnd: ends.add);
    int calls = 0;
    await pollUntil(
      () async => ++calls >= 3,
      reason: '第三次判定',
      onTestEnd: ends.add,
    );
    expect(calls, 3);
    for (final FutureOr<void> Function() end in ends) {
      await end();
    }
  });

  test('测试结束时仍没等到：按 reason 报失败，等待被放弃、不再返回', () async {
    FutureOr<void> Function()? end;
    bool returned = false;
    unawaited(
      pollUntil(
        () => false,
        reason: '永不成立的条件',
        onTestEnd: (FutureOr<void> Function() cb) => end = cb,
      ).then((_) => returned = true),
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(end, isNotNull);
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
    // 放弃之后再给它几轮：既不返回，也不再报错。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(returned, isFalse);
  });
}
