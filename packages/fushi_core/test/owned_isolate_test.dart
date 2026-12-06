// spawnOwnedIsolate：被起的 isolate 随所有者退出；所有者还在时不退；自己没事可做时照常退出；
// Isolate.spawn 的参数（onExit / debugName / paused）原样生效。
import 'dart:async';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart'
    show spawnOwnedIsolate, spawnJobScopedIsolate;
import 'package:test/test.dart';

/// 常驻的辅助 isolate：开一个常驻端口（模拟常驻池），把自己交回去。
void _residentHelper(SendPort report) {
  final ReceivePort inbox = ReceivePort();
  inbox.listen((_) {});
  report.send(Isolate.current);
}

/// 没有常驻端口的辅助 isolate：交回自己的 debugName，入口跑完就该退出。
void _idleHelper(SendPort report) => report.send(Isolate.current.debugName);

/// 所有者：用 spawnOwnedIsolate 起一个 [_residentHelper]，把它交回测试，然后常驻等着被 kill。
Future<void> _owner(SendPort report) async {
  final ReceivePort fromHelper = ReceivePort();
  await spawnOwnedIsolate<SendPort>(_residentHelper, fromHelper.sendPort);
  final Isolate helper = await fromHelper.first as Isolate;
  final ReceivePort keepAlive = ReceivePort();
  report.send((helper, keepAlive.sendPort));
}

void main() {
  test('所有者被 kill：常驻的辅助 isolate 跟着退出', () async {
    final ReceivePort report = ReceivePort();
    final Isolate owner = await spawnJobScopedIsolate<SendPort>(
      _owner,
      report.sendPort,
    );
    final (Isolate helper, SendPort _) =
        await report.first as (Isolate, SendPort);
    final ReceivePort exited = ReceivePort();
    helper.addOnExitListener(exited.sendPort);
    final Future<bool> gone = exited.first.then((_) => true);

    // 所有者还活着：辅助 isolate 常驻（有开着的端口），不退。
    expect(
      await gone.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => false,
      ),
      isFalse,
    );

    owner.kill(priority: Isolate.immediate);
    expect(await gone.timeout(const Duration(seconds: 10)), isTrue);
    exited.close();
  });

  test('辅助 isolate 自己没事可做：照常退出；onExit / debugName / paused 原样生效', () async {
    final List<Object?> got = <Object?>[];
    final ReceivePort report = ReceivePort()..listen(got.add);
    final ReceivePort exited = ReceivePort();
    final Isolate helper = await spawnOwnedIsolate<SendPort>(
      _idleHelper,
      report.sendPort,
      onExit: exited.sendPort,
      debugName: 'owned-idle',
      paused: true,
    );
    // 暂停着：入口还没跑。
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(got, isEmpty);
    helper.resume(helper.pauseCapability!);
    // 入口跑完、没有常驻端口：自己退出（退出监听端口不拖住它）。
    await exited.first.timeout(const Duration(seconds: 10));
    exited.close();
    // 同一发送方的消息按序到达：退出回执之前的那条已经进了 got。
    await Future<void>.delayed(Duration.zero);
    expect(got, <Object?>['owned-idle']);
    report.close();
  });
}
