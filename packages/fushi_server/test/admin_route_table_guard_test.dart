import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_endpoints.dart';
import 'package:fushi_server/src/admin/admin_ops.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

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
    installServerHostBindings(config: config, paths: paths, log: log);
    final ServerPrefs prefs = ServerPrefs(db);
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

  test('原始端点只有上传 / 互联代调 / 备份下载 / 词典导入，且都不进目录', () {
    expect(
      <String>[
        for (final OpSpec spec in api.endpoints)
          if (spec.raw) spec.id,
      ]..sort(),
      <String>[
        AdminEndpoints.backupDownload.id,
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
      'web_kit.dart',
      'web_kit.g.dart',
    };
    final Map<String, RegExp> banned = <String, RegExp>{
      '路径字面量（端点路径只在 admin_endpoints.dart 里写一次）': RegExp(r'''['"]/api/admin'''),
      '手写的 (method, path) 分发': RegExp(r'switch\s*\(\s*\(\s*method\s*,\s*path'),
      '手切路径': RegExp(r'path\.(startsWith|endsWith|substring)\('),
      '`_forward` 转发层': RegExp(r'\b_forward(Only)?\('),
    };
    final List<String> violations = <String>[];
    for (final FileSystemEntity f in Directory('lib/src/admin').listSync()) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final String name = p.basename(f.path);
      if (exempt.contains(name)) continue;
      final List<String> lines = f.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        for (final MapEntry<String, RegExp> rule in banned.entries) {
          if (rule.value.hasMatch(line)) {
            violations.add('$name:${i + 1} ${rule.key}：${line.trim()}');
          }
        }
        // 互联代调把请求改道给互联 host，是唯一一处要新建 shelf.Request 的地方。
        if (line.contains('shelf.Request(') && name != 'admin_api.dart') {
          violations.add('$name:${i + 1} 拼 shelf.Request：${line.trim()}');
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

  test('路径段里的 id 一律 URI 解码（以前 jobs / downloads 的删除漏了解码）', () async {
    // `DELETE /api/admin/libraries/<id>` 与 `DELETE /api/admin/jobs/<id>` 同一种写法、
    // 同一个匹配器：带空格的 id 编码后传进来，处理器拿到的是解码后的值。
    expect(
      ServerOps.libraryRemove.fillPath(<String, String>{'id': 'my lib'}),
      '/api/admin/libraries/my%20lib',
    );
    final CtlRoute route = api.routes.firstWhere(
      (CtlRoute r) =>
          r.method == 'DELETE' && r.pattern == ServerOps.jobDelete.pattern,
    );
    expect(route.match('/api/admin/jobs/a%20b'), <String, String>{'id': 'a b'});
  });
}
