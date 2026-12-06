// 已有内容的后端视图（RoutedTorrentBackend）：配置容得下的全部后端合成一个，列表合并、
// 单个种子的操作分派到它所在的那台，投递问落点那一台。auto 的新任务落点在内置引擎与
// 外接 qB 之间翻转后，任务面板 / 改名 / 整理不能只问落点那一台（BUG-5731 复审）。

import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:test/test.dart';

/// 记录调用的内存后端：持有 [hashes] 这几颗种子。
final class _Recording
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _Recording(
    this.name,
    this.hashes, {
    this.capabilities = TorrentBackendCapabilities.none,
    this.session,
  });

  final String name;
  final Set<String> hashes;

  @override
  final TorrentBackendCapabilities capabilities;

  /// 本台会话的读数（区分「问到的是哪一台」）。
  final TorrentSessionStatusInfo? session;

  /// 非 null：此刻连不上，列种子按契约抛 [TorrentBackendUnreachable]。
  String? listFailure;
  final List<String> calls = <String>[];
  int closed = 0;

  TorrentSnapshot _snapshot(String hash) => TorrentSnapshot(
    hash: hash,
    name: '$name:$hash',
    progress: 1,
    phase: TorrentPhase.seeding,
    rawState: 'uploading',
    savePath: '/$name',
    contentPath: '/$name/$hash',
    amountLeft: 0,
  );

  @override
  Future<TorrentProbeOutcome> probeConnection() async {
    calls.add('probe');
    return TorrentProbeOutcome.ok(name);
  }

  @override
  Future<bool> prepareCategory(String category) async {
    calls.add('prepare');
    return true;
  }

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    calls.add('add');
    hashes.add(magnetOrUrl);
    return true;
  }

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async {
    calls.add('list');
    final String? failure = listFailure;
    if (failure != null) throw TorrentBackendUnreachable(failure);
    return <TorrentSnapshot>[
      for (final String h in this.hashes)
        if (torrentHashSelected(hashes, h)) _snapshot(h),
    ];
  }

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async {
    calls.add('files:$torrentId');
    return const <TorrentFileEntry>[];
  }

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async {
    calls.add('rename:$torrentId');
    return TorrentStorageResult(ok: true, path: newPath);
  }

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async {
    calls.add('move:$torrentId');
    return TorrentStorageResult(ok: true, path: newSavePath);
  }

  @override
  Future<bool> pauseTorrent(String torrentId) async {
    calls.add('pause:$torrentId');
    return hashes.contains(torrentId);
  }

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async {
    calls.add('session');
    return session;
  }

  @override
  void close() => closed++;
}

