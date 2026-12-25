import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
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

/// 扫描根 kind 的一致性：admin API 新增库根、yaml 加载与扫描器分派认同一份
/// `kServerLibraryRootKinds`；`music` 明确拒绝并指向缺口文档；有声书根可「移除并清理」。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late File configFile;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_admin_kinds_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    EpubStorage.debugBaseDirectoryOverride = null;
  });

  tearDown(() async {
    await db.close();
    engineLog = const StderrEngineLogSink();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    AudiobookStorage.documentsRootResolver = null;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<({AdminApi api, AdminContext ctx})> build({
    List<LibraryRootConfig> libraries = const <LibraryRootConfig>[],
  }) async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(adminToken: 'tok', libraries: libraries);
    await config.save(configFile);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    resetEngineBindings();
    installServerHostBindings(
      config: config,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
    );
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
    return (api: AdminApi(ctx), ctx: ctx);
  }

  Future<({int status, Map<String, dynamic> json})> call(
    AdminApi api,
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final shelf.Response r = await api.handle(
      shelf.Request(
        method,
        Uri.parse('http://localhost$path'),
        body: body == null ? null : jsonEncode(body),
      ),
    );
    return (
      status: r.statusCode,
      json: Map<String, dynamic>.from(
        jsonDecode(await r.readAsString())! as Map,
      ),
    );
  }

  test('admin 新增库根：video / book / manga / audiobook 都收', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    for (final String kind in kServerLibraryRootKinds) {
      final (:int status, json: _) = await call(
        api,
        'POST',
        '/api/admin/libraries',
        <String, Object?>{
          'path': p.join(tmp.path, 'lib_$kind'),
          'kind': kind,
          'id': kind,
        },
      );
      expect(status, 200, reason: kind);
    }
    expect(
      ctx.config.libraries.map((LibraryRootConfig l) => l.kind.dbValue),
      kServerLibraryRootKinds,
    );
    // 写回的 yaml 能原样读回（加载校验与新增校验同一份清单）。
    final ServerConfig reloaded = await ServerConfig.load(configFile);
    expect(
      reloaded.libraries.map((LibraryRootConfig l) => l.kind.dbValue),
      kServerLibraryRootKinds,
    );
  });

  test('admin 新增 music 根：400，说明指向缺口文档；未知 kind 同样 400', () async {
    final (:AdminApi api, :AdminContext ctx) = await build();
    final ({int status, Map<String, dynamic> json}) music = await call(
      api,
      'POST',
      '/api/admin/libraries',
      <String, Object?>{'path': p.join(tmp.path, 'music'), 'kind': 'music'},
    );
    expect(music.status, 400);
    expect(music.json['error'], contains('docs/agent/server-parity-gaps.md'));
    final ({int status, Map<String, dynamic> json}) typo = await call(
      api,
      'POST',
      '/api/admin/libraries',
      <String, Object?>{'path': p.join(tmp.path, 'x'), 'kind': 'vidoe'},
    );
    expect(typo.status, 400);
    expect(typo.json['error'], contains('vidoe'));
    expect(ctx.config.libraries, isEmpty);
  });

  /// 工作目录下的一个临时目录（相对路径；系统临时目录在 Windows 上可能在另一个盘，写不成相对路径）。
  String workDirChild() {
    final Directory dir = Directory.current.createTempSync('.fushi_rel_');
    addTearDown(() => dir.deleteSync(recursive: true));
    return p.basename(dir.path);
  }

  // BUG-6486：相对路径会在服务端工作目录下建出空目录、登记成扫描根。
  test('admin 新增相对路径的库根：400，不建目录、不登记；yaml 里已登记的相对根照旧可用', () async {
    final String relative = p.join(workDirChild(), 'old');
    Directory(relative).createSync();
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(id: 'old', path: relative),
      ],
    );
    final String typed = p.join(p.dirname(relative), 'new');
    for (final String path in <String>[typed, './$typed', '~/Videos']) {
      final (:int status, :Map<String, dynamic> json) = await call(
        api,
        'POST',
        '/api/admin/libraries',
        <String, Object?>{'path': path, 'kind': 'video'},
      );
      expect(status, 400, reason: path);
      expect(json['error'], contains('absolute'));
    }
    expect(Directory(typed).existsSync(), isFalse);
    expect(Directory('~').existsSync(), isFalse);

    // 旧数据：登记着的相对根仍在、仍能扫描，新增别的根也不动它。
    final (status: int added, :Map<String, dynamic> json) = await call(
      api,
      'POST',
      '/api/admin/libraries',
      <String, Object?>{
        'path': p.join(tmp.path, 'abs'),
        'kind': 'video',
        'id': 'abs',
      },
    );
    expect(added, 200);
    final Map<Object?, Object?> old =
        (json['libraries'] as List<Object?>).first! as Map<Object?, Object?>;
    expect(old['path'], relative);
    expect(old['exists'], isTrue);
    expect((await ctx.scanLibraries()).errors, isEmpty);
  });

  test('撤销「移除库根」：yaml 里手写的相对根照样加得回来', () async {
    final String relative = workDirChild();
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'old',
          path: relative,
          kind: SourceLibraryKind.book,
        ),
      ],
    );
    final OpInvoker ops = OpInvoker(
      OpCatalog(buildServerAdminOps(() => api.invoke)),
    );
    final OpInvocation removed = await ops.invoke(
      'server.library.remove',
      <String, Object?>{'id': 'old'},
      captureUndo: true,
    );
    expect(ctx.config.libraries, isEmpty);
    final OpUndoOutcome outcome = await ops
        .catalog['server.library.remove']!
        .undo!
        .revert(removed.undo!.storagePayload);
    expect(outcome.status, OpUndoStatus.done);
    expect(ctx.config.libraries.single.id, 'old');
    expect(ctx.config.libraries.single.kind, SourceLibraryKind.book);
    expect(ctx.config.libraries.single.path, p.absolute(relative));
  });

  test('yaml 里的 music / 未知 kind：加载即报错，不会静默变成跳过的库根', () {
    for (final String kind in <String>['music', 'vidoe']) {
      expect(
        () => ServerConfig.parse(
          'libraries:\n  - id: m\n    path: /srv/x\n    kind: $kind\n',
          configDir: tmp.path,
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains(kind),
          ),
        ),
      );
    }
  });

  test('有声书根：扫描认领的书在目录删掉后 purge 回收，再移除库根', () async {
    final Directory root = Directory(p.join(tmp.path, 'ab'));
    File(p.join(root.path, 'Neko', '01.mp3'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[7, 7, 7]);
    File(
      p.join(root.path, 'Neko', 'neko.srt'),
    ).writeAsStringSync('1\n00:00:00,000 --> 00:00:02,000\n吾輩は猫である。\n');
    final (:AdminApi api, :AdminContext ctx) = await build(
      libraries: <LibraryRootConfig>[
        LibraryRootConfig(
          id: 'ab',
          path: root.path,
          kind: SourceLibraryKind.audiobook,
        ),
      ],
    );
    expect((await ctx.scanLibraries()).audiobooksAdded, 1);
    root.deleteSync(recursive: true);

    final (:int status, :Map<String, dynamic> json) = await call(
      api,
      'DELETE',
      '/api/admin/libraries/ab?purge=true',
    );

    expect(status, 200);
    expect((json['purge'] as Map)['deleted'], 1);
    expect(await db.getAllEpubBooks(), isEmpty);
    expect(await db.getAllSrtBooks(), isEmpty);
    expect(ctx.config.libraries, isEmpty);
  });
}
