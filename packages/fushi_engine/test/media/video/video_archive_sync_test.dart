/// 视频「已归档」标记的跨设备同步（拍板台 design-video-archive-sync-ask1，选 a，
/// `video_archive_sync.dart`）。
///
/// 钉子：
/// - 归档默认只在本机，选了同步才进清单；本机账（localAt）绝不出境；
/// - 逐条按戳取新，取消归档同样收敛；不认识的字段忽略；
/// - 对端还有原件 → 照常显示、文件一个不少；没有原件 → 采用标记；原件够不着 → 不判；
/// - 原盘标题同样：看码流在不在，不看 `.mpls` / IFO；
/// - 本机后来的决定不被更早的标记盖掉；
/// - host 端点 `/api/library/video-archive-marks` 经真实 server 往返。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/video_archive.dart';
import 'package:fushi_engine/media/video/video_archive_sync.dart';
import 'package:fushi_engine/media/video/video_originals.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/host_test_assembly.dart';

const String _uid = 'video/movie';

void main() {
  late Directory temp;
  final List<FushiDatabase> dbs = <FushiDatabase>[];

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-archive-sync-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
  });

  tearDown(() async {
    for (final FushiDatabase db in dbs) {
      await db.close();
    }
    dbs.clear();
    enginePaths = const UninstalledEnginePaths();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  /// 一台设备：[device] 目录里放这条视频（[withFile] = 原件在盘上；目录里总有别的文件，免得
  /// 被当成空挂载点）。
  Future<({FushiDatabase db, File file})> device(
    String device, {
    bool withFile = true,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    dbs.add(db);
    File(p.join(temp.path, device, 'other.mkv'))
      ..createSync(recursive: true)
      ..writeAsStringSync('o');
    final File file = File(p.join(temp.path, device, 'movie.mkv'));
    if (withFile) file.writeAsStringSync('m');
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: _uid,
        title: 'movie',
        videoPath: rootRegistry.toStored(file.path),
        importedAt: const Value<int?>(1),
      ),
    );
    return (db: db, file: file);
  }

  Future<int?> archivedAt(FushiDatabase db) async =>
      (await db.getVideoBookByBookUid(_uid))!.archivedAt;

  /// 把 [from] 的清单按线上形状送到 [to]，再落到条目上。
  Future<void> send(FushiDatabase from, FushiDatabase to) async {
    final String wire = (await loadLocalVideoArchiveMarkManifest(
      from,
    )).canonicalJson();
    await applyVideoArchiveMarkManifest(
      to,
      VideoArchiveMarkManifest.fromJson(jsonDecode(wire)),
    );
    await settleVideoArchiveMarks(to);
  }

  Future<void> archive(FushiDatabase db, {required bool share}) =>
      archiveVideoBooks(
        database: db,
        bookUids: const <String>[_uid],
        shareMark: share,
      );

  test('清单：同键取较新的戳、无戳丢弃、不认识的字段忽略；往返稳定；covers 按戳', () {
    final VideoArchiveMarkManifest m = VideoArchiveMarkManifest.fromJson(
      <String, Object?>{
        'version': 1,
        'future': true,
        'marks': <Object?>[
          <String, Object?>{'key': 'b', 'archivedAt': 5, 'markedAt': 10},
          <String, Object?>{'key': 'a', 'markedAt': 7, 'future': 'x'},
          <String, Object?>{'key': 'b', 'markedAt': 20},
          <String, Object?>{'key': 'c', 'archivedAt': 1, 'markedAt': 0},
        ],
      },
    );
    expect(m.marks, const <VideoArchiveMarkEntry>[
      VideoArchiveMarkEntry(key: 'a', archivedAtMs: null, markedAtMs: 7),
      VideoArchiveMarkEntry(key: 'b', archivedAtMs: null, markedAtMs: 20),
    ]);
    expect(
      VideoArchiveMarkManifest.fromJson(
        jsonDecode(m.canonicalJson()),
      ).canonicalJson(),
      m.canonicalJson(),
    );
    const VideoArchiveMarkManifest older = VideoArchiveMarkManifest(
      marks: <VideoArchiveMarkEntry>[
        VideoArchiveMarkEntry(key: 'a', archivedAtMs: 1, markedAtMs: 6),
      ],
    );
    expect(videoArchiveMarkManifestCovers(m, older), isTrue);
    expect(videoArchiveMarkManifestCovers(older, m), isFalse);
  });

  test('账本编解码：往返一致；坏内容当空账本', () {
    const Map<String, VideoArchiveMark> marks = <String, VideoArchiveMark>{
      'a': VideoArchiveMark(localAt: 3),
      'b': VideoArchiveMark(localAt: 4, sharedAt: 4, sharedArchivedAt: 2),
      'c': VideoArchiveMark(sharedAt: 9),
      'd': VideoArchiveMark(
        localAt: 6,
        sharedAt: 5,
        sharedArchivedAt: 5,
        recallPending: true,
      ),
    };
    expect(decodeVideoArchiveMarks(encodeVideoArchiveMarks(marks)), marks);
    expect(decodeVideoArchiveMarks('{bad'), isEmpty);
    expect(decodeVideoArchiveMarks('[1]'), isEmpty);
    expect(decodeVideoArchiveMarks('{"a":1}'), isEmpty);
    expect(decodeVideoArchiveMarks(null), isEmpty);
  });

  test('默认只在本机：清单为空；之后补选同步才带上', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    await archive(a.db, share: false);
    expect(await archivedAt(a.db), isNotNull);
    expect((await loadLocalVideoArchiveMarkManifest(a.db)).marks, isEmpty);
    await archive(a.db, share: true);
    final VideoArchiveMarkEntry e = (await loadLocalVideoArchiveMarkManifest(
      a.db,
    )).marks.single;
    expect(e.archivedAtMs, await archivedAt(a.db));
    expect(
      e.toJson().keys,
      unorderedEquals(<String>['key', 'archivedAt', 'markedAt']),
    );
  });

  test('对端仍有原件：照常显示，文件一个不删；原件之后没了才采用标记', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    final ({FushiDatabase db, File file}) b = await device('b');
    await archive(a.db, share: true);
    await send(a.db, b.db);
    expect(await archivedAt(b.db), isNull);
    expect(b.file.existsSync(), isTrue);

    b.file.deleteSync();
    expect(await settleVideoArchiveMarks(b.db), 1);
    expect(await archivedAt(b.db), await archivedAt(a.db));
    expect(await settleVideoArchiveMarks(b.db), 0, reason: '幂等');

    // 原件又回来：照常显示，不算用户的新决定——再没了还会采用。
    b.file.writeAsStringSync('m');
    expect(await settleVideoArchiveMarks(b.db), 1);
    expect(await archivedAt(b.db), isNull);
    b.file.deleteSync();
    expect(await settleVideoArchiveMarks(b.db), 1);

    // 打开入口：盘上其实有原件 → 清掉标记照常播放。
    final VideoBookRow row = (await b.db.getVideoBookByBookUid(_uid))!;
    expect(await unarchiveVideoIfOriginalPresent(b.db, row), isFalse);
    b.file.writeAsStringSync('m');
    expect(await unarchiveVideoIfOriginalPresent(b.db, row), isTrue);
    expect(await archivedAt(b.db), isNull);
  });

  test('对端没有原件：采用标记；取消归档（较新）同样收敛，旧标记回灌不复活', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    final ({FushiDatabase db, File file}) b = await device(
      'b',
      withFile: false,
    );
    await archive(a.db, share: true);
    final VideoArchiveMarkManifest old =
        await loadLocalVideoArchiveMarkManifest(a.db);
    await send(a.db, b.db);
    expect(await archivedAt(b.db), await archivedAt(a.db));

    await b.db.clearVideoBooksArchived(<String>[_uid], share: true);
    await send(b.db, a.db);
    expect(await archivedAt(a.db), isNull);
    expect(await applyVideoArchiveMarkManifest(b.db, old), 0);
    expect(await settleVideoArchiveMarks(b.db), 0);
    expect(await archivedAt(b.db), isNull);
  });

  test('只在本机取消归档：同步标记还在，但不再盖回本机', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    final ({FushiDatabase db, File file}) b = await device(
      'b',
      withFile: false,
    );
    await archive(a.db, share: true);
    await send(a.db, b.db);
    await b.db.clearVideoBooksArchived(<String>[_uid]);
    await send(a.db, b.db);
    expect(await archivedAt(b.db), isNull);
    await send(b.db, a.db);
    expect(await archivedAt(a.db), isNotNull);
  });

  test('原件够不着（库根不在 / 空挂载点）与网络流：不判', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    final ({FushiDatabase db, File file}) b = await device(
      'b',
      withFile: false,
    );
    final Directory root = b.file.parent;
    root.deleteSync(recursive: true);
    root.createSync();
    await archive(a.db, share: true);
    await send(a.db, b.db);
    expect(await archivedAt(b.db), isNull);
    final VideoBookRow row = (await b.db.getVideoBookByBookUid(_uid))!;
    VideoOriginals at(String path) => VideoOriginals.of(
      row.copyWith(videoPath: Value<StoredPath?>(rootRegistry.toStored(path))),
    );
    expect(
      await probeVideoOriginals(
        at(p.join(temp.path, 'nowhere', 'x.mkv')),
        sourceRoot: p.join(temp.path, 'nowhere'),
      ),
      VideoOriginalPresence.unknown,
    );
    expect(
      await probeVideoOriginals(at('https://x/a.mkv')),
      VideoOriginalPresence.unknown,
    );
  });

  group('原盘标题', () {
    /// 一台设备上的一张盘：[streams] = 码流在盘上；结构文件总在。
    Future<({FushiDatabase db, File stream, String root})> discDevice(
      String device, {
      required bool dvd,
      bool streams = true,
    }) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      dbs.add(db);
      final String root = p.join(temp.path, device, 'Movie');
      File(p.join(temp.path, device, 'other.mkv'))
        ..createSync(recursive: true)
        ..writeAsStringSync('o');
      File(
          dvd
              ? p.join(root, 'VIDEO_TS', 'VIDEO_TS.IFO')
              : p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls'),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('s');
      final File stream = File(
        dvd
            ? p.join(root, 'VIDEO_TS', 'VTS_01_1.VOB')
            : p.join(root, 'BDMV', 'STREAM', '00001.m2ts'),
      )..parent.createSync(recursive: true);
      if (streams) stream.writeAsStringSync('m');
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: _uid,
          title: 'movie',
          videoPath: rootRegistry.toStored(
            dvd
                ? p.join(root, 'VIDEO_TS', 'TITLE_01.dvdtitle')
                : p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls'),
          ),
          importedAt: const Value<int?>(1),
        ),
      );
      return (db: db, stream: stream, root: root);
    }

    for (final bool dvd in <bool>[false, true]) {
      test('${dvd ? 'DVD' : '蓝光'}：码流不在的设备采用标记，还在的照常显示；码流回来点开即可播', () async {
        final a = await discDevice('a', dvd: dvd);
        final b = await discDevice('b', dvd: dvd, streams: false);
        final c = await discDevice('c', dvd: dvd);
        await archive(a.db, share: true);
        expect(await archivedAt(a.db), isNotNull);
        expect(a.stream.existsSync(), isFalse);

        await send(a.db, b.db);
        expect(await archivedAt(b.db), await archivedAt(a.db));
        await send(a.db, c.db);
        expect(await archivedAt(c.db), isNull);
        expect(c.stream.existsSync(), isTrue);

        VideoBookRow row = (await b.db.getVideoBookByBookUid(_uid))!;
        expect(await unarchiveVideoIfOriginalPresent(b.db, row), isFalse);
        b.stream.writeAsStringSync('back');
        row = (await b.db.getVideoBookByBookUid(_uid))!;
        expect(await unarchiveVideoIfOriginalPresent(b.db, row), isTrue);
        expect(await archivedAt(b.db), isNull);
      });
    }

    test('整张盘连目录都没了 → 采用；盘结构目录空着（像掉了挂载）→ 不判', () async {
      final a = await discDevice('a', dvd: false);
      await archive(a.db, share: true);
      final gone = await discDevice('b', dvd: false, streams: false);
      Directory(gone.root).deleteSync(recursive: true);
      await send(a.db, gone.db);
      expect(await archivedAt(gone.db), isNotNull);

      final empty = await discDevice('c', dvd: false, streams: false);
      Directory(empty.root).deleteSync(recursive: true);
      Directory(empty.root).createSync();
      await send(a.db, empty.db);
      expect(await archivedAt(empty.db), isNull);
    });
  });

  test('库里没有的视频：标记照存、照样转给下一台', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    final FushiDatabase relay = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    dbs.add(relay);
    await archive(a.db, share: true);
    await send(a.db, relay);
    expect(
      (await loadLocalVideoArchiveMarkManifest(relay)).canonicalJson(),
      (await loadLocalVideoArchiveMarkManifest(a.db)).canonicalJson(),
    );
  });

  test('自动同步观察：只在本机的归档不发，选了同步才发', () async {
    final ({FushiDatabase db, File file}) a = await device('a');
    int fired = 0;
    final sub = a.db.watchSharedVideoArchiveMarks().listen((_) => fired++);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    await archive(a.db, share: false);
    await pumpEventQueue();
    expect(fired, 0);
    await archive(a.db, share: true);
    await pumpEventQueue();
    expect(fired, 1);
  });

  test('host 端点：GET 空 → POST 合并落库 → 回读；没有凭据 401', () async {
    const String token = 'archive-mark-token';
    final ({FushiDatabase db, File file}) host = await device(
      'host',
      withFile: false,
    );
    final LocalLibraryHostService svc = partialLibraryHost(
      database: () => host.db,
      dictionaryResourceRoot: temp,
      refreshDictionaryCache: () async {},
      runExclusive: (Future<void> Function() body) => body(),
    );
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: Directory(p.join(temp.path, 'srv')).path,
      port: 0,
      token: token,
      libraryService: svc,
    );
    await server.start();
    addTearDown(server.stop);
    final HttpClient http = HttpClient();
    addTearDown(() => http.close(force: true));
    Future<({int status, String body})> call(
      String method, {
      String? body,
      bool auth = true,
    }) async {
      final HttpClientRequest req = await http.openUrl(
        method,
        Uri.parse(
          'http://127.0.0.1:${server.port}/api/library/video-archive-marks',
        ),
      );
      if (auth) {
        req.headers.set(
          'authorization',
          'Basic ${base64Encode(utf8.encode('fushi:$token'))}',
        );
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body);
      }
      final HttpClientResponse r = await req.close();
      return (status: r.statusCode, body: await utf8.decodeStream(r));
    }

    expect((await call('GET', auth: false)).status, 401);
    final ({int status, String body}) empty = await call('GET');
    expect(empty.status, 200);
    expect((jsonDecode(empty.body) as Map)['marks'], isEmpty);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final ({int status, String body}) posted = await call(
      'POST',
      body: VideoArchiveMarkManifest(
        marks: <VideoArchiveMarkEntry>[
          VideoArchiveMarkEntry(key: _uid, archivedAtMs: 42, markedAtMs: now),
        ],
      ).canonicalJson(),
    );
    expect(posted.status, 200, reason: posted.body);
    expect(await archivedAt(host.db), 42);
    expect(
      ((jsonDecode((await call('GET')).body) as Map)['marks'] as List).single,
      <String, Object?>{'key': _uid, 'archivedAt': 42, 'markedAt': now},
    );
  });
}
