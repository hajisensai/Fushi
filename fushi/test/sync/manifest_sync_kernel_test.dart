/// 清单类种类同步内核的契约（架构重构 B2，`sync_orchestrator/manifest_sync.part.dart`）。
///
/// 对登记表里**每个**清单类种类（`kManifestKinds`）跑同一组用例：空库不建空文件、别的设备
/// 的坏清单跳过并记一条且本轮不推进基线、本端的坏清单自愈重写、读清单时凭据失效冲出本轮（通道级
/// 鉴权失败）不记报告行、逐文件循环头的取消、老 host 没有端点记「对端版本过旧」且不推、两台设备
/// 收敛后再同步一轮本端文件零写入 / 互联零推送。新增一个清单类种类自动被这里覆盖（按种类的
/// 造数与基线探针对 sealed 的 `ManifestKind` 穷举，漏写编不过）。
///
/// 外加云通道标签同步的端到端（拍板 cloud-tags：云盘通道同步标签），与书的读完标记两条通道的
/// 端到端（BUG-5948：桌面标了读完，手机只拿到位置）。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_module_gate.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_state_apply_lock.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/media_path_probe.dart';
import 'package:fushi_engine/sync/aggregate_peer_snapshot_cache.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:path/path.dart' as p;

import 'fake_asset_store.dart';
import 'sync_orchestrator_test.dart' show FakeSyncBackend;

/// 记账的云后端：按文件名记本种类清单的写入 / 读取次数；读 JSON 资产时可按需抛错，或在
/// 第 [cancelAfterReads] 次读之后翻转取消信号。
class _CountingBackend extends FakeSyncBackend {
  _CountingBackend(super.store);

  Exception? readError;
  final List<String> writes = <String>[];
  final List<String> reads = <String>[];
  _Flag? cancelOnRead;

  static String _nameOf(String assetId) =>
      assetId.substring(assetId.lastIndexOf('/') + 1);

  @override
  Future<Object?> getJsonAsset(String assetId) async {
    final Exception? error = readError;
    if (error != null) throw error;
    reads.add(_nameOf(assetId));
    final Object? json = await super.getJsonAsset(assetId);
    cancelOnRead?.cancelled = true;
    return json;
  }

  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) {
    writes.add(name);
    return super.putJsonAsset(namespaceId, name, json);
  }
}

/// 可在任意时刻翻转的取消信号。
class _Flag implements SyncCancellation {
  bool cancelled = false;

  @override
  bool get isCancelled => cancelled;

  @override
  void throwIfCancelled() {
    if (cancelled) throw const SyncCancelledException();
  }
}

/// 没有任何清单端点的老 host（能力端点也没有）。推送一调就算错。
class _LegacyHost extends InterconnectSyncBackend {
  _LegacyHost() : super.withProbe((String u, String t) async => true);

  int pushes = 0;

  @override
  Future<List<M>?> getLiveManifests<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
  ) async => null;

  @override
  Future<void> pushLiveManifest<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
    M manifest,
  ) async => pushes++;

  @override
  Future<HostCapabilities> hostCapabilities() async =>
      HostCapabilities.legacyHost;
}

/// 一台只存不算的 host：并集种类存最后一次 POST 的那份（初始 = 空库的本机清单），按设备分份
/// 的种类按设备存 PUT 的那份。记推送次数。
class _HostState {
  _HostState(this.emptyDb);

  final FushiDatabase emptyDb;
  final Map<SyncKindId, CanonicalJsonManifest> union =
      <SyncKindId, CanonicalJsonManifest>{};
  final Map<SyncKindId, Map<String, CanonicalJsonManifest>> perDevice =
      <SyncKindId, Map<String, CanonicalJsonManifest>>{};
  int pushes = 0;
}

class _MemoryHost extends InterconnectSyncBackend {
  _MemoryHost(this.state) : super.withProbe((String u, String t) async => true);

  final _HostState state;

