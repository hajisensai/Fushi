// tests-for-changes: packages/fushi_anki/lib/src/anki_models.dart
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 持久来源删不删只看交接后的真正结局（BUG-6316）。
void main() {
  test('不带 landed 的 queued 与其它结果原样返回', () async {
    const MineOutcome durable = MineOutcome.queued();
    expect(await durable.settled(), same(durable));
    final MineOutcome failed = MineOutcome.failure('x');
    expect(await failed.settled(), same(failed));
  });

  test('带 landed 的 queued 等到写入结局', () async {
    final Completer<MineOutcome> landed = Completer<MineOutcome>();
    MineOutcome? got;
    final Future<void> waiting = MineOutcome.queued(
      landed: landed.future,
    ).settled().then((MineOutcome o) => got = o);
    await pumpEventQueue();
    expect(got, isNull);
    final MineOutcome failed = MineOutcome.failure('boom');
    landed.complete(failed);
    await waiting;
    expect(got, same(failed));
  });
}
