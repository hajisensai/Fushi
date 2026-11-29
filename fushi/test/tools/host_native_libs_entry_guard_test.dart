import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 本机起 `flutter test|drive|run` 会加载（或打包）prebuilt 原生库，库必须先与源码一致
/// （fushi/tool/test_flow/host_native_libs.dart）。入口按类收口：仓库里凡是自己起 Flutter 的脚本 / 工具，
/// 要么经 tool/heavy.dart（它对本机执行的命令一律先核对），要么自己调核对（Dart 工具 import
/// host_native_libs.dart，脚本跑 fushi/tool/ensure_native_libs.dart），要么在下面的台账里写明为什么与本机
/// prebuilt 无关。新脚本起 Flutter 却两样都不沾，这里红。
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
    'tool/linux/floating_lyric_itest_in_docker.sh':
        '在构建容器里跑，容器内是 build_in_docker.sh 同步并编好的源码与库',
    'tool/run_game_stream_android_qa.ps1': 'Android 真机，不加载主机 prebuilt',
    'fushi/tool/test_flow/dist_workers.dart':
        '远端 worker 自己按源码编库；本机 worker 的 prepare 先核对（import 了 host_native_libs.dart）',
  };

  // Shell / PowerShell / melos: a statement that starts Flutter with one of
  // the verbs (directly, through a variable naming the launcher, or as the
  // first element of an argument array handed to it).
  final RegExp shellStart = RegExp(
    r'''(^|[\s;&|(])(flutter(\.bat)?|"?\$\{?\w*[Ff]lutter\w*\}?"?)\s+(test|drive|run)\b''',
  );
  final RegExp psArrayVerb = RegExp(r'''^\s*"(test|drive)",?\s*$''');
  // Dart: a process start whose argument list carries the verb.
  final RegExp dartProcess = RegExp(r'Process\.(start|run)(Sync)?\(');
  final RegExp dartVerb = RegExp(
    r"""^\s*'(test|drive)',\s*$""",
    multiLine: true,
  );

  bool isComment(String line, String rel) {
    final String t = line.trimLeft();
    if (rel.endsWith('.dart')) return t.startsWith('//');
    return t.startsWith('#');
  }

  bool startsFlutter(String rel, String text) {
    if (rel.endsWith('.dart')) {
      return dartProcess.hasMatch(text) && dartVerb.hasMatch(text);
    }
    // PowerShell block comments (the help text) are not code.
    final String code = rel.endsWith('.ps1')
        ? text.replaceAll(RegExp(r'<#[\s\S]*?#>'), '')
        : text;
    for (final String line in code.split('\n')) {
      if (isComment(line, rel)) continue;
      // Text inside echo / Write-Host / usage strings is not a start.
      if (RegExp(
        r'^\s*(echo|printf|Write-Host|Write-Output|throw|die)\b',
      ).hasMatch(line)) {
        continue;
      }
      if (shellStart.hasMatch(line)) return true;
      if (rel.endsWith('.ps1') && psArrayVerb.hasMatch(line)) return true;
    }
    return false;
  }

  bool checks(String rel, String text) =>
      text.contains('heavy.dart') ||
      text.contains('ensure_native_libs.dart') ||
      text.contains('host_native_libs.dart');

  final List<String> tracked =
      (Process.runSync('git', <String>[
                'ls-files',
                '--',
                '*.ps1',
                '*.sh',
                'fushi/tool/*.dart',
                'tool/*.dart',
                'pubspec.yaml',
              ], workingDirectory: repo).stdout
              as String)
          .split('\n')
          .where((String l) => l.isNotEmpty)
          .toList();

  test('起 Flutter 的脚本都经 heavy.dart 或先核对原生库', () {
    expect(tracked.length, greaterThan(50), reason: 'git ls-files 没列出东西');
    final List<String> starters = <String>[];
    final List<String> unchecked = <String>[];
    for (final String rel in tracked) {
      if (rel.startsWith('.codex-test/') || rel.contains('/test/')) continue;
      final File f = File(p.join(repo, rel));
      if (!f.existsSync()) continue;
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      if (!startsFlutter(rel, text)) continue;
      starters.add(rel);
      if (exempt.containsKey(rel)) continue;
      if (!checks(rel, text)) unchecked.add(rel);
    }
    expect(
      starters,
      containsAll(<String>[
        'fushi/tool/run_windows_itest.ps1',
        'fushi/tool/design_preview/render_previews.ps1',
        'fushi/tool/design_preview/render_previews.sh',
        'pubspec.yaml',
        'fushi/tool/flutter_test_failures.dart',
        'fushi/tool/pre_push_check.dart',
      ]),
      reason: '扫描器漏认了已知的起 Flutter 的入口',
    );
    expect(
      unchecked,
      isEmpty,
      reason:
          '这些脚本自己起 flutter test|drive|run 却不经 heavy.dart、也不核对原生库：'
          '脚本里先跑 `dart fushi/tool/ensure_native_libs.dart`（Dart 工具调 '
          'ensureHostNativeLibs），或在台账里写明与本机 prebuilt 无关的理由',
    );
    final Set<String> stale = exempt.keys
        .where((String rel) => !starters.contains(rel))
        .toSet();
    expect(stale, isEmpty, reason: '台账里的文件已不再起 Flutter（或已改名）：删掉条目');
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
