import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/f5b_state.dart';
import 'package:fushi_subtitle_ref/fushi_subtitle_ref.dart';
import 'package:test/test.dart';

/// BUG-5780：F5b 搬出偏好表的状态族里，v182 随设置同步跨设备的那些搬表后照样经设置同步
/// 流动。三处必须对齐，任何一处漏了就红：
/// 1. `kF5bStateFamilies` 里标「经设置同步」的族所在的表 == 同步登记 [kStateSyncFields]
///    的表；标「留本机」的表一张都不在登记里；
/// 2. 登记里 `video_playback_settings` 的字段 == 读写实现覆盖的字段；
/// 3. 本机每个登记字段设过值后，`readStateSyncEntries` 都读得出、`applyStateSyncEntries`
///    都落得回（往返一遍逐字段相同）。
FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

Set<String> _tablesOf(F5bStateSync sync) => <String>{
  for (final F5bStateFamily f in kF5bStateFamilies)
    if (f.sync == sync) ...f.table.split(' / '),
};

/// 每个登记字段都设上值（戳各不相同）。
Future<void> _seedEverything(FushiDatabase db) async {
  final int series = await db.createMediaCollection(
    'Show',
    collectionType: 'collection',
  );
  await db.patchVideoPlaybackSettings(
    'v1',
    const VideoPlaybackSettingsCompanion(
      delayMs: Value<int?>(120),
      delayAt: Value<int>(101),
      audioTrackId: Value<String?>('2'),
      audioTrackAt: Value<int>(102),
      secondarySubtitle: Value<StoredSubtitleSource?>(
        StoredSubtitleNonPath(SubtitleTrackEmbedded(3)),
      ),
      secondarySubtitleAt: Value<int>(103),
      secondaryDelayMs: Value<int?>(-40),
      secondaryDelayAt: Value<int>(104),
      volume: Value<double?>(0.5),
      volumeAt: Value<int>(105),
      speed: Value<double?>(1.25),
      speedAt: Value<int>(106),
      orientation: Value<String?>('portrait'),
      orientationAt: Value<int>(107),
      danmakuEpisodeId: Value<int?>(9001),
      danmakuEpisodeAt: Value<int>(108),
    ),
  );
  await db.patchVideoCollectionPlaybackSettings(
    series,
    const VideoCollectionPlaybackSettingsCompanion(
      volume: Value<double?>(0.8),
      volumeAt: Value<int>(201),
      speed: Value<double?>(1.5),
      speedAt: Value<int>(202),
    ),
  );
  await db.setMediaPlayCoverage(kMediaPlayCoverageVideo, 'v1', '[[0,10]]');
  await db.setTtsResumePoint(
    bookKey: 'book-1',
    section: 3,
    matchStart: 44,
    offsetMs: 1500,
    audioKey: 'a1',
  );
}

Map<String, StateSyncEntry> _byKey(List<StateSyncEntry> entries) =>
    <String, StateSyncEntry>{for (final StateSyncEntry e in entries) e.key: e};

