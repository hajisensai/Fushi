import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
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

/// 架构重构 A4：`docs/agent/server-parity-gaps.md` 的两张钩子表是从真实装配**生成**的，不是手写的。
///
/// 以前那张表靠人对着 `headless_host.dart` 与 `fushi_server_controller.dart` 两处调用点比对着写，装配
/// 加了钩子而表没跟上（或表说接了而实际没接）没有任何东西会红。现在表的内容 = 无头服务端真的起起来之后
/// 那份 [FushiHostAssembly] / [EngineHostBindings] 里没接的槽位；这个测试把两者逐字节比对，装配与文档
/// 任何一边单独改都会红。
///
/// 改了装配要更新文档时：`FUSHI_UPDATE_PARITY_DOC=1 dart test test/host_assembly_parity_doc_test.dart`。
const String _kDocPath = '../../docs/agent/server-parity-gaps.md';
const String _kInterconnectBlock = 'server-interconnect-host-slots';
const String _kEngineBlock = 'server-engine-host-bindings';
const String _kDownloadBlock = 'server-download-runtime-slots';

String _blockOf(String document, String block) {
  final String begin = hostSlotDocBegin(block);
  final String end = hostSlotDocEnd(block);
  final int from = document.indexOf(begin);
  final int to = document.indexOf(end);
  expect(from, isNonNegative, reason: '文档里缺生成段标记 $begin');
  expect(to, greaterThan(from), reason: '文档里缺生成段标记 $end');
  return document.substring(from + begin.length, to).trim();
}

void main() {
  late Directory tmp;
  late FushiDatabase db;
  HeadlessHost? host;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_host_parity_doc_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    resetEngineBindings();
  });

  tearDown(() async {
    await host?.stop();
    host = null;
    await db.close();
    resetEngineBindings();
    await tmp.delete(recursive: true);
  });

  test('server-parity-gaps.md 的钩子表 = 无头服务端真实装配里没接的槽位', () async {
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(port: 0, bind: '127.0.0.1', tls: false, p2p: false);
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final EngineHostBindings engine = installServerHostBindings(
      config: config,
      paths: paths,
      log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
    );
    final HeadlessHost h = HeadlessHost(
      srsRwkvHttpClient: noNetworkHttpClient,
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: await ServerIdentity.loadOrCreate(prefs),
    );
    host = h;
    await h.start();

    final String interconnect = renderHostSlotGapTable(
      h.syncServer!.host.slots,
    ).trim();
    final String engineTable = renderHostSlotGapTable(engine.slots).trim();
    // 下载运行时的装配不依赖后端起没起：同一个方法就是 start 时交给引擎的那一份。
    final VideoResourceRegistry registry = VideoResourceRegistry(
      const <VideoResourceProvider>[],
    );
    final String downloadTable = renderHostSlotGapTable(
      h.downloads!.downloadRuntimeAssembly(registry).slots,
    ).trim();
    registry.close();

    final File doc = File(_kDocPath);
    final String current = doc.readAsStringSync().replaceAll('\r\n', '\n');
    if (Platform.environment['FUSHI_UPDATE_PARITY_DOC'] == '1') {
      doc.writeAsStringSync(
        replaceHostSlotDocBlock(
          replaceHostSlotDocBlock(
            replaceHostSlotDocBlock(current, _kInterconnectBlock, interconnect),
            _kEngineBlock,
            engineTable,
          ),
          _kDownloadBlock,
          downloadTable,
        ),
      );
      return;
    }
    const String hint =
        '装配与文档不一致：FUSHI_UPDATE_PARITY_DOC=1 dart test '
        'test/host_assembly_parity_doc_test.dart 重新生成';
    expect(_blockOf(current, _kInterconnectBlock), interconnect, reason: hint);
    expect(_blockOf(current, _kEngineBlock), engineTable, reason: hint);
    expect(_blockOf(current, _kDownloadBlock), downloadTable, reason: hint);
  });
}