  @override
  Future<List<M>?> getLiveManifests<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
  ) async => switch (kind) {
    final HostedManifestKind<M> hosted => <M>[
      (state.union[kind.id] as M?) ?? await hosted.loadLocal(state.emptyDb),
    ],
    PerDeviceManifestKind<M>() => <M>[
      for (final CanonicalJsonManifest m
          in state.perDevice[kind.id]?.values ??
              const <CanonicalJsonManifest>[])
        m as M,
    ],
  };

  @override
  Future<void> pushLiveManifest<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
    M manifest,
  ) async {
    state.pushes++;
    switch (kind) {
      case HostedManifestKind<M>():
        state.union[kind.id] = manifest;
      case final PerDeviceManifestKind<M> perDevice:
        (state.perDevice[kind.id] ??=
                <String, CanonicalJsonManifest>{})[perDevice.deviceOf(
              manifest,
            )] =
            manifest;
    }
  }

  @override
  Future<HostCapabilities> hostCapabilities() async =>
      HostCapabilities.legacyHost;
}

/// 合集 / 标签共用的造数：一个挂了成员的合集（零成员合集在清单调和里按「移空自删」处理）。
Future<int> _seedCollection(FushiDatabase db) async {
  final int c = await db.createMediaCollection('系列A');
  await db.addToCollection(c, MediaKind.video, 'ep1');
  return c;
}

/// 两台设备都有的同一本书（读完标记只落本机有的书）。
Future<void> _seedBook(FushiDatabase db, String key) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: key,
    uid: Value<String>('u-$key'),
    title: 'T $key',
    epubPath: '/m/$key.epub',
    extractDir: StoredPath.external('/m/$key'),
    chapterCount: 3,
    chaptersJson: '[]',
    importedAt: 1,
  ),
);

/// 让 [kind] 在设备 [a] 上有一份非空清单（[b] 是另一台设备，有的种类要两边都有宿主对象）。
Future<void> _seed(
  ManifestKind<CanonicalJsonManifest> kind,
  FushiDatabase a,
  FushiDatabase b,
) async {
  switch (kind) {
    case CollectionsManifestKind():
      await _seedCollection(a);
    case TagsManifestKind():
      await _seedCollection(b);
      await a.addTagToCollection(
        await _seedCollection(a),
        await a.getOrCreateTagByName('追番'),
      );
    case MediaLinksManifestKind():
      await a.upsertManualMediaLink(
        relation: MediaLinkRelation.adaptation,
        from: (kind: MediaLinkKind.book, key: 'novel'),
        to: (kind: MediaLinkKind.videoEpisode, key: 'video/movie'),
        at: 10,
      );
    case OnlineLibraryManifestKind():
      await a.addMusicRemoteTrackToLibrary(
        MusicRemoteTracksCompanion.insert(
          trackUid: 't1',
          kind: 'plugin',
          sourceKey: 'demo-plugin',
          itemId: 'track-t1',
          title: 'Song t1',
          createdAt: 1000,
          updatedAt: 1000,
        ),
        at: 1000,
      );
    case BookFinishMarksManifestKind():
      await _seedBook(a, 'novel');
      await _seedBook(b, 'novel');
      await a.setEpubBookCompleted('novel', DateTime.now());
    case NoticeStatesManifestKind():
      final UpdateFeedService feed = await _feed(a);
      await feed.publish(_newChapter);
      await feed.markAllSeen();
    case VideoArchiveMarksManifestKind():
      await a.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/gone',
          title: 'gone',
          videoPath: StoredPath.external('https://x/gone.mkv'),
        ),
      );
      await a.markVideoBooksArchived(<String>['video/gone'], 5, share: true);
  }
}

Future<UpdateFeedService> _feed(FushiDatabase db) async {
  final PreferencesRepository prefs = PreferencesRepository(db);
  await prefs.loadFromDb();
  return UpdateFeedService(database: db, prefs: prefs);
}

const UpdateFeedDraft _newChapter = UpdateFeedDraft(
  kind: UpdateFeedKind.mangaChapter,
  targetKey: 'mihon-abc|/ch/1',
  title: '漫画',
);

