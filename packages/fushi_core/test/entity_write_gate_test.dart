import 'dart:async';

import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_failures/fushi_failures.dart';
import 'package:test/test.dart';

void main() {
  test('相交实体按预订顺序执行，异常也释放队列；其它实体可独立写入', () async {
    final EntityWriteGate<int> gate = EntityWriteGate<int>();
    final Completer<void> release = Completer<void>();
    final List<int> writes = <int>[];
    final Future<void> first = gate.runAll(<int>[1, 2], () async {
      await release.future;
      writes.add(1);
      throw StateError('失败');
    });
    final Future<void> failure = expectLater(first, throwsStateError);
    final Future<void> second = gate.runAll(<int>[
      2,
      1,
    ], () async => writes.add(2));
    await gate.run(3, () async => writes.add(3));
    expect(writes, <int>[3]);
    release.complete();
    await failure;
    await second;
    expect(writes, <int>[3, 1, 2]);
  });

  test('跨实体扩锁属于编程错误，穿过运行期异常边界并释放锁', () async {
    final EntityWriteGate<int> gate = EntityWriteGate<int>();
    final List<int> writes = <int>[];
    await expectLater(
      gate.runReentrant(1, () async {
        try {
          await gate.runReentrant(2, () async => writes.add(2));
        } on Exception {
          fail('扩锁不应被归入某次业务写入失败');
        }
      }),
      throwsA(isA<InvariantError>()),
    );
    await gate.runReentrant(1, () async => writes.add(1));
    expect(writes, <int>[1]);
  });

  test('嵌套写只在在用的作用域内重入，遗留回调必须重新排队', () async {
    final EntityWriteGate<int> gate = EntityWriteGate<int>();
    final Completer<void> pending = Completer<void>();
    final Completer<void> hold = Completer<void>();
    final Completer<void> dispatched = Completer<void>();
    final List<int> writes = <int>[];
    late Future<void> later;
    await gate.runAllReentrant(<int>[1, 2], () async {
      await gate.runReentrant(1, () async => writes.add(1));
      later = pending.future.then((_) {
        dispatched.complete();
        return gate.runReentrant(2, () async => writes.add(3));
      });
    });
    final Future<void> next = gate.runReentrant(2, () async {
      await hold.future;
      writes.add(2);
    });
    pending.complete();
    await dispatched.future;
    expect(writes, <int>[1]);
    hold.complete();
    await next;
    await later;
    expect(writes, <int>[1, 2, 3]);
  });
}
