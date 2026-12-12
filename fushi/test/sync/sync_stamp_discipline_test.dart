import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_merge/backup_merge_engine.dart';
import 'package:fushi/src/sync/backup_merge_target.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/sync/aggregate_merge_service.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:path/path.dart' as p;

import 'helpers/backup_merge_source.dart';
import 'temp_dir_cleanup.dart';

/// 架构重构 B7 / 第 0 批遗留（§6）：可移植设置合并、学习事实段合并的时间戳裸比较，
/// 在线同步侧与备份合并侧一起改成同一份毒戳纪律（[syncStampNewer] /
/// [capFutureSyncStamp]，定义在 fushi_core、与 LWW 落库原语同层）。
///
/// 每组用例都同时验「对端的毒戳压不住本机较新值」「本机已存的毒戳被正常值盖掉（自愈）」
/// 「落地的戳截到未来余量内」三条。
void main() {
  const int year = 365 * 24 * 60 * 60 * 1000;
  const int now = 1800000000000;
  const int poison = now + year;
  const int real = now - 1000;
  const int cap = now + kSyncFutureStampToleranceMs;

  FushiDatabase memoryDb() {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  StudySegmentRecord rec(String uid, {required int updatedAt, int ms = 1}) =>
      StudySegmentRecord(
        uid: uid,
        deviceId: 'dev',
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v1',
        format: '',
        title: 'T',
        startAt: 100,
        endAt: 200,
        dateKey: '2026-08-29',
        hour: 12,
        durationMs: ms,
        chars: 0,
        pages: 0,
        updatedAt: updatedAt,
      );

  StudySegmentsCompanion seg(
    String uid, {
    required int updatedAt,
    int ms = 1,
    int startAt = 100,
  }) => StudySegmentsCompanion.insert(
    uid: uid,
    deviceId: 'dev',
    mediaKind: kActivityMediaVideo,
    mediaKey: 'v1',
    title: 'T',
    startAt: startAt,
    endAt: startAt + 100,
    dateKey: '2026-08-29',
    hour: 12,
    durationMs: Value(ms),
    updatedAt: updatedAt,
  );

  group('判据本身', () {
    test('syncStampNewer：毒戳两侧都按 0，平局保留已存', () {
      expect(syncStampNewer(real, poison, nowMs: now), isTrue);
      expect(syncStampNewer(poison, real, nowMs: now), isFalse);
      expect(syncStampNewer(real, real, nowMs: now), isFalse);
      expect(syncStampNewer(poison, 0, nowMs: now), isFalse);
      expect(syncStampNewer(1, poison, nowMs: now), isTrue);
    });

    test('syncStampNewerSql 与 Dart 版逐值一致', () async {
      final FushiDatabase db = memoryDb();
      final List<int> samples = <int>[0, 1, real, now, cap, cap + 1, poison];
      for (final int a in samples) {
        for (final int b in samples) {
          final QueryRow row = await db
              .customSelect(
                'SELECT (${syncStampNewerSql('?1', '?2', nowMs: now)}) AS r',
                variables: <Variable<Object>>[
                  Variable<int>(a),
                  Variable<int>(b),
                ],
              )
              .getSingle();
          expect(
            row.read<int>('r') == 1,
            syncStampNewer(a, b, nowMs: now),
            reason: '$a vs $b',
          );
        }
      }
    });
  });

  group('带戳偏好原语', () {
    test('setPrefIfNewer：对端毒戳不压本机，本机毒戳被盖掉，落地截戳', () async {
      final FushiDatabase db = memoryDb();
      expect(
        await db.setPrefIfNewer('k', 'local', updatedAt: real, nowMs: now),
        isTrue,
      );
      expect(
        await db.setPrefIfNewer('k', 'poison', updatedAt: poison, nowMs: now),
        isFalse,
      );
      expect(await db.getPref('k'), 'local');

      final FushiDatabase healed = memoryDb();
      // 没有既有行：采纳，但戳截到未来余量内。
      expect(
        await healed.setPrefIfNewer('k', 'p', updatedAt: poison, nowMs: now),
        isTrue,
      );
      expect(await healed.getPrefUpdatedAt('k'), cap);
      // 截前的旧毒戳（直接写进库的）被正常值盖掉。
      await healed.customStatement(
        'UPDATE preferences SET updated_at = ? WHERE "key" = ?',
        <Object>[poison, 'k'],
      );
      expect(
        await healed.setPrefIfNewer('k', 'real', updatedAt: real, nowMs: now),
        isTrue,
      );
      expect(await healed.getPref('k'), 'real');
      expect(await healed.getPrefUpdatedAt('k'), real);
    });
  });

  // 第 3 批把有声书位置 / 调轴、视频进度、逐条播放设置等状态从偏好表搬进专用表后，
  // develop 的 `applyStampedIntPrefIfNewer`（BUG-3367 / BUG-5716）没有了用武之地；同一份
  // 纪律由各状态表的落地原语经 [syncStampToLand] / [localSyncStampAfter] 持有。
  group('带戳状态表的落地原语', () {
    test('有声书位置：对端毒戳不压本机，本机毒戳被盖掉，落地截戳', () async {
      final FushiDatabase db = memoryDb();
      final AudiobookStateStore store = AudiobookStateStore(db);
      await store.putPosition('b', positionMs: 1, stampMs: poison);
      expect(
        await store.applyPositionIfNewer(
          'b',
          positionMs: 2,
          stampMs: real,
          nowMs: now,
        ),
        isTrue,
        reason: '本机已存的毒戳按 0，正常值盖掉它',
      );
      expect(
        await store.applyPositionIfNewer(
          'b',
          positionMs: 3,
          stampMs: poison,
          nowMs: now,
        ),
        isFalse,
        reason: '对端毒戳压不住本机较新值',
      );
      expect(await store.position('b'), (positionMs: 2, updatedAtMs: real));

      expect(
        await store.applyPositionIfNewer(
          'fresh',
          positionMs: 4,
          stampMs: poison,
          nowMs: now,
        ),
        isFalse,
        reason: '毒戳按 0，与「无记录」平局，不落',
      );
      expect(
        await store.applyPositionIfNewer(
          'fresh',
          positionMs: 4,
          stampMs: now + 60000,
          nowMs: now,
        ),
        isTrue,
      );
      expect((await store.position('fresh')).updatedAtMs, now + 60000);
    });

    test('有声书调轴：同一纪律；本机写不把已存毒戳续下去', () async {
      final FushiDatabase db = memoryDb();
      final AudiobookStateStore store = AudiobookStateStore(db);
      await db.customStatement(
        'INSERT INTO audiobook_playback_settings '
        '(progress_key, delay_ms, delay_at, updated_at) VALUES (?, ?, ?, ?)',
        <Object>['b', 10, poison, 0],
      );
      expect(
        await store.applyDelayIfNewer(
          'b',
          delayMs: 20,
          stampMs: real,
          nowMs: now,
        ),
        isTrue,
      );
      expect(
        await store.applyDelayIfNewer(
          'b',
          delayMs: 30,
          stampMs: poison,
          nowMs: now,
        ),
        isFalse,
      );
      expect(await store.delay('b'), (delayMs: 20, updatedAtMs: real));

      // 本机写：已存毒戳按 0，盖下的戳是「现在」而不是毒戳 + 1。
      await db.customStatement(
        'UPDATE audiobook_playback_settings SET delay_at = ? '
        'WHERE progress_key = ?',
        <Object>[poison, 'b'],
      );
      expect(await store.recordLocalDelay('b', 40), isTrue);
      expect(
        (await store.delay('b')).updatedAtMs,
        lessThan(DateTime.now().millisecondsSinceEpoch + 1000),
      );
    });

    test('视频进度：断点与看完标记同一纪律', () async {
      final FushiDatabase db = memoryDb();
      final VideoProgressStore store = VideoProgressStore(db, clock: () => now);
      const VideoProgressKey key = VideoProgressKey('v1');
      await store.putPosition(key, positionMs: 100, at: poison);
      expect(
        await store.mergePosition(key, (positionMs: 200, updatedAtMs: real)),
        (positionMs: 200, updatedAtMs: real),
        reason: '本机已存的毒戳按 0，正常值盖掉它',
      );
      expect(
        await store.mergePosition(key, (positionMs: 300, updatedAtMs: poison)),
        (positionMs: 200, updatedAtMs: real),
        reason: '对端毒戳压不住本机',
      );
      const VideoProgressKey other = VideoProgressKey('v2');
      expect(
        await store.mergePosition(other, (
          positionMs: 5,
          updatedAtMs: now + 60000,
        )),
        (positionMs: 5, updatedAtMs: now + 60000),
      );

      expect(
        await store.mergeCompleted('v1', completedAt: real, stampAt: poison),
        isFalse,
        reason: '毒戳按 0，与「无标记」平局',
      );
      expect(
        await store.mergeCompleted('v1', completedAt: real, stampAt: real),
        isTrue,
      );
      expect(
        await store.mergeCompleted('v1', completedAt: null, stampAt: poison),
        isFalse,
      );
      expect((await store.read(key)).completedAt, real);
    });

    test('跨设备状态表字段：折叠与落地同一纪律', () async {
      StateSyncEntry entry(Object? value, int at) => StateSyncEntry(
        table: kStateSyncVideoPlayback,
        row: 'v1',
        field: 'volume',
        value: value,
        at: at,
      );
      // 折叠：毒戳按 0，压不过真实戳。
      expect(
        foldStateSyncEntries(<Iterable<StateSyncEntry>>[
          <StateSyncEntry>[entry(0.9, poison)],
          <StateSyncEntry>[entry(0.4, real)],
        ], nowMs: now).values.single.value,
        0.4,
      );

      final FushiDatabase db = memoryDb();
      await db.patchVideoPlaybackSettings(
        'v1',
        const VideoPlaybackSettingsCompanion(
          volume: Value<double?>(0.1),
          volumeAt: Value<int>(poison),
        ),
      );
      expect(
        await db.applyStateSyncEntries(<StateSyncEntry>[
          entry(0.4, real),
        ], nowMs: now),
        isNotEmpty,
        reason: '本机已存的毒戳按 0，正常值盖掉它',
      );
      expect(
        await db.applyStateSyncEntries(<StateSyncEntry>[
          entry(0.9, poison),
        ], nowMs: now),
        isEmpty,
        reason: '对端毒戳压不住本机',
      );
      VideoPlaybackSettingsRow row = (await db.getVideoPlaybackSettings('v1'))!;
      expect(row.volume, 0.4);
      expect(row.volumeAt, real);

      // 本机从没设过：收，但落地戳截到未来余量内。
      await db.applyStateSyncEntries(<StateSyncEntry>[
        StateSyncEntry(
          table: kStateSyncVideoPlayback,
          row: 'v2',
          field: 'volume',
          value: 0.7,
          at: poison,
        ),
      ], nowMs: now);
      row = (await db.getVideoPlaybackSettings('v2'))!;
      expect(row.volume, 0.7);
      expect(row.volumeAt, cap);
    });
  });

  group('可移植设置（在线同步与备份合并共用）', () {
    test('settingsToAdopt：毒戳不胜出、采纳的戳截断；折叠按可信戳取最新', () {
      const String key = 'custom_themes';
      expect(
        settingsToAdopt(
          local: const <String, PortableSettingValue>{
            key: PortableSettingValue('local', real),
          },
          remote: const <String, PortableSettingValue>{
            key: PortableSettingValue('poison', poison),
          },
          nowMs: now,
        ),
        isEmpty,
      );
      expect(
        settingsToAdopt(
          local: const <String, PortableSettingValue>{
            key: PortableSettingValue('local', poison),
          },
          remote: const <String, PortableSettingValue>{
            key: PortableSettingValue('real', real),
          },
          nowMs: now,
        )[key],
        const PortableSettingValue('real', real),
      );
      expect(
        settingsToAdopt(
          local: const <String, PortableSettingValue>{},
          remote: const <String, PortableSettingValue>{
            key: PortableSettingValue('p', poison),
          },
          nowMs: now,
        )[key],
        const PortableSettingValue('p', cap),
      );
      const SettingsSnapshot a = SettingsSnapshot(
        deviceId: 'a',
        entries: <String, PortableSettingValue>{
          key: PortableSettingValue('poison', poison),
        },
      );
      const SettingsSnapshot b = SettingsSnapshot(
        deviceId: 'b',
        entries: <String, PortableSettingValue>{
          key: PortableSettingValue('real', real),
        },
      );
      for (final List<SettingsSnapshot> order in <List<SettingsSnapshot>>[
        <SettingsSnapshot>[a, b],
        <SettingsSnapshot>[b, a],
      ]) {
        expect(foldSettingsSnapshots(order, nowMs: now)[key]!.value, 'real');
      }
    });
  });

  group('学习事实段（在线并集、落库原语）', () {
    test('mergeStudySegments：毒戳段不压正常段，结果截戳', () {
      final Map<String, StudySegmentRecord> merged =
          AggregateMergeService.mergeStudySegments(
            <StudySegmentRecord>[rec('u', updatedAt: real, ms: 10)],
            <StudySegmentRecord>[rec('u', updatedAt: poison, ms: 99)],
            nowMs: now,
          );
      expect(merged['u']!.durationMs, 10);
      final Map<String, StudySegmentRecord> healed =
          AggregateMergeService.mergeStudySegments(
            <StudySegmentRecord>[rec('u', updatedAt: poison, ms: 99)],
            <StudySegmentRecord>[rec('u', updatedAt: real, ms: 10)],
            nowMs: now,
          );
      expect(healed['u']!.durationMs, 10);
      final Map<String, StudySegmentRecord> onlyPoison =
          AggregateMergeService.mergeStudySegments(
            const <StudySegmentRecord>[],
            <StudySegmentRecord>[rec('u', updatedAt: poison)],
            nowMs: now,
          );
      expect(onlyPoison['u']!.updatedAt, cap);
    });

    test('mergeStudyTombstones：毒戳碑截断、不压正常碑', () {
      const StudyTombstoneRecord poisoned = StudyTombstoneRecord(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v1',
        deletedAt: poison,
      );
      const StudyTombstoneRecord normal = StudyTombstoneRecord(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v1',
        deletedAt: real,
      );
      for (final (List<StudyTombstoneRecord>, List<StudyTombstoneRecord>) io
          in <(List<StudyTombstoneRecord>, List<StudyTombstoneRecord>)>[
            (<StudyTombstoneRecord>[poisoned], <StudyTombstoneRecord>[normal]),
            (<StudyTombstoneRecord>[normal], <StudyTombstoneRecord>[poisoned]),
          ]) {
        expect(
          AggregateMergeService.mergeStudyTombstones(
            io.$1,
            io.$2,
            nowMs: now,
          ).values.single.deletedAt,
          real,
        );
      }
      expect(
        AggregateMergeService.mergeStudyTombstones(
          const <StudyTombstoneRecord>[poisoned],
          const <StudyTombstoneRecord>[],
          nowMs: now,
        ).values.single.deletedAt,
        cap,
      );
    });

    test('upsertStudySegmentsIfNewer：对端毒戳不覆盖，本机毒戳自愈，落地截戳', () async {
      final FushiDatabase db = memoryDb();
      await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
        seg('a', updatedAt: real, ms: 10),
        seg('b', updatedAt: poison, ms: 20),
      ], nowMs: now);
      await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
        seg('a', updatedAt: poison, ms: 99),
      ], nowMs: now);
      final Map<String, StudySegmentRow> rows = <String, StudySegmentRow>{
        for (final StudySegmentRow r in await db.select(db.studySegments).get())
          r.uid: r,
      };
      expect(rows['a']!.durationMs, 10);
      expect(rows['b']!.updatedAt, cap);
      // 截断规则上线前写下的旧毒戳：被正常值盖掉。
      await db.customStatement(
        "UPDATE study_segments SET updated_at = ? WHERE uid = 'b'",
        <Object>[poison],
      );
      await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
        seg('b', updatedAt: real, ms: 30),
      ], nowMs: now);
      final StudySegmentRow b = await (db.select(
        db.studySegments,
      )..where((t) => t.uid.equals('b'))).getSingle();
      expect(b.durationMs, 30);
      expect(b.updatedAt, real);
    });

    test('applyStudySegmentTombstone：毒戳碑截断落地，按截过的戳压段', () async {
      final FushiDatabase db = memoryDb();
      final int profileId = await db.resolveActiveProfileId();
      await db.upsertStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v1',
        deletedAt: real,
        profileId: profileId,
        nowMs: now,
      );
      // 对端毒戳碑（按 0 比较）压不过已存的正常碑：碑不动，返回已存值。
      final int kept = await db.upsertStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v1',
        deletedAt: poison,
        profileId: profileId,
        nowMs: now,
      );
      expect(kept, real);
      expect((await db.getStudySegmentTombstones()).single.deletedAt, real);
      // 没有已存碑：照落，但截到未来余量内。
      final int landed = await db.upsertStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v2',
        deletedAt: poison,
        profileId: profileId,
        nowMs: now,
      );
      expect(landed, cap);
      // 毒戳碑压段按截过的戳：截戳之后开始的段不被删。
      await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
        seg('before', updatedAt: real, startAt: now),
        seg('after', updatedAt: real, startAt: cap + 1),
      ], nowMs: now);
      await db.customStatement("UPDATE study_segments SET media_key = 'v3'");
      await db.applyStudySegmentTombstone(
        mediaKind: kActivityMediaVideo,
        mediaKey: 'v3',
        deletedAt: poison,
        profileId: profileId,
        nowMs: now,
      );
      expect(
        (await db.select(db.studySegments).get())
            .map((StudySegmentRow r) => r.uid)
            .toList(),
        <String>['after'],
      );
    });
  });

  group('备份合并导入（与在线同步同一口径）', () {
    Future<String> buildSrcDb(
      Future<void> Function(FushiDatabase src) seed,
    ) async {
      final Directory dir = await Directory.systemTemp.createTemp('ssd_src_');
      addTearDown(() => cleanupTempDir(dir));
      final FushiDatabase src = FushiDatabase(dir.path);
      await seed(src);
      await src.close();
      return p.join(dir.path, 'fushi.db');
    }

    Future<FushiDatabase> mergeInto(
      String srcDbPath,
      Future<void> Function(FushiDatabase target) seed,
    ) async {
      final Directory dir = await Directory.systemTemp.createTemp('ssd_tgt_');
      final FushiDatabase target = FushiDatabase(dir.path);
      addTearDown(() async {
        await target.close();
        await cleanupTempDir(dir);
      });
      await seed(target);
      final String safe = srcDbPath.replaceAll(r'\', '/');
      await target.customStatement("ATTACH DATABASE '$safe' AS mergesrc");
      await BackupMergeEngine(
        BackupMergeTarget(target),
        source: await mergeSourceOf(target),
        mergePortableSettings: true,
      ).merge();
      await target.customStatement('DETACH DATABASE mergesrc');
      return target;
    }

    int wall() => DateTime.now().millisecondsSinceEpoch;

    test('可移植设置：备份毒戳不压本机，本机毒戳被备份正常值盖掉', () async {
      final int w = wall();
      Future<void> seed(
        FushiDatabase db,
        String a,
        int aAt,
        String b,
        int bAt,
      ) => db.customStatement(
        'INSERT INTO preferences ("key", "value", "updated_at") '
        'VALUES (?, ?, ?), (?, ?, ?)',
        <Object>['custom_themes', a, aAt, 'hover_lookup_modifier', b, bAt],
      );
      final String src = await buildSrcDb(
        (FushiDatabase s) =>
            seed(s, 's:src-poison', w + year, 's:src-real', w - 1000),
      );
      final FushiDatabase target = await mergeInto(
        src,
        (FushiDatabase t) =>
            seed(t, 's:tgt-real', w - 5000, 's:tgt-poison', w + year),
      );
      expect(await target.getPref('custom_themes'), 's:tgt-real');
      expect(await target.getPref('hover_lookup_modifier'), 's:src-real');
      expect(await target.getPrefUpdatedAt('hover_lookup_modifier'), w - 1000);
    });

    test('学习事实段与碑：备份毒戳不压本机、落地截戳', () async {
      final int w = wall();
      final String src = await buildSrcDb((FushiDatabase s) async {
        await s.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
          seg('shared', updatedAt: w + year, ms: 99),
          seg('only-src', updatedAt: w + year, ms: 7, startAt: w + year),
        ], nowMs: w + year);
        await s.upsertStudySegmentTombstone(
          mediaKind: kActivityMediaVideo,
          mediaKey: 'v-tomb',
          deletedAt: w + year,
          nowMs: w + year,
        );
      });
      final FushiDatabase target = await mergeInto(src, (
        FushiDatabase t,
      ) async {
        await t.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
          seg('shared', updatedAt: w - 1000, ms: 10),
        ]);
      });
      final Map<String, StudySegmentRow> rows = <String, StudySegmentRow>{
        for (final StudySegmentRow r
            in await target.select(target.studySegments).get())
          r.uid: r,
      };
      expect(rows['shared']!.durationMs, 10);
      expect(rows['shared']!.updatedAt, w - 1000);
      expect(
        rows['only-src']!.updatedAt,
        lessThanOrEqualTo(wall() + kSyncFutureStampToleranceMs),
      );
      final StudySegmentTombstoneRow tomb =
          (await target.getStudySegmentTombstones()).single;
      expect(
        tomb.deletedAt,
        lessThanOrEqualTo(wall() + kSyncFutureStampToleranceMs),
      );
    });
  });
}
