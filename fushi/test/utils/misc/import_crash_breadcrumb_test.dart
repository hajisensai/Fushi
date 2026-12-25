import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';

/// 词典批量导入崩溃面包屑：native 词典解析在进程级硬崩（访问违例 / 栈溢出）时
/// 会绕过 Dart try/catch 直接带崩整个 app，异步错误日志来不及落盘。
/// [ErrorLogService.markImportStart] 在每本调 FFI 前**同步**写一条面包屑，返回后
/// [markImportEnd] 清掉；若进程崩在中间，面包屑存活，下次启动经
/// [readAndClearBreadcrumb] 读出残留 = 把进程带崩的那本词典。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_breadcrumb_test');
  });

  tearDown(() async {
    await HeldMarkerFile.closeAllForTesting();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('文件不存在时返回 null（正常无崩溃路径）', () {
    final f = File('${tmp.path}/import_crash_breadcrumb.txt');
    expect(f.existsSync(), isFalse);
    expect(ErrorLogService.readAndClearBreadcrumb(f), isNull);
  });

  test('空 / 纯空白面包屑返回 null 且不误报', () {
    final f = File('${tmp.path}/import_crash_breadcrumb.txt')
      ..writeAsStringSync('   \n  ');
    expect(ErrorLogService.readAndClearBreadcrumb(f), isNull);
  });

  test('崩溃残留：读出 trim 后的内容并删除文件（恢复后不重复报警）', () {
    final f = File('${tmp.path}/import_crash_breadcrumb.txt')
      ..writeAsStringSync('  native 词典导入未返回：C:\\dicts\\broken.zip  ');

    final recovered = ErrorLogService.readAndClearBreadcrumb(f);
    expect(recovered, 'native 词典导入未返回：C:\\dicts\\broken.zip');
    // 读完即删，避免下次启动重复把同一条当成新崩溃。
    expect(f.existsSync(), isFalse);

    // 第二次（模拟再次启动）已无残留 → 不再报警。
    expect(ErrorLogService.readAndClearBreadcrumb(f), isNull);
  });

  test('正常导入：start 写入、end 清除后无残留可恢复', () {
    // 直接以静态原语模拟一本词典 start→end 的生命周期（不依赖单例文件路径）。
    final f = File('${tmp.path}/import_crash_breadcrumb.txt')
      ..writeAsStringSync('native 词典导入未返回：good.zip'); // markImportStart
    expect(f.existsSync(), isTrue);

    // markImportEnd 等价：导入返回后删除面包屑。
    if (f.existsSync()) f.deleteSync();

    // 下次启动恢复检查：无残留。
    expect(ErrorLogService.readAndClearBreadcrumb(f), isNull);
  });

  test('历史错误日志含坏 UTF-8 字节时 init 仍能恢复可读尾部', () async {
    File(
      '${tmp.path}/error_log.txt',
    ).writeAsBytesSync(<int>[0xFF, 0xFE, ...'valid tail'.codeUnits]);

    await ErrorLogService.instance.init(directoryOverride: tmp);

    expect(ErrorLogService.instance.getFullLog(), contains('valid tail'));
    await ErrorLogService.instance.clear();
  });

  test('坏 UTF-8 历史错误日志截断后仍受 512KB 字节上限约束', () async {
    final File logFile = File('${tmp.path}/error_log.txt')
      ..writeAsBytesSync(List<int>.filled(600 * 1024, 0xFF));

    await ErrorLogService.instance.init(directoryOverride: tmp);

    expect(logFile.lengthSync(), lessThanOrEqualTo(512 * 1024));
    await ErrorLogService.instance.clear();
  });

  test('运行期 fatal 日志追加后立即受 512KB 字节上限约束', () async {
    final File logFile = File('${tmp.path}/error_log.txt');
    await ErrorLogService.instance.init(directoryOverride: tmp);

    ErrorLogService.instance.logFatal(
      'Runtime.bigFatal',
      '${'x' * (700 * 1024)}FATAL_TAIL',
    );

    final String content = logFile.readAsStringSync();
    expect(logFile.lengthSync(), lessThanOrEqualTo(512 * 1024));
    expect(content, contains('Runtime.bigFatal'));
    expect(content, contains('FATAL_TAIL'));
    await ErrorLogService.instance.clear();
  });

  test('运行期普通日志异步追加后受 512KB 字节上限约束', () async {
    final File logFile = File('${tmp.path}/error_log.txt');
    await ErrorLogService.instance.init(directoryOverride: tmp);

    ErrorLogService.instance.log(
      'Runtime.bigAsync',
      '${'y' * (700 * 1024)}ASYNC_TAIL',
    );
    // TODO-1383：log() 的落盘是 fire-and-forget 异步（error_log_service.dart 的
    // _appendToFile）。原先靠 pumpEventQueue(times: 20) 猜时序，在并发全量 flutter
    // test（多进程抢盘 IO）下 20 次事件轮转不足以等 700KB 写入+回读裁剪落定 →
    // 断言读到半成品 / append 落在 tearDown 删目录之后（Windows errno 32 /
    // PathNotFound）而漂移误红。改为确定性 await 串行落盘链，断言逻辑不变。
    await ErrorLogService.instance.pendingFileWrite;

    final String content = logFile.readAsStringSync();
    expect(logFile.lengthSync(), lessThanOrEqualTo(512 * 1024));
    expect(content, contains('Runtime.bigAsync'));
    expect(content, contains('ASYNC_TAIL'));
    await ErrorLogService.instance.clear();
  });

  test('clear 清空运行期日志、历史日志和落盘文件', () async {
    final File logFile = File('${tmp.path}/error_log.txt')
      ..writeAsStringSync('previous-run-error');
    await ErrorLogService.instance.init(directoryOverride: tmp);

    expect(
      ErrorLogService.instance.getFullLog(),
      contains('previous-run-error'),
    );
    ErrorLogService.instance.logFatal('Runtime.clearSmoke', 'fresh-error');
    expect(ErrorLogService.instance.entries, isNotEmpty);
    expect(logFile.readAsStringSync(), contains('fresh-error'));

    await ErrorLogService.instance.clear();

    expect(ErrorLogService.instance.entries, isEmpty);
    expect(
      ErrorLogService.instance.getFullLog(),
      isNot(contains('previous-run-error')),
    );
    expect(
      ErrorLogService.instance.getFullLog(),
      isNot(contains('fresh-error')),
    );
    expect(logFile.readAsStringSync(), isEmpty);
  });

  group('TODO-892：native 步进面包屑', () {
    test('importStepBreadcrumbDir 在 init 后指向注入目录', () async {
      await ErrorLogService.instance.init(directoryOverride: tmp);
      expect(ErrorLogService.instance.importStepBreadcrumbDir, tmp.path);
    });

    Future<List<ExitReportEntry>> nextLaunch({required bool clean}) async {
      File('${tmp.path}/session_marker.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': 4242,
          'startedAt': 1000,
          'version': 'v',
          'lifecycle': clean ? 'exit' : 'resumed',
          'lifecycleAt': 4000,
          'clean': clean,
          'initialised': true,
        }),
      );
      await ErrorLogService.instance.init(directoryOverride: tmp);
      expect(ErrorLogService.instance.entries, isEmpty);
      return <ExitReportEntry>[
        for (final ExitReportEntry e in await PreviousExitLog.collect(
          diagnosticsDir: tmp,
          version: 'v',
          isAndroid: false,
          isWindows: false,
          isMacOS: false,
          isIOS: false,
          nowMs: 9000,
        ))
          if (e.source == kActivityCrashRecoveredSource) e,
      ];
    }

    File importFile() => File('${tmp.path}/import_crash_breadcrumb.txt');
    // 文件名必须与 native import_breadcrumb::kStepFileName 一致。
    File stepFile() => File('${tmp.path}/import_step_breadcrumb.txt');

    test('导入中停在前台没了：文件名与 native 最后步骤都按严重记，读完即删', () async {
      importFile().writeAsStringSync('native 词典导入未返回：C:/dicts/big.zip');
      stepFile().writeAsStringSync('yomitan: term_bank #3 / term_bank_3.json');

      final List<ExitReportEntry> entries = await nextLaunch(clean: false);

      expect(entries, hasLength(2));
      expect(entries.every((ExitReportEntry e) => e.severe), isTrue);
      final String text = entries.map((ExitReportEntry e) => e.text).join('\n');
      expect(text, contains('big.zip'));
      expect(text, contains('yomitan: term_bank #3 / term_bank_3.json'));
      expect(importFile().existsSync(), isFalse);
      expect(stepFile().existsSync(), isFalse);
    });

    test('只有 native 步进文件残留、且写到半个字符：仍报告最后步骤', () async {
      stepFile().writeAsBytesSync(<int>[
        ...utf8.encode('yomitan: media #1 / '),
        0xe8,
        0xbe,
      ]);

      final ExitReportEntry e = (await nextLaunch(clean: false)).single;
      expect(e.text, contains('yomitan: media #1 / '));
      expect(stepFile().existsSync(), isFalse);
    });

    test('导入中正常退出：只作诊断，不报崩溃', () async {
      importFile().writeAsStringSync('native 词典导入未返回：C:/dicts/big.zip');
      expect((await nextLaunch(clean: true)).single.severe, isFalse);
    });

    test('两个面包屑都不存在（正常路径）：不产生条目', () async {
      expect(await nextLaunch(clean: false), isEmpty);
    });

    tearDown(() async {
      // TODO-1383：这些用例经 init() 可能触发写日志，其
      // fire-and-forget 落盘（_appendToFile）会与顶层 tearDown 的 deleteSync 竞态
      // （Windows errno 32 / PathNotFound）。先确定性排空在途落盘链再清 + 删目录。
      await ErrorLogService.instance.pendingFileWrite;
      await ErrorLogService.instance.clear();
    });
  });
}
