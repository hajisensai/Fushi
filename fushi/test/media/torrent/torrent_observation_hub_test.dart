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

  group('TorrentObservationHub 变更代', () {
    test('invalidate 之后不复用本轮已有的观测', () async {
      final DateTime clock = DateTime(2026, 12, 1, 12);
      final TorrentObservationHub hub = TorrentObservationHub(now: () => clock);
      addTearDown(hub.dispose);
      final List<TorrentSnapshot> live = <TorrentSnapshot>[_snap('a')];
      int calls = 0;
      Future<List<TorrentSnapshot>> lister() async {
        calls += 1;
        return List<TorrentSnapshot>.of(live);
      }

      expect((await hub.read('qb', lister, notBefore: clock))['b'], isNull);
      live.add(_snap('b'));
      hub.invalidate('qb');
      expect(
        (await hub.read('qb', lister, notBefore: clock))['b'],
        isNotNull,
        reason: '变更之后的读者必须看到变更',
      );
      expect(calls, 2);
      await hub.read('qb', lister, notBefore: clock);
      expect(calls, 2, reason: '变更之后的观测照常复用');
    });

    test('变更前就在飞的拉取不并给变更后的读者，晚到也不覆盖新观测', () async {
      final TorrentObservationHub hub = TorrentObservationHub();
      addTearDown(hub.dispose);
      final Completer<List<TorrentSnapshot>> stale =
          Completer<List<TorrentSnapshot>>();
      int calls = 0;
      final Future<TorrentObservation> before = hub.read('qb', () {
        calls += 1;
        return stale.future;
      });
      hub.invalidate('qb');
      final TorrentObservation after = await hub.read('qb', () async {
        calls += 1;
        return <TorrentSnapshot>[_snap('b')];
      });
      expect(calls, 2);
      expect(after['b'], isNotNull);
      stale.complete(<TorrentSnapshot>[_snap('a')]);
      expect((await before)['a'], isNotNull);
      expect(identical(hub.latest('qb'), after), isTrue);
    });

    test('trackMutations：写操作作废观测，读操作不作废；包装身份稳定', () async {
      final DateTime clock = DateTime(2026, 12, 1, 12);
      final TorrentObservationHub hub = TorrentObservationHub(now: () => clock);
      addTearDown(hub.dispose);
      final _RecordingBackend inner = _RecordingBackend();
      final TorrentBackend tracked = hub.trackMutations('qb', inner);
      expect(identical(hub.trackMutations('qb', inner), tracked), isTrue);
      expect(identical(hub.trackMutations('qb', tracked), tracked), isTrue);
      int calls = 0;
      Future<List<TorrentSnapshot>> lister() async {
        calls += 1;
        return <TorrentSnapshot>[];
      }

      await hub.read('qb', lister, notBefore: clock);
      await tracked.listFiles('a');
      await tracked.listTorrents(hashes: <String>{'a'});
      await hub.read('qb', lister, notBefore: clock);
      expect(calls, 1, reason: '读操作不作废观测');

      for (final Future<Object?> Function() write
          in <Future<Object?> Function()>[
            () => tracked.addTorrent('magnet:', category: 'c'),
            () => tracked.removeTorrent('a'),
            () => tracked.pauseTorrent('a'),
            () => tracked.resumeTorrent('a'),
            () => tracked.moveStorage('a', '/x'),
            () => tracked.renameFile('a', 0, 'b'),
          ]) {
        final int before = calls;
        await write();
        await hub.read('qb', lister, notBefore: clock);
        expect(calls, before + 1, reason: '写操作后必须重新拉');
      }
      expect(inner.writes, 6, reason: '写操作原样转发');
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

    test('invalidate 有订阅者时立刻补拉一轮；没订阅者的绑定不拉', () {
      fakeAsync((FakeAsync async) {
        final TorrentObservationHub hub = TorrentObservationHub(
          activeInterval: const Duration(minutes: 1),
        );
        int calls = 0;
        Future<List<TorrentSnapshot>> lister() async {
          calls += 1;
          return <TorrentSnapshot>[];
        }

        hub.invalidate('qb');
        async.flushMicrotasks();
        expect(calls, 0);
        final StreamSubscription<TorrentObservation> sub = hub
            .watch('qb', lister)
            .listen((_) {});
        async.flushMicrotasks();
        expect(calls, 1);
        hub.invalidateAll();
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
    // 「文件 → `.listTorrents(` 出现次数」基线棘轮：多于基线 = 新增了直接列全量
    // 的调用点（红）；少于基线或文件不再出现 = 基线没跟着下调（同样红，逼着把
    // 这里的数字改小）。新的「找一颗」一律走 findTorrentByHash，新的观测方走总线
    // （VideoDownloadTaskSnapshotSource / TorrentObservationHub）。
    const Map<String, int> baseline = <String, int>{
      // 后端实现 / 协议两端。
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_backend.dart':
          1,
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host.dart': 1,
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host_client.dart':
          1,
      'packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine_routes.dart':
          1,
      // findTorrentByHash 本身。
      'packages/fushi_engine/lib/media/torrent/torrent_backend.dart': 1,
      // 观测方拉全量的唯一入口 TorrentObservationHub.listEntireBackend。
      'packages/fushi_engine/lib/media/torrent/torrent_observation_hub.dart': 2,
      // 一次性全量扫描（整理前核对所有种子的落盘根），不是轮询。
      'packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart':
          1,
      // 旧 JSON 计划轮询（N1 收编后删）：按 hash 集合过滤，不列全量。
      'fushi/lib/src/media/torrent/anime_download_service.dart': 1,
    };

    test('lib 里 listTorrents 调用点与基线逐文件相等', () {
      final Directory repo = Directory.current.parent;
      final Map<String, int> actual = <String, int>{};
      for (final String root in <String>[
        'fushi/lib',
        'packages/fushi_engine/lib',
        'packages/fushi_server/lib',
      ]) {
        final Directory dir = Directory(p.join(repo.path, root));
        for (final FileSystemEntity e in dir.listSync(recursive: true)) {
          if (e is! File || !e.path.endsWith('.dart')) continue;
          final int count = '.listTorrents('
              .allMatches(e.readAsStringSync())
              .length;
          if (count == 0) continue;
          actual[p.relative(e.path, from: repo.path).replaceAll(r'\', '/')] =
              count;
        }
      }
      expect(
        actual,
        baseline,
        reason:
            '多了：找一颗用 findTorrentByHash，持续观测订阅 '
            'VideoDownloadTaskSnapshotSource / TorrentObservationHub；'
            '少了：把基线同步下调',
      );
    });
  });
}

/// 只记写操作次数的后端（trackMutations 用例）。
final class _RecordingBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  int writes = 0;

  Future<T> _write<T>(T value) async {
    writes += 1;
    return value;
  }

  @override
  Future<String?> probeConnection() async => 'fake';

  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) => _write(true);

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => <TorrentSnapshot>[];

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      <TorrentFileEntry>[];

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) => _write(TorrentStorageResult(ok: true, path: newPath));

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) => _write(TorrentStorageResult(ok: true, path: newSavePath));

  @override
  Future<bool> removeTorrent(String torrentId, {bool deleteFiles = false}) =>
      _write(true);

  @override
  Future<bool> pauseTorrent(String torrentId) => _write(true);

  @override
  Future<bool> resumeTorrent(String torrentId) => _write(true);

  @override
  void close() {}
}
