import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';

import 'fake_asset_store.dart';
import 'sync_orchestrator_test.dart' show FakeSyncBackend;

/// BUG-5780：F5b 把逐条视频播放设置、学习时长覆盖、TTS 断点搬出偏好表后，它们照样随
/// 「同步设置」跨设备（v182 是可同步的偏好键）。两台设备各改一族、交叉改同一字段，
/// 同步后两边逐字段收敛；v182 对端（快照里没有 `state` 段）照常互通。
FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

void main() {
  late Directory work;
  late FakeAssetStore store;
  late FushiDatabase dbA;
  late FushiDatabase dbB;

  SyncOrchestrator orch(FushiDatabase db, String id) => SyncOrchestrator(
    db: db,
    backend: FakeSyncBackend(store),
    dictionaryResourceRoot: work,
    audioDatabaseRoot: work,
    tempDir: work,
    deviceId: id,
    enabled: const <SyncToggle>{SyncToggle.settings},
  );

  /// 只跑「设置」这一种（与 `portable_settings_sync_test` 同一入口）。
  Future<void> syncSettings(FushiDatabase db, String id, SyncRunReport r) =>
      orch(db, id).runKinds(r, const <SyncKindId>{SyncKindId.settings});

  Future<Map<String, StateSyncEntry>> stateOf(
    FushiDatabase db,
  ) async => <String, StateSyncEntry>{
    for (final StateSyncEntry e in await db.readStateSyncEntries()) e.key: e,
  };

  setUp(() async {
    work = await Directory.systemTemp.createTemp('state_sync_');
    store = FakeAssetStore();
    dbA = _memDb();
    dbB = _memDb();
    await SyncRepository(dbA).setSettingsSyncEnabled(true);
    await SyncRepository(dbB).setSettingsSyncEnabled(true);
    addTearDown(() async {
      await dbA.close();
      await dbB.close();
      await work.delete(recursive: true);
    });
  });

  test('两台设备各改一族、交叉改同一字段：同步后逐字段收敛，较新的戳胜', () async {
    // 两台设备上同一个合集（本地 id 可以不同，按自然键对齐）。
    await dbB.createMediaCollection('Noise', collectionType: 'collection');
    final int seriesA = await dbA.createMediaCollection(
      'Show',
      collectionType: 'collection',
    );
    final int seriesB = await dbB.createMediaCollection(
      'Show',
      collectionType: 'collection',
    );
    expect(seriesA, isNot(seriesB));

    // A：逐条音量 + TTS 断点 + 调轴（较旧）。
    await dbA.patchVideoPlaybackSettings(
      'v1',
      const VideoPlaybackSettingsCompanion(
        volume: Value<double?>(0.4),
        volumeAt: Value<int>(1000),
        delayMs: Value<int?>(100),
        delayAt: Value<int>(3000),
      ),
    );
    await dbA.setTtsResumePoint(
      bookKey: 'book-1',
      section: 2,
      matchStart: 10,
      offsetMs: 900,
      audioKey: 'k',
    );
    // B：系列倍速 + 方向 + 学习时长覆盖 + 同一条调轴（较新）。
    await dbB.patchVideoCollectionPlaybackSettings(
      seriesB,
      const VideoCollectionPlaybackSettingsCompanion(
        speed: Value<double?>(1.5),
        speedAt: Value<int>(2000),
      ),
    );
    await dbB.patchVideoPlaybackSettings(
      'v1',
      const VideoPlaybackSettingsCompanion(
        orientation: Value<String?>('landscape'),
        orientationAt: Value<int>(1500),
        delayMs: Value<int?>(200),
        delayAt: Value<int>(4000),
      ),
    );
    await dbB.setMediaPlayCoverage(kMediaPlayCoverageVideo, 'v1', '[[0,30]]');

    final SyncRunReport ra = SyncRunReport();
    await syncSettings(dbA, 'devA', ra);
    final SyncRunReport rb = SyncRunReport();
    await syncSettings(dbB, 'devB', rb);
    final SyncRunReport ra2 = SyncRunReport();
    await syncSettings(dbA, 'devA', ra2);
    expect(<Object>[...ra.errors, ...rb.errors, ...ra2.errors], isEmpty);

    // B 收到了 A 的音量与 TTS 断点；A 收到了 B 的系列倍速、方向、覆盖与更新的调轴。
    expect(rb.settingsImported, greaterThan(0));
    expect(ra2.settingsImported, greaterThan(0));
    expect(await stateOf(dbA), equals(await stateOf(dbB)));

    final VideoPlaybackSettingsRow a = (await dbA.getVideoPlaybackSettings(
      'v1',
    ))!;
    expect(a.volume, 0.4);
    expect(a.orientation, 'landscape');
    expect(a.delayMs, 200, reason: 'B 的调轴戳更新，胜过 A 的');
    expect(a.delayAt, 4000);
    expect((await dbA.getVideoCollectionPlaybackSettings(seriesA))?.speed, 1.5);
    expect(
      await dbA.getMediaPlayCoverage(kMediaPlayCoverageVideo, 'v1'),
      '[[0,30]]',
    );
    expect((await dbB.getTtsResumePoint('book-1'))?.offsetMs, 900);
    expect((await dbB.getVideoPlaybackSettings('v1'))?.delayMs, 200);

    // 收敛之后再跑一轮：两边都没有可收的，也没有新发出的。
    final SyncRunReport rb2 = SyncRunReport();
    await syncSettings(dbB, 'devB', rb2);
    final SyncRunReport ra3 = SyncRunReport();
    await syncSettings(dbA, 'devA', ra3);
    expect(rb2.settingsImported, 0);
    expect(ra3.settingsImported, 0);
    expect(ra3.settingsExported, 0);
  });

  test('v182 对端（快照没有 state 段）照常互通；本机快照只多一个对端会忽略的字段', () async {
    // v182 对端发布的快照：只有 entries。
    final FakeSyncBackend probe = FakeSyncBackend(store);
    await probe.findOrCreateRootFolder();
    final String ns = await probe.ensureNamespace(kSyncSettingsNamespace);
    await probe.putJsonAsset(
      ns,
      settingsSnapshotNameFor('devOld'),
      <String, Object?>{
        'format': SettingsSnapshot.format,
        'version': 1,
        'deviceId': 'devOld',
        'entries': <String, Object?>{
          'custom_themes': <String, Object?>{'v': 's:old', 't': 50},
        },
      },
    );
    await dbA.patchVideoPlaybackSettings(
      'v1',
      const VideoPlaybackSettingsCompanion(
        speed: Value<double?>(2.0),
        speedAt: Value<int>(70),
      ),
    );

    final SyncRunReport ra = SyncRunReport();
    await syncSettings(dbA, 'devA', ra);
    expect(ra.errors, isEmpty);
    expect(await dbA.getPref('custom_themes'), 's:old');

    final Object? own = await probe.getJsonAsset(
      (await probe.findAsset(ns, settingsSnapshotNameFor('devA')))!.id,
    );
    expect(own, isA<Map<String, Object?>>());
    final Map<String, Object?> json = own! as Map<String, Object?>;
    expect(json['version'], 1, reason: '只增字段、不升版本，v182 对端才不拒收');
    expect((json['state']! as Map<String, Object?>).keys, <String>[
      stateSyncKey(kStateSyncVideoPlayback, 'v1', 'speed'),
    ]);
  });

  test('快照解析：没登记的表 / 字段丢掉，不进合并', () {
    final SettingsSnapshot s = SettingsSnapshot.fromJson(<String, Object?>{
      'format': SettingsSnapshot.format,
      'version': 1,
      'deviceId': 'x',
      'entries': <String, Object?>{},
      'state': <String, Object?>{
        stateSyncKey(kStateSyncVideoPlayback, 'v1', 'volume'):
            <String, Object?>{'v': 0.3, 't': 5},
        stateSyncKey(kStateSyncVideoPlayback, 'v1', 'brightness'):
            <String, Object?>{'v': 1, 't': 5},
        stateSyncKey('update_feed_checks', 'anime', 'last'): <String, Object?>{
          'v': 1,
          't': 5,
        },
        'not json': <String, Object?>{'v': 1, 't': 5},
      },
    });
    expect(s.state.keys, <String>[
      stateSyncKey(kStateSyncVideoPlayback, 'v1', 'volume'),
    ]);
    expect(s.state.values.single.value, 0.3);
    expect(s.state.values.single.at, 5);
  });
}
