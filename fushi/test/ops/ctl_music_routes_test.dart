import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/music_plugin_identity.dart';
import 'package:fushi_engine/media/music/youtube_music_identity.dart';

import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/ops/ctl_music_routes.dart';

import '../helpers/music_ctl_fakes.dart';

Matcher _status(int status) => throwsA(
  isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
);

void main() {
  late FushiDatabase db;
  late FakeMusicPlayer player;
  late FakeMusicScraper scraper;
  late MusicScrapeJobs jobs;
  late List<CtlRoute> routes;
  late List<int> removedSources;
  bool enabled = true;
  bool readonly = false;

  setUp(() async {
    enabled = true;
    readonly = false;
    // 只读门在存储写入层：库向只读判据登记（生产是 AppModel 的那一个）。
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      access: StorageWriteAccess.gated(
        StorageReadonlyAuthority(() => readonly),
      ),
    );
    player = FakeMusicPlayer();
    scraper = FakeMusicScraper(db);
    jobs = MusicScrapeJobs();
    removedSources = <int>[];
    routes = buildMusicCtlRoutesFor(
      database: () => db,
      gates: OpGates.fake(moduleOn: (ModuleId _) => enabled),
      player: () => player,
      scraper: () => scraper.port,
      removeSource: (FushiDatabase d, int id) async {
        removedSources.add(id);
        await d.deleteMediaSource(id);
      },
      jobs: jobs,
      clock: () => 4242,
    );
    await seedMusicLibrary(db);
  });

  tearDown(() => db.close());

  Future<Object?> call(
    String method,
    String pattern, {
    Map<String, String> params = const <String, String>{},
    Map<String, Object?> body = const <String, Object?>{},
  }) {
    final CtlRoute route = routes.singleWhere(
      (CtlRoute r) => r.method == method && r.pattern == pattern,
    );
    String path = pattern;
    params.forEach((String k, String v) => path = path.replaceAll(':$k', v));
    return route.invoke(
      CtlCall(method: method, path: path, params: params, body: body),
    );
  }

  Map<String, Object?> asMap(Object? v) => (v! as Map).cast<String, Object?>();
  List<Object?> listOf(Object? v, String key) =>
      asMap(v)[key]! as List<Object?>;

  test('路由都在 /api/admin/music 下、method + pattern 唯一', () {
    final Set<String> keys = <String>{};
    for (final CtlRoute r in routes) {
      expect(r.pattern, startsWith('$kMusicCtlRoot/'));
      expect(keys.add('${r.method} ${r.pattern}'), isTrue);
    }
  });

  test('上锁的来源、曲目、艺人和队列：没解锁看不见，app 里解锁后与书、视频一样都看得见', () async {
    await call(
      'POST',
      '$kMusicCtlRoot/player/play',
      body: <String, Object?>{'album': 'al-1'},
    );
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'folder',
        mediaKind: 'music',
        rootPath: '/folder',
        createdAt: 1,
      ),
    );
    await db.customStatement(
      "UPDATE music_tracks SET source_id = $id WHERE album_uid = 'al-1'",
    );
    await db.lockMusicSource(id);
    addTearDown(MediaLockSession.instance.resetForTest);

    /// 每一处看得见几条；点名的那两个给状态码（看得见 = 200）。
    Future<List<int>> seen() async {
      Future<int> status(Future<Object?> reply) async {
        try {
          await reply;
          return 200;
        } on CtlFailure catch (e) {
          return e.status;
        }
      }

      return <int>[
        listOf(await call('GET', '$kMusicCtlRoot/sources'), 'sources').length,
        listOf(await call('GET', '$kMusicCtlRoot/artists'), 'artists').length,
        listOf(
          await call(
            'GET',
            '$kMusicCtlRoot/tracks',
            body: <String, Object?>{'artist': 'ar-yoasobi'},
          ),
          'tracks',
        ).length,
        listOf(await call('GET', '$kMusicCtlRoot/player'), 'queue').length,
        await status(
          call(
            'GET',
            '$kMusicCtlRoot/tracks/:uid',
            params: <String, String>{'uid': 't-1'},
          ),
        ),
        await status(
          call(
            'POST',
            '$kMusicCtlRoot/scan',
            body: <String, Object?>{'source': id},
          ),
        ),
      ];
    }

    final List<int> locked = await seen();
    expect(locked[0], 0);
    expect(locked[1], 1);
    expect(locked[2], 0);
    expect(locked[3], 0);
    expect(locked[4], 404);
    expect(locked[5], 404);
    await expectLater(call('POST', '$kMusicCtlRoot/player/next'), _status(409));
    await expectLater(
      call(
        'DELETE',
        '$kMusicCtlRoot/sources/:id',
        params: <String, String>{'id': '$id'},
        body: <String, Object?>{'confirm': true},
      ),
      _status(404),
    );
    expect(removedSources, isEmpty);

    MediaLockSession.instance.unlock();
    final List<int> open = await seen();
    expect(open[0], 1);
    expect(open[1], greaterThan(locked[1]));
    expect(open[2], greaterThan(0));
    expect(open[3], greaterThan(0));
    expect(open[4], 200);
    expect(open[5], 200);
  });

  group('曲库列表 / 搜索', () {
    test('专辑：搜索走统一归一化（大小写不敏感），带曲目数', () async {
      final Object? all = await call('GET', '$kMusicCtlRoot/albums');
      expect(asMap(all)['total'], 2);
      final Object? hit = await call(
        'GET',
        '$kMusicCtlRoot/albums',
        body: <String, Object?>{'search': 'the book'},
      );
      final List<Object?> albums = listOf(hit, 'albums');
      expect(albums, hasLength(1));
      expect(asMap(albums.single)['uid'], 'al-1');
      expect(asMap(albums.single)['tracks'], 2);
      final Object? limited = await call(
        'GET',
        '$kMusicCtlRoot/albums',
        body: <String, Object?>{'limit': 1},
      );
      expect(listOf(limited, 'albums'), hasLength(1));
      expect(asMap(limited)['total'], 2);
    });

    test('专辑详情按轨号排；不存在 404', () async {
      final Object? album = await call(
        'GET',
        '$kMusicCtlRoot/albums/:uid',
        params: <String, String>{'uid': 'al-1'},
      );
      expect(
        <Object?>[
          for (final Object? t in listOf(album, 'tracks')) asMap(t)['uid'],
        ],
        <String>['t-1', 't-2'],
      );
      expect(
        () => call(
          'GET',
          '$kMusicCtlRoot/albums/:uid',
          params: <String, String>{'uid': 'nope'},
        ),
        _status(404),
      );
    });

    test('艺人与曲目：按艺人过滤、关键词命中专辑名', () async {
      final Object? artists = await call(
        'GET',
        '$kMusicCtlRoot/artists',
        body: <String, Object?>{'search': 'aim'},
      );
      expect(asMap(listOf(artists, 'artists').single)['uid'], 'ar-aimer');
      final Object? byArtist = await call(
        'GET',
        '$kMusicCtlRoot/tracks',
        body: <String, Object?>{'artist': 'ar-aimer'},
      );
      expect(asMap(byArtist)['total'], 2);
      final Object? byAlbumTitle = await call(
        'GET',
        '$kMusicCtlRoot/tracks',
        body: <String, Object?>{'search': 'walpurgis'},
      );
      // 「Walpurgis」既是专辑名也是曲名：专辑 al-2 的两首都命中。
      expect(asMap(byAlbumTitle)['total'], 2);
      final Object? kana = await call(
        'GET',
        '$kMusicCtlRoot/tracks',
        body: <String, Object?>{'search': 'カケル'},
      );
      // 片假名 → 平假名不等于汉字：只是不报错、按统一口径算。
      expect(asMap(kana)['total'], 0);
    });

    test('曲目详情带识别结论与候选；歌单只读列出', () async {
      final Object? track = await call(
        'GET',
        '$kMusicCtlRoot/tracks/:uid',
        params: <String, String>{'uid': 't-3'},
      );
      final Map<String, Object?> id = asMap(asMap(track)['identification']);
      expect(id['status'], 'unmatched');
      expect(
        asMap((id['candidates']! as List<Object?>).single)['recordingId'],
        '22222222-2222-2222-2222-222222222222',
      );
      final Object? none = await call(
        'GET',
        '$kMusicCtlRoot/tracks/:uid',
        params: <String, String>{'uid': 't-1'},
      );
      expect(asMap(asMap(none)['identification'])['status'], 'none');
      final Object? playlists = await call('GET', '$kMusicCtlRoot/playlists');
      expect(asMap(listOf(playlists, 'playlists').single)['name'], 'Drive');
    });

    test('音乐模块关闭一律 422', () async {
      enabled = false;
      expect(() => call('GET', '$kMusicCtlRoot/albums'), _status(422));
      expect(() => call('GET', '$kMusicCtlRoot/player'), _status(422));
    });
  });

  group('识别', () {
    test('单曲识别：手动录音 id 透传给 scrapeTrack；坏 id 400、不存在 404', () async {
      final Object? result = await call(
        'POST',
        '$kMusicCtlRoot/tracks/:uid/scrape',
        params: <String, String>{'uid': 't-3'},
        body: <String, Object?>{
          'recordingId': '22222222-2222-2222-2222-222222222222',
        },
      );
      expect(
        scraper.calls.single.manual,
        '22222222-2222-2222-2222-222222222222',
      );
      expect(asMap(result)['status'], 'matched');
      expect(asMap(asMap(result)['identification'])['method'], 'manual');
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/tracks/:uid/scrape',
          params: <String, String>{'uid': 't-3'},
          body: <String, Object?>{'recordingId': 'not-a-mbid'},
        ),
        _status(400),
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/tracks/:uid/scrape',
          params: <String, String>{'uid': 'nope'},
        ),
        _status(404),
      );
      readonly = true;
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/tracks/:uid/scrape',
          params: <String, String>{'uid': 't-1'},
        ),
        throwsA(isA<StorageReadonlyException>()),
      );
    });

    test('专辑 DLsite 资料：认得出编号回资料；认不出 400、不存在 404、请求失败 409', () async {
      final Map<String, Object?> hit = asMap(
        await call(
          'POST',
          '$kMusicCtlRoot/albums/:uid/dlsite',
          params: <String, String>{'uid': 'al-1'},
        ),
      );
      expect(hit['uid'], 'al-1');
      expect(hit['workId'], 'RJ01109339');
      expect(hit['status'], 'matched');
      expect(hit['circle'], 'チームランドセル');
      expect(hit['voiceActors'], <String>['耳恋なか']);
      expect(hit['tags'], <String>['癒し']);
      expect(hit['ratingCount'], 12);
      expect(hit['ageCategory'], 'general');
      expect(
        hit['pageUrl'],
        'https://www.dlsite.com/maniax/work/=/product_id/RJ01109339.html',
      );
      Future<Object?> post(String uid) => call(
        'POST',
        '$kMusicCtlRoot/albums/:uid/dlsite',
        params: <String, String>{'uid': uid},
      );
      await expectLater(() => post('al-2'), _status(400));
      await expectLater(() => post('nope'), _status(404));
      scraper.dlsiteFails = true;
      await expectLater(() => post('al-1'), _status(409));
    });

    test('整库识别后台跑：重复启动 409、进度可查、取消后停在 cancelled', () async {
      final Object? started = await call('POST', '$kMusicCtlRoot/scrape');
      final String taskId = asMap(started)['taskId']! as String;
      expect(asMap(started)['status'], 'running');
      expect(() => call('POST', '$kMusicCtlRoot/scrape'), _status(409));
      final Object? status = await call('GET', '$kMusicCtlRoot/scrape');
      expect(asMap(status)['id'], taskId);
      expect(asMap(status)['total'], 3);
      await call('POST', '$kMusicCtlRoot/scrape/cancel');
      scraper.gate.complete();
      await pumpEventQueue();
      final Object? done = await call('GET', '$kMusicCtlRoot/scrape');
      expect(asMap(done)['status'], 'cancelled');
      expect(asMap(done)['active'], isFalse);
      expect(asMap(asMap(done)['report'])['matched'], 0);
      expect(() => call('POST', '$kMusicCtlRoot/scrape/cancel'), _status(404));
    });

    test('整库识别跑完 = done，报告带回', () async {
      scraper.gate.complete();
      await call('POST', '$kMusicCtlRoot/scrape');
      await pumpEventQueue();
      final Object? done = await call('GET', '$kMusicCtlRoot/scrape');
      expect(asMap(done)['status'], 'done');
      expect(asMap(asMap(done)['report'])['matched'], 3);
      expect(asMap(done)['finishedAt'], 4242);
    });
  });

  group('扫描根', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fushi_music_ctl_');
    });

    tearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });

    test('添加 → 列出 → 重复添加不新建 → 移除（曲目软删）', () async {
      final Object? added = await call(
        'POST',
        '$kMusicCtlRoot/sources',
        body: <String, Object?>{'path': dir.path},
      );
      expect(asMap(added)['added'], isTrue);
      final int id = asMap(added)['id']! as int;
      final Object? listed = await call('GET', '$kMusicCtlRoot/sources');
      expect(asMap(listOf(listed, 'sources').single)['id'], id);
      final Object? again = await call(
        'POST',
        '$kMusicCtlRoot/sources',
        body: <String, Object?>{'path': dir.path},
      );
      expect(asMap(again)['added'], isFalse);

      // 这个根下有一首曲目：移除时随根软删。
      await db.customStatement(
        "UPDATE music_tracks SET source_id = $id WHERE track_uid = 't-4'",
      );
      expect(
        () => call(
          'DELETE',
          '$kMusicCtlRoot/sources/:id',
          params: <String, String>{'id': '$id'},
        ),
        _status(400),
      );
      final Object? removed = await call(
        'DELETE',
        '$kMusicCtlRoot/sources/:id',
        params: <String, String>{'id': '$id'},
        body: <String, Object?>{'confirm': true},
      );
      expect(asMap(removed)['tracksRemoved'], 1);
      expect(removedSources, <int>[id]);
      expect((await db.getMusicTrack('t-4'))!.deletedAt, 4242);
      expect(
        () => call(
          'DELETE',
          '$kMusicCtlRoot/sources/:id',
          params: <String, String>{'id': '$id'},
          body: <String, Object?>{'confirm': true},
        ),
        _status(404),
      );
    });

    test('非音乐来源不认；相对路径 400、不存在的目录 404', () async {
      final int videoId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'v',
          mediaKind: 'video',
          createdAt: 1,
          rootPath: dir.path,
        ),
      );
      expect(
        () => call(
          'DELETE',
          '$kMusicCtlRoot/sources/:id',
          params: <String, String>{'id': '$videoId'},
          body: <String, Object?>{'confirm': true},
        ),
        _status(404),
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/sources',
          body: <String, Object?>{'path': 'relative/dir'},
        ),
        _status(400),
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/sources',
          body: <String, Object?>{
            'path': '${dir.path}${Platform.pathSeparator}nope',
          },
        ),
        _status(404),
      );
    });

    test('重新扫描：只扫音乐来源，指定不存在的根 404', () async {
      final Object? added = await call(
        'POST',
        '$kMusicCtlRoot/sources',
        body: <String, Object?>{'path': dir.path},
      );
      final Object? scanned = await call('POST', '$kMusicCtlRoot/scan');
      expect(
        asMap(listOf(scanned, 'results').single)['id'],
        asMap(added)['id'],
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/scan',
          body: <String, Object?>{'source': 999},
        ),
        _status(404),
      );
    });
  });

  group('播放遥控', () {
    test('没有队列：status inactive，续播 / 暂停 409', () async {
      final Object? status = await call('GET', '$kMusicCtlRoot/player');
      expect(asMap(status)['active'], isFalse);
      expect(() => call('POST', '$kMusicCtlRoot/player/play'), _status(409));
      expect(() => call('POST', '$kMusicCtlRoot/player/pause'), _status(409));
    });

    test('放专辑 = 专辑语境、按轨号排；暂停 / 续播 / 下一首 / 上一首 / 跳转', () async {
      final Object? playing = await call(
        'POST',
        '$kMusicCtlRoot/player/play',
        body: <String, Object?>{'album': 'al-1'},
      );
      expect(player.lastContext, MusicQueueContext.album);
      expect(asMap(playing)['queue'], <String>['t-1', 't-2']);
      expect(asMap(asMap(playing)['track'])['uid'], 't-1');
      expect(asMap(playing)['playing'], isTrue);

      final Object? paused = await call('POST', '$kMusicCtlRoot/player/pause');
      expect(asMap(paused)['playing'], isFalse);
      await call('POST', '$kMusicCtlRoot/player/play');
      expect(player.playing, isTrue);

      final Object? next = await call('POST', '$kMusicCtlRoot/player/next');
      expect(asMap(next)['index'], 1);
      final Object? prev = await call('POST', '$kMusicCtlRoot/player/previous');
      expect(asMap(prev)['index'], 0);
      final Object? jumped = await call(
        'POST',
        '$kMusicCtlRoot/player/jump',
        body: <String, Object?>{'index': 1},
      );
      expect(asMap(asMap(jumped)['track'])['uid'], 't-2');
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/player/jump',
          body: <String, Object?>{'index': 5},
        ),
        _status(400),
      );
    });

    test('按曲目放：顺序照给出的、index 起播；参数冲突 / 不存在 / 越界', () async {
      final Object? playing = await call(
        'POST',
        '$kMusicCtlRoot/player/play',
        body: <String, Object?>{
          'tracks': <String>['t-3', 't-1'],
          'index': 1,
          'shuffle': true,
        },
      );
      expect(asMap(playing)['queue'], <String>['t-3', 't-1']);
      expect(asMap(playing)['index'], 1);
      expect(player.lastContext, MusicQueueContext.mixed);
      expect(player.lastShuffle, isTrue);
      expect(player.lastStartIndex, 1);
      // BUG-5591：随机且不给 index = 不指定起点，交给引擎整队随机（不再默认 0）。
      await call(
        'POST',
        '$kMusicCtlRoot/player/play',
        body: <String, Object?>{'album': 'al-1', 'shuffle': true},
      );
      expect(player.lastShuffle, isTrue);
      expect(player.lastStartIndex, isNull);
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/player/play',
          body: <String, Object?>{
            'album': 'al-1',
            'tracks': <String>['t-1'],
          },
        ),
        _status(400),
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/player/play',
          body: <String, Object?>{
            'tracks': <String>['nope'],
          },
        ),
        _status(404),
      );
      expect(
        () => call(
          'POST',
          '$kMusicCtlRoot/player/play',
          body: <String, Object?>{'album': 'al-1', 'index': 9},
        ),
        _status(400),
      );
    });

    test('BUG-7099 队列里的插件与 YouTube 远程曲目在 player 状态中可见', () async {
      final String pluginUid = musicPluginTrackUid('moe.fushi.netease', 'p1');
      await player.playQueue(<MusicPlayItem>[
        MusicPlayItem(
          trackUid: pluginUid,
          path: musicPluginTrackPath('moe.fushi.netease', 'p1'),
          title: 'Plugin Track',
        ),
        MusicPlayItem(
          trackUid: 'yt-1',
          path: youtubeMusicTrackPath('dQw4w9WgXcQ'),
          title: 'YT Track',
        ),
      ]);
      final Map<String, Object?> status = asMap(
        await call('GET', '$kMusicCtlRoot/player'),
      );
      expect(status['active'], isTrue);
      expect(status['queue'], <String>[pluginUid, 'yt-1']);
    });
  });
}
