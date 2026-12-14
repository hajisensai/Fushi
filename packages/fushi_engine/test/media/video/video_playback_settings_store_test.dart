import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/series_playback_prefs.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show VideoPlaybackSyncState;
import 'package:test/test.dart';

/// 逐条视频播放设置（F5b 起存 `video_playback_settings` /
/// `video_collection_playback_settings`，取代 `video_remote_*` / `video_volume_` /
/// `video_speed_` / `video_orientation::` / `video_danmaku_episode/` 偏好键族）。
void main() {
  late FushiDatabase db;
  late VideoPlaybackSettingsStore store;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    store = VideoPlaybackSettingsStore(db);
  });

  tearDown(() => db.close());

  test('带戳四字段：值与戳同行写；null + 戳 = 显式清除', () async {
    expect(await store.stampDelay('v', -1500, atMs: 100), 100);
    await store.stampAudioTrack('v', '3', atMs: 200);
    await store.stampSecondarySubtitle(
      'v',
      StoredSubtitleSource.embedded(2),
      atMs: 300,
    );
    await store.stampSecondaryDelay('v', 250, atMs: 400);
    VideoPlaybackSyncState s = VideoPlaybackSettingsStore.stampedOf(
      await store.row('v'),
    );
    expect(s.delayMs, -1500);
    expect(s.delayAt, 100);
    expect(s.audioTrackId, '3');
    expect(s.audioTrackAt, 200);
    expect(s.secondarySubtitleSource, 'embedded:2');
    expect(s.secondarySubtitleAt, 300);
    expect(s.secondaryDelayMs, 250);
    expect(s.secondaryDelayAt, 400);

    await store.stampSecondaryDelay('v', null, atMs: 500);
    s = VideoPlaybackSettingsStore.stampedOf(await store.row('v'));
    expect(s.secondaryDelayMs, isNull);
    expect(s.secondaryDelayAt, 500, reason: '清除也带戳，跨设备 LWW 才收敛');
    expect(s.delayMs, -1500, reason: '改一个字段不动别的字段');

    final int stamped = await store.stampDelay('w', 10);
    expect(stamped, greaterThan(0), reason: '缺省戳 = 现在');
  });

  test('读不出的副字幕文件是「有来源但本机给不出」：不带戳、不导出、写回原样', () async {
    await store.stampSecondarySubtitle(
      'v',
      StoredSubtitleSource.embedded(1),
      atMs: 300,
    );
    // 认得 fushi-root 前缀但根 id 不认识：本地文件那一态读不出合法路径。
    const String bad = 'fushi-root://no-such-root/a.srt';
    await db.customStatement(
      'UPDATE video_playback_settings SET secondary_subtitle = ? '
      "WHERE video_uid = 'v'",
      <Object?>[bad],
    );
    final VideoPlaybackSettingsRow? row = await store.row('v');
    expect(
      row?.secondarySubtitle,
      const StoredSubtitleFile(UnreadablePathElement(bad)),
      reason: '坏值不读成 null（null 只表示无偏好）',
    );
    final VideoPlaybackSyncState s = VideoPlaybackSettingsStore.stampedOf(row);
    expect(s.secondarySubtitleSource, isNull);
    expect(s.secondarySubtitleAt, 0, reason: '「null + 戳」会被对端当成显式清除');
    expect(
      (await db.readStateSyncEntries()).where(
        (StateSyncEntry e) => e.field == 'secondary_subtitle',
      ),
      isEmpty,
      reason: '同步导出不发本机给不出文本的来源',
    );

    // 经模型改别的字段写回：坏值原样留在库里。
    await store.stampSecondaryDelay('v', 120, atMs: 400);
    final QueryRow raw = await db
        .customSelect(
          'SELECT secondary_subtitle FROM video_playback_settings '
          "WHERE video_uid = 'v'",
        )
        .getSingle();
    expect(raw.read<String>('secondary_subtitle'), bad);
  });

  test('没有行时的同步状态是全空无戳', () async {
    final VideoPlaybackSyncState s = VideoPlaybackSettingsStore.stampedOf(
      await store.row('none'),
      completedAt: 7,
      completedMarkedAt: 8,
    );
    expect(s.delayMs, 0);
    expect(s.delayAt, 0);
    expect(s.audioTrackId, isNull);
    expect(s.secondaryDelayMs, isNull);
    expect(s.completedAt, 7);
    expect(s.completedMarkedAt, 8);
  });

  test('音量 / 倍速：合集里读写系列值，读时回退本集值；单视频只读本条目', () async {
    final int cid = await db.createMediaCollection('S');
    await store.setVolume(videoUid: 'ep1', value: 40);
    expect(
      await store.volume(videoUid: 'ep1', collectionId: cid),
      40,
      reason: '系列值缺省回退本集值',
    );
    await store.setVolume(videoUid: 'ep1', collectionId: cid, value: 70);
    expect(await store.volume(videoUid: 'ep2', collectionId: cid), 70);
    expect(await store.volume(videoUid: 'ep1'), 40, reason: '单视频不读系列值');
    expect((await store.row('ep2'))?.volume, isNull, reason: '合集里写只写系列，不写本集');

    await store.setSpeed(videoUid: 'ep1', collectionId: cid, value: 1.5);
    expect(await store.speed(videoUid: 'ep2', collectionId: cid), 1.5);
    expect(await store.speed(videoUid: 'ep2'), isNull);
  });

  test('方向与弹幕绑定', () async {
    expect(await store.orientation('v'), isNull);
    await store.setOrientation('v', 'portrait');
    expect(await store.orientation('v'), 'portrait');

    expect(await store.danmakuEpisodeId('v'), isNull);
    await store.setDanmakuEpisodeId('v', 1234);
    expect(await store.danmakuEpisodeId('v'), 1234);
    await store.setDanmakuEpisodeId('v', 0);
    expect(await store.danmakuEpisodeId('v'), isNull);
    expect(await store.orientation('v'), 'portrait');
  });

  test('迁移后的合集成员：resolve 与 v182 的 getVideoPlayback 同值', () async {
    // v182：系列写入只改系列列，把（系列值, T）镜像进成员的带戳偏好；成员行还是旧的
    // 逐集值（调轴 0、音轨 / 副字幕调轴 NULL）。v182 host 的 getVideoPlayback =
    // merge(「系列 ?? 行」无戳基底, 带戳偏好)。v183 f5b/state 迁移对这种成员取偏好值。
    const int t = 1764000600000;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int cid = await db.createMediaCollection('S');
    await db.updateMediaCollectionSubtitleDelayMs(cid, 500);
    await db.updateMediaCollectionAudioTrackId(cid, 'jpn');
    await db.updateMediaCollectionSecondarySubtitleDelayMs(cid, -120);
    final MediaCollectionRow series = (await db.getMediaCollectionById(cid))!;

    final VideoPlaybackSyncState v182 = VideoPlaybackSyncState.merge(
      VideoPlaybackSyncState(
        delayMs: effectiveSeriesDelayMs(series.subtitleDelayMs, 0),
        audioTrackId: effectiveSeriesAudioTrackId(series.audioTrackId, null),
        secondaryDelayMs: effectiveSeriesSecondaryDelayMs(
          series.secondarySubtitleDelayMs,
          null,
        ),
      ),
      const VideoPlaybackSyncState(
        delayMs: 500,
        delayAt: t,
        audioTrackId: 'jpn',
        audioTrackAt: t,
        secondaryDelayMs: -120,
        secondaryDelayAt: t,
      ),
      nowMs: nowMs,
    );

    // 迁移出的表行：取偏好里的镜像值，戳 T。
    await store.stampDelay('ep', 500, atMs: t);
    await store.stampAudioTrack('ep', 'jpn', atMs: t);
    await store.stampSecondaryDelay('ep', -120, atMs: t);
    final VideoPlaybackSyncState v183 = VideoPlaybackSettingsStore.resolve(
      await store.row('ep'),
      nowMs: nowMs,
      series: series,
    );
    expect(v183.delayMs, v182.delayMs);
    expect(v183.delayAt, v182.delayAt);
    expect(v183.audioTrackId, v182.audioTrackId);
    expect(v183.audioTrackAt, v182.audioTrackAt);
    expect(v183.secondaryDelayMs, v182.secondaryDelayMs);
    expect(v183.secondaryDelayAt, v182.secondaryDelayAt);

    // 反例：若迁移取成员行上的旧值（0 → NULL, 戳 T），带戳那份压过系列基底，下发 0。
    await store.stampDelay('wrong', 0, atMs: t);
    expect(
      VideoPlaybackSettingsStore.resolve(
        await store.row('wrong'),
        nowMs: nowMs,
        series: series,
      ).delayMs,
      isNot(v182.delayMs),
    );
  });

  test('写退役的旧偏好键直接抛错（不留双轨）', () async {
    for (final String key in <String>[
      'video_remote_delay_v',
      'video_volume_v',
      'video_speed_collection_1',
      'video_orientation::v',
      'video_danmaku_episode/v',
    ]) {
      await expectLater(
        db.setPref(key, 'i:1'),
        throwsA(isA<StateError>()),
        reason: key,
      );
    }
  });
}
