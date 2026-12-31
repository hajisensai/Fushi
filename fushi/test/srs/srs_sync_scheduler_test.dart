// 复习同步调度：用现有同步后端跑同步 v2（srsSync2Round）、成功后 anchorTime、后端拿不到服务器
// 时间时照常同步只是不校时、位置要求更新版本时停写并只提示一次、系统时间不准只提示一次、进复习
// tab 的 60 秒节流、没配置后端时什么都不做、用户加的文件夹位置（不可用只记 folderErrors，不算失败）；
// 以及「常规同步每条通道成功后调后置步骤」这条接线。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/ast/ast.dart'
    show BlockFunctionBody, FunctionBody;
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/srs/srs_interconnect_watch.dart' show SrsLocalPush;
import 'package:fushi/src/srs/srs_sync_progress.dart';
import 'package:fushi/src/srs/srs_sync_scheduler.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_collection_binding.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_runner.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_engine/srs/sync2/srs_sync4_steps.dart'
    show srsSync4ForgetLocation;
import 'package:fushi_engine/sync/local_directory_asset_store.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';
import 'srs_test_support.dart';

/// 列目录不带修改时间的后端（拿不到服务器时间）。
class _NoTimeStore implements SyncAssetStore {
  _NoTimeStore(this.inner);

  final SyncAssetStore inner;

  AssetEntry _strip(AssetEntry e) => AssetEntry(
    id: e.id,
    name: e.name,
    isFolder: e.isFolder,
    sizeBytes: e.sizeBytes,
  );

  @override
  Future<String> ensureNamespace(String name) => inner.ensureNamespace(name);
  @override
  Future<String> ensureFolder(String parentId, String name) =>
      inner.ensureFolder(parentId, name);
  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async =>
      (await inner.listChildren(namespaceId)).map(_strip).toList();
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    final AssetEntry? e = await inner.findAsset(namespaceId, name);
    return e == null ? null : _strip(e);
  }

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) => inner.putAsset(namespaceId, name, file, onProgress: onProgress);
  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  }) => inner.getAsset(assetId, destination, onProgress: onProgress);
  @override
  Future<Uint8List?> getBytesAsset(String assetId) =>
      inner.getBytesAsset(assetId);
  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => inner.putBytesAsset(namespaceId, name, bytes);
  @override
  Future<Object?> getJsonAsset(String assetId) => inner.getJsonAsset(assetId);
  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      inner.putJsonAsset(namespaceId, name, json);
  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      inner.deleteAsset(id, isFolder: isFolder);
}

/// 只有 [backend] 这一条已认证通道的通道运行器（[SrsSyncScheduler.autoPush] 用）。
SrsChannelRunner _oneChannel(SyncAssetStore backend) =>
    (Future<void> Function(SyncAssetStore) body) async {
      await body(backend);
      return (ran: 1, errors: const <Object>[]);
    };

/// 假同步通道后端：资产存取委托给本地目录，鉴权可配；其余成员被碰到就炸。
class _AssetBackend extends _NoTimeStore implements SyncBackend {
  _AssetBackend(super.inner, {this.authenticated = true});

  final bool authenticated;
  int restoreCalls = 0;

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      inner.listChildren(namespaceId);
  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) =>
      inner.findAsset(namespaceId, name);

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    restoreCalls++;
    return authenticated;
  }

  @override
  Future<bool> get isAuthenticated async => authenticated;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('unexpected ${invocation.memberName}');
}

/// 下载旧根（`v2/`）媒体时卡在 [gate] 上的本地目录后端：模拟大库上几个小时的迁移。
/// 第一次列目录卡在 [gate] 上的本地目录后端：一轮同步跑到一半（用户在这时关掉位置）。
class _GatedListBackend extends LocalDirectoryAssetStore {
  _GatedListBackend(super.root);

  Completer<void>? gate;
  final Completer<void> reached = Completer<void>();

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    final Completer<void>? g = gate;
    if (g != null) {
      gate = null;
      if (!reached.isCompleted) reached.complete();
      await g.future;
    }
    return super.listChildren(namespaceId);
  }
}

/// 记录每次关联判定的假 linker：[conflictFor] 里的 uid 判成冲突，其余判成「已关联上」。
class _RecordingLinker implements SrsProfileLinker {
  _RecordingLinker({this.conflictFor = const <String>{}});

  final Set<String> conflictFor;
  final List<String> linkedUids = <String>[];
  final List<String> adopted = <String>[];

  /// 非 null：link 像真实 linker 自动采用（唯一剩下的候选）/ 续做完并入那样，交回换过 uid 的这个 store。
  SrsDbStore? relinkTo;

  /// 非 null：link 抛它（位置这一刻连不上 / 列目录出错）。
  Object? linkError;

  @override
  Future<SrsProfileLinkOutcome> link(
    SyncAssetStore backend,
    SrsDbStore store, {
    String? directoryKey,
  }) async {
    linkedUids.add(store.profileUid);
    final Object? error = linkError;
    // ignore: only_throw_errors
    if (error != null) throw error;
    final SrsDbStore? relinked = relinkTo;
    if (relinked != null) return SrsProfileLinkOutcome(relinked, linked: true);
    if (conflictFor.contains(store.profileUid)) {
      return SrsProfileLinkOutcome(
        store,
        choose: const <SrsRemoteProfile>[
          SrsRemoteProfile(uid: 'remote-uid', writers: <String>['v2:x']),
        ],
        localHasNotes: true,
      );
    }
    return SrsProfileLinkOutcome(store, linked: true);
  }

  @override
  Future<SrsProfileAdoptResult> adopt(
    SrsDbStore store,
    String uid, {
    SyncAssetStore? within,
    String? directoryKey,
  }) async {
    adopted.add('${store.profileUid}->$uid');
    return SrsProfileAdopted(store);
  }

  @override
  Future<void> publish(
    SyncAssetStore backend,
    SrsDbStore store,
    String directoryKey,
  ) async {}
}