/// [kind] 的同步基线（只在整轮读全时推进）；LWW / 在线源条目没有基线，为 null。
Future<int>? _baselineOf(
  ManifestKind<CanonicalJsonManifest> kind,
  FushiDatabase db,
  SyncRemote backend,
) => switch (kind) {
  CollectionsManifestKind() => SyncRepository(
    db,
  ).getCollectionsSyncBaselineMs(syncChannelScopeOf(backend)),
  TagsManifestKind() ||
  MediaLinksManifestKind() ||
  OnlineLibraryManifestKind() ||
  BookFinishMarksManifestKind() ||
  NoticeStatesManifestKind() ||
  VideoArchiveMarksManifestKind() => null,
};

void main() {
  late Directory work;
  late FakeAssetStore store;
  final List<FushiDatabase> dbs = <FushiDatabase>[];

  FushiDatabase memDb() {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    dbs.add(db);
    return db;
  }

  SyncOrchestrator orch(
    FushiDatabase db,
    SyncRemote backend,
    String id, {
    SyncCancellation cancellation = SyncCancellation.never,
  }) => SyncOrchestrator(
    db: db,
    backend: backend,
    dictionaryResourceRoot: work,
    audioDatabaseRoot: work,
    tempDir: work,
    deviceId: id,
    enabled: const <SyncToggle>{SyncToggle.favorites},
    cancellation: cancellation,
    // 每台设备各自的清单镜像（默认镜像在全局支持目录下，设备之间会串）。
    remoteManifestMirror: DirectoryAggregatePeerSnapshotCache(
      () async => Directory(p.join(work.path, 'mirror-$id')),
    ),
  );

  Future<SyncRunReport> run(
    FushiDatabase db,
    SyncRemote backend,
    String id,
    Set<SyncKindId> kinds,
  ) async {
    final SyncRunReport report = SyncRunReport();
    await orch(db, backend, id).runKinds(report, kinds);
    return report;
  }

  Future<List<String>> filesOf(
    ManifestKind<CanonicalJsonManifest> kind,
  ) async => <String>[
    for (final AssetEntry e in await store.listChildren(
      kSyncCollectionsNamespace,
    ))
      if (!e.isFolder && kind.isFileName(e.name)) e.name,
  ];

  setUp(() async {
    work = await Directory.systemTemp.createTemp('manifest_kernel_');
    store = FakeAssetStore();
  });

  tearDown(() async {
    for (final FushiDatabase db in dbs) {
      await db.close();
    }
    dbs.clear();
    await work.delete(recursive: true);
  });

  test('六个清单类种类都在登记表上', () {
    expect(
      kManifestKinds.map((ManifestKind<CanonicalJsonManifest> k) => k.id),
      unorderedEquals(<SyncKindId>[
        SyncKindId.onlineLibrary,
        SyncKindId.collections,
        SyncKindId.tags,
        SyncKindId.mediaLinks,
        SyncKindId.bookFinishMarks,
        SyncKindId.noticeStates,
        SyncKindId.videoArchiveMarks,
      ]),
    );
  });

  for (final ManifestKind<CanonicalJsonManifest> kind in kManifestKinds) {
    group('清单内核契约：${kind.fileStem}', () {
      final Set<SyncKindId> only = <SyncKindId>{kind.id};

      test('文件箱：空库首轮不建空文件、不记错', () async {
        final SyncRunReport report = await run(
          memDb(),
          FakeSyncBackend(store),
          'devA',
          only,
        );
        expect(report.errors, isEmpty, reason: report.errors.join(' | '));
        expect(await filesOf(kind), isEmpty);
      });

      test('文件箱：别的设备的坏清单跳过、记一条、不推进基线，本轮照常跑完', () async {
        await store.putJsonAsset(
          kSyncCollectionsNamespace,
          kind.fileNameFor('devZ'),
          'not a manifest',
        );
        final FushiDatabase db = memDb();
        final FakeSyncBackend backend = FakeSyncBackend(store);
        final int? baselineBefore = await _baselineOf(kind, db, backend);
        final SyncRunReport report = await run(db, backend, 'devA', only);
        // 没读全（跳过了那份的墓碑）：基线不动，下轮那份读得出时其中的墓碑仍当新闻。
        expect(await _baselineOf(kind, db, backend), baselineBefore);
        expect(report.errors, hasLength(1), reason: report.errors.join(' | '));
        expect(
          report.errors.single,
          contains('peer ${kind.fileStem} manifest'),
        );
        // 本机是空的、本端从没发布过：仍不建文件。
        expect(await filesOf(kind), <String>[kind.fileNameFor('devZ')]);
      });

      test('文件箱：本端的坏清单用本机重写（自愈）', () async {
        await store.putJsonAsset(
          kSyncCollectionsNamespace,
          kind.fileNameFor('devA'),
          'not a manifest',
        );
        final SyncRunReport report = await run(
          memDb(),
          FakeSyncBackend(store),
          'devA',
          only,
        );
        expect(report.errors, hasLength(1), reason: report.errors.join(' | '));
        expect(report.errors.single, contains('own ${kind.fileStem} manifest'));
        final Object? healed = await store.getJsonAsset(
          '$kSyncCollectionsNamespace/${kind.fileNameFor('devA')}',
        );
        expect(kind.decode(healed), isA<CanonicalJsonManifest>());
        // 下一轮本端那份读得出、内容没变：不再记错、不再写。
        final SyncRunReport again = await run(
          memDb(),
          FakeSyncBackend(store),
          'devA',
          only,
        );
        expect(again.errors, isEmpty, reason: again.errors.join(' | '));
      });

      test('文件箱：读清单时凭据失效冲出本轮（通道级鉴权失败），不记成报告行', () async {
        await store.putJsonAsset(
          kSyncCollectionsNamespace,
          kind.fileNameFor('devZ'),
          'not a manifest',
        );
        final SyncAuthError refused = SyncAuthError(
          'Credentials rejected (401)',
          kind: SyncAuthFailureKind.credentials,
        );
        final _CountingBackend backend = _CountingBackend(store)
          ..readError = refused;
        final SyncRunReport report = SyncRunReport();
        await expectLater(
          orch(memDb(), backend, 'devA').runKinds(report, only),
          throwsA(same(refused)),
        );
        expect(report.errors, isEmpty);
      });

      test('互联：老 host 没有端点记「对端版本过旧」，不推', () async {
        final _LegacyHost host = _LegacyHost();
        final SyncRunReport report = await run(memDb(), host, 'devA', only);
        expect(report.hasPeerGap(kind.peerGap), isTrue);
        expect(host.pushes, 0);
      });

      test('文件箱：两台设备收敛后再同步一轮，基线照常推进（对照组）', () async {
        final FushiDatabase db = memDb();
        final FakeSyncBackend backend = FakeSyncBackend(store);
        final int? before = await _baselineOf(kind, db, backend);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await run(db, backend, 'devA', only);
        if (before != null) {
          expect(await _baselineOf(kind, db, backend), greaterThan(before));
        }
      });

      test('文件箱：逐文件循环头过检查点——读完第一份就取消，不读第二份、不留报告行', () async {
        final FushiDatabase y = memDb();
        final FushiDatabase z = memDb();
        await _seed(kind, y, z);
        await run(y, FakeSyncBackend(store), 'devY', only);
        await run(z, FakeSyncBackend(store), 'devZ', only);
        expect(
          await filesOf(kind),
          hasLength(2),
          reason: '要有两份别的设备的文件才验得到「第二份没读」',
        );
        final _Flag flag = _Flag();
        final _CountingBackend backend = _CountingBackend(store)
          ..cancelOnRead = flag;
        final SyncRunReport report = SyncRunReport();
        await expectLater(
          orch(
            memDb(),
            backend,
            'devA',
            cancellation: flag,
          ).runKinds(report, only),
          throwsA(isA<SyncCancelledException>()),
        );
        expect(backend.reads.where(kind.isFileName), hasLength(1));
        expect(backend.writes.where(kind.isFileName), isEmpty);
        expect(report.errors, isEmpty);
      });

      test('文件箱：两台设备收敛后再同步一轮，本端文件零写入', () async {
        final FushiDatabase a = memDb();
        final FushiDatabase b = memDb();
        await _seed(kind, a, b);
        final _CountingBackend backendA = _CountingBackend(store);
        final _CountingBackend backendB = _CountingBackend(store);
        for (int i = 0; i < 2; i++) {
          final SyncRunReport ra = await run(a, backendA, 'devA', only);
          expect(ra.errors, isEmpty, reason: ra.errors.join(' | '));
          final SyncRunReport rb = await run(b, backendB, 'devB', only);
          expect(rb.errors, isEmpty, reason: rb.errors.join(' | '));
        }
        expect(
          backendA.writes.where(kind.isFileName),
          isNotEmpty,
          reason: '造数要真发布出去，零写入的断言才有意义',
        );
        backendA.writes.clear();
        backendB.writes.clear();
        await run(a, backendA, 'devA', only);
        await run(b, backendB, 'devB', only);
        expect(backendA.writes.where(kind.isFileName), isEmpty);
        expect(backendB.writes.where(kind.isFileName), isEmpty);
      });

      test('互联：两台设备收敛后再同步一轮，零推送', () async {
        final FushiDatabase a = memDb();
        final FushiDatabase b = memDb();
        await _seed(kind, a, b);
        final _HostState host = _HostState(memDb());
        final _MemoryHost hostA = _MemoryHost(host);
        final _MemoryHost hostB = _MemoryHost(host);
        for (int i = 0; i < 2; i++) {
          final SyncRunReport ra = await run(a, hostA, 'devA', only);
          expect(ra.errors, isEmpty, reason: ra.errors.join(' | '));
          final SyncRunReport rb = await run(b, hostB, 'devB', only);
          expect(rb.errors, isEmpty, reason: rb.errors.join(' | '));
        }
        expect(host.pushes, greaterThan(0), reason: '造数要真推出去，零推送的断言才有意义');
        host.pushes = 0;
        await run(a, hostA, 'devA', only);
        await run(b, hostB, 'devB', only);
        expect(host.pushes, 0);
      });
    });
  }

  group('云通道标签（拍板 cloud-tags）', () {
    const Set<SyncKindId> collectionsAndTags = <SyncKindId>{
      SyncKindId.collections,
      SyncKindId.tags,
    };

    Future<Set<String>> tagsOf(FushiDatabase db, String collection) async {
      final MediaCollectionRow row = (await db.getMediaCollectionByNaturalKey(
        collection,
        'collection',
      ))!;
      return (await db.getTagsForCollection(
        row.id,
      )).map((BookTagRow t) => t.name).toSet();
    }

    test('一台设备加的标签到另一台，移除也传过去、不被旧文件复活', () async {
      final FushiDatabase a = memDb();
      final FushiDatabase b = memDb();
      for (final FushiDatabase db in <FushiDatabase>[a, b]) {
        final int c = await db.createMediaCollection('系列A');
        // 零成员合集在清单调和里按「移空自删」处理，两端各挂同一个成员。
        await db.addToCollection(c, MediaKind.video, 'ep1');
      }
      final int ca = (await a.getMediaCollectionByNaturalKey(
        '系列A',
        'collection',
      ))!.id;
      await a.addTagToCollection(ca, await a.getOrCreateTagByName('追番'));

      final FakeSyncBackend backendA = FakeSyncBackend(store);
      final FakeSyncBackend backendB = FakeSyncBackend(store);
      expect(
        (await run(a, backendA, 'devA', collectionsAndTags)).errors,
        isEmpty,
      );
      expect(await filesOf(kTagsManifestKind), <String>['tags-devA.json']);
      final SyncRunReport rb = await run(
        b,
        backendB,
        'devB',
        collectionsAndTags,
      );
      expect(rb.errors, isEmpty, reason: rb.errors.join(' | '));
      expect(await tagsOf(b, '系列A'), <String>{'追番'});
      expect(rb.tagsUpdated, greaterThan(0));

      // 让墙钟严格前进：同一毫秒的加入 / 移除戳相等时移除胜，这里要验的是先后。
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final int cb = (await b.getMediaCollectionByNaturalKey(
        '系列A',
        'collection',
      ))!.id;
      await b.removeTagFromCollection(cb, await b.getOrCreateTagByName('追番'));
      await run(b, backendB, 'devB', collectionsAndTags);
      await run(a, backendA, 'devA', collectionsAndTags);
      expect(await tagsOf(a, '系列A'), isEmpty);
      // A 自己那份旧文件（上轮写的「在」）不把标签复活回 B。
      await run(b, backendB, 'devB', collectionsAndTags);
      expect(await tagsOf(b, '系列A'), isEmpty);

      // 收敛后再同步：两端都不再写（按写入次数断言，内容相同的重写也算写）。
      final _CountingBackend countA = _CountingBackend(store);
      final _CountingBackend countB = _CountingBackend(store);
      expect((await run(a, countA, 'devA', collectionsAndTags)).tagsUpdated, 0);
      expect((await run(b, countB, 'devB', collectionsAndTags)).tagsUpdated, 0);
      expect(countA.writes.where(kTagsManifestKind.isFileName), isEmpty);
      expect(countB.writes.where(kTagsManifestKind.isFileName), isEmpty);
    });
  });

  group('通知的已读 / 清除状态（反馈 Zb7o3jYFLb）', () {
    const Set<SyncKindId> notices = <SyncKindId>{SyncKindId.noticeStates};

    Future<void> roundTrip(SyncRemote Function() backend) async {
      final FushiDatabase desk = memDb();
      final FushiDatabase phone = memDb();
      final UpdateFeedService deskFeed = await _feed(desk);
      final UpdateFeedService phoneFeed = await _feed(phone);
      await deskFeed.publish(_newChapter);
      await phoneFeed.publish(_newChapter);

      // 桌面看过 → 手机上的同一条变已读。
      await deskFeed.markAllSeen();
      expect((await run(desk, backend(), 'desk', notices)).errors, isEmpty);
      final SyncRunReport seen = await run(phone, backend(), 'phone', notices);
      expect(seen.errors, isEmpty, reason: seen.errors.join(' | '));
      expect(seen.noticeStatesApplied, 1);
      expect(seen.needsLocalLibraryRefresh, isFalse);
      expect(await phoneFeed.unseenTotal(), 0);
      expect(await phoneFeed.entries(), hasLength(1));

      // 手机清掉 → 桌面跟着清掉，桌面下一轮检查也不再投递回来。
      await phoneFeed.clear();
      await run(phone, backend(), 'phone', notices);
      await run(desk, backend(), 'desk', notices);
      expect(await deskFeed.entries(), isEmpty);
      expect((await deskFeed.publish(_newChapter)).hasNew, isFalse);
      expect(await deskFeed.entries(), isEmpty);

      expect(
        (await run(phone, backend(), 'phone', notices)).noticeStatesApplied,
        0,
      );
    }

    test('互联：一边看过 / 清掉，另一边跟上', () async {
      final _HostState host = _HostState(memDb());
      await roundTrip(() => _MemoryHost(host));
    });

    test('文件箱：同上', () => roundTrip(() => FakeSyncBackend(store)));
  });

  test('视频归档标记：等网络盘答原件在不在时，不占同步状态锁', () async {
    final FushiDatabase desk = memDb();
    final FushiDatabase phone = memDb();
    final File kept = File(p.join(work.path, 'lib', 'other.mkv'));
    await kept.create(recursive: true);
    for (final FushiDatabase db in <FushiDatabase>[desk, phone]) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/movie',
          title: 'movie',
          videoPath: rootRegistry.toStored(
            p.join(work.path, 'lib', 'movie.mkv'),
          ),
        ),
      );
    }
    await desk.markVideoBooksArchived(<String>['video/movie'], 5, share: true);
    const Set<SyncKindId> marks = <SyncKindId>{SyncKindId.videoArchiveMarks};
    await run(desk, FakeSyncBackend(store), 'desk', marks);

    final Completer<void> asked = Completer<void>();
    final Completer<bool> stat = Completer<bool>();
    debugOverrideMediaPathExists((String _) {
      if (!asked.isCompleted) asked.complete();
      return stat.future;
    });
    addTearDown(() => debugOverrideMediaPathExists(null));
    final Future<SyncRunReport> syncing = run(
      phone,
      FakeSyncBackend(store),
      'phone',
      marks,
    );
    await Future.any(<Future<void>>[asked.future, syncing]);
    expect(asked.isCompleted, isTrue, reason: '原件在不在要经有界异步探测');
    await runExclusiveWithSyncStateApply(
      () async {},
    ).timeout(const Duration(seconds: 1));
    expect(stat.isCompleted, isFalse);
    stat.complete(false);
    final SyncRunReport report = await syncing;
    expect(report.errors, isEmpty, reason: report.errors.join(' | '));
    expect(report.videoArchiveMarksApplied, 2, reason: '并入 1 + 落到条目 1');
    expect((await phone.getVideoBookByBookUid('video/movie'))!.archivedAt, 5);
  });

  group('书的读完标记（BUG-5948）', () {
    const Set<SyncKindId> marks = <SyncKindId>{SyncKindId.bookFinishMarks};

    Future<void> tick() =>
        Future<void>.delayed(const Duration(milliseconds: 5));

    /// 报告里的情形：桌面 [desk] 读到最后一章开头、标了读完；手机 [phone] 有同一本书，只拿到
    /// 同步过去的位置。手机同步后书要是「读完」，并触发书架刷新。再反过来：桌面取消标记，
    /// 手机跟着取消，旧的那份不把标记复活。
    Future<void> roundTrip(
      SyncRemote Function() deskBackend,
      SyncRemote Function() phoneBackend,
    ) async {
      final FushiDatabase desk = memDb();
      final FushiDatabase phone = memDb();
      await _seedBook(desk, 'novel');
      await _seedBook(phone, 'novel');
      await _seedBook(phone, 'phone-only');
      await desk.setEpubBookCompleted('novel', DateTime.now());

      final SyncRunReport rd = await run(desk, deskBackend(), 'desk', marks);
      expect(rd.errors, isEmpty, reason: rd.errors.join(' | '));
      final SyncRunReport rp = await run(phone, phoneBackend(), 'phone', marks);
      expect(rp.errors, isEmpty, reason: rp.errors.join(' | '));
      expect(await phone.getCompletedEpubBookKeys(), <String>{'novel'});
      expect(rp.bookFinishMarksApplied, 1);
      expect(rp.needsLocalLibraryRefresh, isTrue);

      // 反向：桌面取消。
      await tick();
      await desk.setEpubBookCompleted('novel', null);
      await run(desk, deskBackend(), 'desk', marks);
      final SyncRunReport unmark = await run(
        phone,
        phoneBackend(),
        'phone',
        marks,
      );
      expect(unmark.errors, isEmpty, reason: unmark.errors.join(' | '));
      expect(await phone.getCompletedEpubBookKeys(), isEmpty);
      expect(unmark.bookFinishMarksApplied, 1);

      // 收敛：再来一轮两边都不再落地，桌面上的取消也没被手机那份旧的「读完」复活。
      await run(desk, deskBackend(), 'desk', marks);
      final SyncRunReport settled = await run(
        phone,
        phoneBackend(),
        'phone',
        marks,
      );
      expect(settled.bookFinishMarksApplied, 0);
      expect(await desk.getCompletedEpubBookKeys(), isEmpty);
      expect(await phone.getCompletedEpubBookKeys(), isEmpty);

      // 手机后来又标了读完（戳更新）：回到桌面。
      await tick();
      await phone.setEpubBookCompleted('novel', DateTime.now());
      await run(phone, phoneBackend(), 'phone', marks);
      final SyncRunReport back = await run(desk, deskBackend(), 'desk', marks);
      expect(back.bookFinishMarksApplied, 1);
      expect(await desk.getCompletedEpubBookKeys(), <String>{'novel'});
    }

    test('互联：桌面的标记 / 取消到手机', () async {
      final _HostState host = _HostState(memDb());
      await roundTrip(() => _MemoryHost(host), () => _MemoryHost(host));
    });

    test('云盘文件箱：桌面的标记 / 取消到手机', () async {
      await roundTrip(
        () => FakeSyncBackend(store),
        () => FakeSyncBackend(store),
      );
      expect(
        await filesOf(kBookFinishMarksManifestKind),
        unorderedEquals(<String>[
          kBookFinishMarksManifestKind.fileNameFor('desk'),
          kBookFinishMarksManifestKind.fileNameFor('phone'),
        ]),
      );
    });
  });
}
