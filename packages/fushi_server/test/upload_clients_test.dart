import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_server.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';
import 'support/web_ui_browser.dart';

/// 上传的几种客户端对着真 AdminServer 走完整条 HTTP（BUG-6488）：库根里留着收满却没改名的
/// `.part` 时，谁都不能把它当成「已经传完」。
void main() {
  late Directory tmp;
  late Directory library;
  late FushiDatabase db;
  late AdminServer admin;
  late Uri base;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_upload_clients_');
    library = await Directory(p.join(tmp.path, 'lib')).create();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ServerConfig config =
        ServerConfig.defaults(dataDir: p.join(tmp.path, 'data')).copyWith(
          adminToken: 'tok',
          adminBind: '127.0.0.1',
          adminPort: 0,
          tls: false,
          libraries: <LibraryRootConfig>[
            LibraryRootConfig(
              id: 'v',
              path: library.path,
              kind: SourceLibraryKind.video,
            ),
          ],
        );
    final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    await config.save(configFile);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    admin = AdminServer(
      ctx: AdminContext(
        config: config,
        configFile: configFile,
        paths: paths,
        log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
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
        environment: const <String, String>{},
      ),
      token: 'tok',
    );
    await admin.start();
    base = Uri.parse('http://127.0.0.1:${admin.port}');
  });

  tearDown(() async {
    await admin.stop();
    await db.close();
    await tmp.delete(recursive: true);
  });

  File inLibrary(String name) => File(p.join(library.path, name));

  void expectLanded(String name, String content) {
    expect(inLibrary(name).readAsStringSync(), content, reason: name);
    expect(inLibrary('$name.part').existsSync(), isFalse, reason: name);
  }

  test('最后一块之后断线（没有结束块）：文件照样落地', () async {
    final Socket socket = await Socket.connect(base.host, base.port);
    socket.write(
      'PUT /api/admin/upload?library=v&path=c.mkv HTTP/1.1\r\n'
      'Host: ${base.authority}\r\nAuthorization: Bearer tok\r\n'
      'Transfer-Encoding: chunked\r\nContent-Range: bytes 0-4/5\r\n\r\n'
      '5\r\nhello\r\n',
    );
    await socket.flush();
    final String head = await utf8.decoder.bind(socket).first;
    expect(head, startsWith('HTTP/1.1 200'));
    socket.destroy();
    expectLanded('c.mkv', 'hello');
  });

  test('旧客户端（只比较 received 与文件大小）：把收满的 .part 落地', () async {
    await inLibrary('c.mkv.part').writeAsString('hello');
    final AdminClient client = AdminClient(baseUri: base, token: 'tok');
    addTearDown(client.close);
    const Map<String, String> query = <String, String>{
      'library': 'v',
      'path': 'c.mkv',
    };
    final List<int> content = utf8.encode('hello');
    Future<int> received() async =>
        ((await client.get('/api/admin/upload', query: query))!
                as Map<String, Object?>)['received']!
            as int;
    int offset = await received();
    while (offset < content.length) {
      final int end = min(offset + 4, content.length);
      final Object? r = await client.sendBytes(
        'PUT',
        '/api/admin/upload',
        query: query,
        bytes: content.sublist(offset, end),
        headers: <String, String>{
          'Content-Range': 'bytes $offset-${end - 1}/${content.length}',
        },
      );
      offset = (r! as Map<String, Object?>)['received']! as int;
    }
    expectLanded('c.mkv', 'hello');
    expect(await received(), 5);
  });

  test('ctl upload：收满的、比文件还长的、收了一半的 .part 都能传完', () async {
    final Directory local = await Directory(p.join(tmp.path, 'up')).create();
    final AdminClient client = AdminClient(baseUri: base, token: 'tok');
    addTearDown(client.close);
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    Future<int> upload(String name, String content) async {
      final File f = File(p.join(local.path, name));
      await f.writeAsString(content);
      final ArgResults args = buildCtlParser().parse(<String>[
        'upload',
        f.path,
        '--lib',
        'v',
      ]);
      return runCtlAction(
        client,
        args,
        out: out,
        err: err,
        uploadChunkBytes: 4,
      );
    }

    for (final MapEntry<String, String> e in <String, String>{
      'full.mkv': 'hello world',
      'longer.mkv': 'some other file, longer',
      'half.mkv': 'hello',
      'empty.mkv': '',
    }.entries) {
      await inLibrary('${e.key}.part').writeAsString(e.value);
      expect(await upload(e.key, 'hello world'), 0, reason: '$err');
      expectLanded(e.key, 'hello world');
    }
    // 真传完的照旧跳过。
    err.clear();
    expect(await upload('full.mkv', 'hello world'), 0);
    expect('$err', contains('skipping'));
    // 空文件遇上留下的 .part。
    await inLibrary('zero.mkv.part').writeAsString('left over');
    expect(await upload('zero.mkv', ''), 0, reason: '$err');
    expectLanded('zero.mkv', '');
  });

  test(
    'WebUI 上传页：收满的、比文件还长的 .part 都能传完，真传完的显示已存在',
    () async {
      await inLibrary('full.mkv.part').writeAsString('hello');
      await inLibrary('longer.mkv.part').writeAsString('some other file');
      await inLibrary('done.mkv').writeAsString('hello');
      final ({int exitCode, String stdout, String stderr}) r =
          await runWebUiHarness(
            'test/support/web_ui_upload_harness.mjs',
            <String, Object?>{
              'url': '$base/',
              'token': 'tok',
              'library': 'v',
              'files': <String, String>{
                'full.mkv': 'hello',
                'longer.mkv': 'hello',
                'done.mkv': 'hello',
              },
            },
          );
      final String reason = '${r.stdout}\n${r.stderr}';
      expect(r.exitCode, 0, reason: reason);
      expect(jsonDecode(r.stdout), <String, String>{
        'full.mkv': 'Done',
        'longer.mkv': 'Done',
        'done.mkv': 'Already there',
      }, reason: reason);
      expectLanded('full.mkv', 'hello');
      expectLanded('longer.mkv', 'hello');
      expectLanded('done.mkv', 'hello');
    },
    skip: webUiBrowserSkipReason(),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
