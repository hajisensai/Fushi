// TODO-1961-a 审查修复：resume 剪枝的**数据销毁级**守卫。
//
// 历史竞态（PR#437 原实现）：service `..start()` 立刻 tick → 懒建宿主 → 按
// 「还没加载的计划 id = 空集合」剪枝 → 删光 resume 目录里所有 `.resume`，用户
// 所有下载中 / 做种中的任务在下一次启动全部蒸发。
//
// 现在保留集合由持有登记派生（[TorrentRetentionLedger]）：每个宿主声明自己有哪些
// 持有者，有声明过的持有者没报过时保留集合不完整，剪枝 / 恢复一律拒绝——完整性
// 由登记结构保证，不靠启动顺序。本文件守：
//   ① 登记：不完整 ≠ 空集合；持有者报的是全量（撤销同一条路径）；没声明的持有者报
//      进来直接抛。
//   ② 剪枝：不完整拒绝（-1）、完整的空集合合法全删、大小写不影响判定。
//   ③ 源码：app 的登记读 Drift 真相源；宿主 API 不再收调用方拼的集合。
//
// 行为层用例走顶层 [pruneResumeFiles] 与纯 Dart 的登记表，不走 EmbeddedTorrentHost：
// host 的每个方法都要真 DLL（`FUSHI_TORRENT_LIB`），在 CI 上永远 skip。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart';
import 'package:fushi_engine/media/torrent/torrent_retention.dart';
import 'package:path/path.dart' as p;

import '../../helpers/source_guard.dart';

String _read(String relPath) => File(relPath).readAsStringSync();

