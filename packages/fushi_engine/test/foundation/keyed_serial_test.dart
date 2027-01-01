import 'dart:async';

import 'package:fushi_engine/foundation/keyed_serial.dart';
import 'package:test/test.dart';

void main() {
  test('同一个键按到达顺序逐件做，前一件抛错不挡后面的', () async {
    final KeyedSerial<String> serial = KeyedSerial<String>();
    final List<String> log = <String>[];
    final Completer<void> gate = Completer<void>();
    final Future<void> first = serial.run('a', () async {
      log.add('1 start');
      await gate.future;
      log.add('1 end');
      throw StateError('boom');
    });
    final Future<int> second = serial.run('a', () async {
      log.add('2');
      return 2;
    });
    final Future<void> third = serial.run('a', () async => log.add('3'));
    await pumpEventQueue();
    expect(log, <String>['1 start']);
    gate.complete();
    await expectLater(first, throwsStateError);
    expect(await second, 2);
    await third;
    expect(log, <String>['1 start', '1 end', '2', '3']);
  });

  test('不同键互不等待', () async {
    final KeyedSerial<String> serial = KeyedSerial<String>();
    final Completer<void> gate = Completer<void>();
    final Future<void> held = serial.run('a', () => gate.future);
    expect(await serial.run('b', () async => 1), 1);
    gate.complete();
    await held;
  });
}
