import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

void main() {
  test('CI full Flutter tests use the failure-only wrapper and skip goldens', () {
    final String mainWorkflow = workflowRuns('main.yml');
    final String releaseWorkflow = workflowRuns('release.yml');

    // Both full-suite runs are file-sharded matrices (the shard count lives in
    // the matrix and the --file-shard denominator; see main.yml unit-tests).
    expect(
      mainWorkflow,
      contains(
        'dart run tool/flutter_test_failures.dart '
        r'--file-shard=${{ matrix.shard }}/${{ strategy.job-total }} '
        '--exclude-tags golden',
      ),
    );
    expect(
      releaseWorkflow,
      contains(
        'dart run tool/flutter_test_failures.dart '
        r'--file-shard=${{ matrix.part }}/9 --exclude-tags golden',
      ),
    );
    // Both shard runs use --experimental-faster-testing (one dill per batch
    // instead of a serial compile per test file). PR #2422's random SIGSEGV
    // was the Dart JIT mis-materializing sunk Pointer.asTypedList views on
    // deopt; all views now go through package:fushi_ffi_view
    // (test/build/ffi_typed_list_view_guard_test.dart). --concurrency=1
    // because the lightweight engines share flutter_tester's single UI
    // thread (more concurrency only starves suites into 30 s timeouts), and
    // --max-suites-per-run splits a shard into processes, which share one
    // compile and run several at a time (--testers, test_groups.dart).
    for (final String workflow in <String>[mainWorkflow, releaseWorkflow]) {
      final List<String> shardRuns = workflow
          .split('\n')
          .where(
            (String line) =>
                line.contains('tool/flutter_test_failures.dart --file-shard='),
          )
          .toList();
      expect(shardRuns, isNotEmpty);
      for (final String line in shardRuns) {
        expect(line, contains('--experimental-faster-testing'));
        expect(line, contains('--concurrency=1'));
        expect(line, contains('--max-suites-per-run=75'));
      }
    }
    expect(releaseWorkflow, contains(' --testers=4 '));
    // main.yml runs the wrapper of the pull request's head, which may be
    // older than the option.
    expect(mainWorkflow, isNot(contains('--testers=')));
    expect(
      allWorkflowSteps('main.yml').singleWhere(
        (YamlMap s) => '${s['name']}'.startsWith('Run unit tests ('),
      )['env']['FUSHI_UNIT_TESTERS'],
      '4',
    );
    // 分母取 strategy.job-total，矩阵必须是从 0 起的连续片号，否则有片号永远没人跑。
    expect(
      workflowJob('main.yml', 'unit-tests')['strategy']['matrix']['shard'],
      [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    );
    expect(
      workflowJob('release.yml', 'tests')['strategy']['matrix']['part'],
      // 只有「合并内容与 PR 头相同、且 PR 全量已绿」才缩成 checks；验过签名的单测分片由
      // parts 去掉（release_signed_shards_guard_test.dart）；其余一律整张矩阵。
      r"${{ fromJSON(needs.suite-timings-pick.outputs.full == 'true' && "
      '\'["checks"]\' || needs.suite-timings-pick.outputs.parts || '
      '\'["checks","packages-largest","packages-second","packages-rest","0","1","2","3","4","5","6","7","8"]\') }}',
    );
    expect(
      workflowJob('main.yml', 'affected-tests')['strategy']['matrix']['shard'],
      // plan 给的是还要跑的片；下面「一片都不漏」实跑那一步。
      r'${{ fromJSON(needs.plan.outputs.affected_shards) }}',
    );
    // Coverage was never uploaded or read by anything and roughly doubled the
    // PR suite (130-175 min vs 73 min without it). Re-adding it needs a
    // consumer first.
    expect(mainWorkflow, isNot(contains('--coverage')));
    expect(releaseWorkflow, isNot(contains('--coverage')));
    for (final YamlMap step in allWorkflowSteps('release.yml')) {
      final String command = (step['run'] as String? ?? '').trim();
      expect(command, isNot(startsWith('flutter test')));
      expect(command, isNot('dart run tool/flutter_test_failures.dart'));
    }
    expect(
      mainWorkflow,
      contains('dart ../../fushi/tool/flutter_test_failures.dart'),
    );
    expect(
      releaseWorkflow,
      contains('dart ../../fushi/tool/flutter_test_failures.dart'),
    );
  });

  test('release separates package checks from analysis and all app shards', () {
    final job = workflowJob('release.yml', 'tests');
    final steps = (job['steps'] as YamlList).cast<YamlMap>();
    YamlMap step(String name) => steps.singleWhere((s) => s['name'] == name);
    final package = step('Run package tests');
    expect(package['id'], 'package_tests');
    for (final name in [
      'Resolve standalone packages for tests',
      'Restore RWKV weights cache',
      'Fetch RWKV weights (pinned URL, SHA-256 checked)',
      'Run package tests',
    ]) {
      expect(
        step(name)['if'],
        contains("startsWith(matrix.part, 'packages')"),
        reason: name,
      );
    }
    for (final prerequisite in ['standalone', 'pubget', 'hostlibs', 'rwkv']) {
      expect(
        package['if'],
        contains("steps.$prerequisite.outcome == 'success'"),
      );
    }
    for (final name in [
      'Run dart analyze',
      'Export settings catalog',
      'Upload settings catalog',
    ]) {
      expect(
        step(name)['if'],
        contains("matrix.part == 'checks'"),
        reason: name,
      );
    }
    for (final name in [
      'Fetch the suite timing table',
      r'Run unit tests (main app, file shard ${{ matrix.part }}/9)',
      'Upload test event log',
    ]) {
      expect(
        step(name)['if'],
        contains(
          "matrix.part != 'checks' && !startsWith(matrix.part, 'packages')",
        ),
        reason: name,
      );
    }
    // One output each: a name that all three write is set as soon as one of them
    // is green.
    for (final String group in <String>['largest', 'second', 'rest']) {
      expect(
        job['outputs']['packages_${group}_passed'],
        allOf(
          contains(
            "matrix.part == 'packages-$group' && "
            "steps.package_tests.outcome == 'success'",
          ),
          contains("steps.i18n.outcome == 'success' && ("),
        ),
      );
    }
    expect(package['env']['PACKAGE_PART'], r'${{ matrix.part }}');
    expect(
      package['run'],
      contains(r'ci_package_selection.py --group "${PACKAGE_PART#packages-}"'),
    );
    // push 要看全所有的红；手动发的版红一片就停（release_gate_guard_test.dart）。
    expect(
      job['strategy']['fail-fast'],
      r"${{ github.event_name == 'workflow_dispatch' && "
      r"github.event.inputs.channel != 'debug' && "
      r"github.event.inputs.build_only != 'true' }}",
    );
    expect(
      workflowJob('release.yml', 'publish-android')['if'],
      contains("needs.tests.result == 'success'"),
    );
  });

  test('the wrapper cannot report a run that executed no tests as green '
      '(BUG-1157)', () {
    final String wrapper = File(
      'tool/flutter_test_failures.dart',
    ).readAsStringSync();

    // The pass/fail decision must go through the single shared helper, which
    // treats "no done event" and "zero tests" as failures.
    expect(wrapper, contains('resolveFlutterTestVerdictFailure('));
    expect(wrapper, contains('flutterExitCode: exitCode'));

    // A machine-readable verdict line on stdout, so `| tail` pipelines that
    // discard the exit code still show the failure.
    expect(wrapper, contains(r'$kFlutterTestVerdictPrefix FAILED'));
    expect(wrapper, contains(r'$kFlutterTestVerdictPrefix PASSED'));

    // The child's stderr must never be conditionally suppressed: native-assets
    // and compile failures are reported there and nowhere else.
    expect(
      wrapper.split('process.stderr').last,
      isNot(contains('options.verboseOutput')),
    );

    // No unconditional success message that bypasses the verdict.
    expect(wrapper, isNot(contains("stdout.writeln('Flutter tests passed")));
  });
}