void main() {
  late Directory root;
  late FushiDatabase db;
  late SrsDbStore store;
  final List<SrsSyncNotice> notices = <SrsSyncNotice>[];
  int changed = 0;

  setUp(() async {
    notices.clear();
    changed = 0;
    root = Directory.systemTemp.createTempSync('fushi_srs_sched_');
    (db, store) = await openSrsTestStore();
    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '雪',
      },
    );
  });

  tearDown(() async {
    debugSyncChannelsOverride = null;
    await db.close();
    root.deleteSync(recursive: true);
  });

  SrsSyncScheduler scheduler({
    SrsDbStore? s,
    SrsChannelRunner? channels,
    Future<List<SrsLocalDirectory>> Function()? localDirectories,
    Future<List<SrsFolderLocation>> Function()? folderLocations,
    DateTime Function()? clock,
    bool Function(String locationId)? locationDisabled,
    SrsProfileDepartures? departures,
  }) => SrsSyncScheduler(
    readStore: () async => s ?? store,
    channels:
        channels ??
        (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(root));
          return (ran: 1, errors: const <Object>[]);
        },
    // 测试里的目录都是 LocalDirectoryAssetStore：按根目录区分物理目录。
    directoryKeyOf: (SyncAssetStore b) async => b is LocalDirectoryAssetStore
        ? 'local:${b.root.path}'
        : 'store:${identityHashCode(b)}',
    localDirectories: localDirectories,
    folderLocations: folderLocations,
    onDataChanged: () => changed++,
    onNotice: notices.add,
    clock: clock,
    locationDisabled: locationDisabled,
    departures: departures,
  );

  /// [r] 下这个集合的目录（`fushi-srs/<dir>/`）：dir 取内核 identity 回包的（[srsLocationDir]，设计 §5.1），不用
  /// profile uid 自己拼——并入 / 采用别的集合之后两者不同。
  Future<String> collectionDir(Directory r, SrsDbStore s) async =>
      p.join(r.path, kSrsSync2Namespace, await srsLocationDir(s));

  /// 本机在 [r] 下新根的设备目录（`fushi-srs/<dir>/v4/devices/<设备>/`，内核 `gen4/location.rs` 的布局）。
  Future<Directory> ownDeviceDir(Directory r, SrsDbStore s) async => Directory(
    p.join(await collectionDir(r, s), kSrs4Root, 'devices', s.sync2Device!),
  );

  /// 本机设备目录里的段文件数（没同步过 = 0）。
  Future<int> ownSegments(Directory r, SrsDbStore s) async {
    final Directory d = await ownDeviceDir(r, s);
    if (!d.existsSync()) return 0;
    return d
        .listSync()
        .whereType<File>()
        .where((File f) => p.basename(f.path).startsWith('seg-'))
        .length;
  }

  /// [r] 下全部文件（相对路径 → 字节）。
  Future<Map<String, List<int>>> snapshot(Directory r) async =>
      <String, List<int>>{
        for (final File f in r.listSync(recursive: true).whereType<File>())
          p.relative(f.path, from: r.path).replaceAll(r'\', '/'): f
              .readAsBytesSync(),
      };

  /// 本机在 [s] 的同步状态里记过上传进度的位置。
  Future<List<Map<String, Object?>>> uploadedLocations(SrsDbStore s) async {
    final Object? locations = (await s.sync2Status())['locations'];
    return <Map<String, Object?>>[
      if (locations is List)
        for (final Object? l in locations)
          if (l is Map && ((l['uploaded'] as int?) ?? 0) > 0)
            l.cast<String, Object?>(),
    ];
  }

  // 删 Profile 之后给对端的离开通知（反馈 qnvdPQBWoF）：调度器每轮成功同步后收发，加入时刻取自集合绑定。
  group('离开通知的收发接线', () {
    late Directory ledgerDir;
    late FushiDatabase otherDb;
    late SrsDbStore other;
    final List<SrsProfileDeparture> received = <SrsProfileDeparture>[];

    SrsProfileDepartures departuresFor(String name) => SrsProfileDepartures(
      ledger: SrsDepartureLedger(
        file: () async => File(p.join(ledgerDir.path, '$name.json')),
      ),
      onNotices: (List<SrsProfileDeparture> n) {
        received
          ..clear()
          ..addAll(n);
      },
    );

    setUp(() async {
      received.clear();
      ledgerDir = Directory.systemTemp.createTempSync('fushi_srs_leave_');
      (otherDb, other) = await openSrsTestStore(deviceId: 'other');
      await other.createNote(
        noteTypeId: other.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kSrsTestProfile, 'Expression'): '雨',
        },
      );
      addTearDown(() async {
        await otherDb.close();
        ledgerDir.deleteSync(recursive: true);
      });
    });

    Future<SrsProfileDeparture> goneDeparture() async => SrsProfileDeparture(
      dir: await srsLocationDir(store),
      device: store.sync2Device!,
      deviceName: 'Pixel 9',
      profileName: '日语',
      // 晚于对端加入集合的时刻（对端绑定取真实时钟）。
      at: DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
    );

    /// 两台设备都在这个位置上同步过（各有设备目录），然后离开的一方记下离开并再跑一轮投递。
    Future<SrsSyncScheduler> deliverFromGone(SrsProfileDepartures gone) async {
      final SrsSyncScheduler a = scheduler(departures: gone);
      addTearDown(a.dispose);
      await a.syncNow();
      final SrsSyncScheduler b = scheduler(s: other);
      addTearDown(b.dispose);
      await b.syncNow();
      await gone.record(await goneDeparture());
      await a.syncNow();
      return a;
    }

    test('对端已定下集合：离开通知投递后被对端读到一次，确认后不再提醒', () async {
      await deliverFromGone(departuresFor('a'));
      await other.setCollectionBinding(
        SrsCollectionBindingState.settled,
        via: 'local:${root.path}',
      );
      final SrsProfileDepartures peer = departuresFor('b');
      final SrsSyncScheduler b = scheduler(s: other, departures: peer);
      addTearDown(b.dispose);

      await b.syncNow();
      expect(received, hasLength(1));
      expect(received.single.device, store.sync2Device);
      expect(received.single.profileName, '日语');

      await peer.acknowledge(received.toList());
      expect(peer.notices, isEmpty);
      await b.syncNow();
      expect(peer.notices, isEmpty, reason: '确认过的不再提醒');
    });

    test('对端还没定下集合（没有加入时刻）：不收通知', () async {
      await deliverFromGone(departuresFor('a'));
      final SrsProfileDepartures peer = departuresFor('b');
      final SrsSyncScheduler b = scheduler(s: other, departures: peer);
      addTearDown(b.dispose);

      await b.syncNow();
      expect(peer.notices, isEmpty);
      expect(received, isEmpty);
    });

    test('位置被关掉的一轮不算成功：不投递发件箱', () async {
      final SrsProfileDepartures gone = departuresFor('a');
      final SrsSyncScheduler a = scheduler(departures: gone);
      addTearDown(a.dispose);
      await a.syncNow();
      final SrsSyncScheduler b = scheduler(s: other);
      addTearDown(b.dispose);
      await b.syncNow();
      await gone.record(await goneDeparture());

      final Set<String> disabled = <String>{'local:${root.path}'};
      final SrsSyncScheduler off = scheduler(
        departures: gone,
        locationDisabled: disabled.contains,
      );
      addTearDown(off.dispose);
      await off.syncNow();

      final List<SrsProfileDeparture> pending = await gone.ledger.pendingFor(
        'local:${root.path}',
      );
      expect(pending, hasLength(1), reason: '没跑成功的轮次发件箱原样留着');
    });
  });

  // 用户截图：谷歌云盘位置卡在一次性迁移里、也关不掉。关掉的位置整轮跳过（不建目录、不迁移），不算成功也不算失败。
  test('关掉的位置：整轮跳过、不报错；打开后照常同步', () async {
    final Set<String> disabled = <String>{'local:${root.path}'};
    final SrsSyncScheduler s = scheduler(locationDisabled: disabled.contains);
    addTearDown(s.dispose);
    final SrsSyncNowResult off = await s.syncNow();
    expect(off.ran, 0);
    expect(off.errors, isEmpty, reason: '关掉不是失败');
    expect(await ownSegments(root, store), 0, reason: '关掉的位置一个文件都不写');
    expect(root.listSync(), isEmpty);

    disabled.clear();
    final SrsSyncNowResult on = await s.syncNow();
    expect(on.ran, 1);
    expect(on.errors, isEmpty);
    expect(await uploadedLocations(store), isNotEmpty);
  });

  // 反馈「媒体同步那么慢」：媒体对账每轮都全量列远端媒体目录、逐个看本机文件、扫三遍笔记引用。
  test('媒体对账：没有新操作进出的一轮跳过，有新笔记 / 到期 / 用户主动同步时照跑', () async {
    DateTime now = DateTime(2026, 10, 28, 12);
    int mediaRuns = 0;
    final Directory media = Directory(p.join(root.path, '_media'))
      ..createSync();
    final Directory location = Directory(p.join(root.path, 'loc'))
      ..createSync();
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(location));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:loc',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      readMediaRoot: () async => media,
      clock: () => now,
      mediaRunner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            Directory mediaRoot, {
            SrsMediaCipher? cipher,
            required String locationId,
            void Function(int done, int total)? onProgress,
            bool Function()? deferRemaining,
          }) async {
            mediaRuns++;
            return SrsMediaSyncReport();
          },
    );
    Future<void> round() async {
      expect(
        (await s.syncWithBackend(LocalDirectoryAssetStore(location))).error,
        isNull,
      );
    }

    await round();
    expect(mediaRuns, 1, reason: '这个位置第一次：对账');
    await round();
    expect(mediaRuns, 1, reason: '什么都没变：跳过');
    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '霧',
      },
    );
    await round();
    expect(mediaRuns, 2, reason: '发出了新笔记：它可能引用新媒体');
    // 边背卡边推送：这一轮上传了复习日志，但日志不引用媒体，不对账（以前每轮都整套对账，同步收尾卡 UI）。
    final SrsCardCacheRow card = (await store.allCardRows()).first;
    await store.answer(card.id, 3);
    final SrsSync2Report pushed = await s.syncWithBackend(
      LocalDirectoryAssetStore(location),
    );
    expect(pushed.error, isNull);
    expect(pushed.uploaded, greaterThan(0), reason: '这一轮确实发出了复习日志');
    expect(mediaRuns, 2, reason: '只有复习日志：媒体引用不可能变，跳过');
    now = now.add(kSrsMediaReconcileInterval);
    await round();
    expect(mediaRuns, 3, reason: '到期：补上次没下载成的文件');
    await s.syncNow();
    expect(mediaRuns, 4, reason: '用户主动同步：全量对账');
  });

  // BUG-5061（反馈 arw7eXO895）：发段之后的完整媒体对账带时间预算；到点留下没做的，这个位置不记成已对账，下一轮
  // 什么都没变也接着对账；媒体阶段按项报 done/total。
  test('媒体对账到点留下没做的：下一轮接着对账，阶段进度按项报', () async {
    final DateTime now = DateTime(2026, 11, 21, 12);
    final List<bool Function()?> budgets = <bool Function()?>[];
    int deferredLeft = 2;
    final Directory media = Directory(p.join(root.path, '_media'))
      ..createSync();
    final Directory location = Directory(p.join(root.path, 'loc'))
      ..createSync();
    final List<SrsSyncProgress> seen = <SrsSyncProgress>[];
    void listen() {
      final SrsSyncProgress? v = srsSyncProgress.value;
      if (v != null && v.stage == SrsSyncStage.media) seen.add(v);
    }

    srsSyncProgress.addListener(listen);
    addTearDown(() => srsSyncProgress.removeListener(listen));
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(location));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:loc',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      readMediaRoot: () async => media,
      clock: () => now,
      mediaRunner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            Directory mediaRoot, {
            SrsMediaCipher? cipher,
            required String locationId,
            void Function(int done, int total)? onProgress,
            bool Function()? deferRemaining,
          }) async {
            budgets.add(deferRemaining);
            onProgress?.call(0, 3);
            onProgress?.call(1, 3);
            final SrsMediaSyncReport r = SrsMediaSyncReport()..completed = true;
            if (deferredLeft > 0) r.deferred = deferredLeft--;
            return r;
          },
    );
    Future<void> round() async {
      expect(
        (await s.syncWithBackend(LocalDirectoryAssetStore(location))).error,
        isNull,
      );
    }

    await round();
    expect(budgets, hasLength(1));
    expect(budgets.single, isNotNull, reason: '完整对账带时间预算 / 收手判断');
    expect(budgets.single!(), isFalse, reason: '刚开始：预算没用完');
    expect(
      seen,
      containsAllInOrder(<SrsSyncProgress>[
        const SrsSyncProgress(stage: SrsSyncStage.media, done: 0, total: 3),
        const SrsSyncProgress(stage: SrsSyncStage.media, done: 1, total: 3),
      ]),
      reason: '媒体阶段按项报 done/total',
    );
    await round();
    expect(budgets, hasLength(2), reason: '上一轮留下了没做的：什么都没变也接着对账');
    await round();
    expect(budgets, hasLength(3), reason: '还留着：再接着');
    await round();
    expect(budgets, hasLength(3), reason: '做完了：记成已对账，什么都没变就跳过');
  });

  // 审查 S-11：进复习页的节流同步以前直接调 syncNow，清空对账时刻 → 每次进页都把全部媒体整套对一遍。
  test('进复习页的节流同步：媒体对账走内容指纹门控，只有手动立即同步做全量', () async {
    DateTime now = DateTime(2026, 10, 29, 12);
    int mediaRuns = 0;
    final Directory media = Directory(p.join(root.path, '_media'))
      ..createSync();
    final Directory location = Directory(p.join(root.path, 'loc'))
      ..createSync();
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(location));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:loc',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      readMediaRoot: () async => media,
      clock: () => now,
      mediaRunner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            Directory mediaRoot, {
            SrsMediaCipher? cipher,
            required String locationId,
            void Function(int done, int total)? onProgress,
            bool Function()? deferRemaining,
          }) async {
            mediaRuns++;
            return SrsMediaSyncReport();
          },
    );
    expect(await s.syncThrottled(), isTrue);
    expect(mediaRuns, 1, reason: '这个位置第一次：对账');
    now = now.add(kSrsSyncMinInterval + const Duration(seconds: 1));
    expect(await s.syncThrottled(), isTrue);
    expect(mediaRuns, 1, reason: '内容指纹没变：节流同步不重做对账');
    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '霞',
      },
    );
    now = now.add(kSrsSyncMinInterval + const Duration(seconds: 1));
    expect(await s.syncThrottled(), isTrue);
    expect(mediaRuns, 2, reason: '新笔记可能引用新媒体：指纹变了就对账');
    await s.syncNow();
    expect(mediaRuns, 3, reason: '手动立即同步：全量对账');
  });

  // 审查 PR #2593：关联判定缓存只按位置记，调度器跨 profile 切换常驻 → 切过去的 profile 永远跳过关联
  // （不自动采用、不检出冲突、不续做中断的并入）。
  test('关联判定缓存按（位置, profile）记：切到另一个 profile 照样判定，同一 profile 才复用', () async {
    final SrsDbStore other = await SrsDbStore.open(
      core: store.core,
      profileUid: 'other-profile',
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    SrsDbStore active = store;
    final _RecordingLinker linker = _RecordingLinker();
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => active,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () => changed++,
      onNotice: notices.add,
    );
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    expect((await s.syncWithBackend(dir)).error, isNull);
    expect((await s.syncWithBackend(dir)).error, isNull);
    expect(linker.linkedUids, <String>[
      kSrsTestProfile,
    ], reason: '同一 profile 已关联上：复用');
    active = other;
    expect((await s.syncWithBackend(dir)).error, isNull);
    expect(linker.linkedUids, <String>[
      kSrsTestProfile,
      'other-profile',
    ], reason: '换了 profile：必须重新判定');
  });

  test('profile 冲突：每次重新判出都通知；切了 profile 后用旧冲突采用被拒、什么都不动', () async {
    DateTime now = DateTime(2026, 10, 28, 12);
    final SrsDbStore other = await SrsDbStore.open(
      core: store.core,
      profileUid: 'other-profile',
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    SrsDbStore active = store;
    final _RecordingLinker linker = _RecordingLinker(
      conflictFor: <String>{kSrsTestProfile},
    );
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => active,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () => changed++,
      onNotice: notices.add,
      clock: () => now,
    );
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    await s.syncWithBackend(dir);
    final SrsProfileConflict conflict = s.profileConflict!;
    expect(conflict.localUid, kSrsTestProfile);
    expect(
      notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked),
      hasLength(1),
    );
    await s.syncWithBackend(dir);
    expect(
      notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked),
      hasLength(1),
      reason: '判定复用期内不重复通知',
    );
    now = now.add(kSrsProfileConflictRecheck);
    await s.syncWithBackend(dir);
    expect(
      notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked),
      hasLength(2),
      reason: '过期重判又判出冲突：再通知（用户选过「稍后」也要能再问）',
    );
    active = other;
    await expectLater(s.adoptProfile(conflict, 'remote-uid'), throwsStateError);
    expect(linker.adopted, isEmpty, reason: '冲突属于别的 profile：不许把当前 profile 并进去');
  });

  test('profile 冲突每轮重判：另一边解决之后下一轮就清掉，弹窗前重判与拿旧冲突采用都不再成立', () async {
    final _RecordingLinker linker = _RecordingLinker(
      conflictFor: <String>{kSrsTestProfile},
    );
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () {},
      onNotice: notices.add,
    );
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    await s.syncWithBackend(dir);
    final SrsProfileConflict stale = s.profileConflict!;
    final SrsProfileConflict? still = await s.recheckProfileConflict(stale);
    expect(still, isNotNull, reason: '仍成立：返回这一轮重判的');
    expect(still, isNot(same(stale)));
    expect(linker.linkedUids, hasLength(2), reason: '弹窗前重判真的重列了位置');

    // 另一台设备采用了本机的 profile：本机 uid 的目录里有了对方，冲突不再成立。
    linker.conflictFor.clear();
    await s.syncWithBackend(dir);
    expect(linker.linkedUids, hasLength(3), reason: '冲突不复用，后台轮次照样重判');
    expect(s.profileConflict, isNull, reason: '检出时缓存的冲突随重判作废');
    expect(await s.recheckProfileConflict(stale), isNull);
    await expectLater(
      s.adoptProfile(stale, 'remote-uid'),
      throwsA(
        isA<SrsProfileConflictStale>().having(
          (SrsProfileConflictStale e) => e.current,
          'current',
          isNull,
        ),
      ),
    );
    expect(linker.adopted, isEmpty, reason: '旧冲突：什么都不动');
    expect(
      notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked),
      hasLength(1),
      reason: '同一个冲突重判不重复通知',
    );
  });

  test('弹窗前重判 / 采用前复核时 link 换了 store（自动采用唯一剩下的候选）：与轮次里一样通知界面重读', () async {
    final SrsDbStore other = await SrsDbStore.open(
      core: store.core,
      profileUid: 'remote-uid',
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    final _RecordingLinker linker = _RecordingLinker(
      conflictFor: <String>{kSrsTestProfile},
    );
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () => changed++,
      onNotice: notices.add,
    );
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    final SrsProfileConflict conflict = s.profileConflict!;
    changed = 0;

    // 另一个候选的设备采用了别人的 profile：只剩一个候选，本机（这里由假 linker 代演）自动采用了它。
    linker.relinkTo = other;
    expect(await s.recheckProfileConflict(conflict), isNull);
    expect(changed, 1, reason: '重判里换了 uid：界面要重读，不能等下一轮拉到数据');

    changed = 0;
    await expectLater(
      s.adoptProfile(conflict, 'remote-uid'),
      throwsA(isA<SrsProfileConflictStale>()),
    );
    expect(changed, 1, reason: '采用前复核里换了 uid：同样通知界面重读');
    expect(linker.adopted, isEmpty);
  });

  test('弹窗前重判失败（位置连不上）：忘掉通知状态，下一轮判出同一个冲突立刻再通知', () async {
    final _RecordingLinker linker = _RecordingLinker(
      conflictFor: <String>{kSrsTestProfile},
    );
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () {},
      onNotice: notices.add,
    );
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    await s.syncWithBackend(dir);
    final SrsProfileConflict conflict = s.profileConflict!;
    Iterable<SrsSyncNotice> conflictNotices() =>
        notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked);
    expect(conflictNotices(), hasLength(1));

    linker.linkError = const SocketException('unreachable');
    await expectLater(
      s.recheckProfileConflict(conflict),
      throwsA(isA<SocketException>()),
    );
    linker.linkError = null;
    await s.syncWithBackend(dir);
    expect(
      conflictNotices(),
      hasLength(2),
      reason: 'app 侧弹窗前已取走待弹的冲突、重判又失败：下一轮判出来必须再通知，不能等满复用间隔',
    );
  });

  test('冲突弹窗里选了候选但采用失败（位置连不上）：忘掉通知状态，下一轮判出同一个冲突立刻再通知', () async {
    final _RecordingLinker linker = _RecordingLinker(
      conflictFor: <String>{kSrsTestProfile},
    );
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:root',
      profileLinker: linker,
      onDataChanged: () {},
      onNotice: notices.add,
    );
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    await s.syncWithBackend(dir);
    Iterable<SrsSyncNotice> conflictNotices() =>
        notices.where((SrsSyncNotice n) => n == SrsSyncNotice.profileNotLinked);
    expect(conflictNotices(), hasLength(1));
    // app 侧弹窗前的重判：冲突仍成立、候选没变，不重复通知。
    final SrsProfileConflict conflict = (await s.recheckProfileConflict(
      s.profileConflict!,
    ))!;
    expect(conflictNotices(), hasLength(1));

    linker.linkError = const SocketException('unreachable');
    await expectLater(
      s.adoptProfile(conflict, conflict.candidates.first.uid),
      throwsA(isA<SocketException>()),
    );
    expect(linker.adopted, isEmpty);
    linker.linkError = null;
    await s.syncWithBackend(dir);
    expect(
      conflictNotices(),
      hasLength(2),
      reason: 'app 侧弹窗时已取走待弹的冲突、采用又失败：下一轮判出来必须再通知，用户才能重试，不能等满复用间隔',
    );
  });

  test('加密路径经调度器：注入的 runner / 媒体 runner 拿到本机密钥与封装，开加密生效后位置上没有明文', () async {
    // P2-8：调度器不再按 identical(runner, 默认实现) 区分测试注入；注入的实现收到的就是生产路径会用的密钥。
    final SrsLocationKey pending = await srsDeriveLocationKey(
      store,
      'correct horse',
      pendingEnable: true,
    );
    SrsLocationKey current = pending;
    final List<SrsLocationKey?> runnerKeys = <SrsLocationKey?>[];
    final List<SrsMediaCipher?> ciphers = <SrsMediaCipher?>[];
    final List<SrsLocationKey> enabled = <SrsLocationKey>[];
    final Directory media = Directory(p.join(root.path, '_media'))
      ..createSync();
    final Directory location = Directory(p.join(root.path, 'loc'))
      ..createSync();
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(location));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:loc',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      locationKey: (String id) => id == 'local:loc' ? current : null,
      onEncryptionEnabled: (String id, SrsLocationKey k) async {
        enabled.add(k);
        current = k;
      },
      readMediaRoot: () async => media,
      runner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            String key, {
            SrsLocationKey? locationKey,
          }) {
            runnerKeys.add(locationKey);
            return srsDefaultSyncRunner(
              backend,
              st,
              key,
              locationKey: locationKey,
            );
          },
      mediaRunner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            Directory mediaRoot, {
            SrsMediaCipher? cipher,
            required String locationId,
            void Function(int done, int total)? onProgress,
            bool Function()? deferRemaining,
          }) async {
            ciphers.add(cipher);
            return SrsMediaSyncReport();
          },
    );
    final SrsSync2Report first = await s.syncWithBackend(
      LocalDirectoryAssetStore(location),
    );
    expect(first.error, isNull);
    expect(first.encryptionEnabled, isTrue);
    expect(first.encrypted, isTrue);
    expect(runnerKeys.single?.keyHex, pending.keyHex);
    expect(ciphers.single?.keyHex, pending.keyHex);
    expect(enabled.single.pendingEnable, isFalse);
    expect(s.locationCrypto['local:loc']?.encrypted, isTrue);

    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '秘密の単語',
      },
    );
    final SrsSync2Report second = await s.syncWithBackend(
      LocalDirectoryAssetStore(location),
    );
    expect(second.error, isNull);
    expect(runnerKeys.last?.pendingEnable, isFalse);
    final List<int> needle = utf8.encode('秘密の単語');
    final String needleHex = needle.map((int b) => '$b,').join();
    // 新根下全部设备目录的全部文件（seg- / hrt- / head- …），不只本机的段。
    final List<File> files = Directory(
      p.join(await collectionDir(location, store), kSrs4Root, 'devices'),
    ).listSync(recursive: true).whereType<File>().toList();
    expect(
      files.where((File f) => p.basename(f.path).startsWith('seg-')),
      isNotEmpty,
      reason: '扫到了本机传上去的段，这条检查才起作用',
    );
    for (final File f in files) {
      final String hex = f.readAsBytesSync().map((int b) => '$b,').join();
      expect(hex.contains(needleHex), isFalse, reason: f.path);
    }
  });

  // 媒体对账报有内容对象这把密钥解不开（undecryptable，不记可疑）：调度器按口令不对提示，与握手报的是同一条。
  test('媒体对账有对象解不开：位置的加密状态记成口令不对', () async {
    final SrsLocationKey key = await srsDeriveLocationKey(
      store,
      'correct horse',
      pendingEnable: true,
    );
    SrsLocationKey current = key;
    final Directory media = Directory(p.join(root.path, '_media_k'))
      ..createSync();
    final Directory location = Directory(p.join(root.path, 'loc_k'))
      ..createSync();
    bool undecryptable = false;
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(location));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:loc_k',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      locationKey: (String id) => id == 'local:loc_k' ? current : null,
      onEncryptionEnabled: (String id, SrsLocationKey k) async => current = k,
      readMediaRoot: () async => media,
      mediaRunner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            Directory mediaRoot, {
            SrsMediaCipher? cipher,
            required String locationId,
            void Function(int done, int total)? onProgress,
            bool Function()? deferRemaining,
          }) async {
            final SrsMediaSyncReport r = SrsMediaSyncReport();
            if (undecryptable) r.undecryptable.add('pic.png');
            return r;
          },
    );
    await s.syncWithBackend(LocalDirectoryAssetStore(location));
    expect(s.locationCrypto['local:loc_k']?.error, isNull);
    expect(s.locationCrypto['local:loc_k']?.encrypted, isTrue);
    undecryptable = true;
    await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '絵',
      },
    );
    await s.syncWithBackend(LocalDirectoryAssetStore(location));
    expect(s.locationCrypto['local:loc_k']?.error, kSrsSync2WrongKey);
    expect(s.locationCrypto['local:loc_k']?.encrypted, isTrue);
  });

  test('支持服务器时间的后端：同步成功、上传段与 head、校时；不提示', () async {
    final SrsSync2Report r = await scheduler().syncWithBackend(
      LocalDirectoryAssetStore(root),
    );
    expect(r.error, isNull);
    expect(r.serverTimeMs, isNotNull);
    expect(r.uploaded, greaterThan(0));
    expect(store.trustedClock.isAnchored, isTrue, reason: 'anchorTime 被调用');
    expect(changed, 0, reason: '只有本机一台设备：没有远端操作可应用');
    expect(notices, isEmpty);
    expect(await ownSegments(root, store), greaterThan(0));
    expect(
      (await ownDeviceDir(root, store)).listSync().map((FileSystemEntity e) {
        return p.basename(e.path);
      }),
      contains(startsWith('head-')),
    );
    final String dir = await collectionDir(root, store);
    expect(File(p.join(dir, kSrs4Root, 'meta.json')).existsSync(), isTrue);
    // 旧根 `v3/meta.json` 是让协议 3 的版本停下的围栏（新集合预先立的）。
    final Object? fence = jsonDecode(
      File(p.join(dir, kSrsSync2Folder, 'meta.json')).readAsStringSync(),
    );
    expect((fence! as Map)['moved'], kSrs4Root);
    expect(
      (await uploadedLocations(
        store,
      )).map((Map<String, Object?> l) => l['location']),
      contains('local:${root.path}'),
    );
  });

  test('后端拿不到服务器时间：v2 照常同步，只是不校时、不提示', () async {
    final SrsSyncScheduler s = scheduler();
    final _NoTimeStore backend = _NoTimeStore(LocalDirectoryAssetStore(root));
    final SrsSync2Report r1 = await s.syncWithBackend(backend);
    final SrsSync2Report r2 = await s.syncWithBackend(backend);
    expect(r1.error, isNull);
    expect(r2.error, isNull);
    expect(r1.serverTimeMs, isNull);
    expect(r1.uploaded, greaterThan(0));
    expect(notices, isEmpty);
    expect(store.trustedClock.isAnchored, isFalse);
  });

  test('位置上的数据要求更新版本：停写（不上传）、报 needsUpgrade、只提示一次', () async {
    final File meta = File(
      p.join(
        root.path,
        kSrsSync2Namespace,
        store.profileUid,
        kSrsSync2Folder,
        'meta.json',
      ),
    );
    meta.parent.createSync(recursive: true);
    meta.writeAsStringSync(
      '{"v":${kSrsSync2Protocol + 1},"minReader":${kSrsSync2Protocol + 1}}',
    );
    final SrsSyncScheduler s = scheduler();
    final SrsSync2Report r1 = await s.syncWithBackend(
      LocalDirectoryAssetStore(root),
    );
    final SrsSync2Report r2 = await s.syncWithBackend(
      LocalDirectoryAssetStore(root),
    );
    expect(r1.needsUpgrade, isTrue);
    expect(r1.error, kSrsSyncNeedsUpgrade);
    expect(r2.error, kSrsSyncNeedsUpgrade);
    expect(r1.uploaded, 0);
    expect(await ownSegments(root, store), 0, reason: '读不了的位置一个字节都不写');
    expect(notices, <SrsSyncNotice>[SrsSyncNotice.backendUnsupported]);
  });

  test('系统时间与服务器时间差超过 10 分钟：提示一次', () async {
    final SrsTestClock clock = SrsTestClock(
      DateTime.now().millisecondsSinceEpoch -
          const Duration(days: 3).inMilliseconds,
    );
    final (FushiDatabase db2, SrsDbStore skewed) = await openSrsTestStore(
      deviceId: 'skew',
      clock: clock,
    );
    addTearDown(db2.close);
    final SrsSyncScheduler s = scheduler(s: skewed);
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    expect(notices, <SrsSyncNotice>[SrsSyncNotice.clockSkew]);
  });

  test('一轮同步跑很久：系统时间准就不提示，可信时间不落后整轮耗时', () async {
    // 服务器时间是一轮开头的探针取到的；整轮跑完才校时。校时若用跑完时的单调时钟，
    // 30 分钟的一轮会被算成「墙钟超前 30 分钟」→ 误报「系统时间不准」。
    final SrsTestClock clock = SrsTestClock(
      DateTime.now().millisecondsSinceEpoch,
    );
    final (FushiDatabase db2, SrsDbStore slow) = await openSrsTestStore(
      deviceId: 'slow',
      clock: clock,
    );
    addTearDown(db2.close);
    const Duration roundTook = Duration(minutes: 30);
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => slow,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:${root.path}',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      runner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            String key, {
            SrsLocationKey? locationKey,
          }) async {
            final SrsSync2Report r = await srsDefaultSyncRunner(
              backend,
              st,
              key,
              locationKey: locationKey,
            );
            clock.advance(roundTook);
            return r;
          },
    );
    final SrsSync2Report r = await s.syncWithBackend(
      LocalDirectoryAssetStore(root),
    );
    expect(r.error, isNull);
    expect(slow.trustedClock.isAnchored, isTrue);
    expect(notices, isEmpty);
    expect(
      slow.trustedClock.wallSkewMs!.abs(),
      lessThan(const Duration(minutes: 1).inMilliseconds),
    );
  });

  test('拉进别的设备的变更才报数据变动；之后没有新数据的轮次不报（反馈 I1Bg6uMZ32）', () async {
    final (FushiDatabase db2, SrsDbStore other) = await openSrsTestStore(
      deviceId: 'other',
    );
    addTearDown(db2.close);
    final SrsSyncScheduler s = scheduler();
    final LocalDirectoryAssetStore dir = LocalDirectoryAssetStore(root);
    await s.syncWithBackend(dir);
    expect(changed, 0, reason: '只有本机的数据：没有拉进任何东西');
    await other.createNote(
      noteTypeId: other.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '風',
      },
    );
    expect(
      (await srsDefaultSyncRunner(dir, other, 'other:${root.path}')).error,
      isNull,
    );
    final SrsSync2Report pulled = await s.syncWithBackend(dir);
    expect(pulled.applied, greaterThan(0));
    expect(changed, 1, reason: '拉进了另一台设备的笔记：界面要重读');
    await s.syncWithBackend(dir);
    await s.syncWithBackend(dir);
    expect(changed, 1, reason: '没有新数据的轮次不该让界面重读（也就不会再触发推送）');
  });

  test('不替传的待确认旧设备承袭日志（G10-4）：取最近一轮走到承袭上传那一步的结论，确认后消失', () async {
    // 每轮的报告依次是：有两台待确认的旧作者 → 没走到承袭上传（null，提示不动）→ 确认后内核不再列。
    final List<List<String>?> unvouched = <List<String>?>[
      <String>['dev-old', 'dev-older'],
      null,
      <String>[],
    ];
    final SrsSyncScheduler s = SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(LocalDirectoryAssetStore(root));
        return (ran: 1, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'local:${root.path}',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      runner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            String key, {
            SrsLocationKey? locationKey,
          }) async => SrsSync2Report()..heritagePending = unvouched.removeAt(0),
    );
    expect(s.heritagePending.value, isEmpty);
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    expect(s.heritagePending.value, <String>{'dev-old', 'dev-older'});
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    expect(s.heritagePending.value, <String>{'dev-old', 'dev-older'});
    await s.syncWithBackend(LocalDirectoryAssetStore(root));
    expect(s.heritagePending.value, isEmpty);
    expect(unvouched, isEmpty);
  });

  group('自动同步复习数据开关（反馈 VNz9dsLeIy）', () {
    test('关着：常规同步后置步骤、本机写入后推送、host 收到写入都不跑；立即同步与进复习页照跑', () async {
      bool auto = false;
      final List<String> keys = <String>[];
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(root));
          return (ran: 1, errors: const <Object>[]);
        },
        directoryKeyOf: (SyncAssetStore b) async => 'channel',
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        hostWriteDebounce: const Duration(milliseconds: 30),
        autoSyncEnabled: () async => auto,
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              keys.add(key);
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      final LocalDirectoryAssetStore channel = LocalDirectoryAssetStore(root);
      SrsSync2Report? afterChannel = SrsSync2Report();
      afterChannel = await s.autoSyncWithBackend(channel);
      await s.autoPush(
        _oneChannel(channel),
        lane: 'interconnect',
        localDirectories: true,
      );
      s.notifyLocalDirectoryWritten();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await s.quiesce();
      expect(afterChannel, isNull, reason: '后置步骤关着时不跑');
      expect(keys, isEmpty, reason: '关着时没有任何一处自动触发跑了同步');

      // 用户自己发起的两处不受开关影响。
      await s.syncNow();
      expect(keys, <String>['channel', 'interconnect:host']);
      keys.clear();
      expect(await s.syncThrottled(), isTrue);
      expect(keys, <String>['channel', 'interconnect:host']);
      keys.clear();

      // 打开：每次触发时现读开关，立即生效。
      auto = true;
      await s.autoSyncWithBackend(channel);
      expect(keys, <String>['channel']);
      keys.clear();
      await s.autoPush(
        _oneChannel(channel),
        lane: 'interconnect',
        localDirectories: true,
      );
      expect(keys, <String>['channel', 'interconnect:host']);
      keys.clear();
      s.notifyLocalDirectoryWritten();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      // 去抖到点后那一轮排在串行链上：等它跑完。
      await s.quiesce();
      expect(keys, <String>['interconnect:host']);
    });

    test('开关默认开，写入后读回', () async {
      final SyncRepository repo = SyncRepository(db);
      expect(await repo.isSrsAutoSyncEnabled(), isTrue);
      await repo.setSrsAutoSyncEnabled(false);
      expect(await repo.isSrsAutoSyncEnabled(), isFalse);
      expect(await db.getPrefTyped<bool>('srs_sync_auto', true), isFalse);
    });

    test('接线守卫：运行时的自动触发口都经开关', () {
      final String src = File(
        'lib/src/srs/srs_app_runtime.dart',
      ).readAsStringSync();
      expect(src, contains('isSrsAutoSyncEnabled()'));
      // 通道后置步骤与互联快速通道走 autoSyncWithBackend，本机写入后的推送走 autoPush。
      // _postRun 的第一条语句就是经开关的 autoSyncWithBackend（按语法树判，注释不算）。
      final FunctionBody postRun = DartSource.file(
        'lib/src/srs/srs_app_runtime.dart',
      ).body('_postRun');
      expect(
        postRun is BlockFunctionBody &&
            postRun.block.statements.isNotEmpty &&
            countExpressions(
                  postRun.block.statements.first,
                  'await sync.autoSyncWithBackend(backend)',
                ) ==
                1,
        isTrue,
      );
      expect(
        src,
        contains(
          'await sync.autoSyncWithBackend(InterconnectSyncBackend.instance)',
        ),
      );
      expect(src, contains('await sync.autoPush('));
      expect(src, contains('&& await sync.isAutoSyncEnabled()'));
      expect(
        src,
        isNot(contains('sync.syncWithBackend(')),
        reason: '运行时不该绕过开关直接跑一轮',
      );
    });

    // 反馈 XDV7Mzc2gw：推送触发的一轮与常规同步走同一把互斥（在通道运行器里）；推送结果交给 SrsLocalPush 退避。
    test('autoPush：通道一轮在通道运行器（互斥锁）里跑，本机目录在锁外；失败报 false', () async {
      final Directory root = Directory.systemTemp.createTempSync('srs-push-');
      addTearDown(() => root.deleteSync(recursive: true));
      final List<String> log = <String>[];
      bool locked = false;
      String? error;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'channel',
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              log.add('$key locked=$locked');
              return SrsSync2Report()..error = key == 'channel' ? error : null;
            },
      );
      addTearDown(s.dispose);
      final LocalDirectoryAssetStore channel = LocalDirectoryAssetStore(root);
      // 生产的通道运行器（runOnAuthenticatedSyncChannels）在常规同步的互斥锁里逐条跑。
      Future<({int ran, List<Object> errors})> locking(
        Future<void> Function(SyncAssetStore) body,
      ) async {
        locked = true;
        try {
          await body(channel);
          return (ran: 1, errors: const <Object>[]);
        } finally {
          locked = false;
        }
      }

      expect(
        await s.autoPush(locking, lane: 'interconnect', localDirectories: true),
        isTrue,
      );
      expect(log, <String>[
        'channel locked=true',
        'interconnect:host locked=false',
      ]);
      log.clear();
      expect(await s.autoPush(locking, lane: 'cloud'), isTrue);
      expect(log, <String>['channel locked=true'], reason: '云盘那条不跑本机目录');
      error = 'No reachable Fushi server address';
      expect(
        await s.autoPush(locking, lane: 'interconnect'),
        isFalse,
        reason: '推送失败要让 SrsLocalPush 退避',
      );
      expect(
        s.autoPushSkipReason('interconnect'),
        contains('No reachable Fushi server address'),
      );
      expect(s.autoPushSkipReason('cloud'), isNull, reason: '两条推送各记各的');
      error = kSrsSyncAwaitingConfirm;
      expect(
        await s.autoPush(locking, lane: 'interconnect'),
        isTrue,
        reason: '本机状态类原因不算网络失败',
      );
      expect(
        await s.autoPush(
          (Future<void> Function(SyncAssetStore) body) async =>
              (ran: 0, errors: <Object>[StateError('host unreachable')]),
          lane: 'interconnect',
        ),
        isFalse,
        reason: '通道运行器收集到的异常也算没推成',
      );
      expect(
        await s.autoPush(
          (Future<void> Function(SyncAssetStore) body) async =>
              (ran: 0, errors: const <Object>[]),
          lane: 'interconnect',
        ),
        isTrue,
        reason: '没配对 / 没登录不算失败',
      );
      expect(
        s.autoPushSkipReason('interconnect'),
        contains('no authenticated channel'),
      );
    });

    // 反馈 O4MSorhpie：答卡后的推送此刻不该联网（后台 / 首次同步未确认）时不跑通道、不算失败，原因记下；
    // 本机目录（本机作为 host）照跑——它只读写本机文件系统。
    test('autoPush：ready 为 false 不跑通道、不退避，记下原因；本机目录照跑', () async {
      final List<String> keys = <String>[];
      int channelRuns = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'channel',
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              keys.add(key);
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      expect(
        await s.autoPush(
          (Future<void> Function(SyncAssetStore) body) async {
            channelRuns++;
            await body(LocalDirectoryAssetStore(root));
            return (ran: 1, errors: const <Object>[]);
          },
          lane: 'interconnect',
          ready: () async => false,
          localDirectories: true,
        ),
        isTrue,
      );
      expect(channelRuns, 0);
      expect(keys, <String>['interconnect:host']);
      expect(s.autoPushSkipReason('interconnect'), startsWith('not ready'));
    });

    // 反馈 O4MSorhpie + BUG-4305（#3143）：「同步与备份 + 互联」模块关着时答卡后的推送也不跑（与常规同步同一道门）；
    // 门在两条通道之间关上时，后面那条不再开跑；票在推送结束时交回。
    test('autoPush：同步模块关着不推、不算失败；途中关门，下一条通道不再开跑', () async {
      addTearDown(resetSyncModuleGateForTest);
      final List<String> keys = <String>[];
      final Directory other = Directory(p.join(root.path, 'other'))
        ..createSync();
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async =>
            b is LocalDirectoryAssetStore && b.root.path == other.path
            ? 'second'
            : 'first',
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              keys.add(key);
              // 第一条通道跑着的时候用户关掉了模块。
              if (key == 'first') syncModuleGate.setOpen(false);
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      int channelRuns = 0;
      Future<({int ran, List<Object> errors})> two(
        Future<void> Function(SyncAssetStore) body,
      ) async {
        channelRuns++;
        await body(LocalDirectoryAssetStore(root));
        await body(LocalDirectoryAssetStore(other));
        return (ran: 2, errors: const <Object>[]);
      }

      syncModuleGate.setOpen(false);
      expect(
        await s.autoPush(two, lane: 'cloud', localDirectories: true),
        isTrue,
        reason: '模块关着不是网络失败，不退避',
      );
      expect(channelRuns, 0);
      expect(keys, isEmpty, reason: '通道与本机目录都不跑');
      expect(s.autoPushSkipReason('cloud'), 'sync module off');

      syncModuleGate.setOpen(true);
      expect(
        await s.autoPush(two, lane: 'cloud', localDirectories: true),
        isTrue,
      );
      expect(keys, <String>['first'], reason: '门在第一条通道途中关上：第二条通道与本机目录都不再开跑');
      expect(
        s.autoPushSkipReason('cloud'),
        'sync module off',
        reason: '途中关门没推完，不能当成推成清掉原因',
      );
      expect(syncModuleGate.liveCount, 0, reason: '推送结束交回模块门的票');
    });

    // 反馈 O4MSorhpie：答一张卡 → 去抖窗口到期 → 云盘通道推一次；推送失败按指数退避，退避期内的答卡并成到期时的一次。
    test('答卡 → 去抖到期 → 云盘通道推送；失败指数退避，成功后清零', () {
      fakeAsync((FakeAsync async) {
        final DateTime start = DateTime(2026, 11, 10, 9);
        DateTime now() => start.add(async.elapsed);
        int pushes = 0;
        bool fail = false;
        final SrsSyncScheduler s = scheduler(clock: now);
        addTearDown(s.dispose);
        // 云盘那组通道：只记被推了几次（不经真实后端），失败时像 runOnAuthenticatedSyncChannels 一样带回异常。
        Future<({int ran, List<Object> errors})> cloud(
          Future<void> Function(SyncAssetStore) body,
        ) async {
          pushes++;
          return fail
              ? (ran: 0, errors: <Object>[StateError('offline')])
              : (ran: 1, errors: const <Object>[]);
        }

        final SrsLocalPush push = SrsLocalPush(
          push: () => s.autoPush(cloud, lane: 'cloud'),
          debounce: const Duration(seconds: 10),
          backoffBase: const Duration(seconds: 30),
          maxBackoff: const Duration(minutes: 10),
          clock: now,
        );
        addTearDown(push.dispose);

        push.trigger(); // 答了一张卡
        async.elapse(const Duration(seconds: 9));
        expect(pushes, 0, reason: '去抖窗口没到');
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(pushes, 1, reason: '去抖到期推云盘通道一次');
        expect(s.autoPushSkipReason('cloud'), isNull);

        // t=10s 又答一张，t=20s 推送失败：退避 30 s（到 t=50s）。
        fail = true;
        push.trigger();
        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();
        expect(pushes, 2);
        expect(push.failures, 1);
        expect(s.autoPushSkipReason('cloud'), contains('offline'));

        // 退避期内连答几张：不推，到期时并成一次。
        push.trigger();
        async.elapse(const Duration(seconds: 5));
        push.trigger();
        async.elapse(const Duration(seconds: 24));
        async.flushMicrotasks();
        expect(pushes, 2, reason: '退避期内不推');
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(pushes, 3, reason: '退避到期推一次');
        expect(push.failures, 2, reason: '又失败：下次退避翻倍到 60 s');

        // t=50s 恢复网络后答卡：要等翻倍后的退避（到 t=110s）才推，推成后清零。
        fail = false;
        push.trigger();
        async.elapse(const Duration(seconds: 59));
        async.flushMicrotasks();
        expect(pushes, 3);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(pushes, 4);
        expect(push.failures, 0);
        expect(push.blockedUntil, isNull);
        expect(s.autoPushSkipReason('cloud'), isNull);
      });
    });

    test('接线守卫：推送 / 长轮询走常规同步的互斥，失败会退避、可被重置', () {
      final String src = File(
        'lib/src/srs/srs_app_runtime.dart',
      ).readAsStringSync();
      // 推送经通道运行器 runOnAuthenticatedSyncChannels（自带常规同步的互斥），按互联 / 云盘分两条（反馈 O4MSorhpie）。
      expect(
        RegExp(
          r'await sync\.autoPush\(\s*\(Future<void> Function\(SyncAssetStore backend\) body\) =>\s*runOnAuthenticatedSyncChannels\(',
        ).hasMatch(src),
        isTrue,
      );
      expect(
        src,
        contains('where: (SyncChannel c) => c.isInterconnect == interconnect'),
      );
      expect(
        src,
        contains('late final SrsLocalPush cloudPush = SrsLocalPush('),
      );
      expect(src, contains('push: () => _push(interconnect: false)'));
      expect(src, contains('runtime.notifyLocalWrite()'));
      expect(
        src,
        isNot(contains('runtime.localPush.trigger()')),
        reason: '本机写入要同时排上两条推送',
      );
      expect(
        RegExp(
          r'onChange: \(\) => runExclusiveWithSync\(\(\) async \{\s*await sync\.autoSyncWithBackend\(InterconnectSyncBackend\.instance\);',
        ).hasMatch(src),
        isTrue,
      );
      expect(src, contains('ready: () => runExclusiveWithSync('));
      expect(src, contains('onReachable: () => localPush.resetBackoff()'));
      // 「立即同步」清两条推送的退避（BUG-4370 起由 srsSyncSupersedingPushes 统一做：先撤掉
      // 排着的推送、清退避，这轮没成就排回去；行为见 srs_interconnect_watch_test）。互联选路的失败退避也一并清掉
      // （BUG-5603）。
      expect(
        RegExp(
          r'Future<SrsSyncNowResult> syncNow\(\) \{\s*[\s\S]*?InterconnectSyncBackend\.instance\.resetResolveBackoff\(\);\s*return srsSyncSupersedingPushes\(\s*<SrsLocalPush>\[localPush, cloudPush\],',
        ).hasMatch(src),
        isTrue,
      );
    });
  });

  test('进复习 tab 的节流：60 秒内第二次跳过', () async {
    DateTime now = DateTime(2026, 10, 15, 10);
    int runs = 0;
    final SrsSyncScheduler s = scheduler(
      clock: () => now,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        runs++;
        return (ran: 0, errors: const <Object>[]);
      },
    );
    expect(await s.syncThrottled(), isTrue);
    now = now.add(const Duration(seconds: 30));
    expect(await s.syncThrottled(), isFalse);
    now = now.add(const Duration(seconds: 31));
    expect(await s.syncThrottled(), isTrue);
    expect(runs, 2);
  });

  // 互联 client 同步过频（iPhone「切个模块就在同步」，BUG-5603）：进复习 tab 只在经互联 host 那一路确有缺口时补这一路。
  group('进复习 tab 的缺口判据（hasHostLaneGap）', () {
    final LocalDirectoryAssetStore host = LocalDirectoryAssetStore(
      Directory(p.join(Directory.systemTemp.path, 'fushi_srs_gap_host')),
    );
    final LocalDirectoryAssetStore cloud = LocalDirectoryAssetStore(
      Directory(p.join(Directory.systemTemp.path, 'fushi_srs_gap_cloud')),
    );

    SrsSyncScheduler gapScheduler({
      required Set<SyncAssetStore> failing,
      DateTime Function()? clock,
    }) => SrsSyncScheduler(
      readStore: () async => store,
      channels: (Future<void> Function(SyncAssetStore) body) async {
        await body(host);
        await body(cloud);
        return (ran: 2, errors: const <Object>[]);
      },
      directoryKeyOf: (SyncAssetStore b) async => 'k:${identityHashCode(b)}',
      onDataChanged: () => changed++,
      onNotice: notices.add,
      clock: clock,
      viaHost: (SyncAssetStore b) => identical(b, host),
      runner:
          (
            SyncAssetStore backend,
            SrsDbStore st,
            String key, {
            SrsLocationKey? locationKey,
          }) async {
            final SrsSync2Report r = SrsSync2Report();
            if (failing.contains(backend)) r.error = 'boom';
            return r;
          },
    );

    test('启动后有缺口；完整跑成一轮后没有；host 那一路之后一轮失败又有', () async {
      final Set<SyncAssetStore> failing = <SyncAssetStore>{};
      final SrsSyncScheduler s = gapScheduler(failing: failing);
      addTearDown(s.dispose);
      expect(s.hasHostLaneGap, isTrue, reason: '启动后第一次进 tab 要跑一轮');
      expect((await s.syncNow()).errors, isEmpty);
      expect(s.hasHostLaneGap, isFalse, reason: '没失败：再进 tab 不跑全部通道');

      failing.add(host);
      await s.syncWithBackend(host); // 推送 / 长轮询 / 后置步骤触发的单独一轮
      expect(s.hasHostLaneGap, isTrue);
      await s.syncNow();
      expect(s.hasHostLaneGap, isTrue, reason: '补的那一轮也没成：缺口还在');

      failing.clear();
      await s.syncNow();
      expect(s.hasHostLaneGap, isFalse);
    });

    test('只是云盘那一路失败：不算 host 缺口（不为坏掉的云盘每次进 tab 去打 host）', () async {
      final Set<SyncAssetStore> failing = <SyncAssetStore>{cloud};
      final SrsSyncScheduler s = gapScheduler(failing: failing);
      addTearDown(s.dispose);
      final SrsSyncNowResult r = await s.syncNow();
      expect(r.errors, isNotEmpty);
      expect(s.hasHostLaneGap, isFalse);
      await s.syncWithBackend(cloud);
      expect(s.hasHostLaneGap, isFalse);
    });

    test('库没开 / 首次没确认的一轮什么都没跑：不算补上', () async {
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => null,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(host);
          return (ran: 1, errors: const <Object>[]);
        },
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (_) {},
        viaHost: (SyncAssetStore b) => identical(b, host),
      );
      addTearDown(s.dispose);
      await s.syncNow();
      expect(s.hasHostLaneGap, isTrue);
    });

    test('直连位置拉取按 60 s 节流，只跑给定的那组通道', () async {
      DateTime now = DateTime(2026, 11, 28, 10);
      final List<SyncAssetStore> ran = <SyncAssetStore>[];
      final SrsSyncScheduler s = gapScheduler(
        failing: <SyncAssetStore>{},
        clock: () => now,
      );
      addTearDown(s.dispose);
      Future<({int ran, List<Object> errors})> cloudOnly(
        Future<void> Function(SyncAssetStore) body,
      ) async {
        ran.add(cloud);
        await body(cloud);
        return (ran: 1, errors: const <Object>[]);
      }

      expect(await s.pullDirectLocationsThrottled(cloudOnly), isTrue);
      now = now.add(const Duration(seconds: 30));
      expect(await s.pullDirectLocationsThrottled(cloudOnly), isFalse);
      now = now.add(const Duration(seconds: 31));
      expect(await s.pullDirectLocationsThrottled(cloudOnly), isTrue);
      expect(ran, <SyncAssetStore>[cloud, cloud]);
    });

    // 审查后修正 1：缺口轮只补经 host 那一路，不跑云盘 / 文件夹；按 60 s 节流。
    test(
      'syncHostLaneGap 只跑给定的互联通道 + 本机目录，补上缺口；开跑后 60 s 内 hostLaneGapThrottled',
      () async {
        DateTime now = DateTime(2026, 11, 28, 10);
        final LocalDirectoryAssetStore localDir = LocalDirectoryAssetStore(
          Directory(p.join(Directory.systemTemp.path, 'fushi_srs_gap_local')),
        );
        final List<SyncAssetStore> ran = <SyncAssetStore>[];
        int allChannelRuns = 0;
        final SrsSyncScheduler s = SrsSyncScheduler(
          readStore: () async => store,
          channels: (Future<void> Function(SyncAssetStore) body) async {
            allChannelRuns++;
            return (ran: 0, errors: const <Object>[]);
          },
          directoryKeyOf: (SyncAssetStore b) async =>
              'k:${identityHashCode(b)}',
          localDirectories: () async => <SrsLocalDirectory>[
            SrsLocalDirectory(directoryKey: 'local', store: localDir),
          ],
          onDataChanged: () {},
          onNotice: (_) {},
          clock: () => now,
          viaHost: (SyncAssetStore b) => identical(b, host),
          runner:
              (
                SyncAssetStore backend,
                SrsDbStore st,
                String key, {
                SrsLocationKey? locationKey,
              }) async {
                ran.add(backend);
                return SrsSync2Report();
              },
        );
        addTearDown(s.dispose);
        expect(s.hostLaneGapThrottled, isFalse);
        final SrsSyncNowResult r = await s.syncHostLaneGap((
          Future<void> Function(SyncAssetStore) body,
        ) async {
          await body(host);
          return (ran: 1, errors: const <Object>[]);
        });
        expect(r.errors, isEmpty);
        expect(r.ran, 2);
        expect(ran, <SyncAssetStore>[host, localDir], reason: '云盘不在这一轮');
        expect(allChannelRuns, 0, reason: '不走全部通道');
        expect(s.hasHostLaneGap, isFalse);
        expect(s.hostLaneGapThrottled, isTrue);
        now = now.add(const Duration(seconds: 61));
        expect(s.hostLaneGapThrottled, isFalse);
      },
    );

    test('syncHostLaneGap：互联通道在认证阶段就抛（restoreAuth 等）→ 缺口还在', () async {
      final SrsSyncScheduler s = gapScheduler(failing: <SyncAssetStore>{});
      addTearDown(s.dispose);
      final SrsSyncNowResult r = await s.syncHostLaneGap(
        (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: <Object>[StateError('restoreAuth failed')]),
      );
      expect(r.errors, hasLength(1));
      expect(s.hasHostLaneGap, isTrue);
    });

    // 审查后修正 3：整轮里互联通道在进轮次之前抛的错（目录身份读不到）不能被记成补上。
    test('整轮里互联通道读目录身份抛错 → 不记补上；云盘那条抛同样的错不影响', () async {
      SyncAssetStore? throwsOn;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          final List<Object> errors = <Object>[];
          int ran = 0;
          for (final SyncAssetStore b in <SyncAssetStore>[host, cloud]) {
            try {
              await body(b);
              ran++;
            } catch (e) {
              errors.add(e);
            }
          }
          return (ran: ran, errors: errors);
        },
        directoryKeyOf: (SyncAssetStore b) async {
          if (identical(b, throwsOn)) throw StateError('no identity');
          return 'k:${identityHashCode(b)}';
        },
        onDataChanged: () {},
        onNotice: (_) {},
        viaHost: (SyncAssetStore b) => identical(b, host),
        runner:
            (
              SyncAssetStore backend,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async => SrsSync2Report(),
      );
      addTearDown(s.dispose);
      throwsOn = host;
      expect((await s.syncNow()).errors, hasLength(1));
      expect(s.hasHostLaneGap, isTrue, reason: '互联通道这一轮没跑到');

      throwsOn = cloud;
      expect((await s.syncNow()).errors, hasLength(1));
      expect(s.hasHostLaneGap, isFalse, reason: '只是云盘那条的错');
    });

    // 审查后修正 2：轮次进行中记了缺口（长轮询拿到基线 / 失败）→ 这一轮不算补上，之后开跑的一轮才算。
    test('轮次进行中 markHostLaneGap：这一轮不记补上，下一轮才补上', () async {
      final Completer<void> gate = Completer<void>();
      bool hold = true;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(host);
          return (ran: 1, errors: const <Object>[]);
        },
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (_) {},
        viaHost: (SyncAssetStore b) => identical(b, host),
        runner:
            (
              SyncAssetStore backend,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              if (hold) await gate.future;
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      final Future<SrsSyncNowResult> round = s.syncNow();
      await pumpEventQueue();
      s.markHostLaneGap();
      gate.complete();
      await round;
      expect(s.hasHostLaneGap, isTrue);
      hold = false;
      await s.syncNow();
      expect(s.hasHostLaneGap, isFalse);
    });
  });

  group('多个同步目录（云盘 + 互联同时开着）', () {
    test('同一份操作传到每个目录；再同步不换设备身份（段不再只到先跑的那个）', () async {
      final Directory cloudRoot = Directory.systemTemp.createTempSync(
        'fushi_srs_cloud_',
      );
      addTearDown(() => cloudRoot.deleteSync(recursive: true));
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(cloudRoot));
          await body(LocalDirectoryAssetStore(root));
          return (ran: 2, errors: const <Object>[]);
        },
      );
      expect((await s.syncNow()).ran, 2);
      final String device = store.sync2Device!;
      final int cloudFirst = await ownSegments(cloudRoot, store);
      final int rootFirst = await ownSegments(root, store);
      expect(cloudFirst, greaterThan(0));
      expect(rootFirst, greaterThan(0), reason: '后跑的目录同样收到全部操作');
      // 上传进度按位置各记一份。
      expect(
        (await uploadedLocations(
          store,
        )).map((Map<String, Object?> l) => l['location']).toSet(),
        <String>{'local:${cloudRoot.path}', 'local:${root.path}'},
      );
      await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kSrsTestProfile, 'Expression'): '雨',
        },
      );
      expect((await s.syncNow()).ran, 2);
      expect(store.sync2Device, device, reason: '没有分叉就不换设备身份');
      expect(await ownSegments(cloudRoot, store), greaterThan(cloudFirst));
      expect(await ownSegments(root, store), greaterThan(rootFirst));
    });

    test('本机开着互联服务：host 自己的同步目录也参与（没有任何通道也算同步过）', () async {
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
      );
      expect((await s.syncNow()).ran, 1);
      expect(await ownSegments(root, store), greaterThan(0));
      expect(store.trustedClock.isAnchored, isTrue);
    });

    test('立即同步：通道抛错与报告带错都记成失败，不算同步成功', () async {
      final StateError unreachable = StateError('host unreachable');
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          // 第一条通道：引擎跑完但目录身份拿不到（报告带错，没抛）。
          await body(LocalDirectoryAssetStore(root));
          // 第二条通道：抛错，由通道 runner 记账。
          return (ran: 1, errors: <Object>[unreachable]);
        },
        directoryKeyOf: (SyncAssetStore b) async => null,
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
      );
      final SrsSyncNowResult r = await s.syncNow();
      expect(r.ran, 0);
      expect(r.unconfigured, isFalse);
      expect(r.errors, hasLength(2));
      expect(
        (r.errors.first as SrsSyncReportError).message,
        kSrsSyncDirectoryIdentityUnavailable,
      );
      expect(r.errors.last, same(unreachable));
    });

    test('立即同步：本机 SRS 副本打不开时如实报未同步，不算成功、也不说成没配置', () async {
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => null,
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(root));
          return (ran: 1, errors: const <Object>[]);
        },
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(root),
          ),
        ],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
      );
      final SrsSyncNowResult r = await s.syncNow();
      expect(r.ran, 0);
      expect(r.unconfigured, isFalse);
      expect(
        r.errors.map((Object e) => (e as SrsSyncReportError).message),
        <String>[kSrsSyncStoreUnavailable, kSrsSyncStoreUnavailable],
      );
    });

    test('立即同步：没有通道也没有本机目录 = 没配置', () async {
      final SrsSyncNowResult r = await scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
      ).syncNow();
      expect(r.unconfigured, isTrue);
    });

    test('目录身份拿不到（云盘账户还没认出来）：这一轮不跑，不当成新目录', () async {
      int runs = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => null,
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              runs++;
              return SrsSync2Report();
            },
      );
      final SrsSync2Report r = await s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      expect(r.error, kSrsSyncDirectoryIdentityUnavailable);
      expect(runs, 0);
      expect(await uploadedLocations(store), isEmpty);
      expect(await ownSegments(root, store), 0);
    });

    // 去抖是墙钟定时器：用真实 delay 驱动时，机器一忙 5 ms 的间隔就会拉长到超过去抖窗口，
    // 「去抖期间不跑」随负载随机失败。改用 fakeAsync 精确推进时间；runner 等依赖全是
    // 内存里的 Future，flushMicrotasks 即可跑完一轮。
    test('host 收到客户端写入：去抖后只跑一次本机目录，不跑通道', () {
      fakeAsync((FakeAsync async) {
        final List<String> keys = <String>[];
        int channelRuns = 0;
        final SrsSyncScheduler s = SrsSyncScheduler(
          readStore: () async => store,
          channels: (Future<void> Function(SyncAssetStore) body) async {
            channelRuns++;
            return (ran: 0, errors: const <Object>[]);
          },
          directoryKeyOf: (SyncAssetStore b) async => 'cloud',
          localDirectories: () async => <SrsLocalDirectory>[
            SrsLocalDirectory(
              directoryKey: 'interconnect:host',
              store: LocalDirectoryAssetStore(root),
            ),
          ],
          onDataChanged: () {},
          onNotice: (SrsSyncNotice _) {},
          hostWriteDebounce: const Duration(milliseconds: 30),
          runner:
              (
                SyncAssetStore b,
                SrsDbStore st,
                String key, {
                SrsLocationKey? locationKey,
              }) async {
                keys.add(key);
                return SrsSync2Report();
              },
        );
        addTearDown(s.dispose);
        for (int i = 0; i < 5; i++) {
          s.notifyLocalDirectoryWritten();
          async.elapse(const Duration(milliseconds: 5));
        }
        expect(keys, isEmpty, reason: '去抖期间不跑');
        // 最后一次写入后已过 5 ms；再推 24 ms 正好差 1 ms 满 30 ms 去抖窗口。
        async.elapse(const Duration(milliseconds: 24));
        expect(keys, isEmpty, reason: '最后一次写入后还没满去抖窗口');
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(keys, <String>['interconnect:host']);
        expect(channelRuns, 0);
        // 销毁后再来的写入不再触发。
        s.dispose();
        s.notifyLocalDirectoryWritten();
        async.elapse(const Duration(milliseconds: 80));
        async.flushMicrotasks();
        expect(keys, hasLength(1));
      });
    });

    test('坏文件只记一次日志，不影响结果', () async {
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async =>
                SrsSync2Report()
                  ..errors.add('devices/x/seg-1-2-00000000.bin: bad'),
      );
      final SrsSync2Report r = await s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      expect(r.error, isNull);
      expect(r.errors, hasLength(1));
    });

    test('同时触发的几轮依次跑，不交错改同一份本机同步状态', () async {
      int running = 0;
      int maxRunning = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              running++;
              if (running > maxRunning) maxRunning = running;
              await Future<void>.delayed(const Duration(milliseconds: 20));
              running--;
              return SrsSync2Report();
            },
      );
      await Future.wait(<Future<SrsSync2Report>>[
        for (int i = 0; i < 4; i++)
          s.syncWithBackend(LocalDirectoryAssetStore(root)),
      ]);
      expect(maxRunning, 1);
    });
  });

  // 只有协议 1 旧根 `v2/` 的位置：新代明确拒绝（G8-7c 偏离 D21 的定案，内核 `gen4/oldroot.rs`），不迁移、不搬媒体
  // （以前这里测的是旧根媒体的后台迁移，那套装配已删）。
  group('只有协议 1 旧根的位置（明确拒绝）', () {
    /// 在 [cloudRoot] 上放一个只有协议 1 旧根的集合（v1 meta + 按名字存的明文媒体），交回位置上全部文件的字节快照。
    Future<Map<String, List<int>>> protocol1Only(Directory cloudRoot) async {
      final Directory v1 = Directory(
        p.join(await collectionDir(cloudRoot, store), kSrsSync2V1Folder),
      );
      File(p.join(v1.path, 'meta.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'v': 1,
            'minReader': 1,
            'collection': 'c1',
            'createdAt': 1,
          }),
        );
      for (int i = 0; i < 3; i++) {
        File(p.join(v1.path, kSrsMediaFolder, 'old$i.png'))
          ..createSync(recursive: true)
          ..writeAsBytesSync(<int>[i, 7]);
      }
      return snapshot(cloudRoot);
    }

    test('立即同步报协议 1、只提示一次、位置上一个字节不写；互联 host 目录照常同步', () async {
      final Directory cloudRoot = Directory(p.join(root.path, 'cloud'))
        ..createSync();
      final Map<String, List<int>> before = await protocol1Only(cloudRoot);
      final Directory hostRoot = Directory(p.join(root.path, 'host'))
        ..createSync();
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(cloudRoot));
          return (ran: 1, errors: const <Object>[]);
        },
        localDirectories: () async => <SrsLocalDirectory>[
          SrsLocalDirectory(
            directoryKey: 'interconnect:host',
            store: LocalDirectoryAssetStore(hostRoot),
          ),
        ],
      );
      addTearDown(s.dispose);
      for (int i = 0; i < 2; i++) {
        final SrsSyncNowResult r = await s.syncNow();
        expect(
          r.errors.whereType<SrsSyncReportError>().map(
            (SrsSyncReportError e) => e.message,
          ),
          <String>[kSrsLocationProtocol1Root],
        );
        expect(await snapshot(cloudRoot), before, reason: '被拒的位置一个字节都不写');
        expect(await ownSegments(hostRoot, store), greaterThan(0));
      }
      expect(
        notices.where(
          (SrsSyncNotice n) => n == SrsSyncNotice.locationProtocol1,
        ),
        hasLength(1),
      );
    });

    test('关掉这个位置：立即同步不报错、不算 ran，位置上照旧一个字节不写', () async {
      final Directory cloudRoot = Directory(p.join(root.path, 'cloud'))
        ..createSync();
      final Map<String, List<int>> before = await protocol1Only(cloudRoot);
      final String key = 'local:${cloudRoot.path}';
      final Set<String> disabled = <String>{};
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async {
          await body(LocalDirectoryAssetStore(cloudRoot));
          return (ran: 1, errors: const <Object>[]);
        },
        locationDisabled: disabled.contains,
      );
      addTearDown(s.dispose);
      expect((await s.syncNow()).errors, isNotEmpty);
      disabled.add(key);
      final SrsSyncNowResult off = await s.syncNow();
      expect(off.errors, isEmpty, reason: '关掉不是失败');
      expect(off.ran, 0);
      expect(await snapshot(cloudRoot), before);
    });
  });

  group('按位置收手与发布轮合并（PR #2768 / #2764 审查）', () {
    test('文件夹位置的发布轮：排着还没开跑的合并成一轮，已开跑的不复用', () async {
      final Completer<void> gate = Completer<void>();
      int folderReads = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        folderLocations: () async {
          folderReads++;
          return const <SrsFolderLocation>[];
        },
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              await gate.future;
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      // 一轮通道同步占着串行队列；后台迁移这时每补一批绑定就请一轮文件夹发布。
      final Future<SrsSync2Report> busy = s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      final List<Future<SrsSyncNowResult>> asked = <Future<SrsSyncNowResult>>[
        for (int i = 0; i < 6; i++) s.syncFolderLocations(),
      ];
      for (final Future<SrsSyncNowResult> f in asked) {
        expect(identical(f, asked.first), isTrue, reason: '排着的请求复用同一轮');
      }
      gate.complete();
      await busy;
      await Future.wait(asked);
      expect(folderReads, 1, reason: '六次请求只跑一轮');
      await s.syncFolderLocations();
      expect(folderReads, 2, reason: '上一轮跑完之后再请：新起一轮');
    });

    test('一轮跑到一半关掉位置：按关掉交回，之后的媒体对账不做；打开后照常', () async {
      final Directory loc = Directory(p.join(root.path, 'loc'))..createSync();
      final Directory media = Directory(p.join(root.path, '_media'))
        ..createSync();
      final _GatedListBackend backend = _GatedListBackend(loc);
      final Set<String> disabled = <String>{};
      int mediaRuns = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'local:loc',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        readMediaRoot: () async => media,
        locationDisabled: disabled.contains,
        mediaRunner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              Directory mediaRoot, {
              SrsMediaCipher? cipher,
              required String locationId,
              void Function(int done, int total)? onProgress,
              bool Function()? deferRemaining,
            }) async {
              mediaRuns++;
              return SrsMediaSyncReport();
            },
      );
      addTearDown(s.dispose);
      final Completer<void> gate = Completer<void>();
      backend.gate = gate;
      final Future<SrsSync2Report> round = s.syncWithBackend(backend);
      await backend.reached.future;
      disabled.add('local:loc');
      gate.complete();
      expect((await round).error, kSrsSyncLocationDisabled);
      expect(mediaRuns, 0, reason: '关掉之后不再开媒体对账');

      disabled.clear();
      expect((await s.syncWithBackend(backend)).error, isNull);
      expect(mediaRuns, 1);
    });
  });

  group('文件夹存储位置（设计 §6.5）', () {
    /// 文件夹位置上这个集合的新根（`v4/`；dir 取内核 identity 回包的）。
    Future<Directory> folderRoot(SrsFolderLocation l) async =>
        srsFolderNewRoot(l, await srsFolderLocationDir(store));

    test('可用的文件夹：立即同步跑它、写新根 v4 布局、算进 ran', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'usb',
        path: folder.path,
      );
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        folderLocations: () async => <SrsFolderLocation>[loc],
      );
      final SrsSyncNowResult r = await s.syncNow();
      expect(r.ran, 1);
      expect(r.errors, isEmpty);
      expect(s.folderErrors, isEmpty);
      expect(
        Directory(
          p.join((await folderRoot(loc)).path, 'devices', store.sync2Device!),
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        contains(startsWith('seg-')),
      );
      expect(
        (await uploadedLocations(
          store,
        )).map((Map<String, Object?> l) => l['location']),
        contains(loc.locationId),
      );
    });

    // G8-7c 复核 + 第六波：移除位置 = 配置里去掉、同一个事务记进待忘清单；内核由调度器忘掉。复习模块没起 / 卡片库没开
    // 时移除照样生效，之后补忘；不能出现「配置里没了、内核状态还在、再也没人清」。
    test('移除文件夹位置：待忘清单里的位置由调度器忘掉、划掉；卡片库没开时留着，之后（或下一轮开头）补忘', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_forget_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'usb',
        path: folder.path,
      );
      final List<SrsFolderLocation> config = <SrsFolderLocation>[loc];
      final Set<String> pending = <String>{};
      SrsSyncScheduler withStore(Future<SrsDbStore?> Function() readStore) =>
          SrsSyncScheduler(
            readStore: readStore,
            channels: (Future<void> Function(SyncAssetStore) body) async =>
                (ran: 0, errors: const <Object>[]),
            directoryKeyOf: (SyncAssetStore b) async => 'k',
            folderLocations: () async => <SrsFolderLocation>[...config],
            onDataChanged: () {},
            onNotice: (SrsSyncNotice _) {},
            pendingForgets: () => <String>{...pending},
            onForgotten: (String id) async => pending.remove(id),
          );
      // 内核记着这个位置的同步状态（`status` 的 `locations`，不看传没传过东西）。
      Future<bool> tracked() async {
        final Object? all = (await store.sync2Status())['locations'];
        return all is List &&
            all.any((Object? l) => l is Map && l['location'] == loc.locationId);
      }

      final SrsSyncScheduler s = withStore(() async => store);
      addTearDown(s.dispose);
      final int succeeded = srsSyncRoundsSucceeded.value;
      expect((await s.syncFolderLocations()).ran, 1);
      expect(await tracked(), isTrue);
      // 成功的一轮记进全局计数（保留副本等「第一次同步成功」的消费方据此重读）。
      expect(srsSyncRoundsSucceeded.value, succeeded + 1);

      // 移除（页面那一步）：配置去掉 + 记进清单。卡片库没开（复习模块没起的等价情形）：什么都不做、不抛，清单留着。
      config.clear();
      pending.add(loc.locationId);
      final SrsSyncScheduler closed = withStore(() async => null);
      addTearDown(closed.dispose);
      await closed.forgetPendingLocations();
      expect(pending, <String>{loc.locationId});
      expect(await tracked(), isTrue);

      // 运行时起来：内核忘掉、清单划掉；再忘一次删掉 0 行。
      await s.forgetPendingLocations();
      expect(pending, isEmpty);
      expect(await tracked(), isFalse);
      expect(
        (await srsSync4ForgetLocation(store, loc.locationId))['forgotten'],
        0,
      );

      // 下一轮开头也补忘：重新加回、同步一轮建出状态，再移除，跑一轮文件夹同步 = 忘掉。
      config.add(loc);
      expect((await s.syncFolderLocations()).ran, 1);
      expect(await tracked(), isTrue);
      config.clear();
      pending.add(loc.locationId);
      expect((await s.syncFolderLocations()).ran, 0);
      expect(pending, isEmpty);
      expect(await tracked(), isFalse);
    });

    test('文件夹不在（U 盘没插）：记进 folderErrors，不算立即同步失败；插回后清掉', () async {
      final Directory parent = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_missing_',
      );
      addTearDown(() => parent.deleteSync(recursive: true));
      final String path = p.join(parent.path, 'usb');
      final SrsFolderLocation loc = SrsFolderLocation(id: 'usb', path: path);
      final SrsSyncScheduler s = scheduler(
        folderLocations: () async => <SrsFolderLocation>[loc],
      );
      final SrsSyncNowResult r = await s.syncNow();
      // 通道那一份照常成功；不可用的文件夹既不算 ran，也不进 errors。
      expect(r.ran, 1);
      expect(r.errors, isEmpty);
      expect(r.unconfigured, isFalse);
      expect(s.folderErrors.keys, <String>['usb']);
      expect(s.folderErrors['usb'], isA<FileSystemException>());
      expect(Directory(path).existsSync(), isFalse, reason: '不替用户建目录');

      Directory(path).createSync();
      final SrsSyncNowResult again = await s.syncNow();
      expect(again.ran, 2);
      expect(s.folderErrors, isEmpty);
    });

    test(
      '文件夹位置新根的 meta.json 不见了而已有数据：不重写、记进 folderErrors、不算 ran；放回后恢复、媒体根仍是 v4',
      () async {
        final Directory folder = Directory.systemTemp.createTempSync(
          'fushi_srs_folder_meta_',
        );
        addTearDown(() => folder.deleteSync(recursive: true));
        final SrsFolderLocation loc = SrsFolderLocation(
          id: 'nas',
          path: folder.path,
        );
        final SrsSyncScheduler s = scheduler(
          channels: (Future<void> Function(SyncAssetStore) body) async =>
              (ran: 0, errors: const <Object>[]),
          folderLocations: () async => <SrsFolderLocation>[loc],
        );
        expect((await s.syncNow()).ran, 1);
        final File meta = File(
          p.join((await folderRoot(loc)).path, 'meta.json'),
        );
        final String original = meta.readAsStringSync();
        expect((jsonDecode(original) as Map)['media'], kSrs4Root);
        meta.deleteSync();
        final SrsSyncNowResult r = await s.syncNow();
        expect(r.ran, 0);
        expect(meta.existsSync(), isFalse, reason: '不替一份可能还在的 meta.json 重写');
        expect(
          (s.folderErrors['nas']! as SrsSyncReportError).message,
          kSrsSync2MetaUnavailable,
        );
        meta.writeAsStringSync(original);
        expect((await s.syncNow()).ran, 1);
        expect(s.folderErrors, isEmpty);
        expect(meta.readAsStringSync(), original, reason: '媒体根仍是 v4、没被重写');
      },
    );

    test('一个用途都没勾的位置：保留配置但不跑', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_idle_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'idle',
        path: folder.path,
        sync: false,
        media: false,
      );
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        folderLocations: () async => <SrsFolderLocation>[loc],
      );
      final SrsSyncNowResult r = await s.syncNow();
      expect(r.ran, 0);
      expect(folder.listSync(), isEmpty);
    });

    test('归档位置：一个旧 head 也不删', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_archive_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'archive',
        path: folder.path,
        sync: false,
        media: false,
        archive: true,
      );
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        folderLocations: () async => <SrsFolderLocation>[loc],
      );
      for (int i = 0; i < 5; i++) {
        await store.createNote(
          noteTypeId: store.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(kSrsTestProfile, 'Expression'): '雪$i',
          },
        );
        expect((await s.syncNow()).ran, 1);
      }
      final List<String> heads = <String>[
        for (final FileSystemEntity e in Directory(
          p.join((await folderRoot(loc)).path, 'devices', store.sync2Device!),
        ).listSync())
          if (p.basename(e.path).startsWith('head-')) p.basename(e.path),
      ];
      expect(heads.length, greaterThanOrEqualTo(5), reason: '归档只写不删');
    });
  });

  group('runOnAuthenticatedSyncChannels', () {
    test('只对已认证通道跑；SRS 数据经通道后端落盘', () async {
      final _AssetBackend cloud = _AssetBackend(LocalDirectoryAssetStore(root));
      final _AssetBackend offline = _AssetBackend(
        LocalDirectoryAssetStore(root),
        authenticated: false,
      );
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
        SyncChannel(cloud, type: SyncBackendType.webDav),
        SyncChannel(offline, type: SyncBackendType.fushiServer),
      ];
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) =>
            runOnAuthenticatedSyncChannels(
              db: db,
              body: (SyncRemote b) => body(b),
            ),
      );
      expect((await s.syncNow()).ran, 1);
      expect(cloud.restoreCalls, 1);
      expect(offline.restoreCalls, 1);
      expect(store.trustedClock.isAnchored, isTrue);
    });

    test('where 筛掉的通道不认证、不跑（复习推送按互联 / 云盘分两条，反馈 O4MSorhpie）', () async {
      final _AssetBackend cloud = _AssetBackend(LocalDirectoryAssetStore(root));
      final _AssetBackend interconnect = _AssetBackend(
        LocalDirectoryAssetStore(root),
      );
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
        SyncChannel(cloud, type: SyncBackendType.webDav),
        SyncChannel(interconnect, type: SyncBackendType.fushiServer),
      ];
      final List<SyncRemote> ran = <SyncRemote>[];
      final ({int ran, List<Object> errors}) n =
          await runOnAuthenticatedSyncChannels(
            db: db,
            where: (SyncChannel c) => !c.isInterconnect,
            body: (SyncRemote b) async => ran.add(b),
          );
      expect(n.ran, 1);
      expect(ran, <SyncRemote>[cloud]);
      expect(cloud.restoreCalls, 1);
      expect(interconnect.restoreCalls, 0, reason: '用不到的通道不刷新认证');
    });

    test('已认证通道这轮抛错：不算跑过，异常带回给调用方（不能说成没配置）', () async {
      final _AssetBackend interconnect = _AssetBackend(
        LocalDirectoryAssetStore(root),
      );
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
        SyncChannel(interconnect, type: SyncBackendType.fushiServer),
      ];
      final StateError unreachable = StateError('host unreachable');
      final ({int ran, List<Object> errors}) n =
          await runOnAuthenticatedSyncChannels(
            db: db,
            body: (SyncRemote _) async => throw unreachable,
          );
      expect(n.ran, 0);
      expect(n.errors, <Object>[unreachable]);
    });

    // BUG-5262（反馈 w8sFMyflft）：互联对端离线（电脑没开）是预期状态。此前每次复习自动推送都把
    // 「No reachable Fushi server address」连同整段堆栈记成用户可见错误，roundFailed / autoPushSkipped
    // 诊断也逐轮刷。改后：错误日志一条不加；诊断只在状态切换（失败开始 / 恢复）时各记一条。
    test('对端离线：自动推送几轮，错误日志 0 条，诊断只记状态切换', () async {
      final _AssetBackend interconnect = _AssetBackend(
        LocalDirectoryAssetStore(root),
      );
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
        SyncChannel(interconnect, type: SyncBackendType.fushiServer),
      ];
      bool peerOnline = false;
      // 生产的通道运行器（srs_app_runtime.dart 的互联那条推送）。
      Future<({int ran, List<Object> errors})> channels(
        Future<void> Function(SyncAssetStore) body,
      ) => runOnAuthenticatedSyncChannels(
        db: db,
        body: (SyncRemote b) => body(b),
      );
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: channels,
        directoryKeyOf: (SyncAssetStore b) async => 'interconnect',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              if (!peerOnline) throw SyncPeerUnreachableError();
              return SrsSync2Report();
            },
      );
      addTearDown(s.dispose);
      final ErrorLogService logs = ErrorLogService.instance;
      await logs.clear();
      int diagnostics(String source) => logs.diagnosticEntries
          .where((ErrorLogEntry e) => e.source == source)
          .length;

      for (int i = 0; i < 4; i++) {
        expect(
          await s.autoPush(channels, lane: 'interconnect'),
          isFalse,
          reason: '离线仍算没推成，SrsLocalPush 照常退避',
        );
      }
      expect(s.autoPushSkipReason('interconnect'), kSrsAutoPushPeerOffline);
      expect(logs.entries, isEmpty, reason: '对端离线不是应用错误');
      expect(diagnostics('SrsSyncScheduler.roundFailed'), 1);
      expect(diagnostics('SrsSyncScheduler.autoPushSkipped'), 1);
      expect(s.roundStatsFor(interconnect).consecutiveFailures, 4);

      peerOnline = true;
      expect(await s.autoPush(channels, lane: 'interconnect'), isTrue);
      expect(await s.autoPush(channels, lane: 'interconnect'), isTrue);
      expect(s.autoPushSkipReason('interconnect'), isNull);
      expect(s.roundStatsFor(interconnect).consecutiveFailures, 0);
      expect(
        diagnostics('SrsSyncScheduler.roundRecovered'),
        1,
        reason: '恢复只记一次',
      );

      peerOnline = false;
      expect(await s.autoPush(channels, lane: 'interconnect'), isFalse);
      expect(
        diagnostics('SrsSyncScheduler.roundFailed'),
        2,
        reason: '恢复后再次离线是新的一次状态切换',
      );
      expect(logs.entries, isEmpty);
    });

    test('非离线的通道异常照常记进错误日志', () async {
      final _AssetBackend interconnect = _AssetBackend(
        LocalDirectoryAssetStore(root),
      );
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[
        SyncChannel(interconnect, type: SyncBackendType.fushiServer),
      ];
      await ErrorLogService.instance.clear();
      final ({int ran, List<Object> errors}) n =
          await runOnAuthenticatedSyncChannels(
            db: db,
            body: (SyncRemote _) async => throw StateError('boom'),
          );
      expect(n.errors, hasLength(1));
      expect(ErrorLogService.instance.entries, hasLength(1));
    });

    test('没配置任何同步后端：什么都不做', () async {
      debugSyncChannelsOverride = (SyncRepository _) async => <SyncChannel>[];
      int called = 0;
      final ({int ran, List<Object> errors}) n =
          await runOnAuthenticatedSyncChannels(
            db: FushiDatabase.forTesting(
              DatabaseConnection(NativeDatabase.memory()),
            ),
            body: (SyncRemote _) async => called++,
          );
      expect(n.ran, 0);
      expect(n.errors, isEmpty);
      expect(called, 0);
    });
  });

  test('接线守卫：常规同步每条通道 orchestrator.run() 之后调通道后置步骤', () {
    final String body = DartSource.library(
      'lib/src/sync/sync_auto_trigger.dart',
    ).bodyCode('_runSyncChannelInner');
    final int run = body.indexOf('await orchestrator.run()');
    final int hook = body.indexOf('syncChannelPostRunHook');
    expect(run, greaterThanOrEqualTo(0));
    expect(hook, greaterThan(run), reason: 'SRS 同步必须在常规同步成功之后跑');
    // 模块关着时没有任何钩子：默认为 null。
    expect(syncChannelPostRunHook, isNull);
  });

  // 反馈 OMWOurRQKb：关库（退出 / 备份恢复 / 数据根迁移）时 SRS 同步还在跑，半截同步打在
  // 已关闭的连接上（`SrsDbStore._loadLocal`「connection was closed」）。关库前先让 canRun
  // 变 false 再 quiesce：新一轮不开，在跑的一轮等它收尾。
  group('关库协作', () {
    test('canRun 为 false：不开新一轮、不碰 runner，报 store 不可用', () async {
      int runs = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: notices.add,
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              runs++;
              return SrsSync2Report();
            },
        canRun: () => false,
      );
      final SrsSync2Report r = await s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      expect(r.error, kSrsSyncStoreUnavailable);
      expect(runs, 0);
    });

    test('quiesce 等在跑的一轮结束；之后排进来的轮次在库关着时直接收手', () async {
      bool open = true;
      int runs = 0;
      final Completer<void> release = Completer<void>();
      final Completer<void> started = Completer<void>();
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: notices.add,
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              runs++;
              started.complete();
              await release.future;
              return SrsSync2Report();
            },
        canRun: () => open,
      );
      final Future<SrsSync2Report> inFlight = s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      await started.future;
      // 关库开始：先标成不可用，再等。
      open = false;
      final Future<SrsSync2Report> queued = s.syncWithBackend(
        LocalDirectoryAssetStore(root),
      );
      bool quiesced = false;
      final Future<void> q = s.quiesce().then((_) => quiesced = true);
      await Future<void>.delayed(Duration.zero);
      expect(quiesced, isFalse, reason: '在跑的一轮没结束前 quiesce 不能返回');
      release.complete();
      await q;
      expect((await inFlight).error, isNull);
      expect((await queued).error, kSrsSyncStoreUnavailable);
      expect(runs, 1, reason: '排队的一轮在库关着时不该跑');
    });
  });

  group('轮次合并与取证（XDV7Mzc2gw / kB2ltk0u9F / U37Aku3oeL）', () {
    late Directory crumbs;
    setUp(() {
      crumbs = Directory.systemTemp.createTempSync('srs_crumbs_');
      ActivityBreadcrumb.directoryResolver = () => crumbs;
    });
    tearDown(() async {
      await HeldMarkerFile.closeAllForTesting();
      ActivityBreadcrumb.directoryResolver = () =>
          ErrorLogService.instance.appDirectory;
      crumbs.deleteSync(recursive: true);
    });

    File crumb() =>
        File(p.join(crumbs.path, 'activity_$kSrsSyncActivity.breadcrumb'));

    /// 空白 = 没有面包屑（清除不删文件，见 [HeldMarkerFile]）。
    bool hasCrumb() =>
        crumb().existsSync() && crumb().readAsStringSync().trim().isNotEmpty;

    test('同一后端排队中的请求合并成一轮，已开跑的不复用', () async {
      final Completer<void> gate = Completer<void>();
      int runs = 0;
      bool crumbDuringRun = false;
      final SyncAssetStore backend = LocalDirectoryAssetStore(root);
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async {
              runs++;
              crumbDuringRun = hasCrumb();
              if (runs == 1) await gate.future;
              return SrsSync2Report();
            },
      );
      // 第一轮开跑并卡在 gate；随后三次触发（本机推送 / 长轮询 / 进 tab）都排在它后面。
      final Future<SrsSync2Report> first = s.syncWithBackend(backend);
      await pumpEventQueue();
      final Future<SrsSync2Report> a = s.syncWithBackend(backend);
      final Future<SrsSync2Report> b = s.syncWithBackend(backend);
      final Future<SrsSync2Report> c = s.syncWithBackend(backend);
      expect(identical(a, b) && identical(b, c), isTrue);
      expect(identical(first, a), isFalse, reason: '已开跑的一轮不能被复用');
      expect(s.roundStatsFor(backend).coalesced, 2);
      gate.complete();
      await Future.wait(<Future<SrsSync2Report>>[first, a, b, c]);
      expect(runs, 2, reason: '排队中的三次触发只跑一轮');
      expect(crumbDuringRun, isTrue, reason: '跑的时候要有活动面包屑');
      expect(hasCrumb(), isFalse, reason: '跑完清掉面包屑');
      expect(s.roundStatsFor(backend).queued, 0);
      expect(s.roundStatsFor(backend).running, 0);
    });

    test('开头的细分步骤写进面包屑（i8qNDs_V_D：死在「开始」阶段时要知道是哪一步）', () async {
      String? atStore;
      String? atKey;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async {
          atStore = crumb().readAsStringSync();
          return store;
        },
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async {
          atKey = crumb().readAsStringSync();
          return 'k';
        },
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async => SrsSync2Report(),
      );
      await s.syncWithBackend(LocalDirectoryAssetStore(root));
      expect(atStore, contains('stage=start:store '));
      expect(atKey, contains('stage=start:directoryKey '));
      expect(atKey, contains('rss='));
      expect(hasCrumb(), isFalse, reason: '跑完清掉面包屑');
    });

    test(
      '文件夹位置与云盘同一套进度 / 面包屑：报到「下载 n/总数」「上传」，跑的时候有 backend=folder 的面包屑',
      () async {
        // 真机（小米平板 5，3 GB 真实库）：首次从文件夹收 125 个段跑了好几分钟，界面全程停在「正在准备」、
        // 进程死在里面也不留面包屑——文件夹这条路径以前一个进度回调都没接。
        final Directory folder = Directory.systemTemp.createTempSync(
          'fushi_srs_folder_progress_',
        );
        addTearDown(() => folder.deleteSync(recursive: true));
        final SrsFolderLocation loc = SrsFolderLocation(
          id: 'usb',
          path: folder.path,
        );
        final (FushiDatabase otherDb, SrsDbStore other) =
            await openSrsTestStore(deviceId: 'other');
        addTearDown(otherDb.close);
        final String rain = await other.createNote(
          noteTypeId: other.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(kSrsTestProfile, 'Expression'): '雨',
          },
        );
        await srsSyncFolderLocation(location: loc, store: other);

        final List<SrsSyncProgress> seen = <SrsSyncProgress>[];
        final List<String> crumbsSeen = <String>[];
        void onProgress() {
          final SrsSyncProgress? v = srsSyncProgress.value;
          if (v == null) return;
          seen.add(v);
          if (hasCrumb()) crumbsSeen.add(crumb().readAsStringSync());
        }

        srsSyncProgress.addListener(onProgress);
        addTearDown(() => srsSyncProgress.removeListener(onProgress));
        final SrsSyncScheduler s = SrsSyncScheduler(
          readStore: () async => store,
          channels: (Future<void> Function(SyncAssetStore) body) async =>
              (ran: 0, errors: const <Object>[]),
          directoryKeyOf: (SyncAssetStore b) async => 'k',
          folderLocations: () async => <SrsFolderLocation>[loc],
          onDataChanged: () {},
          onNotice: (SrsSyncNotice _) {},
        );
        final SrsSyncNowResult r = await s.syncFolderLocations();
        expect(r.ran, 1);
        expect(s.folderErrors, isEmpty);
        final List<SrsSyncProgress> downloads = <SrsSyncProgress>[
          for (final SrsSyncProgress v in seen)
            if (v.stage == SrsSyncStage.downloading) v,
        ];
        expect(downloads, isNotEmpty, reason: '收段要报「下载 n/总数」，不能停在「准备」');
        expect(downloads.last.total, greaterThan(0));
        expect(downloads.last.done, downloads.last.total);
        expect(
          seen.map((SrsSyncProgress v) => v.stage),
          contains(SrsSyncStage.uploading),
        );
        expect(
          crumbsSeen.any((String c) => c.contains('backend=folder')),
          isTrue,
          reason: '跑的时候要有活动面包屑',
        );
        expect(hasCrumb(), isFalse, reason: '跑完清掉面包屑');
        expect(srsSyncProgress.value, isNull);
        expect(await store.note(rain), isNotNull, reason: '段确实收进了本机');
      },
    );

    test('文件夹报告的唯一分类：收手 / 口令类问题 / 位置自身的错 / 需要升级', () {
      SrsFolderSyncReport withOps(SrsSync2Report ops) =>
          SrsFolderSyncReport(ops: ops);
      expect(classifySrsFolderReport(SrsFolderSyncReport()), (
        stopped: false,
        locationError: null,
      ));
      expect(
        classifySrsFolderReport(
          withOps(SrsSync2Report()..error = kSrsSync2Stopped),
        ),
        (stopped: true, locationError: null),
      );
      for (final String crypto in kSrsLocationCryptoErrors) {
        expect(
          classifySrsFolderReport(withOps(SrsSync2Report()..error = crypto)),
          (stopped: false, locationError: null),
          reason: '$crypto 由 locationCrypto 显示，不算这个位置的错',
        );
      }
      expect(
        classifySrsFolderReport(
          withOps(SrsSync2Report()..error = kSrsSync2MetaUnavailable),
        ),
        (stopped: false, locationError: kSrsSync2MetaUnavailable),
      );
      expect(
        classifySrsFolderReport(withOps(SrsSync2Report()..needsUpgrade = true)),
        (stopped: false, locationError: kSrsSyncNeedsUpgrade),
      );
      expect(
        classifySrsFolderReport(
          withOps(SrsSync2Report()..error = kSrsLocationProtocol1Root),
        ),
        (stopped: false, locationError: kSrsLocationProtocol1Root),
        reason: '只有协议 1 旧根的位置是这个位置的错，带专门的机读码',
      );
    });

    test('文件夹一轮跑到一半收手：连续失败数不动、不记 folderErrors、不算 ran', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_stop_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'usb',
        path: folder.path,
      );
      final (FushiDatabase otherDb, SrsDbStore other) = await openSrsTestStore(
        deviceId: 'other',
      );
      addTearDown(otherDb.close);
      for (int i = 0; i < 3; i++) {
        await other.createNote(
          noteTypeId: other.lapisNoteTypeId,
          fieldsById: <String, String>{
            srsLapisFieldId(kSrsTestProfile, 'Expression'): '雨$i',
          },
        );
        await srsSyncFolderLocation(location: loc, store: other);
      }
      bool stop = false;
      void onProgress() {
        if (srsSyncProgress.value?.stage == SrsSyncStage.downloading) {
          stop = true;
        }
      }

      srsSyncProgress.addListener(onProgress);
      addTearDown(() => srsSyncProgress.removeListener(onProgress));
      final SrsSyncScheduler s = scheduler(
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        folderLocations: () async => <SrsFolderLocation>[loc],
        locationDisabled: (String id) => stop && id == loc.locationId,
      );
      s.folderRoundStats.consecutiveFailures = 3;
      final SrsSyncNowResult r = await s.syncFolderLocations();
      expect(stop, isTrue, reason: '这一轮确实开拉了');
      expect(r.ran, 0);
      expect(s.folderErrors, isEmpty);
      expect(
        s.folderRoundStats.consecutiveFailures,
        3,
        reason: '收手既不算失败、也不算成功（不清零）',
      );
      expect(s.folderRoundStats.running, 0);
    });

    test('缺口令的文件夹位置：每轮照常报 locationCrypto，不算失败、不刷诊断；也不碰云盘那份统计', () async {
      final Directory folder = Directory.systemTemp.createTempSync(
        'fushi_srs_folder_needs_key_',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final SrsFolderLocation loc = SrsFolderLocation(
        id: 'nas',
        path: folder.path,
      );
      SrsLocationKey? current = await srsDeriveLocationKey(
        store,
        'correct horse',
        pendingEnable: true,
      );
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async => 'k',
        folderLocations: () async => <SrsFolderLocation>[loc],
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        locationKey: (String id) => id == loc.locationId ? current : null,
        onEncryptionEnabled: (String id, SrsLocationKey k) async => current = k,
      );
      expect((await s.syncFolderLocations()).ran, 1);
      expect(s.locationCrypto[loc.locationId]?.encrypted, isTrue);

      // 本机忘了口令（换机器 / 清了数据）：位置照样每轮报「需要口令」。
      current = null;
      final SrsSyncRoundStats cloud = s.roundStatsFor(
        LocalDirectoryAssetStore(root),
      )..consecutiveFailures = 2;
      for (int i = 0; i < 3; i++) {
        final SrsSyncNowResult r = await s.syncFolderLocations();
        expect(r.ran, 1, reason: '口令类问题不进 folderErrors（与 UI 分流一致）');
        expect(s.locationCrypto[loc.locationId]?.error, kSrsSync2NeedsKey);
        expect(s.folderErrors, isEmpty);
      }
      expect(
        s.folderRoundStats.consecutiveFailures,
        0,
        reason: '缺口令是没处理的配置状态，不是这一轮失败',
      );
      expect(s.folderRoundStats.lastFailureAt, isNull);
      expect(cloud.consecutiveFailures, 2, reason: '文件夹成功不清云盘攒下的连续失败');
    });

    test('失败轮次累计连续失败数；成功清零；面包屑不残留', () async {
      int runs = 0;
      final SrsSyncScheduler s = SrsSyncScheduler(
        readStore: () async => store,
        channels: (Future<void> Function(SyncAssetStore) body) async =>
            (ran: 0, errors: const <Object>[]),
        directoryKeyOf: (SyncAssetStore b) async {
          runs++;
          if (runs <= 2) {
            throw const SocketException('No reachable Fushi server address');
          }
          return 'k';
        },
        onDataChanged: () {},
        onNotice: (SrsSyncNotice _) {},
        runner:
            (
              SyncAssetStore b,
              SrsDbStore st,
              String key, {
              SrsLocationKey? locationKey,
            }) async => SrsSync2Report(),
      );
      final SyncAssetStore backend = LocalDirectoryAssetStore(root);
      await expectLater(
        s.syncWithBackend(backend),
        throwsA(isA<SocketException>()),
      );
      await expectLater(
        s.syncWithBackend(backend),
        throwsA(isA<SocketException>()),
      );
      expect(s.roundStatsFor(backend).consecutiveFailures, 2);
      expect(s.roundStatsFor(backend).lastFailureAt, isNotNull);
      expect(hasCrumb(), isFalse);
      await s.syncWithBackend(backend);
      expect(s.roundStatsFor(backend).consecutiveFailures, 0);
    });

    test('进程死在一轮里：下次启动折成 activityCrashRecovered（带阶段与内存）', () {
      ActivityBreadcrumb.mark(
        kSrsSyncActivity,
        'stage=uploading backend=X queued=3 rss=812MB',
      );
      final List<ExitReportEntry> recovered = collectActivityBreadcrumbs(
        crumbs,
      );
      expect(recovered, hasLength(1));
      expect(recovered.single.severe, isTrue);
      expect(recovered.single.source, kActivityCrashRecoveredSource);
      expect(recovered.single.text, contains('srs_sync'));
      expect(recovered.single.text, contains('stage=uploading'));
      expect(hasCrumb(), isFalse);
    });
  });
}
