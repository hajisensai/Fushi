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
// 峰值 RSS worker）经各包 `test/support/compiled_script.dart` 编成 kernel 快照再跑（见下面第二条），
// 也不许用 `dart run`：它跑完会把共享映射留成悬空。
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
        r'(?:[dD]artExecutable\(\)|Platform\.resolvedExecutable)\s*,\s*'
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

  // 同类第二条：裸跑 `dart <脚本>.dart` 时子进程每起一次都要从源码编整条 import 图（持锁脚本
  // 本机空闲约 15 秒、CI 上超过 30 秒），这笔编译落在用例 30 秒默认预算里就是超时伪红；超时
  // 的用例体还会接着跑，连带后面的用例一起红（BUG-6218）。脚本子进程一律经各包
  // `test/support/compiled_script.dart` 在 setUpAll 里编成 kernel 快照再起；直接拿 Dart VM
  // 起进程只许出现在它和 `dart build cli` 的两个出口里。
  test('包测试起 Dart 脚本子进程一律经 compiled_script.dart 的 kernel 快照', () {
    final Directory packages = Directory(
      p.normalize(p.join(Directory.current.path, '..')),
    );
    const List<String> owners = <String>[
      'fushi_core',
      'fushi_engine',
      'fushi_server',
    ];
    final List<String> copies = <String>[
      for (final String pkg in owners)
        File(
          p.join(packages.path, pkg, 'test', 'support', 'compiled_script.dart'),
        ).readAsStringSync(),
    ];
    for (int i = 1; i < copies.length; i++) {
      expect(
        copies[i],
        copies.first,
        reason:
            '${owners[i]}/test/support/compiled_script.dart 与 ${owners.first} 的那份不一致：三份要逐字节相同',
      );
    }

    // 允许直接拿 Dart VM 起进程的文件：快照助手本身，与 `dart build cli` 的两个出口。
    const Set<String> allowed = <String>{
      'compiled_script.dart',
      'built_cli.dart',
      'concurrent_open.dart',
    };
    final RegExp vmCall = RegExp(r'(?<![\w.])dartExecutable\(\)');
    final RegExp definition = RegExp(r'String\s+dartExecutable\(\)');
    final RegExp resolvedSpawn = RegExp(
      r'Process\.(?:run|start)\(\s*Platform\.resolvedExecutable',
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final FileSystemEntity pkg in packages.listSync()) {
      final Directory test = Directory(p.join(pkg.path, 'test'));
      if (pkg is! Directory || !test.existsSync()) continue;
      for (final FileSystemEntity e in test.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final String name = p.basename(e.path);
        if (name == 'jit_subprocess_native_assets_guard_test.dart') continue;
        scanned++;
        final String text = e.readAsStringSync();
        final int calls =
            vmCall.allMatches(text).length - definition.allMatches(text).length;
        final String rel = p.relative(e.path, from: packages.path);
        if (calls > 0 && !allowed.contains(name)) {
          offenders.add('$rel: 直接拿 Dart VM 起进程（脚本子进程用 compiledDartScript）');
        }
        if (resolvedSpawn.hasMatch(text)) {
          offenders.add(
            '$rel: Process.run/start(Platform.resolvedExecutable …)（脚本子进程用 compiledDartScript）',
          );
        }
      }
    }
    expect(scanned, greaterThan(100), reason: '目录枚举没扫到包测试，守卫失效');
    expect(offenders, isEmpty);
  });
}
