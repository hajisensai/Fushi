// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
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

import '../../helpers/source_corpus.dart';
import '../../helpers/source_guard.dart';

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

      final Future<TorrentObservation> a = hub.read('qb', _via(lister));
      final Future<TorrentObservation> b = hub.read('qb', _via(lister));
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
      await hub.read('qb', _via(lister), notBefore: roundStart);
      await hub.read('qb', _via(lister), notBefore: roundStart);
      expect(calls, 1, reason: '一轮 drain 里同一后端只列一次');

      clock = clock.add(const Duration(seconds: 5));
      await hub.read('qb', _via(lister), notBefore: clock);
      expect(calls, 2);
      await hub.read('qb', _via(lister));
      expect(calls, 3, reason: '不给 notBefore = 要最新的');
    });

    test('新鲜度从拉取完成算：拉取再久，刚拉完的也是新的', () async {
      DateTime clock = DateTime(2026, 7, 31, 12);
      int calls = 0;
      final TorrentObservationHub hub = TorrentObservationHub(now: () => clock);
      addTearDown(hub.dispose);
      Future<List<TorrentSnapshot>> lister() async {
        calls += 1;
        clock = clock.add(const Duration(seconds: 6));
        return <TorrentSnapshot>[_snap('a')];
      }

      await hub.read('qb', _via(lister));
      final DateTime recent = clock.subtract(const Duration(seconds: 5));
      await hub.read('qb', _via(lister), notBefore: recent);
      expect(calls, 1);
      hub.invalidate('qb');
      await hub.read('qb', _via(lister), notBefore: recent);
      expect(calls, 2, reason: '变更后是否还能用由变更代判断，与新鲜度无关');
    });

    test('不同绑定互不合流；失败不缓存', () async {
      final TorrentObservationHub hub = TorrentObservationHub();
      addTearDown(hub.dispose);
      int calls = 0;
      await hub.read(
        'qb',
        _via(() async {
          calls += 1;
          return <TorrentSnapshot>[];
        }),
      );
      await hub.read(
        'embedded',
        _via(() async {
          calls += 1;
          return <TorrentSnapshot>[];
        }),
      );
      expect(calls, 2);

      await expectLater(
        hub.read('broken', _via(() async => throw StateError('offline'))),
        throwsStateError,
      );
      await expectLater(
        hub.read('broken', () async => throw StateError('unresolved')),
        throwsStateError,
        reason: '解析后端失败与列举失败同口径',
      );
      expect(hub.latest('broken'), isNull);
      expect(
        (await hub.read(
          'broken',
          _via(() async => <TorrentSnapshot>[_snap('b')]),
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

      expect(
        (await hub.read('qb', _via(lister), notBefore: clock))['b'],
        isNull,
      );
      live.add(_snap('b'));
      hub.invalidate('qb');
      expect(
        (await hub.read('qb', _via(lister), notBefore: clock))['b'],
        isNotNull,
        reason: '变更之后的读者必须看到变更',
      );
      expect(calls, 2);
      await hub.read('qb', _via(lister), notBefore: clock);
      expect(calls, 2, reason: '变更之后的观测照常复用');
    });

    test('变更前就在飞的拉取不并给变更后的读者，晚到也不覆盖新观测', () async {
      final TorrentObservationHub hub = TorrentObservationHub();
      addTearDown(hub.dispose);
      final Completer<List<TorrentSnapshot>> stale =
          Completer<List<TorrentSnapshot>>();
      int calls = 0;
      final Future<TorrentObservation> before = hub.read(
        'qb',
        _via(() {
          calls += 1;
          return stale.future;
        }),
      );
      hub.invalidate('qb');
      final TorrentObservation after = await hub.read(
        'qb',
        _via(() async {
          calls += 1;
          return <TorrentSnapshot>[_snap('b')];
        }),
      );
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

      await hub.read('qb', _via(lister), notBefore: clock);
      await tracked.listFiles('a');
      await tracked.listTorrents(hashes: <String>{'a'});
      await hub.read('qb', _via(lister), notBefore: clock);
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
        await hub.read('qb', _via(lister), notBefore: clock);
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

        final Stream<TorrentObservation> stream = hub.watch('qb', _via(lister));
        async.elapse(const Duration(seconds: 10));
        expect(calls, 0, reason: '没有订阅者不轮询');

        final List<TorrentObservation> seenA = <TorrentObservation>[];
        final List<TorrentObservation> seenB = <TorrentObservation>[];
        final StreamSubscription<TorrentObservation> a = stream.listen(
          seenA.add,
        );
        final StreamSubscription<TorrentObservation> b = hub
            .watch('qb', _via(lister))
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
            .watch('qb', _via(lister))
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
            .watch(
              'qb',
              _via(() async {
                calls += 1;
                if (calls == 1) throw StateError('offline');
                return <TorrentSnapshot>[_snap('a')];
              }),
            )
            .listen(seen.add, onError: errors.add);
        async.elapse(const Duration(seconds: 1));
        expect(errors, isEmpty);
        expect(seen, hasLength(1));
        unawaited(sub.cancel());
        hub.dispose();
      });
    });
  });

  group('TorrentObservationHub 只推当前变更代', () {
    test('变更前在飞的拉取晚到、变更后的拉取还没回来：不推给订阅者', () {
      fakeAsync((FakeAsync async) {
        final TorrentObservationHub hub = TorrentObservationHub(
          activeInterval: const Duration(minutes: 1),
        );
        final List<Completer<List<TorrentSnapshot>>> pulls =
            <Completer<List<TorrentSnapshot>>>[];
        final List<TorrentObservation> seen = <TorrentObservation>[];
        final StreamSubscription<TorrentObservation> sub = hub
            .watch(
              'qb',
              _via(() {
                final Completer<List<TorrentSnapshot>> c =
                    Completer<List<TorrentSnapshot>>();
                pulls.add(c);
                return c.future;
              }),
            )
            .listen(seen.add);
        async.flushMicrotasks();
        expect(pulls, hasLength(1));
        hub.invalidate('qb');
        async.flushMicrotasks();
        expect(pulls, hasLength(2), reason: '变更后立刻补拉');

        pulls[0].complete(<TorrentSnapshot>[_snap('stale')]);
        async.flushMicrotasks();
        expect(seen, isEmpty, reason: '旧变更代的观测不推给订阅者');
        expect(hub.latest('qb')?['stale'], isNotNull, reason: 'latest 仍供诊断');

        pulls[1].complete(<TorrentSnapshot>[_snap('fresh')]);
        async.flushMicrotasks();
        expect(seen, hasLength(1));
        expect(seen.single['fresh'], isNotNull);
        unawaited(sub.cancel());
        hub.dispose();
      });
    });
  });

  group('直接列全量的调用点只减不增', () {
    // 「文件 → 代码里 `.listTorrents` / `.listTorrentsByBackend`（合成视图按后端列
    // 全量，同样是直接列全量的入口）引用次数」基线棘轮：调用与 tear-off
    // （`final f = b.listTorrents;`）都算，注释不算。多于基线 = 新增了直接列全量
    // 的调用点（红）；少于基线或文件不再出现 = 基线没跟着下调（同样红，逼着把
    // 这里的数字改小）。新的「找一颗」一律走 findTorrentByHash，新的观测方走总线
    // （VideoDownloadTaskSnapshotSource / TorrentObservationHub）；总线里拉全量
    // 的函数库私有，外部拿不到。
    const Map<String, int> baseline = <String, int>{
      // 后端实现 / 协议两端。
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host.dart': 1,
      'packages/fushi_engine/lib/media/torrent/embedded_torrent_host_client.dart':
          1,
      'packages/fushi_engine/lib/sync/torrent_engine/host_torrent_engine_routes.dart':
          1,
      // 合成视图 RoutedTorrentBackend 逐台向持有者列种子（listTorrentsByBackend
      // 的扇出；它自己的 listTorrents 只是转发 listTorrentsByBackend，不带点不计）。
      'packages/fushi_engine/lib/media/torrent/routed_torrent_backend.dart': 1,
      // v182 旧计划导入（宿主步骤 `n1/legacy_plans_final`）：每个旧分类列一次、
      // 一次性，不是轮询。
      'fushi/lib/src/media/torrent/video_download_legacy_importer.dart': 1,
      // findTorrentByHash 本身。
      'packages/fushi_engine/lib/media/torrent/torrent_backend.dart': 1,
      // 总线里库私有的 _listEntireBackend（观测方拉全量的唯一一处）+ 写操作
      // 包装对 listTorrents 的原样转发。
      'packages/fushi_engine/lib/media/torrent/torrent_observation_hub.dart': 2,
      // 一次性全量扫描（整理前向全部持有者核对所有种子的落盘根，
      // listTorrentsByBackend），不是轮询。
      'packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart':
          1,
    };

    test('统计口径：调用与 tear-off 都算，注释不算', () {
      const String source = '''
/// 文档里提到 [TorrentBackend.listTorrents] 不算。
void a(TorrentBackend b) {
  b.listTorrents(); // 行尾注释 b.listTorrents() 不算
  final f = b.listTorrents;
  /* 块注释 b.listTorrents() 不算 */
  b
      .listTorrents(category: 'x');
  r.listTorrentsByBackend(hashes: ids);
  b.listTorrentsLater();
}
''';
      expect(
        _listTorrentsReferences.allMatches(maskComments(source)).length,
        4,
      );
    });

    test('总线里拉全量的函数库私有，且只有总线拉取这一处在用', () {
      final String hub = maskComments(
        File(
          p.join(
            Directory.current.parent.path,
            'packages/fushi_engine/lib/media/torrent/torrent_observation_hub.dart',
          ),
        ).readAsStringSync(),
      );
      expect(
        RegExp(r'\blistEntireBackend\b').hasMatch(hub),
        isFalse,
        reason: '不许再有公开的列全量入口',
      );
      expect(
        RegExp(r'\b_listEntireBackend\b').allMatches(hub).length,
        2,
        reason: '定义一处 + 总线拉取（_pull）一处；不许再包一层公开函数转出去',
      );
    });

    test('lib 里 listTorrents 调用点与基线逐文件相等', () {
      final Map<String, int> actual = <String, int>{};
      for (final SourceFile e in <SourceFile>[
        for (final String corpusRoot in <String>[
          'lib',
          '../packages/fushi_engine/lib',
          '../packages/fushi_server/lib',
        ])
          ...dartSourcesUnder(corpusRoot),
      ]) {
        final int count = _listTorrentsReferences.allMatches(e.masked).length;
        if (count == 0) continue;
        actual[e.path.startsWith('../')
                ? e.path.substring(3)
                : 'fushi/${e.path}'] =
            count;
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

/// 代码里对 `listTorrents` / `listTorrentsByBackend` 的成员引用（调用或 tear-off）。
final RegExp _listTorrentsReferences = RegExp(
  r'\.\s*listTorrents(?:ByBackend)?\b',
);

/// 总线的后端解析：每次解析出一个 listTorrents 走 [list] 的后端。
TorrentBindingResolver _via(Future<List<TorrentSnapshot>> Function() list) =>
    () async => _ListingBackend(list);

final class _ListingBackend extends _RecordingBackend {
  _ListingBackend(this._list);

  final Future<List<TorrentSnapshot>> Function() _list;

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) => _list();
}

/// 只记写操作次数的后端（trackMutations 用例）。
base class _RecordingBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  int writes = 0;

  Future<T> _write<T>(T value) async {
    writes += 1;
    return value;
  }

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('fake');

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
