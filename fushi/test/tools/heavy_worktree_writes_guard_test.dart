// tests-for-changes: fushi/tool/**
// "Runs on this machine that write a checkout's build/ never overlap in one
// worktree" has one judge (HeavyNeed.worktreeExclusive, heavyNeedFor) and
// one place that holds the worktree lock for a run
// (heavy_job.dart holdHeavyWorktreeForRun / withHeavyWorktreeForRun). Every
// way a command runs here derives from them: the lease of heavy.dart,
// pre_push_check and flutter_test_failures (SchedEntry.holdHere) and a job's
// local tasks (sched_dist_job.dart). 2026-11-30: a job's local test / itest
// batches were neither worktree-exclusive nor under the lock, so they ran
// next to each other and next to heavy.dart's own test / build in one
// checkout, and fought over build/native_assets (sqlite3.dll) again.

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart' show receiverOf;
import '../helpers/dart_decl_ast.dart';

/// Every Dart source under tool/, path (with `/`) -> text.
Map<String, String> _toolSources() => <String, String>{
  for (final FileSystemEntity e in Directory('tool').listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart'))
      e.path.replaceAll(r'\', '/'): e.readAsStringSync(),
};

/// The files of [sources] whose text matches [pattern].
Set<String> _using(Map<String, String> sources, Pattern pattern) => <String>{
  for (final MapEntry<String, String> e in sources.entries)
    if (e.value.contains(pattern)) e.key,
};

/// The `Name(` ... matching `)` argument text of every call of [name].
List<String> _calls(String source, String name) {
  final List<String> out = <String>[];
  int from = 0;
  while (true) {
    final int at = source.indexOf('$name(', from);
    if (at < 0) return out;
    int depth = 0;
    int i = at + name.length;
    for (; i < source.length; i++) {
      if (source[i] == '(') depth++;
      if (source[i] == ')' && --depth == 0) break;
    }
    out.add(source.substring(at, i + 1));
    from = i + 1;
  }
}

void main() {
  final Map<String, String> src = _toolSources();

  test('the scan sees the tool sources', () {
    expect(src.keys, contains('tool/heavy.dart'));
    expect(src.keys, contains('tool/sched/sched_dist_job.dart'));
  });

  test('every local entry point is a known one, and gets local capacity '
      'only through holdHere or a job', () {
    // A tool that runs commands here: one that asks the scheduler.
    final Set<String> entries = <String>{
      for (final String f in _using(src, RegExp(r'SchedEntry\.open\(')))
        if (!f.startsWith('tool/sched/')) f,
    };
    expect(
      entries,
      <String>{
        'tool/heavy.dart',
        'tool/dist_test.dart',
        'tool/pre_push_check.dart',
        'tool/flutter_test_failures.dart',
      },
      reason:
          'a new entry point: make it take local capacity through '
          'SchedEntry.holdHere or runSched*Job, then add it here',
    );
    for (final String f in entries) {
      expect(
        src[f],
        isNot(contains(RegExp(r'\.lease\('))),
        reason:
            '$f: a bare lease holds no worktree lock; use SchedEntry.holdHere',
      );
    }
  });

  test('the worktree lock of a run is taken in one place', () {
    expect(_using(src, 'takeHeavyWorktreeLock('), <String>{
      'tool/test_flow/heavy_job.dart',
      // No run: it deletes unused products, and only while no run has it.
      'tool/disk/room.dart',
    }, reason: 'take it through holdHeavyWorktreeForRun');
    // The scoped lock without a run's judge is for the native library swap.
    expect(_using(src, 'withHeavyWorktreeLock('), <String>{
      'tool/test_flow/host_native_libs.dart',
    });
    expect(_using(src, RegExp(r'(hold|with)HeavyWorktreeForRun\(')), <String>{
      'tool/test_flow/heavy_job.dart',
      'tool/sched/sched_entry.dart',
      'tool/sched/sched_dist_job.dart',
    });
  });

  test('every lease request carries its HeavyNeed judge', () {
    for (final String f in <String>[
      'tool/heavy.dart',
      'tool/pre_push_check.dart',
      'tool/flutter_test_failures.dart',
    ]) {
      final List<String> requests = _calls(src[f]!, 'SchedLeaseRequest');
      expect(requests, isNotEmpty, reason: f);
      for (final String r in requests) {
        expect(
          r,
          contains('worktreeExclusive: need.worktreeExclusive'),
          reason: '$f: $r',
        );
      }
    }
    final String holdHere = src['tool/sched/sched_entry.dart']!;
    expect(
      _calls(holdHere, 'holdHeavyWorktreeForRun').single,
      contains('request.worktreeExclusive'),
    );
  });

  test('a job asks for exclusivity and runs every local task under the '
      'lock, both from schedJobWritesWorktree', () {
    final String job = src['tool/sched/sched_dist_job.dart']!;
    final List<String> requests = _calls(job, 'SchedJobRequest');
    expect(requests, hasLength(2), reason: 'test jobs and single jobs');
    for (final String r in requests) {
      expect(r, contains('worktreeExclusive: schedJobWritesWorktree('));
    }
    final List<String> held = _calls(job, 'withHeavyWorktreeForRun');
    expect(held, hasLength(2), reason: 'test batches and single jobs');
    for (final String h in held) {
      expect(h, contains('schedJobWritesWorktree('));
    }
    // The executors are started inside those calls only.
    for (final String start in <String>['local.start(', 'runHere(']) {
      final int all = RegExp(
        '(?<![A-Za-z_])${RegExp.escape(start)}',
      ).allMatches(job).length;
      final int inside = held
          .map(
            (String h) => RegExp(
              '(?<![A-Za-z_])${RegExp.escape(start)}',
            ).allMatches(h).length,
          )
          .fold(0, (int a, int b) => a + b);
      expect(inside, greaterThan(0), reason: start);
      expect(
        inside,
        all,
        reason: '$start outside withHeavyWorktreeForRun in sched_dist_job',
      );
    }
    // Any other start is in a checkout of its own, held for it
    // (sched_local_checkouts.dart); SchedLocalCheckouts gives that out under
    // its lock.
    expect(
      <String?>{
        for (final MethodInvocation call in nodesOf<MethodInvocation>(
          DartSource(job).unit,
        ))
          if (call.methodName.name == 'start' &&
              call.argumentList.toSource() == '(r)')
            receiverOf(call)?.toSource(),
      },
      <String>{'local', 'at.executor'},
    );
    expect(
      job,
      matches(
        RegExp(r'at\.executor\.start\([\s\S]{0,80}at\.checkout\.release\('),
      ),
    );
    // And one line decides which test jobs may.
    expect(
      job,
      contains(
        RegExp(
          r'final bool apart =\s+src != null &&\s+!spec\.itest &&'
          r'[\s\S]*?!spec\.worktreeOnly &&',
        ),
      ),
    );
  });
}
