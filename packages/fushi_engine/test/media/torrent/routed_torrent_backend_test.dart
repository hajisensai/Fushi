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
  _Recording(this.name, this.hashes);

  final String name;
  final Set<String> hashes;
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
    final List<RoutedTorrentSnapshot> all = await backend
        .listTorrentsByBackend();
    expect(
      <String>[for (final s in all) '${s.backend}:${s.torrent.hash}'],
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

  test('逐台探测持有者', () async {
    final RoutedTorrentBackend backend = routed();
    expect(
      <String>[
        for (final RoutedTorrentProbe p in await backend.probeHolders())
          '${p.backend}:${p.outcome.ok}',
      ],
      <String>['embedded:true', 'qbittorrent:true'],
    );
    backend.close();
  });
}
