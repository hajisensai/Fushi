// tests-for-changes: fushi/tool/sched/sched_auto_gate.dart
// tests-for-changes: fushi/tool/sched/sched_daemon.dart
//
// The security boundary of the scheduler's automatic gate claims
// (tool/sched/sched_auto_gate.dart): **a fork's pull request is never
// started by the daemon**, whatever else is true of it.
//
// Why a guard of its own: the repository is public, and a gate run executes
// the head commit's code on this machine and on every worker node. That is
// the reason no self-hosted Actions runner is registered
// (docs/agent/rules-detail.md "不注册 self-hosted Actions runner"). A person
// with push rights may gate an approved fork PR by hand; a daemon that polls
// GitHub must not turn a label, an author name or a branch name -- all of
// which a pull request carries -- into code execution here. So every
// attribute that makes an in-repo PR claimable is tried on a fork below, and
// each layer (the skip rule, the plan, the poller, the command line) is
// checked to refuse on its own.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/sched/sched_auto_gate.dart';
import '../../tool/sched/sched_model.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_mask.dart';

const List<String> _allow = <String>['hajisensai', 'W1ght'];

String _sha(int n) => n.toRadixString(16).padLeft(40, '0');

/// Every combination of what could make a pull request look claimable.
Iterable<AutoGatePr> _forks() sync* {
  int n = 0;
  for (final String author in <String>['hajisensai', 'W1ght', 'somebody']) {
    for (final List<String> labels in <List<String>>[
      <String>[],
      <String>['merge-approved'],
    ]) {
      for (final String head in <String>['integ/2026-12-14', 'fix/thing']) {
        for (final bool draft in <bool>[false, true]) {
          for (final bool gateGreen in <bool>[false, true]) {
            n++;
            yield AutoGatePr(
              number: n,
              sha: _sha(n),
              headRef: head,
              baseRef: 'develop',
              author: author,
              labels: labels,
              draft: draft,
              fork: true,
              gateGreen: gateGreen,
            );
          }
        }
      }
    }
  }
}

