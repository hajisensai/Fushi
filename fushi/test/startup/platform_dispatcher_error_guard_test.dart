import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// TODO-607 P0-1/①：main.dart 必须装 PlatformDispatcher.onError，并让致命级错误
/// （FlutterError / UncaughtZone / PlatformDispatcher）走同步写落盘（不 fsync，BUG-4943）。
///
/// 此前 main.dart 只有 FlutterError.onError + runZonedGuarded 的 onError，平台/引擎
/// 层未捕获的异步错误（platform message handler、原生回调、microtask）不经这两条，
/// 走 PlatformDispatcher.onError——没装这个钩子时这类错误对错误日志完全不可见
/// （用户报「嵌套查词闪退、错误日志一片空白」的一类来源）。
///
/// 钩子的赋值在四个入口共用的 `installTopLevelErrorHooks`（`top_level_error_hooks.dart`，
/// 只读拒绝先吸收），主界面经它的 `onFlutterError` / `onPlatformError` 交自己的处理；所以
/// 守卫分两半钉：共用安装器把两个钩子装上并把处理结果原样转交，main.dart 经安装器交的
/// 处理体落盘致命级。
///
/// native 闪退无法在 host 单测复现，用源码扫描守卫钉住这条启动配置不被回归删除
/// （与 BUG-070 media_kit pitch 守卫同范式）。
void main() {
  late String src;
  late String hooks;

  setUp(() {
    src = File('lib/app_main.dart').readAsStringSync().replaceAll('\r\n', '\n');
    hooks = File(
      'lib/src/startup/top_level_error_hooks.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
  });

  /// main.dart 经共用安装器交出的命名回调 [name] 的处理体（花括号配对定边界）。
  String mainHandler(String name, String signature) {
    final int install = src.indexOf('installTopLevelErrorHooks(');
    expect(
      install,
      isNonNegative,
      reason: 'main.dart 必须经 installTopLevelErrorHooks 装顶层错误钩子',
    );
    final int at = src.indexOf('$name: $signature {', install);
    expect(at, isNonNegative, reason: 'main.dart 必须给安装器交 $name');
    return balancedBlockFrom(src, at, what: name);
  }

  /// 共用安装器里对钩子 [hook] 的赋值体。
  String installedHook(String hook) {
    final int at = hooks.indexOf('$hook = (');
    expect(at, isNonNegative, reason: '共用安装器必须给 $hook 赋值');
    return balancedBlockFrom(hooks, at, what: hook);
  }

  test('main.dart 装载 PlatformDispatcher.instance.onError', () {
    expect(
      installedHook('PlatformDispatcher.instance.onError'),
      contains('return onPlatformError(error, stack);'),
      reason: '共用安装器必须把平台错误交给入口的处理并原样返回它的结果',
    );
    mainHandler('onPlatformError', '(Object error, StackTrace stack)');
  });

  test('PlatformDispatcher.onError 写错误日志（致命级同步落盘）并返回 true', () {
    final String body = mainHandler(
      'onPlatformError',
      '(Object error, StackTrace stack)',
    );
    // onError 回调体里必须把错误写进 ErrorLogService（致命级 logFatal）。
    expect(
      body,
      contains("ErrorLogService.instance.logFatal('PlatformDispatcher'"),
      reason: 'PlatformDispatcher 异常必须经 logFatal 同步落盘',
    );
    // 必须返回 true，标记「已处理」，避免引擎再当未处理崩溃重复上报。
    expect(body, contains('return true;'), reason: 'onError 必须返回 true');
  });

  test('致命级错误（FlutterError / UncaughtZone）走 logFatal 同步写', () {
    // 判据是「处理体里调的是 logFatal」，不是来源字符串长什么样：来源已由
    // flutterErrorLogSource(details) 按 details 推导（这样日志里能看到
    // FlutterError/RenderFlex 这类可读上下文），点名旧字面量只会挡住改进。
    expect(
      installedHook('FlutterError.onError'),
      contains('onFlutterError(details);'),
      reason: '共用安装器必须把框架错误交给入口的处理',
    );
    final String flutterErrorBody = mainHandler(
      'onFlutterError',
      '(FlutterErrorDetails details)',
    );
    expect(
      flutterErrorBody.contains('ErrorLogService.instance.logFatal('),
      isTrue,
      reason: 'FlutterError 是致命级，须 logFatal 同步落盘（崩溃前存活）',
    );
    expect(
      RegExp(r'ErrorLogService\.instance\.log\(').hasMatch(flutterErrorBody),
      isFalse,
      reason:
          '这条守卫真正要挡的退化：换回普通 log（异步 append）——'
          '错误若紧接着把进程带崩就来不及写盘',
    );
    expect(
      flutterErrorBody.contains('flutterErrorLogSource(details)'),
      isTrue,
      reason: '来源须按 details 推导，别退回一律 FlutterError（那正是 BUG-1966）',
    );
    expect(
      RegExp(r"logFatal\('UncaughtZone'").hasMatch(src),
      isTrue,
      reason: 'runZonedGuarded 的 UncaughtZone 须 logFatal 同步落盘',
    );
  });

  test('logFatal 用 writeAsStringSync 同步写（崩溃前存活），不 fsync（BUG-4943）', () {
    final String svc = File(
      'lib/src/utils/misc/error_log_service.dart',
    ).readAsStringSync();
    final int idx = svc.indexOf('void logFatal(');
    expect(idx, isNonNegative, reason: '必须有 logFatal 方法');
    // logFatal 方法体内同步写文件：写进页缓存后进程怎么死都留得下；fsync 只防整机掉电，
    // 却会在主线程上卡成 ANR，见 diagnostic_marker_no_fsync_guard_test.dart。
    final String body = svc.substring(idx, idx + 1000);
    expect(
      RegExp(r'_logFile\?\.writeAsStringSync\(', dotAll: true).hasMatch(body),
      isTrue,
      reason: 'logFatal 必须同步写，否则崩溃前来不及排上异步写',
    );
  });
}
