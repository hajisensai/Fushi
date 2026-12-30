// 单测分片内多批并行（tool/test_flow/shard_lanes.dart）：每批恰好跑一次、同一条道上不重叠，
// 副本里的路径写进日志前换回原检出的路径。
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/shard_lanes.dart';

void main() {
  List<ShardLane> lanes(int n) => <ShardLane>[
    for (int i = 0; i < n; i++) ShardLane(number: i, directory: '/w$i/fushi'),
  ];

  test('每批恰好跑一次，同时跑的不超过道数，空出来的道接下一批', () async {
    final List<Completer<void>> done = List<Completer<void>>.generate(
      4,
      (_) => Completer<void>(),
    );
    final List<(int, int)> started = <(int, int)>[];
    final Future<void> all = runInLanes(lanes(2), 4, (
      ShardLane lane,
      int batch,
    ) {
      started.add((lane.number, batch));
      return done[batch].future;
    });
    await pumpEventQueue();
    expect(started, <(int, int)>[(0, 0), (1, 1)]);
    done[1].complete();
    await pumpEventQueue();
    expect(started.last, (1, 2), reason: '第 1 道先空，接下一批');
    done[0].complete();
    await pumpEventQueue();
    expect(started.last, (0, 3));
    done[2].complete();
    done[3].complete();
    await all;
    expect(started.map(((int, int) s) => s.$2), <int>[0, 1, 2, 3]);
  });

  test('一条道就是原来的依次跑', () async {
    final List<int> ran = <int>[];
    int running = 0;
    await runInLanes(lanes(1), 3, (ShardLane _, int batch) async {
      expect(++running, 1);
      await pumpEventQueue();
      running--;
      ran.add(batch);
    });
    expect(ran, <int>[0, 1, 2]);
  });

  test('某批抛错不丢下别的道，错误照样抛出', () async {
    final List<int> ran = <int>[];
    await expectLater(
      runInLanes(lanes(2), 3, (ShardLane _, int batch) async {
        if (batch == 0) throw StateError('batch 0');
        await pumpEventQueue();
        ran.add(batch);
      }),
      throwsStateError,
    );
    expect(ran, <int>[1, 2]);
  });

  test('副本里的路径在日志里写成原检出的', () {
    final String copy = shardLanePath('/r/Fushi', 1);
    final ShardLane lane = ShardLane(
      number: 1,
      directory: '$copy/fushi',
      checkout: '/r/Fushi',
      copy: copy,
    );
    expect(
      lane.asCheckout('{"path":"$copy/fushi/test/a_test.dart"}'),
      '{"path":"/r/Fushi/fushi/test/a_test.dart"}',
    );
    expect(lanes(1).single.asCheckout('$copy/x'), '$copy/x');
  });

  test('一批或一条道时不复制；托管 Linux runner 以外一律一条道', () async {
    for (final (int wanted, int batches) in <(int, int)>[(1, 3), (3, 1)]) {
      final List<ShardLane> only = await openShardLanes(
        wanted: wanted,
        batches: batches,
        checkout: null,
        log: (String line) => fail(line),
      );
      expect(only.single.directory, Directory.current.path);
    }
    if (Platform.isLinux && Platform.environment['GITHUB_ACTIONS'] == 'true') {
      return;
    }
    final List<String> said = <String>[];
    final List<ShardLane> here = await openShardLanes(
      wanted: 2,
      batches: 2,
      checkout: Directory.current.parent.path,
      log: said.add,
    );
    expect(here.single.directory, Directory.current.path);
    expect(said.single, contains('one lane'));
  });
}
