// tests-for-changes: fushi/lib/src/pages/implementations/**

/// 远端视频「导入 / 重定时的字幕自动上传 host 并设为默认」+「远端视频也能对轴 /
/// 重定时」守卫。
///
/// 1. 纯函数：[defaultSidecarSubtitleSuffix] / [sidecarNamesDisplacedBy] /
///    [clipVideoAudioTimeout]。
/// 2. host [LocalLibraryHostService.importDefaultVideoSubtitle]：按 host 学习语言定
///    后缀、压过它的旧 sidecar 改名 `.fushi-bak` 让位（原始文件只备份一次）、落库。
/// 3. 端到端（真实 server/host/client）：client 带 `asDefault` 上传后 host 首选字幕
///    就是它；不带时仍按 client 报的后缀落盘（live push 旧语义不变）；新 host 的
///    capabilities 声明 `liveLibrary.videoSubtitleDefault`。
/// 3b. 混版本（BUG-2728）：假老 host 如实模拟「按后缀覆盖、无备份」，client 探到能力位
///    缺失 / false / 端点 404 时一个 PUT 都不发，host 原字幕字节不变，能力位只探一次。
/// 3c. 改名混版本：改名前的 client 只发 / 只读 `X-Hibiki-*`，新 host 照收、
///    设为默认的响应头新旧两个名字都回；新 client 请求头新旧都发（只认旧名的老 host
///    照样拿到后缀），并能读改名前 host 只回的旧响应头。
/// 4. 源码守卫：视频页远端导入会上传、设置「导入的字幕自动上传到服务端」关掉时
///    不上传也不提示、对轴 / 重定时入口不再只认本地文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show MethodInvocation, SwitchMember;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_disc_share.dart'
    show RemoteDiscTitleAudioUnsupported;
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf;
import '../helpers/engine_storage_sandbox.dart';
import '../support/app_host_test_assembly.dart';
import '../helpers/stored_playlist_fixture.dart';

const String _srtOriginal =
    '1\n'
    '00:00:01,000 --> 00:00:02,000\n'
    'もとの字幕\n';

const String _srtUploaded =
    '1\n'
    '00:00:05,000 --> 00:00:06,000\n'
    'こんにちは\n'
    '\n'
    '2\n'
    '00:00:07,000 --> 00:00:08,000\n'
    'さようなら\n';

FushiDatabase _memDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

LocalLibraryHostService _hostService({
  required FushiDatabase db,
  required Directory work,
}) => partialLibraryHost(
  database: () => db,
  dictionaryResourceRoot: work,
  refreshDictionaryCache: () async {},
  runExclusive: (Future<void> Function() body) => body(),
  videoSubtitleExplicitLanguage: () => 'ja',
);

Future<InterconnectSyncBackend> _clientBackend({
  required String base,
  required String token,
}) async {
  final FushiDatabase db = _memDb();
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    FushiClientUrl(url: base, enabled: true),
  ]);
  await repo.applyManualFushiClientToken(token);
  final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
    (String u, String t) async => true,
  );
  await backend.restoreAuth(repo);
  await backend.authenticate(repo: repo);
  return backend;
}

Future<File> _seedVideo(FushiDatabase db, Directory dir) async {
  final File vid = File(p.join(dir.path, 'movie.mp4'))
    ..writeAsBytesSync(<int>[1, 2, 3]);
  await db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: 'video/movie',
      title: 'Movie',
      videoPath: rootRegistry.toStored(vid.path),
    ),
  );
  return vid;
}

/// host 播放列表（一行带 `playlistJson`）：第 0 集 = `ep1.mp4`，第 1 集 = `ep2.mp4`。
Future<(File, File)> _seedPlaylist(FushiDatabase db, Directory dir) async {
  final File ep1 = File(p.join(dir.path, 'ep1.mp4'))
    ..writeAsBytesSync(<int>[1, 2, 3]);
  final File ep2 = File(p.join(dir.path, 'ep2.mp4'))
    ..writeAsBytesSync(<int>[4, 5, 6]);
  await db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: 'video/show',
      title: 'Show',
      videoPath: rootRegistry.toStored(ep1.path),
      playlistJson: Value<List<StoredPlaylistEntry>?>(
        storedPlaylist(<({String title, String path})>[
          (title: 'EP1', path: ep1.path),
          (title: 'EP2', path: ep2.path),
        ]),
      ),
    ),
  );
  return (ep1, ep2);
}

