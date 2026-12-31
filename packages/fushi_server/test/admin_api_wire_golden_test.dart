import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

/// admin API 的线上回包对照（架构重构 C2）。
///
/// 基线（`test/goldens/admin_api_wire*.txt`、`admin_ops_wire.txt`）在**合并基点的
/// develop** 上录：手写 `switch` + `_forward` 伪请求那一版（当前一份录自 7f784b6536，单独
/// 提交，之后在分支上重录、两份逐字节相同）。本分支与 develop 的 admin 面没有有意变化：
/// 任何改动都必须让同一串请求得到同样的状态码、头与回包（WebUI、`fushi_server ctl`、
/// 远端 AI 助手都是这些端点的调用方）。
///
/// 在 develop 上重录：把本文件拷进 develop 的 checkout，只改一处——操作目录面的转发
/// `buildServerAdminOpCatalog(() => api.invoke)` 换回 develop 的 `api.handle`（develop 上
/// 操作目录经伪请求转发进 `handle`，本分支经路由表的唯一入口 `invoke`）——再带
/// `FUSHI_ADMIN_WIRE_WRITE=1` 跑；其余请求、规整、比对逐字相同。
///
/// - HTTP 面：一串请求打到 [AdminApi.handle]，覆盖每条端点的成功 / 拒绝路径，外加
///   坏 JSON、非对象 body、未知路由、路径段转义。
/// - HTTP 面的边角（`admin_api_wire_edges.txt`）：带路径参数的每条端点 × 多段 id、
///   转义过的 `/`、坏的百分号转义、含 `%` 的 id、空 id，各配三种 body
///   （没有、坏 JSON、不是对象）；每条收 body 的端点 × 坏 body；尾斜杠 / 连续斜杠；
///   备份进行中再发起。这些输入定的是「路径段怎么取、解不解码、几种错误同时成立时先
///   报哪个」，同样在改路由表之前录。
/// - 操作目录面：`server.*` 每条操作经 [OpInvoker] 调一遍（用户身份带全表态参数、
///   模型身份不带），记结果或 [CtlFailure]；可撤销的再撤销一次。
///
/// 只抹掉每次运行都不同的值（临时目录、时间、设备 id、任务 id），其余逐字节比。
/// 有意改回包时重录：`FUSHI_ADMIN_WIRE_WRITE=1 dart test test/admin_api_wire_golden_test.dart`，
/// 并在提交里说明改了哪条、为什么（wire 只增不改）。
const String _httpGolden = 'test/goldens/admin_api_wire.txt';
const String _opsGolden = 'test/goldens/admin_ops_wire.txt';
const String _edgesGolden = 'test/goldens/admin_api_wire_edges.txt';

