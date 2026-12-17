/// 「从所有设备删除」在互联通道上的 **client→host 推送**端到端测试。
///
/// 覆盖 [SyncOrchestrator]._pushDeletionTombstonesLive + 新增的视频删除四层
/// （[VideoDeletionHost] / `DELETE /api/library/videos/<id>` /
/// [InterconnectSyncBackend.deleteRemoteVideo]）。
///
/// 此前互联通道是 GET-only：client 勾了「从所有设备删除」只在本地写一条墓碑，没有任何
/// 人发布，对端 host 完全不受影响。这些用例钉住修复后的行为，以及三条不能被后续改动
/// 破坏的不变量：
/// 1. host 用户**自己导入的原始视频文件不删**（只回收 app 自己拥有的字节）；
/// 2. 互联推送**不碰墓碑行的 `remotePublishedAt`**（那是云通道的账，污染它会让只连云的
///    第三台设备永远收不到这次删除）；
/// 3. host 删除后写自己的墓碑，链路能继续传播到第三台设备。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/deletion_push_ledger.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../support/app_host_test_assembly.dart';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 旧版本 host：实现主接口但**不**实现 [VideoDeletionHost]，用来钉能力探测降级。
/// DELETE 路由在调 deleteVideo 之前就 `is!` 判掉并返 404，故这里一个方法都不用真写。
class _LegacyHostWithoutVideoDelete implements FushiLibraryHostService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not needed here');
}

class _PartialDeleteBackend extends InterconnectSyncBackend {
  _PartialDeleteBackend()
    : super.withProbe((String url, String token) async => true);

  final Map<String, int> calls = <String, int>{};
  @override
  Future<bool> deleteRemoteVideo(String id) async {
    final int count = calls.update(
      id,
      (int value) => value + 1,
      ifAbsent: () => 1,
    );
    if (count == 1 && id == 'video/retry') {
      throw const SocketException('not delivered');
    }
    final bool supported = await super.deleteRemoteVideo(id);
    if (count == 1 && id == 'video/lost') {
      throw const SocketException('lost response after commit');
    }
    return supported;
  }
}

/// 不发删除回执的老 host：[receipts] 为 false 时探不到 host 时钟，DELETE 不带操作头。
/// 翻成 true = 这台 host 升级了。
class _ReceiptlessHostBackend extends _PartialDeleteBackend {
  bool receipts = false;

  @override
  Future<int?> deletionReceiptClock(InterconnectHostPin pin) async =>
      receipts ? super.deletionReceiptClock(pin) : null;
}

