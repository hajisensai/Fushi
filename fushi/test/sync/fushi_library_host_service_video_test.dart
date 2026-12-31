import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        DatabaseConnection,
        QueryExecutor,
        QueryInterceptor,
        Value;
import 'package:drift/native.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

import '../support/app_host_test_assembly.dart';
import '../helpers/video_progress_seed.dart';
import '../helpers/video_progress_fields.dart';
import '../helpers/stored_playlist_fixture.dart';

/// 最小 LocalLibraryHostService 实例（不需要词典/书籍功能）。
LocalLibraryHostService _makeService({
  required FushiDatabase db,
  required Directory tmp,
  String langCode = 'ja',
  Directory? uploadedVideoRoot,
  Future<String?> Function({
    required String videoPath,
    required String bookUid,
  })?
  extractVideoCover,
}) {
  final Directory dictRoot = Directory(p.join(tmp.path, 'dicts'))
    ..createSync(recursive: true);
  final Directory coversRoot = Directory(p.join(tmp.path, 'covers'))
    ..createSync(recursive: true);
  return partialLibraryHost(
    database: () => db,
    dictionaryResourceRoot: dictRoot,
    refreshDictionaryCache: () async {},
    runExclusive: (Future<void> Function() body) => body(),
    videoSubtitleExplicitLanguage: () => langCode,
    uploadedVideoRoot: uploadedVideoRoot,
    videoCoversDirectory: coversRoot,
    extractVideoCover: extractVideoCover,
  );
}

