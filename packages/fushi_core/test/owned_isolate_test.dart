// exitWhenOwnerExits：辅助 isolate 随所有者退出；所有者还在时不退；自己没事可做时照常退出。
import 'dart:async';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show exitWhenOwnerExits;
import 'package:test/test.dart';

/// 辅助 isolate：绑到所有者，开一个常驻端口（模拟常驻池），把自己交回去。
void _residentHelper((SendPort, Isolate) init) {
  final (SendPort report, Isolate owner) = init;
  exitWhenOwnerExits(owner);
  final ReceivePort inbox = ReceivePort();
  inbox.listen((_) {});
  report.send(Isolate.current);
}

/// 辅助 isolate：绑到所有者，但不开常驻端口，入口跑完就该退出（测试本身就是它的所有者）。
void _idleHelper((SendPort, Isolate) init) {
  final (SendPort report, Isolate owner) = init;
  exitWhenOwnerExits(owner);
  report.send(Isolate.current);
}

/// 所有者：起一个 [_residentHelper]，把辅助 isolate 交回测试，然后常驻等着被 kill。
Future<void> _owner(SendPort report) async {
  final ReceivePort fromHelper = ReceivePort();
  await Isolate.spawn<(SendPort, Isolate)>(_residentHelper, (
    fromHelper.sendPort,
    Isolate.current,
  ));
  final Isolate helper = await fromHelper.first as Isolate;
  final ReceivePort keepAlive = ReceivePort();
  report.send((helper, keepAlive.sendPort));
}

/// [isolate] 退出时完成。
Future<void> _exitOf(Isolate isolate) {
  final ReceivePort exited = ReceivePort();
  isolate.addOnExitListener(exited.sendPort);
  return exited.first.then((_) => exited.close());
}

void main() {
  test('所有者被 kill：常驻的辅助 isolate 跟着退出', () async {
    final ReceivePort report = ReceivePort();
    final Isolate spawned = await Isolate.spawn<SendPort>(
      _owner,
      report.sendPort,
    );
    final (Isolate helper, SendPort _) =
        await report.first as (Isolate, SendPort);
    final Future<void> helperGone = _exitOf(helper);

    // 所有者还活着：辅助 isolate 常驻（有开着的端口），不退。
    final bool earlyExit = await helperGone
        .then((_) => true)
        .timeout(const Duration(milliseconds: 500), onTimeout: () => false);
    expect(earlyExit, isFalse);

    spawned.kill(priority: Isolate.immediate);
    await helperGone.timeout(const Duration(seconds: 10));
  });

  test('辅助 isolate 自己没事可做：照常退出，不被监听端口拖住', () async {
    final ReceivePort report = ReceivePort();
    final ReceivePort exited = ReceivePort();
    await Isolate.spawn<(SendPort, Isolate)>(_idleHelper, (
      report.sendPort,
      Isolate.current,
    ), onExit: exited.sendPort);
    await report.first;
    await exited.first.timeout(const Duration(seconds: 10));
    exited.close();
  });
}
