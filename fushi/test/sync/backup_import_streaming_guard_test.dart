// TODO-1183: 守卫手机备份「导入/恢复」OOM 崩溃根因修复不回退。
//
// 根因：restoreBackup/mergeRestoreBackup 每处把整个解压条目读进一个
// List<int>（`dest.writeAsBytes(archiveFile.content as List<int>)`），6.2GB 的
// local_audio DB → >6GB 单次 Uint8List → 手机 OOM；且跑在 UI isolate，进度条冻结
// 像「卡死」；失败还走 completeBackupImport 显绿✓「成功」误导用户。
//
// 修复：后台 isolate + OutputFileStream 分块流式落盘（走 rawContent，archive 3.6.1 的
// writeContent 对 decodeBuffer 产物仍会 materialize，故不可用），确定进度回报，failed
// 态画红色错误图标。本文件用源码扫描锁住这些接线。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_mask.dart';
import 'backup_service_source_corpus.dart';

void main() {
  String read(String rel) {
    final File f = File(rel);
    expect(f.existsSync(), isTrue, reason: 'missing source file: $rel');
    return f.readAsStringSync();
  }

  group('TODO-1183 备份导入流式落盘 / failed 态守卫', () {
    test('backup_service：导入/合并路径不再把整个条目 materialize 后 writeAsBytes', () {
      // B1 分家：恢复 / 合并路径搬进了 restore.part.dart。两类断言的数据源**不同**，
      // 不能像最初那样拼成一个串喂给两边：
      //   · 正向（「流式基础设施在场」）只认恢复侧那一个文件。拼起来扫等于把锁松成
      //     「库里某处有流式就行」——今天导出侧用的是 `runIsolateWithRoots(` 而不是
      //     `spawnJobScopedIsolate(`，所以还没假绿，但那是巧合不是保证。
      //   · 负向（「不得 materialize 整条目」）要扫**整份合并语料**（主壳 + 全部
      //     part），否则谁把裸 writeAsBytes 写进新加的 part，这几条就真空通过。
      final String restoreSrc = read(
        'lib/src/sync/backup_service/restore.part.dart',
      );
      final String corpus = readBackupServiceSource();

      // 旧的整条目 materialize 直写必须消失（meta.content 仍可，因为它极小）。
      expect(
        corpus.contains('writeAsBytes(dbFile.content'),
        isFalse,
        reason: 'DB 覆盖必须流式，不得 writeAsBytes 整个 DB（OOM 根因）',
      );
      expect(
        corpus.contains('writeAsBytes(file.content'),
        isFalse,
        reason: 'local_audio DB（可数 GB）必须流式落盘',
      );
      expect(
        corpus.contains('entry.key.content as List<int>'),
        isFalse,
        reason: '内容树/词典资源必须流式落盘，不得整条目读进堆',
      );
      // 流式 + 后台 isolate 基础设施必须在**恢复侧**在场。
      expect(restoreSrc.contains('_extractEntriesStreaming'), isTrue);
      // 后台 isolate 走共享包一次性任务的带根入口（进度消息 + 失败带回原错误对象，BUG-5640；带根见 BUG-5814）。
      expect(
        restoreSrc.contains('runIsolateJobWithRoots<'),
        isTrue,
        reason: '重解压/落盘必须在后台 isolate，避免冻结 UI isolate（进度卡死）',
      );
      // 条目落盘交给引擎的原生 zlib 通道：它消费 rawContent 分块（archive 3.6.1
      // 的 writeContent 会 materialize、Inflate.stream 写文件每个回溯引用都 seek）。
      // 字节一致 / 跨块 / 进度逐块推进由 native_zip_test 与
      // backup_restore_deflate_entry_test 按行为钉住。
      expect(
        restoreSrc.contains(
          'extractZipEntryToFile(file, destPath, onBytes: onBytes)',
        ),
        isTrue,
        reason: '恢复必须走 extractZipEntryToFile 分块流式并逐块回报进度',
      );
      final String nativeZip = read(
        '../packages/fushi_engine/lib/utils/archive/native_zip.dart',
      );
      expect(
        nativeZip.contains('file.rawContent'),
        isTrue,
        reason: '走 rawContent 分块流式，不得整条目 materialize',
      );
      // 解压在共用的有界解码器里（按实际解出的字节封顶），条目分块喂给它。
      expect(
        DartSource.library(
          '../packages/fushi_engine/lib/utils/archive/native_zip.dart',
        ).bodyCode('writeZipEntryStreaming'),
        allOf(
          contains('ZipEntryDecoder('),
          contains('forEachRawZipChunk(raw, decoder.add)'),
        ),
        reason: '条目必须分块喂给 ZipEntryDecoder',
      );
      expect(
        maskComments(
          read(
            '../packages/fushi_engine/lib/utils/archive/zip_entry_decoder.dart',
          ),
        ),
        contains('ZLibDecoder(raw: true).startChunkedConversion('),
        reason: 'DEFLATE 条目必须用原生 zlib 解压',
      );
    });

    test('backup_service：restoreBackup/mergeRestoreBackup 暴露 onProgress', () {
      final String src = read('lib/src/sync/backup_service/restore.part.dart');
      expect(
        src.contains('void Function(double progress)? onProgress'),
        isTrue,
        reason: '导入必须能把确定进度回报给遮罩',
      );
    });

    test('app_model：BackupImportPhase 具备 failed 态 + 确定进度 notifier', () {
      final String src = read('lib/src/models/app_model.dart');
      // TODO-1151 起 validating 相位加入（读取/预览遮罩）；此处只锁 failed 态仍在。
      expect(
        src.contains(
          'enum BackupImportPhase { validating, running, done, failed }',
        ),
        isTrue,
        reason: '必须有 failed 态，才能把失败画成错误图标而非绿✓',
      );
      expect(src.contains('void failBackupImport('), isTrue);
      expect(
        src.contains('backupImportProgress'),
        isTrue,
        reason: '确定进度用 ValueNotifier，只重建进度条',
      );
    });

    test('backup.part：导入失败走 failBackupImport（不再 completeBackupImport 显成功）', () {
      // 设置页「导入备份」的 _import 只做选文件 + 防重入，编排主体在库级
      // runBackupImportFlowForFile（与新手引导共用）。按语法树取（BUG-5876）。
      final DartSource schema = DartSource.library(
        'lib/src/sync/sync_settings_schema.dart',
      );
      expect(
        schema.bodyCode('_import', owner: '_BackupImportWidgetState'),
        contains('runBackupImportFlowForFile('),
      );
      // runBackupImportFlowForFile 只占恢复流程再委托，整段编排在 _runBackupImportFlow。
      final FunctionBody flow = schema.body('_runBackupImportFlow');
      // catch 分支（失败）必须切失败态（validate 阶段的 catch 不重启、不算，要求至少一个
      // catch 里调 failBackupImport）。
      expect(
        nodesOf<CatchClause>(flow).any(
          (CatchClause c) => callsNamed(c.body, 'failBackupImport').isNotEmpty,
        ),
        isTrue,
        reason: '导入失败必须切 failed 态，根治「失败却显绿✓成功」',
      );
      // 成功路径仍显成功文案。G11-4 起与「有复习数据没并入」的文案三元二选一，词边界让带后缀的
      // 那条不算数。
      expect(
        callsNamed(flow, 'completeBackupImport').any(
          (Expression c) =>
              RegExp(r'\bt\.backup_import_success\b').hasMatch(c.toSource()),
        ),
        isTrue,
      );
    });

    test(
      'overlay：failed 态画 error（errorContainer hero / cs.error），done 态画 success',
      () {
        final String src = read('lib/src/sync/backup_import_overlay_view.dart');
        expect(src.contains('FushiIcons.error'), isTrue);
        expect(src.contains('FushiIcons.success'), isTrue);
        expect(src.contains('FushiHeroTone.destructive'), isTrue);
        expect(src.contains('cs.error'), isTrue, reason: '失败图标用主题 error 色（红）');
      },
    );
  });
}
