import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'dart_executable.dart';

/// 测试要起的 Dart 子进程脚本（`test/**/*.dart` 里的辅助脚本），事先编成 kernel 快照再跑。
///
/// 裸跑 `dart <脚本>.dart` 时，子进程每起一次都要从源码把整条 import 图编一遍：fushi_server
/// 的持锁脚本经 `server_data_lock.dart` 拉进 fushi_core / fushi_engine，本机空闲时约 15 秒，
/// CI 的慢机器上超过 30 秒。这笔编译落在用例默认的 30 秒预算里，用例就在「等子进程就绪」
/// 那一步超时（BUG-6218）。这里在 `setUpAll`（package:test 给它 12 分钟的固定预算）里编
/// 一次，用例里起进程只剩 VM 装载快照（约 1 秒）。
///
/// 必须在 `main` / `group` 的声明期调用：它自己登记 `setUpAll` 编译、`tearDownAll` 删产物。
/// 用例跑起来之前没编好就是用法错，[CompiledDartScript.start] / [CompiledDartScript.run]
/// 直接抛。
///
/// 脚本不能解析 native asset（sqlite3 等）：要开库的真进程先 `dart build cli --target`
/// 编成产物（fushi_server 的 `built_cli.dart`、fushi_core 的
/// `migration_v183/support/concurrent_open.dart`），映射随产物。`dart compile kernel` 不跑
/// build hook，也不改写 workspace 共享的 `.dart_tool/native_assets.yaml`。
///
/// fushi_core / fushi_engine / fushi_server 的 `test/support/compiled_script.dart` 是逐字节
/// 相同的同一份（各包测试互相不能 import）；守卫
/// `packages/fushi_server/test/jit_subprocess_native_assets_guard_test.dart` 管住三份一致、
/// 包测试只经它起脚本子进程。
final class CompiledDartScript {
  CompiledDartScript._(this.script);

  /// 相对包根目录（`dart test` / `flutter test` 的工作目录）的脚本路径。
  final String script;

  String? _kernel;

  String get _kernelPath =>
      _kernel ??
      (throw StateError(
        '$script 还没编成快照：compiledDartScript 必须在 main / group 声明期调用',
      ));

  /// 起子进程跑快照，[args] 原样传给脚本的 `main`。
  Future<Process> start(
    List<String> args, {
    Map<String, String>? environment,
  }) => Process.start(_vmExecutable(), <String>[
    _kernelPath,
    ...args,
  ], environment: environment);

  /// 跑快照到结束。
  Future<ProcessResult> run(
    List<String> args, {
    Map<String, String>? environment,
  }) => Process.run(_vmExecutable(), <String>[
    _kernelPath,
    ...args,
  ], environment: environment);
}

/// 跑快照的 VM：SDK 里 `dart` 旁边有 `dartvm` 就直接用它（`dart` 这时是启动器，在自己的
/// Job Object 里把 `dartvm` 当子进程起；Windows 上杀掉启动器，真正跑脚本、持着锁的子进程
/// 不跟着死，「结束持有进程、等它退出」类用例就换不了库），否则就是 `dart` 本身。与
/// `fushi/tool/sched/sched_launch.dart` 的 `schedVmExecutable` 同一判据。
String _vmExecutable() {
  final String dart = dartExecutable();
  final File vm = File(
    p.join(p.dirname(dart), Platform.isWindows ? 'dartvm.exe' : 'dartvm'),
  );
  return vm.existsSync() ? vm.path : dart;
}

/// 登记把 [script] 编成 kernel 快照的 `setUpAll`，返回之后起子进程用的句柄。
CompiledDartScript compiledDartScript(String script) {
  final CompiledDartScript compiled = CompiledDartScript._(script);
  Directory? out;
  setUpAll(() async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_test_script_',
    );
    out = dir;
    final String kernel = p.join(
      dir.path,
      '${p.basenameWithoutExtension(script)}.dill',
    );
    final Uri? packages = await Isolate.packageConfig;
    final ProcessResult r = await Process.run(dartExecutable(), <String>[
      'compile',
      'kernel',
      if (packages != null) '--packages=${packages.toFilePath()}',
      script,
      '-o',
      kernel,
    ]);
    if (r.exitCode != 0 || !File(kernel).existsSync()) {
      throw StateError(
        'dart compile kernel $script 失败 ${r.exitCode}:\n${r.stdout}\n${r.stderr}',
      );
    }
    compiled._kernel = kernel;
  });
  tearDownAll(() async {
    final Directory? dir = out;
    if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
  });
  return compiled;
}
