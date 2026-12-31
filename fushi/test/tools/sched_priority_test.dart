// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/**
// tests-for-changes: .claude/agents/**
//
// Who may ask the scheduler for the merge gate's class (sched_model.dart
// SchedPriority.gate): the merge gate, tool/local_gate.dart, on each non-assist
// dist_test run it starts (through FUSHI_SCHED_PRIORITY) -- and nothing else. 2026-12-09: a local gate
// took 80 min of wall time for 33 min of batches, queued behind ordinary
// dev-session jobs. A priority every caller could ask for would be no
// priority, so the callers are pinned here rather than left to habit.
//
// Urgent work (SchedPriority.urgent) anybody may ask for, with a reason that
// --status shows and within a share of the machine's time
// (sched_urgent_test.dart); the gate's class stays the gate's.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/dist_test.dart';
import '../../tool/sched/sched_model.dart';
import '../helpers/source_mask.dart';

/// Lines of [f] with its comments masked (Dart / JS comment syntax; .ps1 /
/// .sh text is taken as is, so a mention in a `#` comment still counts).
List<String> _codeLines(File f) {
  // Git may materialize the same source with CRLF in a Windows worktree.
  final String src = f.readAsStringSync().replaceAll('\r\n', '\n');
  final String code = f.path.endsWith('.dart')
      ? maskComments(src)
      : f.path.endsWith('.mjs')
      ? maskJsComments(src)
      : src;
  return code.split('\n');
}

/// Every .dart / .mjs / .ps1 / .sh file under [dir] (forward slashes,
/// relative to the package directory).
List<File> _sources(String dir) => <File>[
  if (Directory(dir).existsSync())
    for (final FileSystemEntity e in Directory(
      dir,
    ).listSync(recursive: true, followLinks: false))
      if (e is File && RegExp(r'\.(dart|mjs|js|ps1|sh)$').hasMatch(e.path)) e,
];

