// git pathspec 的 `*` 跨目录匹配，声明按它的实际范围写。
// tests-for-changes: **/*.mjs
// tests-for-changes: **/*.ps1
// tests-for-changes: **/*.py
// tests-for-changes: **/*.sh
// tests-for-changes: fushi/tool/**/*.dart
// tests-for-changes: packages/**/tool/**/*.dart
// tests-for-changes: pubspec.yaml
// tests-for-changes: tool/**/*.dart
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 本机起 `flutter test|drive|run` 会加载（或打包）prebuilt 原生库，库必须先与源码一致
/// （fushi/tool/test_flow/host_native_libs.dart）。入口按类收口：仓库里凡是自己起 Flutter 的脚本 / 工具，
/// 起 Flutter 的那一句要么经 tool/heavy.dart（它对本机执行的命令一律先核对），要么写成
/// `dart fushi/tool/ensure_native_libs.dart -- <命令>`（核对与运行在同一把 worktree 锁下）；Dart 工具真调
/// `ensureHostNativeLibs` / `runWithHostNativeLibs`；构建容器里的脚本起 Flutter 前真跑 `tool/native_libs.sh`。
/// 认的是真实调用，不是文本里提到（注释里写一句 heavy.dart 不算）。都不是、也不在下面台账里写明为什么与本机
/// prebuilt 无关的，这里红。
void main() {
  final String repo = p.normalize(p.absolute('..'));

  /// 不经核对也对的入口，及理由。
  const Map<String, String> exempt = <String, String>{
    'fushi/integration_test/support/fake_ankimobile/run_sim_itest.sh':
        'iOS 模拟器：app 链 iOS 伞形静态库，不加载主机 prebuilt',
    'fushi/integration_test/support/run_sim_touch_itest.sh':
        'iOS 模拟器：app 链 iOS 伞形静态库，不加载主机 prebuilt',
    'fushi/tool/ios_background_download_host.sh':
        'iOS 模拟器：app 链 iOS 伞形静态库，不加载主机 prebuilt',
    'fushi/tool/dist_test/worker_prepare.sh':
        'dist worker：按快照源码编库（同一个 key --features）',
    'fushi/tool/dist_test/worker_run.sh':
        'dist worker：库由 worker_prepare.sh 按快照源码编',
    'ci/run-named-itests.sh':
        '直接起的 flutter drive 只在 Android 模拟器上跑，不加载主机 prebuilt；'
        'Windows 那支交给 run_windows_itest.ps1，由它核对',
    'tool/run_game_stream_android_qa.ps1': 'Android 真机，不加载主机 prebuilt',
    '.github/scripts/run_windows_only_tests.sh':
        '只在 CI 的 windows job 里跑：同一 job 前面已按本次提交的源码编好全部原生 DLL'
        '（FUSHI_COMPUTE_LIB 等已写进环境），没有可能过期的本机 prebuilt；本机跑这些测试走 heavy.dart',
  };

  // A statement that starts Flutter with one of the verbs (directly, through a
  // variable naming the launcher, or quoted inside a string handed to a shell).
  // A verb followed by non-ASCII text is prose (`flutter test 的硬依赖`).
  final RegExp shellStart = RegExp(
    r'''(^|[\s;&|("'`])(flutter(\.bat)?|"?\$\{?\w*[Ff]lutter\w*\}?"?)\s+(test|drive|run)\b(?!\s*[^\x00-\x7f])''',
  );
  // PowerShell: the verb as the first element of an argument array.
  final RegExp psArrayVerb = RegExp(r'''^\s*"(test|drive)",?\s*$''');
  // Python / JS: the launcher and the verb as separate list elements.
  final RegExp listStart = RegExp(
    r'''["']flutter(\.bat|\.cmd)?["']\s*,\s*\[?\s*["'](test|drive|run)["']''',
  );
  final RegExp quotedStart = RegExp(
    r'''["']flutter(\.bat|\.cmd)?\s+(test|drive|run)\b''',
  );
  // Dart: a process start whose argument list carries the verb (tool/ starts
  // its processes through test_flow/step_processes.dart: `steps.start(`).
  final RegExp dartProcess = RegExp(
    r'Process\.(start|run)(Sync)?\(|\bsteps\.start\(',
  );
  final RegExp dartVerb = RegExp(
    r"""^\s*'(test|drive)',\s*$""",
    multiLine: true,
  );
  final RegExp prose = RegExp(
    r'^\s*(echo|printf|Write-Host|Write-Output|throw|die|print|console\.log)\b',
  );

  // The real calls.
  final RegExp wrapped = RegExp(
    r'''(heavy|ensure_native_libs)\.dart\b[^\n]*?\s["']?--["']?(\s|$)''',
  );
  final RegExp nativeLibsPrepare = RegExp(
    r'''(^|[\s;&|(])(bash|sh)\s+\S*tool/native_libs\.sh\b(?!\s+--check)''',
  );
  final RegExp psEnsureArray = RegExp(
    r'''["']--["']\s*,\s*\$\w*[Ff]lutter\w*''',
  );
  final RegExp dartCall = RegExp(
    r'''\b(ensureHostNativeLibs|runWithHostNativeLibs)\(|['"][^'"\n]*heavy\.dart['"]''',
  );

  String commentPrefix(String rel) =>
      rel.endsWith('.dart') || rel.endsWith('.mjs') ? '//' : '#';

  /// The logical lines of code in [text]: comments, prose and (PowerShell)
  /// block comments dropped, line continuations joined.
  List<String> codeLines(String rel, String text) {
    String code = text;
    if (rel.endsWith('.ps1')) {
      code = code
          .replaceAll(RegExp(r'<#[\s\S]*?#>'), '')
          .replaceAll(RegExp(r'`\n'), ' ');
    } else if (rel.endsWith('.sh')) {
      code = code.replaceAll(RegExp(r'\\\n'), ' ');
    }
    final String c = commentPrefix(rel);
    return <String>[
      for (final String line in code.split('\n'))
        if (!line.trimLeft().startsWith(c) && !prose.hasMatch(line)) line,
    ];
  }

  /// Why [rel] starts Flutter without the check, or null when it does not
  /// start Flutter at all ('' when it does and checks).
  String? verdict(String rel, String text) {
    final List<String> lines = codeLines(rel, text);
    if (rel.endsWith('.dart')) {
      if (!(dartProcess.hasMatch(text) && dartVerb.hasMatch(text))) {
        return null;
      }
      return lines.any(dartCall.hasMatch)
          ? ''
          : 'starts flutter test|drive without ensureHostNativeLibs / '
                'runWithHostNativeLibs / heavy.dart';
    }
    bool starts = false;
    final List<String> bare = <String>[];
    int? prepared;
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i];
      if (nativeLibsPrepare.hasMatch(line)) prepared ??= i;
      // Python / JS: only an argument list or a command string; prose in a
      // docstring (`flutter test` in backquotes) starts nothing.
      final bool here = rel.endsWith('.py') || rel.endsWith('.mjs')
          ? listStart.hasMatch(line) || quotedStart.hasMatch(line)
          : shellStart.hasMatch(line);
      if (here) {
        starts = true;
        if (!wrapped.hasMatch(line) && (prepared == null || prepared > i)) {
          bare.add(line.trim());
        }
      }
      if (rel.endsWith('.ps1') && psArrayVerb.hasMatch(line)) {
        starts = true;
        final bool viaEnsure =
            lines.any((String l) => l.contains('ensure_native_libs.dart')) &&
            lines.any(psEnsureArray.hasMatch);
        if (!viaEnsure) bare.add(line.trim());
      }
    }
    if (!starts) return null;
    return bare.isEmpty ? '' : 'not through heavy / ensure: ${bare.first}';
  }

  final List<String> tracked =
      (Process.runSync('git', <String>[
                'ls-files',
                '--',
                '*.ps1',
                '*.sh',
                '*.py',
                '*.mjs',
                'fushi/tool/*.dart',
                'tool/*.dart',
                'packages/*/tool/*.dart',
                'pubspec.yaml',
              ], workingDirectory: repo).stdout
              as String)
          .split('\n')
          .where((String l) => l.isNotEmpty)
          .toList();

  test('起 Flutter 的脚本都经 heavy.dart / ensure_native_libs.dart -- 或真调核对', () {
    expect(tracked.length, greaterThan(50), reason: 'git ls-files 没列出东西');
    final List<String> starters = <String>[];
    final List<String> unchecked = <String>[];
    for (final String rel in tracked) {
      if (rel.startsWith('.codex-test/') ||
          rel.contains('/test/') ||
          rel.endsWith('_test.py') ||
          rel.endsWith('.test.mjs')) {
        continue;
      }
      final File f = File(p.join(repo, rel));
      if (!f.existsSync()) continue;
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      final String? why = verdict(rel, text);
      if (why == null) continue;
      starters.add(rel);
      if (exempt.containsKey(rel)) continue;
      if (why.isNotEmpty) unchecked.add('$rel: $why');
    }
    expect(
      starters,
      containsAll(<String>[
        'fushi/tool/run_windows_itest.ps1',
        'fushi/tool/design_preview/render_previews.ps1',
        'fushi/tool/design_preview/render_previews.sh',
        'pubspec.yaml',
        'tool/linux/floating_lyric_itest_in_docker.sh',
        'fushi/tool/flutter_test_failures.dart',
        'fushi/tool/pre_push_check.dart',
        'fushi/tool/sched/sched_local_runner.dart',
      ]),
      reason: '扫描器漏认了已知的起 Flutter 的入口',
    );
    expect(
      unchecked,
      isEmpty,
      reason:
          '这些脚本自己起 flutter test|drive|run 却不经 heavy.dart、也不经 '
          '`dart fushi/tool/ensure_native_libs.dart -- <命令>`（Dart 工具调 '
          'runWithHostNativeLibs / ensureHostNativeLibs）：改成这种形式，或在台账里写明与本机 '
          'prebuilt 无关的理由',
    );
    final Set<String> stale = exempt.keys
        .where((String rel) => !starters.contains(rel))
        .toSet();
    expect(stale, isEmpty, reason: '台账里的文件已不再起 Flutter（或已改名）：删掉条目');
  });

  test('认的是真实调用：注释 / 输出文字里提到 heavy.dart 不算', () {
    expect(
      verdict(
        'x.sh',
        '# goes through tool/heavy.dart\nflutter test a_test.dart\n',
      ),
      startsWith('not through'),
    );
    expect(
      verdict(
        'x.sh',
        'echo "use dart tool/heavy.dart -- flutter test"\nflutter test\n',
      ),
      startsWith('not through'),
    );
    expect(
      verdict('x.sh', 'dart tool/heavy.dart -- flutter test a_test.dart\n'),
      '',
    );
    expect(
      verdict(
        'x.sh',
        '(cd fushi && X=1 \\\n  dart tool/ensure_native_libs.dart -- flutter test)\n',
      ),
      '',
    );
    // Checking first and starting Flutter on its own afterwards is not the
    // form: the lock is gone by the time the test loads the libraries.
    expect(
      verdict(
        'x.sh',
        'dart tool/ensure_native_libs.dart\nflutter test a_test.dart\n',
      ),
      startsWith('not through'),
    );
    expect(
      verdict('x.sh', 'bash tool/native_libs.sh\nflutter test a_test.dart\n'),
      '',
    );
    expect(
      verdict(
        'x.sh',
        'bash tool/native_libs.sh --check\nflutter test a_test.dart\n',
      ),
      startsWith('not through'),
    );
    expect(
      verdict(
        'x.yaml',
        '    run: dart fushi/tool/ensure_native_libs.dart -- melos exec -- "flutter test"\n',
      ),
      '',
    );
    expect(
      verdict('x.yaml', '    run: melos exec -- "flutter test"\n'),
      startsWith('not through'),
    );
    expect(
      verdict('x.py', 'subprocess.run(["flutter", "test", path])\n'),
      startsWith('not through'),
    );
    expect(
      verdict(
        'x.dart',
        "// see tool/heavy.dart\nProcess.start('flutter', <String>[\n  'test',\n]);\n",
      ),
      isNot(''),
    );
    expect(
      verdict(
        'x.dart',
        "Process.start(dart, <String>[\n  'tool/heavy.dart',\n  'test',\n]);\n",
      ),
      '',
    );
    expect(verdict('x.ps1', 'throw "flutter test 的硬依赖"\n'), isNull);
  });

  test('命令写在数据里的入口：comprehensive_test_runner 先核对', () {
    // 场景命令（`flutter drive ...`）是 comprehensive_test_matrix.dart 里的字符串，由
    // comprehensive_test_executor.dart 按字符串起进程：上面按 Process.start 参数认不出来。
    final String runner = File(
      p.join(repo, 'fushi/tool/comprehensive_test_runner.dart'),
    ).readAsStringSync();
    expect(runner, contains('ensureHostNativeLibs('));
  });
}
