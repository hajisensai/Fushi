import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/storage/app_host_steps.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// app 的宿主步骤清单在**生产上下文**（`allowPendingV183Segments: false`）里的形态：
/// 清单的实现位与 [V183HostStepId.implemented] 一致，执行器能构造（否则 `AppModel`
/// 开库后的 `_runHostSteps` 在构造期就抛 [StateError]，初始化失败），并真把 v182 的
/// LNReader 旧文件导进三张表。
void main() {
  /// 生产清单的完整参数：下载数据根按 [AppStorageArea.animeDownloads] 从测试数据根派生
  /// （空目录 = 没有旧 JSON 计划），没有可用下载后端、没有落地来源。
  List<HostStep> stepsUnder(String root, {bool withDownloads = true}) =>
      appHostSteps(
        databaseDirectory: root,
        platformSupportDirectory: root,
        // 退役的 SharedPreferences 键：测试进程没有插件，换成空操作。
        removeRetiredIconPathPref: () async {},
        legacyDownloadImport: withDownloads
            ? VideoDownloadLegacyImportStep(
                baseDirectory: Directory(
                  AppStorageArea.animeDownloads.pathUnder(root),
                ),
                resolveBackend: () async =>
                    const LegacyUnavailableDownloadBackend(),
                resolveSubscriptionTargetSourceId: (FushiDatabase _) async =>
                    null,
              )
            : null,
      );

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

  // 清单与登记一致由 app_host_steps_registry_guard_test.dart 查，这里不重复。
  test('m2/lnreader_import 声明由消费端重试（LNReader 面），其余步骤默认中止启动', () {
    for (final HostStep step in stepsUnder(dataRoot.path)) {
      if (step is! FileHostStep) continue;
      expect(
        step.failurePolicy,
        step.id == V183HostStepId.m2LnreaderImport
            ? HostStepFailurePolicy.retryByConsumer
            : HostStepFailurePolicy.abortStartup,
        reason: step.id.id,
      );
    }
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

    final HostStepRunner runner = HostStepRunner(
      db: db,
      side: HostStepSide.app,
      steps: stepsUnder(dataRoot.path),
    );
    final HostStepReport report = await runner.run();

    expect(report.failed, isEmpty);
    // 没有旧文件要搬时 d2/layout_app、没有旧 JSON 计划时 n1 也照常完成记账（空操作）。
    expect(report.applied, <V183HostStepId>[
      V183HostStepId.d2LayoutApp,
      V183HostStepId.m2LnreaderImport,
      V183HostStepId.n1LegacyPlansFinal,
    ]);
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

  test('生产上下文、不带下载中心：执行器能构造并跑完，n1 跳过不记账、旧计划文件不动', () async {
    final File plan = File(
      '${AppStorageArea.animeDownloads.pathUnder(dataRoot.path)}/plans/a.json',
    );
    await plan.create(recursive: true);
    await plan.writeAsString('{}');

    final HostStepReport report = await HostStepRunner(
      db: db,
      side: HostStepSide.app,
      steps: stepsUnder(dataRoot.path, withDownloads: false),
    ).run();

    expect(report.failed, isEmpty);
    expect(report.absent, <V183HostStepId>[V183HostStepId.n1LegacyPlansFinal]);
    expect(
      await MigrationSegmentLedger.isRecorded(db, 'n1/legacy_plans_final'),
      isFalse,
    );
    expect(plan.existsSync(), isTrue);
  });
}