void main() {
  test('「经设置同步」的族所在的表恰好是同步登记表；留本机的表不在登记里', () {
    expect(
      _tablesOf(F5bStateSync.settingsSync),
      equals(kStateSyncFields.keys.toSet()),
      reason: '可同步的状态表没登记进 kStateSyncFields（或登记了不该同步的表）',
    );
    expect(
      _tablesOf(
        F5bStateSync.deviceLocal,
      ).intersection(kStateSyncFields.keys.toSet()),
      isEmpty,
    );
    // 并进既有内容表的族跟那张表自己的通道走，不进设置同步的状态段。
    expect(
      _tablesOf(
        F5bStateSync.tableChannel,
      ).intersection(kStateSyncFields.keys.toSet()),
      isEmpty,
    );
  });

  test('video_playback_settings 的读写实现覆盖登记的全部字段', () {
    expect(
      videoPlaybackSyncFieldsForTest,
      equals(kStateSyncFields[kStateSyncVideoPlayback]!.toSet()),
    );
  });

  test('每个登记字段都读得出、落得回（往返逐字段相同）', () async {
    final FushiDatabase a = _memDb();
    final FushiDatabase b = _memDb();
    addTearDown(a.close);
    addTearDown(b.close);
    await _seedEverything(a);
    await b.createMediaCollection('Show', collectionType: 'collection');

    final Map<String, StateSyncEntry> fromA = _byKey(
      await a.readStateSyncEntries(),
    );
    final Set<(String, String)> covered = <(String, String)>{
      for (final StateSyncEntry e in fromA.values) (e.table, e.field),
    };
    expect(covered, <(String, String)>{
      for (final MapEntry<String, List<String>> t in kStateSyncFields.entries)
        for (final String f in t.value) (t.key, f),
    }, reason: '登记了的字段读不出来 = 设了值也同步不出去');

    final Set<String> adopted = await b.applyStateSyncEntries(fromA.values);
    expect(adopted, equals(fromA.keys.toSet()));
    expect(_byKey(await b.readStateSyncEntries()), equals(fromA));

    // 再落一遍：同值同戳，什么都不改（幂等）。
    expect(await b.applyStateSyncEntries(fromA.values), isEmpty);
  });

  test('LWW：对端戳不比本机新就不收；显式清除（值 null、戳更新）照收；形状不对的跳过', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    await db.patchVideoPlaybackSettings(
      'v1',
      const VideoPlaybackSettingsCompanion(
        volume: Value<double?>(0.5),
        volumeAt: Value<int>(500),
        audioTrackId: Value<String?>('2'),
        audioTrackAt: Value<int>(500),
      ),
    );
    final Set<String> adopted = await db.applyStateSyncEntries(<StateSyncEntry>[
      // 更旧：不收。
      const StateSyncEntry(
        table: kStateSyncVideoPlayback,
        row: 'v1',
        field: 'volume',
        value: 0.9,
        at: 400,
      ),
      // 更新的显式清除：收。
      const StateSyncEntry(
        table: kStateSyncVideoPlayback,
        row: 'v1',
        field: 'audio_track',
        value: null,
        at: 600,
      ),
      // 形状不对：跳过。
      const StateSyncEntry(
        table: kStateSyncVideoPlayback,
        row: 'v1',
        field: 'orientation',
        value: 'sideways',
        at: 700,
      ),
      // 没登记的字段：跳过。
      const StateSyncEntry(
        table: kStateSyncVideoPlayback,
        row: 'v1',
        field: 'brightness',
        value: 1,
        at: 700,
      ),
    ]);
    expect(adopted, <String>{
      stateSyncKey(kStateSyncVideoPlayback, 'v1', 'audio_track'),
    });
    final VideoPlaybackSettingsRow row = (await db.getVideoPlaybackSettings(
      'v1',
    ))!;
    expect(row.volume, 0.5);
    expect(row.volumeAt, 500);
    expect(row.audioTrackId, isNull);
    expect(row.audioTrackAt, 600);
    expect(row.orientation, isNull);
    expect(row.orientationAt, 0);
  });

  test('系列设置按合集自然键落；本机没有这个合集就不落', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);
    final int id = await db.createMediaCollection(
      'Show',
      collectionType: 'collection',
    );
    final Set<String> adopted = await db.applyStateSyncEntries(<StateSyncEntry>[
      StateSyncEntry(
        table: kStateSyncCollectionPlayback,
        row: stateSyncCollectionRowKey('Show', 'collection'),
        field: 'speed',
        value: 1.75,
        at: 10,
      ),
      StateSyncEntry(
        table: kStateSyncCollectionPlayback,
        row: stateSyncCollectionRowKey('Other', 'collection'),
        field: 'speed',
        value: 2.0,
        at: 10,
      ),
    ]);
    expect(adopted, hasLength(1));
    final VideoCollectionPlaybackSettingsRow row = (await db
        .getVideoCollectionPlaybackSettings(id))!;
    expect(row.speed, 1.75);
    expect(row.speedAt, 10);
  });
}
