import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';

import 'package:fushi/src/media/detail/music_detail_data.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart'
    show kMusicLyricsNoneFormat;

import '../../helpers/real_until.dart';

void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> play(
    String uid,
    DateTime at, {
    int ms = 60000,
    bool completed = false,
  }) => db
      .into(db.musicPlayEvents)
      .insert(
        MusicPlayEventsCompanion.insert(
          trackUid: uid,
          startedAt: at.millisecondsSinceEpoch,
          listenedMs: Value<int>(ms),
          completed: Value<bool>(completed),
        ),
      );

  test('收听记录：只算这批曲目、没真的听的不算，按统计日分桶', () async {
    final DateTime now = DateTime(2026, 12, 30, 20);
    expect(await loadMusicListeningStats(db, <String>{'a'}, now: now), isNull);
    await play('a', now.subtract(const Duration(hours: 1)), completed: true);
    await play('b', now.subtract(const Duration(days: 1)), ms: 30000);
    await play('a', now.subtract(const Duration(days: 40)), ms: 10000);
    await play('a', now, ms: 0);
    await play('other', now);

    final MusicListeningStats stats = (await loadMusicListeningStats(
      db,
      <String>{'a', 'b'},
      now: now,
    ))!;
    expect(stats.totalMs, 100000);
    expect(stats.plays, 3);
    expect(stats.completed, 1);
    expect(stats.isLastPlayedToday, isTrue);
    expect(stats.dayKeys, hasLength(14));
    expect(stats.dayMs, hasLength(14));
    expect(stats.dayMs.last, 60000);
    expect(stats.dayMs[12], 30000);
    expect(
      stats.dayMs.fold<int>(0, (int a, int b) => a + b),
      90000,
      reason: '40 天前那次只进总数',
    );
  });

  test('收听记录跟着播放流更新，别的曲目播放不改数', () async {
    addTearDown(() => MusicLibraryProjection.release(db));
    final MusicListeningStatsWatch watch = MusicListeningStatsWatch(db);
    addTearDown(watch.dispose);
    watch.watch(<String>{'a'});
    final DateTime now = DateTime.now();
    await play('a', now);
    await untilReal(() => watch.stats?.plays == 1, what: '第一次播放进收听记录');
    await play('other', now);
    await play('a', now);
    await untilReal(() => watch.stats?.plays == 2, what: '第二次播放进收听记录');
    expect(watch.stats!.totalMs, 120000);
    expect(watch.hasStats.value, isTrue);
  });

  test('有歌词的曲目：「确认没有歌词」的占位行不算', () async {
    Future<void> lyric(String uid, String format) => db
        .into(db.musicLyrics)
        .insert(
          MusicLyricsCompanion.insert(
            trackUid: uid,
            source: 'lrclib',
            format: format,
            raw: Uint8List(0),
            updatedAt: 1,
          ),
        );
    await lyric('a', 'lrc');
    await lyric('b', kMusicLyricsNoneFormat);
    await lyric('c', 'lrc');
    expect(await loadMusicTracksWithLyrics(db, <String>['a', 'b']), <String>{
      'a',
    });
  });
}
