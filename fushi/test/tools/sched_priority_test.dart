// tests-for-changes: fushi/tool/**
// tests-for-changes: tool/**
// tests-for-changes: .claude/agents/**
//
// Who may ask the scheduler for the merge gate's class (sched_model.dart
// SchedPriority.gate): the merge gate, tool/local_gate.dart, on every
// dist_test run it starts -- and nothing else. 2026-12-09: a local gate
// took 80 min of wall time for 33 min of batches, queued behind ordinary
// dev-session jobs. A priority every caller could ask for would be no
// priority, so the callers are pinned here rather than left to habit.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/dist_test.dart';
import '../../tool/sched/sched_model.dart';

/// Code lines of [f] (full-line `//` comments dropped).
List<String> _codeLines(File f) => <String>[
  for (final String l in f.readAsLinesSync())
    if (!l.trimLeft().startsWith('//')) l,
];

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
  test('only local_gate.dart asks for gate priority, and it asks on every '
      'dist_test run it starts', () {
    final RegExp ask = RegExp(r'--priority=gate');
    final List<String> askers = <String>[
      for (final File f in <File>[
        ..._sources('tool'),
        ..._sources('../tool'),
        ..._sources('../.claude/agents'),
      ])
        if (_codeLines(f).any(ask.hasMatch)) _rel(f),
    ]..sort();
    expect(askers, <String>['tool/local_gate.dart']);

    final List<String> gate = _codeLines(File('tool/local_gate.dart'));
    int runs = 0;
    for (int i = 0; i < gate.length; i++) {
      if (!gate[i].contains("'tool/dist_test.dart'")) continue;
      runs++;
      expect(
        gate[i + 1].trim(),
        "'--priority=gate',",
        reason: 'local_gate.dart line ${i + 1}: a dist_test run of the gate',
      );
    }
    expect(runs, greaterThan(0));
  });

  test('the class in code is named only where the scheduler judges it', () {
    // heavy.dart and every other entry submit SchedPriority.normal (the
    // default); only the policy decides what the gate class means.
    final List<String> named = <String>[
      for (final File f in _sources('tool'))
        if (_codeLines(f).any((String l) => l.contains('SchedPriority.gate')))
          _rel(f),
    ]..sort();
    expect(named, <String>['tool/sched/sched_policy.dart']);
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
}
