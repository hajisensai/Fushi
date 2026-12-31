// 已配对设备的音乐并进本机曲库（反馈 OS0rqfT2Yf）：目录取一份、离线留着、取消配对就删；快照一次
// 并齐曲目 / 专辑 / 艺人，不写数据库；离线设备的曲目不进播放队列。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_disc_art.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/media/music/server/music_server_play_item.dart'
    show musicServerLocalCopyLookup;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/server/music_server.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';

const String _prefix = '/api/library/music';

/// 一台假设备：在线 / 离线、新 / 旧版本（有没有整库曲目接口）、有没有音乐库。
class _Host {
  bool online = true;
  bool music = true;
  bool legacy = false;

  /// `discs` 的回包；null = 旧版本设备没有这个接口。
  Map<String, Object?>? discs;

  /// 非空时探测停在这里等它完成。
  Future<void>? hold;
  final List<String> calls = <String>[];

  List<Map<String, Object?>> albums = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'al1',
      'title': 'Device Album',
      'artist': 'Aimer',
      'artistId': 'ar1',
      'trackCount': 2,
      'coverRef': 'a:al1',
    },
  ];
  List<Map<String, Object?>> tracks = <Map<String, Object?>>[
    _trackJson('d1', album: 'al1'),
    _trackJson('d2', album: 'al1'),
  ];

  ({int status, Object? body}) handle(String path) {
    if (!online) throw const InterconnectMusicUnreachable('offline');
    calls.add(path);
    Map<String, Object?> page(List<Map<String, Object?>> items) =>
        <String, Object?>{'items': items};
    if (path == '$_prefix/discs' && discs != null) {
      return (status: 200, body: discs);
    }
    if (path == '$_prefix/discs/al1/art' && discs != null) {
      return (status: 200, body: const <String, Object?>{'image': 1});
    }
    if (path == '$_prefix/albums') return (status: 200, body: page(albums));
    if (path == '$_prefix/artists') {
      return (
        status: 200,
        body: page(<Map<String, Object?>>[
          <String, Object?>{'id': 'ar1', 'name': 'Aimer', 'albumCount': 1},
        ]),
      );
    }
    if (path == '$_prefix/tracks' && !legacy) {
      return (
        status: 200,
        body: page(<Map<String, Object?>>[
          for (final Map<String, Object?> t in tracks)
            <String, Object?>{
              ...t,
              'artistIds': <String>['ar1'],
            },
        ]),
      );
    }
    if (path == '$_prefix/albums/al1/tracks') {
      return (status: 200, body: page(tracks));
    }
    return (status: 404, body: null);
  }
}

Map<String, Object?> _trackJson(String id, {String? album}) =>
    <String, Object?>{
      'id': id,
      'title': 'Song $id',
      'artist': 'Aimer',
      'album': 'Device Album',
      'albumId': ?album,
      'durationMs': 1000,
      'coverRef': 't:$id',
    };

class _Transport implements InterconnectMusicTransport {
  _Transport(this.host);

  final _Host host;

  @override
  Future<InterconnectMusicResponse> send(
    String method,
    String path, {
    Map<String, String> query = const <String, String>{},
    Object? json,
    required Duration timeout,
  }) async {
    final ({int status, Object? body}) r = host.handle(path);
    return (
      status: r.status,
      bytes: Uint8List.fromList(
        utf8.encode(r.body == null ? '' : jsonEncode(r.body)),
      ),
      json: r.body is Map<String, Object?>
          ? r.body! as Map<String, Object?>
          : null,
      resolve: (String p, Map<String, String> _) => Uri.parse('http://h$p'),
      pin: null,
    );
  }

  @override
  Future<Map<String, Object?>?> capabilities({
    required Duration timeout,
  }) async {
    host.calls.add('capabilities');
    await host.hold;
    if (!host.online) return null;
    return <String, Object?>{
      if (host.music) 'music': <String, Object?>{'v': 1},
    };
  }

  @override
  void close() {}
}

MusicTrackRow _localTrack(String uid, {String? album}) => MusicTrackRow(
  trackUid: uid,
  path: rootRegistry.toStored('/m/$uid.flac'),
  title: 'Local $uid',
  albumUid: album,
  artistCredit: 'Aimer',
  isLossless: true,
  hasEmbeddedCover: false,
  fileMtimeAt: 1,
  fileSize: 1,
  addedAt: 1,
);

