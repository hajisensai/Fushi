// tests-for-changes: ci/apply-patches.sh
// tests-for-changes: tool/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: packages/*/tool/**
// tests-for-changes: .github/**

import 'dart:io';

import 'package:test/test.dart';

/// 拍板台 design-flutter-sdk-per-patchset：Flutter SDK 补丁与 Windows 补丁引擎只进
/// 全机 store 里按内容寻址的 SDK 条目（fushi/tool/flutter_sdk_store.dart），安装版
/// SDK 永远不改。以前 ci/apply-flutter-sdk-patches.sh 原地改全机共用的 SDK、
/// tool/engine_overlay.ps1 把补丁引擎 Copy-Item 盖进它的 bin/cache，补丁集不同的
/// 分支轮流改写同一份 SDK，正在编译的 checkout 读到半途的框架源码。
///
/// 这一类问题有两种写法，这里各守一条：
///  1. 又有东西直接改安装版 SDK（复活原地打补丁 / 引擎覆盖的脚本、action、备份目录、
///     stamp）；
///  2. 跑完 `ci/apply-patches.sh` 的脚本接着用 PATH 上的 flutter（= 没打补丁的安装版），
///     没切到条目（tool/flutter_sdk_env.{sh,ps1} / worker_proc.sh 的 wp_use_sdk_entry）。
///     CI 由 flutter_sdk_store.dart 经 $GITHUB_ENV / $GITHUB_PATH 切换，补丁步骤在
///     pub get 之前由 patched_pub_workflow_order_guard_test 守着。
void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path.replaceAll(r'\', '/');

  List<String> tracked(List<String> patterns) {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      root,
      'ls-files',
      '--',
      ...patterns,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return (r.stdout as String)
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty)
        .toList();
  }

  String read(String rel) =>
      File('$root/$rel').readAsStringSync().replaceAll('\r\n', '\n');

  test('ci/apply-patches.sh 经 flutter_sdk_store.dart 建条目，不再原地打补丁', () {
    final String script = read('ci/apply-patches.sh');
    expect(
      script,
      contains('fushi/tool/flutter_sdk_store.dart" ensure'),
      reason:
          'ci/apply-patches.sh 必须经 flutter_sdk_store.dart ensure 建 / 复用 SDK 条目',
    );
    expect(File('$root/ci/apply-flutter-sdk-patches.sh').existsSync(), isFalse);
    expect(File('$root/tool/engine_overlay.ps1').existsSync(), isFalse);
    expect(
      Directory('$root/.github/actions/flutter-engine-overlay').existsSync(),
      isFalse,
    );
  });

  test('没有脚本 / workflow 再改安装版 Flutter SDK', () {
    // Names of the in-place mechanisms (and what they left in an SDK). Only
    // the store itself may name them: it reads an old overlay's stock backup
    // and skips the old stamp when it snapshots an installed SDK.
    const List<String> needles = <String>[
      'apply-flutter-sdk-patches',
      'engine_overlay.ps1',
      'flutter-engine-overlay',
      '.stock-backup',
      'fushi-sdk-patches.',
    ];
    const Set<String> allowed = <String>{
      'fushi/tool/flutter_sdk_store.dart',
      'fushi/test/tools/flutter_sdk_store_test.dart',
      'fushi/test/build/flutter_sdk_store_guard_test.dart',
    };
    final List<String> hits = <String>[];
    for (final String rel in tracked(<String>[
      '*.sh',
      '*.ps1',
      '*.dart',
      '*.yml',
      '*.yaml',
      '*.mjs',
      '*.py',
    ])) {
      if (allowed.contains(rel)) continue;
      final File f = File('$root/$rel');
      if (!f.existsSync()) continue;
      final String text;
      try {
        text = read(rel);
      } on FileSystemException {
        continue;
      }
      for (final String n in needles) {
        if (text.contains(n)) hits.add('$rel: $n');
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '这些文件又在原地改安装版 Flutter SDK（或引用已删的原地机制）。SDK 补丁与补丁引擎只进 '
          'fushi/tool/flutter_sdk_store.dart 建的条目：',
    );
  });

  test('跑 ci/apply-patches.sh 的脚本随后切到本 checkout 的 SDK 条目', () {
    final RegExp invoke = RegExp(
      r'(?:^|[{;]\s*)(?:bash|&\s*\$\w+)\s+ci/apply-patches\.sh\b',
    );
    final RegExp activate = RegExp(
      r'\bfushi_use_sdk_entry\b|\bUse-FushiFlutterSdk\b|\bwp_use_sdk_entry\b',
    );
    final List<String> invokers = <String>[];
    final List<String> missing = <String>[];
    for (final String rel in tracked(<String>['*.sh', '*.ps1'])) {
      if (rel == 'ci/apply-patches.sh') continue;
      final File f = File('$root/$rel');
      if (!f.existsSync()) continue;
      final bool runs = read(rel).split('\n').any((String line) {
        final String t = line.trim();
        return !t.startsWith('#') && invoke.hasMatch(t);
      });
      if (!runs) continue;
      invokers.add(rel);
      if (!activate.hasMatch(read(rel))) missing.add(rel);
    }
    // The scan finds the known flows (a regex that stopped matching would
    // make this test pass vacuously).
    expect(
      invokers,
      containsAll(<String>[
        'tool/bootstrap.sh',
        'tool/bootstrap.ps1',
        'fushi/tool/dist_test/worker_prepare.sh',
        'packages/fushi_server/tool/build_linux_bundle.sh',
        'packages/fushi_server/tool/build_windows_bundle.ps1',
      ]),
    );
    expect(
      missing,
      isEmpty,
      reason:
          '这些脚本跑完 ci/apply-patches.sh 仍用 PATH 上的 flutter（没打补丁的安装版 SDK）。'
          '接着 `. tool/flutter_sdk_env.sh && fushi_use_sdk_entry <repo>`（PowerShell：'
          '`. tool/flutter_sdk_env.ps1; Use-FushiFlutterSdk -RepoRoot <repo>`）：',
    );
  });
}