void main() {
  test('the skip rule names the fork first, whatever its author, labels or '
      'branch name', () {
    final List<AutoGatePr> forks = _forks().toList();
    expect(forks, hasLength(48));
    for (final AutoGatePr pr in forks) {
      for (final List<String>? allowlist in <List<String>?>[
        _allow,
        <String>[pr.author],
        null,
      ]) {
        expect(
          autoGateSkipReason(pr, base: 'develop', allowlist: allowlist),
          'a fork\'s pull request is never started automatically',
          reason:
              '${pr.author} ${pr.labels} ${pr.headRef} draft=${pr.draft} '
              'gate=${pr.gateGreen}',
        );
      }
    }
  });

  test('no plan starts a fork: idle or busy, with room or without', () {
    final List<AutoGatePr> forks = _forks().toList();
    for (final bool idle in <bool>[true, false]) {
      final AutoGatePlan plan = autoGatePlan(
        open: forks,
        running: const <AutoGateClaim>[],
        base: 'develop',
        allowlist: _allow,
        settled: (String _) => null,
        idleCapacity: idle,
        maxRunning: 4,
      );
      expect(plan.start, isEmpty);
      expect(plan.waiting, isEmpty, reason: 'not even queued for later');
      expect(plan.skipped.keys, hasLength(forks.length));
    }
  });

  test('a fork beside claimable PRs takes nothing and blocks nothing', () {
    final AutoGatePr ours = AutoGatePr(
      number: 900,
      sha: _sha(900),
      headRef: 'integ/ours',
      baseRef: 'develop',
      author: 'hajisensai',
    );
    final AutoGatePlan plan = autoGatePlan(
      open: <AutoGatePr>[..._forks(), ours],
      running: const <AutoGateClaim>[],
      base: 'develop',
      allowlist: _allow,
      settled: (String _) => null,
      idleCapacity: true,
    );
    expect(plan.start.single.pr.number, 900);
  });

  test('what gh says is read fail-closed: a PR is a fork unless '
      'isCrossRepository is literally false', () {
    Map<String, Object?> entry(Object? cross, {bool withKey = true}) =>
        <String, Object?>{
          'number': 1,
          'headRefOid': _sha(1),
          'headRefName': 'integ/x',
          'baseRefName': 'develop',
          'author': <String, Object?>{'login': 'hajisensai'},
          'labels': <Object?>[],
          'isDraft': false,
          if (withKey) 'isCrossRepository': cross,
        };
    expect(AutoGatePr.fromJson(entry(false))!.fork, isFalse);
    expect(AutoGatePr.fromJson(entry(true))!.fork, isTrue);
    expect(AutoGatePr.fromJson(entry(null))!.fork, isTrue);
    expect(AutoGatePr.fromJson(entry('false'))!.fork, isTrue);
    expect(AutoGatePr.fromJson(entry(0))!.fork, isTrue);
    expect(AutoGatePr.fromJson(entry(null, withKey: false))!.fork, isTrue);
  });

  test('the poller starts no process for a fork', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('auto_gate_fork');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final List<AutoGateClaim> started = <AutoGateClaim>[];
    final List<AutoGatePr> forks = _forks().toList();
    final SchedAutoGate gate = SchedAutoGate(
      logDir: Directory('${tmp.path}/logs'),
      idleCapacity: () => true,
      log: (String _) {},
      list: (AutoGateConfig _) async => jsonEncode(<Object?>[
        for (final AutoGatePr p in forks)
          <String, Object?>{
            'number': p.number,
            'headRefOid': p.sha,
            'headRefName': p.headRef,
            'baseRefName': p.baseRef,
            'author': <String, Object?>{'login': p.author},
            'labels': <Object?>[
              for (final String l in p.labels) <String, Object?>{'name': l},
            ],
            'isDraft': p.draft,
            'isCrossRepository': true,
            'statusCheckRollup': <Object?>[],
          },
      ]),
      allowlist: (AutoGateConfig _) async => _allow,
      launch: (AutoGateConfig _, AutoGateClaim claim, File _) async {
        started.add(claim);
        return AutoGateChild(1, Completer<int>().future);
      },
      kill: (int _) {},
      commonDir: (String _) => '${tmp.path}/common',
    )..configure(AutoGateConfig(checkout: tmp.path));
    await gate.debugPoll();
    expect(started, isEmpty);
    expect(gate.running, isEmpty);
  });

  test('there is no command line for a fork', () {
    final AutoGateConfig c = AutoGateConfig(checkout: '/src/Fushi');
    for (final AutoGatePr pr in _forks().take(4)) {
      expect(
        () => autoGateCommand(c, AutoGateClaim(pr, SchedPriority.gate)),
        throwsStateError,
      );
    }
  });

  test('the source keeps the boundary where it is', () {
    final DartSource lib = DartSource.library(
      'tool/sched/sched_auto_gate.dart',
    );
    // One place starts a process, and its arguments come from the one
    // function that refuses a fork.
    final String all = <String>[
      for (final CompilationUnit u in lib.units) lib.code(u),
    ].join('\n');
    expect(RegExp(r'Process\.start\(').allMatches(all), hasLength(1));
    final String launch = lib.bodyCode('autoGateLaunch');
    expect(launch, contains('autoGateCommand(c, claim)'));
    expect(
      launch.indexOf('autoGateCommand(c, claim)'),
      lessThan(launch.indexOf('Process.start(')),
    );
    // The skip rule's first statement is the fork check.
    final FunctionBody rule = lib.body('autoGateSkipReason');
    expect(rule, isA<BlockFunctionBody>());
    expect(
      (rule as BlockFunctionBody).block.statements.first.toSource(),
      startsWith('if (pr.fork) return'),
    );
    // The poller checks again before it starts anything.
    final String start = lib.bodyCode('_start', owner: 'SchedAutoGate');
    expect(start, contains('if (pr.fork) {'));
    expect(
      start.indexOf('if (pr.fork) {'),
      lessThan(start.indexOf('_launch(')),
    );
    // Only the shared daemon has one at all.
    final String daemon = maskComments(
      File('tool/sched/sched_daemon.dart').readAsStringSync(),
    );
    expect(
      daemon.replaceAll(RegExp(r'\s+'), ' '),
      contains('late final SchedAutoGate? autoGate = !drivesRemotes ? null :'),
    );
  });
}
