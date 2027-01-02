// tests-for-changes: fushi/test/**
// 守卫：测试启动的宿主可执行程序（node、ffmpeg、python、headless Chrome……）都被派发层
// 识别成能力要求，节点有没有这些程序由节点自己的探测实测得出。
//
// 起因（2026-11-30）：test/tools/feedback_link_script_test.dart 直接起 node，被派到没装
// node 的 wight-mac 上判红（本机重跑绿）。能力原先只认测试里手写的标签 + workers 配置里
// 手填的能力，漏写一处就是只在某台机器上红 / 跳过的伪结果。现在：
// - 测试侧：tool/test_flow/dist_plan.dart 的登记表 kDistHostExecutables（程序 → 能力），
//   scanSuiteRequirement 从代码自动识别（按程序名、按辅助库 import、按间接入口记号）；
// - 节点侧：tool/sched/sched_exes.dart 与 worker_slot.sh `exes` 实测。
// 本守卫管「登记表本身完整、与探测脚本一致」，识别判据与派发层是同一份代码（不在这里
// 另写正则）。本文件不得含程序名的带引号字面量或间接入口记号（否则自己会被识别）。

import 'dart:io';

import 'package:test/test.dart';
import '../helpers/source_guard.dart';

import '../../tool/sched/sched_dist_job.dart'
    show schedEntryScan, schedRepoScripts;
import '../../tool/sched/sched_exes.dart';
import '../../tool/test_flow/dist_plan.dart';

/// test/ 下全部 Dart 文件（相对 fushi/，正斜杠）。
List<String> _dartFiles() => <String>[
  for (final FileSystemEntity e in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false))
    if (e is File && e.path.endsWith('.dart')) e.path.replaceAll(r'\', '/'),
]..sort();

final Map<String, Set<String>> _scripts = schedRepoScripts('..');

final DistEntryScan _entries = schedEntryScan('..');

Set<String> _caps(String path, {bool imports = true}) {
  final String source = File(path).readAsStringSync();
  return scanSuiteRequirement(
    source,
    scripts: _scripts,
    entries: imports
        ? _entries.reachedFrom(
            path.startsWith('../') ? path.substring(3) : 'fushi/$path',
            source,
          )
        : const <String, Set<String>>{},
  ).capabilities;
}