void main() {
  late _Recording embedded;
  late _Recording qb;
  late int primaryOpens;

  RoutedTorrentBackend routed({bool embeddedHolds = true}) {
    primaryOpens = 0;
    return RoutedTorrentBackend(
      primary: RoutedTorrentBackendMember('embedded', () {
        primaryOpens++;
        return embedded;
      }),
      holders: <RoutedTorrentBackendMember>[
        if (embeddedHolds)
          RoutedTorrentBackendMember('embedded', () => embedded),
        RoutedTorrentBackendMember('qbittorrent', () => qb),
      ],
      unreachable: const <String>[],
    );
  }

  setUp(() {
    embedded = _Recording('embedded', <String>{'aaa'});
    qb = _Recording('qbittorrent', <String>{'bbb', 'aaa'});
  });

  test('列表合并全部持有者，同一颗只记落点那一台', () async {
    final RoutedTorrentBackend backend = routed();
    final RoutedTorrentListing all = await backend.listTorrentsByBackend();
    expect(all.unreachable, isEmpty);
    expect(
      <String>[for (final s in all.torrents) '${s.backend}:${s.torrent.hash}'],
      <String>['embedded:aaa', 'qbittorrent:bbb'],
    );
    expect((await backend.listTorrents()).length, 2);
    backend.close();
  });

  test('单个种子的操作分派到它所在的那台', () async {
    final RoutedTorrentBackend backend = routed();
    expect(await backend.backendOf('BBB'), 'qbittorrent');
    expect(await backend.pauseTorrent('bbb'), isTrue);
    await backend.renameFile('bbb', 0, 'x.mkv');
    await backend.moveStorage('aaa', '/elsewhere');
    expect(qb.calls, containsAll(<String>['pause:bbb', 'rename:bbb']));
    expect(embedded.calls, contains('move:aaa'));
    expect(embedded.calls.where((String c) => c.startsWith('pause')), isEmpty);
    backend.close();
  });

  test('哪台都不认识的种子交给落点那一台按它的契约答', () async {
    final RoutedTorrentBackend backend = routed();
    expect(await backend.backendOf('zzz'), isNull);
    expect(await backend.pauseTorrent('zzz'), isFalse);
    expect(embedded.calls, contains('pause:zzz'));
    backend.close();
  });

  test('投递问落点那一台、用到时才建；建过之后它也进列表', () async {
    final RoutedTorrentBackend backend = routed(embeddedHolds: false);
    expect(backend.holders, <String>['qbittorrent']);
    expect(primaryOpens, 0, reason: '只列表不建落点那一台（不为列个表建会话）');
    await backend.listTorrents();
    expect(primaryOpens, 0);

    expect(await backend.addTorrent('ccc', category: 'c'), isTrue);
    expect(primaryOpens, 1);
    expect(embedded.calls, contains('add'));
    expect(qb.calls, isNot(contains('add')));
    expect(backend.holders, <String>['embedded', 'qbittorrent']);
    expect(await backend.backendOf('ccc'), 'embedded');
    backend.close();
    expect(embedded.closed, 1);
    expect(qb.closed, 1);
  });

  test('落点那一台本就是持有者时复用同一个连接', () async {
    final RoutedTorrentBackend backend = routed();
    await backend.prepareCategory('c');
    expect(primaryOpens, 0);
    expect(embedded.calls, contains('prepare'));
    backend.close();
  });

  group('某一颗种子的能力位与会话读数问它所在的那一台', () {
    // 落点是内置引擎（会话诊断 + 旧 DLL 缺暂停原语），qB 能力全齐。
    setUp(() {
      embedded = _Recording(
        'embedded',
        <String>{'aaa'},
        capabilities: TorrentBackendCapabilities.probed(
          pauseControl: false,
          detail: true,
        ).including(TorrentEngineFeature.localSessionDiagnostics),
        session: const TorrentSessionStatusInfo(listenPort: 1111),
      );
      qb = _Recording(
        'qbittorrent',
        <String>{'bbb'},
        capabilities: TorrentBackendCapabilities.all,
        session: const TorrentSessionStatusInfo(listenPort: 2222),
      );
    });

    test('qB 上的种子拿 qB 的能力与会话，不带本机会话诊断', () async {
      final RoutedTorrentBackend backend = routed();
      final TorrentBackendCapabilities caps = await backend.capabilitiesOf(
        'BBB',
      );
      expect(caps.has(TorrentEngineFeature.pause), isTrue);
      expect(caps.has(TorrentEngineFeature.localSessionDiagnostics), isFalse);
      final TorrentBackend owner = await backend.backendFor('bbb');
      expect(identical(owner, qb), isTrue);
      expect((await owner.sessionStatus())?.listenPort, 2222);
      expect(embedded.calls, isNot(contains('session')));
      // 顶层只含投递类能力位：落点内置引擎的本机会话诊断不会漏给 qB 上的种子。
      expect(
        backend.capabilities.has(TorrentEngineFeature.localSessionDiagnostics),
        isFalse,
      );
      expect(backend.capabilities.has(TorrentEngineFeature.metainfo), isTrue);
      backend.close();
    });

    test('内置引擎上的种子拿内置引擎的能力：缺暂停原语就不放行暂停', () async {
      final RoutedTorrentBackend backend = RoutedTorrentBackend(
        primary: RoutedTorrentBackendMember('qbittorrent', () => qb),
        holders: <RoutedTorrentBackendMember>[
          RoutedTorrentBackendMember('qbittorrent', () => qb),
          RoutedTorrentBackendMember('embedded', () => embedded),
        ],
        unreachable: const <String>[],
      );
      // 落点 qB 能力全齐，但顶层不含按种子的能力位：读错了最多是「不支持」。
      expect(backend.capabilities.has(TorrentEngineFeature.pause), isFalse);
      final TorrentBackendCapabilities caps = await backend.capabilitiesOf(
        'aaa',
      );
      expect(caps.has(TorrentEngineFeature.pause), isFalse);
      expect(caps.has(TorrentEngineFeature.localSessionDiagnostics), isTrue);
      expect(
        (await (await backend.backendFor('aaa')).sessionStatus())?.listenPort,
        1111,
      );
      backend.close();
    });

    test('种子在别的持有者上时不为读能力去建落点那一台', () async {
      final RoutedTorrentBackend backend = routed(embeddedHolds: false);
      expect(
        (await backend.capabilitiesOf('bbb')).has(TorrentEngineFeature.pause),
        isTrue,
      );
      expect(primaryOpens, 0);
      backend.close();
    });

    test('顶层能力位只含投递类、顶层会话读数恒为 null', () async {
      final RoutedTorrentBackend backend = RoutedTorrentBackend(
        primary: RoutedTorrentBackendMember('qbittorrent', () => qb),
        holders: <RoutedTorrentBackendMember>[
          RoutedTorrentBackendMember('qbittorrent', () => qb),
        ],
        unreachable: const <String>[],
      );
      expect(
        backend.capabilities,
        TorrentBackendCapabilities(<TorrentEngineFeature>{
          for (final TorrentEngineFeature f in TorrentEngineFeature.values)
            if (f.scope == TorrentFeatureScope.enqueue &&
                TorrentBackendCapabilities.all.has(f))
              f,
        }),
      );
      for (final TorrentEngineFeature f in TorrentEngineFeature.values) {
        if (f.scope == TorrentFeatureScope.holder) {
          expect(backend.capabilities.has(f), isFalse, reason: f.name);
        }
      }
      expect(await backend.sessionStatus(), isNull);
      expect(qb.calls, isNot(contains('session')));
      backend.close();
    });

    test('哪台都不认识的种子退回落点那一台（新任务就投在那里）', () async {
      final RoutedTorrentBackend backend = routed();
      expect(identical(await backend.backendFor('zzz'), embedded), isTrue);
      backend.close();
    });
  });

  group('一台持有者连不上（列种子抛 TorrentBackendUnreachable）', () {
    test('按后端列：其余几台照样列，连不上的那台随结果交出', () async {
      qb.listFailure = 'qb offline';
      final RoutedTorrentBackend backend = routed();
      final RoutedTorrentListing listing = await backend
          .listTorrentsByBackend();
      expect(
        <String>[
          for (final s in listing.torrents) '${s.backend}:${s.torrent.hash}',
        ],
        <String>['embedded:aaa'],
      );
      expect(listing.unreachable, <RoutedTorrentUnreachable>[
        (backend: 'qbittorrent', reason: 'qb offline'),
      ]);
      backend.close();
    });

    test('视图的 listTorrents 只交完整结果：全量不完整抛，按 hash 问且都找到才返回', () async {
      qb.listFailure = 'qb offline';
      final RoutedTorrentBackend backend = routed();
      await expectLater(
        backend.listTorrents(),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
      expect(
        <String>[
          for (final TorrentSnapshot t in await backend.listTorrents(
            hashes: <String>{'aaa'},
          ))
            t.hash,
        ],
        <String>['aaa'],
        reason: '要的那颗在问到的那台上：结果完整，连不上的那台不影响',
      );
      await expectLater(
        backend.listTorrents(hashes: <String>{'bbb'}),
        throwsA(isA<TorrentBackendUnreachable>()),
        reason: '没找到又有连不上的：不能答「没有」',
      );
      backend.close();
    });

    test('找得到的种子照样分派，不因另一台连不上失败', () async {
      embedded.listFailure = 'embedded offline';
      final RoutedTorrentBackend backend = routed();
      expect(await backend.backendOf('bbb'), 'qbittorrent');
      expect(await backend.pauseTorrent('bbb'), isTrue);
      expect(qb.calls, contains('pause:bbb'));
      backend.close();
    });

    test('问到的都没有、连不上的只有一台：在哪说不清，backendOf 抛，操作交给连不上的那台', () async {
      embedded.listFailure = 'embedded offline';
      final RoutedTorrentBackend backend = routed();
      await expectLater(
        backend.backendOf('zzz'),
        throwsA(isA<TorrentBackendUnreachable>()),
      );
      await backend.pauseTorrent('zzz');
      expect(embedded.calls, contains('pause:zzz'));
      expect(qb.calls, isNot(contains('pause:zzz')));
      backend.close();
    });

    test('连不上的不止一台：操作一律失败值、能力位为空，不落到落点那一台', () async {
      final _Recording host = _Recording('fushi_host', <String>{'ccc'})
        ..listFailure = 'host offline';
      embedded.listFailure = 'embedded offline';
      final RoutedTorrentBackend backend = RoutedTorrentBackend(
        primary: RoutedTorrentBackendMember('embedded', () => embedded),
        holders: <RoutedTorrentBackendMember>[
          RoutedTorrentBackendMember('embedded', () => embedded),
          RoutedTorrentBackendMember('qbittorrent', () => qb),
          RoutedTorrentBackendMember('fushi_host', () => host),
        ],
        unreachable: const <String>[],
      );
      expect(await backend.pauseTorrent('zzz'), isFalse);
      expect((await backend.renameFile('zzz', 0, 'x.mkv')).ok, isFalse);
      expect(
        await backend.capabilitiesOf('zzz'),
        TorrentBackendCapabilities.none,
      );
      for (final _Recording r in <_Recording>[embedded, qb, host]) {
        expect(
          r.calls.where((String c) => c.endsWith(':zzz')),
          isEmpty,
          reason: r.name,
        );
      }
      backend.close();
    });
  });
}
