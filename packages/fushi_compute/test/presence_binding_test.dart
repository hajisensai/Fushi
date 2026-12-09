import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

/// Discord 动态客户端（`ffc_presence_*`）对真原生库的冒烟：四个入口都能调、校验参数、停止不挂住。
///
/// 连接 / 握手 / 节流 / 重连都在 Rust 侧对假 Discord（真命名管道 / Unix socket）端到端测
/// （native/fushi_compute/src/presence.rs `end_to_end_against_a_fake_discord`）；Dart 这边没有换端点的接缝，
/// 所以这里用 Discord 不认的应用 ID：机器上开着 Discord 也只会握手失败，不会显示任何状态。
void main() {
  test('start / set / clear / stop round-trip without throwing', () async {
    final FfcPresenceClient client = FfcPresenceClient();
    final List<FfcPresenceEvent> events = <FfcPresenceEvent>[];
    client.events.listen(events.add);

    client.setActivity('{"details":"before start"}');
    client.start('1');
    client.start('1');
    client.setActivity('{"details":"Reading","state":"p. 3"}');
    client.clearActivity();
    client.setActivity('{"details":"Reading","state":"p. 4"}');

    final Stopwatch watch = Stopwatch()..start();
    client.stop();
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 2500)));

    // 停了之后再调都是空操作；可以再启动、再停。
    client.setActivity('{"details":"after stop"}');
    client.clearActivity();
    client.start('2');
    client.stop();
    await Future<void>.delayed(Duration.zero);
    expect(
      events.where(
        (FfcPresenceEvent e) =>
            e.kind == FfcPresenceEventKind.activityApplied ||
            e.kind == FfcPresenceEventKind.connected,
      ),
      isEmpty,
    );
  });

  test('invalid arguments throw ArgumentError', () {
    final FfcPresenceClient client = FfcPresenceClient();
    expect(() => client.start('not-a-number'), throwsArgumentError);
    expect(() => client.start(''), throwsArgumentError);
    client.start('1');
    try {
      expect(() => client.setActivity('null'), throwsArgumentError);
      expect(() => client.setActivity('{"a":1} {'), throwsArgumentError);
    } finally {
      client.stop();
    }
  });

  test('discordPresent answers without starting or connecting', () {
    final FfcPresenceClient client = FfcPresenceClient();
    // 结果取决于本机开没开 Discord；这里只验能调、是布尔、不需要先 start。
    expect(client.discordPresent(), isA<bool>());
    expect(client.discordPresent(), client.discordPresent());
  });

  test('event kinds map to the native codes', () {
    expect(
      FfcPresenceEventKind.values.map((FfcPresenceEventKind k) => k.code),
      <int>[1, 2, 3, 4, 5],
    );
    expect(
      FfcPresenceEventKind.fromCode(5),
      FfcPresenceEventKind.activityRejected,
    );
    expect(FfcPresenceEventKind.fromCode(9), isNull);
  });
}
