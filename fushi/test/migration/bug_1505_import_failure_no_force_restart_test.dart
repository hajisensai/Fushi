import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// BUG-1505 守卫：迁移导入失败时，**页面不许被强制重启带走**，失败原因必须落盘，
/// 且关库之前必须把后台写手停掉。
///
/// 用户现场（真机 CPH2747，Fushi 1.4.0-debug.10363）三个事实：
/// 1. 「导入的时候报错了，然后一下就退出了页面」——失败路径 `failBackupImport()` 之后
///    补了 `delay(2s)` + `backupImportRestart()`，直接换进程。而遮罩的失败态本来就
///    设计成「不自动、由用户读完原因手点」（main.dart 的 BackupImportOverlayView 注释），
///    这里把设计覆盖掉了。
/// 2. 设置→系统→诊断里「错误日志 (0)」——`ErrorLogService.log()` 的落盘是
///    fire-and-forget 串行链，强制重启把在途写入一起带走，所以那句号称「必须落日志」
///    的修复实际从未生效。必须 await `pendingFileWrite`。
/// 3. 当天日志里 8 条 drift `connection was closed`，全来自
///    `VideoDownloadPipelineService._drain`——`closeDatabase()` 只关连接、不停任何人，
///    合并导入正在直接操作同一个库文件时还放着第二个写手在跑。第 3 条现由
///    `DatabaseSession` 在结构上保证：后台写手只能经 `OwnedSlot.obtain` 建出来，建出来就
///    登记在库的这一代上、关连接前逆序收尾（`test/startup/database_session_test.dart`、
///    `test/models/app_model_database_session_test.dart`）；关库路径里不许手写收尾、不许把
///    排空上界写死（`test/startup/app_model_dispose_ratchet_test.dart`）。
void main() {
  final DartSource importPage = DartSource.library(
    'lib/src/pages/implementations/migration_import_page.dart',
  );
  // 导入主流程：`_runImport` 里上遮罩的那个 try。
  final TryStatement importTry =
      nodesOf<TryStatement>(
        importPage.body('_runImport', owner: '_MigrationImportPageState'),
      ).singleWhere(
        (TryStatement t) => callsNamed(t.body, 'beginBackupImport').isNotEmpty,
      );
  // 两条失败路径：行数校验不过的分支、catch 分支。
  final Statement countsBranch = nodesOf<IfStatement>(importTry.body)
      .singleWhere(
        (IfStatement s) =>
            sameCode(s.expression.toSource(), 'countProblems.isNotEmpty'),
      )
      .thenStatement;
  final Block catchBranch = importTry.catchClauses.single.body;

  group('BUG-1505 导入失败不再强制重启', () {
    test('两条失败路径都不再自动重启（成功路径保留）', () {
      expect(
        identifiersIn(catchBranch),
        isNot(contains('backupImportRestart')),
        reason: '失败要停在遮罩上让用户读完原因，重启由他手点',
      );
      expect(
        identifiersIn(countsBranch),
        isNot(contains('backupImportRestart')),
        reason: '行数校验失败同理：不许把页面和原因一起带走',
      );

      // 成功路径仍自动重启（DB 已关，且没有要读的东西）。全页只此一处重启：它与
      // completeBackupImport、writeCompletionPrefs 同在 try 主体的直属语句里，且排在
      // 两者之后——finally、校验通过之前、页面别的方法里都不许再有。
      final List<Statement> steps = importTry.body.statements;
      int stepOf(String call) =>
          steps.indexWhere((Statement s) => callsNamed(s, call).isNotEmpty);
      expect(stepOf('writeCompletionPrefs'), isNonNegative);
      expect(
        stepOf('completeBackupImport'),
        greaterThan(stepOf('writeCompletionPrefs')),
      );
      expect(
        <Expression>[
          for (final CompilationUnit unit in importPage.units)
            ...callsNamed(unit, 'backupImportRestart'),
        ],
        hasLength(1),
        reason: '自动重启只属于成功路径',
      );
      expect(
        steps.lastIndexWhere(
          (Statement s) =>
              sameCode(s.toSource(), 'await backupImportRestart(appModel);'),
        ),
        greaterThan(stepOf('completeBackupImport')),
        reason: '成功路径的自动重启是刻意保留的，别一起删掉',
      );
    });

    test('失败原因必须 await 落盘，否则重启后「错误日志 (0)」', () {
      // 两条失败路径各一次。
      for (final (String path, AstNode branch) in <(String, AstNode)>[
        ('verifyCounts', countsBranch),
        ('catch', catchBranch),
      ]) {
        expect(
          countExpressions(branch, 'await ErrorLogService.instance.flush()'),
          greaterThanOrEqualTo(1),
          reason:
              '$path 失败路径要等落盘：log() 只是把 append 挂进 fire-and-forget 链，'
              '不 await 就会随进程消失',
        );
      }
    });
  });

  group('BUG-1505 关库前停后台写手', () {
    test('管线收尾的上界是可选的：只有退出路径给，迁移路径必须等到真收尾', () {
      // 把上界写死成 stop() 的全局语义，迁移 / 备份导入 / 数据根迁移这三条**也走
      // closeDatabase** 的路径就会放行一个在飞的 `_process`——它随后被后端 close 抽掉句柄，
      // 并在关连接之后继续打已关闭的连接；而它们关库后紧接着要在**文件层**合并 / 替换整个
      // DB 目录。上界由 closeDatabase 的调用方给，经 `DatabaseSession.drainTimeout` 传到
      // 管线的收尾（行为断言在 app_model_database_session_test.dart）。
      final String pipeline = File(
        '../packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart',
      ).readAsStringSync();
      expect(
        pipeline,
        contains('Future<void> stop({Duration? drainTimeout}) async {'),
        reason: '上界必须是可选参数，不能是 stop() 的全局语义',
      );
      expect(
        pipeline,
        contains('Future<void> dispose({Duration? drainTimeout}) async {'),
        reason: 'dispose 要能把「不设上界」传下去',
      );
      // 运行时收尾时现读这一代关闭时调用方给的上界：运行时对象拿到的是「现读」的闭包，
      // 收尾里把它原样交给管线。握连接的对象只在登记槽位的工厂里构造、登记在它那一代上
      // 由 test/models/video_download_pipeline_runtime_generation_test.dart（行为）与
      // test/models/download_start_generation_guard_test.dart（结构）守着。
      final String appModel = File(
        'lib/src/models/download_center_host.dart',
      ).readAsStringSync();
      expect(
        appModel,
        contains('drainTimeout: () => session.drainTimeout,'),
        reason: '管线运行时的收尾现读这一代关闭时调用方给的上界',
      );
      final String runtime = File(
        'lib/src/media/downloads/video_download_pipeline_runtime.dart',
      ).readAsStringSync();
      // 管线 + 订阅已收成引擎的 DownloadRuntime（7d7cf3d930）：宿主运行时把上界交给它，
      // 它再原样交给管线。两跳都钉住。
      expect(
        runtime,
        contains('await downloads.dispose(drainTimeout: _drainTimeout());'),
        reason: '上界原样传给下载运行时，不在宿主运行时里写死',
      );
      final String downloadRuntime = File(
        '../packages/fushi_engine/lib/media/video/download/download_runtime.dart',
      ).readAsStringSync();
      expect(
        methodBody(
          downloadRuntime,
          'Future<void> dispose({Duration? drainTimeout}) async',
        ),
        contains('await pipeline.dispose(drainTimeout: drainTimeout);'),
        reason: '上界原样传给管线，不在引擎运行时里写死',
      );
    });
  });
}
