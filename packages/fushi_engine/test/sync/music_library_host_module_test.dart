/// 互联共享音乐库 host 模块（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §4）：对真实
/// [FushiSyncServer] + 内存库跑路由、统一流票、写回。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/host/engine_music_library_host.dart';
import 'package:fushi_engine/media/music/host/music_stream_materializer.dart';
import 'package:fushi_engine/media/music/metadata/music_video_match.dart'
    show MusicVideoKind;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show musicHostCoverRefOf;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/remote_music_dto.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/music_library_host_module.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

const String _token = 'music-host-token';

String _basic(String password) =>
    'Basic ${base64Encode(utf8.encode('hibiki:$password'))}';

typedef _Res = ({int status, List<int> bytes, String body});

Future<_Res> _send(
  FushiSyncServer server,
  String method,
  String pathAndQuery, {
  bool auth = true,
  Object? json,
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:${server.port}$pathAndQuery'),
    );
    if (auth) req.headers.set('authorization', _basic(_token));
    headers.forEach(req.headers.set);
    if (json != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(json));
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = <int>[
      for (final List<int> c in await res.toList()) ...c,
    ];
    return (
      status: res.statusCode,
      bytes: bytes,
      body: utf8.decode(bytes, allowMalformed: true),
    );
  } finally {
    client.close(force: true);
  }
}

Map<String, Object?> _obj(_Res r) => jsonDecode(r.body) as Map<String, Object?>;