void main() {
  group('纯函数', () {
    test('defaultSidecarSubtitleSuffix 取学习语言标记组，非字幕格式为 null', () {
      expect(defaultSidecarSubtitleSuffix('srt', langCode: 'ja'), '.ja.srt');
      expect(defaultSidecarSubtitleSuffix('.ASS', langCode: 'ja'), '.ja.ass');
      expect(defaultSidecarSubtitleSuffix('.vtt', langCode: ''), '.vtt');
      expect(defaultSidecarSubtitleSuffix('.txt', langCode: 'ja'), isNull);
      expect(defaultSidecarSubtitleSuffix('', langCode: 'ja'), isNull);
    });

    test('sidecarNamesDisplacedBy 让位排在它前面的与同名的', () {
      const List<String> owned = <String>['EP01.ja.srt', 'EP01.ja.ass'];
      expect(
        sidecarNamesDisplacedBy('EP01', '.ja.srt', owned, langCode: 'ja'),
        <String>{'ep01.ja.srt'},
      );
      expect(
        sidecarNamesDisplacedBy('EP01', '.ja.ass', owned, langCode: 'ja'),
        <String>{'ep01.ja.srt', 'ep01.ja.ass'},
      );
      // 不会被自动加载（别的语言标记）：只让位同名文件。
      expect(
        sidecarNamesDisplacedBy('EP01', '.en.srt', owned, langCode: 'ja'),
        <String>{'ep01.en.srt'},
      );
    });

    test('clipVideoAudioTimeout：句子片段 120s，整集按 10 倍速放大', () {
      expect(clipVideoAudioTimeout(8000), const Duration(seconds: 120));
      expect(
        clipVideoAudioTimeout(24 * 60 * 1000),
        const Duration(seconds: 144),
      );
      expect(
        clipVideoAudioTimeout(2 * 60 * 60 * 1000),
        const Duration(seconds: 720),
      );
    });
  });

  group('host importDefaultVideoSubtitle', () {
    late Directory work;
    late FushiDatabase db;

    setUp(() async {
      work = await Directory.systemTemp.createTemp('default_subtitle_');
      db = _memDb();
    });

    tearDown(() async {
      await db.close();
      if (work.existsSync()) await work.delete(recursive: true);
    });

    test('高优先级旧 sidecar 让位备份，新字幕成为首选并落库', () async {
      final Directory vidDir = Directory(p.join(work.path, 'vids'))
        ..createSync(recursive: true);
      await _seedVideo(db, vidDir);
      final File oldJa = File(p.join(vidDir.path, 'movie.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final File plain = File(p.join(vidDir.path, 'Movie.srt'))
        ..writeAsStringSync(_srtOriginal);
      final File upload = File(p.join(work.path, 'upload.tmp'))
        ..writeAsStringSync(_srtUploaded);

      final LocalLibraryHostService svc = _hostService(db: db, work: work);
      final String placed = await svc.videos.importDefaultVideoSubtitle(
        upload,
        id: 'video/movie',
        format: '.ass',
      );

      expect(placed, '.ja.ass');
      final File landed = File(p.join(vidDir.path, 'movie.ja.ass'));
      expect(landed.readAsStringSync(), _srtUploaded);
      expect(
        oldJa.existsSync(),
        isFalse,
        reason: '.ja.srt 优先级高于 .ja.ass，不让位的话 host 仍会选旧档',
      );
      expect(
        File('${oldJa.path}$kDisplacedSidecarBackupSuffix').readAsStringSync(),
        _srtOriginal,
        reason: '让位是改名备份，不是删除',
      );
      expect(plain.existsSync(), isTrue, reason: '低优先级 sidecar 不动');

      expect(
        (await svc.resolveVideoSubtitle('video/movie'))?.path,
        landed.path,
      );
      final VideoBookRow row = (await db.getVideoBookByBookUid('video/movie'))!;
      expect(localSubtitleSourceText(row.subtitleSource), landed.path);
      expect(row.subtitleFormat, 'ass');
    });

    test('同目录有 stem 更长的视频：不动人家的字幕，落成本视频认得的无标记名', () async {
      // `movie.ja.srt` 归 `movie.ja.mkv`（最长主干认领）：给 `movie` 设默认字幕既不能
      // 把它当「压过新字幕的旧档」备份掉，也不能把新字幕落成 `movie.ja.*`（那是
      // `movie.ja.mkv` 的字幕，`movie` 播放时看不到）。
      final Directory vidDir = Directory(p.join(work.path, 'vids'))
        ..createSync(recursive: true);
      await _seedVideo(db, vidDir);
      File(p.join(vidDir.path, 'movie.ja.mkv')).writeAsBytesSync(<int>[9]);
      final File neighbour = File(p.join(vidDir.path, 'movie.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final File upload = File(p.join(work.path, 'upload.tmp'))
        ..writeAsStringSync(_srtUploaded);

      final LocalLibraryHostService svc = _hostService(db: db, work: work);
      final String placed = await svc.videos.importDefaultVideoSubtitle(
        upload,
        id: 'video/movie',
        format: 'srt',
      );

      expect(placed, '.srt');
      expect(neighbour.readAsStringSync(), _srtOriginal);
      expect(
        File('${neighbour.path}$kDisplacedSidecarBackupSuffix').existsSync(),
        isFalse,
      );
      final File landed = File(p.join(vidDir.path, 'movie.srt'));
      expect(landed.readAsStringSync(), _srtUploaded);
      expect(
        (await svc.resolveVideoSubtitle('video/movie'))?.path,
        landed.path,
      );
    });

    test('播放列表第 N 集：落到那一集文件旁、让位同集旧档，第 0 集的库行与字幕不动', () async {
      final Directory vidDir = Directory(p.join(work.path, 'vids'))
        ..createSync(recursive: true);
      final (File ep1, File ep2) = await _seedPlaylist(db, vidDir);
      final File ep1Ja = File(p.join(vidDir.path, 'ep1.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final File ep2Ja = File(p.join(vidDir.path, 'ep2.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final File upload = File(p.join(work.path, 'upload.tmp'))
        ..writeAsStringSync(_srtUploaded);
      final LocalLibraryHostService svc = _hostService(db: db, work: work);

      final String placed = await svc.videos.importDefaultVideoSubtitle(
        upload,
        id: 'video/show',
        format: 'srt',
        episodeIndex: 1,
      );

      expect(placed, '.ja.srt');
      expect(ep2Ja.readAsStringSync(), _srtUploaded);
      expect(
        File('${ep2Ja.path}$kDisplacedSidecarBackupSuffix').readAsStringSync(),
        _srtOriginal,
      );
      expect(ep1Ja.readAsStringSync(), _srtOriginal, reason: '第 0 集的字幕不能被压掉');
      expect(
        (await svc.resolveVideoSubtitle('video/show', episodeIndex: 1))?.path,
        ep2Ja.path,
      );
      final VideoBookRow row = (await db.getVideoBookByBookUid('video/show'))!;
      expect(rootRegistry.resolveNullable(row.videoPath), ep1.path);
      expect(
        localSubtitleSourceText(row.subtitleSource),
        isNull,
        reason: '行上的字幕源属于第 0 集',
      );
      expect(await db.getCuesForBook('video/show'), isEmpty);
      expect(ep2.existsSync(), isTrue);

      // 越界的集：StateError（端点 404），不退回第 0 集。
      final File again = File(p.join(work.path, 'upload2.tmp'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        () => svc.videos.importDefaultVideoSubtitle(
          again,
          id: 'video/show',
          format: 'srt',
          episodeIndex: 2,
        ),
        throwsStateError,
      );
    });

    test('连续上传：原始文件只备份一次，之前的上传产物直接替换', () async {
      final Directory vidDir = Directory(p.join(work.path, 'vids'))
        ..createSync(recursive: true);
      await _seedVideo(db, vidDir);
      final File jaSrt = File(p.join(vidDir.path, 'movie.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final LocalLibraryHostService svc = _hostService(db: db, work: work);

      for (int i = 0; i < 2; i++) {
        final File upload = File(p.join(work.path, 'upload$i.tmp'))
          ..writeAsStringSync('$_srtUploaded\n$i\n');
        await svc.videos.importDefaultVideoSubtitle(
          upload,
          id: 'video/movie',
          format: 'srt',
        );
      }

      expect(jaSrt.readAsStringSync(), '$_srtUploaded\n1\n');
      expect(
        File('${jaSrt.path}$kDisplacedSidecarBackupSuffix').readAsStringSync(),
        _srtOriginal,
        reason: '第二次上传不能用第一次的上传产物覆盖掉原始备份',
      );
      expect(
        vidDir
            .listSync()
            .map((FileSystemEntity e) => p.basename(e.path))
            .where((String n) => n.endsWith(kDisplacedSidecarBackupSuffix)),
        hasLength(1),
      );
      expect((await db.getCuesForBook('video/movie')).length, 2);
    });

    test('未知视频 StateError；非字幕格式 ArgumentError', () async {
      final File upload = File(p.join(work.path, 'upload.tmp'))
        ..writeAsStringSync(_srtUploaded);
      final LocalLibraryHostService svc = _hostService(db: db, work: work);
      expect(
        () => svc.videos.importDefaultVideoSubtitle(
          upload,
          id: 'video/nope',
          format: 'srt',
        ),
        throwsStateError,
      );
      expect(
        () => svc.videos.importDefaultVideoSubtitle(
          upload,
          id: 'video/movie',
          format: 'exe',
        ),
        throwsArgumentError,
      );
    });
  });

  group('端到端 PUT /subtitle', () {
    useEngineStorageSandbox();
    late Directory work;
    late FushiSyncServer server;
    late FushiDatabase hostDb;
    late Directory vidDir;
    late String base;
    const String token = 'default-subtitle-token';

    setUp(() async {
      work = await Directory.systemTemp.createTemp('default_subtitle_e2e_');
      hostDb = _memDb();
      vidDir = Directory(p.join(work.path, 'vids'))
        ..createSync(recursive: true);
      await _seedVideo(hostDb, vidDir);
      server = partialSyncServer(
        syncDataDir: p.join(work.path, 'server_data'),
        port: 0,
        token: token,
        allowLan: false,
        libraryService: _hostService(db: hostDb, work: work),
      );
      await server.start();
      base = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await server.stop();
      await hostDb.close();
      if (work.existsSync()) await work.delete(recursive: true);
    });

    test('新 host 的 capabilities 声明 liveLibrary.videoSubtitleDefault', () async {
      final HttpClient http = HttpClient();
      try {
        final HttpClientRequest req = await http.getUrl(
          Uri.parse('$base/api/capabilities'),
        );
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('fushi:$token'))}',
        );
        final HttpClientResponse res = await req.close();
        final String body = await res.transform(utf8.decoder).join();
        expect(res.statusCode, 200, reason: body);
        final Map<String, dynamic> json =
            jsonDecode(body) as Map<String, dynamic>;
        expect(
          (json['liveLibrary'] as Map<String, dynamic>)['videoSubtitleDefault'],
          isTrue,
        );
        expect(
          (json['liveLibrary']
              as Map<String, dynamic>)['videoSubtitleDefaultEpisode'],
          isTrue,
        );
      } finally {
        http.close(force: true);
      }
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: token,
      );
      expect(await backend.hostSupportsVideoSubtitleDefault(), isTrue);
    });

    test('asDefault：host 按自己的学习语言定后缀、旧档备份让位并成为首选字幕', () async {
      final File oldJa = File(p.join(vidDir.path, 'movie.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: token,
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);

      // client 的学习语言（en）与 host（ja）不同：后缀以 host 为准。
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/movie',
          sub,
          suffix: '.en.srt',
        ),
        RemoteSubtitleDefaultUpload.applied,
      );

      expect(oldJa.readAsStringSync(), _srtUploaded);
      expect(File(p.join(vidDir.path, 'movie.en.srt')).existsSync(), isFalse);
      expect(
        File('${oldJa.path}$kDisplacedSidecarBackupSuffix').readAsStringSync(),
        _srtOriginal,
      );
      final VideoBookRow row = (await hostDb.getVideoBookByBookUid(
        'video/movie',
      ))!;
      expect(localSubtitleSourceText(row.subtitleSource), oldJa.path);
    });

    test('client 没有学习语言标记（后缀只有 .srt）：host 照样认出格式并设为默认', () async {
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: token,
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/movie',
          sub,
          suffix: '.srt',
        ),
        RemoteSubtitleDefaultUpload.applied,
      );
      expect(
        File(p.join(vidDir.path, 'movie.ja.srt')).readAsStringSync(),
        _srtUploaded,
      );
    });

    test('播放列表第 N 集：client 带集下标上传，host 落到那一集旁并成为它的首选字幕', () async {
      final (File _, File ep2) = await _seedPlaylist(hostDb, vidDir);
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: token,
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/show',
          sub,
          suffix: '.ja.srt',
          episodeIndex: HostEpisodeIndex(1),
        ),
        RemoteSubtitleDefaultUpload.applied,
      );
      final File landed = File(p.join(p.dirname(ep2.path), 'ep2.ja.srt'));
      expect(landed.readAsStringSync(), _srtUploaded);
      expect(File(p.join(vidDir.path, 'ep1.ja.srt')).existsSync(), isFalse);
    });

    // 改名前（Hibiki）的 client 只发 X-Hibiki-* 请求头、只读 x-hibiki-subtitle-suffix
    // 响应头：新 host 必须照收，并在响应里把旧名也回上，否则老 client 会把成功的上传
    // 误报成「host 不支持」。
    Future<HttpClientResponse> legacyClientPut(
      HttpClient http,
      Map<String, String> headers,
    ) async {
      final HttpClientRequest req = await http.putUrl(
        Uri.parse('$base/api/library/videos/video/movie/subtitle'),
      );
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      headers.forEach(req.headers.set);
      req.add(utf8.encode(_srtUploaded));
      return req.close();
    }

    test('改名前 client 的 X-Hibiki-* 请求头：设为默认照收，响应新旧两个后缀头都回', () async {
      final HttpClient http = HttpClient();
      try {
        final HttpClientResponse res =
            await legacyClientPut(http, <String, String>{
              'X-Hibiki-Subtitle-Suffix': Uri.encodeComponent('.en.srt'),
              'X-Hibiki-Subtitle-Default': '1',
            });
        await res.drain<void>();
        expect(res.statusCode, 200);
        expect(res.headers.value('x-hibiki-subtitle-suffix'), '.ja.srt');
        expect(res.headers.value(kSubtitleSuffixHeader), '.ja.srt');
      } finally {
        http.close(force: true);
      }
      expect(
        File(p.join(vidDir.path, 'movie.ja.srt')).readAsStringSync(),
        _srtUploaded,
      );
    });

    test('带识别来源头的上传：主机按内容登记，落盘后认得', () async {
      final HttpClient http = HttpClient();
      try {
        final HttpClientResponse res =
            await legacyClientPut(http, <String, String>{
              kSubtitleSuffixHeader: Uri.encodeComponent('.en.srt'),
              kSubtitleSpeechRecognizedHeader: '1',
            });
        await res.drain<void>();
        expect(res.statusCode, 200);
      } finally {
        http.close(force: true);
      }
      expect(
        await isSpeechSubtitleFile(p.join(vidDir.path, 'movie.en.srt')),
        isTrue,
      );
    });

    test('改名前 client 的 X-Hibiki-Subtitle-Suffix：live push 仍按旧名后缀落盘', () async {
      final HttpClient http = HttpClient();
      try {
        final HttpClientResponse res = await legacyClientPut(
          http,
          <String, String>{
            'X-Hibiki-Subtitle-Suffix': Uri.encodeComponent('.en.srt'),
          },
        );
        await res.drain<void>();
        expect(res.statusCode, 200);
      } finally {
        http.close(force: true);
      }
      expect(
        File(p.join(vidDir.path, 'movie.en.srt')).readAsStringSync(),
        _srtUploaded,
      );
    });

    test('不带 asDefault：仍按 client 报的后缀落盘（live push 语义不变）', () async {
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: token,
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitle(
          'video/movie',
          sub,
          suffix: '.en.srt',
        ),
        isTrue,
      );
      expect(File(p.join(vidDir.path, 'movie.en.srt')).existsSync(), isTrue);
    });
  });

  // BUG-2728 混版本：老 host 不认 X-Fushi-Subtitle-Default，PUT 走 live push 旧路径
  // 按 client 报的后缀 `rename` 覆盖同名旧字幕、不留备份。假 host 如实模拟这个覆盖
  // 语义，client 必须先看能力位、不支持就一个 PUT 都不发。
  group('老 host（无 videoSubtitleDefault 能力位）', () {
    useEngineStorageSandbox();
    late Directory work;
    late HttpServer fake;
    late File hostJa;
    late String base;
    late int capabilityProbes;
    late int subtitlePuts;
    final List<String> oldHostSuffixes = <String>[];
    final List<Map<String, String>> clipQueries = <Map<String, String>>[];
    // null = /api/capabilities 整个端点 404（更老的 host）。
    Map<String, dynamic>? capabilities;

    setUp(() async {
      work = await Directory.systemTemp.createTemp('default_subtitle_old_');
      hostJa = File(p.join(work.path, 'movie.ja.srt'))
        ..writeAsStringSync(_srtOriginal);
      capabilityProbes = 0;
      subtitlePuts = 0;
      oldHostSuffixes.clear();
      clipQueries.clear();
      fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fake.listen((HttpRequest req) async {
        final HttpResponse res = req.response;
        if (req.uri.path == '/api/capabilities') {
          capabilityProbes++;
          final Map<String, dynamic>? caps = capabilities;
          if (caps == null) {
            res.statusCode = 404;
          } else {
            res.headers.contentType = ContentType.json;
            res.write(jsonEncode(caps));
          }
        } else if (req.method == 'PUT' && req.uri.path.endsWith('/subtitle')) {
          subtitlePuts++;
          // 老 host 的 importVideoSubtitle：按 client 报的后缀直接覆盖，无备份。
          // 老 host 是改名前的版本，只认旧名 header。
          final String suffix = Uri.decodeComponent(
            req.headers.value('x-hibiki-subtitle-suffix') ?? '',
          );
          oldHostSuffixes.add(suffix);
          final List<int> body = <int>[];
          await req.forEach(body.addAll);
          File(p.join(work.path, 'movie$suffix')).writeAsBytesSync(body);
        } else if (req.method == 'GET' && req.uri.path.endsWith('/clipaudio')) {
          // 老 host 的 clipaudio 不认 discTitle：照 <id> 那一行裁。
          clipQueries.add(req.uri.queryParameters);
          res.add(<int>[0xAA, 0xBB]);
        } else {
          res.statusCode = 404;
        }
        await res.close();
      });
      base = 'http://127.0.0.1:${fake.port}';
    });

    tearDown(() async {
      await fake.close(force: true);
      if (work.existsSync()) await work.delete(recursive: true);
    });

    for (final (String label, Map<String, dynamic>? caps)
        in <(String, Map<String, dynamic>?)>[
          (
            '能力位缺失',
            <String, dynamic>{
              'liveLibrary': <String, dynamic>{'videos': true},
            },
          ),
          (
            '能力位为 false',
            <String, dynamic>{
              'liveLibrary': <String, dynamic>{
                'videos': true,
                'videoSubtitleDefault': false,
              },
            },
          ),
          ('capabilities 端点 404', null),
        ]) {
      test('$label：不发上传请求，host 原字幕字节不变', () async {
        capabilities = caps;
        final List<int> before = hostJa.readAsBytesSync();
        final InterconnectSyncBackend backend = await _clientBackend(
          base: base,
          token: 'old-host-token',
        );
        final File sub = File(p.join(work.path, 'picked.srt'))
          ..writeAsStringSync(_srtUploaded);

        for (int i = 0; i < 2; i++) {
          expect(
            await backend.putRemoteVideoSubtitleAsDefault(
              'video/movie',
              sub,
              suffix: '.ja.srt',
            ),
            RemoteSubtitleDefaultUpload.hostUnsupported,
          );
        }

        expect(subtitlePuts, 0, reason: '老 host 会按 .ja.srt 覆盖旧字幕，一个 PUT 都不能发');
        expect(hostJa.readAsBytesSync(), before);
        expect(
          capabilityProbes,
          2,
          reason: '能力表不设有效期：每次都问 host（host 带 ETag 时走 304 重验）',
        );
      });
    }

    test('认默认字幕但没声明 videoSubtitleDefaultEpisode：第 N 集不上传（会压掉第 0 集）', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{'videoSubtitleDefault': true},
      };
      final List<int> before = hostJa.readAsBytesSync();
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'old-host-token',
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/movie',
          sub,
          suffix: '.ja.srt',
          episodeIndex: HostEpisodeIndex(1),
        ),
        RemoteSubtitleDefaultUpload.hostUnsupported,
      );
      expect(subtitlePuts, 0);
      expect(hostJa.readAsBytesSync(), before);
    });

    test(
      '远端原盘 title 取音频：没声明 videoClipAudioDiscTitle 时不发 clipaudio（老 host 会裁错 title）',
      () async {
        capabilities = <String, dynamic>{
          'liveLibrary': <String, dynamic>{'videos': true},
        };
        final InterconnectSyncBackend backend = await _clientBackend(
          base: base,
          token: 'old-host-token',
        );
        final File dest = File(p.join(work.path, 'title.aac'));
        await expectLater(
          backend.getRemoteVideoAudioClip(
            'disc/main',
            dest,
            startMs: 0,
            endMs: 60000,
            discTitle: 'BDMV/PLAYLIST/00005.mpls',
          ),
          throwsA(isA<RemoteDiscTitleAudioUnsupported>()),
        );
        expect(clipQueries, isEmpty);
        expect(dest.existsSync(), isFalse);
        // 库里有行的 title（不带 discTitle）照常走老端点。
        await backend.getRemoteVideoAudioClip(
          'disc/main',
          dest,
          startMs: 0,
          endMs: 60000,
        );
        expect(clipQueries.single.containsKey('discTitle'), isFalse);
      },
    );

    test('DVD title：没声明 videoClipAudioDiscTitleDvd 不发，声明了才带', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{
          kVideoClipAudioDiscTitleCapability: true,
          kVideoClipAudioDiscTitleAngleCapability: true,
        },
      };
      final InterconnectSyncBackend old = await _clientBackend(
        base: base,
        token: 'old-dvd-host-token',
      );
      final File dest = File(p.join(work.path, 'dvd.aac'));
      await expectLater(
        old.getRemoteVideoAudioClip(
          'dvd/main',
          dest,
          startMs: 0,
          endMs: 60000,
          discTitle: 'VIDEO_TS/TITLE_02.dvdtitle',
        ),
        throwsA(isA<RemoteDiscTitleAudioUnsupported>()),
      );
      expect(clipQueries, isEmpty);

      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{
          kVideoClipAudioDiscTitleCapability: true,
          kVideoClipAudioDiscTitleDvdCapability: true,
        },
      };
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'dvd-host-token',
      );
      await backend.getRemoteVideoAudioClip(
        'dvd/main',
        dest,
        startMs: 0,
        endMs: 60000,
        discTitle: 'VIDEO_TS/TITLE_02.dvdtitle',
      );
      expect(clipQueries.single['discTitle'], 'VIDEO_TS/TITLE_02.dvdtitle');
      expect(dest.readAsBytesSync(), <int>[0xAA, 0xBB]);
    });

    test('DVD 角度成员路径：没声明 videoClipAudioDiscTitleDvdAngle 不发，声明了才带', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{
          kVideoClipAudioDiscTitleCapability: true,
          kVideoClipAudioDiscTitleAngleCapability: true,
          kVideoClipAudioDiscTitleDvdCapability: true,
        },
      };
      final InterconnectSyncBackend old = await _clientBackend(
        base: base,
        token: 'old-dvd-angle-host-token',
      );
      final File dest = File(p.join(work.path, 'dvd-angle.aac'));
      await expectLater(
        old.getRemoteVideoAudioClip(
          'dvd/main',
          dest,
          startMs: 0,
          endMs: 60000,
          discTitle: 'VIDEO_TS/TITLE_02.a2.dvdtitle',
        ),
        throwsA(isA<RemoteDiscTitleAudioUnsupported>()),
      );
      expect(clipQueries, isEmpty);

      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{
          kVideoClipAudioDiscTitleCapability: true,
          kVideoClipAudioDiscTitleDvdCapability: true,
          kVideoClipAudioDiscTitleDvdAngleCapability: true,
        },
      };
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'dvd-angle-host-token',
      );
      await backend.getRemoteVideoAudioClip(
        'dvd/main',
        dest,
        startMs: 0,
        endMs: 60000,
        discTitle: 'VIDEO_TS/TITLE_02.a2.dvdtitle',
      );
      expect(clipQueries.single['discTitle'], 'VIDEO_TS/TITLE_02.a2.dvdtitle');
      expect(dest.readAsBytesSync(), <int>[0xAA, 0xBB]);
    });

    test(
      '多角度 title 的角度成员路径：没声明 videoClipAudioDiscTitleAngle 不发，声明了才带',
      () async {
        capabilities = <String, dynamic>{
          'liveLibrary': <String, dynamic>{
            kVideoClipAudioDiscTitleCapability: true,
          },
        };
        final InterconnectSyncBackend old = await _clientBackend(
          base: base,
          token: 'old-host-token',
        );
        final File dest = File(p.join(work.path, 'angle.aac'));
        await expectLater(
          old.getRemoteVideoAudioClip(
            'disc/main',
            dest,
            startMs: 0,
            endMs: 60000,
            discTitle: 'BDMV/PLAYLIST/00001.a2.mpls',
          ),
          throwsA(isA<RemoteDiscTitleAudioUnsupported>()),
        );
        expect(clipQueries, isEmpty);

        capabilities = <String, dynamic>{
          'liveLibrary': <String, dynamic>{
            kVideoClipAudioDiscTitleCapability: true,
            kVideoClipAudioDiscTitleAngleCapability: true,
          },
        };
        final InterconnectSyncBackend backend = await _clientBackend(
          base: base,
          token: 'angle-host-token',
        );
        await backend.getRemoteVideoAudioClip(
          'disc/main',
          dest,
          startMs: 0,
          endMs: 60000,
          discTitle: 'BDMV/PLAYLIST/00001.a2.mpls',
        );
        expect(clipQueries.single['discTitle'], 'BDMV/PLAYLIST/00001.a2.mpls');
        expect(dest.readAsBytesSync(), <int>[0xAA, 0xBB]);
      },
    );

    test('声明了 videoClipAudioDiscTitle：clipaudio 带 discTitle', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{
          kVideoClipAudioDiscTitleCapability: true,
        },
      };
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'old-host-token',
      );
      final File dest = File(p.join(work.path, 'title.aac'));
      await backend.getRemoteVideoAudioClip(
        'disc/main',
        dest,
        startMs: 0,
        endMs: 60000,
        discTitle: 'BDMV/PLAYLIST/00005.mpls',
        audioStreamIndex: 1,
      );
      expect(clipQueries.single['discTitle'], 'BDMV/PLAYLIST/00005.mpls');
      expect(clipQueries.single['audioStreamIndex'], '1');
      expect(clipQueries.single.containsKey('episode'), isFalse);
      expect(dest.readAsBytesSync(), <int>[0xAA, 0xBB]);
    });

    test('能力位为 true 时才上传（假 host 的覆盖语义证明门确实在 PUT 之前）', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{'videoSubtitleDefault': true},
      };
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'old-host-token',
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      // 假 host 回 200 但没有 x-fushi-subtitle-suffix：不能报「已设为默认」。
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/movie',
          sub,
          suffix: '.ja.srt',
        ),
        RemoteSubtitleDefaultUpload.hostUnsupported,
      );
      expect(subtitlePuts, 1);
    });

    test('只认旧名的改名前 host 也能读到 client 报的字幕后缀（live push）', () async {
      capabilities = <String, dynamic>{
        'liveLibrary': <String, dynamic>{'videos': true},
      };
      final InterconnectSyncBackend backend = await _clientBackend(
        base: base,
        token: 'old-host-token',
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitle(
          'video/movie',
          sub,
          suffix: '.en.srt',
        ),
        isTrue,
      );
      expect(oldHostSuffixes, <String>['.en.srt']);
      expect(
        File(p.join(work.path, 'movie.en.srt')).readAsStringSync(),
        _srtUploaded,
      );
    });
  });

  // 改名前（Hibiki）的 host 设为默认成功时只回 x-hibiki-subtitle-suffix：新 client
  // 必须按旧名回退读到它，否则会把 host 上已经生效的默认字幕误报成「不支持」。
  group('改名前 host（只回旧名响应头）', () {
    useEngineStorageSandbox();
    late HttpServer fake;
    late Directory work;
    final List<String?> seenSuffixHeaders = <String?>[];
    final List<String?> seenLegacySuffixHeaders = <String?>[];
    final List<String?> seenLegacyDefaultHeaders = <String?>[];
    final List<String?> seenSpeechHeaders = <String?>[];

    setUp(() async {
      work = await Directory.systemTemp.createTemp('default_subtitle_legacy_');
      seenSuffixHeaders.clear();
      seenLegacySuffixHeaders.clear();
      seenLegacyDefaultHeaders.clear();
      seenSpeechHeaders.clear();
      fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fake.listen((HttpRequest req) async {
        final HttpResponse res = req.response;
        if (req.uri.path == '/api/capabilities') {
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode(<String, dynamic>{
              'liveLibrary': <String, dynamic>{'videoSubtitleDefault': true},
            }),
          );
        } else if (req.method == 'PUT' && req.uri.path.endsWith('/subtitle')) {
          seenSuffixHeaders.add(req.headers.value(kSubtitleSuffixHeader));
          seenLegacySuffixHeaders.add(
            req.headers.value('x-hibiki-subtitle-suffix'),
          );
          seenLegacyDefaultHeaders.add(
            req.headers.value('x-hibiki-subtitle-default'),
          );
          seenSpeechHeaders.add(
            req.headers.value(kSubtitleSpeechRecognizedHeader),
          );
          await req.drain<void>();
          res.headers.set('x-hibiki-subtitle-suffix', '.ja.srt');
        } else {
          res.statusCode = 404;
        }
        await res.close();
      });
    });

    tearDown(() async {
      await fake.close(force: true);
      if (work.existsSync()) await work.delete(recursive: true);
    });

    test('新 client 新旧两个请求头都发，并按旧名读到落盘后缀', () async {
      final InterconnectSyncBackend backend = await _clientBackend(
        base: 'http://127.0.0.1:${fake.port}',
        token: 'legacy-host-token',
      );
      final File sub = File(p.join(work.path, 'picked.srt'))
        ..writeAsStringSync(_srtUploaded);
      expect(
        await backend.putRemoteVideoSubtitleAsDefault(
          'video/movie',
          sub,
          suffix: '.ja.srt',
        ),
        RemoteSubtitleDefaultUpload.applied,
      );
      expect(seenSuffixHeaders, <String?>['.ja.srt']);
      expect(seenLegacySuffixHeaders, <String?>['.ja.srt']);
      expect(seenLegacyDefaultHeaders, <String?>['1']);
      // 识别来源头只在这份字幕是识别出来的时候发。
      expect(seenSpeechHeaders, <String?>[null]);
      await recordSpeechSubtitleFile(sub.path);
      await backend.putRemoteVideoSubtitle(
        'video/movie',
        sub,
        suffix: '.ja.srt',
      );
      expect(seenSpeechHeaders, <String?>[null, '1']);
    });
  });

  group('视频页接线（源码守卫）', () {
    final String part = File(
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    ).readAsStringSync();
    final String page = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();

    final DartSource subtitles = DartSource(part);
    final String upload = subtitles.bodyCode('_uploadRemoteSubtitleToHost');

    test('远端导入字幕在应用成功后上传 host', () {
      // 按路径导入抽成了 _importRemoteSubtitleFile（文件选择器与桌面 CLI
      // `video sub-import` 共用）：选择器必须经它导入，上传在它里面、应用成功之后。
      expect(
        subtitles.bodyCode('_pickAndImportRemoteSubtitle'),
        contains('_importRemoteSubtitleFile(controller, path)'),
      );
      final String importBody = subtitles.bodyCode('_importRemoteSubtitleFile');
      expect(
        importBody,
        contains('if (applied) await _uploadRemoteSubtitleToHost(applyPath);'),
      );
      // BUG-2728：必须走带能力位门的 AsDefault 入口，不能直接调 live push 的
      // putRemoteVideoSubtitle（老 host 上会覆盖同名旧字幕）。
      expect(upload, contains('putRemoteVideoSubtitleAsDefault('));
      expect(upload, isNot(contains('putRemoteVideoSubtitle(')));
      // 「已设为默认」只在 host 确认新语义生效时提示；不支持时如实说只留本机。
      SwitchMember resultCase(String value) =>
          nodesOf<SwitchMember>(
            subtitles.body('_uploadRemoteSubtitleToHost'),
          ).singleWhere(
            (SwitchMember branch) => subtitles
                .code(branch)
                .startsWith('case RemoteSubtitleDefaultUpload.$value:'),
          );
      final SwitchMember applied = resultCase('applied');
      final SwitchMember unsupported = resultCase('hostUnsupported');
      expect(unsupported.offset, greaterThan(applied.offset));
      expect(
        subtitles.code(applied),
        contains('video_subtitle_host_upload_done'),
      );
      expect(
        subtitles.code(unsupported),
        contains('video_subtitle_host_upload_unsupported'),
      );
    });

    test('开关关掉时不上传：进场门在任何上传调用之前', () {
      const String gate =
          'if (!appModel.prefsRepo.videoSubtitleAutoUploadToHost) return;';
      final int gateAt = upload.indexOf(gate);
      expect(gateAt, isNonNegative, reason: '「导入的字幕自动上传到服务端」关掉时必须直接返回');
      expect(gateAt, lessThan(upload.indexOf('_remoteHostVideoTarget()')));
      expect(
        gateAt,
        lessThan(upload.indexOf('putRemoteVideoSubtitleAsDefault(')),
      );
      // 门之前不许有任何提示：关掉时既不上传也不提示「已设为默认」。
      final int gateOffset =
          subtitles.body('_uploadRemoteSubtitleToHost').offset + gateAt;
      for (final MethodInvocation call in nodesOf<MethodInvocation>(
        subtitles.body('_uploadRemoteSubtitleToHost'),
      )) {
        if (call.methodName.name == '_showOsd') {
          expect(call.offset, greaterThan(gateOffset));
        }
      }
      // 页面里只有这一处调上传入口，导入与重定时两条路径都经过同一道门。
      final String pageSources = Directory('lib/src/pages/implementations')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .map((File f) => f.readAsStringSync())
          .join('\n');
      expect(
        RegExp(
          r'\.putRemoteVideoSubtitleAsDefault\(',
        ).allMatches(pageSources).length,
        1,
      );
    });

    test('对轴 / 重定时入口不再只认本地视频文件', () {
      expect(
        part,
        isNot(contains('_backend.remote == null && _currentVideoPath != null')),
      );
      // 自动对轴只看前几分钟，走对轴音源：整集音源优先，媒体服务器流再退到
      // 只裁前 N 分钟（BUG-3290 批次）；ASR 转录要整集，仍只认整集音源。
      expect(
        subtitles.bodyCode('_autoAlignSubtitle'),
        contains('_resolveSubtitleAlignAudio()'),
        reason: '自动对轴要经统一对轴音源解析，远端才拿得到 host 裁的音轨',
      );
      // 波形视图是片长全程、按段抽（EUvw-RjUE4）：整集音源同样走整集音源解析（互联
      // 远端拿 host 裁的整集音轨），流再退到只拉被请求的那一段。
      final String waveform = subtitles.bodyCode(
        '_loadSubtitleWaveformSegment',
      );
      expect(
        waveform,
        contains('_resolveSubtitleTimingAudio()'),
        reason: '波形分段要经整集音源解析，远端才拿得到 host 裁的音轨',
      );
      expect(waveform, contains('_streamAlignAudio'));
      expect(
        subtitles.bodyCode('_resolveSubtitleAlignAudio'),
        contains('return _resolveSubtitleTimingAudio();'),
        reason: '对轴音源先走整集音源解析，互联远端仍拿 host 裁的整集音轨',
      );
      expect(
        subtitles.bodyCode('_transcribeVideoSpeech'),
        contains('_resolveSubtitleTimingAudio()'),
        reason: 'ASR 转录只认整集音源，不能拿只裁前 N 分钟的流音频',
      );
      expect(
        subtitles.bodyCode('_retimeSubtitleWithSpeechModel'),
        // 可透传调用方的 `transcribe:`（桌面 CLI 无界面转录），音轨准备仍是同一条。
        matches(RegExp(r'_transcribeVideoSpeech\(\s*controller\b')),
        reason: '重定时与生成字幕共用当前音轨转录，再经统一音源解析',
      );
      expect(
        RegExp('_canResolveSubtitleAlignAudio').allMatches(page).length,
        greaterThanOrEqualTo(2),
        reason: '快速设置面板的自动对轴与波形入口都要用对轴音源判据',
      );
    });
  });
}
