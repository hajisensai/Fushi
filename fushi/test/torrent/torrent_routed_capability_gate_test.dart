// app 层按种子的能力闸门（任务面板暂停 / 恢复、删除计划摘种子）问的是**种子所在那台**
// 后端，不是新任务落点那一台（BUG-5731 复审）。两台持有者、能力位互相错开：
// 闸门读回落点那一台的能力（或视图顶层）时，「能做的被拦」或「不能做的被放行」
// 必有一条红。单持有者视图下两条路径没有区别，所以这里一律用双持有者。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/torrent/anime_download_plan.dart';
import 'package:fushi/src/media/torrent/anime_download_service.dart';
import 'package:fushi/src/media/torrent/torrent_pause_control.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/routed_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';

const String _kOnEmbedded = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String _kOnQb = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// 内置引擎（旧 DLL）：缺暂停原语，也不宣告摘种子。
final TorrentBackendCapabilities _kEmbeddedCaps = TorrentBackendCapabilities(
  TorrentBackendCapabilities.probed(
    pauseControl: false,
    detail: true,
  ).features.difference(<TorrentEngineFeature>{TorrentEngineFeature.removal}),
);

/// 记录调用的内存后端：持有 [hashes] 这几颗种子。
final class _Holder
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _Holder(this.hashes, this.capabilities);

  final Set<String> hashes;

  @override
  final TorrentBackendCapabilities capabilities;

  final List<String> calls = <String>[];

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      TorrentProbeOutcome.ok('fake');

  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async => false;

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async => <TorrentSnapshot>[
    for (final String h in this.hashes)
      if (torrentHashSelected(hashes, h))
        TorrentSnapshot(
          hash: h,
          name: h,
          progress: 0.5,
          phase: TorrentPhase.downloading,
          savePath: '/dl',
          contentPath: '/dl/$h',
          amountLeft: 1,
        ),
  ];

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async =>
      const <TorrentFileEntry>[];

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async => const TorrentStorageResult(ok: false);

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async => const TorrentStorageResult(ok: false);

  @override
  Future<bool> pauseTorrent(String torrentId) async {
    calls.add('pause:$torrentId');
    return true;
  }

  @override
  Future<bool> resumeTorrent(String torrentId) async {
    calls.add('resume:$torrentId');
    return true;
  }

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async {
    calls.add('remove:$torrentId');
    return hashes.remove(torrentId);
  }

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async => null;

  @override
  void close() {}
}

void main() {
  late _Holder embedded;
  late _Holder qb;

  /// 两台都持有内容；[primary] 是新任务落点。
  RoutedTorrentBackend routed({required String primary}) {
    final RoutedTorrentBackendMember embeddedMember =
        RoutedTorrentBackendMember('embedded', () => embedded);
    final RoutedTorrentBackendMember qbMember = RoutedTorrentBackendMember(
      QbConnectionConfig.backendQbittorrent,
      () => qb,
    );
    return RoutedTorrentBackend(
      primary: primary == 'embedded' ? embeddedMember : qbMember,
      holders: <RoutedTorrentBackendMember>[qbMember, embeddedMember],
      unreachable: const <String>[],
    );
  }

  setUp(() {
    embedded = _Holder(<String>{_kOnEmbedded}, _kEmbeddedCaps);
    qb = _Holder(<String>{_kOnQb}, TorrentBackendCapabilities.all);
  });

  group('任务面板暂停 / 恢复', () {
    test('落点 qB 能力全齐、种子在缺暂停原语的内置引擎上：不摆按钮、动作被拦', () async {
      final RoutedTorrentBackend backend = routed(primary: 'qbittorrent');
      expect(
        await probeTorrentPauseSupport(backend, <String>[_kOnEmbedded, _kOnQb]),
        <String, bool>{_kOnEmbedded: false, _kOnQb: true},
      );
      expect(
        await setTorrentPaused(backend, _kOnEmbedded, pause: true),
        TorrentPauseOutcome.unsupported,
      );
      expect(embedded.calls, isEmpty);
      expect(qb.calls, isEmpty);
      backend.close();
    });

    test('落点是缺暂停原语的内置引擎、种子在 qB 上：照样能暂停，分派到 qB', () async {
      final RoutedTorrentBackend backend = routed(primary: 'embedded');
      expect(
        await probeTorrentPauseSupport(backend, <String>[_kOnQb]),
        <String, bool>{_kOnQb: true},
      );
      expect(
        await setTorrentPaused(backend, _kOnQb, pause: true),
        TorrentPauseOutcome.done,
      );
      expect(
        await setTorrentPaused(backend, _kOnQb, pause: false),
        TorrentPauseOutcome.done,
      );
      expect(qb.calls, <String>['pause:$_kOnQb', 'resume:$_kOnQb']);
      expect(embedded.calls, isEmpty);
      backend.close();
    });
  });

  group('删除计划时摘种子', () {
    late Directory tempDir;
    late AnimeDownloadPlanStore store;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('routed_capability_gate');
      store = AnimeDownloadPlanStore(
        baseDir: Directory(p.join(tempDir.path, 'anime_downloads')),
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    AnimeDownloadService service({required String primary}) =>
        AnimeDownloadService(
          store: store,
          configProvider: () => const QbConnectionConfig(
            baseUrl: 'http://127.0.0.1:8080',
            username: 'admin',
            password: 'secret',
          ),
          importer: (AnimeDownloadPlan plan, List<String> videos) async => null,
          backendFactory: (QbConnectionConfig _) => routed(primary: primary),
          interval: const Duration(hours: 1),
        );

    AnimeDownloadPlan plan(String id) => AnimeDownloadPlan(
      id: id,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      seriesTitle: 'Show',
      torrentTitle: '[Sub] Show 01',
      magnet: 'magnet:?xt=urn:btih:$id',
      qbCategory: 'hibiki',
    );

    test('落点 qB 能摘、种子在不宣告摘种子的内置引擎上：不发删除、如实报后端不可用', () async {
      await store.save(plan(_kOnEmbedded));
      final AnimeDownloadPlanDeleteResult result = await service(
        primary: QbConnectionConfig.backendQbittorrent,
      ).deletePlan(_kOnEmbedded);
      expect(result.planRemoved, isTrue);
      expect(result.backendUnavailable, isTrue);
      expect(embedded.calls, isEmpty);
      expect(qb.calls, isEmpty);
    });

    test('落点内置引擎不能摘、种子在 qB 上：照样摘掉，分派到 qB', () async {
      await store.save(plan(_kOnQb));
      final AnimeDownloadPlanDeleteResult result = await service(
        primary: 'embedded',
      ).deletePlan(_kOnQb);
      expect(result.planRemoved, isTrue);
      expect(result.backendUnavailable, isFalse);
      expect(qb.calls, <String>['remove:$_kOnQb']);
      expect(embedded.calls, isEmpty);
    });
  });
}
