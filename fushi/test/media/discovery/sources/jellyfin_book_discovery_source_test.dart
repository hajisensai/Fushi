// Jellyfin 书籍库发现源：假服务器按 10.11 的真实响应形状回包。锁住：
//  [A] 根只列书籍库；进库 / 文件夹按域分流（AudioBook / 图片包 / 其余书）；
//  [B] 搜索逐库、IncludeItemTypes 单值；
//  [C] 下载走带权限的 /Download、带真实文件名与只属于本机的子目录；歌词成同名 .lrc；
//  [D] 一个文件夹几个音频可整本下，其余音频是必需件；
//  [E] 没权限 / 登录失效给用户能照做的话；
//  [F] 哪几台有书籍库：没有的不列、问不到的照列、登录登出跟着变。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/discovery/user_servers/jellyfin_book_discovery_source.dart';
import 'package:fushi/src/media/discovery/user_servers/jellyfin_book_servers.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/external_provider.dart';

const JellyfinServerConfig _config = JellyfinServerConfig(
  serverUrl: 'http://nas:8096',
  username: 'alice',
  userId: 'u1',
  accessToken: 'tok',
  serverName: 'NAS',
);

http.Response _json(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: <String, String>{'content-type': 'application/json'},
);

Map<String, Object?> _entry(
  String id,
  String type,
  String path, {
  String? name,
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{
  'Id': id,
  'Type': type,
  'Name': name ?? path.split(RegExp(r'[\\/]')).last,
  'IsFolder': type == 'Folder',
  'Path': path,
  'CanDownload': true,
  ...extra,
};

/// 一台假 Jellyfin：一个影视库、一个书籍库 `books`。
class _FakeJellyfin {
  final List<Uri> requests = <Uri>[];
  int itemStatus = 200;
  bool canDownload = true;
  int viewsStatus = 200;
  bool hasBooks = true;

  final Map<String, List<Map<String, Object?>>> children =
      <String, List<Map<String, Object?>>>{
        'books': <Map<String, Object?>>[
          _entry('f-saga', 'Folder', '/data/books/Saga'),
          _entry('b-epub', 'Book', '/data/books/Kokoro.epub', name: 'こころ'),
          _entry('b-mobi', 'Book', '/data/books/Kindle.mobi'),
          _entry('b-lit', 'Book', '/data/books/Old.lit'),
          _entry(
            'a-one',
            'AudioBook',
            '/data/books/Momo.m4b',
            name: 'Momo',
            extra: <String, Object?>{
              'RunTimeTicks': 36610000000,
              'AlbumArtist': 'Ende',
              'HasLyrics': true,
              'ImageTags': <String, Object?>{'Primary': 'tag1'},
            },
          ),
        ],
        'f-saga': <Map<String, Object?>>[
          _entry('c-1', 'Book', r'D:\books\Saga\Vol 01.cbz', name: 'Vol 01'),
          _entry('c-t', 'Book', r'D:\books\Saga\Vol 02.cbt', name: 'Vol 02'),
        ],
        'f-bocchan': <Map<String, Object?>>[
          for (final String n in <String>['01', '02', '03'])
            _entry('t-$n', 'AudioBook', '/data/books/Bocchan/$n.mp3', name: n),
        ],
      };

  final Map<String, List<Map<String, Object?>>> ancestors =
      <String, List<Map<String, Object?>>>{
        'c-1': <Map<String, Object?>>[
          <String, Object?>{'Type': 'Folder', 'Name': 'Saga'},
          <String, Object?>{'Type': 'CollectionFolder', 'Name': 'Books'},
          <String, Object?>{'Type': 'UserRootFolder', 'Name': 'root'},
        ],
        'f-bocchan': <Map<String, Object?>>[
          <String, Object?>{'Type': 'CollectionFolder', 'Name': 'Books'},
        ],
      };

  late final http.Client client = MockClient(_handle);

  Future<http.Response> _handle(http.Request request) async {
    final Uri uri = request.url;
    requests.add(uri);
    expect(request.headers['Authorization'], contains('Token="tok"'));
    if (uri.path == '/Users/u1/Views') {
      if (viewsStatus != 200) return http.Response('', viewsStatus);
      return _json(<String, Object?>{
        'Items': <Map<String, Object?>>[
          <String, Object?>{
            'Id': 'movies',
            'Name': 'Movies',
            'CollectionType': 'movies',
          },
          if (hasBooks)
            <String, Object?>{
              'Id': 'books',
              'Name': 'Books',
              'CollectionType': 'books',
            },
        ],
      });
    }
    if (uri.path == '/Users/u1/Items') {
      final Map<String, String> q = uri.queryParameters;
      final String? type = q['IncludeItemTypes'];
      expect(type ?? '', isNot(contains(',')));
      final Iterable<Map<String, Object?>> pool = q['Recursive'] == 'true'
          ? children.values.expand((List<Map<String, Object?>> e) => e)
          : children[q['ParentId']]!;
      final List<Map<String, Object?>> hits = <Map<String, Object?>>[
        for (final Map<String, Object?> e in pool)
          if (type == null || e['Type'] == type)
            if ('${e['Name']}'.toLowerCase().contains(
              (q['SearchTerm'] ?? '').toLowerCase(),
            ))
              e,
      ];
      final int start = int.parse(q['StartIndex']!);
      return _json(<String, Object?>{
        'Items': hits.skip(start).take(int.parse(q['Limit']!)).toList(),
        'TotalRecordCount': hits.length,
      });
    }
    if (uri.pathSegments case ['Users', 'u1', 'Items', final String id]) {
      if (itemStatus != 200) return http.Response('', itemStatus);
      if (id == 'f-bocchan') {
        return _json(_entry(id, 'Folder', '/data/books/Bocchan'));
      }
      return _json(<String, Object?>{
        ...children.values
            .expand((List<Map<String, Object?>> e) => e)
            .firstWhere((Map<String, Object?> e) => e['Id'] == id),
        'CanDownload': canDownload,
        'MediaSources': <Object?>[
          <String, Object?>{'Size': 4096},
        ],
      });
    }
    if (uri.pathSegments case ['Items', final String id, 'Ancestors']) {
      return _json(
        ancestors[id] ??
            <Map<String, Object?>>[
              <String, Object?>{'Type': 'CollectionFolder', 'Name': 'Books'},
            ],
      );
    }
    if (uri.path == '/Audio/a-one/Lyrics') {
      return _json(<String, Object?>{
        'Lyrics': <Object?>[
          <String, Object?>{'Text': '一行目', 'Start': 10000000},
          <String, Object?>{'Text': '二行目', 'Start': 36000000000},
        ],
      });
    }
    return http.Response('', 404);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeJellyfin server;
  late JellyfinBookDiscoverySource source;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    server = _FakeJellyfin();
    source = JellyfinBookDiscoverySource(
      config: _config,
      client: server.client,
    );
  });

  Future<List<DiscoveryEntry>> browse(
    DiscoveryMediaKind kind, [
    String? path,
  ]) async => (await source.browse(
    DiscoveryRequest(kind: kind, path: path),
  )).items.single.entries;

  Future<DiscoveryResourceItem> resource(
    DiscoveryMediaKind kind,
    String path,
    String id,
  ) async => (await browse(kind, path))
      .whereType<DiscoveryResourceItem>()
      .firstWhere((DiscoveryResourceItem e) => e.id == id);

  Matcher actionRequired(String message) => throwsA(
    isA<JellyfinBookActionRequired>().having(
      (JellyfinBookActionRequired e) => '$e',
      'text',
      message,
    ),
  );

  test('源 id 不带服务器地址与用户 id', () {
    expect(source.id, matches(RegExp(r'^jellyfin-[0-9a-f]{12}$')));
  });

  test('根目录只列书籍库', () async {
    final List<DiscoveryEntry> root = await browse(DiscoveryMediaKind.novel);
    expect(root.map((DiscoveryEntry e) => e.title), <String>['Books']);
  });

  test('同一个库按域分流；导不进来的格式照列但不给下载', () async {
    final List<DiscoveryEntry> novels = await browse(
      DiscoveryMediaKind.novel,
      'library:books',
    );
    expect(novels.map((DiscoveryEntry e) => e.title), <String>[
      'Saga',
      'こころ',
      'Kindle.mobi',
      'Old.lit',
    ]);
    expect((novels[1] as DiscoveryResourceItem).isDownloadable, isTrue);
    expect((novels[2] as DiscoveryResourceItem).isDownloadable, isTrue);
    expect((novels[3] as DiscoveryResourceItem).isDownloadable, isFalse);

    expect(
      (novels[1] as DiscoveryResourceItem).mangaOption,
      DiscoveryMangaOption.offered,
    );
    expect(
      (novels[3] as DiscoveryResourceItem).mangaOption,
      DiscoveryMangaOption.unavailable,
    );

    final List<DiscoveryEntry> audio = await browse(
      DiscoveryMediaKind.audiobook,
      'library:books',
    );
    final DiscoveryResourceItem momo = audio.last as DiscoveryResourceItem;
    expect(source.canStream(momo), isTrue);
    expect(source.canStream(novels[1] as DiscoveryResourceItem), isFalse);
    expect(jellyfinBookItemIdOf(momo), 'a-one');
    expect(audio, hasLength(2));
    expect(momo.note, 'Ende · 1:01:01 · ${t.discovery_jellyfin_has_lyrics}');
    expect(momo.coverUrl, contains('/Items/a-one/Images/Primary'));
    expect(momo.coverUrl, isNot(contains('tok')), reason: '令牌只走请求头');
    expect(momo.coverHeaders!['Authorization'], contains('tok'));

    final List<DiscoveryEntry> comics = await browse(
      DiscoveryMediaKind.manga,
      'item:f-saga',
    );
    expect(
      comics.cast<DiscoveryResourceItem>().map(
        (DiscoveryResourceItem e) => (e.title, e.isDownloadable),
      ),
      <(String, bool)>[('Vol 01', true), ('Vol 02', false)],
    );
  });

  test('分页：还有下一页时说有', () async {
    final DiscoveryResultPage page = (await source.browse(
      const DiscoveryRequest(
        kind: DiscoveryMediaKind.novel,
        path: 'library:books',
        pageSize: 2,
      ),
    )).items.single;
    expect(page.hasMore, isTrue);
  });

  test('搜索：在书籍库里递归查，文件夹也算命中', () async {
    Future<List<String>> search(DiscoveryMediaKind kind, String q) async =>
        (await source.search(
          DiscoveryRequest(kind: kind, query: q),
        )).items.single.entries.map((DiscoveryEntry e) => e.title).toList();
    expect(await search(DiscoveryMediaKind.audiobook, 'momo'), <String>[
      'Momo',
    ]);
    expect(await search(DiscoveryMediaKind.novel, 'こころ'), <String>['こころ']);
    expect(await search(DiscoveryMediaKind.manga, 'saga'), <String>['Saga']);
    expect(
      server.requests
          .where((Uri u) => u.queryParameters.containsKey('SearchTerm'))
          .map((Uri u) => u.queryParameters['ParentId'])
          .toSet(),
      <String>{'books'},
      reason: '不去影视库里搜',
    );
  });

  test('有声书：原文件 + 歌词落成同名 .lrc，能直接成字幕书', () async {
    final DiscoveryHttpPayload payload =
        await source.resolvePayload(
              await resource(
                DiscoveryMediaKind.audiobook,
                'library:books',
                'a-one',
              ),
            )
            as DiscoveryHttpPayload;
    expect(payload.url, 'http://nas:8096/Items/a-one/Download');
    expect(payload.headers['Authorization'], contains('tok'));
    expect(payload.fileName, 'Momo.m4b');
    expect(payload.sizeBytes, 4096);
    expect(payload.subdirectory, isNull);
    final DiscoveryCompanionFile lrc = payload.companions.single;
    expect(lrc.fileName, 'Momo.lrc');
    expect(lrc.text, contains('[00:01.00]一行目'));
    expect(lrc.text, contains('[60:00.00]二行目'));
    expect(
      classifyDiscoveryDirectory(DiscoveryMediaKind.audiobook, <String>[
        '/d/${payload.fileName}',
        '/d/${lrc.fileName}',
      ], subtitleLangCode: 'ja'),
      isA<SubtitleAudiobookPlan>(),
    );
  });

  test('文件名只在自己的文件夹里唯一：带上文件夹名，落进自己的子目录', () async {
    final DiscoveryHttpPayload payload =
        await source.resolvePayload(
              await resource(DiscoveryMediaKind.manga, 'item:f-saga', 'c-1'),
            )
            as DiscoveryHttpPayload;
    expect(payload.fileName, 'Saga - Vol 01.cbz');
    expect(payload.subdirectory, 'Saga');
  });

  test('一个文件夹几个音频：可整本下，其余音频缺一不可', () async {
    final List<DiscoveryEntry> entries = await browse(
      DiscoveryMediaKind.audiobook,
      'item:f-bocchan',
    );
    expect(entries, hasLength(4));
    final DiscoveryResourceItem whole = entries.first as DiscoveryResourceItem;
    expect(whole.title, 'Bocchan');
    expect(whole.note, t.discovery_jellyfin_folder_as_book);

    final DiscoveryHttpPayload payload =
        await source.resolvePayload(whole) as DiscoveryHttpPayload;
    expect(payload.fileName, '01.mp3');
    expect(payload.subdirectory, 'Bocchan');
    expect(
      payload.companions.map(
        (DiscoveryCompanionFile c) => (c.fileName, c.required),
      ),
      <(String, bool)>[('02.mp3', true), ('03.mp3', true)],
    );
  });

  test('没有下载权限 / 登录失效：说清该做什么', () async {
    final DiscoveryResourceItem item = await resource(
      DiscoveryMediaKind.novel,
      'library:books',
      'b-epub',
    );
    server.canDownload = false;
    await expectLater(
      source.resolvePayload(item),
      actionRequired(t.discovery_jellyfin_download_forbidden),
    );
    server.itemStatus = 401;
    await expectLater(
      source.resolvePayload(item),
      actionRequired(t.discovery_jellyfin_session_expired),
    );
    server.viewsStatus = 401;
    expect(
      (await source.browse(
        const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
      )).failures.single.kind,
      ExternalProviderFailureKind.unauthorized,
    );
  });

  test('来源说明：有声书说清 .srt 取不到，漫画指向书', () {
    expect(
      source.hintFor(<DiscoveryMediaKind>[DiscoveryMediaKind.audiobook]),
      contains('.srt'),
    );
    expect(
      source.hintFor(<DiscoveryMediaKind>[DiscoveryMediaKind.manga]),
      contains('PDF'),
    );
    expect(
      source.hintFor(<DiscoveryMediaKind>[DiscoveryMediaKind.novel]),
      null,
    );
  });

  group('JellyfinBookServers', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late int changes;
    DateTime clock = DateTime(2027);
    JellyfinBookServers? servers;

    setUp(() async {
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      changes = 0;
    });
    tearDown(() async {
      servers?.close();
      prefs.dispose();
      await db.close();
    });

    JellyfinBookServers open() => servers = JellyfinBookServers(
      prefs: prefs.core,
      onChanged: () => changes++,
      clientFactory: () => MockClient(server._handle),
      now: () => clock,
    );

    int probes() =>
        server.requests.where((Uri u) => u.path.endsWith('/Views')).length;

    test('有书籍库才列；登出即消失；换线路不重问', () async {
      final SyncRepository repo = SyncRepository(db);
      final JellyfinBookServers list = open();
      await pumpEventQueue();
      expect((list.servers.length, probes(), changes), (0, 0, 0));

      await repo.setJellyfinServers(<JellyfinServerConfig>[_config]);
      await pumpEventQueue();
      expect(list.servers.single.sourceId, _config.sourceId);
      expect((probes(), changes), (1, 1));

      final JellyfinServerConfig routed = _config.copyWithRoutes(
        alternateUrls: <String>['http://wan:8096'],
      );
      await repo.setJellyfinServers(<JellyfinServerConfig>[routed]);
      await pumpEventQueue();
      final int settled = changes;
      final int asked = probes();
      await repo.setJellyfinServers(<JellyfinServerConfig>[
        routed.withActiveRoute('http://wan:8096'),
      ]);
      await pumpEventQueue();
      expect((probes(), changes), (asked, settled));

      await repo.setJellyfinServers(const <JellyfinServerConfig>[]);
      await pumpEventQueue();
      expect(list.servers, isEmpty);
      expect(changes, settled + 1);
    });

    test('只有影视库的不列', () async {
      server.hasBooks = false;
      await SyncRepository(
        db,
      ).setJellyfinServers(<JellyfinServerConfig>[_config]);
      final JellyfinBookServers list = open();
      await pumpEventQueue();
      expect((list.servers.length, probes(), changes), (0, 1, 0));
    });

    test('登录后才新建 / 删掉的书籍库：重问即跟上；这次问不到沿用上次结论', () async {
      server.hasBooks = false;
      await SyncRepository(
        db,
      ).setJellyfinServers(<JellyfinServerConfig>[_config]);
      final JellyfinBookServers list = open();
      await pumpEventQueue();
      expect(list.servers, isEmpty);

      server.viewsStatus = HttpStatus.badGateway;
      await list.recheck();
      expect(list.servers, isEmpty, reason: '已知没有书的，离线时也不该冒出来');

      server
        ..viewsStatus = 200
        ..hasBooks = true;
      await list.recheck();
      expect((list.servers.length, changes), (1, 1));
      server.hasBooks = false;
      await list.recheck();
      expect((list.servers.length, changes), (0, 2));
    });

    test('回到前台：一分钟内不重问', () async {
      await SyncRepository(
        db,
      ).setJellyfinServers(<JellyfinServerConfig>[_config]);
      final JellyfinBookServers list = open();
      await pumpEventQueue();
      expect(probes(), 1);
      await list.recheckOnResume();
      expect(probes(), 1, reason: '刚问过');
      clock = clock.add(kJellyfinBookRecheckInterval);
      await list.recheckOnResume();
      await list.recheckOnResume();
      expect(probes(), 2);
    });

    test('问不到的照列，不让有书的服务器凭空消失', () async {
      server.viewsStatus = HttpStatus.badGateway;
      await SyncRepository(
        db,
      ).setJellyfinServers(<JellyfinServerConfig>[_config]);
      final JellyfinBookServers list = open();
      await pumpEventQueue();
      expect(list.servers, hasLength(1));
    });
  });
}