void main() {
  final Set<String> registered = <String>{
    for (final DistHostExecutable e in kDistHostExecutables) ...e.programs,
  };

  test('测试按名字启动的程序都已登记：宿主能力或基线程序', () {
    final List<String> unknown = <String>[];
    for (final String path in _dartFiles()) {
      for (final String program in distProgramsStartedByName(
        File(path).readAsStringSync(),
      )) {
        if (!registered.contains(program) &&
            !kDistBaselinePrograms.contains(program)) {
          unknown.add('$path: $program');
        }
      }
    }
    expect(
      unknown,
      isEmpty,
      reason:
          '这些程序没登记：不是每台 worker 都有的，加进 kDistHostExecutables（节点探测会'
          '实测它、测试自动要求它）；每台都有的（工具链 / 系统自带），加进 '
          'kDistBaselinePrograms',
    );
  });

  test('按名字启动登记程序的测试辅助库都登记在该程序的 helpers 里', () {
    final List<String> missing = <String>[];
    for (final String path in _dartFiles()) {
      if (path.endsWith('_test.dart')) continue;
      for (final String cap in distHostExecutablesNamed(
        File(path).readAsStringSync(),
      )) {
        final DistHostExecutable e = kDistHostExecutables.firstWhere(
          (DistHostExecutable e) => e.capability == cap,
        );
        if (!e.helpers.any(path.endsWith)) missing.add('$path -> $cap');
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          'import 这些辅助库的测试会经它启动程序，却识别不出来：把辅助库路径加进对应'
          '登记项的 helpers',
    );
  });

  test('模拟云机的能力列表是期望值，此套件可交给无浏览器与 Node 的 Linux 机器', () {
    final Set<String> caps = _caps('test/tools/sched_cloud_test.dart');
    expect(caps.intersection(<String>{'chrome', 'node'}), isEmpty);
  });

  test('登记的辅助库都存在', () {
    for (final DistHostExecutable e in kDistHostExecutables) {
      for (final String h in e.helpers) {
        expect(File('test/$h').existsSync(), isTrue, reason: h);
      }
    }
  });

  test('已知的启动者都被识别（判据没失效）', () {
    // 2026-11-30 的那一例：Process.start 直接写程序名。
    expect(
      _caps('test/tools/feedback_link_script_test.dart'),
      contains('node'),
    );
    // 脚本间接启动 node，不能把测试派到只有 Git Bash 的机器。
    expect(
      _caps('test/tools/feedback_mark_released_script_test.dart'),
      contains('node'),
    );
    // 先把程序名放进变量（候选列表）再启动。
    expect(
      _caps('test/stats/study_char_count_parity_test.dart'),
      contains('node'),
    );
    // 经辅助库启动。
    expect(
      _caps('test/media/video/video_subtitle_source_test.dart'),
      contains('ffmpeg'),
    );
    expect(
      _caps('test/build/native_crate_registry_guard_test.dart'),
      contains('python'),
    );
    // 经环境变量找 Chrome 直接起。
    expect(
      _caps('test/media/manga/manga_touch_pinch_js_test.dart'),
      contains('chrome'),
    );
    // 2026-12-25（BUG-6497）只在 wight-win 上红的那几条：脚本里才调 python3、
    // 目录链接、DPAPI、WMI。
    for (final (String path, String cap) in <(String, String)>[
      ('test/tools/update_manifest_publish_race_test.dart', 'python3'),
      ('test/tools/dist_plugin_junctions_test.dart', 'dir-links'),
      ('test/storage/platform_fixed_provenance_test.dart', 'dir-links'),
      ('test/storage/platform_fixed_provenance_test.dart', 'dpapi'),
      // 插件引擎的凭据库（BUG-6861）：跑真引擎，或测试自带插件脚本。
      ('test/media/tracking/plugin/tracking_plugin_manager_test.dart', 'dpapi'),
      ('test/media/tracking/plugin/bangumi_token_migration_test.dart', 'dpapi'),
      for (final String n in <String>['home', 'like', 'login', 'tracking_kind'])
        ('../packages/fushi_music/test/plugin_${n}_test.dart', 'dpapi'),
      (
        '../packages/fushi_engine/test/sync/locked_music_backup_test.dart',
        'dir-links',
      ),
      (
        '../packages/fushi_engine/test/storage/real_path_resolver_test.dart',
        'dir-links',
      ),
      ('test/tools/suite_load_stall_test.dart', 'wmi'),
      // 只调产品函数，自己一个字没写（BUG-6861）。
      ('test/tools/heavy_analyze_path_test.dart', 'dir-links'),
      // 起的 Python 脚本里才建 junction：经 helpers/dir_links.dart 声明。
      ('test/build/native_libs_ps1_windows_test.dart', 'dir-links'),
      ('test/build/native_crate_registry_guard_test.dart', 'dir-links'),
    ]) {
      expect(_caps(path), contains(cap), reason: path);
    }
    // 另一头：别把不相干的也钉上。只有 Windows 节点缺这几项时才不接它们。
    for (final String path in <String>[
      'test/media/tracking/plugin/tracking_plugins_section_test.dart',
      'test/tools/sched_policy_test.dart',
      'test/pages/home_page_tabs_test.dart',
    ]) {
      expect(_caps(path), isEmpty, reason: path);
    }
    final Map<String, int> count = <String, int>{};
    for (final String path in _dartFiles()) {
      if (!path.endsWith('_test.dart')) continue;
      for (final String c in _caps(path)) {
        count[c] = (count[c] ?? 0) + 1;
      }
    }
    for (final DistHostExecutable e in kDistHostExecutables) {
      // 只有整套原生测试（SchedNativeWork）要它，没有 Dart 用例直接起。
      if (!e.viaScripts) continue;
      expect(count[e.capability] ?? 0, greaterThan(0), reason: e.capability);
    }
  });

  test('Chrome 候选与 worker_slot.sh、cdp_client.mjs 的列表一致', () {
    List<String> quoted(String block) => <String>[
      for (final RegExpMatch m in RegExp(r"'([^']+)'").allMatches(block))
        m.group(1)!,
    ];
    String shellCandidates(String script) {
      final List<String> lines = script
          .split('\n')
          .map((String line) => line.trim())
          .toList();
      final int start = lines.indexOf('chrome_candidates=(');
      expect(start, isNonNegative);
      final int end = lines.indexOf(')', start);
      expect(end, greaterThan(start));
      return lines
          .getRange(start + 1, end)
          .where((String line) => !line.startsWith('#'))
          .join('\n');
    }

    final String sh = File('tool/dist_test/worker_slot.sh').readAsStringSync();
    expect(quoted(shellCandidates(sh)), kDistChromeCandidates);
    final String mjs = File(
      '../tool/reader_pitch_headless/cdp_client.mjs',
    ).readAsStringSync();
    expect(
      quoted(maskJsComments(initializerExpression(mjs, 'candidates')!)),
      kDistChromeCandidates,
    );
  });

  test('探测参数过得了 shim 的请求校验与 worker_slot.sh 的参数校验', () {
    // worker_shim.sh：请求只许这些字符；worker_slot.sh `exes`：每个参数的格式。
    final RegExp shim = RegExp(r'^[A-Za-z0-9_ ,.:=+-]+$');
    final RegExp slot = RegExp(r'^[a-z0-9_-]+=(:chrome|[A-Za-z0-9_.,+-]+)$');
    final List<String> specs = schedExeProbeSpecs();
    expect(specs, hasLength(kDistHostExecutables.length));
    expect(shim.hasMatch(<String>['hello', ...specs].join(' ')), isTrue);
    for (final String s in specs) {
      expect(slot.hasMatch(s), isTrue, reason: s);
    }
    final String sh = File('tool/dist_test/worker_slot.sh').readAsStringSync();
    expect(sh, contains(slot.pattern), reason: 'worker_slot.sh 的校验改了，这里跟上');
    // 每种探测 worker_slot.sh 都认得，PowerShell 命令与本机探测同一份。
    for (final DistExeProbe p in DistExeProbe.values) {
      if (p == DistExeProbe.onPath) continue;
      expect(sh, contains(p.wire), reason: p.name);
    }
    for (final String command in kSchedWindowsProbes.values) {
      expect(sh, contains("_probe='$command'"));
    }
  });

  test('配置里手填的宿主程序能力不算数，人工能力照旧', () {
    expect(
      schedConfiguredCaps(<String>[
        'golden',
        'itest',
        for (final DistHostExecutable e in kDistHostExecutables) e.capability,
      ]),
      <String>{'golden', 'itest'},
    );
    expect(
      schedExesOf(
        <String>[
          for (final DistHostExecutable e in kDistHostExecutables) e.capability,
          'bogus',
        ].join(','),
      ),
      <String>{
        for (final DistHostExecutable e in kDistHostExecutables) e.capability,
      },
    );
    expect(schedExesOf(''), isEmpty);
    expect(schedExesOf(null), isNull);
  });
}