/// 值每次运行都不同的键：值换成 `<键名>`。
const Set<String> _volatileKeys = <String>{
  'deviceId',
  'fingerprint',
  'startedAt',
  'finishedAt',
  'uptimeSeconds',
  'taskId',
  'listen',
  'lastScanAt',
  'modifiedAt',
  'createdAt',
  'updatedAt',
  'expiresInSeconds',
  'uri',
  'freeBytes',
  'totalBytes',
  'diskBytes',
  'version',
};

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_wire_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    EpubStorage.debugBaseDirectoryOverride = null;
    // 存储占用把「本进程的会话临时目录」算进缓存类目。那个目录按进程唯一，同一进程里并发
    // 跑的别的测试文件也往里写，基线不能随它们变：换成这个测试自己的临时根（只在本 isolate
    // 生效）。
    debugScratchRootOverride = Directory(p.join(tmp.path, 'scratch'))
      ..createSync();
  });

  tearDown(() async {
    await db.close();
    engineLog = const StderrEngineLogSink();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    AudiobookStorage.documentsRootResolver = null;
    debugScratchRootOverride = null;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<AdminApi> build() async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok', deviceName: 'wire-test');
    await config.save(configFile);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerLog log = ServerLog(file: File(p.join(tmp.path, 'server.log')));
    // 每次 build 都是一套新宿主：引擎装配一个 isolate 只许装一次，换装配先复位。
    resetEngineBindings();
    installServerHostBindings(config: config, paths: paths, log: log);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
    );
    return AdminApi(
      AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: log,
        db: db,
        identity: identity,
        host: host,
        startedAt: DateTime.now(),
      ),
    );
  }

  String scrubText(String text) {
    String out = text;
    for (final String root in <String>{
      // JSON 文本里的反斜杠是转义过的。
      tmp.path.replaceAll(r'\', r'\\'),
      tmp.path,
      tmp.path.replaceAll(r'\', '/'),
      tmp.resolveSymbolicLinksSync(),
    }) {
      out = out.replaceAll(root, '<TMP>');
    }
    return out
        .replaceAll(r'\', '/')
        .replaceAll(
          RegExp(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z?'),
          '<TIME>',
        )
        // 没给 id 的库根：`lib<毫秒时间戳>`。
        .replaceAll(RegExp(r'lib\d{10,}'), '<LIBID>')
        .replaceAll(RegExp(r'task-[0-9a-z-]+'), '<TASK>');
  }

  Object? scrub(Object? value, [String? key]) {
    if (key != null && _volatileKeys.contains(key) && value != null) {
      return '<$key>';
    }
    if (value is Map) {
      return <String, Object?>{
        for (final MapEntry<Object?, Object?> e in value.entries)
          '${e.key}': scrub(e.value, '${e.key}'),
      };
    }
    if (value is List) {
      return <Object?>[for (final Object? e in value) scrub(e)];
    }
    if (value is String) return scrubText(value);
    return value;
  }

  String renderBody(String text) {
    if (text.isEmpty) return '';
    try {
      return jsonEncode(scrub(jsonDecode(text)));
    } on FormatException {
      return scrubText(text);
    }
  }

  void compare(String path, String raw) {
    // 行尾空白与文件尾空行不进基线（`git diff --check`）。
    final String rendered =
        '${raw.split('\n').map((String l) => l.trimRight()).join('\n').trimRight()}\n';
    final File file = File(path);
    if (Platform.environment['FUSHI_ADMIN_WIRE_WRITE'] == '1') {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(rendered);
      return;
    }
    expect(
      rendered,
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      reason:
          'admin 回包与基线不一致（$path）。这些端点的调用方是 WebUI、fushi_server ctl '
          '与远端 AI 助手：回包只增不改。',
    );
  }

  Future<void> hitInto(
    AdminApi api,
    StringBuffer out,
    String method,
    String path, {
    Object? body,
  }) async {
    final String? text = body == null
        ? null
        : body is String
        ? body
        : jsonEncode(body);
    final shelf.Response r = await api.handle(
      shelf.Request(
        method,
        Uri.parse('http://localhost$path'),
        body: text,
        headers: text == null
            ? null
            : const <String, String>{'Content-Type': 'application/json'},
      ),
    );
    final List<String> headers = <String>[
      for (final String name in <String>[
        'content-type',
        'cache-control',
        'content-disposition',
        kCtlIgnoredParamsHeader,
      ])
        if (r.headers[name] != null) '$name: ${r.headers[name]}',
    ];
    out
      ..writeln(
        // 请求回显与回包走同一条规整（先解 JSON 再规整）：对 JSON 文本直接做替换时，
        // Windows 路径分隔符转义成的 `\\` 会剩下一半，基线就只在录制的平台成立。
        '> $method ${scrubText(path)}${text == null ? '' : ' ${renderBody(text)}'}',
      )
      ..writeln('< ${r.statusCode} ${headers.join('; ')}')
      ..writeln(renderBody(await r.readAsString()))
      ..writeln();
  }

  test('HTTP 面：每条端点的状态码 / 头 / 回包与改路由表之前一致', () async {
    final AdminApi api = await build();
    final StringBuffer out = StringBuffer();

    Future<void> hit(String method, String path, {Object? body}) =>
        hitInto(api, out, method, path, body: body);

    final String lib = p.join(tmp.path, 'lib_video');

    // ── 状态 / 日志 / AI 会话 ──
    await hit('GET', '/api/admin/status');
    await hit('POST', '/api/admin/status');
    await hit('GET', '/api/admin/ai/sessions');
    await hit('GET', '/api/admin/ai/sessions/no%2Fsuch');
    // ── 配对 ──
    await hit('GET', '/api/admin/pairing');
    await hit('POST', '/api/admin/pairing/unlock');
    await hit('POST', '/api/admin/pairing/unlock', body: 'not json');
    await hit('POST', '/api/admin/pairing/link');
    await hit(
      'PUT',
      '/api/admin/pairing/peers/peer%20one/owner',
      body: <String, Object?>{'owner': true},
    );
    await hit(
      'PUT',
      '/api/admin/pairing/peers/peer1/owner',
      body: <String, Object?>{'owner': 'yes'},
    );
    await hit('PUT', '/api/admin/pairing/peers/peer1/owner', body: '[1]');
    await hit('PUT', '/api/admin/pairing/peers/peer1/owner', body: '{bad');
    await hit('DELETE', '/api/admin/pairing/peers/peer1');
    await hit('GET', '/api/admin/pairing/extensions');
    await hit(
      'POST',
      '/api/admin/pairing/extensions',
      body: <String, Object?>{'name': 5},
    );
    await hit(
      'POST',
      '/api/admin/pairing/extensions',
      body: <String, Object?>{'name': 'a\nb'},
    );
    await hit(
      'POST',
      '/api/admin/pairing/extensions',
      body: <String, Object?>{'name': 'x' * 65},
    );
    await hit('DELETE', '/api/admin/pairing/extensions/legacy-extension-no');
    // ── 库 ──
    await hit('GET', '/api/admin/libraries');
    await hit('POST', '/api/admin/libraries', body: <String, Object?>{});
    await hit(
      'POST',
      '/api/admin/libraries',
      body: <String, Object?>{'path': lib, 'kind': 'music'},
    );
    await hit(
      'POST',
      '/api/admin/libraries',
      body: <String, Object?>{
        'path': lib,
        'kind': 'video',
        'id': 'v1',
        'extra': 1,
      },
    );
    await hit(
      'POST',
      '/api/admin/libraries',
      body: <String, Object?>{'path': lib, 'kind': 'video', 'id': 'v1'},
    );
    await hit('GET', '/api/admin/libraries');
    await hit('DELETE', '/api/admin/libraries/nope');
    await hit('DELETE', '/api/admin/libraries/v1?purge=true');
    await hit(
      'POST',
      '/api/admin/libraries',
      body: <String, Object?>{'path': lib, 'kind': 'video', 'id': 'v 2'},
    );
    await hit('DELETE', '/api/admin/libraries/v%202');
    await hit('PUT', '/api/admin/libraries');
    // ── 扫描 / 任务 ──
    await hit('POST', '/api/admin/scan', body: <String, Object?>{'prune': 'x'});
    await hit('GET', '/api/admin/tasks');
    await hit('GET', '/api/admin/tasks/nope');
    await hit('GET', '/api/admin/jobs');
    await hit('DELETE', '/api/admin/jobs/j1');
    // ── 下载 ──
    await hit('GET', '/api/admin/downloads');
    await hit(
      'POST',
      '/api/admin/downloads',
      body: <String, Object?>{
        'magnet': 'magnet:?xt=urn:btih:abc',
        'title': 't',
      },
    );
    await hit('POST', '/api/admin/downloads/j%201/cancel');
    await hit('POST', '/api/admin/downloads/j1/retry');
    await hit('GET', '/api/admin/downloads/j1/subtitles');
    await hit('DELETE', '/api/admin/downloads/j1');
    // ── 订阅 ──
    await hit('GET', '/api/admin/subscriptions');
    await hit(
      'POST',
      '/api/admin/subscriptions',
      body: <String, Object?>{'title': 't'},
    );
    await hit('POST', '/api/admin/subscriptions/check');
    await hit(
      'POST',
      '/api/admin/subscriptions/s1/enable',
      body: <String, Object?>{'enabled': true},
    );
    await hit('POST', '/api/admin/subscriptions/s1/check');
    await hit('DELETE', '/api/admin/subscriptions/s1');
    // ── 资源索引器 ──
    await hit('GET', '/api/admin/resource-indexers');
    await hit('PUT', '/api/admin/resource-indexers', body: <String, Object?>{});
    await hit(
      'PUT',
      '/api/admin/resource-indexers',
      body: <String, Object?>{'torznab': 1},
    );
    await hit(
      'POST',
      '/api/admin/resource-indexers/bt-sites',
      body: <String, Object?>{},
    );
    await hit('POST', '/api/admin/resource-indexers/bt-sites/nope/reprobe');
    await hit(
      'PUT',
      '/api/admin/resource-indexers/bt-sites/nope',
      body: <String, Object?>{'name': 'n'},
    );
    await hit('DELETE', '/api/admin/resource-indexers/bt-sites/nope');
    // ── 模型 ──
    await hit('POST', '/api/admin/models/pull', body: <String, Object?>{});
    await hit(
      'POST',
      '/api/admin/models/pull',
      body: <String, Object?>{'model': 'xx-nope'},
    );
    // ── 设置 ──
    await hit('GET', '/api/admin/settings');
    await hit(
      'PUT',
      '/api/admin/settings',
      body: <String, Object?>{'scanPrune': false, 'subtitleLanguage': 'en'},
    );
    await hit(
      'PUT',
      '/api/admin/settings',
      body: <String, Object?>{'scanPrune': 'no'},
    );
    await hit('PUT', '/api/admin/settings', body: <String, Object?>{'p2p': 1});
    await hit('PUT', '/api/admin/settings', body: <String, Object?>{'ai': 3});
    await hit('PUT', '/api/admin/settings', body: '');
    await hit('GET', '/api/admin/settings');
    // ── Anki 落地 ──
    await hit('GET', '/api/admin/anki');
    await hit('POST', '/api/admin/anki/login', body: <String, Object?>{});
    await hit(
      'POST',
      '/api/admin/anki/logout',
      body: <String, Object?>{'discardUnsynced': true},
    );
    await hit('POST', '/api/admin/anki/sync');
    await hit('POST', '/api/admin/anki/refresh');
    await hit('PUT', '/api/admin/anki/settings', body: <String, Object?>{});
    await hit('PUT', '/api/admin/anki/external', body: <String, Object?>{});
    await hit(
      'POST',
      '/api/admin/anki/landing',
      body: <String, Object?>{'enabled': true},
    );
    await hit('POST', '/api/admin/anki/run');
    await hit('POST', '/api/admin/anki/retry');
    // ── 配置方案寄存 / p2p ──
    await hit('GET', '/api/admin/profiles');
    await hit('POST', '/api/admin/profiles/abc/share');
    await hit('POST', '/api/admin/profiles/7/share');
    await hit('DELETE', '/api/admin/profiles/7');
    await hit('GET', '/api/admin/p2p');
    // ── 上传（原始字节）──
    await hit('GET', '/api/admin/upload/folders');
    await hit('GET', '/api/admin/upload/folders?library=nope');
    await hit('GET', '/api/admin/upload?library=nope&path=a.mkv');
    await hit(
      'PUT',
      '/api/admin/upload?library=nope&path=a.mkv',
      body: 'bytes',
    );
    await hit(
      'POST',
      '/api/admin/libraries',
      body: <String, Object?>{'path': lib, 'kind': 'video', 'id': 'up'},
    );
    await hit('GET', '/api/admin/upload/folders?library=up');
    await hit('GET', '/api/admin/upload?library=up&path=a.mkv');
    await hit('PUT', '/api/admin/upload?library=up&path=a.txt', body: 'bytes');
    // ── 刮削 ──
    await hit('GET', '/api/admin/scrape/pending');
    await hit('POST', '/api/admin/scrape/sweep');
    await hit(
      'POST',
      '/api/admin/scrape/ai-identify',
      body: <String, Object?>{'id': 'w1'},
    );
    // ── 互联代调（流式转发）──
    await hit('GET', '/api/admin/host/library/videos');
    await hit('POST', '/api/admin/host/pair/start', body: <String, Object?>{});
    await hit('GET', '/api/admin/host/pair');
    // ── 备份 ──
    await hit('GET', '/api/admin/backups');
    await hit('GET', '/api/admin/backups/nope.zip');
    await hit(
      'DELETE',
      '/api/admin/backups/fushi_server-backup-20260101-000000.zip',
    );
    await hit('PUT', '/api/admin/backups');
    await hit(
      'POST',
      '/api/admin/backups',
      body: <String, Object?>{'documents': 'x'},
    );
    await hit('PATCH', '/api/admin/backups/nope.zip');
    // ── 复习（SRS）配置 ──
    await hit('GET', '/api/admin/srs');
    await hit(
      'PUT',
      '/api/admin/srs',
      body: <String, Object?>{'rolloverHour': 99},
    );
    await hit('PUT', '/api/admin/srs', body: '[]');
    await hit('PUT', '/api/admin/srs', body: '   ');
    await hit('GET', '/api/admin/srs/profiles');
    await hit(
      'POST',
      '/api/admin/srs/sync',
      body: <String, Object?>{'profile': 'x'},
    );
    await hit('GET', '/api/admin/srs/migration');
    await hit('POST', '/api/admin/srs/migration/start');
    await hit('POST', '/api/admin/srs/migration/cancel');
    await hit('GET', '/api/admin/srs/devices');
    await hit('GET', '/api/admin/srs/devices?profile=x');
    await hit(
      'POST',
      '/api/admin/srs/devices/trust',
      body: <String, Object?>{},
    );
    // ── 复习库内容（engine 共用路由）──
    await hit('GET', '/api/admin/srs/decks');
    await hit('GET', '/api/admin/srs/decks?profile=x');
    await hit('GET', '/api/admin/srs/stats');
    await hit(
      'POST',
      '/api/admin/srs/notes/search',
      body: <String, Object?>{'query': 'a'},
    );
    await hit('POST', '/api/admin/srs/notes/search', body: '[]');
    await hit('GET', '/api/admin/srs/nope');
    await hit('DELETE', '/api/admin/srs');
    // ── 词典 ──
    await hit('GET', '/api/admin/dictionaries');
    await hit('PUT', '/api/admin/dictionaries?name=a.txt', body: 'bytes');
    await hit(
      'PUT',
      '/api/admin/dictionaries/order',
      body: <String, Object?>{'names': 'x'},
    );
    await hit(
      'PUT',
      '/api/admin/dictionaries/order',
      body: <String, Object?>{'names': <String>[]},
    );
    await hit('POST', '/api/admin/dictionaries/reload');
    await hit('GET', '/api/admin/dictionaries/lookup');
    await hit('GET', '/api/admin/dictionaries/lookup?q=%E7%8C%AB');
    await hit(
      'PATCH',
      '/api/admin/dictionaries/no%20such',
      body: <String, Object?>{'hidden': true},
    );
    await hit('PATCH', '/api/admin/dictionaries/x', body: '[]');
    await hit('DELETE', '/api/admin/dictionaries/no%20such');
    await hit('POST', '/api/admin/dictionaries/x');
    // ── 未知 ──
    await hit('GET', '/api/admin/nope');
    await hit('GET', '/api/admin/');
    await hit('PATCH', '/api/admin/settings');
    await hit('GET', '/api/admin/logs');

    compare(_httpGolden, out.toString());
  });

  test('HTTP 面边角：路径段取法、解码、错误先后与改路由表之前一致', () async {
    final AdminApi api = await build();
    final StringBuffer out = StringBuffer();
    Future<void> hit(String method, String path, {Object? body}) =>
        hitInto(api, out, method, path, body: body);

    // 带路径参数的端点：方法、参数之前的字面、之后的字面。
    const List<(String, String, String)> withId = <(String, String, String)>[
      ('GET', '/api/admin/ai/sessions/', ''),
      ('PUT', '/api/admin/pairing/peers/', '/owner'),
      ('DELETE', '/api/admin/pairing/peers/', ''),
      ('DELETE', '/api/admin/pairing/extensions/', ''),
      ('DELETE', '/api/admin/libraries/', ''),
      ('GET', '/api/admin/tasks/', ''),
      ('DELETE', '/api/admin/jobs/', ''),
      ('POST', '/api/admin/downloads/', '/cancel'),
      ('POST', '/api/admin/downloads/', '/retry'),
      ('GET', '/api/admin/downloads/', '/subtitles'),
      ('DELETE', '/api/admin/downloads/', ''),
      ('POST', '/api/admin/subscriptions/', '/enable'),
      ('POST', '/api/admin/subscriptions/', '/check'),
      ('DELETE', '/api/admin/subscriptions/', ''),
      ('POST', '/api/admin/resource-indexers/bt-sites/', '/reprobe'),
      ('PUT', '/api/admin/resource-indexers/bt-sites/', ''),
      ('DELETE', '/api/admin/resource-indexers/bt-sites/', ''),
      ('POST', '/api/admin/profiles/', '/share'),
      ('DELETE', '/api/admin/profiles/', ''),
      ('GET', '/api/admin/backups/', ''),
      ('DELETE', '/api/admin/backups/', ''),
      ('PATCH', '/api/admin/dictionaries/', ''),
      ('DELETE', '/api/admin/dictionaries/', ''),
      ('GET', '/api/admin/srs/decks/', ''),
      ('GET', '/api/admin/srs/notes/', ''),
      ('DELETE', '/api/admin/srs/notes/', ''),
    ];
    const List<String> ids = <String>['a/b', 'a%2Fb', '%zz', 'x%25y', '', 'a/'];
    const List<String?> bodies = <String?>[null, '{bad', '[1]'];
    for (final (String method, String before, String after) in withId) {
      for (final String id in ids) {
        for (final String? body in bodies) {
          await hit(method, '$before$id$after', body: body);
        }
      }
    }

    // 收 body 的端点 × 坏 body。
    const List<(String, String)> withBody = <(String, String)>[
      ('POST', '/api/admin/libraries'),
      ('POST', '/api/admin/scan'),
      ('POST', '/api/admin/downloads'),
      ('POST', '/api/admin/subscriptions'),
      ('PUT', '/api/admin/resource-indexers'),
      ('POST', '/api/admin/resource-indexers/bt-sites'),
      ('POST', '/api/admin/models/pull'),
      ('PUT', '/api/admin/settings'),
      ('POST', '/api/admin/anki/login'),
      ('POST', '/api/admin/anki/logout'),
      ('PUT', '/api/admin/anki/settings'),
      ('PUT', '/api/admin/anki/external'),
      ('POST', '/api/admin/anki/landing'),
      ('POST', '/api/admin/scrape/ai-identify'),
      ('PUT', '/api/admin/srs'),
      ('POST', '/api/admin/srs/sync'),
      ('POST', '/api/admin/srs/devices/trust'),
      ('POST', '/api/admin/srs/migration/start'),
      ('POST', '/api/admin/srs/notes/search'),
      ('PUT', '/api/admin/dictionaries/order'),
      ('POST', '/api/admin/subscriptions/check'),
      ('POST', '/api/admin/pairing/link'),
      ('POST', '/api/admin/pairing/extensions'),
    ];
    for (final (String method, String path) in withBody) {
      for (final String body in <String>['{bad', '[1]', '"x"', '   ']) {
        await hit(method, path, body: body);
      }
    }

    // 字面路径：尾斜杠、连续斜杠、方法不对。
    for (final String path in <String>[
      '/api/admin/status/',
      '/api/admin//status',
      '/api/admin/libraries/',
      '/api/admin/srs/',
      '/api/admin/srs//decks',
      '/api/admin/backups/',
      '/api/admin/dictionaries/',
      '/api/admin/dictionaries/lookup/',
    ]) {
      for (final String method in <String>['GET', 'POST', 'DELETE']) {
        await hit(method, path);
      }
    }

    // 备份进行中再发起：先判「进行中」还是先读 body。
    await hit('POST', '/api/admin/backups', body: '{bad');
    await hit('POST', '/api/admin/backups', body: <String, Object?>{});
    await hit('POST', '/api/admin/backups', body: '{bad');
    await hit('POST', '/api/admin/backups', body: '[1]');
    await api.backups.pending;

    compare(
      _edgesGolden,
      out.toString().replaceAll(
        RegExp(r'fushi_server-backup-\d{8}-\d{6}(-\d+)?\.zip'),
        '<BACKUP>',
      ),
    );
  });

  test('操作目录面：server.* 每条操作的结果 / 拒绝 / 撤销与改路由表之前一致', () async {
    final AdminApi api = await build();
    // 与 headless_host 装配同形：订阅操作在进程内调同一个订阅门面（这里下载后端没起来，
    // 门面为 null）。
    final OpCatalog catalog = buildServerAdminOpCatalog(
      () => api.invoke,
      downloads: () => api.ctx.host.downloads,
      jobs: () => api.ctx.host.jobs,
      database: () => db,
      dictionaries: () => api.ctx.host.dictionaries,
      subscriptions: () => api.ctx.host.subscriptions,
    );
    final OpInvoker invoker = OpInvoker(catalog);
    final StringBuffer out = StringBuffer();
    final String lib = p.join(tmp.path, 'oplib');

    Object sample(OpParam param) => switch (param.type) {
      OpParamType.boolean => true,
      OpParamType.integer || OpParamType.number => 1,
      OpParamType.stringList => <String>['x1'],
      OpParamType.object => <String, Object?>{},
      OpParamType.objectList => <Object?>[],
      OpParamType.string =>
        param.name == 'path'
            ? lib
            : param.name == 'magnet'
            ? 'magnet:?xt=urn:btih:abc'
            : param.enumValues?.first ?? 'x1',
    };

    String describe(Object? error) => error is CtlFailure
        ? 'CtlFailure ${error.status} ${error.code} ${scrubText('${error.message}')}'
        : scrubText('$error');

    Future<void> call(
      FushiOp op,
      String label,
      Map<String, Object?> args, {
      required OpCaller caller,
      bool gates = false,
    }) async {
      out.writeln('> ${op.id} [$label] ${jsonEncode(scrub(args))}');
      try {
        final OpInvocation r = await invoker.invoke(
          op.id,
          args,
          caller: caller,
          captureUndo: op.undo != null,
          grantedGates: gates
              ? <String>{
                  for (final OpParam p in op.params)
                    if (p.userGate) p.name,
                }
              : const <String>{},
        );
        out.writeln('< ok ${jsonEncode(scrub(r.result))}');
        final OpUndoRecord? undo = r.undo;
        if (undo != null) {
          out.writeln(
            '  undo payload=${jsonEncode(scrub(undo.payload))} '
            'before=${scrubText('${undo.before}')} after=${scrubText('${undo.after}')}',
          );
          try {
            final OpUndoOutcome outcome = await op.undo!.revert(
              undo.storagePayload,
            );
            out.writeln('  revert ${outcome.status.name} ${outcome.message}');
          } on Object catch (e) {
            out.writeln('  revert threw ${describe(e)}');
          }
        }
      } on Object catch (e) {
        out.writeln('< ${describe(e)}');
      }
      out.writeln();
    }

    final List<FushiOp> ops = catalog.ops.toList()
      ..sort((FushiOp a, FushiOp b) => a.id.compareTo(b.id));
    for (final FushiOp op in ops) {
      final Map<String, Object?> required = <String, Object?>{
        for (final OpParam p in op.params)
          if (!p.userGate && (p.required || p.inPath)) p.name: sample(p),
      };
      final Map<String, Object?> all = <String, Object?>{
        for (final OpParam p in op.params)
          if (!p.userGate) p.name: sample(p),
      };
      out.writeln(
        '# ${op.id} ${op.decl.method} ${op.decl.pattern} risk=${op.risk.name} '
        'long=${op.longRunning} confirm=${op.confirm} undo=${op.undo != null} '
        'params=${op.params.map((OpParam p) => '${p.name}:${p.type.name}${p.required ? '!' : ''}${p.userGate ? '?gate' : ''}${p.inPath ? '@path' : ''}').join(',')}',
      );
      await call(
        op,
        'user+gates',
        required,
        caller: OpCaller.user,
        gates: true,
      );
      if (all.length != required.length) {
        await call(
          op,
          'user+gates all',
          all,
          caller: OpCaller.user,
          gates: true,
        );
      }
      if (op.params.any((OpParam p) => p.userGate)) {
        await call(op, 'model no gates', required, caller: OpCaller.model);
      }
      await call(
        op,
        'model unknown',
        <String, Object?>{...required, 'nope': 1},
        caller: OpCaller.model,
        gates: true,
      );
      // 模型把布尔 / 整数写成字符串：目录先转换，再交给实现。
      await call(
        op,
        'model stringly',
        <String, Object?>{
          for (final MapEntry<String, Object?> e in all.entries)
            e.key: e.value is bool || e.value is int ? '${e.value}' : e.value,
        },
        caller: OpCaller.model,
        gates: true,
      );
    }

    // 磁力链接带地址参数：模型发起的只许走先确认的那条。
    final FushiOp add = catalog['server.download.add']!;
    final FushiOp addWith = catalog['server.download.add-with-trackers']!;
    const Map<String, Object?> tracked = <String, Object?>{
      'magnet': 'magnet:?xt=urn:btih:abc&tr=udp%3A%2F%2Ft.example%3A1337',
      'title': 't',
    };
    await call(add, 'model tracked', tracked, caller: OpCaller.model);
    await call(add, 'user tracked', tracked, caller: OpCaller.user);
    await call(
      addWith,
      'model tracked no gate',
      tracked,
      caller: OpCaller.model,
    );
    await call(
      addWith,
      'model tracked gate',
      tracked,
      caller: OpCaller.model,
      gates: true,
    );
    await call(addWith, 'user tracked no gate', tracked, caller: OpCaller.user);
    // 「空串是一个值」的两处。
    await call(
      catalog['server.srs.mining-deck.set']!,
      'empty deck',
      <String, Object?>{'profile': 'x1', 'deck': ''},
      caller: OpCaller.model,
    );
    await call(
      catalog['server.settings.set']!,
      'empty subtitle language',
      <String, Object?>{'subtitleLanguage': ''},
      caller: OpCaller.model,
    );
    // 任务状态读数。
    for (final String id in <String>['server.scan', 'server.download.add']) {
      out.writeln('> $id taskStatus(nope)');
      try {
        final OpTaskStatus s = await catalog[id]!.taskStatus!('nope');
        out.writeln('< ${jsonEncode(scrub(s.toJson()))}');
      } on Object catch (e) {
        out.writeln('< ${describe(e)}');
      }
      out.writeln();
    }

    compare(_opsGolden, out.toString());
  });
}