Future<InterconnectSyncBackend> _buildClientBackend({
  InterconnectSyncBackend? instance,
  required String base,
  required String token,
}) async {
  final FushiDatabase db = _memDb();
  addTearDown(db.close);
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.applyManualFushiClientToken(token);
  final InterconnectSyncBackend backend =
      instance ??
      InterconnectSyncBackend.withProbe((String u, String t) async => true);
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

SyncOrchestrator _orchestrator({
  required FushiDatabase db,
  required SyncRemote backend,
  required Directory tmp,
}) => SyncOrchestrator(
  db: db,
  backend: backend,
  dictionaryResourceRoot: tmp,
  audioDatabaseRoot: tmp,
  tempDir: tmp,
  enabled: const <SyncToggle>{SyncToggle.favorites},
);

void main() {
  late Directory work;
  late FushiSyncServer server;
  late FushiDatabase hostDb;
  late Directory hostUploads;
  late String base;
  const String token = 'delete-push-token';

  /// host 用户自己导入的原片（**不在** uploadedVideoRoot 下）。
  late File hostOwnVideo;

  setUp(() async {
    work = await Directory.systemTemp.createTemp('delete_push_');
    // host 删有声书会回收它的持久目录（AudiobookRepository.deleteAudiobookIdentity），
    // 与真实宿主一样要装配文档根（服务端 host_bindings / app 启动各装一次）。
    final Directory hostDocuments = Directory(p.join(work.path, 'host_docs'))
      ..createSync(recursive: true);
    AudiobookStorage.documentsRootResolver = () async => hostDocuments;
    hostDb = _memDb();
    hostUploads = Directory(p.join(work.path, 'host_uploads'))
      ..createSync(recursive: true);
    hostOwnVideo = File(p.join(work.path, 'my_own_movie.mp4'))
      ..writeAsBytesSync(<int>[9, 9, 9, 9]);
    final LocalLibraryHostService libSvc = partialLibraryHost(
      database: () => hostDb,
      dictionaryResourceRoot: Directory(work.path),
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
      uploadedVideoRoot: hostUploads,
    );
    server = partialSyncServer(
      syncDataDir: p.join(work.path, 'server_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: libSvc,
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    await server.stop();
    await hostDb.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  test('client 删视频（syncEverywhere）推送到 host：库里没了，原始视频文件保留', () async {
    // host 库里有这个视频，videoPath 指向 host 用户自己的原片。
    await hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/mine',
        title: 'Mine',
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
      ),
    );

    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    // 用户在 client 上选「从所有设备删除」→ 各删除路径写下这条墓碑。
    final int deletedAt = DateTime.now().millisecondsSinceEpoch - 1000;
    await localDb.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/mine',
      deletedAt,
    );

    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      db: localDb,
      backend: backend,
      tmp: work,
    ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});

    // host 库里这条真的没了。
    expect(await hostDb.allVideoBooks(), isEmpty);
    // 不变量 ①：host 用户自己的原片一个字节都没动。删的是库条目，不是用户的媒体文件。
    expect(
      hostOwnVideo.existsSync(),
      isTrue,
      reason: '远端删除绝不能删掉 host 用户自己导入的原始视频文件',
    );
    expect(hostOwnVideo.readAsBytesSync(), <int>[9, 9, 9, 9]);
    // 不变量 ③：host 写了自己的墓碑，第三台设备下轮同步照常收到确认提示。
    final List<SyncDeletionTombstoneRow> hostTombs = await hostDb
        .getSyncDeletionTombstones();
    expect(
      hostTombs
          .where(
            (SyncDeletionTombstoneRow r) =>
                r.mediaType == SyncTombstoneKind.video.dbValue &&
                r.itemKey == 'video/mine',
          )
          .length,
      1,
      reason: 'host 删除后必须记墓碑，否则删除传播在 host 这里断链',
    );
  });

  test('推送不碰 remotePublishedAt：云通道的账不被互联污染', () async {
    await hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/mine',
        title: 'Mine',
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
      ),
    );

    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/mine',
      DateTime.now().millisecondsSinceEpoch - 1000,
    );

    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    await _orchestrator(db: localDb, backend: backend, tmp: work).runKinds(
      SyncRunReport(),
      const <SyncKindId>{SyncKindId.deletionTombstones},
    );

    // 不变量 ②：互联推送成功后，墓碑行的 remotePublishedAt 必须仍是 0。
    // 它一旦被标非 0，云通道 syncDeletionTombstones 的 `remotePublishedAt == 0` 过滤
    // 就会永远跳过这条 —— 只连云备份的第三台设备再也收不到这次删除。
    final List<SyncDeletionTombstoneRow> local = await localDb
        .getSyncDeletionTombstones();
    expect(
      local.single.remotePublishedAt,
      0,
      reason: '互联推送与云发布必须各记各的账（推送基线走 preferences）',
    );
    // 互联自己的账：推送基线已推进（下轮不再重推这条）。
    expect(
      await SyncRepository(localDb).getDeletionTombstonesPushBaselineMs(),
      greaterThan(0),
    );
  });

  test('推送后基线推进：第二轮不再重复删（host 已空也不报错）', () async {
    await hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/mine',
        title: 'Mine',
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
      ),
    );
    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/mine',
      DateTime.now().millisecondsSinceEpoch - 1000,
    );
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncOrchestrator orch = _orchestrator(
      db: localDb,
      backend: backend,
      tmp: work,
    );

    await orch.runKinds(SyncRunReport(), const <SyncKindId>{
      SyncKindId.deletionTombstones,
    });
    final int firstBaseline = await SyncRepository(
      localDb,
    ).getDeletionTombstonesPushBaselineMs();
    expect(firstBaseline, greaterThan(0));

    // host 这时又自己导入了同 uid 的视频（模拟「删后重加」）。第二轮推送必须**不**再删它
    // ——那条墓碑的 deletedAt 已在基线之下，不再是新闻。
    await hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/mine',
        title: 'Mine Again',
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
      ),
    );
    final SyncRunReport second = SyncRunReport();
    await orch.runKinds(second, const <SyncKindId>{
      SyncKindId.deletionTombstones,
    });
    expect(
      (await hostDb.allVideoBooks()).length,
      1,
      reason: '基线之下的旧墓碑不该反复删掉 host 上重新加回来的条目',
    );
  });

  test('部分成功、未送达、丢回包：同键重新导入后只删除未送达的一项', () async {
    final FushiDatabase local = _memDb();
    addTearDown(local.close);
    final _PartialDeleteBackend backend = _PartialDeleteBackend();
    await _buildClientBackend(base: base, token: token, instance: backend);
    Future<void> add(String id, {bool fresh = false}) async {
      await hostDb.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: id,
          title: fresh ? 'new' : 'old',
          videoPath: rootRegistry.toStored(hostOwnVideo.path),
          // 旧时刻下仍须靠回执去重，不能只依赖时钟。
          localAddedAt: const Value<int?>(1),
        ),
      );
    }

    final int at = DateTime.now().millisecondsSinceEpoch - 1000;
    for (final String id in <String>['video/ok', 'video/lost', 'video/retry']) {
      await add(id);
      await local.writeSyncDeletionTombstone(
        SyncTombstoneKind.video.dbValue,
        id,
        at,
      );
    }
    Future<SyncRunReport> run() async {
      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        db: local,
        backend: backend,
        tmp: work,
      ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});
      return report;
    }

    expect((await run()).errors, isNotEmpty);
    expect((await hostDb.allVideoBooks()).single.bookUid, 'video/retry');
    await add('video/ok', fresh: true);
    await add('video/lost', fresh: true);
    expect((await run()).errors, isEmpty);
    expect((await run()).errors, isEmpty);
    expect(backend.calls, <String, int>{
      'video/ok': 1,
      'video/lost': 2,
      'video/retry': 2,
    });
    expect(
      (await hostDb.allVideoBooks()).map((VideoBookRow row) => row.bookUid),
      unorderedEquals(<String>['video/ok', 'video/lost']),
    );
  });

  // 拍板 pr5155a：老 host 上「发了但没回包」不是一个读到就抛错的终态。
  test('老 host 丢回包 / 未送达：按 host 墓碑了结，了结不了的不阻塞别的删除，'
      'host 升级后带回执重发', () async {
    final FushiDatabase local = _memDb();
    addTearDown(local.close);
    final _ReceiptlessHostBackend backend = _ReceiptlessHostBackend();
    await _buildClientBackend(base: base, token: token, instance: backend);
    Future<void> hostAdd(String id) => hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: id,
        title: id,
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
        localAddedAt: const Value<int?>(1),
      ),
    );
    Future<void> localDelete(String id) => local.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      id,
      DateTime.now().millisecondsSinceEpoch - 1000,
    );
    Future<SyncRunReport> run() async {
      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        db: local,
        backend: backend,
        tmp: work,
      ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});
      return report;
    }

    Future<List<String>> hostVideos() async => <String>[
      for (final VideoBookRow row in await hostDb.allVideoBooks()) row.bookUid,
    ];

    for (final String id in <String>['video/lost', 'video/retry']) {
      await hostAdd(id);
      await localDelete(id);
    }
    // 第一轮：一条删成了但回包丢了，一条根本没送到。两条都是真的网络失败，如实报。
    expect((await run()).errors, hasLength(2));
    expect(await hostVideos(), <String>['video/retry']);
    expect(
      await SyncRepository(local).getDeletionTombstonesPushBaselineMs(),
      0,
    );

    // 第二轮（host 仍是老版本）：丢回包那条在 host 墓碑里 → 了结；没送到那条没有任何
    // 证据 → 不重发、不抛错，只记一条「对端版本过旧」。期间新删的照常推出去。
    await hostAdd('video/later');
    await localDelete('video/later');
    final SyncRunReport second = await run();
    expect(
      second.peerGaps.map((SyncPeerGap g) => (g.dimension, g.outdated)),
      <(SyncPeerGapDimension, bool)>[
        (SyncPeerGapDimension.deletionReceipts, true),
      ],
      reason: '${second.errors}',
    );
    expect(second.errors, <String>[second.peerGaps.single.message]);
    expect(await hostVideos(), <String>['video/retry']);
    expect(backend.calls, <String, int>{
      'video/lost': 1,
      'video/retry': 1,
      'video/later': 1,
    });
    expect(
      await SyncRepository(local).getDeletionTombstonesPushBaselineMs(),
      greaterThan(0),
      reason: '了结不了的那条不能拖住整批基线',
    );

    // 再跑多少轮都一样：不重发、不累积错误。
    final SyncRunReport third = await run();
    expect(third.errors, <String>[third.peerGaps.single.message]);
    expect(backend.calls['video/retry'], 1);

    // host 升级到发回执：那条落在基线之下的未了结操作照样被捡起来，带回执重发。
    backend.receipts = true;
    expect((await run()).errors, isEmpty);
    expect(await hostVideos(), isEmpty);
    expect(backend.calls['video/retry'], 2);
    // 了结之后不再碰它。
    await hostAdd('video/retry');
    final SyncRunReport last = await run();
    expect(last.errors, isEmpty);
    expect(last.peerGaps, isEmpty);
    expect(backend.calls['video/retry'], 2);
    expect(await hostVideos(), <String>['video/retry']);
  });

  test('待回包的操作遇上不再发回执的 host：归入结果不明，不原样重发', () async {
    final FushiDatabase local = _memDb();
    addTearDown(local.close);
    final _ReceiptlessHostBackend backend = _ReceiptlessHostBackend()
      ..receipts = true;
    await _buildClientBackend(base: base, token: token, instance: backend);
    await hostDb.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/retry',
        title: 'old',
        videoPath: rootRegistry.toStored(hostOwnVideo.path),
        localAddedAt: const Value<int?>(1),
      ),
    );
    await local.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/retry',
      DateTime.now().millisecondsSinceEpoch - 1000,
    );
    Future<SyncRunReport> run() async {
      final SyncRunReport report = SyncRunReport();
      await _orchestrator(
        db: local,
        backend: backend,
        tmp: work,
      ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});
      return report;
    }

    expect((await run()).errors, hasLength(1));
    backend.receipts = false;
    final SyncRunReport report = await run();
    expect(report.errors, <String>[report.peerGaps.single.message]);
    expect(
      report.peerGaps.single.dimension,
      SyncPeerGapDimension.deletionReceipts,
    );
    expect(backend.calls['video/retry'], 1);
    expect((await hostDb.allVideoBooks()).single.bookUid, 'video/retry');
  });

  test('删除推送账本：一个操作同一时刻只占一个状态', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    const String op = 'op';
    Future<DeletionPushState> reloaded() async =>
        (await DeletionPushLedger.load(db, 'host')).stateOf(op);
    final DeletionPushLedger ledger = await DeletionPushLedger.load(db, 'host');
    expect(ledger.stateOf(op), isA<DeletionPushUnsent>());
    expect(ledger.isOpen(op), isFalse);

    await ledger.mark(op, const DeletionPushUnacknowledged(), deletedAt: 5);
    expect(await reloaded(), isA<DeletionPushUnacknowledged>());
    expect(ledger.isOpen(op), isTrue);

    await ledger.mark(op, const DeletionPushPending(42), deletedAt: 5);
    expect(
      await reloaded(),
      isA<DeletionPushPending>().having(
        (DeletionPushPending s) => s.hostCutoff,
        'hostCutoff',
        42,
      ),
    );

    await ledger.mark(op, const DeletionPushConfirmed(), deletedAt: 5);
    expect(await reloaded(), isA<DeletionPushConfirmed>());
    expect(ledger.isOpen(op), isFalse);
    // 另一台 host 名下是另一本账。
    expect(
      (await DeletionPushLedger.load(db, 'other')).stateOf(op),
      isA<DeletionPushUnsent>(),
    );
    // 落库的只有「已确认」这一行，没有残留的待确认 / 结果不明。
    final List<SyncBaselineRow> rows = await db.select(db.syncBaselines).get();
    expect(rows.map((SyncBaselineRow r) => r.dimension), <String>[
      '${DeletionPushLedger.confirmedDimension}@host',
    ]);

    expect(
      resolveUnacknowledged(hostHasTombstone: true, hostIssuesReceipts: false),
      UnacknowledgedDeletionStep.confirm,
    );
    expect(
      resolveUnacknowledged(hostHasTombstone: false, hostIssuesReceipts: true),
      UnacknowledgedDeletionStep.resendWithReceipt,
    );
    expect(
      resolveUnacknowledged(hostHasTombstone: false, hostIssuesReceipts: false),
      UnacknowledgedDeletionStep.park,
    );
  });

  test('收藏词/收藏句墓碑无互联删除通道：跳过且不阻塞基线推进', () async {
    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.writeSyncDeletionTombstone(
      SyncTombstoneKind.favoriteword.dbValue,
      'ねこ',
      DateTime.now().millisecondsSinceEpoch - 1000,
    );

    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      db: localDb,
      backend: backend,
      tmp: work,
    ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});

    // 聚合通道按设计不传播删除，这里如实跳过：不报错，也不为一件永远做不成的事
    // 把基线永久卡住（那会让书/视频的删除每轮无谓重推）。
    expect(report.errors, isEmpty);
    expect(
      await SyncRepository(localDb).getDeletionTombstonesPushBaselineMs(),
      greaterThan(0),
    );
  });

  test('旧 host 不支持视频删除：DELETE 返 404，client 判 false，基线仍推进', () async {
    // 换一台「旧版本」host（不实现 VideoDeletionHost）。
    final FushiSyncServer legacy = partialSyncServer(
      syncDataDir: p.join(work.path, 'legacy_data'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: _LegacyHostWithoutVideoDelete(),
    );
    await legacy.start();
    addTearDown(legacy.stop);
    final String legacyBase = 'http://127.0.0.1:${legacy.port}';

    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: legacyBase,
      token: token,
    );

    // client 侧能力探测：404 → false（而不是抛异常）。
    expect(await backend.deleteRemoteVideo('video/whatever'), isFalse);

    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/mine',
      DateTime.now().millisecondsSinceEpoch - 1000,
    );
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      db: localDb,
      backend: backend,
      tmp: work,
    ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});

    // 能力缺失如实记进 report（用户/日志可见），但不是暂时性故障，故不阻塞基线：
    // 否则书/有声书的删除会被一条永远推不成的视频删除拖着每轮重推。
    // 这台 host 是现版本 server 跑着不带视频删除的实现：能力位 `videoDeletion` 在、
    // 但为 false → 记「对端不支持」（升级解决不了），每轮至多一条（拍板
    // other-sync-peer-version-errors）。真正的旧版本（没有这一位）记「版本过旧」，见
    // sync_peer_gap_test.dart。
    final List<SyncPeerGap> videoGaps = <SyncPeerGap>[
      for (final SyncPeerGap g in report.peerGaps)
        if (g.dimension == SyncPeerGapDimension.videoDeletion) g,
    ];
    expect(videoGaps, hasLength(1), reason: '${report.errors}');
    expect(videoGaps.single.outdated, isFalse);
    expect(
      report.errors.where((String e) => e == videoGaps.single.message),
      hasLength(1),
      reason: '对端不支持必须留下可见记录，不能静默吞掉',
    );
    expect(
      await SyncRepository(localDb).getDeletionTombstonesPushBaselineMs(),
      greaterThan(0),
    );
  });

  /// host 上 [kind]/[key] 的同步删除墓碑条数。
  Future<int> hostTombstoneCount(SyncTombstoneKind kind, String key) async =>
      (await hostDb.getSyncDeletionTombstones())
          .where(
            (SyncDeletionTombstoneRow r) =>
                r.mediaType == kind.dbValue && r.itemKey == key,
          )
          .length;

  /// client 写一条 [kind]/[key] 墓碑并跑一轮互联推送。
  Future<SyncRunReport> pushClientTombstone(
    SyncTombstoneKind kind,
    String key,
  ) async {
    final FushiDatabase localDb = _memDb();
    addTearDown(localDb.close);
    await localDb.writeSyncDeletionTombstone(
      kind.dbValue,
      key,
      DateTime.now().millisecondsSinceEpoch - 1000,
    );
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    final SyncRunReport report = SyncRunReport();
    await _orchestrator(
      db: localDb,
      backend: backend,
      tmp: work,
    ).runKinds(report, const <SyncKindId>{SyncKindId.deletionTombstones});
    return report;
  }

  // BUG-2945：书 / 有声书 / 纯 SRT 书在 host 上被删后，host 此前不写同步墓碑，
  // 第三台设备拉 /api/tombstones 什么都拿不到——「从所有设备删除」只删了两端。
  test('client 删书推送到 host：host 删行并写自己的 book 墓碑', () async {
    final String extractDir = p.join(work.path, 'host_books', 'bk-1');
    Directory(extractDir).createSync(recursive: true);
    await hostDb.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'bk-1',
        title: 'Book One',
        epubPath: p.join(extractDir, 'original.epub'),
        extractDir: rootRegistry.toStored(extractDir),
        chapterCount: 1,
        chaptersJson: '["c"]',
        importedAt: 0,
      ),
    );

    final SyncRunReport report = await pushClientTombstone(
      SyncTombstoneKind.book,
      'bk-1',
    );

    expect(report.errors, isEmpty);
    expect(await hostDb.getAllEpubBooks(), isEmpty);
    expect(
      await hostTombstoneCount(SyncTombstoneKind.book, 'bk-1'),
      1,
      reason: 'host 删书后必须记同步墓碑，否则删除传播在 host 这里断链',
    );
  });

  // BUG-3508 审查跟进：远端占位卡在墓碑送达后就不再藏这个键，前提是送达之后拿到的
  // 清单一定是删除之后取的——删除成功必须通知清单缓存作废（provider 订阅本计数）。
  test('host 删除成功才推进 remoteLibraryMutationRevision；不支持的删除不推进', () async {
    await hostDb.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'bk-rev',
        title: 'Book Rev',
        epubPath: p.join(work.path, 'x.epub'),
        extractDir: null,
        chapterCount: 1,
        chaptersJson: '["c"]',
        importedAt: 0,
      ),
    );
    final InterconnectSyncBackend backend = await _buildClientBackend(
      base: base,
      token: token,
    );
    expect(backend.remoteLibraryMutationRevision.value, 0);
    await backend.deleteRemoteBook('bk-rev');
    expect(backend.remoteLibraryMutationRevision.value, 1);
    expect(await hostDb.getAllEpubBooks(), isEmpty);

    final FushiSyncServer legacy = partialSyncServer(
      syncDataDir: p.join(work.path, 'legacy_rev'),
      port: 0,
      token: token,
      allowLan: false,
      libraryService: _LegacyHostWithoutVideoDelete(),
    );
    await legacy.start();
    addTearDown(legacy.stop);
    final InterconnectSyncBackend old = await _buildClientBackend(
      base: 'http://127.0.0.1:${legacy.port}',
      token: token,
    );
    expect(await old.deleteRemoteVideo('video/whatever'), isFalse);
    expect(
      old.remoteLibraryMutationRevision.value,
      0,
      reason: 'host 没删掉，清单仍然有效',
    );
  });

  test('client 删有声书推送到 host：host 只写 audiobook 墓碑（关联 SRT 不另写）', () async {
    await hostDb.upsertAudiobook(
      AudiobooksCompanion.insert(
        bookKey: 'ab-1',
        alignmentFormat: 'srt',
        alignmentPath: rootRegistry.toStored(p.join(work.path, 'ab-1.srt')),
      ),
    );
    await hostDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srtbook_epub_ab-1',
        title: 'AB One',
        srtPath: rootRegistry.toStored(p.join(work.path, 'ab-1.srt')),
        importedAt: 0,
        bookKey: const Value<String>('ab-1'),
      ),
    );

    final SyncRunReport report = await pushClientTombstone(
      SyncTombstoneKind.audiobook,
      'ab-1',
    );

    expect(report.errors, isEmpty);
    expect(await hostDb.getAllAudiobooks(), isEmpty);
    expect(await hostDb.getAllSrtBooks(), isEmpty);
    expect(await hostTombstoneCount(SyncTombstoneKind.audiobook, 'ab-1'), 1);
    // 关联 SRT 书身份是 bookKey，已由 audiobook 墓碑覆盖；再写 srtbook 会让
    // 对端弹两条重复确认（srt_book_repository standalone 判据）。
    expect(
      await hostTombstoneCount(SyncTombstoneKind.srtbook, 'srtbook_epub_ab-1'),
      0,
    );
  });

  test('client 删纯 SRT 书推送到 host：host 写 srtbook 墓碑', () async {
    await hostDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srt-solo',
        title: 'Solo',
        srtPath: rootRegistry.toStored(p.join(work.path, 'solo.srt')),
        importedAt: 0,
      ),
    );

    final SyncRunReport report = await pushClientTombstone(
      SyncTombstoneKind.srtbook,
      'srt-solo',
    );

    expect(report.errors, isEmpty);
    expect(await hostDb.getAllSrtBooks(), isEmpty);
    expect(await hostTombstoneCount(SyncTombstoneKind.srtbook, 'srt-solo'), 1);
  });

  test('DELETE /api/library/videos/<id> 路径穿越拒绝', () async {
    final HttpClient client = HttpClient();
    addTearDown(client.close);
    final HttpClientRequest req = await client.deleteUrl(
      Uri.parse('$base/api/library/videos/..%2Fetc%2Fpasswd'),
    );
    req.headers.set(
      HttpHeaders.authorizationHeader,
      'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    expect(res.statusCode, 400);
  });
}
