import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_progress_only.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// 不实现 [ProgressOnlyHost] 的库服务替身（别的成员一律走 noSuchMethod，本测试碰不到）。
class _NoProgressOnlyHost implements FushiLibraryHostService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// admin API / WebUI 的 progress-only 记录管理面（设计稿
/// `docs/specs/2026-11-28-progress-only-books-design.md` §8.2）：经真 `HeadlessHost.libraryService`
/// （内存库上的 [LocalLibraryHostService]）建记录，再经 [AdminApi.handle] 列出 / 删除。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late AdminApi api;
  late LocalLibraryHostService svc;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_progress_only_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    enginePaths = ServerPaths(p.join(tmp.path, 'data'));
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok');
    await config.save(configFile);
    final ServerPrefs prefs = ServerPrefs(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
      p2pAvailable: () => false,
    );
    svc = host.libraryService;
    api = AdminApi(
      AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
        db: db,
        identity: identity,
        host: host,
        startedAt: DateTime.now(),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<({int status, Map<String, dynamic> json})> call(
    String method,
    String path,
  ) async {
    final shelf.Response r = await api.handle(
      shelf.Request(method, Uri.parse('http://localhost$path')),
    );
    return (
      status: r.statusCode,
      json: Map<String, dynamic>.from(
        jsonDecode(await r.readAsString())! as Map,
      ),
    );
  }

  // 键故意带 CJK、空格与 `/`：请求里整段 URL 编码，服务端只按第一个 `/` 切出 kind。
  const String bookKey = '吾輩は猫である 上';
  const String audiobookKey = 'audio/夏目 漱石';
  const String videoKey = 'video/ep01';

  Future<void> seed() async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    expect(
      (await svc.putBookProgressChecked(
        bookKey,
        RemoteBookProgress(
          sectionIndex: 3,
          normCharOffset: 1200,
          charOffset: 1300,
          updatedAtMs: now - 30000,
        ),
        createProgressOnly: true,
      )).result,
      LiveWriteResult.applied,
    );
    expect(
      (await svc.putAudiobookPositionChecked(
        audiobookKey,
        61000,
        now - 20000,
        createProgressOnly: true,
      )).result,
      LiveWriteResult.applied,
    );
    expect(
      (await svc.putVideoPositionChecked(
        videoKey,
        3723000,
        now - 10000,
        createProgressOnly: true,
      )).result,
      LiveWriteResult.applied,
    );
  }

  test('列出：全部记录新改的在前，带条数与上限', () async {
    await seed();
    final (:int status, :Map<String, dynamic> json) = await call(
      'GET',
      kAdminProgressOnlyPath,
    );
    expect(status, 200);
    expect(json['supported'], isTrue);
    expect(json['count'], 3);
    expect(json['limit'], kProgressOnlyRecordLimit);
    final List<Map<String, dynamic>> records = <Map<String, dynamic>>[
      for (final Object? r in json['records'] as List)
        Map<String, dynamic>.from(r! as Map),
    ];
    expect(
      records.map((Map<String, dynamic> r) => '${r['kind']}:${r['key']}'),
      <String>['video:$videoKey', 'audiobook:$audiobookKey', 'book:$bookKey'],
    );
    expect(records[0]['positionMs'], 3723000);
    expect(records[1]['positionMs'], 61000);
    expect(records[2]['sectionIndex'], 3);
    expect(records[2]['normCharOffset'], 1200);
    expect(records[2].containsKey('positionMs'), isFalse);
    for (final Map<String, dynamic> r in records) {
      expect(r['updatedAtMs'], isA<int>());
      expect(r['createdAtMs'], isA<int>());
    }
  });

  test('没有记录：空表，条数 0', () async {
    final (:int status, :Map<String, dynamic> json) = await call(
      'GET',
      kAdminProgressOnlyPath,
    );
    expect(status, 200);
    expect(json['count'], 0);
    expect(json['records'], isEmpty);
  });

  test('删除：按 kind + 编码过的 key 删一条；再删 / 删不存在的回 404', () async {
    await seed();
    final String videoPath =
        '$kAdminProgressOnlyPath/video/${Uri.encodeComponent(videoKey)}';
    final ({int status, Map<String, dynamic> json}) first = await call(
      'DELETE',
      videoPath,
    );
    expect(first.status, 200);
    expect(first.json, <String, Object?>{'ok': true});

    final ({int status, Map<String, dynamic> json}) again = await call(
      'DELETE',
      videoPath,
    );
    expect(again.status, 404);

    // 同一个键、别的种类：不存在，不能误删书记录以外的东西。
    expect(
      (await call(
        'DELETE',
        '$kAdminProgressOnlyPath/audiobook/${Uri.encodeComponent(bookKey)}',
      )).status,
      404,
    );

    final ({int status, Map<String, dynamic> json}) book = await call(
      'DELETE',
      '$kAdminProgressOnlyPath/book/${Uri.encodeComponent(bookKey)}',
    );
    expect(book.status, 200);

    final (:int status, :Map<String, dynamic> json) = await call(
      'GET',
      kAdminProgressOnlyPath,
    );
    expect(status, 200);
    expect(json['count'], 1);
    expect(
      (json['records'] as List).map((Object? r) => (r! as Map)['key']),
      <String>[audiobookKey],
    );
  });

  test('在线源漫画章记录：一部作品一行（作品名、章数、已读数），按 manga_chapters 删整部', () async {
    const String mangaKey = 'mihon-0123456789abcdef0123456789abcdef';
    final int now = DateTime.now().millisecondsSinceEpoch;
    final MangaChapterProgressMerge created = await svc
        .mergeMangaChapterProgressChecked(
          mangaKey,
          <String, RemoteMangaChapterState>{
            '/chapter/1': RemoteMangaChapterState(
              lastPage: 19,
              lastFraction: -1,
              pageCount: 20,
              readAt: now - 5000,
              updatedAtMs: now - 5000,
            ),
            '/chapter/2': RemoteMangaChapterState(
              lastPage: 4,
              lastFraction: -1,
              pageCount: null,
              readAt: null,
              updatedAtMs: now - 4000,
            ),
          },
          createProgressOnly: true,
          title: '作品 A',
        );
    expect(created.states, hasLength(2));

    final ({int status, Map<String, dynamic> json}) list = await call(
      'GET',
      kAdminProgressOnlyPath,
    );
    expect(list.json['count'], 1);
    final Map<Object?, Object?> row =
        (list.json['records'] as List).single! as Map<Object?, Object?>;
    expect(row['kind'], 'manga_chapters');
    expect(row['key'], mangaKey);
    expect(row['title'], '作品 A');
    expect(row['chapterCount'], 2);
    expect(row['readChapterCount'], 1);
    expect(row['updatedAtMs'], now - 4000);

    final String path =
        '$kAdminProgressOnlyPath/manga_chapters/${Uri.encodeComponent(mangaKey)}';
    expect((await call('DELETE', path)).status, 200);
    expect((await call('DELETE', path)).status, 404);
    expect(await db.getProgressOnlyMangaChapters(mangaKey), isEmpty);
    expect((await call('GET', kAdminProgressOnlyPath)).json['count'], 0);
  });

  test('删除：不认识的种类 400，缺 key 404', () async {
    expect(
      (await call('DELETE', '$kAdminProgressOnlyPath/manga/x')).status,
      400,
    );
    expect((await call('DELETE', '$kAdminProgressOnlyPath/book/')).status, 404);
    expect((await call('DELETE', '$kAdminProgressOnlyPath/book')).status, 404);
  });

  group('库服务不支持 progress-only', () {
    final AdminProgressOnly unsupported = AdminProgressOnly(
      () => _NoProgressOnlyHost(),
    );

    Future<({int status, Map<String, dynamic> json})> direct(
      String method,
      String path,
    ) async {
      final shelf.Response? r = await unsupported.route(
        method,
        path,
        shelf.Request(method, Uri.parse('http://localhost$path')),
      );
      expect(r, isNotNull);
      return (
        status: r!.statusCode,
        json: Map<String, dynamic>.from(
          jsonDecode(await r.readAsString())! as Map,
        ),
      );
    }

    test('列表回 supported: false 的空表', () async {
      final (:int status, :Map<String, dynamic> json) = await direct(
        'GET',
        kAdminProgressOnlyPath,
      );
      expect(status, 200);
      expect(json['supported'], isFalse);
      expect(json['records'], isEmpty);
    });

    test('删除回 409 progress_only_unsupported', () async {
      final (:int status, :Map<String, dynamic> json) = await direct(
        'DELETE',
        '$kAdminProgressOnlyPath/book/x',
      );
      expect(status, 409);
      expect(json['error'], kAdminProgressOnlyUnsupported);
    });

    test('别的方法 / 路径不归它管（交回 admin API 的 404）', () async {
      expect(
        await unsupported.route(
          'POST',
          kAdminProgressOnlyPath,
          shelf.Request('POST', Uri.parse('http://localhost/x')),
        ),
        isNull,
      );
      expect(
        await unsupported.route(
          'GET',
          '/api/admin/progress-onlyx',
          shelf.Request('GET', Uri.parse('http://localhost/x')),
        ),
        isNull,
      );
    });
  });

  group('WebUI「仅进度记录」页', () {
    String section() {
      final int start = adminWebUiHtml.indexOf('<section id="s-progress">');
      final int end = adminWebUiHtml.indexOf('</section>', start);
      expect(start, isNonNegative);
      return adminWebUiHtml.substring(start, end);
    }

    test('一个导航项、一个 section、一套 loadProgressOnly', () {
      expect(
        '<button class="nav-item" data-s="progress">'.allMatches(
          adminWebUiHtml,
        ),
        hasLength(1),
      );
      expect(
        '<section id="s-progress">'.allMatches(adminWebUiHtml),
        hasLength(1),
      );
      expect(
        'async function loadProgressOnly('.allMatches(adminWebUiHtml),
        hasLength(1),
      );
      expect(section(), contains('id="po-count"'));
      expect(section(), contains('id="po-list"'));
      expect(section(), contains('id="btn-po-refresh"'));
    });

    test('清单只在进页 / 刷新 / 删除后拉，不跟轮询', () {
      expect(
        adminWebUiHtml,
        contains(
          'progress:async()=>{ if(!poLoaded) await loadProgressOnly(); }',
        ),
      );
      expect(adminWebUiHtml, contains("if (s==='progress') poLoaded=false;"));
    });

    test('删除先确认（危险样式），kind 与 key 都 URL 编码，键进 HTML 一律转义', () {
      expect(
        adminWebUiHtml,
        contains(
          "if(!await ask(T('删除「{0}」的进度记录？仍留着这个条目的设备下次同步时会重新建立。', "
          'b.dataset.poLabel), true)) return;',
        ),
      );
      expect(
        adminWebUiHtml,
        contains(
          "await del('progress-only/'+encodeURIComponent(b.dataset.poKind)+'/'+"
          'encodeURIComponent(b.dataset.poKey));',
        ),
      );
      expect(
        adminWebUiHtml,
        contains(r'<span class="mono po-key">${esc(x.key)}</span>'),
      );
      expect(
        adminWebUiHtml,
        contains(
          r'data-po-kind="${esc(x.kind)}" data-po-key="${esc(x.key)}" '
          r'data-po-label="${esc(x.title||x.key)}"',
        ),
      );
    });

    test('在线源漫画：种类标签、章数位置、作品名转义后放在键上面', () {
      expect(adminWebUiHtml, contains("manga_chapters:[T('在线源漫画'),'manga']"));
      expect(
        adminWebUiHtml,
        contains(
          "r.kind==='manga_chapters' ? T('{0} 章 · 已读 {1}', "
          'r.chapterCount??0, r.readChapterCount??0)',
        ),
      );
      expect(
        adminWebUiHtml,
        contains(r'<div class="po-key">${esc(x.title)}</div>'),
      );
    });

    test('页面按语言出得来、不留占位', () {
      for (final String lang in <String>[
        ServerConfig.languageEnglish,
        ServerConfig.languageChinese,
      ]) {
        final String html = renderAdminWebUi(lang);
        expect(html, contains('<section id="s-progress">'));
        expect(html, isNot(contains('__FUSHI_')));
      }
    });
  });
}
