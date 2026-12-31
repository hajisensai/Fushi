import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/dictionary_host.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

/// 词典翻阅在无头服务端上（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §8，
/// `docs/agent/server-parity-gaps.md`）：`server.dictionary.headwords.search` /
/// `server.dictionary.article.get` 是 engine 里与 app 共用的那一份实现，经 admin 路由与服务端
/// 操作目录两个面都能调；启动期补写（redirect 标记 / 样式表标记 / 翻阅键表）与 app 同一处，键表
/// 那一步跟随翻阅功能开关。
///
/// 走真原生库（fushidicts_ffi 是硬依赖，缺库这一组直接失败）：经 admin 导入一本最小的 DSL
/// （简单词典，导入时就写好 `headwords.index`）。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_dict_browse_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  /// 起一台 host（[start] 为 false 时不起：`ctx.host.dictionaries` 为 null，词典引擎随互联主机起停）。
  Future<({AdminApi api, HeadlessHost host})> build({bool start = true}) async {
    ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok');
    if (start) {
      config = config.copyWith(port: 0, bind: '127.0.0.1', tls: false);
    }
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
      dictionaryHost: start
          ? ServerDictionaryHost(
              db: db,
              dictionaryResourceRoot: paths.dictionaryResources,
            )
          : null,
    );
    if (start) {
      await paths.ensureLayout();
      await host.start();
    }
    final AdminContext ctx = AdminContext(
      config: config,
      configFile: configFile,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
      db: db,
      identity: identity,
      host: host,
      startedAt: DateTime.now(),
    );
    return (api: AdminApi(ctx), host: host);
  }

  Future<({int status, Map<String, dynamic> json})> call(
    AdminApi api,
    String method,
    String path, {
    Object? body,
    List<int>? bytes,
  }) async {
    final shelf.Response r = await api.handle(
      shelf.Request(
        method,
        Uri.parse('http://localhost/api/admin/$path'),
        body: bytes ?? (body == null ? null : jsonEncode(body)),
        headers: bytes == null
            ? const <String, String>{}
            : <String, String>{
                'content-type': 'application/octet-stream',
                'content-length': '${bytes.length}',
              },
      ),
    );
    return (
      status: r.statusCode,
      json: Map<String, dynamic>.from(
        jsonDecode(await r.readAsString())! as Map,
      ),
    );
  }

  /// 一本最小的 DSL（UTF-8）：词头 → 释义。
  List<int> dsl(String name, Map<String, String> entries) => utf8.encode(
    '#NAME "$name"\n'
    '#INDEX_LANGUAGE "Japanese"\n'
    '#CONTENTS_LANGUAGE "English"\n\n'
    '${entries.entries.map((MapEntry<String, String> e) => '${e.key}\n\t[m1]${e.value}[/m]\n').join('\n')}',
  );

  Future<void> importDsl(
    AdminApi api,
    String name,
    Map<String, String> e,
  ) async {
    final ({int status, Map<String, dynamic> json}) r = await call(
      api,
      'PUT',
      'dictionaries?filename=${Uri.encodeQueryComponent('$name.dsl')}',
      bytes: dsl(name, e),
    );
    expect(r.status, 200, reason: '${r.json}');
  }

  String query(Map<String, String> params) => params.entries
      .map(
        (MapEntry<String, String> e) =>
            '${e.key}=${Uri.encodeQueryComponent(e.value)}',
      )
      .join('&');

  test('词典引擎没起：两个操作都回 409（与试查同一句），不假装空结果', () async {
    final (:AdminApi api, host: _) = await build(start: false);
    for (final String path in <String>[
      'dictionaries/headwords?${query(<String, String>{'query': '食'})}',
      'dictionaries/article?${query(<String, String>{'dictionary': 'X', 'headword': 'Y'})}',
    ]) {
      final ({int status, Map<String, dynamic> json}) r = await call(
        api,
        'GET',
        path,
      );
      expect(r.status, 409, reason: path);
      expect(r.json['error'], 'dictionary engine unavailable');
      expect(r.json['reason'], 'dictionary_engine_unavailable');
    }
  });

  test('真原生库：检索按服务端清单与「默认关」、点名可查关掉的、取词条去标签；找不到 404', () async {
    final (:AdminApi api, :HeadlessHost host) = await build();
    addTearDown(host.stop);
    await importDsl(api, 'BrowseDict', <String, String>{
      '食べる': 'to eat',
      '食べ物': 'food',
      '飲む': 'to drink',
    });
    await importDsl(api, 'OffDict', <String, String>{'食事': 'meal'});
    expect(
      (await call(
        api,
        'PATCH',
        'dictionaries/OffDict',
        body: <String, Object?>{'defaultEnabled': false},
      )).status,
      200,
    );
    expect(
      (await call(
        api,
        'PATCH',
        'dictionaries/BrowseDict',
        body: <String, Object?>{'displayName': 'Browse (shown)'},
      )).status,
      200,
    );

    final ({int status, Map<String, dynamic> json}) search = await call(
      api,
      'GET',
      'dictionaries/headwords?${query(<String, String>{'query': '食'})}',
    );
    expect(search.status, 200, reason: '${search.json}');
    expect(search.json['match'], 'prefix');
    final List<Map<String, dynamic>> groups =
        (search.json['dictionaries'] as List).cast<Map<String, dynamic>>();
    expect(groups.map((Map<String, dynamic> g) => g['name']), <String>[
      'BrowseDict',
    ], reason: '默认关的 OffDict 不在默认检索里');
    expect(groups.single['displayName'], 'Browse (shown)');
    expect(groups.single['total'], 2);
    expect(
      (groups.single['headwords'] as List).map(
        (Object? h) => (h! as Map<String, dynamic>)['headword'],
      ),
      unorderedEquals(<String>['食べる', '食べ物']),
    );
    expect(search.json['notReady'], isEmpty);

    // 点名：默认关的词典照样能查（点名就是这次的选择）。
    final ({int status, Map<String, dynamic> json}) named = await call(
      api,
      'GET',
      'dictionaries/headwords?${query(<String, String>{'query': '食', 'dictionaries': 'OffDict'})}',
    );
    expect(named.status, 200, reason: '${named.json}');
    final Map<String, dynamic> offGroup =
        (named.json['dictionaries'] as List).single as Map<String, dynamic>;
    expect(offGroup['name'], 'OffDict');
    expect(offGroup['total'], 1);

    // exact：只要与查询相等的词头。
    final ({int status, Map<String, dynamic> json}) exact = await call(
      api,
      'GET',
      'dictionaries/headwords?${query(<String, String>{'query': '食べる', 'match': 'exact'})}',
    );
    expect(exact.status, 200, reason: '${exact.json}');
    expect(exact.json['match'], 'exact');
    expect(
      ((exact.json['dictionaries'] as List).single
          as Map<String, dynamic>)['total'],
      1,
    );

    final ({int status, Map<String, dynamic> json}) article = await call(
      api,
      'GET',
      'dictionaries/article?${query(<String, String>{'dictionary': 'Browse (shown)', 'headword': '食べる'})}',
    );
    expect(article.status, 200, reason: '${article.json}');
    expect(article.json['dictionary'], 'BrowseDict', reason: '按显示名也能点名');
    expect(article.json['truncated'], isFalse);
    final List<Map<String, dynamic>> records = (article.json['records'] as List)
        .cast<Map<String, dynamic>>();
    expect(records.single['text'], contains('to eat'));
    expect(records.single.containsKey('html'), isFalse);

    final ({int status, Map<String, dynamic> json}) noWord = await call(
      api,
      'GET',
      'dictionaries/article?${query(<String, String>{'dictionary': 'BrowseDict', 'headword': '走る'})}',
    );
    expect(noWord.status, 404);
    expect(
      noWord.json['error'],
      contains('server.dictionary.headwords.search'),
    );
    expect(
      (await call(
        api,
        'GET',
        'dictionaries/article?${query(<String, String>{'dictionary': 'Nope', 'headword': '食べる'})}',
      )).status,
      404,
    );
  });

  test('服务端操作目录带这两个只读操作，进程内调用与 admin 路由同一个结果', () async {
    final (:AdminApi api, :HeadlessHost host) = await build();
    addTearDown(host.stop);
    await importDsl(api, 'CatalogDict', <String, String>{'猫': 'cat'});
    final OpCatalog catalog = buildServerAdminOpCatalog(
      () => api.invoke,
      downloads: () => null,
      jobs: () => null,
      database: () => throw StateError('unused'),
      dictionaries: () => host.dictionaries,
    );
    for (final OpSpec spec in <OpSpec>[
      ServerDictionaryOps.headwordsSearch,
      ServerDictionaryOps.articleGet,
    ]) {
      final FushiOp? op = catalog[spec.id];
      expect(op, isNotNull, reason: spec.id);
      expect(op!.decl.risk, OpRisk.read, reason: spec.id);
    }
    final OpInvocation run = await OpInvoker(catalog).invoke(
      ServerDictionaryOps.articleGet.id,
      <String, Object?>{'dictionary': 'CatalogDict', 'headword': '猫'},
    );
    expect(jsonEncode(run.result), contains('cat'));
  });

  test('活动配置隐藏前缀用于搜索，D17 精确取词不受影响', () async {
    final (:AdminApi api, :HeadlessHost host) = await build();
    addTearDown(host.stop);
    await importDsl(api, 'Sample', <String, String>{
      'dog': 'canine',
      'dot': 'period',
    });
    await host.prefs.setPref(
      'dict_browse_hidden_key_prefixes',
      jsonEncode(<String, List<String>>{
        'Sample': <String>['dog'],
      }),
    );
    final search = await call(api, 'GET', 'dictionaries/headwords?query=do');
    expect(search.status, 200);
    expect(jsonEncode(search.json), isNot(contains('dog')));
    expect(jsonEncode(search.json), contains('dot'));
    final article = await call(
      api,
      'GET',
      'dictionaries/article?dictionary=Sample&headword=dog',
    );
    expect(article.status, 200);
    expect(jsonEncode(article.json), contains('canine'));
  });

  test('启动期补写：重启后补回 redirect 标记与翻阅键表；键表缺着时如实回未就绪', () async {
    final (:AdminApi api, :HeadlessHost host) = await build();
    await importDsl(api, 'OldDict', <String, String>{'犬': 'dog'});
    await host.dictionaries!.backfillsDone;
    final String dir = p.join(
      api.ctx.paths.dictionaryResources.path,
      'OldDict',
    );
    final File flag = File(p.join(dir, 'redirect_glossary.flag'));
    final File index = File(p.join(dir, 'headwords.index'));
    expect(flag.existsSync(), isTrue, reason: '导入端写好标记');
    expect(index.existsSync(), isTrue, reason: '导入端写好键表');
    await host.stop();
    // 模拟「那一步出现之前导入的」存量词典。
    flag.deleteSync();
    index.deleteSync();

    final (api: AdminApi again, host: HeadlessHost restarted) = await build();
    addTearDown(restarted.stop);
    await restarted.dictionaries!.backfillsDone;
    expect(flag.existsSync(), isTrue, reason: '启动期补写了 redirect 标记');
    expect(index.existsSync(), isTrue, reason: '启动期补建了翻阅键表');
    // 补建还没轮到这本时的样子：检索列进 notReady，取词条回 409。
    index.deleteSync();
    final ({int status, Map<String, dynamic> json}) search = await call(
      again,
      'GET',
      'dictionaries/headwords?${query(<String, String>{'query': '犬'})}',
    );
    expect(search.status, 200, reason: '${search.json}');
    expect(search.json['notReady'], <String>['OldDict']);
    final r = await call(
      again,
      'GET',
      'dictionaries/article?${query(<String, String>{'dictionary': 'OldDict', 'headword': '犬'})}',
    );
    expect(r.status, 409);
    expect(r.json['reason'], 'headword_index_not_ready');
  });

  test('Yomitan 词典不能翻阅：不算「未就绪」，点名才说明，取词条回 409', () async {
    final (:AdminApi api, :HeadlessHost host) = await build();
    await importDsl(api, 'Yomi', <String, String>{'犬': 'dog'});
    await host.dictionaries!.backfillsDone;
    await host.stop();
    // index.json 有 revision 的就是 Yomitan 词典。
    final File meta = File(
      p.join(api.ctx.paths.dictionaryResources.path, 'Yomi', 'index.json'),
    );
    meta.writeAsStringSync(
      jsonEncode(<String, Object?>{
        ...jsonDecode(meta.readAsStringSync()) as Map<String, Object?>,
        'revision': '1',
      }),
    );
    final (api: AdminApi again, host: HeadlessHost restarted) = await build();
    addTearDown(restarted.stop);
    await restarted.dictionaries!.backfillsDone;
    Future<Map<String, dynamic>> search(Map<String, String> q) async =>
        (await call(again, 'GET', 'dictionaries/headwords?${query(q)}')).json;
    final Map<String, dynamic> all = await search(<String, String>{
      'query': '犬',
    });
    for (final String key in <String>[
      'dictionaries',
      'notReady',
      'notBrowsable',
    ]) {
      expect(all[key], isEmpty, reason: key);
    }
    final Map<String, dynamic> named = await search(<String, String>{
      'query': '犬',
      'dictionaries': 'Yomi',
    });
    expect(named['notReady'], isEmpty);
    expect(named['notBrowsable'], <String>['Yomi']);
    final r = await call(
      again,
      'GET',
      'dictionaries/article?${query(<String, String>{'dictionary': 'Yomi', 'headword': '犬'})}',
    );
    expect(r.status, 409);
    expect(r.json['reason'], 'dictionary_not_browsable');
  });
}