String _rel(File f) => f.path.replaceAll(r'\', '/');

void main() {
  test('only local_gate.dart asks for gate priority, and every dist_test '
      'run it starts goes through the one helper that asks', () {
    // Asking is setting kSchedPriorityEnv (or passing --priority=gate);
    // dist_test.dart reads the variable and sched_model.dart declares it.
    final RegExp ask = RegExp(r'--priority=gate|kSchedPriorityEnv');
    final List<String> askers = <String>[
      for (final File f in <File>[
        ..._sources('tool'),
        ..._sources('../tool'),
        ..._sources('../.claude/agents'),
      ])
        if (_codeLines(f).any(ask.hasMatch)) _rel(f),
    ]..sort();
    expect(askers, <String>[
      'tool/dist_test.dart',
      'tool/local_gate.dart',
      'tool/sched/sched_model.dart',
      // Reads it only to leave alone what has a class.
      'tool/test_flow/heavy_urgent.dart',
    ]);
    expect(
      RegExp('kSchedPriorityEnv')
          .allMatches(
            _codeLines(File('tool/test_flow/heavy_urgent.dart')).join('\n'),
          )
          .length,
      2,
      reason: 'the import and environment.containsKey(kSchedPriorityEnv)',
    );
    expect(
      _codeLines(File('tool/test_flow/heavy_urgent.dart')).join('\n'),
      contains('environment.containsKey(kSchedPriorityEnv)'),
    );

    final String gate = _codeLines(File('tool/local_gate.dart')).join('\n');
    // Never the flag: the merge base's own dist_test.dart may predate it
    // and refuse the run (2026-12-09, every base run exited 64).
    expect(gate, isNot(contains('--priority=')));
    // One place starts dist_test.dart, and it sets the variable.
    expect(
      RegExp(r"'tool/dist_test\.dart'").allMatches(gate).length,
      1,
      reason: 'local_gate.dart starts dist_test.dart only in _runDistTest',
    );
    expect(
      gate,
      contains(
        "<String>['tool/dist_test.dart', ...args],\n"
        '  cwd: cwd,\n'
        '  log: log,\n'
        '  environment: <String, String>{\n'
        '    kSchedPriorityEnv: options.priority(Platform.environment).name,\n'
        '    if (options.assistHosted)\n'
        '      kAssistOutputEnv: args\n'
        "          .singleWhere((a) => a.startsWith('--output-dir='))\n"
        "          .substring('--output-dir='.length),\n"
        '    if (cloud || (options.assistHosted && options.assistCloud))\n'
        '      ...gateCloudEnvironment(\n'
        '        options.assistHosted,\n'
        '        schedCloudAssistNodeNames(\n'
        '          heavyOffloadConfig(Platform.environment, _toolApp),\n'
        '        ),\n'
        '      ),\n'
        "    if ((cloud || options.assistHosted) && gateHeadUsesShared('\$cwd/tool'))\n"
        "      kSchedScopeEnv: 'shared',\n"
        '    if (greenOutput != null) kGreenUnitOutputEnv: greenOutput,\n'
        '  },',
      ),
    );
    // Assistance is never a merge gate, even when launched manually.
    expect(
      gate,
      contains(
        'SchedPriority priority(Map<String, String> env) =>\n'
        '      assistHosted ? SchedPriority.normal : localGatePriority(env);',
      ),
    );
    expect(RegExp(r'kSchedPriorityEnv\s*:').allMatches(gate).length, 1);
    expect(RegExp(r'_runDistTest\(').allMatches(gate).length, greaterThan(1));
  });

  test('the class in code is named only where the scheduler judges it', () {
    // heavy.dart and every other entry submit SchedPriority.normal (the
    // default); only the policy decides what the gate class means, and the
    // daemon what --status calls it. The
    // other two are the merge gate's own class: sched_model.dart
    // localGatePriority (a local_gate.dart run is gate unless lowered) and
    // sched_auto_gate.dart, which starts local_gate.dart for integ/* pull
    // requests as it is and lowers every other one to normal.
    final List<String> named = <String>[
      for (final File f in _sources('tool'))
        if (_codeLines(f).any((String l) => l.contains('SchedPriority.gate')))
          _rel(f),
    ]..sort();
    expect(named, <String>[
      'tool/sched/sched_auto_gate.dart',
      'tool/sched/sched_daemon.dart',
      'tool/sched/sched_model.dart',
      'tool/sched/sched_policy.dart',
    ]);
  });

  test('a gate run can only be lowered, and only its starter and the gate '
      'itself name the variable', () {
    final List<String> named = <String>[
      for (final File f in <File>[
        ..._sources('tool'),
        ..._sources('../tool'),
        ..._sources('../.claude/agents'),
      ])
        if (_codeLines(f).any(
          (String l) =>
              l.contains('kLocalGatePriorityEnv') ||
              l.contains('FUSHI_LOCAL_GATE_PRIORITY'),
        ))
          _rel(f),
    ]..sort();
    expect(named, <String>[
      'tool/sched/sched_auto_gate.dart',
      'tool/sched/sched_model.dart',
    ]);
    // Read through the one function; nothing but `normal` changes a run.
    expect(localGatePriority(<String, String>{}), SchedPriority.gate);
    expect(
      localGatePriority(<String, String>{kLocalGatePriorityEnv: 'gate'}),
      SchedPriority.gate,
    );
    expect(
      localGatePriority(<String, String>{kLocalGatePriorityEnv: 'normal'}),
      SchedPriority.normal,
    );
  });

  test('dist_test --priority: normal by default, gate when asked, anything '
      'else refused', () {
    DistTestOptions parse(List<String> args) =>
        DistTestOptions.parse(args, dartTests: (String _) => false);
    expect(parse(<String>['test/a_test.dart']).priority, SchedPriority.normal);
    expect(
      parse(<String>['--priority=gate', 'test/a_test.dart']).priority,
      SchedPriority.gate,
    );
    expect(
      parse(<String>['--priority=normal', 'test/a_test.dart']).priority,
      SchedPriority.normal,
    );
    expect(
      DistTestOptions.parse(
        <String>['--priority=gate', '--analyze', 'lib'],
        dartTests: (String _) => false,
        analyzePathExists: (String _, String _) => true,
      ).priority,
      SchedPriority.gate,
    );
    expect(
      () => parse(<String>['--priority=urgent', 'test/a_test.dart']),
      throwsFormatException,
    );
  });

  test('dist_test --urgent takes a reason, and no class beside it', () {
    DistTestOptions parse(List<String> args) =>
        DistTestOptions.parse(args, dartTests: (String _) => false);
    final DistTestOptions o = parse(<String>[
      '--urgent=every test run hangs',
      'test/a_test.dart',
    ]);
    expect(o.urgent, 'every test run hangs');
    expect(o.priority, SchedPriority.normal);
    expect(o.priorityStated, isFalse);
    expect(o.paths, <String>['test/a_test.dart']);
    expect(parse(<String>['test/a_test.dart']).urgent, isNull);
    expect(parse(<String>['--priority=normal']).priorityStated, isTrue);
    for (final List<String> args in <List<String>>[
      <String>['--urgent'],
      <String>['--urgent=1'],
      <String>['--urgent=every test run hangs', '--priority=gate'],
      <String>['--priority=normal', '--urgent=every test run hangs'],
    ]) {
      expect(() => parse(args), throwsFormatException, reason: '$args');
    }
  });

  test('dist_test priority from FUSHI_SCHED_PRIORITY when no flag; the flag '
      'wins; an unknown value refused', () {
    DistTestOptions parse(List<String> args, Map<String, String> env) =>
        DistTestOptions.parse(
          args,
          dartTests: (String _) => false,
          environment: env,
        );
    expect(kSchedPriorityEnv, 'FUSHI_SCHED_PRIORITY');
    expect(
      parse(
        <String>['test/a_test.dart'],
        <String, String>{kSchedPriorityEnv: 'gate'},
      ).priority,
      SchedPriority.gate,
    );
    expect(
      parse(
        <String>['--priority=normal', 'test/a_test.dart'],
        <String, String>{kSchedPriorityEnv: 'gate'},
      ).priority,
      SchedPriority.normal,
    );
    expect(
      () => parse(
        <String>['test/a_test.dart'],
        <String, String>{kSchedPriorityEnv: 'urgent'},
      ),
      throwsFormatException,
    );
  });
}
