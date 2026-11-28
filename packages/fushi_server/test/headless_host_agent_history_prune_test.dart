import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show FushiDicts, kFushiDictsLibEnv;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/dictionary_host.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// BUG-4067：服务端当互联 host 时存远端 AI 助手会话；[HeadlessHost.start] 要接上
/// 保留期清理（管理页 / 手机上写的「保留 30 天」），否则 `ai_agent_sessions` 无限长。
void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_host_ai_prune_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<void> archived(String id, Duration age) =>
      db.saveAiAgentSessionSnapshot(
        id: id,
        title: id,
        scene: 'remote',
        payloadJson: '{"entries":[]}',
        totalTokens: 0,
        createdAt: 1,
        updatedAt: DateTime.now().subtract(age).millisecondsSinceEpoch,
        profileUid: '',
        originPeerId: 'phone',
      );

  test('服务端起来就清掉超过保留期的远端 AI 助手会话', () async {
    await archived('old', const Duration(days: 45));
    await archived('fresh', const Duration(days: 2));

    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false);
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
      dictionaryHost: ServerDictionaryHost(
        db: db,
        dictionaryResourceRoot: paths.dictionaryResources,
        transformsDir: Directory(
          p.join('..', '..', 'fushi', 'assets', 'transforms'),
        ),
      ),
    );
    await host.start();
    addTearDown(host.stop);

    expect(
      <String>[
        for (final AiAgentSessionSummary s
            in await db.listAiAgentSessionSummaries())
          s.id,
      ],
      <String>['fresh'],
    );
  });

  test('fushidicts 原生库加载不了：服务端启动失败并点名库，不带着查不了词的引擎起服务', () async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false);
    final ServerPrefs prefs = ServerPrefs(db);
    final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final String missing = p.join(tmp.path, 'missing', 'libfushidicts_ffi.so');
    final HeadlessHost host = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: identity,
      dictionaryHost: ServerDictionaryHost(
        db: db,
        dictionaryResourceRoot: paths.dictionaryResources,
        libraryPath: missing,
      ),
    );
    addTearDown(() => FushiDicts.nativeLibraryPath = null);
    // 绑定是 isolate 级缓存：本文件里排在前面的用例若已加载成功，就测不到「加载失败」。
    FushiDicts.disposeInstance();
    await expectLater(
      host.start(),
      throwsA(
        isA<ServerDictionaryEngineLoadError>()
            .having(
              (ServerDictionaryEngineLoadError e) => e.libraryPath,
              'libraryPath',
              missing,
            )
            .having(
              (ServerDictionaryEngineLoadError e) => '$e',
              'message',
              allOf(contains(missing), contains(kFushiDictsLibEnv)),
            ),
      ),
    );
    // 没起来：没有端口、没有引擎，再 start 之前起的定时任务也已收掉（stop 幂等）。
    expect(host.dictionaries, isNull);
    await host.stop();
  });
}
