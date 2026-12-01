import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// app 的宿主步骤清单在**生产上下文**（`allowPendingV183Segments: false`）里的形态：
/// 清单的实现位与 [V183HostStepId.implemented] 一致，执行器能构造（否则 `AppModel`
/// 开库后的 `_runHostSteps` 在构造期就抛 [StateError]，初始化失败），并真把 v182 的
/// LNReader 旧文件导进三张表。
void main() {
  late Directory dataRoot;
  late FushiDatabase db;

  setUp(() async {
    dataRoot = await Directory.systemTemp.createTemp('app_host_steps_test');
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: DatabaseHostContext.forTests(
        allowPendingV183Segments: false,
      ),
    );
  });

  tearDown(() async {
    await db.close();
    await dataRoot.delete(recursive: true);
  });

  test('清单实现位与登记一致：每个 FileHostStep 都登记了 implemented', () {
    for (final HostStep step in appHostSteps(
      databaseDirectory: dataRoot.path,
    )) {
      expect(step is FileHostStep, step.id.implemented, reason: step.id.id);
    }
    expect(V183HostStepId.m2LnreaderImport.implemented, isTrue);
  });

  test('生产上下文：执行器能构造，m2/lnreader_import 完成导入并记账', () async {
    final Directory lnreader = Directory(
      AppStorageArea.lnreader.pathUnder(dataRoot.path),
    );
    await lnreader.create(recursive: true);
    const String repo = 'https://example.invalid/plugins.min.json';
    await File('${lnreader.path}/state.json').writeAsString(
      jsonEncode(<String, Object?>{
        'stores': <Object?>[
          <String, Object?>{'indexUrl': repo, 'name': 'repo'},
        ],
        'installed': <Object?>[],
        kLnReaderLegacyStoreMigratedKey: true,
      }),
    );

    final HostStepRunner runner = buildAppHostStepRunner(
      database: db,
      databaseDirectory: dataRoot.path,
    );
    final HostStepReport report = await runner.run();

    expect(report.failed, isEmpty);
    expect(report.applied, <V183HostStepId>[V183HostStepId.m2LnreaderImport]);
    expect(
      await MigrationSegmentLedger.isRecorded(db, 'm2/lnreader_import'),
      isTrue,
    );
    final LnReaderStateStore store = LnReaderStateStore(db);
    expect(
      (await store.readStores()).map((LnReaderStore s) => s.indexUrl),
      <String>[repo],
    );
    expect(File('${lnreader.path}/state.json').existsSync(), isFalse);
  });
}
