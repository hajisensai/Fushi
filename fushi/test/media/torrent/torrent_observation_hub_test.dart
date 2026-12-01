// 种子快照总线（poll-fanout-full-list）：同一后端绑定只有一处在拉列表，
// 观测方都从总线读或订阅。本文件守总线的合流 / 复用 / 订阅生命周期，以及
// 「直接列全量」的调用点只减不增。
import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_observation_hub.dart';
import 'package:path/path.dart' as p;

TorrentSnapshot _snap(String hash) => TorrentSnapshot(
  hash: hash,
  name: hash,
  progress: 0.5,
  phase: TorrentPhase.downloading,
  savePath: '',
  contentPath: '',
  amountLeft: 1,
);

void main() {
  group('TorrentObservationHub.read', () {
    test('同一绑定的并发读取并入一次拉取', () async {
      final TorrentObservationHub hub = TorrentObservationHub();
      addTearDown(hub.dispose);
      int calls = 0;
      final Completer<List<TorrentSnapshot>> gate =
          Completer<List<TorrentSnapshot>>();
      Future<List<TorrentSnapshot>> lister() {
        calls += 1;
        return gate.future;
      }

      final Future<TorrentObservation> a = hub.read('qb', lister);
      final Future<TorrentObservation> b = hub.read('qb', lister);
      gate.complete(<TorrentSnapshot>[_snap('AAAA')]);
      final TorrentObservation first = await a;
      expect(identical(first, await b), isTrue);
      expect(calls, 1);
      expect(first['aaaa']?.hash, 'AAAA', reason: '按小写 hash 索引');
    });

    test('不早于 notBefore 的结果直接复用；更早的重新拉', () async {
      DateTime clock = DateTime(2026, 12, 1, 12);
      final TorrentObservationHub hub = TorrentObservationHub(now: () => clock);
      addTearDown(hub.dispose);
      int calls = 0;
      Future<List<TorrentSnapshot>> lister() async {
        calls += 1;
        return <TorrentSnapshot>[_snap('a')];
      }

      final DateTime roundStart = clock;
      await hub.read('qb', lister, notBefore: roundStart);
      await hub.read('qb', lister, notBefore: roundStart);
      expect(calls, 1, reason: '一轮 drain 里同一后端只列一次');

      clock = clock.add(const Duration(seconds: 5));
      await hub.read('qb', lister, notBefore: clock);
      expect(calls, 2);
      await hub.read('qb', lister);
      expect(calls, 3, reason: '不给 notBefore = 要最新的');
    });

    test('不同绑定互不合流；失败不缓存', () async {
      final TorrentObservationHub hub = TorrentObservationHub();
      addTearDown(hub.dispose);
      int calls = 0;
      await hub.read('qb', () async {
        calls += 1;
        return <TorrentSnapshot>[];
      });
      await hub.read('embedded', () async {
        calls += 1;
        return <TorrentSnapshot>[];
      });
      expect(calls, 2);

      await expectLater(
        hub.read('broken', () async => throw StateError('offline')),
        throwsStateError,
      );
      expect(hub.latest('broken'), isNull);
      expect(
        (await hub.read(
          'broken',
          () async => <TorrentSnapshot>[_snap('b')],
        ))['b'],
        isNotNull,
      );
    });
  });

  group('TorrentObservationHub.watch', () {
    test('有订阅者才轮询，最后一个取消即停；多个订阅者共用一个循环', () {
      fakeAsync((FakeAsync async) {
        final TorrentObservationHub hub = TorrentObservationHub(
          activeInterval: const Duration(seconds: 3),
        );
        int calls = 0;
        Future<List<TorrentSnapshot>> lister() async {
          calls += 1;
          return <TorrentSnapshot>[_snap('a')];
        }

        final Stream<TorrentObservation> stream = hub.watch('qb', lister);
        async.elapse(const Duration(seconds: 10));
        expect(calls, 0, reason: '没有订阅者不轮询');

        final List<TorrentObservation> seenA = <TorrentObservation>[];
        final List<TorrentObservation> seenB = <TorrentObservation>[];
        final StreamSubscription<TorrentObservation> a = stream.listen(
          seenA.add,
        );
        final StreamSubscription<TorrentObservation> b = hub
            .watch('qb', lister)
            .listen(seenB.add);
        async.flushMicrotasks();
        expect(calls, 1, reason: '首个订阅者触发一次立即拉取');
        async.elapse(const Duration(seconds: 6));
        expect(calls, 3, reason: '两个订阅者共用同一个轮询循环');
        expect(seenA, hasLength(3));
        expect(seenB, hasLength(3));

        unawaited(a.cancel());
        async.elapse(const Duration(seconds: 3));
        expect(calls, 4, reason: '还有订阅者就继续');
        unawaited(b.cancel());
        async.elapse(const Duration(seconds: 30));
        expect(calls, 4, reason: '最后一个订阅者取消即停');
        hub.dispose();
      });
    });

    test('refresh 立刻补拉一轮；没订阅者的绑定不动', () {
      fakeAsync((FakeAsync async) {
        final TorrentObservationHub hub = TorrentObservationHub(
          activeInterval: const Duration(minutes: 1),
        );
        int calls = 0;
        Future<List<TorrentSnapshot>> lister() async {
          calls += 1;
          return <TorrentSnapshot>[];
        }

        hub.refresh('qb');
        async.flushMicrotasks();
        expect(calls, 0);
        final StreamSubscription<TorrentObservation> sub = hub
            .watch('qb', lister)
            .listen((_) {});
        async.flushMicrotasks();
        expect(calls, 1);
        hub.refreshAll();
        async.flushMicrotasks();
        expect(calls, 2);
        unawaited(sub.cancel());
        hub.dispose();
      });
    });

    test('拉取失败不向订阅者报错，下一轮再试', () {
      fakeAsync((FakeAsync async) {
        final TorrentObservationHub hub = TorrentObservationHub(
          activeInterval: const Duration(seconds: 1),
        );
        int calls = 0;
        final List<Object> errors = <Object>[];
        final List<TorrentObservation> seen = <TorrentObservation>[];
        final StreamSubscription<TorrentObservation> sub = hub
            .watch('qb', () async {
              calls += 1;
              if (calls == 1) throw StateError('offline');
              return <TorrentSnapshot>[_snap('a')];
            })
            .listen(seen.add, onError: errors.add);
        async.elapse(const Duration(seconds: 1));
        expect(errors, isEmpty);
        expect(seen, hasLength(1));
        unawaited(sub.cancel());
        hub.dispose();
      });
    });
  });

  group('直接列全量的调用点只减不增', () {
    // 允许直接调 `.listTorrents(` 的文件。新的「找一颗」一律走 findTorrentByHash，
    // 新的观测方走总线（VideoDownloadTaskSnapshotSource / TorrentObservationHub）。
    const Set<String> allowed = <String>{
      // 后端实现 / 协议两端。
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_backend.dart',
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host.dart',
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host_client.dart',
      'packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine_routes.dart',
      // findTorrentByHash 本身。
      'packages/fushi_engine/lib/media/torrent/torrent_backend.dart',
      // 总线的唯一拉取方。
      'packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart',
      // 一次性全量扫描（整理前核对所有种子的落盘根），不是轮询。
      'packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart',
      // 旧 JSON 计划轮询（N1 收编后删）：按 hash 集合过滤，不列全量。
      'fushi/lib/src/media/torrent/anime_download_service.dart',
    };

    test('lib 里没有新的 listTorrents 调用点', () {
      final Directory repo = Directory.current.parent;
      final List<String> offenders = <String>[];
      for (final String root in <String>[
        'fushi/lib',
        'packages/fushi_engine/lib',
        'packages/fushi_server/lib',
      ]) {
        final Directory dir = Directory(p.join(repo.path, root));
        for (final FileSystemEntity e in dir.listSync(recursive: true)) {
          if (e is! File || !e.path.endsWith('.dart')) continue;
          final String rel = p
              .relative(e.path, from: repo.path)
              .replaceAll(r'\', '/');
          if (allowed.contains(rel)) continue;
          if (e.readAsStringSync().contains('.listTorrents(')) {
            offenders.add(rel);
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            '找一颗用 findTorrentByHash；持续观测订阅 '
            'VideoDownloadTaskSnapshotSource / TorrentObservationHub',
      );
    });
  });
}
