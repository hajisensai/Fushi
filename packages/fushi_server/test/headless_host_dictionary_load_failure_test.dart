import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show FushiDicts, NativeLibraryUnavailableError, kFushiDictsLibEnv;
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/dictionary_host.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// fushidicts 原生库是服务端的硬依赖：加载不了时 [HeadlessHost.start] 失败。
///
/// 必须独占一个测试文件：原生绑定在 isolate 里一旦创建就缓存（库加载后不会换），
/// 同文件里只要有别的用例先把库加载成功，这里就走不到「加载失败」。
void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_host_dict_load_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  test('fushidicts 原生库加载不了：服务端启动失败并点名库，不带着查不了词的引擎起服务', () async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false);
    final ServerPrefs prefs = await ServerPrefs.open(db);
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
    await expectLater(
      host.start(),
      throwsA(
        isA<NativeLibraryUnavailableError>()
            .having(
              (NativeLibraryUnavailableError e) => e.attempts.join(' | '),
              'attempts',
              contains(missing),
            )
            .having(
              (NativeLibraryUnavailableError e) => '$e',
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