void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('hbk_video_svc_test');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    setFfmpegBackendForTesting(null);
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  // ── peerPlayable wire（BUG-3875）──────────────────────────────────────────────

  group('RemoteVideoInfo.peerPlayable wire 兼容', () {
    test('可播条目不写键：新 host 的普通条目与旧 host 逐字节同形', () {
      const RemoteVideoInfo info = RemoteVideoInfo(id: 'video/a', title: 'A');
      expect(info.toJson().containsKey('peerPlayable'), isFalse);
    });

    test('不可播条目写 peerPlayable:false 并原样回读', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/web',
        title: 'Web',
        peerPlayable: false,
      );
      final Map<String, Object?> json = info.toJson();
      expect(json['peerPlayable'], isFalse);
      expect(RemoteVideoInfo.fromJson(json).peerPlayable, isFalse);
      expect(info.copyWith(positionMs: 5).peerPlayable, isFalse);
    });

    test('旧 host 清单（无该键）按可播处理：行为与改动前一致', () {
      final RemoteVideoInfo info = RemoteVideoInfo.fromJson(<String, Object?>{
        'id': 'video/old',
        'title': 'Old',
      });
      expect(info.peerPlayable, isTrue);
      expect(
        peerPlayableRemoteVideos(<RemoteVideoInfo>[info]),
        <RemoteVideoInfo>[info],
      );
    });

    test('peerPlayableRemoteVideos 只剔除标 false 的条目，全可播时原对象返回', () {
      final List<RemoteVideoInfo> all = <RemoteVideoInfo>[
        const RemoteVideoInfo(id: 'a', title: 'a'),
        const RemoteVideoInfo(id: 'b', title: 'b'),
      ];
      expect(identical(peerPlayableRemoteVideos(all), all), isTrue);
      final List<RemoteVideoInfo> mixed = <RemoteVideoInfo>[
        ...all,
        const RemoteVideoInfo(id: 'c', title: 'c', peerPlayable: false),
      ];
      expect(
        peerPlayableRemoteVideos(mixed).map((RemoteVideoInfo v) => v.id),
        <String>['a', 'b'],
      );
    });
  });

  test('BUG-6973：蓝光分集（虚拟路径）在 host 端按背后的 .mpls 判存在', () async {
    final Directory playlist = Directory(
      p.join(tmp.path, 'Disc', 'BDMV', 'PLAYLIST'),
    )..createSync(recursive: true);
    final File mpls = File(p.join(playlist.path, '00002.mpls'))
      ..writeAsBytesSync(List<int>.filled(321, 7));
    final String episode = p.join(playlist.path, '00002.p06.mpls');
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/disc.p06',
        title: 'Episode 6',
        videoPath: rootRegistry.toStored(episode),
      ),
    );
    final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

    // 返回成员路径（不是 .mpls）：段表 / ffmpeg 据此认出是第几集。
    expect(
      p.normalize((await svc.resolveVideoFile('video/disc.p06'))!.path),
      p.normalize(episode),
    );
    expect((await svc.videos.localVideoFilePaths()).map(p.normalize), <String>[
      p.normalize(episode),
    ]);
    final RemoteVideoInfo info = (await svc.listVideos()).single;
    expect(info.fileName, '00002.p06.mpls');
    expect(info.sizeBytes, 321);
    // 没有可按字节匹配弹幕的单文件。
    expect(await svc.videos.videoDanmakuKey('video/disc.p06'), isNull);

    mpls.deleteSync();
    expect(await svc.resolveVideoFile('video/disc.p06'), isNull);
  });

  // ── listVideos ────────────────────────────────────────────────────────────────

  group('listVideos', () {
    test('空库返回空列表', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list, isEmpty);
    });

    test('在线视频源入库集（anime-source://）不下发给对端，也不能挂字幕', () async {
      final File videoFile = File(p.join(tmp.path, 'local.mp4'))
        ..writeAsBytesSync(List<int>.filled(16, 0));
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/local',
          title: 'Local',
          videoPath: rootRegistry.toStored(videoFile.path),
        ),
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'anime-source:pkg:42:/ep/1',
          title: 'Episode 1',
          videoPath: rootRegistry.toStored('anime-source://pkg/42/Show - E01'),
          streamSpecJson: const Value<String?>('{"kind":"anime-source"}'),
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list.map((RemoteVideoInfo v) => v.id).toSet(), <String>{
        'video/local',
      });

      final File subtitle = File(p.join(tmp.path, 'sub.srt'))
        ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
      await expectLater(
        svc.importVideoSubtitle(
          subtitle,
          id: 'anime-source:pkg:42:/ep/1',
          suffix: '.srt',
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('no local file'),
          ),
        ),
      );
      expect(await svc.resolveVideoFile('anime-source:pkg:42:/ep/1'), isNull);
    });

    test('返回已插入的视频条目，字段正确', () async {
      // 建一个真实视频文件（内容任意）供 stat 拿大小
      final File videoFile = File(p.join(tmp.path, 'film.mp4'))
        ..writeAsBytesSync(List<int>.filled(1024, 0));

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/film',
          title: 'Film Title',
          videoPath: rootRegistry.toStored(videoFile.path),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list.length, 1);
      expect(list[0].id, 'video/film');
      expect(list[0].title, 'Film Title');
      expect(list[0].sizeBytes, 1024);
      expect(list[0].hasSubtitle, isFalse); // 无 sidecar
      expect(list[0].durationMs, isNull); // DB 无 duration 列
    });

    test('返回视频条目时标记已有本地封面可供对端展示', () async {
      final File videoFile = File(p.join(tmp.path, 'covered.mp4'))
        ..writeAsBytesSync(<int>[0]);
      final File coverFile = File(p.join(tmp.path, 'covered.png'))
        ..writeAsBytesSync(<int>[1, 2, 3, 4]);

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/covered',
          title: 'Covered Video',
          videoPath: rootRegistry.toStored(videoFile.path),
          coverPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(coverFile.path),
          ),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();

      expect(list.single.toJson()['hasCover'], isTrue);
    });

    test('视频文件不存在时 sizeBytes 为 null', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/ghost',
          title: 'Ghost',
          videoPath: rootRegistry.toStored(p.join(tmp.path, 'nonexistent.mp4')),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list[0].sizeBytes, isNull);
    });

    test('有 sidecar 字幕时 hasSubtitle = true', () async {
      final String videoPath = p.join(tmp.path, 'show.mkv');
      File(videoPath).writeAsBytesSync(<int>[0]);
      // 创建 ja.srt sidecar
      File(
        p.join(tmp.path, 'show.ja.srt'),
      ).writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHello\n');

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/show',
          title: 'Show',
          videoPath: rootRegistry.toStored(videoPath),
        ),
      );

      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        langCode: 'ja',
      );
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list[0].hasSubtitle, isTrue);
    });

    test('sidecar 字幕文件名保留真实扩展名', () async {
      final String videoPath = p.join(tmp.path, 'show.mkv');
      File(videoPath).writeAsBytesSync(<int>[0]);
      File(
        p.join(tmp.path, 'show.ja.vtt'),
      ).writeAsStringSync('WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello\n');

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/show',
          title: 'Show',
          videoPath: rootRegistry.toStored(videoPath),
        ),
      );

      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        langCode: 'ja',
      );
      final List<RemoteVideoInfo> list = await svc.listVideos();

      expect(list.single.hasSubtitle, isTrue);
      expect(list.single.subtitleFileName, 'show.ja.vtt');
      expect(list.single.toJson()['subtitleFileName'], 'show.ja.vtt');
    });

    test(
      'BUG-814: listVideos 不做内嵌字幕 ffmpeg 探测（即便后端可返回轨也延迟到 /streamurl）',
      () async {
        // 注入一个「若被探测就会返回 3 轨」的 mock ffmpeg 后端——用来证明 listVideos
        // 根本没调用它（内嵌轨探测已延迟到播放时的 /streamurl 端点，BUG-814）。
        setFfmpegBackendForTesting(const _EmbeddedSubtitleProbeBackend());
        final String videoPath = p.join(tmp.path, 'embedded.mkv');
        File(videoPath).writeAsBytesSync(<int>[0, 1, 2, 3]);

        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/embedded',
            title: 'Embedded',
            videoPath: rootRegistry.toStored(videoPath),
          ),
        );

        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        final List<RemoteVideoInfo> list = await svc.listVideos();

        // 列表端点是纯 DB/stat 读：内嵌轨恒空、hasSubtitle 只反映外挂 sidecar（此处无）。
        expect(
          list.single.embeddedSubtitleTracks,
          isEmpty,
          reason: 'listVideos 不再逐视频 spawn ffmpeg（避免大库互联视频列表超时变空）',
        );
        expect(list.single.hasSubtitle, isFalse);
        expect(list.single.subtitleFileName, isNull);
      },
    );

    test('BUG-996: listVideos 下发字幕时序偏移 delayMs（远端播放跟随桌面调轴）', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/delayed',
          title: 'Delayed',
          videoPath: rootRegistry.toStored('/tmp/delayed.mp4'),
        ),
      );
      // 本机调过的逐条调轴（无戳：v183 从 video_books 行列并进表的那类值）。
      await db.patchVideoPlaybackSettings(
        'video/delayed',
        const VideoPlaybackSettingsCompanion(delayMs: Value<int?>(-1500)),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final List<RemoteVideoInfo> list = await svc.listVideos();
      expect(list.single.delayMs, -1500, reason: 'host 的逐条调轴必须下发给远端');
      // toJson/fromJson 往返保真；delayMs==0 不写键的向后兼容。
      expect(RemoteVideoInfo.fromJson(list.single.toJson()).delayMs, -1500);
      const RemoteVideoInfo zero = RemoteVideoInfo(id: 'x', title: 'X');
      expect(zero.toJson().containsKey('delayMs'), isFalse);
      expect(RemoteVideoInfo.fromJson(zero.toJson()).delayMs, 0);
    });

    test(
      'BUG-1620: 带戳 delay prefs 胜过旧 row.delayMs，清单带 delayUpdatedAtMs',
      () async {
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/delayed2',
            title: 'Delayed2',
            videoPath: rootRegistry.toStored('/tmp/delayed2.mp4'),
          ),
        );
        await db.patchVideoPlaybackSettings(
          'video/delayed2',
          const VideoPlaybackSettingsCompanion(delayMs: Value<int?>(-1500)),
        );
        // client 上报过带戳调轴（prefs 通道）→ 清单应下发 prefs 胜者而非旧行值。
        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        await svc.videos.putVideoPlayback(
          'video/delayed2',
          const VideoPlaybackSyncState(delayMs: 2000, delayAt: 1700000000000),
        );
        final List<RemoteVideoInfo> list = await svc.listVideos();
        expect(list.single.delayMs, 2000, reason: '带戳 prefs 应胜过旧 row 值');
        expect(
          list.single.delayUpdatedAtMs,
          1700000000000,
          reason: '清单必须带戳，client 才能做 LWW 决议',
        );
        // json 向后兼容：无戳时不写 delayUpdatedAtMs 键。
        const RemoteVideoInfo zero = RemoteVideoInfo(id: 'x', title: 'X');
        expect(zero.toJson().containsKey('delayUpdatedAtMs'), isFalse);
        expect(RemoteVideoInfo.fromJson(zero.toJson()).delayUpdatedAtMs, 0);
      },
    );

    test('toJson/fromJson 往返一致', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/test',
        title: 'Test',
        sizeBytes: 2048,
        hasSubtitle: true,
        subtitleFileName: 'test.ja.ass',
        embeddedSubtitleTracks: <RemoteVideoEmbeddedSubtitleTrack>[
          RemoteVideoEmbeddedSubtitleTrack(
            streamIndex: 0,
            codec: 'ass',
            language: 'jpn',
            isText: true,
          ),
        ],
        durationMs: null,
      );
      final Map<String, Object?> json = info.toJson();
      final RemoteVideoInfo restored = RemoteVideoInfo.fromJson(json);
      expect(restored.id, info.id);
      expect(restored.title, info.title);
      expect(restored.sizeBytes, info.sizeBytes);
      expect(restored.hasSubtitle, info.hasSubtitle);
      expect(restored.subtitleFileName, info.subtitleFileName);
      expect(restored.embeddedSubtitleTracks, hasLength(1));
      expect(restored.embeddedSubtitleTracks.single.codec, 'ass');
      expect(restored.durationMs, info.durationMs);
    });

    test('toJson 中 durationMs=null 不出现在 JSON', () {
      const RemoteVideoInfo info = RemoteVideoInfo(id: 'video/x', title: 'X');
      final Map<String, Object?> json = info.toJson();
      expect(json.containsKey('durationMs'), isFalse);
    });
  });

  // TODO-885 remote episode list (four-layer wiring).
  // ── BUG-1620 字幕调轴跨设备同步（getVideoDelay / putVideoDelay）────────────────

  group('BUG-1620 video delay host sync', () {
    const String uid = 'video/delay-sync';

    Future<void> insertVideo({int delayMs = 0}) async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: 'Delay Sync',
          videoPath: rootRegistry.toStored('/tmp/delay-sync.mp4'),
        ),
      );
      if (delayMs != 0) {
        await db.patchVideoPlaybackSettings(
          uid,
          VideoPlaybackSettingsCompanion(delayMs: Value<int?>(delayMs)),
        );
      }
    }

    test('无带戳 prefs 时回退行/系列级基底（戳 0）；未知 id 返回默认', () async {
      await insertVideo(delayMs: -800);
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final VideoPlaybackSyncState s = await svc.videos.getVideoPlayback(uid);
      expect(s.delayMs, -800, reason: '旧数据（无 prefs）行为与此前直读 row 一致');
      expect(s.delayAt, 0);
      final VideoPlaybackSyncState missing = await svc.videos.getVideoPlayback(
        'video/none',
      );
      expect(missing.delayMs, 0);
      expect(missing.delayAt, 0);
    });

    test('putVideoPlayback 落逐条播放设置；逐字段严格较新者胜', () async {
      await insertVideo();
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      await svc.videos.putVideoPlayback(
        uid,
        const VideoPlaybackSyncState(
          delayMs: -1500,
          delayAt: 1700000000000,
          audioTrackId: '3',
          audioTrackAt: 1700000000000,
          secondarySubtitleSource: 'embedded:4',
          secondarySubtitleAt: 1700000000000,
          secondaryDelayMs: 250,
          secondaryDelayAt: 1700000000000,
        ),
      );
      VideoPlaybackSyncState s = await svc.videos.getVideoPlayback(uid);
      expect(s.delayMs, -1500);
      expect(s.audioTrackId, '3');
      expect(s.secondarySubtitleSource, 'embedded:4');
      expect(s.secondaryDelayMs, 250);
      // host 本机播放读的是同一张表：立即跟随。
      final VideoPlaybackSettingsRow row = (await db.getVideoPlaybackSettings(
        uid,
      ))!;
      expect(row.delayMs, -1500);
      expect(row.audioTrackId, '3');
      expect(localSubtitleSourceText(row.secondarySubtitle), 'embedded:4');
      expect(row.secondaryDelayMs, 250);
      // 滞后设备旧戳不得回退（逐字段独立判定：只带旧戳 delay 的 PUT 不影响其它字段）。
      await svc.videos.putVideoPlayback(
        uid,
        const VideoPlaybackSyncState(delayMs: 999, delayAt: 1699999990000),
      );
      s = await svc.videos.getVideoPlayback(uid);
      expect(s.delayMs, -1500, reason: '旧时间戳不应回退新调轴');
      expect(s.audioTrackId, '3', reason: '未携带的字段不受影响');
      // 带戳 null（显式清除副字幕调轴）→ 清除也收敛。
      await svc.videos.putVideoPlayback(
        uid,
        const VideoPlaybackSyncState(secondaryDelayAt: 1700000005000),
      );
      s = await svc.videos.getVideoPlayback(uid);
      expect(s.secondaryDelayMs, isNull, reason: '带戳清除必须覆盖旧值（回跟随）');
      expect(
        (await db.getVideoPlaybackSettings(uid))!.secondaryDelayMs,
        isNull,
      );
    });

    test('putVideoPlayback 未知 id / 空状态 no-op（不写脏 prefs）', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      await svc.videos.putVideoPlayback(
        'video/ghost',
        const VideoPlaybackSyncState(delayMs: 1234, delayAt: 1700000000000),
      );
      expect(
        ((await db.getVideoPlaybackSettings('video/ghost'))?.delayMs ?? 0),
        0,
        reason: '存在性闸门：任意 id 上报不得写出孤儿 prefs',
      );
      expect(
        ((await db.getVideoPlaybackSettings('video/ghost'))?.delayAt ?? 0),
        0,
      );
    });

    test('putVideoPlayback clamp ±600000；未来时间戳被上限截断', () async {
      await insertVideo();
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final int farFuture =
          DateTime.now().millisecondsSinceEpoch + 10 * 24 * 3600 * 1000;
      await svc.videos.putVideoPlayback(
        uid,
        VideoPlaybackSyncState(delayMs: -9999999, delayAt: farFuture),
      );
      final VideoPlaybackSyncState s = await svc.videos.getVideoPlayback(uid);
      expect(s.delayMs, -600000, reason: '越界调轴必须 clamp（±10 分钟）');
      expect(
        s.delayAt,
        lessThan(DateTime.now().millisecondsSinceEpoch + 6 * 60 * 1000),
        reason: '未来戳必须截到 now+5min 内，否则 LWW 被永久锁死',
      );
      // 截断后的戳仍然「较新」，正常设备随后的调轴还能覆盖。
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final int newer = DateTime.now().millisecondsSinceEpoch + 5 * 60 * 1000;
      await svc.videos.putVideoPlayback(
        uid,
        VideoPlaybackSyncState(delayMs: 777, delayAt: newer),
      );
      expect(
        (await svc.videos.getVideoPlayback(uid)).delayMs,
        777,
        reason: '截断语义不得把正常设备永远锁在门外',
      );
    });
  });

  // ── 互联完整支持批次：系列级播放偏好下发 + 音轨/看完标记 ────────────────────

  group('series-level prefs in listing (schema v52 → interconnect)', () {
    test('清单下发系列级调轴/音轨（col ?? row）+ completedAt', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/s1',
          title: 'S1',
          videoPath: rootRegistry.toStored('/tmp/s1.mp4'),
        ),
      );
      await seedVideoProgress(
        db,
        'video/s1',
        completedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      await db.patchVideoPlaybackSettings(
        'video/s1',
        const VideoPlaybackSettingsCompanion(
          delayMs: Value<int?>(-100),
          audioTrackId: Value<String?>('1'),
        ),
      );
      final int cid = await db.createMediaCollection('Series S');
      await db.upsertCollectionItemAt(cid, 'video', 'video/s1', 0);
      await db.updateMediaCollectionSubtitleDelayMs(cid, -2000);
      await db.updateMediaCollectionAudioTrackId(cid, '3');

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final RemoteVideoInfo info = (await svc.listVideos()).single;
      expect(
        info.delayMs,
        -2000,
        reason: 'host 在合集里调的轴（系列级）此前远端永远看不到——须优先于 row',
      );
      expect(info.audioTrackId, '3', reason: '系列级音轨优先于 row');
      expect(
        info.completedAt,
        1700000000000,
        reason: '看完标记下发（client 剧集面板角标口径）',
      );
      // json 往返（additive 字段向后兼容）。
      final RemoteVideoInfo back = RemoteVideoInfo.fromJson(info.toJson());
      expect(back.audioTrackId, '3');
      expect(back.completedAt, 1700000000000);
    });

    test('getVideoPlayback 用系列级基底；putVideoPlayback 写逐条设置 + 系列级', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/s2',
          title: 'S2',
          videoPath: rootRegistry.toStored('/tmp/s2.mp4'),
        ),
      );
      final int cid = await db.createMediaCollection('Series S2');
      await db.upsertCollectionItemAt(cid, 'video', 'video/s2', 0);
      await db.updateMediaCollectionSubtitleDelayMs(cid, -2000);

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final VideoPlaybackSyncState s = await svc.videos.getVideoPlayback(
        'video/s2',
      );
      expect(s.delayMs, -2000, reason: '无带戳 prefs 时基底 = 系列级 ?? row');
      expect(s.delayAt, 0);

      await svc.videos.putVideoPlayback(
        'video/s2',
        const VideoPlaybackSyncState(
          delayMs: 1500,
          delayAt: 1700000000000,
          audioTrackId: '2',
          audioTrackAt: 1700000000000,
        ),
      );
      expect((await db.getVideoPlaybackSettings('video/s2'))!.delayMs, 1500);
      expect(
        (await db.getMediaCollectionById(cid))!.subtitleDelayMs,
        1500,
        reason:
            '系列级写穿：host 本机合集播放（读 col ?? row）立即跟随，'
            '只写 row 会被非 null 系列级值遮蔽',
      );
      expect(
        (await db.getMediaCollectionById(cid))!.audioTrackId,
        '2',
        reason: '音轨同理（系列级音轨记忆）',
      );
    });
  });

  group('TODO-885 remote episodes', () {
    test(
      'playlistJson rows map to episodes (index+title, never host path)',
      () async {
        final Directory series = Directory(p.join(tmp.path, 'series'))
          ..createSync();
        final File ep0 = File(p.join(series.path, 'ep0.mp4'))
          ..writeAsBytesSync(<int>[0]);
        final File ep1 = File(p.join(series.path, 'ep1.mp4'))
          ..writeAsBytesSync(<int>[0]);
        final List<StoredPlaylistEntry> playlistJson = storedPlaylist(
          <({String title, String path})>[
            (title: 'Episode 1', path: ep0.path),
            (title: 'Episode 2', path: ep1.path),
          ],
        );

        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/series',
            title: 'My Series',
            videoPath: rootRegistry.toStored(ep0.path),
            playlistJson: Value<List<StoredPlaylistEntry>?>(playlistJson),
            currentEpisode: const Value<int>(1),
          ),
        );

        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        final List<RemoteVideoInfo> list = await svc.listVideos();
        expect(list.single.episodes, hasLength(2));
        expect(list.single.episodes[0].index, 0);
        expect(list.single.episodes[0].title, 'Episode 1');
        expect(list.single.episodes[1].index, 1);
        expect(list.single.episodes[1].title, 'Episode 2');
        expect(
          list.single.currentEpisode,
          1,
          reason: 'currentEpisode picks the default start episode',
        );

        final String dumped = jsonEncode(list.single.toJson());
        expect(
          dumped.contains(ep0.path),
          isFalse,
          reason: 'episode JSON must not leak host file path',
        );
        expect(dumped.contains(ep1.path), isFalse);
        expect(
          dumped.contains(series.path),
          isFalse,
          reason: 'episode JSON must not leak host directory structure',
        );
      },
    );

    test(
      'single video (no playlistJson) has empty episodes and omits the key',
      () async {
        final File f = File(p.join(tmp.path, 'single.mp4'))
          ..writeAsBytesSync(<int>[0]);
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/single',
            title: 'Single',
            videoPath: rootRegistry.toStored(f.path),
          ),
        );
        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        final List<RemoteVideoInfo> list = await svc.listVideos();
        expect(list.single.episodes, isEmpty);
        expect(
          list.single.toJson().containsKey('episodes'),
          isFalse,
          reason: 'single video stays backward compatible (no episodes key)',
        );
      },
    );

    test('episodes round-trip preserves index+title (only when length>1)', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/s',
        title: 'S',
        currentEpisode: HostEpisodeIndex(2),
        episodes: <RemoteVideoEpisode>[
          RemoteVideoEpisode(index: HostEpisodeIndex.single, title: 'A'),
          RemoteVideoEpisode(index: HostEpisodeIndex(1), title: 'B'),
          RemoteVideoEpisode(index: HostEpisodeIndex(2), title: 'C'),
        ],
      );
      final Map<String, Object?> json = info.toJson();
      expect(json['currentEpisode'], 2);
      final RemoteVideoInfo restored = RemoteVideoInfo.fromJson(json);
      expect(restored.episodes, hasLength(3));
      expect(restored.episodes[1].index, 1);
      expect(restored.episodes[1].title, 'B');
      expect(restored.currentEpisode, 2);
    });

    test('single-element episodes are not serialized (backward compat)', () {
      const RemoteVideoInfo info = RemoteVideoInfo(
        id: 'video/one',
        title: 'One',
        episodes: <RemoteVideoEpisode>[
          RemoteVideoEpisode(index: HostEpisodeIndex.single, title: 'A'),
        ],
      );
      expect(info.toJson().containsKey('episodes'), isFalse);
    });
  });

  // TODO-885 per-episode DB-only resolution.
  group('TODO-885 per-episode DB-only resolution', () {
    Future<void> seedSeries() async {
      final Directory series = Directory(p.join(tmp.path, 'series2'))
        ..createSync();
      final File ep0 = File(p.join(series.path, 'ep0.mkv'))
        ..writeAsBytesSync(<int>[1]);
      final File ep1 = File(p.join(series.path, 'ep1.mkv'))
        ..writeAsBytesSync(<int>[2]);
      File(p.join(series.path, 'ep1.ja.srt')).writeAsStringSync('sub1');
      final List<StoredPlaylistEntry> playlistJson = storedPlaylist(
        <({String title, String path})>[
          (title: 'E0', path: ep0.path),
          (title: 'E1', path: ep1.path),
        ],
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/series2',
          title: 'Series2',
          videoPath: rootRegistry.toStored(ep0.path),
          playlistJson: Value<List<StoredPlaylistEntry>?>(playlistJson),
        ),
      );
    }

    test(
      'resolveVideoFile(episodeIndex) looks up playlistJson[N].path',
      () async {
        await seedSeries();
        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        final File? f0 = await svc.resolveVideoFile(
          'video/series2',
          episodeIndex: 0,
        );
        final File? f1 = await svc.resolveVideoFile(
          'video/series2',
          episodeIndex: 1,
        );
        expect(f0, isNotNull);
        expect(f1, isNotNull);
        expect(p.basename(f0!.path), 'ep0.mkv');
        expect(p.basename(f1!.path), 'ep1.mkv');
      },
    );

    test(
      'localVideoFilePaths：与逐集 resolveVideoFile 同一结果，SQL 条数与 N 无关',
      () async {
        final _SelectCounter counter = _SelectCounter();
        final FushiDatabase counted = FushiDatabase.forTesting(
          DatabaseConnection(NativeDatabase.memory().interceptWith(counter)),
        );
        addTearDown(counted.close);
        Future<void> seed(String uid, List<String> files) async {
          final List<String> paths = <String>[
            for (final String f in files) p.join(tmp.path, f),
          ];
          await counted.upsertVideoBook(
            VideoBooksCompanion.insert(
              bookUid: uid,
              title: uid,
              videoPath: rootRegistry.toStored(paths.first),
              playlistJson: Value<List<StoredPlaylistEntry>?>(
                paths.length < 2
                    ? null
                    : <StoredPlaylistEntry>[
                        for (final String path in paths)
                          StoredPlaylistEntry(
                            title: p.basename(path),
                            path: rootRegistry.toStored(path),
                          ),
                      ],
              ),
            ),
          );
        }

        for (final String f in <String>['a.mkv', 'b.mkv', 'c.mkv']) {
          File(p.join(tmp.path, f)).writeAsStringSync(f);
        }
        await seed('video/series', <String>['a.mkv', 'missing.mkv', 'b.mkv']);
        await seed('video/one', <String>['c.mkv']);
        await seed('video/gone', <String>['gone.mkv']);
        final LocalLibraryHostService svc = _makeService(db: counted, tmp: tmp);
        Future<List<String>> names() async => <String>[
          for (final String path
              in await svc.modules.videoLocalFiles.valueOrNull!
                  .localVideoFilePaths())
            p.basename(path),
        ]..sort();
        expect(await names(), <String>['a.mkv', 'b.mkv', 'c.mkv']);
        counter.selects = 0;
        await names();
        final int few = counter.selects;
        for (int i = 0; i < 20; i++) {
          await seed('video/n$i', <String>['c.mkv']);
        }
        await names(); // 投影把新增的行补进来。
        counter.selects = 0;
        expect(await names(), hasLength(23));
        expect(counter.selects, few);
      },
    );

    test('out-of-range episodeIndex returns null (safe reject)', () async {
      await seedSeries();
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(
        await svc.resolveVideoFile('video/series2', episodeIndex: 9),
        isNull,
      );
      expect(
        await svc.resolveVideoFile('video/series2', episodeIndex: -1),
        isNull,
      );
    });

    test('resolveVideoSubtitle(episodeIndex) per-episode sidecar', () async {
      await seedSeries();
      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        langCode: 'ja',
      );
      final File? sub1 = await svc.resolveVideoSubtitle(
        'video/series2',
        episodeIndex: 1,
      );
      expect(sub1, isNotNull);
      expect(p.basename(sub1!.path), 'ep1.ja.srt');
      final File? sub0 = await svc.resolveVideoSubtitle(
        'video/series2',
        episodeIndex: 0,
      );
      expect(sub0, isNull);
    });

    test(
      'episodeIndex=0 equals legacy single-video behavior (videoPath)',
      () async {
        final File f = File(p.join(tmp.path, 'plain.mp4'))
          ..writeAsBytesSync(<int>[0]);
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/plain',
            title: 'Plain',
            videoPath: rootRegistry.toStored(f.path),
          ),
        );
        final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
        final File? r = await svc.resolveVideoFile(
          'video/plain',
          episodeIndex: 0,
        );
        expect(r, isNotNull);
        expect(r!.path, f.path);
      },
    );

    test('per-episode progress prefs keys are isolated by episode', () async {
      await seedSeries();
      await setTestVideoPositionMs(db, 'video/series2', 50000, episode: 1);
      await setTestVideoPositionAt(db, 'video/series2', 9000, episode: 1);
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      final ({int positionMs, int updatedAtMs}) ep1 = await svc
          .getVideoPosition('video/series2', episodeIndex: 1);
      expect(ep1.positionMs, 50000);
      expect(ep1.updatedAtMs, 9000);
      final ({int positionMs, int updatedAtMs}) ep0 = await svc
          .getVideoPosition('video/series2', episodeIndex: 0);
      expect(ep0.positionMs, 0);
    });
  });

  // ── resolveVideoFile ──────────────────────────────────────────────────────────

  group('resolveVideoFile', () {
    test('已知 id + 文件存在 → 返回 File', () async {
      final File videoFile = File(p.join(tmp.path, 'clip.mp4'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/clip',
          title: 'Clip',
          videoPath: rootRegistry.toStored(videoFile.path),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final File? f = await svc.resolveVideoFile('video/clip');
      expect(f, isNotNull);
      expect(f!.path, videoFile.path);
    });

    test('未知 id → null', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final File? f = await svc.resolveVideoFile('video/does_not_exist');
      expect(f, isNull);
    });

    test('已知 id 但文件不存在 → null', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/vanished',
          title: 'Vanished',
          videoPath: rootRegistry.toStored(
            p.join(tmp.path, 'vanished.mp4'),
          ), // 不创建文件
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final File? f = await svc.resolveVideoFile('video/vanished');
      expect(f, isNull);
    });

    test('外部路径不能直接 resolve（必须先入库）', () async {
      // 文件确实存在，但 id 不在 DB → null（防路径穿越关键用例）
      final File sneaky = File(p.join(tmp.path, 'secret.mp4'))
        ..writeAsBytesSync(<int>[0xff]);

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      // 传的是文件路径而非 bookUid，DB 中查不到 → null
      final File? f = await svc.resolveVideoFile(sneaky.path);
      expect(f, isNull);
    });

    test('IPTV 直播频道（rtsp）与 .strm 流指针没有可下发的媒体字节 → null', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/channel',
          title: 'Channel',
          videoPath: rootRegistry.toStored('rtsp://10.0.0.1:554/live/1'),
        ),
      );
      // 本地 `.strm` 在磁盘上**存在**——旧判据只看 existsSync，会把这一行地址文本
      // 当视频文件下发给对端。
      final File strm = File(p.join(tmp.path, 'show.strm'))
        ..writeAsStringSync('https://example.com/live.m3u8\n');
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/strm',
          title: 'Strm',
          videoPath: rootRegistry.toStored(strm.path),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(await svc.resolveVideoFile('video/channel'), isNull);
      expect(await svc.resolveVideoFile('video/strm'), isNull);
      // 剪音频走同一条反查，也不会拿文本去喂 ffmpeg。
      expect(
        await svc.clipVideoAudio('video/strm', startMs: 0, endMs: 1000),
        isNull,
      );
    });

    test('按（盘, title）裁音频：title 走不出这一行的蓝光盘、读不到就不碰 ffmpeg', () async {
      final _RecordingFfmpegBackend ffmpeg = _RecordingFfmpegBackend();
      setFfmpegBackendForTesting(ffmpeg);
      final Directory playlist = Directory(
        p.join(tmp.path, 'Show Disc 1', 'BDMV', 'PLAYLIST'),
      )..createSync(recursive: true);
      final File main = File(p.join(playlist.path, '00001.mpls'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'disc/main',
          title: 'Main',
          videoPath: rootRegistry.toStored(main.path),
        ),
      );
      final File plain = File(p.join(tmp.path, 'plain.mkv'))
        ..writeAsBytesSync(<int>[1]);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/plain',
          title: 'Plain',
          videoPath: rootRegistry.toStored(plain.path),
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(svc.modules.videoDiscTitleAudio.valueOrNull, isNotNull);
      Future<File?> clip(String id, String title) =>
          svc.videos.clipVideoDiscTitleAudio(
            id,
            discTitle: title,
            startMs: 0,
            endMs: 1000,
          );
      // 盘上没有这条 title、穿越、不是播放列表、锚点不是蓝光行、未知行。
      expect(await clip('disc/main', 'BDMV/PLAYLIST/00005.mpls'), isNull);
      expect(await clip('disc/main', 'BDMV/PLAYLIST/../../x.mpls'), isNull);
      expect(await clip('disc/main', 'BDMV/STREAM/00001.m2ts'), isNull);
      expect(await clip('video/plain', 'BDMV/PLAYLIST/00001.mpls'), isNull);
      expect(await clip('disc/none', 'BDMV/PLAYLIST/00001.mpls'), isNull);
      expect(ffmpeg.calls, isEmpty, reason: '定位不到 title 时不能拿别的路径去裁');
      // 区间非法同样不碰 ffmpeg。
      expect(
        await svc.videos.clipVideoDiscTitleAudio(
          'disc/main',
          discTitle: 'BDMV/PLAYLIST/00001.mpls',
          startMs: 1000,
          endMs: 1000,
        ),
        isNull,
      );
      expect(ffmpeg.calls, isEmpty);
    });

    test(
      '网络流书（Netflix 页 / 直链 / 频道）与 .strm 照常列出但标 peerPlayable=false',
      () async {
        // 反馈 _xEjClqXTQ：手机点电脑库里的 Netflix 条目 → /streamurl 404 →「无法加载该视频」。
        // BUG-3875：清单同时是同步编排的「host 有哪些视频」集合，删掉这些行会让两端都有的
        // 同一条进度 / 播放偏好静默停同步——所以照常列出，只把「对端能否播放」标出来。
        final File videoFile = File(p.join(tmp.path, 'local.mp4'))
          ..writeAsBytesSync(List<int>.filled(16, 0));
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/local',
            title: 'Local',
            videoPath: rootRegistry.toStored(videoFile.path),
          ),
        );
        for (final (String uid, String path) in <(String, String)>[
          ('video/netflix', 'https://www.netflix.com/watch/81731212'),
          ('video/direct', 'https://example.com/a.mp4'),
          ('video/channel', 'rtsp://10.0.0.1:554/live/1'),
        ]) {
          await db.upsertVideoBook(
            VideoBooksCompanion.insert(
              bookUid: uid,
              title: uid,
              videoPath: rootRegistry.toStored(path),
            ),
          );
          expect(
            await _makeService(db: db, tmp: tmp).resolveVideoFile(uid),
            isNull,
            reason: '$uid：host 没有媒体字节可下发',
          );
        }
        final File strm = File(p.join(tmp.path, 'pointer.strm'))
          ..writeAsStringSync('https://example.com/live.m3u8\n');
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: 'video/pointer',
            title: 'Pointer',
            videoPath: rootRegistry.toStored(strm.path),
          ),
        );

        // 同目录放一个同名字幕：.strm 不是视频本体，不能借它报「有字幕」。
        File(
          p.join(tmp.path, 'pointer.srt'),
        ).writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');

        final List<RemoteVideoInfo> list = await _makeService(
          db: db,
          tmp: tmp,
        ).listVideos();
        final Map<String, RemoteVideoInfo> byId = <String, RemoteVideoInfo>{
          for (final RemoteVideoInfo v in list) v.id: v,
        };
        expect(byId.keys.toSet(), <String>{
          'video/local',
          'video/netflix',
          'video/direct',
          'video/channel',
          'video/pointer',
        }, reason: '同步层要看得见 host 的全部条目');
        expect(byId['video/local']!.peerPlayable, isTrue);
        for (final String uid in <String>[
          'video/netflix',
          'video/direct',
          'video/channel',
          'video/pointer',
        ]) {
          expect(byId[uid]!.peerPlayable, isFalse, reason: uid);
        }
        // .strm 的 stat 只会拿到一行地址的文本大小，不能冒充视频体积 / sidecar 字幕。
        expect(byId['video/pointer']!.sizeBytes, isNull);
        expect(byId['video/pointer']!.hasSubtitle, isFalse);
        // 展示层只拿得到本地文件那一条。
        expect(
          peerPlayableRemoteVideos(list).map((RemoteVideoInfo v) => v.id),
          <String>['video/local'],
        );
      },
    );

    test('rtsp 频道 / .strm 行拒收对端推来的字幕（无本地视频本体）', () async {
      final File strm = File(p.join(tmp.path, 'pushed.strm'))
        ..writeAsStringSync('https://example.com/live.m3u8\n');
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/pushed',
          title: 'Pushed',
          videoPath: rootRegistry.toStored(strm.path),
        ),
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/channel',
          title: 'Channel',
          videoPath: rootRegistry.toStored('rtsp://10.0.0.1:554/live/1'),
        ),
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      for (final String id in <String>['video/pushed', 'video/channel']) {
        final File sub = File(p.join(tmp.path, 'incoming.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nHi\n');
        await expectLater(
          svc.importVideoSubtitle(sub, id: id, suffix: '.ja.srt'),
          throwsA(isA<StateError>()),
        );
      }
      expect(File(p.join(tmp.path, 'pushed.ja.srt')).existsSync(), isFalse);
    });
  });

  // ── resolveVideoSubtitle ──────────────────────────────────────────────────────

  group('resolveVideoSubtitle', () {
    test('有 sidecar → 返回字幕 File', () async {
      final String videoPath = p.join(tmp.path, 'ep01.mkv');
      File(videoPath).writeAsBytesSync(<int>[0]);
      final File subFile = File(p.join(tmp.path, 'ep01.ja.srt'))
        ..writeAsStringSync('sub');

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/ep01',
          title: 'Ep01',
          videoPath: rootRegistry.toStored(videoPath),
        ),
      );

      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        langCode: 'ja',
      );
      final File? f = await svc.resolveVideoSubtitle(
        'video/ep01',
        langCode: 'ja',
      );
      expect(f, isNotNull);
      expect(f!.path, subFile.path);
    });

    test('无 sidecar → null', () async {
      final String videoPath = p.join(tmp.path, 'nosub.mkv');
      File(videoPath).writeAsBytesSync(<int>[0]);

      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/nosub',
          title: 'NoSub',
          videoPath: rootRegistry.toStored(videoPath),
        ),
      );

      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final File? f = await svc.resolveVideoSubtitle('video/nosub');
      expect(f, isNull);
    });

    test('未知 id → null', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final File? f = await svc.resolveVideoSubtitle('video/unknown');
      expect(f, isNull);
    });
  });

  // ── getVideoPosition 向后兼容（TODO-816 断点②）─────────────────────────────────
  group('getVideoPosition host-local backward compat', () {
    test('falls back to VideoBooks.lastPositionMs when no prefs', () async {
      // host 本机播放只写 lastPositionMs（旧数据，无 video_remote_position prefs）。
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/local',
          title: 'Local',
          videoPath: rootRegistry.toStored('/tmp/local.mp4'),
        ),
      );
      await seedVideoProgress(db, 'video/local', positionMs: 360000);
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      final ({int positionMs, int updatedAtMs}) progress = await svc
          .getVideoPosition('video/local');
      expect(
        progress.positionMs,
        360000,
        reason: 'host self-play progress must be readable via getVideoPosition',
      );
      // 无 importedAt 且无 prefs 戳：返回 0（该行未设 importedAt）。
      expect(progress.updatedAtMs, 0);
    });

    test('v183：时刻未知的断点戳为 0，不拿 importedAt 作下界戳', () async {
      // 第 3 批 H1：断点只有 `video_progress` 一份，播放写入一律盖戳；戳 0 只出现在迁移
      // 时 `last_played_at` 为空的存量断点上。BUG-996 要的「client 没有有效断点时 host
      // 能续上」由 LWW 的平局规则（取较大位置）给出，不再借 importedAt 冒充时刻。
      const int importedMs = 1700000000000;
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/legacy',
          title: 'Legacy',
          videoPath: rootRegistry.toStored('/tmp/legacy.mp4'),
          importedAt: const Value(importedMs),
        ),
      );
      await seedVideoProgress(db, 'video/legacy', positionMs: 900746);
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      final ({int positionMs, int updatedAtMs}) progress = await svc
          .getVideoPosition('video/legacy');
      expect(progress.positionMs, 900746);
      expect(progress.updatedAtMs, 0);
    });

    test('prefs progress wins over lastPositionMs', () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/both',
          title: 'Both',
          videoPath: rootRegistry.toStored('/tmp/both.mp4'),
        ),
      );
      await seedVideoProgress(db, 'video/both', positionMs: 100000);
      await setTestVideoPositionMs(db, 'video/both', 800000);
      await setTestVideoPositionAt(db, 'video/both', 7000);
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      final ({int positionMs, int updatedAtMs}) progress = await svc
          .getVideoPosition('video/both');
      expect(progress.positionMs, 800000);
      expect(progress.updatedAtMs, 7000);
    });

    test('unknown id returns zero', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      final ({int positionMs, int updatedAtMs}) progress = await svc
          .getVideoPosition('video/missing');
      expect(progress.positionMs, 0);
      expect(progress.updatedAtMs, 0);
    });
  });

  // ── putVideoPosition 镜像写 VideoBooks 行（BUG-1731）──────────────────────────
  //
  // prefs 键空间只被「下发清单给子端」消费；host 自己的继续观看/下一集读的是
  // VideoBooks.lastPositionMs / lastPlayedAt。子端 PUT 上报后必须写穿行，且
  // lastPlayedAt 用对端 updatedAtMs（不是 now）。
  group('putVideoPosition mirrors VideoBooks row (BUG-1731)', () {
    const int importedMs = 1700000000000;

    Future<void> seedRow(String uid) => db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: uid,
        videoPath: rootRegistry.toStored('/tmp/$uid.mp4'),
        importedAt: const Value(importedMs),
      ),
    );

    test('子端上报较新进度：行 lastPositionMs/lastPlayedAt 前进，时刻=对端戳', () async {
      await seedRow('video/ep14');
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      const int peerAt = importedMs + 86400000;
      await svc.putVideoPosition('video/ep14', 1200000, peerAt);

      final VideoBookRow? row = await db.getVideoBookByBookUid('video/ep14');
      expect(row!.lastPositionMs, 1200000);
      expect(
        row.lastPlayedAt,
        peerAt,
        reason: 'playedAt 必须用对端 updatedAtMs（不是 now），否则旧进度会钉死续播锚点',
      );
    });

    test('host 本机行进度较旧时被对端推进（用户场景：手机看完后续集数）', () async {
      await seedRow('video/ep15');
      // host 本机曾播过一点（行级进度 + 本机时刻）。
      await VideoProgressStore.of(db).putPosition(
        VideoProgressKey('video/ep15'),
        positionMs: 300000,
        at: importedMs + 1000,
      );
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      const int peerAt = importedMs + 7200000;
      await svc.putVideoPosition('video/ep15', 1400000, peerAt);

      final VideoBookRow? row = await db.getVideoBookByBookUid('video/ep15');
      expect(row!.lastPositionMs, 1400000);
      expect(row.lastPlayedAt, peerAt);
    });

    test('older 上报不回退行进度（LWW no-op 早退）', () async {
      await seedRow('video/ep16');
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      const int newerAt = importedMs + 3600000;
      await svc.putVideoPosition('video/ep16', 1200000, newerAt);
      // 滞后设备旧报：时间戳更旧，位置更小——不得覆盖。
      await svc.putVideoPosition('video/ep16', 100, newerAt - 5000);

      final VideoBookRow? row = await db.getVideoBookByBookUid('video/ep16');
      expect(row!.lastPositionMs, 1200000);
      expect(row.lastPlayedAt, newerAt);
    });

    test('episodeIndex>0（host-playlist 单行多集）不镜像行', () async {
      await seedRow('video/playlist-row');
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      const int peerAt = importedMs + 60000;
      await svc.putVideoPosition(
        'video/playlist-row',
        700000,
        peerAt,
        episodeIndex: 1,
      );

      // 行级 lastPositionMs 无按集语义，episodeIndex>0 只落 per-episode prefs。
      final VideoBookRow? row = await db.getVideoBookByBookUid(
        'video/playlist-row',
      );
      expect(row!.lastPositionMs, 0);
      expect(row.lastPlayedAt, isNull);
      final ({int positionMs, int updatedAtMs}) ep1 = await svc
          .getVideoPosition('video/playlist-row', episodeIndex: 1);
      expect(ep1.positionMs, 700000);
      expect(ep1.updatedAtMs, peerAt);
    });

    // host 库里没有的视频（无 VideoBooks 行）整条断点归 progress-only 记录：不建行、不写
    // 孤儿偏好；client 不明确要求就回 missing（设计稿 2026-11-28 progress-only）。
    test('无 VideoBooks 行不建行、不写偏好；只在 createProgressOnly 时落记录', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);

      final LivePositionWriteOutcome refused = await svc.livePositions
          .putVideoPositionChecked('video/stream-only', 800000, 7000);
      expect(refused.result, LiveWriteResult.missing);
      expect(await testVideoPositionMs(db, 'video/stream-only'), 0);

      final LivePositionWriteOutcome created = await svc.livePositions
          .putVideoPositionChecked(
            'video/stream-only',
            800000,
            7000,
            createProgressOnly: true,
          );
      expect(created.result, LiveWriteResult.applied);
      expect(
        await db.getVideoBookByBookUid('video/stream-only'),
        isNull,
        reason: '绝不强建行污染书架',
      );
      final ({int positionMs, int updatedAtMs})? record = await svc.progressOnly
          .getProgressOnlyPosition(
            ProgressOnlyPositionKind.video,
            'video/stream-only',
          );
      expect(record?.positionMs, 800000);
      expect(record?.updatedAtMs, 7000);
    });
  });

  // ── importVideo / videoExists（client→host 上传落库）────────────────────────────
  group('importVideo / videoExists', () {
    test('上传视频落进 uploadedVideoRoot 并 upsert VideoBooks 行（保留扩展名）', () async {
      final Directory uploads = Directory(p.join(tmp.path, 'remote_videos'))
        ..createSync(recursive: true);
      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        uploadedVideoRoot: uploads,
      );

      // client 上传的临时字节（模拟 server 落到临时目录的 body）。
      final File upload = File(p.join(tmp.path, 'upload.bin'))
        ..writeAsBytesSync(List<int>.filled(2048, 7));

      await svc.importVideo(
        upload,
        id: 'video/film',
        title: '映画タイトル',
        originalFileName: 'movie.mkv',
      );

      final VideoBookRow? row = await db.getVideoBookByBookUid('video/film');
      expect(row, isNotNull);
      expect(row!.title, '映画タイトル');
      // 落在 uploadedVideoRoot 下，保留上传原始扩展名（media_kit 依赖）。
      expect(
        p.isWithin(uploads.path, rootRegistry.localPathOrEmpty(row.videoPath)),
        isTrue,
      );
      expect(p.extension(rootRegistry.localPathOrEmpty(row.videoPath)), '.mkv');
      expect(
        File(rootRegistry.localPathOrEmpty(row.videoPath)).existsSync(),
        isTrue,
      );
      expect(
        File(rootRegistry.localPathOrEmpty(row.videoPath)).lengthSync(),
        2048,
      );
      // 上传临时源已被搬走（rename/move 语义），不留孤儿。
      expect(upload.existsSync(), isFalse);

      expect(await svc.videoExists('video/film'), isTrue);
      expect(await svc.videoExists('video/absent'), isFalse);
      // 集下标只认 DB 播放列表：单视频行没有第 1 集。
      expect(await svc.videoExists('video/film', episodeIndex: 1), isFalse);
    });

    test('重复上传同一 bookUid 幂等覆盖同一行（不产生重复条目）', () async {
      final Directory uploads = Directory(p.join(tmp.path, 'remote_videos'))
        ..createSync(recursive: true);
      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        uploadedVideoRoot: uploads,
      );

      await svc.importVideo(
        File(p.join(tmp.path, 'u1.bin'))
          ..writeAsBytesSync(List<int>.filled(100, 1)),
        id: 'video/dup',
        title: 'First',
        originalFileName: 'a.mp4',
      );
      await svc.importVideo(
        File(p.join(tmp.path, 'u2.bin'))
          ..writeAsBytesSync(List<int>.filled(200, 2)),
        id: 'video/dup',
        title: 'Second',
        originalFileName: 'a.mp4',
      );

      final List<VideoBookRow> all = await db.allVideoBooks();
      expect(all.where((VideoBookRow v) => v.bookUid == 'video/dup').length, 1);
      final VideoBookRow row =
          await db.getVideoBookByBookUid('video/dup') as VideoBookRow;
      expect(row.title, 'Second');
      expect(
        File(rootRegistry.localPathOrEmpty(row.videoPath)).lengthSync(),
        200,
      );
    });

    test('best-effort 抽取封面回写 coverPath', () async {
      final Directory uploads = Directory(p.join(tmp.path, 'remote_videos'))
        ..createSync(recursive: true);
      final File coverFile = File(p.join(tmp.path, 'cover.png'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final LocalLibraryHostService svc = _makeService(
        db: db,
        tmp: tmp,
        uploadedVideoRoot: uploads,
        extractVideoCover:
            ({required String videoPath, required String bookUid}) async =>
                coverFile.path,
      );

      await svc.importVideo(
        File(p.join(tmp.path, 'u.bin'))..writeAsBytesSync(<int>[9]),
        id: 'video/withcover',
        title: 'Cover',
        originalFileName: 'c.mp4',
      );

      final VideoBookRow row =
          await db.getVideoBookByBookUid('video/withcover') as VideoBookRow;
      expect(rootRegistry.resolveNullable(row.coverPath), coverFile.path);
    });

    test('videoExists 拒路径穿越 id', () async {
      final LocalLibraryHostService svc = _makeService(db: db, tmp: tmp);
      expect(() => svc.videoExists('../escape'), throwsA(isA<ArgumentError>()));
    });
  });
}

/// 只记调用的 ffmpeg 假件（断言「没碰 ffmpeg」用）。
class _RecordingFfmpegBackend implements FfmpegBackend {
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    calls.add(args);
    return const FfmpegRunResult(returnCode: 1, output: '');
  }

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);
}

class _EmbeddedSubtitleProbeBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  const _EmbeddedSubtitleProbeBackend();

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      return const FfmpegRunResult(
        returnCode: 1,
        output: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Subtitle: subrip (srt) (default)
  Stream #0:2(eng): Subtitle: mov_text (tx3g)
  Stream #0:3(jpn): Subtitle: hdmv_pgs_subtitle
''',
      );
    }
    return const FfmpegRunResult(returnCode: 0, output: '');
  }
}

class _SelectCounter extends QueryInterceptor {
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects++;
    return super.runSelect(executor, statement, args);
  }
}
