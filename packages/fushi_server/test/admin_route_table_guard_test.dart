import 'dart:io';

import 'package:args/args.dart';
import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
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

final RegExp _ctlRouteCtor = RegExp(r'\bCtlRoute(\.\w+)?\(');

/// 把注释换成等长空白（行号不变）：`//` 到行尾、`/* … */`；字符串里的不算注释。
String _maskComments(String src) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  String? quote;
  while (i < src.length) {
    final String c = src[i];
    final String next = i + 1 < src.length ? src[i + 1] : '';
    if (quote != null) {
      out.write(c);
      if (c == r'\' && i + 1 < src.length) {
        out.write(next);
        i += 2;
        continue;
      }
      if (c == quote || c == '\n') quote = null;
      i++;
    } else if (c == '/' && next == '/') {
      while (i < src.length && src[i] != '\n') {
        out.write(' ');
        i++;
      }
    } else if (c == '/' && next == '*') {
      final int end = src.indexOf('*/', i + 2);
      final int stop = end < 0 ? src.length : end + 2;
      for (; i < stop; i++) {
        out.write(src[i] == '\n' ? '\n' : ' ');
      }
    } else {
      if (c == "'" || c == '"') quote = c;
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// admin API 路由表的结构守卫（架构重构 C2）：同类问题再写就红。
///
/// 改路由表之前，一条 admin 端点的路径要写三遍——`admin_api.dart` 的大 `switch`
/// （`startsWith` / `substring` 手切 id）、`admin_ops.dart` 的描述、把调用序列化成假
/// shelf 请求转回 `switch` 的 `_forward`。现在每条端点是 admin_endpoints.dart 里的
/// 一个 [OpSpec]，路由表与 `server.*` 操作目录按对象引用它。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late AdminApi api;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_table_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok');
    await config.save(configFile);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerLog log = ServerLog(file: File(p.join(tmp.path, 'server.log')));
    // 每次 build 都是一套新宿主：引擎装配一个 isolate 只许装一次，换装配先复位。
    resetEngineBindings();
    installServerHostBindings(config: config, paths: paths, log: log);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    api = AdminApi(
      AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: log,
        db: db,
        identity: identity,
        host: HeadlessHost(
          srsRwkvHttpClient: noNetworkHttpClient,
          config: config,
          paths: paths,
          db: db,
          prefs: prefs,
          identity: identity,
        ),
        startedAt: DateTime.now(),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    engineLog = const StderrEngineLogSink();
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('server.* 每条操作都落在路由表里真有的端点上，且全是 OpSpec 声明的', () {
    final Set<String> mounted = <String>{
      for (final CtlRoute r in api.routes)
        if (!r.isRaw) '${r.method} ${r.pattern}',
    };
    final List<FushiOp> ops = buildServerAdminOps(() => api.invoke);
    expect(ops, isNotEmpty);
    for (final FushiOp op in ops) {
      expect(op.declared, isTrue, reason: '${op.id}：不许再用旧写法的描述 + 转发路由');
      expect(
        mounted,
        contains('${op.decl.method} ${op.decl.pattern}'),
        reason: '${op.id} 指向一条 admin 路由表里没有的端点',
      );
    }
  });

  test('端点 id 唯一、点分小写；不进目录的端点 bind 不出操作', () {
    final RegExp shape = RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9-]*)+$');
    final Set<String> ids = <String>{};
    for (final OpSpec spec in api.endpoints) {
      expect(shape.hasMatch(spec.id), isTrue, reason: spec.id);
      expect(spec.id, startsWith('server.'), reason: spec.id);
      expect(ids.add(spec.id), isTrue, reason: '端点 id 重复：${spec.id}');
      expect(spec.summary.trim(), isNotEmpty, reason: spec.id);
      // 登记入口（bindRoute / bindRaw）都已跑过同一道约束；这里对登记后的全表再过一遍，
      // 参数正式名 + 旧名撞名的声明进不了路由表。
      expect(() => validateOpSpec(spec), returnsNormally, reason: spec.id);
      if (!spec.exposeToAgent) {
        expect(
          () => spec.bind(handler: (OpArgs args) async => null),
          throwsArgumentError,
          reason: '${spec.id}：exposeToAgent: false 的端点不该能进操作目录',
        );
      }
    }
    // 进目录的操作 id 与路由表里「不进目录」的端点 id 不相交。
    final Set<String> opIds = <String>{
      for (final FushiOp op in buildServerAdminOps(() => api.invoke)) op.id,
    };
    for (final OpSpec spec in api.endpoints) {
      if (!spec.exposeToAgent) {
        expect(opIds, isNot(contains(spec.id)), reason: spec.id);
      }
    }
  });

  test('原始端点只有上传 / 互联代调 / 备份下载（整机 / 设备）/ 词典导入，且都不进目录', () {
    expect(
      <String>[
        for (final OpSpec spec in api.endpoints)
          if (spec.raw) spec.id,
      ]..sort(),
      <String>[
        AdminEndpoints.backupDownload.id,
        AdminEndpoints.deviceBackupDownload.id,
        AdminEndpoints.dictionaryImport.id,
        AdminEndpoints.hostProxy.id,
        AdminEndpoints.upload.id,
      ]..sort(),
      reason:
          '原始端点（处理器自己读写 shelf）只给字节流用。新增 JSON 端点走 '
          'AdminRouteTable.json，别拿 raw 绕过分发层。',
    );
    for (final OpSpec spec in api.endpoints) {
      if (spec.raw) expect(spec.exposeToAgent, isFalse, reason: spec.id);
    }
  });

  test('路径只在端点声明里写：admin 的实现文件不手切路径、不拼假请求', () {
    // admin_endpoints.dart 是声明；admin_server.dart 只认 `/api/admin/` 前缀做鉴权；
    // web_ui*.dart 是浏览器里跑的客户端脚本。其余都是实现。
    const Set<String> exempt = <String>{
      'admin_endpoints.dart',
      'admin_server.dart',
      'web_ui.dart',
      'web_ui_en.dart',
      'web_ui_assets.dart',
      'web_ui_backups.dart',
      'web_ui_device_backups.dart',
      'web_kit.dart',
      'web_kit.g.dart',
    };
    final Map<String, RegExp> banned = <String, RegExp>{
      '路径字面量（端点路径只在 admin_endpoints.dart 里写一次）': RegExp(r'''['"]/api/admin'''),
      '手写的 (method, path) 分发': RegExp(r'switch\s*\(\s*\(\s*method\s*,\s*path'),
      '手切路径': RegExp(r'path\.(startsWith|endsWith|substring)\('),
      '`_forward` 转发层': RegExp(r'\b_forward(Only)?\('),
      // 路径归分发器匹配：处理器拿到的是路径参数，不读请求的路径自己分发。
      '读请求路径自己分发': RegExp(r'\.url\.(path\b|pathSegments)'),
      '绕过路由入口直接取处理器': RegExp(r'\.(handler|rawHandler)\b'),
    };
    final List<String> violations = <String>[];
    for (final FileSystemEntity f in Directory('lib/src/admin').listSync()) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final String name = p.basename(f.path);
      if (exempt.contains(name)) continue;
      // 先掩掉注释（行注释、块注释、行尾注释）再按行扫。
      final List<String> lines = _maskComments(
        f.readAsStringSync(),
      ).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        for (final MapEntry<String, RegExp> rule in banned.entries) {
          if (rule.value.hasMatch(line)) {
            violations.add('$name:${i + 1} ${rule.key}：${line.trim()}');
          }
        }
        // 互联代调把请求改道给互联 host，是唯一一处要新建 shelf.Request 的地方。
        if (line.contains('shelf.Request(') && name != 'admin_api.dart') {
          violations.add('$name:${i + 1} 拼 shelf.Request：${line.trim()}');
        }
        // 路由只由路由表造（admin_wire.dart）：实现文件里不许自己 new 一条。
        if (_ctlRouteCtor.hasMatch(line) && name != 'admin_wire.dart') {
          violations.add('$name:${i + 1} 手写 CtlRoute：${line.trim()}');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
    expect(
      'shelf.Request('.allMatches(
        File('lib/src/admin/admin_api.dart').readAsStringSync(),
      ),
      hasLength(1),
      reason: 'admin_api.dart 里只有互联代调（_hostProxy）新建 shelf.Request',
    );
  });

  test('表里每条路由要么来自一个 OpSpec 端点声明，要么是 engine 的那批', () {
    final Set<CtlRoute> declared = Set<CtlRoute>.identity()
      ..addAll(<CtlRoute>[
        for (final OpSpec spec in api.endpoints) api.table.routeOf(spec)!,
      ]);
    final Set<CtlRoute> engine = api.table.engineRoutes;
    // engine 的四批：复习库（srsCtlRoutes）、订阅 / 下载任务 / 宿主任务（跨宿主共用的同一份
    // 声明，C3；下载任务的收窄视图 add-with-trackers 只进操作目录、不挂路由）。
    final List<String> sharedPatterns = <String>[
      for (final SubscriptionOpKind kind in SubscriptionOpMount.server.kinds)
        '${SubscriptionOpMount.server[kind]!.method} '
            '${SubscriptionOpMount.server[kind]!.pattern}',
      for (final DownloadOpKind kind in DownloadOpMount.server.routeKinds)
        '${DownloadOpMount.server[kind]!.method} '
            '${DownloadOpMount.server[kind]!.pattern}',
      for (final HostJobOpKind kind in HostJobOpMount.server.kinds)
        '${HostJobOpMount.server[kind]!.method} '
            '${HostJobOpMount.server[kind]!.pattern}',
    ];
    final Set<String> enginePatterns = <String>{
      for (final CtlRoute r in api.srsCtl.routes) '${r.method} ${r.pattern}',
      ...sharedPatterns,
    };
    for (final CtlRoute route in api.routes) {
      final bool fromEndpoint = declared.contains(route);
      final bool fromEngine = engine.contains(route);
      expect(
        fromEndpoint != fromEngine,
        isTrue,
        reason: '${route.method} ${route.pattern}：既不是端点声明也不是 engine 路由',
      );
      if (fromEngine) {
        expect(
          enginePatterns,
          contains('${route.method} ${route.pattern}'),
          reason: 'engine 入口只收 srsCtlRoutes、订阅 / 下载任务 / 宿主任务那四批',
        );
      }
    }
    expect(engine, hasLength(api.srsCtl.routes.length + sharedPatterns.length));
    // engine 入口只有复习库与「共用操作」（engineOps）两处调用；共用操作只登记订阅、
    // 下载任务与宿主任务三批。
    Set<String> callersOf(String pattern) => <String>{
      for (final FileSystemEntity f in Directory(
        'lib/src',
      ).listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            RegExp(pattern).hasMatch(_maskComments(f.readAsStringSync())))
          p.basename(f.path),
    };
    expect(callersOf(r'\.engine\('), <String>{'admin_srs_ctl.dart'});
    expect(callersOf(r'\.engineOps\('), <String>{
      'admin_subscriptions.dart',
      'admin_api.dart',
    });
  });

  test('ctl 命令表：打到已登记端点的命令必须经 op 引用声明，不手写路径', () {
    // 一条端点的路径、method、风险、参数表只在 OpSpec 里声明一次；命令表用
    // CtlCommandSpec(op:, call:) 引用它。这里用合成 argv 试拼每条自拼请求（build 写法）
    // 的命令，打到任何已登记端点（admin 端点声明 + 订阅 / 下载任务 / 宿主任务共用声明）
    // 就判红。互联代调（/api/admin/host/*rest）是原始端点、不算；复习库数据命令打的是
    // engine 的旧路由（srsCtlRoutes，没有 OpSpec），迁走之前留在 build 写法。
    final List<OpSpec> declared = <OpSpec>[
      ...api.endpoints,
      for (final SubscriptionOpKind kind in SubscriptionOpMount.server.kinds)
        SubscriptionOpMount.server[kind]!,
      for (final DownloadOpKind kind in DownloadOpMount.server.routeKinds)
        DownloadOpMount.server[kind]!,
      for (final HostJobOpKind kind in HostJobOpMount.server.kinds)
        HostJobOpMount.server[kind]!,
    ];
    // 透传命令：路径由用户在命令行上给出。
    const Set<String> passthrough = <String>{'raw', 'host'};
    final ArgParser parser = buildCtlParser();
    final List<String> duplicated = <String>[];
    final List<String> unprobed = <String>[];
    int probed = 0;
    for (final CtlCommandGroup group in kServerCtlGroups) {
      if (passthrough.contains(group.name)) continue;
      for (final CtlCommandSpec spec in group.commands) {
        if (spec.op != null) continue;
        // 纯多请求动作（上传、下载投递、互联任务）不经单条请求，路径取自声明或互联代调。
        if (spec.run != null && spec.runWhen == null) continue;
        final String label = '${group.name} ${spec.name}';
        final CtlRequestSpec? request = probeCtlRequest(
          spec,
          parser,
          surface: CtlSurface.server,
        );
        if (request == null) {
          unprobed.add(label);
          continue;
        }
        probed++;
        for (final OpSpec op in declared) {
          if (ctlRequestHitsOp(request, op)) {
            duplicated.add(
              '$label → ${request.method} ${request.path} 已由 ${op.id} 声明',
            );
          }
        }
      }
    }
    expect(probed, greaterThan(0));
    expect(
      unprobed,
      isEmpty,
      reason:
          '探针拼不出这些命令的请求（守卫看不到它们打到哪）：改成 op + call，'
          '或给 probeCtlRequest 补一种参数形状',
    );
    expect(
      duplicated,
      isEmpty,
      reason: '改成 CtlCommandSpec(op:, call:) 引用声明，删掉手写路径',
    );
  });

  test('admin 的路径按字面匹配：尾斜杠 / 连续斜杠回 404，不落到别的端点上', () async {
    Future<int> status(String method, String path) async => (await api.handle(
      shelf.Request(method, Uri.parse('http://localhost$path')),
    )).statusCode;
    expect(await status('GET', '/api/admin/libraries'), 200);
    expect(await status('GET', '/api/admin/libraries/'), 404);
    expect(await status('POST', '/api/admin/libraries/'), 404);
    expect(await status('GET', '/api/admin//libraries'), 404);
    expect(await status('GET', '/api/admin/ai/sessions/'), 404);
  });

  test('收窄视图：端点声明的键就是处理器真读的键，视图多传一个组目录时就抛', () {
    // 端点声明的每个键，处理器所在文件里都按字面读它（声明不是摆设）。
    for (final (OpSpec endpoint, String file) in <(OpSpec, String)>[
      (AdminEndpoints.settingsPut, 'lib/src/admin/admin_api.dart'),
      (AdminEndpoints.srsPut, 'lib/src/admin/admin_srs.dart'),
    ]) {
      expect(endpoint.params, isNotEmpty, reason: endpoint.id);
      final String src = _maskComments(File(file).readAsStringSync());
      for (final OpParam param in endpoint.params) {
        expect(
          src,
          contains("'${param.name}'"),
          reason: '${endpoint.id} 声明了 ${param.name}，$file 里却没有读它',
        );
      }
    }
    // 现有的收窄视图全部成立：组目录不抛。
    expect(buildServerAdminOps(() => api.invoke), isNotEmpty);
    // 核对在 expose 里（视图声明了端点不认的键 → ArgumentError）。
    expect(
      _maskComments(File('lib/src/admin/admin_ops.dart').readAsStringSync()),
      contains('if (endpoint != null && handler == null)'),
    );
  });

  test('路径段的解码按声明：libraries 解码；jobs / downloads 的删除保持存量的不解码', () async {
    // 路径写法声明在 OpSpec.paths 上、同一个匹配器执行。`DELETE /api/admin/jobs/<id>`
    // 与 `/downloads/<id>` 的存量行为是原样取路径段（wire 只增不改，声明成
    // `CtlPathStyle.spanRaw`）；其余带 id 的路由拿到的是解码后的值。
    expect(
      ServerOps.libraryRemove.fillPath(<String, String>{'id': 'my lib'}),
      '/api/admin/libraries/my%20lib',
    );
    CtlRoute routeOf(OpSpec spec) => api.routes.firstWhere(
      (CtlRoute r) => r.method == spec.method && r.pattern == spec.pattern,
    );
    expect(
      routeOf(ServerOps.libraryRemove).match('/api/admin/libraries/a%20b'),
      <String, String>{'id': 'a b'},
    );
    for (final (OpSpec spec, String path) in <(OpSpec, String)>[
      (ServerHostJobOps.delete, '/api/admin/jobs/a%20b'),
      (ServerDownloadOps.delete, '/api/admin/downloads/a%20b'),
    ]) {
      expect(spec.paths, CtlPathStyle.spanRaw, reason: spec.id);
      expect(routeOf(spec).match(path), <String, String>{
        'id': 'a%20b',
      }, reason: spec.id);
    }
  });

  test(
    'BUG-6249：所有 DELETE OpSpec（AdminEndpoints 与 ServerOps）必须显式声明非 read 的 risk',
    () {
      final List<OpSpec> all = <OpSpec>[
        ...api.endpoints,
        for (final SubscriptionOpKind kind in SubscriptionOpMount.server.kinds)
          SubscriptionOpMount.server[kind]!,
        for (final DownloadOpKind kind in DownloadOpMount.server.routeKinds)
          DownloadOpMount.server[kind]!,
        for (final HostJobOpKind kind in HostJobOpMount.server.kinds)
          HostJobOpMount.server[kind]!,
      ];
      final List<OpSpec> deletes = <OpSpec>[
        for (final OpSpec spec in all)
          if (spec.method == 'DELETE') spec,
      ];
      expect(deletes, isNotEmpty);
      for (final OpSpec spec in deletes) {
        expect(
          spec.risk,
          isNot(OpRisk.read),
          reason:
              '${spec.id} (${spec.method} ${spec.pattern}) 未显式声明 risk（默认成了 OpRisk.read），'
              '会导致 ctl 确认门失效',
        );
      }
    },
  );
}
