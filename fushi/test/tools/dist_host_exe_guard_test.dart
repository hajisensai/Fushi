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

import '../../tool/sched/sched_exes.dart';
import '../../tool/test_flow/dist_plan.dart';

/// test/ 下全部 Dart 文件（相对 fushi/，正斜杠）。
List<String> _dartFiles() => <String>[
  for (final FileSystemEntity e in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false))
    if (e is File && e.path.endsWith('.dart')) e.path.replaceAll(r'\', '/'),
]..sort();

Set<String> _caps(String path) =>
    scanSuiteRequirement(File(path).readAsStringSync()).capabilities;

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
    final Map<String, int> count = <String, int>{};
    for (final String path in _dartFiles()) {
      if (!path.endsWith('_test.dart')) continue;
      for (final String c in _caps(path)) {
        count[c] = (count[c] ?? 0) + 1;
      }
    }
    for (final DistHostExecutable e in kDistHostExecutables) {
      expect(count[e.capability] ?? 0, greaterThan(0), reason: e.capability);
    }
  });

  test('Chrome 候选与 worker_slot.sh、cdp_client.mjs 的列表一致', () {
    List<String> quoted(String block) => <String>[
      for (final RegExpMatch m in RegExp(r"'([^']+)'").allMatches(block))
        m.group(1)!,
    ];
    String between(String text, String open, String close) {
      final int a = text.indexOf(open);
      expect(a, greaterThanOrEqualTo(0), reason: open);
      return text.substring(a + open.length, text.indexOf(close, a));
    }

    final String sh = File('tool/dist_test/worker_slot.sh').readAsStringSync();
    expect(
      quoted(between(sh, 'chrome_candidates=(', ')\n')),
      kDistChromeCandidates,
    );
    final String mjs = File(
      '../tool/reader_pitch_headless/cdp_client.mjs',
    ).readAsStringSync();
    expect(
      quoted(between(mjs, 'const candidates = [', ']')),
      kDistChromeCandidates,
    );
  });

  // BUG-6402：macOS 上 Chrome 从自己的一份副本运行，正常退出才删；测试都是直接杀掉它，
  // self-mac 上攒了 1654 份。
  test('直接启动无头 Chrome 的地方都关掉自身副本', () {
    const String off = '--disable-features=MacAppCodeSignClone';
    // Dart / JS 里是一个完整的参数字面量，worker_slot.sh 里直接跟在程序后面。
    const List<String> startForms = <String>[
      "'--headless'",
      "'--headless=new'",
      '"--headless"',
      '"--headless=new"',
      r'"$c" --headless=new',
    ];
    int count(String code, String what) => what.allMatches(code).length;
    final List<String> starts = <String>[];
    for (final String path in <String>[
      ..._dartFiles(),
      'tool/sched/sched_exes.dart',
      'tool/dist_test/worker_slot.sh',
      '../tool/reader_pitch_headless/cdp_client.mjs',
    ]) {
      final String code = File(path).readAsStringSync();
      // 本文件只写了判据；conhost 的 --headless 不是浏览器。
      if (path.endsWith('dist_host_exe_guard_test.dart')) continue;
      if (code.contains('conhost.exe')) continue;
      final int started = startForms.fold(
        0,
        (int n, String form) => n + count(code, form),
      );
      if (started == 0) continue;
      starts.add(path);
      expect(count(code, off), started, reason: '$path：每处启动都要带 $off');
    }
    expect(starts.length, greaterThanOrEqualTo(13), reason: '$starts');
  });

  test('探测参数过得了 shim 的请求校验与 worker_slot.sh 的参数校验', () {
    // worker_shim.sh：请求只许这些字符；worker_slot.sh `exes`：每个参数的格式。
    final RegExp shim = RegExp(r'^[A-Za-z0-9_ ,.:=+-]+$');
    final RegExp slot = RegExp(r'^[a-z0-9_-]+=(:chrome|[A-Za-z0-9_.,-]+)$');
    final List<String> specs = schedExeProbeSpecs();
    expect(specs, hasLength(kDistHostExecutables.length));
    expect(shim.hasMatch(<String>['hello', ...specs].join(' ')), isTrue);
    for (final String s in specs) {
      expect(slot.hasMatch(s), isTrue, reason: s);
    }
    final String sh = File('tool/dist_test/worker_slot.sh').readAsStringSync();
    expect(sh, contains(slot.pattern), reason: 'worker_slot.sh 的校验改了，这里跟上');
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
