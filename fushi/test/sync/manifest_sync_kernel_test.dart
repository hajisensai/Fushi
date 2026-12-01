/// 清单类种类同步内核的契约（架构重构 B2，`sync_orchestrator/manifest_sync.part.dart`）。
///
/// 对登记表里**每个**清单类种类（`kManifestKinds`）跑同一组用例：空库不建空文件、别的设备
/// 的坏清单跳过并记一条、本端的坏清单自愈重写、读清单时凭据失效冲出本轮不记报告行、
/// 老 host 没有端点记「对端版本过旧」且不推。新增一个清单类种类自动被这里覆盖。
///
/// 外加云通道标签同步的端到端（拍板 cloud-tags：云盘通道同步标签）。
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_peer_gap.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/kinds/manifest_kind.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';

import 'fake_asset_store.dart';
import 'sync_orchestrator_test.dart' show FakeSyncBackend;

/// 读 JSON 资产时按需抛错的云后端。
class _FailingReadBackend extends FakeSyncBackend {
  _FailingReadBackend(super.store);

  Exception? readError;

  @override
  Future<Object?> getJsonAsset(String assetId) {
    final Exception? error = readError;
    if (error != null) throw error;
    return super.getJsonAsset(assetId);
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

SyncPeerGapDimension _peerGapOf(SyncKindId id) => switch (id) {
  SyncKindId.collections => SyncPeerGapDimension.collections,
  SyncKindId.tags => SyncPeerGapDimension.tags,
  SyncKindId.mediaLinks => SyncPeerGapDimension.mediaLinks,
  SyncKindId.onlineLibrary => SyncPeerGapDimension.onlineLibrary,
  _ => throw ArgumentError.value(id),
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

  SyncOrchestrator orch(FushiDatabase db, SyncRemote backend, String id) =>
      SyncOrchestrator(
        db: db,
        backend: backend,
        dictionaryResourceRoot: work,
        audioDatabaseRoot: work,
        tempDir: work,
        deviceId: id,
        enabled: const <SyncToggle>{SyncToggle.favorites},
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

  test('四个清单类种类都在登记表上', () {
    expect(
      kManifestKinds.map((ManifestKind<CanonicalJsonManifest> k) => k.id),
      unorderedEquals(<SyncKindId>[
        SyncKindId.onlineLibrary,
        SyncKindId.collections,
        SyncKindId.tags,
        SyncKindId.mediaLinks,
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

      test('文件箱：别的设备的坏清单跳过、记一条，本轮照常跑完', () async {
        await store.putJsonAsset(
          kSyncCollectionsNamespace,
          kind.fileNameFor('devZ'),
          'not a manifest',
        );
        final SyncRunReport report = await run(
          memDb(),
          FakeSyncBackend(store),
          'devA',
          only,
        );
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

      test('文件箱：读清单时凭据失效冲出本轮，不记成报告行', () async {
        await store.putJsonAsset(
          kSyncCollectionsNamespace,
          kind.fileNameFor('devZ'),
          'not a manifest',
        );
        final SyncAuthError refused = SyncAuthError(
          'Server refused (403)',
          kind: SyncAuthFailureKind.forbidden,
        );
        final _FailingReadBackend backend = _FailingReadBackend(store)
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
        expect(report.hasPeerGap(_peerGapOf(kind.id)), isTrue);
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

      // 收敛后再同步：两端都不再写。
      final List<int> before = <int>[
        for (final String name in await filesOf(kTagsManifestKind))
          (await store.getBytesAsset(
            '$kSyncCollectionsNamespace/$name',
          ))!.length,
      ];
      expect(
        (await run(a, backendA, 'devA', collectionsAndTags)).tagsUpdated,
        0,
      );
      expect(
        (await run(b, backendB, 'devB', collectionsAndTags)).tagsUpdated,
        0,
      );
      expect(<int>[
        for (final String name in await filesOf(kTagsManifestKind))
          (await store.getBytesAsset(
            '$kSyncCollectionsNamespace/$name',
          ))!.length,
      ], before);
    });
  });
}
