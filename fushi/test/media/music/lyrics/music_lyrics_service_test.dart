import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/lyrics/lrclib_client.dart';
import 'package:fushi/src/media/music/lyrics/lyric_cues.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicHostLyricsLayer, MusicHostLyrics;
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';

/// 歌词来源优先级 + `music_lyrics` 落库 + LRCLIB（离线 fixture，不出网）。解析走真 Rust 库
/// （硬依赖：找不到库这里判红）。
const String _fixtures = 'test/media/music/lyrics/fixtures';

Future<LyricTimeline> _parse(Uint8List b, String hint, int? d) async =>
    FushiLyrics.parse(b, hint: hint, durationMs: d);

class _FakeLrclib {
  final List<Uri> calls = <Uri>[];
  String? getBody = File('$_fixtures/lrclib_get.json').readAsStringSync();
  int getStatus = 200;

  Future<({int status, String body})> call(Uri uri) async {
    calls.add(uri);
    if (uri.path == '/api/search') {
      return (
        status: 200,
        body: File('$_fixtures/lrclib_search.json').readAsStringSync(),
      );
    }
    return (status: getStatus, body: getBody ?? '');
  }
}

void main() {
  late FushiDatabase db;
  late Directory dir;
  late _FakeLrclib lrclib;
  late List<EmbeddedLyrics> embedded;
  late bool online;
  late int now;

  MusicLyricsService service() => MusicLyricsService(
    database: () => db,
    lrclib: LrclibClient(transport: lrclib.call),
    onlineEnabled: () => online,
    readEmbedded: (String _, int? _) async => embedded,
    parse: _parse,
    now: () => now,
  );

  MusicLyricsTrackRef track({int? cueStartMs}) => MusicLyricsTrackRef(
    trackUid: 'uid-1',
    path: '${dir.path}${Platform.pathSeparator}夜に駆ける.flac',
    title: '夜に駆ける',
    artist: 'YOASOBI',
    album: 'THE BOOK',
    durationMs: 261000,
    cueStartMs: cueStartMs,
  );

  void writeSide(String name, String content) => File(
    '${dir.path}${Platform.pathSeparator}$name',
  ).writeAsStringSync(content);

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('fushi_lyrics_svc_');
    File(
      '${dir.path}${Platform.pathSeparator}夜に駆ける.flac',
    ).writeAsBytesSync(<int>[0]);
    lrclib = _FakeLrclib();
    embedded = <EmbeddedLyrics>[];
    online = true;
    now = 1000000;
  });

  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('上锁曲目无本地歌词时不自动联网', () async {
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: track().trackUid,
            path: rootRegistry.toStored(track().path),
            title: track().title,
            albumUid: const Value<String?>('a1'),
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        ],
        albums: <MusicAlbumsCompanion>[
          MusicAlbumsCompanion.insert(
            albumUid: 'a1',
            title: 'Album',
            addedAt: 1,
            updatedAt: 1,
          ),
        ],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    await db.setMediaLocked(TagHostKind.musicAlbum, 'a1', true);
    expect(await service().resolve(track()), isNull);
    expect(lrclib.calls, isEmpty);
  });

  group('pickLyricSidecars', () {
    test('按档位挑正文、语言后缀当翻译、不区分大小写', () {
      final LyricSidecarSet s = pickLyricSidecars('/m/Song.flac', <String>[
        '/m/Song.flac',
        '/m/song.lrc',
        '/m/Song.TTML',
        '/m/Song.zh.lrc',
        '/m/Song.zh.srt',
        '/m/Song.en-US.vtt',
        '/m/Other.lrc',
        '/m/Song.cover.jpg',
      ]);
      expect(s.primary!.path, '/m/Song.TTML');
      expect(s.primary!.ext, 'ttml');
      expect(
        s.translations.map((LyricSidecarFile f) => (f.translationLang, f.ext)),
        <(String?, String)>[('zh', 'lrc'), ('en-US', 'vtt')],
      );
    });

    test('只有翻译文件时拿它当正文', () {
      final LyricSidecarSet s = pickLyricSidecars('/m/a.mp3', <String>[
        '/m/a.ja.lrc',
      ]);
      expect(s.primary!.path, '/m/a.ja.lrc');
      expect(s.translations, isEmpty);
    });
  });

  test('sidecar 优先于内嵌与在线；翻译 sidecar 按时间合并；行落库带版本', () async {
    writeSide('夜に駆ける.lrc', '[00:01.00]沈むように\n[00:05.00]溶けてゆくように');
    writeSide('夜に駆ける.zh.lrc', '[00:01.10]像沉没一般\n[00:05.00]像融化一般');
    final MusicLyricsResolution? r = await service().resolve(track());
    expect(r!.source, MusicLyricsSource.sidecar);
    expect(
      r.timeline.lines[0].translations.single,
      const LyricTranslation('zh', '像沉没一般'),
    );
    expect(lrclib.calls, isEmpty, reason: '本地有歌词不出网');
    final List<MusicLyricRow> rows = await db.select(db.musicLyrics).get();
    expect(rows.single.source, MusicLyricsSource.sidecar);
    expect(rows.single.timelineVersion, FushiLyrics.parserVersion);
    expect(decodeLyricTimeline(rows.single.timelineCache!).lines.length, 2);
  });

  test('没有 sidecar 用内嵌（取最细粒度那条）', () async {
    final LyricTimeline plain = FushiLyrics.parse(utf8.encode('just text'));
    final LyricTimeline synced = FushiLyrics.parse(
      utf8.encode('[00:02.00]夜に駆ける'),
      hint: 'lrc',
    );
    embedded = <EmbeddedLyrics>[
      EmbeddedLyrics(
        key: 'unsyncedlyrics',
        format: 'txt',
        raw: utf8.encode('just text'),
        timeline: plain,
      ),
      EmbeddedLyrics(
        key: 'lyrics',
        format: 'lrc',
        raw: utf8.encode('[00:02.00]夜に駆ける'),
        timeline: synced,
      ),
    ];
    final MusicLyricsResolution? r = await service().resolve(track());
    expect(r!.source, MusicLyricsSource.embedded);
    expect(r.timeline.lines.single.text, '夜に駆ける');
  });

  test('CUE 虚拟曲目不认同名 sidecar / 内嵌，走 LRCLIB 精确匹配并缓存进 DB', () async {
    writeSide('夜に駆ける.lrc', '[00:01.00]整张镜像的歌词');
    final MusicLyricsResolution? r = await service().resolve(
      track(cueStartMs: 60000),
    );
    expect(r!.source, MusicLyricsSource.lrclib);
    expect(r.timeline.lines.first.text, '沈むように溶けてゆくように');
    final Uri call = lrclib.calls.single;
    expect(call.path, '/api/get');
    expect(call.queryParameters, <String, String>{
      'track_name': '夜に駆ける',
      'artist_name': 'YOASOBI',
      'album_name': 'THE BOOK',
      'duration': '261',
    });
    // 第二次直接读缓存，不再出网。
    await service().resolve(track(cueStartMs: 60000));
    expect(lrclib.calls.length, 1);
  });

  test('LRCLIB 时长差超过 2 s 不采用，写负缓存，TTL 内不再查', () async {
    lrclib.getBody = jsonEncode(<String, Object?>{
      ...jsonDecode(File('$_fixtures/lrclib_get.json').readAsStringSync())
          as Map<String, Object?>,
      'duration': 270.0,
    });
    expect(await service().resolve(track()), isNull);
    final MusicLyricRow neg = (await db.select(db.musicLyrics).get()).single;
    expect(neg.format, kMusicLyricsNoneFormat);
    now += const Duration(days: 1).inMilliseconds;
    expect(await service().resolve(track()), isNull);
    expect(lrclib.calls.length, 1);
    now += kLrclibNegativeCacheTtl.inMilliseconds;
    await service().resolve(track());
    expect(lrclib.calls.length, 2, reason: 'TTL 过后重查');
  });

  test('关掉在线歌词不出网', () async {
    online = false;
    expect(await service().resolve(track()), isNull);
    expect(lrclib.calls, isEmpty);
  });

  test('模糊搜索：有时间的排前、纯音乐剔除、不落库', () async {
    final List<MusicLyricsCandidate> c = await service().searchOnline(track());
    expect(c.length, 2);
    expect(c.first.format, 'lrc');
    expect(c.first.label, '夜に駆ける — YOASOBI');
    expect(await db.select(db.musicLyrics).get(), isEmpty);
  });

  test('手动指定永远最高、偏移持久化、撤销后回到自动优先级', () async {
    writeSide('夜に駆ける.lrc', '[00:01.00]沈むように');
    final MusicLyricsService s = service();
    final MusicLyricsResolution side = (await s.resolve(track()))!;
    await s.setOffset('uid-1', side.source, 250);
    expect((await s.resolve(track()))!.timeline.offsetMs, 250);

    final LyricTimeline other = FushiLyrics.mergeTranslation(
      FushiLyrics.parse(utf8.encode('[00:01.00]沈むように!'), hint: 'lrc'),
      FushiLyrics.parse(utf8.encode('[00:01.00]像沉没'), hint: 'lrc'),
      'zh',
    ).copyWith(offsetMs: -100);
    await s.choose(
      'uid-1',
      MusicLyricsCandidate(
        source: MusicLyricsSource.lrclib,
        label: 'LRCLIB',
        format: 'lrc',
        raw: utf8.encode('[00:01.00]沈むように!'),
        timeline: other,
      ),
    );
    final MusicLyricsResolution user = (await s.resolve(track()))!;
    expect(user.source, MusicLyricsSource.user);
    expect(user.timeline.isUserEdited, isTrue);
    expect(user.timeline.offsetMs, -100);
    expect(user.timeline.lines.single.text, '沈むように!');
    final MusicLyricRow row = (await (db.select(
      db.musicLyrics,
    )..where(($MusicLyricsTable t) => t.source.equals('user'))).getSingle());
    expect(row.format, 'ttml');
    expect(utf8.decode(row.raw), contains('像沉没'));

    await s.clearUserEdit('uid-1');
    final MusicLyricsResolution back = (await s.resolve(track()))!;
    expect(back.source, MusicLyricsSource.sidecar);
    expect(back.timeline.offsetMs, 250);
  });

  group('手动选歌词文件（反馈 wSIjnVmhGJ）与换下来的那份', () {
    String elsewhere(String name, String content) {
      final Directory other = Directory(
        '${dir.path}${Platform.pathSeparator}other',
      )..createSync();
      final File f = File('${other.path}${Platform.pathSeparator}$name')
        ..writeAsStringSync(content);
      return f.path;
    }

    Future<List<String>> shown(MusicLyricsService s) async => <String>[
      for (final LyricLine l in (await s.resolve(track()))!.timeline.lines)
        l.text,
    ];

    test('名字对不上、放在别处的 SRT：选用后原文件删掉也还在，且压过同名歌词', () async {
      writeSide('夜に駆ける.lrc', '[00:01.00]sidecar');
      final MusicLyricsService s = service();
      final String srt = elsewhere(
        'whatever.srt',
        '1\n00:00:01,000 --> 00:00:02,000\n沈むように\n',
      );
      final MusicLyricsCandidate? c = await s.fileCandidate(track(), srt);
      expect(c!.label, 'whatever.srt');
      await s.choose('uid-1', c);
      File(srt).deleteSync();
      expect(await shown(s), <String>['沈むように']);
      expect(lrclib.calls, isEmpty);
    });

    test('解析不出一行歌词的文件不成候选', () async {
      final MusicLyricsService s = service();
      expect(await s.fileCandidate(track(), elsewhere('a.srt', '')), isNull);
      expect(await s.fileCandidate(track(), '${dir.path}/none.srt'), isNull);
    });

    test('另选来源 / 重置来源后，选过的文件仍列在来源里可换回，但不自动生效', () async {
      online = false;
      final MusicLyricsService s = service();
      Future<MusicLyricsCandidate> file(String text) async => (await s
          .fileCandidate(track(), elsewhere('$text.lrc', '[00:01.00]$text')))!;
      await s.choose('uid-1', await file('first'));
      await s.setOffset('uid-1', MusicLyricsSource.user, 300);
      await s.choose('uid-1', await file('second'));
      List<MusicLyricsCandidate> kept = await s.localCandidates(track());
      expect(kept.single.source, MusicLyricsSource.userPrevious);
      expect(kept.single.timeline.lines.single.text, 'first');

      // 换回：偏移一起回来，两份互换。
      await s.choose('uid-1', kept.single);
      expect(await shown(s), <String>['first']);
      expect((await s.resolve(track()))!.timeline.offsetMs, 300);
      kept = await s.localCandidates(track());
      expect(kept.single.timeline.lines.single.text, 'second');

      await s.clearUserEdit('uid-1');
      expect(await s.resolve(track()), isNull, reason: '换下来的不自动生效');
      expect(
        preferredMusicLyricRow(await db.select(db.musicLyrics).get()),
        isNull,
      );
      kept = await s.localCandidates(track());
      expect(kept.single.timeline.lines.single.text, 'first');
    });
  });

  test('chooseFileForTracks：视频行搬来的 SRT（ASR 转写）定为手动指定；已有手动指定不覆盖；'
      '解析不出返回 null（BUG-4175）', () async {
    final File srt = File('${dir.path}${Platform.pathSeparator}speech-a.srt')
      ..writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n沈むように\n');
    final MusicLyricsService s = service();
    const List<MusicLyricsFileTrack> one = <MusicLyricsFileTrack>[
      (trackUid: 'uid-1', cueStartMs: null, cueEndMs: null, durationMs: 261000),
    ];
    expect(await s.chooseFileForTracks(srt.path, one), <String>['uid-1']);
    final MusicLyricsResolution user = (await s.resolve(track()))!;
    expect(user.source, MusicLyricsSource.user);
    expect(user.timeline.lines.single.text, '沈むように');

    srt.writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n別の\n');
    expect(await s.chooseFileForTracks(srt.path, one), isEmpty);
    expect((await s.resolve(track()))!.timeline.lines.single.text, '沈むように');

    srt.writeAsStringSync('');
    expect(await s.chooseFileForTracks(srt.path, one), isNull);
  });

  test('缓存版本对不上时从 raw 重建', () async {
    writeSide('夜に駆ける.lrc', '[00:01.00]沈むように');
    final MusicLyricsService s = service();
    final MusicLyricsCandidate side = (await s.localCandidates(track())).first;
    await s.choose('uid-1', side);
    await (db.update(
      db.musicLyrics,
    )..where(($MusicLyricsTable t) => t.source.equals('user'))).write(
      const MusicLyricsCompanion(
        timelineVersion: Value<int>(0),
        timelineCache: Value<Uint8List?>(null),
      ),
    );
    final MusicLyricsResolution again = (await s.resolve(track()))!;
    expect(again.timeline.lines.single.text, '沈むように');
    final MusicLyricRow row = await (db.select(
      db.musicLyrics,
    )..where(($MusicLyricsTable t) => t.source.equals('user'))).getSingle();
    expect(row.timelineVersion, FushiLyrics.parserVersion);
  });

  test('导出到音频旁边：显式操作、默认不覆盖', () async {
    final LyricTimeline t = FushiLyrics.parse(
      utf8.encode('[00:01.00]沈むように'),
      hint: 'lrc',
    );
    final String path = await service().exportBesideAudio(track(), t, 'ttml');
    expect(path, endsWith('夜に駆ける.ttml'));
    expect(File(path).readAsStringSync(), contains('<tt'));
    expect(
      () => service().exportBesideAudio(track(), t, 'ttml'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('网络来源曲目（sftp:// / https://）不读内嵌、不导出到文件旁边（QAondMh4M5）', () async {
    final List<String> readEmbeddedFor = <String>[];
    final MusicLyricsService s = MusicLyricsService(
      database: () => db,
      lrclib: LrclibClient(transport: lrclib.call),
      onlineEnabled: () => false,
      readEmbedded: (String path, int? _) async {
        readEmbeddedFor.add(path);
        return embedded;
      },
      parse: _parse,
      now: () => now,
    );
    final LyricTimeline t = FushiLyrics.parse(
      utf8.encode('[00:01.00]沈むように'),
      hint: 'lrc',
    );
    for (final String path in <String>[
      'sftp://nas:22/music/夜に駆ける.flac',
      'https://dav.test/music/夜に駆ける.flac',
    ]) {
      final MusicLyricsTrackRef remote = MusicLyricsTrackRef(
        trackUid: 'r',
        path: path,
        title: '夜に駆ける',
      );
      expect(remote.isLocalFile, isFalse);
      expect(remote.readsLocalLyrics, isFalse);
      expect(await s.resolve(remote), isNull);
      await expectLater(
        s.exportBesideAudio(remote, t, 'ttml'),
        throwsA(isA<FileSystemException>()),
      );
    }
    expect(readEmbeddedFor, isEmpty);
    expect(track().isLocalFile, isTrue);
  });

  test('LyricTimeline → AudioCue：偏移与 CUE 起点换回音频时间、跳过和声', () {
    final LyricTimeline t = FushiLyrics.parse(
      File(
        '../native/fushi_music/tests/fixtures/lyrics/samples/amll.ttml',
      ).readAsBytesSync(),
      hint: 'ttml',
    ).copyWith(offsetMs: 200);
    final List<AudioCue> cues = lyricTimelineToAudioCues(
      t,
      trackUid: 'uid-1',
      fileOffsetMs: 60000,
    );
    expect(cues.length, 2);
    expect(cues[0].text, '沈むように');
    expect(cues[0].startMs, 1000 - 200 + 60000);
    expect(cues[1].sentenceIndex, 2);
    expect(cues[1].startMs, 5000 - 200 + 60000);
  });

  group('卡拉 OK 字幕（P3）', () {
    const String samples =
        '../native/fushi_music/tests/fixtures/lyrics/samples';

    test('sidecar 是 ASS：解析结果带原文（留给 libass 原样渲染）', () async {
      final List<int> ass = File('$samples/karaoke.ass').readAsBytesSync();
      File(
        '${dir.path}${Platform.pathSeparator}夜に駆ける.ass',
      ).writeAsBytesSync(ass);
      final MusicLyricsResolution r = (await service().resolve(track()))!;
      expect(r.source, MusicLyricsSource.sidecar);
      expect(r.rawAss, ass);
      // LRC 来源没有 ASS 原文。
      File('${dir.path}${Platform.pathSeparator}夜に駆ける.ass').deleteSync();
      writeSide('夜に駆ける.lrc', '[00:01.00]沈むように');
      expect((await service().resolve(track()))!.rawAss, isNull);
    });

    test('手动选定 ASS 候选：原文照存，缓存失效后按 ASS 重建', () async {
      final List<int> ass = File('$samples/karaoke.ass').readAsBytesSync();
      File(
        '${dir.path}${Platform.pathSeparator}夜に駆ける.ass',
      ).writeAsBytesSync(ass);
      final MusicLyricsService s = service();
      final MusicLyricsCandidate side = (await s.localCandidates(
        track(),
      )).first;
      expect(side.format, 'ass');
      await s.choose('uid-1', side);
      MusicLyricRow row = await (db.select(
        db.musicLyrics,
      )..where(($MusicLyricsTable t) => t.source.equals('user'))).getSingle();
      expect(row.format, 'ass');
      expect(row.raw, ass);
      await (db.update(
        db.musicLyrics,
      )..where(($MusicLyricsTable t) => t.source.equals('user'))).write(
        const MusicLyricsCompanion(
          timelineVersion: Value<int>(0),
          timelineCache: Value<Uint8List?>(null),
        ),
      );
      final MusicLyricsResolution r = (await s.resolve(track()))!;
      expect(r.source, MusicLyricsSource.user);
      expect(r.rawAss, ass);
      expect(r.timeline.lines, side.timeline.lines);
      row = await (db.select(
        db.musicLyrics,
      )..where(($MusicLyricsTable t) => t.source.equals('user'))).getSingle();
      expect(row.timelineVersion, FushiLyrics.parserVersion);
    });

    test('UltraStar 歌曲包：主名不同、#MP3 指向这首的 .txt 当歌词', () async {
      final String us = File('$samples/ultrastar.txt')
          .readAsStringSync()
          .replaceFirst(RegExp(r'#MP3:[^\r\n]*'), '#MP3:夜に駆ける.flac');
      final String withHeader = us.contains('#MP3:')
          ? us
          : '#MP3:夜に駆ける.flac\n$us';
      writeSide('YOASOBI - 夜に駆ける.txt', withHeader);
      // 指向别的音频的包不认。
      writeSide('other.txt', '#MP3:other.mp3\n#BPM:120\n: 0 4 60 x\nE\n');
      final MusicLyricsResolution r = (await service().resolve(track()))!;
      expect(r.source, MusicLyricsSource.sidecar);
      expect(r.timeline.format, 'ultrastar');
      expect(r.timeline.lines, isNotEmpty);
    });
  });

  group('互联 host 曲目（design-imusic-q3 选 c）', () {
    test('host 上生效的那份为准并落本机缓存；偏移与手动指定写回 host', () async {
      final _FakeHostLyrics host = _FakeHostLyrics()
        ..lyrics = MusicHostLyrics(
          source: 'sidecar',
          format: 'lrc',
          raw: utf8.encode('[00:01.00]ホスト'),
          offsetMs: 150,
        );
      final MusicLyricsService s = MusicLyricsService(
        database: () => db,
        lrclib: LrclibClient(transport: lrclib.call),
        onlineEnabled: () => true,
        readEmbedded: (String _, int? _) async => embedded,
        parse: _parse,
        now: () => now,
        hostLyrics: host,
      );
      const MusicLyricsTrackRef ref = MusicLyricsTrackRef(
        trackUid: 'host-uid',
        path: 'fushi-host-music:///pc/host-uid',
        title: '夜に駆ける',
        durationMs: 240000,
      );
      final MusicLyricsResolution r = (await s.resolve(ref))!;
      expect(r.source, 'sidecar');
      expect(r.timeline.offsetMs, 150);
      expect(r.timeline.lines.first.text, 'ホスト');
      // host 有歌词时不去问在线来源。
      expect(lrclib.calls, isEmpty);
      final List<MusicLyricRow> rows = await (db.select(
        db.musicLyrics,
      )..where(($MusicLyricsTable t) => t.trackUid.equals('host-uid'))).get();
      expect(rows.single.source, 'sidecar');
      expect(rows.single.offsetMs, 150);

      await s.setOffset('host-uid', 'sidecar', -80);
      expect(host.offsets, <String>[
        'fushi-host-music:///pc/host-uid sidecar -80',
      ]);

      await s.choose(
        'host-uid',
        MusicLyricsCandidate(
          source: MusicLyricsSource.lrclib,
          label: 'LRCLIB',
          format: 'lrc',
          raw: utf8.encode('[00:02.00]別の'),
          timeline: FushiLyrics.parse(utf8.encode('[00:02.00]別の'), hint: 'lrc'),
        ),
      );
      expect(host.choices.single.format, 'ttml');

      // host 离线：退回本机缓存的那份（不抛）。
      host.fail = true;
      final MusicLyricsResolution offline = (await s.resolve(ref))!;
      expect(offline.source, MusicLyricsSource.user);
    });
  });
}

class _FakeHostLyrics implements MusicHostLyricsLayer {
  MusicHostLyrics? lyrics;
  bool fail = false;
  final List<String> offsets = <String>[];
  final List<({String format, int offsetMs})> choices =
      <({String format, int offsetMs})>[];

  @override
  bool handles(String path) => path.startsWith('fushi-host-music:///');

  @override
  Future<MusicHostLyrics?> lyricsFor(String path) async {
    if (fail) throw StateError('offline');
    return lyrics;
  }

  @override
  Future<void> setLyricsOffset(
    String path, {
    required String source,
    required int offsetMs,
  }) async => offsets.add('$path $source $offsetMs');

  @override
  Future<void> chooseLyrics(
    String path, {
    required String format,
    required List<int> raw,
    required int offsetMs,
  }) async => choices.add((format: format, offsetMs: offsetMs));
}