List<Map<String, Object?>> _items(_Res r) => <Map<String, Object?>>[
  for (final Object? e in _obj(r)['items']! as List<Object?>)
    e! as Map<String, Object?>,
];

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late FushiSyncServer server;
  late File song1;
  late File song2;
  late File mv;
  late File cover;
  late int mvId;

  Future<void> track(
    String uid, {
    required String path,
    String? albumUid,
    int? trackNo,
    int? sourceId,
    int? cueStart,
    bool embeddedCover = false,
  }) => db
      .into(db.musicTracks)
      .insert(
        MusicTracksCompanion.insert(
          trackUid: uid,
          path: rootRegistry.toStored(path),
          title: 'Title $uid',
          albumUid: Value<String?>(albumUid),
          trackNo: Value<int?>(trackNo),
          sourceId: Value<int?>(sourceId),
          cueStartMs: Value<int?>(cueStart),
          durationMs: const Value<int?>(180000),
          codec: const Value<String?>('flac'),
          hasEmbeddedCover: Value<bool>(embeddedCover),
          artistCredit: const Value<String?>('Aimer'),
          fileMtimeAt: 1,
          fileSize: 1000,
          addedAt: 1,
        ),
      );

  Future<void> album(String uid, String title) => db
      .into(db.musicAlbums)
      .insert(
        MusicAlbumsCompanion.insert(
          albumUid: uid,
          title: title,
          addedAt: 1,
          updatedAt: 1,
        ),
      );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('music_host_module_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    song1 = File('${tmp.path}/a/01 Song.flac')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.generate(4000, (int i) => i % 251));
    song2 = File('${tmp.path}/a/02 Other.flac')
      ..writeAsBytesSync(List<int>.filled(500, 7));
    File('${tmp.path}/a/02 Other.lrc').writeAsStringSync('[00:01.00]hello');
    mv = File('${tmp.path}/mv/BDMV/STREAM/00001.m2ts')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(3000, 9));
    cover = File('${tmp.path}/a/cover.jpg')
      ..writeAsBytesSync(<int>[0xff, 0xd8, 0xff, 1, 2, 3]);
    await db
        .into(db.musicAlbums)
        .insert(
          MusicAlbumsCompanion.insert(
            albumUid: 'alb1',
            title: 'First Album',
            albumArtistCredit: const Value<String?>('Aimer'),
            coverPath: Value<StoredPath?>(
              rootRegistry.toStoredNullable(cover.path),
            ),
            addedAt: 1,
            updatedAt: 5,
          ),
        );
    await db
        .into(db.musicAlbums)
        .insert(
          MusicAlbumsCompanion.insert(
            albumUid: 'alb2',
            title: 'Second Album',
            addedAt: 1,
            updatedAt: 9,
          ),
        );
    await track('t2', path: song2.path, albumUid: 'alb1', trackNo: 2);
    await track('t1', path: song1.path, albumUid: 'alb1', trackNo: 1);
    await track('cd', path: 'cdda://E:', albumUid: 'alb2', trackNo: 1);
    await track(
      'net',
      path: 'sftp://nas/music/x.flac',
      albumUid: 'alb2',
      trackNo: 2,
      sourceId: 3,
    );
    await db
        .into(db.musicLyrics)
        .insert(
          MusicLyricsCompanion.insert(
            trackUid: 't1',
            source: 'embedded',
            format: 'lrc',
            raw: Uint8List.fromList(utf8.encode('[00:00.50]emb')),
            updatedAt: 100,
          ),
        );
    await db.upsertMusicVideo(
      MusicVideosCompanion.insert(
        trackUid: 't1',
        kind: MusicVideoKind.local,
        ref: mv.path,
        offsetMs: const Value<int>(1200),
        updatedAt: 10,
      ),
    );
    await db.upsertMusicVideo(
      MusicVideosCompanion.insert(
        trackUid: 't1',
        kind: MusicVideoKind.youtube,
        ref: 'https://www.youtube.com/watch?v=abc',
        updatedAt: 10,
      ),
    );
    await db.upsertMusicVideo(
      MusicVideosCompanion.insert(
        trackUid: 't2',
        kind: MusicVideoKind.local,
        ref: '${tmp.path}/missing.mkv',
        updatedAt: 10,
      ),
    );
    mvId = (await db.listMusicVideos(
      't1',
    )).firstWhere((MusicVideoRow r) => r.kind == MusicVideoKind.local).id;
    server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: _token,
      musicLibrary: EngineMusicLibraryHost(
        database: () => db,
        cddaSupported: false,
      ),
    );
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('远程口令只交给 TLS 已配对本人设备，独立只读会话绑定凭据、期限与口令代次', () async {
    final _MusicAuthority authority = _MusicAuthority();
    int checks = 0;
    DateTime now = DateTime.utc(2026);
    await db.setMediaLockCredential('test-v1', at: 1);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'alb1', true);
    final EngineMusicLibraryHost host = EngineMusicLibraryHost(
      database: () => db,
      verifyPasscode: (String code) async {
        checks++;
        return code == 'test-only';
      },
    );
    final MusicLibraryHostModule module = MusicLibraryHostModule(
      host,
      usesTls: () => authority.tlsEnabled,
      isOwner: (String peer) async => peer == 'owner' || peer == 'second',
      now: () => now,
    );
    final InterconnectModuleTable table = InterconnectModuleTable(
      <InterconnectHostModule>[module],
    );
    Future<shelf.Response> call(
      String method,
      String path, {
      String? peer = 'owner',
      String? ticket,
      String code = 'test-only',
    }) async {
      final String url = '/api/library/music/$path';
      return (await table.serve(
        shelf.Request(
          method,
          Uri.parse('https://host$url'),
          headers: <String, String>{
            'x-peer': ?peer,
            MusicLibraryHostModule.ticketHeader: ?ticket,
          },
          body: method == 'POST'
              ? jsonEncode(<String, String>{'passcode': code})
              : null,
        ),
        url,
        authority,
      ))!;
    }

    expect((await call('POST', 'unlock')).statusCode, 403);
    authority.tlsEnabled = true;
    for (final String? peer in <String?>[null, 'legacy', 'guest']) {
      expect((await call('POST', 'unlock', peer: peer)).statusCode, 403);
    }
    expect((await call('GET', 'unlock')).statusCode, 204);
    expect(checks, 0);
    expect((await call('POST', 'unlock', code: 'wrong')).statusCode, 403);
    Future<String> unlock() async {
      final shelf.Response response = await call('POST', 'unlock');
      expect(response.statusCode, 200);
      return (jsonDecode(await response.readAsString())
              as Map<String, dynamic>)['ticket']
          as String;
    }

    final String ticket = await unlock();
    expect(await host.track('t1'), isNull);
    expect((await call('GET', 'tracks/t1', ticket: ticket)).statusCode, 200);
    expect(
      (await call(
        'GET',
        'tracks/t1',
        ticket: ticket,
        peer: 'second',
      )).statusCode,
      403,
    );
    expect((await call('POST', 'playlists', ticket: ticket)).statusCode, 403);
    // 同名同目录的另一版会借上锁这版的盘面图：读票能借，没读票的不能跟着拿到（BUG-7025）。
    File('${tmp.path}/a/disc.jpg').writeAsBytesSync(<int>[0xff, 0xd8, 0xff, 4]);
    await album('alb3', 'First Album');
    await track('t3', path: '${tmp.path}/b/01.flac', albumUid: 'alb3');
    const String shared = 'discs/alb3/art';
    expect((await call('GET', 'discs', ticket: ticket)).statusCode, 200);
    expect((await call('GET', shared, ticket: ticket)).statusCode, 200);
    expect((await call('GET', shared)).statusCode, 404);
    expect((await call('GET', 'discs/alb1/art')).statusCode, 404);
    final LibraryMediaResolver resolve = module.sessionResolver(
      ticket,
      await authority.authenticate(
        shelf.Request(
          'GET',
          Uri.parse('https://host/'),
          headers: const <String, String>{'x-peer': 'owner'},
        ),
      ),
      LibraryMediaStreamKind.musicTrack,
    );
    const LibraryMediaRequest req = (id: 't1', options: <String, Object?>{});
    expect(await resolve(req), isA<LibraryMediaFile>());
    expect((await call('POST', 'relock', ticket: ticket)).statusCode, 204);
    await expectLater(resolve(req), throwsA(isA<LibraryMediaUnavailable>()));
    final String next = await unlock();
    now = now.add(const Duration(hours: 1));
    expect((await call('GET', 'tracks/t1', ticket: next)).statusCode, 403);
    final String last = await unlock();
    await db.setMediaLockCredential('test-v2', at: 2);
    expect((await call('GET', 'tracks/t1', ticket: last)).statusCode, 403);
  });

  group('读票到期后把正在听的合集播完（拍板台 design-music-private-playback）', () {
    late _MusicAuthority authority;
    late MusicLibraryHostModule module;
    late InterconnectModuleTable table;
    late DateTime now;
    late Set<String> owners;

    setUp(() async {
      authority = _MusicAuthority()..tlsEnabled = true;
      now = DateTime.utc(2026);
      owners = <String>{'owner', 'second'};
      await db.setMediaLockCredential('test-v1', at: 1);
      await db.setMediaLocked(TagHostKind.musicAlbum, 'alb1', true);
      await db.setMediaLocked(TagHostKind.musicAlbum, 'alb2', true);
      module = MusicLibraryHostModule(
        EngineMusicLibraryHost(
          database: () => db,
          verifyPasscode: (String code) async => code == 'test-only',
        ),
        usesTls: () => authority.tlsEnabled,
        isOwner: (String peer) async => owners.contains(peer),
        now: () => now,
      );
      table = InterconnectModuleTable(<InterconnectHostModule>[module]);
    });

    Future<shelf.Response> call(
      String method,
      String path, {
      String peer = 'owner',
      String? ticket,
      Map<String, String>? body,
    }) async {
      final String url = '/api/library/music/$path';
      return (await table.serve(
        shelf.Request(
          method,
          Uri.parse('https://host$url'),
          headers: <String, String>{
            'x-peer': peer,
            MusicLibraryHostModule.ticketHeader: ?ticket,
          },
          body: body == null ? null : jsonEncode(body),
        ),
        url,
        authority,
      ))!;
    }

    Future<Map<String, dynamic>> object(shelf.Response r) async {
      expect(r.statusCode, 200);
      return jsonDecode(await r.readAsString()) as Map<String, dynamic>;
    }

    Future<String> unlock() async =>
        (await object(
              await call(
                'POST',
                'unlock',
                body: const <String, String>{'passcode': 'test-only'},
              ),
            ))['ticket']
            as String;

    Future<Map<String, dynamic>> hold(
      String read, {
      String peer = 'owner',
    }) async => object(
      await call(
        'POST',
        'playback',
        peer: peer,
        ticket: read,
        body: const <String, String>{'trackId': 't1', 'albumId': 'alb1'},
      ),
    );

    Future<LibraryMediaResolver> stream(
      String ticket, {
      String peer = 'owner',
    }) async => module.sessionResolver(
      ticket,
      await authority.authenticate(
        shelf.Request(
          'GET',
          Uri.parse('https://host/'),
          headers: <String, String>{'x-peer': peer},
        ),
      ),
      LibraryMediaStreamKind.musicTrack,
    );
    LibraryMediaRequest req(String id) =>
        (id: id, options: const <String, Object?>{});
    final Matcher refused = throwsA(isA<LibraryMediaUnavailable>());

    test('长曲跨期不断、能切到同合集的下一首；整库与别的专辑照常藏起来', () async {
      final String read = await unlock();
      final Map<String, dynamic> held = await hold(read);
      final String ticket = held['ticket'] as String;
      expect(held['trackIds'], unorderedEquals(<String>['t1', 't2']));
      // 起播时凭读票签的那张流。
      final LibraryMediaResolver playing = await stream(read);
      expect(await playing(req('t1')), isA<LibraryMediaFile>());

      for (int i = 0; i < 4; i++) {
        now = now.add(const Duration(minutes: 20));
        expect((await call('PUT', 'playback', ticket: ticket)).statusCode, 204);
      }
      expect(await playing(req('t1')), isA<LibraryMediaFile>());
      expect(await (await stream(ticket))(req('t2')), isA<LibraryMediaFile>());
      expect((await call('GET', 'tracks/t2', ticket: ticket)).statusCode, 200);
      for (final String path in <String>[
        'albums',
        'tracks',
        'search',
        'albums/alb1/tracks',
        'tracks/cd',
        'covers/a:alb2',
      ]) {
        expect(
          (await call('GET', path, ticket: ticket)).statusCode,
          403,
          reason: path,
        );
      }
      expect((await call('GET', 'albums', ticket: read)).statusCode, 403);
      await expectLater(playing(req('cd')), refused);
      await expectLater((await stream(ticket))(req('cd')), refused);
    });

    test('只能在读票有效时由 host 定，client 点不出合集外的曲目', () async {
      final String read = await unlock();
      expect(
        (await call(
          'POST',
          'playback',
          ticket: read,
          body: const <String, String>{'trackId': 'cd', 'albumId': 'alb1'},
        )).statusCode,
        404,
      );
      // 没说合集 = 只有这一首。
      final Map<String, dynamic> one = await object(
        await call(
          'POST',
          'playback',
          ticket: read,
          body: const <String, String>{'trackId': 't1'},
        ),
      );
      expect(one['trackIds'], <String>['t1']);
      now = now.add(const Duration(minutes: 31));
      for (final String ticket in <String>[read, one['ticket'] as String]) {
        expect(
          (await call(
            'POST',
            'playback',
            ticket: ticket,
            body: const <String, String>{'trackId': 't1', 'albumId': 'alb1'},
          )).statusCode,
          403,
        );
      }
    });

    test('停 30 分钟、播完、手动上锁、撤权、换口令、换设备都用不了', () async {
      Future<String> held() async =>
          (await hold(await unlock()))['ticket'] as String;
      Future<void> dead(String ticket, {String peer = 'owner'}) async {
        expect(
          (await call(
            'GET',
            'tracks/t1',
            ticket: ticket,
            peer: peer,
          )).statusCode,
          403,
        );
        await expectLater(
          (await stream(ticket, peer: peer))(req('t1')),
          refused,
        );
      }

      final String idle = await held();
      now = now.add(const Duration(minutes: 30));
      await dead(idle);

      final String done = await held();
      expect((await call('DELETE', 'playback', ticket: done)).statusCode, 204);
      await dead(done);

      final String read = await unlock();
      final String locked = (await hold(read))['ticket'] as String;
      expect((await call('POST', 'relock', ticket: read)).statusCode, 204);
      await dead(locked);

      final String other = await held();
      await dead(other, peer: 'second');
      expect((await call('GET', 'tracks/t1', ticket: other)).statusCode, 200);

      owners.remove('owner');
      await dead(other);
      owners.add('owner');
      await dead(other);

      final String changed = await held();
      await db.setMediaLockCredential('test-v2', at: 2);
      await dead(changed);
    });

    test('一台设备同一时刻只留一个合集', () async {
      final String read = await unlock();
      final String first = (await hold(read))['ticket'] as String;
      await object(
        await call(
          'POST',
          'playback',
          ticket: read,
          body: const <String, String>{'trackId': 'cd', 'albumId': 'alb2'},
        ),
      );
      expect((await call('PUT', 'playback', ticket: first)).statusCode, 403);
    });
  });

  test('私密来源保护散曲、混合专辑和仅来自该来源的艺人', () async {
    final EngineMusicLibraryHost host = EngineMusicLibraryHost(
      database: () => db,
    );
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Library',
        mediaKind: SourceLibraryKind.music.dbValue,
        rootPath: tmp.path,
        createdAt: 1,
      ),
    );
    await track('single', path: song1.path, sourceId: sourceId);
    await track(
      'mixed',
      path: song2.path,
      albumUid: 'alb1',
      sourceId: sourceId,
    );
    await db
        .into(db.musicArtists)
        .insert(
          MusicArtistsCompanion.insert(
            artistUid: 'credit',
            name: 'Credit',
            addedAt: 1,
          ),
        );
    await db
        .into(db.musicTrackCredits)
        .insert(
          MusicTrackCreditsCompanion.insert(
            trackUid: 'single',
            artistUid: 'credit',
            role: 'artist',
            creditName: 'Credit',
          ),
        );
    expect((await host.listArtists()).items.single.id, 'credit');
    await db.updateMediaSourcePrivate(sourceId, true);
    expect((await host.listArtists()).items, isEmpty);
    expect((await host.search('Credit')).artists, isEmpty);
    expect((await host.listAlbums()).items.single.id, 'alb2');
    expect(await host.track('single'), isNull);
    expect(await host.cover('a:alb1'), isNull);
    expect(await host.track('t1'), isNull);
    expect(await host.track('cd'), isNotNull);
  });

  test('共享端拒绝私密与上锁专辑、派生歌单、旧票取流与写回', () async {
    final EngineMusicLibraryHost host = EngineMusicLibraryHost(
      database: () => db,
    );
    final MusicPlaylistRow pl = await db.createMusicPlaylist(
      'Mix',
      at: 1,
      trackUids: <String>['t1', 'cd'],
    );
    final _Res issued = await _send(
      server,
      'POST',
      kLibraryMediaStreamUrlPath,
      json: <String, Object?>{'kind': 'musicTrack', 'id': 't1'},
    );
    final Uri url = Uri.parse(_obj(issued)['url']! as String);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'alb1', true);
    expect((await host.listAlbums()).items.single.id, 'alb2');
    expect((await host.search('Title t')).tracks, isEmpty);
    expect((await host.listPlaylists()).items, isEmpty);
    expect(await host.playlistTracks(pl.playlistUid), isEmpty);
    expect(await host.albumTracks('alb1'), isEmpty);
    expect(await host.track('t1'), isNull);
    expect(await host.lyrics('t1'), isNull);
    expect(await host.videos('t1'), isEmpty);
    expect(await host.videoFile('$mvId'), isNull);
    expect(await host.cover('t:t1'), isNull);
    expect(await host.cover('a:alb1'), isNull);
    expect(await host.unbindVideo('t1', mvId), isFalse);
    expect(
      await host.setVideoOffset(mvId, offsetMs: 10, updatedAt: 100),
      isNull,
    );
    expect(
      (await _send(
        server,
        'GET',
        '${url.path}?${url.query}',
        auth: false,
      )).status,
      404,
    );
    await db.setMediaPrivate(TagHostKind.musicAlbum, 'alb2', true);
    expect((await host.listAlbums()).items, isEmpty);
    expect(await host.track('cd'), isNull);
  });

  test('歌单按本机选的排序列给对端（反馈 E6JyQQf6Qy），列表与搜索同一次序', () async {
    final EngineMusicLibraryHost host = EngineMusicLibraryHost(
      database: () => db,
    );
    final List<String> uids = <String>[
      for (final String name in <String>['Mix A', 'Mix B', 'Mix C'])
        (await db.createMusicPlaylist(
          name,
          at: 1,
          trackUids: <String>['t1'],
        )).playlistUid,
    ];
    await db.reorderMusicPlaylists(<String>[uids[2], uids[0], uids[1]], at: 2);
    Future<List<String>> listed() async => <String>[
      for (final RemoteMusicPlaylist p in (await host.listPlaylists()).items)
        p.title,
    ];
    expect(await listed(), <String>['Mix A', 'Mix B', 'Mix C']);
    await db.setPref(
      kMusicPlaylistSortPrefName,
      kMusicPlaylistSortPref.encode(MusicPlaylistSort.manual.wire)!,
    );
    const List<String> manual = <String>['Mix C', 'Mix A', 'Mix B'];
    expect(await listed(), manual);
    expect(<String>[
      for (final RemoteMusicPlaylist p in (await host.search('Mix')).playlists)
        p.title,
    ], manual);
  });

  test('能力位：music 对象，带回写种类', () async {
    final Map<String, Object?> caps = _obj(
      await _send(server, 'GET', '/api/capabilities'),
    );
    expect(caps['music'], <String, Object?>{
      'v': 1,
      'lyrics': true,
      'videos': true,
      'writeback': RemoteMusicWriteback.all,
      'transcode': true,
      'relay': true,
      'discs': true,
      'videoMatch': false,
    });
  });

  test('专辑分页、曲目按轨号、放不了的标原因', () async {
    final _Res page = await _send(
      server,
      'GET',
      '/api/library/music/albums?limit=1',
    );
    expect(_obj(page)['nextOffset'], 1);
    expect(_obj(page)['total'], 2);
    expect(_items(page).single['id'], 'alb1');
    expect(_items(page).single['trackCount'], 2);
    expect(_items(page).single['coverRef'], 'a:alb1');

    final List<Map<String, Object?>> tracks = _items(
      await _send(server, 'GET', '/api/library/music/albums/alb1/tracks'),
    );
    expect(tracks.map((Map<String, Object?> t) => t['id']), <String>[
      't1',
      't2',
    ]);
    expect(tracks.first['peerPlayable'], true);
    expect(tracks.first['hasVideos'], true);

    final List<Map<String, Object?>> other = _items(
      await _send(server, 'GET', '/api/library/music/albums/alb2/tracks'),
    );
    expect(
      <Object?>[
        for (final Map<String, Object?> t in other) t['unplayableReason'],
      ],
      <String>[RemoteMusicUnplayable.cdda, RemoteMusicUnplayable.networkSource],
    );
  });

  test('整库曲目分页：受保护的不给，带署名艺人 id', () async {
    await db
        .into(db.musicArtists)
        .insert(
          MusicArtistsCompanion.insert(
            artistUid: 'ar1',
            name: 'Aimer',
            addedAt: 1,
          ),
        );
    await db
        .into(db.musicTrackCredits)
        .insert(
          MusicTrackCreditsCompanion.insert(
            trackUid: 't1',
            artistUid: 'ar1',
            role: 'artist',
            creditName: 'Aimer',
          ),
        );
    const String path = '/api/library/music/tracks';
    final _Res first = await _send(server, 'GET', '$path?limit=3');
    expect(first.status, 200);
    expect(_obj(first)['total'], 4);
    expect(_obj(first)['nextOffset'], 3);
    expect(_items(first).map((Map<String, Object?> t) => t['id']), <String>[
      't1',
      't2',
      'cd',
    ]);
    expect(_items(first).first['artistIds'], <String>['ar1']);
    expect(_items(first).first['album'], 'First Album');
    final _Res rest = await _send(server, 'GET', '$path?limit=3&offset=3');
    expect(_items(rest).single['id'], 'net');
    expect(_obj(rest)['nextOffset'], isNull);

    await db.setMediaLocked(TagHostKind.musicAlbum, 'alb1', true);
    expect(
      _items(
        await _send(server, 'GET', path),
      ).map((Map<String, Object?> t) => t['id']),
      <String>['cd', 'net'],
    );
  });

  test('歌单：跳过 host 曲库以外的条目，带条目 id；写回新建 / 加 / 删 / 挪 / 改名 / 删除', () async {
    final MusicPlaylistRow pl = await db.createMusicPlaylist(
      'Mix',
      at: 1,
      trackUids: <String>['t1', 'srv-remote-uid', 't2'],
    );
    Future<List<Map<String, Object?>>> list() async => _items(
      await _send(
        server,
        'GET',
        '/api/library/music/playlists/${pl.playlistUid}/tracks',
      ),
    );
    final List<Map<String, Object?>> first = await list();
    expect(first.map((Map<String, Object?> t) => t['id']), <String>[
      't1',
      't2',
    ]);
    expect(first.first['playlistEntryId'], isNotNull);

    expect(
      (await _send(
        server,
        'POST',
        '/api/library/music/playlists/${pl.playlistUid}/tracks',
        json: <String, Object?>{
          'trackIds': <String>['t1', 'not-in-host'],
        },
      )).status,
      204,
    );
    List<Map<String, Object?>> now = await list();
    expect(now.map((Map<String, Object?> t) => t['id']), <String>[
      't1',
      't2',
      't1',
    ]);
    expect(
      (await _send(
        server,
        'PUT',
        '/api/library/music/playlists/${pl.playlistUid}/entries/'
            '${now.last['playlistEntryId']}/position',
        json: <String, Object?>{'index': 0},
      )).status,
      204,
    );
    expect(
      (await _send(
        server,
        'POST',
        '/api/library/music/playlists/${pl.playlistUid}/entries/remove',
        json: <String, Object?>{
          'entryIds': <String>['${first.first['playlistEntryId']}'],
        },
      )).status,
      204,
    );
    now = await list();
    expect(now.map((Map<String, Object?> t) => t['id']), <String>['t1', 't2']);

    expect(
      (await _send(
        server,
        'PUT',
        '/api/library/music/playlists/${pl.playlistUid}',
        json: <String, Object?>{'name': 'Renamed'},
      )).status,
      204,
    );
    expect((await db.getMusicPlaylist(pl.playlistUid))!.name, 'Renamed');

    final _Res created = await _send(
      server,
      'POST',
      '/api/library/music/playlists',
      json: <String, Object?>{
        'name': 'New',
        'trackIds': <String>['t2'],
      },
    );
    expect(_obj(created)['trackCount'], 1);
    expect(
      (await _send(
        server,
        'DELETE',
        '/api/library/music/playlists/${_obj(created)['id']}',
      )).status,
      204,
    );
    expect(await db.getMusicPlaylist(_obj(created)['id']! as String), isNull);
  });

  test('智能歌单不能加歌（409）', () async {
    await db
        .into(db.musicPlaylists)
        .insert(
          MusicPlaylistsCompanion.insert(
            playlistUid: 'smart',
            name: 'Smart',
            rulesJson: const Value<String?>('{}'),
            createdAt: 1,
            updatedAt: 1,
          ),
        );
    expect(
      (await _send(
        server,
        'POST',
        '/api/library/music/playlists/smart/tracks',
        json: <String, Object?>{
          'trackIds': <String>['t1'],
        },
      )).status,
      409,
    );
  });

  test('搜索与单曲', () async {
    final Map<String, Object?> r = _obj(
      await _send(server, 'GET', '/api/library/music/search?q=first'),
    );
    expect((r['albums']! as List<Object?>).length, 1);
    final Map<String, Object?> t = _obj(
      await _send(server, 'GET', '/api/library/music/tracks/t2'),
    );
    expect(t['album'], 'First Album');
    expect(
      (await _send(server, 'GET', '/api/library/music/tracks/nope')).status,
      404,
    );
  });

  test('歌词：库里的行优先；没有时现读 sidecar；都没有 204', () async {
    final RemoteMusicLyrics emb = RemoteMusicLyrics.fromJson(
      _obj(await _send(server, 'GET', '/api/library/music/tracks/t1/lyrics')),
    )!;
    expect(emb.source, 'embedded');
    expect(utf8.decode(emb.raw), '[00:00.50]emb');
    final RemoteMusicLyrics side = RemoteMusicLyrics.fromJson(
      _obj(await _send(server, 'GET', '/api/library/music/tracks/t2/lyrics')),
    )!;
    expect(side.source, 'sidecar');
    expect(side.format, 'lrc');
    expect(
      (await _send(
        server,
        'GET',
        '/api/library/music/tracks/net/lyrics',
      )).status,
      204,
    );
  });

  test('歌词写回：偏移按 updatedAt LWW，换来源写成手动指定', () async {
    Future<int> put(int offset, int at) async =>
        _obj(
              await _send(
                server,
                'PUT',
                '/api/library/music/tracks/t1/lyrics/offset',
                json: <String, Object?>{
                  'source': 'embedded',
                  'offsetMs': offset,
                  'updatedAt': at,
                },
              ),
            )['offsetMs']!
            as int;
    expect(await put(300, 200), 300);
    expect(await put(-500, 150), 300, reason: '旧写入不生效');
    expect(
      (await _send(
        server,
        'PUT',
        '/api/library/music/tracks/t1/lyrics',
        json: <String, Object?>{
          'format': 'ttml',
          'raw': base64Encode(utf8.encode('<tt/>')),
          'offsetMs': 40,
        },
      )).status,
      204,
    );
    final RemoteMusicLyrics now = RemoteMusicLyrics.fromJson(
      _obj(await _send(server, 'GET', '/api/library/music/tracks/t1/lyrics')),
    )!;
    expect(now.source, 'user');
    expect(now.isUserEdited, isTrue);
    expect(now.offsetMs, 40);
  });

  test('统一流票：曲目 Range 取流；放不了的拒签；MV 绑定与流；偏移写回', () async {
    final _Res issued = await _send(
      server,
      'POST',
      kLibraryMediaStreamUrlPath,
      json: <String, Object?>{'kind': 'musicTrack', 'id': 't1'},
    );
    expect(issued.status, 200);
    final Uri url = Uri.parse(_obj(issued)['url']! as String);
    final _Res ranged = await _send(
      server,
      'GET',
      '${url.path}?${url.query}',
      auth: false,
      headers: <String, String>{'range': 'bytes=0-99'},
    );
    expect(ranged.status, 206);
    expect(ranged.bytes, song1.readAsBytesSync().sublist(0, 100));
    for (final String uid in <String>['cd', 'net', 'nope']) {
      expect(
        (await _send(
          server,
          'POST',
          kLibraryMediaStreamUrlPath,
          json: <String, Object?>{'kind': 'musicTrack', 'id': uid},
        )).status,
        404,
        reason: uid,
      );
    }

    final List<RemoteMusicVideo> videos = <RemoteMusicVideo>[
      for (final Map<String, Object?> v in _items(
        await _send(server, 'GET', '/api/library/music/tracks/t1/videos'),
      ))
        RemoteMusicVideo.fromJson(v)!,
    ];
    expect(videos.map((RemoteMusicVideo v) => v.kind).toSet(), <String>{
      MusicVideoKind.local,
      MusicVideoKind.youtube,
    });
    expect(
      videos.firstWhere((RemoteMusicVideo v) => v.kind == 'youtube').youtubeRef,
      'https://www.youtube.com/watch?v=abc',
    );
    expect(
      _items(await _send(server, 'GET', '/api/library/music/tracks/t2/videos')),
      isEmpty,
      reason: '文件不在的绑定不出',
    );
    final _Res mvIssued = await _send(
      server,
      'POST',
      kLibraryMediaStreamUrlPath,
      json: <String, Object?>{'kind': 'musicVideo', 'id': '$mvId'},
    );
    final Uri mvUrl = Uri.parse(_obj(mvIssued)['url']! as String);
    final _Res mvBytes = await _send(
      server,
      'GET',
      '${mvUrl.path}?${mvUrl.query}',
      auth: false,
    );
    expect(mvBytes.status, 200);
    expect(mvBytes.bytes.length, 3000);

    expect(
      _obj(
        await _send(
          server,
          'PUT',
          '/api/library/music/videos/$mvId/offset',
          json: <String, Object?>{'offsetMs': 1300, 'updatedAt': 99},
        ),
      )['offsetMs'],
      1300,
    );
    expect(
      (await db.listMusicVideos(
        't1',
      )).firstWhere((MusicVideoRow r) => r.id == mvId).offsetMs,
      1300,
    );
  });

  test('封面：专辑目录封面', () async {
    final _Res r = await _send(
      server,
      'GET',
      '/api/library/music/covers/a:alb1',
    );
    expect(r.status, 200);
    expect(r.bytes, cover.readAsBytesSync());
    expect(
      (await _send(server, 'GET', '/api/library/music/covers/a:alb2')).status,
      404,
    );
  });

  test('光盘与盘面图：列出认得出的专辑、给图；私密的不给', () async {
    final File art = File('${tmp.path}/a/disc.jpg')
      ..writeAsBytesSync(<int>[0xff, 0xd8, 0xff, 4, 5]);
    Future<Map<String, Object?>> discs() async =>
        (jsonDecode(
                  (await _send(server, 'GET', '/api/library/music/discs')).body,
                )
                as Map<dynamic, dynamic>)
            .cast<String, Object?>();
    const String image = '/api/library/music/discs/alb1/art';
    // 还没列过也取得到（host 刚重启）。
    final _Res r = await _send(server, 'GET', image);
    expect(r.status, 200);
    expect(r.bytes, art.readAsBytesSync());
    final Map<String, Object?> item =
        ((await discs())['items']! as List<Object?>).single!
            as Map<String, Object?>;
    expect(item['albumId'], 'alb1');
    expect(item['art'], isA<String>());
    expect(
      (await _send(server, 'GET', '/api/library/music/discs/alb2/art')).status,
      404,
    );
    // 同一父目录下同名的另一版借得到；借来的那版转为私密后就借不到了，不拿先前认出的给。
    await album('alb3', 'First Album');
    await track('t3', path: '${tmp.path}/b/01.flac', albumUid: 'alb3');
    const String shared = '/api/library/music/discs/alb3/art';
    expect((await discs())['items'], hasLength(2));
    expect((await _send(server, 'GET', shared)).bytes, art.readAsBytesSync());
    await db.setMediaPrivate(TagHostKind.musicAlbum, 'alb1', true);
    expect((await _send(server, 'GET', shared)).status, 404);
    expect((await discs())['items'], isEmpty);
    expect((await _send(server, 'GET', image)).status, 404);
  });

  test('专辑标 NSFW：专辑与它的曲目都带标记；带记号的封面引用照样取得到', () async {
    Future<Object?> nsfwOf(String path, String id) async => _items(
      await _send(server, 'GET', '/api/library/music/$path'),
    ).firstWhere((Map<String, Object?> i) => i['id'] == id)['nsfw'];
    expect(await nsfwOf('albums', 'alb1'), isNull);
    await db.setMediaNsfw(TagHostKind.musicAlbum, 'alb1', true);
    expect(await nsfwOf('albums', 'alb1'), isTrue);
    expect(await nsfwOf('tracks', 't1'), isTrue);
    expect(await nsfwOf('tracks', 'net'), isNull);
    final String marked = Uri.encodeComponent(
      musicHostCoverRefOf('a:alb1', nsfw: true)!,
    );
    expect(
      (await _send(server, 'GET', '/api/library/music/covers/$marked')).status,
      200,
    );
  });

  test('没接音乐库：能力位无 music，路由 404', () async {
    final FushiSyncServer bare = partialSyncServer(
      syncDataDir: '${tmp.path}/bare',
      port: 0,
      token: _token,
      musicLibrary: null,
    );
    await bare.start();
    addTearDown(bare.stop);
    expect(
      _obj(await _send(bare, 'GET', '/api/capabilities')).containsKey('music'),
      isFalse,
    );
    final _Res r = await _send(bare, 'GET', '/api/library/music/albums');
    expect(r.status, 404);
    expect(
      InterconnectDenial.parseBody(r.body),
      InterconnectDenial.notAvailable,
    );
  });

  test('MV 远程匹配 / 候选 / 绑定 / 解绑（design-imusic-q9）', () async {
    final _FakeMatcher matcher = _FakeMatcher(db);
    final FushiSyncServer withMatcher = partialSyncServer(
      syncDataDir: '${tmp.path}/q9',
      port: 0,
      token: _token,
      musicLibrary: EngineMusicLibraryHost(
        database: () => db,
        cddaSupported: false,
        videoMatcher: matcher,
      ),
    );
    await withMatcher.start();
    addTearDown(withMatcher.stop);
    final Map<String, Object?> caps =
        _obj(await _send(withMatcher, 'GET', '/api/capabilities'))['music']!
            as Map<String, Object?>;
    expect(caps['videoMatch'], isTrue);
    // 没装匹配器的 host：能力位为假，这一组三条路由都是「没装」——端点表回的那一种 404（能力位与路由
    // 读同一份功能声明）。同路径的 GET（列出绑定）不属于这个功能，照常可用。
    final Map<String, Object?> bareCaps =
        _obj(await _send(server, 'GET', '/api/capabilities'))['music']!
            as Map<String, Object?>;
    expect(bareCaps['videoMatch'], isFalse);
    for (final (String method, String path, Object? json)
        in <(String, String, Object?)>[
          ('POST', '/api/library/music/tracks/t1/videos/rematch', null),
          (
            'GET',
            '/api/library/music/tracks/t1/videos/candidates?source=anime',
            null,
          ),
          (
            'POST',
            '/api/library/music/tracks/t1/videos',
            <String, Object?>{'kind': 'anime', 'ref': 'x'},
          ),
        ]) {
      final _Res off = await _send(server, method, path, json: json);
      expect(off.status, 404, reason: '$method $path');
      expect(off.body, InterconnectDenial.notAvailable.body, reason: path);
    }
    expect(
      (await _send(
        server,
        'GET',
        '/api/library/music/tracks/t1/videos',
      )).status,
      200,
    );
    // 方法不对：表回 405（装没装都一样，先于「没装」）。
    expect(
      (await _send(
        withMatcher,
        'GET',
        '/api/library/music/tracks/t1/videos/rematch',
      )).status,
      405,
    );

    final _Res re = await _send(
      withMatcher,
      'POST',
      '/api/library/music/tracks/t2/videos/rematch',
    );
    expect(_obj(re)['bound'], 1);
    expect(matcher.rematched, <String>['t2']);
    expect(
      (await _send(
        withMatcher,
        'POST',
        '/api/library/music/tracks/nope/videos/rematch',
      )).status,
      404,
    );

    final _Res cand = await _send(
      withMatcher,
      'GET',
      '/api/library/music/tracks/t2/videos/candidates?source=anime',
    );
    final RemoteMusicVideoCandidate c = RemoteMusicVideoCandidate.fromJson(
      (_obj(cand)['items']! as List<Object?>).single! as Map<String, Object?>,
    )!;
    expect(c.title, 'OP1');
    expect(
      (await _send(
        withMatcher,
        'GET',
        '/api/library/music/tracks/t2/videos/candidates?source=bogus',
      )).status,
      400,
    );

    final _Res bound = await _send(
      withMatcher,
      'POST',
      '/api/library/music/tracks/t2/videos',
      json: <String, Object?>{
        'kind': MusicVideoKind.youtube,
        'ref': 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        'title': 'MV',
      },
    );
    final List<RemoteMusicVideo> after = <RemoteMusicVideo>[
      for (final Object? e in _obj(bound)['items']! as List<Object?>)
        RemoteMusicVideo.fromJson(e! as Map<String, Object?>)!,
    ];
    final RemoteMusicVideo yt = after.firstWhere(
      (RemoteMusicVideo v) => v.kind == MusicVideoKind.youtube,
    );
    expect(yt.label, 'dQw4w9WgXcQ');
    expect(yt.isUserBound, isTrue);

    // 解绑：只认属于这首的绑定。
    expect(
      (await _send(
        withMatcher,
        'DELETE',
        '/api/library/music/tracks/t1/videos/${yt.videoId}',
      )).status,
      404,
    );
    expect(
      (await _send(
        withMatcher,
        'DELETE',
        '/api/library/music/tracks/t2/videos/${yt.videoId}',
      )).status,
      204,
    );
    expect(
      (await db.listMusicVideos(
        't2',
      )).where((MusicVideoRow r) => r.kind == MusicVideoKind.youtube),
      isEmpty,
    );
  });

  group('host 给字节：网络来源中继 / 光盘与 CDDA 截段 / 转码（design-imusic-q4 / q5 / q6）', () {
    late HttpServer upstream;
    late FushiSyncServer full;
    late List<List<String>> ffmpegCalls;
    late List<({String drive, int start, int? end})> cddaCalls;
    final List<int> remoteBytes = List<int>.generate(5000, (int i) => i % 199);
    String? upstreamAuth;

    setUp(() async {
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((HttpRequest r) async {
        upstreamAuth = r.headers.value('authorization');
        final String? range = r.headers.value('range');
        if (range != null) {
          final RegExpMatch m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
          final int a = int.parse(m[1]!);
          final int b = int.parse(m[2]!);
          r.response.statusCode = 206;
          r.response.headers.set(
            'content-range',
            'bytes $a-$b/${remoteBytes.length}',
          );
          r.response.add(remoteBytes.sublist(a, b + 1));
        } else {
          r.response.add(remoteBytes);
        }
        await r.response.close();
      });
      ffmpegCalls = <List<String>>[];
      cddaCalls = <({String drive, int start, int? end})>[];
      await track(
        'disc',
        path: '${tmp.path}/bd/BDMV/PLAYLIST/00800.mpls',
        albumUid: 'alb2',
        trackNo: 3,
        cueStart: 60000,
      );
      final MusicStreamMaterializer materializer = MusicStreamMaterializer(
        cacheDir: Directory('${tmp.path}/cache'),
        ffmpeg: (List<String> args) async {
          ffmpegCalls.add(args);
          // 替身：把参数写进输出文件，测试据此核对。
          File(args.last).writeAsStringSync(args.join(' '));
          return (code: 0, output: '');
        },
        cdda:
            ({
              required String drivePath,
              required int startMs,
              int? endMs,
              required String wavPath,
            }) async {
              cddaCalls.add((drive: drivePath, start: startMs, end: endMs));
              File(wavPath).writeAsBytesSync(<int>[1, 2, 3]);
            },
      );
      full = partialSyncServer(
        syncDataDir: tmp.path,
        port: 0,
        token: _token,
        musicLibrary: EngineMusicLibraryHost(
          database: () => db,
          cddaSupported: true,
          materializer: materializer,
          networkSource: (MusicTrackRow t) async => (
            url: Uri.parse('http://127.0.0.1:${upstream.port}/x.flac'),
            headers: <String, String>{'Authorization': 'Basic nas'},
          ),
        ),
      );
      await full.start();
    });

    tearDown(() async {
      await full.stop();
      await upstream.close(force: true);
    });

    Future<({Map<String, Object?> issued, _Res bytes})> play(
      String uid, {
      Map<String, Object?>? options,
      Map<String, String> headers = const <String, String>{},
    }) async {
      final _Res issued = await _send(
        full,
        'POST',
        kLibraryMediaStreamUrlPath,
        json: <String, Object?>{
          'kind': 'musicTrack',
          'id': uid,
          'options': ?options,
        },
      );
      expect(issued.status, 200, reason: issued.body);
      final Uri url = Uri.parse(_obj(issued)['url']! as String);
      return (
        issued: _obj(issued),
        bytes: await _send(
          full,
          'GET',
          '${url.path}?${url.query}',
          auth: false,
          headers: headers,
        ),
      );
    }

    test('能力位与曲目列表：这台 host 给得出字节的都不标原因', () async {
      final Map<String, Object?> music =
          _obj(await _send(full, 'GET', '/api/capabilities'))['music']!
              as Map<String, Object?>;
      expect(music['transcode'], true);
      expect(music['relay'], true);
      final List<Map<String, Object?>> other = _items(
        await _send(full, 'GET', '/api/library/music/albums/alb2/tracks'),
      );
      expect(
        other.map((Map<String, Object?> t) => t['unplayableReason']),
        everyElement(isNull),
      );
    });

    test('网络来源：host 带自己的凭据代读，Range 透传，client 不见上游凭据', () async {
      final r = await play(
        'net',
        headers: <String, String>{'range': 'bytes=10-19'},
      );
      expect(r.issued['segmentApplied'], false);
      expect(r.issued['transcoded'], false);
      expect(r.bytes.status, 206);
      expect(r.bytes.bytes, remoteBytes.sublist(10, 20));
      expect(upstreamAuth, 'Basic nas');
      expect(r.issued.toString(), isNot(contains('nas')));
    });

    test('光盘标题：按章节起止截成 FLAC，告诉 client 段已应用', () async {
      final r = await play('disc');
      expect(r.issued['segmentApplied'], true);
      expect(r.bytes.status, 200);
      final List<String> args = ffmpegCalls.single;
      expect(args, containsAllInOrder(<String>['-ss', '60.000', '-i']));
      // 根外路径存规范形（BUG-5878）：交给 ffmpeg 的是同一文件的规范写法。
      expect(
        args,
        contains(
          canonicalExternalPath('${tmp.path}/bd/BDMV/PLAYLIST/00800.mpls'),
        ),
      );
      expect(args, containsAllInOrder(<String>['-c:a', 'flac']));
      // 第二次取流命中缓存，不再跑 ffmpeg。
      await play('disc');
      expect(ffmpegCalls, hasLength(1));
    });

    test('CDDA：Windows 光驱按盘时间轴读一段，再编码', () async {
      final r = await play('cd');
      expect(r.issued['segmentApplied'], true);
      expect(cddaCalls.single.drive, 'E:');
      expect(cddaCalls.single.start, 0);
      expect(ffmpegCalls.single.last, endsWith('.flac.part'));
    });

    test('码率上限：高于上限的转 AAC；网络来源也经 ffmpeg 读上游（带头部）', () async {
      final r = await play(
        't1',
        options: <String, Object?>{kMusicStreamOptionMaxBitrate: 128},
      );
      expect(r.issued['transcoded'], true);
      expect(r.issued['codec'], 'aac');
      expect(r.issued['bitrateKbps'], 128);
      expect(
        ffmpegCalls.single,
        containsAllInOrder(<String>['-c:a', 'aac', '-b:a', '128k']),
      );
      expect(ffmpegCalls.single, contains(canonicalExternalPath(song1.path)));

      await play(
        'net',
        options: <String, Object?>{kMusicStreamOptionMaxBitrate: 96},
      );
      final List<String> net = ffmpegCalls.last;
      expect(net, containsAllInOrder(<String>['-headers']));
      expect(net.join(' '), contains('Authorization: Basic nas'));
      expect(net, contains('http://127.0.0.1:${upstream.port}/x.flac'));

      // 下载要整首：CUE 虚拟曲目由 host 无损截段。
      await track('cue', path: song1.path, albumUid: 'alb1', cueStart: 3000);
      final rc = await play(
        'cue',
        options: <String, Object?>{kMusicStreamOptionSegment: true},
      );
      expect(rc.issued['segmentApplied'], true);
      expect(ffmpegCalls.last, containsAllInOrder(<String>['-c:a', 'flac']));
      expect(ffmpegCalls.last, containsAllInOrder(<String>['-ss', '3.000']));

      // 不合理的上限当没给：原样直出。
      final r2 = await play(
        't1',
        options: <String, Object?>{kMusicStreamOptionMaxBitrate: 4},
      );
      expect(r2.issued['transcoded'], false);
      expect(r2.bytes.bytes, song1.readAsBytesSync());
    });
  });
}

