// tests-for-changes: docs/agent/*
// 发版前先过静态检查与守卫（tool/test_flow/release_static.dart、local_gate.dart
// --release-static）：查不出来的不算绿，也不冒充提交的红；红了说得出是哪一条。
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/local_gate_baseline.dart';
import '../../tool/test_flow/release_static.dart';

GateSuiteRun _suite(
  String suite, {
  String node = 'win',
  Set<String> failing = const <String>{},
  bool ok = false,
}) => GateSuiteRun(suite: suite, node: node, ok: ok, failing: failing);

ReleaseGuardRun _run(List<GateSuiteRun> suites, {String summary = 'FAILED'}) =>
    (
      ok: suites.isNotEmpty && suites.every((GateSuiteRun s) => s.ok),
      summary: summary,
      suites: <String, GateSuiteRun>{
        for (final GateSuiteRun s in suites) s.suite: s,
      },
    );

void main() {
  test('静态检查：有诊断才是红，逐条说出；没跑成是不知道', () {
    expect(judgeReleaseAnalyze(ok: true, summary: '', output: '').exitCode, 0);
    final ReleaseStatic red = judgeReleaseAnalyze(
      ok: false,
      summary: '1 issue',
      output:
          '   info - Use const - test/lookup/a_test.dart:3:5 - prefer_const\n'
          '1 issue found.\n',
    );
    expect(red.exitCode, 1);
    expect(
      red.red.single,
      allOf(contains('test/lookup/a_test.dart'), contains('prefer_const')),
    );
    final ReleaseStatic lost = judgeReleaseAnalyze(
      ok: false,
      summary: 'no DIST ANALYZE line',
      output: 'connection reset',
    );
    expect(lost.exitCode, 70);
    expect(lost.unknown.single, contains('no DIST ANALYZE line'));
  });

  test('独立包：脚本自己说的红才是红', () {
    expect(judgeReleaseStandalone(exitCode: 0, output: '').green, isTrue);
    expect(
      judgeReleaseStandalone(
        exitCode: 1,
        output: 'x\nanalyze_standalone: 1/4 个包有诊断：tool/symindex\n',
      ).red.single,
      contains('tool/symindex'),
    );
    expect(
      judgeReleaseStandalone(exitCode: 75, output: 'no machine').exitCode,
      70,
    );
    // 判据认的就是脚本的那一行。
    expect(
      File('../tool/analyze_standalone.sh').readAsStringSync(),
      contains(r'echo "analyze_standalone: ${#failed[@]}/$analyzed 个包有诊断'),
    );
  });

  group('守卫', () {
    Future<ReleaseStatic> judge(
      List<ReleaseGuardRun> runs, {
      List<String> files = const <String>['a', 'b'],
      List<(List<String>, bool)>? asked,
    }) {
      int n = 0;
      return judgeReleaseGuards(
        files,
        run: (List<String> files, {required bool hosted}) async {
          asked?.add((files, hosted));
          return runs[n++];
        },
      );
    }

    test('全绿只跑一次；一个都没列出来不算绿', () async {
      final List<(List<String>, bool)> asked = <(List<String>, bool)>[];
      final ReleaseStatic green = await judge(<ReleaseGuardRun>[
        _run(<GateSuiteRun>[_suite('a', ok: true), _suite('b', ok: true)]),
      ], asked: asked);
      expect(green.green, isTrue);
      expect(asked, hasLength(1));
      expect(
        (await judge(const <ReleaseGuardRun>[], files: <String>[])).exitCode,
        70,
      );
    });

    test('红的按发版那样再跑一次：还红才是红，只在自家机器上红的不拦', () async {
      final List<(List<String>, bool)> asked = <(List<String>, bool)>[];
      final ReleaseStatic r = await judge(
        <ReleaseGuardRun>[
          _run(<GateSuiteRun>[_suite('a'), _suite('b'), _suite('c', ok: true)]),
          _run(<GateSuiteRun>[
            _suite('a', node: 'linux', failing: <String>{'says why'}),
            _suite('b', node: 'linux', ok: true),
          ]),
        ],
        files: <String>['a', 'b', 'c'],
        asked: asked,
      );
      expect(asked.last.$1, <String>['a', 'b']);
      expect(asked.last.$2, isTrue);
      expect(r.red, <String>['guard a: says why']);
      expect(r.exitCode, 1);
    });

    test('没跑到的、复跑不成的，都是不知道，不是绿', () async {
      final ReleaseStatic missed = await judge(<ReleaseGuardRun>[
        _run(<GateSuiteRun>[_suite('a')]),
        _run(<GateSuiteRun>[_suite('a', ok: true)]),
      ]);
      expect(missed.red, isEmpty);
      expect(missed.unknown.single, contains('b did not run'));
      expect(missed.exitCode, 70);
      final ReleaseStatic lost = await judge(<ReleaseGuardRun>[
        _run(<GateSuiteRun>[_suite('a'), _suite('b', ok: true)]),
        _run(const <GateSuiteRun>[], summary: 'NOT RUN'),
      ]);
      expect(lost.exitCode, 70);
      expect(lost.unknown.single, contains('NOT RUN'));
      final ReleaseStatic none = await judge(<ReleaseGuardRun>[
        _run(const <GateSuiteRun>[], summary: 'NOT RUN'),
      ]);
      expect(none.exitCode, 70);
    });
  });

  test('发版只有一个入口，入口先查；文档不教人绕过它直接触发', () {
    final String handoff = File('tool/cloud_handoff.dart').readAsStringSync();
    expect('cloudRelease('.allMatches(handoff), hasLength(1));
    expect(handoff, contains("'--release-static=\$sha'"));
    expect(
      File('tool/release_start.dart').readAsStringSync(),
      contains('await releaseNow('),
    );
    // 只构建不发布、只补传 TestFlight、fushi-server 那个仓库的，照旧可以手敲。
    final RegExp bare = RegExp(
      r'gh workflow run release(?:-desktop)?\.yml[^`]*?channel=(?:beta|formal)[^`\n]*',
    );
    final RegExp other = RegExp(
      r'build_only=true|testflight_only=true|fushi-server',
    );
    int seen = 0;
    for (final FileSystemEntity f in Directory('../docs/agent').listSync()) {
      if (f is! File || !f.path.endsWith('.md')) continue;
      for (final Match m in bare.allMatches(f.readAsStringSync())) {
        seen++;
        expect(
          m[0],
          contains(other),
          reason: '${f.path}：发版走 tool/release_start.dart，它先查静态检查与守卫',
        );
      }
    }
    expect(seen, isPositive, reason: '一条都没扫到：正则失效了');
  });
}
