// 守卫：包测试不起会解析 native asset 的 JIT Dart 子进程（`dart run <脚本>`、裸跑
// `bin/fushi_server.dart`）。
//
// JIT 子进程的 native asset 映射（sqlite3 等）来自 workspace 共享的
// `.dart_tool/native_assets.yaml`：kernel service 在 package_config 旁边读它。这份文件由最后
// 一个 `dart run` / `dart test` 写，指向那个进程自己的 `$TMPDIR/dart_native_assets_*/`，进程
// 退出时目录随之删除；裸 `dart <脚本>` 不跑 hook、只读它，`dart run <脚本>` 先写后编、中间会被
// 并发的另一个 dartdev 进程改写。所以同包里一个 `dart run` 子进程跑完，后面的 JIT 子进程开库
// 就是 `Failed to load dynamic library '/tmp/dart_native_assets_*/lib/libsqlite3.so'`，未捕获、
// 进程 255 退出（CI 上 dict_commands_test 期望 69 实得 255）。
//
// 要真进程跑服务端用 `support/built_cli.dart` 的 `buildFushiServerCli`（`dart build cli`，
// native assets 随产物的 `bundle/lib/`）；别的要开库的子进程同样先 `dart build cli --target`
// （如 fushi_core 的 `buildOpenProcessExecutable`）。不碰 native asset 的小脚本（持锁、打印隔离、
// 峰值 RSS worker）可以裸跑 `dart <脚本>`，但不许用 `dart run`：它跑完会把共享映射留成悬空。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'packages/*/test 下没有 `dart run <脚本>` 子进程，也没有 JIT 起 bin/fushi_server.dart',
    () {
      final Directory packages = Directory(
        p.normalize(p.join(Directory.current.path, '..')),
      );
      // `<VM>, <String>['run', …]`：VM 是测试里取 dart 可执行文件的几种写法。
      final RegExp dartRun = RegExp(
        r"(?:[dD]artExecutable\(\)|Platform\.resolvedExecutable)\s*,\s*"
        r"(?:<String>)?\[\s*'run'\s*,",
      );
      final RegExp serverEntry = RegExp(
        r"""'bin'\s*,\s*'fushi_server\.dart'|bin/fushi_server\.dart'""",
      );
      final RegExp spawnsDart = RegExp(
        r'Process\.(?:run|start)\(\s*(?:[dD]artExecutable\(\)|Platform\.resolvedExecutable)',
      );
      final List<String> offenders = <String>[];
      int spawning = 0;
      for (final FileSystemEntity pkg in packages.listSync()) {
        final Directory test = Directory(p.join(pkg.path, 'test'));
        if (pkg is! Directory || !test.existsSync()) continue;
        for (final FileSystemEntity e in test.listSync(recursive: true)) {
          if (e is! File || !e.path.endsWith('.dart')) continue;
          final String name = p.basename(e.path);
          if (name == 'jit_subprocess_native_assets_guard_test.dart') continue;
          final String text = e.readAsStringSync();
          if (spawnsDart.hasMatch(text)) spawning++;
          final String rel = p.relative(e.path, from: packages.path);
          if (dartRun.hasMatch(text)) offenders.add('$rel: dart run <脚本>');
          // 本包里 built_cli.dart 把 bin/fushi_server.dart 交给 `dart build cli`，是唯一的合法引用
          // （fushi_lints 的测试只把这个路径当 lint 夹具的文件名，不起进程）。
          if (p.basename(pkg.path) == 'fushi_server' &&
              name != 'built_cli.dart' &&
              serverEntry.hasMatch(text)) {
            offenders.add(
              '$rel: 引用 bin/fushi_server.dart（真进程用 buildFushiServerCli）',
            );
          }
        }
      }
      expect(spawning, greaterThan(3), reason: '目录枚举没找到起 Dart 子进程的测试，守卫失效');
      expect(offenders, isEmpty);
    },
  );
}
