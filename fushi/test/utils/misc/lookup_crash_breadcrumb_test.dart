import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';

/// TODO-607 P0-2/②：查词面包屑——**独立**文件 lookup_crash_breadcrumb.txt。
///
/// 嵌套查词触发的 native 进程级闪退绕过所有 Dart 错误捕获，异步日志来不及落盘；
/// [ErrorLogService.markLookupStackDepth] 在查词栈层进出时**同步**写面包屑，进程
/// 没的时候弹窗还开着它就会留下。残留只说明「当时在查词」，算不算崩溃由
/// [PreviousExitLog] 按上次会话的判定回答（BUG-6395）。
void main() {
  final ErrorLogService svc = ErrorLogService.instance;
  late Directory tmp;

  File lookupBreadcrumb() => File('${tmp.path}/lookup_crash_breadcrumb.txt');
  File importBreadcrumb() => File('${tmp.path}/import_crash_breadcrumb.txt');

  /// 空白 = 没有标记（清除不删文件，见 [HeldMarkerFile]）。
  bool hasLookupBreadcrumb() =>
      lookupBreadcrumb().existsSync() &&
      lookupBreadcrumb().readAsStringSync().trim().isNotEmpty;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_lookup_bc_test');
    await svc.init(directoryOverride: tmp);
    await svc.clear();
  });

  tearDown(() async {
    await HeldMarkerFile.closeAllForTesting();
    // 单例 ErrorLogService 仍持有指向本 tmp 的 _logFile（异步 _appendToFile 可能在
    // 飞），Windows 文件锁下 deleteSync 偶发 errno=32。删失败不影响断言，OS 退出回收。
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } catch (_) {
      // ignore: Windows 文件句柄释放时机不可控，留给 OS 回收。
    }
  });

  test('查词面包屑文件名与导入面包屑独立（不复用同一文件）', () {
    svc.markLookupStackDepth(2, topTerm: '言葉');
    expect(
      hasLookupBreadcrumb(),
      isTrue,
      reason: '查词面包屑必须写进 lookup_crash_breadcrumb.txt',
    );
    expect(
      importBreadcrumb().existsSync(),
      isFalse,
      reason: '绝不能复用导入的 import_crash_breadcrumb.txt',
    );
  });

  test('栈深度<=0 清掉查词面包屑（栈空后崩溃与查词无关）', () {
    svc.markLookupStackDepth(2, topTerm: 'x');
    expect(hasLookupBreadcrumb(), isTrue);
    svc.markLookupStackDepth(0);
    expect(hasLookupBreadcrumb(), isFalse, reason: '深度归 0 = 所有弹窗关闭，应清面包屑');
  });

  test('面包屑内容含栈深度（嵌套层数）与栈顶词', () {
    svc.markLookupStackDepth(3, topTerm: '辞書');
    final String body = lookupBreadcrumb().readAsStringSync();
    expect(body, contains('栈深度=3'));
    expect(body, contains('辞書'));
  });

  /// 上次会话的标记。[clean] = 走完了退出链；[exitReason] = 已发起退出但没走完。
  void writeSession({bool clean = false, String? exitReason}) {
    File('${tmp.path}/session_marker.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pid': 4242,
        'startedAt': 1000,
        'version': 'v',
        'lifecycle': clean ? 'exit' : 'resumed',
        'lifecycleAt': 4000,
        'clean': clean,
        'initialised': true,
        'exitReason': exitReason,
      }),
    );
  }

  /// 模拟下次启动：先 init，再由 PreviousExitLog 收面包屑，返回活动面包屑条目。
  Future<List<ExitReportEntry>> nextLaunch() async {
    await svc.init(directoryOverride: tmp);
    final List<ExitReportEntry> entries = await PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'v',
      isAndroid: false,
      isWindows: false,
      isMacOS: false,
      isIOS: false,
      nowMs: 9000,
    );
    return <ExitReportEntry>[
      for (final ExitReportEntry e in entries)
        if (e.source == kActivityCrashRecoveredSource) e,
    ];
  }

  test('弹窗开着时正常退出：不报查词崩溃，只留诊断（KHMoUXnGzc）', () async {
    svc.markLookupStackDepth(1, topTerm: 'brakes');
    writeSession(clean: true);

    final ExitReportEntry e = (await nextLaunch()).single;

    expect(e.severe, isFalse);
    expect(e.text, contains('brakes'));
    expect(e.text, contains('正常退出'));
    expect(svc.entries, isEmpty, reason: 'init 不得自己把残留记成错误，否则正常退出又会被报成查词闪退');
    expect(hasLookupBreadcrumb(), isFalse, reason: '读出即清');
  });

  test('弹窗开着时退出、退出链没走完：同样不算查词崩溃', () async {
    svc.markLookupStackDepth(1, topTerm: 'brakes');
    writeSession(exitReason: 'windowClose');

    expect((await nextLaunch()).single.severe, isFalse);
  });

  test('查词中停在前台没了：仍按严重记，带栈深度与栈顶词', () async {
    svc.markLookupStackDepth(2, topTerm: '嵌套');
    writeSession();

    final ExitReportEntry e = (await nextLaunch()).single;

    expect(e.severe, isTrue);
    expect(e.text, contains('「lookup」'));
    expect(e.text, contains('栈深度=2'));
    expect(e.text, contains('嵌套'));
    expect(await nextLaunch(), isEmpty, reason: '下次启动不重复报');
  });

  test('无残留面包屑时不产生条目（正常路径）', () async {
    writeSession();
    expect(await nextLaunch(), isEmpty);
  });

  test('查词与导入面包屑互不干扰：各自成条', () async {
    importBreadcrumb().writeAsStringSync('[t] broken.zip');
    svc.markLookupStackDepth(1, topTerm: '词');
    writeSession();

    final List<String> texts = <String>[
      for (final ExitReportEntry e in await nextLaunch()) e.text,
    ];
    expect(texts, hasLength(2));
    expect(texts, contains(contains('「lookup」')));
    expect(texts, contains(contains('「dict_import」')));
  });
}
