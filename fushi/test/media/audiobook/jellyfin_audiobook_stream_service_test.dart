// 在线播放 Jellyfin 有声书：建一本音频留在服务器的书、歌词当字幕、封面取不到照样能听、
// 同一条目不重复建；播放按字节区间取原文件、令牌只走请求头、登出后报得出原因。
// ignore_for_file: experimental_member_use
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/audiobook/remote/jellyfin_audiobook_stream_service.dart';
import 'package:fushi/src/media/audiobook/remote/jellyfin_remote_playback.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_registrar.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart'
    show MediaServerItemOrigin;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';

http.Response _json(Object? body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

Map<String, Object?> _audio(String id, String path, int seconds) =>
    <String, Object?>{
      'Id': id,
      'Type': 'AudioBook',
      'Name': id,
      'IsFolder': false,
      'Path': path,
      'RunTimeTicks': seconds * 10000000,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory work;
  late Directory docs;
  late Directory books;
  late FushiDatabase db;
  late JellyfinApi api;
  late JellyfinAudiobookStreamService service;
  late MediaServerBookRegistrar registrar;
  late List<String> claimed;
  late List<http.Request> requests;
  late bool coverOk;
  late int momoSeconds;

  Future<http.Response> handle(http.Request r) async {
    requests.add(r);
    switch (r.url.path) {
      case '/Users/u1/Items/momo':
        return _json(<String, Object?>{
          ..._audio('momo', '/b/Momo.m4b', momoSeconds),
          'Name': 'Momo',
          'AlbumArtist': 'Ende',
          'HasLyrics': true,
          'ImageTags': <String, Object?>{'Primary': 'x'},
          'MediaSources': <Object?>[
            <String, Object?>{'Size': 1000},
          ],
        });
      case '/Users/u1/Items/folder':
        return _json(<String, Object?>{
          'Id': 'folder',
          'Type': 'Folder',
          'Name': 'Bocchan',
          'IsFolder': true,
          'Path': '/b/Bocchan',
        });
      case '/Users/u1/Items':
        return _json(<String, Object?>{
          'Items': <Object?>[
            _audio('t2', '/b/Bocchan/2.mp3', 20),
            _audio('t10', '/b/Bocchan/10.mp3', 30),
            _audio('t1', '/b/Bocchan/1.mp3', 10),
          ],
          'TotalRecordCount': 3,
        });
      case '/Audio/momo/Lyrics':
        return _json(<String, Object?>{
          'Lyrics': <Object?>[
            <String, Object?>{'Text': '一つ目の文です。', 'Start': 10000000},
            <String, Object?>{'Text': '二つ目の文です。', 'Start': 30000000},
          ],
        });
      case '/Items/momo/Images/Primary':
        return coverOk
            ? http.Response.bytes(<int>[0x89, 0x50, 0x4e, 0x47, 0], 200)
            : http.Response('', 404);
      case '/Audio/momo/stream':
        return http.Response.bytes(
          <int>[1, 2, 3],
          206,
          headers: <String, String>{
            'content-range': 'bytes 10-12/1000',
            'content-type': 'audio/x-m4b',
          },
        );
    }
    return http.Response('', 404);
  }

  setUp(() {
    work = Directory.systemTemp.createTempSync('jf_stream_work_');
    docs = Directory.systemTemp.createTempSync('jf_stream_docs_');
    books = Directory.systemTemp.createTempSync('jf_stream_books_');
    AudiobookStorage.documentsRootResolver = () async => docs;
    EpubStorage.debugBaseDirectoryOverride = books.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    requests = <http.Request>[];
    coverOk = true;
    momoSeconds = 60;
    api = JellyfinApi(
      serverUrl: 'http://nas:8096',
      accessToken: 'tok',
      client: MockClient(handle),
    );
    claimed = <String>[];
    registrar = MediaServerBookRegistrar(
      db,
      accountSignedIn: (_) => true,
      onClaimed: (MediaServerBookLink link) => claimed.add(link.hostUid),
    );
    service = JellyfinAudiobookStreamService(
      db: db,
      api: api,
      accountId: 'u1',
      registrar: registrar,
      tempDir: work,
    );
  });

  tearDown(() async {
    api.close();
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    EpubStorage.debugBaseDirectoryOverride = null;
    for (final Directory d in <Directory>[work, docs, books]) {
      if (d.existsSync()) d.deleteSync(recursive: true);
    }
  });

  test('单文件：歌词成字幕、绑定与归属都记下，再点一次还是这本', () async {
    final SrtBook book = (await service.create('momo')).book;
    expect(book.title, 'Momo');
    expect(book.author, 'Ende');
    expect(book.audioPaths ?? const <String>[], isEmpty, reason: '没有下载');
    final RemoteAudioBinding binding = (await RemoteAudioBindingRepository(
      db,
    ).get(book.uid))!;
    expect(binding.provider, RemoteAudioBinding.providerJellyfin);
    expect(binding.serverConfigId, 'u1');
    expect(binding.tracks.single.sizeBytes, 1000);
    expect(
      (await SrtBookRepository(
        db,
      ).cuesFor(book.uid)).map((AudioCue c) => c.text),
      <String>['一つ目の文です。', '二つ目の文です。'],
    );
    final MediaServerBookLink link = (await MediaServerBookLinkRepository(
      db,
    ).all()).single;
    expect((link.hostUid, link.itemId), (book.uid, 'momo'));
    expect((await service.findExisting('momo'))!.uid, book.uid);
    expect(await service.findExisting('folder'), isNull);
    expect(File(book.srtPath).existsSync(), isTrue, reason: '歌词跟着书留存');
    expect(work.listSync(), isEmpty, reason: '暂存的歌词已收走');
  });

  test('整个文件夹：按文件名自然序成一条时间轴，没有字幕也能建；封面取不到不算错', () async {
    coverOk = false;
    final SrtBook book = (await service.create('folder')).book;
    final RemoteAudioBinding binding = (await RemoteAudioBindingRepository(
      db,
    ).get(book.uid))!;
    expect(
      <(String, int)>[
        for (final RemoteAudioTrack t in binding.tracks)
          (t.ino, t.startOffsetMs),
      ],
      <(String, int)>[('t1', 0), ('t2', 10000), ('t10', 30000)],
    );
    expect(binding.subtitleOrigin, RemoteAudioBinding.subtitleOriginNone);
  });

  test('服务器还没扫出时长 → 说清楚，不建空书', () async {
    momoSeconds = 0;
    await expectLater(
      service.create('momo'),
      throwsA(isA<JellyfinNoAudioTracks>()),
    );
    expect(await db.getAllMediaServerBookLinks(), isEmpty);
  });

  test('播放：按区间要原文件，令牌只在请求头；登出后抛得出原因', () async {
    JellyfinApi? current = api;
    final JellyfinRemotePlayback playback = JellyfinRemotePlayback(
      api: () => current,
      binding: const RemoteAudioBinding(
        srtBookUid: 's',
        provider: RemoteAudioBinding.providerJellyfin,
        serverConfigId: 'u1',
        itemId: 'momo',
        tracks: <RemoteAudioTrack>[
          RemoteAudioTrack(
            ino: 'momo',
            startOffsetMs: 0,
            durationMs: 60000,
            filename: 'Momo.m4b',
          ),
        ],
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    final StreamAudioSource source =
        playback.buildTrackSource(0) as StreamAudioSource;
    final StreamAudioResponse response = await source.request(10, 13);
    final http.Request sent = requests.last;
    expect(sent.headers['Range'], 'bytes=10-12');
    expect(sent.headers['Authorization'], contains('tok'));
    expect(sent.url.toString(), isNot(contains('tok')));
    expect(sent.url.queryParameters['static'], 'true');
    expect(response.sourceLength, 1000);
    expect(response.contentType, 'audio/mp4');
    final AudiobookTrackInput input = await playback.trackInput(0);
    expect(input.input, isNot(contains('tok')));
    expect(playback.placeholderFiles.single.existsSync(), isFalse);

    current = null;
    await expectLater(
      source.request(),
      throwsA(isA<JellyfinSignedOutException>()),
    );
  });

  group('下载入库后的归属', () {
    const MediaServerItemOrigin origin = MediaServerItemOrigin(
      provider: 'jellyfin',
      accountId: 'u1',
      itemId: 'item',
    );

    Future<String> insert(String key) async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: key,
          epubPath: '/$key',
          extractDir: rootRegistry.toStored('/$key'),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      return (await db.resolveEpubBookUid(key))!;
    }

    Future<MediaServerBookLink?> linkOf(String uid) =>
        MediaServerBookLinkRepository(db).get(MediaServerLinkHost.book, uid);

    test('PDF 当漫画导入：单位仍看服务器上的文件；记下就通知单本对账', () async {
      final String uid = await insert('Vol 01');
      await registrar.registerDownload(
        origin,
        kind: DiscoveryMediaKind.manga,
        filePath: '/d/Vol 01.pdf',
        key: 'Vol 01',
      );
      final MediaServerBookLink link = (await linkOf(uid))!;
      expect(link.unit, MediaServerPositionUnit.page);
      expect(link.itemId, 'item');
      expect(claimed, <String>[uid]);
    });

    test('同名书已在库、导入被跳过：不把归属挂到那本上（一套书各卷常写同一个书名）', () async {
      final String uid = await insert('Vol 01');
      await registrar.registerDownload(
        origin,
        kind: DiscoveryMediaKind.manga,
        filePath: '/d/Vol 01.pdf',
        key: null,
      );
      expect(await linkOf(uid), isNull);
      expect(claimed, isEmpty);
    });

    test('跳过、但那本原本就归这个条目、账号登出过 → 接到新登录上', () async {
      final String uid = await insert('Vol 01');
      await MediaServerBookLinkRepository(db).claim(
        MediaServerBookLink(
          host: MediaServerLinkHost.book,
          hostUid: uid,
          provider: origin.provider,
          accountId: 'gone',
          itemId: origin.itemId,
          unit: MediaServerPositionUnit.page,
          createdAt: 1,
        ),
        accountAvailable: (_) => true,
      );
      await MediaServerBookRegistrar(
        db,
        accountSignedIn: (String id) => id == 'u1',
        onClaimed: (_) {},
      ).registerDownload(
        origin,
        kind: DiscoveryMediaKind.manga,
        filePath: '/d/Vol 01.pdf',
        key: null,
      );
      expect((await linkOf(uid))!.accountId, 'u1');
    });

    test('内容换进了原有的行：归属跟着正文走，不留旧条目的', () async {
      final String uid = await insert('Vol 01');
      await MediaServerBookLinkRepository(db).claim(
        MediaServerBookLink(
          host: MediaServerLinkHost.book,
          hostUid: uid,
          provider: origin.provider,
          accountId: 'u1',
          itemId: 'old-item',
          unit: MediaServerPositionUnit.page,
          createdAt: 1,
        ),
        accountAvailable: (_) => true,
      );
      await registrar.registerDownload(
        origin,
        kind: DiscoveryMediaKind.manga,
        filePath: '/d/Vol 01.pdf',
        key: 'Vol 01',
      );
      expect((await linkOf(uid))!.itemId, 'item');
    });

    test('认不出是哪本就不记', () async {
      await registrar.registerDownload(
        origin,
        kind: DiscoveryMediaKind.novel,
        filePath: '/d/nobody.epub',
        key: 'missing',
      );
      expect(await db.getAllMediaServerBookLinks(), isEmpty);
    });
  });
}