void main() {
  late FushiDatabase db;
  late SyncRepository repo;
  late Directory dir;
  late _Host host;
  DateTime now = DateTime(2026, 12, 22);
  final Set<String> hidden = <String>{};

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    await repo.setInterconnectEnabled(true);
    await repo.setFushiClientUrls(const <FushiClientUrl>[
      FushiClientUrl(url: 'http://h1:1', hostId: 'h1', deviceName: 'Living PC'),
    ]);
    dir = await Directory.systemTemp.createTemp('fushi_music_devices_');
    host = _Host();
    now = DateTime(2026, 12, 22);
    hidden.clear();
  });

  tearDown(() async {
    musicServerLocalCopyLookup = null;
    await db.close();
    await dir.delete(recursive: true);
  });

  ({InterconnectMusicHosts hosts, InterconnectMusicCatalog catalog}) build() {
    final InterconnectMusicHosts hosts = InterconnectMusicHosts(
      () => repo,
      transportFactory: (_) => _Transport(host),
      now: () => now,
    );
    final InterconnectMusicCatalog catalog = InterconnectMusicCatalog(
      hosts,
      hidden: () => hidden,
      directory: () async => dir,
      now: () => now,
    );
    addTearDown(catalog.dispose);
    return (hosts: hosts, catalog: catalog);
  }

  List<File> cacheFiles() => dir.listSync().whereType<File>().toList();

  test('连得上：取一份目录并进快照；不写数据库', () async {
    final InterconnectMusicCatalog catalog = build().catalog;
    int notified = 0;
    catalog.addListener(() => notified++);
    await catalog.refresh();

    expect(notified, greaterThan(0));
    final MusicDeviceLibrary device = catalog.devices.single;
    expect(device.device.name, 'Living PC');
    expect(device.device.online, isTrue);

    final MusicLibrarySnapshot snap = MusicLibrarySnapshot.empty.withDevices(
      catalog.devices,
    );
    expect(snap.isEmpty, isFalse);
    expect(snap.songEntries.map((MusicLibraryEntry e) => e.trackUid), <String>[
      'd1',
      'd2',
    ]);
    expect(snap.deviceAlbums.single.album.title, 'Device Album');
    expect(snap.deviceAlbums.single.device, device.device);
    expect(snap.artists.single.name, 'Aimer');
    expect(snap.deviceTracksOfArtist('ar1'), hasLength(2));
    // 播放走占位路径，起播时才向设备取流。
    expect(
      snap.songEntries.first.playItem(const <String, MusicAlbumRow>{})?.path,
      startsWith('fushi-host-music://'),
    );
    expect(await db.listMusicTracks(), isEmpty);
    expect(await db.select(db.musicRemoteTracks).get(), isEmpty);
  });

  test('离线：重开后照样列出（标成离线）、不进播放队列；有离线副本的照放', () async {
    await build().catalog.refresh();
    host.online = false;

    final InterconnectMusicCatalog again = build().catalog;
    await again.refresh();
    final MusicDeviceLibrary device = again.devices.single;
    expect(device.device.online, isFalse);
    final MusicLibrarySnapshot snap = MusicLibrarySnapshot.empty.withDevices(
      again.devices,
    );
    final MusicRemoteEntry entry = snap.songEntries.first as MusicRemoteEntry;
    expect(entry.deviceOffline, isTrue);
    expect(entry.available, isFalse);
    expect(entry.playItem(const <String, MusicAlbumRow>{}), isNull);
    expect(snap.artistDevices['ar1']!.anyOnline, isFalse);

    musicServerLocalCopyLookup = (String uid) => uid == 'd1'
        ? (
            path: '/downloads/d1.flac',
            coverPath: null,
            codec: null,
            serverId: 'h1',
            trackId: 'd1',
            serverKind: null,
            loudness: null,
            measuredLoudness: null,
          )
        : null;
    expect(entry.available, isTrue);
    expect(
      entry.playItem(const <String, MusicAlbumRow>{})?.path,
      '/downloads/d1.flac',
    );
  });

  test('上线后强制刷新立刻恢复；目录没过期不重取', () async {
    final InterconnectMusicCatalog catalog = build().catalog;
    await catalog.refresh();
    host.online = false;
    await catalog.refresh(force: true);
    expect(catalog.devices.single.device.online, isFalse);
    host
      ..online = true
      ..calls.clear();
    await catalog.refresh(force: true);
    expect(catalog.devices.single.device.online, isTrue);
    expect(host.calls, <String>['capabilities']);

    now = now.add(const Duration(minutes: 11));
    host.tracks.add(_trackJson('d3', album: 'al1'));
    await catalog.refresh();
    expect(catalog.devices.single.tracks, hasLength(3));
  });

  test('旧版本设备没有整库曲目接口：逐张专辑取，艺人按专辑归类，没变的专辑不重取', () async {
    host.legacy = true;
    final InterconnectMusicCatalog catalog = build().catalog;
    await catalog.refresh();
    final MusicDeviceLibrary device = catalog.devices.single;
    expect(device.tracks.map((MusicDeviceTrack t) => t.row.trackUid), <String>[
      'd1',
      'd2',
    ]);
    expect(device.tracks.first.artistIds, <String>['ar1']);

    now = now.add(const Duration(minutes: 11));
    host.calls.clear();
    await catalog.refresh();
    expect(host.calls, contains('$_prefix/albums'));
    expect(host.calls, isNot(contains('$_prefix/albums/al1/tracks')));
  });

  group('光盘与盘面图（拍板台 gY3P4b3h5q）', () {
    final MusicDiscArtIndex index = MusicDiscArtIndex.instance;
    setUp(() => index.publish(const <String, String>{}));
    tearDown(() => index.publishRemote(const <String, MusicRemoteDiscArt>{}));

    test('随目录列出，图要画时才下；离线只画下过的；取消配对连图一起删', () async {
      host.discs = <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'albumId': 'al1', 'art': '1-1'},
          <String, Object?>{'albumId': 'al2'},
        ],
      };
      final InterconnectMusicCatalog catalog = build().catalog;
      await catalog.refresh();
      expect(catalog.devices.single.discAlbumIds, <String>{'al1', 'al2'});
      final String path = index.albums.value['al1']!;
      expect(index.albums.value.keys, <String>['al1']);
      expect(index.awaitsFile(path), isTrue);
      expect(host.calls, isNot(contains('$_prefix/discs/al1/art')));

      // 还没下过就断了：这张不画；重新连上又有。
      host.online = false;
      expect(await index.ensureFile(path), isFalse);
      expect(index.albums.value, isEmpty);
      await catalog.refresh(force: true);
      expect(index.albums.value, isEmpty);
      host.online = true;
      await catalog.refresh(force: true);
      expect(await index.ensureFile(index.albums.value['al1']!), isTrue);
      expect(File(path).existsSync(), isTrue);
      expect(index.awaitsFile(path), isFalse);

      host.online = false;
      await catalog.refresh(force: true);
      expect(index.albums.value, <String, String>{'al1': path});

      // 本机有自己的盘面图就用本机的。
      index.publish(const <String, String>{'al1': '/m/disc.png'});
      expect(index.albums.value['al1'], '/m/disc.png');

      await repo.setFushiClientUrls(const <FushiClientUrl>[]);
      await catalog.refresh(force: true);
      expect(File(path).existsSync(), isFalse);
      expect(index.albums.value, <String, String>{'al1': '/m/disc.png'});
    });

    test('对方还在认盘面图：目录没过期也再问一次光盘；换了图删掉旧的', () async {
      host.discs = <String, Object?>{'items': <Object?>[], 'pending': true};
      final InterconnectMusicCatalog catalog = build().catalog;
      await catalog.refresh();
      expect(catalog.devices.single.discAlbumIds, isEmpty);
      host
        ..calls.clear()
        ..discs = <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'albumId': 'al1', 'art': '1-1'},
          ],
        };
      await catalog.refresh(force: true);
      expect(host.calls, contains('$_prefix/discs'));
      expect(host.calls, isNot(contains('$_prefix/albums')));
      final String old = index.albums.value['al1']!;
      expect(await index.ensureFile(old), isTrue);

      host.discs = <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'albumId': 'al1', 'art': '2-2'},
        ],
      };
      now = now.add(const Duration(minutes: 11));
      await catalog.refresh();
      expect(index.albums.value['al1'], isNot(old));
      expect(File(old).existsSync(), isFalse);
    });

    test('旧版本设备没有这个接口：目录照常，没有光盘，不报错', () async {
      final InterconnectMusicCatalog catalog = build().catalog;
      await catalog.refresh();
      expect(catalog.devices.single.tracks, hasLength(2));
      expect(catalog.devices.single.discAlbumIds, isEmpty);
      expect(index.albums.value, isEmpty);
    });
  });

  test('取消配对 / 设置里关掉 / 不再提供音乐库 / 互联关着：撤下，前三种连缓存一起删', () async {
    final InterconnectMusicCatalog catalog = build().catalog;
    await catalog.refresh();
    expect(cacheFiles(), hasLength(1));

    await repo.setInterconnectEnabled(false);
    await catalog.refresh();
    expect(catalog.devices, isEmpty);
    expect(cacheFiles(), hasLength(1));
    await repo.setInterconnectEnabled(true);
    await catalog.refresh();
    expect(catalog.devices, hasLength(1));

    hidden.add(catalog.devices.single.device.hostKey);
    await catalog.refresh();
    expect(catalog.devices, isEmpty);
    expect(cacheFiles(), isEmpty);
    hidden.clear();
    await catalog.refresh();
    expect(catalog.devices, hasLength(1));

    host.music = false;
    await catalog.refresh(force: true);
    expect(catalog.devices, isEmpty);
    expect(cacheFiles(), isEmpty);

    host.music = true;
    await catalog.refresh(force: true);
    expect(catalog.devices, hasLength(1));
    await repo.setFushiClientUrls(const <FushiClientUrl>[]);
    await catalog.refresh(force: true);
    expect(catalog.devices, isEmpty);
    expect(cacheFiles(), isEmpty);
  });

  test('正在探测时关掉这台设备：不会再被这一轮发布出来，缓存也不留', () async {
    final (:InterconnectMusicHosts hosts, :InterconnectMusicCatalog catalog) =
        build();
    final String hostId = (await hosts.pairedHosts())!.keys.single;
    final Completer<void> gate = Completer<void>();
    host.hold = gate.future;
    final Future<void> running = catalog.refresh();
    while (host.calls.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    hidden.add(hostId);
    // 设置页关掉时发的是不强制的刷新。
    unawaited(catalog.refresh());
    gate.complete();
    await running;
    expect(catalog.devices, isEmpty);
    expect(cacheFiles(), isEmpty);
  });

  test('设备标了 NSFW 的专辑：专辑卡与曲目封面都认得出；没给标记时按本机同一 uid 认', () async {
    host.albums.single['nsfw'] = true;
    host.tracks = <Map<String, Object?>>[
      <String, Object?>{
        ..._trackJson('d1', album: 'al1'),
        'coverRef': 'a:al1',
        'nsfw': true,
      },
      <String, Object?>{..._trackJson('d2', album: 'al2'), 'coverRef': 'a:al2'},
    ];
    final InterconnectMusicCatalog catalog = build().catalog;
    await catalog.refresh();
    final MusicLibrarySnapshot snap = MusicLibrarySnapshot.empty.withDevices(
      catalog.devices,
    );
    String? coverOf(int i) => snap.deviceTracks[i]
        .playItem(const <String, MusicAlbumRow>{})
        ?.coverPath;
    final MusicServerAlbumRef album = snap.deviceAlbums.single;
    final String albumCover = album.browser
        .coverUri(album.album.coverRef)!
        .toString();
    MediaNsfwSnapshot marks = await MediaNsfwSnapshot.load(db);
    expect(marks.isMusicCoverNsfw(coverPath: albumCover), isTrue);
    expect(marks.isMusicCoverNsfw(coverPath: coverOf(0)), isTrue);
    expect(marks.isMusicCoverNsfw(coverPath: coverOf(1)), isFalse);

    await db.setMediaNsfw(TagHostKind.musicAlbum, 'al2', true);
    marks = await MediaNsfwSnapshot.load(db);
    expect(marks.isMusicCoverNsfw(coverPath: coverOf(1)), isTrue);

    // 记号只在本机用：向设备取图时去掉。
    host.calls.clear();
    await expectLater(
      (album.browser as InterconnectMusicBrowser).coverBytes(
        album.album.coverRef!,
      ),
      throwsA(isA<InterconnectMusicHostError>()),
    );
    expect(host.calls.single, endsWith('/covers/a%3Aal1'));
  });

  test('离线设备的封面不逐张重探', () async {
    final InterconnectMusicHosts hosts = build().hosts;
    host.online = false;
    for (int i = 0; i < 3; i++) {
      await expectLater(
        hosts.fetchRemoteCover('fushi-host-music-cover:///h1/a%3Aal1'),
        throwsA(isA<InterconnectMusicUnreachable>()),
      );
    }
    expect(host.calls, <String>['capabilities']);
  });

  group('并快照', () {
    MusicDeviceLibrary device(
      String id, {
      bool online = true,
      required List<String> tracks,
    }) {
      final InterconnectMusicHosts hosts = build().hosts;
      return musicDeviceLibraryOf(
        device: MusicDeviceSource(hostKey: id, name: id, online: online),
        browser: hosts.browserHandle(id, id),
        albums: const [],
        artists: const [],
        tracks: const [],
      ).withTracks(tracks);
    }

    test('本机已有的不重复；几台都有时列连得上的那台', () {
      final MusicLibrarySnapshot local = MusicLibrarySnapshot(
        albums: const <MusicAlbumRow>[],
        tracks: <MusicTrackRow>[_localTrack('same')],
        artists: const <MusicArtistRow>[],
        playlists: const <MusicPlaylistRow>[],
      );
      final MusicLibrarySnapshot snap = local.withDevices(<MusicDeviceLibrary>[
        device('off', online: false, tracks: <String>['same', 'both']),
        device('on', tracks: <String>['both', 'only']),
      ]);
      expect(snap.songEntries.first, isA<MusicLocalEntry>());
      expect(
        <String>[
          for (final MusicRemoteEntry e in snap.deviceTracks)
            '${e.device!.hostKey}/${e.trackUid}',
        ],
        <String>['on/both', 'on/only'],
      );
    });

    test('几台设备有同一张专辑：只列一张、归连得上的那台，艺人专辑数只算一次', () {
      final InterconnectMusicHosts hosts = build().hosts;
      MusicDeviceLibrary having(
        String id,
        Map<String, String> tracks, {
        bool online = true,
      }) => MusicDeviceLibrary(
        device: MusicDeviceSource(hostKey: id, name: id, online: online),
        browser: hosts.browserHandle(id, id),
        albums: <MusicServerAlbum>[
          for (final String album in tracks.values.toSet())
            MusicServerAlbum(id: album, title: album),
        ],
        artists: const <MusicServerArtist>[
          MusicServerArtist(id: 'ar1', name: 'Aimer', albumCount: 1),
        ],
        tracks: <MusicDeviceTrack>[
          for (final MapEntry<String, String> e in tracks.entries)
            (
              row: _deviceRow(e.key).copyWith(albumId: Value<String?>(e.value)),
              artistIds: const <String>['ar1'],
            ),
        ],
      );
      final MusicLibrarySnapshot snap = MusicLibrarySnapshot.empty.withDevices(
        <MusicDeviceLibrary>[
          having('off', <String, String>{'x': 'al1'}, online: false),
          having('on', <String, String>{'x': 'al1'}),
          having('third', <String, String>{'x': 'al1', 'y': 'al2'}),
        ],
      );
      expect(
        <String>[
          for (final MusicServerAlbumRef a in snap.deviceAlbums)
            '${a.device!.hostKey}/${a.album.id}',
        ],
        <String>['on/al1', 'third/al2'],
      );
      expect(snap.artistDevices['ar1']!.albumCount, 2);
    });

    test('同一位艺人并成一行，本机那行保留', () {
      final MusicLibrarySnapshot local = MusicLibrarySnapshot(
        albums: const <MusicAlbumRow>[],
        tracks: <MusicTrackRow>[_localTrack('l1')],
        artists: const <MusicArtistRow>[
          MusicArtistRow(artistUid: 'ar1', name: 'Aimer', addedAt: 1),
        ],
        playlists: const <MusicPlaylistRow>[],
      );
      final InterconnectMusicHosts hosts = build().hosts;
      final MusicDeviceLibrary d = MusicDeviceLibrary(
        device: const MusicDeviceSource(hostKey: 'h', name: 'h', online: true),
        browser: hosts.browserHandle('h', 'h'),
        artists: const <MusicServerArtist>[
          MusicServerArtist(id: 'ar1', name: 'Aimer', albumCount: 2),
          MusicServerArtist(id: 'ar2', name: 'Bump', albumCount: 1),
          MusicServerArtist(id: 'ar3', name: 'No tracks'),
        ],
        tracks: <MusicDeviceTrack>[
          (row: _deviceRow('x1'), artistIds: const <String>['ar1']),
          (row: _deviceRow('x2'), artistIds: const <String>['ar2']),
        ],
      );
      final MusicLibrarySnapshot snap = local.withDevices(<MusicDeviceLibrary>[
        d,
      ]);
      expect(snap.artists.map((MusicArtistRow a) => a.name), <String>[
        'Aimer',
        'Bump',
      ]);
      expect(snap.deviceOnlyArtists, <String>{'ar2'});
      expect(snap.artistDevices.keys, <String>{'ar1', 'ar2'});
    });
  });
}

MusicRemoteTrackRow _deviceRow(String uid) => MusicRemoteTrackRow(
  trackUid: uid,
  kind: 'fushi_host',
  sourceKey: 'h',
  itemId: uid,
  title: 'Song $uid',
  createdAt: 0,
  updatedAt: 0,
);

extension on MusicDeviceLibrary {
  MusicDeviceLibrary withTracks(List<String> uids) => MusicDeviceLibrary(
    device: device,
    browser: browser,
    tracks: <MusicDeviceTrack>[
      for (final String uid in uids)
        (row: _deviceRow(uid), artistIds: const <String>[]),
    ],
  );
}