class _FakeMatcher implements MusicHostVideoMatcher {
  _FakeMatcher(this.db);

  final FushiDatabase db;
  final List<String> rematched = <String>[];

  @override
  Future<int> rematch(String trackUid) async {
    rematched.add(trackUid);
    return 1;
  }

  @override
  Future<List<RemoteMusicVideoCandidate>> candidates(
    String trackUid,
    String source,
  ) async => const <RemoteMusicVideoCandidate>[
    RemoteMusicVideoCandidate(
      kind: MusicVideoKind.animeEpisode,
      ref: 'anime:b1#0',
      title: 'OP1',
    ),
  ];

  @override
  Future<void> bind(String trackUid, RemoteMusicVideoCandidate c) =>
      db.upsertMusicVideo(
        MusicVideosCompanion.insert(
          trackUid: trackUid,
          kind: c.kind,
          ref: c.ref,
          isUserBound: const Value<bool>(true),
          updatedAt: 20,
        ),
      );
}

class _MusicAuthority implements InterconnectGateAuthority {
  @override
  bool tlsEnabled = false;
  final LibraryMediaStreams streams = LibraryMediaStreams(
    now: DateTime.now,
    libraryConnection: () => null,
  );
  @override
  Future<InterconnectCaller> authenticate(shelf.Request request) async {
    final String? peer = request.headers['x-peer'];
    return InterconnectCaller(
      credentialFingerprint: 'fp-$peer',
      password: peer ?? 'shared',
      sharedCredential: peer == null,
      pairedPeerIdentity: () async => peer == 'legacy' ? null : peer,
    );
  }

  @override
  InterconnectRequest request(shelf.Request raw, String path) =>
      InterconnectRequest(raw: raw, path: path, hostId: null, streams: streams);
}