void main() {
  group('resume 剪枝：登记不完整时绝不删文件', () {
    late Directory tempDir;
    late String resumeDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('hibiki_resume_prune');
      resumeDir = p.join(tempDir.path, 'resume');
      Directory(resumeDir).createSync(recursive: true);
      for (final String id in <String>['aaaa1111', 'bbbb2222', 'cccc3333']) {
        File(p.join(resumeDir, '$id.resume')).writeAsStringSync('d1:xe');
      }
      File(p.join(resumeDir, 'notes.txt')).writeAsStringSync('unrelated');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    List<String> resumeNames() =>
        Directory(resumeDir)
            .listSync()
            .whereType<File>()
            .map((File f) => p.basename(f.path))
            .where((String n) => n.endsWith('.resume'))
            .toList()
          ..sort();

    test('登记不完整 → 拒绝剪枝，一个文件都不许删', () {
      expect(
        pruneResumeFiles(
          resumeDir: resumeDir,
          retention: TorrentRetention.incomplete,
        ),
        -1,
        reason: '不完整必须有独立返回值，不能和「删了 0 个」混为一谈',
      );
      expect(resumeNames(), <String>[
        'aaaa1111.resume',
        'bbbb2222.resume',
        'cccc3333.resume',
      ], reason: '登记不完整时剪枝 = 删光用户所有下载/做种任务，这是数据销毁');
    });

    test('完整的空集合（真的没有持有者）→ 合法全删，与不完整区分得开', () {
      expect(
        pruneResumeFiles(
          resumeDir: resumeDir,
          retention: TorrentRetention.of(const <String>[]),
        ),
        3,
      );
      expect(resumeNames(), isEmpty);
      // 非 .resume 文件不碰。
      expect(File(p.join(resumeDir, 'notes.txt')).existsSync(), isTrue);
    });

    test('完整集合 → 只删无主的；大小写不影响判定', () {
      expect(
        pruneResumeFiles(
          resumeDir: resumeDir,
          retention: TorrentRetention.of(<String>['AAAA1111', 'cccc3333']),
        ),
        1,
      );
      expect(resumeNames(), <String>['aaaa1111.resume', 'cccc3333.resume']);
    });

    test('目录不存在：不完整仍拒绝、完整是无害 no-op', () {
      final String missing = p.join(tempDir.path, 'no-such-resume');
      expect(
        pruneResumeFiles(
          resumeDir: missing,
          retention: TorrentRetention.incomplete,
        ),
        -1,
      );
      expect(
        pruneResumeFiles(
          resumeDir: missing,
          retention: TorrentRetention.of(const <String>[]),
        ),
        0,
      );
    });
  });

  group('保留登记：完整性由结构保证', () {
    TorrentRetentionLedger appLedger() =>
        TorrentRetentionLedger(<TorrentRetentionHolder>{
          TorrentRetentionHolder.legacyPlans,
          TorrentRetentionHolder.downloadJobs,
          TorrentRetentionHolder.peerLeases,
        });

    test('有声明过的持有者没报过 → 不完整（不是空集合）', () {
      final TorrentRetentionLedger ledger = appLedger();
      expect(ledger.current.complete, isFalse);
      ledger
        ..report(TorrentRetentionHolder.downloadJobs, <String>['AAAA'])
        ..report(TorrentRetentionHolder.peerLeases, const <String>[]);
      expect(
        ledger.current.keep,
        isNull,
        reason: '旧 JSON 计划还没报：此刻剪枝会删掉计划持有的 resume',
      );
      ledger.report(TorrentRetentionHolder.legacyPlans, <String>['bbbb']);
      expect(ledger.current.keep, <String>{'aaaa', 'bbbb'});
    });

    test('持有者报的是全量：撤销与新增同一条路径', () {
      final TorrentRetentionLedger ledger = appLedger()
        ..report(TorrentRetentionHolder.legacyPlans, const <String>[])
        ..report(TorrentRetentionHolder.downloadJobs, <String>['job'])
        ..report(TorrentRetentionHolder.peerLeases, <String>['lease1']);
      expect(ledger.current.keep, <String>{'job', 'lease1'});
      ledger.report(TorrentRetentionHolder.peerLeases, <String>['lease2']);
      expect(ledger.current.keep, <String>{
        'job',
        'lease2',
      }, reason: '撤销的租约随同一次报告移出，新租约随同一次报告并入');
    });

    test('换一代数据：上一代的任务行 / 旧计划报告作废，进程级租约保留', () {
      final TorrentRetentionLedger ledger = appLedger()
        ..report(TorrentRetentionHolder.legacyPlans, <String>['plan'])
        ..report(TorrentRetentionHolder.downloadJobs, <String>['job'])
        ..report(TorrentRetentionHolder.peerLeases, <String>['lease']);
      expect(ledger.current.keep, <String>{'plan', 'job', 'lease'});
      ledger.startDataGeneration();
      expect(
        ledger.current.complete,
        isFalse,
        reason: '新一代还没报：不能按上一代的集合剪枝 / 恢复',
      );
      ledger
        ..report(TorrentRetentionHolder.legacyPlans, const <String>[])
        ..report(TorrentRetentionHolder.downloadJobs, <String>['job2']);
      expect(ledger.current.keep, <String>{
        'job2',
        'lease',
      }, reason: '租约不随库换代，不用重报');
    });

    test('app 换代时作废登记（_beginDatabaseSession 接线）', () {
      final String source = File(
        p.join('lib', 'src', 'models', 'app_model.dart'),
      ).readAsStringSync();
      final int start = source.indexOf(
        'DatabaseSession _beginDatabaseSession(',
      );
      expect(start, isNonNegative);
      final String body = source.substring(
        start,
        source.indexOf('\n  }\n', start),
      );
      expect(body, contains('downloadCenter.startDataGeneration();'));
      final String downloadCenter = File(
        p.join('lib', 'src', 'models', 'download_center_host.dart'),
      ).readAsStringSync();
      final int gen = downloadCenter.indexOf('void startDataGeneration()');
      expect(gen, isNonNegative);
      expect(
        downloadCenter.substring(gen, downloadCenter.indexOf('\n  }\n', gen)),
        contains('_torrentRetention.startDataGeneration();'),
      );
    });

    test('没声明的持有者报进来是装配错误', () {
      final TorrentRetentionLedger server = TorrentRetentionLedger(
        <TorrentRetentionHolder>{
          TorrentRetentionHolder.downloadJobs,
          TorrentRetentionHolder.peerLeases,
        },
      );
      expect(
        () =>
            server.report(TorrentRetentionHolder.legacyPlans, const <String>[]),
        throwsArgumentError,
      );
    });
  });

  group('resume 剪枝：源码守卫', () {
    late String appModel;
    late String host;

    setUpAll(() {
      appModel = _read('lib/src/models/download_center_host.dart');
      host = _read(
        '../packages/fushi_engine/lib/media/torrent/embedded_torrent_host.dart',
      );
    });

    test('app 的登记读 Drift 真相源（JSON 归档后 v78 旧任务仍被持有）', () {
      // loadEmbeddedTorrentResumeIds = Drift 任务行 + 当前来源（BUG-2776）。
      // 读报告的只有一层（`_loadTorrentRetentionReports`），库由调用方按自己握的那一代给。
      final String loadBody = methodBody(
        appModel,
        'Future<Map<TorrentRetentionHolder, Set<String>>> '
        '_loadTorrentRetentionReports(',
      );
      expect(
        compactCode(loadBody).contains(
          'TorrentRetentionHolder.downloadJobs:awaitloadEmbeddedTorrentResumeIds(db,)',
        ),
        isTrue,
        reason:
            'Importer 会归档 plans JSON；若只读空 store，首次恢复会把仍由 v78 接管的'
            '旧任务 resume 当成孤儿删除；任务持有必须从 Drift 真相源重建',
      );
      final String refreshBody = compactCode(
        methodBody(
          appModel,
          'Future<TorrentRetention> _refreshTorrentRetention(',
        ),
      );
      expect(
        refreshBody.contains('_loadTorrentRetentionReports(') &&
            refreshBody.contains('session.database)'),
        isTrue,
        reason: '启动 / 恢复流程的登记读自它那一代的库',
      );
      final String callbackBody = compactCode(
        methodBody(
          appModel,
          'Future<TorrentRetention> _refreshTorrentRetentionInCallback(',
        ),
      );
      expect(
        callbackBody.contains('_loadTorrentRetentionReports(') &&
            callbackBody.contains('callback.database)'),
        isTrue,
        reason: '投递后 checkpoint / 周期保存的登记读自回调那一代的库',
      );
    });

    test('旧 JSON 计划由宿主步骤导入，未导入前其种子仍由「旧计划」持有者报告', () {
      // 设计 batch3 §2.5 H4 / §3.11：导入是开库后、媒体服务启动前的宿主步骤（不挂在
      // 下载中心、不受「浏览」模块门控制），完成写账本；下载中心不再自己导入。
      final String hostSteps = _read('lib/src/storage/app_host_steps.dart');
      expect(
        hostSteps.contains('VideoDownloadLegacyImportStep('),
        isTrue,
        reason: 'n1/legacy_plans_final 必须登记成真实的 FileHostStep',
      );
      expect(
        hostSteps.contains('PendingHostStep(V183HostStepId.n1LegacyPlansFinal'),
        isFalse,
        reason: 'N1 已实现，不能再是 PendingHostStep',
      );
      expect(
        methodBody(
          appModel,
          'Future<void> startDownloadCenter()',
        ).contains('Legacy'),
        isFalse,
        reason: '下载中心启动路径不再导入旧计划（宿主步骤已在开库后做完）',
      );
      final String loadBody = compactCode(
        methodBody(
          appModel,
          'Future<Map<TorrentRetentionHolder, Set<String>>> '
          '_loadTorrentRetentionReports(',
        ),
      );
      expect(
        loadBody.contains('TorrentRetentionHolder.legacyPlans') &&
            loadBody.contains('pendingLegacyPlanTorrentIds('),
        isTrue,
        reason:
            '宿主步骤没提交前（导入失败、下次重做），plans/ 里的旧计划仍拥有它们的种子；'
            '「旧计划」持有者漏报 = 内置引擎恢复时把这些 .resume 剪掉',
      );
    });

    test('宿主 API 不再收调用方拼的集合（保留集合只由登记推来）', () {
      expect(host.contains('Set<String>? keepIds'), isFalse);
      expect(host.contains('restoreIds'), isFalse);
      expect(appModel.contains('keepIds'), isFalse);
      expect(appModel.contains('_animeDownloadPlanIds'), isFalse);
      expect(
        host.contains('int updateRetention(TorrentRetention retention)'),
        isTrue,
      );
    });

    test('保存/剪枝失败必须留痕，不许静默吞', () {
      // 窗口=方法体（花括号配对）：签名换行后 `\n  }) {` 会让「找下一个
      // `\n  }`」在签名处就截断，窗口里一行方法体都没有。
      final String body = methodBody(host, 'int? saveResumeSnapshot(');
      // 引擎不依赖 Flutter：debugPrint 经 fushi_core 的 fushiDebugPrint 装配点。
      expect(
        body.contains('fushiDebugPrint('),
        isTrue,
        reason: 'resume 长期写不进去 = 重启后所有下载蒸发，必须可见',
      );
      expect(
        body.contains('} on Object {'),
        isFalse,
        reason:
            '回归：裸 `on Object { return 0; }` 把 native 的 '
            'failed/timed_out 全吞了',
      );
    });
  });
}
